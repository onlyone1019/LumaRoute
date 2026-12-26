import SwiftUI
import LumaRouteCore

private func routeLabel(_ target: String) -> String {
    switch target {
    case "DIRECT": return L10n.t("policy.direct")
    case "REJECT": return L10n.t("policy.reject")
    default: return L10n.displayGroupName(target)
    }
}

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
                    NativeRow(title:route.rule.payload,detail:routeLabel(route.rule.target),compact:true) {
                        if route.expired { StatusPill(text:L10n.t("nm.expiring"),color:.orange) }
                        else if let until = route.until { Text(until,style:.time) }
                        else { StatusPill(text:L10n.t("nm.time-2")) }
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
                Text(verbatim:route.rule.payload+" → "+routeLabel(route.rule.target)+"\n"+L10n.t("nm.endDetail"))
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
        let address = RouteAnalysis.destinationHost(host)
        let matches = rules.map { RouteAnalysis.match($0,host:address ?? "",process:process) }
        let testing = address.map { !$0.isEmpty || !process.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty } ?? false
        let first = matches.firstIndex(of:.yes)
        let uncertain = matches.prefix(first ?? matches.count).contains(.unknown)
        VStack(alignment:.leading,spacing:16) {
            Text(L10n.t("nm.simulation")).font(.title2.bold()).help(L10n.t("nm.scope"))
            SettingsGroup {
                NativeRow(title:L10n.t("nm.host")) { TextField("example.com",text:$host).frame(width:320) }
                RowDivider()
                NativeRow(title:L10n.t("nm.app")) { TextField("Codex",text:$process).frame(width:320) }
            }.textFieldStyle(LumaTextFieldStyle())
            if draft != store.currentCustomRules {
                Toggle(L10n.t("nm.draft"),isOn:$preview).toggleStyle(.checkbox)
            }
            if address == nil {
                Text(L10n.t("nm.invalidHost")).foregroundStyle(.orange)
            } else if testing {
                if let first {
                    Text(L10n.t(uncertain ? "nm.possible" : "nm.match")+" #"+String(first+1)+" · "+routeLabel(rules[first].target)).foregroundStyle(uncertain ? Color.orange : Color.accentColor)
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
                            Text(routeLabel(rule.target)).lineLimit(1).truncationMode(.middle).frame(width:145,alignment:.leading)
                        }.help(rule.yamlRule).opacity(rule.enabled ? 1 : 0.65)
                        RowDivider()
                    }
                }.padding(.top,12)
            }
            Button(L10n.t("action.close")) { dismiss() }.keyboardShortcut(.cancelAction)
        }.font(.system(size:13)).padding(24).frame(width:680,height:575)
    }
}
