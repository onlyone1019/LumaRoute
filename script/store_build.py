"""Shared native SwiftPM inputs for isolated AppStore checks."""
from pathlib import Path
import os


def store_inputs(root, sdk, test, helper='Tests/Fixtures/stability_helper.swift'):
    products = Path(os.getenv('LUMAROUTE_PRODUCTS', root / '.build/arm64-apple-macosx/release')).resolve()
    if not products.exists():
        products = root / '.build/arm64/arm64-apple-macosx/release'
    if not products.exists():
        products = root / '.build/out/Products/Release'
    command = ['xcrun','swiftc','-O','-swift-version','6','-parse-as-library','-target','arm64-apple-macosx14.0','-sdk',sdk]
    command += [str(root / test), str(root / helper)]
    command += [str(p) for p in sorted((root / 'Sources/LumaRoute/Stores').glob('*.swift'))]
    return command + link_inputs(root, products)


def link_inputs(root, products):
    native = (products / 'Modules').is_dir()
    build = products.parent.parent if native else root / '.build'
    args = ['-I', str(products / 'Modules' if native else products),
            '-I', str(build / 'checkouts/Yams/Sources/CYaml/include')]
    for name in ['LumaRouteCore','Yams','CYaml']:
        objects = sorted((products / (name + '.build')).rglob('*.o')) if native else [products / (name + '.o')]
        if not objects:
            raise FileNotFoundError(f'Build {name} before running this check')
        args.extend(map(str, objects))
    return args
