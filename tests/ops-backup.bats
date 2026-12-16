#!/usr/bin/env bats
# shellcheck disable=SC2016 # スタブの本体は、スタブを実行するときに展開する
# ops コンテナの日次バックアップ（ops/bin/backup.sh と ops/bin/lib.sh）のテスト。

load helpers

BACKUP_SCRIPT="${REPO_ROOT}/ops/bin/backup.sh"

setup() {
  common_setup
  export BACKUP_ROOT="${TEST_TMP}/backups"
  export BACKUP_KEEP=3
  export ENV_FILE="${TEST_TMP}/config.env"
  export S3_BUCKET=langfuse
  export CLICKHOUSE_URL=http://clickhouse:8123
  export CLICKHOUSE_USER=clickhouse
  export CLICKHOUSE_PASSWORD=chpass
  printf 'SALT=x\nLANGFUSE_VERSION=4.99.0\n' > "${ENV_FILE}"
  mkdir -p "${BACKUP_ROOT}/daily"

  # pg_dump: -f で指定されたファイルにダンプを書く。
  stub pg_dump '
out=""; prev=""
for a in "$@"; do [[ "$prev" == "-f" ]] && out="$a"; prev="$a"; done
[[ -n "${PG_DUMP_FAIL:-}" ]] && exit 1
echo PGDUMP > "$out"'
  # curl: ClickHouse の BACKUP 文を受けたら、指定のパスに zip を作る（ClickHouse 側の動作を模擬）。
  stub curl '
for a in "$@"; do
  if [[ "$a" == BACKUP* ]]; then
    rel="$(grep -o "daily/[^'"'"']*clickhouse.zip" <<<"$a")"
    echo CHZIP > "${BACKUP_ROOT}/${rel}"
  fi
done'
  # rclone sync <元> <先>: 先にファイルを1つ作る。
  stub rclone '
if [[ "$1" == "sync" ]]; then mkdir -p "$3"; echo obj > "$3/object"; fi'
}

teardown() {
  common_teardown
}

completed_backups() {
  find "${BACKUP_ROOT}/daily" -mindepth 1 -maxdepth 1 -type d ! -name '*.partial' | sort
}

@test "日次バックアップに PostgreSQL・ClickHouse・S3・.env がそろう" {
  # 1回の実行で、復元に必要な4種類がひとつのディレクトリにまとまることを確かめる。
  run "${BACKUP_SCRIPT}"
  [ "$status" -eq 0 ]
  dir="$(completed_backups | tail -1)"
  [ -s "${dir}/postgres.dump" ]
  [ -s "${dir}/clickhouse.zip" ]
  [ -f "${dir}/s3/object" ]
  [ -f "${dir}/.env" ]
  [ "$(stat -c '%a' "${dir}/.env")" = "600" ]
}

@test "ディレクトリ名は UTC の日時で、完了後は .partial が付かない" {
  # 取得途中と完了済みを名前で区別できることを確かめる。
  run "${BACKUP_SCRIPT}"
  [ "$status" -eq 0 ]
  name="$(basename "$(completed_backups | tail -1)")"
  [[ "$name" =~ ^[0-9]{8}T[0-9]{6}Z$ ]]
  [ -z "$(find "${BACKUP_ROOT}/daily" -name '*.partial')" ]
}

@test "ClickHouse にはバックアップ用ディスクへの BACKUP 文を送る" {
  # 止めずに取るため、ClickHouse 標準の BACKUP 文を使うことを確かめる。
  run "${BACKUP_SCRIPT}"
  [ "$status" -eq 0 ]
  grep -q "BACKUP DATABASE default TO Disk('backups', *'daily/.*\.partial/clickhouse.zip')" "${STUB_LOG}"
}

@test "成功したら最終成功時刻を記録する" {
  # 監視が鮮度を判定できるよう、エポック秒を last-success に書くことを確かめる。
  run "${BACKUP_SCRIPT}"
  [ "$status" -eq 0 ]
  [[ "$(cat "${BACKUP_ROOT}/last-success")" =~ ^[0-9]+$ ]]
}

@test "BACKUP_KEEP 世代だけ残し、古いものから消す" {
  # 世代数を超えた古いバックアップが自動で削除されることを確かめる。
  for d in 20260101T000000Z 20260102T000000Z 20260103T000000Z 20260104T000000Z; do
    mkdir -p "${BACKUP_ROOT}/daily/${d}"
  done
  run "${BACKUP_SCRIPT}"
  [ "$status" -eq 0 ]
  [ "$(completed_backups | wc -l)" -eq 3 ]
  [ ! -e "${BACKUP_ROOT}/daily/20260101T000000Z" ]
  [ ! -e "${BACKUP_ROOT}/daily/20260102T000000Z" ]
  [ -e "${BACKUP_ROOT}/daily/20260104T000000Z" ]
}

@test "途中で失敗したら途中のディレクトリを消し、古い世代も消さない" {
  # 失敗した回のせいで、手元にある正常なバックアップが減らないことを確かめる。
  for d in 20260101T000000Z 20260102T000000Z 20260103T000000Z; do
    mkdir -p "${BACKUP_ROOT}/daily/${d}"
  done
  echo 12345 > "${BACKUP_ROOT}/last-success"
  export PG_DUMP_FAIL=1
  run "${BACKUP_SCRIPT}"
  [ "$status" -ne 0 ]
  [ "$(stub_calls '^pg_dump')" -eq 1 ]
  [ -z "$(find "${BACKUP_ROOT}/daily" -name '*.partial')" ]
  [ "$(completed_backups | wc -l)" -eq 3 ]
  [ "$(cat "${BACKUP_ROOT}/last-success")" = "12345" ]
}

@test "前回の異常終了で残った .partial は次の実行で消す" {
  # 中断された取得途中のディレクトリが溜まり続けないことを確かめる。
  mkdir -p "${BACKUP_ROOT}/daily/20260101T000000Z.partial"
  run "${BACKUP_SCRIPT}"
  [ "$status" -eq 0 ]
  [ ! -e "${BACKUP_ROOT}/daily/20260101T000000Z.partial" ]
}

@test "backup_is_stale: 記録がなければ古いと判定する" {
  # 一度も成功していない状態をバックアップ切れとして扱うことを確かめる。
  source "${REPO_ROOT}/ops/bin/lib.sh"
  backup_is_stale "${TEST_TMP}/missing" 24 1000000
}

@test "backup_is_stale: 指定時間より新しければ古いと判定しない" {
  # 23時間前の成功はまだ有効と判定することを確かめる。
  source "${REPO_ROOT}/ops/bin/lib.sh"
  echo $((1000000 - 23 * 3600)) > "${TEST_TMP}/last"
  run backup_is_stale "${TEST_TMP}/last" 24 1000000
  [ "$status" -ne 0 ]
}

@test "backup_is_stale: 指定時間を過ぎていれば古いと判定する" {
  # 25時間前の成功は期限切れと判定することを確かめる。
  source "${REPO_ROOT}/ops/bin/lib.sh"
  echo $((1000000 - 25 * 3600)) > "${TEST_TMP}/last"
  backup_is_stale "${TEST_TMP}/last" 24 1000000
}
