import AppKit
import SwiftUI
import LumaRouteCore

@MainActor final class DemoScreenshotDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var host: NSHostingView<AnyView>!
    var store: AppStore!
    var outputDir: URL!
    var localeCode = "en"
    var onlyTargets: Set<String> = []

    private func shouldCapture(_ name: String) -> Bool {
        onlyTargets.isEmpty || onlyTargets.contains(name)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--output"), idx + 1 < args.count {
            outputDir = URL(fileURLWithPath: args[idx + 1])
        } else {
            NSApp.terminate(nil); return
        }
        if let idx = args.firstIndex(of: "--locale"), idx + 1 < args.count {
            localeCode = args[idx + 1]
        }
        if let idx = args.firstIndex(of: "--only"), idx + 1 < args.count {
            onlyTargets = Set(args[idx + 1].split(separator: ",").map(String.init))
        }
        L10n.overrideLanguage = localeCode
        NSApp.appearance = NSAppearance(named: .aqua)
        Task {
            do { try await run() }
            catch { fputs("Screenshot capture failed: \(error)\n", stderr) }
            NSApp.terminate(nil)
        }
    }

    private func settle(_ ms: UInt64 = 180) async {
        for _ in 0..<3 {
            await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        try? await Task.sleep(nanoseconds: ms * 1_000_000)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        return view.subviews.lazy.compactMap { self.find(type, in: $0) }.first
    }

    private func findAll<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var result: [T] = []
        if let match = view as? T { result.append(match) }
        for child in view.subviews { result.append(contentsOf: findAll(type, in: child)) }
        return result
    }

    private func capture(_ name: String) throws {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw NSError(domain: "screenshot", code: 1)
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "screenshot", code: 2)
        }
        try png.write(to: outputDir.appendingPathComponent(name + ".png"))
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, _ object: Any) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(type, from: data)
    }

    private func makeRuleSub(profileID: UUID, catalogID: String, target: String, priority: RuleSubscriptionPriority, count: Int, updated: Date, rev: String) -> RuleSubscription {
        var item = RuleSubscription(profileID: profileID, catalogID: catalogID, target: target)
        item.priority = priority
        item.ruleCount = count
        item.lastUpdated = updated
        item.revision = UUID()
        return item
    }

    private func makeLog(date: Date, level: String, source: String, message: String) -> LogEntry {
        var entry = LogEntry(level: level, source: source, message: message)
        entry.date = date
        return entry
    }

    private func populateDemoStore(_ store: AppStore) throws {
        let isEN = localeCode == "en"
        let isHant = localeCode == "zh-Hant"
        let now = Date()

        let exp1 = Int(now.addingTimeInterval(86400 * 145).timeIntervalSince1970)
        var sub1 = Profile(name: "CloudEdge Global", isRemote: true, displaySource: "https://sub.cloudedge.example/••••", updateHours: 6)
        sub1.lastUpdated = now.addingTimeInterval(-1400)
        sub1.nodeCount = 28
        sub1.usage = SubscriptionUsage(header: "upload=18400000000; download=142600000000; total=500000000000; expire=\(exp1)")

        let exp2 = Int(now.addingTimeInterval(86400 * 62).timeIntervalSince1970)
        var sub2 = Profile(name: "Pacific Fiber", isRemote: true, displaySource: "https://api.pacificfiber.example/••••", updateHours: 12)
        sub2.lastUpdated = now.addingTimeInterval(-3900)
        sub2.nodeCount = 16
        sub2.usage = SubscriptionUsage(header: "upload=6200000000; download=41800000000; total=200000000000; expire=\(exp2)")
        sub2.userAgent = "clash.meta/1.19"

        var comp = Profile(name: isEN ? "Global Blend" : (isHant ? "全球彙整設定" : "全球聚合配置"), isRemote: false, displaySource: L10n.f("app.profile.composed_source", 2))
        comp.lastUpdated = now.addingTimeInterval(-900)
        comp.nodeCount = 44
        var composition = SubscriptionComposition()
        composition.profileIDs = [sub1.id, sub2.id]
        comp.composition = composition

        var chain = ProxyChain()
        chain.name = isEN ? "US Residential" : (isHant ? "美國住宅出口" : "美国住宅出口")
        chain.upstreamMode = .autoFallback
        chain.landing = "US-Static-01"
        chain.enabled = true
        comp.proxyChains = [chain]

        let aiGroup = CustomRuleGroup(name: isEN ? "AI Services" : "AI 工具")
        let devGroup = CustomRuleGroup(name: isEN ? "Developer Tools" : (isHant ? "開發工具" : "开发工具"))
        let customRules: [CustomRule] = [
            CustomRule(type: "DOMAIN-SUFFIX", payload: "openai.com", target: chain.groupName, enabled: true, groupID: aiGroup.id),
            CustomRule(type: "DOMAIN-SUFFIX", payload: "anthropic.com", target: chain.groupName, enabled: true, groupID: aiGroup.id),
            CustomRule(type: "DOMAIN-SUFFIX", payload: "github.com", target: SubscriptionComposition.mainGroup, enabled: true, groupID: devGroup.id),
            CustomRule(type: "DOMAIN-SUFFIX", payload: "npmjs.org", target: SubscriptionComposition.mainGroup, enabled: true, groupID: devGroup.id),
            CustomRule(type: "GEOSITE", payload: "cn", target: "DIRECT", enabled: true),
            CustomRule(type: "IP-CIDR", payload: "192.168.0.0/16", target: "DIRECT", enabled: true),
        ]
        comp.composition?.customRuleGroups = [aiGroup, devGroup]
        comp.composition?.customRules = customRules

        let updatedAt = now.addingTimeInterval(-3600)
        let ruleSubs = [
            makeRuleSub(profileID: comp.id, catalogID: "reject", target: "REJECT", priority: .override, count: 74820, updated: updatedAt, rev: "demo1"),
            makeRuleSub(profileID: comp.id, catalogID: "direct", target: "DIRECT", priority: .supplement, count: 58210, updated: updatedAt, rev: "demo2"),
            makeRuleSub(profileID: comp.id, catalogID: "apple", target: "DIRECT", priority: .supplement, count: 3420, updated: updatedAt, rev: "demo3"),
            makeRuleSub(profileID: comp.id, catalogID: "telegramcidr", target: SubscriptionComposition.mainGroup, priority: .supplement, count: 12, updated: updatedAt, rev: "demo4"),
        ]

        var settings = NetworkSettings()
        settings.appearance = "light"
        settings.systemProxy = true
        settings.tun = true
        settings.mode = .rule
        settings.allowLAN = false
        settings.lanUsername = "lumaroute"
        settings.lanPassword = "demo-secret-password"

        store.database.profiles = [comp, sub1, sub2]
        store.database.activeProfileID = comp.id
        store.database.settings = settings
        store.database.customRuleGroups = [aiGroup, devGroup]
        store.database.customRules = customRules
        store.database.ruleSubscriptions = ruleSubs

        store.coreReady = true
        store.coreVersion = "v1.19.16"
        store.serviceRunning = true
        store.serviceLabel = L10n.t("helper.status.authorized")
        store.serviceSetup = .ready
        store.helperActive = true

        let leafSpecs: [(String, Int, String)] = [
            ("SG-01 · Singapore", 42, "CloudEdge Global"),
            ("JP-01 · Tokyo", 56, "CloudEdge Global"),
            ("HK-01 · Hong Kong", 28, "CloudEdge Global"),
            ("HK-02 · Hong Kong", 35, "Pacific Fiber"),
            ("JP-02 · Osaka", 64, "Pacific Fiber"),
            ("TW-01 · Taipei", 48, "CloudEdge Global"),
            ("US-01 · San Jose", 142, "CloudEdge Global"),
            ("US-02 · Seattle", 156, "Pacific Fiber"),
            ("UK-01 · London", 198, "CloudEdge Global"),
            ("DE-01 · Frankfurt", 184, "Pacific Fiber"),
            ("US-Static-01", 168, "Pacific Fiber"),
        ]
        var proxyDict: [String: [String: Any]] = [:]
        for (name, delay, provider) in leafSpecs {
            proxyDict[name] = [
                "name": name, "type": "Shadowsocks", "alive": true, "providerName": provider,
                "history": [["time": "2026-12-05T10:00:00Z", "delay": delay]]
            ]
        }
        let leafNames = leafSpecs.map(\.0)
        proxyDict[SubscriptionComposition.fallbackGroup] = [
            "name": SubscriptionComposition.fallbackGroup, "type": "Fallback", "all": leafNames, "now": "HK-01 · Hong Kong", "alive": true
        ]
        proxyDict[SubscriptionComposition.automaticGroup] = [
            "name": SubscriptionComposition.automaticGroup, "type": "URLTest", "all": leafNames, "now": "SG-01 · Singapore", "alive": true
        ]
        proxyDict[chain.groupName] = [
            "name": chain.groupName, "type": "Shadowsocks", "alive": true,
            "history": [["time": "2026-12-05T10:00:00Z", "delay": 192]]
        ]
        let mainMembers = [SubscriptionComposition.fallbackGroup, SubscriptionComposition.automaticGroup, chain.groupName] + leafNames
        proxyDict[SubscriptionComposition.mainGroup] = [
            "name": SubscriptionComposition.mainGroup, "type": "Selector", "all": mainMembers, "now": "SG-01 · Singapore", "alive": true
        ]
        store.proxies = try decodeJSON([String: ProxyNode].self, proxyDict)
        store.groupOrder = [SubscriptionComposition.mainGroup]

        var samples: [Traffic] = []
        let curve: [Int64] = [120, 180, 260, 410, 820, 1450, 2300, 3100, 2750, 1980, 2400, 3600, 4800, 5200, 4100, 3300, 2900, 3500, 4400, 5100, 4700, 3900, 3200, 2800, 3400, 4200, 4900, 4600, 3800, 3100]
        for (idx, kb) in (curve + curve).enumerated() {
            var sample = Traffic(up: (kb / 5 + Int64(idx % 40)) * 1024, down: kb * 1024)
            sample.upTotal = 428_000_000
            sample.downTotal = 3_840_000_000
            samples.append(sample)
        }
        store.trafficHistory = samples
        store.traffic = samples.last!

        let iso = ISO8601DateFormatter()
        let startStr = iso.string(from: now.addingTimeInterval(-120))
        let connPayload: [[String: Any]] = [
            ["id": "c1", "upload": 1_240_000, "download": 18_450_000, "start": startStr, "chains": ["SG-01 · Singapore", SubscriptionComposition.mainGroup], "rule": "DOMAIN-SUFFIX", "rulePayload": "github.com",
             "metadata": ["network": "tcp", "type": "TUN", "sourceIP": "198.18.0.1", "destinationIP": "140.82.121.4", "sourcePort": "54120", "destinationPort": "443", "host": "api.github.com", "process": "Xcode", "processPath": "/Applications/Xcode.app/Contents/MacOS/Xcode", "processSource": "macOS 本机查询"]],
            ["id": "c2", "upload": 640_000, "download": 8_920_000, "start": startStr, "chains": ["US-Static-01", chain.groupName], "rule": "DOMAIN-SUFFIX", "rulePayload": "openai.com",
             "metadata": ["network": "tcp", "type": "TUN", "sourceIP": "198.18.0.1", "destinationIP": "104.18.32.47", "sourcePort": "54188", "destinationPort": "443", "host": "api.openai.com", "process": "Safari", "processPath": "/Applications/Safari.app/Contents/MacOS/Safari", "processSource": "macOS 本机查询"]],
            ["id": "c3", "upload": 310_000, "download": 5_420_000, "start": startStr, "chains": ["SG-01 · Singapore", SubscriptionComposition.mainGroup], "rule": "MATCH", "rulePayload": "",
             "metadata": ["network": "tcp", "type": "HTTP", "sourceIP": "192.168.1.42", "destinationIP": "142.250.190.14", "sourcePort": "49812", "destinationPort": "443", "host": "www.google.com", "processSource": ConnectionProcesses.lanDeviceSource]],
            ["id": "c4", "upload": 490_000, "download": 3_180_000, "start": startStr, "chains": ["SG-01 · Singapore", SubscriptionComposition.mainGroup], "rule": "RULE-SET", "rulePayload": "telegramcidr",
             "metadata": ["network": "udp", "type": "TUN", "sourceIP": "198.18.0.1", "destinationIP": "149.154.167.91", "sourcePort": "61204", "destinationPort": "443", "host": "149.154.167.91", "process": "Telegram", "processPath": "/Applications/Telegram.app/Contents/MacOS/Telegram", "processSource": "macOS 本机查询"]],
            ["id": "c5", "upload": 84_000, "download": 12_300_000, "start": startStr, "chains": ["DIRECT"], "rule": "RULE-SET", "rulePayload": "apple",
             "metadata": ["network": "tcp", "type": "TUN", "sourceIP": "198.18.0.1", "destinationIP": "17.253.144.10", "sourcePort": "53890", "destinationPort": "443", "host": "swcdn.apple.com", "process": "softwareupdated", "processPath": "/System/Library/CoreServices/softwareupdated", "processSource": "macOS 本机查询"]],
        ]
        store.connections = try decodeJSON([LiveConnection].self, connPayload)

        store.logs = [
            makeLog(date: now.addingTimeInterval(-180), level: "info", source: L10n.t("log.source.core"), message: "Mihomo v1.19.16 started on 127.0.0.1:19790 (TUN mixed)"),
            makeLog(date: now.addingTimeInterval(-140), level: "info", source: L10n.t("log.source.service"), message: L10n.t("app.log.service_installed")),
            makeLog(date: now.addingTimeInterval(-95), level: "info", source: L10n.t("log.source.subscription"), message: L10n.f("app.log.profile_enabled", comp.name)),
            makeLog(date: now.addingTimeInterval(-60), level: "info", source: L10n.t("log.source.core"), message: "[TCP] 198.18.0.1:54120 --> api.github.com:443 match DomainSuffix(github.com) using SG-01 · Singapore"),
            makeLog(date: now.addingTimeInterval(-42), level: "info", source: L10n.t("log.source.core"), message: "[TCP] 198.18.0.1:54188 --> api.openai.com:443 match DomainSuffix(openai.com) using US-Static-01"),
            makeLog(date: now.addingTimeInterval(-25), level: "warning", source: L10n.t("log.source.core"), message: "[UDP] 198.18.0.1:61204 --> 149.154.167.91:443 fallback probe 142ms"),
            makeLog(date: now.addingTimeInterval(-10), level: "info", source: L10n.t("log.source.network"), message: L10n.t("app.log.rechecked")),
        ]
    }

    private func run() async throws {
        let store = AppStore()
        self.store = store
        store.shuttingDown = true
        store.store = try LocalStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("lumaroute-demo-\(UUID().uuidString)"), secrets: MemorySecrets())
        try populateDemoStore(store)

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 850), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .aqua)
        host = NSHostingView(rootView: AnyView(RootView().environmentObject(store)))
        window.contentView = host
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await settle(250)

        if shouldCapture("overview") {
            store.page = .overview; await settle(250); try capture("overview")
        }
        if shouldCapture("subscriptions") {
            store.page = .subscriptions; await settle(250); try capture("subscriptions")
        }
        if shouldCapture("proxies") {
            store.page = .proxies; await settle(300); try capture("proxies")
        }

        if shouldCapture("custom-rules") || shouldCapture("rule-subscriptions") {
            store.page = .rules; await settle(250)
            if shouldCapture("custom-rules") { try capture("custom-rules") }
            if shouldCapture("rule-subscriptions"),
               let seg = findAll(NSSegmentedControl.self, in: host).first(where: { $0.segmentCount == 4 }) {
                seg.selectedSegment = 2
                seg.sendAction(seg.action, to: seg.target)
                await settle(250)
                try capture("rule-subscriptions")
            }
        }

        if shouldCapture("tun-settings") {
            store.settingsTab = "网络"
            store.page = .settings; await settle(250); try capture("tun-settings")
        }

        if shouldCapture("connections") || shouldCapture("chain-map") {
            store.page = .connections; await settle(250)
            if shouldCapture("connections") {
                if let container = find(PageContainerView.self, in: host) {
                    container.connectionsState.viewMode = .list
                    container.connectionsState.selection = "c1"
                    await settle(250)
                }
                try capture("connections")
            }
            if shouldCapture("chain-map") {
                let iso = ISO8601DateFormatter()
                let startStr = iso.string(from: Date().addingTimeInterval(-90))
                let chainGroup = store.database.profiles.first?.proxyChains?.first?.groupName ?? SubscriptionComposition.mainGroup
                let mapConns: [[String: Any]] = [
                    ["id": "c1", "upload": 1_240_000, "download": 18_450_000, "start": startStr, "chains": ["SG-01 · Singapore", SubscriptionComposition.mainGroup], "rule": "DOMAIN-SUFFIX", "rulePayload": "github.com",
                     "metadata": ["network": "tcp", "type": "TUN", "sourceIP": "198.18.0.1", "destinationIP": "140.82.121.4", "sourcePort": "54120", "destinationPort": "443", "host": "api.github.com", "process": "Xcode", "processPath": "/Applications/Xcode.app/Contents/MacOS/Xcode", "processSource": "macOS 本机查询"]],
                    ["id": "c2", "upload": 640_000, "download": 8_920_000, "start": startStr, "chains": ["US-Static-01", "HK-01 · Hong Kong", chainGroup], "rule": "DOMAIN-SUFFIX", "rulePayload": "openai.com",
                     "metadata": ["network": "tcp", "type": "TUN", "sourceIP": "198.18.0.1", "destinationIP": "104.18.32.47", "sourcePort": "54188", "destinationPort": "443", "host": "api.openai.com", "process": "Safari", "processPath": "/Applications/Safari.app/Contents/MacOS/Safari", "processSource": "macOS 本机查询"]],
                    ["id": "c3", "upload": 310_000, "download": 5_420_000, "start": startStr, "chains": ["JP-01 · Tokyo", SubscriptionComposition.mainGroup], "rule": "MATCH", "rulePayload": "",
                     "metadata": ["network": "tcp", "type": "HTTP", "sourceIP": "192.168.1.42", "destinationIP": "142.250.190.14", "sourcePort": "49812", "destinationPort": "443", "host": "www.google.com", "processSource": ConnectionProcesses.lanDeviceSource]],
                    ["id": "c4", "upload": 490_000, "download": 3_180_000, "start": startStr, "chains": ["SG-01 · Singapore", SubscriptionComposition.mainGroup], "rule": "RULE-SET", "rulePayload": "telegramcidr",
                     "metadata": ["network": "udp", "type": "TUN", "sourceIP": "198.18.0.1", "destinationIP": "149.154.167.91", "sourcePort": "61204", "destinationPort": "443", "host": "149.154.167.91", "process": "Telegram", "processPath": "/Applications/Telegram.app/Contents/MacOS/Telegram", "processSource": "macOS 本机查询"]],
                    ["id": "c5", "upload": 84_000, "download": 12_300_000, "start": startStr, "chains": ["DIRECT"], "rule": "RULE-SET", "rulePayload": "apple",
                     "metadata": ["network": "tcp", "type": "TUN", "sourceIP": "198.18.0.1", "destinationIP": "17.253.144.10", "sourcePort": "53890", "destinationPort": "443", "host": "swcdn.apple.com", "process": "softwareupdated", "processPath": "/System/Library/CoreServices/softwareupdated", "processSource": "macOS 本机查询"]],
                    ["id": "c6", "upload": 420_000, "download": 6_840_000, "start": startStr, "chains": ["JP-01 · Tokyo", SubscriptionComposition.mainGroup], "rule": "DOMAIN-SUFFIX", "rulePayload": "npmjs.org",
                     "metadata": ["network": "tcp", "type": "TUN", "sourceIP": "198.18.0.1", "destinationIP": "104.16.25.34", "sourcePort": "54210", "destinationPort": "443", "host": "registry.npmjs.org", "process": "node", "processPath": "/opt/homebrew/bin/node", "processSource": "macOS 本机查询"]],
                ]
                store.connections = try decodeJSON([LiveConnection].self, mapConns)
                if let container = find(PageContainerView.self, in: host) {
                    container.connectionsState.selection = nil
                    container.connectionsState.focusedApp = nil
                    container.connectionsState.originMode = .city("shanghai")
                    container.connectionsState.viewMode = .map
                    await settle(500)
                }
                try capture("chain-map")
            }
        }

        if shouldCapture("logs") {
            store.page = .logs; await settle(250); try capture("logs")
        }
    }
}

@main struct DemoScreenshotApp {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = DemoScreenshotDelegate()
        app.delegate = delegate
        app.run()
    }
}
