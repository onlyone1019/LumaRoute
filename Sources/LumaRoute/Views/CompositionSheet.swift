import SwiftUI
import LumaRouteCore
import UniformTypeIdentifiers

struct CompositionSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var profile: Profile
    @State private var draft: SubscriptionComposition
    @State private var activate: Bool
    @State private var nodeSourcesFailure: String?
    @State private var outletsFailure: String?
    @State private var actionFailure: String?
    @State private var draftID = UUID()
    @State private var nodeSources: [SingleGroupNodeSource] = []
    @State private var importingSource: SingleGroupNodeSource?
    @State private var pickingFile = false
    @State private var importedFiles: Set<String> = []
    @State private var chain: ProxyChain?
    @State private var outlets: [String:String] = [:]
    @State private var loadingOutlets = false
    @State private var outletsLoadTrigger = 0
    private var displayedFailure: String? { actionFailure ?? outletsFailure ?? nodeSourcesFailure }
    private var members: [Profile] { store.subscriptionProfiles.filter { draft.profileIDs.contains($0.id) } }
    private var outletsTaskKey: String {
        let ids = draft.profileIDs.map(\.uuidString).joined(separator: ",")
        let routes = (draft.providerDownloadRoutes ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.rawValue)" }.joined(separator: ",")
        let files = importedFiles.sorted().joined(separator: ",")
        return "\(chain != nil)|\(ids)|\(routes)|\(files)|\(outletsLoadTrigger)"
    }
    private var outletPickerOptions: [NodePickerOption] {
        outlets.keys.sorted().map { name in
            let node = store.proxies[name]
            return NodePickerOption(
                name: name,
                subtitle: nil,
                delay: node?.delay,
                failed: store.nodeErrors[name] != nil,
                isGroup: false
            )
        }
    }
    private var chainValid: Bool {
        guard let chain else { return true }
        guard !chain.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              outlets[chain.landing] != nil else { return false }
        switch chain.upstreamMode {
        case .autoFallback:
            return true
        case .subscription:
            return chain.upstreamProfileID.map { draft.profileIDs.contains($0) } == true
        case .manual:
            return outlets[chain.upstream] != nil && chain.upstream != chain.landing
        }
    }
    init(profile: Profile? = nil,profiles: [Profile],activeID: UUID?) {
        let original = profile ?? Profile(name:"组合配置",isRemote:false)
        _profile = State(initialValue:original)
        var composition = original.composition ?? SubscriptionComposition()
        if original.composition == nil {
            composition.profileIDs = Array(profiles.filter { $0.composition == nil }.prefix(2).map(\.id))
        }
        _draft = State(initialValue:composition)
        _activate = State(initialValue:profile == nil || activeID == original.id)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(profile.composition == nil ? "新建组合配置":"编辑组合配置").font(.title2.bold())
            TextField("组合名称",text:$profile.name).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("组合名称")
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    Panel(padding:16) {
                        VStack(alignment:.leading,spacing:10) {
                            Text("参与聚合的订阅").font(.system(size:14,weight:.semibold))
                            ForEach(store.subscriptionProfiles) { item in
                                Toggle(item.name,isOn:Binding(get:{draft.profileIDs.contains(item.id)},set:{ selected in
                                    if selected { draft.profileIDs.append(item.id) } else { draft.profileIDs.removeAll { $0 == item.id } }
                                    if let upstreamID = chain?.upstreamProfileID,!draft.profileIDs.contains(upstreamID) {
                                        chain?.upstreamProfileID = nil
                                    }
                                })).toggleStyle(.checkbox)
                            }
                            if store.subscriptionProfiles.count < 2 { Text("请先添加至少两个订阅或本地配置。").font(.system(size:13)).foregroundStyle(.secondary) }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                    Panel(padding:16) {
                        VStack(alignment:.leading,spacing:8) {
                            Text("组合说明").font(.system(size:14,weight:.semibold))
                            Text("合并去重全部节点，内置自动故障转移与国内直连。可在此预先配置一条链式代理，保存后也可在「代理」与「规则」页继续调整。")
                                .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                    if !nodeSources.isEmpty { nodeSourceOptions }
                    initialChainOptions
                }.padding(.trailing,4)
            }
            if let failure = displayedFailure { Text(failure).font(.system(size:13)).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Toggle("保存后启用",isOn:$activate).toggleStyle(.checkbox).disabled(profile.id == store.database.activeProfileID)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(activate ? "保存并启用":"保存组合") {
                    var proposed = profile
                    proposed.name = proposed.name.trimmingCharacters(in:.whitespacesAndNewlines)
                    proposed.composition = draft
                    if var chain {
                        chain.name = chain.name.trimmingCharacters(in:.whitespacesAndNewlines)
                        if chain.upstreamMode != .manual {
                            chain.upstream = ""; chain.upstreamProvider = nil; chain.upstreamIdentity = nil
                        }
                        if chain.upstreamMode != .subscription {
                            chain.upstreamProfileID = nil
                        }
                        proposed.proxyChains = (profile.proxyChains ?? [])+[chain]
                    }
                    store.perform {
                        do { actionFailure = nil; try await store.saveComposition(proposed,activate:activate,nodeSourceDraftID:draftID); dismiss() }
                        catch { actionFailure = Redactor.clean(error.localizedDescription) }
                    }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(profile.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || members.count < 2 || !chainValid)
            }
        }.padding(24).frame(width:790,height:650).disabled(store.busy)
            .task(id:draft.profileIDs.map(\.uuidString).joined()) {
                outlets = [:]
                nodeSourcesFailure = nil
                do {
                    nodeSources = try await store.configurationLoader.nodeSources(for:draft,profiles:store.database.profiles,store:store.store,owner:profile.id)
                        .filter { $0.isFile || $0.needsDownloadRoute }
                } catch { nodeSourcesFailure = Redactor.clean(error.localizedDescription) }
            }
            .task(id:outletsTaskKey) {
                guard chain != nil, members.count >= 2 else { outletsFailure = nil; return }
                loadingOutlets = true
                defer { loadingOutlets = false }
                var candidate = profile; candidate.composition = draft
                do {
                    let loaded = try await store.configurationLoader.previewCompositionOutlets(
                        profile: candidate,
                        configuration: store.database,
                        store: store.store,
                        localProxyPort: store.coreReady ? store.database.settings.mixedPort : nil,
                        draftID: draftID
                    )
                    guard !Task.isCancelled else { return }
                    outlets = loaded
                    outletsFailure = loaded.isEmpty ? "当前组合没有可用节点" : nil
                } catch is CancellationError {
                    return
                } catch {
                    if !Task.isCancelled {
                        outlets = [:]
                        outletsFailure = Redactor.clean(error.localizedDescription)
                    }
                }
            }
            .fileImporter(isPresented:$pickingFile,allowedContentTypes:[.yaml,.plainText,.data]) { result in
                guard let source = importingSource else { return }
                store.perform {
                    do {
                        let url = try result.get()
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        try await store.configurationLoader.stageNodeSource(url,draftID:draftID,sourceID:source.id)
                        importedFiles.insert(source.id)
                        outlets = [:]
                        actionFailure = nil
                    } catch { actionFailure = Redactor.clean(error.localizedDescription) }
                }
            }
            .onDisappear {
                let loader = store.configurationLoader
                let id = draftID
                Task { await loader.discardNodeSourceDraft(id) }
            }
    }

    private var nodeSourceOptions: some View {
        Panel(padding:16) {
            VStack(alignment:.leading,spacing:12) {
                Text("节点源").font(.system(size:14,weight:.semibold))
                ForEach(nodeSources) { source in
                    if source.isFile {
                        HStack {
                            Text(source.title)
                            Spacer()
                            Button(source.hasSavedFile || importedFiles.contains(source.id) ? "重新选择文件":"导入节点文件…") {
                                importingSource = source; pickingFile = true
                            }
                        }
                    } else {
                        let route = draft.providerDownloadRoutes?[source.id]
                        LumaPicker(source.title,selection:Binding(get:{route?.rawValue ?? ""},set:{ value in
                            var routes = draft.providerDownloadRoutes ?? [:]
                            routes[source.id] = SubscriptionDownloadRoute(rawValue:value)
                            draft.providerDownloadRoutes = routes
                            outlets = [:]
                        }),value:route?.label ?? "选择下载方式",showsLabel:true) {
                            Text("选择下载方式").tag("")
                            ForEach(SubscriptionDownloadRoute.allCases) { Text($0.label).tag($0.rawValue) }
                        }
                    }
                }
            }
        }
    }

    private var initialChainOptions: some View {
        Panel(padding:16) {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("链式代理").font(.system(size:14,weight:.semibold))
                    Spacer()
                    if chain != nil { Button("移除草稿") { chain = nil; outletsFailure = nil } }
                    else { Button("添加链路") { chain = ProxyChain() }.disabled(members.count < 2) }
                }
                if let chain {
                    TextField("链路名称，例如 美国 VPS",text:Binding(get:{chain.name},set:{self.chain?.name = $0}))
                        .textFieldStyle(LumaTextFieldStyle())
                    if loadingOutlets {
                        HStack(spacing:8) {
                            ProgressView().controlSize(.small)
                            Text("正在自动加载候选节点…").font(.system(size:13)).foregroundStyle(.secondary)
                        }
                    } else if outlets.isEmpty {
                        HStack(spacing:10) {
                            Text("未能读取到候选节点").font(.system(size:13)).foregroundStyle(.secondary)
                            Button("重新读取") { outletsLoadTrigger += 1 }
                        }
                    } else {
                        LumaPicker("前置方式",selection:Binding(get:{chain.upstreamMode},set:{ self.chain?.upstreamMode = $0 }),value:chain.upstreamMode.label,showsLabel:true) {
                            ForEach(ProxyChainUpstreamMode.allCases) { Text($0.label).tag($0) }
                        }
                        if chain.upstreamMode == .autoFallback {
                            Text("自动从非落地订阅的健康节点中故障转移（跳过公告节点）；若其他订阅无可用节点，则回退排除落地节点本身。")
                                .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        } else if chain.upstreamMode == .subscription {
                            LumaPicker("前置订阅",selection:Binding(get:{chain.upstreamProfileID?.uuidString ?? ""},set:{ self.chain?.upstreamProfileID = UUID(uuidString:$0) }),value:members.first { $0.id == chain.upstreamProfileID }?.name ?? "选择前置订阅",showsLabel:true) {
                                Text("选择前置订阅").tag("")
                                ForEach(members) { Text($0.name).tag($0.id.uuidString) }
                            }
                        } else {
                            chainPicker("前置节点",selection:Binding(get:{chain.upstream},set:{ name in
                                self.chain?.upstream = name; self.chain?.upstreamIdentity = outlets[name]
                            }))
                        }
                        chainPicker("落地节点",selection:Binding(get:{chain.landing},set:{ name in
                            self.chain?.landing = name; self.chain?.landingIdentity = outlets[name]
                        }))
                    }
                }
            }
        }
    }

    private func chainPicker(_ title: String,selection: Binding<String>) -> some View {
        let current = selection.wrappedValue
        let value: String = if current.isEmpty { "选择具体节点" }
        else if outlets[current] == nil { "已失效：\(current)" }
        else { current }
        return NodePickerButton(
            title: title,
            value: value,
            selectedName: current,
            options: outletPickerOptions
        ) { name in
            selection.wrappedValue = name
        }
    }
}
