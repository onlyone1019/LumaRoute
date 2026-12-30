import Foundation
import ServiceManagement
import OSLog
import LumaRouteCore

@MainActor
final class ConfigurationCoordinator {
    var configurationRevision = UUID()
    let routingLogger = Logger(subsystem:"app.lumaroute.desktop",category:"RoutingSave")

    // Only the active inputs and the current operation's undo point are retained.
    // Neither contains a database handle or depends on provider downloads.
    private var active: ConfigurationRequest?
    var probeSource: String? { active?.source }
    private var undo: ConfigurationRequest?
    private var pending: (metadata:ConfigurationMetadata, composition:Bool)?
    var awaitingCommit: Bool { pending != nil }
    private var touched = false
    // The first install has no undo point. Track the running acknowledgement
    // separately from publication, which may still fail on a cache write.
    private var activated = false
    private(set) var applying = false

    // Manual updates, routing reloads and compensating replays must use
    // the actual lease state. Only restoreProxy may reacquire a missing lease.
    private func helperSettings(_ requested:NetworkSettings,for app:AppStore) -> NetworkSettings {
        var effective = requested
        if app.proxyRecovery != nil { effective.systemProxy = false }
        return effective
    }

    func rememberSelections(_ live: [String:ProxyNode]) {
        active?.selectionSnapshot = GroupSelection.capture(live)
    }

    func finishCommit() {
        pending = nil
        undo = nil
        touched = false
        activated = false
    }

    func rollback(_ app: AppStore, previous: AppDatabase, cause: Error) async throws {
        guard touched else { return }
        let checkpoint = undo
        finishCommit()
        app.database = previous
        guard !app.shuttingDown else { return }
        do {
            guard var prior = checkpoint else { throw LumaError.message(L10n.t("recovery.missing_snapshot")) }
            prior.configuration = previous
            prior.settings = previous.settings
            prior.profileID = previous.activeProfileID
            // A cancelled download cannot cancel the compensating operation.
            try await Task { @MainActor in
                _ = try await self.install(app, prior, replay: true)
            }.value
            app.appendLog(level:"warning", source:L10n.t("log.source.recovery"),
                          message:CoreApplyError(recovery:.rolledBack, original:cause).localizedDescription)
        } catch {
            active = checkpoint
            throw await unknown(app, original:cause, rollback:error)
        }
    }

    func unknown(_ app: AppStore, original: Error, rollback: Error) async -> Error {
        let failure = CoreApplyError(recovery:.stateUnknown,original:original,rollback:rollback)
        configurationRevision = UUID()
        app.coreReady = false
        app.cancelAllChecks()
        app.proxies = [:]; app.connections = []; app.liveRules = []
        app.groupOrder = []; app.ruleTargetGroups = []; app.runtime.nodeEndpoints = [:]
        app.compositionNodeIDs = [:]; app.compositionMissingChains = []
        app.lifecycle.pendingServiceRefresh = false
        app.network.retrySnapshot = active
        app.notice = L10n.t("recovery.direct")
        await Task { @MainActor in
            if let runner = app.runner, !(await runner.stop()) {
                app.appendLog(level:"error",source:L10n.t("log.source.recovery"),message:L10n.t("app.error.local_core_not_stopped"))
            }
            await app.handleRuntimeInterruption(failure)
        }.value
        let warning = L10n.t("recovery.direct")
        app.notice = warning
        return LumaError.message(warning+" "+Redactor.clean(failure.localizedDescription))
    }

    func recoverSnapshot(_ app: AppStore, _ snapshot: ConfigurationRequest, settings: NetworkSettings) async throws -> ConfigurationApplication {
        var request = snapshot
        request.settings = settings
        request.configuration = app.database
        return try await install(app, request, replay:true)
    }

