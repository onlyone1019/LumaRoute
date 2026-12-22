import Foundation
import LumaRouteCore

struct SessionRoute: Identifiable {
    var id: UUID { rule.id }
    let profile: UUID
    var rule: CustomRule
    var until: Date?
    var service: ServiceCheck?
    var region: String?
    var candidates = [ProbeTarget]()
    var selection: StableExit?
    var next = Date().addingTimeInterval(300)
    var expired: Bool { until.map { $0 <= Date() } ?? false }
}

extension NetworkManager {
    func rules(for profile: UUID?) -> [CustomRule] {
        overrides.filter { !$0.expired && $0.profile == profile }.map(\.rule)
    }

    func install(_ route: SessionRoute, on app: AppStore) async throws {
        guard app.database.activeProfileID == route.profile, app.database.settings.mode == .rule else {
            throw LumaError.message(L10n.t("nm.ruleMode"))
        }
        try route.rule.validate()
        let rest = overrides.filter {
            $0.profile != route.profile || $0.rule.type != route.rule.type || $0.rule.payload != route.rule.payload
        }
        try await replace([route] + rest,on:app)
    }

    func replace(_ routes: [SessionRoute],on app: AppStore) async throws {
        guard app.coreReady else { throw LumaError.message(L10n.t("status.not_running")) }
        let previous = overrides
        overrides = routes
        do {
            try await app.applyRoutingConfiguration()
            event(L10n.t("nm.session")+" · "+String(rules(for:app.database.activeProfileID).count),kind:.route)
            app.notice = L10n.t("store.routing.applied")
        } catch {
            overrides = previous
            throw error
        }
    }

    // Only explicitly armed exits are probed. A single private core runs at
    // a time. Recheck the backup only after a confirmed sequence of failures.
    typealias ExitCheck = @Sendable (ServiceCheck,ProbeTarget,ProbeEndpoint) async throws -> ProbeResult
    func scheduleProbe(_ app: AppStore,check: @escaping ExitCheck = { service,_,endpoint in
        try await service.probe(via:endpoint)
    }) {
        guard !app.shuttingDown,!app.network.sleeping,app.coreReady,probeTask == nil,!app.serviceChecks.running,app.database.settings.mode == .rule,
              let index = overrides.firstIndex(where:{ $0.profile == app.database.activeProfileID &&
                  $0.selection != nil && $0.next <= Date() }),
              let service = overrides[index].service, var selection = overrides[index].selection,
              let source = app.coordinator.probeSource, let runner = app.runner else { return }
        overrides[index].next = Date().addingTimeInterval(300)
        var route = overrides[index]
        guard let pinned = route.candidates.first(where:{ $0.name == selection.current }) else { return }
        let revision = app.coordinator.configurationRevision
        let live = app.proxies, providers = app.monitor.cachedProviders
        let settings = app.database.settings, uplink = app.network.lastRouteSnapshot
        let helper = app.helperActive
        probeTask = Task {
            defer { probeTask = nil }
            let session = ServiceProbeRoute(binary:await runner.binary)
            var status = ServiceCheck.Status.unconfirmed
            var backup: String?
            do {
                let home = helper ? nil : await runner.home
                try await session.start(source:source,targets:route.candidates,live:live,providers:providers,
                    settings:settings,uplink:uplink?.primaryInterface,cacheHome:home)
                status = try await check(service,pinned,session.select(pinned)).verdict.status
                if selection.failures >= 2 && (status == .network || status == .restricted) {
                    for target in route.candidates where target != pinned {
                        let result = try await check(service,target,session.select(target))
                        if result.verdict.status == .limited { break }
                        if result.verdict.status.countsAsAccessible,
                           route.region == nil || result.verdict.region?.uppercased() == route.region {
                            backup = target.name
                            break
                        }
                    }
                }
            } catch { status = .unconfirmed }
            let closed = await Task { await session.close() }.value
            guard closed else {
                app.notice = L10n.t("nm.cleanup")
                event(L10n.t("nm.cleanup"),kind:.warning)
                return
            }
            guard !Task.isCancelled,!app.busy,!app.network.sleeping,!app.shuttingDown,app.database.settings.mode == .rule,
                  revision == app.coordinator.configurationRevision,app.network.lastRouteSnapshot == uplink,
                  let position = overrides.firstIndex(where:{ $0.id == route.id }) else { return }
            if selection.evaluate(status,backup:backup) {
                let old = route.rule.target
                route.rule.target = selection.current
                route.selection = selection
                app.perform {
                    try await self.install(route,on:app)
                    self.event(service.title+" · "+old+" → "+selection.current+" · "+status.title+" ×3",kind:.route)
                }
            } else { overrides[position].selection = selection }
        }
    }
}
