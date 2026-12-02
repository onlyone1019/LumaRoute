import Foundation
import Darwin
import Yams

public enum NodeSourceRefresh: Sendable {
    case cached, due, all
    case stored
    case member(UUID)
}

public struct SingleGroupNodeSource: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let needsDownloadRoute: Bool
    public let isFile: Bool
    public var hasSavedFile: Bool = false
}

public struct NodeSourceChanges: Sendable {
    public let snapshots: [String:Data]
    public let retainedKeys: Set<String>?
    init(snapshots: [String:Data] = [:],retainedKeys: Set<String>? = nil) {
        self.snapshots = snapshots
        self.retainedKeys = retainedKeys
    }
}

struct NodeSourceDefinition {
    let name: String
    let options: [String:Any]
    let profile: Profile
    var type: String { options["type"] as? String ?? "" }
    var id: String { CoreUpdates.digest(Data((profile.id.uuidString+"/"+name).utf8)) }
    func snapshotKey() throws -> String? {
        switch type {
        case "file": return SingleGroupNodeSources.fileKey(id)
        case "http":
            let encoded = try Yams.dump(object:[id:options],sortKeys:true)
            return id+"-"+CoreUpdates.digest(Data(encoded.utf8))+".json"
        default: return nil
        }
    }
    var info: SingleGroupNodeSource {
        let route = options["proxy"] as? String
        return SingleGroupNodeSource(id:id,title:profile.name+" · "+name,
            needsDownloadRoute:type == "http" && route?.isEmpty == false && route != "DIRECT",
            isFile:type == "file")
    }

    static func definitions(in document: [String:Any],profile: Profile) -> [Self] {
        if document["_lumaroute_raw_provider"] != nil { return [] }
        let providers = document["proxy-providers"] as? [String:[String:Any]] ?? [:]
        return providers.keys.sorted().compactMap { name in
            providers[name].map { Self(name:name,options:$0,profile:profile) }
        }
    }
}

enum SingleGroupNodeSources {
    struct Snapshot: Codable, Sendable {
        let content: Data
        let checked: Date
    }

    struct Update: Sendable {
        let key: String
        let snapshot: Snapshot
        let route: SubscriptionDownloadRoute
    }

    static let maxSize = 8*1024*1024

    static func fileKey(_ sourceID: String) -> String { sourceID+".nodes" }

    static func readFile(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile == true,values.isSymbolicLink != true,(values.fileSize ?? maxSize+1) <= maxSize else {
            throw LumaError.message("节点文件无效或超过 8 MB")
        }
        return try Data(contentsOf:url)
    }

