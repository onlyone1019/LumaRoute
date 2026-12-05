import AppKit
import SwiftUI
import LumaRouteCore

struct SettingsGeneralTab:View {
    @EnvironmentObject var store:AppStore
    @Binding var draft:NetworkSettings
    let applyImmediate:(String, @escaping (inout NetworkSettings) -> Void) -> Void
    private var live: NetworkSettings { store.database.settings }
    var body:some View {
        VStack(spacing:18) {
            SettingsGroup(title:"启动与外观") {
                NativeRow(title:"登录时启动") {
                    Toggle("登录时启动",isOn:Binding(get:{live.autoLaunch},set:{ value in applyImmediate("正在保存启动设置…") { $0.autoLaunch = value } }))
                        .labelsHidden().toggleStyle(.switch).disabled(store.busy)
                }
                RowDivider()
                NativeRow(title:"启动后连接",detail:"恢复上次网络开关") {
                    Toggle("启动后连接",isOn:Binding(get:{live.connectOnLaunch},set:{ value in applyImmediate("正在保存启动设置…") { $0.connectOnLaunch = value } }))
                        .labelsHidden().toggleStyle(.switch).disabled(store.busy)
                }
                RowDivider()
                NativeRow(title:"外观") {
                    LumaPicker("外观",selection:Binding(get:{live.appearance},set:{ value in applyImmediate("正在切换外观…") { $0.appearance = value } }),value:["system":"跟随系统","light":"浅色","dark":"深色"][live.appearance] ?? live.appearance) {
                        Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark")
                    }.frame(width:160).disabled(store.busy)
                }
                RowDivider()
                NativeRow(title:"测试并发数") {
                    Stepper("\(live.testConcurrency)",value:Binding(get:{live.testConcurrency},set:{ value in applyImmediate("正在保存测速并发…") { $0.testConcurrency = value } }),in:1...16)
                        .fixedSize().disabled(store.busy)
                }
            }
            SettingsGroup(title:"测速与端口") {
                NativeRow(title:"测试目标") { TextField("测试 URL",text:$draft.testURL).textFieldStyle(LumaTextFieldStyle()).frame(width:340) }
                RowDivider()
                NativeRow(title:"代理端口") { TextField("",value:$draft.mixedPort,format:.number.grouping(.never)).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("代理端口").frame(width:90) }
                RowDivider()
                NativeRow(title:"控制端口") { TextField("",value:$draft.controllerPort,format:.number.grouping(.never)).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("控制端口").frame(width:90) }
            }
            Text("连接快捷键：⌘⇧P · 关闭窗口后应用继续在菜单栏运行").font(.system(size:12)).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).padding(.leading,6)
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
            store.notice = "当前地址、端口或凭据格式不支持生成\(format.shortLabel)链接"
            return
        }
        copyText(link, notice: "已复制\(format.shortLabel)节点链接（\(host):\(draft.mixedPort)）")
    }
    var body:some View {
        VStack(spacing:18) {
            SettingsGroup(title:"网络接管") {
                NativeRow(title:"启用系统代理",detail:"接管遵循系统代理的应用",compact:true) {
                    Toggle("系统代理",isOn:Binding(get:{live.systemProxy},set:{ store.setNetwork(systemProxy:$0) }))
                        .labelsHidden().toggleStyle(.switch).disabled(store.busy)
                }
                RowDivider()
                NativeRow(title:"启用 TUN 模式",detail:"接管未使用系统代理的流量",compact:true) {
                    Toggle("启用 TUN",isOn:Binding(get:{live.tun},set:{ store.setNetwork(tun:$0) }))
                        .labelsHidden().toggleStyle(.switch).disabled(store.busy)
                }
                RowDivider()
                NativeRow(title:"后台服务",detail:"首次启用需管理员授权",compact:true) {
                    StatusDot(active:store.serviceRunning)
                    Text(store.serviceInstalling ? "正在准备…":store.serviceRunning ? "已授权 · 运行中":store.serviceLabel).foregroundStyle(.secondary)
                    if store.serviceSetup != .ready {
                        Button(store.serviceSetupButton) { store.installService(networkReady:true) }.disabled(store.busy || store.serviceInstalling)
                    }
                    LumaActionMenu(title:"管理服务") {
                        Button("重新同步服务") { store.installService(networkReady:true) }.disabled(store.serviceInstalling)
                        Button("仅验证服务启动") { store.installService() }.disabled(store.serviceInstalling)
                        if store.helper.supportsPrivilegedService && store.helper.localInstallation == nil {
                            Button("打开授权设置") { store.helper.openApproval() }
                        }
                        Button("卸载服务",role:.destructive) { confirmingUninstallService = true }.disabled(store.busy || store.serviceInstalling)
                    }
                }
            }
            SettingsGroup(title:"局域网共享") {
                NativeRow(title:"允许局域网设备使用",detail:"供同一 Wi-Fi 下的手机或平板使用",compact:true) {
                    Toggle("允许局域网设备使用",isOn:Binding(get:{draft.allowLAN},set:{ enabled in
                        draft.allowLAN = enabled
                        if enabled && draft.lanPassword.isEmpty { draft.lanPassword = NetworkSettings.makeLANPassword() }
                        if enabled { refreshLANEndpoints() }
                    })).labelsHidden().toggleStyle(.switch)
                }
                if draft.allowLAN {
                    RowDivider()
                    NativeRow(
                        title:"连接方式",
                        detail:activeShareHost.map { "\($0):\(draft.mixedPort)" } ?? "未检测到局域网地址",
                        compact:true
                    ) {
                        LumaActionMenu(title:"复制链接") {
                            Button("小火箭") { copyShareLink(.shadowrocket) }.disabled(!canShareLAN)
                            Button("通用 SOCKS5") { copyShareLink(.socks5) }.disabled(!canShareLAN)
                            Button("Surge") { copyShareLink(.surge) }.disabled(!canShareLAN)
                            Button("HTTP") { copyShareLink(.http) }.disabled(!canShareLAN)
                            Divider()
                            if let host = activeShareHost, hasValidLANPort {
                                let endpoint = "\(host):\(draft.mixedPort)"
                                Button("复制地址") { copyText(endpoint, notice: "已复制地址：\(endpoint)") }
                            }
                            Button("刷新地址") { refreshLANEndpoints(); store.notice = "已刷新局域网地址" }
                        }
                        Button {
                            refreshLANEndpoints()
                            showingShareQR = true
                        } label: {
                            Label("扫码导入",systemImage:"qrcode")
                        }.disabled(!canShareLAN)
                    }
                    if lanSettingsNeedApply {
                        Text("修改后请点击底部「应用设置」生效")
                            .font(.system(size:11)).foregroundStyle(.orange)
                            .frame(maxWidth:.infinity,alignment:.leading).padding(.bottom,8)
                    }
                    RowDivider()
                    NativeRow(title:"用户名",compact:true) { TextField("",text:$draft.lanUsername).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("局域网用户名").frame(width:200) }
                    RowDivider()
                    NativeRow(title:"密码",compact:true) {
                        if showLANPassword {
                            Text(draft.lanPassword.isEmpty ? "未设置" : draft.lanPassword)
                                .font(.system(size:13,design:.monospaced)).textSelection(.enabled).foregroundStyle(.secondary)
                        } else {
                            Text(draft.lanPassword.isEmpty ? "未设置" : "••••••••••••")
                                .font(.system(size:13,design:.monospaced)).foregroundStyle(.secondary)
                        }
                        Button {
                            showLANPassword.toggle()
                        } label: {
                            Image(systemName: showLANPassword ? "eye.slash" : "eye")
                                .font(.system(size:13)).foregroundStyle(.secondary)
                                .frame(width:26,height:LumaControl.height).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(draft.lanPassword.isEmpty)
                            .help(showLANPassword ? "隐藏密码" : "显示密码")
                            .accessibilityLabel(showLANPassword ? "隐藏局域网密码" : "显示局域网密码")
                        Button("复制") { copyText(draft.lanPassword, notice: "已复制局域网密码") }.disabled(draft.lanPassword.isEmpty)
                        Button("重新生成") { draft.lanPassword = NetworkSettings.makeLANPassword() }
                    }
                }
            }
            Panel(padding:16) {
                DisclosureGroup(isExpanded:$showAdvanced) {
                    VStack(spacing:0) {
                        RowDivider().padding(.top,10)
                        VStack(alignment:.leading,spacing:8) {
                            Text("系统代理绕过地址").font(.system(size:14))
                            TextField("",text:Binding(get:{draft.bypass.joined(separator:", ")},set:{draft.bypass=$0.split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) }})).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("绕过地址")
                        }.padding(.vertical,10).frame(maxWidth:.infinity,alignment:.leading)
                        RowDivider()
                        NativeRow(title:"TUN 协议栈",compact:true) { LumaPicker("协议栈",selection:$draft.stack,value:["mixed":"Mixed","system":"System","gvisor":"gVisor","mips":"MIPS"][draft.stack] ?? draft.stack) { Text("Mixed").tag("mixed"); Text("System").tag("system"); Text("gVisor").tag("gvisor"); Text("MIPS").tag("mips") }.frame(width:150) }
                        RowDivider()
                        NativeRow(title:"自动设置路由",compact:true) { Toggle("自动设置路由",isOn:$draft.autoRoute).labelsHidden().toggleStyle(.switch) }
                        RowDivider()
                        NativeRow(title:"自动识别出口网卡",compact:true) { Toggle("自动识别出口网卡",isOn:$draft.autoDetectInterface).labelsHidden().toggleStyle(.switch) }
                        RowDivider()
                        NativeRow(title:"排除局域网地址",detail:"保持本地设备可访问",compact:true) { Toggle("排除局域网地址",isOn:$draft.excludeLAN).labelsHidden().toggleStyle(.switch) }
                        RowDivider()
                        NativeRow(title:"MTU",compact:true) { TextField("",value:$draft.mtu,format:.number.grouping(.never)).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("MTU").frame(width:90) }
                        RowDivider()
                        NativeRow(title:"IPv6",compact:true) { Toggle("IPv6",isOn:$draft.ipv6).labelsHidden().toggleStyle(.switch) }
                        RowDivider()
                        NativeRow(title:"DNS 接管",compact:true) { Toggle("DNS 接管",isOn:$draft.dnsHijack).labelsHidden().toggleStyle(.switch) }
                        RowDivider()
                        NativeRow(title:"DNS 解析模式",compact:true) { LumaPicker("解析模式",selection:$draft.fakeIP,value:draft.fakeIP ? "Fake-IP":"真实 IP") { Text("Fake-IP").tag(true); Text("真实 IP").tag(false) }.frame(width:150) }
                        RowDivider()
                        NativeRow(title:"系统 DNS",detail:"关闭 TUN 时恢复；不会覆盖其他软件后续的修改",compact:true) { Text(store.database.settings.tun ? "由授权服务管理":"未修改").foregroundStyle(.secondary) }
                    }
                } label: {
                    VStack(alignment:.leading,spacing:2) {
                        Text("高级网络与 DNS").font(.system(size:14,weight:.medium))
                        Text("绕过地址、协议栈、MTU 与 DNS").font(.system(size:12)).foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing:8) {
                StatusDot(active:store.coreReady); Text(store.coreReady ? "内核运行正常":"内核尚未就绪").foregroundStyle(.secondary)
                Spacer(); Button("重新检查") { Task { await store.recheck() } }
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
        .alert("卸载后台服务？", isPresented: $confirmingUninstallService) {
            Button("取消", role: .cancel) {}
            Button("卸载服务", role: .destructive) { store.uninstallService() }
        } message: {
            Text("卸载后会停止当前系统代理与 TUN 接管，后续再次启用需要重新授权。")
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
    @Binding var restoring:Bool
    @State private var pendingCoreAction: PendingCoreAction?
    var body:some View {
        VStack(spacing:18) {
            SettingsGroup(title:"版本与维护") {
                NativeRow(title:"LumaRoute",detail:store.applicationVersion?.label ?? "开发版本") {
                    Button(store.checkingAppUpdate ? "更新进行中…":"检查更新") { Task { await store.checkAppUpdate() } }.disabled(store.checkingAppUpdate)
                }
                if let message = store.appUpdateMessage {
                    RowDivider()
                    NativeRow(title:"应用更新",detail:message) { EmptyView() }
                }
                RowDivider()
                NativeRow(title:"Mihomo",detail:store.coreVersion) {
                    Button("检查更新") { store.perform("正在检查内核更新…") { try await store.checkCoreUpdate() } }.disabled(store.busy)
                }
                if let release = store.availableCore {
                    RowDivider()
                    NativeRow(title:"最新稳定版",detail:release.version) {
                        Button("下载并切换") {
                            if store.connected { pendingCoreAction = .update }
                            else { store.perform("正在下载并切换内核…") { try await store.updateCore() } }
                        }.disabled(store.busy || release.version == store.coreVersion)
                    }
                }
                RowDivider()
                NativeRow(title:"回退内核",detail:"切换失败保留当前版本，已成功切换的版本可回退。") {
                    Button("回退上次内核") {
                        if store.connected { pendingCoreAction = .rollback }
                        else { store.perform("正在回退内核…") { try await store.rollbackCore() } }
                    }.disabled(store.busy || !store.canRollbackCore)
                }
                RowDivider()
                NativeRow(title:"规则数据库",detail:"校验在线 GEO 数据，保留已审核的服务分类；更新后短暂重启内核") {
                    Button("回退") { store.perform("正在回退规则数据库…") { try await store.updateGeoData(rollback:true) } }.disabled(store.busy || !store.coreReady || !store.canRollbackGeo)
                    Button("更新") { store.perform("正在更新规则数据库…") { try await store.updateGeoData() } }.disabled(store.busy || !store.coreReady)
                }
            }
            SettingsGroup(title:"本地备份") {
                NativeRow(title:"备份与恢复",detail:"包含配置、规则和设置，不含完整订阅链接与密钥") {
                    Button("创建备份…") { chooseBackupFolder() }.disabled(store.busy)
                    Button("恢复备份…") { restoring=true }.disabled(store.busy)
                }
            }
        }
        .alert(pendingCoreAction == .rollback ? "回退内核将短暂暂停网络接管" : "更新内核将短暂暂停网络接管",
               isPresented:Binding(get:{pendingCoreAction != nil},set:{ if !$0 { pendingCoreAction = nil } })) {
            Button("取消",role:.cancel) { pendingCoreAction = nil }
            Button("继续") {
                guard let action = pendingCoreAction else { return }
                pendingCoreAction = nil
                if action == .update {
                    store.perform("正在更新内核并恢复连接…") { try await store.updateCore() }
                } else {
                    store.perform("正在回退内核并恢复连接…") { try await store.rollbackCore() }
                }
            }
        } message: {
            Text("系统代理和 TUN 会在切换内核期间自动临时暂停，完成后自动恢复为当前连接状态。")
        }
    }
    private func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择备份保存位置"
        panel.prompt = "保存到此文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        store.perform("正在创建本地备份…") { try await store.backup(to:folder) }
    }
}
