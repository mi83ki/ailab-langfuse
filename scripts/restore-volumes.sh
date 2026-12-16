#!/usr/bin/env bash
# 退避データを、退避ホストまたは新ホストのデータディレクトリへ展開する。
#
# 退避データの SHA256SUMS を検証してから、volumes/<役割>.tar を
# <データディレクトリ>/<役割>/ に展開する。所有者と権限は tar のまま保つため、
# 本番では root（sudo）で実行する。手順の詳細は docs/02-restore.md。
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

usage() {
  cat <<'EOF'
使い方: sudo restore-volumes.sh --from DIR [オプション]

必須:
  --from DIR       退避データのディレクトリ（SHA256SUMS と volumes/ があるところ）

オプション:
  --data-dir DIR   展開先（既定: compose/.env の LANGFUSE_DATA_DIR、なければ /srv/langfuse）
  --force          展開先の役割ディレクトリが空でなくても、中身を消して展開する
  --dry-run        実行内容を表示するだけで、展開しない
  -h, --help       この使い方を表示する
EOF
}

# 展開する役割。clickhouse-logs は復元に不要なので展開しない。
readonly ROLES=(postgres clickhouse minio redis)

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
from=""
data_dir=""
force=0
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --from) from="${2:-}"; shift 2 ;;
    --data-dir) data_dir="${2:-}"; shift 2 ;;
    --force) force=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "不明な引数です: $1" 2 ;;
  esac
done
export DRY_RUN

if [[ -z "${from}" ]]; then
  usage >&2
  die "--from を指定してください" 2
fi
[[ -d "${from}" ]] || die "退避データが見つかりません: ${from}"

if [[ -z "${data_dir}" ]]; then
  data_dir="$(env_get "${repo_root}/compose/.env" LANGFUSE_DATA_DIR 2> /dev/null || echo /srv/langfuse)"
fi

require_cmd tar sha256sum

# 1. チェックサムを検証する。1つでも合わなければ何も展開しない。
[[ -f "${from}/SHA256SUMS" ]] || die "SHA256SUMS がありません: ${from}（検証できないため中止します）"
log_info "SHA256SUMS を検証中..."
if ! (cd "${from}" && sha256sum --quiet -c SHA256SUMS); then
  die "SHA256 の検証に失敗しました。退避データが壊れているか不完全です"
fi

# 2. 展開先を確かめる。
for role in "${ROLES[@]}"; do
  target="${data_dir}/${role}"
  if [[ -d "${target}" && -n "$(ls -A "${target}")" && "${force}" != "1" ]]; then
    die "展開先が空ではありません: ${target}（置き換えるなら --force を付けてください）"
  fi
done

if [[ "${EUID}" -ne 0 ]]; then
  log_warn "root ではないため、ファイルの所有者を元に戻せません（本番では sudo で実行してください）"
fi

# 3. 役割ごとに展開する。
for role in "${ROLES[@]}"; do
  archive="${from}/volumes/${role}.tar"
  if [[ ! -f "${archive}" ]]; then
    log_warn "tar がないため飛ばします: ${archive}"
    continue
  fi
  target="${data_dir}/${role}"
  log_info "展開: volumes/${role}.tar -> ${target}"
  if [[ -d "${target}" ]]; then
    run_cmd find "${target}" -mindepth 1 -delete
  fi
  run_cmd mkdir -p "${target}"
  run_cmd tar -C "${target}" --numeric-owner -xpf "${archive}"
done

log_info "完了。次は docs/02-restore.md の手順で、旧ホストと同じバージョンで起動してください"
