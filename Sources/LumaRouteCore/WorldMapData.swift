import Foundation

public struct WorldMapVertex: Sendable, Equatable {
    public let lon: Double
    public let lat: Double
    public let millerY: Double

    public init(lon: Double, lat: Double, millerY: Double) {
        self.lon = lon
        self.lat = lat
        self.millerY = millerY
    }
}

/// Decodes the bundled Natural Earth 1:50m delta-encoded vector geometry once and
/// precomputes continuous unwrapped longitudes plus Miller cylindrical Y coordinates.
public struct WorldMapData: Sendable {
    public static let maxLatitude: Double = 85.0
    public static let millerMaxY: Double = millerProjectY(maxLatitude)

    public let landPolygons: [[[WorldMapVertex]]]
    public let borderArcs: [[WorldMapVertex]]

    public static let shared: WorldMapData = loadBundled()

    public init(landPolygons: [[[WorldMapVertex]]], borderArcs: [[WorldMapVertex]]) {
        self.landPolygons = landPolygons
        self.borderArcs = borderArcs
    }

    @inline(__always)
    public static func millerProjectY(_ latDegrees: Double) -> Double {
        let clamped = min(maxLatitude, max(-maxLatitude, latDegrees))
        let rad = clamped * .pi / 180.0
        return 1.25 * Foundation.log(Foundation.tan(.pi / 4.0 + 0.4 * rad))
    }

    private struct RawPayload: Decodable {
        let s: Double
        let l: [[[Int]]]
        let b: [[Int]]
    }

    public static func loadBundled() -> WorldMapData {
        guard let url = L10n.resourceBundle.url(forResource: "world-50m", withExtension: "json"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let decoded = try? JSONDecoder().decode(RawPayload.self, from: data),
              decoded.s > 0 else {
            return WorldMapData(landPolygons: [], borderArcs: [])
        }
        let invScale = 1.0 / decoded.s
        let polygons = decoded.l.map { rings in
            rings.map { decodeDeltaRing($0, invScale: invScale) }
        }
        let borders = decoded.b.map { decodeDeltaRing($0, invScale: invScale) }
        return WorldMapData(landPolygons: polygons, borderArcs: borders)
    }

    private static func decodeDeltaRing(_ encoded: [Int], invScale: Double) -> [WorldMapVertex] {
        guard encoded.count >= 2 else { return [] }
        var vertices: [WorldMapVertex] = []
        vertices.reserveCapacity(encoded.count / 2)
        var qx = 0
        var qy = 0
        var previousLon: Double?
        var index = 0
        while index + 1 < encoded.count {
            qx += encoded[index]
            qy += encoded[index + 1]
            index += 2
            var lon = Double(qx) * invScale
            let lat = Double(qy) * invScale
            // Unwrap consecutive vertices that cross ±180° (e.g. Chukotka / Wrangel Island)
            // so polygon fills never sweep backwards 360° across the whole map.
            if let prev = previousLon {
                while lon - prev > 180.0 { lon -= 360.0 }
                while lon - prev < -180.0 { lon += 360.0 }
            }
            previousLon = lon
            vertices.append(WorldMapVertex(lon: lon, lat: lat, millerY: millerProjectY(lat)))
        }
        return vertices
    }
}
