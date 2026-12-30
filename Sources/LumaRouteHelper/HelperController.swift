import Foundation
import OSLog
import LumaRouteCore

actor HelperController {
    private let leaseLog = Logger(subsystem:"app.lumaroute.desktop",category:"ProxyLease")
    let app: URL
    private let usersDirectory: URL
    private let directoryOwner: uid_t
    var runners: [uid_t:CoreRunner] = [:]
    var networks: [uid_t:ManagedNetwork] = [:]
    var appliedSettings: [uid_t:NetworkSettings] = [:]
    var networkOwner: uid_t?
    var startupReady = false
    var operations: Set<uid_t> = []
    var pendingStops: Set<uid_t> = []
    var pendingRestores: Set<uid_t> = []
    var shuttingDown = false
    private var sessions: [uid_t:UUID] = [:]
    private var lastHeartbeat: [uid_t:TimeInterval] = [:]
    private var releasing: Set<uid_t> = []
    private var proxyRecovery: Set<uid_t> = []
    private var geoOperations: [uid_t:Task<Void,Error>] = [:]

    // Cleanup can run before the GUI polls status. Keep conflicts observed
    // under the preferences lock until a new configuration is installed.
    private var dnsConflicts: Set<uid_t> = []
    private func restoreNetwork(_ uid:uid_t) throws {
        guard let network = networks[uid] else { throw NetworkOwnershipError.lost }
        if try network.restore() { dnsConflicts.insert(uid) }
    }
    private func loseProxy(_ uid:uid_t) {
        appliedSettings[uid]?.systemProxy = false
        do {
            try networks[uid]?.recoverProxy()
            proxyRecovery.remove(uid)
            if networkOwner == uid && appliedSettings[uid]?.tun != true { networkOwner = nil }
        } catch { proxyRecovery.insert(uid) }
    }
    private func releaseNetwork(_ uid:uid_t) {
        releasing.insert(uid)
        if let task = geoOperations[uid] {
            pendingStops.insert(uid)
            task.cancel()
        }
        if appliedSettings[uid]?.systemProxy == true || appliedSettings[uid]?.tun == true {
            do { try restoreNetwork(uid) }
            catch { pendingRestores.insert(uid) }
            appliedSettings[uid]?.systemProxy = false
            appliedSettings[uid]?.tun = false
        }
    }
    init(app: URL) {
        self.app = app
        usersDirectory = URL(fileURLWithPath:"/Library/Application Support/LumaRoute/users")
        directoryOwner = 0
    }
    #if HELPER_RECOVERY_TEST
    init(app: URL, usersDirectory: URL) {
        self.app = app
        self.usersDirectory = usersDirectory
        directoryOwner = getuid()
    }
    #endif

    private func userDirectory(_ uid: uid_t) -> URL {
        usersDirectory.appendingPathComponent(String(uid), isDirectory:true)
    }
    func prepareHealthOnly() { startupReady = true }
    func restoreNetworkForMaintenance(uid:uid_t) throws {
        let directory=userDirectory(uid)
        try checkOwnership(directory)
        try ManagedNetwork(journal:directory.appendingPathComponent("network-journal.plist")).restore()
    }
    func shutdown() async {
        shuttingDown = true
        for uid in networks.keys { releaseNetwork(uid) }
        let deadline = Date().addingTimeInterval(20)
        while !operations.isEmpty && Date() < deadline { try? await Task.sleep(nanoseconds:100_000_000) }
        for uid in Set(runners.keys).union(networks.keys).union(pendingRestores) {
            do { try await stop(uid:uid) }
            catch { FileHandle.standardError.write(Data(("退出恢复未完成："+Redactor.clean(error.localizedDescription)+"\n").utf8)) }
        }
    }
    func recoverStartup() async {
        let directories = (try? FileManager.default.contentsOfDirectory(at:usersDirectory,includingPropertiesForKeys:nil)) ?? []
        for directory in directories {
            guard let uid = uid_t(directory.lastPathComponent),uid > 0 else { continue }
            do {
                try checkOwnership(directory)
                let network = try ManagedNetwork(journal:directory.appendingPathComponent("network-journal.plist"))
                networks[uid] = network
                // Restore before stopping the orphan so DNS/proxy never point at a dead core.
                try restoreNetwork(uid)
                let updates = try coreUpdates(directory)
                try await updates.recoverPendingSwitch(runtime:directory.appendingPathComponent("runtime"))
                try await CoreRunner.recoverAbandonedProcess(binary:updates.currentBinary(),home:directory.appendingPathComponent("runtime"))
            } catch {
                pendingRestores.insert(uid); networkOwner = uid
                FileHandle.standardError.write(Data(("恢复待重试："+Redactor.clean(error.localizedDescription)+"\n").utf8))
            }
        }
        startupReady = true
    }
    private func checkOwnership(_ directory: URL) throws {
        for path in [directory.deletingLastPathComponent().deletingLastPathComponent(),directory.deletingLastPathComponent(),directory] {
            guard path.resolvingSymlinksInPath() == path,
                  let owner = try FileManager.default.attributesOfItem(atPath:path.path)[.ownerAccountID] as? NSNumber,owner.uint32Value == directoryOwner,
                  let permissions = try FileManager.default.attributesOfItem(atPath:path.path)[.posixPermissions] as? NSNumber,permissions.intValue & 0o022 == 0 else {
                throw LumaError.message("后台服务目录必须由 root 拥有，且不能是符号链接")
            }
        }
    }
    private func coreUpdates(_ directory: URL) throws -> CoreUpdates {
        try CoreUpdates(root:directory.appendingPathComponent("cores"),bundled:app.appendingPathComponent("Contents/Resources/mihomo"))
    }
    func watchdog() async {
        guard startupReady else { return }
        for uid in Set(runners.keys).union(pendingRestores) {
            if appliedSettings[uid]?.systemProxy == true {
                if let pulse = lastHeartbeat[uid], ProcessInfo.processInfo.systemUptime - pulse >= 10 {
                    leaseLog.notice("Client heartbeat expired, releasing network and core")
                    LocalDiagnostics.record("helper.heartbeat",.timeout)
                    await clientDisconnected(uid:uid)
                    continue
                }
                if networks[uid]?.exclusive != true { loseProxy(uid) }
            } else if proxyRecovery.contains(uid) { loseProxy(uid) }
            let runner = runners[uid]
            if operations.contains(uid) {
                // Long downloads must not keep an unexpectedly dead proxy alive.
                // Planned restarts are explicitly distinguished by the runner.
                if let runner,appliedSettings[uid] != nil,!releasing.contains(uid),await runner.unexpectedExit,
                   runners[uid] === runner {
                    await clientDisconnected(uid:uid)
                }
                continue
            }
            let running = await runner?.running ?? false
            guard runner === runners[uid],!operations.contains(uid) else { continue }
            if pendingRestores.contains(uid) || !running {
                await clientDisconnected(uid:uid)
            }
        }
    }
    func clientDisconnected(uid: uid_t,session:UUID? = nil) async {
        if let session, sessions[uid] != session { return }
        releaseNetwork(uid)
        if operations.contains(uid) { pendingStops.insert(uid); return }
        operations.insert(uid); defer { operations.remove(uid) }
        try? await stop(uid:uid)
        pendingStops.remove(uid)
    }
    func execute(_ request: HelperRequest,uid: uid_t,connected:@escaping @Sendable () -> Bool = { true }) async throws -> HelperResponse {
        guard connected() || ["stop","restore","release-network"].contains(request.action) else { throw CancellationError() }
        guard !shuttingDown else { throw LumaError.message("后台服务正在退出并恢复网络") }
        guard startupReady else { throw LumaError.message("后台服务正在恢复上次网络状态，请稍后重试") }
        if let session = request.clientSession {
            if let current = sessions[uid],current != session,request.action != "status" {
                throw LumaError.message("已有其他客户端连接后台服务")
            }
            if request.action == "lease-pulse" {
                guard sessions[uid] == session,!releasing.contains(uid) else { return HelperResponse(success:false) }
                lastHeartbeat[uid] = ProcessInfo.processInfo.systemUptime
                if appliedSettings[uid]?.systemProxy == true {
                    do { try networks[uid]?.heartbeat() }
                    catch {
                        leaseLog.notice("Worker failed heartbeat or lock verification")
                        loseProxy(uid)
                    }
                }
                return HelperResponse(success:true)
            }
            if request.action == "release-network" {
                if sessions[uid] == session { releaseNetwork(uid) }
                return HelperResponse(success:true)
            }
        }
        guard !operations.contains(uid) else { throw LumaError.message("后台服务正在处理上一项操作") }
        let starting = request.action == "start"
        let started = ProcessInfo.processInfo.systemUptime
        if starting { LocalDiagnostics.record("helper.start",.begin) }
        if request.action == "start" || request.action == "apply" {
            guard !releasing.contains(uid) || sessions[uid] == nil else { throw LumaError.message("正在解除网络接管") }
            if let session = request.clientSession { sessions[uid] = session }
            lastHeartbeat[uid] = ProcessInfo.processInfo.systemUptime
            releasing.remove(uid)
        }
        operations.insert(uid)
        defer { operations.remove(uid) }
        let result: HelperResponse
        do {
            result = try await performAction(request,uid:uid,connected:connected)
        } catch {
            if starting { LocalDiagnostics.record("helper.start",.failed,since:started,code:(error as NSError).code) }
            if pendingStops.remove(uid) != nil {
                try? await stop(uid:uid)
                pendingStops.remove(uid)
            }
            throw error
        }
        if pendingStops.remove(uid) != nil, !["stop","restore"].contains(request.action) {
            try? await stop(uid:uid)
            pendingStops.remove(uid)
            throw LumaError.message("客户端连接已断开，已停止未确认的内核变更")
        }
        if starting { LocalDiagnostics.record("helper.start",result.success ? .ok : .failed,since:started) }
        return result
    }
    private func performAction(_ request: HelperRequest,uid: uid_t,connected:@escaping @Sendable () -> Bool) async throws -> HelperResponse {
        let directory = userDirectory(uid)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try checkOwnership(directory)
        switch request.action {
        case "status":
            var ownershipLost = dnsConflicts.contains(uid)
            if appliedSettings[uid]?.systemProxy == true && networks[uid]?.exclusive != true { loseProxy(uid) }
            do { try networks[uid]?.verifyOwnership() }
            catch is NetworkOwnershipError { ownershipLost = true }
            var status = HelperResponse(success:true,running:await runners[uid]?.running ?? false,canRollbackGeo:try GeoDataUpdates(home:directory.appendingPathComponent("runtime")).canRollback,serviceUID:geteuid(),protocolVersion:1,networkOwnershipLost:ownershipLost,supportsExtendedRouting:true)
            status.supportsProxyLease = true
            status.exclusiveProxyActive = networks[uid]?.exclusive == true
            status.proxyRecoveryPending = proxyRecovery.contains(uid) || pendingRestores.contains(uid)
            return status
        case "geo-update", "geo-rollback":
            guard let core = runners[uid],await core.running else { throw LumaError.message("授权内核尚未运行") }
            guard !releasing.contains(uid),connected(),!shuttingDown else { throw CancellationError() }
            let job = Task { try await core.updateGeoData(rollback:request.action == "geo-rollback") }
            geoOperations[uid] = job
            defer { geoOperations.removeValue(forKey:uid) }
            do { try await job.value }
            catch {
                let original = error
                if !(await core.running) { try? await stop(uid:uid) }
                throw original
            }
            return HelperResponse(success:true,running:await core.running,canRollbackGeo:try GeoDataUpdates(home:directory.appendingPathComponent("runtime")).canRollback)
        case "stop", "restore":
            try await stop(uid:uid)
            return HelperResponse(success:true)
        case "release-proxy":
            // Idempotent cancellation. A new connection may observe a clean
            // state after the old session has been torn down.
            if appliedSettings[uid]?.systemProxy == true || proxyRecovery.contains(uid) {
                guard let network = networks[uid] else { throw NetworkOwnershipError.lost }
                appliedSettings[uid]?.systemProxy = false
                proxyRecovery.insert(uid)
                try network.applySystemProxy(settings:NetworkSettings())
                proxyRecovery.remove(uid)
                if networkOwner == uid && appliedSettings[uid]?.tun != true { networkOwner = nil }
            }
            var response = HelperResponse(success:true)
            response.exclusiveProxyActive = networks[uid]?.exclusive == true
            response.proxyRecoveryPending = pendingRestores.contains(uid)
            return response
        case "system-proxy":
            guard networkOwner == nil || networkOwner == uid else { throw LumaError.message("另一位用户正在使用 LumaRoute 网络接管") }
            guard !pendingRestores.contains(uid) else { throw LumaError.message("原网络设置仍待恢复，暂不能重新接管") }
            guard let enabled = request.systemProxyEnabled,
                  let previous = appliedSettings[uid],let network = networks[uid],
                  let core = runners[uid],await core.running else { throw LumaError.message("授权内核尚未运行，请先重新检查后台服务") }
            if enabled, !(await core.ownsListener(previous.mixedPort)) {
                leaseLog.error("Core does not own the configured proxy listener")
                throw LumaError.message("代理监听尚未就绪")
            }
            guard !releasing.contains(uid),!pendingStops.contains(uid) else { throw LumaError.message("正在退出网络接管") }
            var settings = previous
            settings.systemProxy = enabled
            do { try network.applySystemProxy(settings:settings) }
            catch {
                loseProxy(uid)
                throw error
            }
            proxyRecovery.remove(uid)
            if enabled { lastHeartbeat[uid] = ProcessInfo.processInfo.systemUptime }
            appliedSettings[uid] = settings
            if settings.tun || settings.systemProxy { networkOwner = uid } else if networkOwner == uid { networkOwner = nil }
            var response = HelperResponse(success:true,running:await core.running)
            response.exclusiveProxyActive = network.exclusive
            return response
        case "apply-routing":
            guard networkOwner == nil || networkOwner == uid,!pendingRestores.contains(uid),
                  let settings = request.settings,let previous = appliedSettings[uid],
                  RoutingUpdatePolicy.networkUnchanged(settings,from:previous),
                  let core = runners[uid],await core.running,request.secret == (await core.secret),
                  (request.source?.utf8.count ?? 0) <= 8*1024*1024 else {
                throw LumaError.message("后台运行或网络参数已变化，请重新打开分流编辑器")
            }
            let selection = try coreUpdates(directory).selection()
            guard selection.active?.release.version == request.coreVersion else { throw LumaError.message("内核版本已变化，请重新保存分流规则") }
            try networks[uid]?.verifyOwnership()
            try PrivilegedConfigurationPolicy.validate(request.source)
            do {
                try await core.updateRouting(source:request.source,settings:settings,rules:request.rules ?? [],strategies:request.strategies ?? [],ruleSubscriptions:request.ruleSubscriptions ?? [])
            } catch {
                if let failure = error as? CoreApplyError, failure.recovery == .stateUnknown {
                    await core.stop()
                    try? await stop(uid:uid)
                }
                throw error
            }
            appliedSettings[uid] = settings
            var response = HelperResponse(success:true,running:await core.running)
            // The lease can end while the core reloads its routing rules.
            response.exclusiveProxyActive = networks[uid]?.exclusive == true
            return response
        case "start", "apply":
            guard networkOwner == nil || networkOwner == uid else { throw LumaError.message("另一位用户正在使用 LumaRoute 网络接管") }
            guard !pendingRestores.contains(uid) else { throw LumaError.message("原网络设置仍待恢复，暂不能重新接管") }
            guard let settings = request.settings, let secret = request.secret, secret.count >= 32,
                  (request.source?.utf8.count ?? 0) <= 8*1024*1024 else { throw LumaError.message("服务请求参数无效") }
            try PrivilegedConfigurationPolicy.validate(request.source)
            let updates = try coreUpdates(directory)
            let selection = try updates.selection()
            let changed = selection.active?.release.version != request.coreVersion
            guard !changed || runners[uid] == nil else { throw LumaError.message("请先暂停接管再切换内核版本") }
            var artifact = selection.active
            if changed {
                if let version = request.coreVersion {
                    // The helper downloads and verifies official code itself; no user executable path is accepted.
                    if let cached = try updates.cachedArtifact(version:version) { artifact = cached }
                    else { artifact = try await updates.stage(CoreRelease.version(version)) }
                } else { artifact = nil }
            }
            let core = try runners[uid] ?? CoreRunner(binary:updates.binary(for:artifact),home:directory.appendingPathComponent("runtime"),secret:secret,geoPolicy:app.appendingPathComponent("Contents/Resources/GeoData/GeoSite-policy.json"))
            let network = try networks[uid] ?? ManagedNetwork(journal:directory.appendingPathComponent("network-journal.plist"))
            networks[uid] = network
            let (yaml,file) = try await core.prepare(source:request.source,settings:settings,rules:request.rules ?? [],strategies:request.strategies ?? [],ruleSubscriptions:request.ruleSubscriptions ?? [],selections:request.selections ?? [])
            LocalDiagnostics.record("core.validation",.begin)
            try await core.validate(file:file)
            LocalDiagnostics.record("core.validation")
            guard !shuttingDown,!releasing.contains(uid),!pendingStops.contains(uid) else { throw CancellationError() }
            if changed { try updates.beginSwitch(to:artifact) }
            do {
            if request.action == "start" {
                guard await core.stop() else { throw LumaError.message("旧内核未退出") }
                guard !shuttingDown,!releasing.contains(uid),!pendingStops.contains(uid) else { throw CancellationError() }
                let journal = directory.appendingPathComponent("network-journal.plist")
                let reclaim = PortReclamation(uid:uid) { port in
                    guard connected() else { throw CancellationError() }
                    try ManagedNetwork.snapshot(journal,port:port)
                    guard connected() else { throw CancellationError() }
                }
                try await core.start(yaml:yaml,settings:settings,reclaim:request.coldStart == true ? reclaim:nil)
            } else { try await core.apply(yaml:yaml,settings:settings) }
            runners[uid] = core
            if let artifact {
                let api = MihomoAPI(port:settings.controllerPort,secret:secret)
                guard try await api.version() == artifact.release.version else { throw LumaError.message("授权内核版本与官方发布信息不一致") }
            }
            try await GroupSelection.restore(request.selections ?? [],api:MihomoAPI(port:settings.controllerPort,secret:secret))
            if settings.systemProxy, !(await core.ownsListener(settings.mixedPort)) { throw LumaError.message("代理监听尚未就绪") }
            guard connected(),!shuttingDown,!releasing.contains(uid),!pendingStops.contains(uid) else { throw LumaError.message("后台服务正在退出，已取消网络接管") }
            var applied = settings
            var warning = ""
            do { try network.apply(settings:settings) }
            catch {
                guard settings.systemProxy,request.action == "start" else { throw error }
                // Deny proxy takeover without sacrificing a healthy local core.
                applied.systemProxy = false
                LocalDiagnostics.record("proxy.takeover",.failed)
                warning = error.localizedDescription
                try network.apply(settings:applied)
            }
            proxyRecovery.remove(uid)
            if changed { try updates.finishSwitch() }
            dnsConflicts.remove(uid)
            if applied.systemProxy { lastHeartbeat[uid] = ProcessInfo.processInfo.systemUptime }
            appliedSettings[uid] = applied
            if applied.tun || applied.systemProxy { networkOwner = uid } else if networkOwner == uid { networkOwner = nil }
            var response = HelperResponse(success:true,message:warning,running:await core.running)
            response.exclusiveProxyActive = network.exclusive
            return response
            } catch {
                var preserveTakeover = false
                if let failure = error as? CoreApplyError,(failure.recovery == .unchanged || failure.recovery == .rolledBack),
                   request.action == "apply",!changed,!shuttingDown,
                   runners[uid] === core,appliedSettings[uid] != nil,await core.running {
                    // A rejected candidate did not replace the old network settings.
                    // Keep them only while their ownership is still confirmed.
                    do { try network.verifyOwnership(); preserveTakeover = true } catch {}
                }
                if !preserveTakeover { await core.stop(); try? await stop(uid:uid) }
                if changed { try? updates.cancelSwitch() }
                throw error
            }
        default: throw LumaError.message("不支持的服务操作")
        }
    }
    func stop(uid: uid_t) async throws {
        var failure: Error?
        let directory = userDirectory(uid)
        do {
            if networks[uid] == nil {
                try checkOwnership(directory)
                networks[uid] = try ManagedNetwork(journal:directory.appendingPathComponent("network-journal.plist"))
            }
            try restoreNetwork(uid)
        } catch { failure = error; pendingRestores.insert(uid); networkOwner = uid }
        // A restore failure must never leave privileged packet interception running.
        if let runner = runners[uid],!(await runner.stop()) { throw LumaError.message("授权内核尚未退出，网络设置已恢复，将继续清理进程") }
        if runners[uid] == nil {
            do {
                try checkOwnership(directory)
                let updates = try coreUpdates(directory)
                try await updates.recoverPendingSwitch(runtime:directory.appendingPathComponent("runtime"))
                try await CoreRunner.recoverAbandonedProcess(binary:updates.currentBinary(),home:directory.appendingPathComponent("runtime"))
            }
            catch { failure = failure ?? error; pendingRestores.insert(uid); networkOwner = uid }
        }
        sessions.removeValue(forKey:uid)
        lastHeartbeat.removeValue(forKey:uid)
        proxyRecovery.remove(uid)
        runners.removeValue(forKey:uid)
        appliedSettings.removeValue(forKey:uid)
        if let failure { throw failure }
        pendingRestores.remove(uid)
        if networkOwner == uid { networkOwner = nil }
    }
}
