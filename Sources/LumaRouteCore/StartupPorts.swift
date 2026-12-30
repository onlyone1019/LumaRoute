import Foundation
import Darwin
import Security
import OSLog

/// Created at the launch boundary. Only tests can restrict signalling to a
/// single fixture identity; production accepts no PID from the GUI.
public struct PortReclamation: Sendable {
    let uid: uid_t
    let beforeSignal: @Sendable (Int) throws -> Void
    let target: CoreProcessLease.Identity?

    public static var permitsAppLaunch: Bool {
        Bundle.main.bundleIdentifier == HelperConstants.appID && getenv("LUMAROUTE_DATA_DIR") == nil && getenv("LUMAROUTE_CORE") == nil
    }
    public static var local: Self? {
        guard permitsAppLaunch else { return nil }
        return Self(uid:getuid(),beforeSignal:{ try SystemNetwork.requireSafeLocalReclaim($0) })
    }
    public init(uid:uid_t,beforeSignal:@escaping @Sendable (Int) throws -> Void) {
        self.uid = uid
        self.beforeSignal = beforeSignal
        target = nil
    }
    init(fixture:CoreProcessLease.Identity,beforeSignal:@escaping @Sendable (Int) throws -> Void = { _ in }) {
        uid = getuid()
        target = fixture
        self.beforeSignal = beforeSignal
    }
    func permits(_ identity:CoreProcessLease.Identity) -> Bool {
        target == nil || target == identity
    }
}

/// The optional UID is supplied once at application bootstrap by the local
/// runner or by the signed client's XPC connection. No PID is accepted by IPC.
enum StartupPorts {
    private struct Endpoint: Hashable {
        var family: Int32
        var kind: Int32
        var anyAddress: Bool

