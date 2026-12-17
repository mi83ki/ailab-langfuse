#!/usr/bin/env bats
# scripts/old-host-export.sh（旧ホストで退避データを作るスクリプト）のテスト。

load helpers

SCRIPT="${REPO_ROOT}/scripts/old-host-export.sh"

setup() {
  common_setup
  docker_stub
  stub scp
  COMPOSE_DIR="${TEST_TMP}/Langfuse"
  mkdir -p "${COMPOSE_DIR}"
  echo "services: {}" > "${COMPOSE_DIR}/docker-compose.yml"
  printf 'POSTGRES_USER=postgres\nPOSTGRES_DB=postgres\nSALT=secret\n' > "${COMPOSE_DIR}/.env"
  OUT_DIR="${TEST_TMP}/out"
  export DOCKER_VOLUMES="langfuse_langfuse_postgres_data
langfuse_langfuse_clickhouse_data
langfuse_langfuse_clickhouse_logs
langfuse_langfuse_minio_data
langfuse_langfuse_redis_data
langfuse_unrelated_cache"
}

teardown() {
  common_teardown
}

@test "--compose-dir がなければ使い方を表示して終了コード2で終わる" {
  # 必須の引数が足りないときに、何もせず使い方を示すことを確かめる。
  run "${SCRIPT}"
  [ "$status" -eq 2 ]
  [[ "$output" == *"--compose-dir"* ]]
  [ "$(stub_calls 'docker')" -eq 0 ]
}

@test "--help で使い方を表示して終了コード0で終わる" {
  # ヘルプの表示が正常終了扱いになることを確かめる。
  run "${SCRIPT}" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--dest"* ]]
}

@test "compose ディレクトリに .env がなければ失敗する" {
  # 秘密値を引き継げない状態では退避を始めないことを確かめる。
  rm "${COMPOSE_DIR}/.env"
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --out "${OUT_DIR}"
  [ "$status" -eq 1 ]
  [[ "$output" == *".env"* ]]
}

@test "プロジェクト名の既定値は compose ディレクトリ名を小文字にしたもの" {
  # docker compose と同じ規則でプロジェクト名を決め、ボリュームの絞り込みに使うことを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --out "${OUT_DIR}"
  [ "$status" -eq 0 ]
  grep -q 'volume ls .*label=com.docker.compose.project=langfuse' "${STUB_LOG}"
}

@test "Langfuse のボリュームを役割名の tar にし、関係ないボリュームは含めない" {
  # 5つのボリュームがそれぞれ役割名の tar になり、無関係なボリュームは対象外になることを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --out "${OUT_DIR}"
  [ "$status" -eq 0 ]
  for role in postgres clickhouse clickhouse-logs minio redis; do
    [ -f "${OUT_DIR}/volumes/${role}.tar" ]
  done
  [ "$(stub_calls 'unrelated_cache')" -eq 0 ]
}

@test "停止する前に pg_dump を取り、停止してから tar を作る" {
  # 予備の論理バックアップは稼働中に取り、ボリュームの tar は停止後に作る順序を確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --out "${OUT_DIR}"
  [ "$status" -eq 0 ]
  [ -s "${OUT_DIR}/postgres.dump" ]
  dump_line="$(grep -n 'pg_dump' "${STUB_LOG}" | head -1 | cut -d: -f1)"
  stop_line="$(grep -n 'compose.* stop' "${STUB_LOG}" | head -1 | cut -d: -f1)"
  tar_line="$(grep -n 'docker run' "${STUB_LOG}" | head -1 | cut -d: -f1)"
  [ "$dump_line" -lt "$stop_line" ]
  [ "$stop_line" -lt "$tar_line" ]
}

@test "バージョンと設定を記録し、.env は権限600で保存する" {
  # 復元に必要な情報（イメージ、DB のバージョン、設定）が退避データに含まれることを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --out "${OUT_DIR}"
  [ "$status" -eq 0 ]
  [ -s "${OUT_DIR}/versions.txt" ]
  [ -f "${OUT_DIR}/config/.env" ]
  [ -f "${OUT_DIR}/config/docker-compose.yml" ]
  [ "$(stat -c '%a' "${OUT_DIR}/config/.env")" = "600" ]
}

@test "SHA256SUMS で退避データ全体を検証できる" {
  # 転送後の破損を検出できるよう、全ファイルのチェックサムが記録されることを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --out "${OUT_DIR}"
  [ "$status" -eq 0 ]
  cd "${OUT_DIR}"
  sha256sum -c SHA256SUMS
  grep -q 'volumes/postgres.tar' SHA256SUMS
  grep -q 'postgres.dump' SHA256SUMS
  grep -q 'config/.env' SHA256SUMS
}

@test "--dest を指定したときだけ scp で転送する" {
  # 転送先がなければ scp を呼ばず、あれば退避データのディレクトリを送ることを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --out "${OUT_DIR}"
  [ "$status" -eq 0 ]
  [ "$(stub_calls '^scp')" -eq 0 ]

  rm -rf "${OUT_DIR}"
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --out "${OUT_DIR}" --dest backup@evac:/data/langfuse
  [ "$status" -eq 0 ]
  grep -q "^scp .*${OUT_DIR}.* backup@evac:/data/langfuse" "${STUB_LOG}"
}

@test "--dry-run では停止・tar・転送を行わない" {
  # ドライランで旧ホストの Langfuse を止めたりファイルを作ったりしないことを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --out "${OUT_DIR}" --dest backup@evac:/data --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run]"* ]]
  [ "$(stub_calls 'compose.* stop')" -eq 0 ]
  [ "$(stub_calls 'docker run')" -eq 0 ]
  [ "$(stub_calls '^scp')" -eq 0 ]
}

@test "出力先が空でなければ上書きせずに失敗する" {
  # 以前の退避データを誤って上書きしないことを確かめる。
  mkdir -p "${OUT_DIR}"
  touch "${OUT_DIR}/existing"
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --out "${OUT_DIR}"
  [ "$status" -eq 1 ]
  [ "$(stub_calls 'compose.* stop')" -eq 0 ]
}
