# 04. アップグレード（PostgreSQL の固定 → ClickHouse → v3.227.1 → v4.82.0 → v4.99.0）

部品置き換え（[03](03-replace-components.md)）を終えた状態から、公式の v3 → v4 アップグレードガイド
（langfuse-docs: `content/self-hosting/upgrade/upgrade-guides/upgrade-v3-to-v4.mdx`）に沿って段階的に上げる。
どの段階も `scripts/upgrade.sh` で行う。このスクリプトは次の順に処理する。

1. 事前確認
2. 新しいイメージの取得（まだ止めない。取得に失敗したら、止めずに終わる）
3. 停止
4. アップグレード前バックアップ（データディレクトリ全体の tar と `.env`）
5. `.env` の更新
6. 起動（healthy にならなければ、自動では戻さずに、戻し方とバックアップの場所を表示して終わる）

| 段階 | コマンド | 戻せるか |
|---|---|---|
| 1. PostgreSQL を固定タグにする | `upgrade.sh --postgres-image docker.io/library/postgres:17.12-trixie` | アップグレード前バックアップから |
| 2. ClickHouse を上げる | `upgrade.sh --clickhouse-image docker.io/clickhouse/clickhouse-server:26.3.62.3` | アップグレード前バックアップから |
| 3. 最新の v3 にする | `upgrade.sh --to 3.227.1` | アップグレード前バックアップから |
| 4. v4.82.0 にする | `upgrade.sh --to 4.82.0` | バックアップから戻すことも、ClickHouse のスキーマを巻き戻すこともできる |
| 5. 最新の v4 にする | `upgrade.sh --to 4.99.0 --allow-v3-incompatible` | v4.82.0 時点の PostgreSQL のバックアップからのみ |
| 6. 過去データを移し替える | `.env` を変えて再起動 | — |

## 事前に確認すること

