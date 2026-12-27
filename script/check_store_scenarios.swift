#if MENU_SOAK
import AppKit
#endif
#if DESKTOP_LAUNCH
import SwiftUI

extension HelperClient {
    var supportsPrivilegedService: Bool { false }
}
#endif
import Foundation
import SQLite3
import LumaRouteCore

@main struct StoreScenarios {
    static func profile(_ label: String) -> String {
        """
        proxies:
          - {name: node-\(label), type: socks5, server: 127.0.0.1, port: 1}
        proxy-groups:
          - {name: group-\(label), type: select, proxies: [node-\(label), DIRECT]}
        rules:
          - MATCH,group-\(label)
        """
    }

    static func acquireWriteLock(_ root: URL) throws -> OpaquePointer {
        var db: OpaquePointer?
        guard sqlite3_open_v2(root.appendingPathComponent("lumaroute.sqlite").path,&db,SQLITE_OPEN_READWRITE,nil) == SQLITE_OK,
              let db else {
            sqlite3_close(db)
            throw LumaError.message("could not open the rollback fixture database")
        }
        // Reserve the writer before activation. The app must still be able to read the profile and rollback snapshot.
        guard sqlite3_exec(db,"BEGIN IMMEDIATE",nil,nil,nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw LumaError.message("could not acquire the rollback fixture write lock")
        }
        return db
    }

    static func releaseWriteLock(_ db: OpaquePointer) throws {
        guard sqlite3_exec(db,"ROLLBACK",nil,nil,nil) == SQLITE_OK else {
            throw LumaError.message("could not release the rollback fixture write lock")
        }
    }

    #if TRANSACTION_CHECKS
    @MainActor static func waitForCommit(_ app: AppStore, pending: Bool, fault: String) async throws {
        for _ in 0..<750 {
            if app.coordinator.awaitingCommit == pending { return }
            try await Task.sleep(for:.milliseconds(20))
        }
        throw LumaError.message("\(fault): timed out waiting for the commit to \(pending ? "start" : "finish")")
    }
    #endif

    @MainActor static func measure(_ app:AppStore) throws -> [String:Double] {
        var samples = [String:Double]()
        for count in [1000,3000,5000] {
            let nodes:[[String:Any]] = (0..<count).map { ["name":"node-\($0)","type":"Shadowsocks"] }
            let groups:[[String:Any]] = (0..<count/10).map { ["name":"group-\($0)","type":"Selector","all":["node-1"]] }
            let json = try JSONSerialization.data(withJSONObject:nodes+groups)
            let list = try JSONDecoder().decode([ProxyNode].self,from:json)
            app.proxies = Dictionary(uniqueKeysWithValues:list.map { ($0.name,$0) })
            app.groupOrder = groups.compactMap { $0["name"] as? String }
            let start = Date()
            for _ in 0..<10 {
                precondition(app.groups.count == groups.count)
                precondition(!app.proxies.values.filter { $0.name.localizedCaseInsensitiveContains("node-1") }.sorted { $0.name < $1.name }.isEmpty)
            }
            samples["nodes-\(count)"] = -start.timeIntervalSinceNow*100
        }
        for count in [500,2000,5000] {
            let rows:[[String:Any]] = (0..<count).map { ["id":"id-\($0)","metadata":["host":"\($0).example.test","network":"tcp","destinationPort":"443"],"upload":1,"download":2,"chains":["group"]] }
            let json = try JSONSerialization.data(withJSONObject:rows)
            let start = Date()
            for _ in 0..<5 { app.connections = try JSONDecoder().decode([LiveConnection].self,from:json) }
            samples["connections-\(count)"] = -start.timeIntervalSinceNow*200
        }
        return samples
    }

