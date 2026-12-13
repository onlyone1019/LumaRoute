"""Exercise actual AppStore rule scheduling without bootstrapping or touching user data."""
from build_environment import configure
from store_build import store_inputs
from pathlib import Path
import subprocess
import tempfile

SDK = configure()

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="LumaRoute-rule-store-") as directory:
    binary = Path(directory) / "check-rule-store"
    command = store_inputs(root, SDK, 'script/check_rule_subscription_store.swift')
    command += ["-o", str(binary)]
    subprocess.run(command, cwd=root, check=True)
    subprocess.run([str(binary), str(Path(directory) / "data"), str(root / "Resources/Core/mihomo-arm64")], cwd=root, check=True, timeout=120)
