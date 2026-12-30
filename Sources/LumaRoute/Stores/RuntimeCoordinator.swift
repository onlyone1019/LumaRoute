import Foundation
import ServiceManagement
import OSLog
import LumaRouteCore

@MainActor
final class RuntimeCoordinator {
    enum Phase: Equatable {
        case stopped, starting, running, applying, recovering, recoveryFailed
        case sleeping, checking, stopping
    }

    private(set) var stopped = false
    // Derive phase from the owners of each operation. A late heartbeat cannot
    // transition a sleeping or terminating client back to running.
    func phase(_ app: AppStore) -> Phase {
        if stopped { return .stopped }
        if app.shuttingDown { return .stopping }
        if app.network.sleeping { return .sleeping }
        if bootstrapping { return .starting }
        if app.recovery.isRunning { return .recovering }
        if app.coordinator.applying || app.coordinator.awaitingCommit { return .applying }
        if let proxy = app.proxyRecovery { return proxy.exhausted ? .recoveryFailed : .recovering }
        if app.recovery.exhausted { return .recoveryFailed }
        if app.recovery.reason != nil { return .recovering }
        if app.monitor.refreshing { return .checking }
        return app.coreReady ? .running : .stopped
    }

    // An approval can arrive minutes later. Never retain a copy of the
    // other preferences (especially LAN credentials) for that interval.
    struct TakeoverRequest {
        var tun: Bool?
        var systemProxy: Bool?
        func merging(into current: NetworkSettings) -> NetworkSettings {
            var result = current
            if let tun { result.tun = tun }
            if let systemProxy { result.systemProxy = systemProxy }
            return result
        }
    }
    var pendingTakeover: TakeoverRequest?
    func cancelApproval(_ app: AppStore) {
        pendingTakeover = nil
        app.serviceInstalling = false
        serviceInstallationDeadline = nil
    }
    var bootstrapping = false
    var coldStartPending = false
    var observedServiceState: HelperClient.InstallationState?
    var pendingServiceRefresh = false
    var serviceRefreshAttempts = 0
    var nextServiceRefresh = Date.distantPast
    var serviceInstallationDeadline: Date?
    var serviceFailureMessage: String?
    let serviceLogger = Logger(subsystem:"app.lumaroute.desktop",category:"ServiceInstallation")

