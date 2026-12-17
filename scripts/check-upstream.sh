#!/usr/bin/env bash
# 本家（langfuse/langfuse）の docker-compose.yml が、前回取り込んだ版からどう変わったかを調べる。
#
# このリポジトリの compose は本家を書き直したものなので、本家の変更は機械的には取り込めない。
# 代わりに、取り込みの判断に必要な次の情報を表示する。
#   - 本家の2つの版の間で増えた環境変数のうち、こちらの compose にまだないもの
#   - 本家の2つの版の間で消えた環境変数のうち、こちらの compose でまだ使っているもの
#   - 本家の compose の差分（イメージや healthcheck の変更を読むため）
# 取り込みを終えたら --record で、基準の版（compose/UPSTREAM_VERSION）を更新する。
# 手順の詳細は docs/05-operations.md の「バージョンを更新する」。
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

readonly UPSTREAM_REPO="${UPSTREAM_REPO:-langfuse/langfuse}"
readonly UPSTREAM_RAW_BASE="${UPSTREAM_RAW_BASE:-https://raw.githubusercontent.com/${UPSTREAM_REPO}}"
readonly UPSTREAM_API_BASE="${UPSTREAM_API_BASE:-https://api.github.com/repos/${UPSTREAM_REPO}}"

usage() {
  cat <<'EOF2'
使い方: check-upstream.sh [--to VERSION] [--from VERSION] [オプション]

本家の docker-compose.yml の変更点を調べて表示する。何も変更しない（--record を除く）。

  --to VERSION         比べる先の版（既定: 本家の最新リリース）
  --from VERSION       比べる元の版（既定: compose/UPSTREAM_VERSION に記録した版）
  --compose-dir DIR    compose ディレクトリ（既定: このリポジトリの compose/）
  --record             調べた後、compose/UPSTREAM_VERSION を --to の版に更新する
                       （本家の変更をこちらの compose へ反映し終えたときに使う）
  -h, --help           この使い方を表示する
EOF2
}

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
compose_dir="${repo_root}/compose"
to_version=""
from_version=""
record=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --to) to_version="${2#v}"; shift 2 ;;
    --from) from_version="${2#v}"; shift 2 ;;
    --compose-dir) compose_dir="${2:-}"; shift 2 ;;
    --record) record=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "不明な引数です: $1" 2 ;;
  esac
done

require_cmd curl diff

version_file="${compose_dir}/UPSTREAM_VERSION"
if [[ -z "${from_version}" ]]; then
  [[ -r "${version_file}" ]] || die "基準の版がありません。--from を指定するか ${version_file} を作ってください"
  from_version="$(tr -d '[:space:]' < "${version_file}")"
  from_version="${from_version#v}"
fi

if [[ -z "${to_version}" ]]; then
  latest="$(curl -fsSL "${UPSTREAM_API_BASE}/releases/latest")" || die "本家の最新リリースを取得できません"
  to_version="$(printf '%s\n' "${latest}" | sed -nE 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v?([^"]+)".*/\1/p' | head -1)"
  [[ -n "${to_version}" ]] || die "本家の最新リリースの版を読み取れません"
fi

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

fetch() {
  local version="$1"
  curl -fsSL "${UPSTREAM_RAW_BASE}/v${version}/docker-compose.yml" > "${work}/v${version}.yml" \
    || die "本家の docker-compose.yml（v${version}）を取得できません"
}

# compose ファイルに出てくる環境変数の名前（environment のキーと ${...} の参照）を1行ずつ出す。
env_names() {
  {
    grep -hoE '^[[:space:]]+-?[[:space:]]*[A-Z][A-Z0-9_]+[:=]' "$@" | grep -oE '[A-Z][A-Z0-9_]+' || true
    grep -hoE '\$\{[A-Z][A-Z0-9_]*' "$@" | sed 's/^\${//' || true
  } | LC_ALL=C sort -u
}

fetch "${from_version}"
fetch "${to_version}"

ours=("${compose_dir}/docker-compose.yml")
while IFS= read -r f; do ours+=("${f}"); done < <(find "${compose_dir}/migration" -name '*.yml' 2> /dev/null | sort)

env_names "${work}/v${from_version}.yml" > "${work}/from.txt"
env_names "${work}/v${to_version}.yml" > "${work}/to.txt"
env_names "${ours[@]}" > "${work}/ours.txt"

added_missing="$(LC_ALL=C comm -13 "${work}/from.txt" "${work}/to.txt" | LC_ALL=C comm -23 - "${work}/ours.txt")"
removed_used="$(LC_ALL=C comm -23 "${work}/from.txt" "${work}/to.txt" | LC_ALL=C comm -12 - "${work}/ours.txt")"

echo "== 本家 v${from_version} -> v${to_version}"
echo
echo "== 本家で増えた環境変数のうち、こちらの compose にないもの"
echo "   （必要なら compose/docker-compose.yml の x-langfuse-env などに加え、.env.example に説明を書く）"
printf '%s\n' "${added_missing:-(なし)}"
echo
echo "== 本家で消えた環境変数のうち、こちらの compose で使っているもの"
echo "   （名前の変更や廃止の可能性がある。リリースノートで確かめる）"
printf '%s\n' "${removed_used:-(なし)}"
echo
echo "== 本家の docker-compose.yml の差分"
(cd "${work}" && diff -u "v${from_version}.yml" "v${to_version}.yml") || true

if [[ "${record}" == "1" ]]; then
  printf '%s\n' "${to_version}" > "${version_file}"
  log_info "基準の版を記録しました: ${version_file} = ${to_version}"
fi
