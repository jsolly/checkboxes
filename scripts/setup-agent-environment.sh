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
  local platform tool version paths dir found
  local -a tools listed dirs=()
  local -A seen=()
  case "$(uname -s) $(uname -m)" in
    'Linux x86_64') platform=linux-x64 ;;
    'Linux aarch64' | 'Linux arm64') platform=linux-arm64 ;;
    'Darwin arm64') platform=macos-arm64 ;;
    *) echo "✗ mise.lock has no platform for $(uname -s) $(uname -m)" >&2; exit 1 ;;
  esac
  # Every tool .mise.toml names, bare or quoted, from its [tools] table.
  mapfile -t tools < <(awk '
    /^\[/ { inside = ($0 == "[tools]"); next }
    inside && match($0, /^("[^"]+"|[A-Za-z0-9_.:\/-]+)[ \t]*=/) {
      key = substr($0, 1, RLENGTH); sub(/[ \t]*=$/, "", key); gsub(/"/, "", key); print key
    }' .mise.toml)
  ((${#tools[@]} > 0)) || { echo '✗ .mise.toml names no tools' >&2; exit 1; }
  for tool in "${tools[@]}"; do
    # A tool with no lock entry fails here; one without this platform's build was not installed.
    version="$(gate__locked_version "$root" "$tool")"
    if ! grep -qxF -e "[tools.$tool.\"platforms.$platform\"]" -e "[tools.\"$tool\".\"platforms.$platform\"]" mise.lock; then
      echo "• $tool $version: mise.lock has no $platform build; not installed on this host"
      continue
    fi
    # A bare name resolves through .mise.toml and the lock (locked = true refuses an exact
    # version the lock records only under a shorter specifier, such as node 24). The version
    # check below still requires the exact mise.lock version.
    paths="$(mise bin-paths "$tool")"
    mapfile -t listed <<<"$paths"
    found=""
    for dir in "${listed[@]}"; do
      gate__check_pinned_dir "$dir" "($tool@$version, as mise bin-paths printed it)" || exit 1
      [[ ! -x "$dir/$tool" ]] || found="$dir/$tool"
      [[ -n "${seen[$dir]:-}" ]] || { seen[$dir]=1; dirs+=("$dir"); }
    done
    [[ -n "$found" ]] || { echo "✗ no executable $tool in the $tool@$version install directories: ${listed[*]:-none}" >&2; exit 1; }
    gate__require_locked_version "$root" "$tool" "$found" "(the $tool@$version install)" || exit 1
  done
  # An empty record would put nothing first on PATH while setup reported success.
  ((${#dirs[@]} > 0)) || { echo "✗ no pinned tool in mise.lock has a $platform build, so there is nothing to record" >&2; exit 1; }
  gate_write_pinned_tools_record "$root" "${dirs[@]}" || exit 1
)

# shellcheck source=/dev/null
source gate/gate-lib.sh
# The gate refuses a shims directory on PATH, by name or as the same directory as mise's own; stop
# before running anything else, hooks included.
gate_refuse_mise_shims
# Installation validates the complete reviewed bundle before writing hook state.
# It runs no dependency lifecycle script. Unreviewed setup cannot upgrade hooks.
bash scripts/repo-python.sh scripts/repo-hooks.py install --root "$root"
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
bash scripts/repo-python.sh scripts/repo-hooks.py verify --root "$root"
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
