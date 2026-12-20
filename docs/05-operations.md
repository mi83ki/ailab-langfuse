# 05. 本番運用

新ホスト（`/opt/langfuse`、データは `/srv/langfuse`、バックアップは `/srv/langfuse-backup`）での日常運用の手順。

## ホスト管理者の交代と作業の開始

ホスト管理者は個人で SSH ログインし、`sudo -iu deploy` で切り替える。以下のホスト上の操作は特記がなければ
`deploy` で行い、終わったら `exit` で個人に戻る。更新・復元は開始と完了を連絡し、同時に実行しない。

- 追加時は個人の SSH・sudo 権限と GitHub のリポジトリ読み取り権限を確認する。本人の PAT で下記の取得確認を行う。
- 離任時は個人のホスト・GitHub へのアクセスを担当範囲に応じて解除し、残ったセッションも確認する。共用の `deploy` は削除しない。
- Langfuse 画面の組織メンバーの招待・削除は別に行う。

取得確認は `deploy` で実行する。最初に clone した人と違っても、作業者自身の GitHub ユーザー名と
個人 PAT を入力する。[初期設定](02-restore.md)と同様、PAT はプロンプトだけに入力する。

```bash
git -C /opt/langfuse -c credential.helper= ls-remote --exit-code origin HEAD
```

## 状態を見る

```bash
/opt/langfuse/scripts/status.sh
```

コンテナの状態、バージョン、最後の日次バックアップ、アップグレード前バックアップ、ディスク使用率、
直近の監視結果をまとめて表示する。日次バックアップの記録が読めない場合は、個人のシェルで
`sudo cat /srv/langfuse-backup/last-success` を確認する。

## 日次バックアップ

`ops` コンテナが1時間ごとに起き、**最後の成功から24時間以上たっていれば**日次バックアップを取る。
PC を止めていた時間があっても、起動後最初の周回で取り直す（[ADR 0004](adr/0004-local-only-backups.md)）。

```
/srv/langfuse-backup/
├── daily/<UTC日時>/        # 日次バックアップ（BACKUP_KEEP=3 世代。古いものから自動で消える）
│   ├── postgres.dump       #   pg_dump（custom 形式）
│   ├── clickhouse.zip      #   ClickHouse の BACKUP 文で取ったもの
│   ├── s3/                 #   SeaweedFS のバケットの複製
│   ├── .env                #   設定と秘密値
│   └── SHA256SUMS
├── pre-upgrade/            # アップグレード前バックアップ（自動では消えない）
├── last-success            # 最後に成功した時刻（エポック秒）
└── state/                  # 監視の状態
```

今すぐ1回取る場合は、次のコマンドを実行する。

```bash
cd /opt/langfuse/compose
docker compose exec ops /opt/ops/bin/backup.sh
```

### 別のマシンへ手動でコピーする

日次バックアップは新ホストの中にしかないので、ディスクが故障すると失われる。
退避ホストなどの別のマシンが使えるときは、最新のものを手動でコピーしておく。
この転送は個人のシェルで実行する。

```bash
latest=$(sudo ls /srv/langfuse-backup/daily | grep -E '^[0-9]{8}T[0-9]{6}Z$' | sort | tail -1)
# latest が空なら中止する
sudo tar -C /srv/langfuse-backup/daily -cf - "$latest" | ssh <ユーザー>@<別のマシン> "cat > langfuse-$latest.tar"
```

### 日次バックアップから戻す

`deploy` で作業する。日次バックアップは ops コンテナにマウントされた `/backups` から読む。
権限を変更する必要はない。チェックサムを確認し、失敗したら停止せずに原因を調べる。

```bash
cd /opt/langfuse/compose
set -a; . ./.env; set +a
TS=<戻したい日時>                         # 例: 20261220T030000Z
B=/backups/daily/$TS
docker compose run --rm --no-deps ops sh -c 'cd "$1" && sha256sum -c SHA256SUMS' sh "$B"
```

確認が済んだら同じシェルで Langfuse を止め、PostgreSQL、ClickHouse、S3 の順に戻す。各段階で失敗したら中断する。

