#!/usr/bin/env bash
# 日次バックアップを1回取る（Langfuse を止めずに取る）。
#
# <BACKUP_ROOT>/daily/<UTC日時>/ に次の4つを置き、BACKUP_KEEP 世代だけ残す。
#   postgres.dump   pg_dump（custom 形式）
#   clickhouse.zip  ClickHouse の BACKUP 文（バックアップ用ディスク backups へ）
#   s3/             rclone で複製した S3 バケット
#   .env            設定と秘密値（ENCRYPTION_KEY を失うと LLM 接続情報が読めなくなるため）
# 取得中は <日時>.partial という名前で作り、すべて成功したら名前から .partial を外す。
set -euo pipefail

# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BACKUP_ROOT="${BACKUP_ROOT:-/backups}"
BACKUP_KEEP="${BACKUP_KEEP:-3}"
ENV_FILE="${ENV_FILE:-/config/.env}"
S3_BUCKET="${S3_BUCKET:-langfuse}"
CLICKHOUSE_URL="${CLICKHOUSE_URL:-http://clickhouse:8123}"
CLICKHOUSE_BACKUP_DISK="${CLICKHOUSE_BACKUP_DISK:-backups}"
# ClickHouse コンテナのグループ ID。RESTORE のとき ClickHouse が clickhouse.zip を読めるようにする
CLICKHOUSE_GID="${CLICKHOUSE_GID:-101}"

daily_dir="${BACKUP_ROOT}/daily"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
partial="${daily_dir}/${stamp}.partial"
final="${daily_dir}/${stamp}"

cleanup_on_error() {
  local rc=$?
  rm -rf "${partial}"
  ops_log error backup_failed "日次バックアップに失敗しました（終了コード ${rc}）"
  exit "${rc}"
}

mkdir -p "${daily_dir}"
# 前回の異常終了で残った取得途中のディレクトリを消す。
find "${daily_dir}" -mindepth 1 -maxdepth 1 -type d -name '*.partial' -exec rm -rf {} +

trap cleanup_on_error ERR
ops_log info backup_started "${final}"
# ClickHouse（UID 101）が clickhouse.zip を書き込めるようにする。親ディレクトリは root 専用。
install -d -m 0777 "${partial}"

# PostgreSQL
pg_dump -Fc -f "${partial}/postgres.dump"
chmod 600 "${partial}/postgres.dump"

# ClickHouse（ClickHouse 側から見たパスは、バックアップ用ディスクからの相対パス）
printf 'user = "%s:%s"\n' "${CLICKHOUSE_USER:-clickhouse}" "${CLICKHOUSE_PASSWORD:-}" \
  | curl -fsS -K - --max-time 3600 \
    --data-binary "BACKUP DATABASE default TO Disk('${CLICKHOUSE_BACKUP_DISK}', 'daily/${stamp}.partial/clickhouse.zip')" \
    "${CLICKHOUSE_URL}/" > /dev/null

# S3。リモートは BACKUP_S3_REMOTE（既定 s3 = SeaweedFS）。部品置き換え前は legacy（旧 MinIO）。
rclone sync "${BACKUP_S3_REMOTE:-s3}:${S3_BUCKET}" "${partial}/s3" --stats-one-line --stats 0

# 設定
if [[ -f "${ENV_FILE}" ]]; then
  install -m 600 "${ENV_FILE}" "${partial}/.env"
else
  ops_log warn env_missing "${ENV_FILE} がないため .env を保存しません"
fi

# 完了後は root と ClickHouse のグループだけが読めるようにする（.env と postgres.dump は root のみ）。
chmod 0750 "${partial}"
if [[ "${EUID}" -eq 0 ]]; then
  chgrp "${CLICKHOUSE_GID}" "${partial}"
fi
(cd "${partial}" && sha256sum postgres.dump clickhouse.zip > SHA256SUMS)
mv "${partial}" "${final}"
trap - ERR
date +%s > "${BACKUP_ROOT}/last-success"
ops_log info backup_succeeded "${final}"

# 世代管理: 完了済みのものを新しい順に BACKUP_KEEP 個だけ残す。
find "${daily_dir}" -mindepth 1 -maxdepth 1 -type d -regextype posix-extended \
  -regex '.*/[0-9]{8}T[0-9]{6}Z' -printf '%f\n' \
  | sort -r | tail -n "+$((BACKUP_KEEP + 1))" \
  | while read -r old; do
    rm -rf "${daily_dir:?}/${old}"
    ops_log info backup_pruned "${daily_dir}/${old}"
  done
