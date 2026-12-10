# shellcheck shell=bash
    # Repository-owned quality gate helpers. Maintain this file in this repository.
    # Source it by a repository-relative path; no external configuration repo is used.
    # Git runs .git-hooks straight from the working tree (setup sets core.hooksPath).
    # Requires Bash >= 5. Call gate_enter_committing_tree before gate_begin_commit.

    # === Bash floor ==================================================================
# The fleet requires Bash >= 5. macOS /bin/bash is 3.2, and a shell that skipped ~/.zprofile resolves
# bare `bash` to it; this source then prints the fix and fails, so the caller stops. 3.2 parses a
# sourced file one command at a time, so this block stays first and 3.2-parseable, and everything
# below may use Bash 5. `bash -n` is not proof: tests/test-gate-lib.sh sources it under /bin/bash.
GATE_BASH_MIN=5
if [ "${BASH_VERSINFO[0]:-0}" -lt "$GATE_BASH_MIN" ]; then
  echo "✗ $0 is running Bash $BASH_VERSION; the fleet requires Bash >= $GATE_BASH_MIN and will not continue on it." >&2
  echo "  Fix: brew install bash; \install Bash >= 5 and rerun this repository setup; open a new shell." >&2
  return 1 2>/dev/null || exit 1
fi

# === Committing tree =============================================================
# Setup sets core.hooksPath to the relative .git-hooks, so Git runs each checkout's own hooks. Claude
# desktop, though, writes the primary's value, made absolute, into each linked worktree's config.worktree
# on every rebind (anthropics/claude-code#88747), so a linked worktree's commit can run the primary's copy.
# ROOT = cwd's git top level when the shim sits in a checkout (a hook, `npm run gate`, a hand run
# from any checkout of the repo); otherwise the shim's tree (a non-git copy). When ROOT is another tree
# than the shim's, this hands over to that tree's own hook of the same name; that hook sources its own
# gate-lib and its shim is ROOT's, so it does not hand over again.
gate_enter_committing_tree() { # <shim path> [<hook arguments>…]: the hook is named like the shim; its arguments are for the hand-off
      local shim="$1" shim_root cwd_root hook own
      hook="${shim##*/}"
      [[ "$shim" == */* ]] || shim="./$shim"
      shift
      shim_root="$(CDPATH='' cd -- "${shim%/*}/.." && pwd -P)"
      ROOT="$shim_root"
      if cwd_root="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git rev-parse --show-toplevel 2>/dev/null)"; then
        ROOT="$cwd_root"
      fi
      if [[ "$shim_root" != "$ROOT" ]]; then
        own="$ROOT/.git-hooks/$hook"
        [[ -x "$own" ]] || { echo "✗ $ROOT has no executable .git-hooks/$hook to gate its own tree" >&2; exit 1; }
        # stdin, which pre-push reads, passes through exec.
        [[ "$own" -ef "$shim" ]] || exec "$own" "$@"
      fi
      cd "$ROOT"
      GATE_COMMITTING_TREE="$ROOT"
    }

    # === Pre-commit gate ============================================================
# The commit hook runs the fast checks. `npm run gate` (gate/run.sh) adds the slow ones: a gitleaks
# range over refs/remotes/origin/main..HEAD, Semgrep p/default, the OSV-Scanner lockfile scan, Checkov
# on the CloudFormation template, then tests, browser checks, types, knip and the build. Semgrep and
# OSV-Scanner stay off this fast path and off pre-push; both fail closed when semgrep.dev or
# api.osv.dev cannot be reached. GitHub Actions CI runs the full gate and the Semgrep and OSV jobs.
# Secrets, markdown-lint-on-change, docs-only fast path, banner + failure trap are
# keyed off `git diff --cached` (the staged index). DEFINITIONS ONLY — no side
# effects on source.

gate__on_commit_err() {
  if [[ "${GATE_FULL:-0}" == 1 ]]; then
    echo "✗ commit checks failed" >&2
  else
    echo "✗ pre-commit gate failed — commit aborted (use 'git commit -n' only to bypass a WIP commit; CI still gates the push)" >&2
  fi
}

# Staged secrets scan: gitleaks over the index (what the commit will capture), not a
# ref range. `--pre-commit --staged` is gitleaks' documented pre-commit mode ("scan
# staged commits"). Fail-loud if gitleaks is absent.
# That mode runs `git diff --staged` itself and takes no git options, so a path .gitattributes marks
# -diff, or one holding a NUL byte, reached it as "Binary files differ" and went unread. CI's range
# scan passes --text; here git reads attributes from a tree whose only .gitattributes is `* diff`,
# which shows every path as text (and drops committed diff drivers). $GIT_DIR/info/attributes still
# outranks that tree, and a git older than GIT_ATTR_SOURCE ignores it, so a staged path git would
# still show as binary refuses the commit rather than pass unread. Without --no-color, --verbose
# also prints the text on either side of a redacted match.
gate_secrets_scan_staged() {
  local blob tree numstat added deleted path unread=""
  # Nothing staged (`npm run gate` on a clean index, as in CI): nothing to scan; pre-push and CI scan ranges.
  git diff --cached --quiet && return 0
  echo "• gitleaks (staged)"
  gate_require_tools gitleaks || exit 1
  blob="$(printf '* diff\n' | git hash-object -w --stdin)" || exit 1
  tree="$(printf '100644 blob %s\t.gitattributes\n' "$blob" | git mktree)" || exit 1
  numstat="$(GIT_ATTR_SOURCE="$tree" git diff --cached --numstat --diff-filter=d)" || exit 1
  while IFS=$'\t' read -r added deleted path; do
    [ "$added$deleted" != -- ] || unread+="  $path"$'\n'
  done <<<"$numstat"
  if [ -n "$unread" ]; then
    printf '✗ gitleaks cannot read these staged paths, which git still shows as binary:\n%s  Fix: drop their -diff from %s, or upgrade git to 2.41 or newer (it is %s), which honors GIT_ATTR_SOURCE.\n' \
      "$unread" "$(git rev-parse --git-path info/attributes)" "$(git --version)" >&2
    exit 1
  fi
  GIT_ATTR_SOURCE="$tree" gitleaks git --no-banner --no-color --redact --verbose --pre-commit --staged
}

# Full-gate range: commits on HEAD that refs/remotes/origin/main does not contain, the selection CI
# uses for a pull request. Missing origin/main fails closed (status 3). Log options match that CI
# scan (--text, remerge, no color, no textconv). Pre-push keeps its own per-ref selection, including
# --root, and does not call this. A merge with three or more parents is refused: remerge shows
# nothing for it, so a secret only that merge introduces would pass unread.
gate_secrets_scan_unpushed() {
  local range="refs/remotes/origin/main..HEAD" merges
  git rev-parse -q --verify refs/remotes/origin/main >/dev/null || {
    echo "✗ the range scan starts at refs/remotes/origin/main, which is missing. Fix: git fetch origin main:refs/remotes/origin/main" >&2
    exit 3
  }
  echo "• gitleaks (range)"
  gate_require_tools gitleaks || exit 1
  merges="$(git rev-list --min-parents=3 "$range")" || {
    echo "✗ gitleaks cannot list the commits of $range" >&2
    exit 3
  }
  if [[ -n "$merges" ]]; then
    echo "✗ gitleaks cannot read a merge with three or more parents in $range" >&2
    exit 1
  fi
  gitleaks git --no-banner --no-color --redact --verbose \
    --log-opts="--text --diff-merges=remerge --no-color --no-textconv ${range}"
}

# Markdown lint when any path on stdin (added/changed, one per line) is authored
# Markdown. lint-md.sh lints the whole working tree once. A symlink contains a path,
# not authored Markdown: its target is checked when that regular file changes, so
# inspect the index mode (index == HEAD for the clean-tree branch check).
gate__markdown_lint_paths() {
  local f
  while IFS= read -r f; do
    case "$f" in *.md | *.mdx | *.markdown)
      [[ "$(git ls-files --stage -- "$f")" == 120000\ * ]] && continue
      echo "• markdown lint"
      bash "$ROOT/scripts/lint-md.sh"
      return ;;
    esac
  done
  return 0
}

# Markdown lint when the STAGED set touches markdown. Note lint-md.sh lints
# working-tree files, not the index — the partial-staging warning in
# gate_begin_commit covers the (rare, solo-dev) case where they diverge.
gate_markdown_lint_staged() {
  gate__markdown_lint_paths < <(git diff --cached --name-only --diff-filter=ACMRT)
}

# Docs-only allow-list over newline-separated paths on stdin. Conservative: root
# *.md, Markdown and images under docs/, .github/*.md, LICENSE. Code under docs/,
# site content under src/ (in-app wiki pages, tuning constants), and nested Markdown
# elsewhere get the commit checks. Callers list paths with --no-renames so a rename
# contributes its old path too (src/x.ts -> docs/x.md is a code deletion, not a docs change).
gate__docs_only_paths() { # → 0 when every path is docs
  local f
  while IFS= read -r f; do
    case "$f" in
      docs/*.md | docs/*.mdx | docs/*.markdown | docs/*.png | docs/*.jpg | docs/*.jpeg | docs/*.gif | docs/*.svg | docs/*.webp) ;;
      .github/*.md) ;;
      *.md | *.mdx | *.markdown) [ "${f%/*}" = "$f" ] || return 1 ;;
      LICENSE | LICENSE.*) ;;
      *) return 1 ;;
    esac
  done
  return 0
}

# Docs-only fast path over the STAGED set.
# An empty staged diff is handled earlier in gate_begin_commit (a message-only
# amend / empty commit), so here a non-empty list is assumed; `git diff --cached`
# works on an unborn branch too (diffs vs the empty tree), so the initial commit
# runs the commit checks with no special-casing.
# Force the commit checks with:  FLEET_DOC_FAST=0 git commit
gate__docs_only_staged() { # → 0 when the fast path applies
  local files
  [ "${FLEET_DOC_FAST:-1}" = "1" ] || return 1
  files="$(git diff --cached --name-only --no-renames)" || return 1
  [ -n "$files" ] || return 1
  gate__docs_only_paths <<<"$files"
}

# gate_begin_commit: the pre-commit preamble in one call. Skips the full
# battery on the two states where re-running it is wrong or wasteful, then runs the
# staged secrets/markdown/docs-only steps and arms the failure trap; the shim runs its
# repo-specific steps after. Calls `exit 0` itself on every skip path.
gate_begin_commit() { # <repo-name>
  GATE_REPO="$1"
  local gitdir
  if [ -z "${GATE_COMMITTING_TREE:-}" ] || [ "$GATE_COMMITTING_TREE" != "${ROOT:-}" ]; then
    echo "✗ $GATE_REPO: .git-hooks/pre-commit must call gate_enter_committing_tree \"\${BASH_SOURCE[0]}\" right after sourcing gate-lib and must not reassign ROOT — otherwise a linked worktree commit can gate another checkout's tree (anthropics/claude-code#88747)" >&2
    exit 1
  fi
  # FLEET_DOC_FAST=0 (set by this repository's `npm run gate`) is an explicit full working-tree
  # check, including after commit when the index is empty. Ordinary Git hooks keep skips.
  local FLEET_DOC_FAST="${FLEET_DOC_FAST:-1}"
  gitdir="$(git rev-parse --git-dir 2>/dev/null || echo .git)"
  # (1) Merge / rebase / cherry-pick in progress: the commits being replayed were
  # already gated on their original authoring; re-running the full battery N times per
  # `--continue` is prohibitive and buys nothing. Conflict resolution CAN introduce a
  # secret, so still run the cheap staged scan, then pass.
  if [[ "$FLEET_DOC_FAST" != 0 ]] && { [ -e "$gitdir/MERGE_HEAD" ] || [ -e "$gitdir/CHERRY_PICK_HEAD" ] \
     || [ -d "$gitdir/rebase-merge" ] || [ -d "$gitdir/rebase-apply" ]; }; then
    trap 'gate__on_commit_err' ERR
    gate_secrets_scan_staged
    echo "▶ merge/rebase in progress — skipping the commit checks (replayed commits were already gated; CI validates the result)"
    exit 0
  fi
  # (2) Nothing staged vs HEAD: a message-only `--amend` or an empty commit — no new
  # tree to validate. (A CONTENT amend has a non-empty staged diff and runs the full
  # gate below, correctly — it produces a new tree.)
  if [[ "$FLEET_DOC_FAST" != 0 ]] && git diff --cached --quiet 2>/dev/null; then
    echo "▶ no staged changes vs HEAD — skipping the gate (message-only amend / empty commit)"
    exit 0
  fi
  # Arm the failure trap BEFORE the first real check so a gitleaks / markdown-lint
  # failure also prints the standard "commit aborted" line.
  trap 'gate__on_commit_err' ERR
  gate_secrets_scan_staged
  if [[ "${GATE_FULL:-0}" == 1 ]]; then # gate/run.sh: lint every Markdown file
    echo "• markdown lint"
    bash "$ROOT/scripts/lint-md.sh"
  else
    gate_markdown_lint_staged
  fi
  if gate__docs_only_staged; then
    echo "▶ pre-commit ($GATE_REPO): docs-only change — skipping the commit checks."
    exit 0
  fi
  # The gate steps validate the WORKING TREE; the commit captures the STAGED content.
  # For a whole-tree commit these are identical; when only part of the tree is staged
  # they can diverge — warn (don't block: hard-blocking reinvents the clean-tree guard
  # at the worst hook, and a stash dance is fragile). CI validates the exact commit.
  if [[ "${GATE_FULL:-0}" != 1 ]] && ! git diff --quiet 2>/dev/null; then
    echo "⚠ unstaged changes present — the gate validates the WORKING TREE; the commit captures STAGED content. CI validates the exact commit."
  fi
  echo "▶ pre-commit gate ($GATE_REPO)"
}

# --- run_step: silent on green, full output on red ---------------------------
# Run a quality step quietly: print only the "• label" header on success, and
# dump the captured stdout+stderr (plus the failing label/exit code) only on
# failure. This is where the token/noise savings come from — a green commit prints
# step headers, not the build's per-chunk/per-route/per-image enumeration.
# Use for FAST, NOISY-on-success steps (build, lint, typecheck, validate, fast
# unit tests). Do NOT wrap long-running or streaming steps (deploys, E2E suites,
# anything you want live progress on) — call those directly so they aren't
# buffered into a silent multi-minute wait. Under `set -e` the `if` guard lets us
# capture the exit code instead of aborting mid-step, and a bare `run_step …`
# call still aborts the gate (firing the ERR trap) on failure.
run_step() { # run_step "label" cmd [args...]
  local label="$1"; shift
  printf '• %s\n' "$label"
  # Capture the command's real exit code via `|| _rc=$?` — an `if _out=$(...)` form
  # would reset $? to 0 after the `if`, silently reporting every failure as success
  # (a gate that passes broken code). The `||` also keeps `set -e` from aborting here
  # so we reach the dump; the explicit `return "$_rc"` then re-fails the gate.
  local _out _rc=0
  _out="$("$@" 2>&1)" || _rc=$?
  [ "$_rc" -eq 0 ] && return 0
  printf '%s\n' "$_out" >&2
  printf '✗ step failed: %s (exit %d)\n' "$label" "$_rc" >&2
  return "$_rc"
}

# === Bash floor on entrypoints ===================================================
# Sourced helpers and CI-only scripts are exempt by explicit repository path.
# Setup and hook launchers must carry the normal first-command floor.
GATE_BASH_FLOOR_EXEMPTIONS=(gate/gate-lib.sh scripts/check-actions.sh scripts/ci-verified-tree.sh)
GATE_BASH_FLOOR_LINE='((BASH_VERSINFO[0] >= '"$GATE_BASH_MIN"')) || { echo "✗ $0 requires Bash >= '"$GATE_BASH_MIN"', not $BASH_VERSION. Fix: brew install bash; open a fresh shell and rerun repository setup." >&2; exit 1; }'

# Print why <file> (tracked at repo-relative <rel>) breaks the floor, or nothing. A file with a
# non-Bash shebang (sh, zsh, python, …) is not a Bash entrypoint; a *.sh with no shebang is a
# sourced helper the caller must exempt by name.
gate__bash_floor_violation() { # <rel> <file>
  local rel="$1" f="$2" shebang first
  [[ -f "$f" ]] || { echo "is tracked but not a regular file"; return; }
  shebang="$(head -1 -- "$f")"
  if [[ "$shebang" == "#!/bin/bash" ]]; then
    echo "its #!/bin/bash shebang pins macOS Bash 3.2 — use #!/usr/bin/env bash"; return
  elif [[ "$shebang" != '#!'* ]]; then
    echo "has no shebang (exempt a sourced helper by name)"; return
  elif [[ "$shebang" != "#!/usr/bin/env bash" ]]; then
    if [[ "$shebang" =~ [^[:alnum:]_]bash([^[:alnum:]_]|$) ]]; then
      echo "its shebang \`$shebang\` is not exactly #!/usr/bin/env bash"
    fi
    return  # any other interpreter is not a Bash entrypoint
  fi
  first="$(tail -n +2 -- "$f" | grep -vE '^[[:space:]]*(#|$)' | head -1)"
  if [[ "$rel" == .git-hooks/pre-commit && "$first" != "$GATE_BASH_FLOOR_LINE" ]]; then
    # A shim may skip the floor line when sourcing gate-lib is its first command (after set): the
    # source refuses 3.2 before anything else parses.
    first="$(tail -n +2 -- "$f" | grep -vE '^[[:space:]]*(#|$)|^set -' | head -1)"
    [[ "$first" =~ ^source[[:space:]]+[^#]*gate/gate-lib\.sh ]] || echo "opens with neither the Bash floor line nor a gate/gate-lib.sh source (after set), so 3.2 may misparse before a refusal"
    return
  fi
  [[ "$first" == "$GATE_BASH_FLOOR_LINE" ]] || echo "first command is not the Bash floor line: $GATE_BASH_FLOOR_LINE"
}

# Check every tracked Bash entrypoint in the current repo: each tracked *.sh plus each tracked file
# whose first line is a bash shebang. Content is read from the working tree, as every other gate step
# reads it; a tracked path missing there, and a symlink, are skipped (a symlink's tracked target is
# checked as itself). Template copies and paths matching an <exempt glob> (a Bash pattern over the
# repo-relative path, e.g. 'scripts/lib/*') are skipped. Prints each violation and returns 1 if any.
# Every gated repo tracks its .git-hooks/pre-commit, so a scan that does not find it is broken, not
# clean: that fails closed.
gate_check_bash_floor() { # [<exempt glob>…]
  local top rel glob why bad=0 rc
  local shebang_re='^#!.*[^[:alnum:]_]bash([^[:alnum:]_]|$)'  # no \b: Apple git's regex engine lacks it
  local -a hits sh_files
  local -A cands=()
  top="$(git rev-parse --show-toplevel)" || return 1
  # NUL-separated, so no path is C-quoted or split. git grep exits 1 when nothing matches.
  mapfile -d '' -t hits < <(git -C "$top" -c submodule.recurse=false grep -lzE "$shebang_re" -- ':(top)*')
  rc=0; wait "$!" || rc=$?  # never a bare failing command: callers run under set -e
  ((rc <= 1)) || { echo "✗ bash floor: git grep failed (exit $rc) — cannot list Bash entrypoints" >&2; return 1; }
  mapfile -d '' -t sh_files < <(git -C "$top" ls-files -z -- '*.sh')
  wait "$!" || { echo "✗ bash floor: git ls-files failed — cannot list Bash entrypoints" >&2; return 1; }
  for rel in "${hits[@]}"; do
    if head -1 -- "$top/$rel" | grep -qE "$shebang_re"; then cands[$rel]=1; fi
  done
  if [[ -z "${cands[.git-hooks/pre-commit]:-}" ]]; then
    echo "✗ bash floor: discovery found no .git-hooks/pre-commit in $top (untracked, or the shebang scan broke) — every gated repo tracks its gate shim" >&2
    return 1
  fi
  for rel in "${sh_files[@]}"; do cands[$rel]=1; done
  while IFS= read -r -d '' rel; do
    [[ ! -L "$top/$rel" && -e "$top/$rel" ]] || continue
    for glob in "${GATE_BASH_FLOOR_EXEMPTIONS[@]}" "$@"; do
      # shellcheck disable=SC2053  # glob is a pattern on purpose
      [[ "$rel" == $glob ]] && continue 2
    done
    why="$(gate__bash_floor_violation "$rel" "$top/$rel")"
    [[ -z "$why" ]] || { echo "✗ $rel: $why" >&2; bad=1; }
  done < <(printf '%s\0' "${!cands[@]}" | sort -z)
  ((bad == 0)) || { echo "  Fix: open each with #!/usr/bin/env bash, then the floor line as its first command." >&2; return 1; }
}

# === Tools ======================================================================
# .mise.toml and mise.lock pin the system CLIs (node, uv, gitleaks, zizmor, osv-scanner, jq). They run the
# usual way: through mise's shims or activated PATH locally (setup installs them and prints the shims
# PATH line), and from mise-action's install directories in CI. mise picks each tool's mise.lock version.
gate_require_tools() { # <tool>…: fail loudly, naming the fix, when a tool is not on PATH
  local tool missing=0
  for tool in "$@"; do
    type -P "$tool" >/dev/null && continue
    echo "✗ $tool is not on PATH. Fix: bash scripts/setup-agent-environment.sh, then run the export PATH line it prints (mise's shims)" >&2
    missing=1
  done
  ((missing == 0))
}