        func occupied(_ port:Int,reuse:Bool = false) throws -> Bool {
            let fd = socket(family,kind,0)
            if fd < 0 && family == AF_INET6 && errno == EAFNOSUPPORT { return false }
            guard fd >= 0 else { throw LumaError.message("无法检查内核端口") }
            defer { close(fd) }
            var yes: Int32 = 1
            if kind == SOCK_STREAM && reuse {
                setsockopt(fd,SOL_SOCKET,SO_REUSEADDR,&yes,socklen_t(MemoryLayout.size(ofValue:yes)))
            }
            let result: Int32
            if family == AF_INET6 {
                setsockopt(fd,IPPROTO_IPV6,IPV6_V6ONLY,&yes,socklen_t(MemoryLayout.size(ofValue:yes)))
                var addr = sockaddr_in6()
                addr.sin6_len = UInt8(MemoryLayout.size(ofValue:addr))
                addr.sin6_family = sa_family_t(AF_INET6)
                addr.sin6_port = UInt16(port).bigEndian
                addr.sin6_addr = anyAddress ? in6addr_any : in6addr_loopback
                result = withUnsafePointer(to:&addr) { p in
                    p.withMemoryRebound(to:sockaddr.self,capacity:1) { bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in6>.size)) }
                }
            } else {
                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout.size(ofValue:addr))
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = UInt16(port).bigEndian
                addr.sin_addr.s_addr = anyAddress ? INADDR_ANY : inet_addr("127.0.0.1")
                result = withUnsafePointer(to:&addr) { p in
                    p.withMemoryRebound(to:sockaddr.self,capacity:1) { bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
            }
            if result == 0 { return false }
            if errno == EADDRINUSE { return true }
            throw LumaError.message("无法绑定端口 \(port)")
        }
    }

    static func prepare(_ settings:NetworkSettings,reclaim:PortReclamation?) async throws -> Bool {
        let started = ProcessInfo.processInfo.systemUptime
        LocalDiagnostics.record("ports.check",.begin,port:settings.mixedPort)
        do {
            let reclaimed = try await check(settings,reclaim:reclaim)
            if reclaimed { LocalDiagnostics.record("ports.reclaimed",port:settings.mixedPort) }
            LocalDiagnostics.record("ports.check",since:started)
            return reclaimed
        } catch {
            LocalDiagnostics.record("ports.check",.failed,since:started)
            throw error
        }
    }

    private static func check(_ settings:NetworkSettings,reclaim:PortReclamation?) async throws -> Bool {
        let port = settings.mixedPort
        guard (1024...65535).contains(port),(1024...65535).contains(settings.controllerPort),
              port != settings.controllerPort else { throw LumaError.message("代理端口配置无效") }
        if try Endpoint(family:AF_INET,kind:SOCK_STREAM,anyAddress:false).occupied(settings.controllerPort,reuse:true) {
            LocalDiagnostics.record("ports.controllerBusy",.failed,port:settings.controllerPort)
            throw LumaError.message("控制端口 \(settings.controllerPort) 已被占用，请在设置中修改端口")
        }
        let families = settings.allowLAN ? [AF_INET,AF_INET6] : [AF_INET]
        let required = families.flatMap { family in
            [SOCK_STREAM,SOCK_DGRAM].map { Endpoint(family:family,kind:$0,anyAddress:settings.allowLAN) }
        }
        let busy = try required.filter { try $0.occupied(port) }
        if busy.isEmpty { return false }
        let conflict = LumaError.message("代理端口 \(port) 已被占用或被重新绑定，请检查冲突进程")
        guard let pids = processes() else { throw conflict }
        // A wildcard bind can also fail on a closing TCP socket. Only retry
        // with SO_REUSEADDR after ruling out a live, address-specific listener.
        if busy.allSatisfy({ $0.kind == SOCK_STREAM }),
           try !busy.contains(where:{ try $0.occupied(port,reuse:true) }),
           !pids.contains(where:{ $0 > 1 && !matching(pid:$0,port:port,required:busy).isEmpty }) {
            return false
        }
        guard let reclaim else {
            LocalDiagnostics.record("ports.mixedBusy",.failed,port:port)
            throw conflict
        }
        let uid = reclaim.uid
        guard uid > 0,uid == geteuid() || geteuid() == 0 else { throw conflict }
        var targets: [(CoreProcessLease.Identity,Set<Endpoint>)] = []
        var reclaimed = false
        for pid in pids where pid > 1 && pid != getpid() {
            guard let info = CoreProcessLease.info(pid),info.pbi_uid == uid || info.pbi_uid == 0,
                  let identity = try? CoreProcessLease.identity(pid), reclaim.permits(identity),allowed(identity,uid:uid) else { continue }
            let owned = matching(pid:pid,port:port,required:busy)
            if !owned.isEmpty { targets.append((identity,owned)) }
        }
        if targets.isEmpty, reclaim.target != nil { throw conflict }
        if !targets.isEmpty { try reclaim.beforeSignal(port) }
        for (target,owned) in targets {
            try Task.checkCancellation()
            let remaining = try owned.filter { try $0.occupied(port) }
            guard !remaining.isEmpty,!matching(pid:target.pid,port:port,required:Array(remaining)).isEmpty,
                  reclaim.permits(target),try CoreProcessLease.identity(target.pid) == target else { continue }
            if kill(target.pid,SIGKILL) != 0 {
                if errno == ESRCH { continue }
                throw conflict
            }
            reclaimed = true
            Logger(subsystem:"app.lumaroute.desktop",category:"StartupPorts").notice("Reclaimed mixed port \(port) from PID \(target.pid)")
        }
        for _ in 0..<40 {
            if try !required.contains(where:{ try $0.occupied(port) }) { return reclaimed }
            try await Task.sleep(for:.milliseconds(50))
        }
        if reclaimed { return try await waitForClosingSockets(settings) }
        throw conflict
    }

    private static func waitForClosingSockets(_ settings:NetworkSettings) async throws -> Bool {
        // Recheck without a UID so a replacement owner can never be signalled.
        _ = try await check(settings,reclaim:nil)
        return true
    }

    static func processes() -> ArraySlice<pid_t>? {
        let count = proc_listallpids(nil,0)
        guard count > 0,count < 100_000 else { return nil }
        var pids = [pid_t](repeating:0,count:Int(count)+128)
        let found = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress,Int32($0.count)) }
        guard found > 0,found < pids.count else { return nil }
        return pids.prefix(Int(found))
    }

    static func hasReplacement(_ port:Int,host:String) -> Bool {
        guard let pids = processes() else { return false }
        return pids.contains { pid in
            guard pid > 1,let owner = try? CoreProcessLease.identity(pid),
                  !owner.executable.contains("/LumaRoute.app/"),!owner.executable.contains("/LumaRoute/"),
                  listens(pid:pid,port:port,host:host) else { return false }
            return (try? CoreProcessLease.identity(pid)) == owner
        }
    }

    static func allowed(_ process:CoreProcessLease.Identity,uid:uid_t) -> Bool {
        let path = process.executable
        guard process.pid > 1,process.pid != getpid(),process.pid != getppid(),
              !path.contains("/LumaRoute.app/"),!path.contains("/LumaRoute/"),
              !["LumaRoute","LumaRouteHelper"].contains(URL(fileURLWithPath:path).lastPathComponent),
              !["/System/","/usr/libexec/","/usr/sbin/","/sbin/"].contains(where:path.hasPrefix) else { return false }
        if process.uid != 0 { return uid > 0 && process.uid == uid }
        // Elevated processes require a known executable and a live signing
        // identity, not a matching process name or a user-controlled file.
        guard geteuid() == 0,["verge-mihomo","verge-mihomo-alpha"].contains(where:{
            path == "/Applications/Clash Verge.app/Contents/MacOS/"+$0
        }) else { return false }
        var code: SecCode?
        var requirement: SecRequirement?
        let name = URL(fileURLWithPath:path).lastPathComponent
        let rule = "anchor apple generic and certificate leaf[subject.OU] = \"JPH3Z7PPBB\" and identifier \"\(name)\""
        return SecCodeCopyGuestWithAttributes(nil,[kSecGuestAttributePid:process.pid] as CFDictionary,[],&code) == errSecSuccess
            && SecRequirementCreateWithString(rule as CFString,[],&requirement) == errSecSuccess
            && code.map { SecCodeCheckValidity($0,[],requirement) == errSecSuccess } == true
    }

    static func listens(pid:pid_t,port:Int,host:String = "127.0.0.1") -> Bool {
        let families = host == "localhost" ? [AF_INET,AF_INET6] : [host == "127.0.0.1" ? AF_INET:AF_INET6]
        return !matching(pid:pid,port:port,required:families.map { Endpoint(family:$0,kind:SOCK_STREAM,anyAddress:false) }).isEmpty
    }

    private static func matching(pid:pid_t,port:Int,required:[Endpoint]) -> Set<Endpoint> {
        let size = proc_pidinfo(pid,PROC_PIDLISTFDS,0,nil,0)
        guard size > 0,size < 8*1024*1024 else { return [] }
        var descriptors = [proc_fdinfo](repeating:proc_fdinfo(),count:Int(size)/MemoryLayout<proc_fdinfo>.size+16)
        let bytes = descriptors.withUnsafeMutableBytes { proc_pidinfo(pid,PROC_PIDLISTFDS,0,$0.baseAddress,Int32($0.count)) }
        guard bytes > 0 else { return [] }
        var matches = Set<Endpoint>()
        for fd in descriptors.prefix(Int(bytes)/MemoryLayout<proc_fdinfo>.size) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var socket = socket_fdinfo()
            let length = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid,fd.proc_fd,PROC_PIDFDSOCKETINFO,&socket,length) == length else { continue }
            let info: in_sockinfo
            let kind:Int32
            if socket.psi.soi_kind == SOCKINFO_TCP && socket.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN {
                info = socket.psi.soi_proto.pri_tcp.tcpsi_ini
                kind = SOCK_STREAM
            } else if socket.psi.soi_kind == SOCKINFO_IN && socket.psi.soi_protocol == IPPROTO_UDP {
                info = socket.psi.soi_proto.pri_in
                kind = SOCK_DGRAM
            } else { continue }
            guard info.insi_fport == 0,Int(UInt16(truncatingIfNeeded:info.insi_lport).bigEndian) == port else { continue }
            let address = info.insi_laddr.ina_46.i46a_addr4.s_addr
            for endpoint in required where endpoint.kind == kind {
                if endpoint.family == AF_INET {
                    guard info.insi_vflag & UInt8(INI_IPV4) != 0 else { continue }
                    if endpoint.anyAddress || address == 0 || address == inet_addr("127.0.0.1") { matches.insert(endpoint) }
                } else if info.insi_vflag & UInt8(INI_IPV6) != 0 {
                    let local = withUnsafeBytes(of:info.insi_laddr.ina_6) { bytes in
                        bytes.dropLast().allSatisfy { $0 == 0 } && (bytes.last == 0 || bytes.last == 1)
                    }
                    if endpoint.anyAddress || local { matches.insert(endpoint) }
                }
            }
        }
        return matches
    }
}
