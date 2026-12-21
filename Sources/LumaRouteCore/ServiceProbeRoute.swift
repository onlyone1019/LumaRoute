import Foundation
import Yams

public struct ProbeTarget: Hashable, Sendable, Identifiable {
    public let name: String
    public let provider: String?
    public let chain: Bool
    public var id: Self { self }
    public var title: String { provider.map { name+" · "+$0 } ?? L10n.displayGroupName(name) }
    public init(_ name: String, provider: String? = nil, chain: Bool = false) {
        self.name = name; self.provider = provider; self.chain = chain
    }

    public static func candidate(_ node:ProxyNode,chains:[ProxyChain],provider:String? = nil) -> Self? {
        if let chain = chains.first(where:{ $0.groupName == node.name }) {
            // Composition outlets are cloned leaves. Single-profile chains
            // are selectors. A missing landing is a fail-closed placeholder.
            guard provider == nil,chain.enabled,node.now != "REJECT",node.all != ["REJECT"],
                  node.all?.isEmpty != true,node.type.lowercased() != "reject" else { return nil }
            return Self(node.name,chain:true)
        }
        guard !node.isGroup,!node.name.isEmpty,
              !["direct","reject","rejectdrop","reject-drop","pass","passrule","pass-rule","compatible","dns"].contains(node.type.lowercased()),
              !chains.contains(where:{ node.name.hasPrefix($0.nodePrefix) }),
              !NodeFilter.isInfoNode(node.name) else { return nil }
        return Self(node.name,provider:provider ?? node.providerName)
    }

