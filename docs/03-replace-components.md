# 03. 部品置き換え（Redis → Valkey、MinIO → SeaweedFS）

v3.188.0 のまま、旧部品をライセンス方針に合う部品へ置き換える（[ADR 0002](adr/0002-permissive-licenses-only.md)）。
Langfuse のバージョンは変えない。

| 旧部品 | 新しい部品 | データの扱い |
|---|---|---|
| Redis（`legacy-redis`） | Valkey 8（`valkey`） | 処理待ちのジョブを流し切ってから切り替える。データは移さない |
| MinIO（`legacy-minio`） | SeaweedFS（`seaweedfs`） | バケットを `rclone` で丸ごと同期し、照合する |

旧部品のデータ（`/srv/langfuse/minio`、`/srv/langfuse/redis`）には手を付けないので、問題があれば戻せる。

## 1. 準備

利用者に、数分〜数十分の停止を知らせる。ほかのホスト管理者と作業が重ならないようにし、
[02](02-restore.md) から引き続き `deploy` で操作する。個人のシェルから始める場合は `sudo -iu deploy` で切り替える。

```bash
cd /opt/langfuse/compose
docker compose ps        # すべて healthy であること
```

## 2. 新しいトレースの受け付けを止める

SDK からのデータは `langfuse-web` が受け取るので、web だけを先に止める。worker は動かしたままにして、
残っているジョブを処理させる。

```bash
docker compose stop langfuse-web
```

## 3. 旧 Redis の処理待ちジョブが0件になるのを待つ

```bash
/opt/langfuse/scripts/replace-components.sh check-queues
```

`処理待ちのジョブが N 件残っています` と出たら、少し待ってからもう一度実行する。0件になったら worker も止める。

```bash
docker compose stop langfuse-worker
```

## 4. S3 のオブジェクトを SeaweedFS へコピーする

```bash
/opt/langfuse/scripts/replace-components.sh copy-objects
```

`rclone sync` で旧 MinIO のバケットを SeaweedFS へ同期し、`rclone check --one-way` で件数とサイズを照合する。
照合で差分が出たら、もう一度実行する。

## 5. 新しい部品に切り替える

`.env` の末尾の「移設してから部品置き換えを終えるまでの間だけ使う」節を、まるごと削除する
（`COMPOSE_FILE`、`S3_INTERNAL_ENDPOINT`、`REDIS_HOST`、`BACKUP_S3_REMOTE`、`S3_HEALTH_URL`、`LEGACY_*`）。

```bash
docker compose up -d --wait --remove-orphans
docker compose ps        # legacy-minio と legacy-redis が消え、valkey と seaweedfs を使っていること
```

## 6. 確認する

| 確認項目 | 方法 |
|---|---|
| ログインできる、トレースの一覧が見える | 画面で確かめる |
| 古い画像が表示される | 画像付きの古いトレースを開く（SeaweedFS から読めている） |
| 新しいトレースが届く | SDK から1件送る |
| 画像付きのトレースが届き、表示される | 画像を添付したトレースを1件送る（SDK から SeaweedFS への直接アップロードが通っている） |
| 日次バックアップが取れる | `docker compose run --rm ops /opt/ops/bin/backup.sh` が `backup_succeeded` で終わる |

## 戻し方

新しい部品で問題が出た場合は、手順 5 で消した行を `.env` に戻して `docker compose up -d --wait` を実行する。
旧部品のデータは手を付けずに残してあるので、置き換え前の状態に戻る。
ただし、切り替えた後に SeaweedFS へ書かれたデータ（新しいトレースの元データや画像）は、旧 MinIO にはない。

## 後片付け

[04](04-upgrade.md) の最後まで終わり、v4 で安定して動くことを確かめたら、旧部品のデータを消す。
削除は `exit` で個人のシェルに戻ってから行う。

```bash
sudo rm -rf /srv/langfuse/minio /srv/langfuse/redis
```

リポジトリからも `compose/migration/` と、`.env.example` の移設期間用の節を削除する（PR で行う）。

## 次の手順

[04-upgrade.md](04-upgrade.md) で、ClickHouse と Langfuse を上げる。
