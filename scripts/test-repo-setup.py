#!/usr/bin/env python3
"""Exercise this repository's setup and committing-tree hooks with real Git and an isolated home."""
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parent.parent


def tool_chain(name):
    """Every executable `name` on PATH, in PATH order, one per distinct file.

    A wrapper first on PATH, such as a hosted session's rm guard, runs the next
    match, so a fixture PATH keeps the whole chain to stay runnable."""
    chain, seen = [], set()
    for entry in os.environ.get('PATH', '').split(os.pathsep):
        candidate = Path(entry) / name
        if entry and candidate.is_file() and os.access(candidate, os.X_OK) and candidate.resolve() not in seen:
            seen.add(candidate.resolve())
            chain.append(candidate)
    if not chain:
        raise AssertionError(f'{name} is not on PATH')
    return chain


class CommittingTree(unittest.TestCase):
    """Git runs .git-hooks from the working tree; each checkout's hooks gate that checkout."""

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.scratch = Path(scratch.name).resolve()
        self.root = self.scratch / 'repo'
        self.root.mkdir()
        config = self.scratch / 'fixture.gitconfig'
        config.write_text('[maintenance]\n    auto = false\n')
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(('GIT_', 'PYTHON'))}
        self.env.update(HOME=str(self.scratch), GIT_CONFIG_GLOBAL=str(config), GIT_CONFIG_NOSYSTEM='1',
                        GIT_AUTHOR_NAME='fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                        GIT_COMMITTER_NAME='fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')
        self.git('init', '-q', '-b', 'main')
        (self.root / 'gate').mkdir()
        shutil.copy2(SOURCE / 'gate/gate-lib.sh', self.root / 'gate/gate-lib.sh')
        floor = (SOURCE / '.git-hooks/pre-commit').read_text().splitlines()[1]
        (self.root / '.git-hooks').mkdir()
        # Each hook reports the tree it gates, its arguments and the refs Git gave it on stdin.
        for hook in ('pre-commit', 'pre-push'):
            path = self.root / '.git-hooks' / hook
            path.write_text('#!/usr/bin/env bash\n' + floor + '''
set -euo pipefail
here="${BASH_SOURCE[0]}"
source "${here%/*}/../gate/gate-lib.sh"
gate_enter_committing_tree "${BASH_SOURCE[0]}" "$@"
printf 'root=%s\\n' "$ROOT"
printf 'args=%s\\n' "$*"
if [[ "${BASH_SOURCE[0]##*/}" == pre-push ]]; then while read -r line; do printf 'ref=%s\\n' "$line"; done; fi
''')
            path.chmod(0o755)
        (self.root / 'content.txt').write_text('baseline\n')
        self.git('add', '-A')
        self.git('-c', 'core.hooksPath=/dev/null', 'commit', '-qm', 'fixture baseline')
        self.git('config', '--local', 'core.hooksPath', '.git-hooks')

    def git(self, *args, root=None, check=True):
        return subprocess.run(['git', '-C', str(root or self.root), *args], env=self.env,
                              text=True, capture_output=True, check=check)

    def commit(self, root):
        (root / 'content.txt').write_text(f'changed in {root.name}\n')
        return self.git('commit', '-qam', 'change', root=root)

    def test_each_checkout_commits_through_its_own_hook(self):
        result = self.commit(self.root)
        self.assertIn(f'root={self.root}', result.stdout + result.stderr)
        linked = self.scratch / 'linked'
        self.git('worktree', 'add', '-qb', 'linked', str(linked))
        result = self.commit(linked)
        self.assertIn(f'root={linked}', result.stdout + result.stderr)

    def test_the_primary_absolute_hooks_path_hands_over_to_the_linked_worktree_hook(self):
        # Claude desktop writes the primary's hooksPath, made absolute, into each linked worktree.
        linked = self.scratch / 'linked-absolute'
        self.git('worktree', 'add', '-qb', 'linked-absolute', str(linked))
        (linked / '.git-hooks/pre-push').write_text((linked / '.git-hooks/pre-push').read_text() + 'echo linked-own-hook\n')
        refs = 'refs/heads/x ' + 'a' * 40 + ' refs/heads/x ' + '0' * 40 + '\n'
        result = subprocess.run([str(self.root / '.git-hooks/pre-push'), 'origin', 'url'], cwd=linked, env=self.env,
                                text=True, capture_output=True, input=refs)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, f'root={linked}\nargs=origin url\nref={refs.strip()}\nlinked-own-hook\n')

    def test_a_tree_without_the_hook_fails_loudly(self):
        other = self.scratch / 'other'
        other.mkdir()
        self.git('init', '-q', root=other)
        result = subprocess.run([str(self.root / '.git-hooks/pre-commit')], cwd=other, env=self.env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr, f'✗ {other} has no executable .git-hooks/pre-commit to gate its own tree\n')

    def test_the_tracked_pre_push_hands_its_arguments_to_the_committing_tree(self):
        text = (SOURCE / '.git-hooks/pre-push').read_text()
        self.assertIn('gate_enter_committing_tree "${BASH_SOURCE[0]}" "$@"', text)
        self.assertIn('--log-opts="--root --text --diff-merges=remerge --no-color --no-textconv ${range}"', text)


