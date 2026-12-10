# Repository security checks

CI and the full local gate run the same OSV check:
`scripts/security-scanners.sh osv`. It runs the osv-scanner that `mise.lock`
pins and judges `package-lock.json`. A commit runs offline staged gitleaks from
`gate_begin_commit`. Pre-push runs ranged gitleaks only and does not run Semgrep
or OSV-Scanner. `npm run gate` also runs Semgrep `p/default`, that OSV lockfile
scan, a gitleaks range over `refs/remotes/origin/main..HEAD`, cfn-lint and
Checkov on the CloudFormation template. Semgrep and OSV-Scanner fail closed when
semgrep.dev or api.osv.dev cannot be reached, so they stay off the commit and
push hooks. The `ci` job's range gitleaks scan covers what a pull request adds
and each push to main. CI's security jobs run Semgrep and OSV-Scanner on pull
requests. Trivy stays excluded. The required `ci` job waits for their `security`
aggregate and fails before checkout or dependency installation unless every
scanner succeeded. Failed, cancelled and skipped scans cannot satisfy `ci`.
Pushes to main and manual CI runs keep their existing gate without repeating the
pull request scans. This page records the dependency exceptions that check is
allowed to accept.

## How an exception works

The checker passes osv-scanner an empty config and `--all-vulns`. A repository
ignore file, including `osv-scanner.toml`, is not read, so a branch cannot hide
an advisory by suppressing the scanner. Every finding is printed. The command
exits 0 only when each finding matches one reviewed disposition. Any other
finding, a malformed report, or a scanner failure fails the command and the
CI scanner job, which blocks required `ci`. The CI scanner job never skips it.

A disposition is one advisory on one exact package version. It records the
lockfile path, the registry URL and the integrity. A version bump, a new install
path, a different tarball or an npm alias fails closed until the exception is
reviewed again. Callers are not fingerprinted: a dependency that starts or stops
resolving that copy needs no re-pin. The date in the table is the last
accepted day in America/New_York. The next day blocks.

These rows are not fixes. Build and development use reduces what a public
visitor can reach, and it does not show that every input to the tool is safe.
Replace an exception with the upstream patch when one exists.

## Patched dependencies

