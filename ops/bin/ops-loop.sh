#!/usr/bin/env bash
# ops コンテナの常駐処理。OPS_INTERVAL_SECONDS ごとに起き、
#   1. 最後の日次バックアップ成功から BACKUP_INTERVAL_HOURS 以上たっていれば取得する
#   2. 監視（healthcheck.sh）を実行する
# PC を止めていた時間があっても、起動後最初の周回で遅れを取り戻す。
set -uo pipefail

bin_dir="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=lib.sh
source "${bin_dir}/lib.sh"

BACKUP_ROOT="${BACKUP_ROOT:-/backups}"
BACKUP_INTERVAL_HOURS="${BACKUP_INTERVAL_HOURS:-24}"
OPS_INTERVAL_SECONDS="${OPS_INTERVAL_SECONDS:-3600}"
# 起動直後は他のサービスが healthy になるまで少し待つ。
OPS_STARTUP_DELAY_SECONDS="${OPS_STARTUP_DELAY_SECONDS:-120}"

ops_log info ops_started "間隔 ${OPS_INTERVAL_SECONDS} 秒、バックアップ間隔 ${BACKUP_INTERVAL_HOURS} 時間"
sleep "${OPS_STARTUP_DELAY_SECONDS}"

while true; do
  if backup_is_stale "${BACKUP_ROOT}/last-success" "${BACKUP_INTERVAL_HOURS}"; then
    "${bin_dir}/backup.sh" || true
  fi
  "${bin_dir}/healthcheck.sh" || true
  sleep "${OPS_INTERVAL_SECONDS}" &
  wait $!
done
