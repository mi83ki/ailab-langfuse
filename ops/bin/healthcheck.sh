#!/usr/bin/env bash
# Langfuse の各サービス・ディスク・バックアップの鮮度を確かめる。
#
# 異常があれば終了コード1。異常の組み合わせが前回から変わったとき（発生・回復）だけ
# NOTIFY_WEBHOOK_URL へ通知する（URL が空なら通知しない）。
set -uo pipefail

# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BACKUP_ROOT="${BACKUP_ROOT:-/backups}"
STATE_DIR="${STATE_DIR:-${BACKUP_ROOT}/state}"
LANGFUSE_WEB_URL="${LANGFUSE_WEB_URL:-http://langfuse-web:3000}"
LANGFUSE_WORKER_URL="${LANGFUSE_WORKER_URL:-http://langfuse-worker:3030}"
CLICKHOUSE_URL="${CLICKHOUSE_URL:-http://clickhouse:8123}"
S3_HEALTH_URL="${S3_HEALTH_URL:-http://s3:9000/healthz}"
DISK_PATHS="${DISK_PATHS:-/data /backups}"
DISK_WARN_PERCENT="${DISK_WARN_PERCENT:-80}"
BACKUP_ALERT_HOURS="${BACKUP_ALERT_HOURS:-30}"
NOTIFY_WEBHOOK_URL="${NOTIFY_WEBHOOK_URL:-}"
HOST_LABEL="${HOST_LABEL:-langfuse}"

failures=()

check_http() {
  local name="$1" url="$2"
  if ! curl -fsS -o /dev/null --max-time 10 "${url}"; then
    failures+=("${name}")
    ops_log error health_failed "${name} が応答しません: ${url}"
  fi
}

check_http langfuse-web "${LANGFUSE_WEB_URL}/api/public/health"
# v4 の dual 書き込みでは、伝搬ジョブが止まっていても worker 自体は応答する。それも異常として扱う。
check_http langfuse-worker "${LANGFUSE_WORKER_URL}/api/health?failIfEventPropagationStuck=true"
check_http clickhouse "${CLICKHOUSE_URL}/ping"
check_http s3 "${S3_HEALTH_URL}"

for path in ${DISK_PATHS}; do
  usage="$(disk_usage_percent "${path}")"
  if [[ -n "${usage}" ]] && (( usage > DISK_WARN_PERCENT )); then
    failures+=("disk:${path}")
    ops_log error disk_usage_high "${path} の使用率が ${usage}% です（しきい値 ${DISK_WARN_PERCENT}%）"
  fi
done

if backup_is_stale "${BACKUP_ROOT}/last-success" "${BACKUP_ALERT_HOURS}"; then
  failures+=("backup")
  ops_log error backup_stale "最後の日次バックアップ成功から ${BACKUP_ALERT_HOURS} 時間以上たっています"
fi

# 前回の状態と比べ、変わったときだけ通知する。
mkdir -p "${STATE_DIR}"
state_file="${STATE_DIR}/health.state"
current="$(printf '%s\n' "${failures[@]}" | sed '/^$/d' | sort | paste -sd, -)"
previous="$(cat "${state_file}" 2> /dev/null || true)"
printf '%s\n' "${current}" > "${state_file}"

if [[ "${current}" != "${previous}" ]]; then
  if [[ -n "${current}" ]]; then
    notify_webhook "${NOTIFY_WEBHOOK_URL}" "[${HOST_LABEL}] Langfuse の異常: ${current}"
  elif [[ -n "${previous}" ]]; then
    notify_webhook "${NOTIFY_WEBHOOK_URL}" "[${HOST_LABEL}] Langfuse は回復しました（前回の異常: ${previous}）"
  fi
fi

if [[ ${#failures[@]} -gt 0 ]]; then
  exit 1
fi
ops_log info health_ok "すべて正常です"
