"""Enforce per-file line count limits with a ratchet baseline for legacy files."""
from pathlib import Path
import json
import sys

CODE_EXTENSIONS = {
    '.swift',
    '.py',
    '.sh',
    '.go',
    '.command',
    '.c',
    '.h',
}

SCAN_DIRS = (
    'Sources',
    'Tests',
    'script',
    'tools',
    '.githooks',
)

SKIP_DIR_NAMES = {
    '.git',
    '.build',
    '__pycache__',
    'node_modules',
}

DEFAULT_CONFIG_REL = 'script/file_line_limits.json'


def load_config(config_path=None, raw_bytes=None):
    if raw_bytes is not None:
        data = json.loads(raw_bytes.decode('utf-8'))
    else:
        path = Path(config_path) if config_path is not None else Path(__file__).resolve().with_name('file_line_limits.json')
        data = json.loads(path.read_text(encoding='utf-8'))
    defaults = data.get('default_limits') or {}
    source_limit = int(defaults.get('source', 500))
    test_limit = int(defaults.get('test', 800))
    baseline = {
        key.replace('\\', '/'): int(value)
        for key, value in (data.get('baseline') or {}).items()
    }
    return {
        'source_limit': source_limit,
        'test_limit': test_limit,
        'baseline': baseline,
    }


def is_checked_code_file(rel_path):
    normalized = rel_path.replace('\\', '/')
    path = Path(normalized)
    if any(part in SKIP_DIR_NAMES for part in path.parts):
        return False
    if normalized.startswith('.githooks/'):
        return True
    if not any(normalized.startswith(prefix + '/') for prefix in SCAN_DIRS):
        return False
    return path.suffix.lower() in CODE_EXTENSIONS


def default_limit_for(rel_path, config):
    normalized = rel_path.replace('\\', '/')
    if normalized.startswith('Tests/'):
        return config['test_limit']
    return config['source_limit']


def count_lines(content_bytes):
    if not content_bytes:
        return 0
    return len(content_bytes.splitlines())


def check_file_bytes(rel_path, content_bytes, config):
    """Return (error_message_or_None, note_message_or_None) for one file."""
    normalized = rel_path.replace('\\', '/')
    if not is_checked_code_file(normalized):
        return None, None
    lines = count_lines(content_bytes)
    default_limit = default_limit_for(normalized, config)
    baseline = config['baseline']
    if normalized in baseline:
        limit = baseline[normalized]
        if lines > limit:
            return (
                f'{normalized}: {lines} lines exceeds legacy baseline limit of {limit} '
                f'(default {default_limit}; legacy files may only shrink)',
                None,
            )
        if lines <= default_limit:
            return (
                None,
                f'{normalized}: shrunk to {lines} lines (<= {default_limit}); can be removed from {DEFAULT_CONFIG_REL}',
            )
        return None, None
    if lines > default_limit:
        return (
            f'{normalized}: {lines} lines exceeds limit of {default_limit}',
            None,
        )
    return None, None


def iter_repository_files(repo_root):
    root = Path(repo_root)
    files = []
    for rel_dir in SCAN_DIRS:
        base = root / rel_dir
        if not base.exists():
            continue
        for candidate in base.rglob('*'):
            if not candidate.is_file():
                continue
            rel = candidate.relative_to(root).as_posix()
            if is_checked_code_file(rel):
                files.append((rel, candidate))
    files.sort(key=lambda item: item[0])
    return files


def check_repository(repo_root, config=None):
    root = Path(repo_root)
    if config is None:
        config = load_config(root / DEFAULT_CONFIG_REL)
    errors = []
    notes = []
    seen = set()
    for rel, full_path in iter_repository_files(root):
        seen.add(rel)
        error, note = check_file_bytes(rel, full_path.read_bytes(), config)
        if error:
            errors.append(error)
        if note:
            notes.append(note)
    for baseline_path in sorted(config['baseline']):
        if baseline_path not in seen:
            errors.append(
                f'{DEFAULT_CONFIG_REL}: stale baseline entry for missing or non-code file: {baseline_path}'
            )
    return errors, notes, len(seen)


def main(argv=None):
    args = sys.argv[1:] if argv is None else list(argv)
    repo_root = Path(args[0]) if args else Path(__file__).resolve().parents[1]
    errors, notes, count = check_repository(repo_root)
    for note in notes:
        print(f'NOTE: {note}')
    if errors:
        print('File line limit check failed:', file=sys.stderr)
        for item in errors:
            print(f'  - {item}', file=sys.stderr)
        return 1
    print(f'PASS file line limits ({count} files checked)')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
