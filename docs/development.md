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

On a fresh checkout run:

```bash
bash scripts/setup-agent-environment.sh
```

Setup points `core.hooksPath` at the working tree's `.git-hooks` ([Git hooks](#git-hooks)), provisions the pinned
tools and lockfile dependencies, and installs pinned Chromium when this repo uses
Playwright. Where `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD` is set, as in Claude's cloud
sessions, setup skips Chromium; the gate then skips the steps that launch it,
with a warning, and CI runs them. Anywhere else, CI included, a Chromium that
cannot launch fails the gate. Setup ends by printing one `export PATH=…` line
that puts mise's shims, and so the [pinned tools](#pinned-tools), on PATH. Run it
in each new shell, or activate mise in your shell profile; setup also appends it
to `$CLAUDE_ENV_FILE` when that is set. Then run the full gate:

```bash
npm run gate
```

Use the repository's README and AGENTS.md for its build, test and deployment
commands. A missing prerequisite is a failed setup; report it rather than claiming
that the gate ran. No setup command deploys the application or infrastructure.

## Pinned tools

`.mise.toml` and `mise.lock` pin Node, uv, gitleaks, zizmor, osv-scanner and jq.
Setup runs `mise install --locked`; hooks, the gate and scripts then run each
tool the usual way, through mise's shims (or an activated mise) locally, and
the shims pick its `mise.lock` version. Keep the shims ahead of any other copy
of a tool on PATH. A tool missing from PATH stops the gate with the setup fix.

CI installs the same pins with `jdx/mise-action` and `cache: false`, because a
restored tool cache is unverified; the action puts each tool's install directory
on PATH. The step right after each install clears the `MISE_GITHUB_TOKEN` the
action exported, before any later step runs repository scripts. mise-action
itself evaluates the checked-out `.mise.toml` while the job token is set (on a
fork PR, the fork's file), so never give a job that runs it a write scope or
`id-token: write`. Production smoke installs Node the same way.

CI's range secrets scan runs in the `ci` job before its mise-action step, on
pull requests (the range they add to main) and on pushes to main. It downloads
gitleaks only from the exact release URL that `mise.lock` records for its
single gitleaks version and checks the archive against that entry's checksum.

## Git hooks

Local agents are trusted. Setup runs `git config --local core.hooksPath .git-hooks`,
so Git runs `.git-hooks/pre-commit` and `.git-hooks/pre-push` straight from the
working tree, with no snapshot, digest or approval. The path is relative, so each
linked worktree runs its own hooks; setup gives a worktree-scoped `core.hooksPath`
the same value, and fails loudly if a dependency install changed it. Claude desktop
writes the primary's value, made absolute, into each linked worktree
(anthropics/claude-code#88747); `gate_enter_committing_tree` then hands over to the
committing tree's own hook of the same name, so a commit always gates the tree it
commits. A change to a hook or `gate/gate-lib.sh` takes effect on the next
commit, with nothing to approve or reinstall.

Pre-commit runs only the fast checks: the staged gitleaks scan (`gitleaks git
--pre-commit --staged`, offline, from `gate_begin_commit`), markdown lint of
staged Markdown, the Bash floor, Biome, yamllint, actionlint and zizmor. `npm run
gate` (`gate/run.sh`) runs those over the working tree, linting every Markdown
file, then the slow steps: a gitleaks range over `refs/remotes/origin/main..HEAD`
(`gate_secrets_scan_unpushed`, the same log options as CI's pull-request scan),
Semgrep `p/default`, OSV-Scanner's lockfile scan, cfn-lint, Checkov on
`config/aws/static-assets/template.json`, the smoke scenario contract, the tests,
the browser tests, `astro check`, knip, the build and the setup tests. Run it
before push; CI's `ci` job runs it too.

Pre-push runs pinned gitleaks over each outgoing ref range and does not run
Semgrep, OSV-Scanner or Checkov. New branches require a fetched `origin/main`;
deletions and empty ranges need no history scan. A missing scanner, unreadable
range or finding blocks the push. Semgrep needs semgrep.dev and OSV-Scanner needs
api.osv.dev. Both fail closed when those hosts cannot be reached, so the commit
hook and pre-push stay offline. The full gate (run locally and inside the
single required `ci` job) runs both scans and fails when a host is unreachable;
it never skips the scan. Trivy stays
excluded. Reviewed OSV exceptions are recorded in
[security scanning](security-scanning.md). CI is the backstop for everything the
hooks check.

Never check out or execute third-party/fork PR code in a trusted clone; review its
diff through GitHub. Use a separate disposable environment when execution of
untrusted code has been explicitly authorized.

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
Actions `ci` (integration ID 15368), the repository allows
squash and auto-merge, and every applicable active ruleset reports
`current_user_can_bypass: never`. If this evidence is missing or unreadable,
leave the PR open and report the blocker. If the connection cannot arm
auto-merge for the exact head, wait for green checks and use a squash merge
pinned to that head instead.

Before a direct merge, read the actual GitHub Actions workflow runs and jobs for
the current PR and head. Require the latest relevant CI attempt's `ci`
job to succeed; matching check names or a success from another SHA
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
file modes, then runs the repository setup for public tools, dependencies
and hooks. Personal worktree hooks are optional.

`npm run check:yaml` runs the pinned yamllint through the pinned uv's `uvx`,
locally and in CI. Vercel deployments and exact-release production smoke remain
owned by this repo's existing workflows.

## Website updates

The public gallery offers deployment updates without interrupting open tabs.
See [website updates](website-updates.md) for identity, selection confirmation,
asset retention, migration limits and the required browser evidence.
