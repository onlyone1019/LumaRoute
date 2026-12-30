import Foundation
import LumaRouteCore

@MainActor
final class RuntimeMonitor {
    var streamGeneration = UUID()
    var healthFailures = 0
    var leaseUnconfirmedSince: TimeInterval?
    var pendingProxyRelease = false

    func checkLease(_ app:AppStore,status:HelperResponse,now:Date = Date(),controllerReady:Bool = false) async -> Bool {
        if status.confirmedProxyRelease { pendingProxyRelease = false }
        guard app.helperActive,status.running,app.lifecycle.pendingTakeover == nil,
              app.database.settings.systemProxy else { return false }
        if status.exclusiveProxyActive == true && !pendingProxyRelease {
            app.network.proxyRestored(app)
            return false
        }
        app.network.noteLeaseLoss(app,unconfirmed:!status.confirmedProxyRelease)
        if pendingProxyRelease {
            await retryRelease(app)
        } else if controllerReady {
            await app.network.restoreProxy(app,now:now)
            // The local controller remains usable while a proxy-only retry
            // waits for connectivity or backoff. Keep refreshing its data.
            return false
        }
        return true
    }

    func retryRelease(_ app:AppStore) async {
        let wasBusy = app.busy
        app.busy = true
        defer { app.busy = wasBusy }
        let reply = try? await app.helper.send(HelperRequest(action:"release-proxy"),responseTimeout:3)
        pendingProxyRelease = reply?.confirmedProxyRelease != true
    }

    var refreshing = false
    var refreshPending = false
    var forceRefreshPending = false
    var refreshScheduled = false
    var mainWindowVisible = false
    var lastNodeRefresh = Date.distantPast
    var lastProviderRefresh = Date.distantPast
    var lastRuleRefresh = Date.distantPast
    var cachedProviders: [String:Provider] = [:]
    var connectionProcessCache: [String:CachedConnectionProcess] = [:]

