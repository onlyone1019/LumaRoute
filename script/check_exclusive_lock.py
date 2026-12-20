"""Exercise cross-process contention and release without opening system preferences."""
import argparse
from pathlib import Path
import select
import subprocess
import tempfile
import time
from build_environment import configure

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('--file-lock', action='store_true', help='test Darwin O_EXLOCK only, without root')
parser.add_argument('--rounds', type=int, default=100)
args = parser.parse_args()
configure()
(root / 'work').mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=root / 'work', prefix='exclusive-probe-') as folder:
    binary = Path(folder) / 'probe'
    subprocess.run(['xcrun', 'swiftc', str(root / 'Tests/Fixtures/ExclusiveLockProbe.swift'),
                    '-o', str(binary)], check=True)
    probe = [str(binary), str(Path(folder) / 'isolated.plist')]
    if args.file_lock:
        probe.append('--file-lock')
    for mode in ('normal', 'kill'):
        worst = 0.0
        for _ in range(args.rounds):
            with subprocess.Popen(probe + ['--hold'], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as child:
                try:
                    if not select.select([child.stdout], [], [], 3)[0] or child.stdout.read(1) != b'\1':
                        raise RuntimeError('Cannot acquire isolated lock. SCPreferences requires administrator access.')
                    if subprocess.run(probe, timeout=3).returncode != 2:
                        raise RuntimeError('second process was not refused')
                    start = time.monotonic()
                    if mode == 'kill':
                        child.kill()
                    else:
                        child.stdin.close()
                    if child.wait(timeout=3) != (-9 if mode == 'kill' else 0):
                        raise RuntimeError('unexpected child exit')
                    subprocess.run(probe, timeout=3, check=True)
                    worst = max(worst, time.monotonic() - start)
                finally:
                    if child.poll() is None:
                        child.kill()
        print('O_EXLOCK' if args.file_lock else 'SCPreferences', mode, args.rounds, 'max seconds', worst)
