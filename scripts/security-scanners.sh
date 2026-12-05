#!/usr/bin/env bash
((BASH_VERSINFO[0] >= 5)) || { echo "✗ $0 requires Bash >= 5, not $BASH_VERSION. Fix: brew install bash; open a fresh shell and rerun repository setup." >&2; exit 1; }
# Pinned scanners for commit quality gates, standalone use and security CI.
# zizmor, osv-scanner, gitleaks and uv are .mise.toml pins: each runs from the install directory
# repository setup (or CI's scripts/check-mise-installs.sh) recorded, through gate_use_pinned_tools,
# never through the version manager or its shims. Semgrep and cfn-lint are PyPI packages pinned
# here and run through the pinned uv. gitleaks is also checked against gate/gate-lib.sh's pinned
# release hash before it runs.
set -euo pipefail

here="${BASH_SOURCE[0]}"
[[ "$here" == */* ]] || here="./$here"
ROOT="$(CDPATH='' cd -- "${here%/*}/.." && pwd -P)"
cd "$ROOT"
# shellcheck source=gate/gate-lib.sh
source "$ROOT/gate/gate-lib.sh"

SEMGREP_VERSION=1.184.0
CFN_LINT_VERSION=1.60.0

run_uv_tool() {
  local distribution="$1"
  shift
  gate_use_pinned_tools uv
  uvx --from "$distribution" "$@"
}

cmd_zizmor() {
  gate_use_pinned_tools zizmor
  zizmor --offline --no-progress --color never --persona regular .github
}

cmd_cfn_lint() {
  local template="config/aws/static-assets/template.json"
  [[ -f "$template" ]] || { echo "✗ missing CloudFormation template $template" >&2; return 1; }
  run_uv_tool "cfn-lint==${CFN_LINT_VERSION}" cfn-lint --format parseable "$template"
}

cmd_semgrep() {
  run_uv_tool "semgrep==${SEMGREP_VERSION}" semgrep \
    scan --config p/default --error --metrics=off --disable-version-check
}

cmd_osv() {
  local bin
  [[ -f package-lock.json ]] || { echo "✗ missing package-lock.json" >&2; return 1; }
  gate_use_pinned_tools osv-scanner
  bin="$(type -P osv-scanner)"
  # Dispositions live in the Python checker. It passes an empty config so a
  # branch-supplied osv-scanner ignore file cannot hide findings.
  bash scripts/repo-python.sh scripts/osv-dispositions.py --scanner "$bin"
}

cmd_gitleaks_range() {
  local bin base_ref base range merges
  base_ref="${GITHUB_BASE_REF:-main}"
  if [[ ! "$base_ref" =~ ^[A-Za-z0-9._/-]+$ || "$base_ref" == *".."* ]]; then
    echo "✗ refusing unreadable base ref for the gitleaks range" >&2
    return 1
  fi
  base="refs/remotes/origin/${base_ref}"
  git rev-parse --verify --quiet "$base" >/dev/null \
    || { echo "✗ gitleaks base $base is not in this checkout" >&2; return 1; }
  range="${base}..HEAD"
  merges="$(git rev-list --min-parents=3 "$range")"
  if [[ -n "$merges" ]]; then
    echo "✗ $range holds a merge with three or more parents, which the scan cannot read" >&2
    return 1
  fi
  gate_use_pinned_tools gitleaks
  bin="$(gate_gitleaks_bin)"
  echo "Scanning $range"
  "$bin" git --no-banner --no-color --redact --verbose \
    --log-opts="--text --diff-merges=remerge --no-color --no-textconv ${range}"
}

case "${1:-}" in
  zizmor) cmd_zizmor ;;
  cfn-lint) cmd_cfn_lint ;;
  semgrep) cmd_semgrep ;;
  osv) cmd_osv ;;
  gitleaks-range) cmd_gitleaks_range ;;
  *)
    echo "usage: scripts/security-scanners.sh {zizmor|cfn-lint|semgrep|osv|gitleaks-range}" >&2
    exit 2 ;;
esac
