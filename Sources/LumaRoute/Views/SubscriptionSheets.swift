import SwiftUI
import LumaRouteCore

struct ImportSubscriptionSheet:View {
    @EnvironmentObject var store:AppStore
    @Environment(\.dismiss) var dismiss
    @State var name=""
    @State var address=""
    @State var userAgent=""
    @State var downloadRoute: SubscriptionDownloadRoute = .direct
    @State var importing=false
    @State var failure:String?
    private var link: String { address.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var isSOCKS5: Bool { SOCKS5NodeLink.matches(link) }
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            Text("添加订阅").font(.title2.bold())
            TextField("名称",text:$name).textFieldStyle(LumaTextFieldStyle())
            TextField("订阅链接或 SOCKS5 链接",text:$address).textFieldStyle(LumaTextFieldStyle())
            if isSOCKS5 {
                Text("保存为本地节点，可用于组合订阅。普通备份会包含节点的认证信息。").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("完整订阅链接仅保存在本机，不随普通备份导出").font(.caption).foregroundStyle(.secondary)
                SubscriptionDownloadRouteField(value:$downloadRoute)
                SubscriptionUserAgentField(value:$userAgent)
            }
            if let failure { SubscriptionFailureMessage(message:failure) }
            HStack { Spacer(); Button("取消") { dismiss() }; Button("导入") {
                importing=true
                store.perform {
                    defer { importing=false }
                    do {
                        failure=nil
                        try await store.importSubscription(name:name,link:link,userAgent:userAgent,downloadRoute:downloadRoute)
                        dismiss()
                    } catch { failure=Redactor.clean(error.localizedDescription) }
                }
            }.buttonStyle(.borderedProminent).disabled(link.isEmpty || importing) }
            if importing { ProgressView(isSOCKS5 ? "正在校验节点…" : "正在下载并校验订阅…") }
        }.padding(26).frame(width:520).disabled(store.busy)
    }
}

struct SubscriptionOptionsSheet:View {
    @EnvironmentObject var store:AppStore
    @Environment(\.dismiss) var dismiss
    let profile:Profile
    @State private var replacementAddress=""
    @State private var userAgent:String
    @State private var downloadRoute: SubscriptionDownloadRoute
    @State private var failure:String?
    init(profile:Profile) {
        self.profile=profile; _userAgent=State(initialValue:profile.userAgent ?? "")
        _downloadRoute=State(initialValue:profile.downloadRoute)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            Text("订阅设置").font(.title2.bold())
            Text(profile.name).font(.headline)
            VStack(alignment:.leading,spacing:6) {
                Text("订阅链接").font(.callout.weight(.medium))
                TextField("粘贴新链接，留空保留原链接",text:$replacementAddress)
                    .textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("新订阅链接")
                Text(profile.displaySource).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            SubscriptionDownloadRouteField(value:$downloadRoute)
            SubscriptionUserAgentField(value:$userAgent)
            Text("保存后，可点击「更新」下载新配置。完整链接仅保存在本机。").font(.caption).foregroundStyle(.secondary)
            if let failure { SubscriptionFailureMessage(message:failure) }
            HStack {
                Button("恢复默认") { userAgent=""; downloadRoute = .direct; failure=nil }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    store.perform {
                        do { try await store.saveSubscriptionOptions(profile,userAgent:userAgent,downloadRoute:downloadRoute,replacementAddress:replacementAddress); dismiss() }
                        catch { failure=Redactor.clean(error.localizedDescription) }
                    }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(26).frame(width:520).disabled(store.busy)
    }
}

struct SubscriptionDownloadRouteField: View {
    @Binding var value: SubscriptionDownloadRoute
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            LumaPicker("下载方式",selection:$value,value:value.label,showsLabel:true) {
                ForEach(SubscriptionDownloadRoute.allCases) { Text($0.label).tag($0) }
            }
            Text(value.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
}

struct SubscriptionUserAgentField:View {
    @Binding var value:String
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Text("User-Agent").font(.callout.weight(.medium))
            TextField("留空使用默认标识",text:$value).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("User-Agent")
            Text("默认："+SubscriptionFetcher.defaultUserAgent).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
}

struct SubscriptionFailureMessage:View {
    let message:String
    var body:some View {
        Text(message).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            .frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
    }
}

