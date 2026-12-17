#!/usr/bin/env bats
# scripts/replace-components.sh（Redis→Valkey、MinIO→SeaweedFS の部品置き換えを補助するスクリプト）のテスト。

load helpers

SCRIPT="${REPO_ROOT}/scripts/replace-components.sh"

setup() {
  common_setup
  docker_stub
  COMPOSE_DIR="${TEST_TMP}/compose"
  mkdir -p "${COMPOSE_DIR}"
  echo "services: {}" > "${COMPOSE_DIR}/docker-compose.yml"
  printf 'REDIS_AUTH=redispass\nS3_BUCKET=langfuse\n' > "${COMPOSE_DIR}/.env"
}

teardown() {
  common_teardown
}

@test "サブコマンドがなければ使い方を表示して終了コード2で終わる" {
  # 何をするか指定しなければ何もしないことを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}"
  [ "$status" -eq 2 ]
  [[ "$output" == *"check-queues"* ]]
  [[ "$output" == *"copy-objects"* ]]
}

@test "check-queues: 旧 Redis の処理待ちジョブが0件なら成功する" {
  # キューが空になっていれば Valkey へ切り替えてよいと判定することを確かめる。
  export DOCKER_REDIS_OUTPUT=0
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" check-queues
  [ "$status" -eq 0 ]
  grep -q 'exec -T legacy-redis redis-cli' "${STUB_LOG}"
}

@test "check-queues: 処理待ちジョブが残っていれば件数を表示して失敗する" {
  # ジョブが残ったまま切り替えてデータを失うことを防ぐ判定を確かめる。
  export DOCKER_REDIS_OUTPUT=17
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" check-queues
  [ "$status" -eq 1 ]
  [[ "$output" == *"17"* ]]
}

@test "check-queues: Redis のパスワードは .env の REDIS_AUTH を使う" {
  # 認証付きの Redis に接続できる引数を渡していることを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" check-queues
  grep -q 'redis-cli .*redispass' "${STUB_LOG}"
}

@test "copy-objects: ops コンテナの rclone で旧 MinIO から SeaweedFS へ同期し、照合する" {
  # バケットを丸ごと同期してから、件数とサイズを片方向に照合することを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" copy-objects
  [ "$status" -eq 0 ]
  grep -q 'compose.* run --rm .*ops rclone sync legacy:langfuse s3:langfuse' "${STUB_LOG}"
  grep -q 'compose.* run --rm .*ops rclone check legacy:langfuse s3:langfuse --one-way' "${STUB_LOG}"
}

@test "copy-objects: 照合に失敗したら失敗する" {
  # コピー漏れがあれば次の手順へ進ませないことを確かめる。
  export DOCKER_FAIL_PATTERN="rclone check"
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" copy-objects
  [ "$status" -eq 1 ]
}

@test "--dry-run では rclone を実行しない" {
  # ドライランでデータを書き込まないことを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --dry-run copy-objects
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run]"* ]]
  [ "$(stub_calls 'rclone')" -eq 0 ]
}
