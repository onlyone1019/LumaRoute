import Foundation

public enum ConnectionMapHopRole: String, Sendable, Equatable {
    case origin
    case relay
    case exit
    case target
}

public struct ConnectionMapHop: Identifiable, Sendable, Equatable {
    public let id: String
    public let role: ConnectionMapHopRole
    public let label: String
    public let detail: String
    public let coordinate: GeoCoordinate
    public let showsHiddenOriginBadge: Bool

    public init(id: String, role: ConnectionMapHopRole, label: String, detail: String, coordinate: GeoCoordinate, showsHiddenOriginBadge: Bool = false) {
        self.id = id
        self.role = role
        self.label = label
        self.detail = detail
        self.coordinate = coordinate
        self.showsHiddenOriginBadge = showsHiddenOriginBadge
    }
}

public struct ConnectionMapSegment: Sendable, Equatable {
    public let isEncryptedTunnel: Bool
    public let points: [GeoCoordinate]

    public init(isEncryptedTunnel: Bool, points: [GeoCoordinate]) {
        self.isEncryptedTunnel = isEncryptedTunnel
        self.points = points
    }
}

public struct ConnectionMapCorridor: Identifiable, Sendable, Equatable {
    public let id: String
    public let isDirect: Bool
    public let hops: [ConnectionMapHop]
    public let segments: [ConnectionMapSegment]
    public let connectionIDs: [String]
    public let representativeConnectionID: String
    public let processNames: Set<String>
    public let connectionCount: Int
    public let totalBytes: Int64
    public let activeBytesDelta: Int64
}

public struct ConnectionMapAppSummary: Identifiable, Sendable, Equatable {
    public let id: String
    public let processName: String
    public let connectionCount: Int
    public let totalBytes: Int64
    public let representativeConnectionID: String
}

public struct ConnectionMapCamera: Sendable, Equatable {
    public var centerLon: Double
    public var centerLat: Double
    public var zoom: Double

    public init(centerLon: Double, centerLat: Double = 14.0, zoom: Double = 1.08) {
        self.centerLon = centerLon
        self.centerLat = centerLat
        self.zoom = zoom
    }
}

public struct ConnectionMapSnapshot: Sendable, Equatable {
    public let origin: GeoLocationMatch?
    public let isOriginHidden: Bool
    public let corridors: [ConnectionMapCorridor]
    public let appSummaries: [ConnectionMapAppSummary]
    public let connectionToCorridorID: [String: String]
    public let plottedConnectionCount: Int
    public let recommendedCamera: ConnectionMapCamera

    public static let empty = ConnectionMapSnapshot(
        origin: nil, isOriginHidden: false, corridors: [], appSummaries: [],
        connectionToCorridorID: [:], plottedConnectionCount: 0,
        recommendedCamera: ConnectionMapCamera(centerLon: 138.0, centerLat: 16.0, zoom: 1.12)
    )

    public init(origin: GeoLocationMatch?, isOriginHidden: Bool, corridors: [ConnectionMapCorridor], appSummaries: [ConnectionMapAppSummary], connectionToCorridorID: [String: String], plottedConnectionCount: Int, recommendedCamera: ConnectionMapCamera) {
        self.origin = origin; self.isOriginHidden = isOriginHidden; self.corridors = corridors
        self.appSummaries = appSummaries; self.connectionToCorridorID = connectionToCorridorID
        self.plottedConnectionCount = plottedConnectionCount; self.recommendedCamera = recommendedCamera
    }
}

public enum ConnectionChainTopology {
    private static let builtinPolicies: Set<String> = [
        "DIRECT", "REJECT", "REJECT-DROP", "PASS", "PASS-RULE", "COMPATIBLE", "GLOBAL"
    ]

