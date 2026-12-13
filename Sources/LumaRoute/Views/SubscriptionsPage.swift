import SwiftUI
import UniformTypeIdentifiers
import LumaRouteCore

struct SubscriptionsPage:View {
    @EnvironmentObject var store:AppStore
    @State private var importing = false
    @State private var search = ""
    @State private var source = "all"
    @State private var dropping = false
    @State private var creatingComposition = false
    var profiles:[Profile] {
        store.database.profiles.filter {
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) &&
            (source == "all" || (source == "composition" ? $0.composition != nil:($0.composition == nil && (source == "remote" ? $0.isRemote:!$0.isRemote))))
        }
    }
    var body:some View {
        VStack(spacing:16) {
            PageHeader(title:L10n.t("nav.subscriptions"),subtitle:L10n.f("subs.header.subtitle", store.database.profiles.count, store.activeProfile?.composition == nil ? L10n.t("subs.mode.single") : L10n.t("subs.mode.composition"))) {
                Button(L10n.t("subs.compose")) { creatingComposition = true }.disabled(store.busy || !store.initialized)
                Button(L10n.t("subs.update_all")) { store.perform(L10n.t("busy.updating_all_subscriptions")) { try await store.updateAll() } }.disabled(store.busy)
                Button { store.addingSubscription=true } label:{ Label(L10n.t("overview.add_subscription"),systemImage:"plus") }.buttonStyle(.borderedProminent)
            }
            HStack(spacing:12) {
                SearchField(placeholder:L10n.t("subs.search_placeholder"),text:$search)
                LumaSegmentedControl(L10n.t("subs.filter.source"),selection:$source,options:[
                    .init(L10n.t("subs.filter.all"),value:"all"),
                    .init(L10n.t("subs.filter.remote"),value:"remote"),
                    .init(L10n.t("subs.filter.local"),value:"local"),
                    .init(L10n.t("subs.filter.composition"),value:"composition")
                ])
                Button(L10n.t("subs.import_file")) { importing=true }
            }
            if store.database.profiles.isEmpty { EmptyMessage(icon:"doc.badge.plus",title:L10n.t("overview.add_first_subscription_prompt"),detail:L10n.t("subs.empty.detail")) }
            else {
                ScrollView {
                    VStack(spacing:12) {
                        ForEach(profiles) { profile in ProfileRow(profile:profile) }
                        if profiles.isEmpty { EmptyMessage(icon:"magnifyingglass",title:L10n.t("subs.empty.no_match"),detail:L10n.t("subs.empty.no_match_detail")) }
                    }
                }
            }
            footer
        }
        .overlay { if dropping { dropHint } }
        .onDrop(of:[UTType.fileURL.identifier],isTargeted:$dropping) { providers in
            guard let provider=providers.first else { return false }
            _ = provider.loadObject(ofClass:URL.self) { url,_ in
                guard let url else { return }; Task { @MainActor in store.perform { try await store.importFile(url) } }
            }; return true
        }
        .sheet(isPresented:$creatingComposition) { CompositionSheet(profiles:store.database.profiles,activeID:store.database.activeProfileID) }
        .sheet(isPresented:$store.addingSubscription) { ImportSubscriptionSheet() }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.yaml,.plainText,.data]) { result in
            switch result { case .success(let url):store.perform { try await store.importFile(url) }; case .failure(let e):store.report(e) }
        }
    }
    private var footer:some View {
        HStack(spacing:12) {
            Image(systemName:"arrow.triangle.2.circlepath").font(.system(size:16)).foregroundStyle(.secondary)
            VStack(alignment:.leading,spacing:2) {
                Text(store.isComposition ? L10n.t("subs.footer.composition_auto") : !store.database.profiles.contains(where:{$0.isRemote}) ? L10n.t("subs.footer.local_no_auto") : store.refreshTask?.isCancelled == false ? L10n.t("subs.footer.auto_on") : L10n.t("subs.footer.auto_off")).font(.system(size:13,weight:.medium))
                Text(L10n.t("subs.footer.hint")).font(.system(size:12)).foregroundStyle(.secondary)
            }
            Spacer(); Button(L10n.t("subs.footer.manage_backups")) { store.settingsTab = "更新与备份"; store.page = .settings }
        }
    }
    /// Shown only while a file is dragged over the page, instead of a permanent dashed box.
    private var dropHint:some View {
        let shape = RoundedRectangle(cornerRadius:LumaPalette.cardRadius,style:.continuous)
        return shape.fill(LumaPalette.accent.opacity(0.08))
            .overlay(shape.stroke(LumaPalette.accent,style:StrokeStyle(lineWidth:2,dash:[7,5])))
            .overlay(VStack(spacing:8) { Image(systemName:"arrow.down.doc").font(.system(size:30,weight:.medium)); Text(L10n.t("subs.drop_hint")).font(.system(size:15,weight:.semibold)) }.foregroundStyle(LumaPalette.accent))
            .allowsHitTesting(false)
    }
}
