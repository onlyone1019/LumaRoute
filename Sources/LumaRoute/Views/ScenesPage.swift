import SwiftUI
import LumaRouteCore

struct ScenesPage: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var model: NetworkManager
    @State private var editing: NetworkScene?
    @State private var deleting: NetworkScene?
    var body: some View {
        VStack(spacing:16) {
            PageHeader(title:L10n.t("nm.scenes"),subtitle:L10n.t("nm.sceneHint")) {
                Button(L10n.t("nm.capture")) {
                    guard let profile = store.activeProfile,let route = store.network.lastRouteSnapshot,
                          route.satisfied,let interface = route.primaryInterface else {
                        store.notice = L10n.t("nm.noRoute")
                        return
                    }
                    editing = NetworkScene(name:profile.name,interface:interface,gateways:route.gateways,profile:profile.id,
                        proxy:store.database.settings.systemProxy,tun:store.database.settings.tun)
                }.buttonStyle(.borderedProminent).disabled(store.busy || store.activeProfile == nil)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    ForEach(model.preferences.scenes) { scene in
                        let profile = store.database.profiles.first { $0.id == scene.profile }
                        SettingsGroup {
                            NativeRow(title:scene.name,detail:[profile?.name ?? "—",scene.interface,scene.gateways.joined(separator:", ")].joined(separator:" · ")) {
                                if scene.automatic { StatusPill(text:L10n.t("nm.auto")) }
                                Button(L10n.t("nm.apply")) { model.activate(scene,on:store) }.disabled(store.busy || profile == nil)
                                Menu {
                                    Button(L10n.t("nm.edit")) { editing = scene }
                                    Button(L10n.t("nm.remove"),role:.destructive) { deleting = scene }
                                } label: { Image(systemName:"ellipsis") }.menuStyle(.borderlessButton).fixedSize()
                            }
                        }
                    }
                    if model.preferences.scenes.isEmpty {
                        ContentUnavailableView(L10n.t("nm.empty"),systemImage:"rectangle.3.group",description:Text(L10n.t("nm.gatewayHint")))
                            .frame(minHeight:220)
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

private struct SceneEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @ObservedObject var model: NetworkManager
    @State var scene: NetworkScene
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(L10n.t("nm.scenes")).font(.title2.bold())
            let profile = store.database.profiles.first { $0.id == scene.profile }
            SettingsGroup {
                NativeRow(title:L10n.t("nm.name")) { TextField("",text:$scene.name).textFieldStyle(LumaTextFieldStyle()).frame(width:260) }
                RowDivider()
                NativeRow(title:L10n.t("nav.subscriptions")) {
                    LumaPicker(L10n.t("nav.subscriptions"),selection:$scene.profile,value:profile?.name ?? "—") {
                        ForEach(store.database.profiles) { Text($0.name).tag($0.id) }
                    }.frame(width:260)
                }
                RowDivider()
                NativeRow(title:L10n.t("nm.proxy")) { Toggle("",isOn:$scene.proxy).labelsHidden() }
                RowDivider()
                NativeRow(title:"TUN") { Toggle("",isOn:$scene.tun).labelsHidden() }
                RowDivider()
                NativeRow(title:L10n.t("nm.auto"),detail:scene.interface+" · "+scene.gateways.joined(separator:", ")) {
                    Toggle("",isOn:$scene.automatic).labelsHidden().disabled(scene.gateways.isEmpty)
                }
            }.toggleStyle(.switch)
            Text(L10n.t("nm.gatewayHint")).font(.system(size:12)).foregroundStyle(.secondary)
            HStack {
                Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.t("nm.save")) {
                    var list = model.preferences.scenes.filter { $0.id != scene.id }
                    list.append(scene)
                    model.preferences.scenes = list
                    dismiss()
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(profile == nil || scene.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width:540)
    }
}
