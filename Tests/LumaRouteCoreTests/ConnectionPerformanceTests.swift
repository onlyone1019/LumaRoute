import XCTest
@testable import LumaRouteCore

final class ConnectionPerformanceTests: XCTestCase {
    private let minimalSource = """
    proxies: [{name: HK, type: http, server: 127.0.0.1, port: 18871}]
    proxy-groups: [{name: Manual, type: select, proxies: [HK]}]
    rules: ['MATCH,Manual']
    """

    func testConfigComposerInjectsConnectionPerformanceDefaultsAndTunesFindProcessModeByTUN() throws {
        var settings = NetworkSettings()
        settings.fakeIP = true
        settings.tun = false
        let yaml = try ConfigComposer.compose(source: minimalSource, settings: settings, rules: [], secret: "local-secret")
        let config = try ConfigComposer.parse(yaml)

        XCTAssertEqual(config["tcp-concurrent"] as? Bool, true)
        XCTAssertEqual(config["unified-delay"] as? Bool, true)
        XCTAssertEqual(config["find-process-mode"] as? String, "strict")

        let sniffer = try XCTUnwrap(config["sniffer"] as? [String: Any])
        XCTAssertEqual(sniffer["enable"] as? Bool, true)
        XCTAssertEqual(sniffer["force-dns-mapping"] as? Bool, true)
        XCTAssertEqual(sniffer["parse-pure-ip"] as? Bool, true)
        XCTAssertEqual(sniffer["override-destination"] as? Bool, false)
        let sniffProtocols = try XCTUnwrap(sniffer["sniff"] as? [String: Any])
        let httpSniff = try XCTUnwrap(sniffProtocols["HTTP"] as? [String: Any])
        XCTAssertEqual(httpSniff["override-destination"] as? Bool, false)

        let dns = try XCTUnwrap(config["dns"] as? [String: Any])
        XCTAssertEqual(dns["default-nameserver"] as? [String], ConfigComposer.defaultNameservers)
        XCTAssertTrue((dns["default-nameserver"] as? [String] ?? []).contains("system"))
        XCTAssertEqual(dns["fake-ip-filter"] as? [String], ConfigComposer.defaultFakeIPFilter)

        // TUN mode keeps find-process-mode: always so privileged core retains root/system daemon attribution.
        settings.tun = true
        let tunConfig = try ConfigComposer.parse(ConfigComposer.compose(source: minimalSource, settings: settings, rules: [], secret: "local-secret"))
        XCTAssertEqual(tunConfig["find-process-mode"] as? String, "always")
    }

    func testConfigComposerRespectsExplicitOverridesWhitelistModeAndRedirHostMode() throws {
        let customSource = """
        proxies: [{name: HK, type: http, server: 127.0.0.1, port: 18871}]
        proxy-groups: [{name: Manual, type: select, proxies: [HK]}]
        proxy-providers:
          Remote: {type: http, url: 'https://example.org/nodes', interval: 3600}
        rules: ['MATCH,Manual']
        tcp-concurrent: false
        unified-delay: false
        sniffer: {enable: false}
        dns:
          default-nameserver: ['1.1.1.1']
          nameserver: ['https://dns.example.org/dns-query']
          fake-ip-filter: ['+.custom.lan']
        """
        var settings = NetworkSettings()
        settings.fakeIP = true
        let config = try ConfigComposer.parse(ConfigComposer.compose(source: customSource, settings: settings, rules: [], secret: "local-secret"))
        XCTAssertEqual(config["tcp-concurrent"] as? Bool, false)
        XCTAssertEqual(config["unified-delay"] as? Bool, false)
        XCTAssertEqual((config["sniffer"] as? [String: Any])?["enable"] as? Bool, false)
        let dns = try XCTUnwrap(config["dns"] as? [String: Any])
        XCTAssertEqual(dns["default-nameserver"] as? [String], ["1.1.1.1"])
        XCTAssertEqual(dns["fake-ip-filter"] as? [String], ["+.custom.lan"])

        let provider = try XCTUnwrap((config["proxy-providers"] as? [String: [String: Any]])?["Remote"])
        let healthCheck = try XCTUnwrap(provider["health-check"] as? [String: Any])
        XCTAssertEqual(healthCheck["lazy"] as? Bool, true)
        XCTAssertEqual(healthCheck["interval"] as? Int, 300)

        let whitelistSource = """
        proxies: [{name: HK, type: http, server: 127.0.0.1, port: 18871}]
        proxy-groups: [{name: Manual, type: select, proxies: [HK]}]
        rules: ['MATCH,Manual']
        dns:
          fake-ip-filter-mode: whitelist
          nameserver: ['https://dns.example.org/dns-query']
        """
        let whitelistConfig = try ConfigComposer.parse(ConfigComposer.compose(source: whitelistSource, settings: settings, rules: [], secret: "local-secret"))
        let whitelistDNS = try XCTUnwrap(whitelistConfig["dns"] as? [String: Any])
        XCTAssertNil(whitelistDNS["fake-ip-filter"])

        settings.fakeIP = false
        let redirConfig = try ConfigComposer.parse(ConfigComposer.compose(source: minimalSource, settings: settings, rules: [], secret: "local-secret"))
        let redirDNS = try XCTUnwrap(redirConfig["dns"] as? [String: Any])
        XCTAssertEqual(redirDNS["enhanced-mode"] as? String, "redir-host")
        XCTAssertNil(redirDNS["fake-ip-filter"])
    }

