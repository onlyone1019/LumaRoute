import AppKit
import SwiftUI
import LumaRouteCore

struct SettingsGeneralTab:View {
    @EnvironmentObject var store: AppStore
    let live:NetworkSettings
    let busy:Bool
    @Binding var draft:NetworkSettings
    let applyImmediate:(String, @escaping (inout NetworkSettings) -> Void) -> Void
    let onRelaunch: () -> Void
    @State private var selectedLanguage: AppLanguage = AppLanguage.currentPreference()
    @State private var showRestartAlert = false
    var body:some View {
        VStack(spacing:18) {
            SettingsGroup(title:L10n.t("settings.general.startup_appearance")) {
                NativeRow(title:L10n.t("settings.general.launch_at_login")) {
                    Toggle(L10n.t("settings.general.launch_at_login"),isOn:Binding(get:{live.autoLaunch},set:{ value in applyImmediate(L10n.t("busy.saving_startup")) { $0.autoLaunch = value } }))
                        .labelsHidden().toggleStyle(.switch).disabled(busy)
                }
                RowDivider()
                NativeRow(title:L10n.t("settings.general.connect_on_launch"),detail:L10n.t("settings.general.connect_on_launch.detail")) {
                    Toggle(L10n.t("settings.general.connect_on_launch"),isOn:Binding(get:{live.connectOnLaunch},set:{ value in applyImmediate(L10n.t("busy.saving_startup")) { $0.connectOnLaunch = value } }))
                        .labelsHidden().toggleStyle(.switch).disabled(busy)
                }
                RowDivider()
                ShortcutSetting(model:store.management)
                RowDivider()
                NativeRow(title:L10n.t("settings.general.appearance")) {
                    LumaPicker(L10n.t("settings.general.appearance"),selection:Binding(get:{live.appearance},set:{ value in applyImmediate(L10n.t("busy.switching_appearance")) { $0.appearance = value } }),value:["system":L10n.t("settings.language.system"),"light":L10n.t("settings.appearance.light"),"dark":L10n.t("settings.appearance.dark")][live.appearance] ?? live.appearance) {
                        Text(L10n.t("settings.language.system")).tag("system"); Text(L10n.t("settings.appearance.light")).tag("light"); Text(L10n.t("settings.appearance.dark")).tag("dark")
                    }.frame(width:160).disabled(busy)
                }
                RowDivider()
                NativeRow(title: L10n.t("settings.language.title")) {
                    LumaPicker(
                        L10n.t("settings.language.title"),
                        selection: Binding(
                            get: { selectedLanguage },
                            set: { value in
                                guard value != selectedLanguage else { return }
                                selectedLanguage = value
                                AppLanguage.setPreference(value)
                                showRestartAlert = true
                            }
                        ),
                        value: selectedLanguage.displayName
                    ) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }.frame(width:160).disabled(busy)
                }
                RowDivider()
                NativeRow(title:L10n.t("settings.general.test_concurrency")) {
                    Stepper("\(live.testConcurrency)",value:Binding(get:{live.testConcurrency},set:{ value in applyImmediate(L10n.t("busy.saving_concurrency")) { $0.testConcurrency = value } }),in:1...16)
                        .fixedSize().disabled(busy)
                }
            }
            SettingsGroup(title:L10n.t("nm.stats")) {
                UsageSettings(model:store.management)
            }
            SettingsGroup(title:L10n.t("settings.general.testing_ports")) {
                NativeRow(title:L10n.t("settings.general.test_url")) { TextField(L10n.t("settings.general.test_url.placeholder"),text:$draft.testURL).textFieldStyle(LumaTextFieldStyle()).frame(width:340) }
                RowDivider()
                NativeRow(title:L10n.t("settings.general.proxy_port")) { TextField("",value:$draft.mixedPort,format:.number.grouping(.never)).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel(L10n.t("settings.general.proxy_port")).frame(width:90) }
                RowDivider()
                NativeRow(title:L10n.t("settings.general.controller_port")) { TextField("",value:$draft.controllerPort,format:.number.grouping(.never)).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel(L10n.t("settings.general.controller_port")).frame(width:90) }
            }
            Text(L10n.t("settings.general.shortcut_hint")).font(.system(size:12)).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).padding(.leading,6)
        }
        .alert(L10n.t("settings.language.restart_title"), isPresented: $showRestartAlert) {
            Button(L10n.t("settings.language.later"), role: .cancel) {}
            Button(L10n.t("settings.language.relaunch_now")) { onRelaunch() }
        } message: {
            Text(L10n.t("settings.language.restart_hint"))
        }
    }
}

