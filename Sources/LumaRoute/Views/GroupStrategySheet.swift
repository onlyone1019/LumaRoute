import SwiftUI
import LumaRouteCore

struct GroupStrategySheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let group: ProxyNode
    @State private var draft: GroupStrategy
    @State private var failure: String?
    init(group: ProxyNode, draft: GroupStrategy) { self.group = group; _draft = State(initialValue:draft) }
    private var regionOptions: [ProxyRegion] {
        let names = (group.all ?? []).compactMap { store.proxies[$0] }.filter { !$0.isGroup }.map(\.name)
        let detected = ProxyRegion.available(in: names)
        let base = detected.isEmpty ? ProxyRegion.allCases : detected
        if let current = ProxyRegion.matching(filter: draft.candidateFilter), !base.contains(current) {
            return base + [current]
        }
        return base
    }
    private var candidateScopeLabel: String {
        if draft.candidateFilter.isEmpty { return L10n.t("strategy_sheet.all_nodes") }
        if let region = ProxyRegion.matching(filter: draft.candidateFilter) { return L10n.f("strategy_sheet.region_only", region.label) }
        return L10n.t("strategy_sheet.custom_filter")
    }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            VStack(alignment:.leading,spacing:4) {
                Text(L10n.t("strategy_sheet.title")).font(.title2.bold())
                Text(L10n.displayGroupName(group.name)).font(.system(size:14)).foregroundStyle(.secondary)
            }
            SettingsGroup {
                NativeRow(title:L10n.t("strategy_sheet.mode")) { LumaPicker(L10n.t("strategy_sheet.mode"),selection:$draft.mode,value:draft.mode.label) { ForEach(GroupStrategyMode.allCases) { Text($0.label).tag($0) } }.frame(width:220) }
                if draft.mode != .subscription {
                    RowDivider()
                    NativeRow(title:L10n.t("strategy_sheet.candidates")) {
                        LumaPicker(L10n.t("strategy_sheet.candidates"),selection:$draft.candidateFilter,value:candidateScopeLabel) {
                            Text(L10n.t("strategy_sheet.all_nodes")).tag("")
                            ForEach(regionOptions) { region in
                                Text(L10n.f("strategy_sheet.region_only", region.label)).tag(region.pattern)
                            }
                            if !draft.candidateFilter.isEmpty && ProxyRegion.matching(filter: draft.candidateFilter) == nil {
                                Text(L10n.t("strategy_sheet.custom_filter")).tag(draft.candidateFilter)
                            }
                        }.frame(width:220)
                    }
                    RowDivider()
                    NativeRow(title:L10n.t("strategy_sheet.interval")) { Stepper(L10n.f("unit.seconds", draft.interval),value:$draft.interval,in:10...3600,step:10).fixedSize().accessibilityLabel(L10n.t("strategy_sheet.interval")).accessibilityValue(L10n.f("unit.seconds", draft.interval)) }
                    if draft.mode == .lowestLatency {
                        RowDivider()
                        NativeRow(title:L10n.t("strategy_sheet.tolerance")) { Stepper("\(draft.tolerance) ms",value:$draft.tolerance,in:0...1000,step:10).fixedSize().accessibilityLabel(L10n.t("strategy_sheet.tolerance")).accessibilityValue("\(draft.tolerance) ms") }
                    }
                }
            }
            if draft.mode != .subscription {
                VStack(alignment:.leading,spacing:4) {
                    Text(draft.mode == .lowestLatency ? L10n.t("strategy_sheet.latency_hint") : L10n.t("strategy_sheet.fallback_hint"))
                    Text(L10n.f("strategy_sheet.test_url", store.database.settings.testURL))
                }.font(.system(size:12)).foregroundStyle(.secondary)
            }
            Text(L10n.t("strategy_sheet.scope_note")).font(.system(size:12)).foregroundStyle(.secondary)
            if let failure { Text(failure).font(.system(size:12)).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.t("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.t("strategy_sheet.apply")) {
                    let strategy = draft
                    store.perform {
                        do { try await store.saveStrategy(strategy); dismiss() }
                        catch { failure = Redactor.clean(error.localizedDescription) }
                    }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width:550).disabled(store.busy)
    }
}
