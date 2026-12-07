import Foundation

/// Spherical great-circle Slerp, continuous longitude unwrapping, trans-oceanic
/// backtracking lane separation, and viewport fit-bounds calculation.
public enum ConnectionChainGeometry {
    @inline(__always)
    public static func wrapLon(_ lon: Double) -> Double {
        var v = lon.truncatingRemainder(dividingBy: 360.0)
        if v > 180.0 { v -= 360.0 }
        if v < -180.0 { v += 360.0 }
        return v
    }

    public static func naturalCameraCenterLon(forOriginLon lon: Double) -> Double {
        if lon >= 65.0 && lon <= 155.0 { return min(155.0, lon + 22.0) }
        if lon <= -35.0 { return lon + 20.0 }
        return lon + 4.0
    }

    /// Computes circular mean of hop longitudes in degrees `[-180, 180]` so hidden-origin routes
    /// crossing the Pacific (e.g. Tokyo <-> Los Angeles) unwrap onto a single coherent branch.
    public static func circularMeanLongitude(of coordinates: [GeoCoordinate], fallback: Double = 15.0) -> Double {
        guard !coordinates.isEmpty else { return fallback }
        var sumSin = 0.0
        var sumCos = 0.0
        for coord in coordinates {
            let rad = coord.lon * .pi / 180.0
            sumSin += Foundation.sin(rad)
            sumCos += Foundation.cos(rad)
        }
        guard hypot(sumSin, sumCos) > 1e-6 else { return fallback }
        return Foundation.atan2(sumSin, sumCos) * 180.0 / .pi
    }

    public static func unwrapCorridorHops(_ hops: [ConnectionMapHop], preferredCenterLon: Double) -> [ConnectionMapHop] {
        guard let first = hops.first else { return [] }
        var result: [ConnectionMapHop] = []
        result.reserveCapacity(hops.count)
        var firstLon = first.coordinate.lon
        while firstLon - preferredCenterLon > 180.0 { firstLon -= 360.0 }
        while firstLon - preferredCenterLon < -180.0 { firstLon += 360.0 }
        result.append(ConnectionMapHop(
            id: first.id, role: first.role, label: first.label, detail: first.detail,
            coordinate: GeoCoordinate(lat: first.coordinate.lat, lon: firstLon),
            showsHiddenOriginBadge: first.showsHiddenOriginBadge
        ))
        var prevLon = firstLon
        for hop in hops.dropFirst() {
            var lon = hop.coordinate.lon
            while lon - prevLon > 180.0 { lon -= 360.0 }
            while lon - prevLon < -180.0 { lon += 360.0 }
            let delta = abs(lon - prevLon)
            if delta >= 165.0 && delta <= 195.0 {
                let alt = lon > prevLon ? (lon - 360.0) : (lon + 360.0)
                if abs(((prevLon + alt) * 0.5) - preferredCenterLon) < abs(((prevLon + lon) * 0.5) - preferredCenterLon) {
                    lon = alt
                }
            }
            prevLon = lon
            result.append(ConnectionMapHop(
                id: hop.id, role: hop.role, label: hop.label, detail: hop.detail,
                coordinate: GeoCoordinate(lat: hop.coordinate.lat, lon: lon),
                showsHiddenOriginBadge: hop.showsHiddenOriginBadge
            ))
        }
        return result
    }

    public static func buildSegments(for hops: [ConnectionMapHop], isDirect: Bool) -> [ConnectionMapSegment] {
        guard hops.count >= 2 else { return [] }
        var segments: [ConnectionMapSegment] = []
        segments.reserveCapacity(hops.count - 1)
        var previousDLon: Double = 0
        for idx in 0..<(hops.count - 1) {
            let from = hops[idx]
            let to = hops[idx + 1]
            let dLon = to.coordinate.lon - from.coordinate.lon
            let isBacktracking = abs(previousDLon) > 35.0 && abs(dLon) > 35.0 && (previousDLon * dLon < 0)
            let isEncrypted = !isDirect && to.role != .target
            let pts = slerpPoints(from: from.coordinate, to: to.coordinate, backtracking: isBacktracking)
            segments.append(ConnectionMapSegment(isEncryptedTunnel: isEncrypted, points: pts))
            previousDLon = dLon
        }
        return segments
    }

