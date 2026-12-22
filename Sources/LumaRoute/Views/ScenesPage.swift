import SwiftUI
import LumaRouteCore

// Keep the exact NWPath gateway strings for matching existing scenes.
enum SceneNetworkLabel {
    static func address(_ endpoint: String) -> String {
        if endpoint.hasPrefix("["),let end = endpoint.firstIndex(of:"]") {
            return address(String(endpoint[..<end].dropFirst()))
        }
        if let scope = endpoint.firstIndex(of:"%"),endpoint.contains(":") {
            return String(endpoint[..<scope])
        }
        if endpoint.hasSuffix(":0"),endpoint.filter({ $0 == ":" }).count == 1 {
            return String(endpoint.dropLast(2))
        }
        return endpoint
    }

    static func detail(_ interface: String,_ gateways: [String]) -> String {
        var seen = Set<String>()
        let addresses = gateways.map(address).filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !addresses.isEmpty else { return interface }
        return interface+"  ·  "+L10n.t("nm.gateway")+" "+addresses.joined(separator:", ")
    }
}

struct ScenesPage: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var model: NetworkManager
    @State private var editing: NetworkScene?
    @State private var deleting: NetworkScene?
    private var route: NetworkRouteSnapshot? { model.currentRoute ?? store.network.lastRouteSnapshot }
    private func mode(_ proxy: Bool,_ tun: Bool) -> String {
        let names = [proxy ? L10n.t("nm.proxy") : nil,tun ? "TUN" : nil].compactMap { $0 }
        return names.isEmpty ? L10n.t("nm.off") : names.joined(separator:" + ")
    }
    private var canSave: Bool {
        !store.busy && store.activeProfile != nil && route?.satisfied == true && route?.primaryInterface != nil
    }
    private func capture() {
        guard canSave,let profile = store.activeProfile,let route,let interface = route.primaryInterface else { return }
        editing = NetworkScene(name:profile.name,interface:interface,gateways:route.gateways,profile:profile.id,
            proxy:store.database.settings.systemProxy,tun:store.database.settings.tun)
    }
    private var current: some View {
        let settings = store.database.settings
        let online = route?.satisfied == true && route?.primaryInterface != nil
        return Panel {
            HStack(spacing:14) {
                Image(systemName:route?.primaryKind == .wifi ? "wifi" : "network")
                    .font(.system(size:20)).foregroundStyle(LumaPalette.accent)
                    .frame(width:42,height:42).background(LumaPalette.accent.opacity(0.12),in:Circle())
                VStack(alignment:.leading,spacing:5) {
                    Text(L10n.t("nm.current")).font(.system(size:14,weight:.semibold))
                    Text(online ? SceneNetworkLabel.detail(route?.primaryInterface ?? "—",route?.gateways ?? []) : L10n.t("nm.noRoute"))
                        .font(.system(size:12)).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                VStack(alignment:.trailing,spacing:5) {
                    Text(store.activeProfile?.name ?? "—").font(.system(size:13,weight:.medium)).lineLimit(1)
                    Text(store.coreReady ? mode(settings.systemProxy,settings.tun) : L10n.t("status.not_running"))
                        .font(.system(size:12)).foregroundStyle(.secondary)
                }
            }
        }
    }
    var body: some View {
        let empty = model.preferences.scenes.isEmpty
        VStack(alignment:.leading,spacing:16) {
            PageHeader(title:AppPage.scenes.title) {
                if !empty {
                    Button(L10n.t("nm.capture"),action:capture).buttonStyle(.borderedProminent).disabled(!canSave)
                }
            }
            current
            if empty {
                EmptyMessage(icon:"rectangle.3.group",title:L10n.t("nm.empty"),
                             detail:store.activeProfile == nil ? L10n.t("nm.needProfile") : nil,
                             actionTitle:L10n.t("nm.capture"),action:capture)
                    .disabled(!canSave)
            } else {
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        Text(L10n.t("nm.saved")).font(.system(size:12,weight:.semibold)).foregroundStyle(.secondary).padding(.leading,6)
                        ForEach(model.preferences.scenes) { scene in
                            let profile = store.database.profiles.first { $0.id == scene.profile }
                            let matches = route.map(scene.matches) == true
                            let applied = store.coreReady && scene.profile == store.database.activeProfileID &&
                                scene.proxy == store.database.settings.systemProxy && scene.tun == store.database.settings.tun
                            SettingsGroup {
                                NativeRow(title:scene.name,detail:[profile?.name ?? "—",mode(scene.proxy,scene.tun),SceneNetworkLabel.detail(scene.interface,scene.gateways)].joined(separator:" · ")) {
                                    if matches {
                                        StatusPill(text:L10n.t(applied ? "nm.active" : "nm.matched"),color:applied ? .green : .secondary)
                                    }
                                    if scene.automatic { StatusPill(text:L10n.t("nm.auto")) }
                                    Button(L10n.t("nm.apply")) { model.activate(scene,on:store) }.disabled(store.busy || profile == nil || applied)
                                    Menu {
                                        Button(L10n.t("nm.edit")) { editing = scene }
                                        Button(L10n.t("nm.remove"),role:.destructive) { deleting = scene }
                                    } label: { Image(systemName:"ellipsis") }.menuStyle(.borderlessButton).fixedSize()
                                }
                            }
                        }
                    }
                }
            }
        }
        .sheet(item:$editing) { scene in SceneEditor(model:model,scene:scene) }
        .alert(L10n.t("nm.removeScene"),isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting = nil } }),presenting:deleting) { scene in
            Button(L10n.t("action.cancel"),role:.cancel) {}
            Button(L10n.t("nm.remove"),role:.destructive) { model.preferences.scenes.removeAll { $0.id == scene.id } }
        }
    }
}

