# AGENTS.md

## Ship

Ship profile: `vercel-static`

**Integration: branch → reviewed PR → merge on green `CI / ci`.** The owning agent follows its PR through review, the local gate, exact-head CI and security checks, merge and production verification using its existing GitHub session. For ready, same-repository self PRs, verify the base branch's active, non-bypassable protections with the merging connection before arming or merging. If that evidence is missing, leave the PR open. If the connection cannot arm auto-merge for the exact head, squash-merge with the verified head SHA after the required Actions jobs succeed. Keep held PRs in draft and preserve their existing auto-merge state. No Actions workflow arms or merges PRs, and no merge credential belongs in Actions. Dependabot and third-party PRs need their separately authorized maintenance flow. Follow [local release instructions](docs/development.md). Agents never push to `main`, change rulesets, or admin-merge.

Production URL: <https://www.checkboxes.xyz>

Profile delta: `https://checkboxes.xyz` redirects (308) to the canonical `www` URL.

Production verification follows Vercel READY and the public checkbox behavior smoke.

Local gate before push: `npm run gate`.

The required `ci` job waits for every pull request security scanner. A failed,
cancelled or skipped security scanner fails `ci` before dependency installation.

## Vercel Previews

**Vercel Previews only for `preview/` branches.** Production Git deploys stay on `main`. Vercel's Git integration builds a Preview for a pushed branch named `preview/**` (`vercel.ts` `git.deploymentEnabled`); every other branch builds nothing. The branch's stable Vercel URL tracks its latest push. Agents create or push a `preview/` branch only when John asks, through `/preview-link`.

## Purpose

Checkbox implementation gallery — multiple frameworks and approaches with performance metrics. See `README.md`.

## Frontend stack

Astro renders pages; shared product controls use Svelte + shadcn-svelte.
For new or replaced standard controls, reuse the committed components under
`src/lib/components/ui/` and import their defining files directly. Configure new
components with `components.json` and the repository's pinned shadcn-svelte CLI;
commit generated source and any lockfile changes. Preserve accessible labels,
keyboard operation and focus states, then follow Local UI verification below.
The personal `/shadcn-svelte` skill is an optional aid.

User-directed exception: the ten framework checkbox implementations remain
comparison/teaching examples in their original frameworks, including CSS-only.
Keep their source inputs and isolated `/test/*` benchmark payloads free of shared
gallery UI dependencies. React/Vue/etc packages serve those retained demos.

## Commands

```shell
bash scripts/setup-agent-environment.sh # pinned tools, hooks, npm ci; run the mise shims PATH line it prints
npm run dev
npm run build
npm run preview
npm run generate-stats
```

## Project Rules

- Use `--headed --persistent` when launching playwright-cli for interactive browser sessions. Without `--headed`, it defaults to headless.

## No CDN for app assets

Prefer local npm packages (or same-origin vendored files under `src/vendor/` / `public/`) for implementation JavaScript. Do not load product demo runtimes from jsDelivr, unpkg, or other CDNs. Bundle measurement fails if built test routes still reference remote JS hosts.

## Deployment and access

Vercel owns this app's deployment. The app has no SAM stack or Lambda logging
integration. Build, gate and cloud setup use public tools and need no AWS login.
Keep credentials in local environment variables or gitignored files.

## Local UI verification

No auth — public UI only. For a UI change, inspect the affected route on desktop
and mobile, exercise its checkbox controls and capture screenshots. Check the
browser console for errors. The repo-owned production scenario in
`scripts/production-smoke-scenario.mjs` defines the release browser checks.

- **Dev server:** `npm run dev` (Astro; use the URL printed on start, typically <http://localhost:4321>)
- **Auth:** none — public pages only. No `DEFAULT_USER` / `DEFAULT_PASSWORD`.

## Production smoke

The **Production smoke** workflow is a separate post-deployment gate. It waits
for the intended production release and verifies the public browser flow with
`npm run smoke:production`. The URL is pinned in
`scripts/production-smoke-scenario.mjs`; the workflow uses no deployment secrets.
Vercel Git deployment and the existing PR CI checks remain unchanged.

`/ship` must wait for the exact release's Production smoke run to succeed and
record its URL. Missing, failed, cancelled, skipped or timed-out runs are not
success. If the automatic trigger is missing, dispatch the workflow on `main`
with the full expected release SHA and a unique request ID, then follow that
specific run. Preserve `production-smoke-artifacts/` diagnostics when a check fails.

## Verified-tree CI

PRs run the full CI suite. Post-merge CI reuses a successful PR run only when
its recorded checkout tree exactly matches the landed tree, using
the repo-owned `scripts/ci-verified-tree.sh`. Missing proof runs full CI;
manual runs always validate. Job names and deployment triggers stay intact.
Canonical contract: [local CI helper](scripts/ci-verified-tree.sh).

## Dependabot CI

Dependabot pull requests run the same required `ci` job as every other pull
request on `opened`, `synchronize`, and `reopened`. That job is the secrets
scan, the complete repository gate, and the accessibility audit. A `labeled`
event runs that job only when the added label is `ow-ci`; every other label
defers and reports `ci-deferred`, which cannot satisfy the required `ci` check.
Do not apply `ow-ci` in place of those events. Skipped or absent checks never
authorize a dependency merge.

## Git hooks

This repo owns `gate/gate-lib.sh` and `.git-hooks/`. Setup sets
`core.hooksPath` to the relative `.git-hooks`, so Git runs each checkout's
pre-commit and pre-push straight from its own working tree, linked worktrees
included. Local agents are trusted: there is no hook snapshot, digest or approval
step. Pre-commit runs the fast checks (offline staged gitleaks from
`gate_begin_commit`, lints, zizmor). `npm run gate` (`gate/run.sh`) adds the slow
steps: a gitleaks range over `refs/remotes/origin/main..HEAD`, Semgrep `p/default`,
the OSV-Scanner lockfile scan, Checkov on the CloudFormation template, then the
rest of the gate. Pre-push runs ranged gitleaks only and does not run Semgrep or
OSV-Scanner. Those two stay off the commit and push hooks because they fail closed
when semgrep.dev or api.osv.dev cannot be reached; the full gate and CI's security
jobs run them. Trivy stays excluded. See [development and release](docs/development.md#git-hooks).

## Configuration

Move optional top-level tracked configuration into `config/<domain>/` or its
existing owner, with one authoritative owner per setting. Keep nested configuration
with its component; test configuration may live under `tests/`. CLI commands select
owners explicitly; native adapters require a named active consumer. See [configuration guidance](config/README.md)
for the domains, native exceptions and verification. This repository owns them.

## Repository ownership

This repo maintains its executable helpers, agent instructions and workflow
contracts. Changes in another repo do not automatically rewrite this one. A
cross-repository migration needs the user's explicit scope, independent review,
and a separate verified PR in each affected repository.

## Agent environment

Use this repository's AGENTS.md and [development guide](docs/development.md).
Run its `scripts/setup-agent-environment.sh` for pinned tools and hooks. The
tools run through mise's shims locally and mise-action in CI, at the versions
`mise.lock` pins ([pinned tools](docs/development.md#pinned-tools)).
No private configuration repo, external instruction import or global skill is
required. Optional personal skills do not change this repository's authority.
