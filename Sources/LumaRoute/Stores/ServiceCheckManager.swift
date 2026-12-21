import Foundation
import Combine
import LumaRouteCore

struct CheckKey: Hashable, Sendable, Identifiable {
    let target: ProbeTarget?
    let service: ServiceCheck
    var id: Self { self }
}

@MainActor
final class ServiceCheckManager: ObservableObject {
    @Published var comparing = false
    @Published var category: ServiceCheck.Category?
    @Published var filters = CheckFilters() {
        didSet {
            if filters != oldValue { matrixOrigin = .zero }
            if let service = filters.service, let sorted = sort.service, sorted != service { sortBy(nil) }
        }
    }
    @Published var sort = CheckSort()
    var frozenOrder = [ProbeTarget]()
    var scores = [ProbeTarget:Int]()
    var matrixOrigin = CGPoint.zero
    var routeAnchor: ServiceCheck?
    @Published var targets = [ProbeTarget]() {
        didSet {
            if running { frozenOrder.removeAll { !targets.contains($0) } }
            if targets != oldValue { matrixOrigin = .zero; filters = CheckFilters() }
        }
    }
    @Published var services = Set(ServiceCheck.allCases) {
        didSet {
            if services != oldValue {
                if let service = filters.service, !services.contains(service) { filters.service = nil }
                if let service = sort.service, !services.contains(service) { sortBy(nil) }
                matrixOrigin = .zero
                resetScores()
            }
        }
    }
    @Published private(set) var running = false
    private struct Progress {
        var stopped = false
        var total = 0
        var completed = 0
        var single = false
    }
    @Published private var progress = [Bool:Progress]()
    private var batch: Progress {
        get { progress[comparing] ?? Progress() }
        set { progress[comparing] = newValue }
    }
    var stopped: Bool { batch.stopped }
    var total: Int { batch.total }
    var completed: Int { batch.completed }
    var single: Bool { batch.single }
    func choose(_ selected:[ProbeTarget],services:Set<ServiceCheck>) {
        guard !running else { return }
        if selected != targets || services != self.services { progress[true] = nil }
        targets = selected
        self.services = services
    }

    func matching(service:ServiceCheck?,status:ServiceCheck.Status?,search:String) -> [ProbeTarget] {
        let columns = service.map { [$0] } ?? Array(services)
        return targets.filter { exit in
            if !search.isEmpty && !exit.title.localizedCaseInsensitiveContains(search) { return false }
            guard let status else { return true }
            return columns.contains { results[CheckKey(target:exit,service:$0)]?.verdict.status == status }
        }
    }
    @Published private(set) var cleanupFailed = false
    @Published private(set) var choices = [ProbeTarget]()
    private(set) var task: Task<Void,Never>?
    private(set) var results = [CheckKey:ProbeResult]()
    private(set) var reused = Set<CheckKey>()
    private(set) var pending = Set<CheckKey>()
    private var profile: UUID?
    private var revision: UUID?
    private struct RouteSnapshot: Equatable {
        let dates: [String:String]
        let choices: [String:String]

        init(_ live:[String:ProxyNode],_ providers:[String:Provider]) {
            dates = providers.filter { $0.value.vehicleType != "Compatible" }.mapValues { $0.updatedAt ?? "" }
            choices = live.compactMapValues(\.now)
        }

        func changed(_ path:ProbeDependencies,since other:Self) -> Bool {
            path.groups.contains { choices[$0] != other.choices[$0] } ||
                path.providers.contains { dates[$0] != other.dates[$0] }
        }
    }
    private var snapshot: RouteSnapshot?
    private var paths = [ProbeTarget:ProbeDependencies]()
    private var activeJobs = Set<CheckKey>()
    private let cacheLifetime: TimeInterval = 300
    var count: Int { comparing ? targets.count * services.count : ServiceCheck.allCases.count }

    func refresh(_ app: AppStore) {
        let current = app.database.activeProfileID
        if profile != current {
            invalidate()
            targets = []
            profile = current
        }
        let next = ProbeTarget.candidates(nodes:app.proxies,providers:app.monitor.cachedProviders,chains:app.activeProfile?.proxyChains ?? [])
        if choices != next {
            choices = next
            let valid = Set(next)
            targets.removeAll { !valid.contains($0) }
        }
    }

