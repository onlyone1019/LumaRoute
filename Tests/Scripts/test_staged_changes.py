"""Verify pre-commit staged-change gate against temporary Git repositories."""
from pathlib import Path
import importlib.util
import os
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('check_staged_changes', ROOT / 'script/check_staged_changes.py')
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


class StagedChangesGateTests(unittest.TestCase):
    def init_repo(self, directory):
        repo = Path(directory)
        subprocess.run(['git', 'init', '-q'], cwd=str(repo), check=True)
        subprocess.run(['git', 'config', 'user.email', 'ci@example.org'], cwd=str(repo), check=True)
        subprocess.run(['git', 'config', 'user.name', 'CI'], cwd=str(repo), check=True)
        return repo

    def stage_file(self, repo, rel_path, content):
        target = repo / rel_path
        target.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            target.write_bytes(content)
        else:
            target.write_text(content, encoding='utf-8')
        subprocess.run(['git', 'add', '-f', rel_path], cwd=str(repo), check=True)

    def run_gate(self, repo, max_bytes=None):
        previous = os.environ.get('LUMAROUTE_SKIP_GITLEAKS')
        os.environ['LUMAROUTE_SKIP_GITLEAKS'] = '1'
        try:
            return gate.check_repository(repo, max_bytes=max_bytes)
        finally:
            if previous is None:
                os.environ.pop('LUMAROUTE_SKIP_GITLEAKS', None)
            else:
                os.environ['LUMAROUTE_SKIP_GITLEAKS'] = previous

    def test_clean_shell_python_and_json_pass(self):
        with tempfile.TemporaryDirectory(prefix='lumaroute-gate-ok-') as directory:
            repo = self.init_repo(directory)
            self.stage_file(repo, 'script/demo.sh', '#!/usr/bin/env bash\necho ok\n')
            self.stage_file(repo, 'script/demo.py', 'print("ok")\n')
            self.stage_file(repo, 'docs/demo.json', '{"ok": true}\n')
            self.stage_file(repo, 'docs/note.md', 'Example path: /Users/you/project\n')
            self.assertEqual(self.run_gate(repo), [])

    def test_rejects_forbidden_files_and_dirs(self):
        with tempfile.TemporaryDirectory(prefix='lumaroute-gate-files-') as directory:
            repo = self.init_repo(directory)
            self.stage_file(repo, 'work/tmp.txt', 'temp\n')
            self.stage_file(repo, 'dist/LumaRoute.dmg', 'binary\n')
            self.stage_file(repo, 'data/local.sqlite', 'db\n')
            self.stage_file(repo, '.env.local', 'FOO=bar\n')
            self.stage_file(repo, 'nested/.DS_Store', b'\x00\x00\x00\x01Bud1')
            errors = self.run_gate(repo)
            joined = '\n'.join(errors)
            self.assertIn('work/tmp.txt', joined)
            self.assertIn('dist/LumaRoute.dmg', joined)
            self.assertIn('data/local.sqlite', joined)
            self.assertIn('.env.local', joined)
            self.assertIn('nested/.DS_Store', joined)

    def test_rejects_secrets_and_personal_paths(self):
        with tempfile.TemporaryDirectory(prefix='lumaroute-gate-secrets-') as directory:
            repo = self.init_repo(directory)
            self.stage_file(repo, 'docs/a.txt', '-----BEGIN ' + 'RSA PRIVATE KEY-----\nbody\n')
            self.stage_file(repo, 'docs/b.txt', 'token=' + 'ghp_' + 'a' * 36 + '\n')
            self.stage_file(repo, 'docs/c.txt', 'home=/Users/' + 'john_doe/workspace\n')
            errors = self.run_gate(repo)
            joined = '\n'.join(errors)
            self.assertIn('private key block', joined)
            self.assertIn('GitHub access token', joined)
            self.assertIn('personal macOS path', joined)

    def test_rejects_syntax_errors_in_staged_scripts_and_json(self):
        with tempfile.TemporaryDirectory(prefix='lumaroute-gate-syntax-') as directory:
            repo = self.init_repo(directory)
            self.stage_file(repo, 'script/broken.sh', '#!/usr/bin/env bash\nif true; then\n')
            self.stage_file(repo, 'script/broken.py', 'def broken(:\n    pass\n')
            self.stage_file(repo, 'docs/broken.json', '{"missing_end": 1\n')
            errors = self.run_gate(repo)
            joined = '\n'.join(errors)
            self.assertIn('bash syntax error', joined)
            self.assertIn('Python syntax error', joined)
            self.assertIn('invalid JSON', joined)

    def test_rejects_oversized_staged_file(self):
        with tempfile.TemporaryDirectory(prefix='lumaroute-gate-size-') as directory:
            repo = self.init_repo(directory)
            self.stage_file(repo, 'docs/big.bin', b'x' * 2048)
            errors = self.run_gate(repo, max_bytes=1024)
            self.assertEqual(len(errors), 1)
            self.assertIn('exceeds limit', errors[0])

    def test_rejects_staged_code_file_exceeding_line_limits_and_baseline(self):
        with tempfile.TemporaryDirectory(prefix='lumaroute-gate-lines-') as directory:
            repo = self.init_repo(directory)
            self.stage_file(
                repo,
                'script/file_line_limits.json',
                '{"default_limits":{"source":500,"test":800},"baseline":{"Sources/Legacy.swift":600}}\n',
            )
            self.stage_file(repo, 'Sources/NewFile.swift', '// line\n' * 501)
            self.stage_file(repo, 'Sources/Legacy.swift', '// line\n' * 601)
            self.stage_file(repo, 'Tests/NewTests.swift', '// line\n' * 800)
            errors = self.run_gate(repo)
            joined = '\n'.join(errors)
            self.assertIn('Sources/NewFile.swift: 501 lines exceeds limit of 500', joined)
            self.assertIn('Sources/Legacy.swift: 601 lines exceeds legacy baseline limit of 600', joined)
            self.assertNotIn('Tests/NewTests.swift', joined)


if __name__ == '__main__':
    unittest.main()
