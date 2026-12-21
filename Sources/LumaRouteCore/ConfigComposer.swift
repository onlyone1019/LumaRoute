import Foundation
import Yams

public enum ConfigComposer {
    // Subscriptions supply routing content and safe client options. New core
    // features must be reviewed here before a subscription can enable them.
    private static let subscriptionKeys: Set<String> = [
        "proxies", "proxy-groups", "proxy-providers", "rule-providers", "rules", "sub-rules",
        "dns", "hosts", "sniffer", "global-client-fingerprint", "global-ua",
        "tcp-concurrent", "unified-delay", "keep-alive-idle", "keep-alive-interval", "disable-keep-alive",
        "geodata-mode", "geodata-loader", "geosite-matcher", "etag-support"
    ]
    static let defaultNameservers = ["223.5.5.5", "119.29.29.29", "system"]
    private static func applyDNSDefaults(_ dns:inout [String:Any]) {
        if dns["default-nameserver"] == nil { dns["default-nameserver"] = Self.defaultNameservers }
        if dns["nameserver"] == nil { dns["nameserver"] = ["https://dns.alidns.com/dns-query", "https://doh.pub/dns-query"] }
        if dns["proxy-server-nameserver"] == nil { dns["proxy-server-nameserver"] = ["https://dns.alidns.com/dns-query"] }
    }

    // The comparison core needs the same bootstrap resolvers as main, without
    // inheriting DNS listeners, client fake-IP pools or unrelated routing rules.
    static func probeDNS(_ input:[String:Any],ipv6:Bool) -> [String:Any] {
        let keys = ["default-nameserver","nameserver","proxy-server-nameserver",
                    "proxy-server-nameserver-policy","use-hosts","use-system-hosts"]
        var dns = input.filter { keys.contains($0.key) }
        dns["enable"] = true
        dns["ipv6"] = ipv6
        applyDNSDefaults(&dns)
        return dns
    }

