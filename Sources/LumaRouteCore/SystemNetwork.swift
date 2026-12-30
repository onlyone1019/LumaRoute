import Foundation
import SystemConfiguration

public enum NetworkOwnershipError: LocalizedError, Sendable {
    case lost
    public var errorDescription: String? { "其他软件已覆盖系统网络设置，LumaRoute 将停止接管并保留该修改" }
}

/// Runs only inside the authorized helper. Restores only values still owned by LumaRoute.
public final class SystemNetwork {
    private let journal: URL
    public private(set) var dnsOwnershipLost = false
    private var locked: SCPreferences?
    private var replacements: [String:Bool] = [:]

    /// Only the dedicated child keeps a session across transactions.
    public func acquireExclusive() throws {
        guard locked == nil else { return }
        guard geteuid() == 0 else { throw LumaError.message("网络设置需要管理员授权的后台服务") }
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        repeat {
            if let prefs = SCPreferencesCreate(nil,"LumaRoute-exclusive" as CFString,nil),
               SCPreferencesLock(prefs,false) {
                locked = prefs
                LocalDiagnostics.record("lock.acquire")
                return
            }
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
            Thread.sleep(forTimeInterval:0.05)
        } while true
        LocalDiagnostics.record("lock.acquire",.timeout)
        throw LumaError.message("无法独占网络配置，系统代理未开启")
    }

    public func releaseExclusive() {
        guard let prefs = locked else { return }
        let pending = PendingPAC.capture(prefs,journal:journal)
        let unlocked = SCPreferencesUnlock(prefs)
        locked = nil
        LocalDiagnostics.record("lock.release",unlocked ? .ok : .failed)
        PendingPAC.reconcile(pending)
    }
    deinit { releaseExclusive() }

