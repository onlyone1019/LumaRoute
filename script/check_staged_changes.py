"""Fast pre-commit gate for staged files: hygiene, secret checks, and syntax validation."""
from pathlib import Path
import importlib.util
import json
import os
import py_compile
import re
import shutil
import subprocess
import sys
import tempfile

DEFAULT_MAX_STAGED_BYTES = 5 * 1024 * 1024

FORBIDDEN_DIR_PREFIXES = (
    'work/',
    'dist/',
    '.build/',
)

FORBIDDEN_EXACT_NAMES = {
    '.DS_Store',
    'lumaroute.sqlite',
}

FORBIDDEN_EXTENSIONS = {
    '.sqlite',
    '.sqlite3',
    '.sqlite-wal',
    '.sqlite-shm',
    '.db',
    '.pem',
    '.p12',
    '.pfx',
    '.key',
    '.p8',
    '.mobileprovision',
    '.keystore',
}

ALLOWED_ENV_NAMES = {
    '.env.example',
    '.env.sample',
    '.env.template',
}

ALLOWED_USER_PLACEHOLDERS = {
    'you',
    'yourname',
    'user',
    'username',
    'example',
    'runner',
    'ci',
    'developer',
    'alice',
    'bob',
}

SECRET_PATTERNS = (
    (
        'private key block',
        re.compile(r'-----BEGIN ' + r'(?:RSA |EC |DSA |OPENSSH |PGP |ENCRYPTED )?PRIVATE KEY-----'),
    ),
    (
        'GitHub access token',
        re.compile(r'\b(?:gh' + r'[pousr]_[A-Za-z0-9]{36,}|github_' + r'pat_[A-Za-z0-9_]{40,})\b'),
    ),
    (
        'AWS access key ID',
        re.compile(r'(?<![A-Z0-9])(?:AK' + r'IA|AS' + r'IA)[0-9A-Z]{16}(?![A-Z0-9])'),
    ),
)

PERSONAL_MAC_PATH = re.compile(r'/Users/([A-Za-z0-9._-]+)/')

TEXT_SCAN_SKIP_EXTENSIONS = {
    '.png', '.jpg', '.jpeg', '.gif', '.webp', '.icns', '.ico', '.pdf',
    '.zip', '.dmg', '.gz', '.tar', '.xz', '.dat', '.metadb', '.woff', '.woff2',
}


def run_git(repo_root, args, text=True):
    return subprocess.run(
        ['git', *args],
        cwd=str(repo_root),
        capture_output=True,
        text=text,
        check=True,
    )


def list_staged_files(repo_root):
    result = run_git(repo_root, ['diff', '--cached', '--name-only', '--diff-filter=ACMR', '-z'], text=False)
    raw = result.stdout
    if not raw:
        return []
    return [entry.decode('utf-8', errors='surrogateescape') for entry in raw.split(b'\x00') if entry]


def read_staged_bytes(repo_root, rel_path):
    result = run_git(repo_root, ['show', f':{rel_path}'], text=False)
    return result.stdout


def check_path_hygiene(rel_path):
    errors = []
    normalized = rel_path.replace('\\', '/')
    path = Path(normalized)
    name = path.name

    if name in FORBIDDEN_EXACT_NAMES:
        errors.append(f'{rel_path}: forbidden file name ({name})')

    for prefix in FORBIDDEN_DIR_PREFIXES:
        if normalized.startswith(prefix):
            errors.append(f'{rel_path}: generated or temporary directory ({prefix}) must not be committed')

    if name == '.env' or (name.startswith('.env.') and name not in ALLOWED_ENV_NAMES):
        errors.append(f'{rel_path}: local environment file must not be committed')

    suffix = path.suffix.lower()
    if suffix in FORBIDDEN_EXTENSIONS:
        errors.append(f'{rel_path}: sensitive or local database file ({suffix}) must not be committed')

    return errors


def check_content_secrets(rel_path, content_bytes):
    if Path(rel_path).suffix.lower() in TEXT_SCAN_SKIP_EXTENSIONS:
        return []
    if b'\x00' in content_bytes[:8192]:
        return []
    text = content_bytes.decode('utf-8', errors='replace')
    errors = []
    for label, pattern in SECRET_PATTERNS:
        if pattern.search(text):
            errors.append(f'{rel_path}: potential {label} detected')
    for match in PERSONAL_MAC_PATH.finditer(text):
        user_segment = match.group(1).lower()
        if user_segment not in ALLOWED_USER_PLACEHOLDERS:
            errors.append(f'{rel_path}: personal macOS path detected (/Users/{match.group(1)}/...)')
            break
    return errors


def check_syntax(rel_path, content_bytes, tmp_dir):
    errors = []
    normalized = rel_path.replace('\\', '/')
    path = Path(normalized)
    suffix = path.suffix.lower()

    is_shell = suffix in ('.sh', '.command') or normalized.startswith('.githooks/')
    if is_shell:
        temp_file = Path(tmp_dir) / ('shell_' + path.name)
        temp_file.write_bytes(content_bytes)
        bash_result = subprocess.run(['/bin/bash', '-n', str(temp_file)], capture_output=True, text=True)
        if bash_result.returncode != 0:
            detail = (bash_result.stderr or bash_result.stdout).strip().replace(str(temp_file), rel_path)
            errors.append(f'{rel_path}: bash syntax error:\n{detail}')
        elif os.environ.get('LUMAROUTE_SKIP_SHELLCHECK') != '1':
            shellcheck = shutil.which('shellcheck')
            if shellcheck:
                sc_result = subprocess.run(
                    [shellcheck, '-S', 'warning', str(temp_file)],
                    capture_output=True,
                    text=True,
                )
                if sc_result.returncode != 0:
                    detail = (sc_result.stdout or sc_result.stderr).strip().replace(str(temp_file), rel_path)
                    errors.append(f'{rel_path}: shellcheck warnings:\n{detail}')

    if suffix == '.py':
        temp_py = Path(tmp_dir) / ('py_' + path.name)
        temp_pyc = Path(tmp_dir) / ('py_' + path.name + 'c')
        temp_py.write_bytes(content_bytes)
        try:
            py_compile.compile(str(temp_py), cfile=str(temp_pyc), dfile=rel_path, doraise=True)
        except py_compile.PyCompileError as exc:
            errors.append(f'{rel_path}: Python syntax error: {exc.msg}')

    if suffix == '.json':
        try:
            json.loads(content_bytes.decode('utf-8'))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            errors.append(f'{rel_path}: invalid JSON: {exc}')

    return errors