    func setMainWindowVisible(_ app: AppStore, _ visible: Bool) {
        guard self.mainWindowVisible != visible else { return }
        self.mainWindowVisible = visible
        if visible { app.requestRefresh() }
    }
    func requestRefresh(_ app: AppStore) {
        guard app.runner != nil || app.coreReady else { return }
        self.refreshPending = true
        guard !app.busy,!self.refreshing,!self.refreshScheduled,!app.network.sleeping,!app.shuttingDown else { return }
        self.refreshScheduled = true
        Task { [weak app] in
            guard let app else { return }
            self.refreshScheduled = false
            if self.refreshPending { await app.refresh(force:false) }
        }
    }
    func canPublishRefresh(_ app: AppStore, revision: UUID,cycle: Int? = nil) -> Bool {
        !app.busy && !app.network.sleeping && !app.shuttingDown && !Task.isCancelled && revision == app.coordinator.configurationRevision && (cycle == nil || cycle == app.network.sleepCycle)
    }
    func refresh(_ app: AppStore, force: Bool = true,now: Date = Date()) async {
        let label = app.helper.label
        if app.serviceLabel != label { app.serviceLabel = label }
        app.observeServiceInstallation()
        guard !app.busy,!app.network.sleeping,!app.shuttingDown,!self.refreshing else {
            if force { self.refreshPending = true; self.forceRefreshPending = true }
            return
        }
        if app.lifecycle.pendingServiceRefresh,Date() >= app.lifecycle.nextServiceRefresh {
            await app.refreshInstalledService()
            return
        }
        guard app.coreReady else {
            if app.recovery.reason != nil { await app.recoverLocalCore() }
            return
        }
        self.refreshing = true
        let immediate = force || self.forceRefreshPending
        self.refreshPending = false
        self.forceRefreshPending = false
        defer {
            self.refreshing = false
            if self.refreshPending { app.requestRefresh() }
        }
        let revision = app.coordinator.configurationRevision,cycle = app.network.sleepCycle
        let nodeInterval: TimeInterval = self.mainWindowVisible && (app.page == .overview || app.page == .proxies || app.page == .checks) ? 2:10
        let needsNodes = immediate || now.timeIntervalSince(self.lastNodeRefresh) >= nodeInterval
        let needsConnections = self.mainWindowVisible && app.page == .connections
        let needsRules = self.mainWindowVisible && app.page == .rules && (immediate || now.timeIntervalSince(self.lastRuleRefresh) >= 30)
        do {
            var versionError: Error?
            do {
                let version = try await app.api.version(timeout:3)
                guard app.canPublishRefresh(revision:revision,cycle:cycle) else { return }
                if version != app.coreVersion { app.coreVersion = version }
            } catch is CancellationError { return }
            catch let err as URLError where err.code == .cancelled { return }
            catch { versionError = error }
            guard app.canPublishRefresh(revision:revision,cycle:cycle) else { return }
            if versionError == nil { healthFailures = 0 }
            var confirmedStopped = false
            if !app.helperActive || !app.database.settings.systemProxy { leaseUnconfirmedSince = nil }
            if app.helperActive {
                if let status = try? await app.helper.send(HelperRequest(action:"status"),responseTimeout:3) {
                    guard app.canPublishRefresh(revision:revision,cycle:cycle) else { return }
                    leaseUnconfirmedSince = nil
                    if status.networkOwnershipLost == true { throw NetworkOwnershipError.lost }
                    app.updateServiceSnapshot(running:status.running,canRollbackGeo:status.canRollbackGeo ?? false)
                    if await checkLease(app,status:status,now:now,controllerReady:versionError == nil) { return }
                    confirmedStopped = !status.running
                } else if app.database.settings.systemProxy, app.canPublishRefresh(revision:revision,cycle:cycle) {
                    let uptime = ProcessInfo.processInfo.systemUptime
                    if pendingProxyRelease { await retryRelease(app); return }
                    if let since = leaseUnconfirmedSince,uptime - since >= 10 {
                        leaseUnconfirmedSince = nil
                        app.network.noteLeaseLoss(app,unconfirmed:true)
                        await retryRelease(app)
                        return
                    }
                    if leaseUnconfirmedSince == nil { leaseUnconfirmedSince = uptime }
                }
                if pendingProxyRelease,!confirmedStopped,app.canPublishRefresh(revision:revision,cycle:cycle) {
                    await retryRelease(app)
                    return
                }
            } else if let runner = app.runner,versionError != nil { confirmedStopped = !(await runner.running) }
            guard app.canPublishRefresh(revision:revision,cycle:cycle) else { return }
            if confirmedStopped {
                app.busy = true
                defer { app.busy = false }
                await app.network.handleRuntimeInterruption(app,LumaError.message(L10n.t("app.error.helper_core_stopped")),confirmedExit:true)
                return
            }
            if let versionError {
                self.healthFailures += 1
                // An unreachable controller is not proof that the privileged
                // child exited. Only restart it on a confirmed stopped status.
                if app.helperActive {
                    if healthFailures == 3 {
                        app.appendLog(level:"warning",source:L10n.t("log.source.network_recovery"),message:Redactor.clean(versionError.localizedDescription))
                    }
                    return
                }
                if self.healthFailures < 3 { return }
                throw versionError
            }
            if needsNodes,let freshProxies = try? await app.api.proxies() {
                var providers = self.cachedProviders
                let refreshProviders = immediate || now.timeIntervalSince(self.lastProviderRefresh) >= 30
                var providerResult: [String:Provider]?
                if refreshProviders { providerResult = try? await app.api.providers() }
                if let providerResult { providers = providerResult }
                guard app.canPublishRefresh(revision:revision,cycle:cycle) else { return }
                if providerResult != nil { self.cachedProviders = providers; self.lastProviderRefresh = now }
                var availableProxies = freshProxies
                for (name, provider) in providers where provider.vehicleType != "Compatible" {
                    for providerNode in provider.proxies ?? [] where availableProxies[providerNode.name]?.isGroup != true {
                        // Keep live delay/alive values if /proxies includes the
                        // node; cached providers only supply missing metadata.
                        var node = availableProxies[providerNode.name] ?? providerNode
                        node.providerName = name
                        availableProxies[node.name] = node
                    }
                }
                app.proxies = availableProxies
                app.serviceChecks.routesChanged(availableProxies,providers:providers)
                if app.page == .checks { app.serviceChecks.refresh(app) }
                self.lastNodeRefresh = now
            }
            if needsConnections,let response = try? await app.api.connections() {
                guard app.canPublishRefresh(revision:revision,cycle:cycle),self.mainWindowVisible,app.page == .connections else { return }
                let result = await ConnectionProcesses.enrich(response.connections ?? [],mixedPort:app.database.settings.mixedPort,cached:self.connectionProcessCache)
                guard app.canPublishRefresh(revision:revision,cycle:cycle),self.mainWindowVisible,app.page == .connections else { return }
                self.connectionProcessCache = result.cache
                app.connections = result.connections
            }
            if needsRules,let rules = try? await app.api.rules() {
                guard app.canPublishRefresh(revision:revision,cycle:cycle) else { return }
                app.liveRules = rules
                self.lastRuleRefresh = now
            }
        } catch {
            // An observation started before a configuration change is stale.
            // It must never stop the new core or undo the user's new settings.
            guard app.canPublishRefresh(revision:revision,cycle:cycle) else { return }
            app.busy = true
            defer { app.busy = false }
            await app.handleRuntimeInterruption(error)
        }
    }

