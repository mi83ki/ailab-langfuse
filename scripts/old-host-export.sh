#!/usr/bin/env bash
# 旧ホスト（Windows + WSL）で退避データを作り、退避ホストへ送る。
#
# 手順: バージョンと設定の記録 → 稼働中に pg_dump → 停止 → ボリュームごとに tar
#       → SHA256SUMS → （--dest があれば）scp
# 旧ホストの Langfuse は停止したままにする。手順の詳細は docs/01-evacuate-old-host.md。
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

readonly TAR_IMAGE="${TAR_IMAGE:-docker.io/library/alpine:3.25.1}"

usage() {
  cat <<'EOF'
使い方: old-host-export.sh --compose-dir DIR [オプション]

旧ホストの Langfuse を止め、退避データ（ボリュームの tar、pg_dump、設定、
バージョンの記録、SHA256SUMS）を作る。

必須:
  --compose-dir DIR   旧ホストの docker-compose.yml と .env があるディレクトリ

オプション:
  --project NAME      compose のプロジェクト名（既定: DIR のディレクトリ名を小文字にしたもの）
  --out DIR           退避データの出力先（既定: ./langfuse-evac-<UTC日時>）。空である必要がある
  --dest USER@HOST:PATH
                      退避データを scp で送る先（退避ホスト）。省略すると送らない
  --dry-run           実行内容を表示するだけで、停止・tar・転送をしない
  -h, --help          この使い方を表示する
EOF
}

compose_dir=""
project=""
out_dir=""
dest=""
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --compose-dir) compose_dir="${2:-}"; shift 2 ;;
    --project) project="${2:-}"; shift 2 ;;
    --out) out_dir="${2:-}"; shift 2 ;;
    --dest) dest="${2:-}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "不明な引数です: $1" 2 ;;
  esac
done
export DRY_RUN

if [[ -z "${compose_dir}" ]]; then
  usage >&2
  die "--compose-dir を指定してください" 2
fi

compose_dir="$(cd "${compose_dir}" && pwd)"
compose_file=""
for f in docker-compose.yml docker-compose.yaml compose.yml compose.yaml; do
  if [[ -f "${compose_dir}/${f}" ]]; then
    compose_file="${compose_dir}/${f}"
    break
  fi
done
[[ -n "${compose_file}" ]] || die "compose ファイルが見つかりません: ${compose_dir}"
[[ -f "${compose_dir}/.env" ]] || die ".env が見つかりません: ${compose_dir}/.env（SALT などの秘密値を引き継げないため中止します）"

if [[ -z "${project}" ]]; then
  project="$(basename "${compose_dir}" | tr '[:upper:]' '[:lower:]')"
fi
out_dir="${out_dir:-${PWD}/langfuse-evac-$(utc_stamp)}"
if [[ -e "${out_dir}" && -n "$(ls -A "${out_dir}" 2> /dev/null)" ]]; then
  die "出力先が空ではありません: ${out_dir}"
fi

require_cmd docker sha256sum

compose() {
  docker compose --project-directory "${compose_dir}" -f "${compose_file}" -p "${project}" "$@"
}

env_or() {
  env_get "${compose_dir}/.env" "$1" 2> /dev/null || printf '%s\n' "$2"
}

pg_user="$(env_or POSTGRES_USER postgres)"
pg_db="$(env_or POSTGRES_DB postgres)"
ch_user="$(env_or CLICKHOUSE_USER clickhouse)"
ch_password="$(env_or CLICKHOUSE_PASSWORD clickhouse)"

