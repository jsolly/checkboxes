import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
	copyFileSync,
	mkdirSync,
	mkdtempSync,
	readFileSync,
	rmSync,
	writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { isAbsolute, join } from "node:path";
import { test as it } from "vitest";

it("pre-push scans outgoing commits for secrets without dependency scanners or probes", () => {
	const supportedBash = supportedBashBinary();
	const scratch = mkdtempSync(join(tmpdir(), "checkboxes-pre-push-"));
	try {
		const root = join(scratch, "checkout");
		const bin = join(scratch, "bin");
		const runs = join(scratch, "runs");
		const shellRuns = join(scratch, "shell-runs");
		const shell = join(bin, "bash");
		for (const directory of [
			bin,
			join(root, "gate"),
			join(root, ".git-hooks"),
		]) {
			mkdirSync(directory, { recursive: true });
		}
		// Model a supported Bash outside the isolated system PATH, as on macOS.
		writeFileSync(
			shell,
			'#!/bin/sh\nprintf \'selected-bash\\n\' >> "$SHELL_RUNS"\nexec "$SUPPORTED_BASH" "$@"\n',
			{ mode: 0o755 },
		);
		for (const relative of ["gate/gate-lib.sh", ".git-hooks/pre-push"]) {
			copyFileSync(
				new URL(`../${relative}`, import.meta.url),
				join(root, relative),
			);
		}
		writeFileSync(
			join(bin, "gitleaks"),
			`#!/bin/sh
printf '%s\\n' "$*" >> "$RUNS"
exit "\${SECRET_EXIT:-0}"
`,
			{ mode: 0o755 },
		);
		for (const tool of ["curl", "semgrep", "osv-scanner"]) {
			writeFileSync(
				join(bin, tool),
				"#!/bin/sh\necho unexpected-tool >&2\nexit 99\n",
				{
					mode: 0o755,
				},
			);
		}
		const env = {
			PATH: `${bin}:/usr/bin:/bin`,
			HOME: join(scratch, "home"),
			RUNS: runs,
			SHELL_RUNS: shellRuns,
			SUPPORTED_BASH: supportedBash,
			GIT_CONFIG_GLOBAL: "/dev/null",
			GIT_CONFIG_NOSYSTEM: "1",
			GIT_AUTHOR_NAME: "Fixture",
			GIT_AUTHOR_EMAIL: "fixture@example.invalid",
			GIT_COMMITTER_NAME: "Fixture",
			GIT_COMMITTER_EMAIL: "fixture@example.invalid",
		};
		const git = (...args: string[]): string => {
			const result = spawnSync("git", args, {
				cwd: root,
				env,
				encoding: "utf8",
			});
			assert.equal(result.status, 0, result.stderr);
			return result.stdout.trim();
		};
		git("init", "-q");
		git("add", ".");
		git("commit", "-qm", "base");
		const base = git("rev-parse", "HEAD");
		git("update-ref", "refs/remotes/origin/main", base);
		writeFileSync(join(root, "change.txt"), "change\n");
		git("add", "change.txt");
		git("commit", "-qm", "change");
		const tip = git("rev-parse", "HEAD");
		const zero = "0".repeat(40);
		const push = (input: string, extra: Record<string, string> = {}) =>
			spawnSync(
				shell,
				[
					".git-hooks/pre-push",
					"origin",
					"https://example.invalid/fixture.git",
				],
				{
					cwd: root,
					env: { ...env, ...extra },
					input,
					encoding: "utf8",
				},
			);
		const ref = (local: string, remote: string): string =>
			`refs/heads/fix ${local} refs/heads/fix ${remote}\n`;
		for (const remote of [base, zero]) {
			rmSync(runs, { force: true });
			rmSync(shellRuns, { force: true });
			const result = push(ref(tip, remote));
			assert.equal(result.status, 0, result.stderr);
			assert.match(result.stdout, /gitleaks/u);
			assert.match(readFileSync(shellRuns, "utf8"), /selected-bash/u);
			const expectedRange = `${remote === zero ? "refs/remotes/origin/main" : remote}..${tip}`;
			assert.ok(readFileSync(runs, "utf8").includes(expectedRange));
		}
		for (const status of ["1", "2"]) {
			assert.notEqual(push(ref(tip, base), { SECRET_EXIT: status }).status, 0);
		}
		rmSync(runs);
		for (const input of ["", ref(zero, base), ref(tip, tip)]) {
			const result = push(input);
			assert.equal(result.status, 0, result.stderr);
		}
		assert.throws(() => readFileSync(runs));
		assert.notEqual(push(ref("not-a-sha", base)).status, 0);
		assert.notEqual(push(ref(tip, "not-a-sha")).status, 0);
		const missing = "a".repeat(40);
		for (const packet of [ref(missing, base), ref(tip, missing)]) {
			const result = push(packet);
			assert.equal(result.status, 128, result.stderr);
			assert.ok(result.stderr.includes(missing));
			assert.throws(() => readFileSync(runs));
		}
		const tree = git("rev-parse", "HEAD^{tree}");
		const other = git("commit-tree", tree, "-p", base, "-m", "other parent");
		const octopus = git(
			"commit-tree",
			tree,
			"-p",
			base,
			"-p",
			tip,
			"-p",
			other,
			"-m",
			"three parents",
		);
		const mergeResult = push(ref(octopus, base));
		assert.equal(mergeResult.status, 1, mergeResult.stderr);
		assert.match(mergeResult.stderr, /three or more parents/u);
		assert.throws(() => readFileSync(runs));
		const malformed = "a".repeat(45);
		git("update-ref", `refs/heads/${malformed}`, tip);
		const malformedResult = push(ref(malformed, base));
		assert.equal(malformedResult.status, 1, malformedResult.stderr);
		assert.match(malformedResult.stderr, /not a commit id/u);
		assert.throws(() => readFileSync(runs));
		// Exercise root history with log.showRoot=false using the actual pinned scanner: the binary
		// mise resolves for this repository (a shim is mise itself, which the fixture cannot run).
		const scanner = spawnSync(
			"bash",
			[
				"-c",
				"if command -v mise >/dev/null; then mise which gitleaks; else command -v gitleaks; fi",
			],
			{ cwd: new URL("..", import.meta.url), encoding: "utf8" },
		);
		assert.equal(scanner.status, 0, scanner.stderr);
		assert.ok(isAbsolute(scanner.stdout.trim()));
		copyFileSync(scanner.stdout.trim(), join(bin, "gitleaks"));
		const token = [
			"ghp",
			createHash("sha256")
				.update("root history fixture")
				.digest("hex")
				.slice(0, 36),
		].join("_");
		writeFileSync(join(root, "root-secret.txt"), token);
		git("add", "root-secret.txt");
		git("commit", "-qm", "leaking tree");
		const leakingTree = git("rev-parse", "HEAD^{tree}");
		const orphan = git("commit-tree", leakingTree, "-m", "root secret");
		const removed = git(
			"commit-tree",
			git("rev-parse", `${tip}^{tree}`),
			"-p",
			orphan,
			"-m",
			"removed",
		);
		git("config", "log.showRoot", "false");
		const blockedRoot = push(ref(removed, zero));
		assert.notEqual(blockedRoot.status, 0, blockedRoot.stderr);
		assert.match(blockedRoot.stdout + blockedRoot.stderr, /leaks found/u);
		assert.ok(!(blockedRoot.stdout + blockedRoot.stderr).includes(token));
		git("update-ref", "-d", "refs/remotes/origin/main");
		assert.notEqual(push(ref(tip, zero)).status, 0);
	} finally {
		rmSync(scratch, { recursive: true, force: true });
	}
});