    @MainActor static func main() async throws {
        setbuf(stdout,nil)
        let args = CommandLine.arguments
        let base = URL(fileURLWithPath:args[1])
        setenv("LUMAROUTE_CORE",args[2],1)
        for fault in args[5] == "rollback" ? ["readonly","short","long","corrupt","restore","choices","delete","interrupted"] : [args[5]] {
            let root = args[5] == "rollback" ? base.appendingPathComponent(fault) : base
            setenv("LUMAROUTE_DATA_DIR",root.path,1)
            let a = Profile(name:"A",isRemote:false), b = Profile(name:"B",isRemote:false)
            let disk = try LocalStore(root:root)
            var db = AppDatabase()
            db.settings.controllerPort = Int(args[3])!; db.settings.mixedPort = Int(args[4])!
            db.profiles = [a,b]; db.activeProfileID = a.id
            var source = profile("A")
            if fault == "choices" {
                source = source.replacingOccurrences(of:"rules:",with:"  - {name: auto, type: url-test, url: 'http://127.0.0.1:1', interval: 3600, proxies: [node-A, DIRECT]}\nrules:")
            }
            try disk.commit(db,profiles:[a.id:source,b.id:profile("B")])
            let start = Date()
            let app = AppStore()
            #if DESKTOP_LAUNCH
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            let host = NSHostingView(rootView:RootView().environmentObject(app))
            let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1280,height:850),
                                  styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
            window.contentView = host
            let status = StatusMenuController(store:app) {}
            defer { withExtendedLifetime((window,status)) {} }
            #endif
            await app.bootstrap()
            let ms = -start.timeIntervalSinceNow*1000
            do {
                guard app.coreReady,try await app.api.proxies()["node-A"] != nil else { throw LumaError.message(app.error ?? "bootstrap") }
                if fault == "desktop" {
                    #if DESKTOP_LAUNCH
                    await Task.yield()
                    host.layoutSubtreeIfNeeded()
                    guard let rep = host.bitmapImageRepForCachingDisplay(in:host.bounds) else {
                        throw LumaError.message("No initial frame")
                    }
                    host.cacheDisplay(in:host.bounds,to:rep)
                    let elapsed = (Date().timeIntervalSince1970 - Double(args[7])!) * 1000
                    print(String(decoding:try JSONEncoder().encode(["desktop":elapsed,"bootstrap":ms]),as:UTF8.self))
                    #endif
                } else if fault == "soak" {
                    #if MENU_SOAK
                    _ = NSApplication.shared
                    NSApp.setActivationPolicy(.prohibited)
                    let menu = StatusMenuController(store:app) {}
                    defer { withExtendedLifetime(menu) {} }
                    #endif
                    let duration = Double(args[6])!
                    let origin = ProcessInfo.processInfo.systemUptime
                    func uptime() -> Double { ProcessInfo.processInfo.systemUptime - origin }
                    while uptime() < duration {
                        guard app.coreReady,try await app.api.proxies()["node-A"] != nil else { throw LumaError.message("lost A") }
                        if uptime() > 3600 { app.appendLog(source:"probe",message:"loopback heartbeat") }
                        try await Task.sleep(for:.seconds(10))
                    }
                    print("PASS soak",uptime())
                } else {
                    app.refreshTask?.cancel(); await app.refreshTask?.value
                    if fault == "bench" {
                        var values = try measure(app)
                        values["bootstrap"] = ms
                        print(String(decoding:try JSONEncoder().encode(values),as:UTF8.self))
                    } else if fault == "restore" {
                        #if TRANSACTION_CHECKS
                        let plain = try await disk.backupAsync(db)
                        let encrypted = try await disk.exportEncrypted(db,to:root,password:"fixture")
                        app.busy = true
                        try await app.activate(b)
                        for backup in [plain,encrypted] {
                            if backup == encrypted {
                                do {
                                    _ = try await app.restoreBackup(backup,password:"wrong")
                                    throw CancellationError()
                                } catch is CancellationError { throw CancellationError() }
                                catch {
                                    guard try disk.load().activeProfileID == b.id,app.activeProfile == b,
                                          try await app.api.proxies()["node-B"] != nil else { throw error }
                                }
                            }
                            _ = try await app.restoreBackup(backup,password:backup == encrypted ? "fixture":nil)
                            guard try disk.load().activeProfileID == a.id,app.activeProfile == a,
                                  try await app.api.proxies()["node-A"] != nil else { throw LumaError.message("restore") }
                            try await app.activate(b)
                        }
                        app.busy = false
                        print("PASS ordinary/encrypted restore and wrong password preserve state")
                        #endif
                    } else if fault == "choices" {
                        #if TRANSACTION_CHECKS
                        app.store = try LocalStore(root:root,readOnly:true)
                        app.select(group:"group-A",node:"DIRECT")
                        await app.operation?.value
                        guard app.error != nil,app.coreReady,try await app.api.proxies()["group-A"]?.now == "node-A" else {
                            throw LumaError.message("failed choice rollback")
                        }
                        try await app.api.select(group:"auto",node:"DIRECT")
                        app.error = nil
                        app.resumeAuto(group:"auto")
                        await app.operation?.value
                        guard app.error != nil,app.coreReady,try await app.api.proxies()["auto"]?.fixed == "DIRECT" else {
                            throw LumaError.message("failed fixed choice rollback")
                        }
                        app.error = nil
                        app.setMode(.direct)
                        await app.operation?.value
                        let data = try await app.api.data(["configs"])
                        let config = try JSONSerialization.jsonObject(with:data) as? [String:Any]
                        guard app.error != nil,app.coreReady,app.database.settings.mode == db.settings.mode,
                              config?["mode"] as? String == db.settings.mode.rawValue else { throw LumaError.message("failed mode rollback") }
                        print("PASS choice, fixed choice and mode rollback")
                        app.store = disk
                        try await app.preferences.changeChoice(app,group:"group-A",node:"DIRECT")
                        _ = await app.coordinator.unknown(app,original:LumaError.message("transport"),rollback:LumaError.message("late"))
                        app.recovery.allowImmediateRetry()
                        await app.recoverLocalCore()
                        guard app.coreReady,try disk.load().savedChoices["group-A"] == "DIRECT",
                              try await app.api.proxies()["group-A"]?.now == "DIRECT" else {
                            throw LumaError.message("stale selection after recovery")
                        }
                        print("PASS interrupted recovery replays most recently committed choice")
                        #endif
                    } else {
                        let locked = ["short","long","interrupted"].contains(fault)
                        let writer = try locked ? acquireWriteLock(root) : nil
                        defer { if let writer { sqlite3_close(writer) } }
                        if !locked {
                            if fault == "corrupt" { try disk.saveProfile("invalid: [",id:a.id) }
                            app.store = try LocalStore(root:root,readOnly:true)
                        }
                        app.busy = true
                        var failed = false
                        let witness = Task { @MainActor in
                            #if TRANSACTION_CHECKS
                            guard let writer else { return }
                            try await waitForCommit(app,pending:true,fault:fault)
                            guard app.phase == .applying, app.activeProfile == a, app.groupOrder == ["group-A"],
                                  try await app.api.proxies()["node-B"] != nil else {
                                throw LumaError.message("\(fault): candidate must be live without publishing before commit")
                            }
                            if fault == "interrupted" { _ = await app.runner.stop() }
                            if fault == "short" {
                                // Release as soon as the commit fails and compensation starts.
                                try await waitForCommit(app,pending:false,fault:fault)
                                try releaseWriteLock(writer)
                            }
                            #endif
                        }
                        do {
                            if fault == "delete" { try await app.deleteProfile(a) }
                            else { try await app.activate(b) }
                        }
                        catch { failed = true; print(fault,error.localizedDescription) }
                        try await witness.value
                        if let writer {
                            #if TRANSACTION_CHECKS
                            if fault != "short" { try releaseWriteLock(writer) }
                            #else
                            try releaseWriteLock(writer)
                            #endif
                        }
                        app.busy = false
                        for _ in 0..<3 { await app.refresh() }
                        guard failed else { throw LumaError.message("\(fault): expected a database commit failure") }
                        let live = try await app.api.proxies()
                        guard app.activeProfile == a,try disk.load().activeProfileID == a.id,
                              live["node-A"] != nil,live["node-B"] == nil,app.coreReady,
                              app.groupOrder == ["group-A"] else { throw LumaError.message("runtime mismatch in "+fault) }
                        print("PASS",fault)
                    }
                }
            } catch { await app.shutdown(); throw error }
            await app.shutdown()
        }
    }
}
