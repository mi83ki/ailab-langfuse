# 構成部品は寛容なライセンスのものに限り、Valkey と SeaweedFS を使う

本番で動かす部品とツールのライセンスは MIT、Apache-2.0、BSD-3-Clause のいずれか、またはそれと同等のもの（PostgreSQL License）に限る。この方針から、公式 compose の Redis（7.4 以降は RSALv2/SSPLv1）を Valkey 8（BSD-3-Clause）に、MinIO（AGPL-3.0）を SeaweedFS（Apache-2.0）に置き換える。オブジェクトストレージを操作するツールも、MinIO の `mc`（AGPL-3.0）ではなく `rclone`（MIT）を使う。Valkey と SeaweedFS は、どちらも Langfuse 公式の Helm 構成が標準で採用している部品である。

## Considered Options

- **Redis 7.2 に固定する**：BSD-3-Clause の最後の系列だが、今後の修正が見込めない行き止まりの系列なので採用しない。
- **MinIO を digest で固定して使い続ける**：AGPL-3.0 のため採用しない。

## Consequences

- 旧ホストのデータは MinIO と Redis の形式なので、移設の直後だけは一時的にこの2つで起動し、その後に部品置き換えを行う（`docs/03-replace-components.md`）。
- 公式 compose とは構成が異なるため、公式 compose を更新するときは、この差分を残したまま取り込む。
