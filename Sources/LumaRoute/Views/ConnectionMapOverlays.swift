import AppKit
import SwiftUI
import LumaRouteCore

enum ConnectionMapHitTester {
    static func corridorAt(
        point: CGPoint,
        projection: ConnectionMapProjection,
        snapshot: ConnectionMapSnapshot
    ) -> ConnectionMapCorridor? {
        let offsets: [Double] = [-360.0, 0.0, 360.0]
        var bestHopCorridor: ConnectionMapCorridor?
        var bestHopDist = CGFloat(19.0)

        for corridor in snapshot.corridors {
            for hop in corridor.hops {
                for offset in offsets {
                    let pt = projection.project(hop.coordinate, lonOffset: offset)
                    let d = hypot(pt.x - point.x, pt.y - point.y)
                    if d < bestHopDist {
                        bestHopDist = d
                        bestHopCorridor = corridor
                    }
                }
            }
        }
        if let bestHopCorridor { return bestHopCorridor }

        var bestSegCorridor: ConnectionMapCorridor?
        var bestSegDist = CGFloat(10.5)
        for corridor in snapshot.corridors {
            for seg in corridor.segments where seg.points.count >= 2 {
                for offset in offsets {
                    var prev = projection.project(seg.points[0], lonOffset: offset)
                    for coord in seg.points.dropFirst() {
                        let curr = projection.project(coord, lonOffset: offset)
                        let d = distanceToSegment(point, a: prev, b: curr)
                        if d < bestSegDist {
                            bestSegDist = d
                            bestSegCorridor = corridor
                        }
                        prev = curr
                    }
                }
            }
        }
        return bestSegCorridor
    }

    private static func distanceToSegment(_ p: CGPoint, a: CGPoint, b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 0.001 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0.0, min(1.0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let projX = a.x + t * dx
        let projY = a.y + t * dy
        return hypot(p.x - projX, p.y - projY)
    }
}

/// Transparent AppKit scroll-wheel interceptor so trackpad/mouse scroll zooms the map smoothly.
struct ConnectionMapScrollWheelOverlay: NSViewRepresentable {
    var onScrollZoom: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollWheelCaptureView {
        let view = ScrollWheelCaptureView()
        view.onScrollZoom = onScrollZoom
        return view
    }

    func updateNSView(_ nsView: ScrollWheelCaptureView, context: Context) {
        nsView.onScrollZoom = onScrollZoom
    }

    static func dismantleNSView(_ nsView: ScrollWheelCaptureView, coordinator: ()) {
        nsView.removeWheelMonitor()
    }

    final class ScrollWheelCaptureView: NSView {
        var onScrollZoom: ((CGFloat) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var monitor: Any?

        func removeWheelMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeWheelMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self,
                      !self.isHiddenOrHasHiddenAncestor,
                      let win = self.window,
                      event.window === win,
                      win.attachedSheet == nil,
                      NSApp.modalWindow == nil else {
                    return event
                }
                let local = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(local),
                      abs(event.scrollingDeltaY) > 0.05,
                      abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else {
                    return event
                }
                // Let scrollbars, horizontal focus chips, buttons, and inspector views handle their own scrolling.
                var hit = win.contentView?.hitTest(event.locationInWindow)
                while let current = hit {
                    if current is NSScrollView || current is NSControl {
                        return event
                    }
                    hit = current.superview
                }
                let step = event.hasPreciseScrollingDeltas ? (event.scrollingDeltaY * 0.0045) : (event.scrollingDeltaY * 0.045)
                self.onScrollZoom?(step)
                return nil
            }
        }
    }
}

struct ConnectionMapZoomControls: View {
    let surfaceColor: Color
    let zoomIn: () -> Void
    let zoomOut: () -> Void
    let resetView: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            mapIconButton(symbol: "plus", label: L10n.t("connections.map.action.zoom_in"), action: zoomIn)
            mapIconButton(symbol: "minus", label: L10n.t("connections.map.action.zoom_out"), action: zoomOut)
            mapIconButton(symbol: "arrow.counterclockwise", label: L10n.t("connections.map.action.reset_view"), action: resetView)
        }
        .padding(2)
        .frame(height: LumaControl.height)
        .background(surfaceColor, in: Capsule())
        .overlay(Capsule().strokeBorder(LumaPalette.hairline, lineWidth: 0.5))
        .contentShape(Capsule())
        .onTapGesture {}
    }

    private func mapIconButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

struct ConnectionMapLegendBar: View {
    let surfaceColor: Color
    let landColor: Color

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                Circle()
                    .fill(landColor)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(LumaPalette.accent, lineWidth: 1.6))
                Text(L10n.t("connections.map.legend.relay"))
            }
            HStack(spacing: 5) {
                Circle()
                    .fill(LumaPalette.accent)
                    .frame(width: 7, height: 7)
                Text(L10n.t("connections.map.legend.exit"))
            }
            HStack(spacing: 5) {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: 3.5))
                    path.addLine(to: CGPoint(x: 13, y: 3.5))
                }
                .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.2, dash: [3, 2.5]))
                .frame(width: 13, height: 7)
                Text(L10n.t("connections.map.legend.target"))
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 11)
        .frame(height: 26)
        .background(surfaceColor, in: Capsule())
        .overlay(Capsule().strokeBorder(LumaPalette.hairline, lineWidth: 0.5))
        .allowsHitTesting(false)
    }
}

struct ConnectionMapFocusBar: View {
    let surfaceColor: Color
    let connections: [LiveConnection]
    let appSummaries: [ConnectionMapAppSummary]
    @Binding var selectedConnectionID: String?
    @Binding var focusedApp: String?
    @FocusState private var focusedChipID: String?

    private var isAllSelected: Bool {
        selectedConnectionID == nil && focusedApp == nil
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                focusChip(
                    chipID: "__all__",
                    title: L10n.f("connections.map.focus.all", connections.count),
                    isSelected: isAllSelected
                ) {
                    selectedConnectionID = nil
                    focusedApp = nil
                }

                if connections.count <= 12 {
                    ForEach(connections) { conn in
                        let active = (selectedConnectionID == conn.id)
                        focusChip(
                            chipID: "conn:" + conn.id,
                            title: "\(conn.processName) · \(shortTarget(conn.target))",
                            isSelected: active
                        ) {
                            focusedApp = nil
                            selectedConnectionID = active ? nil : conn.id
                        }
                    }
                } else {
                    ForEach(appSummaries.prefix(16)) { app in
                        let active = (focusedApp == app.processName)
                        focusChip(
                            chipID: "app:" + app.processName,
                            title: "\(app.processName) \(app.connectionCount)",
                            isSelected: active
                        ) {
                            if active {
                                focusedApp = nil
                                selectedConnectionID = nil
                            } else {
                                focusedApp = app.processName
                                selectedConnectionID = app.representativeConnectionID
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 4)
        }
        .padding(3)
        .frame(height: 30)
        .background(surfaceColor, in: Capsule())
        .overlay(Capsule().strokeBorder(LumaPalette.hairline, lineWidth: 0.5))
        .contentShape(Capsule())
        .onTapGesture {}
    }

    private func focusChip(chipID: String, title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    isSelected ? AnyShapeStyle(LumaPalette.accent) : AnyShapeStyle(LumaPalette.tile),
                    in: Capsule()
                )
                .overlay {
                    if focusedChipID == chipID {
                        Capsule().strokeBorder(LumaPalette.accent, lineWidth: 1.5)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focused($focusedChipID, equals: chipID)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func shortTarget(_ target: String) -> String {
        if target.count <= 20 { return target }
        return String(target.prefix(19)) + "…"
    }
}
