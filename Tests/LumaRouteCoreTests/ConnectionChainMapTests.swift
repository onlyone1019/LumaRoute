import Foundation
import XCTest
@testable import LumaRouteCore

final class ConnectionChainMapTests: XCTestCase {
    private func makeConnection(
        id: String,
        host: String = "api.openai.com",
        destinationIP: String? = "8.8.8.8",
        process: String = "Cursor",
        chains: [String],
        upload: Int64 = 1024,
        download: Int64 = 4096
    ) throws -> LiveConnection {
        var meta: [String: Any] = [
            "host": host,
            "destinationPort": "443",
            "sourceIP": "127.0.0.1",
            "sourcePort": "52000",
            "network": "tcp",
            "type": "HTTPS",
            "process": process
        ]
        if let destinationIP {
            meta["destinationIP"] = destinationIP
        }
        let payload: [String: Any] = [
            "id": id,
            "metadata": meta,
            "upload": upload,
            "download": download,
            "chains": chains,
            "rule": "DOMAIN-SUFFIX",
            "rulePayload": host
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(LiveConnection.self, from: data)
    }

    func testBundledWorldMapDataDecodingAndAntimeridianUnwrapping() {
        let world = WorldMapData.shared
        XCTAssertEqual(world.landPolygons.count, 820)
        XCTAssertEqual(world.borderArcs.count, 358)

        for rings in world.landPolygons {
            XCTAssertFalse(rings.isEmpty)
            for ring in rings {
                XCTAssertGreaterThanOrEqual(ring.count, 3)
                for idx in 1..<ring.count {
                    let jump = abs(ring[idx].lon - ring[idx - 1].lon)
                    XCTAssertLessThanOrEqual(jump, 180.01, "Polygon ring crossed antimeridian without unwrapping")
                    XCTAssertLessThanOrEqual(abs(ring[idx].millerY), WorldMapData.millerMaxY + 1e-6)
                }
            }
        }
    }

    func testMMDBOfflineCountryLookupAndPrivateIPFiltering() throws {
        let reader = MMDBCountryReader.shared

        // Public IPv4 & IPv6
        XCTAssertEqual(reader.countryCode(for: "8.8.8.8"), "US")
        XCTAssertEqual(reader.countryCode(for: "223.5.5.5"), "CN")
        XCTAssertNotNil(reader.countryCode(for: "1.1.1.1"))
        XCTAssertEqual(reader.countryCode(for: "2001:4860:4860::8888"), "US")

        // Private, loopback, link-local, CGNAT, Fake-IP, documentation, invalid
        for nonPublic in [
            "127.0.0.1",
            "10.0.0.1",
            "192.168.1.24",
            "172.20.10.2",
            "100.64.0.18",
            "198.18.0.42",
            "198.19.12.9",
            "169.254.1.1",
            "0.0.0.0",
            "::1",
            "fe80::1%en0",
            "fc00::1234",
            "::ffff:192.168.1.88",
            "invalid-ip"
        ] {
            XCTAssertNil(reader.countryCode(for: nonPublic), "Expected nil for non-public IP \(nonPublic)")
        }
    }

    func testOriginTimeZonesPrivacyModeAndPersistence() throws {
        let shanghaiTZ = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let nyTZ = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let berlinTZ = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))

        let sh = try XCTUnwrap(GeoCoordinateCatalog.resolveOrigin(mode: .automatic, timeZone: shanghaiTZ))
        XCTAssertEqual(sh.code, "CN")
        XCTAssertEqual(sh.coordinate.lon, 121.47, accuracy: 0.5)

        let ny = try XCTUnwrap(GeoCoordinateCatalog.resolveOrigin(mode: .automatic, timeZone: nyTZ))
        XCTAssertEqual(ny.code, "US")
        XCTAssertEqual(ny.coordinate.lon, -74.01, accuracy: 0.5)

        let ber = try XCTUnwrap(GeoCoordinateCatalog.resolveOrigin(mode: .automatic, timeZone: berlinTZ))
        XCTAssertEqual(ber.code, "DE")
        XCTAssertEqual(ber.coordinate.lon, 13.40, accuracy: 0.5)

        XCTAssertNil(GeoCoordinateCatalog.resolveOrigin(mode: .hidden, timeZone: shanghaiTZ))

