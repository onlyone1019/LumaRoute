import SwiftUI
import LumaRouteCore
import UniformTypeIdentifiers

struct CompositionSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var profile: Profile
    @State private var draft: SubscriptionComposition
    @State private var activate: Bool
    @State private var failure: String?
    @State private var draftID = UUID()
    @State private var nodeSources: [SingleGroupNodeSource] = []
    @State private var importingSource: SingleGroupNodeSource?
    @State private var pickingFile = false
    @State private var importedFiles: Set<String> = []
    @State private var chain: ProxyChain?
    @State private var outlets: [String:String] = [:]
    private var members: [Profile] { store.subscriptionProfiles.filter { draft.profileIDs.contains($0.id) } }
    private var chainValid: Bool {
        guard draft.mode == .singleGroup,let chain else { return true }
        return !chain.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
            outlets[chain.upstream] != nil && outlets[chain.landing] != nil && chain.upstream != chain.landing
    }
    init(profile: Profile? = nil,profiles: [Profile],activeID: UUID?) {
        let original = profile ?? Profile(name:"组合配置",isRemote:false)
        _profile = State(initialValue:original)
        var composition = original.composition ?? SubscriptionComposition()
        if original.composition == nil {
            composition.profileIDs = Array(profiles.filter { $0.composition == nil }.prefix(2).map(\.id))
            composition.baseProfileID = composition.profileIDs.contains(activeID ?? UUID()) ? activeID:composition.profileIDs.first
        }
        _draft = State(initialValue:composition)
        _activate = State(initialValue:profile == nil || activeID == original.id)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(profile.composition == nil ? "新建组合配置":"编辑组合配置").font(.title2.bold())
            TextField("组合名称",text:$profile.name).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("组合名称")
            Picker("组合模式",selection:$draft.mode) {
                ForEach(CompositionMode.allCases) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented).fixedSize()
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    Panel(padding:12) {
                        VStack(alignment:.leading,spacing:10) {
                            Text("参与聚合的订阅").font(.headline)
                            ForEach(store.subscriptionProfiles) { item in
                                Toggle(item.name,isOn:Binding(get:{draft.profileIDs.contains(item.id)},set:{ selected in
                                    if selected { draft.profileIDs.append(item.id) } else { draft.profileIDs.removeAll { $0 == item.id } }
                                    if !draft.profileIDs.contains(draft.baseProfileID ?? UUID()) { draft.baseProfileID = draft.profileIDs.first }
                                    if let fallback = draft.fallbackProfileID,!draft.profileIDs.contains(fallback) { draft.fallbackProfileID = nil }
                                })).toggleStyle(.checkbox)
                            }
                            if store.subscriptionProfiles.count < 2 { Text("请先添加至少两个订阅或本地配置。").foregroundStyle(.secondary) }
                        }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
                    }
                    Panel(padding:12) {
                        VStack(alignment:.leading,spacing:10) {
                            Text(draft.mode == .singleGroup ? "统一出口":"默认分流").font(.headline)
                            LumaPicker(draft.mode == .singleGroup ? "DNS 来源":"基础配置",selection:Binding(get:{draft.baseProfileID?.uuidString ?? ""},set:{draft.baseProfileID = UUID(uuidString:$0)}),value:members.first { $0.id == draft.baseProfileID }?.name ?? "选择基础订阅",showsLabel:true) {
                                Text("选择基础订阅").tag("")
                                ForEach(members) { Text($0.name).tag($0.id.uuidString) }
                            }
                            if draft.mode == .rules {
                                Text("沿用基础订阅的 DNS 和原有分流规则；下方分流规则优先生效。").font(.caption).foregroundStyle(.secondary)
                                LumaPicker("兜底出口",selection:Binding(get:{draft.fallbackProfileID?.uuidString ?? ""},set:{draft.fallbackProfileID = UUID(uuidString:$0)}),value:members.first { $0.id == draft.fallbackProfileID }?.name ?? "聚合节点（全部订阅）",showsLabel:true) {
                                    Text("聚合节点（全部订阅）").tag("")
                                    ForEach(members) { Text($0.name).tag($0.id.uuidString) }
                                }
                                Text("兜底用于基础规则未匹配的流量。聚合节点可手动选择，或使用“聚合自动”测速选优。").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("合并并去重所有节点。选定出口后统一代理，原分流规则暂停。").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(10)
                    }
                    if draft.mode == .rules {
                        DomainRoutesEditor(routes:$draft.domainRoutes,composition:draft,profiles:members,additionalPolicies:(profile.proxyChains ?? []).filter(\.enabled).map(\.groupName))
                    } else {
                        if !nodeSources.isEmpty { nodeSourceOptions }
                        initialChainOptions
                    }
                }.padding(.trailing,4)
            }
            if let failure { Text(failure).font(.callout).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Toggle("保存后启用",isOn:$activate).toggleStyle(.checkbox).disabled(profile.id == store.database.activeProfileID)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(activate ? "保存并启用":"保存组合") {
                    var proposed = profile; proposed.composition = draft
                    if draft.mode == .singleGroup,var chain {
                        chain.name = chain.name.trimmingCharacters(in:.whitespacesAndNewlines)
                        proposed.proxyChains = (profile.proxyChains ?? [])+[chain]
                    }
                    store.perform {
                        do { try await store.saveComposition(proposed,activate:activate,nodeSourceDraftID:draftID); dismiss() }
                        catch { failure = Redactor.clean(error.localizedDescription) }
                    }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(members.count < 2 || !chainValid)
            }
        }.padding(24).frame(width:790,height:650).disabled(store.busy)
            .task(id:draft.mode.rawValue+draft.profileIDs.map(\.uuidString).joined()) {
                outlets = [:]
                guard draft.mode == .singleGroup else { return }
                do {
                    nodeSources = try await store.configurationLoader.nodeSources(for:draft,profiles:store.database.profiles,store:store.store,owner:profile.id)
                        .filter { $0.isFile || $0.needsDownloadRoute }
                } catch { failure = Redactor.clean(error.localizedDescription) }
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
                        failure = nil
                    } catch { failure = Redactor.clean(error.localizedDescription) }
                }
            }
            .onDisappear {
                let loader = store.configurationLoader
                let id = draftID
                Task { await loader.discardNodeSourceDraft(id) }
            }
    }

    private var nodeSourceOptions: some View {
        Panel(padding:12) {
            VStack(alignment:.leading,spacing:12) {
                Text("节点源").font(.headline)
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
            }.padding(10)
        }
    }

    private var initialChainOptions: some View {
        Panel(padding:12) {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("链式代理").font(.headline)
                    Spacer()
                    if chain != nil { Button("移除草稿") { chain = nil } }
                    else { Button("添加链路") { chain = ProxyChain() }.disabled(members.count < 2) }
                }
                if let chain {
                    TextField("链路名称，例如 美国 VPS",text:Binding(get:{chain.name},set:{self.chain?.name = $0}))
                        .textFieldStyle(LumaTextFieldStyle())
                    if outlets.isEmpty {
                        Button("读取候选节点") {
                            var candidate = profile; candidate.composition = draft
                            store.perform {
                                do {
                                    outlets = try await store.configurationLoader.previewSingleGroupOutlets(profile:candidate,
                                        configuration:store.database,store:store.store,
                                        localProxyPort:store.coreReady ? store.database.settings.mixedPort:nil,draftID:draftID)
                                    failure = outlets.isEmpty ? "当前组合没有可用节点":nil
                                } catch { failure = Redactor.clean(error.localizedDescription) }
                            }
                        }
                    } else {
                        chainPicker("固定前置",selection:Binding(get:{chain.upstream},set:{ name in
                            self.chain?.upstream = name; self.chain?.upstreamIdentity = outlets[name]
                        }))
                        chainPicker("落地节点",selection:Binding(get:{chain.landing},set:{ name in
                            self.chain?.landing = name; self.chain?.landingIdentity = outlets[name]
                        }))
                    }
                }
            }.padding(10)
        }
    }

    private func chainPicker(_ title: String,selection: Binding<String>) -> some View {
        LumaPicker(title,selection:selection,value:selection.wrappedValue.isEmpty ? "选择具体节点":selection.wrappedValue,showsLabel:true) {
            Text("选择具体节点").tag("")
            ForEach(outlets.keys.sorted(),id:\.self) { Text($0).tag($0) }
        }
    }
}

