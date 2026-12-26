import SwiftUI
import LumaRouteCore

struct OverviewTraffic: View {
    @EnvironmentObject private var store: AppStore
    @State var period = 0

    var body: some View {
        Panel(padding:20) {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    Text(L10n.t("nm.stats")).font(.system(size:15,weight:.semibold))
                    Spacer()
                    LumaSegmentedControl(L10n.t("nm.range"),selection:$period,options:[
                        .init(L10n.t("traffic.live"),value:0),.init(L10n.t("nm.today"),value:1),
                        .init(L10n.t("nm.week"),value:7),.init(L10n.t("nm.month"),value:30)
                    ])
                }
                if period == 0 {
                    live
                } else {
                    TrafficHistory(model:store.management,period:period,coreReady:store.coreReady)
                }
            }
        }
    }

    private var live: some View {
        HStack(spacing:24) {
            VStack(alignment:.leading,spacing:20) {
                rateBlock(L10n.t("traffic.download"),rate:store.traffic.down,total:store.traffic.downTotal ?? 0,color:LumaPalette.accent)
                rateBlock(L10n.t("traffic.upload"),rate:store.traffic.up,total:store.traffic.upTotal ?? 0,color:LumaPalette.upload)
            }.frame(width:190,alignment:.leading)
            TrafficGraph(samples:store.trafficHistory).frame(height:168)
        }
    }

    private func rateBlock(_ title:String,rate:Int64,total:Int64,color:Color)->some View {
        VStack(alignment:.leading,spacing:4) {
            HStack(spacing:6) { Circle().fill(color).frame(width:8,height:8); Text(title).font(.system(size:12)).foregroundStyle(.secondary) }
            RateText(text:Format.rate(rate))
            Text(L10n.f("traffic.session_total", Format.bytes(total))).font(.system(size:12)).foregroundStyle(.secondary)
        }
    }
}

/// Large number with a small unit, split at the first space of the formatted rate.
private struct RateText:View {
    var text:String
    var body:some View {
        let split = text.firstIndex(where:{ $0.isWhitespace })
        HStack(alignment:.firstTextBaseline,spacing:4) {
            Text(split.map { String(text[..<$0]) } ?? text).font(.system(size:28,weight:.semibold)).monospacedDigit()
            Text(split.map { String(text[text.index(after:$0)...]) } ?? "").font(.system(size:13,weight:.medium)).foregroundStyle(.secondary)
        }
    }
}

struct TrafficHistory: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject var model: NetworkManager
    let period: Int
    let coreReady: Bool
    @State var expanded = false
    @State private var dimension = "app"

    private func openSettings() {
        store.settingsTab = "通用"
        store.page = .settings
    }

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for:Date())
        let first = calendar.startOfDay(for:calendar.date(byAdding:.day,value:1-period,to:today) ?? today)
        let end = calendar.startOfDay(for:calendar.date(byAdding:.day,value:1,to:today) ?? Date())
        let days = model.records.days.filter { (first..<end).contains($0.startOfDay(in:calendar)) }
        let recording = model.preferences.collect
        let budget = recording ? model.preferences.budgetGB : 0
        VStack(alignment:.leading,spacing:16) {
            if days.isEmpty {
                VStack(spacing:10) {
                    Image(systemName:"chart.bar").font(.system(size:24)).foregroundStyle(.secondary)
                    Text(L10n.t(recording ? (coreReady ? "nm.awaiting" : "check.offline") : "nm.startRecording"))
                        .foregroundStyle(.secondary)
                    if !recording {
                        Button(L10n.t("traffic.settings"),action:openSettings).buttonStyle(.link)
                    }
                }.frame(maxWidth:.infinity,minHeight:168)
            } else {
                let upload = days.reduce(Int64(0)) { $0+$1.upload }
                let download = days.reduce(Int64(0)) { $0+$1.download }
                HStack(spacing:16) {
                    metric("nm.total",upload+download)
                    metric("nm.down",download)
                    metric("nm.up",upload)
                }
                if period > 1 {
                    UsageTrend(days:days,count:period,budgetGB:budget)
                } else if budget > 0 {
                    let fraction = Double(upload+download)/(Double(budget)*1e9)
                    HStack {
                        Text(L10n.t("nm.budget")).foregroundStyle(.secondary)
                        UsageBar(fraction:fraction).frame(height:6)
                        Text(verbatim:String(budget)+" GB").monospacedDigit()
                        if fraction >= 1 { StatusPill(text:L10n.t("nm.over"),color:.orange) }
                    }
                }
                RowDivider()
                HStack {
                    Button {
                        expanded.toggle()
                    } label: {
                        HStack(spacing:5) {
                            Text(L10n.t(expanded ? "traffic.collapse" : "traffic.details"))
                            Image(systemName:expanded ? "chevron.up" : "chevron.down").font(.system(size:12))
                        }
                    }.buttonStyle(.link)
                    Spacer()
                    if !recording {
                        Text(L10n.t("traffic.paused")).foregroundStyle(.secondary)
                        Button(L10n.t("traffic.settings"),action:openSettings).buttonStyle(.link)
                    }
                }
                if expanded {
                    LumaSegmentedControl(L10n.t("nm.stats"),selection:$dimension,options:[
                        .init(L10n.t("nm.app"),value:"app"),.init(L10n.t("nm.node"),value:"node"),
                        .init(L10n.t("nav.subscriptions"),value:"profile"),.init(L10n.t("nm.route"),value:"route")
                    ]).help(L10n.t("nm.sampleHint"))
                    TrafficRanking(days:days,dimension:dimension)
                }
            }
        }.font(.system(size:13))
    }

    private func metric(_ key: String,_ bytes: Int64) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(L10n.t(key)).foregroundStyle(.secondary)
            Text(usageSize(bytes)).font(.title2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

private func usageSize(_ bytes: Int64) -> String {
    bytes == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount:bytes,countStyle:.decimal)
}

private struct TrafficRanking: View {
    let days: [UsageDay]
    let dimension: String

    private var ranking: [(key:String,value:Int64)] {
        var sums = [String:Int64]()
        for day in days {
            for (key,value) in day.ranking[dimension] ?? [:] { sums[key,default:0] += value }
        }
        return sums.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
    }

    private func label(_ name: String) -> String {
        if dimension == "route" || dimension == "node" {
            if name == "DIRECT" { return L10n.t("policy.direct") }
            if name == "?" { return L10n.t("common.unknown") }
            if dimension == "route" && name == "PROXY" { return L10n.t("traffic.proxy") }
        }
        return name
    }

    var body: some View {
        let totals = ranking
        LazyVStack(spacing:0) {
            if totals.isEmpty {
                Text(L10n.t("nm.noSamples")).foregroundStyle(.secondary).padding(.vertical,14)
            }
            ForEach(totals.prefix(50),id:\.key) { row in
                if row.key != totals.first?.key { RowDivider() }
                NativeRow(title:label(row.key),compact:true) { Text(usageSize(row.value)).monospacedDigit() }
            }
        }
    }
}
