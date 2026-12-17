#!/usr/bin/env bats
# shellcheck disable=SC2016 # スタブの本体は、スタブを実行するときに展開する
# scripts/check-upstream.sh（本家 docker-compose.yml の変更点を調べるスクリプト）のテスト。

load helpers

SCRIPT="${REPO_ROOT}/scripts/check-upstream.sh"

setup() {
  common_setup
  COMPOSE_DIR="${TEST_TMP}/compose"
  UPSTREAM="${TEST_TMP}/upstream"
  mkdir -p "${COMPOSE_DIR}/migration" "${UPSTREAM}"
  export UPSTREAM

  # 本家の 1.0.0 と 1.1.0 の compose。
  #   1.1.0 で増えた: NEW_UNUSED（こちらに未反映）、NEW_ADOPTED（こちらに反映済み）
  #   1.1.0 で消えた: OLD_USED（こちらで使用中）、OLD_UNUSED（こちらでは不使用）
  cat > "${UPSTREAM}/v1.0.0.yml" <<'EOY'
services:
  langfuse-web:
    image: docker.io/langfuse/langfuse:1
    environment:
      COMMON: ${COMMON:-x}
      OLD_USED: ${OLD_USED:-}
      OLD_UNUSED: ${OLD_UNUSED:-}
EOY
  cat > "${UPSTREAM}/v1.1.0.yml" <<'EOY'
services:
  langfuse-web:
    image: docker.io/langfuse/langfuse:1
    environment:
      COMMON: ${COMMON:-x}
      NEW_UNUSED: ${NEW_UNUSED:-}
      NEW_ADOPTED: ${NEW_ADOPTED:-}
EOY
  cat > "${COMPOSE_DIR}/docker-compose.yml" <<'EOY'
services:
  langfuse-web:
    environment:
      COMMON: ${COMMON:-x}
      OLD_USED: ${OLD_USED:-}
EOY
  cat > "${COMPOSE_DIR}/migration/legacy.override.yml" <<'EOY'
services:
  langfuse-web:
    environment:
      NEW_ADOPTED: ${NEW_ADOPTED:-}
EOY
  echo "1.0.0" > "${COMPOSE_DIR}/UPSTREAM_VERSION"

  # curl: 本家の compose は "$UPSTREAM/v<版>.yml" を、最新リリースの問い合わせには v1.1.0 を返す。
  stub curl '
url="${*: -1}"
case "$url" in
  */releases/latest) printf "{\n  \"tag_name\": \"v1.1.0\",\n  \"name\": \"v1.1.0\"\n}\n" ;;
  */docker-compose.yml)
    ver="$(printf "%s" "$url" | sed -E "s#.*/(v[^/]+)/docker-compose.yml#\\1#")"
    [[ -f "${UPSTREAM}/${ver}.yml" ]] || exit 22
    cat "${UPSTREAM}/${ver}.yml" ;;
  *) exit 22 ;;
esac'
}

# 出力のうち、見出しに $1 を含む節だけを取り出す（次の空行まで）。
section() {
  printf '%s\n' "$output" | sed -n "/== .*$1/,/^\$/p"
}

teardown() {
  common_teardown
}

@test "本家で増えた環境変数のうち、こちらに未反映のものだけを表示する" {
  # 反映済みの変数（上書きファイルにあるものを含む）は出さず、未反映のものだけを出すことを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 1.1.0
  [ "$status" -eq 0 ]
  added="$(section '増えた環境変数')"
  [[ "$added" == *"NEW_UNUSED"* ]]
  [[ "$added" != *"NEW_ADOPTED"* ]]
  [[ "$added" != *"COMMON"* ]]
}

@test "本家で消えた環境変数のうち、こちらで使っているものを表示する" {
  # 本家で名前が変わったり廃止されたりした変数を使い続けていることに気づけることを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 1.1.0
  [ "$status" -eq 0 ]
  removed="$(section '消えた環境変数')"
  [[ "$removed" == *"OLD_USED"* ]]
  [[ "$removed" != *"OLD_UNUSED"* ]]
}

@test "本家の compose の差分を表示する" {
  # 環境変数以外の変更（イメージや healthcheck など）も読めるように、差分そのものを出すことを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 1.1.0
  [ "$status" -eq 0 ]
  [[ "$output" == *"+      NEW_UNUSED"* ]]
  [[ "$output" == *"-      OLD_UNUSED"* ]]
}

@test "--from を省略すると UPSTREAM_VERSION の版と比べる" {
  # 前回取り込んだ版を基準にすることを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 1.1.0
  [ "$status" -eq 0 ]
  grep -q '/v1.0.0/docker-compose.yml' "${STUB_LOG}"
}

@test "--to を省略すると本家の最新リリースと比べる" {
  # 最新リリースを調べて比べる先にすることを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}"
  [ "$status" -eq 0 ]
  grep -q 'releases/latest' "${STUB_LOG}"
  grep -q '/v1.1.0/docker-compose.yml' "${STUB_LOG}"
}

@test "--record を付けたときだけ UPSTREAM_VERSION を更新する" {
  # 調べただけでは基準の版を変えず、取り込みを終えたときに記録できることを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 1.1.0
  [ "$(cat "${COMPOSE_DIR}/UPSTREAM_VERSION")" = "1.0.0" ]
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 1.1.0 --record
  [ "$status" -eq 0 ]
  [ "$(cat "${COMPOSE_DIR}/UPSTREAM_VERSION")" = "1.1.0" ]
}

@test "本家の compose を取得できなければ失敗する" {
  # 存在しない版などで、何も比べずに成功したように見えないことを確かめる。
  run "${SCRIPT}" --compose-dir "${COMPOSE_DIR}" --to 9.9.9
  [ "$status" -ne 0 ]
  [ "$(cat "${COMPOSE_DIR}/UPSTREAM_VERSION")" = "1.0.0" ]
}