        let manual = try XCTUnwrap(GeoCoordinateCatalog.resolveOrigin(mode: .city("tokyo"), timeZone: nyTZ))
        XCTAssertEqual(manual.coordinate.lon, 139.77, accuracy: 0.5)

        let suite = "app.lumaroute.tests.maporigin.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(MapOriginMode.currentPreference(defaults: defaults), .automatic)
        MapOriginMode.setPreference(.hidden, defaults: defaults)
        XCTAssertEqual(MapOriginMode.currentPreference(defaults: defaults), .hidden)
        MapOriginMode.setPreference(.city("berlin"), defaults: defaults)
        XCTAssertEqual(MapOriginMode.currentPreference(defaults: defaults), .city("berlin"))
        XCTAssertEqual(MapOriginMode(rawStorageValue: "city:nonexistent_city"), .automatic)
    }

    func testNodeGeolocationPrecisionAndWordBoundaries() {
        XCTAssertEqual(GeoCoordinateCatalog.resolveNodeLocation(name: "🇭🇰 HK-IEPL-01")?.code, "HK")
        XCTAssertEqual(GeoCoordinateCatalog.resolveNodeLocation(name: "[SubA] US-LAX-BGP")?.code, "US")
        XCTAssertEqual(GeoCoordinateCatalog.resolveNodeLocation(name: "链路落地 · 1234-uuid · DE-FRA-02")?.code, "DE")
        XCTAssertEqual(GeoCoordinateCatalog.resolveNodeLocation(name: "🇧🇷 Brazil Node")?.code, "BR")

        // Word-boundary & collision safety:
        // - "think-node" must not match "hk"; "Custom Relay" must not match "us"; "Chrome" must not match "rome"
        // - "[香港] IEPL-01" and "[HK] 01" keep bracketed region when suffix has no location
        // - "🇨🇦 CAN-01" and "CAN-Toronto" resolve to Canada (CA), not Guangzhou (CN)
        // - "🇫🇷 FRA-Paris-01" resolves to France (FR), not Frankfurt (DE)
        XCTAssertNil(GeoCoordinateCatalog.resolveNodeLocation(name: "think-node"))
        XCTAssertNil(GeoCoordinateCatalog.resolveNodeLocation(name: "Custom Relay"))
        XCTAssertNil(GeoCoordinateCatalog.resolveNodeLocation(name: "Chrome Relay"))
        XCTAssertNil(GeoCoordinateCatalog.resolveNodeLocation(name: "剩余流量：88 GB"))
        XCTAssertEqual(GeoCoordinateCatalog.resolveNodeLocation(name: "[香港] IEPL-01")?.code, "HK")
        XCTAssertEqual(GeoCoordinateCatalog.resolveNodeLocation(name: "[HK] 01")?.code, "HK")
        XCTAssertEqual(GeoCoordinateCatalog.resolveNodeLocation(name: "[US-Sub] 🇯🇵 Tokyo-02")?.code, "JP")
        XCTAssertEqual(GeoCoordinateCatalog.resolveNodeLocation(name: "🇨🇦 CAN-01")?.code, "CA")
        XCTAssertEqual(GeoCoordinateCatalog.resolveNodeLocation(name: "CAN-Toronto-01")?.code, "CA")
        XCTAssertEqual(GeoCoordinateCatalog.resolveNodeLocation(name: "🇫🇷 FRA-Paris-01")?.code, "FR")
        XCTAssertEqual(GeoCoordinateCatalog.resolveNodeLocation(name: "美东住宅 01")?.code, "US")
        XCTAssertEqual(GeoCoordinateCatalog.resolveNodeLocation(name: "臺灣 Hinet")?.code, "TW")

        // Server IP fallback resolves custom-named self-hosted VPS strictly offline
        let fallback = GeoCoordinateCatalog.resolveNodeLocation(name: "My Self-Hosted VPS", serverHost: "8.8.8.8")
        XCTAssertEqual(fallback?.code, "US")
    }

    func testCompositionProxyChainSameCityThreeHopsAndMalformedMMDB() throws {
        // 1. Composition profile clones landing node directly as `chain.groupName` ("链式 · 流媒体专线")
        var compChain = ProxyChain()
        compChain.name = "流媒体专线"
        compChain.enabled = true
        compChain.upstreamMode = .manual
        compChain.upstream = "[SubA] 🇭🇰 HK-01"
        compChain.upstreamIdentity = "id-hk-1"
        compChain.landing = "[SubB] 🇺🇸 US-NYC-01"
        compChain.landingIdentity = "id-us-1"

        let proxies = try JSONDecoder().decode([String: ProxyNode].self, from: JSONSerialization.data(withJSONObject: [
            "主代理": ["name": "主代理", "type": "Selector", "now": compChain.groupName, "all": [compChain.groupName]],
            compChain.groupName: ["name": compChain.groupName, "type": "Shadowsocks"],
            "[SubA] 🇭🇰 HK-01": ["name": "[SubA] 🇭🇰 HK-01", "type": "Shadowsocks"]
        ]))
        let compConn = try makeConnection(id: "comp-1", destinationIP: "8.8.8.8", chains: [compChain.groupName, "主代理"])
        let shTZ = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let compSnap = ConnectionChainTopology.buildSnapshot(
            connections: [compConn],
            originMode: .automatic,
            timeZone: shTZ,
            proxies: proxies,
            proxyChains: [compChain],
            nodeEndpoints: [compChain.groupName: ProxyNodeEndpoint(dialerProxy: "[SubA] 🇭🇰 HK-01")],
            compositionNodeIDs: ["[SubA] 🇭🇰 HK-01": "id-hk-1", "[SubB] 🇺🇸 US-NYC-01": "id-us-1"]
        )
        let compCorridor = try XCTUnwrap(compSnap.corridors.first)
        XCTAssertEqual(compCorridor.hops.map(\.role), [.origin, .relay, .exit, .target])
        XCTAssertTrue(compCorridor.hops[2].label.contains("US-NYC-01"))

        // 2. If final exit node cannot be geolocated, upstream relay stays `.relay` (never falsely promoted to `.exit`)
        var unknownExitChain = compChain
        unknownExitChain.landing = "Opaque Self-Hosted Box"
        unknownExitChain.landingIdentity = nil
        let partialSnap = ConnectionChainTopology.buildSnapshot(
            connections: [compConn],
            originMode: .automatic,
            timeZone: shTZ,
            proxies: proxies,
            proxyChains: [unknownExitChain],
            nodeEndpoints: [unknownExitChain.groupName: ProxyNodeEndpoint(dialerProxy: "[SubA] 🇭🇰 HK-01")]
        )
        let partialCorridor = try XCTUnwrap(partialSnap.corridors.first)
        XCTAssertEqual(partialCorridor.hops.map(\.role), [.origin, .relay, .target])

        // 3. Same-city 3 hops (`Origin HK -> HK-01 -> HK-02`) must have 3 pairwise distinct coordinates
        let hkTZ = try XCTUnwrap(TimeZone(identifier: "Asia/Hong_Kong"))
        let hkProxies = try JSONDecoder().decode([String: ProxyNode].self, from: JSONSerialization.data(withJSONObject: [
            "HK-01": ["name": "HK-01", "type": "Shadowsocks"],
            "HK-02": ["name": "HK-02", "type": "Shadowsocks"]
        ]))
        let sameCityConn = try makeConnection(id: "hk-3", destinationIP: nil, chains: ["HK-02"])
        let sameCitySnap = ConnectionChainTopology.buildSnapshot(
            connections: [sameCityConn],
            originMode: .automatic,
            timeZone: hkTZ,
            proxies: hkProxies,
            nodeEndpoints: ["HK-02": ProxyNodeEndpoint(dialerProxy: "HK-01")]
        )
        let hkHops = try XCTUnwrap(sameCitySnap.corridors.first?.hops)
        XCTAssertEqual(hkHops.count, 3)
        XCTAssertNotEqual(hkHops[0].coordinate, hkHops[1].coordinate)
        XCTAssertNotEqual(hkHops[0].coordinate, hkHops[2].coordinate)
        XCTAssertNotEqual(hkHops[1].coordinate, hkHops[2].coordinate)

        // 4. Malformed MMDB with huge uint64 node_count or self-pointer loop returns nil safely without trapping
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("corrupt-\(UUID().uuidString).mmdb")
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        var corrupt = Data(repeating: 0, count: 80)
        corrupt.append(contentsOf: [0xAB, 0xCD, 0xEF])
        corrupt.append(contentsOf: Array("MaxMind.com".utf8))
        // MMDB map with 2 entries: node_count = uint64(0x7FFFFFFFFFFFFFFF), record_size = uint16(24)
        corrupt.append(contentsOf: [
            0xE2,
            0x4A, 0x6E, 0x6F, 0x64, 0x65, 0x5F, 0x63, 0x6F, 0x75, 0x6E, 0x74,
            0x08, 0x02, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0x4B, 0x72, 0x65, 0x63, 0x6F, 0x72, 0x64, 0x5F, 0x73, 0x69, 0x7A, 0x65,
            0xA1, 0x18
        ])
        try corrupt.write(to: tmpURL)
        let badReader = MMDBCountryReader(databaseURL: tmpURL)
        XCTAssertNil(badReader.countryCode(for: "8.8.8.8"))

        // 5. Duplicate ProxyChain groupName inputs must not trap buildSnapshot
        var dup1 = compChain
        var dup2 = compChain
        dup2.id = UUID()
        let dupSnap = ConnectionChainTopology.buildSnapshot(
            connections: [compConn],
            originMode: .automatic,
            timeZone: shTZ,
            proxies: proxies,
            proxyChains: [dup1, dup2]
        )
        XCTAssertEqual(dupSnap.plottedConnectionCount, 1)
    }

    func testMultiHopProxyChainReconstructionPrivacyAndRejection() throws {
        var chain = ProxyChain()
        chain.name = "美东住宅"
        chain.enabled = true
        chain.upstreamMode = .autoFallback
        chain.landing = "🇺🇸 US-NYC-Residential"
        let landingGenerated = chain.nodePrefix + chain.landing

        let proxiesDict: [String: Any] = [
            ProxyChain.sharedAutoUpstreamGroup: [
                "name": ProxyChain.sharedAutoUpstreamGroup,
                "type": "Fallback",
                "now": "🇭🇰 HK-IEPL-01",
                "all": ["🇭🇰 HK-IEPL-01", "🇸🇬 SG-01"]
            ],
            "默认代理": [
                "name": "默认代理",
                "type": "Selector",
                "now": chain.groupName,
                "all": [chain.groupName, "DIRECT"]
            ],
            chain.groupName: [
                "name": chain.groupName,
                "type": "Selector",
                "now": landingGenerated,
                "all": [landingGenerated]
            ],
            "🇭🇰 HK-IEPL-01": ["name": "🇭🇰 HK-IEPL-01", "type": "Shadowsocks"],
            landingGenerated: ["name": landingGenerated, "type": "Shadowsocks"]
        ]
        let proxies = try JSONDecoder().decode(
            [String: ProxyNode].self,
            from: JSONSerialization.data(withJSONObject: proxiesDict)
        )
        let endpoints: [String: ProxyNodeEndpoint] = [
            landingGenerated: ProxyNodeEndpoint(server: nil, dialerProxy: ProxyChain.sharedAutoUpstreamGroup)
        ]

        let multiHopConn = try makeConnection(
            id: "c-multi",
            destinationIP: "8.8.8.8",
            chains: [landingGenerated, chain.groupName, "默认代理"]
        )
        let rejectedConn = try makeConnection(
            id: "c-reject",
            destinationIP: "8.8.8.8",
            chains: ["REJECT", "广告拦截"]
        )

        let shanghaiTZ = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let snap = ConnectionChainTopology.buildSnapshot(
            connections: [multiHopConn, rejectedConn],
            originMode: .automatic,
            timeZone: shanghaiTZ,
            proxies: proxies,
            proxyChains: [chain],
            nodeEndpoints: endpoints
        )

        XCTAssertEqual(snap.plottedConnectionCount, 1)
        XCTAssertEqual(snap.corridors.count, 1)
        let corridor = try XCTUnwrap(snap.corridors.first)
        XCTAssertEqual(corridor.hops.map(\.role), [.origin, .relay, .exit, .target])
        XCTAssertEqual(corridor.segments.count, 3)
        XCTAssertEqual(corridor.segments.map(\.isEncryptedTunnel), [true, true, false])

        // Hidden-origin privacy mode strips personal city & marks first proxy hop as entry
        let hiddenSnap = ConnectionChainTopology.buildSnapshot(
            connections: [multiHopConn],
            originMode: .hidden,
            timeZone: shanghaiTZ,
            proxies: proxies,
            proxyChains: [chain],
            nodeEndpoints: endpoints
        )
        let hiddenCorridor = try XCTUnwrap(hiddenSnap.corridors.first)
        XCTAssertNil(hiddenSnap.origin)
        XCTAssertTrue(hiddenSnap.isOriginHidden)
        XCTAssertEqual(hiddenCorridor.hops.map(\.role), [.relay, .exit, .target])
        XCTAssertTrue(hiddenCorridor.hops[0].showsHiddenOriginBadge)
        XCTAssertFalse(hiddenCorridor.hops[1].showsHiddenOriginBadge)
    }

    func testBacktrackingSeparationSameCityOffsetAnd240ConnectionBundling() throws {
        // 1. Backtracking lane separation: Shanghai -> Los Angeles -> Frankfurt
        let directPts = ConnectionChainGeometry.slerpPoints(
            from: GeoCoordinate(lat: 34.05, lon: 241.76),
            to: GeoCoordinate(lat: 50.11, lon: 8.68),
            backtracking: false
        )
        let backtrackPts = ConnectionChainGeometry.slerpPoints(
            from: GeoCoordinate(lat: 34.05, lon: 241.76),
            to: GeoCoordinate(lat: 50.11, lon: 8.68),
            backtracking: true
        )
        let midIdx = directPts.count / 2
        XCTAssertLessThan(backtrackPts[midIdx].lat, directPts[midIdx].lat - 3.0)

        // 1b. Near-antipodal trans-polar span (HK 114.17E -> NYC 285.99E, dLon = +171.82) must be
        // strictly monotonic in longitude with a smooth rounded crest (no 360-degree jump or flat ceiling).
        let transPolar = ConnectionChainGeometry.slerpPoints(
            from: GeoCoordinate(lat: 22.32, lon: 114.17),
            to: GeoCoordinate(lat: 40.71, lon: 285.99),
            backtracking: false
        )
        for idx in 1..<transPolar.count {
            let stepDLon = transPolar[idx].lon - transPolar[idx - 1].lon
            XCTAssertGreaterThan(stepDLon, 0.0)
            XCTAssertLessThan(stepDLon, 15.0)
            XCTAssertLessThan(transPolar[idx].lat, 71.0)
        }
        let peakIdx = transPolar.indices.max(by: { transPolar[$0].lat < transPolar[$1].lat })!
        XCTAssertNotEqual(transPolar[peakIdx].lat, transPolar[peakIdx - 1].lat, accuracy: 1e-4)

        // 2. 240 high-concurrency connections bundle into compact corridors with delta gating
        let nodeChoices = ["🇭🇰 HK-01", "🇯🇵 JP-NRT-01", "🇸🇬 SG-01", "🇺🇸 US-LAX-01", "🇩🇪 DE-FRA-01", "DIRECT"]
        let appChoices = ["Safari", "Cursor", "Arc", "Telegram"]
        var conns: [LiveConnection] = []
        var baseline: [String: Int64] = [:]
        for i in 0..<240 {
            let node = nodeChoices[i % nodeChoices.count]
            let app = appChoices[i % appChoices.count]
            let ip = (i % 3 == 0) ? "8.8.8.8" : "223.5.5.5"
            let up: Int64 = 1000
            let down: Int64 = (i % 5 == 0) ? 9000 : 3000 // only 20% growing
            conns.append(try makeConnection(
                id: "c-\(i)",
                destinationIP: ip,
                process: app,
                chains: node == "DIRECT" ? ["DIRECT"] : [node, "默认代理"],
                upload: up,
                download: down
            ))
            baseline["c-\(i)"] = 4000
        }

        let nyTZ = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let bundled = ConnectionChainTopology.buildSnapshot(
            connections: conns,
            originMode: .automatic,
            timeZone: nyTZ,
            previousConnectionBytes: baseline
        )
        XCTAssertEqual(bundled.plottedConnectionCount, 240)
        XCTAssertLessThanOrEqual(bundled.corridors.count, 12)
        XCTAssertEqual(bundled.corridors.reduce(0) { $0 + $1.connectionCount }, 240)
        XCTAssertEqual(bundled.appSummaries.count, 4)
        XCTAssertTrue(bundled.corridors.contains { $0.activeBytesDelta > 0 })
    }
}
