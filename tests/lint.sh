#!/usr/bin/env bash
# シェルスクリプトを shellcheck で検査する（Docker イメージで実行するので導入は不要）。
set -euo pipefail

readonly SHELLCHECK_IMAGE="docker.io/koalaman/shellcheck:v0.12.0"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

cd "${repo_root}"
mapfile -t files < <(git ls-files --cached --others --exclude-standard \
  '*.sh' '*.bash' 'tests/*.bats' | sort)
exec docker run --rm -v "${repo_root}:/mnt:ro" -w /mnt "${SHELLCHECK_IMAGE}" -x "${files[@]}"
