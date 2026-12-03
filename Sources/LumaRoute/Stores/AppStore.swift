import AppKit
import Combine
import Foundation
import ServiceManagement
import Network
import OSLog
import LumaRouteCore

enum AppPage: String, CaseIterable, Identifiable {
    case overview = "概览", subscriptions = "订阅", proxies = "代理", connections = "连接", rules = "规则", logs = "日志", settings = "设置"
    var id: String { rawValue }
    var icon: String {
        switch self { case .overview:return "gauge.with.dots.needle.50percent"; case .subscriptions:return "tray.full"; case .proxies:return "network"; case .connections:return "arrow.left.arrow.right"; case .rules:return "arrow.triangle.branch"; case .logs:return "doc.plaintext"; case .settings:return "gearshape" }
    }
}
// Keep a named result: the tuple variant crashes TaskGroup completion in the
// Release AppStore regression on the current toolchain (check_latency_batch.py).
private struct NodeTestResult: Sendable {
    let name: String
    let delay: Int?
    let error: String?
}

struct ConfigurationApplication {
    var nodeSources: [UUID:NodeSourceChanges] = [:]
    var warning: String? = nil
}

@MainActor
final class AppStore: ObservableObject {
    @Published var database = AppDatabase()
    @Published var page: AppPage = .overview {
        didSet { if page != oldValue { requestRefresh() } }
    }
    @Published var settingsTab = "网络"
    @Published var addingSubscription = false
    @Published var coreReady = false
    @Published var coreVersion = "尚未运行"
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
    @Published var busy = false {
        didSet { if !busy && refreshPending { requestRefresh() } }
    }
    @Published var serviceLabel = "未安装"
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
    var appUpdateTargetBuild: Int?
    var applicationVersion: AppVersion? { VersionInfo.current.application }
    private var subscriptionVersionInfo: VersionInfo {
        let selected = (try? coreUpdates?.selection())?.active?.release.version
        return VersionInfo(coreVersion:coreReady ? coreVersion:selected)
    }
    @Published var canRollbackCore = false
    @Published var canRollbackGeo = false
    @Published var serviceSetup: NetworkServiceSetup = .ready
    private var pendingServiceSettings: NetworkSettings?
    var serviceSetupButton: String { serviceSetup == .update ? "完成更新":"启用网络功能" }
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
    private var subscriptionTask: Task<Void,Never>?
    var updatingProfiles: Set<UUID> = []
    var updatingRuleSubscriptions: Set<UUID> = []
    private var streamGeneration = UUID()
    private var healthFailures = 0
    private var testGeneration = UUID()
    var shuttingDown = false
    private var sleeping = false
    private var recovery = CoreRecoveryState()
    private var pathMonitor: NWPathMonitor?
    private var lastPathFingerprint: String?
    private var bootstrapping = false
    private var logStreamAvailable = false
    private var configurationRevision = UUID()
    private var refreshing = false
    private var refreshPending = false
    private var forceRefreshPending = false
    private var refreshScheduled = false
    private var mainWindowVisible = false
    private var lastNodeRefresh = Date.distantPast
    private var lastProviderRefresh = Date.distantPast
    private var lastRuleRefresh = Date.distantPast
    private var cachedProviders: [String:Provider] = [:]
    private var observedServiceState: HelperClient.InstallationState?
    private var pendingServiceRefresh = false
    private var serviceRefreshAttempts = 0
    private var nextServiceRefresh = Date.distantPast
    private var serviceInstallationDeadline: Date?
    private var serviceFailureMessage: String?
    private let serviceLogger = Logger(subsystem:"app.lumaroute.desktop",category:"ServiceInstallation")
    private let systemProxyLogger = Logger(subsystem:"app.lumaroute.desktop",category:"SystemProxy")
    private let routingLogger = Logger(subsystem:"app.lumaroute.desktop",category:"RoutingSave")
    let configurationLoader = ConfigurationLoader()
    private var pendingLogs:[LogEntry] = []
    private var logFlushTask:Task<Void,Never>?
    var api: MihomoAPI { MihomoAPI(port:database.settings.controllerPort,secret:secret) }
    var activeProfile: Profile? { database.profiles.first { $0.id == database.activeProfileID } }
    var isComposition: Bool { activeProfile?.composition != nil }
    var canRefreshSubscriptions: Bool { (isComposition && coreReady) || database.profiles.contains(where:\.isRemote) }
    var currentCustomRules: [CustomRule] { activeProfile?.composition?.customRules ?? database.customRules }
    var subscriptionProfiles: [Profile] { database.profiles.filter { $0.composition == nil } }
    func includesActiveProfile(_ id: UUID) -> Bool {
        database.activeProfileID == id || activeProfile?.composition?.profileIDs.contains(id) == true
    }
    var groups: [ProxyNode] {
        let available = proxies.values.filter { $0.isGroup && $0.hidden != true && $0.name != "GLOBAL" }
        let ordered = groupOrder.compactMap { name in available.first { $0.name == name } }
        let sourceGroups = ordered + available.filter { !groupOrder.contains($0.name) }.sorted { $0.name < $1.name }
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
        return names.isEmpty ? "按组策略选择" : names.joined(separator:" → ")
    }
    var connected: Bool { coreReady && (database.settings.tun || database.settings.systemProxy) }
    var activeNode: String {
        guard coreReady else { return "未选择" }
        if database.settings.mode == .direct { return "DIRECT" }
        if database.settings.mode == .global,!isComposition { return proxies["GLOBAL"]?.now ?? "未选择" }
        return proxies[SubscriptionComposition.mainGroup]?.now ?? proxies["默认代理"]?.now ?? groups.first?.now ?? "未选择"
    }

