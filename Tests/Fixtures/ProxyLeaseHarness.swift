import Foundation
import Darwin

// The child uses production IPC, scheduling, repair and journal code. Replace
// the SystemConfiguration effects with a private file and a Darwin kernel lock.
let root = URL(fileURLWithPath:CommandLine.arguments.last!).deletingLastPathComponent()
let lockPath = root.appendingPathComponent("isolated.lock").path
let live = root.appendingPathComponent("live.plist")
let pidFile = root.appendingPathComponent("worker.pid")
func readLive() -> [String:Any] {
    (try? PropertyListSerialization.propertyList(from:Data(contentsOf:live),format:nil)) as? [String:Any] ?? ["HTTPEnable":0]
}
func writeLive(_ value:[String:Any]) {
    if FileManager.default.fileExists(atPath:root.appendingPathComponent("stall-commit").path) {
        precondition(CommandLine.arguments[1] == "--proxy-lease")
        sleep(30)
    }
    try! PropertyListSerialization.data(fromPropertyList:value,format:.binary,options:0).write(to:live,options:.atomic)
}
let kSCStatusPrefsBusy: Int32 = 3002
func SCError() -> Int32 { errno == EWOULDBLOCK ? kSCStatusPrefsBusy : -1 }
func fixtureLock(_ prefs:FixturePreferences) -> Bool {
    if CommandLine.arguments[1] == "--proxy-lease",FileManager.default.fileExists(atPath:root.appendingPathComponent("skip-lock").path) {
        return true
    }
    prefs.fd = open(lockPath,O_RDWR|O_CREAT|O_EXLOCK|O_NONBLOCK,0o600)
    return prefs.fd >= 0
}
let dnsFile = root.appendingPathComponent("dns.plist")
func writeDNS(_ value:[String:Any]?) {
    try! PropertyListSerialization.data(fromPropertyList:value ?? [:],format:.binary,options:0).write(to:dnsFile,options:.atomic)
}
func readDNS() -> [String:Any]? {
    try? PropertyListSerialization.propertyList(from:Data(contentsOf:dnsFile),format:nil) as? [String:Any]
}
func fixtureService() -> SCNetworkService {
    SCNetworkService("wifi",["Proxies":FixtureProtocol(readLive()),"DNS":FixtureProtocol(readDNS())])
}
func checkLocked(_ locked:Bool) {
    let descriptor = open(lockPath,O_RDWR|O_CREAT|O_EXLOCK|O_NONBLOCK,0o600)
    if descriptor >= 0 { close(descriptor) }
    precondition(locked ? descriptor < 0 && errno == EWOULDBLOCK : descriptor >= 0)
}
@main struct Harness {
    static func main() throws {
        setbuf(__stdoutp,nil)
        signal(SIGPIPE,SIG_IGN)
        let journal = root.appendingPathComponent("network-journal.plist")
        if CommandLine.arguments[1] == "--proxy-lease" {
            try String(getpid()).write(to:pidFile,atomically:true,encoding:.utf8)
            fixtureServices = [fixtureService()]
            try ManagedNetwork.withJournal(journal) { try ProxyLease.run(network:$0) }
            return
        }
        let network = try ManagedNetwork(journal:journal)
        var settings = NetworkSettings()
        settings.systemProxy = true
        if CommandLine.arguments[1] == "--parent" {
            settings.tun = true
            try network.apply(settings:settings)
            print("ready")
            sleep(30)
            return
        }
        let rounds = Int(CommandLine.arguments[1])!
        func worker() throws -> pid_t { try pid_t(String(contentsOf:pidFile,encoding:.utf8))! }
        func waitForExit() {
            for _ in 0..<160 where network.exclusive { usleep(10_000) }
            precondition(!network.exclusive)
            checkLocked(false)
        }
        for _ in 0..<rounds {
            try network.apply(settings:settings)
            checkLocked(true)
            try network.heartbeat()
            try network.verifyOwnership()
            precondition(readLive()["HTTPEnable"] as? Int == 1)
            try network.applySystemProxy(settings:NetworkSettings())
            checkLocked(false)
            precondition(readLive()["HTTPEnable"] as? Int == 0)
        }
        print("PASS normal release",rounds)
        for _ in 0..<rounds {
            try network.applySystemProxy(settings:settings)
            checkLocked(true)
            kill(try worker(),SIGKILL)
            waitForExit()
            try network.recoverProxy()
            precondition(readLive()["HTTPEnable"] as? Int == 0)
        }
        print("PASS SIGKILL and journal recovery",rounds)
        let busy = open(lockPath,O_RDWR|O_EXLOCK|O_NONBLOCK)
        precondition(busy >= 0)
        do { try network.applySystemProxy(settings:settings); fatalError("unexpected fallback") } catch {}
        close(busy)
        checkLocked(false)
        print("PASS busy lock refused")
        let marker = root.appendingPathComponent("skip-lock")
        try Data().write(to:marker)
        do { try network.applySystemProxy(settings:settings); fatalError("parent missed absent lock") } catch {}
        try FileManager.default.removeItem(at:marker)
        checkLocked(false)
        precondition(readLive()["HTTPEnable"] as? Int == 0)
        print("PASS parent rejects a live worker without a lock")
        let original: [String:Any] = ["HTTPEnable":1,"HTTPProxy":"127.0.0.1","HTTPPort":7890]
        writeLive(original)
        try ManagedNetwork.snapshot(journal,port:7890)
        precondition(readLive()["HTTPEnable"] as? Int == 1)
        // Simulate a crash immediately after signalling and before core.start returns.
        try ManagedNetwork(journal:journal).restore()
        precondition(readLive()["HTTPEnable"] as? Int == 0)
        print("PASS pre-signal snapshot survives startup failure")
        writeLive(original)
        try ManagedNetwork.snapshot(journal,port:7890)
        try network.apply(settings:settings)
        try network.restore()
        precondition(readLive()["HTTPEnable"] as? Int == 0)
        print("PASS dead proxy not restored")
        writeLive(["HTTPEnable":0,"ProxyAutoConfigEnable":1,"ProxyAutoConfigURLString":"https://old.example/a.pac"])
        try network.apply(settings:settings)
        writeLive(["HTTPEnable":0,"FTPProxy":"foreign.example","FTPPort":8021,
                   "ProxyAutoConfigEnable":0,"ProxyAutoConfigURLString":"https://new.example/b.pac"])
        for _ in 0..<35 {
            usleep(100_000)
            if readLive()["HTTPEnable"] as? Int == 1 { break }
        }
        precondition(readLive()["HTTPEnable"] as? Int == 1)
        try network.restore()
        checkLocked(false)
        precondition(readLive()["FTPProxy"] as? String == "foreign.example" && readLive()["FTPPort"] as? Int == 8021)
        precondition(readLive()["ProxyAutoConfigEnable"] as? Int == 0 &&
                     readLive()["ProxyAutoConfigURLString"] as? String == "https://new.example/b.pac")
        print("PASS repair preserves unrelated FTP fields and keeps foreign PAC disabled")
        try network.apply(settings:settings)
        kill(try worker(),SIGSTOP)
        let started = ProcessInfo.processInfo.systemUptime
        do { try network.restore(); fatalError("stalled worker reported successful release") } catch {}
        waitForExit()
        precondition(ProcessInfo.processInfo.systemUptime-started < 3)
        print("PASS stalled worker terminated")
        let stall = root.appendingPathComponent("stall-commit")
        try Data().write(to:stall)
        let retry = ProcessInfo.processInfo.systemUptime
        do { try network.restore(); fatalError("stalled retry succeeded") } catch {}
        checkLocked(false)
        precondition(ProcessInfo.processInfo.systemUptime-retry < 3)
        precondition(readLive()["HTTPEnable"] as? Int == 1)
        try FileManager.default.removeItem(at:stall)
        try network.restore()
        precondition(readLive()["HTTPEnable"] as? Int == 0)
        print("PASS stalled compensation bounded and journal retried")
        try network.apply(settings:settings)
        kill(try worker(),SIGSTOP)
        do { try network.verifyOwnership(); fatalError("stalled verify acknowledged") } catch {}
        waitForExit()
        try network.recoverProxy()
        precondition(readLive()["HTTPEnable"] as? Int == 0)
        print("PASS timeout invalidates channel before subsequent release")
        settings.tun = true
        try network.apply(settings:settings)
        let assigned = readDNS()?["ServerAddresses"] as? [String]
        precondition(assigned?.isEmpty == false)
        sleep(11)
        waitForExit()
        precondition(readLive()["HTTPEnable"] as? Int == 0)
        try network.recoverProxy()
        precondition(readDNS()?["ServerAddresses"] as? [String] == assigned)
        try network.applySystemProxy(settings:settings)
        try network.verifyOwnership()
        precondition(readDNS()?["ServerAddresses"] as? [String] == assigned)
        print("PASS heartbeat expiry and reacquisition preserve TUN DNS")
        let external = ["192.0.2.8"]
        writeDNS(["ServerAddresses":external])
        let conflict = try network.restore()
        precondition(conflict && readDNS()?["ServerAddresses"] as? [String] == external)
        print("PASS full restore reports and preserves foreign DNS")
        writeDNS(nil)
    }
}
