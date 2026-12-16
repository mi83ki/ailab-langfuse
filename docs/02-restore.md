# 02. 退避データを v3.188.0 のまま復元する（リストア試験・移設）

退避データを、旧ホストと**同じバージョン**のまま起動する。この手順は、退避ホストでも新ホストでも同じである。

- **退避ホスト**で行う場合は「リストア試験」になる。合格したら、続けて [03](03-replace-components.md) と [04](04-upgrade.md) まで通しで試す（通し試験）
- **新ホスト**で行う場合は「移設」になる。通し試験に合格した後、Windows を消して Ubuntu 26.04 を入れてから行う

この期間は、旧ホストのデータ形式に合わせて、旧部品（旧 MinIO と旧 Redis）で動かす
（`compose/migration/legacy-storage.override.yml`）。

## 1. Docker Engine を入れる

Ubuntu 26.04 には公式の手順（<https://docs.docker.com/engine/install/ubuntu/>）で
Docker Engine と Compose プラグインを入れる。管理するユーザーを `docker` グループに入れておく。

```bash
docker --version
docker compose version
```

## 2. リポジトリを取得し、置き場所を作る

```bash
sudo git clone https://github.com/mi83ki/ailab-langfuse.git /opt/langfuse
sudo chown -R "$USER": /opt/langfuse

sudo install -d -m 0755 /srv/langfuse
# 所有者は管理ユーザー（upgrade.sh がアップグレード前バックアップを作る）、
# グループは ClickHouse（101。日次バックアップを書き込み、RESTORE で読む）
sudo install -d -m 0750 -o "$USER" -g 101 /srv/langfuse-backup
```

データ用のディスクが別にある場合は、そのディスクを `/srv` にマウントしてから作る。

## 3. `.env` を作る

```bash
cd /opt/langfuse/compose
cp .env.example .env
chmod 600 .env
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

```bash
sudo /opt/langfuse/scripts/restore-volumes.sh --from /data/langfuse-evac --dry-run
sudo /opt/langfuse/scripts/restore-volumes.sh --from /data/langfuse-evac
```

`SHA256SUMS` を検証してから、`/srv/langfuse/{postgres,clickhouse,minio,redis}` に展開する
（所有者は旧ホストのまま保たれる）。

## 5. 起動する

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

退避ホストでのリストア試験に合格したら、同じ退避ホストで続けて [03](03-replace-components.md) と
[04](04-upgrade.md) を最後まで実行する。容量が足りなければ、リストア試験だけで終える。

通し試験に合格した後の流れは次のとおり。

1. 旧ホストの PC で Windows を消し、Ubuntu 26.04 を入れる。ホスト名と IP アドレスは旧ホストと同じにする
2. **退避ホストにある元の退避データ**（通し試験でアップグレードしたデータではない）を使い、新ホストでこの手順 02 から 04 までを実行する
3. 新ホストで v4 が安定したら、退避ホストの通し試験の環境（`docker compose down` と `/srv/langfuse*`）を片付ける。退避データは、しばらく残しておく

## 次の手順

[03-replace-components.md](03-replace-components.md) で、旧 MinIO と旧 Redis を SeaweedFS と Valkey に置き換える。