    func routesChanged(_ live:[String:ProxyNode],providers:[String:Provider]) {
        guard let previous = snapshot else { return }
        let next = RouteSnapshot(live,providers)
        guard next != previous else { return }
        snapshot = next
        // The main proxy follows live policy. Isolated comparisons are pinned
        // and depend only on their own groups and provider revisions.
        invalidateCurrentRoute()
        invalidateComparisons(since:previous)
    }

    func changingChoice(revision:UUID) {
        self.revision = revision
        invalidateCurrentRoute()
    }

    private func invalidateCurrentRoute() {
        if running && !comparing { cancel() }
        guard progress[false] != nil else { return }
        for service in ServiceCheck.allCases {
            let key = CheckKey(target:nil,service:service)
            results.removeValue(forKey:key)
            reused.remove(key)
        }
        progress[false] = nil
    }

    private func invalidateComparisons(since previous:RouteSnapshot) {
        guard let snapshot else { return }
        let stale = paths.compactMap { snapshot.changed($0.value,since:previous) ? $0.key : nil }
        guard !stale.isEmpty else { return }
        for target in stale {
            paths.removeValue(forKey:target)
            scores.removeValue(forKey:target)
            for service in ServiceCheck.allCases {
                let key = CheckKey(target:target,service:service)
                reused.remove(key)
                if running && activeJobs.contains(key) && !stopped {
                    // Count the invalidated job once and reject late responses.
                    results[key] = .unconfirmed
                    if pending.remove(key) != nil { batch.completed += 1 }
                } else { results.removeValue(forKey:key) }
            }
        }
        if running && comparing { objectWillChange.send() }
        else { progress[true] = nil }
    }

    func invalidate() {
        cancel()
        scores.removeAll(); results.removeAll(); reused.removeAll(); pending.removeAll()
        progress.removeAll()
        snapshot = nil; paths.removeAll(); activeJobs.removeAll()
        revision = nil
    }

    func cancel() {
        guard running else { return }
        task?.cancel()
        batch.stopped = true
        pending.removeAll()
    }

