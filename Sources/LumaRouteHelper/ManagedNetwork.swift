import Foundation
import Darwin
import SystemConfiguration
import LumaRouteCore

/// All calls are serialized by HelperController. Only the worker owns the
/// long-lived SCPreferences session; never cache its journal in the parent.
final class ManagedNetwork {
    private let journal: URL
    private var worker: Worker?
    var exclusive: Bool { worker?.process.isRunning == true }
    init(journal: URL) throws {
        self.journal = journal
        _ = try SystemNetwork(journal:journal)
    }

    // The installer and a replacement helper must not race a dying worker.
    static func withJournal(_ journal:URL,_ operation:(SystemNetwork) throws -> Void) throws {
        let path = journal.deletingLastPathComponent().appendingPathComponent("network-lease.lock").path
        let fd = open(path,O_RDWR|O_CREAT|O_CLOEXEC|O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw LumaError.message("无法打开网络恢复锁") }
        defer { close(fd) }
        guard flock(fd,LOCK_EX|LOCK_NB) == 0 else { throw LumaError.message("上次网络接管尚未退出") }
        try operation(SystemNetwork(journal:journal))
    }

    // A retry must never move a potentially stuck system write into launchd's
    // long-lived process. One attempt gets one supervised child and one deadline.
    @discardableResult
    private static func once(_ journal:URL,action:LeaseCommand.Action,settings:NetworkSettings? = nil,port:Int? = nil) throws -> LeaseReply {
        let child = try Worker(journal:journal)
        defer { child.close() }
        return try child.request(settings:settings,action:action,displacedPort:port)
    }
    static func snapshot(_ journal:URL,port:Int) throws {
        try once(journal,action:.snapshot,port:port)
    }

    func apply(settings: NetworkSettings) throws { try update(settings,proxyOnly:false) }
    func applySystemProxy(settings: NetworkSettings) throws { try update(settings,proxyOnly:true) }

    private func update(_ settings: NetworkSettings,proxyOnly: Bool) throws {
        if settings.systemProxy && worker == nil { worker = try Worker(journal:journal) }
        if let worker {
            do {
                try worker.request(settings:settings,action:proxyOnly ? .proxy:.apply)
                if settings.systemProxy { try confirmExclusion(worker) }
                else { closeWorker() }
            } catch {
                closeWorker()
                throw error
            }
        } else {
            try Self.once(journal,action:proxyOnly ? .proxy:.apply,settings:settings)
        }
    }
    // Verify from the parent, with an independent session. A live PID and
    // matching preferences alone cannot prove that the child still has a lock.
    private func confirmExclusion(_ worker:Worker) throws {
        if let probe = SCPreferencesCreate(nil,"LumaRoute-lock-check" as CFString,nil) {
            if SCPreferencesLock(probe,false) { SCPreferencesUnlock(probe) }
            else if SCError() == kSCStatusPrefsBusy,worker.process.isRunning { return }
        }
        _ = try? worker.request(settings:NetworkSettings(),action:.proxy)
        throw LumaError.message("无法确认系统代理独占，已取消接管")
    }
    func heartbeat() throws {
        guard let worker else { throw NetworkOwnershipError.lost }
        try worker.request(action:.heartbeat)
        try confirmExclusion(worker)
    }
    func verifyOwnership() throws {
        if let worker { try worker.request(action:.verify) }
        else { try Self.withJournal(journal) { try $0.verifyOwnership(dnsOnly:true) } }
    }
    func recoverProxy() throws {
        closeWorker()
        try Self.once(journal,action:.proxy,settings:NetworkSettings())
    }
    @discardableResult
    func restore() throws -> Bool {
        let started = ProcessInfo.processInfo.systemUptime
        var result = LocalDiagnostics.Result.failed
        defer { LocalDiagnostics.record("network.restore",result,since:started) }
        let reply: LeaseReply
        if let worker,worker.process.isRunning {
            defer { closeWorker() }
            reply = try worker.request(action:.restore)
        } else {
            closeWorker()
            reply = try Self.once(journal,action:.restore)
        }
        result = .ok
        return reply.dnsConflictOnRestore
    }
    private func closeWorker() {
        worker?.close()
        worker = nil
    }
}

