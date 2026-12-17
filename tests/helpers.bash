# テスト共通の準備。各テストは一時ディレクトリの中で動き、外部コマンドはスタブに差し替える。

REPO_ROOT="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"
export REPO_ROOT

common_setup() {
  TEST_TMP="$(mktemp -d "${BATS_TMPDIR:-/tmp}/lf-test.XXXXXX")"
  STUB_DIR="${TEST_TMP}/stubs"
  STUB_LOG="${TEST_TMP}/stub.log"
  mkdir -p "${STUB_DIR}"
  : > "${STUB_LOG}"
  export TEST_TMP STUB_DIR STUB_LOG
  export PATH="${STUB_DIR}:${PATH}"
}

common_teardown() {
  rm -rf "${TEST_TMP}"
}

# stub <コマンド名> [本体]
# 呼び出しを "$STUB_LOG" に1行で記録してから本体を実行するスタブを作る。
# 本体を省略すると、何もせず終了コード0を返す。
stub() {
  local name="$1"
  local body="${2:-exit 0}"
  cat > "${STUB_DIR}/${name}" <<STUB
#!/usr/bin/env bash
printf '%s\n' "${name} \$*" >> "${STUB_LOG}"
${body}
STUB
  chmod +x "${STUB_DIR}/${name}"
}

# スタブが記録した呼び出しのうち、パターンに一致するものの数を返す。
stub_calls() {
  grep -c -- "$1" "${STUB_LOG}" || true
}

# docker のスタブを作る。サブコマンドごとの応答は環境変数で変えられる。
#   DOCKER_VOLUMES            : "docker volume ls" が返すボリューム名（改行区切り）
#   DOCKER_PSQL_OUTPUT        : "compose exec ... psql" の出力
#   DOCKER_CH_VERSION         : "compose exec ... clickhouse-client" の出力
#   DOCKER_REDIS_OUTPUT       : "compose exec ... redis-cli" の出力
#   DOCKER_PG_SERVER_VERSION_NUM : "compose exec ... psql" で server_version_num を問い合わせたときの出力（既定 170004）
#   DOCKER_PG_IMAGE_VERSION   : "docker run ... --version" の出力（イメージに入っている PostgreSQL の版）
#   DOCKER_FAIL_PATTERN       : 引数がこのパターンに一致したら終了コード1を返す
# "docker ... pull" では、取得に使われる版の環境変数を "pull-env ..." として記録する。
# "docker run" では、-v ホスト:コンテナ のマウント先を指す引数があれば、
# 対応するホスト側のファイルを作る（tar の出力を模擬する）。
docker_stub() {
  # shellcheck disable=SC2016 # スタブの本体はスタブ実行時に展開する
  stub docker '
args="$*"
if [[ "$args" == *" pull"* ]]; then
  printf "pull-env LANGFUSE_VERSION=%s CLICKHOUSE_IMAGE=%s POSTGRES_IMAGE=%s\n" \
    "${LANGFUSE_VERSION:-}" "${CLICKHOUSE_IMAGE:-}" "${POSTGRES_IMAGE:-}" >> "${STUB_LOG}"
fi
if [[ -n "${DOCKER_FAIL_PATTERN:-}" && "$args" == *${DOCKER_FAIL_PATTERN}* ]]; then
  exit 1
fi
case "$args" in
  "volume ls"*) printf "%s\n" "${DOCKER_VOLUMES:-}" ;;
  *"exec"*"psql"*"server_version_num"*) printf "%s\n" "${DOCKER_PG_SERVER_VERSION_NUM:-170004}" ;;
  "run "*"--version"*) printf "%s\n" "${DOCKER_PG_IMAGE_VERSION:-postgres (PostgreSQL) 17.12 (Debian 17.12-1.pgdg13+1)}" ;;
  *"exec"*"psql"*) printf "%s\n" "${DOCKER_PSQL_OUTPUT:-0}" ;;
  *"exec"*"pg_dump"*) printf "PGDUMP\n" ;;
  *"exec"*"clickhouse-client"*) printf "%s\n" "${DOCKER_CH_VERSION:-26.3.62.3}" ;;
  *"exec"*"redis-cli"*) printf "%s\n" "${DOCKER_REDIS_OUTPUT:-0}" ;;
  *"image inspect"*) printf "docker.io/example@sha256:0000\n" ;;
  "run "*)
    declare -A mounts=()
    prev=""
    for a in "$@"; do
      if [[ "$prev" == "-v" ]]; then
        host="${a%%:*}"; rest="${a#*:}"; ctr="${rest%%:*}"
        mounts["$ctr"]="$host"
      fi
      prev="$a"
    done
    for a in "$@"; do
      for ctr in "${!mounts[@]}"; do
        if [[ "$a" == "$ctr/"* && "$a" != "$ctr/" ]]; then
          host_path="${mounts[$ctr]}${a#"$ctr"}"
          mkdir -p "$(dirname "$host_path")"
          echo "stub-content $a" > "$host_path"
        fi
      done
    done
    ;;
esac
exit 0
'
}
