#!/usr/bin/env bash
# テストを実行する。bats-core はバージョンを固定して .cache/ に取得する。
#
# 使い方: tests/run.sh [bats に渡す引数...]
#   例: tests/run.sh                 # すべてのテスト
#       tests/run.sh tests/upgrade.bats
set -euo pipefail

readonly BATS_VERSION="v1.14.0"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
bats_dir="${repo_root}/.cache/bats-core-${BATS_VERSION}"

if [[ ! -x "${bats_dir}/bin/bats" ]]; then
  mkdir -p "${repo_root}/.cache"
  git clone --quiet --depth 1 --branch "${BATS_VERSION}" \
    https://github.com/bats-core/bats-core.git "${bats_dir}"
fi

if [[ $# -eq 0 ]]; then
  set -- "${repo_root}/tests"
fi
exec "${bats_dir}/bin/bats" "$@"
