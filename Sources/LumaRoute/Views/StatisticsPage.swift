import SwiftUI
import LumaRouteCore

struct ManagementSettings: View {
    @ObservedObject var model: NetworkManager
    @State private var confirm = false
    var body: some View {
        NativeRow(title:L10n.t("nm.hotkey"),detail:model.shortcutError ? L10n.t("status.failed") : "⌃⌥⌘L") {
            Toggle(L10n.t("nm.hotkey"),isOn:$model.preferences.shortcut).labelsHidden().toggleStyle(.switch)
        }
        RowDivider()
        NativeRow(title:L10n.t("nm.collect"),detail:L10n.t("nm.historyHint")) {
            Button(role:.destructive) { confirm = true } label: { Image(systemName:"trash") }
                .buttonStyle(.plain).help(L10n.t("nm.clear"))
            Toggle(L10n.t("nm.collect"),isOn:$model.preferences.collect).labelsHidden().toggleStyle(.switch)
        }.alert(L10n.t("nm.clear"),isPresented:$confirm) {
            Button(L10n.t("action.cancel"),role:.cancel) {}
            Button(L10n.t("nm.remove"),role:.destructive) { Task { await model.clearHistory() } }
        }
    }
}

struct StatisticsPage: View {
    @ObservedObject var model: NetworkManager
    @State private var period = 7
    @State private var dimension = "app"
    private var days: [UsageDay] {
        let first = Calendar.current.date(byAdding:.day,value:1-period,to:Calendar.current.startOfDay(for:Date()))!
        return model.records.days.filter { $0.date >= first }
    }
    private func size(_ bytes: Int64) -> String {
        bytes == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount:bytes,countStyle:.decimal)
    }
    private var ranking: [(key:String,value:Int64)] {
        var sums = [String:Int64]()
        for day in days {
            for (key,value) in day.ranking[dimension] ?? [:] { sums[key,default:0] += value }
        }
        return sums.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
    }
    var body: some View {
        VStack(spacing:16) {
            PageHeader(title:L10n.t("nm.stats")) {
                LumaSegmentedControl(L10n.t("nm.range"),selection:$period,options:[
                    .init(L10n.t("nm.today"),value:1),.init(L10n.t("nm.week"),value:7),.init(L10n.t("nm.month"),value:30)
                ])
            }
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    SettingsGroup {
                        NativeRow(title:L10n.t("nm.collect"),detail:L10n.t("nm.privacy")) {
                            Toggle(L10n.t("nm.collect"),isOn:$model.preferences.collect).labelsHidden().toggleStyle(.switch)
                        }
                        RowDivider()
                        NativeRow(title:L10n.t("nm.budget")) {
                            Text(verbatim:model.preferences.budgetGB == 0 ? "—" : "\(model.preferences.budgetGB) GB")
                            Stepper(L10n.t("nm.budget"),value:$model.preferences.budgetGB,in:0...10000).labelsHidden()
                        }
                    }
                    let upload = days.reduce(Int64(0)) { $0+$1.upload }
                    let download = days.reduce(Int64(0)) { $0+$1.download }
                    HStack {
                        metric("nm.total",upload+download)
                        metric("nm.down",download)
                        metric("nm.up",upload)
                    }
                    if days.isEmpty {
                        Label(L10n.t(model.preferences.collect ? "nm.awaiting" : "nm.startRecording"),systemImage:"chart.bar")
                            .font(.system(size:13)).foregroundStyle(.secondary).padding(.vertical,10)
                    } else {
                        if period > 1 {
                            UsageTrend(days:days,count:period,budgetGB:model.preferences.budgetGB)
                        }
                        LumaSegmentedControl(L10n.t("nm.stats"),selection:$dimension,options:[
                            .init(L10n.t("nm.app"),value:"app"),.init(L10n.t("nm.node"),value:"node"),
                            .init(L10n.t("nav.subscriptions"),value:"profile"),.init(L10n.t("nm.route"),value:"route")
                        ])
                        Text(L10n.t("nm.sampleHint")).foregroundStyle(.secondary).font(.system(size:12))
                        LazyVStack(spacing:0) {
                            let totals = ranking
                            if totals.isEmpty {
                                Text(L10n.t("nm.noSamples")).foregroundStyle(.secondary).padding(.vertical,14)
                            }
                            ForEach(totals.prefix(50),id:\.key) { row in
                                NativeRow(title:row.key,compact:true) { Text(size(row.value)).monospacedDigit() }
                                RowDivider()
                            }
                        }.padding(.horizontal,16).background(LumaPalette.card,in:RoundedRectangle(cornerRadius:14))
                    }
                }
            }
        }.font(.system(size:13))
    }
    private func metric(_ title: String,_ bytes: Int64) -> some View {
        Panel {
            VStack(alignment:.leading,spacing:6) {
                Text(L10n.t(title)).foregroundStyle(.secondary)
                Text(size(bytes)).font(.title2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
        }
    }
}

struct TimelineSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: NetworkManager
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(L10n.t("nm.events")).font(.title2.bold())
            ScrollView {
                LazyVStack(alignment:.leading,spacing:12) {
                    ForEach(model.records.events) { event in
                        HStack(alignment:.center,spacing:12) {
                            let kind = event.kind ?? .general
                            Image(systemName:kind.rawValue)
                                .foregroundStyle(kind == .warning ? Color.orange : LumaPalette.accent)
                                .frame(width:30,height:30).background(LumaPalette.tile,in:Circle())
                            Text(event.date,format:.dateTime.month().day().hour().minute().second().locale(L10n.currentLocale))
                                .font(.system(size:12)).monospacedDigit().foregroundStyle(.secondary).frame(width:155,alignment:.leading)
                            Text(event.text).textSelection(.enabled)
                        }
                        RowDivider()
                    }
                }
            }.overlay {
                if model.records.events.isEmpty {
                    Label(L10n.t("nm.noData"),systemImage:"clock.arrow.circlepath").foregroundStyle(.secondary)
                }
            }
            Button(L10n.t("action.close")) { dismiss() }.keyboardShortcut(.cancelAction)
        }.font(.system(size:13)).padding(24).frame(width:630,height:480)
    }
}

