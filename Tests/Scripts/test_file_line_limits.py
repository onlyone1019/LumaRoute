"""Verify per-file line count limits and legacy baseline ratchet checks."""
from pathlib import Path
import importlib.util
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('check_file_line_limits', ROOT / 'script/check_file_line_limits.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


def make_lines(count):
    return ('// line\n' * count).encode('utf-8')


class FileLineLimitsTests(unittest.TestCase):
    CONFIG = {
        'source_limit': 500,
        'test_limit': 800,
        'baseline': {
            'Sources/LumaRoute/Stores/AppStore.swift': 1649,
        },
    }

    def test_enforces_source_and_test_default_limits(self):
        self.assertEqual(checker.check_file_bytes('Sources/Foo.swift', make_lines(500), self.CONFIG), (None, None))
        error, _ = checker.check_file_bytes('Sources/Foo.swift', make_lines(501), self.CONFIG)
        self.assertIn('501 lines exceeds limit of 500', error)

        self.assertEqual(checker.check_file_bytes('script/tool.py', make_lines(500), self.CONFIG), (None, None))
        error, _ = checker.check_file_bytes('script/tool.py', make_lines(501), self.CONFIG)
        self.assertIn('501 lines exceeds limit of 500', error)

        self.assertEqual(checker.check_file_bytes('Tests/FooTests.swift', make_lines(800), self.CONFIG), (None, None))
        error, _ = checker.check_file_bytes('Tests/FooTests.swift', make_lines(801), self.CONFIG)
        self.assertIn('801 lines exceeds limit of 800', error)

    def test_legacy_baseline_allows_shrink_and_rejects_growth(self):
        target = 'Sources/LumaRoute/Stores/AppStore.swift'
        self.assertEqual(checker.check_file_bytes(target, make_lines(1649), self.CONFIG), (None, None))
        self.assertEqual(checker.check_file_bytes(target, make_lines(1200), self.CONFIG), (None, None))

        error, _ = checker.check_file_bytes(target, make_lines(1650), self.CONFIG)
        self.assertIn('exceeds legacy baseline limit of 1649', error)

        error, note = checker.check_file_bytes(target, make_lines(480), self.CONFIG)
        self.assertIsNone(error)
        self.assertIn('can be removed', note)

    def test_ignores_non_code_files(self):
        self.assertEqual(checker.check_file_bytes('docs/guide.md', make_lines(2000), self.CONFIG), (None, None))
        self.assertEqual(checker.check_file_bytes('Tests/Fixtures/data.json', make_lines(2000), self.CONFIG), (None, None))

    def test_stale_baseline_entry_is_reported_in_repo_scan(self):
        with tempfile.TemporaryDirectory(prefix='lumaroute-lines-') as directory:
            root = Path(directory)
            (root / 'Sources').mkdir()
            (root / 'Sources/Ok.swift').write_bytes(make_lines(10))
            config = {
                'source_limit': 500,
                'test_limit': 800,
                'baseline': {'Sources/Removed.swift': 600},
            }
            errors, _, count = checker.check_repository(root, config=config)
            self.assertEqual(count, 1)
            self.assertEqual(len(errors), 1)
            self.assertIn('stale baseline entry', errors[0])

    def test_current_repository_passes_line_limit_gate(self):
        errors, _, count = checker.check_repository(ROOT)
        self.assertGreater(count, 200)
        self.assertEqual(errors, [])


if __name__ == '__main__':
    unittest.main()
