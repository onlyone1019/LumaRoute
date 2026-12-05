import SwiftUI
import LumaRouteCore

struct ImportSubscriptionSheet:View {
    @EnvironmentObject var store:AppStore
    @Environment(\.dismiss) var dismiss
    @State var name=""
    @State var address=""
    @State var userAgent=""
    @State var downloadRoute: SubscriptionDownloadRoute = .direct
    @State var showAdvanced=false
    @State var importing=false
    @State var failure:String?
    private var link: String { address.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var isSOCKS5: Bool { SOCKS5NodeLink.matches(link) }
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            Text("添加订阅").font(.title2.bold())
            TextField("名称（可选，留空自动识别）",text:$name).textFieldStyle(LumaTextFieldStyle())
            TextField("订阅链接或 SOCKS5 链接",text:$address).textFieldStyle(LumaTextFieldStyle())
            if isSOCKS5 {
                Text("保存为本地节点，可用于组合订阅。普通备份会包含节点的认证信息。").font(.system(size:12)).foregroundStyle(.secondary)
            } else {
                Text("完整订阅链接仅保存在本机，不随普通备份导出").font(.system(size:12)).foregroundStyle(.secondary)
                DisclosureGroup("高级选项（下载方式与 User-Agent）",isExpanded:$showAdvanced) {
                    VStack(alignment:.leading,spacing:14) {
                        SubscriptionDownloadRouteField(value:$downloadRoute)
                        SubscriptionUserAgentField(value:$userAgent)
                    }.padding(.top,10)
                }.font(.system(size:13,weight:.medium))
            }
            if let failure { SubscriptionFailureMessage(message:failure) }
            HStack { Spacer(); Button("取消") { dismiss() }.keyboardShortcut(.cancelAction); Button("导入") {
                importing=true
                store.perform {
                    defer { importing=false }
                    do {
                        failure=nil
                        try await store.importSubscription(name:name,link:link,userAgent:userAgent,downloadRoute:downloadRoute)
                        dismiss()
                    } catch {
                        failure=Redactor.clean(error.localizedDescription)
                        if !isSOCKS5 { showAdvanced = true }
                    }
                }
            }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(link.isEmpty || importing) }
            if importing { ProgressView(isSOCKS5 ? "正在校验节点…" : "正在下载并校验订阅…") }
        }.padding(24).frame(width:520).disabled(store.busy)
    }
}

struct SubscriptionOptionsSheet:View {
    @EnvironmentObject var store:AppStore
    @Environment(\.dismiss) var dismiss
    let profile:Profile
    @State private var name:String
    @State private var updateHours:Double
    @State private var replacementAddress=""
    @State private var userAgent:String
    @State private var downloadRoute: SubscriptionDownloadRoute
    @State private var showAdvanced:Bool
    @State private var failure:String?
    private var intervalOptions: [Double] {
        let presets: [Double] = [1, 3, 6, 12, 24, 48, 168]
        return presets.contains(updateHours) ? presets : (presets + [updateHours]).sorted()
    }
    init(profile:Profile) {
        self.profile=profile
        _name=State(initialValue:profile.name)
        _updateHours=State(initialValue:max(1, min(168, profile.updateHours)))
        _userAgent=State(initialValue:profile.userAgent ?? "")
        _downloadRoute=State(initialValue:profile.downloadRoute)
        _showAdvanced=State(initialValue:profile.userAgent != nil || profile.downloadRoute != .direct)
    }
    private func intervalLabel(_ hours: Double) -> String {
        hours == 168 ? "7 天 (168 小时)" : "\(hours.formatted()) 小时"
    }
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            Text(profile.isRemote ? "订阅设置" : "编辑配置").font(.title2.bold())
            SettingsGroup {
                NativeRow(title:"名称",compact:true) {
                    TextField("配置名称",text:$name).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("配置名称").frame(width:260)
                }
                if profile.isRemote {
                    RowDivider()
                    NativeRow(title:"自动更新",compact:true) {
                        LumaPicker("自动更新",selection:$updateHours,value:intervalLabel(updateHours)) {
                            ForEach(intervalOptions,id:\.self) { Text(intervalLabel($0)).tag($0) }
                        }.frame(width:200)
                    }
                    RowDivider()
                    NativeRow(title:"订阅链接",detail:profile.displaySource,compact:true) {
                        TextField("粘贴新链接，留空保留原链接",text:$replacementAddress)
                            .textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("新订阅链接").frame(width:260)
                    }
                }
            }
            if profile.isRemote {
                DisclosureGroup("高级选项（下载方式与 User-Agent）",isExpanded:$showAdvanced) {
                    VStack(alignment:.leading,spacing:14) {
                        SubscriptionDownloadRouteField(value:$downloadRoute)
                        SubscriptionUserAgentField(value:$userAgent)
                    }.padding(.top,10)
                }.font(.system(size:13,weight:.medium))
                Text("保存后，可点击「更新」下载新配置。完整链接仅保存在本机。").font(.system(size:12)).foregroundStyle(.secondary)
            }
            if let failure { SubscriptionFailureMessage(message:failure) }
            HStack {
                if profile.isRemote {
                    Button("恢复默认") { updateHours = 6; userAgent=""; downloadRoute = .direct; failure=nil }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    store.perform {
                        do {
                            try await store.saveProfileOptions(
                                profile,
                                name:name,
                                updateHours:profile.isRemote ? updateHours : nil,
                                userAgent:userAgent,
                                downloadRoute:profile.isRemote ? downloadRoute : nil,
                                replacementAddress:replacementAddress
                            )
                            dismiss()
                        } catch { failure=Redactor.clean(error.localizedDescription) }
                    }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width:520).disabled(store.busy)
    }
}

struct SubscriptionDownloadRouteField: View {
    @Binding var value: SubscriptionDownloadRoute
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            LumaPicker("下载方式",selection:$value,value:value.label,showsLabel:true) {
                ForEach(SubscriptionDownloadRoute.allCases) { Text($0.label).tag($0) }
            }
            Text(value.detail).font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
}

struct SubscriptionUserAgentField:View {
    @Binding var value:String
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Text("User-Agent").font(.system(size:13,weight:.medium))
            TextField("留空使用默认标识",text:$value).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("User-Agent")
            Text("默认："+SubscriptionFetcher.defaultUserAgent).font(.system(size:12)).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
}

struct SubscriptionFailureMessage:View {
    let message:String
    var body:some View {
        Text(message).font(.system(size:13)).foregroundStyle(.red).textSelection(.enabled)
            .frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
    }
}

