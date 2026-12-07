import AppKit
import CoreGraphics
import SwiftUI
import LumaRouteCore

struct ConnectionMapPalette {
    let isDark: Bool
    let waterCG: CGColor
    let landCG: CGColor
    let coastCG: CGColor
    let borderCG: CGColor
    let graticuleCG: CGColor
    let waterColor: Color
    let landColor: Color
    let tunnelColor: Color
    let outboundColor: Color
    let overlaySurface: Color
    let labelFill: Color
    let labelStroke: Color

    init(colorScheme: ColorScheme) {
        let dark = (colorScheme == .dark)
        self.isDark = dark
        if dark {
            waterCG = CGColor(srgbRed: 0.086, green: 0.106, blue: 0.137, alpha: 1.0)
            landCG = CGColor(srgbRed: 0.141, green: 0.169, blue: 0.208, alpha: 1.0)
            coastCG = CGColor(srgbRed: 0.208, green: 0.251, blue: 0.310, alpha: 1.0)
            borderCG = CGColor(srgbRed: 0.184, green: 0.220, blue: 0.275, alpha: 0.88)
            graticuleCG = CGColor(srgbRed: 0.62, green: 0.70, blue: 0.82, alpha: 0.08)
            waterColor = Color(red: 0.086, green: 0.106, blue: 0.137)
            landColor = Color(red: 0.141, green: 0.169, blue: 0.208)
            outboundColor = Color.white.opacity(0.36)
            overlaySurface = Color(red: 0.125, green: 0.153, blue: 0.192).opacity(0.94)
            labelFill = Color(red: 0.11, green: 0.135, blue: 0.175).opacity(0.92)
            labelStroke = Color.white.opacity(0.11)
        } else {
            waterCG = CGColor(srgbRed: 0.875, green: 0.906, blue: 0.941, alpha: 1.0)
            landCG = CGColor(srgbRed: 0.969, green: 0.973, blue: 0.980, alpha: 1.0)
            coastCG = CGColor(srgbRed: 0.784, green: 0.824, blue: 0.875, alpha: 1.0)
            borderCG = CGColor(srgbRed: 0.855, green: 0.867, blue: 0.894, alpha: 0.92)
            graticuleCG = CGColor(srgbRed: 0.42, green: 0.50, blue: 0.60, alpha: 0.11)
            waterColor = Color(red: 0.875, green: 0.906, blue: 0.941)
            landColor = Color(red: 0.969, green: 0.973, blue: 0.980)
            outboundColor = Color.black.opacity(0.34)
            overlaySurface = Color.white.opacity(0.93)
            labelFill = Color.white.opacity(0.93)
            labelStroke = Color.black.opacity(0.08)
        }
        tunnelColor = LumaPalette.accent
    }
}

struct ConnectionMapProjection {
    let size: CGSize
    let centerLon: Double
    let centerMillerY: Double
    let scale: Double

    /// Keeps map scale anchored to the full content width when the 300pt (+14pt spacing)
    /// ConnectionDetails inspector opens or closes, preventing sudden zoom jumps.
    init(size: CGSize, camera: ConnectionMapCamera, inspectorOpen: Bool = false) {
        self.size = size
        self.centerLon = camera.centerLon
        self.centerMillerY = WorldMapData.millerProjectY(camera.centerLat)
        let referenceWidth = max(1.0, Double(size.width) + (inspectorOpen ? 314.0 : 0.0))
        let baseScale = referenceWidth / (2.0 * .pi)
        self.scale = baseScale * max(1.0, min(4.8, camera.zoom))
    }

    var tileWidth: CGFloat { CGFloat(2.0 * .pi * scale) }
    var tileHeight: CGFloat { CGFloat(2.0 * WorldMapData.millerMaxY * scale) }
    var tileTopY: CGFloat {
        CGFloat(Double(size.height) * 0.5 - (WorldMapData.millerMaxY - centerMillerY) * scale)
    }
    var baseTileOriginX: CGFloat {
        CGFloat(Double(size.width) * 0.5 + ((-180.0 - centerLon) * .pi / 180.0) * scale)
    }