class PublicMiseBootstrap(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name).resolve()
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        (self.root / 'scripts').mkdir()
        shutil.copy2(SOURCE / 'scripts/repo-python.sh', self.root / 'scripts/repo-python.sh')
        self.path = [self.bin]
        for name in ('bash', 'chmod', 'cp', 'dirname', 'install', 'mktemp', 'rm'):
            for depth, target in enumerate(tool_chain(name)):
                if depth == len(self.path):
                    self.path.append(self.root / f'bin-next-{depth}')
                    self.path[depth].mkdir()
                (self.path[depth] / name).symlink_to(target)
        (self.bin / 'python3').symlink_to(sys.executable)
        self.executions = self.root / 'executed'
        self.downloads = self.root / 'downloads'
        self.payload = self.root / 'downloaded-payload'
        self.payload.write_text('#!/usr/bin/env bash\nprintf "verified-run\\n" >> "$BOOTSTRAP_EXECUTIONS"\nprintf "mise fixture\\n"\n')
        self.script(self.bin / 'uname', '#!/usr/bin/env bash\nif [[ "$1" == -s ]]; then echo "${FIXTURE_SYSTEM:-Linux}"; else echo "${FIXTURE_ARCH:-x86_64}"; fi\n')
        self.script(self.bin / 'curl', '''#!/usr/bin/env bash
printf '%s\\n' "$*" >> "$BOOTSTRAP_DOWNLOADS"
[[ "${FIXTURE_DOWNLOAD_FAIL:-0}" == 0 ]] || exit "$FIXTURE_DOWNLOAD_FAIL"
while [[ "$1" != -o ]]; do shift; done
cp "$BOOTSTRAP_PAYLOAD" "$2"
''')
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(('GIT_', 'PYTHON'))}
        self.env.update(HOME=str(self.root), PATH=os.pathsep.join(map(str, self.path)),
                        BOOTSTRAP_EXECUTIONS=str(self.executions), BOOTSTRAP_DOWNLOADS=str(self.downloads),
                        BOOTSTRAP_PAYLOAD=str(self.payload))

    @staticmethod
    def script(path, text):
        path.write_text(text)
        path.chmod(0o755)

    def provision(self, *, checksum=None, extra=None):
        import hashlib
        text = (SOURCE / 'scripts/setup-agent-environment.sh').read_text()
        start = text.index('install_public_mise() (')
        body = text[start:text.index('\n)\n', start) + 3]
        self.assertEqual(body.count("destination='/usr/local/bin/mise'"), 1)
        body = body.replace("destination='/usr/local/bin/mise'", "destination='" + str(self.bin / 'mise') + "'")
        digest = checksum or hashlib.sha256(self.payload.read_bytes()).hexdigest()
        for pinned in ('e79ae57945034903aee8aa2ea66b4c7ca9cd4f4edd5a8a78a589cbae6d0f428a',
                       'f344c6961190ed2f68e595ed7cb4f03c36c17812bd608886bec799a3082180ff'):
            self.assertEqual(body.count(pinned), 1)
            body = body.replace(pinned, digest)
        command = 'set -euo pipefail\nroot="$1"\n' + body + '\ninstall_public_mise\n'
        return subprocess.run([str(self.bin / 'bash'), '-c', command, 'fixture', str(self.root)],
                              cwd=self.root, env={**self.env, **(extra or {})},
                              text=True, capture_output=True)

    def test_verified_download_installs_once_without_global_config(self):
        result = self.provision()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.bin / 'mise').read_bytes(), self.payload.read_bytes())
        self.assertEqual(stat.S_IMODE((self.bin / 'mise').stat().st_mode), 0o755)
        self.assertTrue(self.executions.exists())
        result = self.provision()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.downloads.read_text().splitlines()), 1)
        self.assertFalse((self.root / '.config/mise/config.toml').exists())

    def test_bad_checksum_never_executes_or_installs_download(self):
        result = self.provision(checksum='0' * 64)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('checksum', result.stderr)
        self.assertFalse(self.executions.exists())
        self.assertFalse((self.bin / 'mise').exists())

    def test_failed_download_does_not_install(self):
        result = self.provision(extra={'FIXTURE_DOWNLOAD_FAIL': '1'})
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.executions.exists())
        self.assertFalse((self.bin / 'mise').exists())

    def test_download_timeout_is_bounded_and_never_installs(self):
        result = self.provision(extra={'FIXTURE_DOWNLOAD_FAIL': '28'})
        self.assertEqual(result.returncode, 28, result.stderr)
        args = self.downloads.read_text().split()
        for flag in ('--connect-timeout', '--max-time', '--retry-max-time'):
            self.assertIn(flag, args)
            self.assertGreater(float(args[args.index(flag) + 1]), 0)
        self.assertFalse(self.executions.exists())
        self.assertFalse((self.bin / 'mise').exists())

    def test_unrunnable_verified_binary_is_not_installed(self):
        self.payload.write_text('#!/usr/bin/env bash\nexit 19\n')
        result = self.provision()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.bin / 'mise').exists())

    def test_arm64_uses_its_pinned_release_asset(self):
        result = self.provision(extra={'FIXTURE_ARCH': 'aarch64'})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('mise-v2026.9.12-linux-arm64', self.downloads.read_text())

    def test_unsupported_host_refuses_without_downloading(self):
        result = self.provision(extra={'FIXTURE_SYSTEM': 'Darwin'})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Install mise', result.stderr)
        self.assertFalse(self.downloads.exists())
        self.assertFalse((self.bin / 'mise').exists())

    def test_existing_nonexecutable_destination_is_preserved(self):
        destination = self.bin / 'mise'
        destination.write_text('existing useful content\n')
        destination.chmod(0o600)
        result = self.provision()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(destination.read_text(), 'existing useful content\n')
        self.assertFalse(self.downloads.exists())



