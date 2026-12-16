#!/usr/bin/env bash
# 新ホストで Langfuse・ClickHouse・PostgreSQL のいずれか1つのバージョンを上げる。
#
# 手順: 事前確認 → 停止 → アップグレード前バックアップ（データディレクトリの tar と .env）
#       → .env のバージョンを更新 → pull → 起動
# バックアップに失敗したら .env を変えずに元のバージョンで起動し直す。
# 手順の詳細は docs/04-upgrade.md。
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

readonly TAR_IMAGE="${TAR_IMAGE:-docker.io/library/alpine:3.25.1}"
# v4 が必要とする ClickHouse の最小バージョン。
readonly MIN_CLICKHOUSE_FOR_V4="25.12"
# この版以上にすると、PostgreSQL のスキーマが v3 と互換でなくなる。
readonly V3_INCOMPATIBLE_FROM="4.83.0"

usage() {
  cat <<'EOF'
使い方: upgrade.sh (--to VERSION | --clickhouse-image IMAGE | --postgres-image IMAGE) [オプション]

アップグレード前バックアップを取ってから、バージョンを上げて起動する。

どれか1つを指定:
  --to VERSION              Langfuse のバージョン（例: 4.82.0）。.env の LANGFUSE_VERSION を更新する
  --clickhouse-image IMAGE  ClickHouse のイメージ（例: docker.io/clickhouse/clickhouse-server:26.3.62.3）
  --postgres-image IMAGE    PostgreSQL のイメージ（例: docker.io/library/postgres:17.12-trixie）。
                            動いているものと同じメジャーバージョンのイメージに限る

オプション:
  --compose-dir DIR         compose ディレクトリ（既定: このリポジトリの compose/）
  --allow-v3-incompatible   4.82.0 以下から 4.83.0 以上へ上げることに同意する
                            （以後、PostgreSQL をバックアップから戻さない限り v3 へ戻せない）
  --dry-run                 実行内容を表示するだけで、停止・バックアップ・更新をしない
  -h, --help                この使い方を表示する
EOF
}

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
compose_dir="${repo_root}/compose"
to_version=""
clickhouse_image=""
postgres_image=""
allow_v3_incompatible=0
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --compose-dir) compose_dir="${2:-}"; shift 2 ;;
    --to) to_version="${2#v}"; shift 2 ;;
    --clickhouse-image) clickhouse_image="${2:-}"; shift 2 ;;
    --postgres-image) postgres_image="${2:-}"; shift 2 ;;
    --allow-v3-incompatible) allow_v3_incompatible=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "不明な引数です: $1" 2 ;;
  esac
done
export DRY_RUN

targets=0
for target in "${to_version}" "${clickhouse_image}" "${postgres_image}"; do
  [[ -n "${target}" ]] && targets=$((targets + 1))
done
if [[ "${targets}" -ne 1 ]]; then
  usage >&2
  die "--to、--clickhouse-image、--postgres-image のどれか1つを指定してください" 2
fi

env_file="${compose_dir}/.env"
[[ -f "${env_file}" ]] || die ".env が見つかりません: ${env_file}"

compose() {
  docker compose --project-directory "${compose_dir}" "$@"
}

env_or() {
  env_get "${env_file}" "$1" 2> /dev/null || printf '%s\n' "$2"
}

current_version="$(env_get "${env_file}" LANGFUSE_VERSION)" || die ".env に LANGFUSE_VERSION がありません"
data_dir="$(env_or LANGFUSE_DATA_DIR /srv/langfuse)"
backup_dir="$(env_or LANGFUSE_BACKUP_DIR /srv/langfuse-backup)"
pg_user="$(env_or POSTGRES_USER postgres)"
pg_db="$(env_or POSTGRES_DB postgres)"
ch_user="$(env_or CLICKHOUSE_USER clickhouse)"
ch_password="$(env_or CLICKHOUSE_PASSWORD clickhouse)"

require_cmd docker sha256sum

# 1. 事前確認（Langfuse を上げる場合）
if [[ -n "${to_version}" ]]; then
  if [[ "${to_version}" == "${current_version}" ]]; then
    die "すでに ${current_version} です"
  fi
  if version_lt "${to_version}" "${current_version}"; then
    die "ダウングレード（${current_version} -> ${to_version}）はできません。戻すときは docs/04-upgrade.md の「戻し方」に従ってください"
  fi

  if [[ "${current_version%%.*}" == "3" && "${to_version%%.*}" -ge 4 ]]; then
    log_info "v3 -> v4 の事前確認: 未完了のバックグラウンドマイグレーション"
    pending="$(compose exec -T postgres psql -U "${pg_user}" -d "${pg_db}" -tAc \
      "SELECT count(*) FROM background_migrations WHERE finished_at IS NULL" | tr -d '[:space:]')"
    if [[ "${pending}" != "0" ]]; then
      die "background_migrations に未完了が ${pending} 件あります。完了を待ってから実行してください（未完了のまま v4 にするとデータが失われます）"
    fi

    log_info "v3 -> v4 の事前確認: ClickHouse のバージョン"
    ch_version="$(compose exec -T clickhouse clickhouse-client --user "${ch_user}" --password "${ch_password}" \
      --query "SELECT version()" | tr -d '[:space:]')"
    if version_lt "${ch_version}" "${MIN_CLICKHOUSE_FOR_V4}"; then
      die "ClickHouse ${ch_version} は v4 の要件（${MIN_CLICKHOUSE_FOR_V4} 以上）を満たしません。先に --clickhouse-image で上げてください"
    fi
  fi

  if version_lt "${current_version}" "${V3_INCOMPATIBLE_FROM}" \
    && ! version_lt "${to_version}" "${V3_INCOMPATIBLE_FROM}" \
    && [[ "${allow_v3_incompatible}" != "1" ]]; then
    die "${current_version} -> ${to_version} は ${V3_INCOMPATIBLE_FROM} の境界を越えます。越えると v3 へ戻すには PostgreSQL を 4.82.0 以前のバックアップから戻す必要があります。同意する場合は --allow-v3-incompatible を付けてください"
  fi
  backup_name="$(utc_stamp)_${current_version}_to_${to_version}"
