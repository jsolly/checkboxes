# shellcheck shell=bash
    # Repository-owned quality gate helpers. Maintain this file in this repository.
    # Source it by a repository-relative path; no external configuration repo is used.
    # Trusted commit dispatch executes a verified hook/library snapshot. Other scripts
    # and dependency lifecycles remain trusted repository code, not sandboxed code.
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

# === Repository-owned hook dispatch =============================================
    # The installer registers an outside-worktree snapshot in this clone's common dir.
    # The dispatcher trusts a complete reviewed hook/library/setup bundle, not a single
    # file or a library supplied through an environment override.
    # Loading this library runs nothing found on PATH, so setup can refuse a shims directory right
    # after sourcing it; gate_hooks_dir asks git for GATE_HOOKS_DIR on first use.
    _repo_gate_lib="${BASH_SOURCE[0]}"
    [[ "$_repo_gate_lib" == */* ]] || _repo_gate_lib="./$_repo_gate_lib"
    _repo_gate_owner="$(CDPATH='' cd -- "${_repo_gate_lib%/*}/.." && pwd -P)"
    _repo_gate_context="$_repo_gate_owner"
    [[ -e "$_repo_gate_context/.git" ]] || _repo_gate_context="$PWD"
    GATE_HOOKS_DIR=''
    gate_hooks_dir() { # sets GATE_HOOKS_DIR
      [[ -n "$GATE_HOOKS_DIR" ]] && return 0
      GATE_HOOKS_DIR="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "$_repo_gate_context" rev-parse --path-format=absolute --git-common-dir)/repo-hooks" ||
        { GATE_HOOKS_DIR=''; return 1; }
    }

    gate_is_hooks_dispatcher() {
      local selected="$1"
      gate_hooks_dir || return 1
      [[ "$selected" == "$GATE_HOOKS_DIR"/versions/*/hooks && -f "$selected/pre-commit" && -f "$selected/pre-push" ]]
    }
    gate_dispatch_hook() {
      local common selected hook="${1:-pre-commit}"
      case "$hook" in
        pre-commit|pre-push) ;;
        *) echo 'Repository hook name is not pre-commit or pre-push.' >&2; exit 1 ;;
      esac
      common="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git rev-parse --path-format=absolute --git-common-dir)" || exit 1
      selected="$(git config --local --type=path --get core.hooksPath)" || exit 1
      [[ "$selected" == "$common/repo-hooks"/versions/*/hooks && -f "$selected/$hook" ]] || { echo 'Repository-owned hooks are not installed; run reviewed repository setup.' >&2; exit 1; }
      exec "$selected/$hook"
    }

    # === Committing tree =============================================================
# Git runs a hook at the top level of the tree it is committing, but an absolute core.hooksPath
# other than the dispatcher runs ANOTHER checkout's copy: Claude desktop writes the primary's value,
# made absolute, into each linked worktree's config.worktree on every rebind
# (anthropics/claude-code#88747), so a primary on a relative .git-hooks yields <primary>/.git-hooks.
# ROOT = cwd's git top level when the shim sits in a checkout (a hook, `npm run gate`, a hand run
# from any checkout of the repo); otherwise the shim's tree (a non-git copy, even one nested
# inside another repo). When that tree's own hook is a different file, gate_dispatch_hook runs it
# only if trusted; it sources its own gate-lib, and `-ef` is true there, so it cannot loop.
gate_enter_committing_tree() { # <shim path>
      local shim_root cwd_root
      shim_root="$(CDPATH='' cd -- "$(dirname "$1")/.." && pwd -P)"
      ROOT="$shim_root"
      if cwd_root="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git rev-parse --show-toplevel 2>/dev/null)"; then
        ROOT="$cwd_root"
      fi
      gate_hooks_dir || exit 1
      if [[ "$shim_root" != "$ROOT" && "$shim_root" != "$GATE_HOOKS_DIR"/bundles/* ]]; then
        gate_dispatch_hook "$(basename "$1")"
      fi
      cd "$ROOT"
      GATE_COMMITTING_TREE="$ROOT"
    }

    # === Pre-commit gate ============================================================
# The gate fires at COMMIT time, not push time: every worktree commit runs the
# full quality gate, and GitHub Actions CI is the server-side
# backstop for anything a `git commit -n` bypass or a skipped merge/rebase lets past.
# Semgrep and osv-scanner run in required PR security jobs and standalone scanner modes.
# Secrets, markdown-lint-on-change, docs-only fast path, banner + failure trap are
# keyed off `git diff --cached` (the staged index). DEFINITIONS ONLY — no side
# effects on source.

gate__on_commit_err() {
  echo "✗ pre-commit gate failed — commit aborted (use 'git commit -n' only to bypass a WIP commit; CI still gates the push)" >&2
}

# The gitleaks release this gate pins. CI installs and downloads gitleaks from the .mise.toml pin
# and its mise.lock entries: the range scan in .github/workflows/ci.yml reads its archive URL and
# checksum there, and installs the binary only when it matches GATE_GITLEAKS_BIN_SHA256_LINUX_ARM64
# below. Releases differ in their default rules, so a scan on another release can pass here and fail
# in CI, or the reverse. Update this release and the binary hashes, which verify the binary on PATH,
# together with the .mise.toml gitleaks pin and its mise.lock entries.
GATE_GITLEAKS_VERSION=8.24.2
GATE_GITLEAKS_BIN_SHA256_DARWIN_ARM64=c75ea6f594e0a857efa1220fa08088b55e1465a32ab00cfc7aa2ec64cec031fe
GATE_GITLEAKS_BIN_SHA256_LINUX_X64=64805175c8f88959587ba6afc58210401088206a27ba582cfbb98791137d6208
GATE_GITLEAKS_BIN_SHA256_LINUX_ARM64=455494f14c34ee5394fa0eef6af986d0eebbabc16aca5be0bdc9bdd62518eb03

# Verify the bytes on PATH before returning a path that a scanner or installer will execute.
# These are hashes of the binaries extracted from the checksum-verified official release archives.
gate__verify_gitleaks_bin() { # <binary> [<hint>]: <hint> ends the mismatch refusal (default: the setup fix)
  local platform expected actual uname
  uname="$(gate__system_tool uname)" || return 1
  platform="$("$uname" -s)/$("$uname" -m)"
  case "$platform" in
    Darwin/arm64) expected="$GATE_GITLEAKS_BIN_SHA256_DARWIN_ARM64" ;;
    Linux/x86_64) expected="$GATE_GITLEAKS_BIN_SHA256_LINUX_X64" ;;
    Linux/aarch64|Linux/arm64) expected="$GATE_GITLEAKS_BIN_SHA256_LINUX_ARM64" ;;
    *) echo "✗ gitleaks binary verification is unsupported on $platform. Fix: run the gate on linux-x64, linux-arm64 or macos-arm64, the platforms GATE_GITLEAKS_BIN_SHA256_* and mise.lock cover" >&2; return 1 ;;
  esac
  if [[ ! "$expected" =~ ^[0-9a-f]{64}$ ]]; then
    echo "✗ gitleaks binary checksum is missing or invalid for $platform. Fix: set its GATE_GITLEAKS_BIN_SHA256_* in gate/gate-lib.sh to the SHA-256 of the gitleaks binary extracted from the checksum-verified official v$GATE_GITLEAKS_VERSION release archive, never of a binary already on this machine" >&2
    return 1
  fi
  actual="$(gate__sha256_stdin <"$1")" || return 1
  if [[ "$actual" != "$expected" ]]; then
    printf '✗ gitleaks checksum mismatch for %q (%s): it is not the official %s release binary. %s\n' "$1" "$platform" "$GATE_GITLEAKS_VERSION" "${2:-Fix: $(gate__cli_hint gitleaks), then put the export PATH line it prints first on PATH}" >&2
    return 1
  fi
}

# Print the gitleaks on PATH once its bytes match the pinned GATE_GITLEAKS_VERSION release hash, before
# it runs. Every caller runs gate_use_pinned_tools gitleaks first, which refuses shims and puts the
# recorded mise.lock gitleaks first on PATH; the hash is the trust anchor on top of that. Anything
# else is refused with the fix, never scanned with. This lookup never installs tools.
gate_gitleaks_bin() {
  local bin
  bin="$(type -P gitleaks)" || {
    echo "✗ gitleaks is not on PATH. Fix: call gate_use_pinned_tools gitleaks before gate_gitleaks_bin" >&2
    return 1
  }
  gate__verify_gitleaks_bin "$bin" || return 1
  printf '%s' "$bin"
}

# Staged secrets scan: gitleaks over the index (what the commit will capture), not a
# ref range. `--pre-commit --staged` is gitleaks' documented pre-commit mode ("scan
# staged commits"). Fail-loud if the pinned gitleaks is absent.
# That mode runs `git diff --staged` itself and takes no git options, so a path .gitattributes marks
# -diff, or one holding a NUL byte, reached it as "Binary files differ" and went unread. CI's range
# scan passes --text; here git reads attributes from a tree whose only .gitattributes is `* diff`,
# which shows every path as text (and drops committed diff drivers). $GIT_DIR/info/attributes still
# outranks that tree, and a git older than GIT_ATTR_SOURCE ignores it, so a staged path git would
# still show as binary refuses the commit rather than pass unread. Without --no-color, --verbose
# also prints the text on either side of a redacted match.
gate_secrets_scan_staged() {
  local gl blob tree numstat added deleted path unread=""
  echo "• gitleaks (staged)"
  gl="$(gate_gitleaks_bin)" || exit 1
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
  GIT_ATTR_SOURCE="$tree" "$gl" git --no-banner --no-color --redact --verbose --pre-commit --staged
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
# elsewhere stay on the full gate. Callers list paths with --no-renames so a rename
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
# runs the full gate with no special-casing.
# Force the full gate with:  FLEET_DOC_FAST=0 git commit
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
  # Any other core.hooksPath is how this hook ran without the dispatcher (Hook dispatch): a
  # package.json prepare that resets the primary to .git-hooks on every npm ci, which Claude desktop
  # then writes into each worktree as <primary>/.git-hooks. Say so on every commit; do not block.
  local hooks_path
  hooks_path="$(git config --type=path --get core.hooksPath 2>/dev/null || true)"
  if [[ -n "$hooks_path" && "$hooks_path" != /dev/null ]] && ! gate_is_hooks_dispatcher "$hooks_path"; then
    echo "⚠ core.hooksPath is '$hooks_path', not the dispatcher $GATE_HOOKS_DIR: a checked-out fork head can run its own hooks here. Fix: run reviewed scripts/setup-agent-environment.sh, and remove any package.json prepare that sets core.hooksPath." >&2
  fi
  # (1) Merge / rebase / cherry-pick in progress: the commits being replayed were
  # already gated on their original authoring; re-running the full battery N times per
  # `--continue` is prohibitive and buys nothing. Conflict resolution CAN introduce a
  # secret, so still run the cheap staged scan, then pass.
  if [[ "$FLEET_DOC_FAST" != 0 ]] && { [ -e "$gitdir/MERGE_HEAD" ] || [ -e "$gitdir/CHERRY_PICK_HEAD" ] \
     || [ -d "$gitdir/rebase-merge" ] || [ -d "$gitdir/rebase-apply" ]; }; then
    trap 'gate__on_commit_err' ERR
    gate_secrets_scan_staged
    echo "▶ merge/rebase in progress — skipping the full gate (replayed commits were already gated; CI validates the result)"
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
  gate_markdown_lint_staged
  if gate__docs_only_staged; then
    echo "▶ pre-commit ($GATE_REPO): docs-only change — skipping the full gate."
    exit 0
  fi
  # The gate steps validate the WORKING TREE; the commit captures the STAGED content.
  # For a whole-tree commit these are identical; when only part of the tree is staged
  # they can diverge — warn (don't block: hard-blocking reinvents the clean-tree guard
  # at the worst hook, and a stash dance is fragile). CI validates the exact commit.
  if ! git diff --quiet 2>/dev/null; then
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
# Setup and dispatch launchers must carry the normal first-command floor.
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

# === Pinned tools ===============================================================
# Every CLI/runtime a gate or deploy invokes must resolve to a REPO-SCOPED version, never the
# machine-global one on $PATH. The fix differs by tool class. Project-local tools run from
# node_modules/.bin, and each repo's committed .npmrc sets `yes=false`, so any `npx <tool>` that
# is not installed locally fails closed ("npx canceled due to missing packages") instead of
# fetching <tool>@latest; `npx --yes` is the explicit opt-in. System CLIs, Node included, run from
# the install directories repository setup records for the .mise.toml and mise.lock pins
# (gate_use_pinned_tools, below), which requires each tool's exact mise.lock version.

# === Pinned tools (install-only version manager) =================================
# .mise.toml and mise.lock pin the system CLIs. The version manager runs only at install time:
# repository setup installs the locked tools once and records each tool's install directory, one absolute
# directory per line, in <git common dir>/pinned-tools/<digest> (gate_pinned_tools_record). Hooks,
# gates, deploy scripts and npm scripts put those directories on PATH and never call the version manager
# or its shims: each of its calls that loads a config, a shim included, writes $MISE_STATE_DIR/tracked-configs.
# Every linked worktree of a clone shares the record. A pin change changes the digest, so the gate
# refuses until setup runs again. Each refusal names its fix.

# A system tool's absolute path, looked up only in the system directories, never on the caller's PATH:
# gate_use_pinned_tools puts the recorded directories first on PATH, so a sha256sum, shasum or uname
# planted beside a tool there would otherwise vouch for that tool's own bytes.
gate__system_tool() { # <name> → absolute path
  local bin
  if ! bin="$(PATH=/usr/bin:/bin:/usr/sbin:/sbin command -v "$1")" || [[ "$bin" != /* ]]; then
    echo "✗ $1 is not in /usr/bin, /bin, /usr/sbin or /sbin; the gate runs it only from there. Fix: install the system $1" >&2
    return 1
  fi
  printf '%s' "$bin"
}

gate__sha256_stdin() { # → hex digest of stdin
  local sum hasher
  if hasher="$(gate__system_tool sha256sum 2>/dev/null)"; then
    sum="$("$hasher")" || return 1
  elif hasher="$(gate__system_tool shasum 2>/dev/null)"; then
    sum="$("$hasher" -a 256)" || return 1
  else
    echo "✗ neither sha256sum nor shasum is in /usr/bin, /bin, /usr/sbin or /sbin, so no SHA-256 can be checked. Fix: install the system sha256sum (coreutils) or shasum (perl)" >&2
    return 1
  fi
  printf '%s' "${sum%% *}"
}

# The record path for the current pins: <git common dir>/pinned-tools/<sha256 of .mise.toml + mise.lock>.
gate_pinned_tools_record() { # [<root>]
  local root="${1:-${ROOT:-$PWD}}" common digest file
  for file in .mise.toml mise.lock; do
    [[ -f "$root/$file" ]] || { printf '✗ pinned tools: %q is missing. Fix: git -C %q checkout -- %s\n' "$root/$file" "$root" "$file" >&2; return 1; }
  done
  common="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    git -C "$root" rev-parse --path-format=absolute --git-common-dir)" || {
    printf '✗ pinned tools: %q is not a Git checkout, so it has no pinned-tools record. Fix: run this from a clone of the repository\n' "$root" >&2
    return 1
  }
  digest="$(cat "$root/.mise.toml" "$root/mise.lock" | gate__sha256_stdin)" || return 1
  printf '%s/pinned-tools/%s' "$common" "$digest"
}

# Write the pinned-tools record for <root>: one checked install directory per line, at the digest
# path, mode 0600, replaced atomically. Setup and CI's check-mise-installs.sh both write through
# this, so the record has one format and one writer. <rerun> is what each refusal's Fix: runs once the
# cause is fixed, in the caller's own context (setup: setup itself; CI: the job), never setup from CI.
gate_write_pinned_tools_record() { # <root> <rerun> <dir>…
  # Checked before any shift: a call missing <rerun> or every <dir>, or the old <root> <dir>… form
  # (whose first directory does not start with "rerun "), must never record <root> or a directory.
  if (($# < 3)) || [[ "$2" != "rerun "* ]]; then
    echo "✗ pinned tools: gate_write_pinned_tools_record needs <root>, a <rerun> that starts with \"rerun \" and at least one install directory; nothing was recorded. Fix: call it as gate_write_pinned_tools_record <root> \"rerun …\" <dir>…" >&2
    return 1
  fi
  local root="$1" rerun="$2" record tmp="" dir
  shift 2
  for dir in "$@"; do
    gate__check_pinned_dir "$dir" "Fix: point MISE_DATA_DIR at a plain absolute directory that is not a shims directory, then $rerun" || return 1
  done
  record="$(gate_pinned_tools_record "$root")" || return 1
  if ! mkdir -p -- "${record%/*}" || ! tmp="$(mktemp "$record.XXXXXX")" ||
    ! printf '%s\n' "$@" >"$tmp" || ! mv -f -- "$tmp" "$record"; then
    [[ -z "$tmp" ]] || rm -f -- "$tmp"
    printf '✗ pinned tools: cannot write %q. Fix: make %q a writable directory, then %s\n' "$record" "${record%/*}" "$rerun" >&2
    return 1
  fi
}

# The exact version mise.lock pins for <tool>; exactly one lock entry must name it.
gate__locked_version() { # <root> <tool> [<hint>]: <hint> ends the refusal (default: the pin-maintenance fix)
  local versions
  versions="$(awk -v plain="[[tools.$2]]" -v quoted="[[tools.\"$2\"]]" '
    $0 == plain || $0 == quoted { inside = 1; next }
    /^\[/ { inside = 0 }
    inside && /^version = "[^"]+"$/ { sub(/^version = "/, ""); sub(/"$/, ""); print; inside = 0 }
  ' "$1/mise.lock")" || return 1
  if [[ -z "$versions" || "$versions" == *$'\n'* ]]; then
    # The tool comes from .mise.toml and what it found from mise.lock, both of which a pull request
    # can change, so each prints escaped.
    printf '✗ pinned tools: mise.lock must hold exactly one entry for %q (found: %q). %s\n' "$2" "${versions:-none}" "${3:-Fix: edit the pin in .mise.toml, run 'mise lock', then rerun repository setup}" >&2
    return 1
  fi
  printf '%s' "$versions"
}

# The version <bin> reports for <tool>, read from its own version output.
gate__reported_version() { # <tool> <bin> [<hint>]: <hint> ends the refusals (default: the setup fix)
  local out pattern hint="${3:-Fix: bash scripts/setup-agent-environment.sh}"
  local -a args=(--version)
  case "$1" in
    node) pattern='^v([0-9][0-9.]*)$' ;;
    gitleaks) args=(version); pattern='^v?([0-9][0-9.]*)$' ;;
    uv) pattern='^uv ([0-9][0-9.]*)( |$)' ;;
    jq) pattern='^jq-([0-9][0-9.]*)$' ;;
    zizmor) pattern='^zizmor ([0-9][0-9.]*)$' ;;
    osv-scanner) pattern='^osv-scanner version: ([0-9][0-9.]*)' ;;
    # The tool comes from .mise.toml in setup, which a pull request can change, so it prints escaped.
    *) printf '✗ pinned tools: no version check for %q. Fix: add a pattern for %q to gate__reported_version in gate/gate-lib.sh\n' "$1" "$1" >&2; return 1 ;;
  esac
  out="$("$2" "${args[@]}")" || { printf '✗ pinned tools: %q %s failed. %s\n' "$2" "${args[*]}" "$hint" >&2; return 1; }
  # A multi-line report (OSV-Scanner's) is read as one line.
  out="${out//$'\n'/ }"
  [[ "$out" =~ $pattern ]] || { printf '✗ pinned tools: cannot read a version from %q %s: %q. %s\n' "$2" "${args[*]}" "$out" "$hint" >&2; return 1; }
  printf '%s' "${BASH_REMATCH[1]}"
}

# A pinned-tool install directory must be absolute and exist, and hold no character PATH (:), the
# export line setup prints and appends to $CLAUDE_ENV_FILE (" $ ` \) or the one-directory-per-line
# record cannot carry (any control character: a newline splits a record line, and a carriage return
# or escape survives in the record and corrupts or disguises the printed export line): a ':' in a
# PATH entry splits it and puts an empty entry, the current directory, on PATH. It is never a shims
# directory. Setup checks each directory before recording it; the reader checks it again.
#
# The control-character rule is byte-exact, whatever the caller's locale ([[:cntrl:]] is not: under
# LC_ALL=C it misses a raw 0x9b, CSI, and U+009B): read as bytes, the name may hold only printable
# ASCII (0x20-0x7e) and well-formed UTF-8 sequences (Unicode's Table 3-7) other than the C1 controls
# U+0080-U+009F and the line and paragraph separators U+2028 and U+2029 (which [[:cntrl:]] refused
# under a UTF-8 locale). So every C0 byte, DEL, C1 control (UTF-8 encoded or a raw byte), U+2028,
# U+2029 and any byte outside a well-formed sequence (an overlong form or a surrogate included) is
# refused, while a name such as "café" or "日本" passes, although a UTF-8 continuation byte may lie in
# 0x80-0x9f (日 is e6 97 a5). Other format characters, such as the bidi controls, are not refused.
# The body is a subshell, so LC_ALL=C ends with it: a local LC_ALL would make Bash reapply the caller's
# value on return, and warn on every call when that names a locale that is not installed.
gate__check_pinned_dir() ( # <dir> [<hint>]: <hint> ends each refusal (default: the setup fix)
  # Bytes, not characters, for the whole check and its refusal: the byte ranges below match bytes
  # only under the C locale, and printf %q there escapes every byte outside printable ASCII.
  LC_ALL=C
  hint="${2:-Fix: bash scripts/setup-agent-environment.sh}" t=$'[\x80-\xbf]'
  carried='^([ -~]'                          # printable ASCII
  carried+=$'|\xc2[\xa0-\xbf]'               # U+00A0-U+00BF: U+0080-U+009F, the C1 controls, left out
  carried+=$'|[\xc3-\xdf]'"$t"               # U+00C0-U+07FF
  carried+=$'|\xe0[\xa0-\xbf]'"$t"           # U+0800-U+0FFF
  carried+=$'|[\xe1\xe3-\xec\xee\xef]'"$t$t" # U+1000-U+1FFF, U+3000-U+CFFF and U+E000-U+FFFF
  carried+=$'|\xe2[\x81-\xbf]'"$t"           # U+2040-U+2FFF
  carried+=$'|\xe2\x80[\x80-\xa7\xaa-\xbf]'  # U+2000-U+203F: U+2028 and U+2029 left out
  carried+=$'|\xed[\x80-\x9f]'"$t"           # U+D000-U+D7FF, no surrogates
  carried+=$'|\xf0[\x90-\xbf]'"$t$t"         # U+10000-U+3FFFF
  carried+=$'|[\xf1-\xf3]'"$t$t$t"           # U+40000-U+FFFFF
  carried+=$'|\xf4[\x80-\x8f]'"$t$t"         # U+100000-U+10FFFF
  carried+=')*$'
  if [[ "$1" != /* || ! -d "$1" ]]; then
    why="is not an existing absolute directory"
  elif gate__is_shims_dir "$1"; then
    why="is a shims directory, whose tools run the version manager"
  elif [[ "$1" == *[:\"\$\`\\]* || ! "$1" =~ $carried ]]; then
    why="holds a character PATH or the export line cannot carry"
  else
    return 0
  fi
  # The one refusal prints the name escaped (printf %q), so a control character in it cannot rewrite
  # the line that refuses it.
  printf '✗ pinned tools: install directory %q %s. %s\n' "$1" "$why" "$hint" >&2
  return 1
)

# Require <bin> to be <tool> at exactly its mise.lock version. The secrets scanner's bytes are checked
# against the pinned hash before it runs at all, its version report included.
gate__require_locked_version() { # <root> <tool> <bin> [<hint>]: <hint> ends the refusal (default: the setup fix)
  local want have hint="${4:-Fix: bash scripts/setup-agent-environment.sh}"
  want="$(gate__locked_version "$1" "$2")" || return 1
  if [[ "$2" == gitleaks ]]; then gate__verify_gitleaks_bin "$3" "${4:-}" || return 1; fi
  have="$(gate__reported_version "$2" "$3" "${4:-}")" || return 1
  # The locked version comes from mise.lock, which a pull request can change, so it prints escaped; the
  # reported one is digits and dots (gate__reported_version's patterns).
  [[ "$have" == "$want" ]] || {
    printf '✗ pinned tools: %q reports %s %s, but mise.lock pins %s %q. %s\n' "$3" "$2" "$have" "$2" "$want" "$hint" >&2
    return 1
  }
}

# <path> with repeated slashes squeezed and trailing ones removed, so /a//b/ reads as /a/b.
gate__trimmed_path() { # <path>
  local path="$1"
  while [[ "$path" == *//* ]]; do path="${path//\/\//\/}"; done
  [[ "$path" == / ]] || path="${path%/}"
  printf '%s' "$path"
}

# The physical directory <dir> names, links, . and .. followed (a relative <dir> from the working
# directory); fails when it is not a directory. Builtins only.
gate__physical_dir() { # <dir>
  local dir="$1"
  [[ "$dir" == /* ]] || dir="./$dir"
  (CDPATH='' cd -P -- "$dir" 2>/dev/null && pwd -P)
}

# True for a shims directory, at its usual path under any data directory or at the one the version
# manager uses for this environment (its data directory: MISE_DATA_DIR, else under XDG_DATA_HOME,
# else ~/.local/share). Repeated and trailing slashes are ignored. An existing <dir> is also resolved:
# a link to a shims directory, …/shims/. or the same directory as the manager's own is one too.
gate__is_shims_dir() { # <dir>
  local dir own physical
  dir="$(gate__trimmed_path "$1")"
  [[ -n "$dir" ]] || return 1
  own="${MISE_DATA_DIR:-${XDG_DATA_HOME:-${HOME:-}/.local/share}/mise}/shims"
  [[ "$dir" == */mise/shims || "$dir" == mise/shims || "$dir" == "$(gate__trimmed_path "$own")" ]] && return 0
  physical="$(gate__physical_dir "$dir")" || return 1
  [[ "$physical" == */mise/shims ]] && return 0
  [[ -d "$own" && "$physical" -ef "$own" ]]
}