    static let defaultFakeIPFilter = [
        "*.lan", "*.local", "*.arpa",
        "time.*.com", "time.*.gov", "time.*.edu.cn", "time.*.apple.com",
        "ntp.*.com", "*.ntp.org.cn",
        "+.msftconnecttest.com", "+.msftncsi.com",
        "localhost.ptlogin2.qq.com",
        "+.stun.*.*", "+.stun.*.*.*", "+.stun.*.*.*.*",
        "+.srv.nintendo.net", "+.stun.playstation.net", "xbox.*.microsoft.com",
        "+.push.apple.com"
    ]
    static var defaultSniffer: [String: Any] {
        [
            "enable": true,
            "force-dns-mapping": true,
            "parse-pure-ip": true,
            "override-destination": false,
            "sniff": [
                "HTTP": ["ports": [80, "8080-8880"], "override-destination": false],
                "TLS": ["ports": [443, 8443]],
                "QUIC": ["ports": [443, 8443]]
            ],
            "skip-domain": ["Mijia Cloud", "+.push.apple.com"]
        ]
    }
    public static func parse(_ yaml: String) throws -> [String: Any] {
        guard yaml.utf8.count <= 8 * 1024 * 1024, !yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw LumaError.message("配置为空或超过 8 MB") }
        var text = yaml.trimmingCharacters(in: .whitespacesAndNewlines)
        if let decoded = Data(base64Encoded: text, options: .ignoreUnknownCharacters), let decodedText = String(data: decoded, encoding: .utf8), decodedText.contains("://") { text = decodedText }
        let uriLines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if !uriLines.isEmpty && uriLines.allSatisfy({ $0.contains("://") && !$0.contains(" ") }) {
            return [
                "_lumaroute_raw_provider": text,
                "proxy-providers": ["订阅节点": ["type": "file", "path": "providers/proxy-0.yaml"]],
                "proxy-groups": [
                    ["name": "默认代理", "type": "select", "proxies": ["自动选择"], "use": ["订阅节点"]],
                    ["name": "自动选择", "type": "url-test", "use": ["订阅节点"], "interval": 300, "tolerance": 50, "lazy": true, "max-failed-times": 2]
                ],
                "rules": ["MATCH,默认代理"]
            ]
        }
        let document:Any?
        do { document = try Yams.load(yaml:text) }
        catch { throw LumaError.message("配置文件不是有效的 YAML，请检查缩进、冒号和列表格式") }
        guard var object = document as? [String: Any], !object.isEmpty
        else { throw LumaError.message("不是有效的 YAML 或节点订阅") }
        guard object["proxies"] != nil || object["proxy-providers"] != nil || object["proxy-groups"] != nil || object["rules"] != nil
        else { throw LumaError.message("配置中没有节点、策略组或规则") }
        if let dns = object["dns"] as? [String: Any],
           dns["proxy-server-nameserver-policy"] != nil,
           let order = policyKeyOrder(in: text), !order.isEmpty {
            object[CompositionNodeDNS.policyOrderKey] = order
        }
        return object
    }
    private static func policyKeyOrder(in yaml: String) -> [String]? {
        guard let root = try? Yams.compose(yaml: yaml),
              case .mapping(let top) = root,
              let dnsNode = Array(top).last(where: { $0.key.scalar?.string == "dns" })?.value,
              case .mapping(let dnsMap) = dnsNode,
              let policyNode = Array(dnsMap).last(where: { $0.key.scalar?.string == "proxy-server-nameserver-policy" })?.value,
              case .mapping(let policyMap) = policyNode else { return nil }
        let keys = policyMap.compactMap { $0.key.scalar?.string }
        return keys.isEmpty ? nil : keys
    }
    public static func nodeCount(_ yaml: String) throws -> Int {
        countNodes(in:try parse(yaml))
    }
    private static func countNodes(in config: [String:Any]) -> Int {
        if let raw = config["_lumaroute_raw_provider"] as? String { return raw.split(whereSeparator: \.isNewline).count }
        return (config["proxies"] as? [Any])?.count ?? 0
    }
    public static func compose(source: String?, settings: NetworkSettings, rules: [CustomRule], secret: String, resourceRoot: URL? = nil, strategies: [GroupStrategy] = [], ruleSubscriptions: [RuleSubscriptionSnapshot] = [], selections: [GroupSelection] = []) throws -> String {
        try composeDocument(source:source,settings:settings,rules:rules,secret:secret,resourceRoot:resourceRoot,strategies:strategies,ruleSubscriptions:ruleSubscriptions,selections:selections).yaml
    }
    static func composeDocument(source: String?, settings: NetworkSettings, rules: [CustomRule], secret: String, resourceRoot: URL? = nil, strategies: [GroupStrategy] = [], ruleSubscriptions: [RuleSubscriptionSnapshot] = [], selections: [GroupSelection] = []) throws -> (yaml: String,configuration: [String:Any],metadata: ConfigurationMetadata) {
        guard (1024...65535).contains(settings.mixedPort), (1024...65535).contains(settings.controllerPort),
              settings.mixedPort != settings.controllerPort, (1280...9000).contains(settings.mtu),
              ["system", "mixed", "gvisor", "mips"].contains(settings.stack)
        else { throw LumaError.message("端口、MTU 或协议栈设置无效") }
        var config: [String: Any] = try source.map(parse) ?? [
            "proxies": [], "proxy-groups": [["name": "默认代理", "type": "select", "proxies": ["DIRECT"]]], "rules": ["MATCH,DIRECT"]
        ]
        let nodeCount = countNodes(in:config)
        // Consume internal URI-provider and composition manifest data separately; never core options.
        let raw = config["_lumaroute_raw_provider"] as? String
        let rawProviders = config["_lumaroute_raw_providers"] as? [String:String]
        let isComposition = config[CompositionComposer.manifestKey] != nil
        let identities = config[CompositionComposer.manifestKey] as? [String:String] ?? [:]
        let missingChains = config[CompositionComposer.missingChainsKey] as? [String] ?? []
        config = config.filter { subscriptionKeys.contains($0.key) }
        // Listeners, system integration and file paths belong to LumaRoute.
        config["mixed-port"] = settings.mixedPort
        config["external-controller"] = "127.0.0.1:\(settings.controllerPort)"
        config["secret"] = secret
        // The controller keeps its loopback address; only the proxy listener can be shared.
        config["allow-lan"] = settings.allowLAN
        config["bind-address"] = settings.allowLAN ? "*" : "127.0.0.1"
        if settings.allowLAN {
            let user = settings.lanUsername.trimmingCharacters(in: .whitespaces)
            guard !user.isEmpty, !user.contains(":"), !settings.lanPassword.isEmpty else { throw LumaError.message("局域网共享需要有效的用户名和密码") }
            config["authentication"] = ["\(user):\(settings.lanPassword)"]
            // Local clients use the macOS system proxy and cannot send credentials.
            config["skip-auth-prefixes"] = ["127.0.0.1/32", "::1/128"]
            // The allow list applies to loopback too, so the macOS system proxy must stay reachable.
            config["lan-allowed-ips"] = ["127.0.0.0/8", "::1/128", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "fc00::/7", "fe80::/10"]
        }
        config["mode"] = settings.mode.rawValue
        config["ipv6"] = settings.ipv6
        config["log-level"] = "info"
        config["find-process-mode"] = settings.tun ? "always" : "strict"
        config["geo-auto-update"] = false
        config["profile"] = ["store-selected": !isComposition, "store-fake-ip": true]
        if config["tcp-concurrent"] == nil { config["tcp-concurrent"] = true }
        if config["unified-delay"] == nil { config["unified-delay"] = true }
        if config["sniffer"] == nil { config["sniffer"] = Self.defaultSniffer }
        if let raw, let resourceRoot {
            let directory = resourceRoot.appendingPathComponent("providers")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = directory.appendingPathComponent("proxy-0.yaml")
            try Data(raw.utf8).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        if let rawProviders,let resourceRoot {
            let providers = config["proxy-providers"] as? [String:Any] ?? [:]
            for (index,name) in providers.keys.sorted().enumerated() {
                if let content = rawProviders[name] {
                    let file = resourceRoot.appendingPathComponent("providers/proxy-\(index).yaml")
                    try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                    try Data(content.utf8).write(to:file,options:.atomic)
                    try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
                }
            }
        }
        normalizeProviders(&config, key: "proxy-providers", prefix: "proxy", settings: settings, resourceRoot: resourceRoot)
        normalizeProviders(&config, key: "rule-providers", prefix: "rule", settings: settings, resourceRoot: resourceRoot)
        if config["proxy-groups"] == nil {
            let names = (config["proxies"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            let providers = Array((config["proxy-providers"] as? [String:Any] ?? [:]).keys).sorted()
            if names.isEmpty && providers.isEmpty {
                config["proxy-groups"] = [["name":"默认代理","type":"select","proxies":["DIRECT"]]]
            } else { config["proxy-groups"] = [
                ["name": "默认代理", "type": "select", "proxies": ["自动选择"] + names],
                ["name": "自动选择", "type": "url-test", "proxies": names,"use":providers, "url": settings.testURL, "interval": 300, "tolerance": 50, "lazy": true, "max-failed-times": 2]
            ] }
            if config["rules"] == nil { config["rules"] = ["MATCH,默认代理"] }
        }
        try applyGroupStrategies(strategies,config:&config,settings:settings)
        var tun: [String: Any] = [
            "enable": settings.tun, "stack": settings.stack,
            "auto-route": settings.autoRoute, "auto-detect-interface": settings.autoDetectInterface,
            "mtu": settings.mtu
        ]
        if settings.dnsHijack { tun["dns-hijack"] = ["any:53", "tcp://any:53"] }
        if settings.excludeLAN { tun["route-exclude-address"] = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"] }
        config["tun"] = tun
        var dns = config["dns"] as? [String: Any] ?? [:]
        dns["enable"] = true; dns["ipv6"] = settings.ipv6
        dns.removeValue(forKey: "listen")
        dns["enhanced-mode"] = settings.fakeIP ? "fake-ip" : "redir-host"
        applyDNSDefaults(&dns)
        let filterMode = (dns["fake-ip-filter-mode"] as? String)?.lowercased()
        if settings.fakeIP && dns["fake-ip-filter"] == nil && filterMode != "whitelist" {
            dns["fake-ip-filter"] = Self.defaultFakeIPFilter
        }
        config["dns"] = dns
        try applyRuleSubscriptions(ruleSubscriptions,config:&config,resourceRoot:resourceRoot,isComposition:isComposition)
        let sourceRules = config["rules"] as? [String] ?? ["MATCH,DIRECT"]
        let activeRules = rules.filter(\.enabled)
        for rule in activeRules { try rule.validate() }
        config["rules"] = activeRules.map(\.yamlRule) + sourceRules
        if !selections.isEmpty, var groups = config["proxy-groups"] as? [[String:Any]] {
            for selection in selections where selection.kind == "Selector" {
                guard let node = selection.node,
                      let index = groups.firstIndex(where:{ $0["name"] as? String == selection.group }),
                      let members = groups[index]["proxies"] as? [String],
                      members.contains(node) else { continue }
                groups[index]["default-selected"] = node
            }
            config["proxy-groups"] = groups
        }
        return (
            try Yams.dump(object:config,allowUnicode:true,sortKeys:true),
            config,
            ConfigurationMetadata(
                nodeCount:nodeCount,
                configuration:config,
                nodeIdentities:identities,
                missingChains:missingChains,
                isComposition:isComposition,
                rawProvider:raw,
                rawProviders:rawProviders
            )
        )
    }
    private static func normalizeProviders(_ config: inout [String: Any], key: String, prefix: String, settings: NetworkSettings, resourceRoot: URL?) {
        guard var providers = config[key] as? [String: Any] else { return }
        for (index, name) in providers.keys.sorted().enumerated() {
            guard var provider = providers[name] as? [String: Any] else { continue }
            let relative = "providers/\(prefix)-\(index).yaml"
            provider["path"] = resourceRoot.map { $0.appendingPathComponent(relative).path } ?? relative
            if key == "proxy-providers" && provider["health-check"] == nil {
                provider["health-check"] = ["enable": true, "url": settings.testURL, "interval": 300, "timeout": settings.testTimeout, "lazy": true]
            }
            providers[name] = provider
        }
        config[key] = providers
    }
}