    private var records: [String: [String: Any]] = [:]
    public init(journal: URL) throws {
        self.journal = journal
        if FileManager.default.fileExists(atPath:journal.path) {
            guard let object = try PropertyListSerialization.propertyList(from:Data(contentsOf:journal),format:nil) as? [String: [String:Any]] else {
                throw LumaError.message("网络恢复记录格式无效，已保留原文件")
            }
            records = object
        }
    }
    public func apply(settings: NetworkSettings) throws {
        try apply(settings:settings,includeDNS:true)
    }
    public func applySystemProxy(settings: NetworkSettings) throws {
        try apply(settings:settings,includeDNS:false)
    }
    private func apply(settings: NetworkSettings,includeDNS: Bool) throws {
        guard geteuid() == 0 else { throw LumaError.message("网络设置需要管理员授权的后台服务") }
        guard !settings.systemProxy || locked != nil else { throw LumaError.message("系统代理需要独占网络配置") }
        if !settings.systemProxy && records.isEmpty && (!includeDNS || !settings.tun || !settings.dnsHijack) { return }
        let prefs: SCPreferences
        if let locked {
            prefs = locked
            SCPreferencesSynchronize(prefs)
        } else {
            guard let session = SCPreferencesCreate(nil,"LumaRoute" as CFString,nil), SCPreferencesLock(session,false) else { throw LumaError.message("其他程序正在修改系统网络设置，请稍后重试") }
            prefs = session
        }
        defer { if locked == nil { SCPreferencesUnlock(prefs) } }
        guard let services = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] else { throw LumaError.message("无法读取网络服务") }
        replacements.removeAll()
        let previous = records
        var restored: Set<String> = []
        // Removed services no longer own live settings. Retire their snapshots
        // only after preferences commit and apply successfully.
        let serviceIDs=Set(services.compactMap { SCNetworkServiceGetServiceID($0) as String? })
        for key in records.keys {
            guard let separator=key.lastIndex(of:":") else { continue }
            let serviceID=String(key[..<separator]),type=String(key[key.index(after:separator)...])
            if [kSCNetworkProtocolTypeProxies as String,kSCNetworkProtocolTypeDNS as String].contains(type),!serviceIDs.contains(serviceID) {
                restored.insert(key)
            }
        }
        do { for service in services {
            guard let identifier = SCNetworkServiceGetServiceID(service) else { continue }
            let serviceID = identifier as String
            let enabled = SCNetworkServiceGetEnabled(service)
            if try setProtocol(service:service,serviceID:serviceID,type:kSCNetworkProtocolTypeProxies,desired:enabled && settings.systemProxy ? [
                "HTTPEnable":1,"HTTPProxy":"127.0.0.1","HTTPPort":settings.mixedPort,
                "HTTPSEnable":1,"HTTPSProxy":"127.0.0.1","HTTPSPort":settings.mixedPort,
                "SOCKSEnable":1,"SOCKSProxy":"127.0.0.1","SOCKSPort":settings.mixedPort,
                "ProxyAutoConfigEnable":0,"ProxyAutoDiscoveryEnable":0,
                "ExceptionsList":settings.bypass,"ExcludeSimpleHostnames":1
            ] : nil) { restored.insert(serviceID+":"+(kSCNetworkProtocolTypeProxies as String)) }
            if includeDNS,try setProtocol(service:service,serviceID:serviceID,type:kSCNetworkProtocolTypeDNS,desired:enabled && settings.tun && settings.dnsHijack ? ["ServerAddresses":["223.6.6.6"]] : nil) { restored.insert(serviceID+":"+(kSCNetworkProtocolTypeDNS as String)) }
        }
        if settings.systemProxy && !records.keys.contains(where: { $0.hasSuffix(":Proxies") && !restored.contains($0) }) {
            throw LumaError.message("找不到可接管的网络服务")
        }
        // Journal both the previous and proposed owned value before committing.
        // A crash on either side of SCPreferencesCommitChanges is recoverable.
        try persist()
        } catch { records = previous; throw error }
        guard SCPreferencesCommitChanges(prefs), SCPreferencesApplyChanges(prefs) else { throw LumaError.message("无法应用系统网络设置") }
        try verifyCommit(restored:restored,includeDNS:includeDNS)
        for key in restored { records.removeValue(forKey:key) }
        for key in records.keys { records[key]?.removeValue(forKey:"previousApplied") }
        try persist()
    }
    private func setProtocol(service: SCNetworkService,serviceID: String,type: CFString,desired: [String:Any]?) throws -> Bool {
        let key = serviceID + ":" + (type as String)
        guard let proto = SCNetworkServiceCopyProtocol(service,type) else { return records[key] != nil }
        let current = SCNetworkProtocolGetConfiguration(proto) as? [String:Any]
        let proxy = type as String == kSCNetworkProtocolTypeProxies as String
        if let desired {
            if let record = records[key], !Self.owns(current,record:record), !(proxy && locked != nil) {
                throw LumaError.message("其他软件已覆盖网络设置，请先暂停 LumaRoute 接管再重试")
            }
            if records[key] == nil {
                records[key] = ["original":current ?? [:],"originalMissing":current == nil]
            }
            records[key]?.removeValue(forKey:"restoring")
            var merged = current ?? [:]
            for (k,v) in desired { merged[k] = v }
            if let applied = records[key]?["applied"] { records[key]?["previousApplied"] = applied }
            records[key]?["applied"] = merged
            guard SCNetworkProtocolSetConfiguration(proto,merged as CFDictionary) else { throw LumaError.message("无法修改网络协议设置") }
        } else if let record = records[key] {
            let owned = Self.owns(current,record:record)
            var restored = record["original"] as? [String:Any] ?? [:]
            if proxy,let current {
                // Repairs may have merged unrelated settings into "applied".
                // Even an exact match only grants ownership of our own fields.
                restored = Self.restoreOwnedGroups(current,record:record,original:restored)
            } else if !owned {
                if !proxy { dnsOwnershipLost = true }
                records[key]?.removeValue(forKey:"restoring")
                return true
            }
            if let port = record["displacedPort"] as? Int {
                Self.disableDisplacedProxy(&restored,port:port) { host in
                    let endpoint = host + ":" + String(port)
                    let replaced = self.replacements[endpoint] ?? StartupPorts.hasReplacement(port,host:host)
                    self.replacements[endpoint] = replaced
                    return replaced
                }
            }
            if !owned && NSDictionary(dictionary:current ?? [:]).isEqual(to:restored) {
                records[key]?.removeValue(forKey:"restoring")
                return true
            }
            let missing = restored.isEmpty && record["originalMissing"] as? Bool == true
            records[key]?["restoring"] = true
            records[key]?["restoreTarget"] = restored
            guard SCNetworkProtocolSetConfiguration(proto,missing ? nil : restored as CFDictionary) else { throw LumaError.message("无法恢复原网络设置") }
            return true
        }
        return false
    }
    // A changed bypass list does not transfer ownership of the listener.
    // Keep each external endpoint intact as a unit, including its enable flag.
    private static func restoreOwnedGroups(_ current:[String:Any],record:[String:Any],original:[String:Any]) -> [String:Any] {
        var result = current
        let groups = ["HTTP","HTTPS","SOCKS"].map { [$0+"Enable",$0+"Proxy",$0+"Port"] } + [
            ["ProxyAutoConfigEnable"],
            ["ProxyAutoDiscoveryEnable"],["ExceptionsList"],["ExcludeSimpleHostnames"]
        ]
        let snapshots = ["applied","previousApplied"].compactMap { record[$0] as? [String:Any] }
        // The enable bit belongs to the original PAC payload. A repair can
        // absorb another client's URL/script into "applied" without owning it.
        let pacKeys = ["ProxyAutoConfigURLString","ProxyAutoConfigJavaScript"]
        let originalPAC = original.filter { pacKeys.contains($0.key) }
        let livePAC = current.filter { pacKeys.contains($0.key) }
        for keys in groups {
            if keys.first == "ProxyAutoConfigEnable",!NSDictionary(dictionary:livePAC).isEqual(to:originalPAC) { continue }
            let live = current.filter { keys.contains($0.key) }
            guard snapshots.contains(where:{ snapshot in
                let applied = snapshot.filter { keys.contains($0.key) }
                return !applied.isEmpty && NSDictionary(dictionary:live).isEqual(to:applied)
            }) else { continue }
            for key in keys { result[key] = original[key] }
        }
        return result
    }

    private static func affectedServices(_ prefs:SCPreferences,port:Int) throws -> [String:[String:Any]] {
        guard let services = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] else {
            throw LumaError.message("无法检查端口对应的系统代理")
        }
        var affected: [String:[String:Any]] = [:]
        for service in services {
            guard let id = SCNetworkServiceGetServiceID(service) as String?,
                  let proto = SCNetworkServiceCopyProtocol(service,kSCNetworkProtocolTypeProxies),
                  let current = SCNetworkProtocolGetConfiguration(proto) as? [String:Any] else { continue }
            if usesLocalProxy(current,port:port) { affected[id+":Proxies"] = current }
        }
        return affected
    }

    private static func usesLocalProxy(_ current:[String:Any],port:Int) -> Bool {
        var sanitized = current
        disableDisplacedProxy(&sanitized,port:port)
        return !NSDictionary(dictionary:current).isEqual(to:sanitized)
    }

    static func requireSafeLocalReclaim(_ port:Int) throws {
        guard let prefs = SCPreferencesCreate(nil,"LumaRoute-port" as CFString,nil),
              let live = SCDynamicStoreCopyProxies(nil) as? [String:Any],
              !usesLocalProxy(live,port:port),try affectedServices(prefs,port:port).isEmpty else {
            throw LumaError.message("无法安全恢复该端口的系统代理，请先关闭原代理或同步管理员服务")
        }
    }

    // Persist intent before the first signal. If the old listener survives,
    // restore() finds it and leaves the endpoint enabled.
    public func recordDisplacement(_ port:Int) throws {
        guard geteuid() == 0,(1024...65535).contains(port),locked == nil,
              let prefs = SCPreferencesCreate(nil,"LumaRoute-port" as CFString,nil),SCPreferencesLock(prefs,false)
        else { throw LumaError.message("无法保存端口抢占前的网络配置") }
        defer { SCPreferencesUnlock(prefs) }
        let affected = try Self.affectedServices(prefs,port:port)
        if let live = SCDynamicStoreCopyProxies(nil) as? [String:Any],
           Self.usesLocalProxy(live,port:port),affected.isEmpty {
            throw LumaError.message("当前代理无法通过网络服务恢复，未清理端口")
        }
        for (key,current) in affected {
            guard records[key] == nil else { throw LumaError.message("旧代理配置尚未恢复") }
            records[key] = ["original":current,"applied":current,"displacedPort":port]
        }
        if !affected.isEmpty { try persist() }
    }

    public static func disableDisplacedProxy(_ original: inout [String:Any],port: Int,hasReplacement:(String)->Bool = { _ in false }) {
        if original["ProxyAutoConfigEnable"] as? Int == 1,
           let value = original["ProxyAutoConfigURLString"] as? String,let url = URL(string:value),
           let host = url.host,["127.0.0.1","localhost","::1","[::1]"].contains(host.lowercased()),url.port == port,!hasReplacement(host.lowercased()) {
            original["ProxyAutoConfigEnable"] = 0
        }
        for kind in ["HTTP","HTTPS","SOCKS"] {
            guard let host = original[kind+"Proxy"] as? String,
                  ["127.0.0.1","localhost","::1","[::1]"].contains(host.lowercased()),
                  original[kind+"Port"] as? Int == port else { continue }
            if original[kind+"Enable"] as? Int == 1,!hasReplacement(host.lowercased()) { original[kind+"Enable"] = 0 }
        }
    }

    private func verifyCommit(restored: Set<String>,includeDNS: Bool) throws {
        guard let fresh = SCPreferencesCreate(nil,"LumaRoute-readback" as CFString,nil),
              let services = SCNetworkServiceCopyAll(fresh) as? [SCNetworkService] else {
            throw LumaError.message("无法回读网络配置")
        }
        for service in services {
            guard let id = SCNetworkServiceGetServiceID(service) as String? else { continue }
            for type in [kSCNetworkProtocolTypeProxies,kSCNetworkProtocolTypeDNS] {
                if !includeDNS && type as String == kSCNetworkProtocolTypeDNS as String { continue }
                let key = id + ":" + (type as String)
                guard let record = records[key],let proto = SCNetworkServiceCopyProtocol(service,type) else { continue }
                let restoring = restored.contains(key)
                if restoring && record["restoring"] as? Bool != true { continue }
                let current = SCNetworkProtocolGetConfiguration(proto) as? [String:Any]
                guard let expected = record[restoring ? "restoreTarget":"applied"] as? [String:Any],
                      NSDictionary(dictionary:current ?? [:]).isEqual(to:expected) else {
                    throw LumaError.message("系统网络配置回读不一致")
                }
            }
        }
    }
    public static func owns(_ current: [String:Any]?,record: [String:Any]) -> Bool {
        ["applied","previousApplied"].contains { key in
            guard let value = record[key] as? [String:Any] else { return false }
            return NSDictionary(dictionary:current ?? [:]).isEqual(to:value)
        }
    }
    // A committed preference is not necessarily the effective proxy. Allow
    // configd a short propagation delay, including during route transitions.
    public func verifyEffectiveProxy(_ port:Int) throws {
        for attempt in 0..<11 {
            let routes = ["IPv4","IPv6"].contains { family in
                let key = "State:/Network/Global/" + family
                return (SCDynamicStoreCopyValue(nil,key as CFString) as? [String:Any])?["PrimaryService"] != nil
            }
            if !routes { return }
            if let live = SCDynamicStoreCopyProxies(nil) as? [String:Any],
               live["ProxyAutoConfigEnable"] as? Int != 1,live["ProxyAutoDiscoveryEnable"] as? Int != 1,
               ["HTTP","HTTPS","SOCKS"].allSatisfy({ kind in
                   live[kind+"Enable"] as? Int == 1 && live[kind+"Proxy"] as? String == "127.0.0.1"
                       && live[kind+"Port"] as? Int == port
               }) { return }
            if attempt < 10 { Thread.sleep(forTimeInterval:0.05) }
        }
        throw LumaError.message("系统代理尚未生效")
    }
    public func verifyOwnership(proxyOnly: Bool = false,dnsOnly: Bool = false) throws {
        guard !records.isEmpty else { return }
        guard let prefs = SCPreferencesCreate(nil,"LumaRoute-check" as CFString,nil),
              let services = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] else { throw LumaError.message("无法检查系统网络接管状态") }
        for service in services {
            guard let id = SCNetworkServiceGetServiceID(service) as String? else { continue }
            for type in [kSCNetworkProtocolTypeProxies,kSCNetworkProtocolTypeDNS] {
                if dnsOnly && type as String != kSCNetworkProtocolTypeDNS as String { continue }
                if proxyOnly && type as String != kSCNetworkProtocolTypeProxies as String { continue }
                let record = records[id+":"+(type as String)]
                guard let proto = SCNetworkServiceCopyProtocol(service,type) else {
                    if proxyOnly && record != nil { throw NetworkOwnershipError.lost }
                    continue
                }
                if proxyOnly && (SCNetworkServiceGetEnabled(service) != (record != nil)) { throw NetworkOwnershipError.lost }
                guard let record else { continue }
                guard Self.owns(SCNetworkProtocolGetConfiguration(proto) as? [String:Any],record:record) else {
                    throw NetworkOwnershipError.lost
                }
            }
        }
    }
    private func persist() throws {
        try FileManager.default.createDirectory(at:journal.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let data = try PropertyListSerialization.data(fromPropertyList:records,format:.binary,options:0)
        try data.write(to:journal,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:journal.path)
    }
    public func restore() throws {
        dnsOwnershipLost = false
        var settings = NetworkSettings(); settings.systemProxy = false; settings.tun = false
        try apply(settings:settings)
    }
}

