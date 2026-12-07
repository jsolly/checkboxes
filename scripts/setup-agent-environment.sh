#!/usr/bin/env bash
((BASH_VERSINFO[0] >= 5)) || { echo "✗ $0 requires Bash >= 5, not $BASH_VERSION. Fix: brew install bash; open a fresh shell and rerun repository setup." >&2; exit 1; }
set -euo pipefail
here="${BASH_SOURCE[0]}"
[[ "$here" == */* ]] || here="./$here"
root="$(CDPATH='' cd -- "${here%/*}/.." && pwd -P)"
cd "$root"
# A fresh Linux cloud image may not have the public tool manager. Install only
# this pinned, checksum-verified upstream binary; never pipe a remote script to a shell.
install_public_mise() (
  existing="$(command -v mise 2>/dev/null || true)"
  if [[ -n "$existing" && -x "$existing" ]]; then
    "$existing" --version >/dev/null
    exit 0
  fi
  local_version=2026.9.12
  destination='/usr/local/bin/mise'
  case "$(uname -s) $(uname -m)" in
    'Linux x86_64') asset="mise-v${local_version}-linux-x64"; expected=e79ae57945034903aee8aa2ea66b4c7ca9cd4f4edd5a8a78a589cbae6d0f428a ;;
    'Linux aarch64' | 'Linux arm64') asset="mise-v${local_version}-linux-arm64"; expected=f344c6961190ed2f68e595ed7cb4f03c36c17812bd608886bec799a3082180ff ;;
    *) echo 'Install mise on this host, then rerun repository setup. See docs/development.md.' >&2; exit 1 ;;
  esac
  [[ ! -e "$destination" && ! -L "$destination" ]] || { echo 'A mise destination already exists outside PATH; inspect it before setup.' >&2; exit 1; }
  scratch="$(mktemp -d)"
  trap 'rm -rf "$scratch"' EXIT
  curl --fail --silent --show-error --location --retry 3 --connect-timeout 10 --max-time 120 --retry-max-time 360 \
    "https://github.com/jdx/mise/releases/download/v${local_version}/${asset}" -o "$scratch/mise"
  bash "$root/scripts/repo-python.sh" -c \
    'import hashlib, pathlib, sys; actual = hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest(); sys.exit(0 if actual == sys.argv[2] else "Downloaded mise checksum does not match the repository pin")' \
    "$scratch/mise" "$expected"
  chmod 0755 "$scratch/mise"
  "$scratch/mise" --version >/dev/null
  if [[ -w "$(dirname "$destination")" ]]; then
    install -m 0755 "$scratch/mise" "$destination"
  else
    sudo -n install -m 0755 "$scratch/mise" "$destination"
  fi
  command -v mise >/dev/null || { echo 'mise was installed in /usr/local/bin; put that directory on PATH before retrying setup.' >&2; exit 1; }
)

# Git runs .git-hooks straight from each checkout's working tree: a relative hooksPath resolves against
# the tree running the hook, so every linked worktree runs its own. A worktree-scoped value (Claude desktop
# writes one) gets the same setting.
git config --local core.hooksPath .git-hooks
while IFS= read -r line; do
  [[ "$line" == worktree\ * ]] || continue
  worktree="${line#worktree }"
  scoped="$(git -C "$worktree" config --show-scope --get core.hooksPath 2>/dev/null)" || continue
  [[ "$scoped" != worktree$'\t'* ]] || git -C "$worktree" config --worktree core.hooksPath .git-hooks
done < <(git worktree list --porcelain)
install_public_mise
mise trust "$root/.mise.toml"
mise install --locked
mise reshim
# The tools run through mise's shims, which pick each tool's mise.lock version.
shims="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/shims"
[[ -d "$shims" ]] || { echo "✗ mise made no shims directory at $shims. Fix: set MISE_DATA_DIR to mise's data directory, then rerun bash scripts/setup-agent-environment.sh" >&2; exit 1; }
export PATH="$shims:$PATH"
# shellcheck disable=SC2016  # the line keeps $PATH for the shell that runs it
shims_line="$(printf 'export PATH="%s:$PATH"' "$shims")"
if [[ -f package-lock.json ]]; then
  npm ci
fi
# PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD is Playwright's own opt-out, set by any value but empty, 0 or
# false, compared exactly as Playwright does (so FALSE counts as set). Claude's cloud sessions set it and block the browser download host, so the gate's browser
# steps skip there; CI runs them.
skip_browser="${PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD:-}"
if [[ -n "$skip_browser" && "$skip_browser" != 0 && "$skip_browser" != false ]]; then
  echo "⚠ PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=$skip_browser: Chromium not installed; the gate skips the steps that launch it here and CI runs them." >&2
elif [[ -x node_modules/.bin/playwright ]]; then
  node_modules/.bin/playwright install chromium
fi
# Installs run lifecycle scripts; fail loudly if one pointed Git at other hooks.
hooks_path="$(git config --local --get core.hooksPath || true)"
[[ "$hooks_path" == .git-hooks ]] || { printf '✗ core.hooksPath is %q after the installs, not .git-hooks: a lifecycle script changed it. Fix: remove that script, then rerun bash scripts/setup-agent-environment.sh\n' "$hooks_path" >&2; exit 1; }
# Each new shell needs mise's shims on PATH (or mise activated in the shell profile).
if [[ -n "${CLAUDE_ENV_FILE:-}" ]] && ! grep -qxF -e "$shims_line" "$CLAUDE_ENV_FILE" 2>/dev/null; then
  printf '%s\n' "$shims_line" >>"$CLAUDE_ENV_FILE"
  echo "Appended mise's shims PATH line to $CLAUDE_ENV_FILE."
fi
echo 'Repository environment ready; no private configuration repository is required.'
echo "Put mise's shims on PATH in each new shell (or activate mise in your shell profile):"
printf '%s\n' "$shims_line"
