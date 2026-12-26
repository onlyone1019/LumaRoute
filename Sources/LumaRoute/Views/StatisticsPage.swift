import SwiftUI
import LumaRouteCore

struct ShortcutSetting: View {
    @ObservedObject var model: NetworkManager
    var body: some View {
        NativeRow(title:L10n.t("nm.hotkey"),detail:model.shortcutError ? L10n.t("status.failed") : "⌃⌥⌘L") {
            Toggle(L10n.t("nm.hotkey"),isOn:$model.preferences.shortcut).labelsHidden().toggleStyle(.switch)
        }
    }
}

struct UsageSettings: View {
    @ObservedObject var model: NetworkManager
    @State private var confirm = false
    var body: some View {
        NativeRow(title:L10n.t("nm.collect")) {
            Button(role:.destructive) { confirm = true } label: { Image(systemName:"trash") }
                .buttonStyle(.plain).help(L10n.t("nm.clear"))
            Toggle(L10n.t("nm.collect"),isOn:$model.preferences.collect).labelsHidden().toggleStyle(.switch)
        }.help(L10n.t("nm.privacy")).alert(L10n.t("nm.clear"),isPresented:$confirm) {
            Button(L10n.t("action.cancel"),role:.cancel) {}
            Button(L10n.t("nm.remove"),role:.destructive) { Task { await model.clearHistory() } }
        }
        if model.preferences.collect {
            RowDivider()
            UsageReminder(limit:$model.preferences.budgetGB)
        }
    }
}

private struct UsageReminder: View {
    @Binding var limit: Int
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var parsedLimit: Int? {
        if draft.isEmpty { return 0 }
        guard let value = Int(draft), (0...10000).contains(value) else { return nil }
        return value
    }

    private func commit() {
        if let value = parsedLimit { limit = value }
        draft = limit == 0 ? "" : String(limit)
    }

    var body: some View {
        NativeRow(title:L10n.t("nm.budget"),detail:parsedLimit == nil ? L10n.t("nm.invalidBudget") : nil) {
            if limit > 0 {
                Button(L10n.t("nm.turnOff")) {
                    draft = ""
                    limit = 0
                    focused = false
                }.buttonStyle(.link)
            }
            TextField(L10n.t("nm.alertOff"),text:$draft)
                .accessibilityLabel(L10n.t("nm.budget"))
                .multilineTextAlignment(.trailing).textFieldStyle(LumaTextFieldStyle()).frame(width:100)
                .focused($focused)
                .onSubmit { commit(); focused = false }
                .onChange(of:focused) { if !focused { commit() } }
            Text("GB").opacity(focused || limit > 0 ? 1 : 0)
            Stepper(L10n.t("nm.budget"),value:$limit,in:0...10000).labelsHidden()
        }
        .onChange(of:limit,initial:true) { draft = limit == 0 ? "" : String(limit) }
        .onDisappear { if focused { commit() } }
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
            let history = visible.contains { $0.quality.count > 0 }
            HStack {
                SearchField(placeholder:L10n.t("nm.tags"),text:$search)
                if !model.records.samples.isEmpty {
                    LumaSegmentedControl(L10n.t("nm.range"),selection:$period,options:[
                        .init("24 h",value:1),.init(L10n.t("nm.week"),value:7)
                    ])
                }
                if store.testRunning {
                    Text("\(store.testProgress)/\(store.testTotal)").monospacedDigit()
                    Button(L10n.t("diag.sheet.cancel_check")) { store.cancelTests() }
                } else {
                    Button(L10n.f("nm.testCount",visible.count)) { store.testNodes(visible.map(\.node)) }
                        .disabled(!store.coreReady || store.busy || visible.isEmpty)
                        .help(L10n.t(store.coreReady ? "nm.testVisible" : "check.offline"))
                }
            }
            ScrollView {
                LazyVStack(spacing:0,pinnedViews:[.sectionHeaders]) {
                    Section {
                        if visible.isEmpty {
                            Text(L10n.t(search.isEmpty ? "node_picker.empty" : "node_picker.no_match"))
                                .frame(maxWidth:.infinity).padding(.vertical,24).foregroundStyle(.secondary)
                        }
                        ForEach(visible) { row in
                            HStack(spacing:8) {
                                Button {
                                    model.preferences.notes[model.key(row.id),default:NodeNote()].favorite.toggle()
                                } label: { Image(systemName:row.note.favorite ? "star.fill" : "star") }
                                    .buttonStyle(.plain).help(L10n.t("nm.favorite"))
                                VStack(alignment:.leading) {
                                    Text(row.id).lineLimit(2).truncationMode(.middle).help(row.id)
                                    if !row.note.tags.isEmpty || !row.note.note.isEmpty {
                                        Text(row.note.tags+"  "+row.note.note).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                .frame(maxWidth:.infinity,alignment:.leading)
                                LatencyChip(delay:row.node.delay,failed:row.node.history?.last?.delay == 0)
                                    .frame(width:76)
                                if history {
                                    let q = row.quality
                                    Text(verbatim:String(q.count)).frame(width:48)
                                    Text(verbatim:q.count == 0 ? "—" : String(q.percent)+"%").frame(width:58)
                                    Group {
                                        if q.count == 0 { Text("—") }
                                        else { LatencyChip(delay:q.latency,failed:q.latency == nil) }
                                    }.frame(width:76)
                                    Text(verbatim:q.jitter.map { String($0)+" ms" } ?? "—").frame(width:60)
                                }
                                Button { editing = row.node } label: { Image(systemName:"pencil") }
                                    .buttonStyle(.plain).frame(width:18).help(L10n.t("nm.editNote"))
                                    .accessibilityLabel(L10n.t("nm.editNote")+" "+row.id)
                            }.monospacedDigit().padding(.vertical,11).padding(.horizontal,16)
                            RowDivider().padding(.horizontal,16)
                        }
                    } header: {
                        HStack(spacing:8) {
                            Text(L10n.t("nm.node")).padding(.leading,24)
                            Spacer()
                            Text(L10n.t("nm.latest")).frame(width:76)
                            if history {
                                Text(L10n.t("nm.samples")).frame(width:48)
                                Text(L10n.t("nm.success")).frame(width:58)
                                Text(L10n.t("nm.mean")).frame(width:76)
                                Text(L10n.t("nm.jitter")).frame(width:60)
                            }
                            Color.clear.frame(width:18,height:1)
                        }.font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
                            .padding(.vertical,10).padding(.horizontal,16).frame(maxWidth:.infinity)
                            .background(LumaPalette.card).background(.background).help(L10n.t("nm.metrics"))
                    }
                }.background(LumaPalette.card).clipShape(RoundedRectangle(cornerRadius:LumaPalette.cardRadius))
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
