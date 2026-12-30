import Foundation
import Darwin
import OSLog
import SystemConfiguration
import LumaRouteCore

// Framed by newlines. The two private pipes are inherited only by this child.
// A request is always answered before the next one can be sent.
struct LeaseCommand: Codable {
    enum Action: String,Codable { case apply, proxy, heartbeat, verify, restore, snapshot }
    let action: Action
    let settings: NetworkSettings?
    let displacedPort: Int?
}
struct LeaseReply: Codable {
    var error: String?
    var ownershipLost = false
    var dnsConflictOnRestore = false
}

private final class ChangeSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var dirty = false
    func notify() { lock.withLock { dirty = true } }
    func consume() -> Bool { lock.withLock { defer { dirty = false }; return dirty } }
}

enum ProxyLease {
    private static let changes = ChangeSignal()
    private static let log = Logger(subsystem:"app.lumaroute.desktop",category:"ProxyLease")
    static func run(network: SystemNetwork) throws {
        signal(SIGPIPE,SIG_IGN)
        let store = SCDynamicStoreCreate(nil,"LumaRoute-lease" as CFString,{ _,_,_ in ProxyLease.changes.notify() },nil)
        if let store {
            SCDynamicStoreSetNotificationKeys(store,["State:/Network/Global/Proxies"] as CFArray,
                                               ["Setup:/Network/Service/.*/Proxies"] as CFArray)
            SCDynamicStoreSetDispatchQueue(store,DispatchQueue.global(qos:.utility))
        }
        defer {
            if let store { SCDynamicStoreSetDispatchQueue(store,nil) }
            network.releaseExclusive()
        }
        var active: NetworkSettings?
        var pulse = ProcessInfo.processInfo.systemUptime
        var nextCheck = pulse + 2
        var failures = 0
        var nextRepair: TimeInterval = 0
        // A blocked SystemConfiguration call must not leave a lock behind if
        // the parent has died too. The parent also bounds every RPC.
        let fuse = DispatchSource.makeTimerSource(queue:.global(qos:.userInitiated))
        fuse.setEventHandler {
            log.error("Proxy lease worker exceeded its 14 second watchdog deadline")
            _exit(74)
        }
        fuse.schedule(deadline:.now() + 14)
        fuse.resume()
        defer { fuse.cancel() }
        func repairIfNeeded(_ settings: NetworkSettings) throws {
            do {
                try network.verifyOwnership(proxyOnly:true)
                try network.verifyEffectiveProxy(settings.mixedPort)
            }
            catch {
                LocalDiagnostics.record("proxy.repair",.begin)
                try network.applySystemProxy(settings:settings)
                try network.verifyOwnership(proxyOnly:true)
                try network.verifyEffectiveProxy(settings.mixedPort)
                LocalDiagnostics.record("proxy.repair")
            }
        }
        var heartbeatExpired = false
        while true {
            var input = pollfd(fd:STDIN_FILENO,events:Int16(POLLIN),revents:0)
            let ready = poll(&input,1,100)
            if ready < 0 && errno == EINTR { continue }
            let now = ProcessInfo.processInfo.systemUptime
            if ready < 0 || input.revents & Int16(POLLHUP|POLLERR|POLLNVAL) != 0 { break }
            if now - pulse >= 10 { heartbeatExpired = true; break }
            if let active, now >= nextRepair, now >= nextCheck || changes.consume() {
                nextCheck = now + 2
                nextRepair = now + 0.25
                do { try repairIfNeeded(active); failures = 0 }
                catch {
                    failures += 1
                    LocalDiagnostics.record("proxy.repair",.failed,code:failures)
                    if failures >= 3 {
                        log.error("Proxy lease ended after three failed repairs")
                        var disabled = active
                        disabled.systemProxy = false
                        try network.applySystemProxy(settings:disabled)
                        return
                    }
                }
            }
            guard ready > 0 else { continue }
            guard let line = readLine(),let command = try? JSONDecoder().decode(LeaseCommand.self,from:Data(line.utf8)) else { break }
            var reply = LeaseReply()
            var finish = false
            do {
                switch command.action {
                case .apply,.proxy:
                    guard let settings = command.settings else { throw LumaError.message("缺少网络配置") }
                    if active == nil && settings.systemProxy { try network.acquireExclusive() }
                    if command.action == .proxy { try network.applySystemProxy(settings:settings) }
                    else { try network.apply(settings:settings) }
                    if settings.systemProxy {
                        active = settings
                        try network.verifyOwnership(proxyOnly:true)
                        try network.verifyEffectiveProxy(settings.mixedPort)
                        LocalDiagnostics.record("proxy.verified",port:settings.mixedPort)
                    } else { finish = true }
                case .snapshot:
                    finish = true
                    guard active == nil,let port = command.displacedPort else { throw LumaError.message("端口快照请求无效") }
                    try network.recordDisplacement(port)
                case .restore:
                    finish = true
                    try network.restore()
                    reply.dnsConflictOnRestore = network.dnsOwnershipLost
                case .heartbeat:
                    pulse = now
                    fuse.schedule(deadline:.now() + 14)
                case .verify:
                    // A concurrent proxy change is handled by the repair loop.
                    // Only a DNS ownership loss tears down the TUN path.
                    try network.verifyOwnership(dnsOnly:true)
                }
            } catch {
                LocalDiagnostics.record("worker.request",.failed,code:(error as NSError).code)
                reply.error = error.localizedDescription
                reply.ownershipLost = error is NetworkOwnershipError
                if command.action == .apply || command.action == .proxy {
                    finish = true
                }
                if command.settings?.systemProxy == true {
                    // Preserve an existing TUN on a failed proxy-only change.
                    if command.action == .proxy {
                        var off = NetworkSettings()
                        off.systemProxy = false
                        try? network.applySystemProxy(settings:off)
                    } else { try? network.restore() }
                }
            }
            if finish { network.releaseExclusive() }
            do { try FileHandle.standardOutput.write(contentsOf:JSONEncoder().encode(reply) + Data([10])) }
            catch { if finish { return }; break }
            if finish { return }
        }
        guard let active else { return }
        // A missed pulse does not imply the parent or its TUN has exited.
        // On pipe loss the parent can no longer supervise either resource.
        if heartbeatExpired { log.notice("Proxy lease heartbeat expired") }
        else { log.notice("Proxy lease command channel closed") }
        LocalDiagnostics.record("worker.disconnected",heartbeatExpired ? .timeout : .lost)
        do {
            if heartbeatExpired && active.tun {
                var off = active
                off.systemProxy = false
                try network.applySystemProxy(settings:off)
            } else { try network.restore() }
            LocalDiagnostics.record("worker.restore")
        } catch { LocalDiagnostics.record("worker.restore",.failed); throw error }
    }
}
