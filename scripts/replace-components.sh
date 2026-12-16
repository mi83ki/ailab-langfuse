#!/usr/bin/env bash
# 部品置き換え（Redis -> Valkey、MinIO -> SeaweedFS）を補助する。
#
# サブコマンド:
#   check-queues  旧 Redis に処理待ちのジョブが残っていないか確かめる
#   copy-objects  ops コンテナの rclone で、旧 MinIO のバケットを SeaweedFS へ同期して照合する
# 移設直後の、旧部品（legacy-storage.override.yml）が動いている状態で使う。
# 手順の詳細は docs/03-replace-components.md。
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

usage() {
  cat <<'EOF'
使い方: replace-components.sh [オプション] <サブコマンド>

サブコマンド:
  check-queues   旧 Redis（legacy-redis）の処理待ちジョブ数を数え、0件なら成功する
  copy-objects   旧 MinIO（legacy）から SeaweedFS（s3）へバケットを同期し、件数とサイズを照合する

オプション:
  --compose-dir DIR   compose ディレクトリ（既定: このリポジトリの compose/）
  --dry-run           実行内容を表示するだけで、書き込みをしない
  -h, --help          この使い方を表示する
EOF
}

# BullMQ のキューで、処理待ち・処理中・遅延中・優先度付きのジョブ数を合計する Lua スクリプト。
readonly COUNT_JOBS_LUA='
local total = 0
local cursor = "0"
repeat
  local res = redis.call("SCAN", cursor, "MATCH", "bull:*", "COUNT", 1000)
  cursor = res[1]
  for _, key in ipairs(res[2]) do
    local t = redis.call("TYPE", key)["ok"]
    if t == "list" and (key:match(":wait$") or key:match(":active$") or key:match(":paused$")) then
      total = total + redis.call("LLEN", key)
    elseif t == "zset" and (key:match(":delayed$") or key:match(":prioritized$")) then
      total = total + redis.call("ZCARD", key)
    end
  end
until cursor == "0"
return total
'

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
compose_dir="${repo_root}/compose"
subcommand=""
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --compose-dir) compose_dir="${2:-}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h | --help) usage; exit 0 ;;
    check-queues | copy-objects) subcommand="$1"; shift ;;
    *) usage >&2; die "不明な引数です: $1" 2 ;;
  esac
done
export DRY_RUN

if [[ -z "${subcommand}" ]]; then
  usage >&2
  die "サブコマンドを指定してください" 2
fi

env_file="${compose_dir}/.env"
[[ -f "${env_file}" ]] || die ".env が見つかりません: ${env_file}"

compose() {
  docker compose --project-directory "${compose_dir}" "$@"
}

bucket="$(env_get "${env_file}" S3_BUCKET 2> /dev/null || echo langfuse)"

case "${subcommand}" in
  check-queues)
    redis_auth="$(env_get "${env_file}" REDIS_AUTH)" || die ".env に REDIS_AUTH がありません"
    count="$(compose exec -T legacy-redis redis-cli -a "${redis_auth}" --no-auth-warning \
      EVAL "${COUNT_JOBS_LUA}" 0 | tr -d '[:space:]')"
    if [[ "${count}" != "0" ]]; then
      die "旧 Redis に処理待ちのジョブが ${count} 件残っています。langfuse-worker が処理し終えるのを待ってください"
    fi
    log_info "旧 Redis の処理待ちジョブは0件です。Valkey へ切り替えられます"
    ;;
  copy-objects)
    log_info "同期: legacy:${bucket} -> s3:${bucket}"
    run_cmd compose run --rm --no-deps ops rclone sync "legacy:${bucket}" "s3:${bucket}" --checksum --stats-one-line --stats 30s
    log_info "照合: legacy:${bucket} と s3:${bucket}"
    if ! run_cmd compose run --rm --no-deps ops rclone check "legacy:${bucket}" "s3:${bucket}" --one-way; then
      die "照合で差分が見つかりました。もう一度 copy-objects を実行してください"
    fi
    log_info "オブジェクトのコピーと照合が完了しました"
    ;;
esac
