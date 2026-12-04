"""Reject non-system linked libraries and contaminated LC_RPATH entries in Mach-O binaries."""
from pathlib import Path
import os
import re
import subprocess
import sys

ALLOWED_LIBRARY_PREFIXES = (
    '/System/Library/',
    '/usr/lib/',
    '@rpath/',
    '@executable_path/',
    '@loader_path/',
)

FORBIDDEN_RPATH_PREFIXES = (
    '/opt/homebrew',
    '/usr/local',
    '/Users/',
    '/Volumes/',
    '/tmp/',
    '/private/tmp/',
)


def parse_linked_libraries(otool_l_output, install_names=()):
    libraries = []
    skipped_self = set(install_names)
    for raw_line in otool_l_output.splitlines():
        if not raw_line.startswith('\t'):
            continue
        entry = raw_line.strip().split(' (', 1)[0].strip()
        if not entry:
            continue
        if entry in skipped_self:
            skipped_self.remove(entry)
            continue
        libraries.append(entry)
    return libraries


def parse_rpaths(otool_load_output):
    rpaths = []
    for block in otool_load_output.split('cmd LC_RPATH')[1:]:
        section = block.split('Load command', 1)[0]
        match = re.search(r'^\s*path\s+(.+?)\s+\(offset\s+\d+\)\s*$', section, re.MULTILINE)
        if match:
            rpaths.append(match.group(1))
    return rpaths


def install_names_for(path):
    output = subprocess.check_output(['/usr/bin/otool', '-D', str(path)], text=True)
    names = []
    for line in output.splitlines():
        if line.startswith('\t'):
            names.append(line.strip())
        elif line and not line.endswith(':'):
            names.append(line.strip())
    return tuple(names)


def resolve_bundle_rpath(binary_path, rpaths, library):
    relative = library[len('@rpath/'):]
    binary_dir = Path(binary_path).resolve().parent
    candidates = []
    for rpath in rpaths:
        if rpath == '@executable_path' or rpath == '@loader_path':
            base = binary_dir
        elif rpath.startswith('@executable_path/'):
            base = binary_dir / rpath[len('@executable_path/'):]
        elif rpath.startswith('@loader_path/'):
            base = binary_dir / rpath[len('@loader_path/'):]
        else:
            continue
        candidates.append((base / relative).resolve())
    return candidates


def verify_output(path, otool_l_output, otool_load_output, install_names=(), require_rpath_targets=None):
    target = Path(path)
    libraries = parse_linked_libraries(otool_l_output, install_names=install_names)
    if not libraries:
        raise ValueError(f'{path}: no linked libraries found in otool -L output')

    bad_libraries = [
        lib for lib in libraries
        if not lib.startswith(ALLOWED_LIBRARY_PREFIXES)
    ]
    if bad_libraries:
        raise ValueError(f'{path}: disallowed linked libraries: {", ".join(bad_libraries)}')

    rpaths = parse_rpaths(otool_load_output)
    bad_rpaths = [
        rpath for rpath in rpaths
        if any(rpath == prefix or rpath.startswith(prefix.rstrip('/') + '/') for prefix in FORBIDDEN_RPATH_PREFIXES)
    ]
    if bad_rpaths:
        raise ValueError(f'{path}: disallowed LC_RPATH entries: {", ".join(bad_rpaths)}')

    if require_rpath_targets is None:
        require_rpath_targets = '.app/Contents/' in os.fspath(target).replace('\\', '/')

    if require_rpath_targets:
        for lib in libraries:
            if not lib.startswith('@rpath/'):
                continue
            candidates = resolve_bundle_rpath(target, rpaths, lib)
            if not any(candidate.exists() for candidate in candidates):
                raise ValueError(f'{path}: unresolved @rpath library inside app bundle: {lib}')

    return libraries, rpaths


def verify(path, require_rpath_targets=None):
    target = Path(path)
    if not target.is_file():
        raise ValueError(f'{path}: binary not found')
    otool_l = subprocess.check_output(['/usr/bin/otool', '-L', str(target)], text=True)
    otool_load = subprocess.check_output(['/usr/bin/otool', '-l', str(target)], text=True)
    names = install_names_for(target)
    libraries, _ = verify_output(
        target,
        otool_l,
        otool_load,
        install_names=names,
        require_rpath_targets=require_rpath_targets,
    )
    print(f'PASS linked libraries ({len(libraries)}): {target.name}')


def main(argv=None):
    arguments = sys.argv[1:] if argv is None else list(argv)
    if not arguments:
        raise SystemExit('usage: verify_linked_libraries.py <binary> [<binary> ...]')
    for argument in arguments:
        verify(argument)


if __name__ == '__main__':
    main()
