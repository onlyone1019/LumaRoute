import SwiftUI
import LumaRouteCore

struct ConnectionChainMapView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let connections: [LiveConnection]
    @Bindable var state: ConnectionsPageState
    var inspectorOpen: Bool = false

    @State private var tileCache = ConnectionMapTileCache()
    @State private var dragStartCamera: ConnectionMapCamera?
    @State private var magnifyStartZoom: Double?
    @State private var baselineBytes: [String: Int64] = [:]
    @State private var latestSampleBytes: [String: Int64] = [:]
    @State private var mapSnapshot: ConnectionMapSnapshot?
    @State private var canvasSize: CGSize = .zero

    private var activeCamera: ConnectionMapCamera {
        if let saved = state.mapCamera { return saved }
        if let origin = GeoCoordinateCatalog.resolveOrigin(mode: state.originMode) {
            let centerLon = ConnectionChainGeometry.naturalCameraCenterLon(forOriginLon: origin.coordinate.lon)
            let centerLat = min(26.0, max(-14.0, origin.coordinate.lat * 0.45))
            return ConnectionMapCamera(centerLon: ConnectionChainGeometry.wrapLon(centerLon), centerLat: centerLat, zoom: 1.12)
        }
        return ConnectionMapCamera(centerLon: 15.0, centerLat: 16.0, zoom: 1.12)
    }

    private enum BaselineUpdateMode {
        case resetToZero
        case advanceSample
        case preserveDelta
    }

    private var groupSelections: [String: String] {
        var selections: [String: String] = [:]
        for (name, node) in store.proxies where node.isGroup {
            if let now = node.now { selections[name] = now }
        }
        return selections
    }

    private var palette: ConnectionMapPalette {
        ConnectionMapPalette(colorScheme: colorScheme)
    }

    private var activeSnapshot: ConnectionMapSnapshot {
        mapSnapshot ?? .empty
    }

    private var shouldAnimate: Bool {
        guard !state.paused, !reduceMotion, controlActiveState != .inactive else { return false }
        return activeSnapshot.corridors.contains { $0.activeBytesDelta > 0 }
    }

    var body: some View {
        let snapshot = activeSnapshot
        let currentPalette = palette
        let currentCamera = activeCamera

        ZStack {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldAnimate)) { timeline in
                Canvas(opaque: true, rendersAsynchronously: false) { context, size in
                    drawMapCanvas(
                        context: &context,
                        size: size,
                        time: timeline.date.timeIntervalSinceReferenceDate,
                        camera: currentCamera,
                        snapshot: snapshot,
                        palette: currentPalette
                    )
                }
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { newSize in
                canvasSize = newSize
            }
            .gesture(panGesture)
            .simultaneousGesture(pinchZoomGesture)
            .onTapGesture(coordinateSpace: .local) { location in
                handleTap(at: location, snapshot: snapshot)
            }
            .background {
                ConnectionMapScrollWheelOverlay { delta in
                    zoomBy(factor: exp(Double(delta)))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.f("connections.map.canvas_a11y", snapshot.corridors.count))

            if connections.isEmpty {
                EmptyMessage(
                    icon: "network",
                    title: store.connections.isEmpty ? L10n.t("connections.empty.title") : L10n.t("connections.empty.no_match"),
                    detail: store.connections.isEmpty ? L10n.t("connections.empty.detail") : L10n.t("connections.empty.no_match_detail")
                )
            } else if mapSnapshot != nil && snapshot.corridors.isEmpty {
                EmptyMessage(
                    icon: "globe.americas",
                    title: L10n.t("connections.map.unplotted.title"),
                    detail: L10n.t("connections.map.unplotted.detail")
                )
            }

            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    ConnectionMapZoomControls(
                        surfaceColor: currentPalette.overlaySurface,
                        zoomIn: { zoomBy(factor: 1.24) },
                        zoomOut: { zoomBy(factor: 1.0 / 1.24) },
                        resetView: {
                            state.userAdjustedMapCamera = false
                            state.hasFramedInitialCorridors = !snapshot.corridors.isEmpty
                            state.mapCamera = snapshot.recommendedCamera
                        }
                    )
                }
                Spacer()
                VStack(alignment: .leading, spacing: 8) {
                    ConnectionMapLegendBar(surfaceColor: currentPalette.overlaySurface, landColor: currentPalette.landColor)
                    if !connections.isEmpty {
                        ConnectionMapFocusBar(
                            surfaceColor: currentPalette.overlaySurface,
                            connections: connections,
                            appSummaries: snapshot.appSummaries,
                            selectedConnectionID: $state.selection,
                            focusedApp: $state.focusedApp
                        )
                    }
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: LumaPalette.cardRadius, style: .continuous))
        .onAppear {
            let profileChanged = (state.mapProfileID != store.database.activeProfileID)
            if profileChanged {
                state.mapProfileID = store.database.activeProfileID
                state.userAdjustedMapCamera = false
                state.hasFramedInitialCorridors = false
                state.mapCamera = nil
            }
            refreshTopology(mode: .resetToZero, resetCameraIfAuto: state.mapCamera == nil || profileChanged)
        }
        .onChange(of: connections) { _, _ in
            let needsFirstCorridorFrame = !state.hasFramedInitialCorridors && !state.userAdjustedMapCamera
            refreshTopology(mode: .advanceSample, resetCameraIfAuto: needsFirstCorridorFrame)
        }
        .onChange(of: state.originMode) { _, _ in
            state.userAdjustedMapCamera = false
            state.hasFramedInitialCorridors = false
            refreshTopology(mode: .preserveDelta, resetCameraIfAuto: true)
        }
        .onChange(of: state.paused) { _, _ in
            refreshTopology(mode: .resetToZero, resetCameraIfAuto: false)
        }
        .onChange(of: groupSelections) { _, _ in
            refreshTopology(mode: .preserveDelta, resetCameraIfAuto: false)
        }
        .onChange(of: store.runtime.nodeEndpoints) { _, _ in
            refreshTopology(mode: .preserveDelta, resetCameraIfAuto: false)
        }
        .onChange(of: store.database.activeProfileID) { _, newProfileID in
            state.mapProfileID = newProfileID
            state.userAdjustedMapCamera = false
            state.hasFramedInitialCorridors = false
            refreshTopology(mode: .resetToZero, resetCameraIfAuto: true)
        }
    }

    // MARK: - Snapshot & Camera Updates

    private func currentConnectionByteTotals() -> [String: Int64] {
        var totals: [String: Int64] = [:]
        totals.reserveCapacity(connections.count)
        for conn in connections {
            totals[conn.id] = max(0, conn.upload) + max(0, conn.download)
        }
        return totals
    }

    private func refreshTopology(mode: BaselineUpdateMode, resetCameraIfAuto: Bool) {
        let currentTotals = currentConnectionByteTotals()
        switch mode {
        case .resetToZero:
            baselineBytes = currentTotals
            latestSampleBytes = currentTotals
        case .advanceSample:
            baselineBytes = latestSampleBytes
            latestSampleBytes = currentTotals
        case .preserveDelta:
            break
        }
        let next = ConnectionChainTopology.buildSnapshot(
            connections: connections,
            originMode: state.originMode,
            proxies: store.proxies,
            proxyChains: store.activeProfile?.proxyChains ?? [],
            nodeEndpoints: store.runtime.nodeEndpoints,
            compositionNodeIDs: store.compositionNodeIDs,
            previousConnectionBytes: baselineBytes
        )
        mapSnapshot = next
        if let focused = state.focusedApp,
           !next.appSummaries.contains(where: { $0.processName == focused }) {
            state.focusedApp = nil
        }
        if resetCameraIfAuto && !state.userAdjustedMapCamera {
            if !next.corridors.isEmpty || state.mapCamera == nil {
                state.mapCamera = next.recommendedCamera
            }
            if !next.corridors.isEmpty {
                state.hasFramedInitialCorridors = true
            }
        }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                let start = dragStartCamera ?? activeCamera
                if dragStartCamera == nil { dragStartCamera = start }
                state.userAdjustedMapCamera = true
                let effectiveSize = canvasSize.width > 10 ? canvasSize : CGSize(width: 800, height: 560)
                let projection = ConnectionMapProjection(size: effectiveSize, camera: start, inspectorOpen: inspectorOpen)
                state.mapCamera = projection.pannedCamera(from: start, translation: value.translation)
            }
            .onEnded { _ in
                dragStartCamera = nil
            }
    }

    private var pinchZoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let base = magnifyStartZoom ?? activeCamera.zoom
                if magnifyStartZoom == nil { magnifyStartZoom = base }
                state.userAdjustedMapCamera = true
                var updated = activeCamera
                updated.zoom = min(4.8, max(1.0, base * Double(value.magnification)))
                state.mapCamera = updated
            }
            .onEnded { _ in
                magnifyStartZoom = nil
            }
    }

    private func zoomBy(factor: Double) {
        state.userAdjustedMapCamera = true
        var updated = activeCamera
        updated.zoom = min(4.8, max(1.0, updated.zoom * factor))
        state.mapCamera = updated
    }

    private func handleTap(at point: CGPoint, snapshot: ConnectionMapSnapshot) {
        guard canvasSize.width > 10 else { return }
        let projection = ConnectionMapProjection(size: canvasSize, camera: activeCamera, inspectorOpen: inspectorOpen)
        if let hit = ConnectionMapHitTester.corridorAt(point: point, projection: projection, snapshot: snapshot) {
            if let current = state.selection, state.focusedApp == nil, hit.connectionIDs.contains(current) {
                state.selection = nil
            } else {
                state.focusedApp = nil
                state.selection = hit.representativeConnectionID
            }
        } else {
            state.selection = nil
            state.focusedApp = nil
        }
    }

    // MARK: - Canvas Rendering

    private func drawMapCanvas(
        context: inout GraphicsContext,
        size: CGSize,
        time: TimeInterval,
        camera: ConnectionMapCamera,
        snapshot: ConnectionMapSnapshot,
        palette: ConnectionMapPalette
    ) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.waterColor))
        let projection = ConnectionMapProjection(size: size, camera: camera, inspectorOpen: inspectorOpen)

        // 1. Periodic 360° cached Natural Earth 1:50m base map tile
        if let cgTile = tileCache.tileImage(targetPointWidth: projection.tileWidth, backingScale: displayScale, palette: palette) {
            let resolvedTile = context.resolve(Image(decorative: cgTile, scale: 1.0))
            let tileW = projection.tileWidth
            let tileH = projection.tileHeight
            let topY = projection.tileTopY
            var startX = projection.baseTileOriginX
            while startX > 0 { startX -= tileW }
            var drawX = startX
            while drawX < size.width {
                if drawX + tileW > 0 {
                    context.draw(resolvedTile, in: CGRect(x: drawX, y: topY, width: tileW + 0.5, height: tileH))
                }
                drawX += tileW
            }
        }

        guard !snapshot.corridors.isEmpty else { return }

        let selectedCorridorID = state.selection.flatMap { snapshot.connectionToCorridorID[$0] }
        let hasFocus = (selectedCorridorID != nil) || (state.focusedApp != nil)

        func isCorridorFocused(_ corridor: ConnectionMapCorridor) -> Bool {
            if let app = state.focusedApp { return corridor.processNames.contains(app) }
            if let selectedCorridorID { return corridor.id == selectedCorridorID }
            return false
        }

        // Sort unfocused corridors first so focused routes always draw crisply on top.
        let orderedCorridors = snapshot.corridors.sorted { a, b in
            (isCorridorFocused(a) ? 1 : 0) < (isCorridorFocused(b) ? 1 : 0)
        }
        let wrapOffsets: [Double] = [-360.0, 0.0, 360.0]

        struct LabelCandidate {
            let hopID: String
            let text: String
            let anchor: CGPoint
            let priority: Int
            let centerDist: CGFloat
            let isEmphasized: Bool
        }
        var labelCandidates: [LabelCandidate] = []
        var drawnMarkers: Set<String> = []

        // 2. Corridor arcs & sequential single micro-dot relay animation
        for (corridorIdx, corridor) in orderedCorridors.enumerated() {
            let focused = isCorridorFocused(corridor)
            let dimmed = hasFocus && !focused
            let alphaScale = dimmed ? 0.20 : (focused ? 1.0 : 0.78)
            let countBoost = min(0.65, log2(Double(max(1, corridor.connectionCount))) * 0.14)
            let tunnelWidth = CGFloat((focused ? 2.05 : 1.28) + countBoost)
            let outboundWidth = CGFloat((focused ? 1.45 : 1.05) + countBoost * 0.4)

            for offset in wrapOffsets {
                guard ConnectionMapPrimitives.corridorIntersectsViewport(corridor, offset: offset, projection: projection, width: size.width) else {
                    continue
                }

                var projectedSegments: [[CGPoint]] = []
                projectedSegments.reserveCapacity(corridor.segments.count)

                for seg in corridor.segments where seg.points.count >= 2 {
                    let pts = seg.points.map { projection.project($0, lonOffset: offset) }
                    projectedSegments.append(pts)
                    var path = Path()
                    path.move(to: pts[0])
                    for pt in pts.dropFirst() { path.addLine(to: pt) }

                    if seg.isEncryptedTunnel {
                        context.stroke(
                            path,
                            with: .color(palette.tunnelColor.opacity(alphaScale)),
                            style: StrokeStyle(lineWidth: tunnelWidth, lineCap: .round, lineJoin: .round)
                        )
                    } else {
                        context.stroke(
                            path,
                            with: .color(palette.outboundColor.opacity(dimmed ? 0.32 : (focused ? 1.0 : 0.82))),
                            style: StrokeStyle(lineWidth: outboundWidth, lineCap: .round, dash: [4.5, 4.0])
                        )
                    }
                }

                // Single arc-length normalized sequential micro-dot on active corridors only
                if shouldAnimate && corridor.activeBytesDelta > 0 && !dimmed && !projectedSegments.isEmpty {
                    ConnectionMapPrimitives.drawRelayMicroDot(
                        context: &context,
                        segments: projectedSegments,
                        corridorInfos: corridor.segments,
                        time: time + Double(corridorIdx) * 0.37,
                        focused: focused,
                        palette: palette
                    )
                }

                // Queue markers & labels for visible copy
                for hop in corridor.hops {
                    let pt = projection.project(hop.coordinate, lonOffset: offset)
                    guard pt.x >= -24 && pt.x <= size.width + 24 && pt.y >= -24 && pt.y <= size.height + 24 else {
                        continue
                    }
                    let markerKey = "\(hop.id)|\(Int(offset))|\(focused ? 1 : 0)"
                    if drawnMarkers.insert(markerKey).inserted {
                        ConnectionMapPrimitives.drawHopMarker(context: &context, hop: hop, at: pt, focused: focused, dimmed: dimmed, palette: palette)
                    }
                    if !dimmed || focused {
                        let basePriority: Int
                        switch hop.role {
                        case .origin: basePriority = 90
                        case .exit: basePriority = 80
                        case .relay: basePriority = 70
                        case .target: basePriority = 50
                        }
                        let display = hop.showsHiddenOriginBadge
                            ? L10n.f("connections.map.node.hidden_prefix", hop.label)
                            : hop.label
                        labelCandidates.append(LabelCandidate(
                            hopID: hop.id,
                            text: display,
                            anchor: pt,
                            priority: basePriority + (focused ? 100 : 0),
                            centerDist: abs(pt.x - size.width * 0.5),
                            isEmphasized: focused || hop.role == .origin || hop.role == .exit
                        ))
                    }
                }
            }
        }

        // 3. Greedy screen-space collision-avoided labels (at most 1 label per unique hop ID)
        labelCandidates.sort {
            if $0.priority != $1.priority { return $0.priority > $1.priority }
            return $0.centerDist < $1.centerDist
        }
        var occupiedRects: [CGRect] = []
        var labeledHopIDs: Set<String> = []

        for item in labelCandidates {
            guard item.anchor.x >= 10 && item.anchor.x <= size.width - 10 else { continue }
            guard labeledHopIDs.insert(item.hopID).inserted else { continue }

            let resolved = context.resolve(
                Text(item.text)
                    .font(.system(size: 11, weight: item.isEmphasized ? .medium : .regular))
                    .foregroundStyle(item.isEmphasized ? Color.primary : Color.secondary)
            )
            let textSize = resolved.measure(in: CGSize(width: 220, height: 28))
            let pillW = textSize.width + 10
            let pillH = max(17, textSize.height + 4)
            let pillRect = CGRect(
                x: min(max(8, item.anchor.x - pillW * 0.5), size.width - pillW - 8),
                y: item.anchor.y - pillH - 7,
                width: pillW,
                height: pillH
            )
            guard pillRect.minY >= 8 && pillRect.maxY <= size.height - 44 else { continue }
            let padded = pillRect.insetBy(dx: -4, dy: -3)
            if occupiedRects.contains(where: { $0.intersects(padded) }) { continue }
            occupiedRects.append(pillRect)

            let pillPath = Path(roundedRect: pillRect, cornerRadius: pillH * 0.5)
            context.fill(pillPath, with: .color(palette.labelFill))
            context.stroke(pillPath, with: .color(palette.labelStroke), lineWidth: 0.5)
            context.draw(
                resolved,
                at: CGPoint(x: pillRect.midX, y: pillRect.midY),
                anchor: .center
            )
        }
    }
}
