import SwiftUI
import Observation
import LumaRouteCore

@Observable @MainActor final class ConnectionsPageState {
    var search=""
    var selection:String?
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
            PageHeader(title:"连接",subtitle:"\(snapshot.count) 个连接") {
                StatusPill(text:state.paused ? "已暂停刷新" : store.coreReady ? "实时更新":"未连接内核",color:state.paused ? .orange : store.coreReady ? .green:.secondary)
                Button {
                    if state.paused {
                        state.paused = false
                        state.snapshot = []
                    } else {
                        state.snapshot = store.connections
                        state.paused = true
                    }
                } label: { Label(state.paused ? "继续":"暂停",systemImage:state.paused ? "play":"pause") }
                Button("刷新") {
                    Task {
                        await store.refreshConnectionsSnapshot()
                        if state.paused { state.snapshot = store.connections }
                    }
                }.disabled(store.busy || !store.coreReady)
                Button("关闭全部") { confirmingCloseAll = true }.disabled(store.connections.isEmpty)
            }
            HStack(spacing:12) {
                SearchField(placeholder:"搜索域名、进程、IP 或规则",text:$state.search)
                LumaPicker("协议",selection:$state.network,value:state.network == "all" ? "全部协议":state.network.uppercased()) { Text("全部协议").tag("all"); Text("TCP").tag("tcp"); Text("UDP").tag("udp") }.frame(width:155)
                LumaPicker("策略",selection:$state.policy,value:state.policy == "all" ? "全部策略":state.policy) { Text("全部策略").tag("all"); ForEach(policies,id:\.self) { Text($0).tag($0) } }.frame(width:190)
            }
            HStack(spacing:14) {
                table(snapshot)
                if let connection=snapshot.first(where:{$0.id == state.selection}) { ConnectionDetails(connection:connection,onClose:{ state.selection = nil }) { createRule(connection,application:$0) } }
            }
        }.sheet(item:$state.routingRule) { RoutingRuleSheet(rule:$0,profileID:store.database.activeProfileID) }
        .alert("关闭全部 \(store.connections.count) 个连接？",isPresented:$confirmingCloseAll) {
            Button("取消",role:.cancel) {}
            Button("关闭全部",role:.destructive) { store.closeConnection(nil) }
        } message: {
            Text("正在进行的下载或长连接会被中断，应用通常会重新建立连接。")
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
                EmptyMessage(icon:"network",title:store.connections.isEmpty ? "暂无连接":"没有匹配的连接",detail:store.connections.isEmpty ? "应用通过 LumaRoute 联网后，连接会显示在这里。":"试试其他关键词、协议或策略。")
            }
        }
        .background(LumaPalette.card,in:RoundedRectangle(cornerRadius:LumaPalette.cardRadius,style:.continuous))
        .clipShape(RoundedRectangle(cornerRadius:LumaPalette.cardRadius,style:.continuous))
    }
    private func createRule(_ connection: LiveConnection,application: Bool,target: String? = nil) {
        do {
            var rule = try application ? RoutingTools.applicationRule(for:connection):RoutingTools.domainRule(for:connection)
            rule.target = target ?? (store.routingTargets.contains(where:{$0.name == connection.policyName}) ? connection.policyName:"DIRECT")
            state.routingRule = rule
        } catch { store.report(error) }
    }
}
