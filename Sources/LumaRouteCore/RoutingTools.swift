import Foundation
import Darwin

public enum RoutingTools {
    public static func domainRule(for connection: LiveConnection) throws -> CustomRule {
        let host = connection.target.trimmingCharacters(in:.whitespacesAndNewlines)
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET,host,&v4) == 1 { return CustomRule(type:"IP-CIDR",payload:host+"/32") }
        if inet_pton(AF_INET6,host,&v6) == 1 { return CustomRule(type:"IP-CIDR6",payload:host+"/128") }
        return CustomRule(type:"DOMAIN",payload:try CompositionRouting.normalizedDomain(host))
    }
    public static func applicationRule(for connection: LiveConnection) throws -> CustomRule {
        let rule: CustomRule
        if let path = connection.metadata.processPath,!path.isEmpty { rule = CustomRule(type:"PROCESS-PATH",payload:path) }
        else if let name = connection.metadata.process,!name.isEmpty { rule = CustomRule(type:"PROCESS-NAME",payload:name) }
        else { throw LumaError.message(L10n.t("error.routing.unknown_app")) }
        try rule.validate(); return rule
    }
    public static func subscription(for connection: LiveConnection,profiles: [Profile],activeID: UUID?) -> String {
        guard let active = profiles.first(where:{$0.id == activeID}) else { return L10n.t("routing.unknown_sub") }
        let chain = connection.chains ?? []
        if chain.contains("DIRECT") { return L10n.t("policy.direct") }
        if chain.contains("REJECT") || chain.contains("REJECT-DROP") { return L10n.t("routing.blocked") }
        guard let composition = active.composition else { return active.name }
        let aliases = composition.aliases(profiles:profiles)
        let matches = composition.profileIDs.filter { id in
            guard let alias = aliases[id] else { return false }
            return chain.contains { $0.hasPrefix("["+alias+"] ") }
        }
        let names = matches.compactMap { id in profiles.first { $0.id == id }?.name }
        if !names.isEmpty { return names.joined(separator:" → ") }
        if let chainName = chain.first(where:{ $0.hasPrefix("链式 · ") }) { return L10n.displayGroupName(chainName) }
        return L10n.t("routing.unknown_source")
    }
    /// Insert at highest custom priority so a broad earlier rule cannot hide this action.
    /// Grouped rules join the top of their target group without disturbing that group's position.
    public static func saving(_ rule: CustomRule,in rules: [CustomRule]) throws -> [CustomRule] {
        try rule.validate()
        let matchesTarget: (CustomRule) -> Bool = { $0.id == rule.id || ($0.type == rule.type && $0.payload == rule.payload) }
        let priorSameGroupIndex: Int? = {
            guard let groupID = rule.groupID else { return nil }
            return rules.firstIndex(where: { $0.groupID == groupID })
        }()
        var filtered = rules.filter { !matchesTarget($0) }
        if let groupID = rule.groupID {
            if let groupStart = filtered.firstIndex(where: { $0.groupID == groupID }) {
                filtered.insert(rule, at: groupStart)
                return filtered
            }
            if let priorSameGroupIndex {
                let removedBefore = rules.prefix(priorSameGroupIndex).filter(matchesTarget).count
                let insertion = min(max(0, priorSameGroupIndex - removedBefore), filtered.count)
                filtered.insert(rule, at: insertion)
                return filtered
            }
        }
        return [rule] + filtered
    }

    /// Group-aware save that preserves empty and single-rule group positions via `CustomRuleFolderLayout`.
    public static func saving(_ rule: CustomRule,in rules: [CustomRule],groups: [CustomRuleGroup]) throws -> (rules: [CustomRule], groups: [CustomRuleGroup]) {
        try rule.validate()
        guard !groups.isEmpty else {
            var standalone = rule
            standalone.groupID = nil
            return (try saving(standalone, in: rules), groups)
        }
        var entries = CustomRuleFolderLayout.entries(rules: rules, groups: groups)
        let isDuplicate: (CustomRule) -> Bool = { $0.id == rule.id || ($0.type == rule.type && $0.payload == rule.payload) }
        entries.removeAll { entry in
            if case .rule(let existing) = entry { return isDuplicate(existing) }
            return false
        }
        for idx in entries.indices {
            if case .group(let group, var children) = entries[idx] {
                children.removeAll(where: isDuplicate)
                entries[idx] = .group(group, children)
            }
        }
        if let groupID = rule.groupID,
           let idx = entries.firstIndex(where: { $0.id == groupID }),
           case .group(let group, var children) = entries[idx] {
            children.insert(rule, at: 0)
            entries[idx] = .group(group, children)
        } else {
            var standalone = rule
            standalone.groupID = nil
            entries.insert(.rule(standalone), at: 0)
        }
        return CustomRuleFolderLayout.flatten(entries)
    }
}