# Refuse a shims directory anywhere on PATH: a shim runs the version manager, which writes its state.
# PATH is split from NUL-terminated input, so an entry holding a newline stays one entry. An entry
# that starts with ~ is refused too: Bash expands it when it looks a command up, other programs do
# not, so it cannot be resolved here and might name a shims directory.
gate_refuse_mise_shims() { # [<hint>]: <hint> replaces the shims entry's Fix: (default: the shell-profile fix)
  local entry found=0 tilde=0
  local -a entries
  IFS=: read -r -d '' -a entries < <(printf '%s\0' "$PATH") || true
  for entry in "${entries[@]}"; do
    if [[ "$entry" == "~"* ]]; then
      printf '✗ PATH entry %q starts with ~, which only Bash expands, so it cannot be checked for a shims directory.\n' "$entry" >&2
      tilde=1
      continue
    fi
    gate__is_shims_dir "$entry" || continue
    printf '✗ PATH holds the shims directory %q. Tools run from their install directories, never through a shim.\n' "$entry" >&2
    found=1
  done
  ((tilde == 0)) || echo "  Fix: write each such PATH entry as an absolute path." >&2
  ((found == 0)) || echo "  ${1:-Fix: remove it from PATH (drop the shims activation from your shell profile, or the line that adds it), then use the export PATH line repository setup printed.}" >&2
  ((found == 0 && tilde == 0))
}

