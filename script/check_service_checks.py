"""Native isolated service-check regression. Uses synthetic responses and no installed Helper."""
from pathlib import Path
import plistlib
import shutil
import socket
import subprocess
import tempfile

from build_environment import configure
from store_build import link_inputs

ROOT = Path(__file__).resolve().parents[1]
SDK = configure()
PRODUCTS = (ROOT / ".build/debug").resolve()
WORK = ROOT / "work/service-check"
WORK.mkdir(exist_ok=True, parents=True)
bundle = WORK / "ServiceCheckQA.app"
binary = bundle / "Contents/MacOS/ServiceCheckQA"
binary.parent.mkdir(parents=True, exist_ok=True)
(bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({
    "CFBundleExecutable": binary.name, "CFBundleIdentifier": "app.lumaroute.checkqa",
    "CFBundlePackageType": "APPL", "LSUIElement": True, "NSPrincipalClass": "NSApplication"
}))
shutil.copytree(PRODUCTS / "LumaRoute_LumaRouteCore.bundle",
                bundle / "Contents/Resources/LumaRoute_LumaRouteCore.bundle", dirs_exist_ok=True)
files = [ROOT / "Tests/Fixtures/stability_helper.swift", ROOT / "script/check_service_checks.swift",
         ROOT / "Tests/Fixtures/NetworkManagementChecks.swift"]
# Compile the actual delegate without the production @main (which bootstraps the user profile).
app_dir = ROOT / "Sources/LumaRoute/App"
delegate = WORK / "CheckDelegate.swift"
source = (app_dir / "LumaRouteApp.swift").read_text()
delegate.write_text("import SwiftUI\nimport AppKit\nimport OSLog\n" + source[source.index("import LumaRouteCore\n\n@MainActor"):])
files += [delegate, app_dir / "StatusMenuController.swift", app_dir / "MenuBarRateLayout.swift"]
for subdir in ["Stores", "Views"]:
    files += sorted((ROOT / "Sources/LumaRoute" / subdir).glob("*.swift"))
command = ["xcrun", "swiftc", "-j", "6", "-D", "MANAGEMENT_UI_CHECK", "-parse-as-library", "-swift-version", "6",
           "-target", "arm64-apple-macosx14.0", "-sdk", SDK]
subprocess.run(command + list(map(str, files)) + link_inputs(ROOT, PRODUCTS) + ["-o", str(binary)], check=True)
subprocess.run(["codesign", "--force", "--sign", "-", str(bundle)], check=True)
with tempfile.TemporaryDirectory(dir=WORK) as home, socket.socket() as first, socket.socket() as second:
    for sock in [first, second]:
        sock.bind(("127.0.0.1", 0))
    ports = [str(s.getsockname()[1]) for s in [first, second]]
    first.close()
    second.close()
    subprocess.run(["open", "-W", "-n", str(bundle), "--args", home,
                    str(ROOT / "Resources/Core/mihomo-arm64"), *ports], check=True, timeout=120)
    report = Path(home) / "report.txt"
    if not report.exists() or not report.read_text().startswith("PASS"):
        raise RuntimeError(report.read_text() if report.exists() else "Fixture failed without report")
    print(report.read_text())