    func restartStreams(_ app: AppStore) {
        app.trafficTask?.cancel(); app.logTask?.cancel()
        let generation = UUID(); self.streamGeneration = generation
        app.logStreamAvailable = false
        guard app.coreReady,!app.network.sleeping,!app.shuttingDown else { return }
        let client = app.api
        app.trafficTask = Task { [weak app] in await app?.observeStream("traffic",client:client,generation:generation) }
        app.logTask = Task { [weak app] in await app?.observeStream("logs",client:client,generation:generation) }
    }
    func observeStream(_ app: AppStore, _ endpoint: String,client: MihomoAPI,generation: UUID) async {
        var delay: UInt64 = 1
        var disconnected = false
        func current() -> Bool { !Task.isCancelled && app.coreReady && !app.network.sleeping && !app.shuttingDown && self.streamGeneration == generation }
        while current() {
            let began = ProcessInfo.processInfo.systemUptime
            do {
                try await client.stream(endpoint) { [weak app] data in
                    guard let app else { return }
                    await MainActor.run {
                        guard !Task.isCancelled,app.coreReady,!app.network.sleeping,!app.shuttingDown,self.streamGeneration == generation else { return }
                        if endpoint == "traffic",let sample = try? JSONDecoder().decode(Traffic.self,from:data) {
                            app.traffic = sample; app.trafficHistory.append(sample)
                            if app.trafficHistory.count > 60 { app.trafficHistory.removeFirst() }
                        } else if endpoint == "logs",let object = try? JSONSerialization.jsonObject(with:data) as? [String:String],let text = object["payload"] {
                            app.logStreamAvailable = true
                            app.appendLog(level:object["type"] ?? "info",source:L10n.t("log.source.core"),message:text)
                        }
                    }
                }
            } catch is CancellationError { return }
            catch { if !current() { return } }
            guard current() else { return }
            if endpoint == "logs" { app.logStreamAvailable = false }
            if !disconnected {
                app.appendLog(level:"warning",source:endpoint == "traffic" ? L10n.t("log.source.traffic") : L10n.t("log.source.logs"),message:L10n.t("app.log.stream_reconnecting"))
                disconnected = true
            }
            if ProcessInfo.processInfo.systemUptime-began >= 10 { delay = 1; disconnected = false }
            do { try await Task.sleep(nanoseconds:delay*1_000_000_000) } catch { return }
            delay = min(delay*2,16)
        }
    }
    func closeConnection(_ app: AppStore, _ id: String?) { app.perform { try await app.api.closeConnection(id); if let id { self.connectionProcessCache.removeValue(forKey:id) } else { self.connectionProcessCache.removeAll() }; await app.refresh() } }
    /// An explicit page entry/refresh is useful even while AppKit reports the
    /// window as occluded. Periodic polling retains its existing visibility gate.
    func refreshConnectionsSnapshot(_ app: AppStore) async {
        guard app.coreReady,!app.busy,!app.shuttingDown,!app.network.sleeping else { return }
        let cycle = app.network.sleepCycle,revision = app.coordinator.configurationRevision,port = app.database.settings.mixedPort
        guard let response = try? await app.api.connections() else { return }
        let result = await ConnectionProcesses.enrich(response.connections ?? [],mixedPort:port,cached:self.connectionProcessCache)
        guard !Task.isCancelled,app.canPublishRefresh(revision:revision,cycle:cycle),app.page == .connections else { return }
        self.connectionProcessCache = result.cache
        app.connections = result.connections
    }
}
