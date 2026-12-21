import SwiftUI
import LumaRouteCore

struct CheckDetail: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: ServiceCheckManager
    let key: CheckKey
    let result: ProbeResult
    let close: () -> Void

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                CheckServiceIcon(service:key.service,size:24)
                Text(key.service.title).font(.system(size:14,weight:.semibold))
                Spacer()
                Button { close() } label: { Image(systemName:"xmark") }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L10n.t("action.close"))
            }
            Text(result.verdict.status.title).foregroundStyle(result.verdict.status.checkColor).fontWeight(.medium)
            Text(L10n.t("check.reason."+result.verdict.evidence)).fixedSize(horizontal:false,vertical:true)
            RowDivider()
            VStack(alignment:.leading,spacing:5) {
                Text(verbatim:([key.service.host,result.http.map { "HTTP \($0)" },result.milliseconds.map { "\($0) ms" }]
                    .compactMap { $0 }.joined(separator:"  ·  ")))
                if let target = key.target { Text(L10n.f("check.target",target.title)) }
                if let rule = result.rule { Text(L10n.f("check.rule",rule)) }
                Text(result.path.isEmpty ? L10n.t("check.noTrace") : result.path.map(L10n.displayGroupName).joined(separator:" → "))
                if let region = result.verdict.region { Text(L10n.f("check.country",region)) }
                HStack {
                    Text(result.date,style:.date); Text(result.date,style:.time)
                    if model.reused.contains(key) { Text(L10n.t("check.cached")) }
                }
            }.font(.system(size:12)).foregroundStyle(.secondary).textSelection(.enabled)
            Text(L10n.t("check.privacy")).font(.system(size:12)).foregroundStyle(.secondary)
            Button(L10n.t("check.retest")) { close(); model.start(store,only:key) }
                .disabled(model.running || !store.coreReady || store.busy)
        }.font(.system(size:13)).padding(18).frame(width:340)
    }

}
