import SwiftUI
import LumaRouteCore

struct ProxyGroupCard: View {
    @EnvironmentObject var store: AppStore
    let group: ProxyNode
    let filter: ProxyNodeFilter
    var defaultExpanded = false
    @State private var expanded = false
    @State private var initializedExpansion = false
    @State private var sortByDelay = false
    @State private var editingStrategy = false
    var nodes: [ProxyNode] {
        let groupMatchesSearch = !filter.search.isEmpty && (group.name.localizedCaseInsensitiveContains(filter.search) || L10n.displayGroupName(group.name).localizedCaseInsensitiveContains(filter.search))
        let items = (group.all ?? []).compactMap { store.proxies[$0] }.filter {
            filter.includes($0,profile:store.proxySourceName(for:$0),ignoreSearch:groupMatchesSearch)
        }
        return sortByDelay ? items.sorted { ($0.delay ?? Int.max,$0.name) < ($1.delay ?? Int.max,$1.name) } : items
    }
    var kind: String {
        switch group.type {
        case "Selector": return L10n.t("group.kind.selector")
        case "URLTest": return group.fixed?.isEmpty == false ? L10n.t("group.kind.urltest_pinned") : L10n.t("group.kind.urltest")
        case "Fallback": return group.fixed?.isEmpty == false ? L10n.t("group.kind.fallback_pinned") : L10n.t("group.kind.fallback")
        case "LoadBalance": return L10n.t("group.kind.loadbalance")
        default: return group.type
        }
    }
    var canSelect: Bool { group.type != "LoadBalance" && store.coreReady && !store.busy }
    /// The real exit this group currently resolves to, following nested groups.
    private var leaf: ProxyNode? {
        var next = group.now
        var visited: Set<String> = [group.name]
        while let name = next,visited.insert(name).inserted,let node = store.proxies[name] {
            if !node.isGroup { return node }
            next = node.now
        }
        return nil
    }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            header
            if expanded { details }
        }
        .background(LumaPalette.card,in:RoundedRectangle(cornerRadius:LumaPalette.cardRadius,style:.continuous))
        .onAppear {
            if !initializedExpansion {
                expanded = defaultExpanded
                initializedExpansion = true
            } else if store.isComposition {
                expanded = true
            }
        }
        .onChange(of:store.isComposition) { _,composition in if composition { expanded = true } }
        .onChange(of:filter.search) { if !filter.search.isEmpty { expanded = true } }
        .onChange(of:filter.region) { if filter.region != nil { expanded = true } }
        .onChange(of:filter.source) { if filter.source != "全部来源" { expanded = true } }
        .sheet(isPresented:$editingStrategy) {
            if let profileID = store.database.activeProfileID {
                GroupStrategySheet(group:group,draft:store.strategy(for:group.name) ?? GroupStrategy(profileID:profileID,group:group.name)).environmentObject(store)
            }
        }
    }
    private var header: some View {
        HStack(spacing:12) {
            Button {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { expanded.toggle() }
            } label: {
                HStack(spacing:12) {
                    Image(systemName:expanded ? "chevron.down":"chevron.right").font(.system(size:11,weight:.bold)).foregroundStyle(.secondary)
                        .frame(width:14)
                    VStack(alignment:.leading,spacing:5) {
                        HStack(spacing:9) {
                            Text(L10n.displayGroupName(group.name)).font(.system(size:15,weight:.semibold))
                            Text(kind).font(.system(size:11,weight:.medium)).foregroundStyle(.secondary).padding(.horizontal,8).padding(.vertical,3).background(LumaPalette.tile,in:Capsule())
                        }
                        Text(store.selectionChain(for:group))
                            .font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength:0)
                }.padding(.leading,16).padding(.vertical,13).contentShape(Rectangle())
            }.buttonStyle(NoFlashGroupButtonStyle()).accessibilityLabel(L10n.f(expanded ? "group.collapse" : "group.expand", L10n.displayGroupName(group.name)))
            if let delay = leaf?.delay { LatencyChip(delay:delay) }
            Text("\(group.all?.count ?? 0)").font(.system(size:12,weight:.medium)).monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth:30,minHeight:24).background(LumaPalette.tile,in:Capsule()).help(L10n.t("group.candidates_help"))
            iconButton("speedometer",help:L10n.f("group.test_help", L10n.displayGroupName(group.name)),label:L10n.f("group.test_label", L10n.displayGroupName(group.name))) { store.testNodes(nodes.filter { !$0.isGroup }) }
                .disabled(!store.coreReady || store.testRunning)
            if group.name != "GLOBAL" && !store.isComposition {
                iconButton("slider.horizontal.3",help:L10n.f("group.strategy_help", L10n.displayGroupName(group.name)),label:L10n.f("group.strategy_label", L10n.displayGroupName(group.name))) { editingStrategy = true }
                    .disabled(store.activeProfile == nil || store.busy)
            }
            if ["URLTest","Fallback"].contains(group.type),group.fixed?.isEmpty == false { Button(L10n.t("group.resume_auto")) { store.resumeAuto(group:group.name) }.disabled(!store.coreReady || store.busy) }
        }.padding(.trailing,16)
    }
    private func iconButton(_ symbol:String,help:String,label:String,action:@escaping ()->Void)->some View {
        Button(action:action) { Image(systemName:symbol).font(.system(size:14)).foregroundStyle(.secondary).frame(width:28,height:28).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help).accessibilityLabel(label)
    }
    private var details: some View {
        let items = nodes
        return VStack(spacing:12) {
            HStack(spacing:12) {
                Text(L10n.f("group.candidates_count", items.count)).font(.system(size:12)).foregroundStyle(.secondary)
                Spacer()
                Toggle(L10n.t("group.sort_by_delay"),isOn:$sortByDelay).toggleStyle(.checkbox)
            }
            LazyVGrid(columns:[GridItem(.adaptive(minimum:220),spacing:8)],spacing:8) {
                ForEach(items) { node in
                    ProxyNodeChip(
                        node:node,
                        current:node.name == group.now,
                        statusText:status(node,current:node.name == group.now),
                        failed:store.nodeErrors[node.name] != nil,
                        canSelect:canSelect,
                        canTest:store.coreReady && !store.testRunning,
                        onSelect:{ store.select(group:group.name,node:node.name) },
                        onTest:{ store.testNodes([node]) }
                    )
                }
            }.padding(2)
        }.padding(.horizontal,16).padding(.bottom,16)
    }
    private func status(_ node: ProxyNode,current: Bool) -> String {
        if current { return L10n.t("group.node.current") }
        if node.alive == false { return L10n.t("group.node.unavailable") }
        if node.isGroup { return node.now.map { L10n.f("group.node.auto_selected", L10n.displayGroupName($0)) } ?? L10n.t("group.node.auto") }
        return store.proxySourceName(for:node)
    }
}