    @discardableResult
    func applyConfiguration(_ app: AppStore, _ request: ConfigurationRequest) async throws -> ConfigurationApplication {
        let previous = app.database
        let revision = UUID()
        guard !applying else { throw CancellationError() }
        configurationRevision = revision
        app.serviceChecks.invalidate()
        finishCommit()
        do {
            return try await install(app, request, replay:false)
        } catch {
            guard revision == configurationRevision else { throw error }
            if app.recovery.isRunning,app.recovery.reason == .terminated {
                // There is no live predecessor to roll back to. Replaying the
                // old configuration here could dispatch a second start.
                if touched && error is HelperTransportError { app.helperActive = true }
                finishCommit()
                throw error
            }
            if let failure = error as? CoreApplyError, failure.recovery != .stateUnknown {
                finishCommit()
            } else if error is HelperTransportError && touched {
                if let undo { active = undo }
                finishCommit()
                app.helper.disconnect()
                app.helperActive = true
                throw await unknown(app, original:error, rollback:LumaError.message(L10n.t("helper.error.timeout")))
            } else if touched && (active != nil || activated) {
                try await rollback(app, previous:previous, cause:error)
            } else if touched, app.coreReady, !app.shuttingDown, (error as? CoreApplyError)?.recovery == .stateUnknown {
                throw await unknown(app,original:error,rollback:LumaError.message(L10n.t("recovery.missing_snapshot")))
            }
            throw error
        }
    }