    @inline(__always)
    func project(_ coord: GeoCoordinate, lonOffset: Double = 0.0) -> CGPoint {
        let dRad = ((coord.lon + lonOffset) - centerLon) * .pi / 180.0
        let mY = WorldMapData.millerProjectY(coord.lat)
        let x = Double(size.width) * 0.5 + dRad * scale
        let y = Double(size.height) * 0.5 - (mY - centerMillerY) * scale
        return CGPoint(x: x, y: y)
    }

    func pannedCamera(from start: ConnectionMapCamera, translation: CGSize) -> ConnectionMapCamera {
        let dLon = -(Double(translation.width) / scale) * (180.0 / .pi)
        let startMY = WorldMapData.millerProjectY(start.centerLat)
        let nextMY = min(WorldMapData.millerMaxY, max(-WorldMapData.millerMaxY, startMY + Double(translation.height) / scale))
        let latRad = 2.5 * (Foundation.atan(Foundation.exp(0.8 * nextMY)) - .pi / 4.0)
        let nextLat = min(56.0, max(-48.0, latRad * 180.0 / .pi))
        return ConnectionMapCamera(
            centerLon: ConnectionChainGeometry.wrapLon(start.centerLon + dLon),
            centerLat: nextLat,
            zoom: start.zoom
        )
    }
}

/// Offscreen periodic 360° Natural Earth 1:50m Miller base-map tile cache.
/// Eliminates vector polygon iteration during 60fps micro-dot animation and panning.
@MainActor
final class ConnectionMapTileCache {
    private struct CacheKey: Equatable {
        let pixelWidth: Int
        let isDark: Bool
    }

    private var cachedKey: CacheKey?
    private var cachedImage: CGImage?

    func tileImage(targetPointWidth: CGFloat, backingScale: CGFloat, palette: ConnectionMapPalette) -> CGImage? {
        let rawPx = Int((Double(max(320, targetPointWidth)) * Double(max(1.0, backingScale))).rounded())
        let quantizedWidth: Int
        if rawPx <= 1600 { quantizedWidth = 1600 }
        else if rawPx <= 2400 { quantizedWidth = 2400 }
        else { quantizedWidth = 3200 }

        let key = CacheKey(pixelWidth: quantizedWidth, isDark: palette.isDark)
        if cachedKey == key, let cachedImage {
            return cachedImage
        }
        // Release prior bitmap before allocating the replacement buffer to halve peak memory.
        cachedImage = nil
        cachedKey = nil
        let aspect = WorldMapData.millerMaxY / .pi
        let pixelHeight = max(240, Int((Double(quantizedWidth) * aspect).rounded()))
        guard let rendered = Self.renderPeriodicTile(width: quantizedWidth, height: pixelHeight, palette: palette) else {
            return nil
        }
        cachedKey = key
        cachedImage = rendered
        return rendered
    }

