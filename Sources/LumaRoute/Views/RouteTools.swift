import SwiftUI
import LumaRouteCore

struct SessionList: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var model: NetworkManager
    @State var ending: SessionRoute? = nil
    var body: some View {
        let routes = model.overrides.filter { $0.profile == store.database.activeProfileID }
        if !routes.isEmpty {
            SettingsGroup(title:L10n.t("nm.session")) {
                ForEach(routes) { route in
                    if route.id != routes.first?.id { RowDivider() }
                    NativeRow(title:route.rule.payload,detail:route.rule.target,compact:true) {
                        if route.expired { StatusPill(text:L10n.t("nm.expiring"),color:.orange) }
                        else if let until = route.until { Text(until,style:.time) }
                        else { StatusPill(text:L10n.t(route.selection == nil ? "nm.time-2" : "nm.auto")) }
                        Button(role:.destructive) { ending = route } label: {
                            Image(systemName:"trash").frame(width:24,height:24)
                        }.buttonStyle(.borderless).disabled(store.busy || !store.coreReady)
                            .help(L10n.t("nm.end")).accessibilityLabel(L10n.t("nm.end")+" "+route.rule.payload)
                    }
                }
            }
            .alert(L10n.t("nm.endTitle"),isPresented:Binding(get:{ ending != nil },set:{ if !$0 { ending = nil } }),presenting:ending) { route in
                Button(L10n.t("action.cancel"),role:.cancel) {}
                Button(L10n.t("nm.end"),role:.destructive) {
                    store.perform {
                        guard store.database.activeProfileID == route.profile,
                              model.overrides.contains(where:{ $0.id == route.id }) else { return }
                        try await model.replace(model.overrides.filter { $0.id != route.id },on:store)
                    }
                }
            } message: { route in
                Text(verbatim:route.rule.payload+" → "+route.rule.target+"\n"+L10n.t("nm.endDetail"))
            }
        }
    }
}

