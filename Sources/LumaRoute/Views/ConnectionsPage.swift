import SwiftUI
import Observation
import LumaRouteCore

enum ConnectionsViewMode: String, CaseIterable, Sendable {
    case list
    case map
}

@Observable @MainActor final class ConnectionsPageState {
    var viewMode: ConnectionsViewMode = .list
    var search=""
    var selection:String?
    var focusedApp:String?
    var originMode: MapOriginMode = MapOriginMode.currentPreference()
    var mapCamera: ConnectionMapCamera?
    var mapProfileID: UUID?
    var userAdjustedMapCamera = false
    var hasFramedInitialCorridors = false
    var network = "all"
    var policy = "all"
    var paused = false
    var snapshot:[LiveConnection] = []
    var routingRule: CustomRule?
    var sortOrder = [KeyPathComparator(\LiveConnection.download,order:.reverse)]
}

struct ConnectionsPage:View {
    @EnvironmentObject var store:AppStore
    @State var state=ConnectionsPageState()
    @State private var confirmingCloseAll = false
    private var sourceConnections:[LiveConnection] { state.paused ? state.snapshot : store.connections }
    var policies:[String] { Array(Set(sourceConnections.flatMap { $0.chains ?? [] })).sorted() }
    var items:[LiveConnection] {
        #if PERFORMANCE_REGRESSION
        Probe.connectionFilters += 1
        #endif
        return sourceConnections.filter { $0.matches(state.search) && (state.network == "all" || $0.metadata.network?.lowercased() == state.network) && (state.policy == "all" || $0.chains?.contains(state.policy) == true) }.sorted(using:state.sortOrder)
    }
    var body:some View {
        @Bindable var state=state
        let snapshot=items
        return VStack(spacing:16) {
            PageHeader(title:L10n.t("nav.connections"),subtitle:L10n.plural("count.connections", snapshot.count)) {
                StatusPill(text:state.paused ? L10n.t("connections.status.paused") : store.coreReady ? L10n.t("connections.status.live") : L10n.t("connections.status.disconnected"),color:state.paused ? .orange : store.coreReady ? .green:.secondary)
                Button {
                    if state.paused {
                        state.paused = false
                        state.snapshot = []
                    } else {
                        state.snapshot = store.connections
                        state.paused = true
                    }
                } label: { Label(state.paused ? L10n.t("action.resume") : L10n.t("action.pause"),systemImage:state.paused ? "play":"pause") }
                Button(L10n.t("action.refresh")) {
                    Task {
                        await store.refreshConnectionsSnapshot()
                        if state.paused { state.snapshot = store.connections }
                    }
                }.disabled(store.busy || !store.coreReady)
                Button(L10n.t("connections.close_all")) { confirmingCloseAll = true }.disabled(store.connections.isEmpty)
            }
            HStack(spacing:10) {
                LumaSegmentedControl(L10n.t("connections.view.picker"),selection:$state.viewMode,options:[
                    LumaSegmentOption(L10n.t("connections.view.list"),value:.list),
                    LumaSegmentOption(L10n.t("connections.view.map"),value:.map)
                ])
                SearchField(placeholder:L10n.t("connections.search_placeholder"),text:$state.search).frame(minWidth:150)
                LumaPicker(L10n.t("connections.filter.protocol"),selection:$state.network,value:state.network == "all" ? L10n.t("connections.filter.all_protocols") : state.network.uppercased()) { Text(L10n.t("connections.filter.all_protocols")).tag("all"); Text("TCP").tag("tcp"); Text("UDP").tag("udp") }.frame(width:state.viewMode == .map ? 136 : 165)
                LumaPicker(L10n.t("connections.filter.policy"),selection:$state.policy,value:state.policy == "all" ? L10n.t("connections.filter.all_policies") : L10n.displayGroupName(state.policy)) { Text(L10n.t("connections.filter.all_policies")).tag("all"); ForEach(policies,id:\.self) { Text(L10n.displayGroupName($0)).tag($0) } }.frame(width:state.viewMode == .map ? 158 : 195)
                if state.viewMode == .map {
                    originPicker
                }
            }
            HStack(spacing:14) {
                let selectedConnection = snapshot.first(where:{$0.id == state.selection})
                if state.viewMode == .list {
                    table(snapshot)
                } else {
                    ConnectionChainMapView(connections:snapshot,state:state,inspectorOpen:selectedConnection != nil)
                }
                if let connection = selectedConnection { ConnectionDetails(connection:connection,onClose:{ state.selection = nil; state.focusedApp = nil }) { createRule(connection,application:$0) } }
            }
        }.sheet(item:$state.routingRule) { RoutingRuleSheet(rule:$0,profileID:store.database.activeProfileID) }
        .alert(L10n.f("connections.close_all.confirm_title", L10n.plural("count.connections", store.connections.count)),isPresented:$confirmingCloseAll) {
            Button(L10n.t("action.cancel"),role:.cancel) {}
            Button(L10n.t("connections.close_all"),role:.destructive) { store.closeConnection(nil) }
        } message: {
            Text(L10n.t("connections.close_all.confirm_message"))
        }
    }
    private func table(_ snapshot:[LiveConnection])->some View {
        @Bindable var state=state
        return ConnectionTableView(rows:snapshot,selection:$state.selection,sortOrder:$state.sortOrder,
            targets:store.routingTargets,canCreateRule:!store.busy && store.activeProfile != nil,
            createRule:{ connection,application,target in createRule(connection,application:application,target:target) })
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .overlay {
            if snapshot.isEmpty {
                EmptyMessage(icon:"network",title:store.connections.isEmpty ? L10n.t("connections.empty.title") : L10n.t("connections.empty.no_match"),detail:store.connections.isEmpty ? L10n.t("connections.empty.detail") : L10n.t("connections.empty.no_match_detail"))
            }
        }
        .background(LumaPalette.card,in:RoundedRectangle(cornerRadius:LumaPalette.cardRadius,style:.continuous))
        .clipShape(RoundedRectangle(cornerRadius:LumaPalette.cardRadius,style:.continuous))
    }
    private var originPickerValueLabel: String {
        switch state.originMode {
        case .automatic:
            let autoCity = GeoCoordinateCatalog.resolveOrigin(mode: .automatic)?.label ?? L10n.t("connections.map.node.local_mac")
            return L10n.f("connections.map.origin.value_auto", autoCity)
        case .hidden:
            return L10n.t("connections.map.origin.value_hidden")
        case .city(let id):
            let city = GeoCoordinateCatalog.presetCities.first(where: { $0.id == id })?.label ?? id
            return L10n.f("connections.map.origin.value_city", city)
        }
    }
    private var originPicker: some View {
        let autoCity = GeoCoordinateCatalog.resolveOrigin(mode: .automatic)?.label ?? L10n.t("connections.map.node.local_mac")
        return LumaPicker(
            L10n.t("connections.map.origin.title"),
            selection: Binding(
                get: { state.originMode.rawStorageValue },
                set: { raw in
                    let next = MapOriginMode(rawStorageValue: raw)
                    state.originMode = next
                    MapOriginMode.setPreference(next)
                }
            ),
            value: originPickerValueLabel
        ) {
            Text(L10n.f("connections.map.origin.menu_auto", autoCity)).tag("auto")
            Text(L10n.t("connections.map.origin.menu_hidden")).tag("hidden")
            ForEach(MapOriginRegion.allCases, id: \.rawValue) { region in
                Section(L10n.t(region.labelKey)) {
                    ForEach(GeoCoordinateCatalog.presetCities.filter { $0.region == region }) { city in
                        Text(city.label).tag("city:" + city.id)
                    }
                }
            }
        }.frame(width: 172)
    }
    private func createRule(_ connection: LiveConnection,application: Bool,target: String? = nil) {
        do {
            var rule = try application ? RoutingTools.applicationRule(for:connection):RoutingTools.domainRule(for:connection)
            rule.target = target ?? (store.routingTargets.contains(where:{$0.name == connection.policyName}) ? connection.policyName:"DIRECT")
            state.routingRule = rule
        } catch { store.report(error) }
    }
}
