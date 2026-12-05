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
        let groupMatchesSearch = !filter.search.isEmpty && group.name.localizedCaseInsensitiveContains(filter.search)
        let items = (group.all ?? []).compactMap { store.proxies[$0] }.filter {
            filter.includes($0,profile:store.proxySourceName(for:$0),ignoreSearch:groupMatchesSearch)
        }
        return sortByDelay ? items.sorted { ($0.delay ?? Int.max,$0.name) < ($1.delay ?? Int.max,$1.name) } : items
    }
    var kind: String {
        switch group.type { case "Selector": return "手动选择"; case "URLTest": return group.fixed?.isEmpty == false ? "自动选择 · 已固定" : "自动选择"; case "Fallback": return group.fixed?.isEmpty == false ? "故障转移 · 已固定" : "故障转移"; case "LoadBalance": return "负载均衡"; default: return group.type }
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
            Button { withAnimation(.easeInOut(duration:0.18)) { expanded.toggle() } } label: {
                HStack(spacing:12) {
                    Image(systemName:"chevron.right").font(.system(size:11,weight:.bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90:0)).frame(width:14)
                    VStack(alignment:.leading,spacing:5) {
                        HStack(spacing:9) {
                            Text(group.name).font(.system(size:15,weight:.semibold))
                            Text(kind).font(.system(size:11,weight:.medium)).foregroundStyle(.secondary).padding(.horizontal,8).padding(.vertical,3).background(LumaPalette.tile,in:Capsule())
                        }
                        Text(store.selectionChain(for:group))
                            .font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength:0)
                }.padding(.leading,16).padding(.vertical,13).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("\(expanded ? "收起" : "展开") \(group.name)")
            if let delay = leaf?.delay { LatencyChip(delay:delay) }
            Text("\(group.all?.count ?? 0)").font(.system(size:12,weight:.medium)).monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth:30,minHeight:24).background(LumaPalette.tile,in:Capsule()).help("此组的候选项数量，包含节点和策略组")
            iconButton("speedometer",help:"测试 \(group.name) 的节点延迟",label:"测速 \(group.name)") { store.testNodes(nodes.filter { !$0.isGroup }) }
                .disabled(!store.coreReady || store.testRunning)
            if group.name != "GLOBAL" && !store.isComposition {
                iconButton("slider.horizontal.3",help:"设置 \(group.name) 的自动选择或故障转移策略",label:"策略设置 \(group.name)") { editingStrategy = true }
                    .disabled(store.activeProfile == nil || store.busy)
            }
            if ["URLTest","Fallback"].contains(group.type),group.fixed?.isEmpty == false { Button("恢复自动") { store.resumeAuto(group:group.name) }.disabled(!store.coreReady || store.busy) }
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
                Text("\(items.count) 个候选项").font(.system(size:12)).foregroundStyle(.secondary)
                Spacer()
                Toggle("延迟优先",isOn:$sortByDelay).toggleStyle(.checkbox)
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
        if current { return "当前使用" }
        if node.alive == false { return "不可用" }
        if node.isGroup { return node.now.map { "自动 · \($0)" } ?? "自动策略" }
        return store.proxySourceName(for:node)
    }
}

private struct ProxyNodeChip: View {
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
                    Text(node.name).font(.system(size:13,weight:.medium)).lineLimit(1).truncationMode(.middle)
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
        .help(node.name)
        .contextMenu {
            Button("使用此节点",action:onSelect).disabled(!canSelect)
            if !node.isGroup { Button("测试延迟",action:onTest).disabled(!canTest) }
        }
        .accessibilityAddTraits(current ? [.isSelected]:[])
    }
}