    private func install(_ app: AppStore, _ request: ConfigurationRequest, replay: Bool) async throws -> ConfigurationApplication {
        let settings = request.settings, source = request.source, rules = request.rules, strategies = request.strategies
        let profileID = request.profileID, selectionSnapshot = request.selectionSnapshot, ruleSubscriptions = request.ruleSubscriptions
        let configuration = request.configuration, nodeSourceOperationID = request.nodeSourceOperationID
        let persistNodeSources = request.persistNodeSources, preserveLiveSelection = request.preserveLiveSelection
        try Task.checkCancellation()
        guard !app.shuttingDown else { throw CancellationError() }
        if replay { configurationRevision = UUID() }
        let revision = configurationRevision
        let cycle = app.network.sleepCycle
        var generation = app.monitor.streamGeneration
        app.monitor.healthFailures = 0
        defer {
            // Success or a newer stream owner already restarts its own streams.
            // On failure, reconnect using the settings that remain committed.
            if pending == nil, app.monitor.streamGeneration == generation { app.restartStreams() }
        }
        app.monitor.cachedProviders = [:]; app.monitor.connectionProcessCache.removeAll()
        app.monitor.lastNodeRefresh = .distantPast; app.monitor.lastProviderRefresh = .distantPast; app.monitor.lastRuleRefresh = .distantPast
        app.cancelAllChecks(); app.nodeErrors = [:]; app.testProgress = 0; app.testTotal = 0
        var state = configuration ?? app.database
        if let settings { state.settings = settings }
        let targetProfile = state.profiles.first { $0.id == (profileID ?? state.activeProfileID) }
        let compositionProfile = targetProfile?.composition != nil
        let keepSelection = preserveLiveSelection && (profileID ?? state.activeProfileID) == app.database.activeProfileID
        var liveProxies = app.proxies
        if !replay,app.coreReady,active != nil || (keepSelection && selectionSnapshot == nil) {
            do { liveProxies = try await app.api.proxies() }
            catch {
                guard !liveProxies.isEmpty || active == nil else {
                    throw CoreApplyError(recovery:.unchanged,original:error)
                }
            }
        }
        var selections:[GroupSelection]
        if let selectionSnapshot { selections = selectionSnapshot }
        else if app.coreReady && keepSelection { selections = GroupSelection.capture(liveProxies) }
        else { selections = [] }
        var proposed = settings ?? state.settings
        // Applying another profile must not turn an outstanding user request
        // into an unthrottled takeover or restart.
        if app.recovery.reason == .terminated && !app.recovery.isRunning {
            throw LumaError.message(app.recoveryStatus ?? L10n.t("recovery.running"))
        }
        let content: String?
        if replay || source != nil { content = source } else { content = try await app.activeSource(profileID,configuration:state,nodeSourceOperationID:nodeSourceOperationID) }
        let baseRules = rules ?? targetProfile?.composition?.customRules ?? state.customRules
        let customRules = request.includeSessionRoutes ? app.management.rules(for:targetProfile?.id) + baseRules : baseRules
        let strategyProfile = profileID ?? state.activeProfileID
        let groupStrategies = strategies ?? (state.groupStrategies ?? []).filter { $0.profileID == strategyProfile }
        let ruleSnapshots: [RuleSubscriptionSnapshot]
        if let ruleSubscriptions { ruleSnapshots = ruleSubscriptions }
        else { ruleSnapshots = try await app.store.ruleSubscriptionSnapshotsAsync(state,profileID:strategyProfile) }
        let initialPrepared = try await app.runner.prepareWithMetadata(source:content,settings:proposed,rules:customRules,strategies:groupStrategies,ruleSubscriptions:ruleSnapshots)
        if selectionSnapshot == nil {
            if compositionProfile {
                var effectiveChoices = state.savedChoices
                if let id = targetProfile?.id, keepSelection && app.coreReady {
                    let key = SubscriptionComposition.choiceKey(id)
                    if effectiveChoices[key] == nil, let liveNow = liveProxies[SubscriptionComposition.mainGroup]?.now {
                        effectiveChoices[key] = SubscriptionComposition.encodeChoice(liveNow,identities:app.compositionNodeIDs)
                    }
                }
                selections = initialPrepared.metadata.selections(savedChoices:effectiveChoices,profileID:targetProfile?.id)
            } else if !keepSelection || !app.coreReady {
                selections = initialPrepared.metadata.selections(savedChoices:state.savedChoices)
            }
        }
        let prepared: (yaml: String,file: URL,metadata: ConfigurationMetadata)
        if compositionProfile && !selections.isEmpty {
            prepared = try await app.runner.prepareWithMetadata(source:content,settings:proposed,rules:customRules,strategies:groupStrategies,ruleSubscriptions:ruleSnapshots,selections:selections)
        } else {
            prepared = initialPrepared
        }
        let yaml = prepared.yaml,file = prepared.file
        try await app.runner.validate(file:file)
        try Task.checkCancellation()
        guard !app.shuttingDown,self.configurationRevision == revision else { throw CancellationError() }
        guard replay || (!app.network.sleeping && cycle == app.network.sleepCycle) else { throw CancellationError() }
        applying = true
        defer { applying = false }
        if !replay {
            undo = active
            undo?.selectionSnapshot = GroupSelection.capture(liveProxies)
        }
        generation = app.monitor.streamGeneration
        app.trafficTask?.cancel(); app.logTask?.cancel()
        // Keep port ownership stable once the full service is installed. On
        // macOS, root-owned closing TCP sockets can prevent a user-owned core
        // from rebinding even after the old process has exited.
        let serviceBackend = app.helper.localInstallation.map { !$0.healthOnly } ?? (app.helper.status == .enabled)
        let needsHelper = proposed.tun || proposed.systemProxy || app.helperActive || serviceBackend
        var needsProxyRecovery = false
        let coldStart = app.lifecycle.coldStartPending && !replay && app.recovery.reason != .terminated
        if needsHelper {
            try app.helper.requireSupportedSigning()
            guard app.helper.status == .enabled else { throw LumaError.message(L10n.t("app.error.install_service_for_network")) }
            try await app.requireExtendedHelperIfNeeded(isComposition:compositionProfile,rules:customRules,ruleSubscriptions:ruleSnapshots)
            if !replay { touched = true }
            if !app.helperActive, !(await app.runner.stop()) { throw LumaError.message(L10n.t("app.error.local_core_not_stopped")) }
            if app.recovery.reason == .terminated {
                guard app.network.routeReady,cycle == app.network.sleepCycle,app.network.deferredPause == nil,
                      !app.shuttingDown,!Task.isCancelled else { throw CancellationError() }
            }
            let version = try app.coreUpdates.activationVersion()
            let effective = helperSettings(proposed,for:app)
            let result: HelperResponse
            do {
                var command = HelperRequest(action:app.helperActive ? "apply":"start",source:content,rules:customRules,settings:effective,secret:app.secret,strategies:groupStrategies,coreVersion:version,selections:selections,ruleSubscriptions:ruleSnapshots)
                command.coldStart = coldStart && command.action == "start"
                result = try await app.helper.send(command,onDispatch:{
                    if coldStart { app.lifecycle.coldStartPending = false }
                })
            } catch {
                if !(error is HelperTransportError), app.helperActive,
                   let status = try? await app.helper.send(HelperRequest(action:"status"),responseTimeout:3),
                   status.running, status.networkOwnershipLost != true,active == nil {
                    finishCommit()
                }
                throw error
            }
            app.helperActive = true; app.serviceRunning = result.running
            guard result.running else { throw LumaError.message(L10n.t("app.error.helper_core_not_running")) }
            if !replay { activated = true }
            if effective.systemProxy && result.exclusiveProxyActive != true {
                let message = L10n.t("proxy.exclusive_failed") + " " + result.message
                guard !request.waitsForCommit,!replay else { throw LumaError.message(message) }
                if app.recovery.reason == .terminated {
                    // Helper started the core, but the preference lock was busy.
                    // Keep the request and let the lease monitor retry just that part.
                    needsProxyRecovery = true
                    app.appendLog(level:"warning",source:L10n.t("log.source.network_recovery"),message:message)
                } else {
                    proposed.systemProxy = false
                    app.report(LumaError.message(message))
                    try await app.store.saveSettingsAsync(proposed)
                }
            }
        } else {
            if !replay { touched = true }
            if app.helperActive { _ = try await app.helper.send(HelperRequest(action:"stop")); app.helperActive = false; app.serviceRunning = false }
            app.lifecycle.coldStartPending = false
            try await app.runner.apply(yaml:yaml,settings:proposed,reclaim:coldStart ? PortReclamation.local:nil)
            if !replay { activated = true }
            try await GroupSelection.restore(selections,api:MihomoAPI(port:proposed.controllerPort,secret:app.secret))
        }
        if replay {
            // Recovery, including a later bounded retry, must verify the actual
            // endpoint before exposing a running status.
            let client = MihomoAPI(port:proposed.controllerPort,secret:app.secret)
            let live = try await client.proxies()
            for selection in selections {
                guard let group = live[selection.group],group.type == selection.kind,
                      (group.type == "Selector" ? group.now : group.fixed.flatMap { $0.isEmpty ? nil : $0 }) == selection.node
                else { throw LumaError.message(L10n.t("recovery.selection")) }
            }
            let response = try await client.data(["configs"])
            guard let config = try JSONSerialization.jsonObject(with:response) as? [String:Any],
                  config["mode"] as? String == proposed.mode.rawValue else {
                throw LumaError.message(L10n.t("recovery.selection"))
            }
            app.proxies = live
        }
        var result = ConfigurationApplication()
        if compositionProfile,let id = targetProfile?.id,let content {
            if !replay {
                let batch = try await app.configurationLoader.takeNodeSources(profileID:id,source:content,operationID:nodeSourceOperationID)
                if persistNodeSources && !request.waitsForCommit {
                    try await app.store.saveNodeSourcesAsync(profileID:id,changes:batch.changes)
                } else {
                    result.nodeSources[id] = batch.changes
                }
                result.warning = app.nodeSourceWarning(batch.stale)
            }
            result.nodeCount = prepared.metadata.nodeIdentities.count
        }
        guard !app.shuttingDown, revision == configurationRevision else { throw CancellationError() }
        active = ConfigurationRequest(settings:proposed,source:content,rules:baseRules,strategies:groupStrategies,
            profileID:strategyProfile,selectionSnapshot:selections,ruleSubscriptions:ruleSnapshots,
            persistNodeSources:false, preserveLiveSelection:false)
        pending = (prepared.metadata,compositionProfile)
        if !replay && (request.waitsForCommit || !persistNodeSources) { return result }
        if needsProxyRecovery { app.proxyRecovery = ProxyRecovery() }
        app.database.settings = proposed
        await publish(app)
        if persistNodeSources,let warning = result.warning { app.notice = warning }
        return result
    }

