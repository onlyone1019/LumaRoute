"""Validate en / zh-Hans / zh-Hant Localizable.strings and .stringsdict parity and format specifiers."""
from pathlib import Path
import plistlib
import re
import sys

RESOURCES_REL = Path('Sources/LumaRouteCore/Resources')
LOCALES = ('en', 'zh-Hans', 'zh-Hant')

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

    if 'en' in parsed:
        en_keys = set(parsed['en'])
        for locale in LOCALES:
            if locale == 'en' or locale not in parsed:
                continue
            loc_keys = set(parsed[locale])
            for missing in sorted(en_keys - loc_keys):
                errors.append(f'{locale}.lproj/Localizable.strings: missing key {missing!r}')
            for missing in sorted(loc_keys - en_keys):
                errors.append(f'en.lproj/Localizable.strings: missing key {missing!r} (present in {locale})')
            for key in sorted(en_keys & loc_keys):
                en_specs = extract_format_specifiers(parsed['en'][key])
                loc_specs = extract_format_specifiers(parsed[locale][key])
                if en_specs != loc_specs:
                    errors.append(
                        f'Localizable.strings key {key!r}: format specifier mismatch '
                        f'(en={en_specs}, {locale}={loc_specs})'
                    )

    dicts = {}
    for locale in LOCALES:
        path = base_dir / f'{locale}.lproj' / 'Localizable.stringsdict'
        if not path.is_file():
            errors.append(f'missing stringsdict file: {path.relative_to(root)}')
            continue
        try:
            loaded = plistlib.loads(path.read_bytes())
        except Exception as exc:
            errors.append(f'{path.relative_to(root)}: invalid plist ({exc})')
            continue
        if not isinstance(loaded, dict):
            errors.append(f'{path.relative_to(root)}: root object must be a dict')
            continue
        dicts[locale] = loaded

    if 'en' in dicts:
        en_keys = set(dicts['en'])
        plural_forms = ('zero', 'one', 'two', 'few', 'many', 'other')
        for locale in LOCALES:
            if locale == 'en' or locale not in dicts:
                continue
            loc_keys = set(dicts[locale])
            for missing in sorted(en_keys - loc_keys):
                errors.append(f'{locale}.lproj/Localizable.stringsdict: missing key {missing!r}')
            for missing in sorted(loc_keys - en_keys):
                errors.append(f'en.lproj/Localizable.stringsdict: missing key {missing!r} (present in {locale})')
            for key in sorted(en_keys & loc_keys):
                en_entry = dicts['en'][key]
                loc_entry = dicts[locale][key]
                if not isinstance(en_entry, dict) or not isinstance(loc_entry, dict):
                    errors.append(f'Localizable.stringsdict key {key!r}: entry must be a dict ({locale})')
                    continue
                en_fmt = en_entry.get('NSStringLocalizedFormatKey')
                loc_fmt = loc_entry.get('NSStringLocalizedFormatKey')
                if not isinstance(en_fmt, str) or not en_fmt.strip() or en_fmt != loc_fmt:
                    errors.append(
                        f'Localizable.stringsdict key {key!r}: invalid or mismatched NSStringLocalizedFormatKey ({locale})'
                    )
                for var_name, en_var in en_entry.items():
                    if var_name == 'NSStringLocalizedFormatKey' or not isinstance(en_var, dict):
                        continue
                    loc_var = loc_entry.get(var_name)
                    if not isinstance(loc_var, dict):
                        errors.append(f'Localizable.stringsdict key {key!r}: missing variable {var_name!r} ({locale})')
                        continue
                    for meta_key in ('NSStringFormatSpecTypeKey', 'NSStringFormatValueTypeKey'):
                        en_meta = en_var.get(meta_key)
                        loc_meta = loc_var.get(meta_key)
                        if not isinstance(en_meta, str) or not en_meta.strip() or en_meta != loc_meta:
                            errors.append(
                                f'Localizable.stringsdict key {key!r}: invalid or mismatched {meta_key} ({locale})'
                            )
                    en_other = en_var.get('other')
                    if not isinstance(en_other, str) or not en_other.strip():
                        errors.append(f'Localizable.stringsdict key {key!r}: missing or empty "other" form (en)')
                        continue
                    en_specs = extract_format_specifiers(en_other)
                    other_val = loc_var.get('other')
                    if not isinstance(other_val, str) or not other_val.strip():
                        errors.append(f'Localizable.stringsdict key {key!r}: missing or empty "other" form ({locale})')
                        continue
                    for form in plural_forms:
                        if form not in loc_var:
                            continue
                        val = loc_var[form]
                        if not isinstance(val, str) or not val.strip():
                            errors.append(f'Localizable.stringsdict key {key!r}: empty "{form}" form ({locale})')
                            continue
                        if extract_format_specifiers(val) != en_specs:
                            errors.append(
                                f'Localizable.stringsdict key {key!r}: format specifier mismatch in "{form}" ({locale})'
                            )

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