    public static func candidates(nodes: [String:ProxyNode], providers: [String:Provider], chains: [ProxyChain]) -> [Self] {
        var choices = Set(nodes.values.compactMap { candidate($0,chains:chains) })
        for (name,provider) in providers where provider.vehicleType != "Compatible" {
            for node in provider.proxies ?? [] {
                if let item = candidate(node,chains:chains,provider:name) { choices.insert(item) }
            }
        }
        return choices.sorted {
            if $0.name == $1.name { return ($0.provider ?? "") < ($1.provider ?? "") }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

public struct ProbeDependencies: Sendable {
    public private(set) var groups = Set<String>()
    public private(set) var providers = Set<String>()

    // Walk only the pinned path used by this target, including provider dialers.
    fileprivate init(alias:String,isProviderAlias:Bool,nodes:[String:[String:Any]],groups:[String:[String:Any]],sources:[String:[String:Any]]) {
        var cursor: String? = alias
        var visited = Set<String>()
        while let name = cursor,visited.insert(name).inserted {
            if let group = groups[name] {
                if name != alias || !isProviderAlias { self.groups.insert(name) }
                if let key = (group["use"] as? [String])?.first,let provider = sources[key] {
                    providers.insert(key)
                    cursor = (provider["override"] as? [String:Any])?["dialer-proxy"] as? String ?? provider["dialer-proxy"] as? String
                } else { cursor = (group["proxies"] as? [String])?.first }
            } else { cursor = nodes[name]?["dialer-proxy"] as? String }
        }
    }
}

public struct ProbeEndpoint: Sendable {
    public let port: Int
    public let api: MihomoAPI
    public let forcedGroup: String?
    public init(port:Int,api:MihomoAPI,forcedGroup:String? = nil) {
        self.port = port; self.api = api; self.forcedGroup = forcedGroup
    }
}

/// One temporary core per comparison. Only its private selector changes, and only
/// after all requests for the previous exit have completed.
public actor ServiceProbeRoute {
    private let directory: URL
    private let runner: CoreRunner
    private let selector = UUID().uuidString
    private var aliases: [ProbeTarget:String] = [:]
    private var endpoint: ProbeEndpoint?
    public private(set) var dependencies = [ProbeTarget:ProbeDependencies]()
    public init(binary: URL, root: URL = FileManager.default.temporaryDirectory) {
        let home = root.appendingPathComponent("LumaRoute-check-"+UUID().uuidString)
        directory = home
        runner = CoreRunner(binary:binary,home:home,secret:UUID().uuidString)
    }

    public func start(source: String, targets: [ProbeTarget], live: [String:ProxyNode],
                      providers: [String:Provider], settings: NetworkSettings, uplink: String?,
                      cacheHome: URL? = nil) async throws {
        try Task.checkCancellation()
        var isolated = NetworkSettings()
        isolated.mixedPort = try CoreRunner.availableLoopbackPort()
        repeat { isolated.controllerPort = try CoreRunner.availableLoopbackPort() }
        while isolated.controllerPort == isolated.mixedPort
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        do {
            let yaml = try configuration(source,targets,live,providers,settings,isolated,uplink,cacheHome)
            try await runner.start(yaml:yaml,settings:isolated)
            guard await runner.ownsListener(isolated.mixedPort) else { throw ProbeError.unconfirmed }
            let api = MihomoAPI(port:isolated.controllerPort,secret:runner.secret)
            let actual = try await api.proxies()
            aliases = aliases.filter { target,alias in
                guard actual[selector]?.all?.contains(alias) == true else { return false }
                if target.provider != nil {
                    return actual[alias]?.all == [target.name] && actual[alias]?.now == target.name
                }
                return actual[alias] != nil && actual[alias]?.now != "REJECT"
            }
            endpoint = ProbeEndpoint(port:isolated.mixedPort,api:api,forcedGroup:selector)
        } catch {
            _ = await Task { await self.close() }.value
            throw error
        }
    }

    public func select(_ target: ProbeTarget) async throws -> ProbeEndpoint {
        try Task.checkCancellation()
        guard let endpoint,let alias = aliases[target],await runner.ownsListener(endpoint.port) else { throw ProbeError.unconfirmed }
        try await endpoint.api.select(group:selector,node:alias)
        let chosen = try await endpoint.api.decode(ProxyNode.self,["proxies",selector])
        guard chosen.now == alias else { throw ProbeError.unconfirmed }
        return endpoint
    }

    @discardableResult public func close() async -> Bool {
        endpoint = nil; aliases = [:]; dependencies = [:]
        guard await runner.stop() else { return false }
        if FileManager.default.fileExists(atPath:directory.path) {
            do { try FileManager.default.removeItem(at:directory) } catch { return false }
        }
        return true
    }

    private func configuration(_ source:String,_ targets:[ProbeTarget],_ live:[String:ProxyNode],
                               _ providers:[String:Provider],_ settings:NetworkSettings,_ isolated:NetworkSettings,
                               _ uplink:String?,_ cacheHome:URL?) throws -> String {
        let input = try ConfigComposer.parse(source)
        typealias Object = [String:Any]
        var definitions: [String:Object] = [:]
        for node in input["proxies"] as? [Object] ?? [] {
            if let name = node["name"] as? String { definitions[name] = node }
        }
        var originalGroups = [String:Object]()
        for group in input["proxy-groups"] as? [Object] ?? [] {
            if let name = group["name"] as? String { originalGroups[name] = group }
        }
        let sources = input["proxy-providers"] as? [String:Object] ?? [:]
        var raw = input["_lumaroute_raw_providers"] as? [String:String] ?? [:]
        if let payload = input["_lumaroute_raw_provider"] as? String { raw["订阅节点"] = payload }
        var nodes: [String:Object] = [:], groups: [String:Object] = [:], used: [String:Object] = [:]
        var resolving = Set<String>()
        var cached: [String:Object] = [:]
        if !sources.isEmpty,let cacheHome,
           let config = try? String(contentsOf:cacheHome.appendingPathComponent("active.yaml"),encoding:.utf8) {
            cached = (try? ConfigComposer.parse(config)["proxy-providers"] as? [String:Object]) ?? [:]
        }

        // Pin dynamic upstream groups to the active snapshot. Never allow an
        // empty provider or a missing upstream to fall back to DIRECT.
        func resolve(_ name:String) throws {
            if nodes[name] != nil || groups[name] != nil { return }
            guard resolving.count < 24,resolving.insert(name).inserted else { throw ProbeError.unconfirmed }
            defer { resolving.remove(name) }
            if let node = definitions[name] {
                guard let type = node["type"] as? String,
                      !["direct","reject","pass","dns"].contains(type.lowercased()) else { throw ProbeError.unconfirmed }
                if let dialer = node["dialer-proxy"] as? String,!dialer.isEmpty { try resolve(dialer) }
                nodes[name] = node
            } else if let choice = live[name],choice.isGroup,let current = choice.now,
                      choice.all?.contains(current) == true,current != "REJECT" {
                // A provider member is scoped to its group's use list. A node
                // with the same display name elsewhere is never a substitute.
                let group = originalGroups[name]
                let includeAll = group == nil || group?["include-all"] as? Bool == true
                let uses = includeAll || group?["include-all-providers"] as? Bool == true
                    ? Array(sources.keys) : group?["use"] as? [String] ?? []
                let local = (group?["proxies"] as? [String])?.contains(current) == true ||
                    ((includeAll || group?["include-all-proxies"] as? Bool == true) &&
                     (definitions[current] != nil || originalGroups[current] != nil))
                let matches = Set(uses).filter { providers[$0]?.proxies?.contains { $0.name == current } == true }
                if local && matches.isEmpty {
                    try resolve(current)
                    groups[name] = ["name":name,"type":"select","proxies":[current]]
                } else if !local,matches.count == 1,let provider = matches.first {
                    try bindProvider(provider,node:current,alias:name)
                } else { throw ProbeError.unconfirmed }
            } else { throw ProbeError.unconfirmed }
        }
        func bindProvider(_ key:String,node:String,alias:String) throws {
            guard var provider = sources[key],
                  providers[key]?.proxies?.filter({ $0.name == node }).count == 1 else { throw ProbeError.unconfirmed }
            if used[key] == nil {
                if let dialer = (provider["override"] as? Object)?["dialer-proxy"] as? String ?? provider["dialer-proxy"] as? String,
                   !dialer.isEmpty { try resolve(dialer) }
                var data = raw[key].map { Data($0.utf8) }
                if data == nil,let cacheHome,let old = cached[key],provider["type"] as? String == "http",
                   old["url"] as? String == provider["url"] as? String,let path = old["path"] as? String,
                   URL(fileURLWithPath:path).resolvingSymlinksInPath().path.hasPrefix(cacheHome.resolvingSymlinksInPath().path+"/revisions/") {
                    data = try? SingleGroupNodeSources.readFile(URL(fileURLWithPath:path))
                }
                if let data {
                    let file = directory.appendingPathComponent(UUID().uuidString+".yaml")
                    try data.write(to:file,options:.atomic)
                    provider["type"] = "file"; provider["path"] = file.path
                    for key in ["url","header","proxy","interval"] { provider.removeValue(forKey:key) }
                } else if provider["type"] as? String == "inline" {
                    provider.removeValue(forKey:"path")
                } else { throw ProbeError.unconfirmed }
                provider["health-check"] = ["enable":false]
                used[key] = provider
            }
            groups[alias] = ["name":alias,"type":"select","use":[key],"empty-fallback":"REJECT",
                             "filter":"^"+NSRegularExpression.escapedPattern(for:node)+"$"]
        }
        for target in targets {
            try Task.checkCancellation()
            do {
                if let provider = target.provider {
                    let alias = UUID().uuidString
                    try bindProvider(provider,node:target.name,alias:alias)
                    aliases[target] = alias
                } else {
                    guard target.chain || definitions[target.name] != nil else { continue }
                    try resolve(target.name)
                    aliases[target] = target.name
                }
            } catch ProbeError.unconfirmed { continue }
        }
        guard !aliases.isEmpty else { throw ProbeError.unconfirmed }
        for (target,alias) in aliases {
            dependencies[target] = ProbeDependencies(alias:alias,isProviderAlias:target.provider != nil,nodes:nodes,groups:groups,sources:used)
        }
        groups[selector] = ["name":selector,"type":"select","proxies":["REJECT"]+aliases.values.sorted()]
        var output: Object = [
            "mode":"rule","mixed-port":isolated.mixedPort,"allow-lan":false,"bind-address":"127.0.0.1",
            "external-controller":"127.0.0.1:\(isolated.controllerPort)","secret":runner.secret,
            "log-level":"warning","ipv6":settings.ipv6,"geo-auto-update":false,
            "proxies":Array(nodes.values),"proxy-groups":Array(groups.values),"proxy-providers":used,
            "rules":["MATCH,"+selector],"profile":["store-selected":false]
        ]
        output["hosts"] = input["hosts"]
        output["dns"] = ConfigComposer.probeDNS(input["dns"] as? Object ?? [:],ipv6:settings.ipv6)
        if settings.tun {
            guard let uplink,!NetworkRouteSnapshot.isVirtualInterface(uplink),if_nametoindex(uplink) != 0 else { throw ProbeError.unconfirmed }
            output["interface-name"] = uplink
        }
        return try Yams.dump(object:output,allowUnicode:true,sortKeys:true)
    }
}

enum ProbeError: Error { case unconfirmed }
