import SwiftUI
import Observation
import UniformTypeIdentifiers
import LumaRouteCore

@Observable @MainActor final class LogsPageState {
    var search=""
    var level="全部级别"
    var source="全部来源"
    var paused=false
    var snapshot:[LogEntry]=[]
    var selection:UUID?
    var exporting=false
    var autoScroll=true
    var exportDocument:DiagnosticsDocument?
    func prepareExport(_ logs:[LogEntry],coreStatus:String = L10n.t("status.not_running")) {
        exportDocument=DiagnosticsDocument(text:VersionInfo.current.diagnostics(logs:logs,coreStatus:coreStatus))
        exporting=true
    }
    func finishExport() { exporting=false; exportDocument=nil }
}

struct LogsPage:View {
    @EnvironmentObject var store:AppStore
    @State private var events = false
    @State var state=LogsPageState()
    var items:[LogEntry] {
        #if PERFORMANCE_REGRESSION
        Probe.logFilters += 1
        #endif
        let logs=state.paused ? state.snapshot:store.logs
        let search=state.search,level=state.level,source=state.source
        guard !search.isEmpty || level != "全部级别" || source != "全部来源" else { return logs }
        return logs.filter { (search.isEmpty || $0.message.localizedCaseInsensitiveContains(search) || $0.source.localizedCaseInsensitiveContains(search)) && (level=="全部级别" || $0.level==level) && (source=="全部来源" || $0.source==source) }
    }
    var body:some View {
        @Bindable var state=state
        let snapshot=items
        return VStack(spacing:16) {
            PageHeader(title:L10n.t("nav.logs"),subtitle:L10n.f("logs.count", snapshot.count)) {
                Button(L10n.t("nm.timeline")) { events = true }
                    .sheet(isPresented:$events) { TimelineSheet(model:store.management) }
                Button { state.snapshot=state.paused ? []:store.logs; state.paused.toggle() } label:{ Label(state.paused ? L10n.t("action.resume") : L10n.t("action.pause"),systemImage:state.paused ? "play":"pause") }
                Button { store.logs=[]; state.snapshot=[] } label:{ Label(L10n.t("action.clear"),systemImage:"trash") }
                Button { state.prepareExport(store.logs,coreStatus:store.coreVersion) } label:{ Label(L10n.t("logs.export_diagnostics"),systemImage:"square.and.arrow.up") }
            }
            HStack(spacing:12) {
                SearchField(placeholder:L10n.t("logs.search_placeholder"),text:$state.search)
                LumaPicker(L10n.t("logs.filter.level"),selection:$state.level,value:["info":L10n.t("logs.level.info"),"warning":L10n.t("logs.level.warning"),"error":L10n.t("logs.level.error"),"全部级别":L10n.t("logs.filter.all_levels")][state.level] ?? state.level) { Text(L10n.t("logs.filter.all_levels")).tag("全部级别"); Text(L10n.t("logs.level.info")).tag("info"); Text(L10n.t("logs.level.warning")).tag("warning"); Text(L10n.t("logs.level.error")).tag("error") }.frame(width:165)
                LumaPicker(L10n.t("logs.filter.source"),selection:$state.source,value:state.source == "全部来源" ? L10n.t("logs.filter.all_sources") : state.source) {
                    Text(L10n.t("logs.filter.all_sources")).tag("全部来源")
                    ForEach(Array(Set(store.logs.map(\.source))).sorted(),id:\.self) { Text($0).tag($0) }
                }.frame(width:165)
                Toggle(L10n.t("logs.auto_scroll"),isOn:$state.autoScroll).toggleStyle(.checkbox).fixedSize()
            }
            VStack(spacing:0) {
                HStack(spacing:12) {
                    Text(L10n.t("logs.col.time")).frame(width:72,alignment:.leading)
                    Text(L10n.t("logs.col.level")).frame(width:92,alignment:.leading)
                    Text(L10n.t("logs.col.source")).frame(width:120,alignment:.leading)
                    Text(L10n.t("logs.col.message")).frame(maxWidth:.infinity,alignment:.leading)
                }.font(.system(size:12)).foregroundStyle(.secondary).padding(.horizontal,16).padding(.top,12).padding(.bottom,4)
                list(snapshot)
            }
            .background(LumaPalette.card,in:RoundedRectangle(cornerRadius:LumaPalette.cardRadius,style:.continuous))
            .clipShape(RoundedRectangle(cornerRadius:LumaPalette.cardRadius,style:.continuous))
            if let id=state.selection,let entry=snapshot.first(where:{$0.id == id}) {
                Panel {
                    VStack(alignment:.leading,spacing:12) {
                        HStack {
                            Text(L10n.t("logs.details.title")).font(.system(size:14,weight:.semibold))
                            Spacer()
                            Button { state.selection = nil } label: {
                                Image(systemName:"xmark").font(.system(size:11,weight:.semibold)).foregroundStyle(.secondary)
                                    .frame(width:24,height:24).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(L10n.t("action.close_details")).accessibilityLabel(L10n.t("logs.details.close"))
                        }
                        Text(entry.message).font(.system(size:13)).textSelection(.enabled)
                        HStack { Spacer(); Button(L10n.t("logs.copy_details")) { copy(entry) } }
                    }
                }
            }
            HStack(spacing:6) { Image(systemName:"info.circle").foregroundStyle(.secondary); Text(L10n.t("logs.redaction_hint")).font(.system(size:12)).foregroundStyle(.secondary); Spacer() }
        }.fileExporter(isPresented:$state.exporting,document:state.exportDocument,contentTypes:[.plainText],defaultFilename:"LumaRoute-diagnostics.txt") { result in
            state.finishExport()
            if case .failure(let e)=result { store.report(e) }
        } onCancellation: { state.finishExport() }
    }
    private func list(_ snapshot:[LogEntry])->some View {
        @Bindable var state=state
        return LogsTableView(rows:snapshot,selection:$state.selection,followsTail:state.autoScroll && !state.paused)
    }

    private func copy(_ entry:LogEntry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.message,forType:.string)
        store.notice = L10n.t("logs.copied_notice")
    }
}
struct DiagnosticsDocument:FileDocument {
    static var readableContentTypes:[UTType] { [.plainText] }
    var text:String
    init(text:String) { self.text=Redactor.clean(text) }
    init(configuration:ReadConfiguration)throws { text=String(data:configuration.file.regularFileContents ?? Data(),encoding:.utf8) ?? "" }
    func fileWrapper(configuration:WriteConfiguration)throws->FileWrapper { FileWrapper(regularFileWithContents:Data(text.utf8)) }
}
