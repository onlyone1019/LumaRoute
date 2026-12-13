import SwiftUI
import UniformTypeIdentifiers
import LumaRouteCore

struct SettingsPage:View {
    @EnvironmentObject var store:AppStore
    @State private var draft=NetworkSettings()
    @State private var lastSynced=NetworkSettings()
    private struct Archive: Identifiable { let id: URL }
    @State private var archive: Archive?

    private func chooseBackup() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("settings.maintenance.restore_backup")
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.folder,UTType(filenameExtension:EncryptedBackup.fileExtension) ?? .data]
        guard panel.runModal() == .OK,let url = panel.url else { return }
        if url.hasDirectoryPath { restore(url) }
        else { archive = Archive(id:url) }
    }

    private func restore(_ url: URL,password: String? = nil) {
        store.perform(L10n.t("busy.restoring_backup")) {
            let missing = try await store.restoreBackup(url,password:password)
            if !missing.isEmpty { missingLinksAfterRestore = missing }
        }
    }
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
            PageHeader(title:L10n.t("nav.settings")) {
                LumaSegmentedControl(L10n.t("settings.category"),selection:$store.settingsTab,options:[
                    .init(L10n.t("settings.tab.general"),value:"通用"),
                    .init(L10n.t("settings.tab.network"),value:"网络"),
                    .init(L10n.t("settings.tab.maintenance"),value:"更新与备份")
                ])
            }
            ScrollView {
                Group {
                    if store.settingsTab=="网络" { SettingsNetworkTab(draft:$draft) }
                    else if store.settingsTab=="通用" { SettingsGeneralTab(live:store.database.settings,busy:store.busy,draft:$draft,applyImmediate:applyImmediate,onRelaunch:{ store.relaunchApp?() }) }
                    else { SettingsMaintenanceTab(chooseBackup:chooseBackup) }
                }.padding(.bottom,8)
            }
            if store.settingsTab != "更新与备份" {
                HStack(spacing:8) {
                    Text(pending ? L10n.t("settings.pending_changes") : L10n.t("settings.saved")).font(.system(size:12)).foregroundStyle(pending ? .orange : .secondary)
                    Spacer()
                    Button(L10n.t("settings.reset_defaults")) { confirmingReset = true }.disabled(store.busy)
                    Button(L10n.t("settings.apply_settings")) {
                        let settings = mergedSettings()
                        store.perform(L10n.t("busy.applying_settings")) {
                            try await store.saveSettings(settings)
                            store.notice = L10n.t("settings.applied_notice")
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
        .alert(L10n.t("settings.reset_confirm.title"),isPresented:$confirmingReset) {
            Button(L10n.t("action.cancel"),role:.cancel) {}
            Button(L10n.t("settings.reset_confirm.action"),role:.destructive) {
                let defaults = NetworkSettings()
                store.perform(L10n.t("busy.resetting_settings")) {
                    try await store.saveSettings(defaults)
                    draft = defaults
                    lastSynced = defaults
                    store.notice = L10n.t("settings.reset_done_notice")
                }
            }
        } message: {
            Text(L10n.t("settings.reset_confirm.message"))
        }
        .sheet(item:$archive) { selected in
            BackupPasswordSheet(restoring:true) { password in restore(selected.id,password:password) }
        }
        .alert(L10n.t("settings.restore_missing_links.title"),isPresented:Binding(get:{!missingLinksAfterRestore.isEmpty},set:{ if !$0 { missingLinksAfterRestore = [] } })) {
            Button(L10n.t("settings.language.later"),role:.cancel) { missingLinksAfterRestore = [] }
            Button(L10n.t("overview.go_subscriptions")) { missingLinksAfterRestore = []; store.page = .subscriptions }
        } message: {
            Text(L10n.f("settings.restore_missing_links.message", missingLinksAfterRestore.joined(separator: ", ")))
        }
    }
}
