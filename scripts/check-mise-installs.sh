#!/usr/bin/env bash
((BASH_VERSINFO[0] >= 5)) || { echo "✗ $0 requires Bash >= 5, not $BASH_VERSION. Fix: brew install bash; open a fresh shell and rerun repository setup." >&2; exit 1; }
# CI runs this after each mise-action step and its token clear, with that step's install_args. The step
# adds each tool's install directory to PATH (export_path) and no shims (add_shims_to_path: false);
# this proves every named tool now resolves under the version manager's installs directory at exactly
# its mise.lock version, not to a shim or a tool the runner image preinstalls. Any other result fails
# the job.
# It then records those install directories in the pinned-tools record, as repository setup does
# locally, so the job's gate and scans run them through gate_use_pinned_tools like any clone.
#   check-mise-installs.sh <tool>…   mise.lock names: node, uv, gitleaks, zizmor, osv-scanner, jq
set -euo pipefail
here="${BASH_SOURCE[0]}"
[[ "$here" == */* ]] || here="./$here"
ROOT="$(CDPATH='' cd -- "${here%/*}/.." && pwd -P)"
cd "$ROOT"
(($# > 0)) || { echo "usage: check-mise-installs.sh <tool>…" >&2; exit 2; }
# shellcheck source=/dev/null
source "$ROOT/gate/gate-lib.sh"
gate_refuse_mise_shims || exit 1

# The version manager's own default data directory: MISE_DATA_DIR, else under XDG_DATA_HOME, else ~/.local/share.
installs="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/installs"
failed=0
dirs=()
declare -A seen=()
for tool in "$@"; do
  want="$(gate__locked_version "$ROOT" "$tool")" || { failed=1; continue; }
  bin="$(type -P "$tool")" || {
    echo "✗ $tool is not on PATH after mise-action installed it" >&2
    failed=1
    continue
  }
  if [[ "$bin" != "$installs"/*/"$want"/* ]]; then
    printf '✗ %s resolves to %q, not to the %s %s install under %q\n' "$tool" "$bin" "$tool" "$want" "$installs" >&2
    failed=1
    continue
  fi
  gate__require_locked_version "$ROOT" "$tool" "$bin" "(installed by this job's mise-action step)" || { failed=1; continue; }
  gate__check_pinned_dir "${bin%/*}" "(installed by this job's mise-action step)" || { failed=1; continue; }
  [[ -n "${seen[${bin%/*}]:-}" ]] || { seen[${bin%/*}]=1; dirs+=("${bin%/*}"); }
  echo "✓ $tool $want: $bin"
done
((failed == 0)) || exit 1

gate_write_pinned_tools_record "$ROOT" "${dirs[@]}"
echo "✓ recorded the pinned tools in $(gate_pinned_tools_record "$ROOT")"