ほかのホスト管理者に開始と完了を知らせる。各段階の更新は `deploy` で行い、
[05 の更新前確認](05-operations.md#新ホストで上げる)で書き込み権限を確かめる。通し試験の途中で Git の版は変えない。
`.env` を読み込んだシェルには古い版が残るため、各段階の前に `exit` で個人に戻り、`sudo -iu deploy` で入り直す。
切り替えたら `cd /opt/langfuse/compose` を実行する。

### ディスク容量

アップグレード前バックアップは、毎回データディレクトリ全体の tar を取る。以下の容量確認は個人のシェルで行う。

```bash
sudo du -sh /srv/langfuse/*
df -h /srv
```

- アップグレード前バックアップ1回で、データ量と同じくらいの容量を使う。次の段階が問題なく動くことを確かめたら、ひとつ前のアップグレード前バックアップは消してよい（最新の2つを残す）
- 段階 6（過去データの移し替え）では、ClickHouse のデータ量の**約3倍**の空きが必要になる

### SDK のバージョン（v4 の書き込みモード）

v4 は、ユーザー ID やセッション ID などの属性を SDK の側で付けて送ってくる前提で作られている。
利用者の中に Python SDK v3（または 4.7.0 未満）が残っているので、**`dual` モード**で運用する
（[ADR 0003](adr/0003-dual-write-mode.md)）。`.env.example` の既定値がこの設定になっている。

```bash
LANGFUSE_MIGRATION_V4_WRITE_MODE=dual
LANGFUSE_MIGRATION_V4_NATIVE_OTEL_BEHAVIOUR=dual_write   # SDK v3 も OTel で送るため、サーバー側で属性を補う
LANGFUSE_BACKGROUND_MIGRATION_V4_ENABLE_HISTORIC_BACKFILL=false   # 段階 6 で true にする
```

| SDK | v4 サーバー（dual）での表示 |
|---|---|
| Python SDK 4.7.0 以上 | すぐ表示される |
| Python SDK 4.0〜4.6、v3 | 最大で約15分遅れて表示される |
| Python SDK v2 以下 | dual のうちは受け付けられる（events_only にすると拒否される） |

## 段階 1. PostgreSQL を固定タグにする（Langfuse は v3.188.0 のまま）

移設では、旧ホストと同じイメージ（digest で指定）で PostgreSQL を起動した。これを、`.env.example` と同じ固定タグへ切り替える。
個人のシェルで `grep -A2 '## PostgreSQL$' /data/langfuse-evac/versions.txt` を実行し、旧ホストのメジャーバージョンを確かめる。
以下の更新は `deploy` で行う。旧ホストの compose は `postgres:${POSTGRES_VERSION:-17}` なので、通常は 17 系の中での切り替えになる。

```bash
/opt/langfuse/scripts/upgrade.sh --postgres-image docker.io/library/postgres:17.12-trixie --dry-run
/opt/langfuse/scripts/upgrade.sh --postgres-image docker.io/library/postgres:17.12-trixie
```

- `upgrade.sh` は、動いている PostgreSQL と指定したイメージのメジャーバージョンが違えば止まる。
  メジャーバージョンが変わるとデータの形式が変わり、イメージの差し替えでは起動しないためである。
  旧ホストが 16 などで動いていた場合は、そのメジャーバージョンの固定タグ（例: `postgres:16.x-trixie`）を指定し、
  `.env.example` との違いを README などに書き残す。17 へ上げるのは、移行が終わってから別の作業として行う
- 旧ホストのイメージが古い Debian（bookworm）を基にしていた場合は、OS の glibc が新しくなるため、
  起動後に「照合順序の版がずれたデータベースがあります」と警告が出る。そのときは、Langfuse を止めてから
  データベースごとに索引を作り直す（Langfuse のデータベースは小さいので、数秒〜数分で終わる）

```bash
cd /opt/langfuse/compose && set -a && . ./.env && set +a
docker compose stop langfuse-web langfuse-worker ops
for db in $(docker compose exec -T postgres psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc \
    "SELECT datname FROM pg_database WHERE datallowconn AND datcollversion IS DISTINCT FROM pg_database_collation_actual_version(oid)"); do
  docker compose exec -T postgres psql -U "$POSTGRES_USER" -d "$db" -c "REINDEX DATABASE \"$db\"" \
    -c "ALTER DATABASE \"$db\" REFRESH COLLATION VERSION"
done
docker compose up -d --wait
```

確認すること: ログインでき、プロジェクトとトレースの一覧が表示されること。

## 段階 2. ClickHouse を上げる（Langfuse は v3.188.0 のまま）

v4 には ClickHouse 25.12 以上が必要である。旧ホストの ClickHouse はタグを指定せずに取得されていたので、
1年以上古い可能性がある。ClickHouse 公式の手順では、1台構成なら「全部止める → 上げる → 起動する」のやり方で、
間のバージョンを挟まずに上げてよい。

```bash
/opt/langfuse/scripts/upgrade.sh --clickhouse-image docker.io/clickhouse/clickhouse-server:26.3.62.3 --dry-run
/opt/langfuse/scripts/upgrade.sh --clickhouse-image docker.io/clickhouse/clickhouse-server:26.3.62.3
```

確認すること。

```bash
cd /opt/langfuse/compose && set -a && . ./.env && set +a
docker compose exec -T clickhouse clickhouse-client --user "$CLICKHOUSE_USER" --password "$CLICKHOUSE_PASSWORD" --query "SELECT version()"
docker compose logs --tail 100 clickhouse
```

あわせて、トレースの一覧と詳細が表示されること、新しいトレースが届くことを確かめる。

## 段階 3. 最新の v3（3.227.1）にする

```bash
/opt/langfuse/scripts/upgrade.sh --to 3.227.1
```

起動すると、**バックグラウンドマイグレーション**が始まる。すべて完了するまで待つ。
完了していない行は、v4 のマイグレーションで**永久に失われる**。

```bash
set -a; . ./.env; set +a
docker compose exec -T postgres psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c \
  "SELECT name, finished_at, failed_at, failed_reason FROM background_migrations ORDER BY name"
```

すべての行に `finished_at` が入り、`failed_at` が空であることを確かめる。失敗している場合は、
画面の Settings → Background Migrations から再実行する（公式の `background-migrations.mdx` を参照）。

## 段階 4. v4.82.0 にする

v4.82.0 までは、PostgreSQL のスキーマが v3 と互換である。ここでいったん止め、数日様子を見る。

```bash
/opt/langfuse/scripts/upgrade.sh --to 4.82.0
```

スクリプトは事前に次の2点を確かめ、満たしていなければ止まる。

- `background_migrations` に未完了の行が残っていないか
- ClickHouse が 25.12 以上か

初回の起動ではスキーマのマイグレーションが走るので、ログを見ながら待つ。

```bash
docker compose logs -f langfuse-web langfuse-worker
```

確認すること。

| 確認項目 | 方法 |
|---|---|
| ログインでき、古いトレースが見える | 画面で確かめる |
| SDK 4.7.0 以上からのトレース | すぐ表示される |
| SDK v3 からのトレース | 15分ほどで表示され、ユーザーやセッションでの絞り込みも効く |
| dual 書き込みの伝搬ジョブ | `docker compose ps` で `langfuse-worker` が healthy（`failIfEventPropagationStuck` で確認している） |
| MCP | v4 では秘密キーの Bearer 認証も使える（[05](05-operations.md#mcp-サーバー)） |

## 段階 5. 最新の v4（4.99.0）にする

**v4.83.0 以上にすると、PostgreSQL のスキーマが v3 と互換でなくなる。** v4.83.0 では v3 がモデルを作れなくなり、
v4.84.0 ではメンバーシップを変更できなくなる。以後 v3 へ戻すには、段階 4 で取った v4.82.0 時点の
PostgreSQL のバックアップから戻す必要がある。同意の意味で `--allow-v3-incompatible` を付ける。

```bash
/opt/langfuse/scripts/upgrade.sh --to 4.99.0 --allow-v3-incompatible
```

段階 4 と同じ項目を確かめる。

## 段階 6. 過去データを移し替える（backfill）

v4 の新しい画面と API は、新しい `events` テーブルからデータを読む。それより前のトレースは古いテーブルにしかないので、
backfill で移し替える。公式ガイドでは、**dual 書き込みが正常に動いていることを確かめてから**有効にすることを勧めている。

1. 段階 5 から数日たち、新しいトレースが SDK のバージョンに関係なく正しく表示されることを確かめる
2. ClickHouse のデータ量の約3倍の空きがあることを確かめる（個人のシェルで `sudo du -sh /srv/langfuse/clickhouse`、`df -h /srv`）
3. `deploy` に切り替えて `cd /opt/langfuse/compose` を実行し、`.env` で `LANGFUSE_BACKGROUND_MIGRATION_V4_ENABLE_HISTORIC_BACKFILL=true` にし、`docker compose up -d --wait` を実行する
4. 画面の Background Migrations で進み具合を見る。新しいデータから順に移され、途中で止まっても再開できる

作業用のテーブル（`observations_pid_tid_sorting`）は、完了すると自動で消える
（`LANGFUSE_BACKGROUND_MIGRATION_V4_DROP_PID_TID_SORTING_TABLES=true`）。

> dual で運用している間は、古いテーブル（`traces`、`observations`）にも書き込みが続く。
> 古いテーブルの中身を消せるのは、`events_only` へ切り替えた後である（[05](05-operations.md#events_only-への切り替え)）。

## 後片付け

- [03 の後片付け](03-replace-components.md#後片付け)（旧部品のデータと `compose/migration/` を消す）
- 不要になったアップグレード前バックアップを消す（`/srv/langfuse-backup/pre-upgrade/`。v4.82.0 時点のものは、v4 で安定するまで残す）

## 戻し方

### アップグレード前バックアップから戻す（どの段階でも使える）

個人のシェルで復元する世代を選ぶ。以前の所有者が作った世代も読めるよう、ディレクトリ移動を含めて sudo で検証する。
検証に失敗したら停止しない。以下は各コマンドの成功を確認してから次へ進む。

```bash
B=/srv/langfuse-backup/pre-upgrade/<戻したい日時>_<元>_to_<先>
sudo sh -c 'cd "$1" && sha256sum -c SHA256SUMS' sh "$B"
```

同じ個人のシェルで実行する。Compose だけは `deploy` として実行し、`.env` の所有者も `deploy` に戻す。

```bash
sudo -iu deploy docker compose --project-directory /opt/langfuse/compose down
sudo mv /srv/langfuse "/srv/langfuse.failed-$(date +%Y%m%d%H%M%S)"
sudo install -d -m 0755 /srv/langfuse
sudo tar -C /srv/langfuse --numeric-owner -xpf "$B/data.tar"
sudo install -m 0600 -o deploy -g deploy "$B/.env" /opt/langfuse/compose/.env
sudo -iu deploy docker compose --project-directory /opt/langfuse/compose up -d --wait
```

バックアップを取った後に届いたデータは失われる。動作を確かめたら、`/srv/langfuse.failed-*` を消す。

### v4.82.0 以下から、ClickHouse のスキーマを巻き戻す（バックアップを使わない）

`deploy` で `cd /opt/langfuse/compose` してから行う。dual で動かしていて、まだ v4.82.0 以下なら、公式ガイドの手順で ClickHouse のスキーマを v3 の版（37）に
巻き戻してから v3.227.1 に戻せる。v3 のイメージに替えるだけでは `no migration found for version 46` で起動しない。

```bash
docker compose exec langfuse-web sh -c '
  cd /app/packages/shared &&
  migrate -source file://clickhouse/migrations/unclustered \
    -database "${CLICKHOUSE_MIGRATION_URL}?username=${CLICKHOUSE_USER}&password=${CLICKHOUSE_PASSWORD}&database=default&x-multi-statement=true&x-migrations-table-engine=MergeTree" \
    goto 37'
```

その後、`.env` の `LANGFUSE_VERSION` を `3.227.1` に戻して `docker compose up -d --wait` を実行する。
**実行する前に、必ず公式ガイドの最新の記述を確かめること。**