class PlaywrightBrowserSkip(unittest.TestCase):
    """Setup skips the Chromium download exactly where Playwright reads its own opt-out as set."""

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name).resolve()
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        (self.bin / 'bash').symlink_to(shutil.which('bash'))
        self.calls = self.root / 'playwright-calls'
        playwright = self.root / 'node_modules/.bin/playwright'
        playwright.parent.mkdir(parents=True)
        playwright.write_text('#!/usr/bin/env bash\nprintf "%s\\n" "$*" >> "$PLAYWRIGHT_CALLS"\n')
        playwright.chmod(0o755)
        text = (SOURCE / 'scripts/setup-agent-environment.sh').read_text()
        start = text.index('skip_browser=')
        self.block = text[start:text.index('\nfi\n', start) + 4]
        self.assertIn('playwright install chromium', self.block)

    def run_block(self, value=None):
        env = {'PATH': str(self.bin), 'HOME': str(self.root), 'PLAYWRIGHT_CALLS': str(self.calls)}
        if value is not None:
            env['PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD'] = value
        result = subprocess.run([str(self.bin / 'bash'), '-c', 'set -euo pipefail\n' + self.block],
                                cwd=self.root, env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls.read_text().splitlines() if self.calls.exists() else []
        self.calls.unlink(missing_ok=True)
        return calls, result.stderr

    def test_unset_or_off_values_install_chromium(self):
        for value in (None, '', '0', 'false'):
            with self.subTest(value=value):
                calls, stderr = self.run_block(value)
                self.assertEqual(calls, ['install chromium'])
                self.assertEqual(stderr, '')

    def test_set_values_skip_chromium_and_warn(self):
        for value in ('1', 'true', 'FALSE'):
            with self.subTest(value=value):
                calls, stderr = self.run_block(value)
                self.assertEqual(calls, [])
                self.assertIn(f'PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD={value}: Chromium not installed', stderr)


BROWSER_SCRIPTS = ('smoke:scenario-contract', 'test:browser', )


class GateBrowserSkip(unittest.TestCase):
    """The full gate skips browser steps only for Playwright's opt-out outside CI."""

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name).resolve()
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        (self.bin / 'bash').symlink_to(shutil.which('bash'))
        text = (SOURCE / 'gate/run.sh').read_text()
        start = text.index('gate_browser=1')
        self.block = text[start:text.index('\n}\n', start) + 3]
        self.assertIn('chromium.launch()', self.block)

    def run_gate(self, launches, opt_out=None, ci=None):
        node = self.bin / 'node'
        node.write_text('#!/usr/bin/env bash\n' + ('exit 0\n' if launches else
                        'echo "browserType.launch: Executable does not exist" >&2\nexit 1\n'))
        node.chmod(0o755)
        env = {'PATH': str(self.bin), 'HOME': str(self.root)}
        if opt_out is not None:
            env['PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD'] = opt_out
        if ci is not None:
            env['CI'] = ci
        script = ('set -euo pipefail\nrun_step() { echo "ran: $1"; }\n' + self.block
                  + 'browser_step "smoke" true\nrun_step "tests" true\n')
        return subprocess.run([str(self.bin / 'bash'), '-c', script], cwd=self.root, env=env,
                              text=True, capture_output=True)

    def test_launchable_browser_runs_steps(self):
        for opt_out, ci in ((None, None), ('1', None), ('1', 'true')):
            with self.subTest(opt_out=opt_out, ci=ci):
                result = self.run_gate(True, opt_out, ci)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, 'ran: smoke\nran: tests\n')
                self.assertEqual(result.stderr, '')

    def test_opt_out_outside_ci_skips_browser_steps_with_warning(self):
        for value in ('1', 'true', 'FALSE'):
            with self.subTest(value=value):
                result = self.run_gate(False, value)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, 'ran: tests\n')
                self.assertIn(f'PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD={value} and Chromium cannot launch', result.stderr)
                self.assertIn('skipped: smoke', result.stderr)

    def test_missing_browser_fails_in_ci_or_without_opt_out(self):
        for opt_out, ci in (('1', 'true'), (None, None), ('', None), ('0', None), ('false', None)):
            with self.subTest(opt_out=opt_out, ci=ci):
                result = self.run_gate(False, opt_out, ci)
                self.assertEqual(result.returncode, 1)
                self.assertEqual(result.stdout, '')
                self.assertIn('Chromium cannot launch: browserType.launch: Executable does not exist\n',
                              result.stderr)

    def test_real_probe_prints_the_error_message_not_a_node_frame(self):
        # The node binary itself, not a mise shim (which needs the repository's .mise.toml to resolve).
        node = subprocess.run(['node', '-p', 'process.execPath'], cwd=SOURCE, text=True, capture_output=True,
                              check=True).stdout.strip()
        (self.bin / 'node').symlink_to(node)
        # The real node writes its temporary files in this test's own directory, never the shared /tmp.
        tmp = self.root / 'tmp'
        tmp.mkdir()
        env = {'PATH': str(self.bin), 'HOME': str(self.root), 'CI': 'true', 'TMPDIR': str(tmp)}
        probe = subprocess.run([str(self.bin / 'node'), '-p', 'require("node:os").tmpdir()'],
                               cwd=self.root, env=env, text=True, capture_output=True)
        self.assertEqual(probe.returncode, 0, probe.stderr)
        self.assertEqual(probe.stdout.strip(), str(tmp))
        script = 'set -euo pipefail\nrun_step() { echo "ran: $1"; }\n' + self.block
        result = subprocess.run([str(self.bin / 'bash'), '-c', script], cwd=self.root, env=env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 1)
        line = next(l for l in result.stderr.splitlines() if 'Chromium cannot launch:' in l)
        self.assertIn("'playwright'", line)
        self.assertNotIn('node:internal', result.stderr)

    def test_gate_wires_browser_steps_and_warns_after_skips(self):
        text = (SOURCE / 'gate/run.sh').read_text()
        for script in BROWSER_SCRIPTS:
            lines = [l for l in text.splitlines() if f'npm run {script}' in l]
            self.assertEqual(len(lines), 1, script)
            self.assertTrue(lines[0].lstrip().startswith('browser_step '), lines[0])
        self.assertIn('((gate_browser)) || echo', text[text.index('browser_step() {'):])


