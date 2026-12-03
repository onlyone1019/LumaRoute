import Foundation
import LumaRouteCore

// Test doubles replace process and network effects while the production
// HelperController handles requests and recovery.
actor CoreRunner {
    let secret: String
    let home: URL
    var running = false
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
    func start(yaml: String,settings: NetworkSettings) throws {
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
    func updateGeoData(rollback: Bool) {}
    static func recoverAbandonedProcess(binary: URL,home: URL) async throws {}
}

final class SystemNetwork {
    var applyCount = 0
    var restoreCount = 0
    var ownsSettings = true
    var failApply = false
    var failRestoreOnce = false
    init(journal: URL) {}
    func verifyOwnership() throws { if !ownsSettings { throw NetworkOwnershipError.lost } }
    func apply(settings: NetworkSettings) throws {
        applyCount += 1
        if failApply { throw LumaError.message("fixture network apply failed") }
    }
    func applySystemProxy(settings: NetworkSettings) throws { try apply(settings:settings) }
    func restore() throws {
        restoreCount += 1
        if failRestoreOnce {
            failRestoreOnce = false
            throw LumaError.message("fixture restore temporary failure")
        }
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
        print("helper apply recovery suite passed: 12 scenarios")
    }
}
