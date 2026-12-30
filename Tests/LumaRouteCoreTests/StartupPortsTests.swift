import XCTest
import Darwin
@testable import LumaRouteCore

final class StartupPortsTests: XCTestCase {
    private func fixture(_ kind:String,ipv6:Bool = false) throws -> (Process,Int) {
        let task = Process(), output = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/env")
        task.arguments = ["python3","-u","-c","""
        import random,socket,sys,time
        v6 = sys.argv[2]=='6'
        udp = sys.argv[1]=='udp'
        s = socket.socket(socket.AF_INET6 if v6 else socket.AF_INET,socket.SOCK_DGRAM if udp else socket.SOCK_STREAM)
        if v6: s.setsockopt(socket.IPPROTO_IPV6,socket.IPV6_V6ONLY,1)
        # Choose an unused number outside the ephemeral range. The test
        # listener is loopback-only, even when checking wildcard bind conflicts.
        for port in random.sample(range(20000,33000),100):
            try:
                for family in (socket.AF_INET,socket.AF_INET6):
                    for proto in (socket.SOCK_STREAM,socket.SOCK_DGRAM):
                        with socket.socket(family,proto) as probe:
                            if family == socket.AF_INET6: probe.setsockopt(socket.IPPROTO_IPV6,socket.IPV6_V6ONLY,1)
                            probe.bind(('::' if family == socket.AF_INET6 else '0.0.0.0',port))
                s.bind(('::1' if v6 else '127.0.0.1',port))
                break
            except OSError:
                continue
        else:
            raise RuntimeError('No free port')
        if not udp: s.listen()
        print(s.getsockname()[1])
        time.sleep(60)
        """,kind,ipv6 ? "6":"4"]
        task.standardOutput = output
        try task.run()
        let reply = output.fileHandleForReading.availableData
        let port = try XCTUnwrap(Int(String(decoding:reply,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)))
        return (task,port)
    }
    private func only(_ task:Process) throws -> PortReclamation {
        let target = try XCTUnwrap(CoreProcessLease.identity(task.processIdentifier))
        return PortReclamation(fixture:target)
    }
    private func settings(_ port:Int) -> NetworkSettings {
        var settings = NetworkSettings()
        settings.mixedPort = port
        settings.controllerPort = port == 34171 ? 34172:34171
        return settings
    }
    private func exited(_ task:Process) -> Bool {
        // Foundation's waitUntilExit can enter an unbounded nested run loop
        // when the test task resumes on another cooperative executor thread.
        for _ in 0..<200 {
            if !task.isRunning { return true }
            usleep(5_000)
        }
        return !task.isRunning
    }
    private func stop(_ task:Process) {
        if task.isRunning,CoreProcessLease.info(task.processIdentifier)?.pbi_ppid == UInt32(getpid()) { task.terminate() }
        XCTAssertTrue(exited(task))
    }
    func testMixedPortFixtureSkipsUDPOnlyOccupants() throws {
        let (listener,port) = try fixture("udp")
        defer { stop(listener) }
        let available = try fixtureMixedPort(excluding:port)
        XCTAssertEqual(try fixtureMixedPort(excluding:34171,candidates:[port,34171,available]),available)
        XCTAssertTrue(listener.isRunning)
    }
    func testOnlyColdLaunchReclaimsAndNeverRekills() async throws {
        for (kind,v6) in [("tcp",false),("udp",false),("tcp",true),("udp",true)] {
            let (task,port) = try fixture(kind,ipv6:v6)
            defer { stop(task) }
            var network = settings(port)
            network.allowLAN = v6
            XCTAssertFalse(network.connectOnLaunch)
            do {
                _ = try await StartupPorts.prepare(network,reclaim:nil)
                XCTFail("reload silently took over the port")
            } catch { XCTAssertTrue(task.isRunning) }
            let removed = try await StartupPorts.prepare(network,reclaim:try only(task))
            guard removed else { XCTFail("listener survived \(kind) v6=\(v6)"); continue }
            guard exited(task) else { XCTFail("fixture did not exit"); continue }
            XCTAssertEqual(task.terminationStatus,SIGKILL)
            let repeated = try await StartupPorts.prepare(network,reclaim:nil)
            XCTAssertFalse(repeated)
        }
    }
    func testListenerExitAndReplacementDuringSnapshot() async throws {
        for rebind in [false,true] {
            let (original,port) = try fixture("tcp")
            let replacement = Process(), ready = Pipe()
            replacement.executableURL = URL(fileURLWithPath:"/usr/bin/env")
            replacement.arguments = ["python3","-u","-c","""
            import socket,sys,time
            s=socket.socket()
            s.bind(('127.0.0.1',int(sys.argv[1])))
            s.listen()
            print('ready')
            time.sleep(30)
            """,String(port)]
            replacement.standardOutput = ready
            defer {
                stop(original)
                if replacement.isRunning { stop(replacement) }
            }
            let identity = try XCTUnwrap(CoreProcessLease.identity(original.processIdentifier))
            let reclaim = PortReclamation(fixture:identity) { _ in
                original.terminate()
                for _ in 0..<200 where original.isRunning { usleep(5_000) }
                guard !original.isRunning else { throw CancellationError() }
                if rebind {
                    try replacement.run()
                    guard ready.fileHandleForReading.availableData == Data("ready\n".utf8) else { throw CancellationError() }
                }
            }
            do {
                let killed = try await StartupPorts.prepare(settings(port),reclaim:reclaim)
                XCTAssertFalse(killed)
                XCTAssertFalse(rebind)
            } catch is LumaError {
                XCTAssertTrue(rebind)
                XCTAssertTrue(replacement.isRunning)
                XCTAssertTrue(StartupPorts.listens(pid:replacement.processIdentifier,port:port))
            }
            XCTAssertEqual(original.terminationStatus,SIGTERM)
        }
    }
    func testWildcardBindConflictsWithLoopbackListener() async throws {
        let (task,port) = try fixture("tcp")
        defer { stop(task) }
        var config = settings(port)
        config.allowLAN = true
        let reclaimed = try await StartupPorts.prepare(config,reclaim:try only(task))
        XCTAssertTrue(reclaimed)
        XCTAssertTrue(exited(task))
    }
    func testNoSignalBeforeSnapshotOrToReusedPID() async throws {
        let (listener,port) = try fixture("tcp")
        defer { stop(listener) }
        var identity = try XCTUnwrap(CoreProcessLease.identity(listener.processIdentifier))
        let denied = PortReclamation(fixture:identity) { _ in throw CancellationError() }
        do {
            _ = try await StartupPorts.prepare(settings(port),reclaim:denied)
            XCTFail("snapshot failure ignored")
        } catch is CancellationError { XCTAssertTrue(listener.isRunning) }
        identity.startedMicroseconds &+= 1
        do {
            _ = try await StartupPorts.prepare(settings(port),reclaim:PortReclamation(fixture:identity))
            XCTFail("reused PID accepted")
        } catch { XCTAssertTrue(listener.isRunning) }
    }
    func testControllerAndConnectedClientSurvive() async throws {
        let (task,port) = try fixture("tcp")
        defer { stop(task) }
        var network = settings(port)
        swap(&network.mixedPort,&network.controllerPort)
        do {
            _ = try await StartupPorts.prepare(network,reclaim:try only(task))
            XCTFail("controller conflict ignored")
        } catch { XCTAssertTrue(task.isRunning) }
        let client = Process(), output = Pipe()
        client.executableURL = URL(fileURLWithPath:"/usr/bin/env")
        client.arguments = ["python3","-u","-c","import socket,time;s=socket.create_connection(('127.0.0.1',\(port)));print('ready');time.sleep(60)"]
        client.standardOutput = output
        try client.run()
        defer { stop(client) }
        XCTAssertFalse(output.fileHandleForReading.availableData.isEmpty)
        XCTAssertFalse(StartupPorts.listens(pid:client.processIdentifier,port:port))
        _ = try await StartupPorts.prepare(settings(port),reclaim:try only(task))
        XCTAssertTrue(client.isRunning)
    }
    func testBundledMihomoTakesTheRequestedPort() async throws {
        guard let binary = ProcessInfo.processInfo.environment["LUMAROUTE_SINGLE_GROUP_TEST_CORE"] else {
            throw XCTSkip("Requires bundled Mihomo")
        }
        let (listener,port) = try fixture("tcp")
        defer { stop(listener) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let runner = CoreRunner(binary:URL(fileURLWithPath:binary),home:folder,secret:UUID().uuidString)
        let network = settings(port)
        let (yaml,file) = try await runner.prepare(source:nil,settings:network,rules:[])
        try await runner.validate(file:file)
        try await runner.apply(yaml:yaml,settings:network,reclaim:try only(listener))
        let ownership = await runner.ownsListener(port)
        let stopped = await runner.stop()
        XCTAssertTrue(ownership)
        XCTAssertTrue(stopped)
        XCTAssertTrue(exited(listener))
    }
    func testIPv6ReplacementIsIndependent() throws {
        let (task,port) = try fixture("tcp",ipv6:true)
        defer { stop(task) }
        XCTAssertTrue(StartupPorts.listens(pid:task.processIdentifier,port:port,host:"::1"))
        XCTAssertFalse(StartupPorts.listens(pid:task.processIdentifier,port:port,host:"127.0.0.1"))
        var config:[String:Any] = ["HTTPEnable":1,"HTTPProxy":"127.0.0.1","HTTPPort":port,
                                   "SOCKSEnable":1,"SOCKSProxy":"::1","SOCKSPort":port]
        SystemNetwork.disableDisplacedProxy(&config,port:port) {
            StartupPorts.listens(pid:task.processIdentifier,port:port,host:$0)
        }
        XCTAssertEqual(config["HTTPEnable"] as? Int,0)
        XCTAssertEqual(config["SOCKSEnable"] as? Int,1)
    }
    func testOnlyDeadLocalEndpointsAreDisabled() {
        var config: [String:Any] = [
            "HTTPEnable":1,"HTTPProxy":"127.0.0.1","HTTPPort":7890,
            "HTTPSEnable":1,"HTTPSProxy":"proxy.example.org","HTTPSPort":7890,
            "SOCKSEnable":1,"SOCKSProxy":"localhost","SOCKSPort":7891
        ]
        SystemNetwork.disableDisplacedProxy(&config,port:7890)
        XCTAssertEqual(config["HTTPEnable"] as? Int,0)
        XCTAssertEqual(config["HTTPSEnable"] as? Int,1)
        XCTAssertEqual(config["SOCKSEnable"] as? Int,1)
    }
    func testProtectedIdentities() {
        XCTAssertNil(PortReclamation.local)
        var identity = CoreProcessLease.Identity(pid:999999,uid:0,startedSeconds:1,startedMicroseconds:0,executable:"/tmp/verge-mihomo")
        XCTAssertFalse(StartupPorts.allowed(identity,uid:501))
        identity.uid = 502
        XCTAssertFalse(StartupPorts.allowed(identity,uid:501))
        identity.uid = 501
        for path in ["/System/Library/daemon","/Applications/LumaRoute.app/Contents/Resources/mihomo","/usr/libexec/configd"] {
            identity.executable = path
            XCTAssertFalse(StartupPorts.allowed(identity,uid:501))
        }
    }
}
