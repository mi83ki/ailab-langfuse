#!/usr/bin/env bats
# scripts/upgrade.sh（アップグレード前バックアップを取ってからバージョンを上げるスクリプト）のテスト。

load helpers

SCRIPT="${REPO_ROOT}/scripts/upgrade.sh"

setup() {
  common_setup
  docker_stub
  COMPOSE_DIR="${TEST_TMP}/compose"
  DATA="${TEST_TMP}/srv/langfuse"
  BACKUP="${TEST_TMP}/srv/langfuse-backup"
  mkdir -p "${COMPOSE_DIR}" "${DATA}/postgres"
  echo "services: {}" > "${COMPOSE_DIR}/docker-compose.yml"
  cat > "${COMPOSE_DIR}/.env" <<EOF
LANGFUSE_VERSION=3.227.1
CLICKHOUSE_IMAGE=docker.io/clickhouse/clickhouse-server:26.3.62.3
LANGFUSE_DATA_DIR=${DATA}
LANGFUSE_BACKUP_DIR=${BACKUP}
POSTGRES_USER=postgres
POSTGRES_DB=postgres
EOF
  chmod 600 "${COMPOSE_DIR}/.env"
}

teardown() {
  common_teardown
}

env_value() {
  grep "^$1=" "${COMPOSE_DIR}/.env" | cut -d= -f2-
}

@test "引数がなければ使い方を表示して終了コード2で終わる" {
  # 上げる先を指定しなければ何もしないことを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}"
  [ "$status" -eq 2 ]
  [[ "$output" == *"--to"* ]]
  [ "$(stub_calls 'docker')" -eq 0 ]
}

@test "ダウングレードは拒否する" {
  # 現在より古いバージョンを指定したら、止めずに失敗することを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 3.188.0
  [ "$status" -eq 1 ]
  [ "$(stub_calls 'compose.* stop')" -eq 0 ]
  [ "$(env_value LANGFUSE_VERSION)" = "3.227.1" ]
}

@test "v3 から v4 へ上げるとき、未完了のバックグラウンドマイグレーションがあれば中止する" {
  # 未完了の行が v4 のマイグレーションで消えるのを防ぐため、事前確認で止まることを確かめる。
  export DOCKER_PSQL_OUTPUT=2
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 4.82.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"background_migrations"* ]]
  [ "$(stub_calls 'compose.* stop')" -eq 0 ]
}

@test "v3 から v4 へ上げるとき、ClickHouse が 25.12 未満なら中止する" {
  # v4 の前提条件を満たさない ClickHouse のままでは上げないことを確かめる。
  export DOCKER_CH_VERSION=25.3.1.1
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 4.82.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"25.12"* ]]
  [ "$(stub_calls 'compose.* stop')" -eq 0 ]
}

@test "4.82.0 以下から 4.83.0 以上へは確認フラグなしでは上げない" {
  # v3 へ戻せなくなる境界を、明示的な同意なしに越えないことを確かめる。
  sed -i 's/^LANGFUSE_VERSION=.*/LANGFUSE_VERSION=4.82.0/' "${COMPOSE_DIR}/.env"
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 4.99.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"4.82.0"* ]]
  [ "$(env_value LANGFUSE_VERSION)" = "4.82.0" ]
}

@test "確認フラグがあれば 4.83.0 の境界を越えられる" {
  # --allow-v3-incompatible を付けたときだけ境界を越えて更新することを確かめる。
  sed -i 's/^LANGFUSE_VERSION=.*/LANGFUSE_VERSION=4.82.0/' "${COMPOSE_DIR}/.env"
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 4.99.0 --allow-v3-incompatible
  [ "$status" -eq 0 ]
  [ "$(env_value LANGFUSE_VERSION)" = "4.99.0" ]
}

@test "停止 → アップグレード前バックアップ → .env 更新 → pull → 起動 の順に進む" {
  # バックアップを取り終えてから新しいバージョンを起動する順序を確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 4.82.0
  [ "$status" -eq 0 ]
  stop_line="$(grep -n 'compose.* stop' "${STUB_LOG}" | head -1 | cut -d: -f1)"
  tar_line="$(grep -n 'docker run' "${STUB_LOG}" | head -1 | cut -d: -f1)"
  pull_line="$(grep -n 'compose.* pull' "${STUB_LOG}" | head -1 | cut -d: -f1)"
  up_line="$(grep -n 'compose.* up -d' "${STUB_LOG}" | head -1 | cut -d: -f1)"
  [ "$stop_line" -lt "$tar_line" ]
  [ "$tar_line" -lt "$pull_line" ]
  [ "$pull_line" -lt "$up_line" ]
  [ "$(env_value LANGFUSE_VERSION)" = "4.82.0" ]
}

