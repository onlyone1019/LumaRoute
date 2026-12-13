"""Exercise real AppStore rule saves on isolated kernels and SQLite; start local_fixture.py first."""
from build_environment import configure
from store_build import store_inputs
from pathlib import Path
import subprocess
import time
SDK = configure()

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT/'work/routing-save-optimization-2026-10-15'
WORK.mkdir(parents=True,exist_ok=True)
binary = WORK/'routing-save-appstore-check'
command = store_inputs(ROOT, SDK, 'script/check_routing_save.swift')
command += ['-o',str(binary)]
subprocess.run(command,cwd=ROOT,check=True)
subprocess.run([str(binary),str(WORK/('store-'+str(time.time_ns()))),str(ROOT/'Resources/Core/mihomo-arm64')],cwd=ROOT,check=True,timeout=60)
