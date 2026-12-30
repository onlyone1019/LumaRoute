import Foundation
import LumaRouteCore

// Test doubles replace process and network effects while the production
// HelperController handles requests and recovery.
actor CoreRunner {
    let secret: String
    let home: URL
    var running = false
    var unexpectedExit:Bool { !running }
    var stopCount = 0
    var failure: String?
    private var routingEntered = false
    private var routingEnterWaiter: CheckedContinuation<Void,Never>?
    private var routingRelease: CheckedContinuation<Void,Never>?
    init(binary: URL,home: URL,secret: String,geoPolicy: URL? = nil) { self.home = home; self.secret = secret }
    func setFailure(_ value: String) { failure = value }
    func waitUntilRoutingEntered() async {
        if routingEntered { return }
        await withCheckedContinuation { routingEnterWaiter = $0 }
    }
    func releaseRouting() {
        routingRelease?.resume(); routingRelease = nil
    }
    func prepare(source: String?,settings: NetworkSettings,rules: [CustomRule],strategies: [GroupStrategy],ruleSubscriptions: [RuleSubscriptionSnapshot],selections: [GroupSelection] = []) throws -> (String,URL) {
        try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true)
        let yaml = try ConfigComposer.compose(source:source,settings:settings,rules:rules,secret:secret,selections:selections)
        let file = home.appendingPathComponent("candidate.yaml")
        try yaml.write(to:file,atomically:true,encoding:.utf8)
        return (yaml,file)
    }
    func validate(file: URL) {}
    func ownsListener(_ port:Int) -> Bool { running && failure != "foreign-listener" }
    func start(yaml: String,settings: NetworkSettings,reclaim:PortReclamation? = nil) throws {
        if failure == "restart-request" { throw CoreApplyError(recovery:.rolledBack,original:LumaError.message("fixture start failure")) }
        running = true
    }
    func apply(yaml: String,settings: NetworkSettings) throws {
        if failure == "network-fails" { return }
        if failure == "ordinary" { throw LumaError.message("fixture unexpected error") }
        if failure == "unchanged" { throw CoreApplyError(recovery:.unchanged,original:LumaError.message("fixture preflight aborted")) }
        throw CoreApplyError(recovery:failure == "unknown" ? .stateUnknown:.rolledBack,original:LumaError.message("fixture candidate rejected"))
    }
    func stop() -> Bool { stopCount += 1; running = false; return true }
    func updateRouting(source: String?,settings: NetworkSettings,rules: [CustomRule],strategies: [GroupStrategy],ruleSubscriptions: [RuleSubscriptionSnapshot]) async throws {
        if failure == "routing-unchanged" { throw CoreApplyError(recovery:.unchanged,original:LumaError.message("fixture routing preflight aborted")) }
        if failure == "routing-unknown" { throw CoreApplyError(recovery:.stateUnknown,original:LumaError.message("fixture routing rollback failed")) }
        if failure == "routing-late-success" {
            routingEntered = true
            routingEnterWaiter?.resume(); routingEnterWaiter = nil
            await withCheckedContinuation { routingRelease = $0 }
        }
    }
    func updateGeoData(rollback: Bool) async throws {
        routingEntered = true
        routingEnterWaiter?.resume(); routingEnterWaiter = nil
        try await Task.sleep(for:.seconds(15))
    }
    static func recoverAbandonedProcess(binary: URL,home: URL) async throws {}
}

typealias SystemNetwork = ManagedNetwork
final class ManagedNetwork {
    static func snapshot(_ journal:URL,port:Int) throws {}
    var exclusive = true
    func heartbeat() throws {}
    func recoverProxy() throws { exclusive = false }
    var applyCount = 0
    var restoreCount = 0
    var ownsSettings = true
    var failApply = false
    var failRestoreOnce = false
    init(journal: URL) throws {
        if FileManager.default.fileExists(atPath:journal.path) {
            throw LumaError.message("fixture corrupt journal")
        }
    }
    func verifyOwnership() throws { if !ownsSettings { throw NetworkOwnershipError.lost } }
    func apply(settings: NetworkSettings) throws {
        applyCount += 1
        if failApply { throw LumaError.message("fixture network apply failed") }
    }
    func applySystemProxy(settings: NetworkSettings) throws {
        try apply(settings:settings)
        exclusive = settings.systemProxy
    }
    @discardableResult func restore() throws -> Bool {
        let conflict = !ownsSettings
        ownsSettings = true
        restoreCount += 1
        if failRestoreOnce {
            failRestoreOnce = false
            throw LumaError.message("fixture restore temporary failure")
        }
        return conflict
    }
}

