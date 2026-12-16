# shellcheck shell=bash
# scripts/ の各スクリプトが共通で使う関数。source して使う。

# ログを標準エラーへ出す。
log_info() { printf '[INFO] %s\n' "$*" >&2; }
log_warn() { printf '[WARN] %s\n' "$*" >&2; }
log_error() { printf '[ERROR] %s\n' "$*" >&2; }

# 致命的なエラーを出して終了する。
#   die <メッセージ> [終了コード（既定1）]
die() {
  log_error "$1"
  exit "${2:-1}"
}

# コマンドを実行する。DRY_RUN=1 のときは実行せず、内容を表示するだけ。
#   run_cmd <コマンド> [引数...]
run_cmd() {
  if [[ "${DRY_RUN:-0}" == "1" ]]; then
    printf '[dry-run] %s\n' "$*"
    return 0
  fi
  "$@"
}

# 必要なコマンドがそろっているか確かめる。
#   require_cmd <コマンド>...
require_cmd() {
  local cmd
  for cmd in "$@"; do
    command -v "${cmd}" > /dev/null 2>&1 || die "コマンドが見つかりません: ${cmd}"
  done
}

# バージョンを比較し、a < b なら真を返す。先頭の v は無視する。
#   version_lt <a> <b>
version_lt() {
  local a="${1#v}" b="${2#v}"
  [[ "${a}" == "${b}" ]] && return 1
  [[ "$(printf '%s\n%s\n' "${a}" "${b}" | sort -V | head -1)" == "${a}" ]]
}

# .env からキーの値を読む。値を囲む引用符は外す。キーがなければ偽を返す。
#   env_get <ファイル> <キー>
env_get() {
  local file="$1" key="$2" line value
  line="$(grep -E "^${key}=" "${file}")" || return 1
  line="${line##*$'\n'}"
  value="${line#*=}"
  value="${value%\"}"
  value="${value#\"}"
  printf '%s\n' "${value}"
}

# .env のキーに値を設定する。既存の行は置き換え、なければ末尾に足す。
# 一時ファイルに書いてから置き換え、元ファイルの権限を保つ。
#   env_set <ファイル> <キー> <値>
env_set() {
  local file="$1" key="$2" value="$3" tmp
  tmp="$(mktemp "${file}.XXXXXX")"
  chmod --reference="${file}" "${tmp}"
  if grep -qE "^${key}=" "${file}"; then
    awk -v k="${key}" -v v="${value}" '
      BEGIN { prefix = k "=" }
      index($0, prefix) == 1 { print prefix v; next }
      { print }
    ' "${file}" > "${tmp}"
  else
    cat "${file}" > "${tmp}"
    printf '%s=%s\n' "${key}" "${value}" >> "${tmp}"
  fi
  mv "${tmp}" "${file}"
}

# 旧ホストの compose ボリューム名から、データの役割を返す。
# 公式 compose のボリューム名（プロジェクト名_langfuse_xxx）の末尾で判定する。
#   volume_role <ボリューム名>
volume_role() {
  case "$1" in
    *_langfuse_postgres_data) echo postgres ;;
    *_langfuse_clickhouse_data) echo clickhouse ;;
    *_langfuse_clickhouse_logs) echo clickhouse-logs ;;
    *_langfuse_minio_data) echo minio ;;
    *_langfuse_redis_data) echo redis ;;
    *) return 1 ;;
  esac
}

# 現在時刻を UTC のタイムスタンプ（20261216T120000Z）で返す。
utc_stamp() {
  date -u +%Y%m%dT%H%M%SZ
}
