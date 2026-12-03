import Foundation
import LumaRouteCore

extension AppStore {
    func saveProxyChains(_ chains: [ProxyChain],profileID: UUID) async throws {
        guard database.activeProfileID == profileID,let index = database.profiles.firstIndex(where:{$0.id == profileID}) else {
            throw LumaError.message("当前配置已改变，请重新打开链路编辑器")
        }
        let previous = database
        let removed = Set((previous.profiles[index].proxyChains ?? []).filter(\.enabled).map(\.groupName)).subtracting(chains.filter(\.enabled).map(\.groupName))
        let references = currentCustomRules.filter(\.enabled).map(\.target)
            + (database.ruleSubscriptions ?? []).filter { $0.enabled && $0.profileID == profileID }.map(\.target)
        guard removed.isDisjoint(with:references) else { throw LumaError.message("此链路仍被分流规则使用，请先修改对应规则，再停用、删除或改名") }
        var next = previous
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
            notice = applied.warning ?? "链式代理已保存，可在分流规则中选择链路出口"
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
        try await applyRules(RoutingTools.saving(rule,in:currentCustomRules))
        notice = "分流规则已应用；新连接生效，已有连接保持原出口"
    }
}
