import SwiftUI
import LumaRouteCore

struct SessionList: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var model: NetworkManager
    var body: some View {
        let routes = model.overrides.filter { $0.profile == store.database.activeProfileID }
        if !routes.isEmpty {
            SettingsGroup(title:L10n.t("nm.session")) {
                ForEach(routes) { route in
                    NativeRow(title:route.rule.payload,detail:route.rule.target,compact:true) {
                        if let until = route.until { Text(until,style:.time) }
                        else { StatusPill(text:L10n.t(route.selection == nil ? "nm.time-2" : "nm.auto")) }
                        Button(L10n.t("nm.end")) {
                            store.perform { try await model.replace(model.overrides.filter { $0.id != route.id },on:store) }
                        }.disabled(store.busy)
                    }
                }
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
    @State private var failure = ""
    private var eligible: [ProbeTarget] {
        checks.targets.compactMap { target -> (ProbeTarget,Int)? in
            guard target.provider == nil,let node = store.proxies[target.name],
                  target.chain || !node.isGroup,
                  let value = checks.results[CheckKey(target:target,service:service)],
                  value.verdict.status.countsAsAccessible,Date().timeIntervalSince(value.date) < 300,
                  region.isEmpty || value.verdict.region?.uppercased() == region.uppercased() else { return nil }
            return (target,value.milliseconds ?? Int.max)
        }.sorted { $0.1 < $1.1 }.map { $0.0 }
    }
    var body: some View {
        let choices = eligible
        let current = selected.flatMap { choices.contains($0) ? $0 : nil } ?? (selected == nil ? choices.first : nil)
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
                            LumaPicker(L10n.t("nm.node"),selection:$selected,value:current?.title ?? "—") {
                                ForEach(choices) { Text($0.title).tag(Optional($0)) }
                            }.frame(width:260).disabled(choices.isEmpty)
                        }
                        RowDivider()
                        NativeRow(title:L10n.t("nm.fallback"),detail:automatic ? L10n.t("nm.failHint") : L10n.t("nm.pinned")) {
                            Toggle("",isOn:$automatic).toggleStyle(.switch).labelsHidden().disabled(choices.count < 2)
                        }
                    }
                    Text(L10n.t(choices.isEmpty ? "nm.emptyChoices" : "nm.scopeHost"))
                        .font(.system(size:12)).foregroundStyle(.secondary).help(L10n.t("nm.available"))
                    if automatic && choices.count > 1 { Text(choices.filter { $0 != current }.prefix(3).map(\.title).joined(separator:" → ")) }
                    SessionList(model:model)
                    SettingsGroup {
                        NativeRow(title:L10n.t("nm.lookup"),detail:exit.isEmpty ? L10n.t("nm.ipHint") : exit) {
                            Button(L10n.t("nm.query")) { lookup() }.disabled(querying || !store.coreReady)
                        }
                    }.textSelection(.enabled)
                    if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
                }
            }
            HStack {
                Button(L10n.t("action.close")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.t("nm.applySession")) { apply(current) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(store.busy || !store.coreReady || current == nil || (automatic && choices.count < 2))
            }
        }.font(.system(size:13)).padding(24).frame(width:620,height:565)
            .onChange(of:service) { reset() }.onChange(of:region) { reset() }
    }
    private func reset() { selected = nil; automatic = false; failure = "" }
    private func lookup() {
        querying = true
        let revision = store.coordinator.configurationRevision
        Task {
            defer { querying = false }
            do {
                let info = try await ExitInfo.lookup(ProbeEndpoint(port:store.database.settings.mixedPort,api:store.api))
                guard revision == store.coordinator.configurationRevision else { exit = ""; return }
                exit = [info.ip,info.country,info.org].compactMap { $0 }.joined(separator:" · ")
            } catch { exit = L10n.t("status.failed") }
        }
    }
    private func apply(_ target: ProbeTarget?) {
        let available = eligible
        guard let profile = store.database.activeProfileID,let target,available.contains(target),
              !automatic || available.count > 1 else { failure = L10n.t("nm.available"); return }
        let rule = CustomRule(type:"DOMAIN",payload:service.host,target:target.name)
        let route = SessionRoute(profile:profile,rule:rule,service:service,region:region.isEmpty ? nil : region.uppercased(),
            candidates:[target]+available.filter { $0 != target }.prefix(3),
            selection:automatic ? StableExit(target.name) : nil)
        store.perform {
            do { try await model.install(route,on:store); dismiss() }
            catch { failure = Redactor.clean(error.localizedDescription) }
        }
    }
}
