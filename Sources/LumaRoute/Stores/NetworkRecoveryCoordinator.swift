import Foundation
import ServiceManagement
import Network
import LumaRouteCore

@MainActor
final class NetworkRecoveryCoordinator {
    var retrySnapshot: ConfigurationRequest?
    private var nextSubscriptionScan = Date.distantPast
    private var nextCleanup = Date.distantPast
    var sleeping = false
    var sleepCycle = 0
    var lastConnectionResetUptime = -TimeInterval.infinity
    var pathMonitor: NWPathMonitor?
    var lastPathFingerprint: String?
    var lastRouteSnapshot: NetworkRouteSnapshot?
    var networkChangeTask: Task<Void,Never>?
    var postBusyResumeTask: Task<Void,Never>?
    var connectionResetTask: Task<Bool,Never>?
    var pendingNetworkReset = false
    var pendingPostBusyNetworkResume = false
    var pendingPostBusyConnectionReset = false

    func startRuntimeObservation(_ app: AppStore) {
        if app.network.pathMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak app] path in
                Task { @MainActor in
                    guard let app else { return }
                    let fingerprint = [String(describing:path.status),path.availableInterfaces.map(\.name).joined(separator:","),String(describing:path.gateways),String(path.supportsDNS),String(path.supportsIPv4),String(path.supportsIPv6)].joined(separator:"|")
                    let primary = NetworkRouteSnapshot.primaryPhysicalInterface(from:path.availableInterfaces.map { NetworkInterfaceDescriptor(name:$0.name,kind:$0.type == .wiredEthernet ? .wiredEthernet : $0.type == .wifi ? .wifi : $0.type == .cellular ? .cellular : $0.type == .loopback ? .loopback : .other) })
                    let route = NetworkRouteSnapshot(satisfied:path.status == .satisfied,primaryInterface:primary?.name,primaryKind:primary?.kind,gateways:path.gateways.map { String(describing:$0) }.sorted())
                    let previous = app.network.lastPathFingerprint,previousRoute = app.network.lastRouteSnapshot
                    app.network.lastPathFingerprint = fingerprint; app.network.lastRouteSnapshot = route
                    if previousRoute != route { app.management.currentRoute = route }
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
                    if let app,app.coreReady,!app.busy,!app.network.sleeping,app.subscriptions.subscriptionTask == nil,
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
    // A lost proxy lease alone does not invalidate the core or its TUN.
    func handleLeaseLoss(_ app:AppStore,unconfirmed:Bool = false) async {
        app.management.event(L10n.t(unconfirmed ? "proxy.release_unconfirmed" : "proxy.exclusive_lost"),kind:.warning)
        LocalDiagnostics.record("proxy.lease",unconfirmed ? .pending : .lost)
        let wasBusy = app.busy
        app.busy = true
        defer { app.busy = wasBusy }
        app.monitor.pendingProxyRelease = unconfirmed
        app.database.settings.systemProxy = false
        app.lifecycle.pendingTakeover = nil
        do { try await app.store.saveSettingsAsync(app.database.settings) }
        catch { app.report(error) }
        app.report(LumaError.message(unconfirmed ? L10n.t("proxy.release_unconfirmed") : L10n.t("proxy.exclusive_lost")))
    }

    // Both heartbeat and service-refresh callers hold the operation lock.
    func handleRuntimeInterruption(_ app: AppStore, _ error: Error) async {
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
        if app.recovery.isRunning { app.recovery.reason = .interrupted }
        else { app.recovery.schedule(.interrupted,now:Date()) }
        app.trafficTask?.cancel(); app.logTask?.cancel()
        app.appendLog(level:"error",source:L10n.t("log.source.core"),message:L10n.f("app.log.core_interrupted", Redactor.clean(error.localizedDescription)))
        if app.helperActive {
            do { _ = try await app.helper.send(HelperRequest(action:"stop")); app.helperActive = false; app.serviceRunning = false }
            catch { app.appendLog(level:"error",source:L10n.t("log.source.network_recovery"),message:L10n.f("app.log.helper_recovery_pending", Redactor.clean(error.localizedDescription))) }
        }
        app.database.settings.tun = false; app.database.settings.systemProxy = false
        do { try await app.store.saveSettingsAsync(app.database.settings) }
        catch { app.appendLog(level:"error",source:L10n.t("log.source.recovery"),message:Redactor.clean(error.localizedDescription)) }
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
        guard app.runner != nil,let reason = app.recovery.begin(now:Date()) else { return }
        app.busy = true
        defer { app.recovery.end(); app.busy = false }
        let starting = reason == .startup
        LocalDiagnostics.record("recovery",.retry)
        do {
            if app.helperActive {
                _ = try await app.helper.send(HelperRequest(action:"stop"))
                app.helperActive = false; app.serviceRunning = false
            }
            guard await app.runner.stop() else { throw LumaError.message(L10n.t("app.error.local_core_not_stopped")) }
            var settings = app.database.settings
            if !starting { settings.tun = false; settings.systemProxy = false }
            let applied: ConfigurationApplication
            if !starting, let retrySnapshot {
                applied = try await app.coordinator.recoverSnapshot(app, retrySnapshot, settings:settings)
            } else {
                applied = try await app.applyConfiguration(.init(settings:settings))
            }
            try await app.store.saveSettingsAsync(app.database.settings)
            retrySnapshot = nil
            app.recovery.complete()
            LocalDiagnostics.record("recovery")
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
        app.management.probeTask?.cancel()
        self.sleeping = true; self.sleepCycle &+= 1
        self.networkChangeTask?.cancel(); self.networkChangeTask = nil; self.pendingNetworkReset = false
        self.postBusyResumeTask?.cancel(); self.postBusyResumeTask = nil; self.pendingPostBusyNetworkResume = false; self.pendingPostBusyConnectionReset = false
        self.connectionResetTask?.cancel(); self.connectionResetTask = nil; app.trafficTask?.cancel(); app.logTask?.cancel()
    }
    func recheck(_ app: AppStore) async {
        if app.runner == nil { await app.bootstrap(); return }
        app.startRuntimeObservation()
        app.recovery.allowImmediateRetry()
        if !app.coreReady {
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
        if sleeping { app.management.event(L10n.t("nm.wake"),kind:.wake) }
        self.sleeping = false; app.recovery.allowImmediateRetry()
        let cycle = self.sleepCycle, revision = app.coordinator.configurationRevision
        if app.busy { self.pendingPostBusyNetworkResume = true; self.pendingPostBusyConnectionReset = self.pendingPostBusyConnectionReset || resetConnections; app.monitor.refreshPending = true; return }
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