    /// Called on the same actor turn as the successful SQLite return. During
    /// the transaction, the UI retains the last committed profile and groups.
    func confirm(_ app: AppStore, _ database: AppDatabase) async {
        app.database = database
        await publish(app)
        finishCommit()
    }

    private func publish(_ app: AppStore) async {
        guard let pending else { return }
        self.pending = nil
        let metadata = pending.metadata
        app.compositionNodeIDs = pending.composition ? metadata.nodeIdentities : [:]
        app.compositionMissingChains = pending.composition ? Set(metadata.missingChains) : []
        app.groupOrder = metadata.groupOrder
        app.runtime.nodeEndpoints = metadata.nodeEndpoints
        app.ruleTargetGroups = metadata.ruleTargetGroups
        guard !app.shuttingDown else { return }
        app.coreReady = true
        if !app.database.settings.systemProxy { app.proxyRecovery = nil }
        if !app.recovery.isRunning { app.network.retrySnapshot = nil }
        app.recovery.configurationApplied()
        app.restartStreams()
        await app.refresh()
    }

    func requireExtendedHelperIfNeeded(_ app: AppStore, isComposition: Bool,rules: [CustomRule],ruleSubscriptions: [RuleSubscriptionSnapshot]) async throws {
        // Composition mode requires extended Helper support (GEO rules, named chain rule-set targets,
        // and rule-subscription insertion ahead of built-in CN direct). On single-subscription profiles,
        // chains are ordinary select groups supported by older Helpers unless GEOIP/GEOSITE rules are enabled.
        let needsExtended = isComposition
            || rules.contains(where:{ $0.enabled && ["GEOIP","GEOSITE"].contains($0.type) })
        guard needsExtended else { return }
        let status = try await app.helper.send(HelperRequest(action:"status"))
        guard status.supportsExtendedRouting == true else {
            throw LumaError.message(L10n.t("app.error.helper_outdated"))
        }
    }
    func applyRoutingConfiguration(_ app: AppStore, source: String? = nil,rules: [CustomRule]? = nil,configuration: AppDatabase? = nil, frozenRules: [RuleSubscriptionSnapshot]? = nil) async throws {
        try Task.checkCancellation()
        guard !app.shuttingDown else { throw CancellationError() }
        let state = configuration ?? app.database
        guard app.coreReady else {
            try await app.applyConfiguration(.init(source:source,rules:rules,configuration:state))
            return
        }
        guard state.activeProfileID == app.database.activeProfileID else { throw LumaError.message(L10n.t("app.error.profile_switched_rules")) }
        let revision = self.configurationRevision
        let content: String?
        if source != nil { content = source } else { content = try await app.activeSource(configuration:state) }
        let profile = state.profiles.first { $0.id == state.activeProfileID }
        let baseRules = rules ?? profile?.composition?.customRules ?? state.customRules
        let effectiveRules = app.management.rules(for:profile?.id) + baseRules
        let strategies = (state.groupStrategies ?? []).filter { $0.profileID == state.activeProfileID }
        let snapshots: [RuleSubscriptionSnapshot]
        if let frozenRules { snapshots = frozenRules }
        else { snapshots = try await app.store.ruleSubscriptionSnapshotsAsync(state,profileID:state.activeProfileID) }
        try Task.checkCancellation()
        guard !app.shuttingDown,revision == self.configurationRevision,state.activeProfileID == app.database.activeProfileID else { throw CancellationError() }
        self.configurationRevision = UUID()
        app.serviceChecks.invalidate()
        if app.helperActive {
            try await app.requireExtendedHelperIfNeeded(isComposition:profile?.composition != nil,rules:effectiveRules,ruleSubscriptions:snapshots)
            do {
                let result = try await app.helper.send(HelperRequest(action:"apply-routing",source:content,rules:effectiveRules,settings:helperSettings(state.settings,for:app),secret:app.secret,strategies:strategies,coreVersion:app.coreUpdates.activationVersion(),ruleSubscriptions:snapshots))
                app.serviceRunning = result.running
                if !result.running {
                    throw LumaError.message(L10n.t("app.error.helper_core_not_running"))
                }
            } catch {
                if error is HelperTransportError {
                    // Disconnect XPC so HelperController records pendingStops and tears down
                    // any late-succeeding apply-routing before an unpersisted ruleset can run.
                    app.helper.disconnect()
                    await app.handleRuntimeInterruption(error)
                } else {
                    let status = try? await app.helper.send(HelperRequest(action:"status"))
                    if status?.running != true {
                        if status == nil { app.helper.disconnect() }
                        await app.handleRuntimeInterruption(error)
                    }
                }
                throw error
            }
        } else {
            do {
                try await app.runner.updateRouting(source:content,settings:state.settings,rules:effectiveRules,strategies:strategies,ruleSubscriptions:snapshots)
            } catch {
                let applyError = error as? CoreApplyError
                let stillRunning = await app.runner.running
                if applyError?.recovery == .stateUnknown || !stillRunning {
                    if stillRunning { _ = await app.runner.stop() }
                    await app.handleRuntimeInterruption(error)
                }
                throw error
            }
        }
        active?.source = content
        active?.rules = baseRules
        active?.ruleSubscriptions = snapshots
        app.monitor.healthFailures = 0
        app.monitor.lastRuleRefresh = .distantPast
        // Keep traffic/log streams, node measurements and provider metadata alive.
        if !app.busy,app.page == .rules,let fresh = try? await app.api.rules() { app.liveRules = fresh; app.monitor.lastRuleRefresh = Date() }
    }
    func applyRules(_ app: AppStore, _ rules: [CustomRule], groups: [CustomRuleGroup]? = nil) async throws {
        for rule in rules where rule.enabled { try rule.validate() }
        if let groups { try CustomRuleGroup.validateAll(groups) }
        let previous = app.database
        let before = active
        var applied = false
        do {
            try await app.applyRoutingConfiguration(rules:rules)
            applied = true
            var next = previous
            if let index = next.profiles.firstIndex(where:{$0.id == next.activeProfileID}),next.profiles[index].composition != nil {
                next.profiles[index].composition?.customRules = rules
                if let groups { next.profiles[index].composition?.customRuleGroups = groups }
            } else {
                next.customRules = rules
                if let groups { next.customRuleGroups = groups }
            }
            try await app.store.saveAsync(next)
            app.database = next
            if app.page == .rules { app.requestRefresh() }
        }
        catch {
            let interruptedSettings = app.database.settings
            app.database = previous
            if !app.coreReady {
                app.database.settings.tun = interruptedSettings.tun
                app.database.settings.systemProxy = interruptedSettings.systemProxy
            }
            if applied {
                do {
                    try await applyRoutingConfiguration(app,source:before?.source,configuration:previous, frozenRules:before?.ruleSubscriptions)
                } catch let rollbackError {
                    active = before
                    throw await unknown(app, original:error, rollback:rollbackError)
                }
            }
            throw error
        }
    }
}