    private static func renderPeriodicTile(width: Int, height: Int, palette: ConnectionMapPalette) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            return nil
        }

        let w = Double(width)
        let h = Double(height)
        let maxMY = WorldMapData.millerMaxY
        let strokeScale = max(1.0, w / 1600.0)

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // 1. Ocean fill
        ctx.setFillColor(palette.waterCG)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // 2. Subtle 30° graticule hairlines
        ctx.setStrokeColor(palette.graticuleCG)
        ctx.setLineWidth(0.6 * strokeScale)
        for lonDeg in stride(from: -150, through: 150, by: 30) {
            let x = ((Double(lonDeg) + 180.0) / 360.0) * w
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: h))
        }
        for latDeg in [-60.0, -30.0, 0.0, 30.0, 60.0] {
            let mY = WorldMapData.millerProjectY(latDeg)
            let y = ((mY + maxMY) / (2.0 * maxMY)) * h
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: w, y: y))
        }
        ctx.strokePath()

        @inline(__always)
        func toPoint(_ vertex: WorldMapVertex, lonShift: Double) -> CGPoint {
            let x = (((vertex.lon + lonShift) + 180.0) / 360.0) * w
            let y = ((vertex.millerY + maxMY) / (2.0 * maxMY)) * h
            return CGPoint(x: x, y: y)
        }

        let map = WorldMapData.shared

        // 3. Land & island polygons (even-odd fill preserves Caspian Sea, Great Lakes, etc.)
        ctx.setFillColor(palette.landCG)
        ctx.setStrokeColor(palette.coastCG)
        ctx.setLineWidth(0.75 * strokeScale)
        ctx.setLineJoin(.round)

        for rings in map.landPolygons {
            guard let outer = rings.first, outer.count >= 3 else { continue }
            var minLon = Double.greatestFiniteMagnitude
            var maxLon = -Double.greatestFiniteMagnitude
            for v in outer {
                if v.lon < minLon { minLon = v.lon }
                if v.lon > maxLon { maxLon = v.lon }
            }
            var shifts: [Double] = [0.0]
            if maxLon > 180.0 { shifts.append(-360.0) }
            if minLon < -180.0 { shifts.append(360.0) }

            for shift in shifts {
                ctx.beginPath()
                for ring in rings where ring.count >= 3 {
                    ctx.move(to: toPoint(ring[0], lonShift: shift))
                    for v in ring.dropFirst() {
                        ctx.addLine(to: toPoint(v, lonShift: shift))
                    }
                    ctx.closePath()
                }
                ctx.drawPath(using: .eoFillStroke)
            }
        }

        // 4. Internal sovereign country borders
        ctx.setStrokeColor(palette.borderCG)
        ctx.setLineWidth(0.62 * strokeScale)
        ctx.setLineCap(.round)
        for arc in map.borderArcs where arc.count >= 2 {
            var minLon = Double.greatestFiniteMagnitude
            var maxLon = -Double.greatestFiniteMagnitude
            for v in arc {
                if v.lon < minLon { minLon = v.lon }
                if v.lon > maxLon { maxLon = v.lon }
            }
            var shifts: [Double] = [0.0]
            if maxLon > 180.0 { shifts.append(-360.0) }
            if minLon < -180.0 { shifts.append(360.0) }

            for shift in shifts {
                ctx.beginPath()
                ctx.move(to: toPoint(arc[0], lonShift: shift))
                for v in arc.dropFirst() {
                    ctx.addLine(to: toPoint(v, lonShift: shift))
                }
                ctx.strokePath()
            }
        }

        return ctx.makeImage()
    }
}

enum ConnectionMapPrimitives {
    static func corridorIntersectsViewport(
        _ corridor: ConnectionMapCorridor,
        offset: Double,
        projection: ConnectionMapProjection,
        width: CGFloat
    ) -> Bool {
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        for hop in corridor.hops {
            let x = projection.project(hop.coordinate, lonOffset: offset).x
            if x < minX { minX = x }
            if x > maxX { maxX = x }
        }
        return maxX >= -40 && minX <= width + 40
    }