# Put the recorded pinned-tool directories first on PATH, then require each named tool (a mise.lock
# name: node, uv, gitleaks, zizmor, osv-scanner, jq) to resolve inside them at exactly its mise.lock version.
# GATE_PINNED_PATH holds the recorded directories as one PATH prefix (setup prints it).
gate_use_pinned_tools() { # [<tool>…]
  local root="${ROOT:-$PWD}" record dir entry tool bin joined kept=""
  local -a dirs entries
  local -A recorded=()
  gate_refuse_mise_shims || return 1
  record="$(gate_pinned_tools_record "$root")" || return 1
  if [[ ! -f "$record" ]]; then
    printf '✗ pinned tools: no record for the current .mise.toml and mise.lock (%q). The pins changed since setup, or setup never ran in this clone.\n' "$record" >&2
    echo "  Fix: bash scripts/setup-agent-environment.sh" >&2
    return 1
  fi
  mapfile -t dirs <"$record"
  ((${#dirs[@]} > 0)) || { printf '✗ pinned tools: record %q is empty. Fix: bash scripts/setup-agent-environment.sh\n' "$record" >&2; return 1; }
  for dir in "${dirs[@]}"; do
    gate__check_pinned_dir "$dir" || return 1
    recorded[$dir]=1
  done
  # Recorded directories go first exactly once, so repeated calls do not grow PATH. An empty entry
  # (the current directory) is kept as it is; it is never a recorded directory.
  IFS=: read -r -d '' -a entries < <(printf '%s\0' "$PATH") || true
  for entry in "${entries[@]}"; do
    [[ -n "$entry" && -n "${recorded[$entry]:-}" ]] || kept+=":$entry"
  done
  joined=""
  for dir in "${dirs[@]}"; do joined+="${joined:+:}$dir"; done
  export PATH="$joined$kept"
  GATE_PINNED_PATH="$joined"
  for tool in "$@"; do
    bin="$(type -P "$tool")" || {
      echo "✗ pinned tools: $tool is not in any recorded directory or on PATH. Fix: bash scripts/setup-agent-environment.sh" >&2
      return 1
    }
    [[ -n "${recorded[$(dirname "$bin")]:-}" ]] || {
      printf '✗ pinned tools: %s resolves to %q, outside the recorded pinned directories. Fix: bash scripts/setup-agent-environment.sh\n' "$tool" "$bin" >&2
      return 1
    }
    gate__require_locked_version "$root" "$tool" "$bin" || return 1
  done
  (($# == 0)) || echo "• pinned tools: $* (mise.lock versions)" >&2
}

# Repair guidance for the pinned scanner; setup owns dependency installation.
gate__cli_hint() {
  echo "run reviewed scripts/setup-agent-environment.sh to install repo-pinned $1"
}
