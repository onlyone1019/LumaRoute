"""Verify Mach-O linked library and LC_RPATH hygiene checks."""
from pathlib import Path
import importlib.util
import os
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('verify_linked_libraries', ROOT / 'script/verify_linked_libraries.py')
verifier = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verifier)


class LinkedLibraryVerificationTests(unittest.TestCase):
    SAMPLE_GOOD_L = """
dist/arm64/LumaRoute.app/Contents/MacOS/LumaRoute:
\t@rpath/Sparkle.framework/Versions/B/Sparkle (compatibility version 1.6.0, current version 2.10.0)
\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1359.40.3)
\t/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation (compatibility version 300.0.0, current version 5027.1.8)
"""

    SAMPLE_GOOD_LOAD = """
Load command 20
          cmd LC_RPATH
      cmdsize 32
         path /usr/lib/swift (offset 12)
Load command 21
          cmd LC_RPATH
      cmdsize 48
         path @executable_path/../Frameworks (offset 12)
"""

    def test_accepts_system_and_rpath_libraries(self):
        libraries, rpaths = verifier.verify_output(
            '/tmp/build/LumaRoute',
            self.SAMPLE_GOOD_L,
            self.SAMPLE_GOOD_LOAD,
            require_rpath_targets=False,
        )
        self.assertEqual(len(libraries), 3)
        self.assertIn('@executable_path/../Frameworks', rpaths)

    def test_rejects_homebrew_and_local_libraries(self):
        for bad_path in (
            '/opt/homebrew/opt/openssl@3/lib/libssl.3.dylib',
            '/usr/local/lib/libfoo.dylib',
            '/Users/developer/deps/libcustom.dylib',
        ):
            with self.subTest(bad_path=bad_path):
                otool_l = f"app:\n\t{bad_path} (compatibility version 1.0.0, current version 1.0.0)\n"
                with self.assertRaisesRegex(ValueError, 'disallowed linked libraries'):
                    verifier.verify_output('/tmp/build/LumaRoute', otool_l, self.SAMPLE_GOOD_LOAD, require_rpath_targets=False)

    def test_rejects_contaminated_rpath(self):
        for bad_rpath in ('/opt/homebrew/lib', '/usr/local/lib', '/Users/developer/lib'):
            with self.subTest(bad_rpath=bad_rpath):
                otool_load = f"""
Load command 10
          cmd LC_RPATH
      cmdsize 48
         path {bad_rpath} (offset 12)
"""
                with self.assertRaisesRegex(ValueError, 'disallowed LC_RPATH'):
                    verifier.verify_output('/tmp/build/LumaRoute', self.SAMPLE_GOOD_L, otool_load, require_rpath_targets=False)

    def test_requires_rpath_target_inside_app_bundle(self):
        with tempfile.TemporaryDirectory(prefix='lumaroute-rpath-') as directory:
            app_binary = Path(directory) / 'LumaRoute.app/Contents/MacOS/LumaRoute'
            app_binary.parent.mkdir(parents=True)
            app_binary.write_bytes(b'')
            with self.assertRaisesRegex(ValueError, 'unresolved @rpath library'):
                verifier.verify_output(app_binary, self.SAMPLE_GOOD_L, self.SAMPLE_GOOD_LOAD)
            sparkle = Path(directory) / 'LumaRoute.app/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle'
            sparkle.parent.mkdir(parents=True)
            sparkle.write_bytes(b'')
            libraries, _ = verifier.verify_output(app_binary, self.SAMPLE_GOOD_L, self.SAMPLE_GOOD_LOAD)
            self.assertEqual(len(libraries), 3)

    def test_real_compiled_swift_binary_passes(self):
        selected = subprocess.run(
            ['/bin/bash', '-euo', 'pipefail', '-c',
             'source "$1"\nprintf "%s\\0%s\\0" "$DEVELOPER_DIR" "$SDKROOT"',
             'rpath-test', str(ROOT / 'script/build_environment.sh')],
            capture_output=True, text=True, check=True, timeout=20,
        )
        developer, sdk, _ = selected.stdout.split('\0')
        environment = {**os.environ, 'DEVELOPER_DIR': developer, 'SDKROOT': sdk}
        with tempfile.TemporaryDirectory(prefix='lumaroute-linked-libs-') as directory:
            root = Path(directory)
            source = root / 'main.swift'
            source.write_text('import Foundation\nprint(ProcessInfo.processInfo.processName)\n')
            binary = root / 'probe'
            subprocess.run(
                ['xcrun', 'swiftc', '-swift-version', '6', '-sdk', sdk, str(source), '-o', str(binary)],
                env=environment, capture_output=True, check=True, timeout=60,
            )
            verifier.verify(binary)


if __name__ == '__main__':
    unittest.main()
