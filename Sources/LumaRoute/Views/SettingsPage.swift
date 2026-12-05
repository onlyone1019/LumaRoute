import SwiftUI
import UniformTypeIdentifiers
import LumaRouteCore

struct SettingsPage:View {
    @EnvironmentObject var store:AppStore
    @State private var draft=NetworkSettings()
    @State private var lastSynced=NetworkSettings()
    @State private var restoring=false
    @State private var confirmingReset=false
    @State private var missingLinksAfterRestore:[String]=[]
    @State private var initialized=false

    private func mergedSettings() -> NetworkSettings {
        var next = store.database.settings
        next.testURL = draft.testURL
        next.mixedPort = draft.mixedPort
        next.controllerPort = draft.controllerPort
        next.bypass = draft.bypass
        next.allowLAN = draft.allowLAN
        next.lanUsername = draft.lanUsername
        next.lanPassword = draft.lanPassword
        next.stack = draft.stack
        next.autoRoute = draft.autoRoute
        next.autoDetectInterface = draft.autoDetectInterface
        next.excludeLAN = draft.excludeLAN
        next.mtu = draft.mtu
        next.ipv6 = draft.ipv6
        next.dnsHijack = draft.dnsHijack
        next.fakeIP = draft.fakeIP
        return next
    }

    private var hasPendingChanges: Bool {
        deferredChanged(from: store.database.settings, to: draft)
    }

    private func deferredChanged(from old: NetworkSettings, to new: NetworkSettings) -> Bool {
        var a = old, b = new
        a.autoLaunch = b.autoLaunch
        a.connectOnLaunch = b.connectOnLaunch
        a.appearance = b.appearance
        a.testConcurrency = b.testConcurrency
        a.systemProxy = b.systemProxy
        a.tun = b.tun
        a.mode = b.mode
        return a != b
    }

    private func applyImmediate(_ label: String, _ mutate: @escaping (inout NetworkSettings) -> Void) {
        store.perform(label) {
            var updated = store.database.settings
            mutate(&updated)
            try await store.saveSettings(updated)
        }
    }

    var body:some View {
        let pending = hasPendingChanges
        VStack(spacing:16) {
            PageHeader(title:"设置") {
                Picker("设置分类",selection:$store.settingsTab) { Text("通用").tag("通用"); Text("网络").tag("网络"); Text("更新与备份").tag("更新与备份") }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            ScrollView {
                Group {
                    if store.settingsTab=="网络" { SettingsNetworkTab(draft:$draft) }
                    else if store.settingsTab=="通用" { SettingsGeneralTab(live:store.database.settings,busy:store.busy,draft:$draft,applyImmediate:applyImmediate) }
                    else { SettingsMaintenanceTab(restoring:$restoring) }
                }.padding(.bottom,8)
            }
            if store.settingsTab != "更新与备份" {
                HStack(spacing:8) {
                    Text(pending ? "有未应用的高级设置" : "设置已保存").font(.system(size:12)).foregroundStyle(pending ? .orange : .secondary)
                    Spacer()
                    Button("恢复默认设置") { confirmingReset = true }.disabled(store.busy)
                    Button("应用设置") {
                        let settings = mergedSettings()
                        store.perform("正在应用设置…") {
                            try await store.saveSettings(settings)
                            store.notice = "设置已应用"
                        }
                    }.buttonStyle(.borderedProminent).disabled(store.busy || !pending)
                }
            }
        }
        .onAppear {
            if !initialized {
                draft = store.database.settings
                lastSynced = store.database.settings
                initialized = true
            }
        }
        .onChange(of:store.database.settings) { _,settings in
            if deferredChanged(from:lastSynced,to:settings) {
                draft = settings
                lastSynced = settings
            }
        }
        .alert("恢复默认设置？",isPresented:$confirmingReset) {
            Button("取消",role:.cancel) {}
            Button("恢复默认",role:.destructive) {
                let defaults = NetworkSettings()
                store.perform("正在恢复默认设置…") {
                    try await store.saveSettings(defaults)
                    draft = defaults
                    lastSynced = defaults
                    store.notice = "已恢复默认设置"
                }
            }
        } message: {
            Text("将把外观、启动项、端口和网络参数恢复为默认值，并停止当前网络接管。已导入的订阅与规则不受影响。")
        }
        .fileImporter(isPresented:$restoring,allowedContentTypes:[.folder]) { result in
            if case .success(let url)=result { store.perform("正在恢复备份…") {
                let missing = try await store.restoreBackup(url)
                if !missing.isEmpty { missingLinksAfterRestore = missing }
            } } else if case .failure(let e)=result { store.report(e) }
        }
        .alert("备份已恢复，请补填订阅链接",isPresented:Binding(get:{!missingLinksAfterRestore.isEmpty},set:{ if !$0 { missingLinksAfterRestore = [] } })) {
            Button("稍后处理",role:.cancel) { missingLinksAfterRestore = [] }
            Button("前往订阅页") { missingLinksAfterRestore = []; store.page = .subscriptions }
        } message: {
            Text("出于安全考虑，备份不包含完整订阅链接。以下远程订阅当前可直接使用已保存的节点，但如需后续更新，请前往「订阅 → 更多 → 订阅设置」重新填写链接：\n\(missingLinksAfterRestore.joined(separator: "、"))")
        }
    }
}
