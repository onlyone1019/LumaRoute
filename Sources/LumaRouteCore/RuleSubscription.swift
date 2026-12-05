import Foundation
import Yams

public struct RuleCatalogEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let behavior: String
    public let defaultTarget: String
    public var url: URL { URL(string:"https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/\(id).txt")! }
    public static var all: [RuleCatalogEntry] {
        [
            .init(id:"reject",title:L10n.t("rule_catalog.reject.title"),detail:L10n.t("rule_catalog.reject.detail"),behavior:"domain",defaultTarget:"REJECT"),
            .init(id:"direct",title:L10n.t("rule_catalog.direct.title"),detail:L10n.t("rule_catalog.direct.detail"),behavior:"domain",defaultTarget:"DIRECT"),
            .init(id:"proxy",title:L10n.t("rule_catalog.proxy.title"),detail:L10n.t("rule_catalog.proxy.detail"),behavior:"domain",defaultTarget:""),
            .init(id:"private",title:L10n.t("rule_catalog.private.title"),detail:L10n.t("rule_catalog.private.detail"),behavior:"domain",defaultTarget:"DIRECT"),
            .init(id:"apple",title:"Apple",detail:L10n.t("rule_catalog.apple.detail"),behavior:"domain",defaultTarget:"DIRECT"),
            .init(id:"icloud",title:"iCloud",detail:L10n.t("rule_catalog.icloud.detail"),behavior:"domain",defaultTarget:"DIRECT"),
            .init(id:"google",title:"Google",detail:L10n.t("rule_catalog.google.detail"),behavior:"domain",defaultTarget:""),
            .init(id:"gfw",title:"GFWList",detail:L10n.t("rule_catalog.gfw.detail"),behavior:"domain",defaultTarget:""),
            .init(id:"tld-not-cn",title:L10n.t("rule_catalog.tld_not_cn.title"),detail:L10n.t("rule_catalog.tld_not_cn.detail"),behavior:"domain",defaultTarget:""),
            .init(id:"telegramcidr",title:"Telegram IP",detail:L10n.t("rule_catalog.telegramcidr.detail"),behavior:"ipcidr",defaultTarget:""),
            .init(id:"lancidr",title:L10n.t("rule_catalog.lancidr.title"),detail:L10n.t("rule_catalog.lancidr.detail"),behavior:"ipcidr",defaultTarget:"DIRECT"),
            .init(id:"cncidr",title:L10n.t("rule_catalog.cncidr.title"),detail:L10n.t("rule_catalog.cncidr.detail"),behavior:"ipcidr",defaultTarget:"DIRECT"),
            .init(id:"applications",title:L10n.t("rule_catalog.applications.title"),detail:L10n.t("rule_catalog.applications.detail"),behavior:"classical",defaultTarget:"DIRECT")
        ]
    }
    public static func entry(_ id: String) throws -> RuleCatalogEntry {
        guard let entry = all.first(where:{$0.id == id}) else { throw LumaError.message(L10n.t("error.rule_sub.unknown_source")) }
        return entry
    }
}

public enum RuleSubscriptionPriority: String, Codable, CaseIterable, Identifiable, Sendable {
    case supplement, override
    public var id: String { rawValue }
    public var label: String { self == .supplement ? L10n.t("rule_sub.priority.supplement") : L10n.t("rule_sub.priority.override") }
}

public struct RuleSubscription: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var profileID: UUID
    public var catalogID: String
    public var target: String
    public var enabled = true
    public var autoUpdate = true
    public var intervalHours = 24
    public var priority: RuleSubscriptionPriority = .supplement
    public var revision: UUID?
    public var ruleCount = 0
    public var lastUpdated: Date?
    public var lastAttempt: Date?
    public var lastError: String?
    public init(profileID: UUID, catalogID: String, target: String) {
        self.profileID = profileID; self.catalogID = catalogID; self.target = target
    }
    public func validate() throws {
        _ = try RuleCatalogEntry.entry(catalogID)
        guard (1...168).contains(intervalHours),!target.isEmpty,target.utf8.count <= 512,
              !target.contains(","),!target.contains("\n"),!target.contains("\r") else { throw LumaError.message("规则订阅的目标策略或更新间隔无效") }
    }
    public func isDue(at date: Date = Date()) -> Bool {
        enabled && autoUpdate && date.timeIntervalSince(lastAttempt ?? lastUpdated ?? .distantPast) >= Double(intervalHours)*3600
    }
}

