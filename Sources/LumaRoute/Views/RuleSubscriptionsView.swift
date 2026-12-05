import SwiftUI
import LumaRouteCore

struct RuleSubscriptionsView: View {
    private struct QuickPreset: Identifiable {
        let catalogID: String
        let title: String
        let target: String
        let priority: RuleSubscriptionPriority
        var id: String { catalogID }
    }
    private static var presets: [QuickPreset] {
        [
            .init(catalogID:"reject",title:L10n.t("rule_catalog.reject.title"),target:"REJECT",priority:.override),
            .init(catalogID:"direct",title:L10n.t("rule_catalog.direct.title"),target:"DIRECT",priority:.supplement),
            .init(catalogID:"cncidr",title:L10n.t("rule_catalog.cncidr.title"),target:"DIRECT",priority:.supplement),
            .init(catalogID:"apple",title:L10n.t("rule_sub.preset.apple_direct"),target:"DIRECT",priority:.supplement)
        ]
    }
    @EnvironmentObject var store: AppStore
    var search: String
    var addTrigger: Int = 0
    @State private var editing: RuleSubscription?
    private var items: [RuleSubscription] { store.currentRuleSubscriptions }
    var body: some View {
        VStack(spacing:14) {
            HStack(spacing:8) {
                Text(store.activeProfile.map { L10n.f("rule_sub.bound_profile", $0.name) } ?? L10n.t("rule_sub.enable_first")).font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
                Text(L10n.t("rule_sub.source_meta")).font(.system(size:12)).foregroundStyle(.secondary)
                Spacer()
            }
            if store.database.activeProfileID != nil {
                quickPresetBar
            }
            if items.isEmpty {
                EmptyMessage(icon:"square.stack.3d.up",title:L10n.t("rule_sub.empty.title"),detail:L10n.t("rule_sub.empty.detail"))
            } else {
                ScrollView {
                    LazyVStack(spacing:10) {
                        ForEach(items.filter { item in search.isEmpty || item.target.localizedCaseInsensitiveContains(search) || L10n.displayGroupName(item.target).localizedCaseInsensitiveContains(search) || ((try? RuleCatalogEntry.entry(item.catalogID).title) ?? item.catalogID).localizedCaseInsensitiveContains(search) }) { item in
                            RuleSubscriptionRow(item:item,first:items.first?.id == item.id,last:items.last?.id == item.id,edit:{ editing=item })
                        }
                    }
                }
            }
            Panel {
                VStack(alignment:.leading,spacing:6) {
                    Text(store.isComposition ? L10n.t("rule_sub.order.comp_title") : L10n.t("rule_sub.order.single_title")).font(.system(size:14,weight:.semibold))
                    Text(store.isComposition
                         ? L10n.t("rule_sub.order.comp_detail")
                         : L10n.t("rule_sub.order.single_detail")).font(.system(size:12)).foregroundStyle(.secondary)
                    Link(L10n.t("rule_sub.view_source"),destination:URL(string:"https://github.com/Loyalsoldier/clash-rules")!).font(.system(size:12))
                }
            }
        }
        .onChange(of: addTrigger) { _, _ in
            guard let id = store.database.activeProfileID else { return }
            let available = RuleCatalogEntry.all.first { entry in !items.contains(where:{$0.catalogID == entry.id}) } ?? RuleCatalogEntry.all[0]
            editing = RuleSubscription(profileID:id,catalogID:available.id,target:available.defaultTarget.isEmpty ? store.groups.first?.name ?? "DIRECT":available.defaultTarget)
        }
        .sheet(item:$editing) { RuleSubscriptionSheet(item:$0) }
    }
    private var quickPresetBar: some View {
        Panel(padding:12) {
            HStack(spacing:10) {
                Text(L10n.t("rule_sub.presets")).font(.system(size:12,weight:.semibold)).foregroundStyle(.secondary)
                FlowLayout(spacing:8) {
                    ForEach(Self.presets) { preset in
                        let existing = items.first { $0.catalogID == preset.catalogID }
                        let active = existing?.enabled == true
                        Button {
                            togglePreset(preset, existing: existing)
                        } label: {
                            HStack(spacing:5) {
                                Image(systemName: active ? "checkmark.circle.fill" : existing != nil ? "pause.circle" : "plus.circle")
                                    .foregroundStyle(active ? LumaPalette.accent : .secondary)
                                Text(preset.title)
                            }
                            .font(.system(size:12,weight:.medium))
                            .padding(.horizontal,10).padding(.vertical,5)
                            .background(active ? LumaPalette.accent.opacity(0.14) : LumaPalette.tile, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.busy)
                        .help(existing == nil ? L10n.f("rule_sub.preset.add_help", preset.title) : (active ? L10n.f("rule_sub.preset.pause_help", preset.title) : L10n.f("rule_sub.preset.enable_help", preset.title)))
                    }
                }
                Spacer(minLength:0)
            }
        }
    }
    private func togglePreset(_ preset: QuickPreset, existing: RuleSubscription?) {
        if var current = existing {
            current.enabled.toggle()
            store.perform(current.enabled ? L10n.f("rule_sub.busy.enabling", preset.title) : L10n.f("rule_sub.busy.pausing", preset.title)) {
                try await store.saveRuleSubscription(current)
            }
        } else if let profileID = store.database.activeProfileID {
            var item = RuleSubscription(profileID: profileID, catalogID: preset.catalogID, target: preset.target)
            item.priority = preset.priority
            store.perform(L10n.f("rule_sub.busy.adding", preset.title)) {
                try await store.saveRuleSubscription(item)
            }
        }
    }
}

private struct RuleSubscriptionRow: View {
    @EnvironmentObject var store: AppStore
    let item: RuleSubscription
    let first: Bool
    let last: Bool
    let edit: () -> Void
    @State private var confirmingDelete = false
    var body: some View {
        Panel {
            HStack(alignment:.center,spacing:12) {
                Toggle(L10n.t("rule_sub.toggle_enable"),isOn:Binding(get:{item.enabled},set:{ value in
                    var next=item; next.enabled=value; store.perform { try await store.saveRuleSubscription(next) }
                })).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(store.busy)
                VStack(alignment:.leading,spacing:5) {
                    Text((try? RuleCatalogEntry.entry(item.catalogID).title) ?? item.catalogID).font(.system(size:15,weight:.semibold))
                    Text("\(L10n.plural("count.rules", item.ruleCount)) · \(L10n.displayGroupName(item.target)) · \(item.priority.label)").font(.system(size:13))
                    Text((item.lastUpdated.map { L10n.f("profile.last_updated", $0.formatted(date:.abbreviated,time:.shortened)) } ?? L10n.t("rule_sub.not_downloaded")) + (item.autoUpdate ? L10n.f("profile.update_interval", "\(item.intervalHours)") : L10n.t("rule_sub.auto_update_off"))).font(.system(size:12)).foregroundStyle(.secondary)
                    if let problem=store.ruleSubscriptionProblem(item) { Text(problem).font(.system(size:12)).foregroundStyle(.orange).textSelection(.enabled) }
                }.frame(maxWidth:.infinity,alignment:.leading)
                Button(L10n.t("settings.maintenance.update")) { store.perform { try await store.updateRuleSubscription(item) } }
                Button(L10n.t("overview.open_settings"),action:edit)
                Menu {
                    Button(L10n.t("action.move_up_short")) { store.perform { try await store.moveRuleSubscription(item,direction:-1) } }.disabled(first)
                    Button(L10n.t("action.move_down_short")) { store.perform { try await store.moveRuleSubscription(item,direction:1) } }.disabled(last)
                    Divider()
                    Button(L10n.t("rule_sub.delete_action"),role:.destructive) { confirmingDelete = true }
                } label: { Image(systemName:"ellipsis").frame(width:28,height:28).contentShape(Rectangle()) }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L10n.t("action.more"))
            }.disabled(store.busy)
        }
        .alert(L10n.f("rule_sub.delete.title", (try? RuleCatalogEntry.entry(item.catalogID).title) ?? item.catalogID),isPresented:$confirmingDelete) {
            Button(L10n.t("action.cancel"),role:.cancel) {}
            Button(L10n.t("action.delete"),role:.destructive) { store.perform(L10n.t("rule_sub.busy.deleting")) { try await store.deleteRuleSubscription(item) } }
        } message: {
            Text(L10n.t("rule_sub.delete.message"))
        }
    }
}