    public static func slerpPoints(from a: GeoCoordinate, to b: GeoCoordinate, backtracking: Bool) -> [GeoCoordinate] {
        let dLat = b.lat - a.lat
        let dLon = b.lon - a.lon
        let absDLon = abs(dLon)
        let planarDist = hypot(dLat, dLon)
        if planarDist < 2.2 {
            let steps = 12
            let arch = max(0.35, planarDist * 0.28)
            return (0...steps).map { i in
                let t = Double(i) / Double(steps)
                let lat = a.lat + dLat * t + Foundation.sin(.pi * t) * arch
                let lon = a.lon + dLon * t
                return GeoCoordinate(lat: softPolarRollOff(lat, endpointExact: i == 0 || i == steps), lon: lon)
            }
        }

        let steps = 36
        let laneDip = backtracking ? -min(13.0, 0.085 * absDLon) : 0.0

        // Near-polar / trans-meridian spans (|dLon| > 128°): 3D great circles pass within a few degrees
        // of 90°N/S where cylindrical longitude jumps ~180° in one step. Use a strictly monotonic-longitude
        // spherical arch with smooth C∞ tanh polar roll-off so curves never clip flat or wrap 360°.
        if absDLon > 128.0 {
            let avgLat = (a.lat + b.lat) * 0.5
            let hemisphereSign: Double = avgLat >= -8.0 ? 1.0 : -1.0
            let archHeight = backtracking
                ? laneDip
                : hemisphereSign * min(29.0, 10.0 + absDLon * 0.105)
            return (0...steps).map { i in
                let t = Double(i) / Double(steps)
                let shape = Foundation.pow(Foundation.sin(.pi * t), 0.88)
                let rawLat = a.lat + dLat * t + shape * archHeight
                let lat = softPolarRollOff(rawLat, endpointExact: i == 0 || i == steps)
                let lon = (i == 0) ? a.lon : ((i == steps) ? b.lon : (a.lon + dLon * t))
                return GeoCoordinate(lat: lat, lon: lon)
            }
        }

        let lat1 = a.lat * .pi / 180.0
        let lon1 = a.lon * .pi / 180.0
        let lat2 = b.lat * .pi / 180.0
        let lon2 = b.lon * .pi / 180.0

        let v1 = (
            x: Foundation.cos(lat1) * Foundation.cos(lon1),
            y: Foundation.cos(lat1) * Foundation.sin(lon1),
            z: Foundation.sin(lat1)
        )
        let v2 = (
            x: Foundation.cos(lat2) * Foundation.cos(lon2),
            y: Foundation.cos(lat2) * Foundation.sin(lon2),
            z: Foundation.sin(lat2)
        )
        let dot = min(1.0, max(-1.0, v1.x * v2.x + v1.y * v2.y + v1.z * v2.z))
        let omega = Foundation.acos(dot)
        let sinOmega = Foundation.sin(omega)

        var points: [GeoCoordinate] = []
        points.reserveCapacity(steps + 1)
        var prevLon = a.lon
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let x: Double, y: Double, z: Double
            if sinOmega < 1e-5 {
                x = v1.x + (v2.x - v1.x) * t
                y = v1.y + (v2.y - v1.y) * t
                z = v1.z + (v2.z - v1.z) * t
            } else {
                let w1 = Foundation.sin((1.0 - t) * omega) / sinOmega
                let w2 = Foundation.sin(t * omega) / sinOmega
                x = w1 * v1.x + w2 * v2.x
                y = w1 * v1.y + w2 * v2.y
                z = w1 * v1.z + w2 * v2.z
            }
            var lat = Foundation.atan2(z, hypot(x, y)) * 180.0 / .pi
            if laneDip != 0 {
                lat += Foundation.sin(.pi * t) * laneDip
            }
            lat = softPolarRollOff(lat, endpointExact: i == 0 || i == steps)

            var lon = Foundation.atan2(y, x) * 180.0 / .pi
            while lon - prevLon > 180.0 { lon -= 360.0 }
            while lon - prevLon < -180.0 { lon += 360.0 }
            if i == 0 { lon = a.lon }
            if i == steps { lon = b.lon }
            prevLon = lon
            points.append(GeoCoordinate(lat: lat, lon: lon))
        }
        return points
    }

    @inline(__always)
    private static func softPolarRollOff(_ lat: Double, endpointExact: Bool) -> Double {
        if endpointExact { return min(80.0, max(-70.0, lat)) }
        if lat > 54.0 {
            return 54.0 + 16.5 * Foundation.tanh((lat - 54.0) / 16.5)
        }
        if lat < -46.0 {
            return -46.0 - 11.5 * Foundation.tanh((-46.0 - lat) / 11.5)
        }
        return lat
    }

    public static func computeRecommendedCamera(
        origin: GeoLocationMatch?,
        corridors: [ConnectionMapCorridor],
        fallbackCenterLon: Double
    ) -> ConnectionMapCamera {
        var allLons: [Double] = []
        var allLats: [Double] = []
        for corridor in corridors {
            for hop in corridor.hops {
                allLons.append(hop.coordinate.lon)
                allLats.append(hop.coordinate.lat)
            }
            for seg in corridor.segments {
                for pt in seg.points {
                    allLons.append(pt.lon)
                    allLats.append(pt.lat)
                }
            }
        }
        guard let minLon = allLons.min(), let maxLon = allLons.max(),
              let minLat = allLats.min(), let maxLat = allLats.max() else {
            let baseLat = origin.map { min(26.0, max(-14.0, $0.coordinate.lat * 0.45)) } ?? 16.0
            return ConnectionMapCamera(centerLon: wrapLon(fallbackCenterLon), centerLat: baseLat, zoom: 1.12)
        }

        let spanLon = max(20.0, maxLon - minLon)
        let midLon = wrapLon((minLon + maxLon) * 0.5)
        let midLat = min(28.0, max(-18.0, (minLat + maxLat) * 0.42))
        let zoom: Double
        if spanLon > 220.0 {
            zoom = max(1.0, min(1.12, 336.0 / (spanLon + 36.0)))
        } else if spanLon > 135.0 {
            zoom = max(1.06, min(1.28, 305.0 / (spanLon + 52.0)))
        } else {
            zoom = max(1.18, min(1.55, 265.0 / (spanLon + 80.0)))
        }
        return ConnectionMapCamera(centerLon: midLon, centerLat: midLat, zoom: zoom)
    }
}