struct SettingsNetworkTab:View {
    @EnvironmentObject var store:AppStore
    @Binding var draft:NetworkSettings
    @State private var showAdvanced = false
    @State private var lanAddresses: [String] = []
    @State private var localHostname: String?
    @State private var useLocalDomain = true
    @State private var shareFormat: LANShareLinkFormat = .shadowrocket
    @State private var showingShareQR = false
    @State private var showLANPassword = false
    @State private var confirmingUninstallService = false
    private var live: NetworkSettings { store.database.settings }
    private var activeShareHost: String? {
        if useLocalDomain { return localHostname ?? lanAddresses.first }
        return lanAddresses.first ?? localHostname
    }
    private var hasValidLANPort: Bool { (1...65535).contains(draft.mixedPort) }
    private var canShareLAN: Bool {
        activeShareHost != nil
            && hasValidLANPort
            && !draft.lanUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.lanPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var lanSettingsNeedApply: Bool {
        draft.allowLAN != live.allowLAN
            || draft.lanUsername != live.lanUsername
            || draft.lanPassword != live.lanPassword
            || draft.mixedPort != live.mixedPort
    }
    private func refreshLANEndpoints() {
        lanAddresses = LocalNetworkAddress.lanIPv4Addresses()
        localHostname = LocalNetworkAddress.localHostname()
    }
    private func copyShareLink(_ format: LANShareLinkFormat) {
        guard let host = activeShareHost,
              let link = LocalNetworkAddress.shareLink(
                format: format,
                host: host,
                port: draft.mixedPort,
                username: draft.lanUsername,
                password: draft.lanPassword,
                remarks: "LumaRoute"
              ) else {
            store.notice = L10n.f("settings.lan.link_unsupported", format.shortLabel)
            return
        }
        copyText(link, notice: L10n.f("settings.lan.link_copied", format.shortLabel, host, draft.mixedPort))
    }
    var body:some View {
        VStack(spacing:18) {
            SettingsGroup(title:L10n.t("settings.network.takeover")) {
                NativeRow(title:L10n.t("settings.network.enable_system_proxy"),detail:L10n.t("settings.network.enable_system_proxy.detail"),compact:true) {
                    Toggle(L10n.t("overview.system_proxy"),isOn:Binding(get:{live.systemProxy},set:{ store.setNetwork(systemProxy:$0) }))
                        .labelsHidden().toggleStyle(.switch).disabled(store.busy)
                }
                RowDivider()
                NativeRow(title:L10n.t("settings.network.enable_tun"),detail:L10n.t("settings.network.enable_tun.detail"),compact:true) {
                    Toggle(L10n.t("settings.network.enable_tun"),isOn:Binding(get:{live.tun},set:{ store.setNetwork(tun:$0) }))
                        .labelsHidden().toggleStyle(.switch).disabled(store.busy)
                }
                RowDivider()
                NativeRow(title:L10n.t("overview.background_service"),detail:L10n.t("settings.network.service_detail"),compact:true) {
                    StatusDot(active:store.serviceRunning)
                    Text(store.serviceInstalling ? L10n.t("settings.network.service_preparing") : store.serviceRunning ? L10n.t("settings.network.service_running") : store.serviceLabel).foregroundStyle(.secondary)
                    if store.serviceSetup != .ready {
                        Button(store.serviceSetupButton) { store.installService(networkReady:true) }.disabled(store.busy || store.serviceInstalling)
                    }
                    LumaActionMenu(title:L10n.t("settings.network.manage_service")) {
                        Button(L10n.t("settings.network.resync_service")) { store.installService(networkReady:true) }.disabled(store.serviceInstalling)
                        Button(L10n.t("settings.network.verify_service")) { store.installService() }.disabled(store.serviceInstalling)
                        if store.helper.supportsPrivilegedService && store.helper.localInstallation == nil {
                            Button(L10n.t("settings.network.open_approval")) { store.helper.openApproval() }
                        }
                        Button(L10n.t("settings.network.uninstall_service"),role:.destructive) { confirmingUninstallService = true }.disabled(store.busy || store.serviceInstalling)
                    }
                }
            }
            SettingsGroup(title:L10n.t("settings.lan.title")) {
                NativeRow(title:L10n.t("settings.lan.allow"),detail:L10n.t("settings.lan.allow.detail"),compact:true) {
                    Toggle(L10n.t("settings.lan.allow"),isOn:Binding(get:{draft.allowLAN},set:{ enabled in
                        draft.allowLAN = enabled
                        if enabled && draft.lanPassword.isEmpty { draft.lanPassword = NetworkSettings.makeLANPassword() }
                        if enabled { refreshLANEndpoints() }
                    })).labelsHidden().toggleStyle(.switch)
                }
                if draft.allowLAN {
                    RowDivider()
                    NativeRow(
                        title:L10n.t("settings.lan.connection"),
                        detail:activeShareHost.map { "\($0):\(draft.mixedPort)" } ?? L10n.t("settings.lan.no_address"),
                        compact:true
                    ) {
                        LumaActionMenu(title:L10n.t("settings.lan.copy_link")) {
                            Button(LANShareLinkFormat.shadowrocket.shortLabel) { copyShareLink(.shadowrocket) }.disabled(!canShareLAN)
                            Button(LANShareLinkFormat.socks5.shortLabel) { copyShareLink(.socks5) }.disabled(!canShareLAN)
                            Button("Surge") { copyShareLink(.surge) }.disabled(!canShareLAN)
                            Button("HTTP") { copyShareLink(.http) }.disabled(!canShareLAN)
                            Divider()
                            if let host = activeShareHost, hasValidLANPort {
                                let endpoint = "\(host):\(draft.mixedPort)"
                                Button(L10n.t("settings.lan.copy_address")) { copyText(endpoint, notice: L10n.f("settings.lan.address_copied", endpoint)) }
                            }
                            Button(L10n.t("settings.lan.refresh_address")) { refreshLANEndpoints(); store.notice = L10n.t("settings.lan.address_refreshed") }
                        }
                        Button {
                            refreshLANEndpoints()
                            showingShareQR = true
                        } label: {
                            Label(L10n.t("settings.lan.qr_import"),systemImage:"qrcode")
                        }.disabled(!canShareLAN)
                    }
                    if lanSettingsNeedApply {
                        Text(L10n.t("settings.lan.apply_hint"))
                            .font(.system(size:11)).foregroundStyle(.orange)
                            .frame(maxWidth:.infinity,alignment:.leading).padding(.bottom,8)
                    }
                    RowDivider()
                    NativeRow(title:L10n.t("settings.lan.username"),compact:true) { TextField("",text:$draft.lanUsername).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel(L10n.t("settings.lan.username")).frame(width:200) }
                    RowDivider()
                    NativeRow(title:L10n.t("settings.lan.password"),compact:true) {
                        if showLANPassword {
                            Text(draft.lanPassword.isEmpty ? L10n.t("settings.lan.unset") : draft.lanPassword)
                                .font(.system(size:13,design:.monospaced)).textSelection(.enabled).foregroundStyle(.secondary)
                        } else {
                            Text(draft.lanPassword.isEmpty ? L10n.t("settings.lan.unset") : "••••••••••••")
                                .font(.system(size:13,design:.monospaced)).foregroundStyle(.secondary)
                        }
                        Button {
                            showLANPassword.toggle()
                        } label: {
                            Image(systemName: showLANPassword ? "eye.slash" : "eye")
                                .font(.system(size:13)).foregroundStyle(.secondary)
                                .frame(width:26,height:LumaControl.height).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(draft.lanPassword.isEmpty)
                            .help(showLANPassword ? L10n.t("settings.lan.hide_password") : L10n.t("settings.lan.show_password"))
                            .accessibilityLabel(showLANPassword ? L10n.t("settings.lan.hide_password") : L10n.t("settings.lan.show_password"))
                        Button(L10n.t("action.copy")) { copyText(draft.lanPassword, notice: L10n.t("settings.lan.password_copied")) }.disabled(draft.lanPassword.isEmpty)
                        Button(L10n.t("settings.lan.regenerate")) { draft.lanPassword = NetworkSettings.makeLANPassword() }
                    }
                }
            }
            Panel(padding:16) {
                DisclosureGroup(isExpanded:$showAdvanced) {
                    VStack(spacing:0) {
                        RowDivider().padding(.top,10)
                        VStack(alignment:.leading,spacing:8) {
                            Text(L10n.t("settings.advanced.bypass")).font(.system(size:14))
                            TextField("",text:Binding(get:{draft.bypass.joined(separator:", ")},set:{draft.bypass=$0.split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) }})).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel(L10n.t("settings.advanced.bypass"))
                        }.padding(.vertical,10).frame(maxWidth:.infinity,alignment:.leading)
                        RowDivider()
                        NativeRow(title:L10n.t("settings.advanced.tun_stack"),compact:true) { LumaPicker(L10n.t("settings.advanced.tun_stack"),selection:$draft.stack,value:["mixed":"Mixed","system":"System","gvisor":"gVisor","mips":"MIPS"][draft.stack] ?? draft.stack) { Text("Mixed").tag("mixed"); Text("System").tag("system"); Text("gVisor").tag("gvisor"); Text("MIPS").tag("mips") }.frame(width:150) }
                        RowDivider()
                        NativeRow(title:L10n.t("settings.advanced.auto_route"),compact:true) { Toggle(L10n.t("settings.advanced.auto_route"),isOn:$draft.autoRoute).labelsHidden().toggleStyle(.switch) }
                        RowDivider()
                        NativeRow(title:L10n.t("settings.advanced.auto_interface"),compact:true) { Toggle(L10n.t("settings.advanced.auto_interface"),isOn:$draft.autoDetectInterface).labelsHidden().toggleStyle(.switch) }
                        RowDivider()
                        NativeRow(title:L10n.t("settings.advanced.exclude_lan"),detail:L10n.t("settings.advanced.exclude_lan.detail"),compact:true) { Toggle(L10n.t("settings.advanced.exclude_lan"),isOn:$draft.excludeLAN).labelsHidden().toggleStyle(.switch) }
                        RowDivider()
                        NativeRow(title:"MTU",compact:true) { TextField("",value:$draft.mtu,format:.number.grouping(.never)).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("MTU").frame(width:90) }
                        RowDivider()
                        NativeRow(title:"IPv6",compact:true) { Toggle("IPv6",isOn:$draft.ipv6).labelsHidden().toggleStyle(.switch) }
                        RowDivider()
                        NativeRow(title:L10n.t("settings.advanced.dns_hijack"),compact:true) { Toggle(L10n.t("settings.advanced.dns_hijack"),isOn:$draft.dnsHijack).labelsHidden().toggleStyle(.switch) }
                        RowDivider()
                        NativeRow(title:L10n.t("settings.advanced.dns_mode"),compact:true) { LumaPicker(L10n.t("settings.advanced.dns_mode"),selection:$draft.fakeIP,value:draft.fakeIP ? "Fake-IP" : L10n.t("settings.advanced.real_ip")) { Text("Fake-IP").tag(true); Text(L10n.t("settings.advanced.real_ip")).tag(false) }.frame(width:150) }
                        RowDivider()
                        NativeRow(title:L10n.t("settings.advanced.system_dns"),detail:L10n.t("settings.advanced.system_dns.detail"),compact:true) { Text(store.database.settings.tun ? L10n.t("settings.advanced.dns_managed") : L10n.t("settings.advanced.dns_unmodified")).foregroundStyle(.secondary) }
                    }
                } label: {
                    VStack(alignment:.leading,spacing:2) {
                        Text(L10n.t("settings.advanced.title")).font(.system(size:14,weight:.medium))
                        Text(L10n.t("settings.advanced.subtitle")).font(.system(size:12)).foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing:8) {
                StatusDot(active:store.coreReady); Text(store.coreReady ? L10n.t("settings.network.core_healthy") : L10n.t("status.core_not_ready")).foregroundStyle(.secondary)
                Spacer(); Button(L10n.t("overview.recheck")) { Task { await store.recheck() } }
            }.font(.system(size:12)).padding(.horizontal,6)
        }
        .onAppear {
            if draft.allowLAN { refreshLANEndpoints() }
        }
        .sheet(isPresented:$showingShareQR) {
            LANShareSheet(
                localHostname: localHostname,
                lanIP: lanAddresses.first,
                port: draft.mixedPort,
                username: draft.lanUsername,
                password: draft.lanPassword,
                needsApply: lanSettingsNeedApply,
                useLocalDomain: $useLocalDomain,
                format: $shareFormat,
                onCopy: copyText
            )
        }
        .alert(L10n.t("settings.network.uninstall_confirm.title"), isPresented: $confirmingUninstallService) {
            Button(L10n.t("action.cancel"), role: .cancel) {}
            Button(L10n.t("settings.network.uninstall_service"), role: .destructive) { store.uninstallService() }
        } message: {
            Text(L10n.t("settings.network.uninstall_confirm.message"))
        }
    }
    private func copyText(_ text: String, notice: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        store.notice = notice
    }
}

struct SettingsMaintenanceTab:View {
    private enum PendingCoreAction { case update, rollback }
    @EnvironmentObject var store:AppStore
    let chooseBackup: () -> Void
    @State private var creatingBackup = false
    @State private var pendingCoreAction: PendingCoreAction?
    var body:some View {
        VStack(spacing:18) {
            SettingsGroup(title:L10n.t("settings.maintenance.version_group")) {
                NativeRow(title:"LumaRoute",detail:store.applicationVersion?.label ?? L10n.t("settings.maintenance.dev_build")) {
                    Button(store.checkingAppUpdate ? L10n.t("settings.maintenance.updating") : L10n.t("settings.maintenance.check_updates")) { Task { await store.checkAppUpdate() } }.disabled(store.checkingAppUpdate)
                }
                if let message = store.appUpdateMessage {
                    RowDivider()
                    NativeRow(title:L10n.t("log.source.app_update"),detail:message) { EmptyView() }
                }
                RowDivider()
                NativeRow(title:"Mihomo",detail:store.coreVersion) {
                    Button(L10n.t("settings.maintenance.check_updates")) { store.perform(L10n.t("busy.checking_core")) { try await store.checkCoreUpdate() } }.disabled(store.busy)
                }
                if let release = store.availableCore {
                    RowDivider()
                    NativeRow(title:L10n.t("settings.maintenance.latest_stable"),detail:release.version) {
                        Button(L10n.t("settings.maintenance.download_switch")) {
                            if store.connected { pendingCoreAction = .update }
                            else { store.perform(L10n.t("busy.updating_core")) { try await store.updateCore() } }
                        }.disabled(store.busy || release.version == store.coreVersion)
                    }
                }
                RowDivider()
                NativeRow(title:L10n.t("settings.maintenance.rollback_core"),detail:L10n.t("settings.maintenance.rollback_core.detail")) {
                    Button(L10n.t("settings.maintenance.rollback_prev")) {
                        if store.connected { pendingCoreAction = .rollback }
                        else { store.perform(L10n.t("busy.rolling_back_core")) { try await store.rollbackCore() } }
                    }.disabled(store.busy || !store.canRollbackCore)
                }
                RowDivider()
                NativeRow(title:L10n.t("settings.maintenance.geodata"),detail:L10n.t("settings.maintenance.geodata.detail")) {
                    Button(L10n.t("settings.maintenance.rollback")) { store.perform(L10n.t("busy.rolling_back_geo")) { try await store.updateGeoData(rollback:true) } }.disabled(store.busy || !store.coreReady || !store.canRollbackGeo)
                    Button(L10n.t("settings.maintenance.update")) { store.perform(L10n.t("busy.updating_geo")) { try await store.updateGeoData() } }.disabled(store.busy || !store.coreReady)
                }
            }
            SettingsGroup(title:L10n.t("settings.maintenance.backup_group")) {
                NativeRow(title:L10n.t("settings.maintenance.backup_restore"),detail:L10n.t("settings.maintenance.backup_restore.detail")) {
                    Button(L10n.t("settings.maintenance.create_backup")) { creatingBackup = true }.disabled(store.busy || !store.initialized)
                    Button(L10n.t("settings.maintenance.restore_backup")) { chooseBackup() }.disabled(store.busy || !store.initialized)
                }
            }
        }
        .sheet(isPresented:$creatingBackup) {
            BackupPasswordSheet(restoring:false) { password in
                DispatchQueue.main.async { chooseBackupFolder(password) }
            }
        }
        .alert(pendingCoreAction == .rollback ? L10n.t("settings.maintenance.core_rollback_alert") : L10n.t("settings.maintenance.core_update_alert"),
               isPresented:Binding(get:{pendingCoreAction != nil},set:{ if !$0 { pendingCoreAction = nil } })) {
            Button(L10n.t("action.cancel"),role:.cancel) { pendingCoreAction = nil }
            Button(L10n.t("action.resume")) {
                guard let action = pendingCoreAction else { return }
                pendingCoreAction = nil
                if action == .update {
                    store.perform(L10n.t("busy.updating_core_resume")) { try await store.updateCore() }
                } else {
                    store.perform(L10n.t("busy.rolling_back_core_resume")) { try await store.rollbackCore() }
                }
            }
        } message: {
            Text(L10n.t("settings.maintenance.core_switch_message"))
        }
    }
    private func chooseBackupFolder(_ password: String?) {
        let panel = NSOpenPanel()
        panel.title = L10n.t("settings.maintenance.backup_panel_title")
        panel.prompt = L10n.t("settings.maintenance.backup_panel_prompt")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        store.perform(L10n.t("busy.creating_backup")) { try await store.backup(to:folder,password:password) }
    }
}
