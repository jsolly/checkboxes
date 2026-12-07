#!/usr/bin/env bash
((BASH_VERSINFO[0] >= 5)) || { echo "✗ $0 requires Bash >= 5, not $BASH_VERSION. Fix: brew install bash; open a fresh shell and rerun repository setup." >&2; exit 1; }
set -euo pipefail
# Builtins only until gate_refuse_mise_shims: nothing found on PATH, git included, runs before it, and
# loading gate-lib runs nothing.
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

# mise runs only here, at install time. Every mise call that loads a config writes
# $MISE_STATE_DIR/tracked-configs, so hooks, gates and scripts never call it: they run each tool from
# the install directory recorded below (gate_use_pinned_tools in gate/gate-lib.sh).
record_pinned_tools() (
  local platform tool version label paths dir found installs shown dir_fix
  local -a tools listed dirs=()
  local -A seen=()
  # mise's own installs directory: under MISE_DATA_DIR, else under XDG_DATA_HOME, else ~/.local/share.
  installs="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/installs"
  # What repairs a broken <tool>@<version> install at <path>: delete its version root, which mise
  # install --locked recreates, only when <path> lies inside it. A version root that is a link (mise
  # link) loses only the link, never its target; a path outside the root deletes nothing by hand.
  # A tool's name and version come from .mise.toml and mise.lock, which a pull request can change, so
  # every line here prints them escaped: TOML strings can hold C1 controls such as U+009B (CSI).
  pin_label() { # <tool> <version>
    printf '%q@%q' "$1" "$2"
  }
  reinstall_action() { # <tool> <version> <path>
    local own="$installs/$1/$2"
    if [[ "$3" != "$own" && "$3" != "$own"/* ]]; then
      printf "%q is not under mise's %q, so delete nothing by hand: run mise uninstall %s, then rerun bash scripts/setup-agent-environment.sh, which reinstalls it" "$3" "$own" "$(pin_label "$1" "$2")"
    elif [[ -L "$own" ]]; then
      printf 'remove the link %q (not its target), then rerun bash scripts/setup-agent-environment.sh, which reinstalls it' "$own"
    else
      printf 'delete %q, then rerun bash scripts/setup-agent-environment.sh, which reinstalls it' "$own"
    fi
  }
  reinstall_fix() { # <tool> <version> <path>
    printf 'Fix: %s' "$(reinstall_action "$@")"
  }
  # The Fix: for <tool>'s refused version or bytes at <path>. A reinstall cannot repair a gitleaks whose
  # pin has drifted from gate-lib's release and hashes: it would install the same bytes and refuse again.
  version_fix() { # <tool> <version> <path>
    if [[ "$1" == gitleaks ]]; then
      printf "Fix: first make gitleaks' pin in .mise.toml and mise.lock agree with GATE_GITLEAKS_VERSION and its GATE_GITLEAKS_BIN_SHA256_* hashes in gate/gate-lib.sh; if they already agree, %s" "$(reinstall_action "$@")"
    else
      reinstall_fix "$@"
    fi
  }
  case "$(uname -s) $(uname -m)" in
    'Linux x86_64') platform=linux-x64 ;;
    'Linux aarch64' | 'Linux arm64') platform=linux-arm64 ;;
    'Darwin arm64') platform=macos-arm64 ;;
    *) echo "✗ mise.lock has no platform for $(uname -s) $(uname -m). Fix: run setup on linux-x64, linux-arm64 or macos-arm64; to support $(uname -s) $(uname -m), add it to this case in scripts/setup-agent-environment.sh, to lockfile_platforms in .mise.toml (then run 'mise lock') and to gate__verify_gitleaks_bin's GATE_GITLEAKS_BIN_SHA256_* hashes in gate/gate-lib.sh" >&2; exit 1 ;;
  esac
  # Every tool .mise.toml names, bare or quoted, from its [tools] table.
  mapfile -t tools < <(awk '
    /^\[/ { inside = ($0 == "[tools]"); next }
    inside && match($0, /^("[^"]+"|[A-Za-z0-9_.:\/-]+)[ \t]*=/) {
      key = substr($0, 1, RLENGTH); sub(/[ \t]*=$/, "", key); gsub(/"/, "", key); print key
    }' .mise.toml)
  ((${#tools[@]} > 0)) || { printf '✗ .mise.toml names no tools. Fix: list each pinned tool as name = "version" under a [tools] header in .mise.toml (git -C %q diff -- .mise.toml shows local edits)\n' "$root" >&2; exit 1; }
  for tool in "${tools[@]}"; do
    # A tool with no lock entry fails here; one without this platform's build was not installed.
    version="$(gate__locked_version "$root" "$tool")"
    label="$(pin_label "$tool" "$version")"
    if ! grep -qxF -e "[tools.$tool.\"platforms.$platform\"]" -e "[tools.\"$tool\".\"platforms.$platform\"]" mise.lock; then
      printf '• %q %q: mise.lock has no %s build; not installed on this host\n' "$tool" "$version" "$platform"
      continue
    fi
    # A bare name resolves through .mise.toml and the lock (locked = true refuses an exact
    # version the lock records only under a shorter specifier, such as node 24). The version
    # check below still requires the exact mise.lock version.
    paths="$(mise bin-paths "$tool")"
    mapfile -t listed <<<"$paths"
    found=""
    for dir in "${listed[@]}"; do
      # A missing absolute bin directory is a broken install, which a reinstall repairs. A relative
      # one, existing or not, comes from a relative MISE_DATA_DIR, which a reinstall would recreate
      # just as relative (so a delete Fix would loop); it, a name PATH cannot carry and a shims
      # directory are all fixed in the data directory.
      if [[ "$dir" == /* && ! -d "$dir" ]]; then
        dir_fix="$(reinstall_fix "$tool" "$version" "$dir")"
      else
        dir_fix="Fix: point MISE_DATA_DIR at a plain absolute directory that is not a shims directory, then rerun bash scripts/setup-agent-environment.sh"
      fi
      gate__check_pinned_dir "$dir" "($label, as mise bin-paths printed it). $dir_fix" || exit 1
      [[ ! -x "$dir/$tool" ]] || found="$dir/$tool"
      [[ -n "${seen[$dir]:-}" ]] || { seen[$dir]=1; dirs+=("$dir"); }
    done
    if [[ -z "$found" ]]; then
      printf -v shown ' %q' "${listed[@]}"
      printf '✗ no executable %q in the %s install directories:%s. %s\n' "$tool" "$label" "$shown" "$(reinstall_fix "$tool" "$version" "${listed[0]}")" >&2
      exit 1
    fi
    gate__require_locked_version "$root" "$tool" "$found" "(the $label install). $(version_fix "$tool" "$version" "$found")" || exit 1
  done
  # An empty record would put nothing first on PATH while setup reported success.
  ((${#dirs[@]} > 0)) || { echo "✗ no pinned tool in mise.lock has a $platform build, so there is nothing to record. Fix: add $platform to lockfile_platforms in .mise.toml, run 'mise lock', then rerun setup" >&2; exit 1; }
  gate_write_pinned_tools_record "$root" "rerun bash scripts/setup-agent-environment.sh" "${dirs[@]}" || exit 1
)

# shellcheck source=/dev/null
source gate/gate-lib.sh
# The gate refuses a shims directory on PATH, by name or as the same directory as mise's own; stop
# before running anything else, hooks included.
gate_refuse_mise_shims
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
record_pinned_tools
# From here on, setup runs the tools as everything else does: from the record, never through mise.
ROOT="$root" gate_use_pinned_tools || exit 1
pinned_path="$GATE_PINNED_PATH"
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
# Each new shell needs the pinned tools first on PATH: no shims directory, no mise call.
# shellcheck disable=SC2016  # $PATH expands when the line runs, not here
env_line="$(printf 'case ":$PATH:" in *":%s:"*) ;; *) export PATH="%s:$PATH" ;; esac' "$pinned_path" "$pinned_path")"
if [[ -n "${CLAUDE_ENV_FILE:-}" ]] && ! grep -qxF -e "$env_line" "$CLAUDE_ENV_FILE" 2>/dev/null; then
  printf '%s\n' "$env_line" >>"$CLAUDE_ENV_FILE"
  echo "Appended the pinned-tools PATH line to $CLAUDE_ENV_FILE."
fi
echo 'Repository environment ready; no private configuration repository is required.'
echo 'Put the pinned tools first on PATH in each new shell:'
# shellcheck disable=SC2016  # the printed line keeps $PATH for the shell that runs it
printf 'export PATH="%s:$PATH"\n' "$pinned_path"
