"""Check routing metadata with the actual AppStore and a private SQLite database."""
from build_environment import configure
from store_build import store_inputs
from pathlib import Path
import subprocess
import time

SDK = configure()

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT/'work/routing-tools-2026-10-15'
WORK.mkdir(parents=True, exist_ok=True, mode=0o700)
binary = WORK/'appstore-check'
sdk = SDK
command = store_inputs(ROOT, SDK, 'script/check_routing_tools_store.swift')
command += ['-o', str(binary)]
subprocess.run(command, cwd=ROOT, check=True)
subprocess.run([str(binary), str(WORK/('store-'+str(time.time_ns()))), str(ROOT/'Resources/Core/mihomo-arm64')], cwd=ROOT, check=True, timeout=60)
