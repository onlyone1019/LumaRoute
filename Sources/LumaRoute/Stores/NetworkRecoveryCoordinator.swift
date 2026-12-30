import Foundation
import ServiceManagement
import Network
import LumaRouteCore

@MainActor
final class NetworkRecoveryCoordinator {
    var pendingRecheck = false
    var deferredPause: RuntimeCoordinator.TakeoverRequest?
    var retrySnapshot: ConfigurationRequest?
    private var nextSubscriptionScan = Date.distantPast
    private var nextCleanup = Date.distantPast
    var sleeping = false
    var sleepCycle = 0
    var lastConnectionResetUptime = -TimeInterval.infinity
    var pathMonitor: NWPathMonitor?
    var lastPathFingerprint: String?
    var lastRouteSnapshot: NetworkRouteSnapshot?
    var routeReady: Bool { lastRouteSnapshot?.satisfied == true && !sleeping }
    var networkChangeTask: Task<Void,Never>?
    var postBusyResumeTask: Task<Void,Never>?
    var connectionResetTask: Task<Bool,Never>?
    var pendingNetworkReset = false
    var pendingPostBusyNetworkResume = false
    var pendingPostBusyConnectionReset = false

    func startRuntimeObservation(_ app: AppStore) {
        if app.network.pathMonitor == nil {
            let cycle = sleepCycle
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak app] path in
                Task { @MainActor in
                    guard let app,!app.shuttingDown,!app.network.sleeping,app.network.sleepCycle == cycle else { return }
                    let fingerprint = [String(describing:path.status),path.availableInterfaces.map(\.name).joined(separator:","),String(describing:path.gateways),String(path.supportsDNS),String(path.supportsIPv4),String(path.supportsIPv6)].joined(separator:"|")
                    let primary = NetworkRouteSnapshot.primaryPhysicalInterface(from:path.availableInterfaces.map { NetworkInterfaceDescriptor(name:$0.name,kind:$0.type == .wiredEthernet ? .wiredEthernet : $0.type == .wifi ? .wifi : $0.type == .cellular ? .cellular : $0.type == .loopback ? .loopback : .other) })
                    let route = NetworkRouteSnapshot(satisfied:path.status == .satisfied,primaryInterface:primary?.name,primaryKind:primary?.kind,gateways:path.gateways.map { String(describing:$0) }.sorted())
                    let previous = app.network.lastPathFingerprint,previousRoute = app.network.lastRouteSnapshot
                    app.network.lastPathFingerprint = fingerprint; app.network.lastRouteSnapshot = route
                    let decision = NetworkRouteSnapshot.shouldScheduleRecovery(previousFingerprint:previous,currentFingerprint:fingerprint,previousRoute:previousRoute,currentRoute:route)
                    if decision.schedule || !route.satisfied { app.serviceChecks.invalidate() }
                    if decision.schedule {
                        app.network.pendingNetworkReset = app.network.pendingNetworkReset || decision.resetConnections; app.network.networkChangeTask?.cancel()
                        app.network.networkChangeTask = Task { [weak app] in
                            try? await Task.sleep(for:.milliseconds(600))
                            guard !Task.isCancelled,let app,!app.network.sleeping else { return }
                            app.network.networkChangeTask = nil
                            let shouldReset = app.network.pendingNetworkReset; app.network.pendingNetworkReset = false
                            await app.resumeAfterNetworkChange(resetConnections:shouldReset)
                        }
                    }
                }
            }
            monitor.start(queue:DispatchQueue(label:"app.lumaroute.network")); app.network.pathMonitor = monitor
        }
        if app.refreshTask == nil {
            app.refreshTask = Task { [weak app] in
                while !Task.isCancelled {
                    await app?.refresh(force:false)
                    guard app != nil else { return }
                    if let app,app.coreReady,!app.busy,!app.network.sleeping,!app.recoveringTakeover,app.subscriptions.subscriptionTask == nil,
                       Date() >= app.network.nextSubscriptionScan {
                        app.network.nextSubscriptionScan = Date().addingTimeInterval(15)
                        app.subscriptions.subscriptionTask = Task { [weak app] in
                            guard let app else { return }
                            defer { app.subscriptions.subscriptionTask = nil }
                            await app.updateDueSubscriptions()
                            if !Task.isCancelled { await app.updateDueCompositionSources() }
                            if !Task.isCancelled { await app.updateDueRuleSubscriptions() }
                        }
                    }
                    try? await Task.sleep(nanoseconds:2_000_000_000)
                }
            }
        }
    }
    // Both heartbeat and service-refresh callers hold the operation lock.
    func handleRuntimeInterruption(_ app: AppStore, _ error: Error, confirmedExit:Bool = false) async {
        LocalDiagnostics.record("runtime.interruption",.failed,code:(error as NSError).code)
        app.lifecycle.cancelApproval(app)
        let ownershipLost = error is NetworkOwnershipError
        if ownershipLost {
            app.lifecycle.pendingServiceRefresh = false; app.lifecycle.serviceRefreshAttempts = 0
            // Even a stopped core may still have network settings to restore.
            app.helperActive = true
        }
        app.coreReady = false
        app.monitor.connectionProcessCache.removeAll()
        app.proxyRecovery = nil
        let restore = confirmedExit && !ownershipLost && app.helperActive &&
            (app.database.settings.systemProxy || app.database.settings.tun)
        if app.recovery.isRunning { app.recovery.reason = .interrupted }
        else { app.recovery.schedule(restore ? .terminated : .interrupted,now:Date()) }
        app.trafficTask?.cancel(); app.logTask?.cancel()
        app.appendLog(level:"error",source:L10n.t("log.source.core"),message:L10n.f("app.log.core_interrupted", Redactor.clean(error.localizedDescription)))
        if app.helperActive {
            do { _ = try await app.helper.send(HelperRequest(action:"stop")); app.helperActive = false; app.serviceRunning = false }
            catch { app.appendLog(level:"error",source:L10n.t("log.source.network_recovery"),message:L10n.f("app.log.helper_recovery_pending", Redactor.clean(error.localizedDescription))) }
        }
        if !restore {
            app.database.settings.tun = false; app.database.settings.systemProxy = false
            do { try await app.store.saveSettingsAsync(app.database.settings) }
            catch { app.appendLog(level:"error",source:L10n.t("log.source.recovery"),message:Redactor.clean(error.localizedDescription)) }
        }
        if ownershipLost {
            app.notice = app.helperActive ? L10n.t("app.notice.conflict_restoring") : L10n.t("app.notice.conflict_stopped")
        } else {
            app.notice = app.helperActive ? L10n.t("app.notice.core_interrupted_restoring") : L10n.t("app.notice.core_interrupted_recovering")
        }
    }

    func recoverLocalCore(_ app: AppStore) async {
        // Cleanup is independent from the three restart attempts. A late
        // helper can still release owned settings without re-enabling them.
        if app.recovery.exhausted,app.helperActive,Date() >= nextCleanup {
            nextCleanup = Date().addingTimeInterval(30)
            app.busy = true
            defer { app.busy = false }
            do {
                _ = try await app.helper.send(HelperRequest(action:"stop"))
                app.helperActive = false
                app.serviceRunning = false
            } catch {
                app.appendLog(level:"warning",source:L10n.t("log.source.network_recovery"),
                              message:Redactor.clean(error.localizedDescription))
            }
            return
        }
        guard app.recovery.reason != .terminated || routeReady,
              app.runner != nil,let reason = app.recovery.begin(now:Date()) else { return }
        app.busy = true
        defer { app.recovery.end(); app.busy = false }
        let starting = reason == .startup
        let resuming = reason == .terminated
        let cycle = sleepCycle
        LocalDiagnostics.record("recovery",.retry)
        do {
            if app.helperActive {
                _ = try await app.helper.send(HelperRequest(action:"stop"))
                app.helperActive = false; app.serviceRunning = false
            }
            if resuming {
                // The journal can discover a DNS conflict during stop, after
                // the status that first reported the core's exit.
                let status = try await app.helper.send(HelperRequest(action:"status"),responseTimeout:3)
                if status.networkOwnershipLost == true {
                    await handleRuntimeInterruption(app,NetworkOwnershipError.lost)
                    app.recovery.deferAttempt()
                    return
                }
                guard !status.running,status.confirmedProxyRelease else {
                    throw LumaError.message(L10n.t("proxy.release_unconfirmed"))
                }
            }
            app.monitor.pendingProxyRelease = false
            guard await app.runner.stop() else { throw LumaError.message(L10n.t("app.error.local_core_not_stopped")) }
            var settings = app.database.settings
            if reason == .interrupted { settings.tun = false; settings.systemProxy = false }
            let applied: ConfigurationApplication
            if reason == .interrupted, let retrySnapshot {
                applied = try await app.coordinator.recoverSnapshot(app, retrySnapshot, settings:settings)
            } else {
                applied = try await app.applyConfiguration(.init(settings:settings))
            }
            if !resuming { try await app.store.saveSettingsAsync(app.database.settings) }
            retrySnapshot = nil
            app.recovery.complete()
            LocalDiagnostics.record("recovery")
            if resuming {
                app.notice = applied.warning ?? app.recoveryStatus
                app.appendLog(source:L10n.t("log.source.recovery"),message:L10n.t("nm.ready"))
                return
            }
            app.notice = applied.warning ?? (starting ? L10n.t("app.notice.startup_recovered") : L10n.t("app.notice.core_recovered"))
            app.appendLog(source:L10n.t("log.source.recovery"),message:starting ? L10n.t("app.log.startup_recovered") : L10n.t("app.log.core_recovered"))
        } catch {
            // A successful startup followed by a failed settings transaction
            // must release takeover too. Preserve the consumed retry budget.
            if app.coreReady && starting {
                app.recovery.reason = .interrupted
                app.database.settings.tun = false
                app.database.settings.systemProxy = false
                app.notice = L10n.t("recovery.direct")
            }
            app.coreReady = false
            app.trafficTask?.cancel(); app.logTask?.cancel()
            if app.helperActive {
                do {
                    _ = try await app.helper.send(HelperRequest(action:"stop"))
                    app.helperActive = false; app.serviceRunning = false
                } catch { app.report(error) }
            }
            if !(await app.runner.stop()) {
                app.appendLog(level:"error",source:L10n.t("log.source.recovery"),message:L10n.t("app.error.local_core_not_stopped"))
            }
            if resuming && (!routeReady || cycle != sleepCycle || deferredPause != nil) {
                app.recovery.deferAttempt()
                return
            }
            let exhausted = app.recovery.recordFailure(now:Date())
            LocalDiagnostics.record("recovery",exhausted ? .failed : .pending,code:(error as NSError).code)
            app.appendLog(level:"error",source:L10n.t("log.source.recovery"),message:Redactor.clean(error.localizedDescription))
            if exhausted { app.error = L10n.t("app.error.core_recovery_failed") }
        }
    }
    func prepareForSleep(_ app: AppStore) {
        app.cancelAllChecks()
        LocalDiagnostics.record("network.sleep")
        app.management.event(L10n.t("nm.sleep"),kind:.sleep)
        self.sleeping = true; self.sleepCycle &+= 1
        // The old monitor may still deliver queued callbacks from before sleep.
        // A new monitor supplies a fresh initial path even on the same Wi-Fi.
        pathMonitor?.cancel()
        lastRouteSnapshot = nil
        lastPathFingerprint = nil
        self.networkChangeTask?.cancel(); self.networkChangeTask = nil; self.pendingNetworkReset = false
        self.postBusyResumeTask?.cancel(); self.postBusyResumeTask = nil; self.pendingPostBusyNetworkResume = false; self.pendingPostBusyConnectionReset = false
        self.connectionResetTask?.cancel(); self.connectionResetTask = nil; app.trafficTask?.cancel(); app.logTask?.cancel()
    }
    func recheck(_ app: AppStore) async {
        if app.runner == nil { await app.bootstrap(); return }
        if app.busy && app.recoveringTakeover {
            pendingRecheck = true
            return
        }
        app.startRuntimeObservation()
        app.recovery.allowImmediateRetry()
        app.proxyRecovery?.retryNow()
        if !app.coreReady,app.recovery.reason != .terminated {
            if app.helper.status == .enabled, retrySnapshot == nil {
                app.lifecycle.pendingServiceRefresh = true; app.lifecycle.serviceRefreshAttempts = 0; app.lifecycle.nextServiceRefresh = .distantPast
            } else if app.recovery.reason == nil { app.recovery.reason = .interrupted }
        }
        await app.refresh()
        if app.helper.localInstallation != nil {
            do {
                let response = try await app.helper.send(HelperRequest(action:"status"))
                guard response.serviceUID == 0,response.protocolVersion == 1 else { throw LumaError.message(L10n.t("app.error.helper_protocol_mismatch")) }
                if response.networkOwnershipLost == true { throw NetworkOwnershipError.lost }
                app.notice = L10n.t("app.notice.local_service_ok")
                app.appendLog(source:L10n.t("log.source.service"),message:L10n.t("app.log.local_service_ok"))
            } catch { app.report(error,source:L10n.t("log.source.service")) }
        }
    }
    func resumeAfterNetworkChange(_ app: AppStore, resetConnections: Bool = false) async {
        guard !app.shuttingDown,app.runner != nil else { return }
        LocalDiagnostics.record("network.resume",.begin)
        let waking = sleeping
        sleeping = false
        if waking {
            app.management.event(L10n.t("nm.wake"),kind:.wake)
            if pathMonitor != nil {
                pathMonitor = nil
                startRuntimeObservation(app)
            }
        }
        _ = drainPause(app)
        if app.busy {
            pendingPostBusyNetworkResume = true
            pendingPostBusyConnectionReset = pendingPostBusyConnectionReset || resetConnections || waking
            app.monitor.refreshPending = true
            return
        }
        // Renew after the previous write has finished so a late failure
        // cannot overwrite the budget for the new physical route.
        if waking || resetConnections { app.proxyRecovery?.retryNow() }
        if waking || resetConnections || app.recovery.reason != .terminated { app.recovery.allowImmediateRetry() }
        let cycle = self.sleepCycle, revision = app.coordinator.configurationRevision
        if resetConnections,app.coreReady {
            if let inFlight = connectionResetTask { _ = await inFlight.value; return }
            else if ProcessInfo.processInfo.systemUptime-self.lastConnectionResetUptime >= 2.5 {
                self.networkChangeTask?.cancel(); self.networkChangeTask = nil; self.pendingNetworkReset = false
                let client = app.api,task = Task<Bool,Never> { do { try await client.closeConnection(nil); return true } catch { return false } }
                self.connectionResetTask = task; let closed = await task.value
                if self.connectionResetTask == task { self.connectionResetTask = nil }
                guard !Task.isCancelled,!self.sleeping,!app.shuttingDown,cycle == self.sleepCycle,revision == app.coordinator.configurationRevision else { return }
                if closed { self.lastConnectionResetUptime = ProcessInfo.processInfo.systemUptime; app.monitor.connectionProcessCache.removeAll(); app.connections = [] }
            }
        }
        await app.refresh()
        guard !Task.isCancelled,!self.sleeping,!app.shuttingDown,cycle == self.sleepCycle,revision == app.coordinator.configurationRevision else { return }
        if app.coreReady,!app.busy { app.restartStreams(); app.appendLog(source:L10n.t("log.source.network"),message:L10n.t("app.log.rechecked")) }
        else if app.busy { self.pendingPostBusyNetworkResume = true }
    }
}
