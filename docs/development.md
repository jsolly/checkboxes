# Development and release

This repository owns its gate, setup, CI and deployment scripts. A separate
configuration repository, private package or global skill installation is not
required. Templates used during migration are examples, not an enforced upstream.

Prerequisites: Git, Bash >= 5 and Python >= 3.11. Install mise on non-Linux hosts;
fresh Linux setup provisions a pinned, checksum-verified public mise binary in
`/usr/local/bin`, using noninteractive sudo only when needed. The repository's `.mise.toml`
owns its tool pins, Node included; `mise.lock` records each tool's download URL and checksum per
platform so installs need no GitHub API lookup. `.mise.toml` sets `locked = true`, so a tool missing from `mise.lock` fails `mise install` with "is not in the lockfile" instead of falling back to that lookup, which proxied cloud sessions refuse. Locked installs work only on the platforms in `lockfile_platforms` in `.mise.toml`; to add a host platform, add it there and rerun `mise lock`. mise also applies `locked` to your global tools when `mise install` runs here, so any global tool not recorded in your own `~/.config/mise/mise.lock` fails it, installed or not; add `locked_scopes = ["project"]` under `[settings]` in your own `~/.config/mise/config.toml` to keep it to project tools. To bump a pin, edit `.mise.toml`, run `mise lock`
and commit both files (`mise lock --bump` for the major-only node pin). A node major bump also
changes `engines.node` in `package.json`, which Vercel reads for the production Node. After `mise lock` and before committing, delete osv-scanner's `provenance.slsa` subtables from
`mise.lock`: mise 2026.9.16 and later refuse to install it while its Aqua registry entry names no
signer, and `scripts/test-osv-dispositions.py` fails the gate if they remain. Recheck the registry on
each osv-scanner bump. Checksums and URLs still pin the download. Semgrep and cfn-lint are
not mise tools: `scripts/security-scanners.sh` pins them and runs them through the pinned uv.

On a reviewed fresh `origin/main` checkout run:

```bash
bash scripts/setup-agent-environment.sh
```

