# 02. 退避データを v3.188.0 のまま復元する（リストア試験・移設）

退避データを、旧ホストと**同じバージョン**のまま起動する。この手順は、退避ホストでも新ホストでも同じである。

- **退避ホスト**で行う場合は「リストア試験」になる。合格したら、続けて [03](03-replace-components.md) と [04](04-upgrade.md) まで通しで試す（通し試験）
- **新ホスト**で行う場合は「移設」になる。通し試験に合格した後、Windows を消して Ubuntu 26.04 を入れてから行う

この期間は、旧ホストのデータ形式に合わせて、旧部品（旧 MinIO と旧 Redis）で動かす
（`compose/migration/legacy-storage.override.yml`）。

## 1. Docker Engine を入れる

Ubuntu 26.04 には公式の手順（<https://docs.docker.com/engine/install/ubuntu/>）で
Docker Engine と Compose プラグインを入れる。以下は退避ホストと新ホストでそれぞれ行う。
ホスト管理者は個人で SSH ログインし、ホストの設定とデータの展開に自分の sudo 権限を使う。

## 2. デプロイユーザーと配置先を準備する

### ホストごとに一度だけ行う設定（個人で実行）

`getent passwd deploy` と `getent group deploy` で既存のアカウントとグループを確認する。
両方とも存在しない場合だけ、パスワードを設定せずに作成する。

```bash
sudo useradd --create-home --user-group --shell /bin/bash deploy
```

既存の場合は、同じ管理者が共用するアカウントで、ホームが `/home/deploy`、シェルが `/bin/bash`、
主グループが `deploy` であることを確認する。片方だけ存在する場合や別用途の場合は、勝手に変更せず管理者間で調整する。
`deploy` に sudo 権限や SSH 鍵を追加しない。Docker の操作は root 相当の権限を伴う（[ADR 0005](adr/0005-shared-deploy-user.md)）。

```bash
sudo usermod -aG docker deploy
id deploy
```

### 新規配置（個人で実行）

データ用のディスクが別にある場合は先に `/srv` にマウントする。既存の配置がある場合は次の「既存環境の移行」に進む。

```bash
sudo install -d -m 0755 -o deploy -g deploy /opt/langfuse
sudo install -d -m 0755 -o root -g root /srv/langfuse
sudo install -d -m 0750 -o deploy -g 101 /srv/langfuse-backup
sudo install -d -m 0700 -o deploy -g deploy /srv/langfuse-backup/pre-upgrade
```

バックアップの親は ClickHouse が通れるように GID 101 とする。日次バックアップは ops が管理する。
新規配置は「GitHub から取得する」に進む。

### 既存環境の移行（個人で実行、該当する場合のみ）

ほかの管理者に連絡して更新・バックアップ作業がないことを確認する。以下は既定のパスの例。
実際のバックアップ先が異なる場合は読み替える。元の所有者・権限と未コミットの変更を記録し、設定を安全な場所に退避する。
作業ツリーに別のマウントや個人の認証情報が含まれないことを確認する。旧所有者でリモート URL を整える。

```bash
git -C /opt/langfuse status --short
git -C /opt/langfuse remote set-url origin https://github.com/mi83ki/ailab-langfuse.git
```

旧所有者の作業が済んだらホスト管理者が以下を実行する。再帰的な変更はリポジトリだけに限定する。

```bash
sudo chown -R deploy:deploy /opt/langfuse
sudo chmod 600 /opt/langfuse/compose/.env
sudo install -d -m 0750 -o deploy -g 101 /srv/langfuse-backup
sudo install -d -m 0700 -o deploy -g deploy /srv/langfuse-backup/pre-upgrade
```

