"""Static macOS HIG and UI consistency gate for Sources/LumaRoute/Views."""
from pathlib import Path
import re
import sys

VIEWS_PREFIX = 'Sources/LumaRoute/Views/'
CONTROLS_REL = 'Sources/LumaRoute/Views/Controls.swift'
SHELL_REL = 'Sources/LumaRoute/Views/Shell.swift'

DIRECT_LUMA_MENU_RE = re.compile(r'\bLumaMenu\s*\(')
SHADOW_RE = re.compile(r'\.shadow\s*\(')
NATIVE_FORM_RE = re.compile(r'\bForm\s*\{')
PLAIN_DELETE_BUTTON_RE = re.compile(r'\bButton\s*\(\s*(?:"(?:删除|Delete)"|L10n\.t\(\s*"action\.delete"\s*\))\s*\)')
SEMIBOLD_TITLE2_RE = re.compile(r'\.font\(\s*\.title2\.weight\(\s*\.semibold\s*\)\s*\)')
SHEET_STRUCT_RE = re.compile(r'\bstruct\s+[A-Za-z0-9_]*Sheet\b[^{]*\{')
SETTINGS_GROUP_RE = re.compile(r'\bSettingsGroup\b(?:\([^)]*\))?\s*\{')
LUMA_PICKER_RE = re.compile(r'\bLumaPicker\s*\(')
FRAME_WIDTH_RE = re.compile(r'\.frame\(\s*width\s*:\s*(\d+(?:\.\d+)?)\s*\)')
SHEET_PADDING_26_RE = re.compile(r'\.padding\(\s*26\s*\)')
PROMINENT_BUTTON_RE = re.compile(r'\.buttonStyle\(\s*\.borderedProminent\s*\)')
DEFAULT_ACTION_RE = re.compile(r'\.keyboardShortcut\(\s*\.defaultAction\s*\)')
LOCALIZED_PORT_TEXT_RE = re.compile(
    r'\bText\(\s*"[^"\n]*\\\([^)\n]*(?:port|Port)[^)\n]*\)'
)


def is_checked_view_file(rel_path):
    normalized = rel_path.replace('\\', '/')
    return normalized.startswith(VIEWS_PREFIX) and normalized.endswith('.swift')


def _strip_comments_preserve_lines(text):
    """Strip Swift // and /* */ comments while preserving line count and string contents."""
    out = []
    i = 0
    n = len(text)
    # Stack entries: ('str', is_multiline) or ('interp', paren_depth)
    stack = []
    block_depth = 0
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ''
        if block_depth > 0:
            if ch == '/' and nxt == '*':
                block_depth += 1
                out.append('  ')
                i += 2
            elif ch == '*' and nxt == '/':
                block_depth -= 1
                out.append('  ')
                i += 2
            else:
                out.append('\n' if ch == '\n' else ' ')
                i += 1
            continue
        if stack and stack[-1][0] == 'str':
            is_multiline = stack[-1][1]
            if is_multiline and text[i:i + 3] == '"""':
                out.append('"""')
                stack.pop()
                i += 3
                continue
            if ch == '\\' and nxt == '(':
                out.append('\\(')
                stack.append(['interp', 1])
                i += 2
                continue
            out.append(ch)
            if ch == '\\' and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if not is_multiline and ch == '"':
                stack.pop()
            i += 1
            continue
        if text[i:i + 3] == '"""':
            stack.append(('str', True))
            out.append('"""')
            i += 3
        elif ch == '"':
            stack.append(('str', False))
            out.append(ch)
            i += 1
        elif ch == '/' and nxt == '/':
            while i < n and text[i] != '\n':
                out.append(' ')
                i += 1
        elif ch == '/' and nxt == '*':
            block_depth = 1
            out.append('  ')
            i += 2
        else:
            if stack and stack[-1][0] == 'interp':
                if ch == '(':
                    stack[-1][1] += 1
                elif ch == ')':
                    stack[-1][1] -= 1
                    if stack[-1][1] == 0:
                        stack.pop()
            out.append(ch)
            i += 1
    return ''.join(out)


def _line_number(text, index):
    return text.count('\n', 0, index) + 1


def _extract_brace_block(text, open_brace_index):
    """Return (start, end) indices of balanced { ... } block, or None."""
    depth = 0
    in_string = False
    i = open_brace_index
    n = len(text)
    while i < n:
        ch = text[i]
        if in_string:
            if ch == '\\' and i + 1 < n:
                i += 2
                continue
            if ch == '"':
                in_string = False
            i += 1
            continue
        if ch == '"':
            in_string = True
        elif ch == '{':
            depth += 1
        elif ch == '}':
            depth -= 1
            if depth == 0:
                return open_brace_index, i + 1
        i += 1
    return None


def _find_luma_picker_widths(block_text, block_start, full_text):
    """Find (line_number, width_str) for LumaPicker(...){...}.frame(width: N) in block."""
    results = []
    for match in LUMA_PICKER_RE.finditer(block_text):
        pos = match.end() - 1
        paren_depth = 0
        in_string = False
        n = len(block_text)
        while pos < n:
            ch = block_text[pos]
            if in_string:
                if ch == '\\' and pos + 1 < n:
                    pos += 2
                    continue
                if ch == '"':
                    in_string = False
                pos += 1
                continue
            if ch == '"':
                in_string = True
            elif ch == '(':
                paren_depth += 1
            elif ch == ')':
                paren_depth -= 1
                if paren_depth == 0:
                    pos += 1
                    break
            pos += 1
        while pos < n and block_text[pos].isspace():
            pos += 1
        if pos < n and block_text[pos] == '{':
            brace_span = _extract_brace_block(block_text, pos)
            if brace_span is None:
                continue
            pos = brace_span[1]
        tail = block_text[pos:pos + 160]
        # Stop scanning modifiers if we hit a closing brace or a new statement line.
        stop = tail.find('}')
        if stop != -1:
            tail = tail[:stop]
        width_match = FRAME_WIDTH_RE.search(tail)
        line = _line_number(full_text, block_start + match.start())
        results.append((line, width_match.group(1) if width_match else 'auto'))
    return results


