import Foundation
import SQLite3
import LumaRouteCore

extension RuntimeStabilityCheck {
    @MainActor static func checkFirstComposition(root: URL, database: AppDatabase, secret: String, startup: Bool, resuming: Bool = false) async throws {
        let a = Profile(name:"A",isRemote:false), b = Profile(name:"B",isRemote:false)
        let content = "proxies: [{name: local, type: http, server: 127.0.0.1, port: 18771}]\nproxy-groups: [{name: pick, type: select, proxies: [local]}]\nrules: ['MATCH,pick']\n"
        var plan = SubscriptionComposition()
        plan.profileIDs = [a.id,b.id]
        var combined = Profile(name:"combined",isRemote:false)
        combined.composition = plan
        var state = database
        state.profiles = [a,b,combined]
        state.activeProfileID = combined.id
        state.settings.systemProxy = true
        state.settings.connectOnLaunch = true
        let disk = try LocalStore(root:root)
        try disk.commit(state,profiles:[a.id:content,b.id:content,combined.id:content])
        // An empty batch can be a read-only transaction even with BEGIN IMMEDIATE.
        // Force a DELETE of an obsolete cache row, independent of journal mode.
        var sqlite: OpaquePointer?
        guard sqlite3_open_v2(disk.databaseURL.path,&sqlite,SQLITE_OPEN_READWRITE,nil) == SQLITE_OK else {
            throw LumaError.message("fixture open")
        }
        let sql = "INSERT INTO profile_contents VALUES('\(combined.id.uuidString)','node-source/obsolete','stale')"
        let status = sqlite3_exec(sqlite,sql,nil,nil,nil)
        defer { sqlite3_close(sqlite) }
        func staleRowExists() throws -> Bool {
            var row: OpaquePointer?
            guard sqlite3_prepare_v2(sqlite,"SELECT 1 FROM profile_contents WHERE version='node-source/obsolete'",-1,&row,nil) == SQLITE_OK else {
                throw LumaError.message("fixture lookup")
            }
            defer { sqlite3_finalize(row) }
            switch sqlite3_step(row) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw LumaError.message("fixture read")
            }
        }
        guard status == SQLITE_OK else { throw LumaError.message("fixture cache seed") }
        try disk.secrets.write(secret,key:"controller-secret")
        setenv("LUMAROUTE_DATA_DIR",root.path,1)
        let app = AppStore()
        app.helper.networkSetup = .update
        await app.bootstrap()
        app.refreshTask?.cancel(); await app.refreshTask?.value
        app.store = try LocalStore(root:root,readOnly:true)
        app.helper.status = .enabled; app.helper.networkSetup = .ready; app.helper.running = false
        app.lifecycle.observedServiceState = app.helper.installationState
        if resuming {
            app.helper.exclusiveProxyActive = false
            app.network.lastRouteSnapshot = .init(satisfied:true,primaryInterface:"en0",gateways:[])
            app.recovery.schedule(.terminated,now:.distantPast)
            await app.recoverLocalCore()
        } else if startup {
            app.recovery.schedule(.startup,now:.distantPast)
            await app.recoverLocalCore()
        } else { await app.refreshInstalledService() }
        let retained = try staleRowExists()
        expect(retained,"failed commit retains original cache")
        expect(app.helper.requests.contains { $0.action == "start" && $0.settings?.systemProxy == true },
               "first composition reaches helper before cache write")
        expect(!app.coreReady && !app.helper.running && app.helper.calls.last == "stop",
               "first composition cache failure releases unconfirmed takeover")
        if resuming {
            expect(app.proxyRecovery == nil && app.recovery.reason == .terminated && app.database.settings.systemProxy,
                   "failed composition cache write does not publish lease retry before startup")
            app.store = disk
            app.helper.startGrantsProxy = true
            app.recovery.allowImmediateRetry()
            await app.recoverLocalCore()
            expect(app.coreReady && app.connected && app.helper.exclusiveProxyActive,
                   "composition restarts after transient cache failure with busy lease")
            await app.shutdown()
            return
        }
        expect(!app.lifecycle.pendingServiceRefresh && app.recovery.reason == .interrupted &&
               !app.database.settings.systemProxy,"first cache failure enters interrupted recovery")
        app.store = disk
        app.recovery.allowImmediateRetry()
        await app.recoverLocalCore()
        let committed = try disk.load()
        let stillPresent = try staleRowExists()
        expect(!stillPresent,"successful retry commits the pending cache deletion")
        expect(app.coreReady && app.helper.requests.last(where:{ $0.action == "start" })?.settings?.systemProxy == false &&
            !committed.settings.systemProxy,"composition retry keeps takeover disabled")
        await app.shutdown()
    }
    @MainActor static func checkDelayedApproval(root: URL, database: AppDatabase, secret: String) async throws {
        let store = try LocalStore(root:root)
        try store.save(database)
        try store.secrets.write(secret,key:"controller-secret")
        setenv("LUMAROUTE_DATA_DIR",root.path,1)
        let app = AppStore()
        app.helper.networkSetup = .update
        await app.bootstrap()
        app.refreshTask?.cancel(); await app.refreshTask?.value
        app.helper.networkSetup = .install
        app.helper.status = .requiresApproval
        app.setNetwork(systemProxy:true)
        await app.operation?.value
        expect(app.serviceInstalling && !app.busy,"pending approval allows other preferences")
        var latest = app.database.settings
        latest.connectOnLaunch.toggle()
        try await app.saveSettings(latest)
        app.helper.status = .enabled; app.helper.networkSetup = .ready; app.helper.running = false
        await app.refresh()
        let saved = try store.load()
        expect(app.coreReady && saved.settings.systemProxy && saved.settings.connectOnLaunch == latest.connectOnLaunch &&
            app.database.settings == saved.settings,"delayed approval preserves newer preference changes")
        await app.shutdown()
    }
    @MainActor static func checkApprovalExpiry(root: URL, database: AppDatabase, secret: String) async throws {
        for scenario in ["timeout","exhausted","restore"] {
            let path = root.appendingPathComponent(scenario)
            let store = try LocalStore(root:path)
            var original = database
            original.settings.allowLAN = true
            original.settings.lanPassword = "fixture-lan-only"
            try store.save(original)
            let backup = try store.backup(original)
            try store.secrets.write(secret,key:"controller-secret")
            setenv("LUMAROUTE_DATA_DIR",path.path,1)
            let app = AppStore()
            app.helper.networkSetup = .update
            await app.bootstrap()
            app.refreshTask?.cancel(); await app.refreshTask?.value
            app.helper.networkSetup = .install
            app.helper.status = .requiresApproval
            app.setNetwork(tun:true)
            await app.operation?.value
            expect(app.lifecycle.pendingTakeover != nil,"\(scenario): pending takeover captured")
            if scenario == "timeout" {
                app.lifecycle.serviceInstallationDeadline = .distantPast
                app.observeServiceInstallation()
            } else if scenario == "restore" {
                // The restored backup has LAN disabled and no LAN credentials.
                app.helper.status = .enabled; app.helper.networkSetup = .ready
                app.busy = true
                try await app.restoreBackup(backup)
                app.busy = false
            } else {
                app.helper.status = .enabled; app.helper.networkSetup = .ready
                app.helper.statusFailures = 3
                for _ in 0..<3 { await app.refreshInstalledService() }
            }
            expect(app.lifecycle.pendingTakeover == nil && !app.serviceInstalling,"\(scenario): stale intent discarded")
            app.helper.status = .enabled; app.helper.networkSetup = .ready
            await app.refreshInstalledService()
            let saved = try store.load()
            expect(app.coreReady && !saved.settings.tun && !app.database.settings.tun &&
                app.helper.requests.last(where:{ ["start","apply"].contains($0.action) })?.settings?.tun == false,
                   "\(scenario): late approval cannot reacquire takeover")
            if scenario == "restore" {
                expect(!saved.settings.allowLAN && saved.settings.lanPassword.isEmpty &&
                    !app.database.settings.allowLAN,"late approval does not restore LAN sharing or its password")
            }
            await app.shutdown()
        }
    }
    @MainActor static func checkFailedInitialization(root: URL) async throws {
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let database = root.appendingPathComponent("lumaroute.sqlite")
        let invalid = Data("not a database".utf8)
        try invalid.write(to:database)
        setenv("LUMAROUTE_DATA_DIR",root.path,1)
        let app = AppStore()
        await app.bootstrap()
        expect(!app.initialized && !app.busy && app.error != nil,"corrupt database fails initialization")
        do {
            _ = try app.initializedStore()
            expect(false,"composition preview unexpectedly obtained storage")
        } catch { expect(true,"composition preview rejects unavailable storage") }
        var ran = false
        app.perform { ran = true }
        await app.operation?.value
        expect(!ran && !app.busy,"failed initialization blocks ordinary mutations")
        for password in [nil,"fixture"] as [String?] {
            do { try await app.backup(to:root,password:password); expect(false,"unexpected export") }
            catch { expect(true,"uninitialized backup export throws safely") }
            do { try await app.restoreBackup(root,password:password); expect(false,"unexpected restore") }
            catch { expect(true,"uninitialized restore throws safely") }
        }
        let remaining = try Data(contentsOf:database)
        expect(remaining == invalid && app.helper.calls.isEmpty,"failed initialization preserves database and network")
        await app.shutdown()
    }
}