def run_gitleaks(repo_root):
    gitleaks = shutil.which('gitleaks')
    if not gitleaks:
        if os.environ.get('LUMAROUTE_REQUIRE_GITLEAKS') == '1':
            return ['gitleaks is required (LUMAROUTE_REQUIRE_GITLEAKS=1) but not installed']
        print('INFO: gitleaks not installed locally; built-in staged secret scan ran (install via `brew install gitleaks` for full local scanning).')
        return []
    result = subprocess.run(
        [gitleaks, 'protect', '--staged', '--redact', '--no-banner', '--no-color'],
        cwd=str(repo_root),
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        detail = (result.stdout + '\n' + result.stderr).strip()
        return [f'gitleaks staged scan failed:\n{detail}']
    return []


def run_go_vet(repo_root, staged_files):
    if not any(path.startswith('tools/node-source/') and path.endswith(('.go', 'go.mod', 'go.sum')) for path in staged_files):
        return []
    go_bin = shutil.which('go')
    if not go_bin:
        print('INFO: go not found in PATH; skipping local `go vet` for tools/node-source.')
        return []
    result = subprocess.run(
        [go_bin, 'vet', '-mod=readonly', './...'],
        cwd=str(Path(repo_root) / 'tools/node-source'),
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        detail = (result.stdout + '\n' + result.stderr).strip()
        return [f'tools/node-source: go vet failed:\n{detail}']
    return []


def load_line_limit_module():
    module_path = Path(__file__).resolve().with_name('check_file_line_limits.py')
    spec = importlib.util.spec_from_file_location('check_file_line_limits', module_path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def load_ui_hig_module():
    module_path = Path(__file__).resolve().with_name('check_ui_hig.py')
    spec = importlib.util.spec_from_file_location('check_ui_hig', module_path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def load_localizations_module():
    module_path = Path(__file__).resolve().with_name('check_localizations.py')
    spec = importlib.util.spec_from_file_location('check_localizations', module_path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def load_line_limit_config(repo_root, staged_files, line_module):
    config_rel = line_module.DEFAULT_CONFIG_REL
    if config_rel in staged_files:
        try:
            return line_module.load_config(raw_bytes=read_staged_bytes(repo_root, config_rel))
        except (UnicodeDecodeError, json.JSONDecodeError, ValueError):
            return None
    config_file = Path(repo_root) / config_rel
    if config_file.is_file():
        return line_module.load_config(config_path=config_file)
    return {'source_limit': 500, 'test_limit': 800, 'baseline': {}}


def check_repository(repo_root, max_bytes=None):
    root = Path(repo_root)
    if max_bytes is None:
        max_bytes = int(os.environ.get('LUMAROUTE_MAX_STAGED_BYTES', DEFAULT_MAX_STAGED_BYTES))

    staged_files = list_staged_files(root)
    if not staged_files:
        return []

    line_module = load_line_limit_module()
    line_config = load_line_limit_config(root, staged_files, line_module)
    ui_hig_module = load_ui_hig_module()

    errors = []
    with tempfile.TemporaryDirectory(prefix='lumaroute-precommit-') as tmp_dir:
        for rel_path in staged_files:
            errors.extend(check_path_hygiene(rel_path))
            content = read_staged_bytes(root, rel_path)
            if len(content) > max_bytes:
                errors.append(
                    f'{rel_path}: staged file size ({len(content)} bytes) exceeds limit ({max_bytes} bytes)'
                )
                continue
            errors.extend(check_content_secrets(rel_path, content))
            errors.extend(check_syntax(rel_path, content, tmp_dir))
            if line_config is not None:
                line_error, line_note = line_module.check_file_bytes(rel_path, content, line_config)
                if line_error:
                    errors.append(line_error)
                if line_note:
                    print(f'NOTE: {line_note}')
            errors.extend(ui_hig_module.check_file_bytes(rel_path, content))

    errors.extend(run_go_vet(root, staged_files))
    if any(p.endswith(('.strings', '.stringsdict')) or p == 'Sources/LumaRouteCore/Localization.swift' for p in staged_files):
        errors.extend(load_localizations_module().check_strings_parity(root))
    if os.environ.get('LUMAROUTE_SKIP_GITLEAKS') != '1':
        errors.extend(run_gitleaks(root))
    return errors


def main(argv=None):
    args = sys.argv[1:] if argv is None else list(argv)
    repo_root = Path(args[0]) if args else Path.cwd()
    errors = check_repository(repo_root)
    if errors:
        print('LumaRoute pre-commit gate failed:', file=sys.stderr)
        for item in errors:
            print(f'  - {item}', file=sys.stderr)
        print('Fix the issues above, or bypass only in emergencies with `git commit --no-verify`.', file=sys.stderr)
        return 1
    print('PASS LumaRoute pre-commit gate')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