    func testCompositionAndRoutingUpdatePolicyStayCompatibleWithDefaults() throws {
        let a = Profile(name: "A", isRemote: true)
        let b = Profile(name: "B", isRemote: true)
        var plan = SubscriptionComposition()
        plan.profileIDs = [a.id, b.id]
        let aSource = "proxies: [{name: HK, type: http, server: 127.0.0.1, port: 18871}]"
        let bSource = "proxies: [{name: JP, type: http, server: 127.0.0.1, port: 18872}]"
        let composedSource = try CompositionComposer.compose(plan, profiles: [a, b], contents: [a.id: aSource, b.id: bSource])

        let settings = NetworkSettings()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lumaroute-routing-policy-\(UUID().uuidString)")
        let initial = try ConfigComposer.compose(source: composedSource, settings: settings, rules: [], secret: "local-secret")
        let withRule = try ConfigComposer.compose(
            source: composedSource,
            settings: settings,
            rules: [CustomRule(type: "DOMAIN-SUFFIX", payload: "example.com", target: "DIRECT")],
            secret: "local-secret"
        )
        let parsed = try ConfigComposer.parse(initial)
        XCTAssertEqual(parsed["tcp-concurrent"] as? Bool, true)
        XCTAssertEqual(parsed["unified-delay"] as? Bool, true)
        XCTAssertNotNil(parsed["sniffer"])
        let dns = try XCTUnwrap(parsed["dns"] as? [String: Any])
        XCTAssertEqual(dns["default-nameserver"] as? [String], ConfigComposer.defaultNameservers)
        XCTAssertEqual(dns["fake-ip-filter"] as? [String], ConfigComposer.defaultFakeIPFilter)

        XCTAssertNoThrow(try RoutingUpdatePolicy.validate(previous: initial, candidate: withRule, home: home))
    }

    func testFallbackStrategyAndDefaultAutoGroupsUseLazyProbes() throws {
        let fallback = ProxyChainComposer.fallbackGroup(name: "Auto", proxies: ["HK", "JP"], settings: NetworkSettings())
        XCTAssertEqual(fallback["lazy"] as? Bool, true)
        XCTAssertEqual(fallback["interval"] as? Int, 180)
        XCTAssertEqual(fallback["max-failed-times"] as? Int, 2)

        let strategy = GroupStrategy(profileID: UUID(), group: "Manual", mode: .fallback, candidateFilter: "", interval: 120, tolerance: 50)
        let yaml = try ConfigComposer.compose(source: minimalSource, settings: NetworkSettings(), rules: [], secret: "local-secret", strategies: [strategy])
        let config = try ConfigComposer.parse(yaml)
        let groups = try XCTUnwrap(config["proxy-groups"] as? [[String: Any]])
        let manual = try XCTUnwrap(groups.first { $0["name"] as? String == "Manual" })
        XCTAssertEqual(manual["lazy"] as? Bool, true)
        XCTAssertEqual(manual["max-failed-times"] as? Int, 2)
        XCTAssertEqual(manual["interval"] as? Int, 120)

        let uriParsed = try ConfigComposer.parse("http://127.0.0.1:18871#HK")
        let uriGroups = try XCTUnwrap(uriParsed["proxy-groups"] as? [[String: Any]])
        let uriAuto = try XCTUnwrap(uriGroups.first { $0["name"] as? String == "自动选择" })
        XCTAssertEqual(uriAuto["lazy"] as? Bool, true)
        XCTAssertEqual(uriAuto["interval"] as? Int, 300)
        XCTAssertEqual(uriAuto["max-failed-times"] as? Int, 2)
    }

