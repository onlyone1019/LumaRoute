import Foundation
import Darwin
import OSLog

/// Opt in at build time only. Never pass log messages, URLs, configuration,
/// error descriptions or credentials through the diagnostics channel.
public enum LocalDiagnostics {
    public enum Result:String,Sendable { case begin, ok, failed, pending, timeout, skipped, lost, retry }
    public static func proxyConfirmation(action:String,exclusive:Bool?) -> Result {
        // Older helpers omit the lease state on routing-only replies.
        if action == "apply-routing",exclusive == nil { return .skipped }
        return exclusive == true ? .ok : .failed
    }

    public static func startupDeadline(since:TimeInterval) -> Task<Void,Never>? {
        #if LUMAROUTE_LOCAL_DIAGNOSTICS
        return Task.detached {
            do { try await Task.sleep(nanoseconds:15_000_000_000) } catch { return }
            if !Task.isCancelled { record("startup.slow",.timeout,since:since) }
        }
        #else
        return nil
        #endif
    }
    public static func record(_ event: StaticString,_ result:Result = .ok,since:TimeInterval? = nil,
                              port:Int? = nil,code:Int? = nil) {
        #if LUMAROUTE_LOCAL_DIAGNOSTICS
        let uptime = ProcessInfo.processInfo.systemUptime
        var line = "pid=\(getpid()) event=\(event) result=\(result.rawValue)"
        if let since { line += " ms=\(Int(max(0,uptime-since)*1000))" }
        if let port { line += " port=\(port)" }
        if let code { line += " code=\(code)" }
        logger.notice("\(line,privacy:.public)")
        // Root helpers only use unified logging. They never follow paths in
        // the user's home directory, even when processing the user's request.
        if let file { file.append(line) }
        #endif
    }
    #if LUMAROUTE_LOCAL_DIAGNOSTICS
    private static let logger = Logger(subsystem:"app.lumaroute.desktop",category:"LocalDiagnostics")
    private static let file: DiagnosticFile? = {
        guard geteuid() != 0, getuid() == geteuid(), Bundle.main.bundleIdentifier == "app.lumaroute.desktop",
              Bundle.main.executableURL?.lastPathComponent == "LumaRoute" else { return nil }
        return DiagnosticFile(directory:FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/LumaRoute",isDirectory:true))
    }()
    #endif
}

final class DiagnosticFile:Sendable {
    private let directory:URL
    private let limit:Int
    private let lock = NSLock()
    init(directory:URL,limit:Int = 2*1024*1024) {
        self.directory = directory
        self.limit = limit
    }

    func append(_ event:String) {
        lock.withLock {
            let line = "\(Date().ISO8601Format()) \(event)\n"
            guard line.utf8.count <= limit else { return }
            do {
                try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,
                                                        attributes:[.posixPermissions:0o700])
            } catch { return }
            let folder = open(directory.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
            guard folder >= 0 else { return }
            defer { close(folder) }
            var info = stat()
            guard fstat(folder,&info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else { return }
            let name = "runtime.log"
            func openLog() -> Int32 {
                openat(folder,name,O_WRONLY|O_CREAT|O_APPEND|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK,0o600)
            }
            var fd = openLog()
            defer { if fd >= 0 { close(fd) } }
            func valid() -> Bool {
                fd >= 0 && fstat(fd,&info) == 0 && info.st_mode & S_IFMT == S_IFREG &&
                    info.st_nlink == 1 && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
            }
            guard valid() else { return }
            if info.st_size + Int64(line.utf8.count) > Int64(limit) {
                guard renameat(folder,name,folder,"runtime.previous.log") == 0 else { return }
                close(fd)
                fd = openLog()
                guard valid() else { return }
            }
            _ = line.withCString { Darwin.write(fd,$0,line.utf8.count) }
        }
    }
}
