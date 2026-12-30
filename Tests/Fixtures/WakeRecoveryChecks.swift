import Foundation
import LumaRouteCore

extension RuntimeStabilityCheck {
    @MainActor static func checkWakeRecovery(root:URL,database:AppDatabase,secret:String) async throws {
        // Keep the real loopback controller and the caller's core alive. Only the
        // helper (including the OS proxy write) is simulated in these checks.
        enum Scenario:String,CaseIterable {
            case healthy, lost, offline, cancel, late, pending, retry, exit, tun, off, conflict
            case onlineChange, exhausted, releaseRetry, exitCancel, exitBusy, unknown
            case awaitPath, lateDual, exitLate, exitConflict, newRoute, editPort, recheck, resync, uninstall
            var exited:Bool { [.exit,.exitCancel,.exitBusy,.exitLate,.exitConflict,.editPort].contains(self) }
            var usesTunnel:Bool { [.lost,.exit,.tun,.lateDual,.conflict,.exitConflict].contains(self) }
        }
        for scenario in Scenario.allCases {
            let app = AppStore()
            let dir = root.appendingPathComponent("wake-"+scenario.rawValue)
            let storage = try LocalStore(root:dir)
            app.store = storage
            app.database = database
            app.database.settings.connectOnLaunch = false
            app.database.settings.systemProxy = ![.tun,.off,.exitConflict].contains(scenario)
            app.database.settings.tun = scenario.usesTunnel
            app.secret = secret
            app.coreUpdates = try CoreUpdates(root:dir.appendingPathComponent("cores"),bundled:CoreRunner.bundledBinary())
            app.runner = CoreRunner(binary:try app.coreUpdates.currentBinary(),home:dir.appendingPathComponent("runtime"),secret:secret)
            try storage.save(app.database)
            app.coreReady = true; app.helperActive = true; app.lifecycle.coldStartPending = false
            let helper = app.helper
            helper.status = .enabled; helper.networkSetup = .ready
            func route(_ up:Bool) -> NetworkRouteSnapshot {
                .init(satisfied:up,primaryInterface:up ? "en0":nil,gateways:[])
            }
            app.network.lastRouteSnapshot = route(true)
            if scenario != .onlineChange { app.prepareForSleep() }
            helper.exclusiveProxyActive = scenario == .healthy
            let exited = scenario.exited
            helper.running = !exited
            helper.startGrantsProxy = scenario != .exitBusy
            helper.ownershipLost = scenario == .conflict
            helper.conflictOnStop = scenario == .exitConflict
            helper.proxyPending = scenario == .pending
            helper.proxyFailures = scenario == .retry ? 1:0
            if scenario == .exhausted { helper.proxyFailures = 3 }
            if scenario == .newRoute || scenario == .recheck {
                helper.proxyFailures = 3
                helper.onProxyEnable = { [weak app] in
                    guard let app,app.helper.proxyFailures == 1 else { return }
                    if scenario == .recheck { await app.recheck() }
                    else { await app.resumeAfterNetworkChange(resetConnections:true) }
                }
            }
            if scenario == .unknown {
                let (fd,port) = try socketPort()
                close(fd)
                app.database.settings.controllerPort = port
                helper.statusUnavailable = true
            }
            if [.late,.releaseRetry,.lateDual].contains(scenario) {
                helper.denyRelease = scenario == .releaseRetry
                helper.onProxyEnable = { [weak app] in app?.toggleConnection() }
            }
            if scenario == .lateDual || scenario == .exitLate {
                app.store = try LocalStore(root:dir,readOnly:true)
                if scenario == .exitLate { helper.onStart = { [weak app] in app?.toggleConnection() } }
            }
            let offline = exited || [.offline,.cancel,.resync,.uninstall].contains(scenario)
            if scenario == .awaitPath {
                await app.resumeAfterNetworkChange(resetConnections:true)
                expect(!helper.calls.contains("system-proxy"),"wake: stale pre-sleep path cannot authorize a write")
            }
            app.network.lastRouteSnapshot = route(!offline)
            await app.resumeAfterNetworkChange(resetConnections:true)
            if offline || scenario == .pending {
                expect(!helper.calls.contains("system-proxy") && !helper.calls.contains("start"),
                       "wake: wait for route and confirmed release (\(scenario))")
                expect(!app.connected && app.canPause && app.recoveryStatus != nil,"wake: pending is cancellable and not connected (\(scenario))")
                if scenario == .uninstall {
                    app.uninstallService()
                    await app.operation?.value
                    expect(!app.recoveringTakeover && app.proxyRecovery == nil && !app.database.settings.systemProxy,
                           "wake: uninstall cancels pending recovery")
                    await app.shutdown()
                    continue
                }
                if scenario == .resync {
                    app.busy = true
                    try await app.authorizeService(networkReady:true)
                    app.busy = false
                    expect(app.coreReady && app.recoveringTakeover && !helper.exclusiveProxyActive &&
                           helper.requests.last(where:{ $0.action == "start" })?.settings?.systemProxy == false,
                           "wake: service resync starts without bypassing the lease retry")
                    app.store = try LocalStore(root:dir,readOnly:true)
                    app.setNetwork(tun:true)
                    await app.operation?.value
                    let changes = helper.requests.filter { $0.action == "apply" }
                    expect(changes.map { $0.settings?.tun } == [true,false] &&
                           changes.allSatisfy { $0.settings?.systemProxy == false } &&
                           app.coreReady && !app.database.settings.tun && app.recoveringTakeover,
                           "wake: failed TUN save replays the previous configuration without proxy")
                    app.store = storage
                }
                if scenario == .editPort {
                    for _ in 0..<3 {
                        if app.recovery.begin(now:.distantFuture) != nil {
                            _ = app.recovery.recordFailure(now:Date())
                            app.recovery.end()
                        }
                    }
                    var preference = app.database.settings
                    preference.connectOnLaunch.toggle()
                    try await app.saveSettings(preference)
                    expect(app.recovery.exhausted,"wake: changing launch preference does not renew restart attempts")
                    var corrected = app.database.settings
                    corrected.mixedPort = corrected.mixedPort == 32102 ? 32103 : 32102
                    try await app.saveSettings(corrected)
                    expect(!helper.calls.contains("start"),"wake: port correction waits for route")
                }
                if scenario == .cancel || scenario == .exitCancel {
                    app.toggleConnection()
                    await app.operation?.value
                }
                app.prepareForSleep()
                helper.proxyPending = false
                app.network.lastRouteSnapshot = route(true)
                await app.resumeAfterNetworkChange(resetConnections:true)
            }
            await app.operation?.value
            if scenario == .retry {
                await app.refresh()
                expect(helper.calls.filter { $0 == "system-proxy" }.count == 1,"wake: throttle transient errors")
                await app.refresh(now:Date().addingTimeInterval(8))
            }
            if scenario == .newRoute || scenario == .recheck {
                for delay in [5.0,15] { await app.refresh(now:Date().addingTimeInterval(delay)) }
                try await waitFor("wake: third failure cannot override a queued retry (\(scenario))") {
                    !app.busy && app.connected && helper.exclusiveProxyActive
                }
            }
            if scenario == .exhausted {
                for delay in [5.0,15,60] { await app.refresh(now:Date().addingTimeInterval(delay)) }
                expect(helper.calls.filter { $0 == "system-proxy" }.count == 3 && app.phase == .recoveryFailed,
                       "wake: stop after three failed attempts")
                do {
                    try await app.waitForSubscriptionCommit()
                    expect(false,"wake: background subscription must defer during recovery")
                } catch is CancellationError { expect(true,"wake: automatic subscription defers during recovery") }
                app.busy = true
                try await app.management.replace([],on:app)
                expect(helper.requests.last(where:{ $0.action == "apply-routing" })?.settings?.systemProxy == false &&
                       app.database.settings.systemProxy && app.proxyRecovery?.exhausted == true,
                       "wake: expiring session rules use actual lease state and preserve user intent")
                try await app.applyConfiguration(.init(settings:app.database.settings))
                app.busy = false
                expect(!helper.requests.contains { $0.action == "apply" && $0.settings?.systemProxy == true },
                       "wake: background configuration cannot bypass exhausted lease budget")
                await app.resumeAfterNetworkChange(resetConnections:true)
            }
            if scenario == .releaseRetry {
                expect(app.monitor.pendingProxyRelease && !app.database.settings.systemProxy,"wake: pause survives a lost release reply")
                helper.denyRelease = false
                await app.refresh()
                // A post-busy resume can already own the refresh. Wait for
                // the release acknowledgement, not just a queued observation.
                try await waitFor("wake: release acknowledged after retry") {
                    !app.monitor.pendingProxyRelease && helper.calls.filter { $0 == "release-proxy" }.count >= 2
                }
            }
            if scenario == .unknown {
                for _ in 0..<4 { await app.refresh() }
                expect(app.coreReady && !helper.calls.contains("stop") && !helper.calls.contains("start"),
                       "wake: unreachable helper and controller cannot prove process exit")
                helper.statusUnavailable = false
                app.database.settings.controllerPort = database.settings.controllerPort
                await app.refresh()
            }
            if scenario == .exitBusy {
                try await waitFor("wake: lock failure on restart retries only proxy") {
                    !app.busy && helper.exclusiveProxyActive
                }
            }
            if scenario == .resync {
                try await waitFor("wake: post-rollback refresh completes after service resync") {
                    !app.busy && app.connected && helper.exclusiveProxyActive
                }
            }
            let saved = try storage.load().settings
            let enables = helper.requests.filter { $0.systemProxyEnabled == true }.count
            switch scenario {
            case .off,.tun,.healthy:
                expect(enables == 0 && saved.systemProxy == (scenario == .healthy) && saved.tun == (scenario == .tun),"wake: unchanged \(scenario)")
            case .cancel,.late,.releaseRetry:
                expect(!saved.systemProxy && !helper.exclusiveProxyActive && enables == (scenario == .cancel ? 0:1),
                       "wake: user cancellation wins (\(scenario))")
            case .lateDual,.exitLate:
                expect(!app.database.settings.systemProxy && !app.database.settings.tun &&
                       !helper.exclusiveProxyActive && app.proxyRecovery == nil && app.error != nil,
                       "wake: late takeover revoked even if pause cannot be saved (\(scenario))")
            case .editPort:
                expect(saved.mixedPort != database.settings.mixedPort &&
                       helper.requests.last(where:{ $0.action == "start" })?.settings?.mixedPort == saved.mixedPort,
                       "wake: stopped core accepts a corrected port")
            case .exitConflict:
                expect(!saved.systemProxy && !saved.tun && !helper.calls.contains("start") && app.recovery.reason == .interrupted,
                       "wake: conflict found during stop prevents TUN reacquisition")
            case .conflict:
                expect(!saved.systemProxy && !saved.tun && enables == 0 && helper.calls.contains("stop"),"wake: explicit ownership conflict stays off")
            case .exitCancel,.exitBusy:
                let starts = helper.requests.filter { $0.action == "start" }
                expect(starts.count == 1 && starts.first?.settings?.systemProxy == (scenario == .exitBusy) &&
                       saved.systemProxy == (scenario == .exitBusy) && enables == (scenario == .exitBusy ? 1:0),
                       "wake: restart respects latest intent (\(scenario))")
            case .resync:
                expect(app.connected && helper.exclusiveProxyActive && saved.systemProxy && enables == 1,
                       "wake: service resync keeps the requested proxy")
            case .exhausted,.newRoute,.recheck:
                expect(enables == 4 && app.connected && helper.exclusiveProxyActive,"wake: new route renews retry budget")
            case .exit:
                let starts = helper.requests.filter { $0.action == "start" }
                expect(starts.count == 1 && starts.first?.coldStart != true && starts.first?.settings?.tun == true &&
                       starts.first?.settings?.systemProxy == true && saved.tun && saved.systemProxy,"wake: confirmed exit restores takeover without port reclamation")
            default:
                expect(saved.systemProxy && !saved.connectOnLaunch && saved.tun == (scenario == .lost) &&
                       app.coreReady && app.error == nil && helper.exclusiveProxyActive && enables == (scenario == .retry ? 2:1) &&
                       !helper.calls.contains(where:{ ["start","apply","stop"].contains($0) }),"wake: restore only the lost proxy (\(scenario))")
            }
            await app.shutdown()
        }
    }
}
