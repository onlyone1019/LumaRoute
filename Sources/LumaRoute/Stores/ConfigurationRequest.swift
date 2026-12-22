import Foundation
import LumaRouteCore

struct ConfigurationRequest {
    var settings: NetworkSettings?
    var source: String?
    var rules: [CustomRule]?
    var strategies: [GroupStrategy]?
    var profileID: UUID?
    var selectionSnapshot: [GroupSelection]?
    var ruleSubscriptions: [RuleSubscriptionSnapshot]?
    var configuration: AppDatabase?
    var nodeSourceOperationID: UUID?
    var persistNodeSources = true
    var preserveLiveSelection = true
    var waitsForCommit = false
    var includeSessionRoutes = true
}