    public static func buildSnapshot(
        connections: [LiveConnection],
        originMode: MapOriginMode,
        timeZone: TimeZone = .current,
        proxies: [String: ProxyNode] = [:],
        proxyChains: [ProxyChain] = [],
        nodeEndpoints: [String: ProxyNodeEndpoint] = [:],
        compositionNodeIDs: [String: String] = [:],
        previousConnectionBytes: [String: Int64] = [:],
        mmdb: MMDBCountryReader = .shared
    ) -> ConnectionMapSnapshot {
        let origin = GeoCoordinateCatalog.resolveOrigin(mode: originMode, timeZone: timeZone)
        let isHidden = (originMode == .hidden)
        let activeChainsByGroup: [String: ProxyChain] = Dictionary(
            proxyChains.filter(\.enabled).map { ($0.groupName, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        struct Bucket {
            var isDirect: Bool
            var rawHops: [ConnectionMapHop]
            var connectionIDs: [String] = []
            var representativeID: String
            var representativeBytes: Int64
            var processNames: Set<String> = []
            var totalBytes: Int64 = 0
            var activeDelta: Int64 = 0
        }

        struct AppBucket {
            var count: Int = 0
            var totalBytes: Int64 = 0
            var topConnectionID: String
            var topBytes: Int64
        }

        var buckets: [String: Bucket] = [:]
        var bucketOrder: [String] = []
        var appBuckets: [String: AppBucket] = [:]
        var connToCorridor: [String: String] = [:]
        var nodeLocationCache: [String: (displayName: String, match: GeoLocationMatch)?] = [:]
        var plottedCount = 0

        func resolveProxyDisplayAndLocation(_ rawNodeName: String) -> (displayName: String, match: GeoLocationMatch)? {
            if let hit = nodeLocationCache[rawNodeName] { return hit }
            // Composition profiles clone ProxyChain landing nodes under `chain.groupName` ("链式 · <name>")
            // as a non-group leaf proxy. Map back to the underlying physical landing node name.
            let effectiveName: String
            let serverFallback: String?
            if proxies[rawNodeName]?.isGroup != true, let chain = activeChainsByGroup[rawNodeName] {
                if let identity = chain.landingIdentity,
                   let mapped = compositionNodeIDs.first(where: { $0.value == identity })?.key {
                    effectiveName = mapped
                } else {
                    effectiveName = chain.landing
                }
                serverFallback = nodeEndpoints[rawNodeName]?.server ?? nodeEndpoints[effectiveName]?.server
            } else {
                effectiveName = rawNodeName
                serverFallback = nodeEndpoints[rawNodeName]?.server
            }
            guard let loc = GeoCoordinateCatalog.resolveNodeLocation(name: effectiveName, serverHost: serverFallback, mmdb: mmdb) else {
                nodeLocationCache[rawNodeName] = nil
                return nil
            }
            let clean = GeoCoordinateCatalog.stripInternalNodeDecorations(effectiveName)
            let resolved = (displayName: clean, match: loc)
            nodeLocationCache[rawNodeName] = resolved
            return resolved
        }

        func separatedCoordinate(_ base: GeoCoordinate, existingHops: [ConnectionMapHop]) -> GeoCoordinate {
            var candidate = base
            let offsets: [(Double, Double)] = [
                (0.65, 1.15), (-0.65, 1.15), (0.85, -1.15), (-0.85, -1.15), (1.30, 0.45), (-1.30, -0.45)
            ]
            var attempt = 0
            while existingHops.contains(where: {
                abs($0.coordinate.lat - candidate.lat) < 0.45 && abs($0.coordinate.lon - candidate.lon) < 0.45
            }) && attempt < offsets.count {
                let delta = offsets[attempt]
                candidate = GeoCoordinate(lat: base.lat + delta.0, lon: base.lon + delta.1)
                attempt += 1
            }
            return candidate
        }

        for conn in connections {
            let route = resolvePhysicalRoute(
                for: conn,
                proxies: proxies,
                proxyChains: proxyChains,
                nodeEndpoints: nodeEndpoints,
                compositionNodeIDs: compositionNodeIDs
            )
            if case .rejected = route { continue }

            var hops: [ConnectionMapHop] = []
            if let origin {
                hops.append(ConnectionMapHop(
                    id: "origin:\(origin.code)",
                    role: .origin,
                    label: origin.label,
                    detail: L10n.t("connections.map.node.local_mac"),
                    coordinate: origin.coordinate
                ))
            }

            let isDirect: Bool
            if case .proxied(let proxyNames) = route {
                isDirect = false
                for (originalIdx, rawName) in proxyNames.enumerated() {
                    // Determine role from the original physical chain index BEFORE skipping unlocated hops,
                    // so an unlocated final landing exit never falsely promotes an upstream relay to `.exit`.
                    let role: ConnectionMapHopRole = (originalIdx == proxyNames.count - 1) ? .exit : .relay
                    guard let resolved = resolveProxyDisplayAndLocation(rawName) else { continue }
                    let coord = separatedCoordinate(resolved.match.coordinate, existingHops: hops)
                    hops.append(ConnectionMapHop(
                        id: "\(role.rawValue):\(resolved.displayName)",
                        role: role,
                        label: conciseNodeLabel(resolved.displayName, fallback: resolved.match.label),
                        detail: resolved.displayName,
                        coordinate: coord,
                        showsHiddenOriginBadge: isHidden && hops.isEmpty
                    ))
                }
            } else {
                isDirect = true
            }

            if let destIP = conn.metadata.destinationIP,
               let iso = mmdb.countryCode(for: destIP),
               let targetMatch = GeoCoordinateCatalog.countryLocation(forISO: iso) {
                let targetCoord = separatedCoordinate(targetMatch.coordinate, existingHops: hops)
                hops.append(ConnectionMapHop(
                    id: "target:\(iso)",
                    role: .target,
                    label: targetMatch.label,
                    detail: conn.target,
                    coordinate: targetCoord,
                    showsHiddenOriginBadge: isHidden && hops.isEmpty
                ))
            }

            let minHops = isHidden ? 1 : 2
            guard hops.count >= minHops else { continue }
            plottedCount += 1

            let corridorKey = (isDirect ? "D|" : "P|") + hops.map(\.id).joined(separator: "->")
            let bytes = max(0, conn.upload) + max(0, conn.download)
            let delta = previousConnectionBytes[conn.id].map { max(0, bytes - $0) } ?? 0
            let proc = conn.processName

            if var existing = buckets[corridorKey] {
                existing.connectionIDs.append(conn.id)
                if bytes > existing.representativeBytes {
                    existing.representativeBytes = bytes
                    existing.representativeID = conn.id
                }
                existing.processNames.insert(proc)
                existing.totalBytes += bytes
                existing.activeDelta += delta
                buckets[corridorKey] = existing
            } else {
                bucketOrder.append(corridorKey)
                buckets[corridorKey] = Bucket(
                    isDirect: isDirect,
                    rawHops: hops,
                    connectionIDs: [conn.id],
                    representativeID: conn.id,
                    representativeBytes: bytes,
                    processNames: [proc],
                    totalBytes: bytes,
                    activeDelta: delta
                )
            }
            connToCorridor[conn.id] = corridorKey

            if var app = appBuckets[proc] {
                app.count += 1
                app.totalBytes += bytes
                if bytes > app.topBytes {
                    app.topBytes = bytes
                    app.topConnectionID = conn.id
                }
                appBuckets[proc] = app
            } else {
                appBuckets[proc] = AppBucket(count: 1, totalBytes: bytes, topConnectionID: conn.id, topBytes: bytes)
            }
        }

        let defaultAnchorLon: Double
        if let origin {
            defaultAnchorLon = ConnectionChainGeometry.naturalCameraCenterLon(forOriginLon: origin.coordinate.lon)
        } else {
            let rawCoords = bucketOrder.compactMap { buckets[$0] }.flatMap { $0.rawHops.map(\.coordinate) }
            defaultAnchorLon = ConnectionChainGeometry.circularMeanLongitude(of: rawCoords, fallback: 15.0)
        }

        var corridors: [ConnectionMapCorridor] = []
        corridors.reserveCapacity(bucketOrder.count)
        for key in bucketOrder {
            guard let bucket = buckets[key] else { continue }
            let unwrappedHops = ConnectionChainGeometry.unwrapCorridorHops(bucket.rawHops, preferredCenterLon: defaultAnchorLon)
            let segments = ConnectionChainGeometry.buildSegments(for: unwrappedHops, isDirect: bucket.isDirect)
            corridors.append(ConnectionMapCorridor(
                id: key,
                isDirect: bucket.isDirect,
                hops: unwrappedHops,
                segments: segments,
                connectionIDs: bucket.connectionIDs,
                representativeConnectionID: bucket.representativeID,
                processNames: bucket.processNames,
                connectionCount: bucket.connectionIDs.count,
                totalBytes: bucket.totalBytes,
                activeBytesDelta: bucket.activeDelta
            ))
        }

        let appSummaries = appBuckets.map { name, bucket in
            ConnectionMapAppSummary(
                id: name,
                processName: name,
                connectionCount: bucket.count,
                totalBytes: bucket.totalBytes,
                representativeConnectionID: bucket.topConnectionID
            )
        }.sorted { ($0.connectionCount, $0.totalBytes, $1.processName) > ($1.connectionCount, $1.totalBytes, $0.processName) }

        let camera = ConnectionChainGeometry.computeRecommendedCamera(
            origin: origin,
            corridors: corridors,
            fallbackCenterLon: defaultAnchorLon
        )
        return ConnectionMapSnapshot(
            origin: origin,
            isOriginHidden: isHidden,
            corridors: corridors,
            appSummaries: appSummaries,
            connectionToCorridorID: connToCorridor,
            plottedConnectionCount: plottedCount,
            recommendedCamera: camera
        )
    }

    private enum PhysicalRoute {
        case rejected
        case direct
        case proxied([String])
    }

    private static func resolvePhysicalRoute(
        for connection: LiveConnection,
        proxies: [String: ProxyNode],
        proxyChains: [ProxyChain],
        nodeEndpoints: [String: ProxyNodeEndpoint],
        compositionNodeIDs: [String: String]
    ) -> PhysicalRoute {
        let chain = connection.chains ?? []
        if chain.contains("REJECT") || chain.contains("REJECT-DROP") {
            return .rejected
        }
        if chain.isEmpty || chain.first == "DIRECT" || (chain.count == 1 && chain[0] == "DIRECT") {
            return .direct
        }

        // In Composition profiles, `chain.groupName` ("链式 · <name>") is a cloned non-group leaf proxy,
        // whereas in single-subscription profiles it is a Selector group (`proxies[name]?.isGroup == true`).
        let nonGroups = chain.filter { name in
            !builtinPolicies.contains(name) && proxies[name]?.isGroup != true
        }
        guard let landingRaw = nonGroups.first ?? chain.first(where: { !builtinPolicies.contains($0) }) else {
            return .direct
        }
        if builtinPolicies.contains(landingRaw) {
            return landingRaw == "DIRECT" ? .direct : .rejected
        }

        let landingLeaf = resolveToPhysicalLeaf(landingRaw, proxies: proxies)
        var orderedLeaves: [String] = [landingLeaf]
        var visited: Set<String> = [landingLeaf, landingRaw]

        var cursor = landingRaw
        for step in 0..<6 {
            let isInitialLanding = (step == 0)
            var nextCandidate: String?
            if let dialer = nodeEndpoints[cursor]?.dialerProxy, !dialer.isEmpty {
                nextCandidate = dialer
            } else if isInitialLanding, let dialer = nodeEndpoints[landingLeaf]?.dialerProxy, !dialer.isEmpty {
                nextCandidate = dialer
            } else if let matchedChain = matchingProxyChain(
                cursor: cursor,
                fullChains: chain,
                isInitialLanding: isInitialLanding,
                proxyChains: proxyChains
            ) {
                nextCandidate = resolveProxyChainUpstreamName(
                    matchedChain,
                    proxies: proxies,
                    compositionNodeIDs: compositionNodeIDs
                )
            }
            guard let candidate = nextCandidate, !builtinPolicies.contains(candidate) else { break }
            let physicalUpstream = resolveToPhysicalLeaf(candidate, proxies: proxies)
            guard !physicalUpstream.isEmpty, !builtinPolicies.contains(physicalUpstream),
                  visited.insert(physicalUpstream).inserted else {
                break
            }
            orderedLeaves.insert(physicalUpstream, at: 0)
            cursor = physicalUpstream
        }

        if nonGroups.count > 1 {
            for extra in nonGroups.dropFirst() {
                let leaf = resolveToPhysicalLeaf(extra, proxies: proxies)
                if !builtinPolicies.contains(leaf) && visited.insert(leaf).inserted {
                    orderedLeaves.insert(leaf, at: 0)
                }
            }
        }
        return .proxied(orderedLeaves)
    }

    private static func resolveToPhysicalLeaf(_ start: String, proxies: [String: ProxyNode]) -> String {
        var current = start
        var seen: Set<String> = []
        while seen.insert(current).inserted {
            guard let node = proxies[current], node.isGroup, let now = node.now, !now.isEmpty else {
                break
            }
            current = now
        }
        return current
    }

    private static func matchingProxyChain(
        cursor: String,
        fullChains: [String],
        isInitialLanding: Bool,
        proxyChains: [ProxyChain]
    ) -> ProxyChain? {
        for item in proxyChains where item.enabled {
            if cursor.hasPrefix(item.nodePrefix) || cursor == item.groupName {
                return item
            }
            if isInitialLanding && fullChains.contains(item.groupName) {
                return item
            }
        }
        return nil
    }

    private static func resolveProxyChainUpstreamName(
        _ chain: ProxyChain,
        proxies: [String: ProxyNode],
        compositionNodeIDs: [String: String]
    ) -> String? {
        if let autoGroup = chain.resolvedAutoUpstreamGroup {
            return proxies[autoGroup]?.now
        }
        if chain.upstreamProvider != nil, let providerNow = proxies[chain.providerName + " · 前置"]?.now, !providerNow.isEmpty {
            return providerNow
        }
        if let identity = chain.upstreamIdentity,
           let matched = compositionNodeIDs.first(where: { $0.value == identity })?.key {
            return matched
        }
        return chain.upstream.isEmpty ? nil : chain.upstream
    }

    private static func conciseNodeLabel(_ cleanName: String, fallback: String) -> String {
        var scalars = cleanName.unicodeScalars[...]
        while let first = scalars.first,
              (0x1F1E6...0x1F1FF).contains(first.value) || first == " " || first == "-" {
            scalars.removeFirst()
        }
        let trimmed = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return fallback }
        if trimmed.count <= 18 { return trimmed }
        return String(trimmed.prefix(17)) + "…"
    }
}