struct AnalysisSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: NetworkManager
    let draft: [CustomRule]
    @State private var host = ""
    @State private var process = ""
    @State private var preview = true
    var body: some View {
        let rules = model.rules(for:store.database.activeProfileID) + (preview ? draft : store.currentCustomRules)
        let hidden = RouteAnalysis.shadowed(rules)
        let matches = rules.map { RouteAnalysis.match($0,host:host,process:process) }
        let testing = !host.isEmpty || !process.isEmpty
        let first = matches.firstIndex(of:.yes)
        let uncertain = matches.prefix(first ?? matches.count).contains(.unknown)
        VStack(alignment:.leading,spacing:16) {
            Text(L10n.t("nm.simulation")).font(.title2.bold())
            SettingsGroup {
                NativeRow(title:L10n.t("nm.host")) { TextField("example.com",text:$host).frame(width:320) }
                RowDivider()
                NativeRow(title:L10n.t("nm.app")) { TextField("Codex",text:$process).frame(width:320) }
            }.textFieldStyle(LumaTextFieldStyle())
            Toggle(L10n.t("nm.draft"),isOn:$preview).toggleStyle(.checkbox)
            Text(L10n.t("nm.scope")).font(.system(size:12)).foregroundStyle(.secondary)
            if !host.isEmpty || !process.isEmpty {
                if let first {
                    Text(L10n.t(uncertain ? "nm.possible" : "nm.match")+" · "+rules[first].target).foregroundStyle(uncertain ? Color.orange : Color.accentColor)
                } else { Text(L10n.t(uncertain ? "nm.unknown" : "nm.none")) }
            }
            ScrollView {
                SessionList(model:model)
                LazyVStack(alignment:.leading,spacing:10) {
                    if rules.isEmpty { Text(L10n.t("nm.noRules")).foregroundStyle(.secondary) }
                    ForEach(Array(rules.enumerated()),id:\.element.id) { i,rule in
                        HStack {
                            Text(verbatim:"#\(i+1)").monospacedDigit().foregroundStyle(.secondary).frame(width:38)
                            VStack(alignment:.leading,spacing:3) {
                                Text(rule.payload).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                Text(CompositionRouting.types.first { $0.value == rule.type }?.label ?? rule.type)
                                    .font(.system(size:12)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !rule.enabled { StatusPill(text:L10n.t("nm.disabled"),color:.secondary) }
                            else if let earlier = hidden[rule.id] {
                                StatusPill(text:L10n.t("nm.shadow")+" #"+String(earlier),color:.orange)
                            } else if testing && matches[i] == .unknown { StatusPill(text:L10n.t("nm.pending"),color:.secondary) }
                            else if testing && matches[i] == .yes {
                                StatusPill(text:L10n.t(i == first ? (uncertain ? "nm.maybe" : "nm.match") : "nm.later"))
                            }
                            Image(systemName:"arrow.right").foregroundStyle(.secondary)
                            Text(L10n.displayGroupName(rule.target)).lineLimit(1).truncationMode(.middle).frame(width:145,alignment:.leading)
                        }.help(rule.yamlRule).opacity(rule.enabled ? 1 : 0.65)
                        RowDivider()
                    }
                }.padding(.top,12)
            }
            Button(L10n.t("action.close")) { dismiss() }.keyboardShortcut(.cancelAction)
        }.font(.system(size:13)).padding(24).frame(width:680,height:575)
    }
}

struct SmartSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var checks: ServiceCheckManager
    @ObservedObject var model: NetworkManager
    @State private var service = ServiceCheck.chatgpt
    @State private var selected: ProbeTarget?
    @State private var automatic = false
    @State private var region = ""
    @State private var exit = ""
    @State private var querying = false
    @State private var lookupTask: Task<Void,Never>?
    @State private var now = Date()
    private var regionCode: String { region.trimmingCharacters(in:.whitespacesAndNewlines).uppercased() }
    private var ruleMode: Bool { store.database.settings.mode == .rule && store.activeProfile != nil }
    @State private var failure = ""
    private func eligible(at time: Date) -> [ProbeTarget] {
        checks.targets.compactMap { target -> (ProbeTarget,Int)? in
            guard target.provider == nil,let node = store.proxies[target.name],
                  target.chain || !node.isGroup,
                  let value = checks.results[CheckKey(target:target,service:service)],
                  value.verdict.status.countsAsAccessible,time.timeIntervalSince(value.date) < 300,
                  regionCode.isEmpty || value.verdict.region?.uppercased() == regionCode else { return nil }
            return (target,value.milliseconds ?? Int.max)
        }.sorted { $0.1 == $1.1 ? $0.0.title < $1.0.title : $0.1 < $1.1 }.map { $0.0 }
    }
    var body: some View {
        let choices = eligible(at:now)
        let current = selected == nil ? choices.first : choices.first { $0 == selected }
        let expiration = choices.compactMap { checks.results[CheckKey(target:$0,service:service)]?.date }.min()?.addingTimeInterval(300)
        VStack(alignment:.leading,spacing:16) {
            Text(L10n.t("nm.smartTitle")).font(.title2.bold())
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    SettingsGroup {
                        NativeRow(title:L10n.t("nm.service"),detail:service.host) {
                            LumaPicker(L10n.t("nm.service"),selection:$service,value:service.title) {
                                ForEach(ServiceCheck.allCases) { Text($0.title).tag($0) }
                            }.frame(width:260)
                        }
                        RowDivider()
                        NativeRow(title:L10n.t("nm.region"),detail:L10n.t("nm.regionHint")) {
                            TextField("US",text:$region).textFieldStyle(LumaTextFieldStyle()).frame(width:100)
                        }
                        RowDivider()
                        NativeRow(title:L10n.t("nm.node"),detail:choices.isEmpty ? nil : L10n.t("nm.eligible")+" · "+String(choices.count)) {
                            LumaPicker(L10n.t("nm.node"),selection:Binding(get:{ current },set:{ selected = $0; failure = "" }),value:current?.title ?? "—") {
                                if current == nil { Text("—").tag(Optional<ProbeTarget>.none).disabled(true) }
                                ForEach(choices) { Text($0.title).tag(Optional($0)) }
                            }.frame(width:260).disabled(choices.isEmpty)
                        }
                        RowDivider()
                        NativeRow(title:L10n.t("nm.fallback"),detail:automatic ? L10n.t("nm.failHint") : L10n.t("nm.pinned")) {
                            Toggle(L10n.t("nm.fallback"),isOn:$automatic).toggleStyle(.switch).labelsHidden().disabled(choices.count < 2)
                        }
                    }
                    if !ruleMode { Text(L10n.t("nm.ruleMode")).foregroundStyle(.orange) }
                    Text(L10n.t(choices.isEmpty ? "nm.emptyChoices" : "nm.scopeHost"))
                        .font(.system(size:12)).foregroundStyle(.secondary).help(L10n.t("nm.available"))
                    if automatic && choices.count > 1 {
                        Label(choices.filter { $0 != current }.prefix(3).map(\.title).joined(separator:" → "),systemImage:"arrow.triangle.branch")
                            .font(.system(size:12)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    SessionList(model:model)
                    SettingsGroup {
                        NativeRow(title:L10n.t("nm.lookup"),detail:exit.isEmpty ? L10n.t("nm.ipHint") : exit) {
                            if querying { ProgressView().controlSize(.small) }
                            Button(L10n.t("nm.query")) { lookup() }.disabled(querying || !store.coreReady)
                        }
                    }.textSelection(.enabled)
                    if selected != nil && current == nil { Text(L10n.t("nm.expiredExit")).foregroundStyle(.orange) }
                    else if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
                }
            }
            HStack {
                Button(L10n.t("action.close")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.t("nm.applySession")) { apply(current) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!ruleMode || store.busy || !store.coreReady || current == nil || (automatic && choices.count < 2))
            }
        }.font(.system(size:13)).padding(24).frame(width:620,height:565)
            .task(id:expiration) {
                guard let expiration else { return }
                do { try await Task.sleep(for:.seconds(max(0,expiration.timeIntervalSinceNow))) }
                catch { return }
                now = Date()
            }
            .onChange(of:choices) { _,values in
                if values.count < 2 { automatic = false }
            }
            .onDisappear { lookupTask?.cancel() }
            .onChange(of:service) { reset() }.onChange(of:region) { reset() }
    }
    private func reset() { selected = nil; automatic = false; failure = "" }
    private func lookup() {
        querying = true
        let revision = store.coordinator.configurationRevision
        exit = ""
        lookupTask = Task {
            defer { querying = false }
            do {
                let info = try await ExitInfo.lookup(ProbeEndpoint(port:store.database.settings.mixedPort,api:store.api))
                guard revision == store.coordinator.configurationRevision else { exit = ""; return }
                exit = [info.ip,info.country,info.org].compactMap { $0 }.joined(separator:" · ")
            } catch { exit = L10n.t("status.failed") }
        }
    }
    private func apply(_ target: ProbeTarget?) {
        let available = eligible(at:Date())
        guard let profile = store.database.activeProfileID,let target,available.contains(target),
              !automatic || available.count > 1 else { failure = L10n.t("nm.available"); return }
        let rule = CustomRule(type:"DOMAIN",payload:service.host,target:target.name)
        let route = SessionRoute(profile:profile,rule:rule,service:service,region:regionCode.isEmpty ? nil : regionCode,
            candidates:[target]+available.filter { $0 != target }.prefix(3),
            selection:automatic ? StableExit(target.name) : nil)
        store.perform {
            do { try await model.install(route,on:store); dismiss() }
            catch { failure = Redactor.clean(error.localizedDescription) }
        }
    }
}
