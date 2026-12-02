import SwiftUI
import LumaRouteCore

struct ProxyChainsView: View {
    @EnvironmentObject var store: AppStore
    @State private var editing: ProxyChain?
    private var chains: [ProxyChain] { store.activeProfile?.proxyChains ?? [] }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text(store.activeProfile.map { "当前配置："+$0.name } ?? "请先启用订阅").font(.headline)
                    Text("电脑 → 前置代理 → 落地节点 → 目标网站").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { editing = ProxyChain() } label: { Label("新建链路",systemImage:"plus") }
                    .buttonStyle(.borderedProminent).disabled(store.activeProfile == nil || !store.coreReady || store.busy)
            }
            if store.activeProfile != nil && !store.coreReady {
                Text("内核就绪后可选择节点。").font(.callout).foregroundStyle(.orange)
            }
            if chains.isEmpty {
                EmptyMessage(icon:"point.3.connected.trianglepath.dotted",title:"尚未配置链式代理",detail:"新建链路时，选择前置代理和落地节点。")
            } else {
                ScrollView {
                    LazyVStack(spacing:10) {
                        ForEach(chains) { chain in chainRow(chain) }
                    }
                }
            }
        }
        .sheet(item:$editing) { chain in
            if let profileID = store.database.activeProfileID { ProxyChainSheet(chain:chain,profileID:profileID) }
        }
        .onChange(of:store.database.activeProfileID) { _,_ in editing = nil }
    }
    private func chainRow(_ chain: ProxyChain) -> some View {
        let missing = store.singleGroupMissingChains.contains(chain.id.uuidString)
        let upstream = store.chainEndpointName(chain.upstream,identity:chain.upstreamIdentity)
        let landing = store.chainEndpointName(chain.landing,identity:chain.landingIdentity)
        return Panel {
            VStack(alignment:.leading,spacing:12) {
                HStack(spacing:12) {
                    Toggle("启用 "+chain.name,isOn:Binding(get:{chain.enabled},set:{ enabled in
                        var next = chains
                        guard let index = next.firstIndex(where:{$0.id == chain.id}),let profileID = store.database.activeProfileID else { return }
                        next[index].enabled = enabled
                        store.perform { try await store.saveProxyChains(next,profileID:profileID) }
                    })).labelsHidden().toggleStyle(.switch)
                    Text(chain.name).font(.system(size:15,weight:.semibold))
                    StatusPill(text:missing ? "待修复":chain.enabled ? "已启用":"已停用",color:missing ? .orange:chain.enabled ? LumaPalette.accent:.secondary)
                    Spacer()
                    if let node = store.proxies[chain.groupName],chain.enabled {
                        LatencyChip(delay:node.delay,failed:store.nodeErrors[node.name] != nil)
                        Button("测试链路") { store.testNodes([node]) }.disabled(!store.coreReady || store.testRunning)
                    }
                    Button("编辑") { editing = chain }.disabled(!store.coreReady)
                    Button(role:.destructive) {
                        guard let profileID = store.database.activeProfileID else { return }
                        let next = chains.filter { $0.id != chain.id }
                        store.perform { try await store.saveProxyChains(next,profileID:profileID) }
                    } label: { Image(systemName:"trash").frame(width:24,height:24) }.buttonStyle(.borderless).help("删除链路").accessibilityLabel("删除 "+chain.name)
                }
                Text(upstream+" → "+landing).font(.system(size:13)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Text(missing ? "前置或落地节点已失效，请编辑链路。" : (store.isSingleGroup ? "聚合节点中的出口：":"分流出口：")+chain.groupName)
                        .font(.caption).foregroundStyle(missing ? Color.orange:Color.secondary)
                    Spacer()
                    if !store.isSingleGroup { Button("配置分流") { store.page = .rules }.disabled(!chain.enabled) }
                }
            }
        }.disabled(store.busy)
    }
}

