import AppKit
import Combine
import Foundation
import ServiceManagement
import Network
import OSLog
import LumaRouteCore

enum AppPage: String, CaseIterable, Identifiable {
    case overview = "概览", subscriptions = "订阅", proxies = "代理", checks = "检测", connections = "连接", rules = "规则", logs = "日志", settings = "设置"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return L10n.t("nav.overview")
        case .subscriptions: return L10n.t("nav.subscriptions")
        case .proxies: return L10n.t("nav.proxies")
        case .checks: return L10n.t("nav.checks")
        case .connections: return L10n.t("nav.connections")
        case .rules: return L10n.t("nav.rules")
        case .logs: return L10n.t("nav.logs")
        case .settings: return L10n.t("nav.settings")
        }
    }
    var icon: String {
        switch self { case .overview:return "gauge.with.dots.needle.50percent"; case .subscriptions:return "tray.full"; case .proxies:return "network"; case .checks:return "checkmark.shield"; case .connections:return "arrow.left.arrow.right"; case .rules:return "arrow.triangle.branch"; case .logs:return "doc.plaintext"; case .settings:return "gearshape" }
    }
}
struct ConfigurationApplication {
    var nodeCount = 0
    var nodeSources: [UUID:NodeSourceChanges] = [:]
    var warning: String? = nil
}