    func bootstrap() async {
        guard !bootstrapping,runner == nil else { return }
        bootstrapping = true; busy = true
        defer { bootstrapping = false; busy = false }
        do {
            store = try LocalStore(root:LocalStore.applicationRoot())
            database = try store.load()
            let updateRestart = try AppUpdateHandoff.take(in:store.root,currentBuild:applicationVersion?.build ?? 0)
            if let updateRestart {
                database.settings.systemProxy = updateRestart.systemProxy; database.settings.tun = updateRestart.tun
            } else if !database.settings.connectOnLaunch {
                database.settings.tun = false; database.settings.systemProxy = false
            }
            let key = "controller-secret"
            if let existing = try await store.secrets.readAsync(key) { secret = existing }
            else { secret = UUID().uuidString + UUID().uuidString; try await store.secrets.writeAsync(secret,key:key) }
            coreUpdates = try CoreUpdates(root:store.root.appendingPathComponent("cores"),bundled:CoreRunner.bundledBinary())
            try await coreUpdates.recoverPendingSwitch(runtime:store.root.appendingPathComponent("runtime"))
            canRollbackCore = try coreUpdates.selection().canRollback
            canRollbackGeo = try GeoDataUpdates(home:store.root.appendingPathComponent("runtime")).canRollback
            runner = CoreRunner(binary:try coreUpdates.currentBinary(),home:store.root.appendingPathComponent("runtime"),secret:secret)
            await runner.setLogHandler { [weak self] text in Task { @MainActor in self?.captureKernelOutput(text) } }
            serviceLabel = helper.label
            observedServiceState = helper.installationState
            // Keep watching even when the first core start fails because the
            // administrator is still approving or updating the service.
            startRuntimeObservation()
            serviceSetup = helper.networkSetup
            if updateRestart != nil,serviceSetup == .update {
                // The new build needs its own approval. Cancel leaves the existing
                // service banner available for a manual retry, without changing preferences.
                do { try await authorizeService(networkReady:helper.localInstallation?.healthOnly != true) }
                catch is CancellationError {} catch { report(error,source:"更新后台服务") }
                return
            }
            if serviceSetup == .update ||
                (serviceSetup != .ready && (database.settings.tun || database.settings.systemProxy)) {
                notice = serviceSetup == .update ? "点击“完成更新”，授权后即可继续使用":"点击“启用网络功能”，授权后即可使用系统代理和 TUN"
                return
            }
            try await applyConfiguration(settings:database.settings)
        } catch {
            if helper.status != .enabled { serviceFailureMessage = Redactor.clean(error.localizedDescription) }
            // Runtime observation is already active once runner exists. Retry
            // transient startup failures with the original connection intent;
            // authorization and cancellation are not retries.
            if runner != nil,!Task.isCancelled,!(error is CancellationError),!shuttingDown,
               helper.networkSetup != .update,
               helper.networkSetup == .ready || !(database.settings.tun || database.settings.systemProxy) {
                recovery.schedule(.startup,now:Date())
            }
            report(error,source:"启动")
        }
    }
    private func startRuntimeObservation() {
        if pathMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                Task { @MainActor in
                    guard let self else { return }
                    let fingerprint = [String(describing:path.status),path.availableInterfaces.map(\.name).sorted().joined(separator:","),String(describing:path.gateways),String(path.supportsDNS),String(path.supportsIPv4),String(path.supportsIPv6)].joined(separator:"|")
                    let previous = self.lastPathFingerprint; self.lastPathFingerprint = fingerprint
                    if previous != nil,previous != fingerprint,path.status == .satisfied { await self.resumeAfterNetworkChange() }
                }
            }
            monitor.start(queue:DispatchQueue(label:"app.lumaroute.network")); pathMonitor = monitor
        }
        if refreshTask == nil {
            refreshTask = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh(force:false)
                    if let self,self.coreReady,self.subscriptionTask == nil {
                        self.subscriptionTask = Task { [weak self] in
                            guard let self else { return }
                            defer { self.subscriptionTask = nil }
                            await self.updateDueSubscriptions()
                            if !Task.isCancelled { await self.updateDueCompositionSources() }
                            if !Task.isCancelled { await self.updateDueRuleSubscriptions() }
                        }
                    }
                    try? await Task.sleep(nanoseconds:2_000_000_000)
                }
            }
        }
    }
    func appendLog(level: String = "info",source: String,message: String) {
        enqueueLogs(message.split(whereSeparator:\.isNewline).map { LogEntry(level:level,source:source,message:String($0)) })
    }
    private func enqueueLogs(_ entries: [LogEntry]) {
        pendingLogs.append(contentsOf:entries)
        if pendingLogs.count > 2000 { pendingLogs.removeFirst(pendingLogs.count-2000) }
        guard logFlushTask == nil else { return }
        logFlushTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds:150_000_000) } catch { return }
            self?.flushLogs()
        }
    }
    private func flushLogs() {
        logFlushTask?.cancel(); logFlushTask = nil
        guard !pendingLogs.isEmpty else { return }
        var entries = logs
        entries.append(contentsOf:pendingLogs); pendingLogs.removeAll(keepingCapacity:true)
        if entries.count > 2000 { entries.removeFirst(entries.count-2000) }
        logs = entries
    }
    private func captureKernelOutput(_ text: RedactedLogMessage) {
        guard !coreReady || !logStreamAvailable else { return }
        enqueueLogs(text.lines.map { line in
            let value = line.text
            let level = value.contains("level=error") ? "error":value.contains("level=warning") ? "warning":"info"
            return LogEntry(level:level,source:"内核",message:line)
        })
    }
    func report(_ caught: Error,source: String = "应用") {
        let text = Redactor.clean(caught.localizedDescription)
        error = text; appendLog(level:"error",source:source,message:text)
    }
    func perform(_ operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task { defer { busy = false }; do { try await operation() } catch is CancellationError {} catch { report(error) } }
    }
    func activeSource(_ id: UUID? = nil,configuration: AppDatabase? = nil,overrides: [UUID:String] = [:],providerRefresh: NodeSourceRefresh = .cached,nodeSourceDraftID: UUID? = nil,nodeSourceOperationID: UUID? = nil,sourceStore: LocalStore? = nil) async throws -> String? {
        try await configurationLoader.source(id,configuration:configuration ?? database,store:sourceStore ?? store,overrides:overrides,
            providerRefresh:providerRefresh,localProxyPort:coreReady ? database.settings.mixedPort:nil,nodeSourceDraftID:nodeSourceDraftID,nodeSourceOperationID:nodeSourceOperationID)
    }
    @discardableResult
    func applyConfiguration(settings: NetworkSettings? = nil,source: String? = nil,rules: [CustomRule]? = nil,strategies: [GroupStrategy]? = nil,profileID: UUID? = nil,selectionSnapshot: [GroupSelection]? = nil,ruleSubscriptions: [RuleSubscriptionSnapshot]? = nil,configuration: AppDatabase? = nil,nodeSourceOperationID: UUID? = nil,persistNodeSources: Bool = true,preserveLiveSelection: Bool = true) async throws -> ConfigurationApplication {
        try Task.checkCancellation()
        guard !shuttingDown else { throw CancellationError() }
        let revision = UUID()
        var generation = streamGeneration
        configurationRevision = revision; healthFailures = 0
        defer {
            // Success or a newer stream owner already restarts its own streams.
            // On failure, reconnect using the settings that remain committed.
            if streamGeneration == generation { restartStreams() }
        }
        cachedProviders = [:]
        lastNodeRefresh = .distantPast; lastProviderRefresh = .distantPast; lastRuleRefresh = .distantPast
        cancelTests(); nodeErrors = [:]; testProgress = 0; testTotal = 0
        var state = configuration ?? database
        if let settings { state.settings = settings }
        let targetProfile = state.profiles.first { $0.id == (profileID ?? state.activeProfileID) }
        let compositionProfile = targetProfile?.composition != nil
        let keepSelection = preserveLiveSelection && (profileID ?? state.activeProfileID) == database.activeProfileID
        var selections:[GroupSelection]
        if let selectionSnapshot { selections = selectionSnapshot }
        else if coreReady && keepSelection { selections = GroupSelection.capture((try? await api.proxies()) ?? proxies) }
        else { selections = [] }
        let proposed = settings ?? state.settings
        let content: String?
        if let source { content = source } else { content = try await activeSource(profileID,configuration:state,nodeSourceOperationID:nodeSourceOperationID) }
        let customRules = rules ?? targetProfile?.composition?.customRules ?? state.customRules
        let strategyProfile = profileID ?? state.activeProfileID
        let groupStrategies = strategies ?? (state.groupStrategies ?? []).filter { $0.profileID == strategyProfile }
        let ruleSnapshots: [RuleSubscriptionSnapshot]
        if let ruleSubscriptions { ruleSnapshots = ruleSubscriptions }
        else { ruleSnapshots = try await store.ruleSubscriptionSnapshotsAsync(state,profileID:strategyProfile) }
        let initialPrepared = try await runner.prepareWithMetadata(source:content,settings:proposed,rules:customRules,strategies:groupStrategies,ruleSubscriptions:ruleSnapshots)
        if selectionSnapshot == nil {
            if compositionProfile {
                var effectiveChoices = state.savedChoices
                if let id = targetProfile?.id, keepSelection && coreReady {
                    let liveProxies = (try? await api.proxies()) ?? proxies
                    let key = SubscriptionComposition.choiceKey(id)
                    if effectiveChoices[key] == nil, let liveNow = liveProxies[SubscriptionComposition.mainGroup]?.now {
                        effectiveChoices[key] = SubscriptionComposition.encodeChoice(liveNow,identities:compositionNodeIDs)
                    }
                }
                selections = initialPrepared.metadata.selections(savedChoices:effectiveChoices,profileID:targetProfile?.id)
            } else if !keepSelection || !coreReady {
                selections = initialPrepared.metadata.selections(savedChoices:state.savedChoices)
            }
        }
        let prepared: (yaml: String,file: URL,metadata: ConfigurationMetadata)
        if compositionProfile && !selections.isEmpty {
            prepared = try await runner.prepareWithMetadata(source:content,settings:proposed,rules:customRules,strategies:groupStrategies,ruleSubscriptions:ruleSnapshots,selections:selections)
        } else {
            prepared = initialPrepared
        }
        let yaml = prepared.yaml,file = prepared.file
        try await runner.validate(file:file)
        try Task.checkCancellation()
        guard !shuttingDown,configurationRevision == revision else { throw CancellationError() }
        generation = streamGeneration
        trafficTask?.cancel(); logTask?.cancel()
        // Keep port ownership stable once the full service is installed. On
        // macOS, root-owned closing TCP sockets can prevent a user-owned core
        // from rebinding even after the old process has exited.
        let serviceBackend = helper.localInstallation.map { !$0.healthOnly } ?? (helper.status == .enabled)
        let needsHelper = proposed.tun || proposed.systemProxy || helperActive || serviceBackend
        if needsHelper {
            try helper.requireSupportedSigning()
            guard helper.status == .enabled else { throw LumaError.message("请在设置 → 网络中安装并授权后台服务后开启 TUN 或系统代理") }
            try await requireExtendedHelperIfNeeded(isComposition:compositionProfile,rules:customRules,ruleSubscriptions:ruleSnapshots)
            if !helperActive, !(await runner.stop()) { throw LumaError.message("本机内核尚未退出，请稍后重新检查") }
            let version = try coreUpdates.activationVersion()
            let result = try await helper.send(HelperRequest(action:helperActive ? "apply":"start",source:content,rules:customRules,settings:proposed,secret:secret,strategies:groupStrategies,coreVersion:version,selections:selections,ruleSubscriptions:ruleSnapshots))
            helperActive = true; serviceRunning = result.running
        } else {
            if helperActive { _ = try await helper.send(HelperRequest(action:"stop")); helperActive = false; serviceRunning = false }
            try await runner.apply(yaml:yaml,settings:proposed)
            try await GroupSelection.restore(selections,api:MihomoAPI(port:proposed.controllerPort,secret:secret))
        }
        var result = ConfigurationApplication()
        if compositionProfile,let id = targetProfile?.id,let content {
            let batch = try await configurationLoader.takeNodeSources(profileID:id,source:content,operationID:nodeSourceOperationID)
            if persistNodeSources {
                try await store.saveNodeSourcesAsync(profileID:id,changes:batch.changes)
            } else {
                result.nodeSources[id] = batch.changes
            }
            result.warning = nodeSourceWarning(batch.stale)
            compositionNodeIDs = prepared.metadata.nodeIdentities
            compositionMissingChains = Set(prepared.metadata.missingChains)
        } else {
            compositionNodeIDs = [:]
            compositionMissingChains = []
        }
        database.settings = proposed
        groupOrder = prepared.metadata.groupOrder
        ruleTargetGroups = prepared.metadata.ruleTargetGroups
        guard !shuttingDown else { throw CancellationError() }
        coreReady = true
        recovery.configurationApplied()
        restartStreams()
        await refresh()
        if persistNodeSources,let warning = result.warning { notice = warning }
        return result
    }
    func setMode(_ mode: RouteMode) {
        perform {
            let previous = self.database
            do {
                try await self.api.patch(["mode":mode.rawValue])
                self.database.settings.mode = mode
                try await self.store.saveSettingsAsync(self.database.settings)
                self.appendLog(source:"代理",message:"已切换为\(mode.label)模式")
            } catch { self.database = previous; try? await self.api.patch(["mode":previous.settings.mode.rawValue]); throw error }
        }
    }
    func setNetwork(tun: Bool? = nil,systemProxy: Bool? = nil) {
        perform {
            var settings = self.database.settings
            if let tun { settings.tun = tun }
            if let systemProxy { settings.systemProxy = systemProxy }
            let previous = self.database
            guard settings != previous.settings else { return }
            if (settings.tun || settings.systemProxy),self.helper.networkSetup != .ready {
                self.pendingServiceSettings = settings
                try await self.authorizeService(networkReady:true)
                return
            }
            if self.coreReady && self.helperActive && settings.isSystemProxyOnlyChange(from:previous.settings) {
                try await self.saveSystemProxy(settings.systemProxy)
                return
            }
            do { try await self.applyConfiguration(settings:settings); try await self.store.saveSettingsAsync(self.database.settings) }
            catch { self.database = previous; _ = try? await self.applyConfiguration(); throw error }
        }
    }
    private func saveSystemProxy(_ enabled: Bool) async throws {
        let started = ProcessInfo.processInfo.systemUptime
        let previous = database
        let response = try await helper.send(HelperRequest(action:"system-proxy",systemProxyEnabled:enabled))
        database.settings.systemProxy = enabled
        serviceRunning = response.running
        do { try await store.saveSettingsAsync(database.settings) }
        catch {
            let original = error
            do {
                _ = try await helper.send(HelperRequest(action:"system-proxy",systemProxyEnabled:previous.settings.systemProxy))
                database = previous
            } catch {
                coreReady = false; recovery.reason = .interrupted
                throw LumaError.message("系统代理设置保存失败，回退未完成，请重新检查后台服务："+Redactor.clean(error.localizedDescription))
            }
            throw original
        }
        let milliseconds = Int((ProcessInfo.processInfo.systemUptime-started)*1000)
        systemProxyLogger.info("System proxy enabled=\(enabled) completed in \(milliseconds) ms")
    }
    func toggleConnection() {
        if connected { setNetwork(tun:false,systemProxy:false) } else { setNetwork(systemProxy:true) }
    }
    func setMainWindowVisible(_ visible: Bool) {
        guard mainWindowVisible != visible else { return }
        mainWindowVisible = visible
        if visible { requestRefresh() }
    }
    private func requestRefresh() {
        guard runner != nil || coreReady else { return }
        refreshPending = true
        guard !busy,!refreshing,!refreshScheduled,!sleeping,!shuttingDown else { return }
        refreshScheduled = true
        Task { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            if self.refreshPending { await self.refresh(force:false) }
        }
    }
    private func canPublishRefresh(revision: UUID) -> Bool {
        !busy && !shuttingDown && revision == configurationRevision
    }
    func refresh(force: Bool = true,now: Date = Date()) async {
        let label = helper.label
        if serviceLabel != label { serviceLabel = label }
        observeServiceInstallation()
        guard !busy,!sleeping,!shuttingDown,!refreshing else {
            if force { refreshPending = true; forceRefreshPending = true }
            return
        }
        if pendingServiceRefresh,Date() >= nextServiceRefresh {
            await refreshInstalledService()
            return
        }
        guard coreReady else {
            if recovery.reason != nil { await recoverLocalCore() }
            return
        }
        refreshing = true
        let immediate = force || forceRefreshPending
        refreshPending = false
        forceRefreshPending = false
        defer {
            refreshing = false
            if refreshPending { requestRefresh() }
        }
        let revision = configurationRevision
        let nodeInterval: TimeInterval = mainWindowVisible && (page == .overview || page == .proxies) ? 2:10
        let needsNodes = immediate || now.timeIntervalSince(lastNodeRefresh) >= nodeInterval
        let needsConnections = mainWindowVisible && page == .connections
        let needsRules = mainWindowVisible && page == .rules && (immediate || now.timeIntervalSince(lastRuleRefresh) >= 30)
        do {
            // The lightweight controller and service checks stay on the 2s
            // heartbeat even when the window is closed or covered.
            var versionError: Error?
            do {
                let version = try await api.version(timeout:3)
                guard canPublishRefresh(revision:revision) else { return }
                if version != coreVersion { coreVersion = version }
            } catch { versionError = error }
            guard canPublishRefresh(revision:revision) else { return }
            var confirmedStopped = false
            if helperActive {
                // An XPC timeout alone does not mean a healthy controller died.
                if let status = try? await helper.send(HelperRequest(action:"status"),responseTimeout:3) {
                    guard canPublishRefresh(revision:revision) else { return }
                    if status.networkOwnershipLost == true { throw NetworkOwnershipError.lost }
                    updateServiceSnapshot(running:status.running,canRollbackGeo:status.canRollbackGeo ?? false)
                    confirmedStopped = !status.running
                }
            } else if let runner,versionError != nil { confirmedStopped = !(await runner.running) }
            guard canPublishRefresh(revision:revision) else { return }
            if confirmedStopped { throw LumaError.message("后台内核已退出") }
            if let versionError {
                healthFailures += 1
                // Bound uncertain controller failures to three 2s heartbeats.
                // A confirmed process exit above still restores networking now.
                if healthFailures < 3 { return }
                throw versionError
            }
            healthFailures = 0
            if needsNodes,let freshProxies = try? await api.proxies() {
                var providers = cachedProviders
                let refreshProviders = immediate || now.timeIntervalSince(lastProviderRefresh) >= 30
                var providerResult: [String:Provider]?
                if refreshProviders { providerResult = try? await api.providers() }
                if let providerResult { providers = providerResult }
                guard canPublishRefresh(revision:revision) else { return }
                if providerResult != nil { cachedProviders = providers; lastProviderRefresh = now }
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
                if proxies != availableProxies { proxies = availableProxies }
                lastNodeRefresh = now
            }
            if needsConnections,let response = try? await api.connections() {
                guard canPublishRefresh(revision:revision),mainWindowVisible,page == .connections else { return }
                let enriched = await ConnectionProcesses.enrich(response.connections ?? [],mixedPort:database.settings.mixedPort)
                guard canPublishRefresh(revision:revision),mainWindowVisible,page == .connections else { return }
                connections = enriched
            }
            if needsRules,let rules = try? await api.rules() {
                guard canPublishRefresh(revision:revision) else { return }
                if rules != liveRules { liveRules = rules }
                lastRuleRefresh = now
            }
        } catch {
            // An observation started before a configuration change is stale.
            // It must never stop the new core or undo the user's new settings.
            guard canPublishRefresh(revision:revision) else { return }
            busy = true
            defer { busy = false }
            await handleRuntimeInterruption(error)
        }
    }

    // Both heartbeat and service-refresh callers hold the operation lock.
    private func handleRuntimeInterruption(_ error: Error) async {
        let ownershipLost = error is NetworkOwnershipError
        if ownershipLost {
            pendingServiceRefresh = false; serviceRefreshAttempts = 0
            pendingServiceSettings = nil
            serviceInstalling = false; serviceInstallationDeadline = nil
            // Even a stopped core may still have network settings to restore.
            helperActive = true
        }
        coreReady = false
        recovery.schedule(.interrupted,now:Date())
        trafficTask?.cancel(); logTask?.cancel()
        appendLog(level:"error",source:"内核",message:"内核连接中断，正在检查网络恢复状态："+Redactor.clean(error.localizedDescription))
        if helperActive {
            do { _ = try await helper.send(HelperRequest(action:"stop")); helperActive = false; serviceRunning = false }
            catch { appendLog(level:"error",source:"网络恢复",message:"后台服务恢复尚未确认，将重试："+Redactor.clean(error.localizedDescription)) }
        }
        database.settings.tun = false; database.settings.systemProxy = false
        try? await store.saveSettingsAsync(database.settings)
        if ownershipLost {
            notice = helperActive ? "接管冲突，正在确认网络设置恢复":"其他软件已接管网络，LumaRoute 接管已停止"
        } else {
            notice = helperActive ? "内核中断，正在确认网络设置恢复":"内核中断，网络接管已停止，正在恢复本机内核"
        }
    }

    func updateServiceSnapshot(running: Bool,canRollbackGeo: Bool) {
        if serviceRunning != running { serviceRunning = running }
        if self.canRollbackGeo != canRollbackGeo { self.canRollbackGeo = canRollbackGeo }
    }
    private func observeServiceInstallation() {
        let current = helper.installationState
        let setup = helper.networkSetup
        if serviceSetup != setup { serviceSetup = setup }
        if let previous = observedServiceState, previous != current {
            if current.status == .enabled {
                pendingServiceRefresh = true
                serviceRefreshAttempts = 0; nextServiceRefresh = .distantPast
                serviceLogger.info("Service installation changed; automatic refresh scheduled")
            } else { pendingServiceRefresh = false }
        }
        observedServiceState = current
        if let deadline = serviceInstallationDeadline,Date() >= deadline {
            serviceInstalling = false; serviceInstallationDeadline = nil
            notice = "尚未检测到安装完成；可在终端继续安装，完成后仍会自动刷新"
        }
    }
    private func refreshInstalledService() async {
        guard runner != nil,helper.status == .enabled,!recovery.isRunning else { return }
        pendingServiceRefresh = false
        serviceRefreshAttempts += 1
        busy = true
        defer { busy = false }
        do {
            // Installation/signature changes already invalidate the connection
            // in HelperClient. Disconnecting on every retry asks the helper to
            // stop this user's core and races the next status/start request.
            let status = try await helper.send(HelperRequest(action:"status"))
            guard status.serviceUID == 0,status.protocolVersion == 1 else { throw LumaError.message("后台服务身份或协议不符") }
            try Task.checkCancellation()
            guard !shuttingDown else { return }
            if status.networkOwnershipLost == true { throw NetworkOwnershipError.lost }
            let selections = proxies.isEmpty ? nil:GroupSelection.capture(proxies)
            let fullService = helper.localInstallation?.healthOnly != true
            var warning: String?
            if fullService || !coreReady {
                coreReady = false
                helperActive = fullService && status.running
                serviceRunning = status.running
                warning = try await applyConfiguration(settings:pendingServiceSettings ?? database.settings,selectionSnapshot:selections).warning
            }
            // Keep the operation lock while confirming the API and publishing
            // the new nodes; normal periodic refresh resumes after this returns.
            let nodes = try await api.proxies()
            let version = try await api.version()
            try Task.checkCancellation()
            guard !shuttingDown else { return }
            proxies = nodes; coreVersion = version; serviceLabel = helper.label
            if pendingServiceSettings != nil { try await store.saveSettingsAsync(database.settings); pendingServiceSettings = nil }
            recovery.complete()
            serviceInstalling = false; serviceInstallationDeadline = nil
            serviceSetup = helper.networkSetup
            if error == serviceFailureMessage { error = nil }
            serviceFailureMessage = nil
            serviceRefreshAttempts = 0
            notice = warning ?? "已准备就绪，可以继续使用"
            appendLog(source:"后台服务",message:"安装完成，已自动重连内核并刷新节点；网络开关保持原状态")
            serviceLogger.info("Automatic service refresh completed: proxies=\(self.proxies.count) groups=\(self.groups.count)")
        } catch is CancellationError {
            pendingServiceRefresh = false
        } catch let error as NetworkOwnershipError {
            // A conflict revokes pending takeover, including installation intent.
            // Ordinary transport failures below still use the existing retry policy.
            await handleRuntimeInterruption(error)
        } catch {
            coreReady = false; serviceRunning = false
            appendLog(level:"warning",source:"后台服务",message:"安装后重连暂未完成："+Redactor.clean(error.localizedDescription))
            if serviceRefreshAttempts < 3 {
                pendingServiceRefresh = true
                nextServiceRefresh = Date().addingTimeInterval(Double(serviceRefreshAttempts*3))
            } else {
                serviceInstalling = false; serviceInstallationDeadline = nil
                serviceFailureMessage = Redactor.clean(error.localizedDescription)
                report(error,source:"后台服务")
            }
        }
    }
    private func recoverLocalCore() async {
        guard runner != nil,let reason = recovery.begin(now:Date()) else { return }
        busy = true
        defer { recovery.end(); busy = false }
        let starting = reason == .startup
        do {
            if helperActive {
                _ = try await helper.send(HelperRequest(action:"stop"))
                helperActive = false; serviceRunning = false
            }
            await runner.stop()
            var settings = database.settings
            if !starting { settings.tun = false; settings.systemProxy = false }
            let applied = try await applyConfiguration(settings:settings)
            try await store.saveSettingsAsync(database.settings)
            recovery.complete()
            notice = applied.warning ?? (starting ? "启动已恢复，已应用原连接设置":"本机内核已恢复；网络接管保持关闭")
            appendLog(source:"恢复",message:starting ? "启动重试成功，已保留原连接设置":"内核已恢复，可手动重新连接")
        } catch {
            coreReady = false
            let exhausted = recovery.recordFailure(now:Date())
            appendLog(level:"error",source:"恢复",message:Redactor.clean(error.localizedDescription))
            if exhausted { self.error = "内核恢复失败，请检查日志、端口和后台服务后点击重新检查" }
        }
    }
    func prepareForSleep() {
        sleeping = true; trafficTask?.cancel(); logTask?.cancel()
    }
    func recheck() async {
        if runner == nil { await bootstrap(); return }
        startRuntimeObservation()
        recovery.allowImmediateRetry()
        if !coreReady {
            if helper.status == .enabled {
                pendingServiceRefresh = true; serviceRefreshAttempts = 0; nextServiceRefresh = .distantPast
            } else if recovery.reason == nil { recovery.reason = .interrupted }
        }
        await refresh()
        if helper.localInstallation != nil {
            do {
                let response = try await helper.send(HelperRequest(action:"status"))
                guard response.serviceUID == 0,response.protocolVersion == 1 else { throw LumaError.message("后台服务身份或协议不符") }
                if response.networkOwnershipLost == true { throw NetworkOwnershipError.lost }
                notice = "本机后台服务检查通过 · 无需开发者证书"
                appendLog(source:"后台服务",message:"本机服务健康检查通过（UID 0，协议 1）")
            } catch { report(error,source:"后台服务") }
        }
    }
    func resumeAfterNetworkChange() async {
        guard !shuttingDown,runner != nil else { return }
        sleeping = false; recovery.allowImmediateRetry()
        await refresh()
        if coreReady { restartStreams(); appendLog(source:"网络",message:"已重新检查网络与内核连接") }
    }
    func restartStreams() {
        trafficTask?.cancel(); logTask?.cancel()
        let generation = UUID(); streamGeneration = generation
        logStreamAvailable = false
        guard coreReady,!sleeping,!shuttingDown else { return }
        let client = api
        trafficTask = Task { [weak self] in await self?.observeStream("traffic",client:client,generation:generation) }
        logTask = Task { [weak self] in await self?.observeStream("logs",client:client,generation:generation) }
    }
    private func observeStream(_ endpoint: String,client: MihomoAPI,generation: UUID) async {
        var delay: UInt64 = 1
        var disconnected = false
        func current() -> Bool { !Task.isCancelled && coreReady && !sleeping && !shuttingDown && streamGeneration == generation }
        while current() {
            let began = ProcessInfo.processInfo.systemUptime
            do {
                try await client.stream(endpoint) { [weak self] data in
                    guard let self else { return }
                    await MainActor.run {
                        guard !Task.isCancelled,self.coreReady,!self.sleeping,!self.shuttingDown,self.streamGeneration == generation else { return }
                        if endpoint == "traffic",let sample = try? JSONDecoder().decode(Traffic.self,from:data) {
                            self.traffic = sample; self.trafficHistory.append(sample)
                            if self.trafficHistory.count > 60 { self.trafficHistory.removeFirst() }
                        } else if endpoint == "logs",let object = try? JSONSerialization.jsonObject(with:data) as? [String:String],let text = object["payload"] {
                            self.logStreamAvailable = true
                            self.appendLog(level:object["type"] ?? "info",source:"内核",message:text)
                        }
                    }
                }
            } catch is CancellationError { return }
            catch { if !current() { return } }
            guard current() else { return }
            if endpoint == "logs" { logStreamAvailable = false }
            if !disconnected {
                appendLog(level:"warning",source:endpoint == "traffic" ? "流量":"日志",message:"状态流已断开，正在自动重连")
                disconnected = true
            }
            if ProcessInfo.processInfo.systemUptime-began >= 10 { delay = 1; disconnected = false }
            do { try await Task.sleep(nanoseconds:delay*1_000_000_000) } catch { return }
            delay = min(delay*2,16)
        }
    }
    func importSubscription(name: String,link: String,userAgent: String,downloadRoute: SubscriptionDownloadRoute) async throws {
        if SOCKS5NodeLink.matches(link) {
            let node = try SOCKS5NodeLink.configuration(from:link,name:name)
            try await importLocalProfile(name:node.name,content:node.content)
        } else {
            try await importRemote(name:name,url:link,userAgent:userAgent,downloadRoute:downloadRoute)
        }
    }
    func importRemote(name: String,url: String,userAgent: String = "",downloadRoute: SubscriptionDownloadRoute = .direct) async throws {
        let agent = try SubscriptionFetcher.normalizedUserAgent(userAgent)
        let download = try await SubscriptionFetcher.fetch(url,userAgent:agent,versionInfo:subscriptionVersionInfo,route:downloadRoute,localProxyPort:coreReady ? database.settings.mixedPort:nil)
        var profile = Profile(name:name.isEmpty ? URL(string:url)?.host ?? "新订阅":name,isRemote:true,displaySource:SubscriptionFetcher.displayURL(URL(string:url)!))
        profile.userAgent = agent
        profile.downloadRoute = downloadRoute
        profile.usage = download.usage
        profile.updateHours = max(1,download.interval ?? database.settings.updateIntervalHours)
        let metadata = try await validateRemoteSource(download.content)
        profile.nodeCount = metadata.nodeCount
        profile.lastUpdated = Date()
        try await commitImportedProfile(profile,content:download.content,address:url)
    }
    func importFile(_ url: URL) async throws {
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        let content = try await Task.detached(priority:.userInitiated) { try String(contentsOf:url,encoding:.utf8) }.value
        try await importLocalProfile(name:url.deletingPathExtension().lastPathComponent,content:content)
    }
    private func importLocalProfile(name: String,content: String) async throws {
        let metadata = try await validateSource(content)
        var profile = Profile(name:name,isRemote:false)
        profile.nodeCount = metadata.nodeCount; profile.lastUpdated = Date()
        try await commitImportedProfile(profile,content:content,address:nil)
    }
    private func commitImportedProfile(_ profile: Profile,content: String,address: String?) async throws {
        let previous = database
        var applied = false
        do {
            var next = previous
            next.profiles.append(profile)
            if previous.activeProfileID == nil {
                next.activeProfileID = profile.id
                try await applyConfiguration(source:content,profileID:profile.id,configuration:next); applied = true
            }
            next.settings = database.settings
            try await store.commitAsync(next,profiles:[profile.id:content],subscriptionAddresses:address.map { [profile.id:$0] } ?? [:])
            database = next
            appendLog(source:profile.name,message:"订阅导入成功")
        } catch {
            database = previous
            if applied { _ = try? await applyConfiguration() }
            throw error
        }
    }
    @discardableResult func validateSource(_ source: String) async throws -> ConfigurationMetadata {
        var settings = database.settings; settings.tun = false
        let prepared = try await runner.prepareWithMetadata(source:source,settings:settings,rules:[])
        try await runner.validate(file:prepared.file)
        return prepared.metadata
    }
    private func validateRemoteSource(_ source: String) async throws -> ConfigurationMetadata {
        do { return try await validateSource(source) }
        catch is CancellationError { throw CancellationError() }
        catch { throw SubscriptionError.configuration(error.localizedDescription) }
    }
    func saveSubscriptionOptions(_ profile: Profile,userAgent: String,downloadRoute: SubscriptionDownloadRoute? = nil,replacementAddress: String = "") async throws {
        let agent = try SubscriptionFetcher.normalizedUserAgent(userAgent)
        guard let index = database.profiles.firstIndex(where:{$0.id == profile.id}),database.profiles[index].isRemote else { throw LumaError.message("此远程订阅已不存在") }
        var next = database
        next.profiles[index].userAgent = agent
        if let downloadRoute { next.profiles[index].downloadRoute = downloadRoute }
        let address = replacementAddress.trimmingCharacters(in:.whitespacesAndNewlines)
        var addresses: [UUID:String] = [:]
        if !address.isEmpty {
            let url = try SubscriptionFetcher.validatedURL(address)
            next.profiles[index].displaySource = SubscriptionFetcher.displayURL(url)
            next.profiles[index].lastError = nil
            addresses[profile.id] = address
        }
        try await store.commitAsync(next,profiles:[:],subscriptionAddresses:addresses)
        database = next
    }
    func activate(_ profile: Profile) async throws {
        let previous = database
        var next = previous; next.activeProfileID = profile.id
        do {
            let applied = try await applyConfiguration(profileID:profile.id,configuration:next,persistNodeSources:false)
            next.settings = database.settings
            next.savedChoices = database.savedChoices
            try await store.commitAsync(next,profiles:[:],nodeSources:applied.nodeSources); database = next
            if let warning = applied.warning { notice = warning }
            appendLog(source:"订阅",message:"已启用 \(profile.name)")
        } catch { database = previous; _ = try? await applyConfiguration(); throw error }
    }
    // Only automatic downloads release the operation lock. Manual operations
    // retain their existing perform() ownership; both serialize apply + commit.
    func waitForSubscriptionCommit() async throws {
        while busy || sleeping {
            try Task.checkCancellation()
            guard !shuttingDown else { throw CancellationError() }
            try await Task.sleep(nanoseconds:100_000_000)
        }
        try Task.checkCancellation()
        guard !shuttingDown else { throw CancellationError() }
    }
    func update(_ proposed: Profile,background: Bool = false,refreshMemberSources: Bool = false) async throws {
        guard let profile = database.profiles.first(where:{$0.id == proposed.id}),profile.isRemote,
              updatingProfiles.insert(profile.id).inserted else { return }
        defer { updatingProfiles.remove(profile.id) }
        var ownsLock = false
        defer { if ownsLock { busy = false } }
        var previous: AppDatabase?
        var previousSource: String?
        var appliedSource: String?
        var change: SubscriptionChange?
        var attemptedApply = false
        let addressKey = "subscription-\(profile.id.uuidString)"
        var fetchedAddress: String?
        do {
            guard let url = try await store.secrets.readAsync(addressKey) else { throw LumaError.message("此订阅的链接未保存在本机数据库，请在订阅设置中填写链接") }
            fetchedAddress = url
            let download = try await SubscriptionFetcher.fetch(url,userAgent:profile.userAgent,versionInfo:subscriptionVersionInfo,route:profile.downloadRoute,localProxyPort:coreReady ? database.settings.mixedPort:nil)
            if background { try await waitForSubscriptionCommit(); busy = true; ownsLock = true }
            if background, try await store.secrets.readAsync(addressKey) != url { return }
            try Task.checkCancellation()
            guard !shuttingDown,let index = database.profiles.firstIndex(where:{$0.id == profile.id}),
                  database.profiles[index] == profile else { return }
            // Re-read the latest database only after acquiring the lock. Settings,
            // active profile and node choices may have changed during download.
            previous = database
            let priorContent = try await store.profileContentAsync(profile.id)
            let changed = Data(download.content.utf8) != Data(priorContent.utf8)
            let includesActive = includesActiveProfile(profile.id)
            let compositionID = refreshMemberSources && includesActive && isComposition ? database.activeProfileID:nil
            let operationID = compositionID.map { _ in UUID() }
            defer {
                if let operationID { Task { await configurationLoader.discardNodeSourceBatch(operationID) } }
            }
            var nodeCount: Int?
            var application = ConfigurationApplication()
            if changed {
                nodeCount = try await validateRemoteSource(download.content).nodeCount
                let prefix = activeProfile?.composition?.aliases(profiles:database.profiles)[profile.id].map { "["+$0+"] " } ?? ""
                let selected = includesActive ? proxies.values.compactMap(\.now).filter { prefix.isEmpty || $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }:[]
                change = try await Task.detached(priority:.utility) { try SubscriptionChange.compare(old:priorContent,new:download.content,selectedNodes:selected) }.value
                try Task.checkCancellation()
                guard !shuttingDown else { throw CancellationError() }
            }
            if includesActive && (changed || compositionID != nil) {
                guard !background || coreReady else { return }
                if compositionID == nil || coreReady {
                    previousSource = try await activeSource(providerRefresh:compositionID == nil ? .cached:.stored,nodeSourceOperationID:operationID)
                }
                let source = try await activeSource(overrides:[profile.id:download.content],
                    providerRefresh:compositionID == nil ? .cached:.member(profile.id),nodeSourceOperationID:operationID)
                if compositionID == nil || !coreReady || source != previousSource {
                    attemptedApply = true
                    application = try await applyConfiguration(source:source,nodeSourceOperationID:operationID,persistNodeSources:false)
                    appliedSource = source
                } else if let compositionID,let source {
                    let batch = try await configurationLoader.takeNodeSources(profileID:compositionID,source:source,operationID:operationID)
                    application.nodeSources[compositionID] = batch.changes
                    application.warning = nodeSourceWarning(batch.stale)
                }
            }
            var next = database
            next.profiles[index].usage = download.usage
            if let nodeCount { next.profiles[index].nodeCount = nodeCount }
            if let change { next.profiles[index].lastChange = change }
            next.profiles[index].lastUpdated = Date(); next.profiles[index].lastAttempt = Date(); next.profiles[index].lastError = nil
            var contents: [UUID:String] = changed ? [profile.id:download.content]:[:]
            if let activeID = next.activeProfileID,activeProfile?.composition != nil,let appliedSource {
                contents[activeID] = appliedSource
                if let active = next.profiles.firstIndex(where:{$0.id == activeID}) {
                    next.profiles[active].nodeCount = compositionNodeIDs.count
                }
            }
            try await store.commitAsync(next,profiles:contents,nodeSources:application.nodeSources)
            database = next
            if let warning = application.warning { notice = warning }
            let unchanged = compositionID == nil ? "订阅内容未变化，已刷新用量和更新时间":"订阅内容未变化，已检查 HTTP 节点源并刷新用量"
            appendLog(source:profile.name,message:changed ? "订阅更新成功":unchanged)
        } catch is CancellationError { throw CancellationError() }
        catch {
            if let previous {
                database = previous
                if attemptedApply,let previousSource { _ = try? await applyConfiguration(source:previousSource) }
            }
            if background && !ownsLock { try await waitForSubscriptionCommit(); busy = true; ownsLock = true }
            if background, (try? await store.secrets.readAsync(addressKey)) != fetchedAddress { return }
            if let index = database.profiles.firstIndex(where:{$0.id == profile.id}),database.profiles[index] == profile {
                database.profiles[index].lastAttempt = Date()
                database.profiles[index].lastError = Redactor.clean(error.localizedDescription)
                try? await store.saveAsync(database)
            }
            appendLog(level:"warning",source:profile.name,message:"更新失败，已保留上次可用配置")
            throw error
        }
    }
    func updateAll() async throws {
        var failed = 0
        for profile in database.profiles where profile.isRemote { do { try await update(profile) } catch { failed += 1 } }
        if isComposition {
            do { try await refreshCompositionSources(.all) } catch { failed += 1 }
        }
        if failed > 0 { throw LumaError.message("\(failed) 个订阅更新失败，已保留原配置") }
    }
    func updateDueSubscriptions() async {
        guard !busy else { return }
        let due = database.profiles.filter {
            $0.isRemote && Date().timeIntervalSince($0.lastAttempt ?? $0.lastUpdated ?? $0.created) >= $0.updateHours*3600
        }
        guard !due.isEmpty else { return }
        for profile in due {
            if Task.isCancelled || shuttingDown { return }
            guard let current = database.profiles.first(where:{$0.id == profile.id}),current.isRemote,
                  Date().timeIntervalSince(current.lastAttempt ?? current.lastUpdated ?? current.created) >= current.updateHours*3600 else { continue }
            try? await update(current,background:true)
        }
    }
    func deleteProfile(_ profile: Profile) async throws {
        guard database.activeProfileID != profile.id else { throw LumaError.message("请先启用其他配置，再删除当前配置") }
        guard !database.profiles.contains(where:{$0.composition?.profileIDs.contains(profile.id) == true}) else { throw LumaError.message("此订阅被组合配置使用，请先编辑组合并移除它，再删除") }
        _ = try await store.backupAsync(database,automatic:true)
        var next = database
        next.profiles.removeAll { $0.id == profile.id }
        next.groupStrategies?.removeAll { $0.profileID == profile.id }
        next.ruleSubscriptions?.removeAll { $0.profileID == profile.id }
        next.savedChoices.removeValue(forKey:SubscriptionComposition.choiceKey(profile.id))
        next.savedChoices.removeValue(forKey:SubscriptionComposition.choiceKey(profile.id,group:"GLOBAL"))
        try await store.commitAsync(next,profiles:[:],removingProfiles:[profile.id])
        database = next
        await store.cleanRuleSubscriptionCacheAsync(next)
    }
    func select(group: String,node: String) {
        perform {
            let key: String
            let value: String
            if self.isComposition,let profileID = self.database.activeProfileID,group == SubscriptionComposition.mainGroup {
                key = SubscriptionComposition.choiceKey(profileID,group:group)
                value = SubscriptionComposition.encodeChoice(node,identities:self.compositionNodeIDs)
            } else {
                key = group
                value = node
            }
            let previousGroup = self.proxies[group]
            let previousType = previousGroup?.type ?? "Selector"
            let previousFixed = previousGroup?.fixed
            let previousNode = previousGroup?.now
            let previousSaved = self.database.savedChoices[key]
            try await self.api.select(group:group,node:node)
            do {
                try await self.store.saveChoiceAsync(group:key,node:value)
                self.database.savedChoices[key] = value
            } catch {
                if previousType == "URLTest" || previousType == "Fallback" {
                    if let previousFixed,!previousFixed.isEmpty { try? await self.api.select(group:group,node:previousFixed) }
                    else { try? await self.api.clearFixed(group:group) }
                } else if let previousNode {
                    try? await self.api.select(group:group,node:previousNode)
                }
                self.database.savedChoices[key] = previousSaved
                if let refreshed = try? await self.api.proxies() { self.proxies = refreshed }
                throw error
            }
            if let refreshed = try? await self.api.proxies() { self.proxies = refreshed }
        }
    }
    private func requireExtendedHelperIfNeeded(isComposition: Bool,rules: [CustomRule],ruleSubscriptions: [RuleSubscriptionSnapshot]) async throws {
        // Composition mode requires extended Helper support (GEO rules, named chain rule-set targets,
        // and rule-subscription insertion ahead of built-in CN direct). On single-subscription profiles,
        // chains are ordinary select groups supported by older Helpers unless GEOIP/GEOSITE rules are enabled.
        let needsExtended = isComposition
            || rules.contains(where:{ $0.enabled && ["GEOIP","GEOSITE"].contains($0.type) })
        guard needsExtended else { return }
        let status = try await helper.send(HelperRequest(action:"status"))
        guard status.supportsExtendedRouting == true else {
            throw LumaError.message("当前后台授权服务版本较旧，不支持新版组合分流、GEO 规则或链式规则订阅，请先前往设置更新并重新授权后台服务")
        }
    }
    func strategy(for group: String) -> GroupStrategy? {
        guard let profileID = database.activeProfileID else { return nil }
        return (database.groupStrategies ?? []).first { $0.profileID == profileID && $0.group == group }
    }
    func saveStrategy(_ strategy: GroupStrategy) async throws {
        try strategy.validate()
        guard strategy.profileID == database.activeProfileID else { throw LumaError.message("订阅已切换，请重新打开策略设置") }
        let previous = database
        var next = (database.groupStrategies ?? []).filter { $0.profileID != strategy.profileID || $0.group != strategy.group }
        if strategy.mode != .subscription { next.append(strategy) }
        do {
            try await applyConfiguration(strategies:next.filter { $0.profileID == strategy.profileID })
            if strategy.mode != .subscription { try await api.clearFixed(group:strategy.group) }
            database.groupStrategies = next
            database.savedChoices.removeValue(forKey:strategy.group)
            try await store.saveAsync(database)
            await refresh()
            appendLog(source:"策略",message:"\(strategy.group)：\(strategy.mode.label)")
        } catch {
            database = previous
            _ = try? await applyConfiguration(strategies:(previous.groupStrategies ?? []).filter { $0.profileID == strategy.profileID })
            throw error
        }
    }
    func resumeAuto(group: String) {
        perform {
            try await self.api.clearFixed(group:group)
            self.database.savedChoices.removeValue(forKey:group)
            try await self.store.saveChoiceAsync(group:group,node:nil)
            self.proxies = try await self.api.proxies()
        }
    }
    func testNodes(_ nodes: [ProxyNode]) {
        testTask?.cancel(); testProgress = 0; testTotal = nodes.count; nodeErrors = [:]
        let generation = UUID(); testGeneration = generation; testRunning = !nodes.isEmpty
        let client = api; let settings = database.settings
        testTask = Task {
            defer { if testGeneration == generation { testRunning = false; testTask = nil } }
            await withTaskGroup(of:NodeTestResult.self) { group in
                var iterator = nodes.makeIterator()
                func enqueue(_ node: ProxyNode) {
                    group.addTask {
                        do { return NodeTestResult(name:node.name,delay:try await client.latency(node:node,testURL:settings.testURL,timeout:settings.testTimeout),error:nil) }
                        catch { return NodeTestResult(name:node.name,delay:nil,error:Redactor.clean(error.localizedDescription)) }
                    }
                }
                for _ in 0..<max(1,min(settings.testConcurrency,16)) { if let node = iterator.next() { enqueue(node) } }
                while let result = await group.next() {
                    if Task.isCancelled || testGeneration != generation { group.cancelAll(); break }
                    testProgress += 1
                    if let failure = result.error { nodeErrors[result.name] = failure }
                    if var node = proxies[result.name] {
                        node.alive = result.delay != nil
                        node.history = Array(((node.history ?? []) + [DelaySample(time:Date().ISO8601Format(),delay:result.delay ?? 0)]).suffix(10))
                        proxies[result.name] = node
                    }
                    if let node = iterator.next() { enqueue(node) }
                }
            }
            if testGeneration == generation { await refresh() }
        }
    }
    func cancelTests() { testTask?.cancel(); testTask = nil; testRunning = false; testGeneration = UUID() }
    func closeConnection(_ id: String?) { perform { try await self.api.closeConnection(id); await self.refresh() } }
    /// An explicit page entry/refresh is useful even while AppKit reports the
    /// window as occluded. Periodic polling retains its existing visibility gate.
    func refreshConnectionsSnapshot() async {
        guard coreReady,!busy,!shuttingDown else { return }
        let revision = configurationRevision,port = database.settings.mixedPort
        guard let response = try? await api.connections() else { return }
        let enriched = await ConnectionProcesses.enrich(response.connections ?? [],mixedPort:port)
        guard !Task.isCancelled,canPublishRefresh(revision:revision),page == .connections else { return }
        connections = enriched
    }
    func applyRoutingConfiguration(source: String? = nil,rules: [CustomRule]? = nil,configuration: AppDatabase? = nil) async throws {
        try Task.checkCancellation()
        guard !shuttingDown else { throw CancellationError() }
        let state = configuration ?? database
        guard coreReady else {
            try await applyConfiguration(source:source,rules:rules,configuration:state)
            return
        }
        guard state.activeProfileID == database.activeProfileID else { throw LumaError.message("当前配置已切换，请重新保存规则") }
        let revision = configurationRevision
        let content: String?
        if let source { content = source } else { content = try await activeSource(configuration:state) }
        let profile = state.profiles.first { $0.id == state.activeProfileID }
        let effectiveRules = rules ?? profile?.composition?.customRules ?? state.customRules
        let strategies = (state.groupStrategies ?? []).filter { $0.profileID == state.activeProfileID }
        let snapshots = try await store.ruleSubscriptionSnapshotsAsync(state,profileID:state.activeProfileID)
        try Task.checkCancellation()
        guard !shuttingDown,revision == configurationRevision,state.activeProfileID == database.activeProfileID else { throw CancellationError() }
        configurationRevision = UUID()
        if helperActive {
            try await requireExtendedHelperIfNeeded(isComposition:profile?.composition != nil,rules:effectiveRules,ruleSubscriptions:snapshots)
            do {
                let result = try await helper.send(HelperRequest(action:"apply-routing",source:content,rules:effectiveRules,settings:state.settings,secret:secret,strategies:strategies,coreVersion:coreUpdates.activationVersion(),ruleSubscriptions:snapshots))
                serviceRunning = result.running
                if !result.running {
                    await handleRuntimeInterruption(LumaError.message("后台服务内核未保持运行状态"))
                }
            } catch {
                if error is HelperTransportError {
                    // Disconnect XPC so HelperController records pendingStops and tears down
                    // any late-succeeding apply-routing before an unpersisted ruleset can run.
                    helper.disconnect()
                    await handleRuntimeInterruption(error)
                } else {
                    let status = try? await helper.send(HelperRequest(action:"status"))
                    if status?.running != true {
                        if status == nil { helper.disconnect() }
                        await handleRuntimeInterruption(error)
                    }
                }
                throw error
            }
        } else {
            do {
                try await runner.updateRouting(source:content,settings:state.settings,rules:effectiveRules,strategies:strategies,ruleSubscriptions:snapshots)
            } catch {
                let applyError = error as? CoreApplyError
                let stillRunning = await runner.running
                if applyError?.recovery == .stateUnknown || !stillRunning {
                    if stillRunning { _ = await runner.stop() }
                    await handleRuntimeInterruption(error)
                }
                throw error
            }
        }
        healthFailures = 0
        lastRuleRefresh = .distantPast
        // Keep traffic/log streams, node measurements and provider metadata alive.
        if page == .rules,let fresh = try? await api.rules() { liveRules = fresh; lastRuleRefresh = Date() }
    }
    func applyRules(_ rules: [CustomRule]) async throws {
        for rule in rules where rule.enabled { try rule.validate() }
        let previous = database
        var applied = false
        do {
            try await applyRoutingConfiguration(rules:rules)
            applied = true
            if let index = database.profiles.firstIndex(where:{$0.id == database.activeProfileID}),database.profiles[index].composition != nil {
                database.profiles[index].composition?.customRules = rules
            } else { database.customRules = rules }
            try await store.saveAsync(database)
        }
        catch {
            let interruptedSettings = database.settings
            database = previous
            if !coreReady {
                database.settings.tun = interruptedSettings.tun
                database.settings.systemProxy = interruptedSettings.systemProxy
            }
            if applied {
                do {
                    try await applyRoutingConfiguration(configuration:previous)
                } catch let rollbackError {
                    if coreReady {
                        if !helperActive { _ = await runner.stop() }
                        await handleRuntimeInterruption(rollbackError)
                    }
                }
            }
            throw error
        }
    }
    func saveSettings(_ settings: NetworkSettings) async throws {
        let previous = database
        guard settings != previous.settings else { return }
        if settings.isApplicationOnlyChange(from:previous.settings) {
            let wasEnabled = SMAppService.mainApp.status == .enabled
            let changesLogin = settings.autoLaunch != previous.settings.autoLaunch
            do {
                if changesLogin {
                    if settings.autoLaunch && !wasEnabled { try SMAppService.mainApp.register() }
                    else if !settings.autoLaunch && wasEnabled { try await SMAppService.mainApp.unregister() }
                }
                var next = previous; next.settings = settings
                try await store.saveSettingsAsync(settings)
                database = next
            } catch {
                if changesLogin {
                    if wasEnabled && SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
                    else if !wasEnabled && SMAppService.mainApp.status == .enabled { try? await SMAppService.mainApp.unregister() }
                }
                throw error
            }
            return
        }
        if (settings.tun || settings.systemProxy),helper.networkSetup != .ready {
            try await authorizeService(networkReady:true)
            guard helper.networkSetup == .ready,coreReady else { throw LumaError.message("授权尚未完成，请完成授权后再应用设置") }
        }
        if coreReady && helperActive && settings.isSystemProxyOnlyChange(from:previous.settings) {
            try await saveSystemProxy(settings.systemProxy)
            return
        }
        let wasEnabled = SMAppService.mainApp.status == .enabled
        do {
            try await applyConfiguration(settings:settings)
            if settings.autoLaunch && !wasEnabled { try SMAppService.mainApp.register() }
            else if !settings.autoLaunch && wasEnabled { try await SMAppService.mainApp.unregister() }
            try await store.saveSettingsAsync(database.settings)
        } catch {
            database = previous; _ = try? await applyConfiguration()
            if wasEnabled && SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
            else if !wasEnabled && SMAppService.mainApp.status == .enabled { try? await SMAppService.mainApp.unregister() }
            throw error
        }
    }
    func installService(networkReady:Bool = false) {
        guard !serviceInstalling else { return }
        perform { try await self.authorizeService(networkReady:networkReady) }
    }
    private func authorizeService(networkReady: Bool) async throws {
        guard !serviceInstalling else { return }
        serviceInstalling = true
        notice = "请在 macOS 授权窗口中确认，完成后会自动连接"
        let stoppedHelper = helperActive && helper.networkSetup == .ready
        do {
            if stoppedHelper {
                _ = try await helper.send(HelperRequest(action:"stop"))
                helperActive = false; serviceRunning = false; coreReady = false
                trafficTask?.cancel(); logTask?.cancel()
            }
            try await helper.register(networkReady:networkReady)
            serviceInstallationDeadline = Date().addingTimeInterval(600)
            serviceLabel = helper.label; serviceSetup = helper.networkSetup
            observedServiceState = helper.installationState
            if helper.status == .enabled {
                serviceRefreshAttempts = 0; pendingServiceRefresh = true; nextServiceRefresh = .distantPast
                await refreshInstalledService()
            } else { notice = "请在系统设置中允许后台服务，完成后会自动连接" }
        } catch {
            serviceInstalling = false; serviceInstallationDeadline = nil
            pendingServiceSettings = nil
            serviceSetup = helper.networkSetup
            if stoppedHelper,helper.networkSetup == .ready { _ = try? await applyConfiguration() }
            if error is CancellationError { notice = "已取消授权，可稍后再试" }
            throw error
        }
    }
    func checkAppUpdate() async {
        guard let appUpdateCheck else { appUpdateMessage = "更新器尚未就绪，请稍后重试"; return }
        appUpdateCheck()
    }
    func checkCoreUpdate() async throws {
        availableCore = try await CoreRelease.latest()
        notice = availableCore?.version == coreVersion ? "当前已是最新稳定版":"已找到官方稳定版"
    }
    func updateGeoData(rollback: Bool = false) async throws {
        trafficTask?.cancel(); logTask?.cancel(); cancelTests()
        defer { restartStreams() }
        if helperActive {
            let result = try await helper.send(HelperRequest(action:rollback ? "geo-rollback":"geo-update"))
            serviceRunning = result.running; canRollbackGeo = result.canRollbackGeo ?? false
        } else {
            try await runner.updateGeoData(rollback:rollback)
            canRollbackGeo = try GeoDataUpdates(home:store.root.appendingPathComponent("runtime")).canRollback
        }
        notice = rollback ? "规则数据库已回退，已保留许可明确的服务分类":"规则数据库已更新并保留许可明确的服务分类，旧版本已备份"
        appendLog(source:"维护",message:notice!)
    }
    func updateCore() async throws {
        guard !connected else { throw LumaError.message("请先暂停系统代理和 TUN 后更新内核") }
        guard let release = availableCore else { throw LumaError.message("请先检查内核更新") }
        let artifact = try await coreUpdates.stage(release)
        try await switchCore(to:artifact)
        notice = "内核已更新，可回退到上次版本"
    }
    func rollbackCore() async throws {
        guard !connected else { throw LumaError.message("请先暂停系统代理和 TUN 后回退内核") }
        let selection = try coreUpdates.selection()
        guard selection.canRollback else { throw LumaError.message("没有可回退的内核版本") }
        try await switchCore(to:selection.previous)
        notice = "内核已回退"
    }
    private func switchCore(to artifact: CoreArtifact?) async throws {
        let previous = runner!
        let candidate = CoreRunner(binary:try coreUpdates.binary(for:artifact),home:store.root.appendingPathComponent("runtime"),secret:secret)
        let strategies = (database.groupStrategies ?? []).filter { $0.profileID == database.activeProfileID }
        let snapshots = try await store.ruleSubscriptionSnapshotsAsync(database,profileID:database.activeProfileID)
        let rules = currentCustomRules
        let source = try await activeSource()
        let initialPrepared = try await previous.prepareWithMetadata(source:source,settings:database.settings,rules:rules,strategies:strategies,ruleSubscriptions:snapshots)
        let selections: [GroupSelection]
        if isComposition,let activeID = database.activeProfileID {
            var effectiveChoices = database.savedChoices
            if coreReady {
                let liveProxies = (try? await api.proxies()) ?? proxies
                let key = SubscriptionComposition.choiceKey(activeID)
                if effectiveChoices[key] == nil, let liveNow = liveProxies[SubscriptionComposition.mainGroup]?.now {
                    effectiveChoices[key] = SubscriptionComposition.encodeChoice(liveNow,identities:compositionNodeIDs)
                }
            }
            selections = initialPrepared.metadata.selections(savedChoices:effectiveChoices,profileID:activeID)
        } else if coreReady {
            selections = GroupSelection.capture((try? await api.proxies()) ?? proxies)
        } else {
            selections = initialPrepared.metadata.selections(savedChoices:database.savedChoices)
        }
        let prepared = isComposition && !selections.isEmpty
            ? try await previous.prepareWithMetadata(source:source,settings:database.settings,rules:rules,strategies:strategies,ruleSubscriptions:snapshots,selections:selections)
            : initialPrepared
        let yaml = prepared.yaml,file = prepared.file
        try await candidate.validate(file:file)
        if helperActive {
            trafficTask?.cancel(); logTask?.cancel(); cancelTests()
            _ = try await helper.send(HelperRequest(action:"stop"))
            helperActive = false; serviceRunning = false
            try coreUpdates.beginSwitch(to:artifact)
            do {
                try await applyConfiguration(selectionSnapshot:selections)
                let version = try await api.version()
                if let artifact,version != artifact.release.version { throw LumaError.message("新内核版本与官方发布信息不一致") }
                try coreUpdates.finishSwitch()
                coreVersion = version
                canRollbackCore = try coreUpdates.selection().canRollback
                appendLog(source:"更新",message:"内核切换完成：\(coreVersion)")
            } catch {
                let original = error
                _ = try? await helper.send(HelperRequest(action:"stop"))
                helperActive = false; serviceRunning = false
                try? coreUpdates.cancelSwitch()
                do { try await applyConfiguration(selectionSnapshot:selections) }
                catch { coreReady = false; recovery.reason = .interrupted; recovery.resetAttempts() }
                throw original
            }
            return
        }
        try coreUpdates.beginSwitch(to:artifact)
        trafficTask?.cancel(); logTask?.cancel(); cancelTests()
        coreReady = false
        await previous.stop()
        do {
            await candidate.setLogHandler { [weak self] text in Task { @MainActor in self?.captureKernelOutput(text) } }
            try await candidate.start(yaml:yaml,settings:database.settings)
            try await GroupSelection.restore(selections,api:api)
            let version = try await api.version()
            if let artifact,version != artifact.release.version { throw LumaError.message("新内核版本与官方发布信息不一致") }
            try coreUpdates.finishSwitch()
            runner = candidate; coreVersion = version
            if isComposition {
                compositionNodeIDs = prepared.metadata.nodeIdentities
                compositionMissingChains = Set(prepared.metadata.missingChains)
            }
            coreReady = true
            canRollbackCore = try coreUpdates.selection().canRollback
            restartStreams()
            await refresh()
            appendLog(source:"更新",message:"内核切换完成：\(version)")
        } catch {
            await candidate.stop()
            try? coreUpdates.cancelSwitch()
            runner = previous
            do {
                try await previous.start(yaml:yaml,settings:database.settings)
                try await GroupSelection.restore(selections,api:api)
                coreReady = true; restartStreams()
                await refresh()
            } catch { coreReady = false; recovery.reason = .interrupted; recovery.resetAttempts() }
            throw error
        }
    }
    func uninstallService() {
        perform {
            if self.helperActive {
                _ = try await self.helper.send(HelperRequest(action:"stop"))
                self.helperActive = false; self.serviceRunning = false; self.coreReady = false
                self.database.settings.tun = false; self.database.settings.systemProxy = false
                self.trafficTask?.cancel(); self.logTask?.cancel()
                try await self.store.saveAsync(self.database)
            }
            try await self.helper.unregister(); self.serviceLabel = self.helper.label
        }
    }
    func backup() async throws {
        let path = try await store.backupAsync(database)
        NSWorkspace.shared.activateFileViewerSelecting([path])
        notice = "本地备份已创建"
    }
    func restoreBackup(_ url: URL) async throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let (backupDatabase,contents) = try store.readBackup(url)
        let restored = backupDatabase
        let source = try await activeSource(configuration:restored,overrides:contents,sourceStore:LocalStore(root:url,readOnly:true))
        let strategies = (restored.groupStrategies ?? []).filter { $0.profileID == restored.activeProfileID }
        let profile = restored.profiles.first { $0.id == restored.activeProfileID }
        let snapshots = try await store.ruleSubscriptionSnapshotsAsync(restored,profileID:restored.activeProfileID,from:url)
        let rules = profile?.composition?.customRules ?? restored.customRules
        let (_,file) = try await runner.prepare(source:source,settings:restored.settings,rules:rules,strategies:strategies,ruleSubscriptions:snapshots)
        try await runner.validate(file:file)
        let previous = database
        let previousSelections: [GroupSelection]? = coreReady ? GroupSelection.capture((try? await api.proxies()) ?? proxies) : nil
        _ = try await store.backupAsync(previous,automatic:true,preserving:url)
        do {
            let applied = try await applyConfiguration(settings:restored.settings,source:source,strategies:strategies,profileID:restored.activeProfileID,ruleSubscriptions:snapshots,configuration:restored,persistNodeSources:false,preserveLiveSelection:false)
            try await store.commitBackupAsync(restored,profiles:contents,from:url,nodeSources:applied.nodeSources)
            database = restored
            notice = applied.warning ?? "备份已恢复，恢复前版本已保存"
            appendLog(source:"备份",message:"备份已恢复，恢复前版本已保存")
        } catch {
            database = previous; _ = try? await applyConfiguration(selectionSnapshot:previousSelections,preserveLiveSelection:false)
            throw error
        }
    }
    func exportDiagnostics(to url: URL) throws {
        flushLogs()
        try Data(VersionInfo.current.diagnostics(logs:logs,coreStatus:coreVersion).utf8).write(to:url,options:.atomic)
    }
    func prepareAppUpdateRestart() async throws {
        guard let target = appUpdateTargetBuild else { return }
        guard !busy,!recovery.isRunning,!serviceInstalling,updatingProfiles.isEmpty,updatingRuleSubscriptions.isEmpty else {
            throw LumaError.message("当前操作尚未结束，请稍后在更新窗口中重试安装")
        }
        busy = true
        let handoff = AppUpdateHandoff(targetBuild:target,settings:database.settings)
        do {
            // Block new work, then let an in-flight read-only refresh observe
            // the lock and finish. A periodic heartbeat must not cancel an update.
            let deadline = Date().addingTimeInterval(15)
            while refreshing {
                guard Date() < deadline else { throw LumaError.message("网络状态刷新尚未结束，请稍后重试安装") }
                try await Task.sleep(nanoseconds:50_000_000)
            }
            try handoff.save(in:store.root)
            // Do not allow replacement if privileged network restoration fails.
            if helperActive {
                _ = try await helper.send(HelperRequest(action:"stop"))
                helperActive = false; serviceRunning = false; coreReady = false
            }
            guard await runner.stop() else { throw LumaError.message("内核尚未退出，请稍后重试安装更新") }
        } catch {
            try? AppUpdateHandoff.clear(in:store.root)
            busy = false
            throw error
        }
    }
    func shutdown() async {
        guard !shuttingDown else { return }; shuttingDown = true
        refreshTask?.cancel(); subscriptionTask?.cancel(); trafficTask?.cancel(); logTask?.cancel(); testTask?.cancel()
        if let subscriptionTask { await subscriptionTask.value }
        flushLogs()
        pathMonitor?.cancel()
        if helperActive { _ = try? await helper.send(HelperRequest(action:"stop")); helperActive = false }
        await runner?.stop()
        helper.disconnect()
    }
    func saveComposition(_ proposed: Profile,activate: Bool,nodeSourceDraftID: UUID? = nil) async throws {
        let started = ContinuousClock.now
        guard let composition = proposed.composition else { throw LumaError.message("组合配置无效") }
        try composition.validate(profiles:database.profiles)
        let previous = database
        var next = previous
        var profile = proposed
        profile.name = profile.name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !profile.name.isEmpty,profile.name.count <= 60 else { throw LumaError.message("请填写 1 至 60 个字的组合名称") }
        profile.isRemote = false; profile.userAgent = nil; profile.usage = nil
        profile.displaySource = "\(composition.profileIDs.count) 个订阅聚合"
        profile.lastUpdated = Date()
        profile.nodeCount = database.profiles.filter { composition.profileIDs.contains($0.id) }.reduce(0) { $0+$1.nodeCount }
        if let index = next.profiles.firstIndex(where:{$0.id == profile.id}) { next.profiles[index] = profile }
        else { next.profiles.append(profile) }
        if activate { next.activeProfileID = profile.id }
        let source = try await activeSource(profile.id,configuration:next,nodeSourceDraftID:nodeSourceDraftID)!
        let applies = next.activeProfileID == profile.id
        var attemptedApply = false
        var application = ConfigurationApplication()
        do {
            if applies {
                attemptedApply = true
                application = try await applyConfiguration(source:source,profileID:profile.id,configuration:next,persistNodeSources:false)
                if let index = next.profiles.firstIndex(where:{$0.id == profile.id}) {
                    next.profiles[index].nodeCount = compositionNodeIDs.count
                }
            } else {
                let metadata = try await validateSource(source)
                if let index = next.profiles.firstIndex(where:{$0.id == profile.id}) {
                    next.profiles[index].nodeCount = metadata.nodeCount
                }
                let batch = try await configurationLoader.takeNodeSources(profileID:profile.id,source:source)
                application.nodeSources[profile.id] = batch.changes
                application.warning = nodeSourceWarning(batch.stale)
            }
            next.settings = database.settings
            next.savedChoices = database.savedChoices
            try await store.commitAsync(next,profiles:[profile.id:source],nodeSources:application.nodeSources); database = next
            let elapsed = started.duration(to:.now)
            let milliseconds = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
            routingLogger.info("Composition saved in \(milliseconds) ms")
            notice = application.warning ?? (applies ? "组合配置已启用":"组合配置已保存")
        } catch {
            database = previous
            if attemptedApply { _ = try? await applyConfiguration() }
            throw error
        }
    }
    func updateActiveSubscriptions() async throws {
        guard let profile = activeProfile else { return }
        if let composition = profile.composition {
            var failures = 0
            for id in composition.profileIDs {
                if let member = database.profiles.first(where:{$0.id == id}),member.isRemote {
                    do { try await update(member) } catch { failures += 1 }
                }
            }
            do { try await refreshCompositionSources(.all) } catch { failures += 1 }
            if failures > 0 { throw LumaError.message("\(failures) 个订阅更新失败，已保留上次可用配置") }
        } else { try await update(profile) }
    }

}

