"""Validate en / zh-Hans Localizable.strings and .stringsdict parity and format specifiers."""
from pathlib import Path
import plistlib
import re
import sys

RESOURCES_REL = Path('Sources/LumaRouteCore/Resources')
LOCALES = ('en', 'zh-Hans')

ENTRY_RE = re.compile(
    r'"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;',
    re.DOTALL,
)
COMMENT_BLOCK_RE = re.compile(r'/\*.*?\*/', re.DOTALL)
COMMENT_LINE_RE = re.compile(r'//[^\n]*')
FORMAT_SPEC_RE = re.compile(
    r'%(?:(\d+)\$)?(?:[#0\- +]*)?(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|h|ll|l|q|L|z|t|j)?([@dDuUxXoOfeEgGcCsSp%])'
)


def strip_comments(text):
    out = []
    i = 0
    n = len(text)
    in_string = False
    while i < n:
        ch = text[i]
        if in_string:
            out.append(ch)
            if ch == '\\' and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if ch == '"':
                in_string = False
            i += 1
        else:
            if ch == '"':
                in_string = True
                out.append(ch)
                i += 1
            elif ch == '/' and i + 1 < n and text[i + 1] == '*':
                end = text.find('*/', i + 2)
                if end == -1:
                    break
                i = end + 2
            elif ch == '/' and i + 1 < n and text[i + 1] == '/':
                end = text.find('\n', i + 2)
                if end == -1:
                    break
                out.append('\n')
                i = end + 1
            else:
                out.append(ch)
                i += 1
    return ''.join(out)


def parse_strings_file(path):
    raw = path.read_text(encoding='utf-8')
    cleaned = strip_comments(raw)
    entries = {}
    errors = []
    pos = 0
    for match in ENTRY_RE.finditer(cleaned):
        gap = cleaned[pos:match.start()].strip()
        if gap:
            errors.append(f'{path}: unexpected syntax near {gap[:40]!r}')
        key, value = match.group(1), match.group(2)
        if key in entries:
            errors.append(f'{path}: duplicate key {key!r}')
        if not value.strip():
            errors.append(f'{path}: empty value for key {key!r}')
        entries[key] = value
        pos = match.end()
    tail = cleaned[pos:].strip()
    if tail:
        errors.append(f'{path}: unexpected trailing syntax near {tail[:40]!r}')
    return entries, errors


def extract_format_specifiers(value):
    specs = []
    for match in FORMAT_SPEC_RE.finditer(value):
        conv = match.group(2)
        if conv == '%':
            continue
        pos = match.group(1)
        specs.append((int(pos) if pos else None, conv))
    positional = [s for s in specs if s[0] is not None]
    if positional:
        return sorted(positional)
    return specs


def check_strings_parity(repo_root):
    root = Path(repo_root)
    base_dir = root / RESOURCES_REL
    errors = []
    parsed = {}
    for locale in LOCALES:
        path = base_dir / f'{locale}.lproj' / 'Localizable.strings'
        if not path.is_file():
            errors.append(f'missing localization file: {path.relative_to(root)}')
            continue
        entries, file_errors = parse_strings_file(path)
        errors.extend(file_errors)
        parsed[locale] = entries

    if len(parsed) == len(LOCALES):
        en_keys = set(parsed['en'])
        zh_keys = set(parsed['zh-Hans'])
        for missing in sorted(en_keys - zh_keys):
            errors.append(f'zh-Hans.lproj/Localizable.strings: missing key {missing!r}')
        for missing in sorted(zh_keys - en_keys):
            errors.append(f'en.lproj/Localizable.strings: missing key {missing!r}')
        for key in sorted(en_keys & zh_keys):
            en_specs = extract_format_specifiers(parsed['en'][key])
            zh_specs = extract_format_specifiers(parsed['zh-Hans'][key])
            if en_specs != zh_specs:
                errors.append(
                    f'Localizable.strings key {key!r}: format specifier mismatch '
                    f'(en={en_specs}, zh-Hans={zh_specs})'
                )

    dicts = {}
    for locale in LOCALES:
        path = base_dir / f'{locale}.lproj' / 'Localizable.stringsdict'
        if not path.is_file():
            errors.append(f'missing stringsdict file: {path.relative_to(root)}')
            continue
        try:
            dicts[locale] = plistlib.loads(path.read_bytes())
        except Exception as exc:
            errors.append(f'{path.relative_to(root)}: invalid plist ({exc})')

    if len(dicts) == len(LOCALES):
        en_keys = set(dicts['en'])
        zh_keys = set(dicts['zh-Hans'])
        for missing in sorted(en_keys - zh_keys):
            errors.append(f'zh-Hans.lproj/Localizable.stringsdict: missing key {missing!r}')
        for missing in sorted(zh_keys - en_keys):
            errors.append(f'en.lproj/Localizable.stringsdict: missing key {missing!r}')

    return errors


def main(argv=None):
    args = sys.argv[1:] if argv is None else list(argv)
    repo_root = Path(args[0]) if args else Path.cwd()
    errors = check_strings_parity(repo_root)
    if errors:
        print('Localization check failed:', file=sys.stderr)
        for item in errors:
            print(f'  - {item}', file=sys.stderr)
        return 1
    print('PASS localization check')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
