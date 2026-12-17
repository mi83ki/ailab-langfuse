#!/usr/bin/env bats
# scripts/status.sh（状態をまとめて表示するスクリプト）のテスト。

load helpers

SCRIPT="${REPO_ROOT}/scripts/status.sh"

setup() {
  common_setup
  docker_stub
  export COMPOSE_DIR="${TEST_TMP}/compose"
  mkdir -p "${COMPOSE_DIR}" "${TEST_TMP}/srv/langfuse" "${TEST_TMP}/srv/langfuse-backup"
  cat > "${COMPOSE_DIR}/.env.example" <<EOV
LANGFUSE_VERSION=4.99.0
CLICKHOUSE_IMAGE=docker.io/clickhouse/clickhouse-server:26.3.62.3
POSTGRES_IMAGE=docker.io/library/postgres:17.12-trixie
VALKEY_IMAGE=docker.io/valkey/valkey:8.1.13
SEAWEEDFS_IMAGE=docker.io/chrislusf/seaweedfs:4.23
EOV
  cp "${COMPOSE_DIR}/.env.example" "${COMPOSE_DIR}/.env"
  cat >> "${COMPOSE_DIR}/.env" <<EOV
LANGFUSE_DATA_DIR=${TEST_TMP}/srv/langfuse
LANGFUSE_BACKUP_DIR=${TEST_TMP}/srv/langfuse-backup
EOV
}

teardown() {
  common_teardown
}

@test ".env と .env.example の版が同じなら、ずれを警告しない" {
  # リポジトリで管理している版のとおりに動いているときは静かなことを確かめる。
  run "${SCRIPT}"
  [ "$status" -eq 0 ]
  [[ "$output" != *"異なります"* ]]
}

@test ".env の版が .env.example と違えば、どの項目がずれているかを表示する" {
  # 新ホストで上げた版をリポジトリへ反映し忘れたことに気づけることを確かめる。
  sed -i 's/^LANGFUSE_VERSION=.*/LANGFUSE_VERSION=5.0.0/' "${COMPOSE_DIR}/.env"
  run "${SCRIPT}"
  [ "$status" -eq 0 ]
  [[ "$output" == *"異なります"* ]]
  [[ "$output" == *"LANGFUSE_VERSION"*"5.0.0"*"4.99.0"* ]]
  [ "$(printf '%s\n' "$output" | grep -c '異なります')" -eq 1 ]
}