```bash
docker compose stop langfuse-web langfuse-worker ops

# PostgreSQL
docker compose run --rm --no-deps ops pg_restore --clean --if-exists --no-owner \
  -h postgres -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$B/postgres.dump"

# ClickHouse（default データベースを空にしてから戻す）
CH="docker compose exec -T clickhouse clickhouse-client --user $CLICKHOUSE_USER --password $CLICKHOUSE_PASSWORD --database system"
$CH --query "DROP DATABASE default SYNC"
$CH --query "CREATE DATABASE default"
$CH --query "RESTORE DATABASE default FROM Disk('backups', 'daily/$TS/clickhouse.zip')"

# S3
docker compose run --rm --no-deps ops rclone sync "/backups/daily/$TS/s3" "s3:$S3_BUCKET"

docker compose up -d --wait
```

`.env` は、バックアップの中の `.env` と比べて、秘密値（`SALT`、`ENCRYPTION_KEY` など）が同じであることを確かめる。

## 監視と通知

`ops` コンテナが1時間ごとに次の項目を確かめ、結果を JSON で `docker compose logs ops` に出す。

| 項目 | 異常と判定する条件 |
|---|---|
| langfuse-web、langfuse-worker、ClickHouse、SeaweedFS | health エンドポイントが応答しない |
| ディスク | `/srv/langfuse` か `/srv/langfuse-backup` の使用率が `DISK_WARN_PERCENT`（80%）を超えた |
| バックアップ | 最後の成功から `BACKUP_ALERT_HOURS`（30時間）を過ぎた |

`.env` の `NOTIFY_WEBHOOK_URL` に Slack や Discord の Incoming Webhook URL を設定すると、
**異常の組み合わせが変わったとき（発生と回復）だけ**通知する。空なら通知しない。
変えたら `docker compose up -d ops` で反映する。

## バージョンを更新する

Langfuse を上げるときは、まずこのリポジトリで変更を用意して PR にし、マージしてから新ホストで実行する。

### リポジトリで用意する（作業マシンで）

1. 本家の compose が、前回取り込んだ版（`compose/UPSTREAM_VERSION`）からどう変わったかを調べる

   ```bash
   scripts/check-upstream.sh                 # 本家の最新リリースと比べる
   scripts/check-upstream.sh --to 5.1.0      # 版を指定して比べる
   ```

   次の3つが表示される。
   - 本家で**増えた**環境変数のうち、こちらにないもの
   - 本家で**消えた**環境変数のうち、こちらでまだ使っているもの
   - 本家の compose の差分

   こちらの compose は本家を書き直したもの（Valkey、SeaweedFS、bind mount など）なので、差分をそのままマージすることはできない。
   必要な変更だけを `compose/docker-compose.yml` と `.env.example` に反映する。

   - 増えた環境変数：使う機能に関係するものだけ加える。本家で `${X:-}` の形で任意に渡しているだけのもの（AI ゲートウェイなど）は、使わなければ加えなくてよい
   - 消えた環境変数：名前が変わったのか廃止されたのかを、リリースノートで確かめる
   - イメージの版（ClickHouse など）や healthcheck の変更：差分を読んで判断する

2. Langfuse のリリースノート（<https://github.com/langfuse/langfuse/releases>）で、上げる範囲の変更点と注意事項を読む。
   特に「breaking」「migration」「minimum version」の記述を確かめる
3. `compose/.env.example` の `LANGFUSE_VERSION` を上げ、`scripts/check-upstream.sh --to <新しい版> --record` で基準の版を記録する
4. `tests/run.sh`、`tests/lint.sh`、`docker compose config --quiet` を通してから PR を作り、マージする

### 新ホストで上げる

新しい `deploy` のシェルで、まず更新前確認を行う。以下は既定のバックアップ先の例。
`upgrade.sh` は停止後に保存先を作るため、dry-run だけでは権限不足を検出できない。

```bash
cd /opt/langfuse
git status --short
stat -c '%U:%G %a %n' compose/.env
test -w compose && test -r compose/.env && test -w compose/.env &&
  test -x /srv/langfuse-backup/pre-upgrade && test -w /srv/langfuse-backup/pre-upgrade && echo OK
```

未反映の変更がある、`.env` が `deploy:deploy 600` 以外、または `OK` が出ない場合は中断する。
以下の取得時は Username に作業者の GitHub ユーザー名、Password に本人の PAT を入力する。
取得失敗や履歴の分岐があれば更新せずに調査する。

```bash
git -c credential.helper= pull --ff-only
```

取得した版と dry-run の内容を確かめてから本実行する。

```bash
/opt/langfuse/scripts/upgrade.sh --to <新しいバージョン> --dry-run
/opt/langfuse/scripts/upgrade.sh --to <新しいバージョン>
/opt/langfuse/scripts/status.sh     # 「.env.example と異なります」が出ていないことを確かめる
```

