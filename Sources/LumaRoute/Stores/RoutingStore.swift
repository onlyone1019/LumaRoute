import Foundation
import LumaRouteCore

struct ChainReference: Identifiable, Equatable {
    let id: String
    let summary: String
}

extension AppStore {
    func chainReferences(for groupName: String, profileID: UUID?) -> [ChainReference] {
        guard let profileID else { return [] }
        let targetProfile = database.profiles.first { $0.id == profileID }
        let rules = targetProfile?.composition?.customRules ?? database.customRules
        var refs: [ChainReference] = []
        for rule in rules where rule.enabled && rule.target == groupName {
            let typeLabel = CompositionRouting.types.first { $0.value == rule.type }?.label ?? rule.type
            refs.append(ChainReference(id: "rule-\(rule.id.uuidString)", summary: L10n.f("store.chain.ref_rule", typeLabel, rule.payload)))
        }
        for sub in (database.ruleSubscriptions ?? []) where sub.enabled && sub.profileID == profileID && sub.target == groupName {
            let title = (try? RuleCatalogEntry.entry(sub.catalogID).title) ?? sub.catalogID
            refs.append(ChainReference(id: "sub-\(sub.id.uuidString)", summary: L10n.f("store.chain.ref_sub", title)))
        }
        return refs
    }

    func saveProxyChains(_ chains: [ProxyChain], profileID: UUID, disableReferencingRules: Bool = false) async throws {
        guard database.activeProfileID == profileID,let index = database.profiles.firstIndex(where:{$0.id == profileID}) else {
            throw LumaError.message(L10n.t("store.chain.profile_changed"))
        }
        let previous = database
        let removed = Set((previous.profiles[index].proxyChains ?? []).filter(\.enabled).map(\.groupName)).subtracting(chains.filter(\.enabled).map(\.groupName))
        let referencingSummaries = removed.sorted().flatMap { chainReferences(for: $0, profileID: profileID) }
        var next = previous
        if !referencingSummaries.isEmpty {
            guard disableReferencingRules else {
                let preview = referencingSummaries.prefix(3).map(\.summary).joined(separator: "、")
                let suffix = referencingSummaries.count > 3 ? L10n.f("store.chain.ref_more", referencingSummaries.count) : ""
                throw LumaError.message(L10n.f("store.chain.in_use", preview, suffix))
            }
            if next.profiles[index].composition != nil {
                if var rules = next.profiles[index].composition?.customRules {
                    for i in rules.indices where rules[i].enabled && removed.contains(rules[i].target) { rules[i].enabled = false }
                    next.profiles[index].composition?.customRules = rules
                }
            } else {
                for i in next.customRules.indices where next.customRules[i].enabled && removed.contains(next.customRules[i].target) {
                    next.customRules[i].enabled = false
                }
            }
            if var subs = next.ruleSubscriptions {
                for i in subs.indices where subs[i].enabled && subs[i].profileID == profileID && removed.contains(subs[i].target) {
                    subs[i].enabled = false
                }
                next.ruleSubscriptions = subs
            }
        }
        next.profiles[index].proxyChains = chains.isEmpty ? nil:chains
        // Resolve and validate before touching the running core or persisted state.
        let source = try await activeSource(configuration:next)
        var attemptedApply = false
        do {
            attemptedApply = true
            let applied = try await applyConfiguration(.init(source:source,configuration:next,persistNodeSources:false))
            next.settings = database.settings
            next.savedChoices = database.savedChoices
            if isComposition { next.profiles[index].nodeCount = applied.nodeCount }
            let contents = isComposition ? source.map { [profileID:$0] } ?? [:]:[:]
            try await store.commitAsync(next,profiles:contents,nodeSources:applied.nodeSources)
            await coordinator.confirm(self,next)
            await refresh()
            if disableReferencingRules && !referencingSummaries.isEmpty {
                notice = applied.warning ?? L10n.f("store.chain.saved_disabled_refs", referencingSummaries.count)
            } else {
                notice = applied.warning ?? L10n.t("store.chain.saved")
            }
        } catch {
            if attemptedApply { try await self.coordinator.rollback(self, previous:previous, cause:error) }
            throw error
        }
    }

    var routingTargets: [(name:String,label:String)] {
        var result = [(name:"DIRECT",label:L10n.t("policy.direct")),(name:"REJECT",label:L10n.t("policy.reject"))]
        for group in groups where group.name != "GLOBAL" && !result.contains(where:{$0.name == group.name}) { result.append((group.name,L10n.displayGroupName(group.name))) }
        for chain in activeProfile?.proxyChains ?? [] where chain.enabled && !result.contains(where:{$0.name == chain.groupName}) {
            result.append((chain.groupName,L10n.displayGroupName(chain.groupName)))
        }
        return result
    }
    func saveRoutingRule(_ rule: CustomRule,profileID: UUID?) async throws {
        guard database.activeProfileID == profileID,activeProfile != nil else { throw LumaError.message(L10n.t("store.routing.profile_changed")) }
        guard routingTargets.contains(where:{$0.name == rule.target}) else { throw LumaError.message(L10n.t("store.routing.target_missing")) }
        var normalized = rule
        if let groupID = normalized.groupID, !currentCustomRuleGroups.contains(where: { $0.id == groupID }) {
            normalized.groupID = nil
        }
        let saved = try RoutingTools.saving(normalized,in:currentCustomRules,groups:currentCustomRuleGroups)
        try await applyRules(saved.rules,groups:saved.groups)
        notice = L10n.t("store.routing.applied")
    }
}