    typealias Fetch = @Sendable (ServiceCheck,ProbeEndpoint) async throws -> ProbeResult
    func start(_ app:AppStore, only key:CheckKey? = nil,
               fetch:@escaping Fetch = { try await $0.probe(via:$1) }) {
        guard !running,app.coreReady,!app.busy,!app.shuttingDown,!app.network.sleeping,let runner = app.runner else { return }
        refresh(app)
        if let key {
            if let target = key.target {
                guard comparing, targets.contains(target), services.contains(key.service) else { return }
            } else if comparing { return }
        }
        let currentRevision = app.coordinator.configurationRevision
        if revision != currentRevision { invalidate() }
        revision = currentRevision
        let providers = app.monitor.cachedProviders
        routesChanged(app.proxies,providers:providers)
        let initial = snapshot ?? RouteSnapshot(app.proxies,providers)
        snapshot = initial
        let exits: [ProbeTarget?] = comparing ? targets.map { $0 } : [nil]
        let checks = ServiceCheck.allCases.filter { !comparing || services.contains($0) }
        let jobs = key.map { [$0] } ?? exits.flatMap { exit in checks.map { CheckKey(target:exit,service:$0) } }
        guard !jobs.isEmpty else { return }
        cleanupFailed = false
        batch = Progress(total:jobs.count,single:key != nil)
        let now = Date()
        if comparing { frozenOrder = orderedTargets }
        let work = jobs.filter { item in
            if key == nil,let value = results[item],now.timeIntervalSince(value.date) < cacheLifetime,
               [.reachable,.restricted,.authentication,.sample].contains(value.verdict.status) {
                reused.insert(item)
                return false
            }
            reused.remove(item)
            results.removeValue(forKey:item)
            return true
        }
        if comparing { resetScores() }
        pending = Set(work)
        batch.completed = total-work.count
        guard !work.isEmpty else { return }
        activeJobs = Set(jobs)
        running = true
        let endpoint = ProbeEndpoint(port:app.database.settings.mixedPort,api:app.api)
        let settings = app.database.settings
        let live = app.proxies,source = app.coordinator.probeSource
        let uplink = app.network.lastRouteSnapshot?.primaryInterface
        let helperActive = app.helperActive
        let queue = Dictionary(grouping:work,by:\.target)
        let order: [ProbeTarget?] = key.map { [$0.target] } ?? exits
        task = Task {
            defer { activeJobs.removeAll(); running = false; task = nil }
            let session = ServiceProbeRoute(binary:await runner.binary)
            let home = helperActive ? nil : await runner.home
            do {
                let requested = order.compactMap { $0 }.filter { queue[$0] != nil }
                if !requested.isEmpty {
                    guard let source else { throw LumaError.message("configuration") }
                    try await session.start(source:source,targets:requested,live:live,providers:providers,
                                            settings:settings,uplink:uplink,cacheHome:home)
                    let pinned = await session.dependencies
                    try Task.checkCancellation()
                    paths.merge(pinned) { _,new in new }
                    // The monitor can refresh while the temporary core starts.
                    invalidateComparisons(since:initial)
                }
                var limited = Set<ServiceCheck>()
                for target in order {
                    try Task.checkCancellation()
                    guard let items = queue[target],items.contains(where:pending.contains) else { continue }
                    guard self.revision == app.coordinator.configurationRevision else { invalidate(); break }
                    let route: ProbeEndpoint
                    if let target {
                        do { route = try await session.select(target) }
                        catch {
                            try Task.checkCancellation()
                            for item in items { accept(item,.unconfirmed) }
                            continue
                        }
                    } else { route = endpoint }
                    let active = items.filter { pending.contains($0) && !limited.contains($0.service) }
                    for blocked in items where limited.contains(blocked.service) { accept(blocked,.throttled) }
                    try await measure(active,via:route,fetch:fetch) { item,result in
                        guard self.revision == app.coordinator.configurationRevision else { self.invalidate(); return }
                        // Rate limits apply to the batch even if the originating
                        // route changed while its request was in flight.
                        if result.verdict.status == .limited { limited.insert(item.service) }
                        self.accept(item,result)
                    }
                }
            } catch {
                if !Task.isCancelled {
                    for item in Array(pending) { accept(item,.unconfirmed) }
                }
            }
            if !(await Task { await session.close() }.value) { cleanupFailed = true }
        }
    }

    private func accept(_ item:CheckKey,_ result:ProbeResult) {
        guard !Task.isCancelled,pending.remove(item) != nil else { return }
        results[item] = result
        if let target = item.target, result.verdict.status.countsAsAccessible {
            scores[target,default:0] += 1
        }
        batch.completed += 1
    }

    private struct Measurement: Sendable {
        let item: CheckKey
        let result: ProbeResult
    }
    private func measure(_ jobs:[CheckKey],via endpoint:ProbeEndpoint,
                        fetch:@escaping Fetch,
                        receive:(CheckKey,ProbeResult)->Void) async throws {
        try await withThrowingTaskGroup(of:Measurement.self) { group in
            var iterator = jobs.makeIterator()
            @MainActor func enqueue() {
                guard !Task.isCancelled,let item = iterator.next(),pending.contains(item) else { return }
                group.addTask {
                    try Task.checkCancellation()
                    return Measurement(item:item,result:try await fetch(item.service,endpoint))
                }
            }
            for _ in 0..<4 { enqueue() }
            while let next = try await group.next() {
                try Task.checkCancellation()
                receive(next.item,next.result)
                enqueue()
            }
        }
    }
}

extension AppStore {
    func openServiceChecks(_ node:ProxyNode? = nil) {
        let checks = serviceChecks
        checks.refresh(self)
        if !checks.running {
            if let node {
                guard let target = ProbeTarget.candidate(node,chains:activeProfile?.proxyChains ?? []),
                      checks.choices.contains(target) else { return }
                checks.comparing = true
                checks.choose([target],services:checks.services)
            } else { checks.comparing = false }
        }
        page = .checks
    }
}
