"""Generate English and Simplified Chinese demo screenshots for README.md / README_ZH.md.

Uses synthetic demo data and a private temporary SQLite store; never reads user
data or starts a real proxy core or helper.
"""
from pathlib import Path
import argparse, hashlib, plistlib, platform, shutil, subprocess, tempfile
from build_environment import configure

ROOT = Path(__file__).resolve().parents[1]
VALID_TARGETS = (
    'overview', 'subscriptions', 'proxies', 'custom-rules',
    'rule-subscriptions', 'tun-settings', 'connections', 'chain-map', 'logs',
)
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--products', type=Path)
parser.add_argument('--locales', nargs='+', default=['en', 'zh-Hans'])
parser.add_argument('--only', nargs='+', default=[])
args = parser.parse_args()
if args.only:
    requested = [item.strip() for raw in args.only for item in raw.split(',') if item.strip()]
    if not requested:
        parser.error(f"--only 不能为空；可选值: {', '.join(VALID_TARGETS)}")
    invalid = [item for item in requested if item not in VALID_TARGETS]
    if invalid:
        parser.error(f"无效的 --only 目标: {', '.join(invalid)}；可选值: {', '.join(VALID_TARGETS)}")
    args.only = requested

sdk = configure()
arch = platform.machine()
products = (args.products or ROOT / f'.build/{arch}-apple-macosx/debug').resolve()
if not (products / 'LumaRoute').exists():
    subprocess.run(
        ['swift', 'build', '--build-system', 'native', '--configuration', 'debug',
         '--sdk', sdk, '--triple', f'{arch}-apple-macosx14.0'],
        cwd=ROOT,
        check=True,
    )

include = ROOT / '.build/checkouts/Yams/Sources/CYaml/include'
if not include.exists():
    include = ROOT / f'.build/{arch}/checkouts/Yams/Sources/CYaml/include'

with tempfile.TemporaryDirectory(prefix='lumaroute-screenshots-') as tmp:
    work = Path(tmp)
    name = 'DemoScreenshots-' + hashlib.sha256(str(work).encode()).hexdigest()[:10]
    app = work / f'{name}.app'
    binary = app / 'Contents/MacOS' / name
    resources = app / 'Contents/Resources'
    binary.parent.mkdir(parents=True, exist_ok=True)
    resources.mkdir(parents=True, exist_ok=True)

    source = ROOT / 'Sources/LumaRoute'
    cmd = [
        'xcrun', 'swiftc', '-O', '-whole-module-optimization', '-parse-as-library',
        '-swift-version', '6', '-sdk', sdk, '-target', f'{arch}-apple-macosx14.0',
        '-I', str(products / 'Modules'), '-I', str(include),
        str(ROOT / 'script/capture_readme_screenshots.swift'),
    ]
    cmd += [
        str(f) for folder in ['Views', 'Stores', 'Support', 'App']
        for f in sorted((source / folder).glob('*.swift'))
        if f.name not in ['LumaRouteApp.swift', 'AppUpdater.swift']
    ]
    cmd += [
        str(f) for mod in ['LumaRouteCore', 'Yams', 'CYaml']
        for f in sorted((products / f'{mod}.build').rglob('*.o'))
    ]
    cmd += ['-o', str(binary)]
    subprocess.run(cmd, cwd=work, check=True)

    shutil.copytree(products / 'LumaRoute_LumaRouteCore.bundle', resources / 'LumaRoute_LumaRouteCore.bundle')
    shutil.copytree(ROOT / 'Sources/LumaRouteCore/Resources/en.lproj', resources / 'en.lproj')
    shutil.copytree(ROOT / 'Sources/LumaRouteCore/Resources/zh-Hans.lproj', resources / 'zh-Hans.lproj')
    shutil.copytree(ROOT / 'Sources/LumaRouteCore/Resources/zh-Hant.lproj', resources / 'zh-Hant.lproj')
    geo_dir = resources / 'GeoData'
    geo_dir.mkdir(parents=True, exist_ok=True)
    for geo_candidate in [
        ROOT / 'Resources/GeoData/geoip.metadb',
        ROOT / 'dist/LumaRoute.app/Contents/Resources/GeoData/geoip.metadb',
        ROOT / f'dist/{arch}/LumaRoute.app/Contents/Resources/GeoData/geoip.metadb',
        ROOT / 'dist/arm64/LumaRoute.app/Contents/Resources/GeoData/geoip.metadb',
    ]:
        if geo_candidate.exists():
            shutil.copy2(geo_candidate, geo_dir / 'geoip.metadb')
            break

    (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier='app.lumaroute.demo-screenshots',
        CFBundleExecutable=name,
        CFBundleName='LumaRoute',
        CFBundlePackageType='APPL',
        CFBundleDevelopmentRegion='en',
        CFBundleLocalizations=['en', 'zh-Hans', 'zh-Hant'],
        LSUIElement=True,
        LSMinimumSystemVersion='14.0',
        NSPrincipalClass='NSApplication',
        NSHighResolutionCapable=True,
    )))
    subprocess.run(['codesign', '--force', '--sign', '-', str(app)], check=True)

    for locale in args.locales:
        out_dir = ROOT / ('docs/images' if locale == 'zh-Hans' else f'docs/images/{locale}')
        out_dir.mkdir(parents=True, exist_ok=True)
        stderr = work / f'stderr-{locale}.log'
        cmd_args = ['-AppleLanguages', f'({locale})', '--output', str(out_dir), '--locale', locale]
        if args.only:
            cmd_args += ['--only', ','.join(args.only)]
        subprocess.run(
            ['open', '-W', '-n', '--arch', arch, str(app), '--stderr', str(stderr),
             '--args', *cmd_args],
            check=True,
            timeout=90,
        )
        print(f'Captured {locale} screenshots -> {out_dir.relative_to(ROOT)}')