private struct ProxyNodeChip: View {
    @EnvironmentObject var store: AppStore
    let node: ProxyNode
    let current: Bool
    let statusText: String
    let failed: Bool
    let canSelect: Bool
    let canTest: Bool
    let onSelect: () -> Void
    let onTest: () -> Void
    @State private var hovering = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius:10,style:.continuous)
        Button {
            if canSelect && !current { onSelect() }
        } label: {
            HStack(spacing:8) {
                VStack(alignment:.leading,spacing:3) {
                    Text(L10n.displayGroupName(node.name)).font(.system(size:13,weight:.medium)).lineLimit(1).truncationMode(.middle)
                    Text(statusText).font(.system(size:11)).lineLimit(1)
                        .foregroundStyle(current ? LumaPalette.accent:node.alive == false ? Color.red:Color.secondary)
                }
                Spacer(minLength:4)
                if node.isGroup { Image(systemName:"point.3.connected.trianglepath.dotted").foregroundStyle(.secondary) }
                else { LatencyChip(delay:node.delay,failed:failed) }
            }.padding(.horizontal,12).padding(.vertical,10).frame(maxWidth:.infinity,alignment:.leading)
                .background(current ? LumaPalette.accent.opacity(0.14) : hovering && canSelect ? LumaPalette.tile.opacity(1.5) : LumaPalette.tile, in:shape)
                .overlay(shape.stroke(LumaPalette.accent.opacity(current ? 0.45 : 0),lineWidth:1))
                .contentShape(shape)
        }.buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(L10n.displayGroupName(node.name))
        .contextMenu {
            Button(L10n.t("group.node.use"),action:onSelect).disabled(!canSelect)
            if ProbeTarget.candidate(node,chains:store.activeProfile?.proxyChains ?? []) != nil {
                Button(L10n.t("check.title")) { store.openServiceChecks(node) }.disabled(!store.coreReady || store.serviceChecks.running)
            }
            if !node.isGroup { Button(L10n.t("group.node.test_latency"),action:onTest).disabled(!canTest) }
        }
        .accessibilityAddTraits(current ? [.isSelected]:[])
    }
}

private struct NoFlashGroupButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