    func testConnectionProcessCacheReusesResolvedNegativeCachesUnresolvableAndPrunesClosed() throws {
        func makeConnection(id: String, sourceIP: String, process: String? = nil, processPath: String? = nil) throws -> LiveConnection {
            var metadata: [String: Any] = [
                "host": "example.test",
                "destinationIP": "192.0.2.1",
                "destinationPort": "443",
                "sourceIP": sourceIP,
                "sourcePort": "51234",
                "network": "tcp",
                "type": "HTTP"
            ]
            if let process { metadata["process"] = process }
            if let processPath { metadata["processPath"] = processPath }
            let fields: [String: Any] = ["id": id, "metadata": metadata, "download": 10, "upload": 20]
            return try JSONDecoder().decode(LiveConnection.self, from: JSONSerialization.data(withJSONObject: fields))
        }

        let cachedEntry = CachedConnectionProcess(process: "Safari", processPath: "/Applications/Safari.app/Contents/MacOS/Safari", processSource: "macOS 本机查询")
        let staleEntry = CachedConnectionProcess(process: "OldApp", processPath: "/Applications/OldApp", processSource: "macOS 本机查询")
        let active = try makeConnection(id: "conn-1", sourceIP: "127.0.0.1")
        let lan = try makeConnection(id: "conn-lan", sourceIP: "192.168.1.88")
        let unresolvable = try makeConnection(id: "conn-root", sourceIP: "192.168.1.24", process: "nsurlsessiond")

        // First pass: unresolvable connection records attempt 1, cached entry reused, closed entry pruned.
        let pass1 = ConnectionProcesses.resolveWithCache(
            [active, lan, unresolvable],
            mixedPort: 19790,
            cached: ["conn-1": cachedEntry, "conn-closed": staleEntry],
            maxUnresolvedAttempts: 2,
            localAddresses: ["192.168.1.24"]
        )
        XCTAssertEqual(pass1.connections[0].metadata.process, "Safari")
        XCTAssertEqual(pass1.connections[0].metadata.processPath, "/Applications/Safari.app/Contents/MacOS/Safari")
        XCTAssertEqual(pass1.connections[1].metadata.processSource, ConnectionProcesses.lanDeviceSource)
        XCTAssertEqual(pass1.cache["conn-1"], cachedEntry)
        XCTAssertEqual(pass1.cache["conn-lan"]?.processSource, ConnectionProcesses.lanDeviceSource)
        XCTAssertNil(pass1.cache["conn-closed"])
        XCTAssertEqual(pass1.cache["conn-root"]?.unresolvedAttempts, 1)
        XCTAssertEqual(pass1.connections[2].metadata.process, "nsurlsessiond")

        // Second pass: reaches maxUnresolvedAttempts == 2.
        let pass2 = ConnectionProcesses.resolveWithCache(
            [unresolvable],
            mixedPort: 19790,
            cached: pass1.cache,
            maxUnresolvedAttempts: 2,
            localAddresses: ["192.168.1.24"]
        )
        XCTAssertEqual(pass2.cache["conn-root"]?.unresolvedAttempts, 2)

        // Third pass: negative-cached (attempt count stays capped at 2, no further scan).
        let pass3 = ConnectionProcesses.resolveWithCache(
            [unresolvable],
            mixedPort: 19790,
            cached: pass2.cache,
            maxUnresolvedAttempts: 2,
            localAddresses: ["192.168.1.24"]
        )
        XCTAssertEqual(pass3.cache["conn-root"]?.unresolvedAttempts, 2)
        XCTAssertEqual(pass3.connections[0].metadata.process, "nsurlsessiond")
    }

