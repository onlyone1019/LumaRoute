import SwiftUI
import LumaRouteCore

// System accents on the pale card surface need stronger contrast for small text.
private extension Color {
    static let checkSuccess = Color(nsColor:NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? .systemGreen :
            NSColor(srgbRed:0.035,green:0.45,blue:0.25,alpha:1)
    })
    static let checkCaution = Color(nsColor:NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? .systemOrange :
            NSColor(srgbRed:0.61,green:0.32,blue:0.015,alpha:1)
    })
    static let checkFailure = Color(nsColor:NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? .systemRed :
            NSColor(srgbRed:0.76,green:0.15,blue:0.15,alpha:1)
    })
}

extension ServiceCheck.Status {
    var checkColor: Color {
        switch self {
        case .reachable,.sample: .checkSuccess
        case .restricted,.network: .checkFailure
        case .authentication,.challenge,.limited: .checkCaution
        case .unknown,.unconfirmed: .secondary
        }
    }
    var symbol: String {
        switch self {
        case .reachable: "checkmark.circle.fill"
        case .sample: "play.circle.fill"
        case .authentication: "lock.fill"
        case .challenge: "person.badge.shield.checkmark"
        case .restricted: "xmark.circle.fill"
        case .limited: "hourglass"
        case .network: "wifi.exclamationmark"
        case .unknown,.unconfirmed: "questionmark.circle"
        }
    }
}

struct CheckRouteGrid: View {
    @ObservedObject var model: ServiceCheckManager
    let summary: RouteSummary
    @State private var anchor: ServiceCheck?
    private let categories = ServiceCheck.Category.allCases

    static func columnCount(_ width:CGFloat) -> Int {
        width >= 916 ? 4 : width >= 684 ? 3 : 2
    }

    var body: some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:4) {
                chip(nil)
                ForEach(categories,id:\.self) { chip($0) }
            }.fixedSize()
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:4) { chip(nil); chip(.ai); chip(.developer) }
                HStack(spacing:4) { chip(.video); chip(.social); chip(.asia) }
            }
        }
        totals
        GeometryReader { geometry in
            let count = Self.columnCount(geometry.size.width)
            ScrollView {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:12),count:count),spacing:12) {
                    ForEach(summary.services) { service in
                        let key = CheckKey(target:nil,service:service)
                        let result = model.results[key]
                        CheckCard(model:model,key:key,result:result,exception:result.flatMap(summary.exception))
                    }
                }.scrollTargetLayout()
            }
            .scrollPosition(id:$anchor,anchor:.top)
            .onAppear { anchor = model.routeAnchor }
            .onChange(of:anchor) { _,value in model.routeAnchor = value }
        }
    }

    private func chip(_ category:ServiceCheck.Category?) -> some View {
        let active = model.category == category
        let count = ServiceCheck.allCases.filter { category == nil || $0.category == category }.count
        return Button {
            model.category = category
            anchor = nil
            model.routeAnchor = nil
        } label: {
            HStack(spacing:6) {
                Text(category?.title ?? L10n.t("check.anyService"))
                Text(verbatim:String(count)).monospacedDigit().opacity(0.75)
            }.font(.system(size:13,weight:active ? .semibold : .regular))
                .foregroundStyle(active ? LumaPalette.accent : .primary)
                .padding(.horizontal,10).frame(height:28)
                .background(active ? LumaPalette.accent.opacity(0.12) : .clear,in:Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }

    private var totals: some View {
        HStack(spacing:12) {
            Text(L10n.f("check.accessCount",summary.accessible,summary.services.count))
                .foregroundStyle(summary.accessible > 0 ? Color.checkSuccess : Color.secondary).fontWeight(.semibold)
            total("check.uncertain",summary.uncertain)
            total("check.status.restricted",summary.restricted)
            total("check.status.network",summary.network)
            total("check.status.limited",summary.limited)
            total("check.remaining",summary.remaining)
        }.font(.system(size:13)).monospacedDigit().help(L10n.t("check.scoring"))
    }

    @ViewBuilder private func total(_ key:String,_ number:Int) -> some View {
        if number > 0 {
            Text(verbatim:L10n.t(key)+" "+String(number)).foregroundStyle(.secondary)
        }
    }
}

private struct CheckCard: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject var model: ServiceCheckManager
    let key: CheckKey
    let result: ProbeResult?
    let exception: String?
    @State private var showing = false
    @State private var hovered = false
    @FocusState private var focus: Focus?
    private enum Focus { case card, retry }
    private var canTest: Bool { store.coreReady && !store.busy && !model.running }
    private var pending: Bool { model.pending.contains(key) }
    private var cached: Bool { model.reused.contains(key) }
    private var state: String {
        result?.verdict.status.title ?? L10n.t(pending ? "check.waiting" : "check.idle")
    }

    var body: some View {
        ZStack(alignment:.topTrailing) {
            Button {
                if result != nil { showing = true }
            } label: {
                VStack(alignment:.leading,spacing:7) {
                    HStack(spacing:7) {
                        CheckServiceIcon(service:key.service,size:22)
                        Text(key.service.title).font(.system(size:14,weight:.semibold))
                            .lineLimit(2).help(key.service.title)
                    }.padding(.trailing,22)
                    verdict
                    HStack(spacing:5) {
                        if let exception {
                            Text(exception).lineLimit(1).truncationMode(.middle).help(exception)
                        }
                        if cached {
                            Image(systemName:"clock").help(L10n.t("check.cached"))
                            if exception == nil { Text(L10n.t("check.cached")) }
                        }
                    }.frame(minHeight:15).font(.system(size:12)).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,minHeight:76,alignment:.leading)
                    .padding(12).contentShape(Rectangle())
            }.buttonStyle(.plain).focused($focus,equals:.card)
                .allowsHitTesting(result != nil)
                .accessibilityLabel([key.service.title,state,result?.verdict.region,exception].compactMap { $0 }.joined(separator:", "))
                .onKeyPress(.return) { showing = result != nil; return .handled }
                .popover(isPresented:$showing) {
                    if let result {
                        CheckDetail(store:store,model:model,key:key,result:result) { showing = false }
                    }
                }
            Button { model.start(store,only:key) } label: {
                Image(systemName:"arrow.clockwise").frame(width:24,height:24).contentShape(Rectangle())
            }.buttonStyle(.borderless).focused($focus,equals:.retry)
                .help(L10n.t("check.retest")).accessibilityLabel(L10n.t("check.retest")+" "+key.service.title)
                .disabled(!canTest).opacity(hovered || focus != nil || result == nil ? 1 : 0)
                .padding(9)
        }.background(hovered ? LumaPalette.tile : LumaPalette.card,in:RoundedRectangle(cornerRadius:LumaPalette.cardRadius))
            .onHover { hovered = $0 }
            .onChange(of:result?.date) { _,_ in showing = false }
    }

    private var verdict: some View {
        HStack(spacing:5) {
            if let result {
                let status = result.verdict.status
                Image(systemName:status.symbol).foregroundStyle(status.checkColor)
                Text(state).fontWeight(.medium)
                if let region = result.verdict.region {
                    Text(verbatim:region).foregroundStyle(.secondary)
                }
            } else {
                Image(systemName:pending ? "clock" : "minus.circle").foregroundStyle(.secondary)
                Text(state).foregroundStyle(.secondary)
            }
            Spacer(minLength:2)
            Text(verbatim:result?.milliseconds.map { "\($0) ms" } ?? "—")
                .font(.system(size:12)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
        }.font(.system(size:13))
    }
}
