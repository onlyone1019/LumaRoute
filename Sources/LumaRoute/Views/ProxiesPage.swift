import SwiftUI
import LumaRouteCore

struct ProxyNodeFilter {
    var search = ""
    var region: ProxyRegion? = nil
    var source = "全部来源"
    func includes(_ node: ProxyNode, profile: String?, ignoreSearch: Bool = false) -> Bool {
        (ignoreSearch || search.isEmpty || node.name.localizedCaseInsensitiveContains(search) || L10n.displayGroupName(node.name).localizedCaseInsensitiveContains(search)) &&
        (source == "全部来源" || (profile ?? node.providerName ?? L10n.t("proxy_source.profile")) == source) &&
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
            let groupMatchesSearch = !filter.search.isEmpty && (group.name.localizedCaseInsensitiveContains(filter.search) || L10n.displayGroupName(group.name).localizedCaseInsensitiveContains(filter.search))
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
            let groupMatchesSearch = !filter.search.isEmpty && (group.name.localizedCaseInsensitiveContains(filter.search) || L10n.displayGroupName(group.name).localizedCaseInsensitiveContains(filter.search))
            for name in group.all ?? [] where seen.insert(name).inserted {
                if let node = store.proxies[name], !node.isGroup,
                   filter.includes(node,profile:store.proxySourceName(for:node),ignoreSearch:groupMatchesSearch) {
                    result.append(node)
                }
            }
        }
        return result.sorted { $0.name < $1.name }
    }
    private var qualityNodes: [ProxyNode] {
        var seen = Set<String>()
        return store.groups.flatMap { $0.all ?? [] }.compactMap { name in
            guard seen.insert(name).inserted,let node = store.proxies[name],!node.isGroup else { return nil }
            return node
        }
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
            PageHeader(title:L10n.t("nav.proxies"),subtitle:store.isComposition ? L10n.f("proxies.subtitle.composition", store.groups.first.map { store.selectionChain(for:$0) } ?? store.activeNode) : store.database.settings.mode == .global ? L10n.t("proxies.subtitle.global") : L10n.f("proxies.subtitle.groups", store.groups.count)) {
                LumaSegmentedControl(L10n.t("proxies.tab.picker"),selection:$tab,options:[
                    .init(L10n.t("proxies.tab.groups"),value:"groups"),
                    .init(L10n.t("proxies.tab.chains"),value:"chains"),
                    .init(L10n.t("nm.quality"),value:"quality")
                ])
                if tab == "groups" {
                    Button(L10n.t("proxies.test_all")) { store.testNodes(testCandidates) }.buttonStyle(.borderedProminent).disabled(!store.coreReady || store.testRunning || testCandidates.isEmpty)
                }
            }
            if tab == "chains" { ProxyChainsView() }
            else if tab == "quality" { QualityPage(model:store.management,nodes:qualityNodes) }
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
                SearchField(placeholder:store.isComposition ? L10n.t("proxies.search.nodes") : L10n.t("proxies.search.groups_nodes"),text:$filter.search)
                LumaPicker(L10n.t("overview.proxy_mode"),selection:Binding(get:{store.database.settings.mode},set:{store.setMode($0)}),value:L10n.f("menu.mode.item", store.database.settings.mode.label)) {
                    ForEach(RouteMode.allCases) { Text(L10n.f("menu.mode.item", $0.label)).tag($0) }
                }.frame(width:148).disabled(store.busy)
                if !availableRegions.isEmpty {
                    LumaPicker(L10n.t("proxies.filter.region"),selection:Binding(get:{filter.region?.rawValue ?? ""},set:{ filter.region = ProxyRegion(rawValue:$0) }),value:filter.region?.label ?? L10n.t("proxies.filter.all_regions")) {
                        Text(L10n.t("proxies.filter.all_regions")).tag("")
                        ForEach(availableRegions) { Text($0.label).tag($0.rawValue) }
                    }.frame(width:160)
                }
                if sourceNames.count > 1 {
                    LumaPicker(L10n.t("logs.col.source"),selection:$filter.source,value:filter.source == "全部来源" ? L10n.t("logs.filter.all_sources") : filter.source) {
                        Text(L10n.t("logs.filter.all_sources")).tag("全部来源")
                        ForEach(sourceNames,id:\.self) { Text($0).tag($0) }
                    }.frame(width:168)
                }
            }.controlSize(.regular)
            if store.groups.isEmpty { EmptyMessage(title:L10n.t("proxies.empty.title"),detail:L10n.t("proxies.empty.detail")) }
            else {
                ScrollView {
                    LazyVStack(spacing:10) {
                        ForEach(Array(visibleGroups.enumerated()),id:\.element.id) { index, group in
                            ProxyGroupCard(group:group,filter:filter,defaultExpanded:store.isComposition || index == 0)
                        }
                        if visibleGroups.isEmpty { EmptyMessage(icon:"magnifyingglass",title:L10n.t("proxies.empty.no_match"),detail:L10n.t("proxies.empty.no_match_detail")) }
                    }
                }
                HStack {
                    if !store.isComposition {
                        Text(L10n.t("proxies.footer.hint")).font(.system(size:12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.testTotal > 0 {
                        Text("\(store.testRunning ? L10n.t("proxies.test.running") : store.testProgress == store.testTotal ? L10n.t("proxies.test.done") : L10n.t("proxies.test.stopped")) \(store.testProgress)/\(store.testTotal)").font(.system(size:12)).monospacedDigit()
                        if store.testRunning { Button(L10n.t("diag.sheet.cancel_check")) { store.cancelTests() } }
                    }
                }
            }
        }
    }
}