    static func expand(
        _ document: [String:Any],profile: Profile,composition: SubscriptionComposition,
        owner: UUID,store: LocalStore,refresh: NodeSourceRefresh,localProxyPort: Int?,decoder: URL?,importedFiles: [String:Data],
        preview: [String:Update],
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> (document:[String:Any],updates:[Update],stale:[String],nextCheck:Date?) {
        var result = document
        if let raw = document["_lumaroute_raw_provider"] as? String {
            result["proxies"] = try await decode(Data(raw.utf8),options:[:],decoder:decoder)
            return (result,[],[],nil)
        }
        var nodes = document["proxies"] as? [[String:Any]] ?? []
        var updates: [Update] = []
        var stale: [String] = []
        var nextCheck: Date?
        for source in NodeSourceDefinition.definitions(in:document,profile:profile) {
            try Task.checkCancellation()
            switch source.type {
            case "inline":
                nodes += try await decode(payload(source),options:source.options,decoder:decoder)
            case "file":
                let content: Data
                if let imported = importedFiles[source.id] { content = imported }
                else if let saved = try store.nodeSourceSnapshot(profileID:owner,key:fileKey(source.id)) { content = saved }
                else if source.options["payload"] != nil { content = try payload(source) }
                else { throw LumaError.message("请先导入「\(source.info.title)」的节点文件") }
                nodes += try await decode(content,options:source.options,decoder:decoder)
            case "http":
                let resolved = try await http(source,composition:composition,owner:owner,store:store,
                    refresh:refresh,localProxyPort:localProxyPort,decoder:decoder,preview:preview)
                nodes += resolved.nodes
                if let update = resolved.update { updates.append(update) }
                if resolved.stale { stale.append(source.info.title) }
                if let date = resolved.nextCheck { nextCheck = min(nextCheck ?? date,date) }
            default:
                throw LumaError.message("「\(source.info.title)」的节点源类型不受支持")
            }
        }
        result["proxies"] = nodes
        return (result,updates,stale,nextCheck)
    }

    private static func payload(_ source: NodeSourceDefinition) throws -> Data {
        guard let nodes = source.options["payload"] as? [[String:Any]] else {
            throw LumaError.message("「\(source.info.title)」没有可用的内嵌节点")
        }
        return try Data(Yams.dump(object:["proxies":nodes],allowUnicode:true).utf8)
    }

    private static func http(
        _ source: NodeSourceDefinition,composition: SubscriptionComposition,owner: UUID,
        store: LocalStore,refresh: NodeSourceRefresh,localProxyPort: Int?,decoder: URL?,preview: [String:Update],
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> (nodes:[[String:Any]],update:Update?,stale:Bool,nextCheck:Date?) {
        guard let address = source.options["url"] as? String else {
            throw LumaError.message("「\(source.info.title)」缺少节点源地址")
        }
        let url = try SubscriptionFetcher.validatedURL(address)
        let route: SubscriptionDownloadRoute
        if source.info.needsDownloadRoute {
            guard let chosen = composition.providerDownloadRoutes?[source.id] else {
                throw LumaError.message("请为「\(source.info.title)」选择下载方式")
            }
            route = chosen
        } else {
            route = source.options["proxy"] as? String == "DIRECT" ? .direct:source.profile.downloadRoute
        }
        guard let cacheKey = try source.snapshotKey() else { throw LumaError.message("节点源缓存标识无效") }
        let cache = try store.nodeSourceSnapshot(profileID:owner,key:cacheKey).flatMap { try? JSONDecoder().decode(Snapshot.self,from:$0) }
        func number(_ key: String) -> Int {
            source.options[key] as? Int ?? (source.options[key] as? String).flatMap(Int.init) ?? 0
        }
        let interval = number("interval")
        func check(after date: Date) -> Date? { interval > 0 ? date.addingTimeInterval(TimeInterval(interval)):nil }
        if case .cached = refresh,let update = preview[cacheKey],update.route == route {
            let nodes = try await decode(update.snapshot.content,options:source.options,decoder:decoder)
            return (nodes,update,false,check(after:update.snapshot.checked))
        }
        let download: Bool
        switch refresh {
        case .all: download = true
        case .due: download = cache == nil || (check(after:cache?.checked ?? .distantPast).map { $0 <= Date() } ?? false)
        case .cached: download = cache == nil
        case .stored: download = false
        case .member(let id): download = source.profile.id == id
        }
        if !download {
            if let cache { return (try await decode(cache.content,options:source.options,decoder:decoder),nil,false,check(after:cache.checked)) }
            if source.options["payload"] != nil {
                let nodes = try await decode(payload(source),options:source.options,decoder:decoder)
                return (nodes,nil,false,interval > 0 ? Date().addingTimeInterval(60):nil)
            }
            throw LumaError.message("「\(source.info.title)」没有可用缓存，请使用「更新全部」")
        }

        do {
            let headers = source.options["header"] as? [String:[String]] ?? [:]
            guard source.options["header"] == nil || source.options["header"] is [String:[String]] else {
                throw LumaError.message("节点源的 HTTP 请求头格式无效")
            }
            let userAgent = try SubscriptionFetcher.normalizedUserAgent(source.profile.userAgent) ?? SubscriptionFetcher.defaultUserAgent
            let proxy = try route.proxyURL(for:url,localProxyPort:localProxyPort)
            let (content,response) = try await SubscriptionTransport.fetch(url,userAgent:userAgent,proxy:proxy,requestHeaders:headers)
            guard let http = response as? HTTPURLResponse,(200...299).contains(http.statusCode) else {
                throw LumaError.message("节点源返回非成功的 HTTP 状态")
            }
            let limit = number("size-limit")
            guard content.count <= maxSize,limit <= 0 || content.count <= limit else { throw SubscriptionError.tooLarge }
            let nodes = try await decode(content,options:source.options,decoder:decoder)
            let date = Date()
            return (nodes,Update(key:cacheKey,snapshot:Snapshot(content:content,checked:date),route:route),false,check(after:date))
        } catch is CancellationError { throw CancellationError() }
        catch {
            let retry = interval > 0 ? Date().addingTimeInterval(60):nil
            if let cache,let nodes = try? await decode(cache.content,options:source.options,decoder:decoder) { return (nodes,nil,true,retry) }
            if let fallback = try? payload(source),let nodes = try? await decode(fallback,options:source.options,decoder:decoder) {
                return (nodes,nil,true,retry)
            }
            try Task.checkCancellation()
            throw LumaError.message("「\(source.info.title)」的节点源更新失败："+Redactor.clean(error.localizedDescription))
        }
    }

    private static func decode(_ content: Data,options: [String:Any],decoder: URL?,
                               isolation: isolated (any Actor)? = #isolation) async throws -> [[String:Any]] {
        guard content.count <= maxSize else { throw SubscriptionError.tooLarge }
        let binary = decoder ?? Bundle.main.url(forAuxiliaryExecutable:"LumaRouteNodeSource")
        guard let binary,FileManager.default.isExecutableFile(atPath:binary.path) else {
            throw LumaError.message("节点源解码器未安装，请使用完整的 LumaRoute 应用包")
        }
        var request: [String:Any] = ["Content":content.base64EncodedString()]
        for (source,destination) in [("filter","Filter"),("exclude-filter","ExcludeFilter"),("exclude-type","ExcludeType"),
                ("dialer-proxy","DialerProxy"),("age-secret-key","AgeSecretKey"),("override","Override")] {
            request[destination] = options[source]
        }
        guard JSONSerialization.isValidJSONObject(request) else {
            throw LumaError.message("节点源的过滤条件或参数覆盖包含无效类型")
        }
        let data = try JSONSerialization.data(withJSONObject:request)
        let process = NodeSourceDecoderProcess()
        let decoded = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data,Error>) in
                DispatchQueue.global(qos:.utility).async {
                    continuation.resume(with:Result { try process.run(binary:binary,input:data) })
                }
            }
        } onCancel: { process.cancel() }
        try Task.checkCancellation()
        guard let text = String(data:decoded,encoding:.utf8),
              let nodes = try? ConfigComposer.parse(text)["proxies"] as? [[String:Any]] else {
            throw LumaError.message("节点源格式、过滤条件或节点参数覆盖无效")
        }
        return nodes
    }
}