データ、日次バックアップ、取得済みの各世代の所有権は変更しない。次節の切り替え後、clone と手順 3 の設定作成は省き、
[05 の更新前確認](05-operations.md#新ホストで上げる)と `/opt/langfuse/scripts/status.sh` を行う。
稼働中なら退避データの展開も不要。確認に失敗したら更新を止め、記録した所有者と権限に戻す。

### GitHub から取得する

個人のシェルから切り替える。Docker に接続できることを確認する。

```bash
sudo -iu deploy
```

```bash
id
docker version
docker compose version
```

新規配置では `deploy` で次を実行する。以後も GitHub の Username には作業者自身のユーザー名、
Password にはこのプライベートリポジトリを読み取れる個人 PAT を入力する。
[資格情報ヘルパー](https://git-scm.com/docs/gitcredentials)はコマンドごとに無効化する。
PAT は URL、コマンド、設定ファイル、`.env` に書かない。共用 PAT は使わない。

```bash
git -c credential.helper= clone https://github.com/mi83ki/ailab-langfuse.git /opt/langfuse
```

## 3. `.env` を作る

新規配置で `.env` がまだない場合だけ、次を `deploy` で実行する。
退避データの参照には別の個人のシェルを使い、読み取り権限を広げない。

```bash
cd /opt/langfuse/compose
install -m 0600 .env.example .env
```

退避データの `config/.env`（旧ホストの設定）と `versions.txt` を見ながら、次の表のとおりに値を移す。
旧ホストの `.env` に書かれていない項目は、公式 compose の既定値（右端の列）で動いていたことになる。

| 新しい `.env` | 旧ホストの `.env` | 旧ホストで未設定だった場合の値 |
|---|---|---|
| `NEXTAUTH_URL` | `NEXTAUTH_URL` | `http://localhost:3000`（[01](01-evacuate-old-host.md) で記録した、利用者が接続している URL にする） |
| `SALT` | `SALT` | `mysalt` |
| `ENCRYPTION_KEY` | `ENCRYPTION_KEY` | `0000…`（0 が64個） |
| `NEXTAUTH_SECRET` | `NEXTAUTH_SECRET` | `mysecret` |
| `POSTGRES_USER` / `POSTGRES_PASSWORD` / `POSTGRES_DB` | 同名（または `DATABASE_URL` の中） | `postgres` / `postgres` / `postgres` |
| `CLICKHOUSE_USER` / `CLICKHOUSE_PASSWORD` | 同名 | `clickhouse` / `clickhouse` |
| `REDIS_AUTH` | `REDIS_AUTH` | `myredissecret` |
| `S3_ACCESS_KEY` / `S3_SECRET_KEY` | `MINIO_ROOT_USER` / `MINIO_ROOT_PASSWORD` | `minio` / `miniosecret` |
| `S3_PUBLIC_ENDPOINT` | `LANGFUSE_S3_MEDIA_UPLOAD_ENDPOINT` | 新ホストの名前で `http://<ホスト名>:9090` |

> `SALT` と `ENCRYPTION_KEY` は**絶対に変えない**。変えると既存の API キーや保存済みの LLM 接続情報が使えなくなる。
> 旧ホストが既定値のまま動いていた場合も、まずはその値で復元する。データベースのパスワードは後から変えられるが、
> `SALT` と `ENCRYPTION_KEY` は変えられない。

バージョンは旧ホストと同じにする。`versions.txt` の「イメージの digest」を見て設定する。

```bash
LANGFUSE_VERSION=3.188.0
CLICKHOUSE_IMAGE=docker.io/clickhouse/clickhouse-server@sha256:...   # 旧ホストの clickhouse の digest
POSTGRES_IMAGE=docker.io/library/postgres@sha256:...                 # 旧ホストの postgres の digest
```

PostgreSQL と ClickHouse を `.env.example` の固定タグにするのは、部品置き換えの後に行う（[04](04-upgrade.md) の段階 1・2）。
PostgreSQL は、メジャーバージョンが違うイメージでは古いデータを読めない。`versions.txt` の「PostgreSQL」の版を見て、
そのメジャーバージョンを記録しておく（通常は 17）。

さらに、`.env` の末尾にある「移設してから部品置き換えを終えるまでの間だけ使う」節の行頭の `# ` を外し、
`LEGACY_MINIO_IMAGE` と `LEGACY_REDIS_IMAGE` に、旧ホストの minio と redis の digest を設定する。

**退避ホストで行う場合**は、`NEXTAUTH_URL` と `S3_PUBLIC_ENDPOINT` のホスト名を退避ホストの名前にする
（`NEXTAUTH_URL` が実際のアドレスと違うと、ログインした後のリダイレクトが失敗する）。
`LANGFUSE_BIND_ADDRESS` と `S3_BIND_ADDRESS` も、必要に応じて退避ホストの事情に合わせる。

## 4. 退避データを展開する

`exit` で個人のシェルに戻り、以下を実行する。

```bash
sudo /opt/langfuse/scripts/restore-volumes.sh --from /data/langfuse-evac --dry-run
sudo /opt/langfuse/scripts/restore-volumes.sh --from /data/langfuse-evac
```

`SHA256SUMS` を検証してから、`/srv/langfuse/{postgres,clickhouse,minio,redis}` に展開する
（所有者は旧ホストのまま保たれる）。

## 5. 起動する

個人のシェルから再び `sudo -iu deploy` で切り替え、以降は `deploy` で実行する。

```bash
cd /opt/langfuse/compose
docker compose config --quiet        # .env の書き漏れがあればここでエラーになる
docker compose build
docker compose up -d --wait
docker compose ps
```

`langfuse-web` と `langfuse-worker` は、起動してから healthy になるまで数分かかることがある。

## 6. 確認する

| 確認項目 | 方法 |
|---|---|
| ログインできる | 旧ホストと同じメールアドレスとパスワードでログインする |
| 件数が一致する | 下のコマンドの結果を `versions.txt` の件数と比べる |
| API キーが使える | `curl -u <公開キー>:<秘密キー> http://<ホスト>:3000/api/public/projects` |
| 古い画像が表示される | 画像付きの古いトレースを開く |
| 新しいトレースが届く | SDK から1件送り、画面に表示されるのを確かめる |
| 画像付きのトレースが届く | 画像を添付したトレースを1件送り、画面に画像が表示されるのを確かめる |
| MCP に接続できる | [05](05-operations.md#mcp-サーバー) の方法で接続し、プロンプトの一覧などを取得する |

```bash
cd /opt/langfuse/compose
set -a; . ./.env; set +a
docker compose exec -T clickhouse clickhouse-client --user "$CLICKHOUSE_USER" --password "$CLICKHOUSE_PASSWORD" --query \
  "SELECT 'traces', count() FROM traces UNION ALL SELECT 'observations', count() FROM observations UNION ALL SELECT 'scores', count() FROM scores"
docker compose exec -T postgres psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc \
  "SELECT 'users', count(*) FROM users UNION ALL SELECT 'projects', count(*) FROM projects UNION ALL SELECT 'api_keys', count(*) FROM api_keys"
docker compose run --rm --no-deps ops rclone size legacy:${S3_BUCKET}
```

## 通し試験

退避ホストでのリストア試験に合格したら、個人のシェルに戻り、別のホスト管理者も [05 の取得確認](05-operations.md#ホスト管理者の交代と作業の開始)ができることを確かめる。
同じ退避ホストで続けて [03](03-replace-components.md) と
[04](04-upgrade.md) を最後まで実行する。容量が足りなければ、リストア試験だけで終える。

通し試験に合格した後の流れは次のとおり。

1. 旧ホストの PC で Windows を消し、Ubuntu 26.04 を入れる。ホスト名と IP アドレスは旧ホストと同じにする
2. **退避ホストにある元の退避データ**（通し試験でアップグレードしたデータではない）を使い、新ホストでこの手順 02 から 04 までを実行する
3. 新ホストで v4 が安定したら、退避ホストの通し試験の環境（`docker compose down` と `/srv/langfuse*`）を片付ける。退避データは、しばらく残しておく

## 次の手順

[03-replace-components.md](03-replace-components.md) で、旧 MinIO と旧 Redis を SeaweedFS と Valkey に置き換える。
