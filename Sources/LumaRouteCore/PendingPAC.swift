import Darwin
import Foundation
import SystemConfiguration
import OSLog

/// An orphaned networksetup can finish a queued PAC write *after* we unlock.
/// Only undo the exact change observed in the queue if its local server is gone.
struct PendingPAC {
    let writer: CoreProcessLease.Identity
    let serviceID: String
    let url: String
    let port: UInt16
    let previous: [String:Any]

    static func command(_ arguments: [String]) -> (service:String,url:String,port:UInt16)? {
        guard arguments.count == 4, arguments[1] == "-setautoproxyurl",
              !arguments[2].isEmpty, let number = URL(string:arguments[3])?.port,
              let port = UInt16(exactly:number), port >= 1024,
              arguments[3] == "http://127.0.0.1:\(port)/commands/pac" else { return nil }
        return (arguments[2],arguments[3],port)
    }

    // Read only a bounded prefix for the verified system tool. Never log it.
    private static func arguments(_ pid:pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN,KERN_PROCARGS2,pid]
        var bytes = [UInt8](repeating:0,count:4096)
        var count = bytes.count
        guard sysctl(&mib,3,&bytes,&count,nil,0) == 0, count > 4,
              bytes.withUnsafeBytes({ $0.loadUnaligned(as:Int32.self) }) == 4,
              let end = bytes[4..<count].firstIndex(of:0),
              let start = bytes[end..<count].firstIndex(where:{$0 != 0}) else { return nil }
        var rest = bytes[start..<count]
        var result: [String] = []
        for _ in 0..<4 {
            guard let zero = rest.firstIndex(of:0),
                  let value = String(bytes:rest[..<zero],encoding:.utf8) else { return nil }
            result.append(value)
            rest = rest.dropFirst(value.utf8.count+1)
        }
        return result
    }

    static func unused(_ port:UInt16) -> Bool {
        let fd = socket(AF_INET,SOCK_STREAM,0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = port.bigEndian
        return withUnsafePointer(to:&addr) { ptr in
            ptr.withMemoryRebound(to:sockaddr.self,capacity:1) {
                bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    static func capture(_ prefs:SCPreferences,journal:URL) -> [PendingPAC] {
        guard let uid = uid_t(journal.deletingLastPathComponent().lastPathComponent), uid > 0,
              let pids = StartupPorts.processes() else { return [] }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.05
        var result: [PendingPAC] = []
        for pid in pids where pid > 1 {
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
            guard let info = CoreProcessLease.info(pid), info.pbi_ppid == 1, info.pbi_uid == uid,
                  let writer = try? CoreProcessLease.identity(pid), writer.uid == uid,
                  writer.executable == "/usr/sbin/networksetup",
                  let args = arguments(pid), let request = command(args),
                  (try? CoreProcessLease.identity(pid)) == writer, unused(request.port),
                  let services = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService],
                  let service = services.first(where:{ SCNetworkServiceGetName($0) as String? == request.service }),
                  let id = SCNetworkServiceGetServiceID(service) as String?,
                  let proto = SCNetworkServiceCopyProtocol(service,kSCNetworkProtocolTypeProxies),
                  let previous = SCNetworkProtocolGetConfiguration(proto) as? [String:Any],
                  previous["ProxyAutoConfigURLString"] as? String != request.url else { continue }
            result.append(Self(writer:writer,serviceID:id,url:request.url,port:request.port,previous:previous))
        }
        return result
    }

    func matches(_ current:[String:Any]) -> Bool {
        var expected = previous
        expected["ProxyAutoConfigEnable"] = 1
        expected["ProxyAutoConfigURLString"] = url
        return NSDictionary(dictionary:expected).isEqual(to:current)
    }

    static func reconcile(_ pending:[PendingPAC]) {
        guard !pending.isEmpty else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.35
        // Never wait on a writer while holding a system preferences lock.
        repeat {
            usleep(10_000)
            guard pending.allSatisfy({ (try? CoreProcessLease.identity($0.writer.pid)) != $0.writer }),
                  let prefs = SCPreferencesCreate(nil,"LumaRoute-PAC" as CFString,nil),
                  SCPreferencesLock(prefs,false) else { continue }
            defer { SCPreferencesUnlock(prefs) }
            SCPreferencesSynchronize(prefs)
            guard let services = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] else { return }
            var changed = false
            for item in pending {
                guard let service = services.first(where:{ SCNetworkServiceGetServiceID($0) as String? == item.serviceID }),
                      let proto = SCNetworkServiceCopyProtocol(service,kSCNetworkProtocolTypeProxies),
                      let live = SCNetworkProtocolGetConfiguration(proto) as? [String:Any],
                      item.matches(live), unused(item.port) else { continue }
                if SCNetworkProtocolSetConfiguration(proto,item.previous as CFDictionary) { changed = true }
            }
            if changed && (!SCPreferencesCommitChanges(prefs) || !SCPreferencesApplyChanges(prefs)) {
                Logger(subsystem:"app.lumaroute.desktop",category:"Network").error("Failed to restore preferences after an orphaned PAC write")
            }
            return
        } while ProcessInfo.processInfo.systemUptime < deadline
    }
}
