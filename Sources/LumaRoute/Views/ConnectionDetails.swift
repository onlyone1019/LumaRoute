import SwiftUI
import LumaRouteCore

struct ConnectionDetails:View {
    @EnvironmentObject var store:AppStore
    let connection:LiveConnection
    var onClose:(()->Void)? = nil
    let createRule:(Bool)->Void
    private var canRouteApp:Bool { connection.metadata.process?.isEmpty == false || connection.metadata.processPath?.isEmpty == false }
    private var route:String {
        let subscription = RoutingTools.subscription(for:connection,profiles:store.database.profiles,activeID:store.database.activeProfileID)
        let leaf = connection.chains?.first.map(L10n.displayGroupName) ?? L10n.t("connections.unknown_node")
        return [connection.target,connection.rule ?? L10n.t("connections.unknown_rule"),subscription,leaf].joined(separator:" → ")
    }
    var body:some View {
        Panel {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    HStack {
                        Text(L10n.t("connections.details.title")).font(.system(size:17,weight:.semibold))
                        Spacer()
                        if let onClose {
                            Button(action:onClose) {
                                Image(systemName:"xmark").font(.system(size:11,weight:.semibold)).foregroundStyle(.secondary)
                                    .frame(width:24,height:24).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(L10n.t("action.close_details")).accessibilityLabel(L10n.t("connections.details.close"))
                        }
                    }
                    Text(route).font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                    Grid(alignment:.leadingFirstTextBaseline,horizontalSpacing:12,verticalSpacing:8) {
                        row(L10n.t("connections.col.process"),connection.processName)
                        if let path=connection.metadata.processPath,!path.isEmpty {
                            GridRow {
                                Text(path).font(.system(size:11)).foregroundStyle(.tertiary).textSelection(.enabled).gridCellColumns(2)
                            }
                        }
                        if let source=connection.metadata.processSource { row(L10n.t("connections.details.source_kind"),localizedProcessSource(source)) }
                        row(L10n.t("connections.col.target"),connection.target+":"+(connection.metadata.destinationPort ?? ""))
                        if let ip=connection.metadata.destinationIP { row(L10n.t("connections.details.dest_ip"),ip) }
                        row(L10n.t("connections.details.source"),(connection.metadata.sourceIP ?? "")+":"+(connection.metadata.sourcePort ?? ""))
                        row(L10n.t("connections.filter.protocol"),connection.metadata.network ?? L10n.t("common.unknown"))
                        row(L10n.t("connections.details.inbound"),connection.metadata.type ?? L10n.t("common.unknown"))
                        if let start=connection.start { row(L10n.t("connections.details.start_time"),displayTime(start)) }
                    }.font(.system(size:13))
                    RowDivider()
                    VStack(alignment:.leading,spacing:6) {
                        Text(L10n.t("connections.details.matched_rule")).font(.system(size:13,weight:.semibold))
                        Text((connection.rule ?? "")+","+(connection.rulePayload ?? "")).font(.system(size:12)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    VStack(alignment:.leading,spacing:8) {
                        Text(L10n.t("connections.details.proxy_chain")).font(.system(size:13,weight:.semibold))
                        let chain = Array((connection.chains ?? []).reversed().enumerated())
                        ForEach(chain,id:\.offset) { item in
                            HStack(spacing:8) {
                                Circle().fill(item.offset == chain.count-1 ? LumaPalette.accent:Color.secondary.opacity(0.45)).frame(width:7,height:7)
                                Text(L10n.displayGroupName(item.element)).font(.system(size:13))
                            }
                        }
                    }
                    VStack(spacing:8) {
                        Button { createRule(false) } label:{ Text(L10n.t("connections.details.rule_domain")).frame(maxWidth:.infinity) }.disabled(store.busy || store.activeProfile == nil)
                        Button { createRule(true) } label:{ Text(L10n.t("connections.details.rule_app")).frame(maxWidth:.infinity) }.disabled(store.busy || store.activeProfile == nil || !canRouteApp)
                        Button(role:.destructive) { store.closeConnection(connection.id) } label:{ Text(L10n.t("connections.details.close_connection")).foregroundStyle(.red).frame(maxWidth:.infinity) }
                    }.padding(.top,4)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }.frame(width:300)
    }
    private func row(_ title:String,_ value:String)->some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).fixedSize(horizontal:true,vertical:false)
            Text(value).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
        }
    }
    private func localizedProcessSource(_ source: String) -> String {
        if source == ConnectionProcesses.lanDeviceSource { return L10n.t("connections.source.lan_device") }
        if source == "macOS 本机查询" { return L10n.t("connections.source.macos_lookup") }
        return source
    }
    private func displayTime(_ value:String)->String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        guard let date = formatter.date(from:value) else { return value }
        return date.formatted(date:.omitted,time:.standard)
    }
}
