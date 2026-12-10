#!/usr/bin/env bash
((BASH_VERSINFO[0] >= 5)) || { echo "✗ $0 requires Bash >= 5, not $BASH_VERSION. Fix: brew install bash; open a fresh shell and rerun repository setup." >&2; exit 1; }
# The full gate for checkboxes (`npm run gate`; /ship and CI run it). The commit hook's fast checks
# first, over the whole working tree (GATE_FULL=1 also lints every Markdown file), then the slow steps.
# Semgrep and OSV-Scanner fail closed when semgrep.dev or api.osv.dev cannot be reached, so they run
# here and in CI, not on the commit or push hooks. The gitleaks range is CI's pull-request selection
# (refs/remotes/origin/main..HEAD). Checkov scans the CloudFormation template.
# Each step runs once.
set -euo pipefail

here="${BASH_SOURCE[0]}"
[[ "$here" == */* ]] || here="./$here"
ROOT="$(CDPATH='' cd -- "${here%/*}/.." && pwd -P)"
cd "$ROOT"
# shellcheck source=gate/gate-lib.sh
source "$ROOT/gate/gate-lib.sh"

GATE_FULL=1 FLEET_DOC_FAST=0 bash .git-hooks/pre-commit
trap 'echo "✗ gate failed" >&2' ERR

# Claude Duet cloud sessions ship no test browser: they set PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD
# and block Playwright's download host (harness-improvements Todoist task 6j3qXFvGP5QhCRP5
# tracks support). There, outside CI, the browser steps below skip with a warning. Anywhere
# else, CI included, a Chromium that cannot launch fails the gate. The opt-out reads as set
# exactly as Playwright and scripts/setup-agent-environment.sh read it.
gate_browser=1
browser_opt_out="${PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD:-}"
if ! browser_error="$(node --input-type=module -e 'try { const { chromium } = await import("playwright"); await (await chromium.launch()).close(); } catch (error) { console.error(String(error?.message ?? error).split("\n")[0]); process.exit(1); }' 2>&1)"; then
  if [[ -z "${CI:-}" && -n "$browser_opt_out" && "$browser_opt_out" != 0 && "$browser_opt_out" != false ]]; then
    gate_browser=0
    echo "⚠ PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=$browser_opt_out and Chromium cannot launch (Claude Duet cloud sessions have no test browser): browser steps skip; CI runs them." >&2
  else
    echo "✗ Playwright Chromium cannot launch: ${browser_error%%$'\n'*}" >&2
    echo "  Fix: npx --no-install playwright install chromium" >&2
    false # fires the ERR trap, which prints the abort line and exits
  fi
fi
browser_step() { # browser_step "label" cmd [args...]: run_step unless the browser steps skip here
  if ((gate_browser)); then run_step "$@"; else echo "⚠ skipped: $1 (no test browser here; CI runs it)" >&2; fi
}

# --- Slow steps (run_step: silent on green, full output + abort on red) ---
# Semgrep and OSV-Scanner stay off the commit hook: both fail closed without their hosts.
run_step "gitleaks (range)" gate_secrets_scan_unpushed
run_step "semgrep" bash scripts/security-scanners.sh semgrep
run_step "osv-scanner" bash scripts/security-scanners.sh osv
run_step "cfn-lint" bash scripts/security-scanners.sh cfn-lint
run_step "checkov" bash scripts/security-scanners.sh checkov
browser_step "smoke scenario" npm run smoke:scenario-contract
run_step "tests" npm test
browser_step "browser tests" npm run test:browser
run_step "astro check (types)" npm run check:ts
run_step "knip"        npm run check:knip
run_step "build"       npm run build
run_step "repository setup" bash scripts/repo-python.sh scripts/test-repo-setup.py

((gate_browser)) || echo "⚠ the browser steps above were skipped; this gate pass does not cover them. CI runs them." >&2
echo "✓ full gate passed"
