import SwiftUI
import UniformTypeIdentifiers
import LumaRouteCore

struct RoutingRuleSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var rule: CustomRule
    @State private var profileID: UUID?
    @State private var importing = false
    @State private var failure: String?
    private var isApplication: Bool { rule.type.hasPrefix("PROCESS-") }
    init(rule: CustomRule,profileID: UUID?) { _rule = State(initialValue:rule); _profileID = State(initialValue:profileID) }
    private var normalizedPayload: String {
        let trimmed = rule.payload.trimmingCharacters(in:.whitespacesAndNewlines)
        if ["DOMAIN","DOMAIN-SUFFIX"].contains(rule.type),
           let normalized = try? CompositionRouting.normalizedDomain(trimmed) {
            return normalized
        }
        return trimmed
    }
    private var replaces: Bool { !normalizedPayload.isEmpty && store.currentCustomRules.contains { $0.id != rule.id && $0.type == rule.type && $0.payload == normalizedPayload } }
    private var resolvedGroupID: UUID? {
        guard let groupID = rule.groupID,
              store.currentCustomRuleGroups.contains(where: { $0.id == groupID })
        else { return nil }
        return groupID
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(isApplication ? "应用分流":"从连接创建分流").font(.title2.bold())
            Text("生效配置："+(store.activeProfile?.name ?? "未选择")).foregroundStyle(.secondary)
            LumaPicker("匹配方式",selection:$rule.type,value:CompositionRouting.types.first { $0.value == rule.type }?.label ?? rule.type,showsLabel:true) {
                if isApplication { Text("完整进程路径").tag("PROCESS-PATH"); Text("进程名称").tag("PROCESS-NAME") }
                else { Text("完整域名").tag("DOMAIN"); Text("域名及子域名").tag("DOMAIN-SUFFIX"); Text("IPv4 地址 / 网段").tag("IP-CIDR"); Text("IPv6 地址 / 网段").tag("IP-CIDR6") }
            }
            HStack {
                TextField(isApplication ? "可执行文件路径或进程名称":"域名或 IP 网段",text:$rule.payload).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("分流匹配内容")
                if isApplication { Button("选择应用…") { importing = true } }
            }
            if isApplication { Text("选择应用会填入主进程路径。浏览器等应用可能使用辅助进程，请从实际连接创建对应规则，或填写辅助进程名称。").font(.system(size:12)).foregroundStyle(.secondary) }
            LumaPicker("目标出口",selection:$rule.target,value:store.routingTargets.first { $0.name == rule.target }?.label ?? "原目标已不存在："+rule.target,showsLabel:true) {
                ForEach(store.routingTargets,id:\.name) { Text($0.label).tag($0.name) }
                if !store.routingTargets.contains(where:{$0.name == rule.target}) { Text("原目标已不存在："+rule.target).tag(rule.target) }
            }
            if !store.currentCustomRuleGroups.isEmpty {
                LumaPicker(
                    "所属分组",
                    selection: Binding<UUID?>(
                        get: { resolvedGroupID },
                        set: { rule.groupID = $0 }
                    ),
                    value: CustomRuleFolderLayout.groupName(for: rule, in: store.currentCustomRuleGroups) ?? "未分组",
                    showsLabel: true
                ) {
                    Text("未分组").tag(Optional<UUID>.none)
                    ForEach(store.currentCustomRuleGroups) { group in
                        Text(group.name).tag(Optional<UUID>.some(group.id))
                    }
                }
            }
            Toggle("启用规则",isOn:$rule.enabled).toggleStyle(.checkbox)
            Text(resolvedGroupID == nil
                 ? "保存后置于自定义规则首位，优先于订阅规则。仅在规则模式下生效，新连接使用新规则。"
                 : "保存后置于所属分组首位，优先于订阅规则。仅在规则模式下生效，新连接使用新规则。")
                .font(.system(size:12)).foregroundStyle(.secondary)
            if replaces { Text("已存在相同匹配条件，保存将替换它。").foregroundStyle(.orange) }
            if let failure { Text(failure).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Spacer(); Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(replaces ? "保存并替换":"保存并应用") {
                    store.perform {
                        do {
                            var proposed = rule
                            proposed.payload = proposed.payload.trimmingCharacters(in:.whitespacesAndNewlines)
                            if ["DOMAIN","DOMAIN-SUFFIX"].contains(proposed.type) {
                                proposed.payload = try CompositionRouting.normalizedDomain(proposed.payload)
                            }
                            try await store.saveRoutingRule(proposed,profileID:profileID); dismiss()
                        } catch { failure = Redactor.clean(error.localizedDescription) }
                    }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(store.activeProfile == nil || normalizedPayload.isEmpty)
            }
        }.padding(24).frame(width:620).disabled(store.busy)
         .fileImporter(isPresented:$importing,allowedContentTypes:[.applicationBundle]) { result in
             do {
                 let url = try result.get()
                 guard let executable = Bundle(url:url)?.executableURL else { throw LumaError.message("无法读取该应用的主进程，请手动填写进程名称或路径") }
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
            Text("按实际联网进程匹配。流量需先进入 LumaRoute，应用规则与其他自定义规则按统一顺序生效。").font(.system(size:12)).foregroundStyle(.secondary)
            if !store.helperActive {
                HStack {
                    Text("本机进程识别需要已授权的后台服务；普通用户态内核可能无法匹配应用。").font(.system(size:12)).foregroundStyle(.orange)
                    Button("前往网络设置") { store.settingsTab = "网络"; store.page = .settings }
                }
            }
            if store.database.settings.mode != .rule {
                HStack { Text("当前不是规则模式，应用分流暂不生效。").foregroundStyle(.orange); Button("切换规则模式") { store.setMode(.rule) }.disabled(store.busy) }
            }
            if allRules.isEmpty { EmptyMessage(icon:"app.badge.checkmark",title:"暂无应用分流",detail:"选择一个应用，或从连接列表为实际进程创建规则。") }
            else if rules.isEmpty { EmptyMessage(icon:"magnifyingglass",title:"没有匹配的应用分流",detail:"试试其他应用名称、路径或目标策略。") }
            else {
                ScrollView {
                    VStack(spacing:8) {
                        ForEach(rules) { rule in
                            HStack(spacing:12) {
                                Toggle("启用应用规则",isOn:Binding(get:{rule.enabled},set:{ enabled in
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
                                    Text((rule.type == "PROCESS-PATH" ? "完整路径":"进程名称")+" → "+(store.routingTargets.first(where:{$0.name == rule.target})?.label ?? rule.target)).font(.system(size:12)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("编辑") { editing = rule }
                                Button(role:.destructive) { deleting = rule } label: {
                                    Image(systemName:"trash").frame(width:28,height:LumaControl.height)
                                }.buttonStyle(.borderless).help("删除应用分流").accessibilityLabel("删除应用分流")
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
        .alert("删除这条应用分流规则？",isPresented:Binding(get:{deleting != nil},set:{ if !$0 { deleting = nil } })) {
            Button("取消",role:.cancel) { deleting = nil }
            Button("删除",role:.destructive) {
                guard let target = deleting else { return }
                deleting = nil
                var entries = CustomRuleFolderLayout.entries(rules: store.currentCustomRules, groups: store.currentCustomRuleGroups)
                CustomRuleFolderLayout.removeRule(id: target.id, in: &entries)
                let flat = CustomRuleFolderLayout.flatten(entries)
                store.perform("正在删除应用分流…") { try await store.applyRules(flat.rules, groups: flat.groups) }
            }
        } message: {
            if let target = deleting {
                Text("将移除「\(target.payload)」的分流规则并立即生效。")
            }
        }
    }
}
