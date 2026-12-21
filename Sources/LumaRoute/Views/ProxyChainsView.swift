import SwiftUI
import LumaRouteCore

struct ProxyChainsView: View {
    private struct ReferenceConflict {
        let chain: ProxyChain
        let isDelete: Bool
        let references: [ChainReference]
    }
    @EnvironmentObject var store: AppStore
    @State private var editing: ProxyChain?
    @State private var deleting: ProxyChain?
    @State private var conflict: ReferenceConflict?
    private var chains: [ProxyChain] { store.activeProfile?.proxyChains ?? [] }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text(store.activeProfile.map { L10n.f("overview.current_profile", $0.name) } ?? L10n.t("chain.enable_sub_first")).font(.system(size:14,weight:.semibold))
                    Text(L10n.t("chain.diagram_default")).font(.system(size:12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { editing = ProxyChain() } label: { Label(L10n.t("chain.new"),systemImage:"plus") }
                    .buttonStyle(.borderedProminent).disabled(store.activeProfile == nil || !store.coreReady || store.busy)
            }
            if store.activeProfile != nil && !store.coreReady {
                Text(L10n.t("chain.core_ready_hint")).font(.system(size:13)).foregroundStyle(.orange)
            }
            if chains.isEmpty {
                EmptyMessage(icon:"point.3.connected.trianglepath.dotted",title:L10n.t("chain.empty.title"),detail:L10n.t("chain.empty.detail"))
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
        .alert(L10n.f("chain.delete.title", deleting?.name ?? ""),isPresented:Binding(get:{deleting != nil},set:{ if !$0 { deleting = nil } })) {
            Button(L10n.t("action.cancel"),role:.cancel) { deleting = nil }
            Button(L10n.t("action.delete"),role:.destructive) {
                guard let target = deleting,let profileID = store.database.activeProfileID else { return }
                deleting = nil
                let next = chains.filter { $0.id != target.id }
                store.perform { try await store.saveProxyChains(next,profileID:profileID) }
            }
        } message: {
            Text(L10n.t("chain.delete.message"))
        }
        .alert(L10n.f("chain.conflict.title", conflict?.chain.name ?? ""),isPresented:Binding(get:{conflict != nil},set:{ if !$0 { conflict = nil } })) {
            Button(L10n.t("action.cancel"),role:.cancel) { conflict = nil }
            Button(L10n.t("chain.conflict.go_rules")) { conflict = nil; store.page = .rules }
            Button(conflict?.isDelete == true ? L10n.t("chain.conflict.disable_and_delete") : L10n.t("chain.conflict.disable_and_pause"), role: conflict?.isDelete == true ? .destructive : nil) {
                guard let pending = conflict, let profileID = store.database.activeProfileID else { return }
                conflict = nil
                var next = chains
                if pending.isDelete {
                    next.removeAll { $0.id == pending.chain.id }
                } else if let idx = next.firstIndex(where: { $0.id == pending.chain.id }) {
                    next[idx].enabled = false
                }
                store.perform { try await store.saveProxyChains(next, profileID: profileID, disableReferencingRules: true) }
            }
        } message: {
            if let pending = conflict {
                let listed = pending.references.prefix(5).map(\.summary).joined(separator: "\n")
                let more = pending.references.count > 5 ? L10n.f("chain.conflict.more", pending.references.count) : ""
                Text(L10n.f("chain.conflict.message", listed, more))
            }
        }
        .onChange(of:store.database.activeProfileID) { _,_ in editing = nil; deleting = nil; conflict = nil }
    }
    private func upstreamSummary(for chain: ProxyChain) -> String {
        switch chain.upstreamMode {
        case .autoFallback:
            if let now = store.proxies[ProxyChain.sharedAutoUpstreamGroup]?.now,!now.isEmpty {
                return L10n.f("chain.upstream.auto_now", now)
            }
            return L10n.t("chain.upstream.auto")
        case .subscription:
            let subName = store.database.profiles.first(where:{ $0.id == chain.upstreamProfileID })?.name ?? L10n.t("chain.no_sub_selected")
            if let now = store.proxies[chain.autoUpstreamGroupName]?.now,!now.isEmpty {
                return L10n.f("chain.upstream.sub_now", subName, now)
            }
            return L10n.f("chain.upstream.sub", subName)
        case .manual:
            return L10n.displayGroupName(store.chainEndpointName(chain.upstream,identity:chain.upstreamIdentity))
        }
    }
    private func chainRow(_ chain: ProxyChain) -> some View {
        let missing = store.compositionMissingChains.contains(chain.id.uuidString)
        let upstream = upstreamSummary(for:chain)
        let landing = store.chainEndpointName(chain.landing,identity:chain.landingIdentity)
        return Panel {
            VStack(alignment:.leading,spacing:12) {
                HStack(spacing:12) {
                    Toggle(L10n.f("chain.toggle_enable", chain.name),isOn:Binding(get:{chain.enabled},set:{ enabled in
                        guard let profileID = store.database.activeProfileID else { return }
                        if !enabled {
                            let refs = store.chainReferences(for: chain.groupName, profileID: profileID)
                            if !refs.isEmpty {
                                conflict = ReferenceConflict(chain: chain, isDelete: false, references: refs)
                                return
                            }
                        }
                        var next = chains
                        guard let index = next.firstIndex(where:{$0.id == chain.id}) else { return }
                        next[index].enabled = enabled
                        store.perform { try await store.saveProxyChains(next,profileID:profileID) }
                    })).labelsHidden().toggleStyle(.switch)
                    Text(chain.name).font(.system(size:15,weight:.semibold))
                    StatusPill(text:missing ? L10n.t("chain.status.needs_fix") : chain.enabled ? L10n.t("chain.status.enabled") : L10n.t("chain.status.disabled"),color:missing ? .orange:chain.enabled ? LumaPalette.accent:.secondary)
                    Spacer()
                    if let node = store.proxies[chain.groupName],chain.enabled {
                        LatencyChip(delay:node.delay,failed:store.nodeErrors[node.name] != nil)
                        Button(L10n.t("chain.test")) { store.testNodes([node]) }.disabled(!store.coreReady || store.testRunning)
                    }
                    Button(L10n.t("profile.edit_composition")) { editing = chain }.disabled(!store.coreReady)
                    Button(role:.destructive) {
                        let refs = store.chainReferences(for: chain.groupName, profileID: store.database.activeProfileID)
                        if !refs.isEmpty {
                            conflict = ReferenceConflict(chain: chain, isDelete: true, references: refs)
                        } else {
                            deleting = chain
                        }
                    } label: { Image(systemName:"trash").frame(width:24,height:24) }.buttonStyle(.borderless).help(L10n.t("chain.delete_help")).accessibilityLabel(L10n.f("chain.delete_label", chain.name))
                }
                Text(upstream+" → "+landing).font(.system(size:13)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Text(missing ? L10n.t("chain.missing_hint") : L10n.f("chain.outbound_label", L10n.displayGroupName(chain.groupName)))
                        .font(.system(size:12)).foregroundStyle(missing ? Color.orange:Color.secondary)
                    Spacer()
                    if chain.enabled,!missing,let node = store.proxies[chain.groupName],ProbeTarget.candidate(node,chains:[chain]) != nil {
                        Button(L10n.t("check.title")) { store.openServiceChecks(node) }.disabled(!store.coreReady || store.serviceChecks.running)
                    }
                    Button(L10n.t("chain.configure_rules")) { store.page = .rules }.disabled(!chain.enabled)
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
    @State private var failure: String?
    private var upstreamModes: [ProxyChainUpstreamMode] {
        store.isComposition ? ProxyChainUpstreamMode.allCases : [.autoFallback, .manual]
    }
    private var memberProfiles: [Profile] {
        guard let ids = store.activeProfile?.composition?.profileIDs else { return [] }
        return store.subscriptionProfiles.filter { ids.contains($0.id) }
    }
    private var upstreamName: String { store.chainEndpointName(chain.upstream,identity:chain.upstreamIdentity) }
    private var landingName: String { store.chainEndpointName(chain.landing,identity:chain.landingIdentity) }
    private var upstreamAvailable: Bool { candidates.contains { $0.name == upstreamName && matchesIdentity($0,chain.upstreamIdentity) } }
    private var upstreamProfileAvailable: Bool { chain.upstreamProfileID.map { id in memberProfiles.contains { $0.id == id } } ?? false }
    private var landingAvailable: Bool { candidates.contains { !$0.isGroup && $0.name == landingName && matchesIdentity($0,chain.landingIdentity) } }
    private func matchesIdentity(_ node: ProxyNode,_ identity: String?) -> Bool {
        !store.isComposition || identity == nil || store.compositionNodeIDs[node.name] == identity
    }
    private func endpointLabel(_ name: String,available: Bool,placeholder: String) -> String {
        if name.isEmpty { return placeholder }
        let display = L10n.displayGroupName(name)
        return available ? display : L10n.f("status.invalid_prefix", display)
    }
    private var candidates: [ProxyNode] {
        let chains = store.activeProfile?.proxyChains ?? []
        let excluded = Set(chains.map(\.groupName)+["GLOBAL","DIRECT","REJECT","REJECT-DROP","PASS","PASS-RULE","COMPATIBLE"])
        return store.proxies.values.filter {
            (!store.isComposition || (!$0.isGroup && store.compositionNodeIDs[$0.name] != nil)) &&
            !excluded.contains($0.name) && !$0.name.hasPrefix("链路落地 · ") && $0.hidden != true &&
            !["direct","reject","pass","pass-rule","passrule","compatible","dns"].contains($0.type.lowercased())
        }.sorted { ($0.isGroup ? 0:1,$0.name) < ($1.isGroup ? 0:1,$1.name) }
    }
    private func pickerOptions(landing: Bool) -> [NodePickerOption] {
        candidates.filter { !landing || !$0.isGroup }.map { node in
            NodePickerOption(
                name: node.name,
                subtitle: node.isGroup ? (node.now.map { L10n.f("chain.current_node", L10n.displayGroupName($0)) } ?? L10n.t("proxies.tab.groups")) : store.proxySourceName(for: node),
                delay: node.delay,
                failed: store.nodeErrors[node.name] != nil,
                isGroup: node.isGroup
            )
        }
    }
    private var validSelection: Bool {
        guard landingAvailable else { return false }
        switch chain.upstreamMode {
        case .autoFallback:
            return true
        case .subscription:
            return store.isComposition && upstreamProfileAvailable
        case .manual:
            return upstreamAvailable && upstreamName != landingName
        }
    }
    private var upstreamPreview: String {
        switch chain.upstreamMode {
        case .autoFallback:
            return L10n.t("chain.upstream.auto")
        case .subscription:
            if let name = memberProfiles.first(where:{ $0.id == chain.upstreamProfileID })?.name {
                return L10n.f("chain.upstream.sub", name)
            }
            return L10n.t("chain.specified_sub")
        case .manual:
            return upstreamName.isEmpty ? L10n.t("chain.upstream_proxy") : L10n.displayGroupName(upstreamName)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            Text(L10n.t("chain.sheet.title")).font(.title2.bold())
            TextField(L10n.t("chain.sheet.name_placeholder"),text:$chain.name).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel(L10n.t("chain.sheet.name_label"))
            Panel {
                VStack(alignment:.leading,spacing:16) {
                    LumaPicker(L10n.t("chain.upstream_mode"),selection:$chain.upstreamMode,value:chain.upstreamMode.label,showsLabel:true) {
                        ForEach(upstreamModes) { Text($0.label).tag($0) }
                    }
                    if chain.upstreamMode == .autoFallback {
                        Text(L10n.t("chain.auto_fallback_hint"))
                            .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    } else if chain.upstreamMode == .subscription {
                        LumaPicker(L10n.t("chain.upstream_sub"),selection:Binding(get:{chain.upstreamProfileID?.uuidString ?? ""},set:{ chain.upstreamProfileID = UUID(uuidString:$0) }),value:memberProfiles.first { $0.id == chain.upstreamProfileID }?.name ?? L10n.t("chain.choose_upstream_sub"),showsLabel:true) {
                            Text(L10n.t("chain.choose_upstream_sub")).tag("")
                            ForEach(memberProfiles) { Text($0.name).tag($0.id.uuidString) }
                        }
                    } else {
                        NodePickerButton(
                            title:L10n.t("chain.upstream_node"),
                            value:endpointLabel(upstreamName,available:upstreamAvailable,placeholder:store.isComposition ? L10n.t("chain.choose_node") : L10n.t("chain.choose_node_or_group")),
                            selectedName:upstreamAvailable ? upstreamName : "",
                            options:pickerOptions(landing:false)
                        ) { name in
                            chain.upstream = name
                            chain.upstreamProvider = candidates.first { $0.name == name }?.providerName
                            chain.upstreamIdentity = store.compositionNodeIDs[name]
                        }
                    }
                    RowDivider()
                    NodePickerButton(
                        title:L10n.t("chain.landing_node"),
                        value:endpointLabel(landingName,available:landingAvailable,placeholder:L10n.t("chain.choose_landing")),
                        selectedName:landingAvailable ? landingName : "",
                        options:pickerOptions(landing:true)
                    ) { name in
                        chain.landing = name
                        chain.landingProvider = candidates.first { $0.name == name }?.providerName
                        chain.landingIdentity = store.compositionNodeIDs[name]
                    }
                    Text(L10n.t("chain.sheet.landing_hint")).font(.system(size:12)).foregroundStyle(.secondary)
                }
            }
            Text(L10n.f("chain.sheet.preview", upstreamPreview, landingName.isEmpty ? L10n.t("chain.landing_node") : landingName))
                .font(.system(size:13)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Toggle(L10n.t("chain.sheet.enable"),isOn:$chain.enabled).toggleStyle(.checkbox)
            if let failure { Text(failure).font(.system(size:13)).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Text(L10n.t("chain.sheet.footer_hint")).font(.system(size:12)).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.t("routing_sheet.save_apply")) {
                    chain.name = chain.name.trimmingCharacters(in:.whitespacesAndNewlines)
                    if chain.upstreamMode != .manual {
                        chain.upstream = ""; chain.upstreamProvider = nil; chain.upstreamIdentity = nil
                    }
                    if chain.upstreamMode != .subscription {
                        chain.upstreamProfileID = nil
                    }
                    if store.isComposition && validSelection {
                        if chain.upstreamMode == .manual {
                            chain.upstream = upstreamName
                            chain.upstreamIdentity = store.compositionNodeIDs[upstreamName]
                        }
                        chain.landing = landingName
                        chain.landingIdentity = store.compositionNodeIDs[landingName]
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
            .onAppear {
                if !store.isComposition && chain.upstreamMode == .subscription {
                    chain.upstreamMode = .autoFallback
                }
            }
    }
}