Setup installs repo-owned hooks outside the working tree, provisions the pinned
tools and lockfile dependencies, and installs pinned Chromium when this repo uses
Playwright. Where `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD` is set, as in Claude's cloud
sessions, setup skips Chromium; the gate then skips the steps that launch it,
with a warning, and CI runs them. Anywhere else, CI included, a Chromium that
cannot launch fails the gate. Setup ends by printing one `export PATH=…` line
that puts the [pinned tools](#pinned-tools) first. Run it in each new shell;
setup also appends it to `$CLAUDE_ENV_FILE` when that is set. Then run the full gate:

```bash
npm run gate
```

Use the repository's README and AGENTS.md for its build, test and deployment
commands. A missing prerequisite is a failed setup; report it rather than claiming
that the gate ran. No setup command deploys the application or infrastructure.

## Pinned tools

`.mise.toml` and `mise.lock` pin Node, uv, gitleaks, zizmor, osv-scanner and jq.
mise runs only during repository setup. Every mise command that loads a config,
a shim included, writes `$MISE_STATE_DIR/tracked-configs`. Review fingerprints
read that state, so nothing after setup calls mise.

Setup refuses a shims directory or a `~` entry on PATH before it runs anything
from PATH, installs the hooks, then runs `mise install --locked` and asks
`mise bin-paths` for each tool's install directory. It checks that each
directory holds the tool at its locked version, and checks gitleaks against its
pinned SHA-256 before it runs. It refuses a directory whose name holds a
control character (a carriage return included), `:`, `"`, `$`, a backtick or
`\`. It writes the directories, one per line, to
`<git common dir>/pinned-tools/<digest>`. The digest is the SHA-256 of
`.mise.toml` followed by `mise.lock`. Every worktree of the clone shares the
record, and a pin change needs setup again.

The pre-commit gate, the pre-push gitleaks scan, the Cursor secrets gate and
`scripts/security-scanners.sh` call `gate_use_pinned_tools` in
`gate/gate-lib.sh`. npm scripts such as `check:yaml` run
`bash gate/run-pinned.sh <tool>… -- <command>`. Both put the recorded
directories first on PATH and stop, naming the fix, when:

1. PATH holds a shims directory. Remove it from PATH. A shims directory is a
   `…/mise/shims` path, with any repeated or trailing slashes, or one reached
   through a link, `.` or `..`, or mise's own shims directory
   (`$MISE_DATA_DIR/shims`, else under `$XDG_DATA_HOME` or `~/.local/share`)
   under any name. An entry that starts with `~` is refused too: only Bash
   expands it, so it cannot be checked. Write it as an absolute path.
2. No record matches the current pins. Run setup.
3. The record names a shims directory, or a tool resolves outside the recorded
   directories. Run setup.
4. A tool reports a version other than the one `mise.lock` pins. Run setup.
5. gitleaks's bytes are not the pinned release binary. The hash is taken with
   `sha256sum` or `shasum` and the platform read with `uname`, each from
   `/usr/bin`, `/bin`, `/usr/sbin` or `/sbin` only, never from PATH. Run setup.

CI installs the same pins with `jdx/mise-action`, `add_shims_to_path: false` and
`cache: false`, because a restored tool cache is unverified; the action puts each
tool's install directory on PATH. The step right after each
install clears the `MISE_GITHUB_TOKEN` the action exported, before any later step
runs repository scripts. mise-action itself evaluates the checked-out
`.mise.toml` while the job token is set (on a fork PR, the fork's file), so
never give a job that runs it a write scope or `id-token: write`. The next step runs `scripts/check-mise-installs.sh` with the same tools. It fails the
job unless each tool resolves under mise's installs directory at its `mise.lock`
version, then records those directories as setup does, so CI's gate and scanner
jobs run them through `gate_use_pinned_tools` too. Setup and that script write
the record through one function, `gate_write_pinned_tools_record`. Production
smoke installs Node the same way.

CI's range secrets scan runs in the `ci` job before its mise-action step. It
downloads gitleaks only from the exact release URL that `mise.lock` records for
its single gitleaks version, checks the archive against that entry's checksum,
and installs the binary only once `/usr/bin/sha256sum --check` matches
`GATE_GITLEAKS_BIN_SHA256_LINUX_ARM64` in `gate/gate-lib.sh`.

## Hook trust

The dispatcher lives in this clone's Git common directory, shared only by its
linked worktrees. It registers pre-commit and pre-push. Pre-push runs pinned
gitleaks over each outgoing ref range. New branches require a fetched
`origin/main`; deletions and empty ranges need no history scan. A missing
scanner, unreadable range or finding blocks the push. Semgrep and osv-scanner
run in required PR CI and can be run manually through
`scripts/security-scanners.sh`. Pre-push needs neither scanner nor a network
probe. Reviewed OSV exceptions are recorded in
[security scanning](security-scanning.md). The complete hook/library/setup
bundle must match current reviewed `origin/main`, or a deliberately approved exact
bundle digest. Missing files, symlinks, unreviewed modes and a foreign origin fail
closed. The dispatcher executes a verified snapshot, then runs quality scripts in
the committing checkout. Re-run reviewed setup after changing tool setup on main.

This is hook-registration integrity, not a sandbox. Never check out or execute
third-party/fork PR code in a trusted clone; review its diff through GitHub. Do not
run its npm lifecycle or setup scripts. Use a separate disposable environment when
execution of untrusted code has been explicitly authorized.

After independent semantic/security review of your own gate change, get its exact
digest with `bash scripts/repo-python.sh scripts/repo-hooks.py digest`. Use the installed snapshot's
`approve --root <absolute-repo-root> --digest <reviewed-digest>` command, with actual
values, to approve only those bytes; never approve a fork's bundle. Approvals are
repo-local. Revoke explicit approvals with `git config --local --unset-all
repo.trustedGateBundle`; current reviewed main remains trusted. Changing origin
invalidates the bundle identity. No environment variable selects another library.

The authoritative identity manifest is `config/agents/repository.json`. Current
checkouts refuse a retired root `.repo-independent.json`, including dangling links.
An installed snapshot from before this relocation needs the explicit upgrade flow.
After reviewing the complete candidate hook bundle, run from its repository root:

```bash
digest="$(bash scripts/repo-python.sh scripts/repo-hooks.py digest)" &&
  bash scripts/repo-python.sh scripts/repo-hooks.py approve-upgrade --digest "$digest" &&
  bash scripts/repo-python.sh scripts/repo-hooks.py install &&
  bash scripts/repo-python.sh scripts/repo-hooks.py verify
```

The upgrade reauthorizes the exact old installed snapshot against protected
`origin/main` or an existing repo-local approval, verifies its origin, files, modes,
digest and dispatcher, then approves only the reviewed new digest. It does not
trust an old manifest in the candidate checkout. Once reviewed main has the new
layout, ordinary setup installs it directly, including over a valid old snapshot.
Older checkouts must merge the reviewed migration before rerunning setup.

## Review and integration

Work from fresh main on an isolated branch. Review the actual final diff for bugs,
secrets, security, tests and repository guidelines; use an independent reviewer
for substantial or sensitive changes. Run the required complete local gate before
pushing. Create a same-repository PR; use a draft while approval/work remains.
The owning agent follows the PR through CI, merge and the repository's release
checks using its existing authenticated GitHub session. Keep held PRs in draft
and preserve their existing auto-merge state. A ready, same-repository self PR
into `main` can use native squash auto-merge. Before arming or merging, verify
with the merging connection that the base branch actively requires GitHub
Actions `ci` and `security` (integration ID 15368), the repository allows
squash and auto-merge, and every applicable active ruleset reports
`current_user_can_bypass: never`. If this evidence is missing or unreadable,
leave the PR open and report the blocker. If the connection cannot arm
auto-merge for the exact head, wait for green checks and use a squash merge
pinned to that head instead.

Before a direct merge, read the actual GitHub Actions workflow runs and jobs for
the current PR and head. Require the latest relevant CI attempt's `ci` and
`security` jobs to succeed; matching check names or a success from another SHA
are insufficient. Missing, failed, cancelled, skipped or incomplete jobs hold
the merge. Re-read the PR's draft state, head and target branch before merging;
if the head or target changed, repeat the checks. A head-pinned merge must reject
a newer head. The owning agent follows any armed native auto-merge to completion
and verifies the resulting release. If execution is interrupted, report the PR's
draft/auto-merge state and remaining checks so another agent can resume.

No Actions workflow arms, re-arms or merges PRs. Keep repository Allow auto-merge
enabled, but store no PAT or GitHub App private key for merging in Actions.
Dependabot and third-party PRs require their separately authorized maintenance
flow; the self-PR integration path does not grant that authority.
Never push to the default branch, weaken rulesets, bypass checks or use an
admin merge. Optional
personal review skills may help, but they are not prerequisites for this flow.

Preserve existing code-only Deploy and main-only Production rules.
Never push a `preview/` branch merely to validate this migration. Verify the
intended deployment and exact-release smoke when the repository requires them.

## Vercel Previews

Previews build only for `preview/**` branches; see the Vercel Previews rule in
[AGENTS.md](../AGENTS.md). A Preview does not replace full CI or production smoke.

## Infrastructure and access

This application deploys through Vercel. The repository-owned [static media
stack preparation](aws-static-assets.md) is not applied; infrastructure apply,
upload authority and production cutover remain human-owned. Normal build/gate
checks use local media and make no AWS calls.
Repository setup uses public tools only; it does not log in to AWS, mint agent
credentials or write AWS profiles. The unused vendor OIDC bootstrap is removed
from source. Do not restore a credential-export helper for this application.

Separately authorized agent AWS work uses the provider desktop app's native
`aws_mcp` connection as `agent@jsolly.com` / `AgentMcp`, with AWS Core retained
for knowledge tools. Native OAuth credentials never enter repository scripts.
Named human administrators, Vercel credentials and application environment files
remain separate. Source cleanup does not retire installed helper copies, cached
sessions, saved cloud environments or live IAM trust; those require the existing
capability/provider-isolation acceptance and retirement work.

Repository instructions and access rules are maintained here. Personal home
configuration and optional global skills remain separate and are not installed,
removed or overwritten by repo setup.

## Worktree setup

The committed Cursor and Codex configurations invoke `npm run worktree:init`.
It copies only `.worktreeinclude` entries from the primary checkout, preserving
file modes, then runs the reviewed repository setup for public tools, dependencies
and trusted hooks. Personal worktree hooks are optional.

`npm run check:yaml` runs the pinned yamllint through the pinned uv
(`gate/run-pinned.sh uv`), locally and in CI. Vercel deployments and exact-release production smoke remain
owned by this repo's existing workflows.

## Website updates

The public gallery offers deployment updates without interrupting open tabs.
See [website updates](website-updates.md) for identity, selection confirmation,
asset retention, migration limits and the required browser evidence.
