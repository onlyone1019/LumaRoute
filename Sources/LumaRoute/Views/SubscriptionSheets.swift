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
            Text(L10n.t("overview.add_subscription")).font(.title2.bold())
            TextField(L10n.t("sub_sheet.name_placeholder"),text:$name).textFieldStyle(LumaTextFieldStyle())
            TextField(L10n.t("sub_sheet.url_placeholder"),text:$address).textFieldStyle(LumaTextFieldStyle())
            if isSOCKS5 {
                Text(L10n.t("sub_sheet.socks5_hint")).font(.system(size:12)).foregroundStyle(.secondary)
            } else {
                Text(L10n.t("sub_sheet.local_only_hint")).font(.system(size:12)).foregroundStyle(.secondary)
                DisclosureGroup(L10n.t("sub_sheet.advanced"),isExpanded:$showAdvanced) {
                    VStack(alignment:.leading,spacing:14) {
                        SubscriptionDownloadRouteField(value:$downloadRoute)
                        SubscriptionUserAgentField(value:$userAgent)
                    }.padding(.top,10)
                }.font(.system(size:13,weight:.medium))
            }
            if let failure { SubscriptionFailureMessage(message:failure) }
            HStack { Spacer(); Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction); Button(L10n.t("sub_sheet.import")) {
                store.perform {
                    importing=true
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
            }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(link.isEmpty || importing || !store.initialized) }
            if importing { ProgressView(isSOCKS5 ? L10n.t("sub_sheet.verifying_node") : L10n.t("sub_sheet.downloading")) }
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
        hours == 168 ? L10n.t("sub_sheet.interval_7d") : L10n.f("sub_sheet.interval_hours", hours.formatted())
    }
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            Text(profile.isRemote ? L10n.t("sub_sheet.options_title") : L10n.t("sub_sheet.edit_profile")).font(.title2.bold())
            SettingsGroup {
                NativeRow(title:L10n.t("sub_sheet.name"),compact:true) {
                    TextField(L10n.t("sub_sheet.profile_name"),text:$name).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel(L10n.t("sub_sheet.profile_name")).frame(width:260)
                }
                if profile.isRemote {
                    RowDivider()
                    NativeRow(title:L10n.t("sub_sheet.auto_update"),compact:true) {
                        LumaPicker(L10n.t("sub_sheet.auto_update"),selection:$updateHours,value:intervalLabel(updateHours)) {
                            ForEach(intervalOptions,id:\.self) { Text(intervalLabel($0)).tag($0) }
                        }.frame(width:200)
                    }
                    RowDivider()
                    NativeRow(title:L10n.t("sub_sheet.url"),detail:profile.displaySource,compact:true) {
                        TextField(L10n.t("sub_sheet.replace_url_placeholder"),text:$replacementAddress)
                            .textFieldStyle(LumaTextFieldStyle()).accessibilityLabel(L10n.t("sub_sheet.new_url")).frame(width:260)
                    }
                }
            }
            if profile.isRemote {
                DisclosureGroup(L10n.t("sub_sheet.advanced"),isExpanded:$showAdvanced) {
                    VStack(alignment:.leading,spacing:14) {
                        SubscriptionDownloadRouteField(value:$downloadRoute)
                        SubscriptionUserAgentField(value:$userAgent)
                    }.padding(.top,10)
                }.font(.system(size:13,weight:.medium))
                Text(L10n.t("sub_sheet.save_hint")).font(.system(size:12)).foregroundStyle(.secondary)
            }
            if let failure { SubscriptionFailureMessage(message:failure) }
            HStack {
                if profile.isRemote {
                    Button(L10n.t("settings.reset_confirm.action")) { updateHours = 6; userAgent=""; downloadRoute = .direct; failure=nil }
                }
                Spacer()
                Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.t("action.save")) {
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
            LumaPicker(L10n.t("sub_sheet.download_route"),selection:$value,value:value.label,showsLabel:true) {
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
            TextField(L10n.t("sub_sheet.ua_placeholder"),text:$value).textFieldStyle(LumaTextFieldStyle()).accessibilityLabel("User-Agent")
            Text(L10n.f("sub_sheet.ua_default", SubscriptionFetcher.defaultUserAgent)).font(.system(size:12)).foregroundStyle(.secondary).textSelection(.enabled)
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