`astro` is now 7.4.7, fixing
[GHSA-r3h5-4585-7x3w](https://osv.dev/GHSA-r3h5-4585-7x3w), published on
13 November 2026. The fixed release was published on 5 November and meets the
unchanged seven-day minimum. The advisory concerns the image endpoint used by
`@astrojs/node`; this repository uses the Vercel adapter and has no Node adapter
in its lockfile. The package is upgraded rather than adding an exception.

Astro 7.4.7 requires devalue 6.0.3. The old global devalue 5 override is now
scoped to Svelte, which still requests `^5.9.2`; React already requires
`^5.9.4`. Astro receives its own compatible 6.0.3 copy. The obsolete global h3
and unused defu overrides are removed. Unstorage's declared `^1.15.11` h3
dependency now resolves to 1.15.11 rather than an override-forced 2.x.

`@astrojs/svelte` is now 9.1.2, fixing reflected slot-name XSS
([GHSA-f4j9-crrj-867q](https://osv.dev/GHSA-f4j9-crrj-867q)). It was published
on 28 October 2026 and meets the seven-day release age. Its dependency update
resolves `@sveltejs/vite-plugin-svelte` 7.3.1, `svelte2tsx` 0.7.63 and a nested
`magic-string` 1.4.5. The adapter's Astro, Svelte and TypeScript peer requirements
are satisfied by this lockfile.

The plugin's deepmerge call in `src/utils/options.js` still merges local build
configuration with the same arguments and array replacement rule; the only
change in that file between plugin 7.1.2 and 7.3.1 is warning wording. The
deepmerge version, tarball, path, advisory and 10 December expiry are unchanged. This is still an accepted risk, not a fix for
deepmerge, and remains part of John's held PR review.

Compatible fixed releases are in the lockfile. npm's `min-release-age=7`
remains active. The Astro follow-up's 62 newly selected package/version
identities were checked against official npm publication dates and lockfile
integrities; all meet that minimum and have no install lifecycle scripts.
Direct dependencies carry their own fixes. Transitive overrides are scoped to
the parent when only that parent needs them.

| Package | From | To | How |
| --- | --- | --- | --- |
| astro | 7.3.8 | 7.4.7 | Direct dependency `^7.4.7`; fixes the newly published image-endpoint advisory. |
| sharp | 0.35.4 | 0.35.5 | Direct dependency `^0.35.5`. |
| markdownlint-cli2 | 0.23.2 | 0.24.0 | Direct devDependency `^0.24.0`. |
| js-yaml | 5.2.2 | 5.4.3 | Declared by markdownlint-cli2 0.24.0. The separate 4.3.2 copy is outside this advisory. |
| markdown-it | 14.3.0 | 15.0.3 | Declared by markdownlint-cli2 0.24.0. |
| re2js | 2.8.6 | 2.8.8 | markdownlint 0.42.0 pins 2.8.6. Override `>=2.8.7 <2.9`. |
| brace-expansion | 5.0.9 | 5.0.12 | Override floor `>=5.0.12`, inside minimatch's requested range. |
| css-what | 7.0.0 | 8.1.0 | Override `8.1.0`. css-select 6 and svgo 4.1.0 request `^7.0.0`. 8.1.0, published 2 December 2026, fixes GHSA-2xp8-p559-r942, GHSA-4x64-245j-54h4 and GHSA-9j36-46c5-8qff and meets the seven-day minimum. `parse`, `isTraversal`, `SelectorType` and `AttributeAction` are unchanged. |
| devalue | 5.8.1 | 5.9.4 and Astro's 6.0.3 | Scope the `>=5.9.4 <6` floor to Svelte; preserve Astro's required major. |
| fast-uri | 4.1.4 | 3.1.9 | Override `^3.1.9`. Ajv requests `^3.0.1`; the old floor had floated to a vulnerable 4.x. |
| glob | 13.0.6 | 14.0.6 | Override `>=14.0.2`. `@vercel/nft` still requests `^13`. 14.0.6 fixes two advisories published after 14.0.4. |
| minimatch | 10.2.5 | 11.0.10 | Override `>=11.0.1`. glob 14 requires 11. 11.0.10 was installed past the seven-day minimum, a one-time exception John approved on 5 December 2026: 11.0.6 to 11.0.9 carry GHSA-3924-r96c-gp9w and 11.0.10 was five days old. |
| cross-spawn | 7.0.6 | 7.1.2 | In-range refresh; execa (through `@vercel/cli-exec`) requests `^7.0.3`. Installed past the seven-day minimum under the same one-time exception: the fix for GHSA-w3gc-668g-rf8f (7.1.1) was under seven days old. |
| tar | 7.5.22 | 8.0.2 | Override `>=7.5.11`. `@mapbox/node-pre-gyp` (through `@vercel/nft`) requests `^7.4.0`; no tar 7 release fixes the advisories. |
| ws | 8.21.0 | 8.23.1 | In-range refresh. |
| katex | 0.16.47 | 0.18.10 | Scoped override on micromark-extension-math, which still requests `^0.16.0`. 0.18.11 is deprecated. |
| smol-toml | 1.7.0 and 1.8.0 | 1.9.1 | Override `^1.9.0`. Astro already resolved 1.9.1. |
| source-map-js | 1.2.1 | 1.2.2 | In-range lockfile refresh. Parents request `^1.2.1` or `^1.0.1`. |
| undici | 8.10.2 | 8.12.4 | Preserve the `^8.12.3` range with the updated font dependency graph. |
| vite | 8.1.3 | 8.3.5 | Override `^8.3.5`, matching Astro 7.4.7's declared range. |
| zod | 3.25.76 and 4.1.11 | 4.6.7 | `@vercel/config` is overridden to 4.6.7. The exact `zod@4.1.11` request is overridden to 4.6.7. The hoisted copy was already 4.6.7. |

`@vercel/config` 0.14.1 is the only Zod 3 consumer. Its runtime Zod use is the
cron schema in `dist/utils/validation.js`: `z.object`, `z.string().regex` and
`parse`. On 4.6.7 that schema accepts a valid cron field and rejects an invalid
one, the package resolves `zod@4.6.7`, and `node node_modules/@vercel/config/dist/cli.js validate`
completes for this repo's `vercel.ts`. `@typescript-eslint/typescript-estree`
calls `minimatch(file, pattern, { dot: true })`, which still returns a boolean
on 11.0.10. `@vercel/nft` calls `glob()` with `mark`, `ignore`, `dot` and
`nodir`, including an extglob, and glob 14.0.6 returns the matches.
tar 8 changes its API. node-pre-gyp's `install` pipes a download into
`extract()` without a file, which tar 8 answers with a rejected Promise instead
of a writable stream, and its `package` passes a callback to `create()`, which
tar 8 never calls. Both commands fail with tar 8. `testpackage` extracts from a
file and still works. Nothing here runs those commands: `@vercel/nft` loads
node-pre-gyp's entry module, `log`, `versioning`, `napi` and `pre-binding`,
none of which load tar, and no installed package runs node-pre-gyp at install
time. A future native dependency that runs `node-pre-gyp install` needs this
override revisited.

## Reviewed dispositions

| Package | Advisory | Disposition |
| --- | --- | --- |
| deepmerge 4.3.1 | GHSA-gcqx-w48m-w2h4 | Accept prototype-poisoning of the returned object through 10 December 2026. No patched release exists. `@sveltejs/vite-plugin-svelte` 7.3.1 merges its own build defaults with the project Svelte and Vite configuration. Plugin 7.3.1 still depends on `^4.3.1`. |

The advisory is
[GHSA-gcqx-w48m-w2h4](https://osv.dev/GHSA-gcqx-w48m-w2h4)
([deepmerge report](https://github.com/TehShrike/deepmerge/issues/273)).
`mergeObject` decides whether a key is safe by looking at the target, not the
key name. A controlled call with the locked 4.3.1 package reproduced the
reported result: merging a JSON `__proto__` object into a null-prototype target,
or into a target whose placeholder value is `null`, returns an object whose
prototype carries the attacker's property. `Object.prototype` is not modified.
The property is inherited, so it is absent from `Object.keys`. The Svelte plugin
starts from a normal object and merges local build configuration. It does not
merge a visitor request body. That limits exposure and is not a patch.

John owns removal of this acceptance. On 11 December 2026 in America/New_York
the same identity blocks until the row is renewed or a fixed release replaces it.
