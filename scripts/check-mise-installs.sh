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
gate_refuse_mise_shims "Fix: keep add_shims_to_path: false on every mise-action step, and add no shims directory to PATH in any earlier step of the job" || exit 1

# The version manager's own default data directory: MISE_DATA_DIR, else under XDG_DATA_HOME, else ~/.local/share.
installs="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/installs"
# Every refusal CI can reach here names the job's own fix, never repository setup: a lock entry, the
# job's data directory, its mise-action step, the installed release, or gitleaks' pins and hashes.
ci_lock_fix="Fix: commit a mise.lock with exactly one entry for each tool this check names, regenerated from .mise.toml's pins, then rerun this job"
ci_dir_fix="(installed by this job's mise-action step). Fix: give the job a MISE_DATA_DIR that is a plain absolute directory with no control, colon or other PATH-breaking character, then rerun this job"
# The workflow contract test already requires add_shims_to_path: false and cache: false on each
# mise-action step, and a tool missing from its install_args fails above, so a wrong or failing
# version names the causes left.
ci_version_fix="(installed by this job's mise-action step). Fix: if .mise.toml or mise.lock moved this tool's pin, rerun this job; otherwise the installed release is not the locked one: find which earlier step replaced it"
# A gitleaks whose bytes are not the pinned release: the pins disagree, or an earlier step replaced it.
ci_gitleaks_fix="(installed by this job's mise-action step). Fix: keep gitleaks' pin in .mise.toml and mise.lock in step with GATE_GITLEAKS_VERSION and its GATE_GITLEAKS_BIN_SHA256_* hashes in gate/gate-lib.sh; if they already agree, treat this binary as untrusted and find which earlier step replaced it"
failed=0
dirs=()
declare -A seen=()
for tool in "$@"; do
  want="$(gate__locked_version "$ROOT" "$tool" "$ci_lock_fix")" || { failed=1; continue; }
  bin="$(type -P "$tool")" || {
    echo "✗ $tool is not on PATH after mise-action installed it. Fix: add $tool to the install_args of the job's mise-action step before this check, with add_shims_to_path: false" >&2
    failed=1
    continue
  }
  if [[ "$bin" != "$installs"/*/"$want"/* ]]; then
    # The locked version comes from mise.lock, which a pull request can change, so it prints escaped.
    printf "✗ %s resolves to %q, not to the %s %q install under %q. Fix: add %s to the install_args of the job's mise-action step before this check, with add_shims_to_path: false, and put no other %s on PATH ahead of it\n" "$tool" "$bin" "$tool" "$want" "$installs" "$tool" "$tool" >&2
    failed=1
    continue
  fi
  # The directory is checked before anything in it runs: Bash names a command it cannot execute raw.
  gate__check_pinned_dir "${bin%/*}" "$ci_dir_fix" || { failed=1; continue; }
  fix="$ci_version_fix"
  [[ "$tool" != gitleaks ]] || fix="$ci_gitleaks_fix"
  gate__require_locked_version "$ROOT" "$tool" "$bin" "$fix" || { failed=1; continue; }
  [[ -n "${seen[${bin%/*}]:-}" ]] || { seen[${bin%/*}]=1; dirs+=("${bin%/*}"); }
  echo "✓ $tool $want: $bin"
done
((failed == 0)) || exit 1

gate_write_pinned_tools_record "$ROOT" "rerun this job" "${dirs[@]}"
echo "✓ recorded the pinned tools in $(gate_pinned_tools_record "$ROOT")"
