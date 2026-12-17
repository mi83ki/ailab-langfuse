#!/usr/bin/env bats
# scripts/restore-volumes.sh（退避データを新ホストのデータディレクトリへ展開するスクリプト）のテスト。

load helpers

SCRIPT="${REPO_ROOT}/scripts/restore-volumes.sh"

setup() {
  common_setup
  EVAC="${TEST_TMP}/evac"
  DATA="${TEST_TMP}/srv/langfuse"
  mkdir -p "${EVAC}/volumes" "${EVAC}/config"
  # 役割ごとに中身の分かる小さな tar を作る（旧ホストの tar と同じく "." を根にする）。
  for role in postgres clickhouse clickhouse-logs minio redis; do
    src="${TEST_TMP}/src-${role}"
    mkdir -p "${src}/sub"
    echo "${role}-data" > "${src}/sub/file"
    tar -C "${src}" -cf "${EVAC}/volumes/${role}.tar" .
  done
  echo "PGDUMP" > "${EVAC}/postgres.dump"
  echo "SALT=x" > "${EVAC}/config/.env"
  (cd "${EVAC}" && sha256sum volumes/*.tar postgres.dump config/.env > SHA256SUMS)
}

teardown() {
  common_teardown
}

@test "--from がなければ使い方を表示して終了コード2で終わる" {
  # 展開元を指定しないと何もしないことを確かめる。
  run "${SCRIPT}" --data-dir "${DATA}"
  [ "$status" -eq 2 ]
  [[ "$output" == *"--from"* ]]
}

@test "退避データを役割ごとのディレクトリに展開する" {
  # 各 tar が データディレクトリ/<役割>/ の下に元の構造のまま展開されることを確かめる。
  run "${SCRIPT}" --from "${EVAC}" --data-dir "${DATA}"
  [ "$status" -eq 0 ]
  [ "$(cat "${DATA}/postgres/sub/file")" = "postgres-data" ]
  [ "$(cat "${DATA}/clickhouse/sub/file")" = "clickhouse-data" ]
  [ "$(cat "${DATA}/minio/sub/file")" = "minio-data" ]
  [ "$(cat "${DATA}/redis/sub/file")" = "redis-data" ]
}

@test "ClickHouse のログは展開しない" {
  # 復元に不要なログのボリュームは展開の対象から外すことを確かめる。
  run "${SCRIPT}" --from "${EVAC}" --data-dir "${DATA}"
  [ "$status" -eq 0 ]
  [ ! -e "${DATA}/clickhouse-logs" ]
}

@test "チェックサムが合わなければ何も展開せずに失敗する" {
  # 転送中に壊れた退避データを展開しないことを確かめる。
  echo "corrupted" >> "${EVAC}/volumes/minio.tar"
  run "${SCRIPT}" --from "${EVAC}" --data-dir "${DATA}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"SHA256"* ]]
  [ ! -e "${DATA}/postgres" ]
}

@test "SHA256SUMS がなければ失敗する" {
  # 検証できない退避データは展開しないことを確かめる。
  rm "${EVAC}/SHA256SUMS"
  run "${SCRIPT}" --from "${EVAC}" --data-dir "${DATA}"
  [ "$status" -eq 1 ]
  [ ! -e "${DATA}/postgres" ]
}

@test "展開先が空でなければ --force なしでは失敗する" {
  # 新ホストの既存データを誤って上書きしないことを確かめる。
  mkdir -p "${DATA}/postgres"
  echo "live" > "${DATA}/postgres/keep"
  run "${SCRIPT}" --from "${EVAC}" --data-dir "${DATA}"
  [ "$status" -eq 1 ]
  [ "$(cat "${DATA}/postgres/keep")" = "live" ]
}

@test "--force なら空でない展開先を置き換える" {
  # 明示した場合だけ、既存の内容を消してから展開することを確かめる。
  mkdir -p "${DATA}/postgres"
  echo "old" > "${DATA}/postgres/stale"
  run "${SCRIPT}" --from "${EVAC}" --data-dir "${DATA}" --force
  [ "$status" -eq 0 ]
  [ ! -e "${DATA}/postgres/stale" ]
  [ "$(cat "${DATA}/postgres/sub/file")" = "postgres-data" ]
}

@test "--dry-run では何も展開しない" {
  # ドライランでデータディレクトリを作らないことを確かめる。
  run "${SCRIPT}" --from "${EVAC}" --data-dir "${DATA}" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run]"* ]]
  [ ! -e "${DATA}/postgres" ]
}
