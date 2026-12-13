"""Compile production stores with the isolated helper, never opening XPC or live user data."""
import argparse
import json
from pathlib import Path
import socket
import subprocess
import time
from build_environment import configure

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--products', required=True, type=Path)
parser.add_argument('--output', required=True, type=Path)
parser.add_argument('--core', required=True, type=Path)
parser.add_argument('--source', type=Path, default=root)
parser.add_argument('--seconds', type=int, default=0)
parser.add_argument('--case', choices=['rollback', 'bench', 'soak', 'desktop'], required=True)
parser.add_argument('--reuse', action='store_true')
args = parser.parse_args()
products = args.products.resolve()
source = args.source.resolve()
work = args.output.resolve()
work.mkdir(parents=True, exist_ok=True)
binary = work / 'StoreScenarios'
if not args.reuse:
    command = ['xcrun', 'swiftc', '-O', '-swift-version', '6', '-parse-as-library',
               '-target', 'arm64-apple-macosx14.0', '-sdk', configure(),
               '-I', str(products / 'Modules'),
               '-I', str(products.parent.parent / 'checkouts/Yams/Sources/CYaml/include'),
               str(root / 'script/check_store_scenarios.swift'), str(root / 'Tests/Fixtures/stability_helper.swift')]
    app = source / 'Sources/LumaRoute'
    command += [str(p) for p in sorted((app / 'Stores').glob('*.swift'))]
    if (app / 'Stores/ConfigurationCoordinator.swift').exists():
        command += ['-D', 'TRANSACTION_CHECKS']
    if args.case in ('soak', 'desktop'):
        menu = work / 'StatusMenuController.swift'
        menu.write_text((app / 'App' / menu.name).read_text().replace('super.init()', 'super.init(); statusItem.isVisible = false', 1))
        command += ['-D', 'MENU_SOAK', str(menu), str(app / 'App/MenuBarRateLayout.swift')]
    if args.case == 'desktop':
        command += ['-D', 'DESKTOP_LAUNCH', '-whole-module-optimization']
        command += [str(p) for p in sorted((app / 'Views').glob('*.swift'))]
    for target in ['LumaRouteCore', 'Yams', 'CYaml']:
        command += [str(p) for p in sorted((products / (target + '.build')).rglob('*.o'))]
    subprocess.run(command + ['-o', str(binary)], check=True)
def run(index):
    with socket.socket() as first, socket.socket() as second:
        for s in [first, second]:
            s.bind(('127.0.0.1', 0))
        ports = [str(s.getsockname()[1]) for s in [first, second]]
    data = work / (args.case + '-' + str(index) + '-' + str(time.time_ns()))
    start = time.monotonic()
    cmd = [str(binary), str(data), str(args.core.resolve()), *ports, args.case, str(args.seconds), str(time.time())]
    with subprocess.Popen(cmd, cwd=work) as proc:
        try:
            if args.case == 'soak':
                with (work / 'samples.jsonl').open('w') as samples:
                    original_pid = None
                    while proc.poll() is None:
                        lease = data / 'runtime/core-process.json'
                        elapsed = time.monotonic() - start
                        if elapsed > args.seconds + 120 and args.seconds < 3600:
                            raise TimeoutError
                        if lease.exists():
                            pid = json.loads(lease.read_text())['pid']
                            original_pid = original_pid or pid
                            if pid != original_pid:
                                raise RuntimeError("Mihomo process changed")
                            rows = subprocess.check_output(['ps', '-o', 'pid=,rss=,%cpu=', '-p', f'{proc.pid},{pid}'],text=True)
                            sample = {'elapsed':round(elapsed, 2)}
                            for row in rows.splitlines():
                                who, rss, cpu = row.split()
                                sample['store' if int(who) == proc.pid else 'core'] = [int(rss), float(cpu)]
                            if 'core' not in sample or 'store' not in sample:
                                raise RuntimeError("process missing")
                            print(json.dumps(sample), file=samples, flush=True)
                        time.sleep(10)
            if proc.wait(timeout=120):
                raise RuntimeError(f'{args.case} failed')
        finally:
            if proc.poll() is None:
                proc.terminate()
for index in range(10 if args.case in ('bench', 'desktop') else 1):
    run(index)