private final class NodeSourceDecoderProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var active: Process?
    private var cancelled = false

    func cancel() {
        lock.withLock {
            cancelled = true
            if let active,active.isRunning { active.terminate() }
        }
    }

    func run(binary: URL,input data: Data) throws -> Data {
        let tool = Process()
        let input = Pipe(),output = Pipe()
        guard fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1) != -1 else {
            throw LumaError.message("无法设置节点源解码器管道")
        }
        tool.executableURL = binary
        tool.standardInput = input; tool.standardOutput = output; tool.standardError = FileHandle.nullDevice
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try tool.run()
            active = tool
        }
        defer {
            lock.withLock {
                if tool.isRunning { tool.terminate() }
                active = nil
            }
        }
        do {
            try input.fileHandleForWriting.write(contentsOf:data)
            try input.fileHandleForWriting.close()
        } catch {
            try? input.fileHandleForWriting.close()
            if lock.withLock({cancelled}) { throw CancellationError() }
            throw LumaError.message("无法读取节点源")
        }
        let decoded = output.fileHandleForReading.readDataToEndOfFile()
        tool.waitUntilExit()
        if lock.withLock({cancelled}) { throw CancellationError() }
        guard tool.terminationStatus == 0,decoded.count <= SingleGroupNodeSources.maxSize else {
            throw LumaError.message("节点源格式、过滤条件或节点参数覆盖无效")
        }
        return decoded
    }
}
