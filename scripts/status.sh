#!/usr/bin/env bash
# 新ホストの Langfuse の状態をまとめて表示する（読み取りのみ）。
#   - 各コンテナの状態と health
#   - バージョン（.env）と、リポジトリの .env.example とのずれ
#   - 最後の日次バックアップ成功からの経過時間と、手元にある世代
#   - アップグレード前バックアップの一覧
#   - データとバックアップのディスク使用率
#   - ops コンテナの直近の監視結果
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
compose_dir="${COMPOSE_DIR:-${repo_root}/compose}"
env_file="${compose_dir}/.env"
[[ -f "${env_file}" ]] || die ".env が見つかりません: ${env_file}"

env_or() {
  env_get "${env_file}" "$1" 2> /dev/null || printf '%s\n' "$2"
}

data_dir="$(env_or LANGFUSE_DATA_DIR /srv/langfuse)"
backup_dir="$(env_or LANGFUSE_BACKUP_DIR /srv/langfuse-backup)"

echo "== コンテナ"
docker compose --project-directory "${compose_dir}" ps -a --format 'table {{.Service}}\t{{.Status}}\t{{.Image}}'

echo
echo "== バージョン（.env）"
for key in LANGFUSE_VERSION CLICKHOUSE_IMAGE POSTGRES_IMAGE VALKEY_IMAGE SEAWEEDFS_IMAGE LANGFUSE_MIGRATION_V4_WRITE_MODE; do
  printf '%-34s %s\n' "${key}" "$(env_or "${key}" '(未設定)')"
done
# リポジトリで管理している版（.env.example）とずれていれば知らせる。
# 移設の途中（旧ホストのイメージを digest で使っている間）や、上げた版をリポジトリへ反映し忘れたときに出る。
example_file="${compose_dir}/.env.example"
if [[ -f "${example_file}" ]]; then
  for key in LANGFUSE_VERSION CLICKHOUSE_IMAGE POSTGRES_IMAGE VALKEY_IMAGE SEAWEEDFS_IMAGE; do
    actual="$(env_or "${key}" '(未設定)')"
    expected="$(env_get "${example_file}" "${key}" 2> /dev/null || printf '(未設定)')"
    if [[ "${actual}" != "${expected}" ]]; then
      printf '※ %s が .env.example と異なります: .env=%s / .env.example=%s\n' "${key}" "${actual}" "${expected}"
    fi
  done
fi
if grep -qE '^COMPOSE_FILE=.*legacy-storage' "${env_file}"; then
  echo "※ 移設期間の構成（旧 MinIO / 旧 Redis）で動いています。部品置き換えが未完了です"
fi

echo
echo "== 日次バックアップ"
if [[ -r "${backup_dir}/last-success" ]]; then
  last="$(cat "${backup_dir}/last-success")"
  printf '最終成功: %s（%d 時間前）\n' "$(date -d "@${last}" '+%Y-%m-%d %H:%M:%S %Z')" $(( ($(date +%s) - last) / 3600 ))
else
  echo "最終成功の記録がありません（読めない場合は sudo で実行してください）"
fi
ls -1 "${backup_dir}/daily" 2> /dev/null || true

echo
echo "== アップグレード前バックアップ（自動では消えません）"
ls -1 "${backup_dir}/pre-upgrade" 2> /dev/null || echo "(なし)"

echo
echo "== ディスク"
df -h "${data_dir}" "${backup_dir}" 2> /dev/null | awk 'NR == 1 || !seen[$0]++'

echo
echo "== 直近の監視結果（ops）"
docker compose --project-directory "${compose_dir}" logs --no-log-prefix --tail 200 ops 2> /dev/null \
  | grep -E '"event":"(health_|disk_|backup_)' | tail -5 || true