def check_file_bytes(rel_path, content_bytes):
    """Return a list of macOS HIG rule violation messages for one Swift view file."""
    normalized = rel_path.replace('\\', '/')
    if not is_checked_view_file(normalized):
        return []
    text = content_bytes.decode('utf-8', errors='replace')
    cleaned = _strip_comments_preserve_lines(text)
    errors = []

    if normalized != CONTROLS_REL:
        for match in DIRECT_LUMA_MENU_RE.finditer(cleaned):
            line = _line_number(cleaned, match.start())
            errors.append(
                f'{normalized}:{line}: do not call LumaMenu directly outside Controls.swift; '
                'use LumaPicker (pop-up value selector) or LumaActionMenu (pull-down action menu)'
            )

    if normalized != SHELL_REL:
        for match in SHADOW_RE.finditer(cleaned):
            line = _line_number(cleaned, match.start())
            errors.append(
                f'{normalized}:{line}: avoid .shadow(...) on in-page views; '
                'use flat tonal surfaces (LumaPalette.card/tile) and reserve shadows for floating overlays in Shell.swift'
            )

    for match in NATIVE_FORM_RE.finditer(cleaned):
        line = _line_number(cleaned, match.start())
        errors.append(
            f'{normalized}:{line}: avoid native SwiftUI Form {{ ... }}; '
            'use SettingsGroup + NativeRow + RowDivider() for consistent macOS card layout'
        )

    for match in PLAIN_DELETE_BUTTON_RE.finditer(cleaned):
        line = _line_number(cleaned, match.start())
        errors.append(
            f'{normalized}:{line}: plain Button("删除") must specify role: .destructive '
            '(or use a destructive trash icon / ellipsis menu) with confirmation'
        )

    for match in SEMIBOLD_TITLE2_RE.finditer(cleaned):
        line = _line_number(cleaned, match.start())
        errors.append(
            f'{normalized}:{line}: use .font(.title2.bold()) instead of .title2.weight(.semibold) for sheet titles'
        )

    for match in LOCALIZED_PORT_TEXT_RE.finditer(cleaned):
        line = _line_number(cleaned, match.start())
        errors.append(
            f'{normalized}:{line}: use Text(verbatim: ...) when interpolating port numbers to avoid locale thousands separators'
        )

    for match in SETTINGS_GROUP_RE.finditer(cleaned):
        brace_idx = match.end() - 1
        span = _extract_brace_block(cleaned, brace_idx)
        if span is None:
            continue
        group_text = cleaned[span[0]:span[1]]
        widths = _find_luma_picker_widths(group_text, span[0], cleaned)
        unique_widths = sorted({w for _, w in widths})
        if len(unique_widths) > 1:
            detail = ', '.join(f'L{ln}={w if w == "auto" else w + "pt"}' for ln, w in widths)
            group_line = _line_number(cleaned, match.start())
            errors.append(
                f'{normalized}:{group_line}: LumaPicker widths inside the same SettingsGroup must align ({detail})'
            )

    for match in SHEET_STRUCT_RE.finditer(cleaned):
        brace_idx = match.end() - 1
        span = _extract_brace_block(cleaned, brace_idx)
        if span is None:
            continue
        sheet_text = cleaned[span[0]:span[1]]
        for pad_match in SHEET_PADDING_26_RE.finditer(sheet_text):
            line = _line_number(cleaned, span[0] + pad_match.start())
            errors.append(
                f'{normalized}:{line}: use standard .padding(24) for sheets instead of .padding(26)'
            )
        lines = sheet_text.splitlines()
        sheet_start_line = _line_number(cleaned, span[0])
        for idx, raw_line in enumerate(lines):
            if PROMINENT_BUTTON_RE.search(raw_line):
                window = '\n'.join(lines[max(0, idx - 2):min(len(lines), idx + 3)])
                if not DEFAULT_ACTION_RE.search(window):
                    errors.append(
                        f'{normalized}:{sheet_start_line + idx}: prominent sheet action button must include .keyboardShortcut(.defaultAction)'
                    )

    return errors


def iter_view_files(repo_root):
    views_dir = Path(repo_root) / VIEWS_PREFIX
    if not views_dir.is_dir():
        return []
    return sorted(
        candidate.relative_to(repo_root).as_posix()
        for candidate in views_dir.rglob('*.swift')
        if candidate.is_file()
    )


def check_repository(repo_root):
    root = Path(repo_root)
    rel_paths = iter_view_files(root)
    errors = []
    for rel_path in rel_paths:
        errors.extend(check_file_bytes(rel_path, (root / rel_path).read_bytes()))
    return len(rel_paths), errors


def main(argv=None):
    args = sys.argv[1:] if argv is None else list(argv)
    repo_root = Path(args[0]) if args else Path.cwd()
    checked, errors = check_repository(repo_root)
    if errors:
        print('FAIL UI HIG gate:', file=sys.stderr)
        for item in errors:
            print(f'  - {item}', file=sys.stderr)
        return 1
    print(f'PASS UI HIG gate ({checked} files checked)')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
