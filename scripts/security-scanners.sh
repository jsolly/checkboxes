#!/usr/bin/env bash
((BASH_VERSINFO[0] >= 5)) || { echo "✗ $0 requires Bash >= 5, not $BASH_VERSION. Fix: brew install bash; open a fresh shell and rerun repository setup." >&2; exit 1; }
# Pinned scanners for the gate, standalone use and security CI.
# zizmor, osv-scanner and uv are .mise.toml pins, run from PATH (mise's shims locally,
# mise-action's install directories in CI). Semgrep, cfn-lint and Checkov are PyPI packages pinned
# here and run through the pinned uv. Checkov is CloudFormation-only.
set -euo pipefail

here="${BASH_SOURCE[0]}"
[[ "$here" == */* ]] || here="./$here"
ROOT="$(CDPATH='' cd -- "${here%/*}/.." && pwd -P)"
cd "$ROOT"
# shellcheck source=gate/gate-lib.sh
source "$ROOT/gate/gate-lib.sh"

SEMGREP_VERSION=1.184.0
CFN_LINT_VERSION=1.60.0
# 3.3.x exits 0 on a missing -f path, so the files are required before the scan.
CHECKOV_VERSION=3.3.18

run_uv_tool() {
  local distribution="$1"
  shift
  gate_require_tools uv
  uvx --from "$distribution" "$@"
}

cmd_zizmor() {
  gate_require_tools zizmor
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

cmd_checkov() {
  local template="config/aws/static-assets/template.json"
  local config="config/quality/checkov.yml"
  [[ -f "$template" ]] || { echo "✗ missing CloudFormation template $template" >&2; return 1; }
  [[ -f "$config" ]] || { echo "✗ missing Checkov config $config — refuse to scan without it" >&2; return 1; }
  run_uv_tool "checkov==${CHECKOV_VERSION}" checkov --config-file "$config" -f "$template"
}

cmd_osv() {
  local bin
  [[ -f package-lock.json ]] || { echo "✗ missing package-lock.json" >&2; return 1; }
  gate_require_tools osv-scanner
  bin="$(type -P osv-scanner)"
  # Dispositions live in the Python checker. It passes an empty config so a
  # branch-supplied osv-scanner ignore file cannot hide findings.
  bash scripts/repo-python.sh scripts/osv-dispositions.py --scanner "$bin"
}

case "${1:-}" in
  zizmor) cmd_zizmor ;;
  cfn-lint) cmd_cfn_lint ;;
  semgrep) cmd_semgrep ;;
  osv) cmd_osv ;;
  checkov) cmd_checkov ;;
  *)
    echo "usage: scripts/security-scanners.sh {zizmor|cfn-lint|semgrep|osv|checkov}" >&2
    exit 2 ;;
esac
