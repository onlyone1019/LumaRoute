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
        if draft.candidateFilter.isEmpty { return "全部代理节点" }
        if let region = ProxyRegion.matching(filter: draft.candidateFilter) { return "仅\(region.label)节点" }
        return "自定义筛选"
    }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            VStack(alignment:.leading,spacing:4) {
                Text("策略设置").font(.title2.bold())
                Text(group.name).font(.system(size:14)).foregroundStyle(.secondary)
            }
            SettingsGroup {
                NativeRow(title:"选择方式") { LumaPicker("选择方式",selection:$draft.mode,value:draft.mode.label) { ForEach(GroupStrategyMode.allCases) { Text($0.label).tag($0) } }.frame(width:220) }
                if draft.mode != .subscription {
                    RowDivider()
                    NativeRow(title:"候选范围") {
                        LumaPicker("候选范围",selection:$draft.candidateFilter,value:candidateScopeLabel) {
                            Text("全部代理节点").tag("")
                            ForEach(regionOptions) { region in
                                Text("仅\(region.label)节点").tag(region.pattern)
                            }
                            if !draft.candidateFilter.isEmpty && ProxyRegion.matching(filter: draft.candidateFilter) == nil {
                                Text("自定义筛选").tag(draft.candidateFilter)
                            }
                        }.frame(width:220)
                    }
                    RowDivider()
                    NativeRow(title:"测试间隔") { Stepper("\(draft.interval) 秒",value:$draft.interval,in:10...3600,step:10).fixedSize().accessibilityLabel("测试间隔").accessibilityValue("\(draft.interval) 秒") }
                    if draft.mode == .lowestLatency {
                        RowDivider()
                        NativeRow(title:"切换容差") { Stepper("\(draft.tolerance) ms",value:$draft.tolerance,in:0...1000,step:10).fixedSize().accessibilityLabel("切换容差").accessibilityValue("\(draft.tolerance) 毫秒") }
                    }
                }
            }
            if draft.mode != .subscription {
                VStack(alignment:.leading,spacing:4) {
                    Text(draft.mode == .lowestLatency ? "定时测试候选节点。新节点的延迟改善超过容差时才切换，避免频繁跳动。" : "按原候选顺序优先使用第一个可用节点；当前节点不可用时切换到下一个。")
                    Text("测试目标：\(store.database.settings.testURL)")
                }.font(.system(size:12)).foregroundStyle(.secondary)
            }
            Text("仅对当前订阅的这个组生效。组名与其他组的引用关系保留；自动候选排除直连和策略组。选回“保持订阅策略”可恢复原分组。").font(.system(size:12)).foregroundStyle(.secondary)
            if let failure { Text(failure).font(.system(size:12)).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用策略") {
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