@MainActor
final class AppStore: ObservableObject {
    let coordinator = ConfigurationCoordinator()
    let lifecycle = RuntimeCoordinator()
    let management = NetworkManager()
    let network = NetworkRecoveryCoordinator()
    let subscriptions = SubscriptionManager()
    let monitor = RuntimeMonitor()
    let latency = LatencyTestManager()
    let serviceChecks = ServiceCheckManager()
    let preferences = PreferenceCoordinator()
    @Published var database = AppDatabase()
    @Published var page: AppPage = .overview {
        didSet { if page != oldValue { requestRefresh() } }
    }
    @Published var settingsTab = "通用"
    @Published var addingSubscription = false
    @Published var showingSessionRoutes = false
    @Published var showingDiagnostics = false
    @Published var coreReady = false { didSet { if coreReady != oldValue { management.event(L10n.t(coreReady ? "nm.ready" : "status.not_running"),kind:.core) } } }
    @Published var coreVersion = L10n.t("status.not_running")
    var proxies:[String:ProxyNode] {
        get { runtime.proxies }
        set { if runtime.proxies != newValue { runtime.proxies = newValue; menuStateDidChange.send() } }
    }
    @Published var groupOrder: [String] = []
    @Published var ruleTargetGroups: [String] = []
    @Published var compositionNodeIDs: [String:String] = [:]
    @Published var compositionMissingChains: Set<String> = []
    let runtime = RuntimeData()
    let menuStateDidChange = PassthroughSubject<Void,Never>()
    var connections:[LiveConnection] { get { runtime.connections } set { if runtime.connections != newValue { runtime.connections = newValue } } }
    var liveRules:[LiveRule] { get { runtime.liveRules } set { if runtime.liveRules != newValue { runtime.liveRules = newValue } } }
    var traffic:Traffic {
        get { runtime.traffic }
        set { if runtime.traffic != newValue { runtime.traffic = newValue; menuStateDidChange.send() } }
    }
    var trafficHistory:[Traffic] { get { runtime.trafficHistory } set { if runtime.trafficHistory != newValue { runtime.trafficHistory = newValue } } }
    var logs:[LogEntry] { get { runtime.logs } set { runtime.logs = newValue } }
    @Published var error: String?
    @Published var busyMessage: String?
    @Published var busy = false {
        didSet {
            guard !busy else { return }
            coordinator.finishCommit()
            if network.drainPause(self) { return }
            if network.pendingRecheck {
                network.pendingRecheck = false
                if recoveringTakeover {
                    recovery.allowImmediateRetry()
                    proxyRecovery?.retryNow()
                    monitor.refreshPending = true
                }
            }
            if network.pendingPostBusyNetworkResume,!network.sleeping {
                let reset = network.pendingPostBusyConnectionReset; network.pendingPostBusyNetworkResume = false; network.pendingPostBusyConnectionReset = false
                network.postBusyResumeTask?.cancel()
                network.postBusyResumeTask = Task { [weak self] in guard !Task.isCancelled,let self,!network.sleeping else { return }; await self.resumeAfterNetworkChange(resetConnections:reset) }
            } else if monitor.refreshPending { requestRefresh() }
        }
    }
    @Published var serviceLabel = L10n.t("helper.status.not_installed")
    @Published var serviceRunning = false
    @Published var serviceInstalling = false
    var testProgress:Int { get { runtime.testProgress } set { runtime.testProgress = newValue } }
    var testTotal:Int { get { runtime.testTotal } set { runtime.testTotal = newValue } }
    var testRunning:Bool { get { runtime.testRunning } set { runtime.testRunning = newValue } }
    var nodeErrors:[String:String] { get { runtime.nodeErrors } set { runtime.nodeErrors = newValue } }
    @Published var notice: String? {
        didSet {
            noticeDismissTask?.cancel()
            noticeDismissTask = nil
            guard notice != nil else { return }
            noticeDismissTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.notice = nil
            }
        }
    }
    private var noticeDismissTask: Task<Void,Never>?
    @Published var availableCore: CoreRelease?
    @Published var checkingAppUpdate = false
    @Published var appUpdateMessage: String?
    var appUpdateCheck: (() -> Void)?
    var relaunchApp: (() -> Void)?
    var appUpdateTargetBuild: Int?
    var applicationVersion: AppVersion? { VersionInfo.current.application }
    var subscriptionVersionInfo: VersionInfo {
        let selected = (try? coreUpdates?.selection())?.active?.release.version
        return VersionInfo(coreVersion:coreReady ? coreVersion:selected)
    }
    @Published var canRollbackCore = false
    @Published var canRollbackGeo = false
    @Published var serviceSetup: NetworkServiceSetup = .ready
    var serviceSetupButton: String { serviceSetup == .update ? L10n.t("banner.service.update_button") : L10n.t("banner.service.enable_title") }
    var coreUpdates: CoreUpdates!
    var store: LocalStore!
    var runner: CoreRunner!
    let helper = HelperClient()
    var secret = ""
    var helperActive = false
    var refreshTask: Task<Void,Never>?
    var trafficTask: Task<Void,Never>?
    var logTask: Task<Void,Never>?
    var testTask: Task<Void,Never>?
    var updatingRuleSubscriptions: Set<UUID> = []
    var shuttingDown = false
    var recovery = CoreRecoveryState()
    @Published var proxyRecovery: ProxyRecovery?
    var logStreamAvailable = false
    let configurationLoader = ConfigurationLoader()
    private var pendingLogs:[LogEntry] = []
    private var logFlushTask:Task<Void,Never>?
    var updatingProfiles: Set<UUID> { subscriptions.updatingProfiles }
    var api: MihomoAPI { MihomoAPI(port:database.settings.controllerPort,secret:secret) }
    var activeProfile: Profile? { database.profiles.first { $0.id == database.activeProfileID } }
    var isComposition: Bool { activeProfile?.composition != nil }
    var canRefreshSubscriptions: Bool { (isComposition && coreReady) || database.profiles.contains(where:\.isRemote) }
    var currentCustomRules: [CustomRule] { activeProfile?.composition?.customRules ?? database.customRules }
    var currentCustomRuleGroups: [CustomRuleGroup] {
        if let composition = activeProfile?.composition { return composition.customRuleGroups }
        return database.customRuleGroups
    }
    var subscriptionProfiles: [Profile] { database.profiles.filter { $0.composition == nil } }
    func includesActiveProfile(_ id: UUID) -> Bool {
        database.activeProfileID == id || activeProfile?.composition?.profileIDs.contains(id) == true
    }
    var groups: [ProxyNode] {
        let nodes = proxies
        let known = Set(groupOrder)
        func visible(_ node: ProxyNode) -> Bool { node.isGroup && node.hidden != true && node.name != "GLOBAL" }
        let ordered = groupOrder.compactMap { nodes[$0] }.filter(visible)
        let sourceGroups = ordered + nodes.values.filter { visible($0) && !known.contains($0.name) }.sorted { $0.name < $1.name }
        if database.settings.mode == .global,!isComposition,let global = proxies["GLOBAL"] { return [global]+sourceGroups }
        return sourceGroups
    }
    func selectionChain(for group: ProxyNode) -> String {
        var names: [String] = []
        var visited: Set<String> = [group.name]
        var next = group.now
        while let name = next, visited.insert(name).inserted {
            names.append(name)
            next = proxies[name]?.isGroup == true ? proxies[name]?.now : nil
        }
        return names.isEmpty ? L10n.t("app.selection.by_group") : names.map(L10n.displayGroupName).joined(separator:" → ")
    }
    var recoveryStatus: String? {
        if let proxyRecovery, database.settings.systemProxy {
            return L10n.t(proxyRecovery.exhausted ? "recovery.failed" : "recovery.running")
        }
        guard recovery.reason != nil else { return nil }
        return L10n.t(recovery.exhausted ? "recovery.failed" : "recovery.running")
    }
    var connected: Bool { coreReady && !shuttingDown && recovery.reason == nil && (database.settings.tun || (database.settings.systemProxy && proxyRecovery == nil)) }
    var recoveringTakeover: Bool {
        (proxyRecovery != nil || recovery.reason == .terminated) && (database.settings.tun || database.settings.systemProxy)
    }
    var canPause: Bool { connected || recoveringTakeover }
    var activeNode: String {
        guard coreReady else { return L10n.t("status.not_selected") }
        if database.settings.mode == .direct { return "DIRECT" }
        if database.settings.mode == .global,!isComposition { return proxies["GLOBAL"]?.now ?? L10n.t("status.not_selected") }
        return proxies[SubscriptionComposition.mainGroup]?.now ?? proxies["默认代理"]?.now ?? groups.first?.now ?? L10n.t("status.not_selected")
    }

    func appendLog(level: String = "info",source: String,message: String) {
        enqueueLogs(message.split(whereSeparator:\.isNewline).map { LogEntry(level:level,source:source,message:String($0)) })
    }
    func enqueueLogs(_ entries: [LogEntry]) {
        pendingLogs.append(contentsOf:entries)
        if pendingLogs.count > 2000 { pendingLogs.removeFirst(pendingLogs.count-2000) }
        guard logFlushTask == nil else { return }
        logFlushTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds:150_000_000) } catch { return }
            self?.flushLogs()
        }
    }
    func flushLogs() {
        logFlushTask?.cancel(); logFlushTask = nil
        guard !pendingLogs.isEmpty else { return }
        var entries = logs
        entries.append(contentsOf:pendingLogs); pendingLogs.removeAll(keepingCapacity:true)
        if entries.count > 2000 { entries.removeFirst(entries.count-2000) }
        logs = entries
    }
    func captureKernelOutput(_ text: RedactedLogMessage) {
        guard !coreReady || !logStreamAvailable else { return }
        enqueueLogs(text.lines.map { line in
            let value = line.text
            let level = value.contains("level=error") ? "error":value.contains("level=warning") ? "warning":"info"
            return LogEntry(level:level,source:L10n.t("log.source.core"),message:line)
        })
    }
    func report(_ caught: Error,source: String = L10n.t("log.source.app")) {
        let text = Redactor.clean(caught.localizedDescription)
        error = text; appendLog(level:"error",source:source,message:text)
    }
    private(set) var operation: Task<Void,Never>?
    var phase: RuntimeCoordinator.Phase { lifecycle.phase(self) }

    var initialized: Bool { store != nil && runner != nil }
    func initializedStore() throws -> LocalStore {
        guard let store,runner != nil else { throw LumaError.message(L10n.t("app.error.initialization_required")) }
        return store
    }

    func perform(_ label: String? = nil, _ operation: @escaping () async throws -> Void) {
        guard !busy,!shuttingDown,!network.sleeping else { return }
        do { _ = try initializedStore() }
        catch { report(error); return }
        busy = true
        busyMessage = label
        self.operation = Task { defer { self.operation = nil; busy = false; busyMessage = nil }; do { try await operation() } catch is CancellationError {} catch { report(error) } }
    }
    func activeSource(_ id: UUID? = nil,configuration: AppDatabase? = nil,overrides: [UUID:String] = [:],providerRefresh: NodeSourceRefresh = .cached,nodeSourceDraftID: UUID? = nil,nodeSourceOperationID: UUID? = nil,sourceStore: LocalStore? = nil) async throws -> String? {
        try await configurationLoader.source(id,configuration:configuration ?? database,store:sourceStore ?? store,overrides:overrides,
            providerRefresh:providerRefresh,localProxyPort:coreReady ? database.settings.mixedPort:nil,nodeSourceDraftID:nodeSourceDraftID,nodeSourceOperationID:nodeSourceOperationID)
    }
    func toggleConnection() {
        if canPause { setNetwork(tun:false,systemProxy:false) }
        else if activeProfile == nil { page = .subscriptions; notice = L10n.t("app.notice.import_profile_first") }
        else { setNetwork(systemProxy:true) }
    }
    func strategy(for group: String) -> GroupStrategy? {
        guard let profileID = database.activeProfileID else { return nil }
        return (database.groupStrategies ?? []).first { $0.profileID == profileID && $0.group == group }
    }
    func checkAppUpdate() async {
        guard let appUpdateCheck else { appUpdateMessage = L10n.t("app.updater.not_ready"); return }
        appUpdateCheck()
    }
    func checkCoreUpdate() async throws {
        availableCore = try await CoreRelease.latest()
        notice = availableCore?.version == coreVersion ? L10n.t("app.notice.core_up_to_date") : L10n.t("app.notice.core_update_found")
    }
    func exportDiagnostics(to url: URL) throws {
        flushLogs()
        try Data(VersionInfo.current.diagnostics(logs:logs,coreStatus:coreVersion).utf8).write(to:url,options:.atomic)
    }
    var refreshing: Bool { monitor.refreshing }
    func prepareAppUpdateRestart() async throws {
        guard let target = appUpdateTargetBuild else { return }
        guard !busy,!recovery.isRunning,!serviceInstalling,subscriptions.updatingProfiles.isEmpty,updatingRuleSubscriptions.isEmpty else {
            throw LumaError.message(L10n.t("app.error.update_busy"))
        }
        busy = true
        serviceChecks.cancel()
        await serviceChecks.task?.value
        let handoff = AppUpdateHandoff(targetBuild:target,settings:database.settings)
        do {
            // Block new work, then let an in-flight read-only refresh observe
            // the lock and finish. A periodic heartbeat must not cancel an update.
            let deadline = Date().addingTimeInterval(15)
            while refreshing {
                guard Date() < deadline else { throw LumaError.message(L10n.t("app.error.update_refresh_busy")) }
                try await Task.sleep(nanoseconds:50_000_000)
            }
            try handoff.save(in:store.root)
            // Do not allow replacement if privileged network restoration fails.
            if helperActive {
                _ = try await helper.send(HelperRequest(action:"stop"))
                helperActive = false; serviceRunning = false; coreReady = false
            }
            guard await runner.stop() else { throw LumaError.message(L10n.t("app.error.update_core_not_stopped")) }
        } catch {
            try? AppUpdateHandoff.clear(in:store.root)
            busy = false
            throw error
        }
    }
    func proxySourceName(for node: ProxyNode) -> String {
        if isComposition {
            if node.name.hasPrefix("链式 · ") { return L10n.t("proxies.tab.chains") }
            if node.isGroup { return L10n.t("group.node.auto") }
            if node.name.hasPrefix("["),let end = node.name.firstIndex(of:"]") {
                return String(node.name[node.name.index(after:node.name.startIndex)..<end])
            }
        }
        return node.providerName ?? activeProfile?.name ?? L10n.t("proxy_source.profile")
    }

    func chainEndpointName(_ name: String,identity: String?) -> String {
        guard isComposition,let identity else { return name }
        return compositionNodeIDs.first { $0.value == identity }?.key ?? name
    }

    func nodeSourceWarning(_ sources: [String]) -> String? {
        guard !sources.isEmpty else { return nil }
        appendLog(level:"warning",source:L10n.t("log.source.node_source"),message:L10n.f("app.log.node_source_fallback", Redactor.clean(sources.joined(separator:", "))))
        return L10n.t("app.warning.partial_node_sources")
    }
    @discardableResult func applyConfiguration(_ request: ConfigurationRequest = .init()) async throws -> ConfigurationApplication { try await coordinator.applyConfiguration(self, request) }
    func requireExtendedHelperIfNeeded(isComposition: Bool,rules: [CustomRule],ruleSubscriptions: [RuleSubscriptionSnapshot]) async throws { try await coordinator.requireExtendedHelperIfNeeded(self, isComposition:isComposition,rules:rules,ruleSubscriptions:ruleSubscriptions) }
    func applyRoutingConfiguration(source: String? = nil,rules: [CustomRule]? = nil,configuration: AppDatabase? = nil) async throws { try await coordinator.applyRoutingConfiguration(self, source:source,rules:rules,configuration:configuration) }
    func applyRules(_ rules: [CustomRule], groups: [CustomRuleGroup]? = nil) async throws { try await coordinator.applyRules(self, rules,groups:groups) }
    func bootstrap() async { await lifecycle.bootstrap(self) }
    func updateServiceSnapshot(running: Bool,canRollbackGeo: Bool) { lifecycle.updateServiceSnapshot(self, running:running,canRollbackGeo:canRollbackGeo) }
    func observeServiceInstallation() { lifecycle.observeServiceInstallation(self) }
    func refreshInstalledService() async { await lifecycle.refreshInstalledService(self) }
    func installService(networkReady:Bool = false) { lifecycle.installService(self, networkReady:networkReady) }
    func authorizeService(networkReady: Bool) async throws { try await lifecycle.authorizeService(self, networkReady:networkReady) }
    func updateGeoData(rollback: Bool = false) async throws { try await lifecycle.updateGeoData(self, rollback:rollback) }
    func switchCore(to artifact: CoreArtifact?) async throws { try await lifecycle.switchCore(self, to:artifact) }
    func uninstallService() { lifecycle.uninstallService(self) }
    func shutdown() async { await lifecycle.shutdown(self) }
    func startRuntimeObservation() { network.startRuntimeObservation(self) }
    func handleRuntimeInterruption(_ error: Error) async { await network.handleRuntimeInterruption(self, error) }
    func recoverLocalCore() async { await network.recoverLocalCore(self) }
    func prepareForSleep() { network.prepareForSleep(self) }
    func recheck() async { await network.recheck(self) }
    func resumeAfterNetworkChange(resetConnections: Bool = false) async { await network.resumeAfterNetworkChange(self, resetConnections:resetConnections) }
    func importSubscription(name: String,link: String,userAgent: String,downloadRoute: SubscriptionDownloadRoute) async throws { try await subscriptions.importSubscription(self, name:name,link:link,userAgent:userAgent,downloadRoute:downloadRoute) }
    func importRemote(name: String,url: String,userAgent: String = "",downloadRoute: SubscriptionDownloadRoute = .direct) async throws { try await subscriptions.importRemote(self, name:name,url:url,userAgent:userAgent,downloadRoute:downloadRoute) }
    func importFile(_ url: URL) async throws { try await subscriptions.importFile(self, url) }
    func importLocalProfile(name: String,content: String) async throws { try await subscriptions.importLocalProfile(self, name:name,content:content) }
    func commitImportedProfile(_ profile: Profile,content: String,address: String?) async throws { try await subscriptions.commitImportedProfile(self, profile,content:content,address:address) }
    @discardableResult func validateSource(_ source: String) async throws -> ConfigurationMetadata { try await subscriptions.validateSource(self, source) }
    func validateRemoteSource(_ source: String) async throws -> ConfigurationMetadata { try await subscriptions.validateRemoteSource(self, source) }
    func activate(_ profile: Profile) async throws { try await subscriptions.activate(self, profile) }
    func waitForSubscriptionCommit() async throws { try await subscriptions.waitForSubscriptionCommit(self) }
    func update(_ proposed: Profile,background: Bool = false,refreshMemberSources: Bool = false) async throws { try await subscriptions.update(self, proposed,background:background,refreshMemberSources:refreshMemberSources) }
    func updateAll() async throws { try await subscriptions.updateAll(self) }
    func updateDueSubscriptions() async { await subscriptions.updateDueSubscriptions(self) }
    func saveComposition(_ proposed: Profile,activate: Bool,nodeSourceDraftID: UUID? = nil) async throws { try await subscriptions.saveComposition(self, proposed,activate:activate,nodeSourceDraftID:nodeSourceDraftID) }
    func updateActiveSubscriptions() async throws { try await subscriptions.updateActiveSubscriptions(self) }
    func refreshCompositionSources(_ refresh: NodeSourceRefresh,background: Bool = false) async throws { try await subscriptions.refreshCompositionSources(self, refresh,background:background) }
    func updateDueCompositionSources() async { await subscriptions.updateDueCompositionSources(self) }
    func setMainWindowVisible(_ visible: Bool) { monitor.setMainWindowVisible(self, visible) }
    func requestRefresh() { monitor.requestRefresh(self) }
    func canPublishRefresh(revision: UUID,cycle: Int? = nil) -> Bool { monitor.canPublishRefresh(self, revision:revision,cycle:cycle) }
    func refresh(force: Bool = true,now: Date = Date()) async { await monitor.refresh(self, force:force,now:now) }
    func restartStreams() { monitor.restartStreams(self) }
    func observeStream(_ endpoint: String,client: MihomoAPI,generation: UUID) async { await monitor.observeStream(self, endpoint,client:client,generation:generation) }
    func closeConnection(_ id: String?) { monitor.closeConnection(self, id) }
    func refreshConnectionsSnapshot() async { await monitor.refreshConnectionsSnapshot(self) }
    func testNodes(_ nodes: [ProxyNode]) { latency.testNodes(self, nodes) }
    func cancelTests() { latency.cancelTests(self) }
    func cancelAllChecks() { cancelTests(); serviceChecks.invalidate() }
    func setMode(_ mode: RouteMode) { preferences.setMode(self, mode) }
    func setNetwork(tun: Bool? = nil,systemProxy: Bool? = nil) { preferences.setNetwork(self, tun:tun,systemProxy:systemProxy) }
    func saveSystemProxy(_ enabled: Bool) async throws { try await preferences.saveSystemProxy(self, enabled) }
    func select(group: String,node: String) { preferences.select(self, group:group,node:node) }
    func saveStrategy(_ strategy: GroupStrategy) async throws { try await preferences.saveStrategy(self, strategy) }
    func resumeAuto(group: String) { preferences.resumeAuto(self, group:group) }
    func saveSettings(_ settings: NetworkSettings) async throws { try await preferences.saveSettings(self, settings) }
}
