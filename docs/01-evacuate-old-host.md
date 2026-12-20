# 01. 旧ホストから退避データを作って退避ホストへ送る

旧ホスト（Windows + WSL の Ubuntu 24.04、Docker Engine は WSL の中に直接入れたもの）で動いている
Langfuse v3.188.0 を止め、**退避データ**を作って退避ホストへ送る。この手順では旧ホストのデータを消さない。

> 旧ホストと新ホストは同じ PC で、同時には存在しない。OS を入れ直している間は、
> 退避ホストにある退避データと `wsl --export` のファイルが、データのすべてになる。
> **[02](02-restore.md) のリストア試験と通し試験に合格するまで、Windows を消さないこと。**

## 0. 事前に記録すること

あとで新ホストを同じ状態にするため、次の項目を記録しておく（このリポジトリの外、たとえば手元のメモ）。

| 項目 | 確認のしかた | 使い道 |
|---|---|---|
| 利用者が接続している URL | DeepAgents の `LANGFUSE_HOST`（または `LANGFUSE_BASE_URL`）、ブラウザのブックマーク | 新ホストの `NEXTAUTH_URL`。旧ホストと同じ値にする |
| Windows のホスト名と IP アドレス | PowerShell で `hostname`、`ipconfig` | 新ホストに同じ値を設定する（DHCP の予約など） |
| WSL への転送の設定 | PowerShell で `netsh interface portproxy show all`、`%UserProfile%\.wslconfig` の `networkingMode` | 新ホストでは不要になる。どのポートを公開していたかの確認に使う |
| `LANGFUSE_S3_MEDIA_UPLOAD_ENDPOINT` の値 | 旧ホストの `.env`（なければ公式の既定値 `http://localhost:9090`） | 新ホストの `S3_PUBLIC_ENDPOINT`。`localhost` のままだった場合、別の PC からの画像アップロードは今も失敗していた可能性がある |
| プロジェクトごとのデータ保持期間 | 画面の Project Settings → Data Retention | v4.55 以降は無償版では効かなくなる（[05](05-operations.md#ディスク容量とデータ保持)） |
| 利用者の SDK のバージョン | 各利用者の環境で `pip show langfuse` | v4 の書き込みモードを決める（[04](04-upgrade.md)） |

利用者には、停止する期間を前もって知らせる。停止中に送られたトレースは失われる（SDK はアプリを止めない）。

## 1. 容量を確認する

```bash
# WSL の Ubuntu で実行する
docker system df -v | sed -n '/VOLUME NAME/,/^$/p'
```

`langfuse_*` のボリュームの合計を「データ量」として記録する。退避ホストに次の空きがあることを確かめる。

- 退避データ: データ量 + pg_dump の分（データ量とほぼ同じ大きさになる）
- 通し試験（[02](02-restore.md#通し試験)）: さらに ClickHouse のデータ量の約4倍と、アップグレード前バックアップ4回分
- `wsl --export`（任意）: WSL のディストリビューション全体

## 2. このリポジトリを旧ホストに取得する

```bash
# WSL の Ubuntu で個人ユーザーのまま実行する。Username に自分の GitHub ユーザー名、Password に個人 PAT を入力する。
git -c credential.helper= clone https://github.com/mi83ki/ailab-langfuse.git ~/ailab-langfuse
```

## 3. 退避データを作って送る

`--compose-dir` には、旧ホストで使っている `docker-compose.yml` と `.env` があるディレクトリを指定する。
compose のプロジェクト名がディレクトリ名と違う場合は `--project` を付ける
（`docker compose ls` の NAME 列で確認できる）。

まずはドライランで、対象のボリュームと手順を確かめる。

```bash
~/ailab-langfuse/scripts/old-host-export.sh \
  --compose-dir ~/langfuse \
  --out ~/langfuse-evac \
  --dest <ユーザー>@<退避ホスト>:/data/ \
  --dry-run
```

問題がなければ `--dry-run` を外して実行する。スクリプトは次の順に処理する。

1. イメージ（digest 付き）、ClickHouse と PostgreSQL のバージョン、件数（トレース、ユーザー、API キーなど）を `versions.txt` に記録する
2. compose ファイルと `.env` を `config/` にコピーする（`.env` の権限は 600）
3. 稼働中に `pg_dump` を取る（予備の論理バックアップ）
4. Langfuse を停止する
5. ボリュームごとに `volumes/<役割>.tar` を作る（所有者は数値のまま保つ）
6. `SHA256SUMS` を作る
7. `scp` で退避ホストへ送る

退避データは秘密値を含むため、退避ホストでも権限を絞って保管する。

## 4. 退避ホストで検証する

```bash
# 退避ホストで実行する
cd /data/langfuse-evac
sha256sum -c SHA256SUMS
cat versions.txt
```

すべて `OK` になることを確かめる。`versions.txt` は [02](02-restore.md) で使う。

## 5. 旧ホストを止めたままにする

公式の compose は `restart: always` なので、WSL や Docker を再起動するとコンテナが勝手に起動し、
退避データより新しいデータができてしまう。転送と検証が終わったら、コンテナを削除しておく
（ボリュームは消えない。**`-v` は付けないこと**）。

```bash
cd ~/langfuse
docker compose down
```

## 6. （任意）WSL を丸ごと書き出す

保険として、WSL のディストリビューションを丸ごと書き出す。Docker Engine を WSL の中に入れているので、
ボリュームも含まれる。退避ホストに容量があるときだけ行う。

```powershell
# Windows の PowerShell で実行する
wsl -l -v                                  # ディストリビューション名を確認する（例: Ubuntu-24.04）
wsl --shutdown
wsl --export Ubuntu-24.04 D:\langfuse-wsl.tar
scp D:\langfuse-wsl.tar <ユーザー>@<退避ホスト>:/data/
```

戻すときは、Windows を用意して `wsl --import` で取り込む。

## 次の手順

[02-restore.md](02-restore.md) の手順で、**退避ホストで**リストア試験と通し試験を行う。
