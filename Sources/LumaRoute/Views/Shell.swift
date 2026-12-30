import SwiftUI
import LumaRouteCore

/// Native split view: the system draws the translucent sidebar; pages are hosted in the detail column.
struct RootView:View {
    @EnvironmentObject var store:AppStore
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    var body:some View {
        NavigationSplitView(columnVisibility:$columnVisibility) {
            SidebarView().navigationSplitViewColumnWidth(min:200,ideal:212,max:240)
        } detail: {
            ZStack(alignment:.topTrailing) {
                VStack(spacing:14) {
                    if store.serviceSetup != .ready { ServiceBanner() }
                    PageHostView().frame(maxWidth:.infinity,maxHeight:.infinity)
                }.padding(.horizontal,28).padding(.top,12).padding(.bottom,22)
                if store.busy { BusyBanner(message:store.busyMessage ?? L10n.t("busy.processing")) }
                NoticeToast()
            }.frame(maxWidth:.infinity,maxHeight:.infinity).background(.background)
        }
    }
}
struct SidebarView:View {
    @EnvironmentObject var store:AppStore
    var body:some View {
        VStack(spacing:6) {
            ForEach(AppPage.allCases) { page in
                SidebarRow(page:page,selected:store.page == page) { if store.page != page { store.page = page } }
            }
            Spacer(minLength:0)
        }.padding(.horizontal,12).padding(.top,8)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            .safeAreaInset(edge:.bottom,spacing:0) { SidebarStatus() }
    }
}
/// One large, roomy sidebar entry: tinted rounded fill when selected, soft gray on hover.
struct SidebarRow:View {
    let page:AppPage
    let selected:Bool
    let action:()->Void
    @State private var hovering = false
    var body:some View {
        let shape = RoundedRectangle(cornerRadius:11,style:.continuous)
        Button(action:action) {
            HStack(spacing:14) {
                Image(systemName:page.icon).font(.system(size:18,weight:.medium))
                    .foregroundStyle(selected ? LumaPalette.accent:Color.primary.opacity(0.85)).frame(width:26)
                Text(page.title).font(.system(size:15,weight:selected ? .semibold:.regular)).foregroundStyle(Color.primary.opacity(0.95))
                    .tracking(L10n.currentLocale.language.languageCode?.identifier == "zh" ? 1.5 : 0)
                    .lineLimit(1)
                Spacer(minLength:0)
            }.padding(.horizontal,14).frame(height:42).contentShape(shape)
        }.buttonStyle(.plain)
            .background(selected ? LumaPalette.accent.opacity(0.14):hovering ? LumaPalette.tile:Color.clear,in:shape)
            .onHover { hovering = $0 }
            .accessibilityAddTraits(selected ? [.isSelected]:[])
    }
}
struct SidebarStatus:View {
    @EnvironmentObject var store:AppStore
    var body:some View {
        HStack(alignment:.top,spacing:10) {
            StatusDot(active:store.connected).padding(.top,5)
            VStack(alignment:.leading,spacing:3) {
                Text(store.recoveryStatus ?? (store.connected ? L10n.t("status.connected") : L10n.t("status.network_inactive"))).font(.system(size:13,weight:.medium)).foregroundStyle(Color.primary.opacity(0.95))
                Text(!store.coreReady ? L10n.t("status.core_not_ready") : store.database.settings.tun ? L10n.t("status.tun_on") : store.database.settings.systemProxy && store.proxyRecovery == nil ? L10n.t("status.system_proxy_on") : L10n.t("status.core_running")).font(.system(size:12)).foregroundStyle(Color.primary.opacity(0.65))
            }
            Spacer(minLength:0)
        }.padding(.horizontal,14).padding(.vertical,12)
            .background(LumaPalette.tile,in:RoundedRectangle(cornerRadius:12,style:.continuous)).padding(10)
    }
}
struct ServiceBanner:View {
    @EnvironmentObject var store:AppStore
    var body:some View {
        Panel(emphasized:true) {
            HStack(spacing:14) {
                IconBadge(icon:"checkmark.shield.fill")
                VStack(alignment:.leading,spacing:3) {
                    Text(store.serviceSetup == .update ? L10n.t("banner.service.update_title") : L10n.t("banner.service.enable_title")).font(.system(size:15,weight:.semibold))
                    Text(store.serviceInstalling ? L10n.t("banner.service.installing_detail") : L10n.t("banner.service.enable_detail")).font(.system(size:12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button(store.serviceSetupButton) { store.installService(networkReady:true) }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(store.busy || store.serviceInstalling)
            }
        }
    }
}
struct BusyBanner:View {
    let message:String
    var body:some View {
        HStack(spacing:8) {
            ProgressView().controlSize(.small)
            Text(message).font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
        }
        .padding(.horizontal,12).padding(.vertical,7)
        .background(.regularMaterial,in:Capsule())
        .shadow(color:.black.opacity(0.08),radius:8,y:2)
        .padding(14)
    }
}
struct NoticeToast:View {
    @EnvironmentObject var store:AppStore
    var body:some View {
        if let notice = store.notice {
            VStack { Spacer(); HStack(spacing:10) {
                Image(systemName:"info.circle.fill").foregroundStyle(LumaPalette.accent)
                Text(notice).font(.system(size:13))
                Button { store.notice = nil } label:{ Image(systemName:"xmark").font(.system(size:11,weight:.semibold)) }.buttonStyle(.borderless).accessibilityLabel(L10n.t("action.dismiss_notice"))
            }.padding(.horizontal,16).padding(.vertical,11).background(.regularMaterial,in:Capsule())
                .shadow(color:.black.opacity(0.12),radius:12,y:4).padding(20) }
        }
    }
}