function repoFile(path: string): string {
	return readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
}

function gitleaksBinary(): string {
	const scanner = spawnSync(
		"bash",
		[
			"-c",
			"if command -v mise >/dev/null; then mise which gitleaks; else command -v gitleaks; fi",
		],
		{ cwd: new URL("..", import.meta.url), encoding: "utf8" },
	);
	assert.equal(scanner.status, 0, scanner.stderr);
	assert.ok(isAbsolute(scanner.stdout.trim()));
	return scanner.stdout.trim();
}

function supportedBashBinary(): string {
	const detectedBash = spawnSync(
		"bash",
		["-c", "(( BASH_VERSINFO[0] >= 5 )) && printf '%s\\n' \"$BASH\""],
		{ encoding: "utf8" },
	);
	assert.equal(
		detectedBash.status,
		0,
		"The invoking environment must provide Bash >= 5",
	);
	const supportedBash = detectedBash.stdout.trim();
	assert.ok(isAbsolute(supportedBash));
	return supportedBash;
}

it("scans commits beyond origin/main for the full gate", () => {
	const binary = gitleaksBinary();
	const bash = supportedBashBinary();
	const scratch = mkdtempSync(join(tmpdir(), "checkboxes-unpushed-"));
	try {
		const root = join(scratch, "checkout");
		const bin = join(scratch, "bin");
		mkdirSync(bin, { recursive: true });
		mkdirSync(root, { recursive: true });
		copyFileSync(binary, join(bin, "gitleaks"));
		const env = {
			PATH: `${bin}:/usr/bin:/bin`,
			HOME: join(scratch, "home"),
			GIT_CONFIG_GLOBAL: "/dev/null",
			GIT_CONFIG_NOSYSTEM: "1",
			GIT_AUTHOR_NAME: "Fixture",
			GIT_AUTHOR_EMAIL: "fixture@example.invalid",
			GIT_COMMITTER_NAME: "Fixture",
			GIT_COMMITTER_EMAIL: "fixture@example.invalid",
		};
		const git = (...args: string[]): string => {
			const result = spawnSync("git", args, {
				cwd: root,
				env,
				encoding: "utf8",
			});
			assert.equal(result.status, 0, result.stderr);
			return result.stdout.trim();
		};
		const scan = () =>
			spawnSync(
				bash,
				["-c", 'source "$GATE_LIB"; gate_secrets_scan_unpushed'],
				{
					cwd: root,
					env: {
						...env,
						GATE_LIB: join(
							new URL("..", import.meta.url).pathname,
							"gate/gate-lib.sh",
						),
					},
					encoding: "utf8",
				},
			);
		git("init", "-q");
		writeFileSync(join(root, "readme.txt"), "clean\n");
		git("add", "readme.txt");
		git("commit", "-qm", "base");
		git("update-ref", "refs/remotes/origin/main", git("rev-parse", "HEAD"));
		const empty = scan();
		assert.equal(empty.status, 0, empty.stderr);
		assert.match(`${empty.stdout}${empty.stderr}`, /gitleaks \(range\)/u);
		const token = [
			"ghp",
			createHash("sha256")
				.update("unpushed fixture")
				.digest("hex")
				.slice(0, 36),
		].join("_");
		writeFileSync(join(root, "secret.txt"), token);
		git("add", "secret.txt");
		git("commit", "-qm", "leak");
		const blocked = scan();
		assert.equal(blocked.status, 1, blocked.stderr);
		assert.ok(!`${blocked.stdout}${blocked.stderr}`.includes(token));
		const tree = git("rev-parse", "HEAD^{tree}");
		const base = git("rev-parse", "refs/remotes/origin/main");
		const other = git("commit-tree", tree, "-p", base, "-m", "other parent");
		const tip = git("rev-parse", "HEAD");
		const octopus = git(
			"commit-tree",
			tree,
			"-p",
			base,
			"-p",
			tip,
			"-p",
			other,
			"-m",
			"three parents",
		);
		git("checkout", "-q", octopus);
		const merge = scan();
		assert.equal(merge.status, 1, merge.stderr);
		assert.match(merge.stderr, /three or more parents/u);
		git("update-ref", "-d", "refs/remotes/origin/main");
		const missing = scan();
		assert.equal(missing.status, 3, missing.stderr);
		assert.match(missing.stderr, /refs\/remotes\/origin\/main/u);
	} finally {
		rmSync(scratch, { recursive: true, force: true });
	}
});

