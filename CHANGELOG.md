# Changelog

## 2026-12-05

- Update cross-spawn to 7.1.2, glob to 14.0.6, minimatch to 11.0.10, tar to 8.0.2 and ws to 8.23.1 in `package-lock.json` to clear 29 OSV advisories published since the last scan. cross-spawn 7.1.2 and minimatch 11.0.10 were installed with `--min-release-age=0`, a one-time exception John approved on 2026-12-05 for these two security patches only: their fixes for GHSA-w3gc-668g-rf8f and GHSA-3924-r96c-gp9w were younger than the 7-day cooldown, and the required security check blocked every pull request. The existing `tar` override (`>=7.5.11`) already allows tar 8, which `@mapbox/node-pre-gyp` (through `@vercel/nft`) receives in place of its `^7.4.0` range; no tar 7 release fixes the advisories.
- Make mise install-only. Locally, only `scripts/setup-agent-environment.sh` runs mise (`mise install --locked`), refuses mise shims and `~` PATH entries first, records each tool's exact install directory under the Git common directory and prints one `export PATH=…` line (also appended to `$CLAUDE_ENV_FILE`). Hooks, the gate, the Cursor secrets gate, `scripts/security-scanners.sh` and `npm run check:yaml` run pinned tools through `gate_use_pinned_tools` or `gate/run-pinned.sh` and refuse shims, a missing record or a wrong version; nothing else calls mise, so `/ship` review fingerprints stay stable. CI and production smoke install with mise-action without shims and uncached, because a restored tool cache is unverified, check each install with `scripts/check-mise-installs.sh`, which records the job's tool directories, and clear the `MISE_GITHUB_TOKEN` mise-action exported in the step right after it, before any later step runs repository scripts (mise-action itself evaluates the checked-out `.mise.toml` while the job token is set, on a fork PR the fork's file, so no job that runs it gets a write scope or `id-token: write`). `.mise.toml` and `mise.lock` now hold every pin of the tools mise installs, except `engines.node` (Vercel's Node, bumped with the node pin) and gate-lib's gitleaks version and binary hashes; CI's range secrets scan reads its gitleaks release URL and archive checksum from `mise.lock` with awk. The gate hashes gitleaks with `sha256sum`, `shasum` and `uname` from the system directories only, so ones planted beside it in a recorded directory cannot vouch for it. `.nvmrc` and the pre-commit Node-major check are gone, and `scripts/security-scanners.sh` drops its own zizmor, osv-scanner, gitleaks and uv versions, release hashes and downloads, as `scripts/osv-dispositions.py` drops its osv-scanner version check. Setup and CI write the record through one function, `gate_write_pinned_tools_record`. The hook bundle changes, so rerun setup after merge.
- `PublicMiseBootstrap` in `scripts/test-repo-hooks.py` keeps every copy of each fixture tool on PATH, in order, in its own fixture directory. A wrapper first on PATH that runs the next copy, such as a hosted session's rm guard, found none in the one-directory fixture PATH, so three tests failed with `rm: command not found`. Test-only.

## 2026-11-22

- Removed npm overrides for `tar-fs`, `lodash` and `rollup`. The dependency tree no longer contains these packages.

## 2026-11-20

- The commit gate skips its Chromium steps with a warning only where `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD` is set outside CI and Chromium cannot launch, as in Claude Duet cloud sessions. Anywhere else, CI included, a Chromium that cannot launch fails the gate with its launch error. Hook trust tests cover the run, skip and fail cases. The website update browser test moves to `tests/e2e/website-updates.e2e.ts`, run by `npm run test:browser`, so `npm test` launches no browser.

## 2026-11-17

- Exercise stats generation against temporary source/build trees. Reject invalid saved/generated scores and late API failures without replacing prior data; verify successful medians and boundary scores.

- Reject missing or invalid saved/generated complexity scores instead of writing zero-valued measurements. Remove the retired complexityScore alias and partial rate-limit success path. Bound bootstrap downloads and test timeout refusal.
