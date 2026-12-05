"""Probe the existing 6,000-row rule-navigation gate using an isolated UI copy."""
import argparse
import json
import re
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / 'work/settings-navigation-diagnosis'
SNAPSHOT = WORK / 'snapshot'
PRODUCTS = ROOT / '.build/arm64/arm64-apple-macosx/release'


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise RuntimeError('Probe call site changed: ' + old)
    return source.replace(old, new)


def make_snapshot():
    shutil.copytree(ROOT / 'Sources/LumaRoute', SNAPSHOT / 'Sources/LumaRoute')
    scripts = SNAPSHOT / 'script'
    scripts.mkdir()
    (SNAPSHOT / '.build').symlink_to(ROOT / '.build', target_is_directory=True)
    for name in ('check_live_rules.py', 'build_environment.py', 'build_environment.sh'):
        shutil.copy2(ROOT / 'script' / name, scripts)

    page_host = SNAPSHOT / 'Sources/LumaRoute/Views/PageHostView.swift'
    source = page_host.read_text()
    source = replace_once(source, '        view.show(store.page,store:store,appearance:store.database.settings.appearance)', '''        SettingsNavigationProbe.mark("update-enter")
        defer { SettingsNavigationProbe.mark("update-exit") }
        view.show(store.page,store:store,appearance:store.database.settings.appearance)''')
    source = replace_once(source, '        window?.makeFirstResponder(nil)', '''        SettingsNavigationProbe.mark("focus-before")
        window?.makeFirstResponder(nil)
        SettingsNavigationProbe.mark("focus-after")''')
    source = replace_once(source, '        let hosted: NSHostingView<AnyView>', '''        SettingsNavigationProbe.mark("detached")
        let hosted: NSHostingView<AnyView>''')
    source = replace_once(source, '        hosted.frame = bounds\n        addSubview(hosted)\n        current = page', '''        SettingsNavigationProbe.mark("frame-before")
        hosted.frame = bounds
        SettingsNavigationProbe.mark("frame-after")
        addSubview(hosted)
        SettingsNavigationProbe.mark("attached")
        current = page
        SettingsNavigationProbe.attachedPage = page == .settings''')
    page_host.write_text(source)

    fixture = (ROOT / 'script/check_live_rules.swift').read_text()
    fixture = replace_once(fixture, 'import LumaRouteCore\n', '''import LumaRouteCore
import Darwin

@MainActor enum SettingsNavigationProbe {
    private static var start: UInt64?
    private static var cpuStart: UInt64 = 0
    private static var marks: [[String: Any]] = []
    static var attachedPage = false

    static func begin() {
        marks = []
        attachedPage = false
        cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        start = DispatchTime.now().uptimeNanoseconds
    }

    static func mark(_ phase: String) {
        guard let start else { return }
        let wall = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart) / 1_000_000
        marks.append(["phase": phase, "wall_ms": wall, "main_cpu_ms": cpu])
    }

    static func end() -> [[String: Any]] {
        start = nil
        return marks
    }
}
''')
    fixture = replace_once(fixture, '    var ruleCount=2000', '''    var ruleCount=2000
    var probeResults: [[String:Any]] = []
    var wide = false
    var light = false''')
    fixture = replace_once(fixture, '        ruleCount=Int(CommandLine.arguments[2]) ?? 2000', '''        ruleCount=Int(CommandLine.arguments[2]) ?? 2000
        wide = CommandLine.arguments.contains("wide")
        light = CommandLine.arguments.contains("light")''')
    fixture = replace_once(fixture, '''                let start=ContinuousClock.now
                store.page=page;await settle()
                let elapsed=milliseconds(start)''', '''                let measuring = page == .settings
                if measuring { SettingsNavigationProbe.begin() }
                let start=ContinuousClock.now
                store.page=page
                if measuring {
                    SettingsNavigationProbe.mark("assigned")
                    try? await Task.sleep(for:.milliseconds(20))
                    SettingsNavigationProbe.mark("sleep-return")
                    host.layoutSubtreeIfNeeded()
                    SettingsNavigationProbe.mark("layout-return")
                    host.displayIfNeeded()
                    SettingsNavigationProbe.mark("display-return")
                } else { await settle() }
                let elapsed=milliseconds(start)
                if measuring {
                    let phases = SettingsNavigationProbe.end()
                    let attached = SettingsNavigationProbe.attachedPage
                    check(attached, "settings page attached before navigation measurement completed")
                    probeResults.append(["round":round, "appearance":store.database.settings.appearance,
                        "width":window.contentView!.bounds.width, "total_ms":elapsed,
                        "attached":attached, "phases":phases])
                }''')
    fixture = replace_once(fixture, 'round%2 == 0 ? 1020:1280', '(round%2 == 0 && !wide) ? 1020:1280')
    fixture = replace_once(fixture, 'round%2 == 0 ? "dark":"light"', '(round%2 == 0 && !light) ? "dark":"light"')
    fixture = replace_once(fixture, '"growth_mb":maximumMemory-initialMemory]',
                           '"growth_mb":maximumMemory-initialMemory,"settings_navigation":probeResults]')
    (scripts / 'check_live_rules.swift').write_text(fixture)


def report(name, output):
    result = json.loads((output / 'result.json').read_text())
    stderr = (output / 'stderr.log').read_text(errors='replace')
    warnings = stderr.count('reentrant operation in its NSTableView delegate')
    print('SETTINGS_PROBE ' + json.dumps(dict(scenario=name, failures=result['failures'],
          reentrant_warnings=warnings, readings=result['settings_navigation']), ensure_ascii=False), flush=True)
    assert all(x['attached'] for x in result['settings_navigation']), 'Target page was not attached'
    return bool(result['failures'] or warnings)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reuse', action='store_true')
    parser.add_argument('--scenarios', nargs='+', default=['original', 'dark-wide', 'light-narrow', 'light-wide', 'original-repeat'])
    args = parser.parse_args()
    compiled = WORK / 'compiled'
    if not args.reuse:
        make_snapshot()
        subprocess.run(['python3', '-B', str(SNAPSHOT / 'script/check_live_rules.py'), '--products', str(PRODUCTS),
                        '--rows', '6000', '--output', str(compiled)], check=False)
        if not (compiled / 'result.json').is_file():
            raise RuntimeError('Instrumented fixture did not complete')
    app = compiled / 'LiveRulesCheck.app'
    failed = False
    for name in args.scenarios:
        assert re.fullmatch(r'[a-z-]+', name), name
        output = WORK / name
        output.mkdir()
        flags = [flag for flag in ('wide', 'light') if flag in name]
        subprocess.run(['open', '-W', '-n', '--arch', 'arm64', str(app), '--stderr', str(output / 'stderr.log'),
                        '--args', str(output), '6000', '-AppleLanguages', '(en)', *flags], check=True, timeout=90)
        failed |= report(name, output)
    return int(failed)


if __name__ == '__main__':
    raise SystemExit(main())
