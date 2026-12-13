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
        let original = profile ?? Profile(name:L10n.t("subs.filter.composition"),isRemote:false)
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
            Text(profile.composition == nil ? L10n.t("comp.title.new") : L10n.t("comp.title.edit")).font(.title2.bold())
            TextField(L10n.t("comp.name_placeholder"),text:$profile.name).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel(L10n.t("comp.name_placeholder"))
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    Panel(padding:16) {
                        VStack(alignment:.leading,spacing:10) {
                            Text(L10n.t("comp.members_title")).font(.system(size:14,weight:.semibold))
                            ForEach(store.subscriptionProfiles) { item in
                                Toggle(item.name,isOn:Binding(get:{draft.profileIDs.contains(item.id)},set:{ selected in
                                    if selected { draft.profileIDs.append(item.id) } else { draft.profileIDs.removeAll { $0 == item.id } }
                                    if let upstreamID = chain?.upstreamProfileID,!draft.profileIDs.contains(upstreamID) {
                                        chain?.upstreamProfileID = nil
                                    }
                                })).toggleStyle(.checkbox)
                            }
                            if store.subscriptionProfiles.count < 2 { Text(L10n.t("comp.min_two_hint")).font(.system(size:13)).foregroundStyle(.secondary) }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                    Panel(padding:16) {
                        VStack(alignment:.leading,spacing:8) {
                            Text(L10n.t("comp.about_title")).font(.system(size:14,weight:.semibold))
                            Text(L10n.t("comp.about_detail"))
                                .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                    if !nodeSources.isEmpty { nodeSourceOptions }
                    initialChainOptions
                }.padding(.trailing,4)
            }
            if let failure = displayedFailure { Text(failure).font(.system(size:13)).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Toggle(L10n.t("comp.activate_after_save"),isOn:$activate).toggleStyle(.checkbox).disabled(profile.id == store.database.activeProfileID)
                Spacer()
                Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(activate ? L10n.t("comp.save_and_enable") : L10n.t("comp.save")) {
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
                    nodeSources = try await store.configurationLoader.nodeSources(for:draft,profiles:store.database.profiles,store:store.initializedStore(),owner:profile.id)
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
                        store: store.initializedStore(),
                        localProxyPort: store.coreReady ? store.database.settings.mixedPort : nil,
                        draftID: draftID
                    )
                    guard !Task.isCancelled else { return }
                    outlets = loaded
                    outletsFailure = loaded.isEmpty ? L10n.t("comp.no_nodes") : nil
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
                Text(L10n.t("comp.node_sources")).font(.system(size:14,weight:.semibold))
                ForEach(nodeSources) { source in
                    if source.isFile {
                        HStack {
                            Text(source.title)
                            Spacer()
                            Button(source.hasSavedFile || importedFiles.contains(source.id) ? L10n.t("comp.reselect_file") : L10n.t("comp.import_node_file")) {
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
                        }),value:route?.label ?? L10n.t("comp.choose_download_route"),showsLabel:true) {
                            Text(L10n.t("comp.choose_download_route")).tag("")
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
                    Text(L10n.t("proxies.tab.chains")).font(.system(size:14,weight:.semibold))
                    Spacer()
                    if chain != nil { Button(L10n.t("comp.remove_draft")) { chain = nil; outletsFailure = nil } }
                    else { Button(L10n.t("comp.add_chain")) { chain = ProxyChain() }.disabled(members.count < 2) }
                }
                if let chain {
                    TextField(L10n.t("comp.chain_name_placeholder"),text:Binding(get:{chain.name},set:{self.chain?.name = $0}))
                        .textFieldStyle(LumaTextFieldStyle())
                    if loadingOutlets {
                        HStack(spacing:8) {
                            ProgressView().controlSize(.small)
                            Text(L10n.t("comp.loading_nodes")).font(.system(size:13)).foregroundStyle(.secondary)
                        }
                    } else if outlets.isEmpty {
                        HStack(spacing:10) {
                            Text(L10n.t("comp.failed_load_nodes")).font(.system(size:13)).foregroundStyle(.secondary)
                            Button(L10n.t("comp.reload_nodes")) { outletsLoadTrigger += 1 }
                        }
                    } else {
                        LumaPicker(L10n.t("chain.upstream_mode"),selection:Binding(get:{chain.upstreamMode},set:{ self.chain?.upstreamMode = $0 }),value:chain.upstreamMode.label,showsLabel:true) {
                            ForEach(ProxyChainUpstreamMode.allCases) { Text($0.label).tag($0) }
                        }
                        if chain.upstreamMode == .autoFallback {
                            Text(L10n.t("chain.auto_fallback_hint"))
                                .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        } else if chain.upstreamMode == .subscription {
                            LumaPicker(L10n.t("chain.upstream_sub"),selection:Binding(get:{chain.upstreamProfileID?.uuidString ?? ""},set:{ self.chain?.upstreamProfileID = UUID(uuidString:$0) }),value:members.first { $0.id == chain.upstreamProfileID }?.name ?? L10n.t("chain.choose_upstream_sub"),showsLabel:true) {
                                Text(L10n.t("chain.choose_upstream_sub")).tag("")
                                ForEach(members) { Text($0.name).tag($0.id.uuidString) }
                            }
                        } else {
                            chainPicker(L10n.t("chain.upstream_node"),selection:Binding(get:{chain.upstream},set:{ name in
                                self.chain?.upstream = name; self.chain?.upstreamIdentity = outlets[name]
                            }))
                        }
                        chainPicker(L10n.t("chain.landing_node"),selection:Binding(get:{chain.landing},set:{ name in
                            self.chain?.landing = name; self.chain?.landingIdentity = outlets[name]
                        }))
                    }
                }
            }
        }
    }

    private func chainPicker(_ title: String,selection: Binding<String>) -> some View {
        let current = selection.wrappedValue
        let value: String = if current.isEmpty { L10n.t("chain.choose_node") }
        else if outlets[current] == nil { L10n.f("status.invalid_prefix", current) }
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
