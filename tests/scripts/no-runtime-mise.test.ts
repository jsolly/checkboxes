import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
	appendFileSync,
	cpSync,
	existsSync,
	mkdirSync,
	mkdtempSync,
	readdirSync,
	readFileSync,
	realpathSync,
	rmSync,
	symlinkSync,
	writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, isAbsolute, join } from "node:path";
import { after, describe, it } from "node:test";
import { fileURLToPath } from "node:url";

/**
 * mise writes $MISE_STATE_DIR/tracked-configs on every call that loads a config, shims included,
 * and review windows fingerprint that state. So the gate's pinned tools come from the install
 * directories setup records (gate_use_pinned_tools, gate/run-pinned.sh), never from mise.
 * Every fixture here puts a `mise` first on PATH that writes that state and exits 99.
 */
const REPO = fileURLToPath(new URL("../../", import.meta.url));
const scratch: string[] = [];
after(() => {
	for (const dir of scratch) rmSync(dir, { recursive: true, force: true });
});

/** The caller's environment without Git state a hook may have exported. */
const GIT_FREE_ENV = Object.fromEntries(
	Object.entries(process.env).filter(([key]) => !key.startsWith("GIT_")),
);

/** A Bash >= 5 by absolute path, so the PATH under test never chooses the shell. */
const BASH = (() => {
	const found = spawnSync(
		"bash",
		["-c", '(( BASH_VERSINFO[0] >= 5 )) && printf "%s" "$BASH"'],
		{ encoding: "utf8" },
	);
	if (found.status !== 0 || !isAbsolute(found.stdout)) {
		throw new Error("The invoking environment must provide Bash >= 5");
	}
	return found.stdout;
})();

const NODE_VERSION = "26.13.1";
const UV_VERSION = "0.12.22";
const ZIZMOR_VERSION = "1.32.0";
const MISE_TOML = `[tools]\nnode = "${NODE_VERSION}"\nuv = "${UV_VERSION}"\n`;
const MISE_LOCK = [
	"[[tools.node]]",
	`version = "${NODE_VERSION}"`,
	'backend = "core:node"',
	"",
	"[[tools.uv]]",
	`version = "${UV_VERSION}"`,
	'backend = "aqua:astral-sh/uv"',
	"",
].join("\n");
const MISE_STUB = [
	"#!/usr/bin/env bash",
	'mkdir -p "$MISE_STATE_DIR/tracked-configs"',
	'echo "$0 $*" > "$MISE_STATE_DIR/tracked-configs/$$"',
	"exit 99",
	"",
].join("\n");

function tool(path: string, output: string): void {
	mkdirSync(dirname(path), { recursive: true });
	writeFileSync(path, `#!/usr/bin/env bash\necho '${output}'\n`, {
		mode: 0o755,
	});
}

const digestOf = (toml: string, lock: string): string =>
	createHash("sha256").update(`${toml}${lock}`).digest("hex");

/** A checkout with .mise.toml, mise.lock and the setup record naming the fixture's install directories. */
function fixture({ uvVersion = UV_VERSION, recordNode = true } = {}) {
	const root = realpathSync(mkdtempSync(join(tmpdir(), "no-runtime-mise-")));
	scratch.push(root);
	const repo = join(root, "repo");
	for (const file of [
		"gate/gate-lib.sh",
		"gate/run-pinned.sh",
		"gate/hooks/pre-commit",
		"scripts/check-mise-installs.sh",
		"scripts/security-scanners.sh",
	]) {
		mkdirSync(dirname(join(repo, file)), { recursive: true });
		cpSync(join(REPO, file), join(repo, file));
	}
	writeFileSync(join(repo, ".mise.toml"), MISE_TOML);
	writeFileSync(join(repo, "mise.lock"), MISE_LOCK);
	const init = spawnSync("git", ["init", "-q", repo], {
		encoding: "utf8",
		env: GIT_FREE_ENV,
	});
	if (init.status !== 0) throw new Error(init.stderr);
	const uvDir = join(root, `installs/uv/${UV_VERSION}/.mise-bins`);
	const nodeDir = join(root, `installs/node/${NODE_VERSION}/bin`);
	tool(join(uvDir, "uv"), `uv ${uvVersion} (fixture 2026-01-01)`);
	tool(join(nodeDir, "node"), `v${NODE_VERSION}`);
	mkdirSync(join(repo, ".git/pinned-tools"));
	const record = join(
		repo,
		".git/pinned-tools",
		digestOf(MISE_TOML, MISE_LOCK),
	);
	writeFileSync(
		record,
		`${[uvDir, ...(recordNode ? [nodeDir] : [])].join("\n")}\n`,
	);
	const bin = join(root, "bin");
	mkdirSync(bin);
	symlinkSync(BASH, join(bin, "bash"));
	writeFileSync(join(bin, "mise"), MISE_STUB, { mode: 0o755 });
	const state = join(root, "state");
	mkdirSync(state);
	return { root, repo, bin, state, uvDir, nodeDir, record };
}
type Fixture = ReturnType<typeof fixture>;

function run(
	f: Fixture,
	args: string[],
	path = `${f.bin}:/usr/bin:/bin`,
	extra: Record<string, string> = {},
) {
	const r = spawnSync(BASH, args, {
		cwd: f.repo,
		encoding: "utf8",
		env: {
			HOME: f.root,
			LANG: "C.UTF-8",
			PATH: path,
			MISE_STATE_DIR: f.state,
			...extra,
		},
	});
	return { status: r.status, stdout: r.stdout, stderr: r.stderr };
}
const useTools = (f: Fixture, path?: string, extra?: Record<string, string>) =>
	run(
		f,
		[
			"-c",
			"source gate/gate-lib.sh && gate_use_pinned_tools uv node && command -v uv node",
			"fixture",
		],
		path,
		extra,
	);
const runPinned = (f: Fixture, path?: string, extra?: Record<string, string>) =>
	run(f, ["gate/run-pinned.sh", "uv", "--", "uv", "--version"], path, extra);

/** A shims directory holding a uv shim that, like mise, writes its state if it ever runs. */
function plantShims(dir: string): string {
	mkdirSync(dir, { recursive: true });
	writeFileSync(join(dir, "uv"), MISE_STUB, { mode: 0o755 });
	return dir;
}

const assertIncludes = (text: string, part: string, label = part): void =>
	assert.ok(text.includes(part), `${label}\n--- got ---\n${text}`);

/** gate_write_pinned_tools_record's refusal of a call without <rerun> ("rerun …") and a directory. */
const RECORD_CALL_REFUSAL =
	'✗ pinned tools: gate_write_pinned_tools_record needs <root>, a <rerun> that starts with "rerun " and at least one install directory; nothing was recorded. Fix: call it as gate_write_pinned_tools_record <root> "rerun …" <dir>…';

