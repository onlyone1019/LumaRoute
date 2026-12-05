import Foundation

/// A composition is a local profile combining multiple member subscriptions
/// into one clean main selector with built-in CN direct routing and custom rules.
public struct SubscriptionComposition: Codable, Equatable, Sendable {
    public var profileIDs: [UUID] = []
    public var customRules: [CustomRule] = []
    public var customRuleGroups: [CustomRuleGroup] = []
    public var providerDownloadRoutes: [String:SubscriptionDownloadRoute]? = nil
    public static let mainGroup = "主代理"
    public static let fallbackGroup = "自动故障转移"
    public static let automaticGroup = "自动最低延迟"
    public init() {}

    public static func choiceKey(_ profileID: UUID,group: String = SubscriptionComposition.mainGroup) -> String {
        group == mainGroup ? "composition/" + profileID.uuidString : "composition/" + profileID.uuidString + "/" + group
    }

    public static func encodeChoice(_ node: String, identities: [String:String]) -> String {
        if [mainGroup, fallbackGroup, automaticGroup, "DIRECT", "REJECT"].contains(node) { return "strategy:" + node }
        if let id = identities[node] { return "node:" + id }
        return "name:" + node
    }

    public static func decodeChoice(_ stored: String?, identities: [String:String]) -> String? {
        guard let stored, !stored.isEmpty else { return nil }
        if stored.hasPrefix("strategy:") {
            return String(stored.dropFirst("strategy:".count))
        }
        if stored.hasPrefix("node:") {
            let id = String(stored.dropFirst("node:".count))
            return identities.first(where: { $0.value == id })?.key
        }
        if stored.hasPrefix("name:") {
            return String(stored.dropFirst("name:".count))
        }
        return nil
    }

    public func validate(profiles: [Profile]) throws {
        let available = Set(profiles.filter { $0.composition == nil }.map(\.id))
        let members = Set(profileIDs)
        guard (2...16).contains(profileIDs.count), members.count == profileIDs.count, members.isSubset(of: available) else {
            throw LumaError.message("请选择 2 至 16 个不同订阅；组合不能引用另一个组合")
        }
    }
    public func aliases(profiles: [Profile]) -> [UUID:String] {
        let originals = profiles.filter { $0.composition == nil && profileIDs.contains($0.id) }
        func clean(_ name: String) -> String {
            let value = String(name.map { ",:#[]\n\r".contains($0) ? Character(" "):$0 }.prefix(32)).trimmingCharacters(in:.whitespacesAndNewlines)
            return value.isEmpty ? "订阅":value
        }
        let counts = Dictionary(grouping:originals,by:{clean($0.name)}).mapValues(\.count)
        return Dictionary(uniqueKeysWithValues:originals.map { profile in
            let name = clean(profile.name)
            return (profile.id,counts[name,default:0] > 1 ? name+" · "+profile.id.uuidString.prefix(8):name)
        })
    }
}
