# ailab-langfuse

LAN 内で使うためにセルフホストする Langfuse のオンプレミス本番構成です。
このリポジトリを新ホストの `/opt/langfuse` に clone し、Docker Compose で動かします。
次のものを管理しています。

- 旧ホスト（Windows + WSL）からの移設手順
- 部品置き換えの手順
- v4 へのアップグレード手順
- 日常運用の手順
- それらに使う compose ファイルとスクリプト

用語は [GLOSSARY.md](GLOSSARY.md)、主な設計判断は [docs/adr/](docs/adr/) を参照してください。

## 構成

```
            LAN（インターネットには公開しない）
   ブラウザ / SDK / MCP クライアント
        │ :3000            │ :9090（画像などのメディア）
┌───────┴──────────────────┴──────────── 新ホスト（Ubuntu 26.04）───┐
│  langfuse-web ──┐                 seaweedfs（S3）                  │
│  langfuse-worker┼── postgres / clickhouse / valkey / seaweedfs     │
│  ops（日次バックアップと監視）                                      │
│                                                                    │
│  /opt/langfuse         このリポジトリ（compose/.env は git 管理外） │
│  /srv/langfuse         データ（bind mount）                         │
│  /srv/langfuse-backup  日次バックアップとアップグレード前バックアップ│
└────────────────────────────────────────────────────────────────────┘
```

| サービス | イメージ（`compose/.env` で固定） | 役割 |
|---|---|---|
| langfuse-web / langfuse-worker | `langfuse/langfuse(-worker):4.99.0` | 画面・API・MCP と非同期処理 |
| postgres | `postgres:17.12` | ユーザー、プロジェクト、API キーなど |
| clickhouse | `clickhouse/clickhouse-server:26.3.62.3` | トレースなどの分析データ |
| valkey | `valkey/valkey:8.1.13` | キューとキャッシュ（Redis の代わり） |
| seaweedfs | `chrislusf/seaweedfs:4.23` | S3 互換ストレージ（MinIO の代わり） |
| ops | このリポジトリの `ops/` | 日次バックアップと監視 |

公式 compose との違いは [compose/docker-compose.yml](compose/docker-compose.yml) の冒頭にまとめています。
元にした本家の版は [compose/UPSTREAM_VERSION](compose/UPSTREAM_VERSION) に記録し、本家の更新は `scripts/check-upstream.sh` で調べます（[05](docs/05-operations.md#バージョンを更新する)）。

## 手順書

| 手順書 | 実行する場所 | 内容 |
|---|---|---|
| [01. 旧ホストからの退避](docs/01-evacuate-old-host.md) | 旧ホスト | 記録 → 停止 → 退避データの作成 → 退避ホストへ送る |
| [02. 復元](docs/02-restore.md) | 退避ホスト → 新ホスト | v3.188.0 のまま復元する（リストア試験・通し試験・移設） |
| [03. 部品置き換え](docs/03-replace-components.md) | 退避ホスト → 新ホスト | Redis → Valkey、MinIO → SeaweedFS |
| [04. アップグレード](docs/04-upgrade.md) | 退避ホスト → 新ホスト | PostgreSQL の固定 → ClickHouse → v3.227.1 → v4.82.0 → v4.99.0 |
| [05. 本番運用](docs/05-operations.md) | 新ホスト | バックアップと復元、監視、更新、ユーザー管理、MCP |

退避ホストで 02〜04 を通しで試し（通し試験）、合格してから旧ホストの Windows を消して、新ホストで 02〜04 を実行します。

## よく使うコマンド

```bash
cd /opt/langfuse/compose
docker compose up -d --wait                      # 起動
docker compose ps                                # 状態
/opt/langfuse/scripts/status.sh                  # 状態のまとめ（バックアップ・ディスクを含む）
/opt/langfuse/scripts/upgrade.sh --to <版>       # アップグレード（アップグレード前バックアップつき）
docker compose exec ops /opt/ops/bin/backup.sh   # 日次バックアップを今すぐ取る
```

## スクリプト

| スクリプト | 用途 |
|---|---|
| `scripts/old-host-export.sh` | 旧ホストで退避データを作り、退避ホストへ送る |
| `scripts/restore-volumes.sh` | 退避データを検証してデータディレクトリへ展開する |
| `scripts/replace-components.sh` | 部品置き換え（キューの確認、オブジェクトのコピーと照合） |
| `scripts/upgrade.sh` | 事前確認とアップグレード前バックアップをしてから、Langfuse・ClickHouse・PostgreSQL のどれかを上げる |
| `scripts/status.sh` | 状態をまとめて表示する（`.env` と `.env.example` の版のずれも表示する） |
| `scripts/check-upstream.sh` | 本家の docker-compose.yml が、前回取り込んだ版からどう変わったかを表示する |
| `ops/bin/*.sh` | ops コンテナの中で動く日次バックアップ・監視・常駐処理 |

すべて `--help` で使い方を表示します。データや設定を変えるスクリプトは、`--dry-run` で実行内容だけを確かめられます（`status.sh` と `check-upstream.sh` は表示するだけなので `--dry-run` はありません。`ops/bin` は ops コンテナの中で動きます）。

## 開発

```bash
tests/run.sh      # bats のテスト（bats-core を .cache/ に取得して実行する）
tests/lint.sh     # shellcheck（Docker イメージで実行する）
cd compose && cp .env.example .env && docker compose config --quiet   # compose の検証
```

テストは、`docker`・`scp`・`pg_dump`・`curl`・`rclone` などの外部コマンドをスタブに差し替えて動きます。
Langfuse を実際に起動しての確認は、退避ホストでの通し試験で行います。

## ライセンス

[MIT](LICENSE)。構成部品も MIT、Apache-2.0、BSD-3-Clause、またはそれと同等のライセンスのものに限っています（[ADR 0002](docs/adr/0002-permissive-licenses-only.md)）。