elif [[ -n "${postgres_image}" ]]; then
  # イメージの差し替えで済むのは同じメジャーバージョンの中だけ。メジャーが変わるとデータの形式が変わる。
  log_info "PostgreSQL の事前確認: メジャーバージョン"
  server_num="$(compose exec -T postgres psql -U "${pg_user}" -d "${pg_db}" -tAc "SHOW server_version_num" | tr -d '[:space:]')"
  [[ "${server_num}" =~ ^[0-9]+$ ]] || die "動いている PostgreSQL のバージョンを取得できません（起動していますか）"
  current_major=$((server_num / 10000))
  image_version="$(docker run --rm --entrypoint postgres "${postgres_image}" --version)" \
    || die "イメージから PostgreSQL のバージョンを取得できません: ${postgres_image}"
  if [[ "${image_version}" =~ PostgreSQL\)\ ([0-9]+) ]]; then
    target_major="${BASH_REMATCH[1]}"
  else
    die "イメージの PostgreSQL のバージョンを読み取れません: ${image_version}"
  fi
  if [[ "${target_major}" != "${current_major}" ]]; then
    die "メジャーバージョンが変わります（${current_major} -> ${target_major}）。イメージの差し替えでは上げられません。docs/05-operations.md の「バージョンを更新する」を参照してください"
  fi
  backup_name="$(utc_stamp)_postgres_to_${postgres_image##*[:@]}"
else
  backup_name="$(utc_stamp)_clickhouse_to_${clickhouse_image##*:}"
fi

target_dir="${backup_dir}/pre-upgrade/${backup_name}"

# 2. 停止してアップグレード前バックアップを取る。
log_info "停止します"
run_cmd compose stop

take_backup() {
  mkdir -p "${target_dir}"
  chmod 700 "${target_dir}"
  docker run --rm \
    -v "${data_dir}:/data:ro" \
    -v "${target_dir}:/backup" \
    "${TAR_IMAGE}" \
    tar -C /data --numeric-owner -cf /backup/data.tar .
  install -m 600 "${env_file}" "${target_dir}/.env"
  (cd "${target_dir}" && sha256sum data.tar .env > SHA256SUMS)
}

log_info "アップグレード前バックアップ: ${target_dir}"
if [[ "${DRY_RUN}" == "1" ]]; then
  printf '[dry-run] tar %s -> %s/data.tar、.env と SHA256SUMS を保存\n' "${data_dir}" "${target_dir}"
elif ! take_backup; then
  log_error "アップグレード前バックアップに失敗しました。元のバージョンのまま起動し直します"
  compose up -d || true
  exit 1
fi

# 3. バージョンを更新して起動する。
if [[ -n "${to_version}" ]]; then
  log_info "LANGFUSE_VERSION: ${current_version} -> ${to_version}"
  run_cmd env_set "${env_file}" LANGFUSE_VERSION "${to_version}"
elif [[ -n "${postgres_image}" ]]; then
  log_info "POSTGRES_IMAGE: $(env_or POSTGRES_IMAGE '(未設定)') -> ${postgres_image}"
  run_cmd env_set "${env_file}" POSTGRES_IMAGE "${postgres_image}"
else
  log_info "CLICKHOUSE_IMAGE: $(env_or CLICKHOUSE_IMAGE '(未設定)') -> ${clickhouse_image}"
  run_cmd env_set "${env_file}" CLICKHOUSE_IMAGE "${clickhouse_image}"
fi

run_cmd compose pull
run_cmd compose up -d --wait --wait-timeout 900

# イメージの OS（glibc）が変わると、照合順序の版がずれて索引の並びが合わなくなることがある。
if [[ -n "${postgres_image}" && "${DRY_RUN}" != "1" ]]; then
  mismatched="$(compose exec -T postgres psql -U "${pg_user}" -d "${pg_db}" -tAc \
    "SELECT count(*) FROM pg_database WHERE datallowconn AND datcollversion IS DISTINCT FROM pg_database_collation_actual_version(oid)" \
    | tr -d '[:space:]')" || mismatched="?"
  if [[ "${mismatched}" != "0" ]]; then
    log_warn "照合順序の版がずれたデータベースがあります（${mismatched} 件）。Langfuse を止めてから、該当するデータベースごとに次を実行してください:"
    log_warn "  REINDEX DATABASE <名前>; ALTER DATABASE <名前> REFRESH COLLATION VERSION;"
    log_warn "詳しくは docs/04-upgrade.md の「PostgreSQL を固定タグにする」を参照してください"
  fi
fi

log_info "完了。docs/04-upgrade.md の確認項目で動作を確かめてください"
log_info "アップグレード前バックアップは自動では消えません: ${target_dir}"