- `upgrade.sh` は、新しいイメージの取得 → 停止 → アップグレード前バックアップ → `.env` の更新 → 起動 の順に進む。
  版の打ち間違いなどでイメージを取得できなければ、止めずに終わる
- compose の内容（環境変数など）だけが変わり、版は同じ場合は、`docker compose up -d --wait` で反映する
- `LANGFUSE_MIGRATION_V4_WRITE_MODE=dual` のままでは、v5 以上へは上げられない（先に [events_only への切り替え](#events_only-への切り替え) を行う）
- 新ホストで先に上げてしまった場合は、`status.sh` が `.env.example` とのずれを表示する。同じ版を `.env.example` に反映する PR を作る

### Langfuse 以外を上げる

ClickHouse は `upgrade.sh --clickhouse-image <新しいイメージ>`、PostgreSQL のマイナーバージョン（17.12 → 17.13 など）は
`upgrade.sh --postgres-image <新しいイメージ>` で上げる。どちらも、`.env.example` を上げる PR を先にマージする。
Langfuse・ClickHouse・PostgreSQL 以外（Valkey、SeaweedFS）を上げるときは、
止めてからデータディレクトリの tar を取り、`.env` の該当するイメージを書き換えて起動する。

```bash
cd /opt/langfuse/compose
docker compose stop
D=/srv/langfuse-backup/pre-upgrade/$(date -u +%Y%m%dT%H%M%SZ)_manual
install -d -m 0700 "$D"
docker run --rm -v /srv/langfuse:/data:ro -v "$D":/backup docker.io/library/alpine:3.25.1 \
  tar -C /data --numeric-owner -cf /backup/data.tar .
install -m 600 .env "$D/.env"
# .env の VALKEY_IMAGE などを書き換える
docker compose pull && docker compose up -d --wait
```

PostgreSQL のメジャーバージョン（17 → 18 など）は、データの形式が変わるのでこの方法では上げられない。
`pg_dump` と `pg_restore` を使った手順を別途用意すること（PostgreSQL 18 以降のイメージはデータの置き場所も変わる）。

## ユーザーを追加する

サインアップは普段は無効にしてある（`AUTH_DISABLE_SIGNUP=true`）。この設定は、招待された人がアカウントを作るのも止めてしまう。
メール送信（SMTP）も設定していないので、追加するときは一時的にサインアップを有効にする。

1. 管理者が、組織の Settings → Members で、相手のメールアドレスを招待する（相手が登録するまで「保留中の招待」になる）
2. `.env` を `AUTH_DISABLE_SIGNUP=false` にし、`docker compose up -d langfuse-web` を実行する
3. 相手に `<NEXTAUTH_URL>/auth/sign-up` から登録してもらう。登録すると招待が有効になる
4. `.env` を `AUTH_DISABLE_SIGNUP=true` に戻し、`docker compose up -d langfuse-web` を実行する

## パスワードをリセットする

SMTP がないので「パスワードを忘れた場合」のメールは送られない。公式の手順に従い、データベースを直接操作する。

```bash
cd /opt/langfuse/compose
set -a; . ./.env; set +a
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB"

# 1. 古いアカウントのメールアドレスを書き換えて退避する
$PSQL -c "UPDATE users SET email = 'old+' || email WHERE email = 'user@example.com' RETURNING id"
```

2. 「ユーザーを追加する」の手順 2〜4 と同じ方法で、同じメールアドレスで登録し直してもらう
3. 組織のメンバーシップを新しいアカウントに付け替える

   ```bash
   $PSQL -c "UPDATE organization_memberships SET user_id = (SELECT id FROM users WHERE email = 'user@example.com')
             WHERE user_id = (SELECT id FROM users WHERE email = 'old+user@example.com')"
   ```

4. 古いアカウントを削除する

   ```bash
   $PSQL -c "DELETE FROM users WHERE email = 'old+user@example.com'"
   ```

プロジェクト単位のメンバーシップ（`project_memberships`）を使っている場合は、それも同じように付け替える。

## MCP サーバー

Langfuse の web が MCP サーバー（Streamable HTTP）を提供している。

- エンドポイント: `<NEXTAUTH_URL>/api/public/mcp`（例: `http://langfuse.example.lan:3000/api/public/mcp`）
- 認証:
  - v3 と v4 の両方: プロジェクトの公開キーと秘密キーの組による Basic 認証
  - v4 のみ: 秘密キーによる Bearer 認証（`Authorization: Bearer sk-lf-...`）。組織のキーも使える
- 接続先のホスト名が `NEXTAUTH_URL` のホスト名と一致しないと、`403 Invalid Host header` になる。
  IP アドレスなど別の名前で接続する場合は、`.env` の `LANGFUSE_MCP_ALLOWED_HOSTS` にカンマ区切りで追加する

Claude Code での設定例（キーは平文で LAN を流れる）。

```bash
claude mcp add --transport http langfuse http://langfuse.example.lan:3000/api/public/mcp \
  --header "Authorization: Basic $(printf '%s:%s' 'pk-lf-...' 'sk-lf-...' | base64 -w0)"
```

## events_only への切り替え

利用者全員の SDK が Python 4.7.0 以上（JS/TS は 5.4.0 以上）になり、過去データの移し替え（[04 の段階 6](04-upgrade.md#段階-6-過去データを移し替えるbackfill)）が
完了したら、dual をやめて v4 の既定のモードにする。**Langfuse v5 では dual が廃止される予定なので、v5 へ上げる前に必ず行う。**

1. アップグレード前バックアップと同じ方法で、データディレクトリの tar を取る（上の「バージョンを更新する」を参照）
2. `.env` を次のとおりにして、`docker compose up -d --wait` を実行する

   ```bash
   LANGFUSE_MIGRATION_V4_WRITE_MODE=events_only
   LANGFUSE_MIGRATION_V4_NATIVE_OTEL_BEHAVIOUR=direct
   ```

3. 新しいトレースがすぐ表示されることを確かめる。この時点から古い SDK（Python v2 以下）のデータは拒否され、旧 API は 404 を返す
4. 2週間ほど問題なく動いたら、もう一度バックアップを取ってから、古いテーブルの中身を消してディスクを空ける（公式ガイドの任意の後片付け）

   ```bash
   CH="docker compose exec -T clickhouse clickhouse-client --user $CLICKHOUSE_USER --password $CLICKHOUSE_PASSWORD"
   $CH --query "TRUNCATE TABLE traces"
   $CH --query "TRUNCATE TABLE observations"
   ```

5. [ADR 0003](adr/0003-dual-write-mode.md) の状態を「置き換え済み」にし、`.env.example` の既定値を events_only に変える PR を作る

## ディスク容量とデータ保持

プロジェクトごとのデータ保持期間は**有償（EE）の機能**で、v4.55 以降は無償版では効かない（設定していても削除されない）。
データは無期限に増え続けるので、ディスク使用率の監視（80%）で気付けるようにしてある。
容量が逼迫したら、無償版でも使えるトレース削除 API（公式の API リファレンスを参照）で古いトレースを削除する。
必要になったら、期間を指定して削除するスクリプトをこのリポジトリに追加する。

## 公開範囲とセキュリティ

- LAN に公開するのは `langfuse-web`（3000）と SeaweedFS の S3（9090）だけである。データベース類はホストにも公開していない
- **Docker で公開したポートには ufw の制限が効かない**。インターネットに出さないことは、ルーターでポート転送をしていないことで担保する。
  ネットワークカードが複数ある場合は、`.env` の `LANGFUSE_BIND_ADDRESS` と `S3_BIND_ADDRESS` を LAN 側の IP アドレスにする
- `/opt/langfuse/compose/.env` と `/srv/langfuse-backup` は秘密値を含む。権限を緩めないこと
- 通信は HTTP なので、API キーは平文で LAN を流れる

### HTTPS にしたくなったら

Caddy などのリバースプロキシを compose に追加し、TLS をそこで終端する。その場合は次の作業が必要になる。

- `NEXTAUTH_URL` と `S3_PUBLIC_ENDPOINT` を https の URL にする
- `LANGFUSE_CSP_ENFORCE_HTTPS=true` を web に渡す
- 自己署名の証明書やプライベート CA の証明書を使う場合は、利用者の環境（ブラウザ、Python SDK、MCP クライアント）にその証明書を信頼させる

## ログ

```bash
docker compose logs -f --tail 100 langfuse-web langfuse-worker
docker compose logs ops | grep '"level":"error"'
```

各コンテナのログは、50MB × 5ファイルでローテーションする。ClickHouse の内部ログ用テーブル（`trace_log` など）は止めてあり、
`query_log` は30日で消える。