def _bash() -> str:
    """A Bash >= 5 by absolute path, never chosen by the PATH under test."""
    found = subprocess.run(['bash', '-c', '(( BASH_VERSINFO[0] >= 5 )) && printf "%s" "$BASH"'],
                           text=True, capture_output=True)
    if found.returncode != 0 or not os.path.isabs(found.stdout):
        raise AssertionError('Bash >= 5 is required')
    return found.stdout


class Setup(unittest.TestCase):
    """Setup installs the locked tools with mise, prints mise's shims PATH line and points Git at the tracked hooks."""

    def fixture(self):
        """A checkout whose mise answers only setup's calls and logs each one."""
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        tmp = Path(scratch.name).resolve()
        root = tmp / 'repo'
        (root / 'scripts').mkdir(parents=True)
        shutil.copy2(SOURCE / 'scripts/setup-agent-environment.sh', root / 'scripts/setup-agent-environment.sh')
        (root / '.mise.toml').write_text('[tools]\nuv = "0.12.22"\n')
        shims = tmp / 'mise data' / 'shims'
        shims.mkdir(parents=True)
        tools = tmp / 'bin'
        tools.mkdir()
        (tools / 'mise').write_text('#!' + sys.executable + '\n' +
                                    'import json,os,sys\n'
                                    'args=sys.argv[1:]\n'
                                    'with open(os.environ["FIXTURE_MISE_LOG"],"a") as log: log.write(json.dumps(args)+"\\n")\n'
                                    'if args[:1] not in (["trust"],["install"],["reshim"],["--version"]): sys.exit(99)\n')
        (tools / 'mise').chmod(0o755)
        env = {k: v for k, v in os.environ.items()
               if not k.startswith(('GIT_', 'MISE_', 'PLAYWRIGHT_', 'PYTHON', 'XDG_'))}
        env_file = tmp / 'session-env.sh'
        env.update(HOME=str(tmp), PATH=str(tools) + os.pathsep + '/usr/bin:/bin', GIT_CONFIG_GLOBAL='/dev/null',
                   GIT_CONFIG_NOSYSTEM='1', CLAUDE_ENV_FILE=str(env_file),
                   MISE_DATA_DIR=str(shims.parent), FIXTURE_MISE_LOG=str(tmp / 'mise.jsonl'))
        subprocess.run(['git', 'init', '-q', str(root)], env=env, check=True)
        return dict(tmp=tmp, root=root, env=env, env_file=env_file, shims=shims, mise_log=tmp / 'mise.jsonl',
                    command=[_bash(), str(root / 'scripts' / 'setup-agent-environment.sh')])

    def test_setup_installs_with_mise_and_prints_one_shims_line(self):
        f = self.fixture()
        line = f'export PATH="{f["shims"]}:$PATH"'
        for _ in range(2):
            result = subprocess.run(f['command'], env=f['env'], text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.splitlines()[-1], line)
        # One line however often setup runs.
        self.assertEqual(f['env_file'].read_text(), line + '\n')
        calls = [json.loads(entry) for entry in f['mise_log'].read_text().splitlines()]
        self.assertEqual([call for call in calls if call != ['--version']],
                         [['trust', str(f['root'] / '.mise.toml')], ['install', '--locked'],
                          ['reshim']] * 2)
        # Git runs the tracked hooks straight from the working tree.
        hooks_path = subprocess.run(['git', '-C', str(f['root']), 'config', '--local', '--get', 'core.hooksPath'],
                                    env=f['env'], text=True, capture_output=True, check=True)
        self.assertEqual(hooks_path.stdout, '.git-hooks\n')

    def test_setup_points_every_worktree_at_the_tracked_hooks(self):
        f = self.fixture()
        root, env = f['root'], f['env']

        def git(*args, cwd=root):
            return subprocess.run(['git', '-C', str(cwd), '-c', 'user.name=fixture', '-c', 'user.email=fixture@example.invalid',
                                   *args], env=env, text=True, capture_output=True, check=True).stdout

        git('commit', '-q', '--allow-empty', '-m', 'fixture baseline')
        linked = f['tmp'] / 'linked'
        git('worktree', 'add', '-qb', 'linked', str(linked))
        # Claude desktop writes the primary's hooksPath, made absolute, into each linked worktree.
        git('config', 'extensions.worktreeConfig', 'true')
        git('config', '--worktree', 'core.hooksPath', str(root / '.git-hooks'), cwd=linked)
        result = subprocess.run(f['command'], env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(git('config', '--local', '--get', 'core.hooksPath'), '.git-hooks\n')
        self.assertEqual(git('config', '--show-scope', '--get', 'core.hooksPath', cwd=linked), 'worktree\t.git-hooks\n')

    def test_an_install_that_changes_hooks_path_fails_loudly(self):
        f = self.fixture()
        (f['root'] / 'package-lock.json').write_text('{}\n')
        npm = Path(f['env']['PATH'].split(os.pathsep)[0]) / 'npm'
        npm.write_text(f'#!{_bash()}\ngit config --local core.hooksPath hooks-from-a-lifecycle-script\n')
        npm.chmod(0o755)
        result = subprocess.run(f['command'], env=f['env'], text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('✗ core.hooksPath is hooks-from-a-lifecycle-script after the installs, not .git-hooks: '
                      'a lifecycle script changed it.', result.stderr)


if __name__ == '__main__':
    unittest.main()