/// Content travels across XPC as data, never as a caller-provided privileged file path.
public struct RuleSubscriptionSnapshot: Codable, Sendable {
    public var subscription: RuleSubscription
    public var content: String
    public init(subscription: RuleSubscription, content: String) { self.subscription = subscription; self.content = content }
}

public enum RuleSubscriptionDownload {
    public static func payload(_ content: String) throws -> [String] {
        guard content.utf8.count <= 8*1024*1024 else { throw LumaError.message("规则集超过 8 MB") }
        let object: Any?
        do { object = try Yams.load(yaml:content) }
        catch { throw LumaError.message("规则集不是有效的 YAML，已保留上次可用版本") }
        guard let dictionary = object as? [String:Any], let values = dictionary["payload"] as? [String],
              !values.isEmpty,values.count <= 500_000,
              values.allSatisfy({!$0.isEmpty && !$0.contains("\n") && !$0.contains("\r")}) else {
            throw LumaError.message("规则集缺少有效的 payload 列表，已保留上次可用版本")
        }
        return values
    }
    public static func fetch(_ entry: RuleCatalogEntry, sourceURL: URL? = nil, localProxyPort: Int? = nil) async throws -> String {
        let url = sourceURL ?? entry.url
        let data: Data
        let response: URLResponse
        do { (data,response) = try await systemDownload(url) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch is URLError {
            var fetched: (Data, URLResponse)?
            if let port = localProxyPort,(1024...65535).contains(port),
               let proxy = URL(string:"http://127.0.0.1:\(port)") {
                do { fetched = try await SubscriptionTransport.fetch(url,userAgent:VersionInfo.current.userAgent,proxy:proxy) }
                catch is CancellationError { throw CancellationError() }
                catch let error as URLError where error.code == .cancelled { throw CancellationError() }
                catch { fetched = nil }
            }
            if let proxied = fetched {
                (data,response) = proxied
            } else {
                do { (data,response) = try await SubscriptionTransport.fetch(url,userAgent:VersionInfo.current.userAgent,proxy:nil) }
                catch is CancellationError { throw CancellationError() }
                catch let error as URLError where error.code == .cancelled { throw CancellationError() }
                catch { throw LumaError.message("规则集连接失败，请检查网络或开启代理后重试；旧规则已保留") }
            }
        }
        guard let http = response as? HTTPURLResponse,(200...299).contains(http.statusCode) else {
            throw LumaError.message("规则集下载失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)），已保留旧版本")
        }
        guard let content = String(data:data,encoding:.utf8) else { throw LumaError.message("规则集不是 UTF-8 文本，已保留旧版本") }
        _ = try await Task.detached { try payload(content) }.value
        return content
    }
    private static func systemDownload(_ url: URL) async throws -> (Data,URLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25; configuration.timeoutIntervalForResource = 40
        let session = URLSession(configuration:configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:url); request.setValue(VersionInfo.current.userAgent,forHTTPHeaderField:"User-Agent")
        let (bytes,response) = try await session.bytes(for:request)
        guard response.expectedContentLength <= 8*1024*1024 else { throw LumaError.message("规则集超过 8 MB，已保留旧版本") }
        var data = Data(); data.reserveCapacity(min(8*1024*1024,max(0,Int(response.expectedContentLength))))
        for try await byte in bytes {
            guard data.count < 8*1024*1024 else { throw LumaError.message("规则集超过 8 MB，已保留旧版本") }
            data.append(byte)
            if data.count % 65536 == 0 { try Task.checkCancellation() }
        }
        return (data,response)
    }
}

extension ConfigComposer {
    public static func ruleTargets(source: String?) throws -> [String] {
        let config = try source.map(parse) ?? [:]
        let isComposition = config[CompositionComposer.manifestKey] != nil
        let groupDefs = config["proxy-groups"] as? [[String:Any]] ?? []
        let groups: [String]
        if isComposition {
            groups = groupDefs.compactMap { group in
                guard let name = group["name"] as? String, name != "GLOBAL" else { return nil }
                if group["hidden"] as? Bool != true || name.hasPrefix("链式 · ") { return name }
                return nil
            }
        } else {
            groups = groupDefs.compactMap { $0["name"] as? String }
        }
        let chains = (config["proxies"] as? [[String:Any]] ?? [])
            .compactMap { $0["name"] as? String }
            .filter { $0.hasPrefix("链式 · ") }
        var seen: Set<String> = ["DIRECT","REJECT"]
        var result = ["DIRECT","REJECT"]
        for name in groups + chains where seen.insert(name).inserted { result.append(name) }
        return result
    }
    static func applyRuleSubscriptions(_ snapshots: [RuleSubscriptionSnapshot], config: inout [String:Any], resourceRoot: URL?, isComposition: Bool = false) throws {
        guard snapshots.count <= 32,Set(snapshots.map { $0.subscription.id }).count == snapshots.count,
              snapshots.reduce(0,{$0+$1.content.utf8.count}) <= 32*1024*1024 else { throw LumaError.message("规则订阅重复、过多或内容超过 32 MB") }
        var providers = config["rule-providers"] as? [String:Any] ?? [:]
        let groupNames = (config["proxy-groups"] as? [[String:Any]] ?? []).compactMap { $0["name"] as? String }
        let chainNames = (config["proxies"] as? [[String:Any]] ?? []).compactMap { $0["name"] as? String }.filter { $0.hasPrefix("链式 · ") }
        let targets = Set(["DIRECT","REJECT"] + groupNames + chainNames)
        var before: [String] = [], after: [String] = []
        for snapshot in snapshots where snapshot.subscription.enabled {
            let item = snapshot.subscription
            try item.validate()
            // A provider may remove/rename a group during a subscription update.
            // Pause only this overlay; never reject the provider's new base config.
            guard targets.contains(item.target) else { continue }
            let entry = try RuleCatalogEntry.entry(item.catalogID)
            let payload = try RuleSubscriptionDownload.payload(snapshot.content)
            var name = "lumaroute-rule-"+item.id.uuidString.lowercased()
            while providers[name] != nil { name += "-local" }
            var provider: [String:Any] = ["behavior":entry.behavior,"format":"yaml"]
            if let resourceRoot {
                let file = resourceRoot.appendingPathComponent("rulesets/\(item.id.uuidString).yaml")
                try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                try Data(snapshot.content.utf8).write(to:file,options:.atomic)
                try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
                provider["type"] = "file"; provider["path"] = file.path
            } else { provider["type"] = "inline"; provider["payload"] = payload }
            providers[name] = provider
            let rule = "RULE-SET,\(name),\(item.target)" + (entry.behavior == "ipcidr" ? ",no-resolve":"")
            if item.priority == .override { before.append(rule) } else { after.append(rule) }
        }
        let original = config["rules"] as? [String] ?? ["MATCH,DIRECT"]
        if isComposition {
            // In composition mode, rule subscriptions run before built-in CN direct rules
            // while keeping .override ahead of .supplement and preserving list order within each.
            config["rules"] = before + after + original
        } else {
            let fallback = original.firstIndex { ["MATCH","FINAL"].contains($0.split(separator:",",maxSplits:1).first?.trimmingCharacters(in:.whitespaces).uppercased() ?? "") } ?? original.endIndex
            config["rules"] = before + Array(original[..<fallback]) + after + Array(original[fallback...])
        }
        if !providers.isEmpty { config["rule-providers"] = providers }
    }
}
