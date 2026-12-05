#!/usr/bin/env bash
((BASH_VERSINFO[0] >= 5)) || { echo "✗ $0 requires Bash >= 5, not $BASH_VERSION. Fix: brew install bash; open a fresh shell and rerun repository setup." >&2; exit 1; }
# Run one command with the repository-pinned tools first on PATH, never through the version manager or its shims.
#   bash gate/run-pinned.sh [<tool>…] -- <command> [<argument>…]
# Each <tool> is a mise.lock name (node, uv, gitleaks, zizmor, osv-scanner, jq) that must resolve inside the
# pinned-tools record at exactly its locked version (gate_use_pinned_tools). npm scripts use this
# where they once ran tools through the version manager.
set -euo pipefail
# Builtins only until gate_use_pinned_tools refuses a shims directory on PATH.
here="${BASH_SOURCE[0]}"
[[ "$here" == */* ]] || here="./$here"
root="$(CDPATH='' cd -- "${here%/*}/.." && pwd -P)"
# shellcheck source=/dev/null
source "$root/gate/gate-lib.sh"
tools=()
while (($# > 0)) && [[ "$1" != -- ]]; do
  tools+=("$1")
  shift
done
if (($# < 2)); then
  echo 'usage: bash gate/run-pinned.sh [<tool>…] -- <command> [<argument>…]' >&2
  exit 2
fi
shift
ROOT="$root" gate_use_pinned_tools ${tools[@]+"${tools[@]}"}
exec "$@"