    static func drawHopMarker(
        context: inout GraphicsContext,
        hop: ConnectionMapHop,
        at pt: CGPoint,
        focused: Bool,
        dimmed: Bool,
        palette: ConnectionMapPalette
    ) {
        let alpha = dimmed ? 0.25 : 1.0
        switch hop.role {
        case .origin:
            let outer = CGRect(x: pt.x - 6.0, y: pt.y - 6.0, width: 12.0, height: 12.0)
            context.fill(Path(ellipseIn: outer), with: .color(palette.tunnelColor.opacity(0.16 * alpha)))
            let inner = CGRect(x: pt.x - 3.3, y: pt.y - 3.3, width: 6.6, height: 6.6)
            context.fill(Path(ellipseIn: inner), with: .color(palette.tunnelColor.opacity(alpha)))
            context.stroke(Path(ellipseIn: inner), with: .color(palette.landColor.opacity(alpha)), lineWidth: 1.2)
        case .relay:
            let ring = CGRect(x: pt.x - 3.8, y: pt.y - 3.8, width: 7.6, height: 7.6)
            context.fill(Path(ellipseIn: ring), with: .color(palette.landColor))
            context.stroke(Path(ellipseIn: ring), with: .color(palette.tunnelColor.opacity(alpha)), lineWidth: 1.8)
        case .exit:
            if focused {
                let halo = CGRect(x: pt.x - 9.5, y: pt.y - 9.5, width: 19.0, height: 19.0)
                context.fill(Path(ellipseIn: halo), with: .color(palette.tunnelColor.opacity(0.12)))
            }
            let dot = CGRect(x: pt.x - 4.1, y: pt.y - 4.1, width: 8.2, height: 8.2)
            context.fill(Path(ellipseIn: dot), with: .color(palette.tunnelColor.opacity(alpha)))
            context.stroke(Path(ellipseIn: dot), with: .color(palette.landColor.opacity(alpha)), lineWidth: 1.1)
        case .target:
            let dot = CGRect(x: pt.x - 2.6, y: pt.y - 2.6, width: 5.2, height: 5.2)
            context.fill(Path(ellipseIn: dot), with: .color(Color.secondary.opacity(0.75 * alpha)))
        }
    }

    static func drawRelayMicroDot(
        context: inout GraphicsContext,
        segments: [[CGPoint]],
        corridorInfos: [ConnectionMapSegment],
        time: TimeInterval,
        focused: Bool,
        palette: ConnectionMapPalette
    ) {
        let speedPtsPerSec = 135.0
        var durations: [Double] = []
        var cumulativeLengths: [[Double]] = []
        var totalCycle = 0.0

        for pts in segments {
            var cum: [Double] = [0.0]
            var acc = 0.0
            for i in 1..<pts.count {
                acc += Double(hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y))
                cum.append(acc)
            }
            let dur = min(2.5, max(0.55, acc / speedPtsPerSec))
            durations.append(dur)
            cumulativeLengths.append(cum)
            totalCycle += dur
        }
        totalCycle += 0.25
        guard totalCycle > 0.3 else { return }

        var phase = time.truncatingRemainder(dividingBy: totalCycle)
        if phase < 0 { phase += totalCycle }

        for idx in segments.indices {
            let dur = durations[idx]
            if phase <= dur {
                let progress = phase / max(0.001, dur)
                let cum = cumulativeLengths[idx]
                let targetDist = progress * (cum.last ?? 0.0)
                let pts = segments[idx]
                var segIndex = 0
                while segIndex + 1 < cum.count && cum[segIndex + 1] < targetDist {
                    segIndex += 1
                }
                let startD = cum[segIndex]
                let endD = cum[min(segIndex + 1, cum.count - 1)]
                let localT = endD > startD ? (targetDist - startD) / (endD - startD) : 0.0
                let p0 = pts[segIndex]
                let p1 = pts[min(segIndex + 1, pts.count - 1)]
                let pos = CGPoint(x: p0.x + (p1.x - p0.x) * localT, y: p0.y + (p1.y - p0.y) * localT)
                let isTunnel = idx < corridorInfos.count ? corridorInfos[idx].isEncryptedTunnel : true
                let r: CGFloat = focused ? 2.1 : 1.7
                let rect = CGRect(x: pos.x - r, y: pos.y - r, width: r * 2, height: r * 2)
                let dotColor = isTunnel
                    ? palette.tunnelColor.opacity(focused ? 0.92 : 0.72)
                    : Color.secondary.opacity(focused ? 0.78 : 0.58)
                context.fill(Path(ellipseIn: rect), with: .color(dotColor))
                return
            }
            phase -= dur
        }
    }
}
