import SwiftUI
import LumaRouteCore

struct ProxyNodeFilter {
    var search = ""
    var region = "全部地区"
    var source = "全部来源"
    func includes(_ node: ProxyNode, profile: String?) -> Bool {
        (search.isEmpty || node.name.localizedCaseInsensitiveContains(search)) &&
        (source == "全部来源" || (node.providerName ?? profile ?? "配置") == source) &&
        (region != "日本" || node.name.range(of:"日本|东京|大阪|japan|tokyo|osaka|🇯🇵",options:[.regularExpression,.caseInsensitive]) != nil)
    }
}

struct ProxiesPage: View {
    @EnvironmentObject var store: AppStore
    @State private var filter = ProxyNodeFilter()
    @State private var tab = "groups"
    var visibleGroups: [ProxyNode] {
        store.groups.filter { group in
            (filter.search.isEmpty && filter.region == "全部地区" && filter.source == "全部来源") ||
            (!filter.search.isEmpty && group.name.localizedCaseInsensitiveContains(filter.search)) ||
            (group.all ?? []).contains { name in store.proxies[name].map { filter.includes($0,profile:store.proxySourceName(for:$0)) } ?? false }
        }
    }
    var testCandidates: [ProxyNode] {
        let names = Set(visibleGroups.flatMap { $0.all ?? [] })
        return names.compactMap { store.proxies[$0] }.filter { !$0.isGroup && filter.includes($0,profile:store.proxySourceName(for:$0)) }.sorted { $0.name < $1.name }
    }
    private var sourceNames: [String] {
        let nodes = store.isSingleGroup
            ? (store.groups.first?.all ?? []).compactMap { store.proxies[$0] }
            : store.proxies.values.filter { !$0.isGroup }
        return Set(nodes.map { store.proxySourceName(for:$0) }).sorted()
    }
    var body: some View {
        VStack(spacing:14) {
            PageHeader(title:"代理",subtitle:store.isSingleGroup ? "单组模式 · "+store.activeNode : store.database.settings.mode == .global ? "全局模式 · 在 GLOBAL 中选择节点" : "\(store.groups.count) 个策略组 · 按订阅顺序排列") {
                if tab == "groups" {
                    SearchField(placeholder:store.isSingleGroup ? "搜索节点":"搜索策略组或节点",text:$filter.search).frame(width:210)
                    Button("测试全部") { store.testNodes(testCandidates) }.buttonStyle(.borderedProminent).disabled(!store.coreReady || testCandidates.isEmpty)
                }
            }
            HStack {
                Picker("代理页面",selection:$tab) { Text("策略组").tag("groups"); Text("链式代理").tag("chains") }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
            }
            if tab == "chains" { ProxyChainsView() }
            else { strategyGroups }
        }
    }
    private var strategyGroups: some View {
        VStack(spacing:14) {
            HStack {
                if !store.isSingleGroup {
                    Picker("代理模式",selection:Binding(get:{store.database.settings.mode},set:{store.setMode($0)})) {
                        ForEach(RouteMode.allCases) { Text($0.label).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                Spacer()
                LumaPicker("地区",selection:$filter.region,value:filter.region) { Text("全部地区").tag("全部地区"); Text("日本").tag("日本") }.frame(width:150)
                LumaPicker("来源",selection:$filter.source,value:filter.source) {
                    Text("全部来源").tag("全部来源")
                    ForEach(sourceNames,id:\.self) { Text($0).tag($0) }
                }.frame(width:180)
            }.controlSize(.regular).padding(.vertical,4)
            if store.groups.isEmpty { EmptyMessage(title:"尚无策略组",detail:"导入并启用订阅后，策略组与节点会显示在这里。") }
            else {
                ScrollView {
                    LazyVStack(spacing:8) {
                        ForEach(visibleGroups) { group in ProxyGroupCard(group:group,filter:filter) }
                        if visibleGroups.isEmpty { EmptyMessage(icon:"magnifyingglass",title:"没有匹配的策略组",detail:"试试其他关键词、地区或来源。") }
                    }
                }
                HStack {
                    if !store.isSingleGroup {
                        Text("展开分组查看候选节点；选择其他策略组时保留代理链关系").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.testTotal > 0 {
                        Text("\(store.testRunning ? "测试" : store.testProgress == store.testTotal ? "已完成" : "已停止") \(store.testProgress)/\(store.testTotal)").font(.caption).monospacedDigit()
                        if store.testRunning { Button("停止") { store.cancelTests() } }
                    }
                }
            }
        }
    }
}