struct SceneEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @ObservedObject var model: NetworkManager
    @State var scene: NetworkScene
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(L10n.t("nm.scenes")).font(.title2.bold())
            let profile = store.database.profiles.first { $0.id == scene.profile }
            SettingsGroup {
                NativeRow(title:L10n.t("nm.name")) { TextField(L10n.t("nm.name"),text:$scene.name).textFieldStyle(LumaTextFieldStyle()).frame(width:260) }
                RowDivider()
                NativeRow(title:L10n.t("nav.subscriptions")) {
                    LumaPicker(L10n.t("nav.subscriptions"),selection:$scene.profile,value:profile?.name ?? "—") {
                        ForEach(store.database.profiles) { Text($0.name).tag($0.id) }
                    }.frame(width:260)
                }
                RowDivider()
                NativeRow(title:L10n.t("nm.proxy")) { Toggle(L10n.t("nm.proxy"),isOn:$scene.proxy).labelsHidden() }
                RowDivider()
                NativeRow(title:"TUN") { Toggle("TUN",isOn:$scene.tun).labelsHidden() }
                RowDivider()
                NativeRow(title:L10n.t("nm.auto"),detail:SceneNetworkLabel.detail(scene.interface,scene.gateways)) {
                    Toggle(L10n.t("nm.auto"),isOn:$scene.automatic).labelsHidden().disabled(scene.gateways.isEmpty)
                }
            }.toggleStyle(.switch)
            Text(L10n.t("nm.gatewayHint")).font(.system(size:12)).foregroundStyle(.secondary)
            HStack {
                Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.t("nm.save")) {
                    var list = model.preferences.scenes
                    scene.name = scene.name.trimmingCharacters(in:.whitespacesAndNewlines)
                    if let index = list.firstIndex(where:{ $0.id == scene.id }) { list[index] = scene }
                    else { list.append(scene) }
                    model.preferences.scenes = list
                    dismiss()
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(profile == nil || scene.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width:540)
    }
}