    func testNetworkRouteSnapshotIgnoresVirtualInterfacesAndDetectsRealUplinkSwitches() {
        XCTAssertEqual(NetworkRouteSnapshot.primaryPhysicalInterface(from: ["utun4", "awdl0", "en0", "en1"]), "en0")
        XCTAssertNil(NetworkRouteSnapshot.primaryPhysicalInterface(from: ["utun0", "lo0", "awdl0"]))

        let wifi = NetworkRouteSnapshot(satisfied: true, primaryInterface: "en0", gateways: ["192.168.1.1"])
        let wifiAfterTunToggle = NetworkRouteSnapshot(satisfied: true, primaryInterface: "en0", gateways: ["192.168.1.1"])
        let hotspot = NetworkRouteSnapshot(satisfied: true, primaryInterface: "en0", gateways: ["172.20.10.1"])
        let ethernet = NetworkRouteSnapshot(satisfied: true, primaryInterface: "en7", gateways: ["192.168.1.1"])
        let offline = NetworkRouteSnapshot(satisfied: false, primaryInterface: nil, gateways: [])

        // Startup (no previous snapshot) or benign utun/DNS churn should NOT reset active connections.
        XCTAssertFalse(NetworkRouteSnapshot.shouldResetConnections(from: nil, to: wifi))
        XCTAssertFalse(NetworkRouteSnapshot.shouldResetConnections(from: wifi, to: wifiAfterTunToggle))
        XCTAssertFalse(NetworkRouteSnapshot.shouldResetConnections(from: wifi, to: offline))

        // Real gateway switch, physical NIC switch, or offline -> online recovery SHOULD reset stale connections.
        XCTAssertTrue(NetworkRouteSnapshot.shouldResetConnections(from: wifi, to: hotspot))
        XCTAssertTrue(NetworkRouteSnapshot.shouldResetConnections(from: wifi, to: ethernet))
        XCTAssertTrue(NetworkRouteSnapshot.shouldResetConnections(from: offline, to: wifi))

        // Typed NWPath interface selection skips utun/virtual adapters and detects Wi-Fi <-> Ethernet route switch even on same gateway.
        let wifiPrimary = NetworkRouteSnapshot.primaryPhysicalInterface(from: [
            NetworkInterfaceDescriptor(name: "utun4", kind: .other),
            NetworkInterfaceDescriptor(name: "en0", kind: .wifi),
            NetworkInterfaceDescriptor(name: "en7", kind: .wiredEthernet)
        ])
        let wiredPrimary = NetworkRouteSnapshot.primaryPhysicalInterface(from: [
            NetworkInterfaceDescriptor(name: "utun4", kind: .other),
            NetworkInterfaceDescriptor(name: "en7", kind: .wiredEthernet),
            NetworkInterfaceDescriptor(name: "en0", kind: .wifi)
        ])
        XCTAssertEqual(wifiPrimary, NetworkInterfaceDescriptor(name: "en0", kind: .wifi))
        XCTAssertEqual(wiredPrimary, NetworkInterfaceDescriptor(name: "en7", kind: .wiredEthernet))
        let wifiTyped = NetworkRouteSnapshot(satisfied: true, primaryInterface: wifiPrimary?.name, primaryKind: wifiPrimary?.kind, gateways: ["192.168.1.1"])
        let wiredTyped = NetworkRouteSnapshot(satisfied: true, primaryInterface: wiredPrimary?.name, primaryKind: wiredPrimary?.kind, gateways: ["192.168.1.1"])
        XCTAssertTrue(NetworkRouteSnapshot.shouldResetConnections(from: wifiTyped, to: wiredTyped))
        // Even if fingerprints were equal, a primary interface switch on the same gateway must still schedule recovery.
        let decision = NetworkRouteSnapshot.shouldScheduleRecovery(
            previousFingerprint: "satisfied|en0,en7|192.168.1.1",
            currentFingerprint: "satisfied|en0,en7|192.168.1.1",
            previousRoute: wifiTyped,
            currentRoute: wiredTyped
        )
        XCTAssertTrue(decision.schedule)
        XCTAssertTrue(decision.resetConnections)
    }

    func testTimedReplyGateFastReplyBeforeArmTimeoutAndActualTimeout() async throws {
        // Fast reply completing BEFORE armTimeout must never release a suspended DispatchSourceTimer.
        let fastValue: String = try await withCheckedThrowingContinuation { continuation in
            let gate = TimedReplyGate(continuation)
            gate.finish("fast-reply")
            gate.armTimeout(60) { LumaError.message("unexpected timeout") }
        }
        XCTAssertEqual(fastValue, "fast-reply")

        // Fast error completing BEFORE armTimeout must also release cleanly.
        do {
            let _: String = try await withCheckedThrowingContinuation { continuation in
                let gate = TimedReplyGate(continuation)
                gate.fail(LumaError.message("fast-error"))
                gate.armTimeout(60) { LumaError.message("unexpected timeout") }
            }
            XCTFail("expected fast-error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "fast-error")
        }

        // Timeout fires cleanly when no reply arrives.
        do {
            let _: String = try await withCheckedThrowingContinuation { continuation in
                let gate = TimedReplyGate(continuation)
                gate.armTimeout(0.05) { LumaError.message("timed-out") }
            }
            XCTFail("expected timed-out")
        } catch {
            XCTAssertEqual(error.localizedDescription, "timed-out")
        }
    }

    func testMihomoAPIDefaultSessionBypassesSystemProxyAndCache() {
        let api = MihomoAPI(port: 19791, secret: "local-secret")
        XCTAssertTrue(api.session === MihomoAPI.directSession)
        let config = api.session.configuration
        XCTAssertEqual(config.connectionProxyDictionary?.isEmpty, true)
        XCTAssertGreaterThanOrEqual(config.httpMaximumConnectionsPerHost, 32)
        XCTAssertEqual(config.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertNil(config.urlCache)
        XCTAssertFalse(config.httpShouldSetCookies)
    }
}