private struct RuleSubscriptionSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State var item: RuleSubscription
    @State private var error: String?
    private var available: [RuleCatalogEntry] {
        RuleCatalogEntry.all.filter { entry in item.catalogID == entry.id || !store.currentRuleSubscriptions.contains(where:{$0.catalogID == entry.id}) }
    }
    var body: some View {
        let entry = try? RuleCatalogEntry.entry(item.catalogID)
        return VStack(alignment:.leading,spacing:18) {
            VStack(alignment:.leading,spacing:4) {
                Text(item.revision == nil ? L10n.t("rules.add_rule_sub") : L10n.t("rule_sub.sheet.title")).font(.title2.bold())
                if let entry {
                    Text(entry.detail).font(.system(size:13)).foregroundStyle(.secondary)
                }
            }
            SettingsGroup {
                NativeRow(title:L10n.t("rule_sub.sheet.ruleset"),compact:true) {
                    LumaPicker(L10n.t("rule_sub.sheet.ruleset"),selection:$item.catalogID,value:entry?.title ?? item.catalogID) { ForEach(available) { Text($0.title).tag($0.id) } }
                        .frame(width:240).disabled(item.revision != nil)
                }
                RowDivider()
                NativeRow(title:L10n.t("rules.col.target"),compact:true) {
                    LumaPicker(L10n.t("rules.col.target"),selection:$item.target,value:item.target == "DIRECT" ? L10n.t("policy.direct_full") : item.target == "REJECT" ? L10n.t("policy.reject_full") : L10n.displayGroupName(item.target)) {
                        ForEach(store.ruleSubscriptionTargets,id:\.self) { Text($0 == "DIRECT" ? L10n.t("policy.direct_full") : $0 == "REJECT" ? L10n.t("policy.reject_full") : L10n.displayGroupName($0)).tag($0) }
                        if !store.ruleSubscriptionTargets.contains(item.target) { Text(L10n.f("status.invalid_prefix", L10n.displayGroupName(item.target))).tag(item.target) }
                    }.frame(width:240)
                }
                RowDivider()
                NativeRow(title:L10n.t("rule_sub.sheet.priority"),compact:true) {
                    LumaPicker(L10n.t("rule_sub.sheet.priority"),selection:$item.priority,value:item.priority.label) { ForEach(RuleSubscriptionPriority.allCases) { Text($0.label).tag($0) } }
                        .frame(width:240)
                }
                RowDivider()
                NativeRow(title:L10n.t("sub_sheet.auto_update"),compact:true) {
                    Toggle(L10n.t("sub_sheet.auto_update"),isOn:$item.autoUpdate).labelsHidden().toggleStyle(.switch)
                }
                if item.autoUpdate {
                    RowDivider()
                    NativeRow(title:L10n.t("rule_sub.sheet.interval"),compact:true) {
                        LumaPicker(L10n.t("rule_sub.sheet.interval"),selection:$item.intervalHours,value:L10n.f("sub_sheet.interval_hours", "\(item.intervalHours)")) { ForEach([1,6,12,24,48,168],id:\.self) { Text(L10n.f("sub_sheet.interval_hours", "\($0)")).tag($0) } }
                            .frame(width:240)
                    }
                }
            }
            VStack(alignment:.leading,spacing:4) {
                Text(store.isComposition
                     ? (item.priority == .supplement ? L10n.t("rule_sub.sheet.comp_supp") : L10n.t("rule_sub.sheet.comp_over"))
                     : (item.priority == .supplement ? L10n.t("rule_sub.sheet.single_supp") : L10n.t("rule_sub.sheet.single_over")))
                    .font(.system(size:12)).foregroundStyle(item.priority == .override ? .orange:Color.secondary)
                if let entry {
                    Text(entry.url.absoluteString).font(.system(size:11,design:.monospaced)).foregroundStyle(.tertiary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.system(size:13)).textSelection(.enabled) }
            HStack {
                Text(L10n.t("rule_sub.sheet.scope_note")).font(.system(size:12)).foregroundStyle(.secondary)
                Spacer(); Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(item.revision == nil ? L10n.t("rule_sub.sheet.download_add") : L10n.t("routing_sheet.save_apply")) {
                    store.perform {
                        do { try await store.saveRuleSubscription(item); dismiss() }
                        catch { self.error = Redactor.clean(error.localizedDescription) }
                    }
                }.buttonStyle(.borderedProminent).disabled(store.busy || (item.enabled && !store.ruleSubscriptionTargets.contains(item.target))).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width:560).disabled(store.busy)
        .onChange(of:item.catalogID) { _,id in
            if let entry=try? RuleCatalogEntry.entry(id) { item.target = entry.defaultTarget.isEmpty ? store.groups.first?.name ?? "DIRECT":entry.defaultTarget }
        }
    }
}