@test "アップグレード前バックアップにデータ・.env・チェックサムが残る" {
  # 戻すために必要なもの一式が、バージョンの分かる名前のディレクトリに保存されることを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 4.82.0
  [ "$status" -eq 0 ]
  dir="$(find "${BACKUP}/pre-upgrade" -mindepth 1 -maxdepth 1 -type d -name '*3.227.1_to_4.82.0')"
  [ -n "$dir" ]
  [ -f "${dir}/data.tar" ]
  [ -f "${dir}/.env" ]
  grep -q '^LANGFUSE_VERSION=3.227.1' "${dir}/.env"
  (cd "${dir}" && sha256sum -c SHA256SUMS)
}

@test "--clickhouse-image では ClickHouse のイメージだけを更新する" {
  # ClickHouse を先に上げる手順で、Langfuse のバージョンは変えないことを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --clickhouse-image docker.io/clickhouse/clickhouse-server:26.8.1.1
  [ "$status" -eq 0 ]
  [ "$(env_value CLICKHOUSE_IMAGE)" = "docker.io/clickhouse/clickhouse-server:26.8.1.1" ]
  [ "$(env_value LANGFUSE_VERSION)" = "3.227.1" ]
  [ "$(stub_calls 'docker run')" -eq 1 ]
}

@test "--dry-run では止めず、.env も変えない" {
  # ドライランで実行予定だけを表示することを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 4.82.0 --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run]"* ]]
  [ "$(stub_calls 'compose.* stop')" -eq 0 ]
  [ "$(stub_calls 'docker run')" -eq 0 ]
  [ "$(env_value LANGFUSE_VERSION)" = "3.227.1" ]
}

@test "バックアップに失敗したら .env を変えずに元のバージョンで起動し直す" {
  # バックアップが取れないまま新しいバージョンにしないことを確かめる。
  export DOCKER_FAIL_PATTERN="run --rm"
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 4.82.0
  [ "$status" -ne 0 ]
  [ "$(env_value LANGFUSE_VERSION)" = "3.227.1" ]
  [ "$(stub_calls 'compose.* pull')" -eq 0 ]
  [ "$(stub_calls 'compose.* up -d')" -eq 1 ]
}

@test "--postgres-image では同じメジャーバージョンのイメージに切り替え、事前にバックアップを取る" {
  # 移設時の旧ホストのイメージから固定タグへ切り替えるとき、Langfuse のバージョンは変えずにバックアップを残すことを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --postgres-image docker.io/library/postgres:17.12-trixie
  [ "$status" -eq 0 ]
  [ "$(env_value POSTGRES_IMAGE)" = "docker.io/library/postgres:17.12-trixie" ]
  [ "$(env_value LANGFUSE_VERSION)" = "3.227.1" ]
  dir="$(find "${BACKUP}/pre-upgrade" -mindepth 1 -maxdepth 1 -type d -name '*postgres*')"
  [ -n "$dir" ]
  [ -f "${dir}/data.tar" ]
  [ "$(stub_calls 'compose.* up -d')" -eq 1 ]
}

@test "--postgres-image でメジャーバージョンが変わるイメージは拒否する" {
  # データの形式が変わるメジャーアップグレードを、イメージの差し替えだけで行わないことを確かめる。
  export DOCKER_PG_SERVER_VERSION_NUM=160004
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --postgres-image docker.io/library/postgres:17.12-trixie
  [ "$status" -eq 1 ]
  [[ "$output" == *"メジャー"* ]]
  [ "$(stub_calls 'compose.* stop')" -eq 0 ]
  [ -z "$(env_value POSTGRES_IMAGE)" ]
}

@test "--postgres-image で切り替えた後、照合順序のずれがあれば対処方法を警告する" {
  # OS の glibc が変わって照合順序の版がずれたデータベースを知らせることを確かめる。
  export DOCKER_PSQL_OUTPUT=1
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --postgres-image docker.io/library/postgres:17.12-trixie
  [ "$status" -eq 0 ]
  [[ "$output" == *"REFRESH COLLATION VERSION"* ]]
}

@test "--to と --postgres-image は同時に指定できない" {
  # 一度に1つの部品だけを上げることを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 4.82.0 --postgres-image docker.io/library/postgres:17.12-trixie
  [ "$status" -eq 2 ]
  [ "$(stub_calls 'docker')" -eq 0 ]
}