struct DomainRoutingView: View {
    @EnvironmentObject var store: AppStore
    @State private var draft: [SubscriptionDomainRoute] = []
    @State private var failure: String?
    @State private var initialized = false
    private var composition: SubscriptionComposition? { store.activeProfile?.composition }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            if let composition,let active = store.activeProfile {
                Text("当前组合："+active.name).font(.headline)
                if store.database.settings.mode != .rule {
                    HStack {
                        Text("分流规则仅在规则模式下生效。").foregroundStyle(.orange)
                        Button("切换规则模式") { store.setMode(.rule) }.disabled(store.busy)
                    }
                }
                ScrollView { DomainRoutesEditor(routes:$draft,composition:composition,profiles:store.subscriptionProfiles.filter { composition.profileIDs.contains($0.id) },additionalPolicies:(active.proxyChains ?? []).filter(\.enabled).map(\.groupName)) }
                if let failure { Text(failure).foregroundStyle(.red) }
                HStack {
                    Text(draft == composition.domainRoutes ? "分流规则已保存":"有未应用的修改").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("撤销") { draft = composition.domainRoutes; failure = nil }
                    Button("应用分流规则") {
                        var proposed = active; proposed.composition?.domainRoutes = draft
                        store.perform {
                            do { try await store.saveComposition(proposed,activate:true); failure = nil }
                            catch { failure = Redactor.clean(error.localizedDescription) }
                        }
                    }.buttonStyle(.borderedProminent).disabled(store.busy || draft == composition.domainRoutes)
                }
            } else {
                EmptyMessage(icon:"arrow.triangle.branch",title:"组合配置的分流规则",detail:"创建组合配置后，可将不同域名分别交给不同订阅。单订阅仍可使用自定义规则选择策略组。",actionTitle:"前往订阅",action:{ store.page = .subscriptions })
            }
        }.onAppear { if !initialized { draft = composition?.domainRoutes ?? []; initialized = true } }
         .onChange(of:store.database.activeProfileID) { _,_ in draft = composition?.domainRoutes ?? []; failure = nil }
         .onChange(of:composition?.domainRoutes) { previous,current in
             if draft == (previous ?? []) { draft = current ?? [] }
         }
    }
}
