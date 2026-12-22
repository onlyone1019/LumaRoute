import SwiftUI
import UniformTypeIdentifiers
import LumaRouteCore

struct RoutingRuleSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var rule: CustomRule
    @State private var profileID: UUID?
    @State private var duration = 0
    @State private var importing = false
    @State private var failure: String?
    private var isApplication: Bool { rule.type.hasPrefix("PROCESS-") }
    init(rule: CustomRule,profileID: UUID?,duration:Int = 0) { _duration = State(initialValue:duration); _rule = State(initialValue:rule); _profileID = State(initialValue:profileID) }
    private var normalizedPayload: String {
        let trimmed = rule.payload.trimmingCharacters(in:.whitespacesAndNewlines)
        if ["DOMAIN","DOMAIN-SUFFIX"].contains(rule.type),
           let normalized = try? CompositionRouting.normalizedDomain(trimmed) {
            return normalized
        }
        return trimmed
    }
    private var replaces: Bool { duration == 0 && !normalizedPayload.isEmpty && store.currentCustomRules.contains { $0.id != rule.id && $0.type == rule.type && $0.payload == normalizedPayload } }
    private var resolvedGroupID: UUID? {
        guard let groupID = rule.groupID,
              store.currentCustomRuleGroups.contains(where: { $0.id == groupID })
        else { return nil }
        return groupID
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(isApplication ? L10n.t("rules.tab.apps") : L10n.t("routing_sheet.title_from_conn")).font(.title2.bold())
            Text(L10n.f("routing_sheet.active_profile", store.activeProfile?.name ?? L10n.t("status.not_selected"))).foregroundStyle(.secondary)
            SettingsGroup {
                NativeRow(title:L10n.t("routing_sheet.match_type")) {
                    LumaPicker(L10n.t("routing_sheet.match_type"),selection:$rule.type,value:CompositionRouting.types.first { $0.value == rule.type }?.label ?? rule.type) {
                        if isApplication {
                            Text(L10n.t("rule_type.process_path")).tag("PROCESS-PATH")
                            Text(L10n.t("rule_type.process_name")).tag("PROCESS-NAME")
                        } else {
                            Text(L10n.t("rule_type.domain")).tag("DOMAIN")
                            Text(L10n.t("rule_type.domain_suffix")).tag("DOMAIN-SUFFIX")
                            Text(L10n.t("rule_type.ip_cidr")).tag("IP-CIDR")
                            Text(L10n.t("rule_type.ip_cidr6")).tag("IP-CIDR6")
                        }
                    }.frame(width:320)
                }
                RowDivider()
                NativeRow(title:L10n.t("rules.col.payload")) {
                    HStack {
                        TextField(isApplication ? L10n.t("routing_sheet.placeholder.app") : L10n.t("routing_sheet.placeholder.domain"),text:$rule.payload)
                            .textFieldStyle(LumaTextFieldStyle()).accessibilityLabel(L10n.t("rules.col.payload"))
                        if isApplication { Button(L10n.t("routing_sheet.choose_app")) { importing = true } }
                    }.frame(width:320)
                }
                RowDivider()
                NativeRow(title:L10n.t("routing_sheet.target_outbound")) {
                    let target = store.routingTargets.first { $0.name == rule.target }
                    let missing = L10n.f("routing_sheet.missing_target", L10n.displayGroupName(rule.target))
                    LumaPicker(L10n.t("routing_sheet.target_outbound"),selection:$rule.target,value:target?.label ?? missing) {
                        ForEach(store.routingTargets,id:\.name) { Text($0.label).tag($0.name) }
                        if target == nil { Text(missing).tag(rule.target) }
                    }.frame(width:320)
                }
                RowDivider()
                NativeRow(title:L10n.t("nm.duration")) {
                    LumaPicker(L10n.t("nm.duration"),selection:$duration,value:L10n.t("nm.time"+String(duration))) {
                        ForEach([0,15,60,240,-1,-2],id:\.self) { Text(L10n.t("nm.time"+String($0))).tag($0) }
                    }.frame(width:320)
                }
                if duration == 0 {
                    if !store.currentCustomRuleGroups.isEmpty {
                        RowDivider()
                        NativeRow(title:L10n.t("routing_sheet.group")) {
                            LumaPicker(L10n.t("routing_sheet.group"),
                                selection:Binding<UUID?>(get:{ resolvedGroupID },set:{ rule.groupID = $0 }),
                                value:CustomRuleFolderLayout.groupName(for:rule,in:store.currentCustomRuleGroups) ?? L10n.t("routing_sheet.ungrouped")) {
                                Text(L10n.t("routing_sheet.ungrouped")).tag(Optional<UUID>.none)
                                ForEach(store.currentCustomRuleGroups) { group in Text(group.name).tag(Optional(group.id)) }
                            }.frame(width:320)
                        }
                    }
                    RowDivider()
                    NativeRow(title:L10n.t("routing_sheet.enable_rule")) {
                        Toggle(L10n.t("routing_sheet.enable_rule"),isOn:$rule.enabled).labelsHidden().toggleStyle(.switch)
                    }
                }
            }
            if isApplication { Text(L10n.t("routing_sheet.app_helper_hint")).font(.system(size:12)).foregroundStyle(.secondary) }
            if duration == 0 {
                Text(resolvedGroupID == nil
                 ? L10n.t("routing_sheet.priority_hint_root")
                 : L10n.t("routing_sheet.priority_hint_group"))
                .font(.system(size:12)).foregroundStyle(.secondary)
            } else { Text(L10n.t("nm.sessionHint")).foregroundStyle(.orange) }
            if duration != 0 && store.database.settings.mode != .rule {
                Text(L10n.t("nm.ruleMode")).foregroundStyle(.orange)
            }
            if replaces { Text(L10n.t("routing_sheet.replaces_hint")).foregroundStyle(.orange) }
            if let failure { Text(failure).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(replaces ? L10n.t("routing_sheet.save_replace") : L10n.t("routing_sheet.save_apply")) {
                    store.perform {
                        do {
                            var proposed = rule
                            proposed.payload = proposed.payload.trimmingCharacters(in:.whitespacesAndNewlines)
                            if ["DOMAIN","DOMAIN-SUFFIX"].contains(proposed.type) {
                                proposed.payload = try CompositionRouting.normalizedDomain(proposed.payload)
                            }
                            if duration != 0,let profileID {
                                proposed.id = UUID()
                                proposed.enabled = true
                                proposed.groupID = nil
                                let until = duration == -1 ? Calendar.current.dateInterval(of:.day,for:Date())?.end :
                                    duration == -2 ? nil : Date().addingTimeInterval(Double(duration*60))
                                try await store.management.install(SessionRoute(profile:profileID,rule:proposed,until:until),on:store)
                            } else { try await store.saveRoutingRule(proposed,profileID:profileID) }
                            dismiss()
                        } catch { failure = Redactor.clean(error.localizedDescription) }
                    }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(store.activeProfile == nil || normalizedPayload.isEmpty ||
                    (duration != 0 && store.database.settings.mode != .rule) ||
                    !store.routingTargets.contains(where:{ $0.name == rule.target }))
            }
        }.padding(24).frame(width:620).disabled(store.busy)
         .fileImporter(isPresented:$importing,allowedContentTypes:[.applicationBundle]) { result in
             do {
                 let url = try result.get()
                 guard let executable = Bundle(url:url)?.executableURL else { throw LumaError.message(L10n.t("routing_sheet.error.unreadable_app")) }
                 rule.type = "PROCESS-PATH"; rule.payload = executable.path; failure = nil
             } catch { failure = Redactor.clean(error.localizedDescription) }
         }
    }
}

