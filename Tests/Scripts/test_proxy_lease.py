"""Exercise the production proxy worker and private pipes on an isolated store."""
from pathlib import Path
import fcntl
import plistlib
import select
import time
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ProxyLeaseTests(unittest.TestCase):
    def test_lease_worker(self):
        work = ROOT / 'work'
        work.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=work, prefix='proxy-lease-') as tmp:
            folder = Path(tmp)
            fake = (ROOT / 'Tests/Fixtures/system_network_recovery.swift').read_text().split('// PRODUCTION_SYSTEM_NETWORK')[0]
            fake = fake.replace('struct NetworkSettings {', 'struct NetworkSettings: Codable {')
            fake = fake.replace('final class FixturePreferences {}','final class FixturePreferences { var fd:Int32 = -1 }')
            fake = fake.replace('_ wait:Bool)->Bool { true }','_ wait:Bool)->Bool { fixtureLock(prefs) }')
            fake = fake.replace('SCPreferencesUnlock(_ prefs:FixturePreferences) -> Bool { true }',
                                'SCPreferencesUnlock(_ prefs:FixturePreferences) -> Bool { close(prefs.fd) == 0 }')
            fake = fake.replace('->NSArray? { fixtureServices as NSArray }','->NSArray? { fixtureServices = [fixtureService()]; return fixtureServices as NSArray }')
            fake = fake.replace('->Bool { fixtureCommit }','->Bool { writeLive(fixtureServices[0].protocols["Proxies"]!.configuration!); writeDNS(fixtureServices[0].protocols["DNS"]?.configuration); return fixtureCommit }')
            production = (ROOT / 'Sources/LumaRouteCore/SystemNetwork.swift').read_text().replace('import SystemConfiguration','')
            (folder / 'Network.swift').write_text(fake + production)
            for file in ['ManagedNetwork.swift','ProxyLease.swift']:
                text = (ROOT / 'Sources/LumaRouteHelper' / file).read_text()
                if file == 'ManagedNetwork.swift':
                    text = text.replace('import SystemConfiguration','')
                (folder / file).write_text(text.replace('import LumaRouteCore',''))
            binary = folder / 'worker'
            subprocess.run(['xcrun','swiftc','-swift-version','6','-parse-as-library',
                            *folder.glob('*.swift'), ROOT / 'Tests/Fixtures/ProxyLeaseHarness.swift',
                            '-o',binary], check=True, timeout=90)
            result = subprocess.run([binary,'100',folder / 'network-journal.plist'],cwd=folder,
                                     capture_output=True,text=True,timeout=90)
            self.assertEqual(result.returncode,0,result.stdout + result.stderr)
            self.assertEqual(result.stdout.count('PASS '),12)
            print(result.stdout)
            journal = folder / 'network-journal.plist'
            with subprocess.Popen([binary,'--parent',journal],cwd=folder,stdout=subprocess.PIPE) as parent:
                try:
                    self.assertTrue(select.select([parent.stdout],[],[],5)[0])
                    self.assertEqual(parent.stdout.readline(),b'ready\n')
                    self.assertTrue(plistlib.loads(journal.read_bytes()))
                finally:
                    parent.kill()
                    parent.wait(timeout=3)
            deadline = time.monotonic() + 3
            with (folder / 'isolated.lock').open('r') as probe:
                while True:
                    try:
                        fcntl.flock(probe,fcntl.LOCK_EX | fcntl.LOCK_NB)
                        break
                    except BlockingIOError:
                        if time.monotonic() > deadline:
                            self.fail('lease survived parent death')
                        time.sleep(0.01)
            self.assertEqual(plistlib.loads(journal.read_bytes()),{})
            self.assertEqual(plistlib.loads((folder / 'live.plist').read_bytes())['HTTPEnable'],0)
            self.assertEqual(plistlib.loads((folder / 'dns.plist').read_bytes()),{})
            print('PASS helper SIGKILL releases the orphaned child and restores proxy and DNS')


if __name__ == '__main__':
    unittest.main()
