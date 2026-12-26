import Foundation
import LumaRouteCore

struct SessionRoute: Identifiable {
    var id: UUID { rule.id }
    let profile: UUID
    let rule: CustomRule
    var until: Date?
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
        let key = CompositionRouting.matchKey(type:route.rule.type,payload:route.rule.payload)
        let rest = overrides.filter {
            $0.profile != route.profile || CompositionRouting.matchKey(type:$0.rule.type,payload:$0.rule.payload) != key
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
}