mapfile -t volumes < <(docker volume ls --filter "label=com.docker.compose.project=${project}" --format '{{.Name}}' | sed '/^$/d')
[[ ${#volumes[@]} -gt 0 ]] || die "プロジェクト ${project} のボリュームが見つかりません（--project を確認してください）"

log_info "プロジェクト: ${project}"
log_info "出力先: ${out_dir}"
run_cmd mkdir -p "${out_dir}/volumes" "${out_dir}/config"

# 1. バージョンと設定を記録する（復元時に同じバージョンで起動するため）。
record_versions() {
  local service image
  {
    echo "# 記録日時 (UTC): $(utc_stamp)"
    echo "# compose プロジェクト: ${project}"
    echo
    echo "## docker compose images"
    compose images || true
    echo
    echo "## イメージの digest（サービス: digest）"
    while read -r service image; do
      [[ -n "${service}" ]] || continue
      printf '%s: %s\n' "${service}" "$(docker image inspect --format '{{index .RepoDigests 0}}' "${image}" 2> /dev/null || echo unknown)"
    done < <(compose ps -a --format '{{.Service}} {{.Image}}' 2> /dev/null || true)
    echo
    echo "## ClickHouse"
    compose exec -T clickhouse clickhouse-client --user "${ch_user}" --password "${ch_password}" --query "SELECT version()" || echo "取得失敗"
    echo
    echo "## ClickHouse の件数（復元後の照合用）"
    compose exec -T clickhouse clickhouse-client --user "${ch_user}" --password "${ch_password}" --query \
      "SELECT 'traces', count() FROM traces UNION ALL SELECT 'observations', count() FROM observations UNION ALL SELECT 'scores', count() FROM scores" \
      || echo "取得失敗"
    echo
    echo "## PostgreSQL"
    compose exec -T postgres psql -U "${pg_user}" -d "${pg_db}" -tAc "SELECT version()" || echo "取得失敗"
    echo
    echo "## PostgreSQL の件数（復元後の照合用）"
    compose exec -T postgres psql -U "${pg_user}" -d "${pg_db}" -tAc \
      "SELECT 'users', count(*) FROM users UNION ALL SELECT 'projects', count(*) FROM projects UNION ALL SELECT 'api_keys', count(*) FROM api_keys" \
      || echo "取得失敗"
    echo
    echo "## ボリューム"
    printf '%s\n' "${volumes[@]}"
  } > "${out_dir}/versions.txt"
  cp "${compose_file}" "${out_dir}/config/"
  install -m 600 "${compose_dir}/.env" "${out_dir}/config/.env"
}

if [[ "${DRY_RUN}" == "1" ]]; then
  printf '[dry-run] バージョンと設定を %s に記録\n' "${out_dir}"
else
  record_versions
fi

# 2. 稼働中に予備の論理バックアップ（pg_dump）を取る。
if [[ "${DRY_RUN}" == "1" ]]; then
  printf '[dry-run] pg_dump -Fc > %s/postgres.dump\n' "${out_dir}"
else
  compose exec -T postgres pg_dump -U "${pg_user}" -d "${pg_db}" -Fc > "${out_dir}/postgres.dump"
fi

# 3. 停止する（コンテナは残す。旧ホストは止めたままにする）。
run_cmd compose stop

# 4. ボリュームごとに tar を作る（所有者は数値のまま保つ）。
for volume in "${volumes[@]}"; do
  if ! role="$(volume_role "${volume}")"; then
    log_warn "Langfuse のボリュームではないため対象外: ${volume}"
    continue
  fi
  log_info "tar 作成: ${volume} -> volumes/${role}.tar"
  run_cmd docker run --rm \
    -v "${volume}:/source:ro" \
    -v "${out_dir}/volumes:/out" \
    "${TAR_IMAGE}" \
    tar -C /source --numeric-owner -cf "/out/${role}.tar" .
done

# 5. チェックサムを記録する。
if [[ "${DRY_RUN}" == "1" ]]; then
  printf '[dry-run] sha256sum > %s/SHA256SUMS\n' "${out_dir}"
else
  sums="$(cd "${out_dir}" && find . -type f -printf '%P\n' | sort | xargs -d '\n' sha256sum)"
  printf '%s\n' "${sums}" > "${out_dir}/SHA256SUMS"
fi

# 6. 退避ホストへ送る。
if [[ -n "${dest}" ]]; then
  log_info "転送: ${out_dir} -> ${dest}"
  run_cmd scp -r "${out_dir}" "${dest}"
else
  log_info "--dest がないため転送しません。scp -r ${out_dir} <退避ホスト>:<パス> で送ってください"
fi

log_info "完了。旧ホストの Langfuse は停止したままです"