describe("pinned tools run without mise", () => {
	it("gate_use_pinned_tools and run-pinned.sh run the recorded tools and leave mise's state untouched", () => {
		const f = fixture();
		const lib = useTools(f);
		assert.equal(lib.status, 0, lib.stderr);
		assert.deepEqual(lib.stdout.split("\n").filter(Boolean), [
			join(f.uvDir, "uv"),
			join(f.nodeDir, "node"),
		]);
		const wrapped = run(f, [
			"gate/run-pinned.sh",
			"uv",
			"node",
			"--",
			BASH,
			"-c",
			"uv --version && node --version",
		]);
		assert.equal(wrapped.status, 0, wrapped.stderr);
		assert.equal(
			wrapped.stdout,
			`uv ${UV_VERSION} (fixture 2026-01-01)\nv${NODE_VERSION}\n`,
		);
		assert.equal(run(f, ["gate/run-pinned.sh", "uv"]).status, 2);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("refuses a shims directory reached by name, through a link, ., .. or extra slashes, and mise's own by identity", () => {
		const f = fixture();
		const shims = plantShims(join(f.root, "data/mise/shims"));
		const link = join(f.root, "tools-link");
		symlinkSync(shims, link);
		mkdirSync(join(f.root, "data/mise/other"));
		// mise's own shims directory under MISE_DATA_DIR, which no …/mise/shims name gives away.
		const ownData = join(f.root, ".mise");
		const own = plantShims(join(ownData, "shims"));
		const ownLink = join(f.root, "own-link");
		symlinkSync(own, ownLink);
		const cases: [string, Record<string, string>][] = [
			[shims, {}],
			[link, {}],
			[`${link}/`, {}],
			[`${shims}/.`, {}],
			[`${f.root}/data/mise/other/../shims`, {}],
			[`${f.root}//data//mise//shims//`, {}],
			// Not yet created: refused by its name alone.
			[`${f.root}//absent//mise//shims//`, {}],
			[own, { MISE_DATA_DIR: ownData }],
			[ownLink, { MISE_DATA_DIR: ownData }],
		];
		for (const [entry, extra] of cases) {
			const path = `${entry}:${f.bin}:/usr/bin:/bin`;
			for (const r of [useTools(f, path, extra), runPinned(f, path, extra)]) {
				assert.notEqual(r.status, 0, entry);
				assertIncludes(r.stderr, `PATH holds the shims directory ${entry}`);
				assertIncludes(r.stderr, "Fix: remove it from PATH");
			}
		}
		// Without MISE_DATA_DIR naming it, mise's own directory is not refused for its name alone.
		assert.equal(useTools(f, `${own}:${f.bin}:/usr/bin:/bin`).status, 0);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("refuses a PATH entry or record line that starts with ~, which only Bash expands", () => {
		const f = fixture();
		const ownData = join(f.root, ".mise");
		plantShims(join(ownData, "shims"));
		symlinkSync(
			plantShims(join(f.root, "data/mise/shims")),
			join(f.root, "tools-link"),
		);
		// HOME is the fixture root, so Bash would find each shim through these entries (~/bin holds the mise stub).
		const home = { MISE_DATA_DIR: ownData };
		for (const entry of ["~/.mise/shims", "~/tools-link", "~/bin"]) {
			const path = `${entry}:${f.bin}:/usr/bin:/bin`;
			for (const r of [useTools(f, path, home), runPinned(f, path, home)]) {
				assert.notEqual(r.status, 0, entry);
				assertIncludes(
					r.stderr,
					`✗ PATH entry \\${entry} starts with ~, which only Bash expands, so it cannot be checked for a shims directory.`,
				);
				assertIncludes(
					r.stderr,
					"Fix: write each such PATH entry as an absolute path.",
				);
			}
		}
		appendFileSync(f.record, "~/bin\n");
		const recorded = useTools(f);
		assert.notEqual(recorded.status, 0);
		assertIncludes(
			recorded.stderr,
			"✗ pinned tools: install directory \\~/bin is not an existing absolute directory. Fix: bash scripts/setup-agent-environment.sh",
		);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("reads a PATH entry holding a newline as one entry, so a shims entry after it is still refused", () => {
		const f = fixture();
		const shims = plantShims(join(f.root, "data/mise/shims"));
		const r = useTools(f, `/tmp/a\nb:${shims}:${f.bin}:/usr/bin:/bin`);
		assert.notEqual(r.status, 0);
		assertIncludes(r.stderr, `PATH holds the shims directory ${shims}`);
		const kept = run(
			f,
			[
				"-c",
				'source gate/gate-lib.sh && gate_use_pinned_tools uv && printf "%s" "$PATH"',
				"fixture",
			],
			`${f.bin}:/tmp/a\nb:/usr/bin:/bin`,
		);
		assert.equal(kept.status, 0, kept.stderr);
		// The host's Bash may add its own profile entries; the recorded directories still go first.
		assert.ok(kept.stdout.startsWith(`${f.uvDir}:${f.nodeDir}:`), kept.stdout);
		assert.ok(
			kept.stdout.endsWith(`${f.bin}:/tmp/a\nb:/usr/bin:/bin`),
			kept.stdout,
		);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("refuses a recorded directory that is a shims directory, by name or through a link", () => {
		for (const named of [true, false]) {
			const f = fixture();
			const shims = plantShims(join(f.root, "data/mise/shims"));
			const recorded = named ? shims : join(f.root, "pinned-link");
			if (!named) symlinkSync(shims, recorded);
			appendFileSync(f.record, `${recorded}\n`);
			const r = useTools(f);
			assert.notEqual(r.status, 0);
			assertIncludes(
				r.stderr,
				`✗ pinned tools: install directory ${recorded} is a shims directory, whose tools run the version manager. Fix: bash scripts/setup-agent-environment.sh`,
			);
			assert.deepEqual(readdirSync(f.state), []);
		}
	});

	it("loading gate-lib runs nothing found on PATH", () => {
		const f = fixture();
		const stubs = join(f.root, "stubs");
		mkdirSync(stubs);
		const log = join(f.root, "ran.log");
		for (const name of [
			"git",
			"env",
			"dirname",
			"basename",
			"cat",
			"awk",
			"sed",
			"grep",
			"mktemp",
			"uname",
			"readlink",
			"realpath",
			"python3",
			"node",
			"uv",
			"mise",
		]) {
			writeFileSync(
				join(stubs, name),
				`#!${BASH}\necho "${name} $*" >> "${log}"\nexit 99\n`,
				{ mode: 0o755 },
			);
		}
		const r = run(
			f,
			[
				"-c",
				'source gate/gate-lib.sh && echo "loaded $GATE_HOOKS_DIR."',
				"fixture",
			],
			stubs,
		);
		assert.equal(r.status, 0, r.stderr);
		assert.equal(r.stdout, "loaded .\n");
		// An unstubbed command fails too: its "command not found" would be on stderr.
		assert.equal(r.stderr, "");
		assert.equal(existsSync(log), false);
	});

	it("an exported CDPATH with a decoy cannot move run-pinned.sh, check-mise-installs.sh or the installed pre-commit", () => {
		const f = fixture();
		const decoy = join(f.root, "decoy");
		const marker = join(f.root, "decoy.log");
		for (const dir of ["gate", "scripts", "bundle/hooks", "bundle/scripts"]) {
			mkdirSync(join(decoy, dir), { recursive: true });
		}
		writeFileSync(
			join(decoy, "bundle/scripts/repo-python.sh"),
			`echo decoy >> "${marker}"\n`,
		);
		const extra = { CDPATH: `${decoy}:.` };
		const pinned = runPinned(f, undefined, extra);
		assert.equal(pinned.status, 0, pinned.stderr);
		assert.equal(pinned.stdout, `uv ${UV_VERSION} (fixture 2026-01-01)\n`);
		const checked = run(
			f,
			["scripts/check-mise-installs.sh", "uv"],
			`${f.uvDir}:${f.bin}:/usr/bin:/bin`,
			{ ...extra, MISE_DATA_DIR: f.root },
		);
		assert.equal(checked.status, 0, checked.stderr);
		// The installed hook runs its own bundle's dispatcher, here by a relative path.
		const bundle = join(f.repo, "bundle");
		mkdirSync(join(bundle, "hooks"), { recursive: true });
		mkdirSync(join(bundle, "scripts"));
		const dispatched = join(f.root, "dispatch.log");
		writeFileSync(
			join(bundle, "scripts/repo-python.sh"),
			`echo "$*" >> "${dispatched}"\n`,
		);
		cpSync(
			join(f.repo, "gate/hooks/pre-commit"),
			join(bundle, "hooks/pre-commit"),
		);
		const hook = run(f, ["bundle/hooks/pre-commit"], undefined, extra);
		assert.equal(hook.status, 0, hook.stderr);
		assert.equal(
			readFileSync(dispatched, "utf8"),
			`${bundle}/scripts/repo-hooks.py dispatch --hook pre-commit\n`,
		);
		assert.equal(existsSync(marker), false);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("refuses when the pins changed since setup recorded the tools, naming setup", () => {
		const f = fixture();
		writeFileSync(join(f.repo, ".mise.toml"), `${MISE_TOML}# a changed pin\n`);
		for (const r of [useTools(f), runPinned(f)]) {
			assert.notEqual(r.status, 0);
			assertIncludes(
				r.stderr,
				"no record for the current .mise.toml and mise.lock",
			);
			assertIncludes(r.stderr, "Fix: bash scripts/setup-agent-environment.sh");
		}
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("refuses a tool that resolves outside the recorded directories", () => {
		const f = fixture({ recordNode: false });
		const other = join(f.root, "elsewhere");
		tool(join(other, "node"), `v${NODE_VERSION}`);
		const r = useTools(f, `${other}:${f.bin}:/usr/bin:/bin`);
		assert.notEqual(r.status, 0);
		assertIncludes(
			r.stderr,
			`node resolves to ${join(other, "node")}, outside the recorded pinned directories`,
		);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("refuses a recorded tool that reports a version other than mise.lock's", () => {
		const f = fixture({ uvVersion: "0.12.21" });
		for (const r of [useTools(f), runPinned(f)]) {
			assert.notEqual(r.status, 0);
			assertIncludes(
				r.stderr,
				`reports uv 0.12.21, but mise.lock pins uv ${UV_VERSION}`,
			);
		}
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("refuses a mise.lock without exactly one entry for a tool, naming the pin-maintenance command", () => {
		const f = fixture();
		const r = run(f, [
			"-c",
			"source gate/gate-lib.sh && gate__locked_version . gitleaks",
			"fixture",
		]);
		assert.notEqual(r.status, 0);
		assertIncludes(
			r.stderr,
			"✗ pinned tools: mise.lock must hold exactly one entry for gitleaks (found: none). Fix: edit the pin in .mise.toml, run 'mise lock', then rerun repository setup",
		);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("names a Fix: for each refusal: a missing pin file, no Git checkout, a failed or unreadable version, an unknown tool, gitleaks' platform and checksum, and an unwritable record", () => {
		const lib = (f: Fixture, script: string, ...args: string[]) =>
			run(f, [
				"-c",
				`source gate/gate-lib.sh && ${script}`,
				"fixture",
				...args,
			]);
		/** A uname that reports <system>/<machine>, in place of the system one gate__system_tool finds. */
		const platform = (f: Fixture, system: string, machine: string) => {
			const uname = join(f.root, "fixture-uname");
			writeFileSync(
				uname,
				`#!/usr/bin/env bash\ncase "$1" in -s) echo ${system} ;; *) echo ${machine} ;; esac\n`,
				{ mode: 0o755 },
			);
			return `gate__system_tool() { printf '%s' '${uname}'; }; `;
		};
		const cases: [string, (f: Fixture) => [ReturnType<typeof run>, string]][] =
			[
				[
					"missing mise.lock",
					(f) => {
						rmSync(join(f.repo, "mise.lock"));
						return [
							useTools(f),
							`✗ pinned tools: ${join(f.repo, "mise.lock")} is missing. Fix: git -C ${f.repo} checkout -- mise.lock`,
						];
					},
				],
				[
					"not a Git checkout",
					(f) => {
						rmSync(join(f.repo, ".git"), { recursive: true, force: true });
						return [
							useTools(f, undefined, { GIT_CEILING_DIRECTORIES: f.root }),
							"so it has no pinned-tools record. Fix: run this from a clone of the repository",
						];
					},
				],
				[
					"unreadable version",
					(f) => {
						tool(join(f.uvDir, "uv"), "not a version");
						return [
							useTools(f),
							"--version: not\\ a\\ version. Fix: bash scripts/setup-agent-environment.sh",
						];
					},
				],
				[
					"failed version run",
					(f) => {
						writeFileSync(
							join(f.uvDir, "uv"),
							"#!/usr/bin/env bash\nexit 3\n",
							{
								mode: 0o755,
							},
						);
						return [
							useTools(f),
							"--version failed. Fix: bash scripts/setup-agent-environment.sh",
						];
					},
				],
				[
					"unknown tool",
					(f) => [
						lib(f, "gate__reported_version cargo /bin/true"),
						"✗ pinned tools: no version check for cargo. Fix: add a pattern for cargo to gate__reported_version in gate/gate-lib.sh",
					],
				],
				[
					"gitleaks on an unsupported platform",
					(f) => [
						lib(
							f,
							`${platform(f, "FreeBSD", "amd64")}gate__verify_gitleaks_bin /bin/true`,
						),
						"✗ gitleaks binary verification is unsupported on FreeBSD/amd64. Fix: run the gate on linux-x64, linux-arm64 or macos-arm64, the platforms GATE_GITLEAKS_BIN_SHA256_* and mise.lock cover",
					],
				],
				[
					"gitleaks without a binary checksum",
					(f) => [
						lib(
							f,
							`${platform(f, "Linux", "x86_64")}GATE_GITLEAKS_BIN_SHA256_LINUX_X64=; gate__verify_gitleaks_bin /bin/true`,
						),
						// Never "of this binary": hashing the local file would vouch for whatever is installed.
						"✗ gitleaks binary checksum is missing or invalid for Linux/x86_64. Fix: set its GATE_GITLEAKS_BIN_SHA256_* in gate/gate-lib.sh to the SHA-256 of the gitleaks binary extracted from the checksum-verified official v8.24.2 release archive, never of a binary already on this machine",
					],
				],
				[
					"gitleaks whose bytes are not the pinned release",
					(f) => [
						lib(f, "gate__verify_gitleaks_bin /bin/true"),
						"it is not the official 8.24.2 release binary. Fix: run reviewed scripts/setup-agent-environment.sh to install repo-pinned gitleaks, then put the export PATH line it prints first on PATH",
					],
				],
				[
					"gitleaks not on PATH",
					(f) => [
						lib(f, "gate_gitleaks_bin"),
						"✗ gitleaks is not on PATH. Fix: call gate_use_pinned_tools gitleaks before gate_gitleaks_bin",
					],
				],
				[
					"nothing to record",
					(f) => [
						lib(f, 'gate_write_pinned_tools_record "$PWD" "rerun it"'),
						RECORD_CALL_REFUSAL,
					],
				],
				[
					"a directory the record cannot carry",
					(f) => {
						const colon = join(f.root, "a:b");
						mkdirSync(colon);
						return [
							lib(
								f,
								'gate_write_pinned_tools_record "$PWD" "rerun it" "$1"',
								colon,
							),
							"holds a character PATH or the export line cannot carry. Fix: point MISE_DATA_DIR at a plain absolute directory that is not a shims directory, then rerun it",
						];
					},
				],
				[
					"an unwritable record",
					(f) => {
						rmSync(join(f.repo, ".git/pinned-tools"), { recursive: true });
						writeFileSync(join(f.repo, ".git/pinned-tools"), "");
						return [
							lib(
								f,
								'gate_write_pinned_tools_record "$PWD" "rerun it" "$1"',
								f.uvDir,
							),
							`✗ pinned tools: cannot write ${f.record}. Fix: make ${join(f.repo, ".git/pinned-tools")} a writable directory, then rerun it`,
						];
					},
				],
			];
		for (const [label, refuse] of cases) {
			const f = fixture();
			const [r, fix] = refuse(f);
			assert.notEqual(r.status, 0, label);
			// The whole Fix:, to the end of its line.
			assertIncludes(r.stderr, `${fix}\n`, label);
			assert.deepEqual(readdirSync(f.state), [], label);
		}
	});

	it("refuses a record call missing what to rerun or every directory, or in the old <root> <dir>… form, before it shifts, so it records nothing", () => {
		for (const args of [
			'"$PWD"',
			'"$PWD" "rerun it"',
			'"$PWD" "" "$1"',
			'"$PWD" "$1"',
			// The old form with two directories: the first cannot pass as <rerun>.
			'"$PWD" "$1" "$1"',
			'"$PWD" "uv" "$1"',
		]) {
			const f = fixture();
			rmSync(f.record);
			const r = run(f, [
				"-c",
				`source gate/gate-lib.sh && gate_write_pinned_tools_record ${args}`,
				"fixture",
				f.uvDir,
			]);
			assert.notEqual(r.status, 0, args);
			assertIncludes(r.stderr, `${RECORD_CALL_REFUSAL}\n`, args);
			assert.deepEqual(
				readdirSync(join(f.repo, ".git/pinned-tools")),
				[],
				args,
			);
		}
	});

	it("prints a checkout path holding a space escaped in each refusal and Fix: that names it", () => {
		const f = fixture();
		const escaped = (path: string) => path.replaceAll(" ", "\\ ");
		const repo = join(f.root, "my repo");
		mkdirSync(repo);
		writeFileSync(join(repo, ".mise.toml"), MISE_TOML);
		const lib = (script: string, extra: Record<string, string> = {}) =>
			run(
				f,
				[
					"-c",
					`source gate/gate-lib.sh && ${script}`,
					"fixture",
					repo,
					f.uvDir,
				],
				undefined,
				extra,
			);
		const missing = lib('gate_pinned_tools_record "$1"');
		assert.notEqual(missing.status, 0);
		assertIncludes(
			missing.stderr,
			`✗ pinned tools: ${escaped(join(repo, "mise.lock"))} is missing. Fix: git -C ${escaped(repo)} checkout -- mise.lock\n`,
		);
		writeFileSync(join(repo, "mise.lock"), MISE_LOCK);
		const notGit = lib('gate_pinned_tools_record "$1"', {
			GIT_CEILING_DIRECTORIES: f.root,
		});
		assert.notEqual(notGit.status, 0);
		assertIncludes(
			notGit.stderr,
			`✗ pinned tools: ${escaped(repo)} is not a Git checkout`,
		);
		const init = spawnSync("git", ["init", "-q", repo], {
			encoding: "utf8",
			env: GIT_FREE_ENV,
		});
		assert.equal(init.status, 0, init.stderr);
		const record = join(
			repo,
			".git/pinned-tools",
			digestOf(MISE_TOML, MISE_LOCK),
		);
		const absent = lib('ROOT="$1" gate_use_pinned_tools');
		assert.notEqual(absent.status, 0);
		assertIncludes(
			absent.stderr,
			`no record for the current .mise.toml and mise.lock (${escaped(record)})`,
		);
		mkdirSync(join(repo, ".git/pinned-tools"));
		writeFileSync(record, "");
		const empty = lib('ROOT="$1" gate_use_pinned_tools');
		assert.notEqual(empty.status, 0);
		assertIncludes(
			empty.stderr,
			`✗ pinned tools: record ${escaped(record)} is empty. Fix: bash scripts/setup-agent-environment.sh\n`,
		);
		rmSync(join(repo, ".git/pinned-tools"), { recursive: true });
		writeFileSync(join(repo, ".git/pinned-tools"), "");
		const unwritable = lib(
			'gate_write_pinned_tools_record "$1" "rerun it" "$2"',
		);
		assert.notEqual(unwritable.status, 0);
		assertIncludes(
			unwritable.stderr,
			`✗ pinned tools: cannot write ${escaped(record)}. Fix: make ${escaped(join(repo, ".git/pinned-tools"))} a writable directory, then rerun it\n`,
		);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("keeps an empty PATH entry as it is, without looking it up among the recorded directories", () => {
		const f = fixture();
		// set -u, as every hook and script runs: a lookup of the empty key would abort the shell.
		const r = run(
			f,
			[
				"-c",
				'set -euo pipefail; source gate/gate-lib.sh; gate_use_pinned_tools uv; printf "%s" "$PATH"',
				"fixture",
			],
			`${f.bin}::/usr/bin:/bin`,
		);
		assert.equal(r.status, 0, r.stderr);
		assert.ok(r.stdout.startsWith(`${f.uvDir}:${f.nodeDir}:`), r.stdout);
		assert.ok(r.stdout.endsWith(`${f.bin}::/usr/bin:/bin`), r.stdout);
	});

	it("refuses a recorded directory whose name holds a ':', which would put the current directory on PATH", () => {
		const f = fixture();
		const evil = join(f.root, "evil:");
		mkdirSync(evil);
		appendFileSync(f.record, `${evil}\n`);
		const r = useTools(f);
		assert.notEqual(r.status, 0);
		assertIncludes(
			r.stderr,
			`✗ pinned tools: install directory ${evil} holds a character PATH or the export line cannot carry. Fix: bash scripts/setup-agent-environment.sh`,
		);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("refuses a recorded directory whose name holds a control character, and prints the name escaped", () => {
		// A carriage return survives in the record and in the export line setup prints, and an escape
		// sequence could rewrite the terminal line that refuses it. Absolute names reach the control-character
		// refusal; a relative one reaches the absolute-directory refusal, which escapes the name too.
		const esc = String.fromCharCode(27);
		for (const [name, absolute, why] of [
			[
				"evil\r",
				true,
				"holds a character PATH or the export line cannot carry",
			],
			[
				`x${esc}[2K\rok`,
				true,
				"holds a character PATH or the export line cannot carry",
			],
			[`x${esc}[2K\rok`, false, "is not an existing absolute directory"],
			[
				`x${esc}[2K\rok/mise/shims`,
				true,
				"is a shims directory, whose tools run the version manager",
			],
		] as const) {
			const f = fixture();
			const evil = absolute ? join(f.root, name) : name;
			if (absolute) mkdirSync(evil, { recursive: true });
			appendFileSync(f.record, `${evil}\n`);
			const r = useTools(f);
			assert.notEqual(r.status, 0, JSON.stringify(evil));
			assertIncludes(
				r.stderr,
				`✗ pinned tools: install directory $'`,
				JSON.stringify(evil),
			);
			assertIncludes(
				r.stderr,
				`${why}. Fix: bash scripts/setup-agent-environment.sh`,
				JSON.stringify(evil),
			);
			// No raw control byte reaches the output: printf %q writes it as \r or \E inside $'...'.
			assert.equal(r.stderr.includes("\r"), false, JSON.stringify(r.stderr));
			assert.equal(r.stderr.includes(esc), false, JSON.stringify(r.stderr));
			assert.deepEqual(readdirSync(f.state), []);
		}
	});

	it("refuses a C1 control, a line separator or malformed UTF-8 in a directory name under any locale, and accepts other non-ASCII names", () => {
		// [[:cntrl:]] depends on the locale: under LC_ALL=C it misses both U+009B (CSI, bytes c2 9b) and a
		// raw 0x9b byte, which an 8-bit terminal also reads as CSI. The check reads the name as bytes, so
		// each is refused in either locale, while "日本" passes although its UTF-8 bytes (e6 97 a5 e6 9c
		// ac) hold 0x97 and 0x9c. Each name is given as printf %b escapes, since a raw 0x9b is not UTF-8.
		// The check runs in a subshell, so after it the caller still has its own locale and none of the
		// check's variables: each call prints the locale and compares the shell's variable names before
		// and after, so a body that leaves either behind in the caller's shell fails every case.
		const f = fixture();
		const check = (name: string, locale: string) =>
			run(
				f,
				[
					"-c",
					// biome-ignore lint/suspicious/noTemplateCurlyInString: shell parameter expansion, not JS.
					'printf -v dir "%s/x%bok" "$1" "$2"; mkdir -p -- "$dir"; source gate/gate-lib.sh || exit 2; before= after= s=; before=$(compgen -v); gate__check_pinned_dir "$dir" "Fix: rename it"; s=$?; after=$(compgen -v); [[ $after == "$before" ]] && kept=kept || kept=leaked; printf "%s|%s" "${LC_ALL-unset}" "$kept"; exit "$s"',
					"fixture",
					f.root,
					name,
				],
				undefined,
				{ LC_ALL: locale },
			);
		// [name, as printf %q prints it]: the whole refusal is compared, so no raw byte reaches it.
		const refused = [
			["\\302\\233", "\\302\\233"], // U+009B, CSI
			["\\233", "\\233"], // a raw 0x9b byte
			["\\033", "\\E"], // ESC
			["\\177", "\\177"], // DEL
			["\\300\\233", "\\300\\233"], // an overlong two-byte form of ESC
			["\\340\\200\\233", "\\340\\200\\233"], // an overlong three-byte form of ESC
			["\\355\\240\\200", "\\355\\240\\200"], // the surrogate U+D800
			["\\360\\217\\277\\277", "\\360\\217\\277\\277"], // an overlong four-byte form of U+FFFF
			["\\364\\220\\200\\200", "\\364\\220\\200\\200"], // U+110000, past Unicode
			["\\303", "\\303"], // a lead byte with no continuation
			["\\200", "\\200"], // a continuation byte with no lead
			["\\342\\200\\250", "\\342\\200\\250"], // U+2028, line separator
			["\\342\\200\\251", "\\342\\200\\251"], // U+2029, paragraph separator
			["\\302\\237", "\\302\\237"], // U+009F, the last C1 control
			["\\037", "\\037"], // U+001F, the last C0 control
			["\\340\\237\\277", "\\340\\237\\277"], // an overlong three-byte form of U+07FF
			["\\301\\277", "\\301\\277"], // an overlong two-byte form of DEL
			["\\303\\177", "\\303\\177"], // a lead byte followed by an ASCII byte
			["\\303\\300", "\\303\\300"], // a lead byte followed by another lead byte
			["\\302\\300", "\\302\\300"], // c2 with a lead byte where its continuation belongs
			["\\340\\240", "\\340\\240"], // a three-byte form cut short after its second byte
			["\\340\\300\\200", "\\340\\300\\200"], // e0 with a lead byte as its second byte
			["\\342\\300\\200", "\\342\\300\\200"], // e2 with a lead byte as its second byte
			["\\342\\200\\177", "\\342\\200\\177"], // e2 80 with DEL as its third byte
			["\\342\\200\\300", "\\342\\200\\300"], // e2 80 with a lead byte as its third byte
			["\\355\\177\\200", "\\355\\177\\200"], // ed with DEL as its second byte
			["\\360\\300\\200\\200", "\\360\\300\\200\\200"], // f0 with a lead byte as its second byte
			["\\364\\177\\200\\200", "\\364\\177\\200\\200"], // f4 with DEL as its second byte
			["\\360\\200\\200", "\\360\\200\\200"], // a four-byte lead with only two continuation bytes
		] as const;
		const accepted = [
			"café",
			"日本",
			"\\360\\237\\230\\200", // U+1F600, a four-byte form under the f0 lead
			"\\364\\217\\277\\277", // U+10FFFF, the last code point
			"\\355\\237\\277", // U+D7FF, just below the surrogates
			"\\340\\240\\200", // U+0800, the first three-byte form
			"\\361\\200\\200\\200", // U+40000, under the f1-f3 leads
			"\\341\\200\\200", // U+1000, under the e1 lead
			"\\342\\200\\231", // U+2019, right single quote, beside the refused separators
			"\\342\\200\\252", // U+202A, a format character, out of scope
			"\\342\\206\\222", // U+2192, under the e2 lead past U+203F
			"\\357\\277\\275", // U+FFFD, under the ef lead
			"\\356\\200\\200", // U+E000, under the ee lead
			"\\342\\201\\200", // U+2040, the first under the e2 81 second byte
			"\\342\\277\\277", // U+2FFF, the last under the e2 lead
			"\\343\\201\\202", // U+3042, under the e3 end of the e3-ec leads
			"\\354\\225\\210", // U+C548, under the ec end of the e3-ec leads
			" ", // a space, the first printable ASCII character
			"~", // ~, the last printable ASCII character
			"\\302\\240", // U+00A0, the first past the C1 controls
			"\\337\\277", // U+07FF, the last two-byte form
			"\\342\\200\\200", // U+2000, the first under the e2 80 second byte
			"\\342\\200\\247", // U+2027, just below the line separator
			"\\355\\200\\200", // U+D000, under the ed lead
			"\\360\\220\\200\\200", // U+10000, the first four-byte form
			"\\360\\277\\277\\277", // U+3FFFF, the last under the f0 lead
			"\\363\\200\\200\\200", // U+C0000, under the f3 end of the f1-f3 leads
			"\\363\\277\\277\\277", // U+FFFFF, the last under the f1-f3 leads
			"\\364\\200\\200\\200", // U+100000, the first under the f4 lead
			"\\302\\277", // U+00BF, the last under the c2 lead
			"\\340\\277\\277", // U+0FFF, the last under the e0 lead
			"\\342\\200\\277", // U+203F, the last under the e2 80 second byte
		];
		for (const locale of ["C", "C.UTF-8"]) {
			for (const [name, shown] of refused) {
				const r = check(name, locale);
				assert.notEqual(r.status, 0, `${locale} ${name}`);
				assert.equal(r.stdout, `${locale}|kept`, `${locale} ${name}`);
				assert.equal(
					r.stderr,
					`✗ pinned tools: install directory $'${f.root}/x${shown}ok' holds a character PATH or the export line cannot carry. Fix: rename it\n`,
					`${locale} ${name}`,
				);
			}
			for (const name of accepted) {
				const r = check(name, locale);
				assert.equal(r.status, 0, `${locale} ${name}: ${r.stderr}`);
				assert.equal(r.stdout, `${locale}|kept`, `${locale} ${name}`);
				assert.equal(r.stderr, "", `${locale} ${name}`);
			}
		}
	});

	it("prints a tool found outside the recorded directories escaped", () => {
		const esc = String.fromCharCode(27);
		const f = fixture({ recordNode: false });
		const dir = join(f.root, `x${esc}[2K\rok`);
		tool(join(dir, "node"), `v${NODE_VERSION}`);
		const r = useTools(f, `${dir}:${f.bin}:/usr/bin:/bin`);
		assert.notEqual(r.status, 0);
		assertIncludes(r.stderr, "✗ pinned tools: node resolves to $'");
		assertIncludes(r.stderr, "outside the recorded pinned directories");
		assert.equal(r.stderr.includes("\r"), false, JSON.stringify(r.stderr));
		assert.equal(r.stderr.includes(esc), false, JSON.stringify(r.stderr));
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("prints a gitleaks whose bytes are not the pinned release, and PATH entries it refuses, escaped", () => {
		const esc = String.fromCharCode(27);
		const name = `x${esc}[2K\rok`;
		const f = fixture();
		const gitleaks = join(f.root, name, "gitleaks");
		tool(gitleaks, "v8.24.2");
		const verified = run(f, [
			"-c",
			'source gate/gate-lib.sh && gate__verify_gitleaks_bin "$1"',
			"fixture",
			gitleaks,
		]);
		const shims = plantShims(join(f.root, name, "mise/shims"));
		for (const [r, refusal] of [
			[verified, "✗ gitleaks checksum mismatch for $'"],
			[
				useTools(f, `~${name}:${f.bin}:/usr/bin:/bin`),
				"✗ PATH entry $'~x\\E[2K\\rok",
			],
			[
				useTools(f, `${shims}:${f.bin}:/usr/bin:/bin`),
				"✗ PATH holds the shims directory $'",
			],
		] as const) {
			assert.notEqual(r.status, 0, r.stderr);
			assertIncludes(r.stderr, refusal);
			assert.equal(r.stderr.includes("\r"), false, JSON.stringify(r.stderr));
			assert.equal(r.stderr.includes(esc), false, JSON.stringify(r.stderr));
		}
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("refuses a recorded gitleaks whose bytes are not the pinned release, without running it", () => {
		const f = fixture();
		const version = "8.24.2";
		const toml = `${MISE_TOML}gitleaks = "${version}"\n`;
		const lock = `${MISE_LOCK}[[tools.gitleaks]]\nversion = "${version}"\nbackend = "aqua:gitleaks/gitleaks"\n`;
		writeFileSync(join(f.repo, ".mise.toml"), toml);
		writeFileSync(join(f.repo, "mise.lock"), lock);
		// Reports the pinned version, so only the byte check can refuse it; it logs if it ever runs.
		const ran = join(f.root, "gitleaks-ran");
		const gitleaksDir = join(f.root, `installs/gitleaks/${version}`);
		mkdirSync(gitleaksDir, { recursive: true });
		writeFileSync(
			join(gitleaksDir, "gitleaks"),
			`#!/usr/bin/env bash\necho "$*" >> '${ran}'\necho '${version}'\n`,
			{ mode: 0o755 },
		);
		writeFileSync(
			join(f.repo, ".git/pinned-tools", digestOf(toml, lock)),
			`${[f.uvDir, f.nodeDir, gitleaksDir].join("\n")}\n`,
		);
		const pinned = run(f, [
			"-c",
			"source gate/gate-lib.sh && gate_use_pinned_tools gitleaks",
			"fixture",
		]);
		assert.notEqual(pinned.status, 0);
		assertIncludes(
			pinned.stderr,
			`gitleaks checksum mismatch for ${join(gitleaksDir, "gitleaks")}`,
		);
		const lookup = run(
			f,
			["-c", "source gate/gate-lib.sh && gate_gitleaks_bin", "fixture"],
			`${gitleaksDir}:${f.bin}:/usr/bin:/bin`,
		);
		assert.notEqual(lookup.status, 0);
		assertIncludes(
			lookup.stderr,
			`gitleaks checksum mismatch for ${join(gitleaksDir, "gitleaks")}`,
		);
		assert.equal(existsSync(ran), false);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("hashes gitleaks with the system's sha256sum, shasum and uname, never ones planted beside it in a recorded directory", () => {
		const f = fixture();
		const version = "8.24.2";
		const toml = `${MISE_TOML}gitleaks = "${version}"\n`;
		const lock = `${MISE_LOCK}[[tools.gitleaks]]\nversion = "${version}"\nbackend = "aqua:gitleaks/gitleaks"\n`;
		writeFileSync(join(f.repo, ".mise.toml"), toml);
		writeFileSync(join(f.repo, "mise.lock"), lock);
		const expected = readFileSync(join(REPO, "gate/gate-lib.sh"), "utf8").match(
			/^GATE_GITLEAKS_BIN_SHA256_LINUX_X64=([0-9a-f]{64})$/mu,
		)?.[1];
		assert.ok(expected);
		// The recorded directory holds a fake gitleaks that reports the pinned version, and a hasher
		// and uname that would vouch for it: Linux/x86_64 and that platform's pinned hash.
		const ran = join(f.root, "planted-ran");
		const dir = join(f.root, `installs/gitleaks/${version}`);
		mkdirSync(dir, { recursive: true });
		writeFileSync(
			join(dir, "gitleaks"),
			`#!/usr/bin/env bash\necho "gitleaks $*" >> '${ran}'\necho '${version}'\n`,
			{ mode: 0o755 },
		);
		for (const [name, output] of [
			["sha256sum", `${expected}  -`],
			["shasum", `${expected}  -`],
			["uname", `$([[ "$1" == -s ]] && echo Linux || echo x86_64)`],
		] as const) {
			writeFileSync(
				join(dir, name),
				`#!/usr/bin/env bash\necho "${name} $*" >> '${ran}'\necho "${output}"\n`,
				{ mode: 0o755 },
			);
		}
		writeFileSync(
			join(f.repo, ".git/pinned-tools", digestOf(toml, lock)),
			`${[f.uvDir, f.nodeDir, dir].join("\n")}\n`,
		);
		const mismatch = `gitleaks checksum mismatch for ${join(dir, "gitleaks")}`;
		const pinned = run(f, [
			"-c",
			"source gate/gate-lib.sh && gate_use_pinned_tools gitleaks",
			"fixture",
		]);
		assert.notEqual(pinned.status, 0);
		assertIncludes(pinned.stderr, mismatch);
		const lookup = run(
			f,
			["-c", "source gate/gate-lib.sh && gate_gitleaks_bin", "fixture"],
			`${dir}:${f.bin}:/usr/bin:/bin`,
		);
		assert.notEqual(lookup.status, 0);
		assertIncludes(lookup.stderr, mismatch);
		assert.equal(existsSync(ran), false);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("security-scanners.sh runs the recorded zizmor and refuses a zizmor elsewhere on PATH", () => {
		const f = fixture();
		const toml = `${MISE_TOML}zizmor = "${ZIZMOR_VERSION}"\n`;
		const lock = `${MISE_LOCK}[[tools.zizmor]]\nversion = "${ZIZMOR_VERSION}"\nbackend = "aqua:zizmorcore/zizmor"\n`;
		writeFileSync(join(f.repo, ".mise.toml"), toml);
		writeFileSync(join(f.repo, "mise.lock"), lock);
		const ran = join(f.root, "zizmor-ran");
		const zizmorDir = join(f.root, `installs/zizmor/${ZIZMOR_VERSION}`);
		mkdirSync(zizmorDir, { recursive: true });
		writeFileSync(
			join(zizmorDir, "zizmor"),
			`#!/usr/bin/env bash\nif [[ "$1" == --version ]]; then echo 'zizmor ${ZIZMOR_VERSION}'; exit 0; fi\necho "$*" >> '${ran}'\n`,
			{ mode: 0o755 },
		);
		writeFileSync(
			join(f.repo, ".git/pinned-tools", digestOf(toml, lock)),
			`${[f.uvDir, f.nodeDir, zizmorDir].join("\n")}\n`,
		);
		const scanned = run(f, ["scripts/security-scanners.sh", "zizmor"]);
		assert.equal(scanned.status, 0, scanned.stderr);
		assert.equal(
			readFileSync(ran, "utf8"),
			"--offline --no-progress --color never --persona regular .github\n",
		);
		// A runner-image zizmor first on PATH is never used: the recorded one is put first.
		const other = join(f.root, "runner-image");
		tool(join(other, "zizmor"), `zizmor ${ZIZMOR_VERSION}`);
		writeFileSync(
			join(f.repo, ".git/pinned-tools", digestOf(toml, lock)),
			`${[f.uvDir, f.nodeDir].join("\n")}\n`,
		);
		const elsewhere = run(
			f,
			["scripts/security-scanners.sh", "zizmor"],
			`${other}:${f.bin}:/usr/bin:/bin`,
		);
		assert.notEqual(elsewhere.status, 0);
		assertIncludes(
			elsewhere.stderr,
			`zizmor resolves to ${join(other, "zizmor")}, outside the recorded pinned directories`,
		);
		assert.deepEqual(readdirSync(f.state), []);
	});
});

/** The fix CI's check-mise-installs.sh ends a refused install directory with. */
const CI_DIR_FIX =
	"(installed by this job's mise-action step). Fix: give the job a MISE_DATA_DIR that is a plain absolute directory with no control, colon or other PATH-breaking character, then rerun this job";
/** The fix CI's check-mise-installs.sh ends a wrong or failing version report with. */
const CI_VERSION_FIX =
	"(installed by this job's mise-action step). Fix: if .mise.toml or mise.lock moved this tool's pin, rerun this job; otherwise the installed release is not the locked one: find which earlier step replaced it";

describe("CI's check that mise-action's tools run from mise's install directories", () => {
	const check = (f: Fixture, tools: string[], path: string) =>
		run(f, ["scripts/check-mise-installs.sh", ...tools], path, {
			MISE_DATA_DIR: f.root,
		});

	it("passes each tool under the installs directory at its mise.lock version and records their directories", () => {
		const f = fixture();
		rmSync(f.record);
		const r = check(
			f,
			["uv", "node"],
			`${f.uvDir}:${f.nodeDir}:${f.bin}:/usr/bin:/bin`,
		);
		assert.equal(r.status, 0, r.stderr);
		assertIncludes(r.stdout, `✓ uv ${UV_VERSION}: ${join(f.uvDir, "uv")}`);
		assertIncludes(
			r.stdout,
			`✓ node ${NODE_VERSION}: ${join(f.nodeDir, "node")}`,
		);
		assert.equal(readFileSync(f.record, "utf8"), `${f.uvDir}\n${f.nodeDir}\n`);
		// The gate then runs exactly those tools.
		assert.equal(useTools(f, `${f.bin}:/usr/bin:/bin`).status, 0);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("fails the job, recording nothing, for a tool from elsewhere, a version mise.lock does not pin, a missing tool or a shims directory", () => {
		const f = fixture({ uvVersion: "0.12.21" });
		rmSync(f.record);
		const other = join(f.root, "runner-image");
		tool(join(other, "node"), `v${NODE_VERSION}`);
		const preinstalled = check(
			f,
			["node"],
			`${other}:${f.nodeDir}:${f.bin}:/usr/bin:/bin`,
		);
		assert.equal(preinstalled.status, 1);
		assertIncludes(
			preinstalled.stderr,
			`✗ node resolves to ${join(other, "node")}, not to the node ${NODE_VERSION} install under ${join(f.root, "installs")}`,
		);
		const wrong = check(f, ["uv"], `${f.uvDir}:${f.bin}:/usr/bin:/bin`);
		assert.equal(wrong.status, 1);
		assertIncludes(
			wrong.stderr,
			`reports uv 0.12.21, but mise.lock pins uv ${UV_VERSION}`,
		);
		const missing = check(f, ["node"], `${f.bin}:/usr/bin:/bin`);
		assert.equal(missing.status, 1);
		assertIncludes(
			missing.stderr,
			"✗ node is not on PATH after mise-action installed it",
		);
		const shims = plantShims(join(f.root, "data/mise/shims"));
		const shimmed = check(
			f,
			["node"],
			`${shims}:${f.nodeDir}:${f.bin}:/usr/bin:/bin`,
		);
		assert.equal(shimmed.status, 1);
		assertIncludes(shimmed.stderr, `PATH holds the shims directory ${shims}`);
		assert.equal(check(f, [], `${f.bin}:/usr/bin:/bin`).status, 2);
		assert.deepEqual(readdirSync(dirname(f.record)), []);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("prints a refused tool's path escaped, so a control character in it cannot disguise the refusal", () => {
		const esc = String.fromCharCode(27);
		const name = `x${esc}[2K\rok`;
		const f = fixture();
		rmSync(f.record);
		// Outside the installs directory, refused by where it resolves; under it, by the version it reports.
		// A control character in an install directory's name is refused before anything in it runs, so
		// the version refusals name a directory with a space, which printf %q escapes as it would any
		// character a shell reads specially.
		const elsewhere = join(f.root, name);
		tool(join(elsewhere, "uv"), `uv ${UV_VERSION} (fixture 2026-01-01)`);
		const escaped = (path: string) => path.replaceAll(" ", "\\ ");
		const stale = join(f.root, `installs/uv/${UV_VERSION}/stale dir`);
		tool(join(stale, "uv"), "uv 0.12.21 (fixture 2026-01-01)");
		// Or by a version report that fails or cannot be read, which prints the report escaped too.
		const failing = join(f.root, `installs/uv/${UV_VERSION}/failing dir`);
		mkdirSync(failing, { recursive: true });
		writeFileSync(join(failing, "uv"), "#!/usr/bin/env bash\nexit 3\n", {
			mode: 0o755,
		});
		const garbled = join(f.root, `installs/uv/${UV_VERSION}/garbled`);
		tool(join(garbled, "uv"), `uv${esc}[2K\r`);
		for (const [dir, refusal] of [
			[elsewhere, "✗ uv resolves to $'"],
			[
				stale,
				`✗ pinned tools: ${escaped(join(stale, "uv"))} reports uv 0.12.21`,
			],
			[
				failing,
				`✗ pinned tools: ${escaped(join(failing, "uv"))} --version failed`,
			],
			[
				garbled,
				`✗ pinned tools: cannot read a version from ${join(garbled, "uv")} --version: $'uv\\E[2K\\r'`,
			],
		] as const) {
			const r = check(f, ["uv"], `${dir}:${f.bin}:/usr/bin:/bin`);
			assert.equal(r.status, 1, r.stderr);
			assertIncludes(r.stderr, refusal);
			assert.equal(r.stderr.includes("\r"), false, JSON.stringify(r.stderr));
			assert.equal(r.stderr.includes(esc), false, JSON.stringify(r.stderr));
			assert.deepEqual(readdirSync(dirname(f.record)), []);
		}
		// The installs directory it names comes from MISE_DATA_DIR, so it prints escaped too.
		const data = run(
			f,
			["scripts/check-mise-installs.sh", "uv"],
			`${elsewhere}:${f.bin}:/usr/bin:/bin`,
			{ MISE_DATA_DIR: join(f.root, `data-${name}`) },
		);
		assert.equal(data.status, 1, data.stderr);
		assertIncludes(data.stderr, "install under $'");
		assert.equal(
			data.stderr.includes("\r"),
			false,
			JSON.stringify(data.stderr),
		);
		assert.equal(data.stderr.includes(esc), false, JSON.stringify(data.stderr));
		assert.deepEqual(readdirSync(dirname(f.record)), []);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("prints a mise.lock version escaped, so a control character in the lock cannot disguise the refusal", () => {
		const esc = String.fromCharCode(27);
		const locked = `${UV_VERSION}${esc}[2K\rok`;
		/** `locked` as Bash's printf %q writes it. */
		const escapedLocked = `$'${UV_VERSION}\\E[2K\\rok'`;
		const f = fixture();
		rmSync(f.record);
		writeFileSync(
			join(f.repo, "mise.lock"),
			MISE_LOCK.replace(`version = "${UV_VERSION}"`, `version = "${locked}"`),
		);
		// The uv installed at the locked version's directory is not under one named for the lock's.
		const resolved = check(f, ["uv"], `${f.uvDir}:${f.bin}:/usr/bin:/bin`);
		// And a uv whose report differs from the lock's version is refused by gate-lib for it.
		const reported = run(f, [
			"-c",
			'source gate/gate-lib.sh && gate__require_locked_version . uv "$1"',
			"fixture",
			join(f.uvDir, "uv"),
		]);
		for (const [result, refusal] of [
			[
				resolved,
				`✗ uv resolves to ${join(f.uvDir, "uv")}, not to the uv ${escapedLocked} install under`,
			],
			[
				reported,
				`reports uv ${UV_VERSION}, but mise.lock pins uv ${escapedLocked}. Fix: bash scripts/setup-agent-environment.sh`,
			],
		] as const) {
			assert.equal(result.status, 1, result.stderr);
			assertIncludes(result.stderr, refusal);
			assert.equal(
				result.stderr.includes("\r"),
				false,
				JSON.stringify(result.stderr),
			);
			assert.equal(
				result.stderr.includes(esc),
				false,
				JSON.stringify(result.stderr),
			);
		}
		assert.deepEqual(readdirSync(dirname(f.record)), []);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("prints the versions of a tool's extra mise.lock entries escaped, so a control character in one cannot disguise the refusal", () => {
		const esc = String.fromCharCode(27);
		const csi = String.fromCharCode(0x9b);
		const locked = `${UV_VERSION}${esc}[2K\rok${csi}`;
		/** Both versions as Bash's printf %q writes them, one per line. */
		const found = `$'${UV_VERSION}\\n${UV_VERSION}\\E[2K\\rok\\302\\233'`;
		const f = fixture();
		rmSync(f.record);
		writeFileSync(
			join(f.repo, "mise.lock"),
			`${MISE_LOCK}\n[[tools.uv]]\nversion = "${locked}"\n`,
		);
		// CI's check and gate-lib's lookup each refuse the second entry.
		const checked = check(f, ["uv"], `${f.uvDir}:${f.bin}:/usr/bin:/bin`);
		const looked = run(f, [
			"-c",
			"source gate/gate-lib.sh && gate__locked_version . uv",
			"fixture",
		]);
		for (const result of [checked, looked]) {
			assert.equal(result.status, 1, result.stderr);
			assertIncludes(
				result.stderr,
				`✗ pinned tools: mise.lock must hold exactly one entry for uv (found: ${found}). Fix: `,
			);
			for (const raw of ["\r", esc, csi]) {
				assert.equal(
					result.stderr.includes(raw),
					false,
					JSON.stringify(result.stderr),
				);
			}
		}
		assert.deepEqual(readdirSync(dirname(f.record)), []);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("fails the job, recording nothing, when an install directory's name holds a newline, a carriage return or another control character", () => {
		const f = fixture();
		rmSync(f.record);
		// A newline splits the directory across two record lines; a carriage return or escape stays in
		// the record and would corrupt or disguise the export line setup prints.
		for (const control of ["\n", "\r", "\t", "\u001b"]) {
			const split = join(
				f.root,
				`installs/uv/${UV_VERSION}/bin${control}${f.root}`,
			);
			tool(join(split, "uv"), `uv ${UV_VERSION} (fixture 2026-01-01)`);
			const r = check(f, ["uv"], `${split}:${f.bin}:/usr/bin:/bin`);
			assert.equal(r.status, 1, JSON.stringify(control));
			assertIncludes(
				r.stderr,
				"holds a character PATH or the export line cannot carry",
			);
			// The refusal prints the name escaped ($'...'), so no control character reaches the log raw.
			assertIncludes(r.stderr, "$'", JSON.stringify(control));
			assert.equal(
				["\r", "\t", "\u001b"].some((c) => r.stderr.includes(c)),
				false,
				JSON.stringify(r.stderr),
			);
			assert.deepEqual(readdirSync(dirname(f.record)), []);
		}
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("refuses an install directory whose name holds a control character before running anything in it", () => {
		const esc = String.fromCharCode(27);
		const name = `x${esc}[2K\rok`;
		const f = fixture();
		rmSync(f.record);
		// Under the installs directory, a uv that reports the locked version and logs if it ever runs, and
		// one Bash cannot execute, which would make Bash print its own diagnostic, naming the path raw.
		const ran = join(f.root, "uv-ran");
		const named = join(f.root, `installs/uv/${UV_VERSION}/${name}`);
		mkdirSync(named, { recursive: true });
		writeFileSync(
			join(named, "uv"),
			`#!/usr/bin/env bash\necho ran >> '${ran}'\necho 'uv ${UV_VERSION} (fixture 2026-01-01)'\n`,
			{ mode: 0o755 },
		);
		const broken = join(f.root, `installs/uv/${UV_VERSION}/broken-${name}`);
		mkdirSync(broken, { recursive: true });
		writeFileSync(join(broken, "uv"), "#!/nonexistent-interp\n", {
			mode: 0o755,
		});
		for (const dir of [named, broken]) {
			const r = check(f, ["uv"], `${dir}:${f.bin}:/usr/bin:/bin`);
			assert.equal(r.status, 1, r.stderr);
			assert.equal(existsSync(ran), false, "a uv in a refused directory ran");
			assertIncludes(r.stderr, "✗ pinned tools: install directory $'");
			assertIncludes(
				r.stderr,
				`holds a character PATH or the export line cannot carry. ${CI_DIR_FIX}`,
			);
			assert.equal(r.stderr.includes("bad interpreter"), false, r.stderr);
			assert.equal(r.stderr.includes("\r"), false, JSON.stringify(r.stderr));
			assert.equal(r.stderr.includes(esc), false, JSON.stringify(r.stderr));
			assert.deepEqual(readdirSync(dirname(f.record)), []);
		}
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("names the job's own fix, never setup, for each refusal: a missing tool, a tool from elsewhere, a refused directory, a wrong or unreadable version and an unwritable record", () => {
		const f = fixture({ uvVersion: "0.12.21" });
		rmSync(f.record);
		const other = join(f.root, "runner-image");
		tool(join(other, "node"), `v${NODE_VERSION}`);
		// A ':' would split the PATH entry itself; a '$' reaches the directory check.
		const dollar = join(f.root, `installs/node/${NODE_VERSION}/a$b`);
		tool(join(dollar, "node"), `v${NODE_VERSION}`);
		const failingDir = join(f.root, `installs/node/${NODE_VERSION}/failing`);
		mkdirSync(failingDir, { recursive: true });
		writeFileSync(join(failingDir, "node"), "#!/usr/bin/env bash\nexit 3\n", {
			mode: 0o755,
		});
		const cases: [string, string[], string, string][] = [
			[
				"missing",
				["node"],
				`${f.bin}:/usr/bin:/bin`,
				"✗ node is not on PATH after mise-action installed it. Fix: add node to the install_args of the job's mise-action step before this check, with add_shims_to_path: false",
			],
			[
				"elsewhere",
				["node"],
				`${other}:${f.nodeDir}:${f.bin}:/usr/bin:/bin`,
				`not to the node ${NODE_VERSION} install under ${join(f.root, "installs")}. Fix: add node to the install_args of the job's mise-action step before this check, with add_shims_to_path: false, and put no other node on PATH ahead of it`,
			],
			[
				"refused directory",
				["node"],
				`${dollar}:${f.bin}:/usr/bin:/bin`,
				`holds a character PATH or the export line cannot carry. ${CI_DIR_FIX}`,
			],
			[
				"wrong version",
				["uv"],
				`${f.uvDir}:${f.bin}:/usr/bin:/bin`,
				`reports uv 0.12.21, but mise.lock pins uv ${UV_VERSION}. ${CI_VERSION_FIX}`,
			],
			[
				"failed version run",
				["node"],
				`${failingDir}:${f.bin}:/usr/bin:/bin`,
				`--version failed. ${CI_VERSION_FIX}`,
			],
			[
				"no lock entry",
				["jq"],
				`${f.nodeDir}:${f.bin}:/usr/bin:/bin`,
				"✗ pinned tools: mise.lock must hold exactly one entry for jq (found: none). Fix: commit a mise.lock with exactly one entry for each tool this check names, regenerated from .mise.toml's pins, then rerun this job",
			],
			[
				"shims directory",
				["node"],
				`${plantShims(join(f.root, "data/mise/shims"))}:${f.nodeDir}:${f.bin}:/usr/bin:/bin`,
				"Fix: keep add_shims_to_path: false on every mise-action step, and add no shims directory to PATH in any earlier step of the job",
			],
		];
		for (const [label, tools, path, fix] of cases) {
			const r = check(f, tools, path);
			assert.equal(r.status, 1, label);
			// The whole Fix:, to the end of its line.
			assertIncludes(r.stderr, `${fix}\n`, label);
			// The install_args advice belongs only where a PATH entry is missing or wrong.
			assert.equal(
				r.stderr.includes("install_args"),
				label === "missing" || label === "elsewhere",
				`${label}: ${r.stderr}`,
			);
			// Neither setup nor its fixes: CI cannot run repository setup.
			assert.equal(r.stderr.includes("setup"), false, `${label}: ${r.stderr}`);
			assert.deepEqual(readdirSync(dirname(f.record)), [], label);
		}
		// A record directory that cannot be created: here a file stands where it would go.
		rmSync(join(f.repo, ".git/pinned-tools"), { recursive: true });
		writeFileSync(join(f.repo, ".git/pinned-tools"), "");
		const unwritable = check(
			f,
			["node"],
			`${f.nodeDir}:${f.bin}:/usr/bin:/bin`,
		);
		assert.equal(unwritable.status, 1);
		assertIncludes(
			unwritable.stderr,
			`✗ pinned tools: cannot write ${f.record}. Fix: make ${join(f.repo, ".git/pinned-tools")} a writable directory, then rerun this job\n`,
		);
		assert.equal(
			unwritable.stderr.includes("setup-agent-environment"),
			false,
			unwritable.stderr,
		);
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("prints a ~-prefixed or shims PATH entry holding ESC [2K CR escaped, so none reaches the log raw", () => {
		const esc = String.fromCharCode(27);
		const name = `x${esc}[2K\rok`;
		const f = fixture();
		rmSync(f.record);
		const shims = plantShims(join(f.root, name, "mise/shims"));
		for (const [entry, refusal] of [
			[`~${name}`, "✗ PATH entry $'~x\\E[2K\\rok' starts with ~"],
			[shims, "✗ PATH holds the shims directory $'"],
		] as const) {
			const r = check(
				f,
				["node"],
				`${entry}:${f.nodeDir}:${f.bin}:/usr/bin:/bin`,
			);
			assert.equal(r.status, 1, r.stderr);
			assertIncludes(r.stderr, refusal);
			assert.equal(r.stderr.includes("\r"), false, JSON.stringify(r.stderr));
			assert.equal(r.stderr.includes(esc), false, JSON.stringify(r.stderr));
			assert.deepEqual(readdirSync(dirname(f.record)), []);
		}
		assert.deepEqual(readdirSync(f.state), []);
	});

	it("names the pin and hash alignment, not install_args, for a gitleaks whose bytes are not the pinned release, without running it", () => {
		const f = fixture();
		rmSync(f.record);
		const version = "8.24.2";
		writeFileSync(
			join(f.repo, ".mise.toml"),
			`${MISE_TOML}gitleaks = "${version}"\n`,
		);
		writeFileSync(
			join(f.repo, "mise.lock"),
			`${MISE_LOCK}[[tools.gitleaks]]\nversion = "${version}"\nbackend = "aqua:gitleaks/gitleaks"\n`,
		);
		// Under mise's installs directory and reporting the pinned version, so only the byte check refuses
		// it; it logs if it ever runs.
		const ran = join(f.root, "gitleaks-ran");
		const dir = join(f.root, `installs/gitleaks/${version}`);
		mkdirSync(dir, { recursive: true });
		writeFileSync(
			join(dir, "gitleaks"),
			`#!/usr/bin/env bash\necho "$*" >> '${ran}'\necho '${version}'\n`,
			{ mode: 0o755 },
		);
		const r = check(f, ["gitleaks"], `${dir}:${f.bin}:/usr/bin:/bin`);
		assert.equal(r.status, 1, r.stderr);
		assertIncludes(
			r.stderr,
			`gitleaks checksum mismatch for ${join(dir, "gitleaks")}`,
		);
		assertIncludes(
			r.stderr,
			`it is not the official ${version} release binary. (installed by this job's mise-action step). Fix: keep gitleaks' pin in .mise.toml and mise.lock in step with GATE_GITLEAKS_VERSION and its GATE_GITLEAKS_BIN_SHA256_* hashes in gate/gate-lib.sh; if they already agree, treat this binary as untrusted and find which earlier step replaced it\n`,
		);
		assert.equal(r.stderr.includes("install_args"), false, r.stderr);
		assert.equal(r.stderr.includes("setup-agent-environment"), false, r.stderr);
		assert.equal(existsSync(ran), false);
		assert.deepEqual(readdirSync(dirname(f.record)), []);
		assert.deepEqual(readdirSync(f.state), []);
	});
});

type Source = { where: string; text: string };

/** The one runtime file that runs the version manager. */
const SETUP = "scripts/setup-agent-environment.sh";

/** Tracked files the scan skips, each for a reason. An exclusion that no longer matches a tracked file fails the test. */
const EXCLUDED: { pattern: RegExp; label: string; reason: string }[] = [
	{
		pattern: /^tests\//u,
		label: "tests/**",
		reason:
			"repository test suites run only under npm test, which the gate starts, never as a gate step, hook, CI step or setup script",
	},
	{
		pattern: /\.test\.ts$/u,
		label: "**/*.test.ts",
		reason:
			"Vitest suites beside the code they test, which plant mise stubs on purpose",
	},
	{
		pattern: /^scripts\/test-repo-hooks\.py$/u,
		label: "scripts/test-repo-hooks.py",
		reason:
			"the repo-hooks and setup unittest suite, which plants mise stubs and shims paths on purpose",
	},
	{
		pattern: /^scripts\/test-osv-dispositions\.py$/u,
		label: "scripts/test-osv-dispositions.py",
		reason:
			"the OSV unittest suite, whose mise.lock hygiene check names the pin-maintenance commands in its failure message",
	},
	{
		pattern: /\.md$/u,
		label: "**/*.md",
		reason:
			"documentation, the CHANGELOG and READMEs: prose that names the version manager, never run",
	},
	{
		pattern: /^mise\.lock$/u,
		label: "mise.lock",
		reason: "the version manager's own lock file",
	},
	{
		pattern: /^\.mise\.toml$/u,
		label: ".mise.toml",
		reason: "the version manager's own pin file",
	},
	{
		pattern: /^scripts\/setup-agent-environment\.sh$/u,
		label: SETUP,
		reason: "repository setup, the one file that runs the version manager",
	},
];

/** Every tracked file (and every untracked one not ignored) that still exists. */
function trackedFiles(): string[] {
	const listed = spawnSync(
		"git",
		["ls-files", "--cached", "--others", "--exclude-standard"],
		{ cwd: REPO, encoding: "utf8", env: GIT_FREE_ENV },
	);
	if (listed.status !== 0) throw new Error(listed.stderr);
	return listed.stdout
		.split("\n")
		.filter((file) => file && existsSync(join(REPO, file)));
}

/** Each listed text file, whole, outside EXCLUDED. Binary files, which hold a NUL byte, are skipped. */
function runtimeSources(files: string[]): Source[] {
	return files
		.filter((file) => !EXCLUDED.some(({ pattern }) => pattern.test(file)))
		.map((file) => ({ file, bytes: readFileSync(join(REPO, file)) }))
		.filter(({ bytes }) => !bytes.includes(0))
		.map(({ file, bytes }) => ({ where: file, text: bytes.toString("utf8") }));
}

/** The word mise, case-sensitive. Fail-closed: however a call is spelled, it has to name mise. A hyphen
 * before it joins a longer name (check-mise-installs) only after a letter, digit, `_` or `.`; after
 * anything else (`${MISE_BIN:-mise}`) it is the word. */
const MISE_WORD = /(?<![A-Za-z0-9_.]|[A-Za-z0-9_.]-)mise(?![A-Za-z0-9_-])/u;
/** Forms that name mise without calling it, removed from a line before MISE_WORD applies. A shims path
 * is not one of them: a shim runs mise. */
const NON_CALL_FORMS = [
	/mise\.lock/gu,
	/\.mise\.toml/gu,
	/(?:jdx\/)?mise-action/gu,
	/\bMISE_\w*/gu,
];
/** Runtime lines that must name mise and do not call it, matched exactly (trimmed). Keep it short:
 * reword a message rather than list it. An entry that no longer matches a line fails the test. */
const ALLOWED: { file: string; line: string; reason: string }[] = [
	{
		file: "scripts/check-mise-installs.sh",
		// biome-ignore lint/suspicious/noTemplateCurlyInString: shell parameter expansion, not JS.
		line: 'installs="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/installs"',
		reason:
			"the version manager's default data directory, under which CI's check requires each installed tool: a path, not a call",
	},
	{
		file: "gate/gate-lib.sh",
		// biome-ignore lint/suspicious/noTemplateCurlyInString: shell parameter expansion, not JS.
		line: 'own="${MISE_DATA_DIR:-${XDG_DATA_HOME:-${HOME:-}/.local/share}/mise}/shims"',
		reason:
			"gate__is_shims_dir names the version manager's own shims directory so it can refuse it: a path, not a call",
	},
	{
		file: "gate/gate-lib.sh",
		line: '[[ "$dir" == */mise/shims || "$dir" == mise/shims || "$dir" == "$(gate__trimmed_path "$own")" ]] && return 0',
		reason:
			"gate__is_shims_dir matches a shims directory by name so it can refuse it: a pattern that stops a shim, not a call",
	},
	{
		file: "gate/gate-lib.sh",
		line: '[[ "$physical" == */mise/shims ]] && return 0',
		reason:
			"gate__is_shims_dir matches a link or ./.. path to a shims directory by its resolved name: a pattern, not a call",
	},
	{
		file: "gate/gate-lib.sh",
		line: `printf '✗ pinned tools: mise.lock must hold exactly one entry for %q (found: %q). %s\\n' "$2" "\${versions:-none}" "\${3:-Fix: edit the pin in .mise.toml, run 'mise lock', then rerun repository setup}" >&2`,
		reason:
			"the lock refusal names the exact pin-maintenance command a person runs to regenerate mise.lock: a message, not a call",
	},
	{
		file: ".github/workflows/ci.yml",
		line: "- name: Clear mise's GitHub token",
		reason:
			"the step name right after each mise-action step that clears the token it exports: a label, not a call",
	},
	{
		file: ".github/workflows/production-smoke.yml",
		line: "- name: Clear mise's GitHub token",
		reason:
			"the step name right after the mise-action step that clears the token it exports: a label, not a call",
	},
];

function namesMise(line: string): boolean {
	return MISE_WORD.test(
		NON_CALL_FORMS.reduce((rest, form) => rest.replace(form, ""), line),
	);
}

/** Each line, outside the allowlist, that names mise; and the allowlist entries no line matched. */
function offenders(sources: Source[]): { found: string[]; stale: string[] } {
	const used = new Set<(typeof ALLOWED)[number]>();
	const found: string[] = [];
	for (const { where, text } of sources) {
		for (const line of text.split("\n")) {
			if (!namesMise(line)) continue;
			const allowed = ALLOWED.find(
				(a) => a.file === where && a.line === line.trim(),
			);
			if (allowed === undefined) found.push(`${where}: ${line.trim()}`);
			else used.add(allowed);
		}
	}
	const stale = ALLOWED.filter((a) => !used.has(a)).map(
		(a) => `${a.file}: ${a.line}`,
	);
	return { found, stale };
}

describe("only repository setup names mise in tracked text", () => {
	it("fails on any line that names mise, however it would call it, and passes the non-call forms", () => {
		const planted: Source[] = [
			{ where: "scripts/security-scanners.sh", text: 'bash -c "mise ls"' },
			{
				where: "gate/gate-lib.sh",
				text: 'dir="$(cd / && mise where "uv@0.12.22")"',
			},
			{
				where: "scripts/build.ts",
				text: 'spawnSync("bash", ["-c", "mise ls"]);',
			},
			// biome-ignore lint/suspicious/noTemplateCurlyInString: shell parameter expansion, not JS.
			{ where: "scripts/lint-md.sh", text: '"${MISE_BIN:-mise}" ls' },
			{
				where: ".github/workflows/ci.yml",
				text: "        run: mise exec -- npm run gate",
			},
			{
				where: ".github/workflows/ci.yml",
				text: "        shell: mise x -- bash {0}",
			},
			{
				where: ".claude/settings.json",
				text: "bash scripts/x.sh; mise which node",
			},
			{ where: "gate/gate-lib.sh", text: "# then mise exec -- node" },
			{
				where: "scripts/lint-md.sh",
				text: 'export PATH="$HOME/.local/share/mise/shims:$PATH"',
			},
			{
				where: ".codex/environments/environment.toml",
				text: 'script = "mise install"',
			},
			{
				where: "package.json",
				text: '"check:yaml": "mise exec -- uvx yamllint@1.38.0"',
			},
		];
		for (const source of planted) {
			assert.deepEqual(
				offenders([source]).found,
				[`${source.where}: ${source.text.trim()}`],
				source.text,
			);
		}
		for (const text of [
			"cat mise.lock",
			"sed -n p .mise.toml",
			"- uses: jdx/mise-action@c2a87611a18de5b3828c5652fe268e992400cb5c # v4.3.0",
			'echo "$MISE_DATA_DIR"',
			"gate_refuse_mise_shims || exit 1",
			"run: bash scripts/check-mise-installs.sh uv",
			"promise",
		]) {
			assert.deepEqual(
				offenders([{ where: "scripts/lint-md.sh", text }]).found,
				[],
				text,
			);
		}
	});

	it("keeps mise out of every tracked text file outside the exclusions, and each exclusion still matches a file", () => {
		const files = trackedFiles();
		assert.deepEqual(
			EXCLUDED.filter(
				({ pattern }) => !files.some((file) => pattern.test(file)),
			).map((e) => e.label),
			[],
		);
		const scanned = runtimeSources(files);
		const where = scanned.map((s) => s.where);
		for (const entry of [
			".git-hooks/pre-commit",
			"gate/gate-lib.sh",
			"gate/run-pinned.sh",
			"gate/hooks/pre-commit",
			"scripts/check-mise-installs.sh",
			"scripts/cursor-gitleaks-gate.sh",
			"scripts/security-scanners.sh",
			"scripts/osv-dispositions.py",
			"scripts/repo-hooks.py",
			"scripts/repo-python.sh",
			"scripts/worktree-init.sh",
			"scripts/ci-verified-tree.sh",
			"package.json",
			".github/workflows/ci.yml",
			".github/workflows/production-smoke.yml",
			".codex/environments/environment.toml",
			".cursor/environment.json",
			".cursor/hooks.json",
			".cursor/install-cloud-skills.sh",
			".cursor/worktrees.json",
			".claude/settings.json",
		]) {
			assert.ok(where.includes(entry), entry);
		}
		assert.ok(!where.includes(SETUP));
		const { found, stale } = offenders(scanned);
		assert.deepEqual(found, []);
		assert.deepEqual(stale, []);
	});
});

const WORKFLOWS = join(REPO, ".github/workflows");
const workflowFiles = (): string[] =>
	readdirSync(WORKFLOWS)
		.filter((name) => /\.ya?ml$/u.test(name))
		.map((name) => join(".github/workflows", name));
const indentOf = (line = ""): number => line.length - line.trimStart().length;

/** The step starting at lines[start] (its `- ` line) with its body, and the index after it. */
function stepAt(
	lines: string[],
	start: number,
): { body: string[]; end: number } {
	const indent = indentOf(lines[start]);
	let end = start + 1;
	while (
		end < lines.length &&
		(lines[end]?.trim() === "" || indentOf(lines[end]) > indent)
	)
		end++;
	return { body: lines.slice(start, end), end };
}

/** The next step's lines after <from>, skipping comments at the step level. */
function nextStep(
	lines: string[],
	from: number,
): { body: string[]; end: number } {
	let i = from;
	while (i < lines.length && lines[i]?.trim().startsWith("#")) i++;
	return i < lines.length && lines[i]?.trim().startsWith("- ")
		? stepAt(lines, i)
		: { body: [], end: i };
}

/** A mise-action `uses:` key, whether it opens its step (`- uses:`) or follows another key. */
const MISE_ACTION_USES = /^\s*(?:-\s+)?uses:\s*jdx\/mise-action@/u;

/** The index of the `- ` line that opens the step holding lines[at]. */
function stepStart(lines: string[], at: number): number {
	let i = at;
	while (
		i > 0 &&
		!(
			lines[i]?.trim().startsWith("- ") &&
			(i === at || indentOf(lines[i]) < indentOf(lines[at]))
		)
	)
		i--;
	return i;
}

/** Every mise-action step must run uncached, then clear the token, then check the installs. */
function miseActionProblems(where: string, text: string): string[] {
	const lines = text.split("\n");
	const problems: string[] = [];
	lines.forEach((line, i) => {
		if (!MISE_ACTION_USES.test(line)) return;
		const at = `${where}:${i + 1}`;
		const step = stepAt(lines, stepStart(lines, i));
		const keys = step.body.map((l) => l.trim());
		if (!keys.includes("cache: false")) problems.push(`${at}: no cache: false`);
		if (!keys.includes("add_shims_to_path: false"))
			problems.push(`${at}: no add_shims_to_path: false`);
		// The clear and the check run exactly when mise-action does: a check without its install fails a
		// skipped job, and an install without its clear leaves the token for later steps.
		const condition = (stepKeys: string[]) =>
			stepKeys.find((k) => k.startsWith("if:")) ?? "";
		const clear = nextStep(lines, step.end);
		const clearKeys = clear.body.map((l) => l.trim());
		if (condition(clearKeys) !== condition(keys))
			problems.push(
				`${at}: the token clear does not carry the mise-action step's if:`,
			);
		if (
			clearKeys[0] !== "- name: Clear mise's GitHub token" ||
			!clearKeys.includes('run: echo "MISE_GITHUB_TOKEN=" >> "$GITHUB_ENV"')
		)
			problems.push(`${at}: the next step does not clear MISE_GITHUB_TOKEN`);
		const check = nextStep(lines, clear.end).body.map((l) => l.trim());
		if (
			check[0] !==
				"- name: Pinned tools resolve to their install directories" ||
			!check.some((l) =>
				l.startsWith("run: bash scripts/check-mise-installs.sh "),
			)
		)
			problems.push(
				`${at}: the token clear is not followed by check-mise-installs.sh`,
			);
		else if (condition(check) !== condition(keys))
			problems.push(
				`${at}: check-mise-installs.sh does not carry the mise-action step's if:`,
			);
	});
	return problems;
}

describe("CI workflows", () => {
	it("run every mise-action step uncached, then clear its token, then check the installs", () => {
		let steps = 0;
		for (const where of workflowFiles()) {
			const text = readFileSync(join(REPO, where), "utf8");
			steps += text.split("\n").filter((l) => MISE_ACTION_USES.test(l)).length;
			assert.deepEqual(miseActionProblems(where, text), [], where);
		}
		assert.ok(steps >= 2, `found ${steps} mise-action steps`);
		const planted = [
			"    steps:",
			"      - uses: jdx/mise-action@c2a87611a18de5b3828c5652fe268e992400cb5c # v4.3.0",
			"        with:",
			"          add_shims_to_path: false",
			"      - run: npm ci",
			"      - name: Install osv",
			"        uses: jdx/mise-action@c2a87611a18de5b3828c5652fe268e992400cb5c # v4.3.0",
			"        with:",
			"          add_shims_to_path: false",
			"      - run: osv-scanner --version",
			"",
		].join("\n");
		assert.deepEqual(miseActionProblems("planted.yml", planted), [
			"planted.yml:2: no cache: false",
			"planted.yml:2: the next step does not clear MISE_GITHUB_TOKEN",
			"planted.yml:2: the token clear is not followed by check-mise-installs.sh",
			"planted.yml:7: no cache: false",
			"planted.yml:7: the next step does not clear MISE_GITHUB_TOKEN",
			"planted.yml:7: the token clear is not followed by check-mise-installs.sh",
		]);
		const checked = (
			options: {
				shims?: string;
				install?: string;
				clear?: string;
				check?: string;
			} = {},
		) => {
			const { shims = "false", install = "" } = options;
			const { clear = install, check = install } = options;
			return miseActionProblems(
				"planted.yml",
				[
					"jobs:",
					"  build:",
					"    steps:",
					"      - name: Install tools",
					...(install ? [`        ${install}`] : []),
					"        uses: jdx/mise-action@c2a87611a18de5b3828c5652fe268e992400cb5c # v4.3.0",
					"        with:",
					"          cache: false",
					...(shims ? [`          add_shims_to_path: ${shims}`] : []),
					"          install_args: node uv",
					"      - name: Clear mise's GitHub token",
					...(clear ? [`        ${clear}`] : []),
					'        run: echo "MISE_GITHUB_TOKEN=" >> "$GITHUB_ENV"',
					"      - name: Pinned tools resolve to their install directories",
					...(check ? [`        ${check}`] : []),
					"        run: bash scripts/check-mise-installs.sh node uv",
					"      - run: npm ci",
					"",
				].join("\n"),
			);
		};
		const full = "if: steps.verified-tree.outputs.run_full != 'false'";
		const at = (line: number) => `planted.yml:${line}`;
		assert.deepEqual(checked(), []);
		assert.deepEqual(checked({ install: full }), []);
		assert.deepEqual(checked({ shims: "" }), [
			`${at(5)}: no add_shims_to_path: false`,
		]);
		assert.deepEqual(checked({ shims: "true" }), [
			`${at(5)}: no add_shims_to_path: false`,
		]);
		assert.deepEqual(checked({ install: full, check: "" }), [
			`${at(6)}: check-mise-installs.sh does not carry the mise-action step's if:`,
		]);
		assert.deepEqual(checked({ install: full, clear: "" }), [
			`${at(6)}: the token clear does not carry the mise-action step's if:`,
		]);
		assert.deepEqual(checked({ check: full }), [
			`${at(5)}: check-mise-installs.sh does not carry the mise-action step's if:`,
		]);
	});

	describe("the range secrets scan downloads the gitleaks release mise.lock pins", () => {
		const ci = readFileSync(join(WORKFLOWS, "ci.yml"), "utf8").split("\n");
		const at = ci.findIndex((l) => l.trim() === "- name: Secrets scan (range)");
		const step = stepAt(ci, at).body;
		const runAt = step.findIndex((l) => l.trim() === "run: |");
		const script = step
			.slice(runAt + 1)
			.map((l) => l.slice(indentOf(step[runAt]) + 2))
			.join("\n");
		// The lines that read the pins, up to the download; and through the install.
		const reader = script.slice(0, script.indexOf("tmp=$(mktemp -d)"));
		const installer = script.slice(
			0,
			script.indexOf('if [[ "$GITHUB_REF" != refs/heads/main ]]'),
		);
		const lockText = readFileSync(join(REPO, "mise.lock"), "utf8");
		const gateLib = readFileSync(join(REPO, "gate/gate-lib.sh"), "utf8");
		const section =
			lockText
				.split('[tools.gitleaks."platforms.linux-arm64"]\n')[1]
				?.split("\n\n")[0] ?? "";
		const url = section.match(/^url = "([^"]+)"$/mu)?.[1] ?? "";
		const version =
			lockText.match(/^\[\[tools\.gitleaks\]\]\nversion = "([^"]+)"$/mu)?.[1] ??
			"";
		const sum =
			section.match(/^checksum = "sha256:([0-9a-f]{64})"$/mu)?.[1] ?? "";
		const BINARY_SUM = /^GATE_GITLEAKS_BIN_SHA256_LINUX_ARM64=[0-9a-f]{64}$/mu;
		const workdir = (lock: string, lib: string) => {
			const dir = realpathSync(
				mkdtempSync(join(tmpdir(), "ci-gitleaks-lock-")),
			);
			scratch.push(dir);
			writeFileSync(join(dir, "mise.lock"), lock);
			mkdirSync(join(dir, "gate"));
			writeFileSync(join(dir, "gate/gate-lib.sh"), lib);
			return dir;
		};
		const read = (lock: string, lib = gateLib) =>
			spawnSync(
				BASH,
				[
					"-eo",
					"pipefail",
					"-c",
					`${reader}\nprintf '%s %s %s' "$url" "$checksum" "$binary"`,
				],
				{
					cwd: workdir(lock, lib),
					encoding: "utf8",
					env: { PATH: "/usr/bin:/bin", LANG: "C.UTF-8" },
				},
			);
		const refusal =
			"✗ mise.lock needs exactly one gitleaks entry and one linux-arm64 build of it, whose url is that version's official release archive and whose checksum is sha256";

		it("runs on the platform it reads, and hard-codes no release, url or checksum", () => {
			assert.ok(at > 0);
			const before = ci
				.slice(0, at)
				.filter((l) => l.trim().startsWith("runs-on:"));
			assert.equal(before.at(-1)?.trim(), "runs-on: ubuntu-24.04-arm");
			assert.ok(reader.includes(`'[tools.gitleaks."platforms.linux-arm64"]'`));
			assert.equal(
				/[0-9a-f]{64}|releases\/download\/v[0-9]/u.test(script),
				false,
				script,
			);
		});

		it("reads the same url and checksum as mise.lock's linux-arm64 gitleaks entry, and gate-lib's binary hash", () => {
			assert.ok(
				url.startsWith(
					"https://github.com/gitleaks/gitleaks/releases/download/",
				),
			);
			assert.ok(version && url.includes(`/v${version}/`), url);
			assert.ok(sum);
			const binary = gateLib.match(BINARY_SUM)?.[0].split("=")[1];
			assert.ok(binary);
			const r = read(lockText);
			assert.equal(r.status, 0, r.stderr);
			assert.equal(r.stdout, `${url} ${sum} ${binary}`);
		});

		it("fails loudly when the entry is missing, duplicated or lacks a checksum, or the tool has two versions", () => {
			const entry = '[tools.gitleaks."platforms.linux-arm64"]\n';
			for (const lock of [
				lockText.replace(entry, '[tools.gitleaks."platforms.linux-riscv"]\n'),
				lockText.replace(entry, `${entry}${section}\n\n${entry}`),
				lockText.replace(`${entry}${section.split("\n")[0]}\n`, entry),
				lockText.replace(
					"[[tools.gitleaks]]\n",
					'[[tools.gitleaks]]\nversion = "8"\n[[tools.gitleaks]]\n',
				),
			]) {
				assert.notEqual(lock, lockText);
				const r = read(lock);
				assert.equal(r.status, 1, r.stdout);
				assertIncludes(r.stderr, refusal);
			}
		});

		it("refuses a url other than the locked version's official release archive, compared literally", () => {
			for (const other of [
				// curl normalises the dot-segments, which then reach another repository's release.
				`https://github.com/gitleaks/gitleaks/releases/download/../../../../attacker/tools/releases/download/v${version}/gitleaks_${version}_linux_arm64.tar.gz`,
				url
					.replace(`/v${version}/`, "/v8.24.1/")
					.replace(`_${version}_`, "_8.24.1_"),
				url.replace(`/v${version}/`, "/v8.24.1/"),
				url.replace("linux_arm64", "linux_x64"),
				url.replace("gitleaks_", "gitleaks*"),
				`${url}?`,
				url.replace(
					"https://github.com/",
					"https://github.com.attacker.example/",
				),
			]) {
				assert.notEqual(other, url);
				const r = read(lockText.replace(`url = "${url}"`, `url = "${other}"`));
				assert.equal(r.status, 1, other);
				assertIncludes(r.stderr, refusal, other);
			}
		});

		it("refuses a locked version that is not plain x.y.z, even when the url follows it", () => {
			for (const bad of [
				// The literal compare alone would pass: the dot-segments are in both the version and the url,
				// and curl resolves them to another repository's release.
				"1/../../../../../../attacker/tools/releases/download/v1",
				// This one ends in a plain x.y.z, so only the regex's ^ anchor refuses it.
				`1/../../../../../../attacker/tools/releases/download/v${version}`,
				`${version}-rc1`,
				`${version}/x`,
			]) {
				const lock = lockText
					.replace(`version = "${version}"`, `version = "${bad}"`)
					.replace(`url = "${url}"`, `url = "${url.replaceAll(version, bad)}"`);
				assert.notEqual(lock, lockText);
				const r = read(lock);
				assert.equal(r.status, 1, bad);
				assertIncludes(r.stderr, refusal, bad);
			}
		});

		it("fails loudly when gate-lib has no single linux-arm64 binary hash", () => {
			const line = gateLib.match(BINARY_SUM)?.[0] ?? "";
			assert.ok(line);
			for (const lib of [
				gateLib.replace(line, ""),
				gateLib.replace(line, `${line}\n${line}`),
				gateLib.replace(line, line.slice(0, -1)),
			]) {
				assert.notEqual(lib, gateLib);
				const r = read(lockText, lib);
				assert.equal(r.status, 1, r.stdout);
				assertIncludes(
					r.stderr,
					"✗ gate/gate-lib.sh needs exactly one GATE_GITLEAKS_BIN_SHA256_LINUX_ARM64 sha256",
				);
			}
		});

		// The step checks with the runner's /usr/bin/sha256sum, which a macOS host does not have.
		it("installs the downloaded gitleaks only when its bytes match gate-lib's binary hash", {
			skip: !existsSync("/usr/bin/sha256sum"),
		}, () => {
			const src = realpathSync(
				mkdtempSync(join(tmpdir(), "ci-gitleaks-archive-")),
			);
			scratch.push(src);
			writeFileSync(
				join(src, "gitleaks"),
				"#!/bin/sh\necho fixture gitleaks\n",
				{ mode: 0o755 },
			);
			const archive = join(src, "gitleaks.tar.gz");
			const tar = spawnSync("tar", ["-czf", archive, "-C", src, "gitleaks"], {
				encoding: "utf8",
			});
			assert.equal(tar.status, 0, tar.stderr);
			const sha = (file: string) =>
				createHash("sha256").update(readFileSync(file)).digest("hex");
			const line = gateLib.match(BINARY_SUM)?.[0] ?? "";
			const stubs = join(src, "stubs");
			mkdirSync(stubs);
			const installed = join(src, "installed.log");
			// curl hands back the fixture archive; sudo only logs what it would install.
			writeFileSync(
				join(stubs, "curl"),
				`#!${BASH}\nwhile (($#)); do [[ "$1" == --output ]] && cp "${archive}" "$2"; shift; done\n`,
				{ mode: 0o755 },
			);
			writeFileSync(
				join(stubs, "sudo"),
				`#!${BASH}\necho "$*" >> "${installed}"\n`,
				{ mode: 0o755 },
			);
			// A planted hasher first on PATH approves everything: both checks must use /usr/bin/sha256sum.
			writeFileSync(
				join(stubs, "sha256sum"),
				`#!${BASH}\necho "planted: OK"\n`,
				{
					mode: 0o755,
				},
			);
			const install = (binary: string, archiveSum = sha(archive)) => {
				const dir = workdir(
					lockText.replace(`sha256:${sum}`, `sha256:${archiveSum}`),
					gateLib.replace(
						line,
						`GATE_GITLEAKS_BIN_SHA256_LINUX_ARM64=${binary}`,
					),
				);
				return spawnSync(BASH, ["-eo", "pipefail", "-c", installer], {
					cwd: dir,
					encoding: "utf8",
					env: {
						PATH: `${stubs}:/usr/bin:/bin`,
						LANG: "C.UTF-8",
						TMPDIR: dir,
					},
				});
			};
			for (const { label, binary, archiveSum } of [
				{
					label: "wrong binary hash",
					binary: "0".repeat(64),
					archiveSum: sha(archive),
				},
				{
					label: "wrong archive checksum",
					binary: sha(join(src, "gitleaks")),
					archiveSum: "0".repeat(64),
				},
			]) {
				const mismatch = install(binary, archiveSum);
				assert.notEqual(mismatch.status, 0, label);
				assertIncludes(mismatch.stdout + mismatch.stderr, "FAILED", label);
				assert.equal(existsSync(installed), false, label);
			}
			const match = install(sha(join(src, "gitleaks")));
			assert.equal(match.status, 0, match.stderr);
			assert.match(
				readFileSync(installed, "utf8"),
				/^install -m 755 \S+\/gitleaks \/usr\/local\/bin\/gitleaks\n$/u,
			);
		});
	});
});
