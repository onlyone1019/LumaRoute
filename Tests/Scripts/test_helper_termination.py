"""Send real SIGTERM to the Swift 6 Helper entry point without root or live networking."""
from pathlib import Path
import select
import signal
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]

# Keep the production handler at file scope so Swift infers the same actor isolation.
PROBE = r'''
import Foundation

func mark(_ name: String) {
    FileHandle.standardOutput.write(Data((name + "\n").utf8))
}
actor Controller {
    var repeatSignal = CommandLine.arguments.contains("--repeat")
    func prepareHealthOnly() {}
    func recoverStartup() {}
    func watchdog() {}
    func shutdown() async {
        mark("shutdown")
        if repeatSignal {
            repeatSignal = false
            kill(getpid(), SIGTERM)
        }
        try! await Task.sleep(for: .milliseconds(50))
        mark("done")
    }
}
final class Delegate {
    let controller = Controller()
    let healthOnly = false
}
@MainActor final class Listener {
    let xpc = NSXPCListener.anonymous()
    func resume() {
        xpc.resume()
        mark("ready")
    }
    func invalidate() {
        dispatchPrecondition(condition: .onQueue(.main))
        xpc.invalidate()
        mark("invalidate")
    }
}
do {
    let delegate = Delegate()
    let listener = Listener()
'''


class HelperTerminationTests(unittest.TestCase):
    def test_sigterm_awaits_one_shutdown(self):
        source = (ROOT / 'Sources/LumaRouteHelper/main.swift').read_text()
        start = source.index('    signal(SIGTERM,')
        end = source.index('\n} catch {', start)
        work = ROOT / 'work'
        work.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=work, prefix='helper-termination-') as tmp:
            entry = Path(tmp) / 'main.swift'
            entry.write_text(PROBE + source[start:end] + '\n}\n')
            binary = Path(tmp) / 'probe'
            subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-O', entry,
                            ROOT / 'Sources/LumaRouteCore/LocalDiagnostics.swift',
                            '-o', binary], check=True, timeout=90)
            for args in ([], ['--repeat']):
                with self.subTest(args=args), subprocess.Popen(
                        [binary, *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
                    try:
                        self.assertTrue(select.select([process.stdout], [], [], 5)[0])
                        self.assertEqual(process.stdout.readline(), b'ready\n')
                        process.send_signal(signal.SIGTERM)
                        output, errors = process.communicate(timeout=5)
                        self.assertEqual(process.returncode, 0, errors)
                        self.assertEqual(output.splitlines(), [b'invalidate', b'shutdown', b'done'])
                    finally:
                        if process.poll() is None:
                            process.kill()


if __name__ == '__main__':
    unittest.main()
