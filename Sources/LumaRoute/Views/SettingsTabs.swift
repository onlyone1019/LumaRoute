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
            SettingsGroup(title:"启动与外观（修改后立即生效）") {
                NativeRow(title:"登录时启动") {
                    Toggle("登录时启动",isOn:Binding(get:{live.autoLaunch},set:{ value in applyImmediate("正在保存启动设置…") { $0.autoLaunch = value } }))
                        .labelsHidden().toggleStyle(.switch).disabled(store.busy)
                }
                RowDivider()
                NativeRow(title:"启动后连接",detail:"开启后，将恢复上次保存的接管方式") {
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
            SettingsGroup(title:"端口与测速目标（修改后需点击「应用设置」）") {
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
    private var live: NetworkSettings { store.database.settings }
    private var activeShareHost: String? {
        if useLocalDomain { return localHostname ?? lanAddresses.first }
        return lanAddresses.first ?? localHostname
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
              ) else { return }
        copyText(link, notice: "已复制\(format.shortLabel)节点链接（\(host):\(draft.mixedPort)）")
    }
    var body:some View {
        VStack(spacing:18) {
            SettingsGroup(title:"网络接管（开关立即生效）") {
                NativeRow(title:"启用系统代理",detail:"让浏览器等遵循系统代理的应用通过代理连接",compact:true) {
                    Toggle("系统代理",isOn:Binding(get:{live.systemProxy},set:{ store.setNetwork(systemProxy:$0) }))
                        .labelsHidden().toggleStyle(.switch).disabled(store.busy)
                }
                RowDivider()
                NativeRow(title:"启用 TUN 模式",detail:"接管终端、桌面软件等不遵循系统代理的全部流量",compact:true) {
                    Toggle("启用 TUN",isOn:Binding(get:{live.tun},set:{ store.setNetwork(tun:$0) }))
                        .labelsHidden().toggleStyle(.switch).disabled(store.busy)
                }
                RowDivider()
                NativeRow(title:"后台服务",detail:"系统代理与 TUN 首次启用需要管理员授权",compact:true) {
                    StatusDot(active:store.serviceRunning)
                    Text(store.serviceInstalling ? "正在准备…":store.serviceRunning ? "已授权 · 运行中":store.serviceLabel).foregroundStyle(.secondary)
                    if store.serviceSetup != .ready {
                        Button(store.serviceSetupButton) { store.installService(networkReady:true) }.disabled(store.busy || store.serviceInstalling)
                    }
                    LumaMenu(title:"管理服务") {
                        Button("重新同步服务") { store.installService(networkReady:true) }.disabled(store.serviceInstalling)
                        Button("仅验证服务启动") { store.installService() }.disabled(store.serviceInstalling)
                        if store.helper.supportsPrivilegedService && store.helper.localInstallation == nil {
                            Button("打开授权设置") { store.helper.openApproval() }
                        }
                        Button("卸载服务",role:.destructive) { store.uninstallService() }
                    }.frame(width:130)
                }
            }
            SettingsGroup(title:"局域网共享（修改后需点击「应用设置」）") {
                NativeRow(title:"允许局域网设备使用",detail:"让同一 Wi-Fi 下的手机、平板或电视通过本机共享代理",compact:true) {
                    Toggle("允许局域网设备使用",isOn:Binding(get:{draft.allowLAN},set:{ enabled in
                        draft.allowLAN = enabled
                        if enabled && draft.lanPassword.isEmpty { draft.lanPassword = NetworkSettings.makeLANPassword() }
                        if enabled { refreshLANEndpoints() }
                    })).labelsHidden().toggleStyle(.switch)
                }
                if draft.allowLAN {
                    RowDivider()
                    NativeRow(
                        title:"连接地址",
                        detail:useLocalDomain && localHostname != nil
                            ? "固定 .local 域名在切换 Wi-Fi 后会自动跟踪 Mac 最新 IP"
                            : (lanAddresses.isEmpty ? "未检测到可用局域网 IP，请检查 Wi-Fi 或以太网连接" : "使用当前局域网 IP，换网络后如 IP 变动需重新扫码或复制"),
                        compact:true
                    ) {
                        if localHostname != nil && !lanAddresses.isEmpty {
                            Picker("地址类型",selection:$useLocalDomain) {
                                Text("固定域名").tag(true)
                                Text("当前 IP").tag(false)
                            }.labelsHidden().pickerStyle(.segmented).fixedSize()
                        }
                        if let host = activeShareHost {
                            let endpoint = "\(host):\(draft.mixedPort)"
                            Text(endpoint).font(.system(size:13,design:.monospaced)).textSelection(.enabled).foregroundStyle(.secondary)
                            Button("复制") { copyText(endpoint, notice: "已复制局域网代理地址：\(endpoint)") }
                        }
                        Button { refreshLANEndpoints() } label: {
                            Image(systemName:"arrow.clockwise").frame(width:24,height:24)
                        }.buttonStyle(.borderless).help("刷新局域网域名与 IP").accessibilityLabel("刷新局域网域名与 IP")
                    }
                    RowDivider()
                    NativeRow(
                        title:"一键导入客户端",
                        detail:"直接复制标准链接或扫码导入小火箭（Shadowrocket）、Karing、Stash、Loon 等工具",
                        compact:true
                    ) {
                        Button("复制小火箭链接") { copyShareLink(.shadowrocket) }.disabled(activeShareHost == nil || draft.lanPassword.isEmpty)
                        Button("复制通用链接") { copyShareLink(.socks5) }.disabled(activeShareHost == nil || draft.lanPassword.isEmpty)
                        LumaMenu(title:"更多") {
                            ForEach(LANShareLinkFormat.allCases) { item in
                                Button("复制\(item.label)") { copyShareLink(item) }
                            }
                        }.frame(width:76).disabled(activeShareHost == nil || draft.lanPassword.isEmpty)
                        Button {
                            showingShareQR = true
                        } label: {
                            Label("二维码",systemImage:"qrcode")
                        }.buttonStyle(.borderedProminent).disabled(activeShareHost == nil || draft.lanPassword.isEmpty)
                    }
                    if lanSettingsNeedApply {
                        Text("提示：请先点击底部「应用设置」使当前局域网共享与凭据生效，再在手机端连接。")
                            .font(.system(size:11)).foregroundStyle(.orange)
                            .frame(maxWidth:.infinity,alignment:.leading).padding(.bottom,8)
                    }
                    RowDivider()
                    NativeRow(title:"用户名",compact:true) { TextField("",text:$draft.lanUsername).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("局域网用户名").frame(width:200) }
                    RowDivider()
                    NativeRow(title:"密码",detail:"其他设备连接代理时需要输入",compact:true) {
                        Text(draft.lanPassword).font(.system(size:13,design:.monospaced)).textSelection(.enabled).foregroundStyle(.secondary)
                        Button("复制") { copyText(draft.lanPassword, notice: "已复制局域网代理密码") }.disabled(draft.lanPassword.isEmpty)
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
                        Text("高级网络与 DNS 参数").font(.system(size:14,weight:.medium))
                        Text("默认配置适用于绝大多数场景，修改后需点击底部「应用设置」生效").font(.system(size:12)).foregroundStyle(.secondary)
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
                    Button("检查更新") { store.perform("正在检查内核更新…") { try await store.checkCoreUpdate() } }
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
                NativeRow(title:"备份与恢复",detail:"可自选导出文件夹。备份包含订阅配置、规则和设置，不包含完整订阅链接与控制密钥。") {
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
                    store.perform("正在更新内核并恢复连接…") { try await store.updateCore(autoPause:true) }
                } else {
                    store.perform("正在回退内核并恢复连接…") { try await store.rollbackCore(autoPause:true) }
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
