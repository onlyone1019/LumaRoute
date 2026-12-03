import Foundation
import LumaRouteCore

@main struct RoutingSaveStoreCheck {
    @MainActor static func main() async throws {
        let root=URL(fileURLWithPath:CommandLine.arguments[1]),binary=URL(fileURLWithPath:CommandLine.arguments[2])
        let app=AppStore();app.store=try LocalStore(root:root)
        app.database.settings.mixedPort=19962;app.database.settings.controllerPort=19963
        let a=Profile(name:"A",isRemote:false),b=Profile(name:"B",isRemote:false)
        let sourceA="proxies: [{name: node, type: http, server: 127.0.0.1, port: 18771}]\nproxy-groups: [{name: group, type: select, proxies: [node]}]\nrules: ['MATCH,group']"
        let sourceB=sourceA.replacingOccurrences(of:"18771",with:"18773")
        var plan=SubscriptionComposition();plan.profileIDs=[a.id,b.id]
        var combo=Profile(name:"组合",isRemote:false);combo.composition=plan
        app.database.profiles=[a,b,combo];app.database.activeProfileID=combo.id
        let source=try CompositionComposer.compose(plan,profiles:app.database.profiles,contents:[a.id:sourceA,b.id:sourceB],settings:app.database.settings)
        try app.store.commit(app.database,profiles:[a.id:sourceA,b.id:sourceB,combo.id:source])
        app.runner=CoreRunner(binary:binary,home:root.appendingPathComponent("runtime"),secret:app.secret)
        // Exercise the real full applyConfiguration path first (including embedded default-selected).
        try await app.applyConfiguration(source:source,profileID:combo.id,configuration:app.database,persistNodeSources:false)
        let api=MihomoAPI(port:app.database.settings.controllerPort,secret:app.secret)
        // Pin default main outlet to B (osaka) so rules pointing to A (tokyo) are unambiguously verified.
        try await api.select(group:SubscriptionComposition.mainGroup,node:"[B] node")
        let initialPID=try CompositionRouteProbe.mihomoPID(root.appendingPathComponent("runtime"))
        let traffic=app.trafficTask!,logs=app.logTask!
        defer { traffic.cancel();logs.cancel() }
        let ruleA=CustomRule(type:"DOMAIN",payload:"other.test",target:"[A] node")
        let ruleDirect=CustomRule(type:"DOMAIN",payload:"other.test",target:"DIRECT")
        do {
            let initialRoute = try await CompositionRouteProbe.route(19962)
            precondition(initialRoute == "osaka")
            let began=Date();try await app.applyRules([ruleA])
            let ms=Date().timeIntervalSince(began)*1000
            precondition(ms < 800)
            let probe1 = try await CompositionRouteProbe.route(19962)
            precondition(probe1 == "tokyo")
            let liveRules1 = try await api.rules()
            precondition(liveRules1.first?.payload == "other.test" && liveRules1.first?.proxy == "[A] node")
            let now1 = (try await api.proxies())[SubscriptionComposition.mainGroup]?.now
            precondition(now1 == "[B] node")
            let pid1 = try CompositionRouteProbe.mihomoPID(root.appendingPathComponent("runtime"))
            precondition(pid1 == initialPID)
            let reopened=try LocalStore(root:root).load()
            precondition(reopened.profiles.first{$0.id==combo.id}?.composition?.customRules == [ruleA])
            precondition(!traffic.isCancelled && !logs.isCancelled)
            print("PASS actual AppStore saves composition rules in \(Int(ms)) ms preserving PID, selection and streams")
            let invalid=CustomRule(type:"DOMAIN",payload:"other.test",target:"missing")
            do { try await app.applyRules([invalid]);fatalError("invalid target accepted") } catch {}
            let probe2 = try await CompositionRouteProbe.route(19962)
            precondition(probe2 == "tokyo")
            precondition(app.currentCustomRules == [ruleA])
            print("PASS invalid candidate preserves metadata and active routing")
            app.store=try LocalStore(root:root,readOnly:true)
            do { try await app.applyRules([ruleDirect]);fatalError("read-only save accepted") } catch {}
            let liveRulesAfter = try await api.rules()
            precondition(liveRulesAfter.first?.payload == "other.test" && liveRulesAfter.first?.proxy == "[A] node")
            let probe3 = try await CompositionRouteProbe.route(19962)
            precondition(probe3 == "tokyo")
            let nowAfter = (try await api.proxies())[SubscriptionComposition.mainGroup]?.now
            precondition(nowAfter == "[B] node")
            let pidAfter = try CompositionRouteProbe.mihomoPID(root.appendingPathComponent("runtime"))
            precondition(pidAfter == initialPID)
            precondition(app.currentCustomRules == [ruleA])
            print("PASS SQLite save failure rolls back kernel rules, live traffic and selection through fast path")
            precondition(!traffic.isCancelled && !logs.isCancelled)
            print("PASS successful and failed rule saves preserve existing stream tasks")
            await app.runner.stop()
        } catch { await app.runner.stop();throw error }
    }
}

enum CompositionRouteProbe {
 private struct Lease: Decodable { let pid: Int }
 static func mihomoPID(_ runtime: URL) throws -> Int {
    let data = try Data(contentsOf:runtime.appendingPathComponent("core-process.json"))
    return try JSONDecoder().decode(Lease.self,from:data).pid
 }
 static func route(_ port: Int) async throws -> String {
    try await Task.detached {
        let p=Process(),output=Pipe();p.executableURL=URL(fileURLWithPath:"/usr/bin/curl")
        p.arguments=["--disable","--silent","--fail","--noproxy","","--proxy","http://127.0.0.1:\(port)","--max-time","5","http://other.test/route"]
        p.standardOutput=output;p.standardError=FileHandle.nullDevice;try p.run()
        let data=output.fileHandleForReading.readDataToEndOfFile();p.waitUntilExit()
        guard p.terminationStatus==0,let json=try JSONSerialization.jsonObject(with:data) as? [String:Any],let route=json["route"] as? String else { throw LumaError.message("route failed") }
        return route
    }.value
 }
}
