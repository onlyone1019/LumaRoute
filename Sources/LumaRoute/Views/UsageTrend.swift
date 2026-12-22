import SwiftUI
import LumaRouteCore

/// Keep dates evenly spaced even if collection was disabled for several days.
struct UsageTrend: View {
    let days: [UsageDay]
    let count: Int
    let budgetGB: Int
    @State private var hovered: Date?

    private struct Slot: Identifiable {
        let id: Date
        let bytes: Int64?
        var size: String {
            guard let bytes else { return "—" }
            return bytes == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount:bytes,countStyle:.decimal)
        }
        var label: String {
            id.formatted(.dateTime.month(.defaultDigits).day().locale(L10n.currentLocale))
        }
    }
    private var slots: [Slot] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for:Date())
        return (1-count...0).compactMap { offset in
            guard let date = calendar.date(byAdding:.day,value:offset,to:today) else { return nil }
            let sample = days.first { calendar.isDate($0.date,inSameDayAs:date) }
            return Slot(id:date,bytes:sample.map { $0.upload+$0.download })
        }
    }
    var body: some View {
        let series = slots
        let peak = max(1,series.compactMap(\.bytes).max() ?? 0)
        let focus = series.first { $0.id == hovered } ?? series.last
        let limit = Int64(budgetGB)*1_000_000_000
        Panel {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text(L10n.t("nm.trend")).font(.system(size:14,weight:.semibold))
                    Spacer()
                    if let focus, count > 7 || hovered != nil || (limit > 0 && (focus.bytes ?? 0) >= limit) {
                        Text(focus.label).foregroundStyle(.secondary)
                        Text(focus.size).monospacedDigit().fontWeight(.medium)
                        if limit > 0,let bytes = focus.bytes,bytes >= limit {
                            StatusPill(text:L10n.t("nm.over"),color:.orange)
                        }
                    }
                }
                HStack(alignment:.bottom,spacing:0) {
                    ForEach(series) { item in
                        let total = item.bytes ?? 0
                        let over = limit > 0 && total >= limit
                        let barHeight = total == 0 ? 0 : max(2,88*CGFloat(total)/CGFloat(peak))
                        VStack(spacing:7) {
                            if count <= 7 {
                                Text(item.size).font(.system(size:12)).monospacedDigit()
                                    .lineLimit(1).minimumScaleFactor(0.85)
                                    .offset(y:88-barHeight)
                            }
                            RoundedRectangle(cornerRadius:4,style:.continuous)
                                .fill(over ? Color.orange : LumaPalette.accent)
                                .opacity(hovered == nil || hovered == item.id ? 1 : 0.5)
                                .frame(maxWidth:count <= 7 ? 36 : 11)
                                .frame(height:barHeight)
                                .frame(height:88,alignment:.bottom)
                            if count <= 7 { Text(item.label).font(.system(size:12)).foregroundStyle(.secondary) }
                        }
                        .frame(maxWidth:.infinity).contentShape(Rectangle())
                        .onHover { inside in
                            if inside { hovered = item.id }
                            else if hovered == item.id { hovered = nil }
                        }
                        .accessibilityElement(children:.ignore).accessibilityLabel(item.label+" · "+item.size)
                    }
                }.background(alignment:.bottom) {
                    VStack(spacing:43) { RowDivider(); RowDivider(); RowDivider() }
                        .padding(.bottom,count <= 7 ? 21 : 0)
                }
                if count > 7 {
                    HStack { Text(series.first?.label ?? ""); Spacer(); Text(series.last?.label ?? "") }
                        .font(.system(size:12)).foregroundStyle(.secondary)
                }
            }
        }
    }
}
