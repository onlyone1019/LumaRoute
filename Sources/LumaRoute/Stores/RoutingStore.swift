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
            refs.append(ChainReference(id: "rule-\(rule.id.uuidString)", summary: "自定义规则 · \(typeLabel) \(rule.payload)"))
        }
        for sub in (database.ruleSubscriptions ?? []) where sub.enabled && sub.profileID == profileID && sub.target == groupName {
            let title = (try? RuleCatalogEntry.entry(sub.catalogID).title) ?? sub.catalogID
            refs.append(ChainReference(id: "sub-\(sub.id.uuidString)", summary: "规则订阅 · \(title)"))
        }
        return refs
    }

    func saveProxyChains(_ chains: [ProxyChain], profileID: UUID, disableReferencingRules: Bool = false) async throws {
        guard database.activeProfileID == profileID,let index = database.profiles.firstIndex(where:{$0.id == profileID}) else {
            throw LumaError.message("当前配置已改变，请重新打开链路编辑器")
        }
        let previous = database
        let removed = Set((previous.profiles[index].proxyChains ?? []).filter(\.enabled).map(\.groupName)).subtracting(chains.filter(\.enabled).map(\.groupName))
        let referencingSummaries = removed.sorted().flatMap { chainReferences(for: $0, profileID: profileID) }
        var next = previous
        if !referencingSummaries.isEmpty {
            guard disableReferencingRules else {
                let preview = referencingSummaries.prefix(3).map(\.summary).joined(separator: "、")
                let suffix = referencingSummaries.count > 3 ? " 等共 \(referencingSummaries.count) 条" : ""
                throw LumaError.message("此链路仍被分流规则使用（\(preview)\(suffix)），请先修改对应规则，再停用、删除或改名")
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
            let applied = try await applyConfiguration(source:source,configuration:next,persistNodeSources:false)
            next.settings = database.settings
            next.savedChoices = database.savedChoices
            if isComposition { next.profiles[index].nodeCount = compositionNodeIDs.count }
            let contents = isComposition ? source.map { [profileID:$0] } ?? [:]:[:]
            try await store.commitAsync(next,profiles:contents,nodeSources:applied.nodeSources)
            database = next
            await refresh()
            if disableReferencingRules && !referencingSummaries.isEmpty {
                notice = applied.warning ?? "已停用 \(referencingSummaries.count) 条关联分流规则并更新链式代理"
            } else {
                notice = applied.warning ?? "链式代理已保存，可在分流规则中选择链路出口"
            }
        } catch {
            database = previous
            if attemptedApply { _ = try? await applyConfiguration(configuration:previous) }
            throw error
        }
    }

    var routingTargets: [(name:String,label:String)] {
        var result = [(name:"DIRECT",label:"直连"),(name:"REJECT",label:"拒绝连接")]
        for group in groups where group.name != "GLOBAL" && !result.contains(where:{$0.name == group.name}) { result.append((group.name,group.name)) }
        for chain in activeProfile?.proxyChains ?? [] where chain.enabled && !result.contains(where:{$0.name == chain.groupName}) {
            result.append((chain.groupName,chain.groupName))
        }
        return result
    }
    func saveRoutingRule(_ rule: CustomRule,profileID: UUID?) async throws {
        guard database.activeProfileID == profileID,activeProfile != nil else { throw LumaError.message("当前配置已改变，请重新打开分流编辑器") }
        guard routingTargets.contains(where:{$0.name == rule.target}) else { throw LumaError.message("目标策略已不存在，请重新选择") }
        var normalized = rule
        if let groupID = normalized.groupID, !currentCustomRuleGroups.contains(where: { $0.id == groupID }) {
            normalized.groupID = nil
        }
        let saved = try RoutingTools.saving(normalized,in:currentCustomRules,groups:currentCustomRuleGroups)
        try await applyRules(saved.rules,groups:saved.groups)
        notice = "分流规则已应用；新连接生效，已有连接保持原出口"
    }
}
