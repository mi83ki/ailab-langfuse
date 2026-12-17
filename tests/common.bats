#!/usr/bin/env bats
# scripts/lib/common.sh の共通関数のテスト。

load helpers

setup() {
  common_setup
  # shellcheck source=../scripts/lib/common.sh
  source "${REPO_ROOT}/scripts/lib/common.sh"
}

teardown() {
  common_teardown
}

@test "version_lt: 小さいバージョンを小さいと判定する" {
  # パッチ・マイナー・メジャーのどの桁の差も数値として比較することを確かめる。
  version_lt 3.188.0 3.227.1
  version_lt 4.9.0 4.10.0
  version_lt 3.227.1 4.0.0
  version_lt 4.82.0 4.83.0
}

@test "version_lt: 等しいか大きいバージョンは小さいと判定しない" {
  # 等しい場合と逆順の場合に偽を返すことを確かめる。
  run version_lt 4.82.0 4.82.0
  [ "$status" -ne 0 ]
  run version_lt 4.10.0 4.9.0
  [ "$status" -ne 0 ]
}

@test "version_lt: 先頭の v は無視する" {
  # GitHub のタグ表記（v4.99.0）でも比較できることを確かめる。
  version_lt v4.82.0 4.99.0
}

@test "env_get: .env からキーの値を読む" {
  # 引用符で囲んだ値とコメント行が混ざっていても、指定したキーの値だけを返すことを確かめる。
  cat > "${TEST_TMP}/.env" <<'EOF'
# コメント
LANGFUSE_VERSION=3.188.0
QUOTED="a b c"
EOF
  run env_get "${TEST_TMP}/.env" LANGFUSE_VERSION
  [ "$status" -eq 0 ]
  [ "$output" = "3.188.0" ]
  run env_get "${TEST_TMP}/.env" QUOTED
  [ "$output" = "a b c" ]
}

@test "env_get: 存在しないキーは失敗する" {
  # 未定義のキーを読もうとしたら終了コードが0以外になることを確かめる。
  echo "A=1" > "${TEST_TMP}/.env"
  run env_get "${TEST_TMP}/.env" MISSING
  [ "$status" -ne 0 ]
}

@test "env_set: 既存のキーを書き換え、他の行は変えない" {
  # 対象のキーだけが新しい値になり、コメントや他のキーがそのまま残ることを確かめる。
  cat > "${TEST_TMP}/.env" <<'EOF'
# コメント
LANGFUSE_VERSION=3.188.0
OTHER=keep
EOF
  env_set "${TEST_TMP}/.env" LANGFUSE_VERSION 3.227.1
  run cat "${TEST_TMP}/.env"
  [ "${lines[0]}" = "# コメント" ]
  [ "${lines[1]}" = "LANGFUSE_VERSION=3.227.1" ]
  [ "${lines[2]}" = "OTHER=keep" ]
}

@test "env_set: 存在しないキーは末尾に追加する" {
  # 未定義のキーを設定すると末尾に1行追加されることを確かめる。
  echo "A=1" > "${TEST_TMP}/.env"
  env_set "${TEST_TMP}/.env" B 2
  run cat "${TEST_TMP}/.env"
  [ "${lines[0]}" = "A=1" ]
  [ "${lines[1]}" = "B=2" ]
}

@test "env_set: 書き換えてもファイルの権限を保つ" {
  # 秘密値を含む .env の権限（600）が書き換えで緩まないことを確かめる。
  echo "A=1" > "${TEST_TMP}/.env"
  chmod 600 "${TEST_TMP}/.env"
  env_set "${TEST_TMP}/.env" A 2
  [ "$(stat -c '%a' "${TEST_TMP}/.env")" = "600" ]
}

@test "volume_role: compose のボリューム名から役割を判定する" {
  # プロジェクト名の接頭辞が何であっても、末尾の名前から役割を返すことを確かめる。
  [ "$(volume_role langfuse_langfuse_postgres_data)" = "postgres" ]
  [ "$(volume_role my-proj_langfuse_clickhouse_data)" = "clickhouse" ]
  [ "$(volume_role x_langfuse_clickhouse_logs)" = "clickhouse-logs" ]
  [ "$(volume_role x_langfuse_minio_data)" = "minio" ]
  [ "$(volume_role x_langfuse_redis_data)" = "redis" ]
}

@test "volume_role: 関係ないボリュームは失敗する" {
  # Langfuse 以外のボリュームを誤って対象にしないことを確かめる。
  run volume_role some_other_volume
  [ "$status" -ne 0 ]
}

@test "run_cmd: DRY_RUN=1 ではコマンドを実行せず表示だけする" {
  # ドライランで副作用が起きず、実行予定のコマンドが出力されることを確かめる。
  stub docker
  DRY_RUN=1 run run_cmd docker compose down
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] docker compose down"* ]]
  [ "$(stub_calls 'docker')" -eq 0 ]
}

@test "run_cmd: 通常はコマンドを実行する" {
  # ドライランでなければ引数どおりにコマンドが呼ばれることを確かめる。
  stub docker
  DRY_RUN=0 run_cmd docker compose down
  [ "$(stub_calls 'docker compose down')" -eq 1 ]
}