struct ProxyChainSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State var chain: ProxyChain
    let profileID: UUID
    @State private var search = ""
    @State private var failure: String?
    private var upstreamName: String { store.chainEndpointName(chain.upstream,identity:chain.upstreamIdentity) }
    private var landingName: String { store.chainEndpointName(chain.landing,identity:chain.landingIdentity) }
    private var upstreamAvailable: Bool { candidates.contains { $0.name == upstreamName && matchesIdentity($0,chain.upstreamIdentity) } }
    private var landingAvailable: Bool { candidates.contains { !$0.isGroup && $0.name == landingName && matchesIdentity($0,chain.landingIdentity) } }
    private func matchesIdentity(_ node: ProxyNode,_ identity: String?) -> Bool {
        !store.isSingleGroup || identity == nil || store.singleGroupNodeIDs[node.name] == identity
    }
    private func endpointLabel(_ name: String,available: Bool,placeholder: String) -> String {
        if name.isEmpty { return placeholder }
        return available ? name:"已失效："+name
    }
    private var candidates: [ProxyNode] {
        let chains = store.activeProfile?.proxyChains ?? []
        let excluded = Set(chains.map(\.groupName)+["GLOBAL","DIRECT","REJECT","REJECT-DROP","PASS","PASS-RULE","COMPATIBLE"])
        return store.proxies.values.filter {
            (!store.isSingleGroup || (!$0.isGroup && store.singleGroupNodeIDs[$0.name] != nil)) &&
            !excluded.contains($0.name) && !$0.name.hasPrefix("链路落地 · ") && $0.hidden != true &&
            !["direct","reject","pass","pass-rule","passrule","compatible","dns"].contains($0.type.lowercased())
        }.sorted { ($0.isGroup ? 0:1,$0.name) < ($1.isGroup ? 0:1,$1.name) }
    }
    private func options(landing: Bool) -> [ProxyNode] {
        candidates.filter { node in
            (!landing || !node.isGroup) && (search.isEmpty || node.name.localizedCaseInsensitiveContains(search) || node.name == (landing ? landingName:upstreamName))
        }
    }
    private var validSelection: Bool {
        upstreamAvailable && landingAvailable && upstreamName != landingName
    }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            Text("配置链式代理").font(.title2.bold())
            TextField("链路名称，例如 香港到美国",text:$chain.name).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("链路名称")
            SearchField(placeholder:store.isSingleGroup ? "筛选节点":"筛选节点或策略组",text:$search)
            Panel {
                VStack(alignment:.leading,spacing:16) {
                    LumaPicker("前置",selection:Binding(get:{upstreamAvailable ? upstreamName:""},set:{ name in
                        chain.upstream = name; chain.upstreamProvider = candidates.first { $0.name == name }?.providerName
                        chain.upstreamIdentity = store.singleGroupNodeIDs[name]
                    }),value:endpointLabel(upstreamName,available:upstreamAvailable,placeholder:store.isSingleGroup ? "选择具体节点":"选择节点或策略组"),showsLabel:true) {
                        Text(upstreamAvailable ? "选择前置":endpointLabel(upstreamName,available:false,placeholder:"选择前置")).tag("")
                        ForEach(options(landing:false)) { node in Text(node.name+(node.isGroup ? "（策略组）":"")).tag(node.name) }
                    }
                    RowDivider()
                    LumaPicker("落地",selection:Binding(get:{landingAvailable ? landingName:""},set:{ name in
                        chain.landing = name; chain.landingProvider = candidates.first { $0.name == name }?.providerName
                        chain.landingIdentity = store.singleGroupNodeIDs[name]
                    }),value:endpointLabel(landingName,available:landingAvailable,placeholder:"选择落地节点"),showsLabel:true) {
                        Text(landingAvailable ? "选择落地":endpointLabel(landingName,available:false,placeholder:"选择落地")).tag("")
                        ForEach(options(landing:true)) { Text($0.name).tag($0.name) }
                    }
                    Text("目标网站看到落地节点的出口 IP。建议先使用 Shadowsocks；其他协议需确认前置支持。").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("电脑 → \(upstreamName.isEmpty ? "前置代理":upstreamName) → \(landingName.isEmpty ? "落地节点":landingName) → 目标网站")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Toggle("启用此链路",isOn:$chain.enabled).toggleStyle(.checkbox)
            if let failure { Text(failure).font(.callout).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Text(store.isSingleGroup ? "保存后可在聚合节点中选择此链路。":"保存后可在分流规则中选择此链路。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存并应用") {
                    chain.name = chain.name.trimmingCharacters(in:.whitespacesAndNewlines)
                    if store.isSingleGroup && validSelection {
                        chain.upstream = upstreamName; chain.landing = landingName
                        chain.upstreamIdentity = store.singleGroupNodeIDs[upstreamName]
                        chain.landingIdentity = store.singleGroupNodeIDs[landingName]
                    }
                    var next = store.activeProfile?.proxyChains ?? []
                    if let index = next.firstIndex(where:{$0.id == chain.id}) { next[index] = chain } else { next.append(chain) }
                    store.perform {
                        do { try await store.saveProxyChains(next,profileID:profileID); dismiss() }
                        catch { failure = Redactor.clean(error.localizedDescription) }
                    }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(chain.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || (chain.enabled && !validSelection) || store.database.activeProfileID != profileID)
            }
        }.padding(24).frame(width:680).disabled(store.busy)
    }
}