@main struct ApplyRecoveryCheck {
    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data(("FAIL "+message+"\n").utf8)); exit(1)
    }
    static func main() async {
        do { try await run() } catch { fail(error.localizedDescription) }
    }
    static func run() async throws {
        let root = URL(fileURLWithPath:CommandLine.arguments[1]),uid = getuid()
        let secret = String(repeating:"x",count:40)
        var previous = NetworkSettings(); previous.tun = true; previous.systemProxy = true
        for fault in ["unchanged","recovered","routing-unchanged","routing-unknown","unknown","ordinary","stopped","ownership-lost","network-fails","restart-request"] {
            let app = root.appendingPathComponent("fixture.app")
            #if HELPER_RECOVERY_TEST
            let controller = HelperController(app:app,usersDirectory:root.appendingPathComponent("service/users"))
            #else
            let controller = HelperController(app:app)
            #endif
            await controller.prepareHealthOnly()
            _ = try await controller.execute(HelperRequest(action:"start",settings:previous,secret:secret),uid:uid)
            guard let original = await controller.runners[uid],let network = await controller.networks[uid] else { fail("fixture not started") }
            await original.setFailure(fault)
            if fault == "stopped" { _ = await original.stop() }
            if fault == "ownership-lost" { network.ownsSettings = false }
            if fault == "network-fails" { network.failApply = true }
            let status = try await controller.execute(HelperRequest(action:"status"),uid:uid)
            guard status.success,status.networkOwnershipLost == (fault == "ownership-lost") else {
                fail("status did not distinguish ownership loss: "+fault)
            }
            let stops = await original.stopCount,applies = network.applyCount
            var next = previous; next.mode = .global; next.systemProxy = false
            var failed = false
            do {
                if fault.hasPrefix("routing-") {
                    _ = try await controller.execute(HelperRequest(action:"apply-routing",settings:previous,secret:secret),uid:uid)
                } else {
                    _ = try await controller.execute(HelperRequest(action:fault == "restart-request" ? "start":"apply",settings:next,secret:secret),uid:uid)
                }
            } catch { failed = true }
            guard failed else { fail("candidate unexpectedly accepted: "+fault) }
            let retained = await controller.runners[uid],settings = await controller.appliedSettings[uid],owner = await controller.networkOwner
            let stopCount = await original.stopCount,running = await original.running
            if ["unchanged","recovered","routing-unchanged"].contains(fault) {
                guard retained === original,settings == previous,owner == uid,running,
                      stopCount == stops,network.restoreCount == 0,network.applyCount == applies else {
                    fail("verified rollback/unchanged tore down or changed network takeover: "+fault)
                }
                print("PASS preserved runner, TUN, proxy settings and network ownership for "+fault)
            } else {
                guard retained == nil,settings == nil,owner == nil,!running,
                      stopCount > stops,network.restoreCount > 0 else { fail("unsafe takeover retained: "+fault) }
                print("PASS cleanup retained for "+fault)
            }
            try await controller.stop(uid:uid)
        }
        // Scenario 11: client times out and disconnects while apply-routing is in flight, then Helper finishes late successfully.
        do {
            let app = root.appendingPathComponent("fixture.app")
            #if HELPER_RECOVERY_TEST
            let controller = HelperController(app:app,usersDirectory:root.appendingPathComponent("service/users"))
            #else
            let controller = HelperController(app:app)
            #endif
            await controller.prepareHealthOnly()
            _ = try await controller.execute(HelperRequest(action:"start",settings:previous,secret:secret),uid:uid)
            guard let original = await controller.runners[uid],let network = await controller.networks[uid] else { fail("late-success fixture not started") }
            await original.setFailure("routing-late-success")
            let stops = await original.stopCount
            let inflight = Task {
                try await controller.execute(HelperRequest(action:"apply-routing",settings:previous,secret:secret),uid:uid)
            }
            await original.waitUntilRoutingEntered()
            var busyRejected = false
            do { _ = try await controller.execute(HelperRequest(action:"status"),uid:uid) } catch { busyRejected = true }
            guard busyRejected else { fail("concurrent status during apply-routing should report busy") }
            await controller.clientDisconnected(uid:uid)
            guard network.restoreCount > 0 else { fail("in-flight operation delayed network release") }
            await original.releaseRouting()
            var lateFailed = false
            do { _ = try await inflight.value } catch { lateFailed = true }
            guard lateFailed else { fail("late-succeeding apply-routing after client disconnect must not succeed") }
            let retained = await controller.runners[uid],settings = await controller.appliedSettings[uid],owner = await controller.networkOwner
            let stopCount = await original.stopCount,running = await original.running
            let afterStatus = try await controller.execute(HelperRequest(action:"status"),uid:uid)
            guard retained == nil,settings == nil,owner == nil,!running,
                  stopCount > stops,network.restoreCount > 0,!afterStatus.running else {
                fail("late-succeeding apply-routing left candidate core running after disconnect")
            }
            print("PASS late-succeeding apply-routing torn down on client disconnect")
        }
        // Scenario 12: failed stop keeps pendingRestores owned until a retried stop succeeds.
        do {
            let app = root.appendingPathComponent("fixture.app")
            #if HELPER_RECOVERY_TEST
            let controller = HelperController(app:app,usersDirectory:root.appendingPathComponent("service/users"))
            #else
            let controller = HelperController(app:app)
            #endif
            await controller.prepareHealthOnly()
            _ = try await controller.execute(HelperRequest(action:"start",settings:previous,secret:secret),uid:uid)
            guard let network = await controller.networks[uid] else { fail("stop-retry fixture not started") }
            network.failRestoreOnce = true
            var firstStopFailed = false
            do { _ = try await controller.execute(HelperRequest(action:"stop"),uid:uid) } catch { firstStopFailed = true }
            guard firstStopFailed,await controller.networkOwner == uid else { fail("first stop failure should keep network ownership for retry") }
            _ = try await controller.execute(HelperRequest(action:"stop"),uid:uid)
            guard await controller.networkOwner == nil,await controller.runners[uid] == nil else {
                fail("retried stop did not clear network ownership")
            }
            print("PASS retried stop clears pending restore ownership after initial stop failure")
        }
        #if HELPER_RECOVERY_TEST
        do {
            let controller = HelperController(app:root.appendingPathComponent("fixture.app"),usersDirectory:root.appendingPathComponent("service/users"))
            await controller.prepareHealthOnly()
            let session = UUID()
            var tun = previous
            tun.systemProxy = false
            var start = HelperRequest(action:"start",settings:tun,secret:secret)
            start.clientSession = session
            _ = try await controller.execute(start,uid:uid)
            guard let network = await controller.networks[uid],let original = await controller.runners[uid] else { fail("TUN fixture not started") }
            network.failApply = true
            var enable = HelperRequest(action:"system-proxy",systemProxyEnabled:true)
            enable.clientSession = session
            var rejected = false
            do { _ = try await controller.execute(enable,uid:uid) } catch { rejected = true }
            await controller.clientDisconnected(uid:uid,session:UUID())
            let state = try await controller.execute(HelperRequest(action:"status"),uid:uid)
            guard rejected,state.supportsProxyLease == true,state.exclusiveProxyActive == false,
                  await original.running,await controller.appliedSettings[uid] == tun,
                  await controller.networkOwner == uid else { fail("denied proxy interfered with TUN") }
            await controller.clientDisconnected(uid:uid,session:session)
            guard !(await original.running) else { fail("verified client disconnect left core running") }
            print("PASS denied lease preserves TUN and ignores stale XPC disconnect")
        }
        do {
            let controller = HelperController(app:root.appendingPathComponent("fixture.app"),usersDirectory:root.appendingPathComponent("service/users"))
            await controller.prepareHealthOnly()
            var tun = previous
            tun.systemProxy = false
            var delayed = HelperRequest(action:"start",settings:tun,secret:secret)
            let session = UUID()
            delayed.clientSession = session
            await controller.clientDisconnected(uid:uid,session:session)
            do {
                _ = try await controller.execute(delayed,uid:uid,connected:{ false })
                fail("late start from invalidated session accepted")
            } catch is CancellationError {}
            guard await controller.runners[uid] == nil else { fail("late TUN started") }
            print("PASS disconnect before first request prevents late TUN startup")
        }
        do {
            let controller = HelperController(app:root.appendingPathComponent("fixture.app"),usersDirectory:root.appendingPathComponent("service/users"))
            await controller.prepareHealthOnly()
            _ = try await controller.execute(HelperRequest(action:"start",settings:previous,secret:secret),uid:uid)
            guard let runner = await controller.runners[uid],let network = await controller.networks[uid] else { fail("missing busy fixture") }
            await runner.setFailure("routing-late-success")
            let op = Task { try await controller.execute(HelperRequest(action:"apply-routing",settings:previous,secret:secret),uid:uid) }
            await runner.waitUntilRoutingEntered()
            _ = await runner.stop()
            await controller.watchdog()
            guard network.restoreCount > 0 else { fail("core crash kept proxy locked during busy operation") }
            await runner.releaseRouting()
            do { _ = try await op.value; fail("late operation accepted after crash") } catch {}
            print("PASS busy operation does not mask core crash")
        }
        do {
            let users = root.appendingPathComponent("service/users")
            let directory = users.appendingPathComponent(String(uid))
            let journal = directory.appendingPathComponent("network-journal.plist")
            let controller = HelperController(app:root.appendingPathComponent("fixture.app"),usersDirectory:users)
            try Data("invalid".utf8).write(to:journal)
            await controller.recoverStartup()
            await controller.watchdog()
            guard await controller.pendingRestores.contains(uid),await controller.networkOwner == uid else {
                fail("missing recovery instance discarded a pending journal")
            }
            try FileManager.default.removeItem(at:journal)
            await controller.watchdog()
            guard await controller.pendingRestores.isEmpty,await controller.networks[uid]?.restoreCount == 1 else {
                fail("journal retry never reached restored network")
            }
            print("PASS corrupt journal remains pending until recovery instance rebuilt")
        }
        do {
            let controller = HelperController(app:root.appendingPathComponent("fixture.app"),usersDirectory:root.appendingPathComponent("service/users"))
            await controller.prepareHealthOnly()
            var tun = previous
            tun.systemProxy = false
            _ = try await controller.execute(HelperRequest(action:"start",settings:tun,secret:secret),uid:uid)
            guard let runner = await controller.runners[uid],let network = await controller.networks[uid] else { fail("missing GEO fixture") }
            let op = Task { try await controller.execute(HelperRequest(action:"geo-update"),uid:uid) }
            await runner.waitUntilRoutingEntered()
            let before = ProcessInfo.processInfo.systemUptime
            await controller.clientDisconnected(uid:uid)
            guard network.restoreCount > 0 else { fail("TUN DNS still configured after GUI death") }
            do { _ = try await op.value; fail("GEO restarted after disconnect") } catch {}
            guard ProcessInfo.processInfo.systemUptime-before < 3,!(await runner.running) else {
                fail("GEO cancellation failed to release TUN promptly")
            }
            print("PASS GUI death cancels GEO download and releases TUN without proxy")
        }
        do {
            let controller = HelperController(app:root.appendingPathComponent("fixture.app"),usersDirectory:root.appendingPathComponent("service/users"))
            await controller.prepareHealthOnly()
            let start = HelperRequest(action:"start",settings:previous,secret:secret)
            _ = try await controller.execute(start,uid:uid)
            guard let runner = await controller.runners[uid],let network = await controller.networks[uid] else { fail("missing shutdown fixture") }
            let restores = network.restoreCount
            await controller.shutdown()
            guard network.restoreCount > restores,!(await runner.running),
                  await controller.networkOwner == nil,await controller.pendingRestores.isEmpty else {
                fail("shutdown returned before network and core cleanup")
            }
            do { _ = try await controller.execute(start,uid:uid); fail("restart accepted after shutdown") } catch {}
            print("PASS helper shutdown restores network, stops core and rejects restart")
        }
        do {
            let controller = HelperController(app:root.appendingPathComponent("fixture.app"),usersDirectory:root.appendingPathComponent("service/users"))
            await controller.prepareHealthOnly()
            _ = try await controller.execute(HelperRequest(action:"start",settings:previous,secret:secret),uid:uid)
            guard let runner = await controller.runners[uid],let network = await controller.networks[uid] else { fail("missing routing fixture") }
            let routing = HelperRequest(action:"apply-routing",settings:previous,secret:secret)
            let applies = network.applyCount, restores = network.restoreCount, stops = await runner.stopCount
            let active = try await controller.execute(routing,uid:uid)
            guard active.running,active.exclusiveProxyActive == true else { fail("routing reply omitted active lease") }
            await runner.setFailure("routing-late-success")
            let pending = Task { try await controller.execute(routing,uid:uid) }
            await runner.waitUntilRoutingEntered()
            network.exclusive = false
            await runner.releaseRouting()
            let lost = try await pending.value
            guard lost.running,lost.exclusiveProxyActive == false else { fail("routing reply missed lease loss during reload") }
            guard network.applyCount == applies,network.restoreCount == restores,await runner.stopCount == stops else {
                fail("routing status changed network or stopped core")
            }
            print("PASS routing reports live lease state after reload without reapplying network settings")
            let status = try await controller.execute(HelperRequest(action:"status"),uid:uid)
            guard status.confirmedProxyRelease else { fail("lost lease still pending") }
            await runner.setFailure("none")
            var effective = previous
            effective.systemProxy = false
            let update = try await controller.execute(HelperRequest(action:"apply-routing",settings:effective,secret:secret),uid:uid)
            guard update.running,update.exclusiveProxyActive == false,network.applyCount == applies,
                  await controller.appliedSettings[uid] == effective else { fail("routing during lease loss") }
            print("PASS TUN routing reload succeeds during lease recovery without acquiring the proxy")
            let reacquire = HelperRequest(action:"system-proxy",systemProxyEnabled:true)
            await runner.setFailure("foreign-listener")
            do {
                _ = try await controller.execute(reacquire,uid:uid)
                fail("foreign listener accepted")
            } catch {}
            guard network.applyCount == applies,await runner.stopCount == stops else { fail("foreign listener changed takeover or core") }
            await runner.setFailure("none")
            let restored = try await controller.execute(reacquire,uid:uid)
            guard restored.running,restored.exclusiveProxyActive == true,await controller.runners[uid] === runner,
                  await runner.stopCount == stops,await controller.appliedSettings[uid] == previous else {
                fail("proxy lease restoration replaced the runner or TUN")
            }
            print("PASS only the existing core's listener can regain the proxy lease, TUN survives")
        }
        do {
            let controller = HelperController(app:root.appendingPathComponent("fixture.app"),usersDirectory:root.appendingPathComponent("service/users"))
            await controller.prepareHealthOnly()
            let start = HelperRequest(action:"start",settings:previous,secret:secret)
            _ = try await controller.execute(start,uid:uid)
            guard let runner = await controller.runners[uid],let network = await controller.networks[uid] else { fail("missing watchdog fixture") }
            network.ownsSettings = false
            _ = await runner.stop()
            await controller.watchdog()
            let status = try await controller.execute(HelperRequest(action:"status"),uid:uid)
            guard !status.running,status.networkOwnershipLost == true else { fail("watchdog erased DNS conflict") }
            _ = try await controller.execute(start,uid:uid)
            let next = try await controller.execute(HelperRequest(action:"status"),uid:uid)
            guard next.networkOwnershipLost != true else { fail("stale conflict after new start") }
            print("PASS watchdog reports DNS conflict after restoring a terminated core")
        }
        print("helper apply recovery suite passed: 22 scenarios")
        #endif
    }
}