private final class Worker {
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var closed = false

    init(journal: URL) throws {
        process.executableURL = URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath()
        process.arguments = ["--proxy-lease",journal.path]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        birth = childIdentity()
        guard birth != nil else { throw LumaError.message("无法确认独占子进程身份") }
    }

    deinit { close() }
    func close() {
        guard !closed else { return }
        closed = true
        try? input.fileHandleForWriting.close()
        let until = ProcessInfo.processInfo.systemUptime + 0.1
        while process.isRunning && ProcessInfo.processInfo.systemUptime < until { usleep(1_000) }
        if process.isRunning {
            terminateChild()
            let killed = ProcessInfo.processInfo.systemUptime + 0.12
            while process.isRunning && ProcessInfo.processInfo.systemUptime < killed { usleep(1_000) }
        }
        try? output.fileHandleForReading.close()
    }

    // Check the child relationship before signalling. Never use a PID supplied
    // by the client or recovered from an untrusted path.
    private var birth: (UInt64,UInt64)?
    private func childIdentity() -> (UInt64,UInt64)? {
        let pid = process.processIdentifier
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1,proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,size) == size,
              info.pbi_ppid == getpid(),process.isRunning else { return nil }
        return (info.pbi_start_tvsec,info.pbi_start_tvusec)
    }
    private func terminateChild() {
        guard let birth,let live = childIdentity(),birth == live else { return }
        LocalDiagnostics.record("worker.terminate",.timeout)
        kill(process.processIdentifier,SIGKILL)
    }

    @discardableResult
    func request(settings: NetworkSettings? = nil,action: LeaseCommand.Action,displacedPort: Int? = nil) throws -> LeaseReply {
        let failure = LumaError.message("系统代理独占进程无响应，已停止接管")
        guard !closed,process.isRunning else { throw failure }
        // No later request may consume a late reply. Terminate before EOF so a
        // failed proxy-only RPC cannot trigger an unrelated TUN/DNS restore.
        var received = false
        defer {
            if !received { terminateChild(); close() }
        }
        let command = LeaseCommand(action:action,settings:settings,displacedPort:displacedPort)
        let bytes = try JSONEncoder().encode(command) + Data([10])
        let timeout = (settings?.systemProxy == true ? 4.0 : 2.7)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        func wait(_ fd:Int32,_ event:Int32) throws {
            var descriptor = pollfd(fd:fd,events:Int16(event),revents:0)
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0,poll(&descriptor,1,Int32(remaining * 1000)) > 0,
                  descriptor.revents & Int16(event) != 0 else { throw failure }
        }
        let dest = input.fileHandleForWriting.fileDescriptor
        guard fcntl(dest,F_SETFL,O_NONBLOCK) == 0 else { throw failure }
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                try wait(dest,POLLOUT)
                let sent = write(dest,raw.baseAddress!.advanced(by:offset),raw.count-offset)
                if sent < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard sent > 0 else { throw failure }
                offset += sent
            }
        }
        let src = output.fileHandleForReading.fileDescriptor
        var reply = Data()
        var buffer = [UInt8](repeating:0,count:4096)
        repeat {
            try wait(src,POLLIN)
            let count = read(src,&buffer,buffer.count)
            guard count > 0,reply.count < 65536 else { throw failure }
            reply.append(contentsOf:buffer.prefix(count))
        } while reply.last != 10
        let response = try JSONDecoder().decode(LeaseReply.self,from:reply)
        received = true
        if response.ownershipLost { throw NetworkOwnershipError.lost }
        if let error = response.error { throw LumaError.message(error) }
        return response
    }
}