extension AppStore {
    func proxySourceName(for node: ProxyNode) -> String {
        if isComposition {
            if node.name.hasPrefix("链式 · ") { return "链式代理" }
            if node.isGroup { return "自动策略" }
            if node.name.hasPrefix("["),let end = node.name.firstIndex(of:"]") {
                return String(node.name[node.name.index(after:node.name.startIndex)..<end])
            }
        }
        return node.providerName ?? activeProfile?.name ?? "配置"
    }

    func chainEndpointName(_ name: String,identity: String?) -> String {
        guard isComposition,let identity else { return name }
        return compositionNodeIDs.first { $0.value == identity }?.key ?? name
    }

    func refreshCompositionSources(_ refresh: NodeSourceRefresh,background: Bool = false) async throws {
        guard isComposition,let profileID = database.activeProfileID else { return }
        let previous = database
        let revision = configurationRevision
        // Background preparation may overlap with a foreground save while downloading.
        let operationID = UUID()
        let loader = configurationLoader
        defer { Task { await loader.discardNodeSourceBatch(operationID) } }
        let before = try await activeSource(configuration:previous,nodeSourceOperationID:operationID)
        guard let source = try await activeSource(configuration:previous,providerRefresh:refresh,nodeSourceOperationID:operationID) else { return }
        if background {
            try await waitForSubscriptionCommit()
            guard !shuttingDown,database.activeProfileID == profileID,configurationRevision == revision else { return }
            busy = true
        }
        defer { if background { busy = false } }
        if source == before {
            let batch = try await configurationLoader.takeNodeSources(profileID:profileID,source:source,operationID:operationID)
            try await store.saveNodeSourcesAsync(profileID:profileID,changes:batch.changes)
            if let warning = nodeSourceWarning(batch.stale) { notice = warning }
            return
        }
        do {
            let applied = try await applyConfiguration(source:source,nodeSourceOperationID:operationID,persistNodeSources:false)
            var next = database
            if let index = next.profiles.firstIndex(where:{$0.id == profileID}) {
                next.profiles[index].nodeCount = compositionNodeIDs.count
            }
            try await store.commitAsync(next,profiles:[profileID:source],nodeSources:applied.nodeSources)
            database = next
            if let warning = applied.warning { notice = warning }
        } catch {
            database = previous
            if let before { _ = try? await applyConfiguration(source:before) }
            throw error
        }
    }

    func updateDueCompositionSources() async {
        guard !busy,isComposition,let profileID = database.activeProfileID,
              await configurationLoader.nodeSourcesDue(profileID:profileID),
              !busy,database.activeProfileID == profileID,!shuttingDown else { return }
        do { try await refreshCompositionSources(.due,background:true) }
        catch is CancellationError {}
        catch {
            await configurationLoader.retryNodeSources(profileID:profileID)
            appendLog(level:"warning",source:"节点源",message:"刷新失败，已保留上次可用配置："+Redactor.clean(error.localizedDescription))
        }
    }

    func nodeSourceWarning(_ sources: [String]) -> String? {
        guard !sources.isEmpty else { return nil }
        appendLog(level:"warning",source:"节点源",message:"更新失败，使用缓存或内嵌节点："+Redactor.clean(sources.joined(separator:"、")))
        return "部分节点源更新失败，正在使用上次可用节点"
    }
}