it("places the scanners on the approved stages", () => {
	const precommit = repoFile(".git-hooks/pre-commit");
	const prepush = repoFile(".git-hooks/pre-push");
	const gate = repoFile("gate/run.sh");
	const lib = repoFile("gate/gate-lib.sh");
	const ci = repoFile(".github/workflows/ci.yml");
	const scanners = repoFile("scripts/security-scanners.sh");
	assert.match(precommit, /gate_begin_commit "checkboxes"/u);
	assert.match(
		precommit,
		/run_step "zizmor" bash scripts\/security-scanners\.sh zizmor/u,
	);
	assert.match(
		gate,
		/GATE_FULL=1 FLEET_DOC_FAST=0 bash \.git-hooks\/pre-commit/u,
	);
	assert.match(lib, /gate_secrets_scan_staged/u);
	assert.match(
		lib,
		/gitleaks git --no-banner --no-color --redact --verbose --pre-commit --staged/u,
	);
	assert.doesNotMatch(precommit, /gate_secrets_scan_unpushed/u);
	assert.doesNotMatch(
		precommit,
		/security-scanners\.sh (semgrep|osv|checkov)/u,
	);
	assert.match(prepush, /gitleaks git/u);
	assert.doesNotMatch(prepush, /semgrep|osv-scanner|checkov/u);
	assert.match(
		gate,
		/run_step "gitleaks \(range\)" gate_secrets_scan_unpushed/u,
	);
	assert.match(
		gate,
		/run_step "semgrep" bash scripts\/security-scanners\.sh semgrep/u,
	);
	assert.match(
		gate,
		/run_step "osv-scanner" bash scripts\/security-scanners\.sh osv/u,
	);
	assert.match(
		gate,
		/run_step "cfn-lint" bash scripts\/security-scanners\.sh cfn-lint/u,
	);
	assert.match(
		gate,
		/run_step "checkov" bash scripts\/security-scanners\.sh checkov/u,
	);
	assert.ok(
		lib.includes(
			`--log-opts="--text --diff-merges=remerge --no-color --no-textconv \${range}"`,
		),
	);
	assert.ok(lib.includes('range="refs/remotes/origin/main..HEAD"'));
	assert.match(ci, /run: npm run gate/u);
	assert.match(ci, /install_args: node uv gitleaks zizmor osv-scanner/u);
	assert.doesNotMatch(ci, /\blabeled\b|ow-ci|Deferred validation|ci-deferred/u);
	assert.doesNotMatch(
		ci,
		/^\s+(security|semgrep|osv-scanner|zizmor|cfn-lint):\s*$/mu,
	);
	const gateText = [
		ci,
		precommit,
		prepush,
		gate,
		lib,
		scanners,
		repoFile("package.json"),
	].join("\n");
	assert.doesNotMatch(gateText.toLowerCase(), /trivy/u);
});