struct ApplicationRoutingView: View {
    @EnvironmentObject var store: AppStore
    var search: String = ""
    var addTrigger: Int = 0
    @State private var editing: CustomRule?
    @State private var deleting: CustomRule?
    private var allRules: [CustomRule] { store.currentCustomRules.filter { $0.type.hasPrefix("PROCESS-") } }
    private var rules: [CustomRule] {
        let keyword = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return allRules }
        return allRules.filter { rule in
            let groupName = CustomRuleFolderLayout.groupName(for: rule, in: store.currentCustomRuleGroups)
            return RulePayloadHelper.matches(rule, search: keyword, routingTargets: store.routingTargets, groupName: groupName)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(L10n.t("app_routing.intro")).font(.system(size:12)).foregroundStyle(.secondary)
            if !store.helperActive {
                HStack {
                    Text(L10n.t("app_routing.helper_warning")).font(.system(size:12)).foregroundStyle(.orange)
                    Button(L10n.t("diag.action.network_settings")) { store.settingsTab = "网络"; store.page = .settings }
                }
            }
            if store.database.settings.mode != .rule {
                HStack { Text(L10n.t("app_routing.mode_warning")).foregroundStyle(.orange); Button(L10n.t("app_routing.switch_rule_mode")) { store.setMode(.rule) }.disabled(store.busy) }
            }
            if allRules.isEmpty { EmptyMessage(icon:"app.badge.checkmark",title:L10n.t("app_routing.empty.title"),detail:L10n.t("app_routing.empty.detail")) }
            else if rules.isEmpty { EmptyMessage(icon:"magnifyingglass",title:L10n.t("app_routing.empty.no_match"),detail:L10n.t("app_routing.empty.no_match_detail")) }
            else {
                ScrollView {
                    VStack(spacing:8) {
                        ForEach(rules) { rule in
                            HStack(spacing:12) {
                                Toggle(L10n.t("app_routing.toggle_label"),isOn:Binding(get:{rule.enabled},set:{ enabled in
                                    var updated = store.currentCustomRules
                                    if let index = updated.firstIndex(where:{$0.id == rule.id}) { updated[index].enabled = enabled }
                                    store.perform { try await store.applyRules(updated) }
                                })).labelsHidden().toggleStyle(.checkbox)
                                VStack(alignment:.leading,spacing:4) {
                                    HStack(spacing:8) {
                                        Text(rule.payload).lineLimit(2)
                                        if let groupName = CustomRuleFolderLayout.groupName(for: rule, in: store.currentCustomRuleGroups) {
                                            HStack(spacing:4) {
                                                Image(systemName:"folder.fill").font(.system(size:10)).foregroundStyle(LumaPalette.accent)
                                                Text(groupName).font(.system(size:11,weight:.medium)).foregroundStyle(.secondary)
                                            }
                                            .padding(.horizontal,7).padding(.vertical,2)
                                            .background(LumaPalette.tile,in:Capsule())
                                            .fixedSize()
                                        }
                                    }
                                    Text((rule.type == "PROCESS-PATH" ? L10n.t("rule_type.full_path") : L10n.t("rule_type.process_name"))+" → "+(store.routingTargets.first(where:{$0.name == rule.target})?.label ?? rule.target)).font(.system(size:12)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(L10n.t("profile.edit_composition")) { editing = rule }
                                Button(role:.destructive) { deleting = rule } label: {
                                    Image(systemName:"trash").frame(width:28,height:LumaControl.height)
                                }.buttonStyle(.borderless).help(L10n.t("app_routing.delete_help")).accessibilityLabel(L10n.t("app_routing.delete_help"))
                            }.padding(.horizontal,14).padding(.vertical,10).disabled(store.busy)
                            .background(LumaPalette.card,in:RoundedRectangle(cornerRadius:12,style:.continuous))
                        }
                    }
                }
            }
        }
        .onChange(of: addTrigger) { _, _ in
            if store.activeProfile != nil { editing = CustomRule(type:"PROCESS-PATH") }
        }
        .sheet(item:$editing) { RoutingRuleSheet(rule:$0,profileID:store.database.activeProfileID) }
        .alert(L10n.t("app_routing.delete_confirm"),isPresented:Binding(get:{deleting != nil},set:{ if !$0 { deleting = nil } })) {
            Button(L10n.t("action.cancel"),role:.cancel) { deleting = nil }
            Button(L10n.t("action.delete"),role:.destructive) {
                guard let target = deleting else { return }
                deleting = nil
                var entries = CustomRuleFolderLayout.entries(rules: store.currentCustomRules, groups: store.currentCustomRuleGroups)
                CustomRuleFolderLayout.removeRule(id: target.id, in: &entries)
                let flat = CustomRuleFolderLayout.flatten(entries)
                store.perform(L10n.t("app_routing.busy_deleting")) { try await store.applyRules(flat.rules, groups: flat.groups) }
            }
        } message: {
            if let target = deleting {
                Text(L10n.f("app_routing.delete_message", target.payload))
            }
        }
    }
}
