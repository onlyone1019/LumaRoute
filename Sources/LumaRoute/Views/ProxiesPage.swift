import SwiftUI
import LumaRouteCore

struct ProxyNodeFilter {
    var search = ""
    var region: ProxyRegion? = nil
    var source = "全部来源"
    func includes(_ node: ProxyNode, profile: String?, ignoreSearch: Bool = false) -> Bool {
        (ignoreSearch || search.isEmpty || node.name.localizedCaseInsensitiveContains(search)) &&
        (source == "全部来源" || (profile ?? node.providerName ?? "配置") == source) &&
        (region == nil || region!.matches(node.name))
    }
}

struct ProxiesPage: View {
    @EnvironmentObject var store: AppStore
    @State private var filter = ProxyNodeFilter()
    @State private var tab = "groups"
    var visibleGroups: [ProxyNode] {
        store.groups.filter { group in
            if filter.search.isEmpty && filter.region == nil && filter.source == "全部来源" { return true }
            let groupMatchesSearch = !filter.search.isEmpty && group.name.localizedCaseInsensitiveContains(filter.search)
            if groupMatchesSearch && filter.region == nil && filter.source == "全部来源" { return true }
            return (group.all ?? []).contains { name in
                store.proxies[name].map { filter.includes($0,profile:store.proxySourceName(for:$0),ignoreSearch:groupMatchesSearch) } ?? false
            }
        }
    }
    var testCandidates: [ProxyNode] {
        var seen: Set<String> = []
        var result: [ProxyNode] = []
        for group in visibleGroups {
            let groupMatchesSearch = !filter.search.isEmpty && group.name.localizedCaseInsensitiveContains(filter.search)
            for name in group.all ?? [] where seen.insert(name).inserted {
                if let node = store.proxies[name], !node.isGroup,
                   filter.includes(node,profile:store.proxySourceName(for:node),ignoreSearch:groupMatchesSearch) {
                    result.append(node)
                }
            }
        }
        return result.sorted { $0.name < $1.name }
    }
    private var allLeafNodes: [ProxyNode] {
        if store.isComposition {
            return store.groups.flatMap { $0.all ?? [] }.compactMap { store.proxies[$0] }.filter { !$0.isGroup }
        }
        return store.proxies.values.filter { !$0.isGroup }
    }
    private var availableRegions: [ProxyRegion] {
        ProxyRegion.available(in: allLeafNodes.map(\.name))
    }
    private var sourceNames: [String] {
        Set(allLeafNodes.map { store.proxySourceName(for:$0) }).sorted()
    }
    var body: some View {
        VStack(spacing:14) {
            PageHeader(title:"代理",subtitle:store.isComposition ? "组合模式 · \(store.groups.first.map { store.selectionChain(for:$0) } ?? store.activeNode)" : store.database.settings.mode == .global ? "全局模式 · 在 GLOBAL 中选择节点" : "\(store.groups.count) 个策略组 · 单击节点即可切换") {
                Picker("代理页面",selection:$tab) { Text("策略组").tag("groups"); Text("链式代理").tag("chains") }.labelsHidden().pickerStyle(.segmented).fixedSize()
                if tab == "groups" {
                    Button("测试全部") { store.testNodes(testCandidates) }.buttonStyle(.borderedProminent).disabled(!store.coreReady || store.testRunning || testCandidates.isEmpty)
                }
            }
            if tab == "chains" { ProxyChainsView() }
            else { strategyGroups }
        }
        .onChange(of: store.database.activeProfileID) { _, _ in
            filter.region = nil
            filter.source = "全部来源"
        }
        .onChange(of: availableRegions) { _, regions in
            if let selected = filter.region, !regions.contains(selected) { filter.region = nil }
        }
        .onChange(of: sourceNames) { _, sources in
            if filter.source != "全部来源", !sources.contains(filter.source) { filter.source = "全部来源" }
        }
    }
    private var strategyGroups: some View {
        VStack(spacing:14) {
            HStack(spacing:10) {
                SearchField(placeholder:store.isComposition ? "搜索节点":"搜索策略组或节点",text:$filter.search)
                LumaPicker("代理模式",selection:Binding(get:{store.database.settings.mode},set:{store.setMode($0)}),value:store.database.settings.mode.label+"模式") {
                    ForEach(RouteMode.allCases) { Text($0.label+"模式").tag($0) }
                }.frame(width:120).disabled(store.busy)
                if !availableRegions.isEmpty {
                    LumaPicker("地区",selection:Binding(get:{filter.region?.rawValue ?? ""},set:{ filter.region = ProxyRegion(rawValue:$0) }),value:filter.region?.label ?? "全部地区") {
                        Text("全部地区").tag("")
                        ForEach(availableRegions) { Text($0.label).tag($0.rawValue) }
                    }.frame(width:128)
                }
                if sourceNames.count > 1 {
                    LumaPicker("来源",selection:$filter.source,value:filter.source) {
                        Text("全部来源").tag("全部来源")
                        ForEach(sourceNames,id:\.self) { Text($0).tag($0) }
                    }.frame(width:160)
                }
            }.controlSize(.regular)
            if store.groups.isEmpty { EmptyMessage(title:"尚无策略组",detail:"导入并启用订阅后，策略组与节点会显示在这里。") }
            else {
                ScrollView {
                    LazyVStack(spacing:10) {
                        ForEach(Array(visibleGroups.enumerated()),id:\.element.id) { index, group in
                            ProxyGroupCard(group:group,filter:filter,defaultExpanded:store.isComposition || index == 0)
                        }
                        if visibleGroups.isEmpty { EmptyMessage(icon:"magnifyingglass",title:"没有匹配的策略组",detail:"试试其他关键词、地区或来源。") }
                    }
                }
                HStack {
                    if !store.isComposition {
                        Text("单击节点即可切换；选择其他策略组时保留代理链关系").font(.system(size:12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.testTotal > 0 {
                        Text("\(store.testRunning ? "测试" : store.testProgress == store.testTotal ? "已完成" : "已停止") \(store.testProgress)/\(store.testTotal)").font(.system(size:12)).monospacedDigit()
                        if store.testRunning { Button("停止") { store.cancelTests() } }
                    }
                }
            }
        }
    }
}
