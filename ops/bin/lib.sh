# shellcheck shell=bash
# ops コンテナのスクリプトが共通で使う関数。source して使う。

# JSON 1行でログを出す（docker logs で読みやすく、機械でも扱える形）。
#   ops_log <level> <event> [メッセージ]
ops_log() {
  local level="$1" event="$2" msg="${3:-}"
  msg="${msg//\\/\\\\}"
  msg="${msg//\"/\\\"}"
  printf '{"ts":"%s","level":"%s","event":"%s","msg":"%s"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${level}" "${event}" "${msg}"
}

# 最後のバックアップ成功から指定時間を過ぎていれば真を返す。記録がなければ真。
#   backup_is_stale <last-success ファイル> <時間> [現在のエポック秒]
backup_is_stale() {
  local file="$1" hours="$2" now="${3:-$(date +%s)}" last
  [[ -s "${file}" ]] || return 0
  last="$(cat "${file}")"
  [[ "${last}" =~ ^[0-9]+$ ]] || return 0
  (( now - last > hours * 3600 ))
}

# パスのあるファイルシステムの使用率（%）を整数で返す。
#   disk_usage_percent <パス>
disk_usage_percent() {
  df -P "$1" | awk 'NR == 2 { gsub("%", "", $5); print $5 }'
}

# Webhook に通知する。Slack（text）と Discord（content）の両方の形式のキーを入れる。
# URL が空なら何もしない。
#   notify_webhook <URL> <メッセージ>
notify_webhook() {
  local url="$1" msg="$2" payload
  [[ -n "${url}" ]] || return 0
  payload="$(jq -cn --arg m "${msg}" '{text: $m, content: $m}')"
  curl -fsS --max-time 10 -X POST -H 'Content-Type: application/json' --data "${payload}" "${url}" > /dev/null \
    || ops_log warn notify_failed "Webhook への通知に失敗しました"
}