struct QualityPage: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject var model: NetworkManager
    let nodes: [ProxyNode]
    @State private var search = ""
    @State private var editing: ProxyNode?
    @State private var period = 7
    private struct Row: Identifiable {
        let node: ProxyNode
        let note: NodeNote
        let quality: NodeQuality
        var id: String { node.name }
    }
    private var rows: [Row] {
        let start = Date().addingTimeInterval(-86400*Double(period))
        return nodes.compactMap { node -> Row? in
            guard ProbeTarget.candidate(node,chains:store.activeProfile?.proxyChains ?? []) != nil else { return nil }
            let key = model.key(node.name)
            let info = model.preferences.notes[key] ?? NodeNote()
            guard search.isEmpty || [node.name,info.tags,info.note].contains(where:{ $0.localizedCaseInsensitiveContains(search) }) else { return nil }
            let samples = (model.records.samples[key] ?? []).filter { $0.date >= start }
            return Row(node:node,note:info,quality:NodeQuality(samples))
        }.sorted { a,b in
            if a.note.favorite != b.note.favorite { return a.note.favorite }
            if a.quality.percent != b.quality.percent { return a.quality.percent > b.quality.percent }
            if a.quality.latency == b.quality.latency { return a.id < b.id }
            return (a.quality.latency ?? Int.max) < (b.quality.latency ?? Int.max)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            let visible = rows
            HStack {
                SearchField(placeholder:L10n.t("nm.tags"),text:$search)
                LumaSegmentedControl(L10n.t("nm.range"),selection:$period,options:[
                    .init("24 h",value:1),.init(L10n.t("nm.week"),value:7)
                ])
                if store.testRunning {
                    Text("\(store.testProgress)/\(store.testTotal)").monospacedDigit()
                    Button(L10n.t("diag.sheet.cancel_check")) { store.cancelTests() }
                } else {
                    Button(L10n.t("proxies.test_all")) { store.testNodes(visible.map(\.node)) }
                        .disabled(!store.coreReady || store.busy || visible.isEmpty || !model.preferences.collect)
                        .help(L10n.t(model.preferences.collect ? "nm.metrics" : "nm.startRecording"))
                }
            }
            HStack {
                Toggle(L10n.t("nm.collect"),isOn:$model.preferences.collect).toggleStyle(.checkbox)
                if !model.preferences.collect {
                    Text(L10n.t("nm.recordFirst")).font(.system(size:12)).foregroundStyle(.secondary)
                }
            }
            HStack(spacing:12) {
                Text(L10n.t("nm.node")).padding(.leading,28)
                Spacer()
                Text(L10n.t("nm.samples")).frame(width:60)
                Text(L10n.t("nm.success")).frame(width:72)
                Text(L10n.t("nm.mean")).frame(width:88)
                Text(L10n.t("nm.jitter")).frame(width:74)
                Color.clear.frame(width:18,height:1)
            }.font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
                .padding(.horizontal,16).help(L10n.t("nm.metrics"))
            ScrollView {
                LazyVStack(spacing:0) {
                    if visible.isEmpty {
                        Text(L10n.t(search.isEmpty ? "node_picker.empty" : "node_picker.no_match"))
                            .frame(maxWidth:.infinity).padding(.vertical,24).foregroundStyle(.secondary)
                    }
                    ForEach(visible) { row in
                        HStack(spacing:12) {
                            Button {
                                model.preferences.notes[model.key(row.id),default:NodeNote()].favorite.toggle()
                            } label: { Image(systemName:row.note.favorite ? "star.fill" : "star") }
                                .buttonStyle(.plain).help(L10n.t("nm.favorite"))
                            VStack(alignment:.leading) {
                                Text(row.id).lineLimit(1).truncationMode(.middle).help(row.id)
                                if !row.note.tags.isEmpty || !row.note.note.isEmpty {
                                    Text(row.note.tags+"  "+row.note.note).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                            let q = row.quality
                            Text(verbatim:String(q.count)).frame(width:60)
                            Text(verbatim:q.count == 0 ? "—" : String(q.percent)+"%").frame(width:72)
                            Group {
                                if q.count == 0 { Text("—") }
                                else { LatencyChip(delay:q.latency,failed:q.latency == nil) }
                            }.frame(width:88)
                            Text(verbatim:q.jitter.map { String($0)+" ms" } ?? "—").frame(width:74)
                            Button { editing = row.node } label: { Image(systemName:"pencil") }
                                .buttonStyle(.plain).frame(width:18).help(L10n.t("nm.editNote"))
                                .accessibilityLabel(L10n.t("nm.editNote")+" "+row.id)
                        }.monospacedDigit().padding(.vertical,11)
                        RowDivider()
                    }
                }.padding(.horizontal,16).background(LumaPalette.card,in:RoundedRectangle(cornerRadius:14))
            }
        }.font(.system(size:13))
        .sheet(item:$editing) { node in
            NodeNoteEditor(name:node.name,note:model.preferences.notes[model.key(node.name)] ?? NodeNote()) {
                model.preferences.notes[model.key(node.name)] = $0
            }
        }.onChange(of:store.database.activeProfileID) { editing = nil }
    }
}

struct NodeNoteEditor: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    @State var note: NodeNote
    let save: (NodeNote) -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(name).font(.title2.bold()).lineLimit(2).truncationMode(.middle).help(name)
            SettingsGroup {
                NativeRow(title:L10n.t("nm.tag")) { TextField(L10n.t("nm.tag"),text:$note.tags).frame(width:280) }
                RowDivider()
                NativeRow(title:L10n.t("nm.note")) { TextField(L10n.t("nm.note"),text:$note.note).frame(width:280) }
            }.textFieldStyle(LumaTextFieldStyle())
            if note.tags.count > 120 || note.note.count > 500 {
                Text(L10n.t("nm.noteLimit")).font(.system(size:12)).foregroundStyle(.orange)
            }
            HStack {
                Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.t("nm.save")) { save(note); dismiss() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(note.tags.count > 120 || note.note.count > 500)
            }
        }.padding(24).frame(width:500)
    }
}