    func bootstrap(_ app: AppStore) async {
        guard !self.bootstrapping,app.runner == nil else { return }
        self.bootstrapping = true; app.busy = true
        let started = ProcessInfo.processInfo.systemUptime
        LocalDiagnostics.record("startup",.begin)
        let deadline = LocalDiagnostics.startupDeadline(since:started)
        defer { deadline?.cancel() }
        coldStartPending = true
        defer { self.bootstrapping = false; app.busy = false }
        do {
            let root = LocalStore.applicationRoot()
            let (storage,database) = try await Task.detached {
                let storage = try LocalStore(root:root)
                return (storage,try storage.load())
            }.value
            app.store = storage
            await app.management.start(app)
            do { try await Task.detached { try storage.cleanInterruptedBackupWork() }.value }
            catch { app.appendLog(level:"warning",source:L10n.t("log.source.backup"),message:Redactor.clean(error.localizedDescription)) }
            app.database = database
            let updateRestart = try AppUpdateHandoff.take(in:app.store.root,currentBuild:app.applicationVersion?.build ?? 0)
            if let updateRestart {
                app.database.settings.systemProxy = updateRestart.systemProxy; app.database.settings.tun = updateRestart.tun
            } else if !app.database.settings.connectOnLaunch {
                app.database.settings.tun = false; app.database.settings.systemProxy = false
            }
            LocalDiagnostics.record("startup.preferences",since:started,port:app.database.settings.mixedPort)
            if app.database.settings.systemProxy { LocalDiagnostics.record("startup.proxyRequested") }
            if app.database.settings.tun { LocalDiagnostics.record("startup.tunRequested") }
            let key = "controller-secret"
            if let existing = try await app.store.secrets.readAsync(key) { app.secret = existing }
            else { app.secret = UUID().uuidString + UUID().uuidString; try await app.store.secrets.writeAsync(app.secret,key:key) }
            app.coreUpdates = try CoreUpdates(root:app.store.root.appendingPathComponent("cores"),bundled:CoreRunner.bundledBinary())
            try await app.coreUpdates.recoverPendingSwitch(runtime:app.store.root.appendingPathComponent("runtime"))
            app.canRollbackCore = try app.coreUpdates.selection().canRollback
            app.canRollbackGeo = try GeoDataUpdates(home:app.store.root.appendingPathComponent("runtime")).canRollback
            app.runner = CoreRunner(binary:try app.coreUpdates.currentBinary(),home:app.store.root.appendingPathComponent("runtime"),secret:app.secret)
            await app.runner.setLogHandler { [weak app] text in Task { @MainActor in app?.captureKernelOutput(text) } }
            LocalDiagnostics.record("startup.runner",since:started)
            app.serviceLabel = app.helper.label
            self.observedServiceState = app.helper.installationState
            // Keep watching even when the first core start fails because the
            // administrator is still approving or updating the service.
            app.startRuntimeObservation()
            app.serviceSetup = app.helper.networkSetup
            if updateRestart != nil,app.serviceSetup == .update {
                // The new build needs its own approval. Cancel leaves the existing
                // service banner available for a manual retry, without changing preferences.
                LocalDiagnostics.record("startup.serviceUpdate",.pending,since:started)
                do { try await app.authorizeService(networkReady:app.helper.localInstallation?.healthOnly != true) }
                catch is CancellationError {} catch { app.report(error,source:L10n.t("log.source.update_service")) }
                return
            }
            if app.serviceSetup == .update ||
                (app.serviceSetup != .ready && (app.database.settings.tun || app.database.settings.systemProxy)) {
                LocalDiagnostics.record("startup.serviceRequired",.pending,since:started)
                app.notice = app.serviceSetup == .update ? L10n.t("app.notice.finish_update") : L10n.t("app.notice.enable_network")
                return
            }
            LocalDiagnostics.record("startup.apply",.begin,since:started)
            try await app.applyConfiguration(.init(settings:app.database.settings))
            LocalDiagnostics.record("startup",app.coreReady ? .ok : .pending,since:started)
        } catch {
            LocalDiagnostics.record("startup",.failed,since:started,code:(error as NSError).code)
            if app.helper.status != .enabled { self.serviceFailureMessage = Redactor.clean(error.localizedDescription) }
            // Runtime observation is already active once runner exists. Retry
            // transient startup failures with the original connection intent;
            // authorization and cancellation are not retries.
            if app.runner != nil,app.recovery.reason != .interrupted,!Task.isCancelled,!(error is CancellationError),!app.shuttingDown,
               app.helper.networkSetup != .update,
               app.helper.networkSetup == .ready || !(app.database.settings.tun || app.database.settings.systemProxy) {
                app.recovery.schedule(.startup,now:Date())
            }
            app.report(error,source:L10n.t("log.source.startup"))
        }
    }
    func updateServiceSnapshot(_ app: AppStore, running: Bool,canRollbackGeo: Bool) {
        if app.serviceRunning != running { app.serviceRunning = running }
        if app.canRollbackGeo != canRollbackGeo { app.canRollbackGeo = canRollbackGeo }
    }
    func observeServiceInstallation(_ app: AppStore) {
        let current = app.helper.installationState
        let setup = app.helper.networkSetup
        if app.serviceSetup != setup { app.serviceSetup = setup }
        if let previous = self.observedServiceState, previous != current {
            if current.status == .enabled {
                self.pendingServiceRefresh = true
                self.serviceRefreshAttempts = 0; self.nextServiceRefresh = .distantPast
                self.serviceLogger.info("Service installation changed; automatic refresh scheduled")
            } else { self.pendingServiceRefresh = false }
        }
        self.observedServiceState = current
        if let deadline = self.serviceInstallationDeadline,Date() >= deadline {
            cancelApproval(app)
            app.notice = L10n.t("app.notice.install_pending")
        }
    }
    func refreshInstalledService(_ app: AppStore) async {
        guard app.runner != nil,app.helper.status == .enabled,!app.recovery.isRunning else { return }
        self.pendingServiceRefresh = false
        // The recovery coordinator must confirm cleanup and the new route
        // before a service refresh can start a terminated core.
        if app.recovery.reason == .terminated {
            cancelApproval(app)
            return
        }
        self.serviceRefreshAttempts += 1
        let ownsLock = !app.busy
        if ownsLock { app.busy = true }
        defer { if ownsLock { app.busy = false } }
        let previous = app.database
        do {
            // Installation/signature changes already invalidate the connection
            // in HelperClient. Disconnecting on every retry asks the helper to
            // stop this user's core and races the next status/start request.
            let status = try await app.helper.send(HelperRequest(action:"status"))
            guard status.serviceUID == 0,status.protocolVersion == 1 else { throw LumaError.message(L10n.t("app.error.helper_protocol_mismatch")) }
            try Task.checkCancellation()
            guard !app.shuttingDown else { return }
            if status.networkOwnershipLost == true { throw NetworkOwnershipError.lost }
            if await app.monitor.checkLease(app,status:status) { return }
            let selections = app.proxies.isEmpty ? nil:GroupSelection.capture(app.proxies)
            let fullService = app.helper.localInstallation?.healthOnly != true
            if pendingTakeover != nil && (!fullService || app.helper.networkSetup != .ready) {
                throw LumaError.message(L10n.t("app.error.auth_incomplete"))
            }
            let requested = pendingTakeover
            let settings = requested?.merging(into:previous.settings) ?? previous.settings
            let client = MihomoAPI(port:settings.controllerPort,secret:app.secret)
            var applied = ConfigurationApplication()
            let switching = fullService || !app.coreReady
            if switching {
                app.coreReady = false
                app.helperActive = fullService && status.running
                app.serviceRunning = status.running
                applied = try await app.applyConfiguration(.init(settings:settings, selectionSnapshot:selections,
                                                                 waitsForCommit:true))
            }
            do {
                let nodes = try await client.proxies()
                let version = try await client.version()
                try Task.checkCancellation()
                guard !app.shuttingDown else { throw CancellationError() }
                if requested != nil {
                    try await app.store.saveSettingsAsync(settings,nodeSources:applied.nodeSources)
                } else {
                    for (id, changes) in applied.nodeSources {
                        try await app.store.saveNodeSourcesAsync(profileID:id,changes:changes)
                    }
                }
                pendingTakeover = nil
                if switching {
                    var next = previous
                    next.settings = settings
                    await app.coordinator.confirm(app,next)
                }
                app.proxies = nodes; app.coreVersion = version; app.serviceLabel = app.helper.label
            } catch {
                guard switching else { throw error }
                cancelApproval(app)
                pendingServiceRefresh = false
                do { try await app.coordinator.rollback(app,previous:previous,cause:error) }
                catch { app.report(error); return }
                if !(error is CancellationError) { app.report(error) }
                return
            }
            app.recovery.complete()
            cancelApproval(app)
            app.serviceSetup = app.helper.networkSetup
            if app.error == self.serviceFailureMessage { app.error = nil }
            self.serviceFailureMessage = nil
            self.serviceRefreshAttempts = 0
            app.notice = applied.warning ?? L10n.t("app.notice.service_ready")
            app.appendLog(source:L10n.t("log.source.service"),message:L10n.t("app.log.service_installed"))
            self.serviceLogger.info("Automatic service refresh completed: proxies=\(app.proxies.count) groups=\(app.groups.count)")
        } catch is CancellationError {
            cancelApproval(app)
            self.pendingServiceRefresh = false
        } catch let error as NetworkOwnershipError {
            // A conflict revokes pending takeover, including installation intent.
            // Ordinary transport failures below still use the existing retry policy.
            await app.handleRuntimeInterruption(error)
        } catch {
            if app.recovery.reason == .interrupted || app.coreReady {
                cancelApproval(app)
                app.report(error,source:L10n.t("log.source.service"))
                return
            }
            app.coreReady = false; app.serviceRunning = false
            app.appendLog(level:"warning",source:L10n.t("log.source.service"),message:L10n.f("app.log.service_reconnect_pending", Redactor.clean(error.localizedDescription)))
            if self.serviceRefreshAttempts < 3 {
                self.pendingServiceRefresh = true
                self.nextServiceRefresh = Date().addingTimeInterval(Double(self.serviceRefreshAttempts*3))
            } else {
                cancelApproval(app)
                self.serviceFailureMessage = Redactor.clean(error.localizedDescription)
                app.report(error,source:L10n.t("log.source.service"))
            }
        }
    }
    func installService(_ app: AppStore, networkReady:Bool = false) {
        guard !app.serviceInstalling else { return }
        app.perform { try await app.authorizeService(networkReady:networkReady) }
    }
    func authorizeService(_ app: AppStore, networkReady: Bool) async throws {
        guard !app.serviceInstalling else { return }
        app.serviceInstalling = true
        app.notice = L10n.t("app.notice.confirm_macos_auth")
        let stoppedHelper = app.helperActive && app.helper.networkSetup == .ready
        do {
            if stoppedHelper {
                _ = try await app.helper.send(HelperRequest(action:"stop"))
                app.helperActive = false; app.serviceRunning = false; app.coreReady = false
                app.trafficTask?.cancel(); app.logTask?.cancel()
            }
            try await app.helper.register(networkReady:networkReady)
            self.serviceInstallationDeadline = Date().addingTimeInterval(600)
            app.serviceLabel = app.helper.label; app.serviceSetup = app.helper.networkSetup
            self.observedServiceState = app.helper.installationState
            if app.helper.status == .enabled {
                self.serviceRefreshAttempts = 0; self.pendingServiceRefresh = true; self.nextServiceRefresh = .distantPast
                await app.refreshInstalledService()
            } else { app.notice = L10n.t("app.notice.allow_in_system_settings") }
        } catch {
            cancelApproval(app)
            app.serviceSetup = app.helper.networkSetup
            if stoppedHelper,app.helper.networkSetup == .ready {
                let original = error
                do { try await app.applyConfiguration() }
                catch { throw await app.coordinator.unknown(app, original:original, rollback:error) }
            }
            if error is CancellationError { app.notice = L10n.t("app.notice.auth_cancelled") }
            throw error
        }
    }
    func updateGeoData(_ app: AppStore, rollback: Bool = false) async throws {
        app.trafficTask?.cancel(); app.logTask?.cancel(); app.cancelAllChecks()
        defer { app.restartStreams() }
        do {
            if app.helperActive {
                let result = try await app.helper.send(HelperRequest(action:rollback ? "geo-rollback":"geo-update"))
                app.serviceRunning = result.running; app.canRollbackGeo = result.canRollbackGeo ?? false
                guard result.running else { throw LumaError.message(L10n.t("app.error.helper_core_not_running")) }
            } else {
                try await app.runner.updateGeoData(rollback:rollback)
                app.canRollbackGeo = try GeoDataUpdates(home:app.store.root.appendingPathComponent("runtime")).canRollback
            }
        } catch {
            let running = app.helperActive ? app.serviceRunning : await app.runner.running
            if !running || error is HelperTransportError || (error as? CoreApplyError)?.recovery == .stateUnknown {
                await app.handleRuntimeInterruption(error)
            }
            throw error
        }
        app.notice = rollback ? L10n.t("app.notice.geo_rolled_back") : L10n.t("app.notice.geo_updated")
        app.appendLog(source:L10n.t("log.source.maintenance"),message:app.notice!)
    }
    func switchCore(_ app: AppStore, to artifact: CoreArtifact?) async throws {
        let previous = app.runner!
        let candidate = CoreRunner(binary:try app.coreUpdates.binary(for:artifact),home:app.store.root.appendingPathComponent("runtime"),secret:app.secret)
        let strategies = (app.database.groupStrategies ?? []).filter { $0.profileID == app.database.activeProfileID }
        let snapshots = try await app.store.ruleSubscriptionSnapshotsAsync(app.database,profileID:app.database.activeProfileID)
        let rules = app.currentCustomRules
        let source = try await app.activeSource()
        let initialPrepared = try await previous.prepareWithMetadata(source:source,settings:app.database.settings,rules:rules,strategies:strategies,ruleSubscriptions:snapshots)
        let selections: [GroupSelection]
        if app.isComposition,let activeID = app.database.activeProfileID {
            var effectiveChoices = app.database.savedChoices
            if app.coreReady {
                let liveProxies = (try? await app.api.proxies()) ?? app.proxies
                let key = SubscriptionComposition.choiceKey(activeID)
                if effectiveChoices[key] == nil, let liveNow = liveProxies[SubscriptionComposition.mainGroup]?.now {
                    effectiveChoices[key] = SubscriptionComposition.encodeChoice(liveNow,identities:app.compositionNodeIDs)
                }
            }
            selections = initialPrepared.metadata.selections(savedChoices:effectiveChoices,profileID:activeID)
        } else if app.coreReady {
            selections = GroupSelection.capture((try? await app.api.proxies()) ?? app.proxies)
        } else {
            selections = initialPrepared.metadata.selections(savedChoices:app.database.savedChoices)
        }
        let prepared = app.isComposition && !selections.isEmpty
            ? try await previous.prepareWithMetadata(source:source,settings:app.database.settings,rules:rules,strategies:strategies,ruleSubscriptions:snapshots,selections:selections)
            : initialPrepared
        let yaml = prepared.yaml,file = prepared.file
        try await candidate.validate(file:file)
        if app.helperActive {
            app.trafficTask?.cancel(); app.logTask?.cancel(); app.cancelAllChecks()
            _ = try await app.helper.send(HelperRequest(action:"stop"))
            app.helperActive = false; app.serviceRunning = false
            do {
                try app.coreUpdates.beginSwitch(to:artifact)
                try await app.applyConfiguration(.init(selectionSnapshot:selections))
                let version = try await app.api.version()
                if let artifact,version != artifact.release.version { throw LumaError.message(L10n.t("app.error.core_version_mismatch")) }
                try app.coreUpdates.finishSwitch()
                app.coreVersion = version
                app.canRollbackCore = try app.coreUpdates.selection().canRollback
                app.appendLog(source:L10n.t("log.source.update"),message:L10n.f("app.log.core_switched", app.coreVersion))
            } catch {
                let original = error
                do {
                    _ = try await app.helper.send(HelperRequest(action:"stop"))
                    app.helperActive = false; app.serviceRunning = false
                    try app.coreUpdates.cancelSwitch()
                    try await app.applyConfiguration(.init(selectionSnapshot:selections))
                } catch { throw await app.coordinator.unknown(app, original:original, rollback:error) }
                throw original
            }
            return
        }
        try app.coreUpdates.beginSwitch(to:artifact)
        app.trafficTask?.cancel(); app.logTask?.cancel(); app.cancelAllChecks()
        app.coreReady = false
        do {
            guard await previous.stop() else { throw LumaError.message(L10n.t("app.error.local_core_not_stopped")) }
            await candidate.setLogHandler { [weak app] text in Task { @MainActor in app?.captureKernelOutput(text) } }
            try await candidate.start(yaml:yaml,settings:app.database.settings)
            try await GroupSelection.restore(selections,api:app.api)
            let version = try await app.api.version()
            if let artifact,version != artifact.release.version { throw LumaError.message(L10n.t("app.error.core_version_mismatch")) }
            try app.coreUpdates.finishSwitch()
            app.runner = candidate; app.coreVersion = version
            if app.isComposition {
                app.compositionNodeIDs = prepared.metadata.nodeIdentities
                app.compositionMissingChains = Set(prepared.metadata.missingChains)
            }
            app.coreReady = true; app.runtime.nodeEndpoints = prepared.metadata.nodeEndpoints
            app.canRollbackCore = try app.coreUpdates.selection().canRollback
            app.restartStreams()
            await app.refresh()
            app.appendLog(source:L10n.t("log.source.update"),message:L10n.f("app.log.core_switched", version))
        } catch {
            let original = error
            app.runner = previous
            do {
                guard await candidate.stop() else { throw LumaError.message(L10n.t("app.error.local_core_not_stopped")) }
                try app.coreUpdates.cancelSwitch()
                try await previous.start(yaml:yaml,settings:app.database.settings)
                try await GroupSelection.restore(selections,api:app.api)
                app.coreReady = true; app.restartStreams()
                await app.refresh()
            } catch { throw await app.coordinator.unknown(app, original:original, rollback:error) }
            throw error
        }
    }
    func uninstallService(_ app: AppStore) {
        app.perform {
            if app.helperActive || app.recoveringTakeover {
                if app.helperActive { _ = try await app.helper.send(HelperRequest(action:"stop")) }
                app.helperActive = false; app.serviceRunning = false; app.coreReady = false
                app.proxyRecovery = nil
                app.recovery.complete()
                self.pendingServiceRefresh = false
                self.cancelApproval(app)
                app.database.settings.tun = false; app.database.settings.systemProxy = false
                app.trafficTask?.cancel(); app.logTask?.cancel()
                try await app.store.saveAsync(app.database)
            }
            try await app.helper.unregister(); app.serviceLabel = app.helper.label
        }
    }
    func shutdown(_ app: AppStore) async {
        guard !app.shuttingDown else { return }; app.shuttingDown = true
        await app.management.stop()
        app.serviceChecks.cancel()
        let started = ProcessInfo.processInfo.systemUptime
        LocalDiagnostics.record("shutdown",.begin)
        app.refreshTask?.cancel(); app.subscriptions.subscriptionTask?.cancel(); app.network.networkChangeTask?.cancel(); app.network.postBusyResumeTask?.cancel(); app.network.connectionResetTask?.cancel(); app.trafficTask?.cancel(); app.logTask?.cancel(); app.testTask?.cancel()
        app.network.pendingPostBusyNetworkResume = false; app.network.pendingPostBusyConnectionReset = false
        app.monitor.connectionProcessCache.removeAll()
        if app.helperActive || (app.coordinator.applying && app.helper.status == .enabled) {
            let reply = try? await app.helper.send(HelperRequest(action:"release-network"),responseTimeout:3)
            LocalDiagnostics.record("shutdown.releaseReply",reply?.success == true ? .ok : .pending,since:started)
        }
        if let task = app.serviceChecks.task { await task.value }
        if let task = app.refreshTask { await task.value }
        if let task = app.subscriptions.subscriptionTask { await task.value }
        if let operation = app.operation { await operation.value }
        app.flushLogs()
        app.network.pathMonitor?.cancel()
        if app.helperActive {
            do {
                _ = try await app.helper.send(HelperRequest(action:"stop"))
                app.helperActive = false
            } catch { app.report(error,source:L10n.t("log.source.network_recovery")) }
        }
        let stoppedLocal = await app.runner?.stop()
        LocalDiagnostics.record("shutdown",app.helperActive || stoppedLocal == false ? .pending : .ok,since:started)
        app.helper.disconnect()
        app.coreReady = false; stopped = true
    }
}
