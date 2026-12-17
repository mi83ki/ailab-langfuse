#!/usr/bin/env bats
# shellcheck disable=SC2016 # スタブの本体は、スタブを実行するときに展開する
# ops コンテナの監視（ops/bin/healthcheck.sh）のテスト。

load helpers

SCRIPT="${REPO_ROOT}/ops/bin/healthcheck.sh"

setup() {
  common_setup
  export BACKUP_ROOT="${TEST_TMP}/backups"
  export STATE_DIR="${TEST_TMP}/state"
  export LANGFUSE_WEB_URL=http://langfuse-web:3000
  export LANGFUSE_WORKER_URL=http://langfuse-worker:3030
  export CLICKHOUSE_URL=http://clickhouse:8123
  export S3_HEALTH_URL=http://s3:9000/healthz
  export DISK_PATHS="/data"
  export DISK_WARN_PERCENT=80
  export BACKUP_ALERT_HOURS=30
  export NOTIFY_WEBHOOK_URL=""
  mkdir -p "${BACKUP_ROOT}"
  date +%s > "${BACKUP_ROOT}/last-success"

  # curl: Webhook への送信は記録だけ。それ以外は CURL_FAIL_PATTERN に一致する URL で失敗する。
  stub curl '
for a in "$@"; do
  if [[ -n "${CURL_FAIL_PATTERN:-}" && "$a" == *${CURL_FAIL_PATTERN}* ]]; then exit 22; fi
done
exit 0'
  # df -P: 使用率を DF_USE（既定50）にして返す。
  stub df '
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/sda1 1000 500 500 ${DF_USE:-50}% /data"'
}

teardown() {
  common_teardown
}

@test "すべて正常なら終了コード0で、通知しない" {
  # 異常がないときは静かに成功することを確かめる。
  export NOTIFY_WEBHOOK_URL=http://hooks.example/abc
  run "${SCRIPT}"
  [ "$status" -eq 0 ]
  [ "$(stub_calls 'hooks.example')" -eq 0 ]
}

@test "web・worker・ClickHouse・S3 の health を確認する" {
  # 4つのサービスの health エンドポイントをすべて確認することを確かめる。
  run "${SCRIPT}"
  grep -q 'langfuse-web:3000/api/public/health' "${STUB_LOG}"
  grep -q 'langfuse-worker:3030/api/health' "${STUB_LOG}"
  grep -q 'clickhouse:8123/ping' "${STUB_LOG}"
  grep -q 's3:9000/healthz' "${STUB_LOG}"
}

@test "worker は v4 の伝搬ジョブの詰まりも異常として確認する" {
  # dual 書き込みの伝搬が止まったときに worker を異常と判定させる問い合わせを付けていることを確かめる。
  run "${SCRIPT}"
  grep -q 'langfuse-worker:3030/api/health?failIfEventPropagationStuck=true' "${STUB_LOG}"
}

@test "サービスが応答しなければ失敗し、どれが異常かを出力する" {
  # 異常のあったサービス名が出力に含まれることを確かめる。
  export CURL_FAIL_PATTERN="langfuse-web"
  run "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"langfuse-web"* ]]
}

@test "ディスク使用率がしきい値を超えたら失敗する" {
  # 容量の逼迫を異常として扱うことを確かめる。
  export DF_USE=91
  run "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"disk"* ]]
}

@test "最後のバックアップ成功が古すぎたら失敗する" {
  # バックアップが止まっていることを検出できることを確かめる。
  echo $(( $(date +%s) - 31 * 3600 )) > "${BACKUP_ROOT}/last-success"
  run "${SCRIPT}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"backup"* ]]
}

@test "異常になったときに一度だけ Webhook で通知する" {
  # 同じ異常が続いている間は、毎回通知しないことを確かめる。
  export NOTIFY_WEBHOOK_URL=http://hooks.example/abc
  export CURL_FAIL_PATTERN="clickhouse"
  run "${SCRIPT}"
  [ "$status" -eq 1 ]
  [ "$(stub_calls 'hooks.example')" -eq 1 ]
  run "${SCRIPT}"
  [ "$status" -eq 1 ]
  [ "$(stub_calls 'hooks.example')" -eq 1 ]
}

@test "異常から回復したら回復を通知する" {
  # 状態が正常に戻ったことも知らせることを確かめる。
  export NOTIFY_WEBHOOK_URL=http://hooks.example/abc
  export CURL_FAIL_PATTERN="clickhouse"
  run "${SCRIPT}"
  unset CURL_FAIL_PATTERN
  run "${SCRIPT}"
  [ "$status" -eq 0 ]
  [ "$(stub_calls 'hooks.example')" -eq 2 ]
}

@test "Webhook URL が空なら異常があっても通知しない" {
  # 通知先を設定していない環境では送信を試みないことを確かめる。
  export CURL_FAIL_PATTERN="clickhouse"
  run "${SCRIPT}"
  [ "$status" -eq 1 ]
  [ "$(grep -c -- '-X POST\|--data' "${STUB_LOG}" || true)" -eq 0 ]
}
