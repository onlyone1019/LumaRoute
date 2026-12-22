import AppKit
import SwiftUI
import LumaRouteCore

extension ServiceCheckQA {
    @MainActor static func verifyScene(_ host:AppStore,_ root:URL,_ profile:Profile,_ source:String) async throws {
        // A fake helper receives settings. The existing loopback fixture supplies
        // controller reads so rollback can verify the original live endpoint.
        let app = AppStore()
        let folder = root.appendingPathComponent("scene")
        let storage = try LocalStore(root:folder)
        app.store = storage
        app.database = host.database
        app.secret = host.secret
        app.helper.status = .enabled
        app.helper.networkSetup = .ready
        let binary = await host.runner.binary
        app.coreUpdates = try CoreUpdates(root:folder.appendingPathComponent("cores"),bundled:binary)
        app.runner = CoreRunner(binary:binary,home:folder.appendingPathComponent("runtime"),secret:app.secret)
        try storage.commit(app.database,profiles:[profile.id:source])
        try await app.applyConfiguration(.init(source:source))
        let scene = NetworkScene(name:"Demo",interface:"en0",gateways:["gw"],profile:profile.id,proxy:true,tun:true)
        app.management.activate(scene,on:app)
        await app.operation?.value
        let saved = try storage.load()
        guard app.database.settings.tun,app.database.settings.systemProxy,saved.settings == app.database.settings,
              app.helper.requests.last(where:{ $0.action == "apply" })?.settings == saved.settings else {
            throw LumaError.message("scene settings did not reach both helper and storage")
        }
        app.store = try LocalStore(root:folder,readOnly:true)
        var other = scene
        other.proxy = false
        other.tun = false
        app.management.activate(other,on:app)
        await app.operation?.value
        guard app.database.settings == saved.settings,app.error != nil,
              app.helper.requests.last(where:{ $0.action == "apply" })?.settings == saved.settings else {
            throw LumaError.message("scene rollback failed")
        }
        await app.shutdown()
    }

    @MainActor static func verifySession(_ store:AppStore,_ profile:Profile) async throws {
        let model = store.management
        let rule = CustomRule(type:"DOMAIN",payload:"chatgpt.com",target:"JP-2")
        let route = SessionRoute(profile:profile.id,rule:rule,until:Date().addingTimeInterval(90))
        try await model.install(route,on:store)
        let live = try await store.api.rules()
        guard live.first?.payload == rule.payload,live.first?.proxy == rule.target,
              model.rules(for:UUID()).isEmpty,store.currentCustomRules.isEmpty else {
            throw LumaError.message("temporary rule missing or crossed profile boundary")
        }
        try await store.applyRoutingConfiguration()
        let again = try await store.api.rules()
        guard again.filter({ $0.payload == rule.payload }).count == 1 else { throw LumaError.message("duplicate overlay") }
        model.overrides[0].until = .distantPast
        model.checkExpiration(store)
        for _ in 0..<300 where store.busy { try await Task.sleep(for:.milliseconds(10)) }
        let after = try await store.api.rules()
        let database = try store.store.load()
        guard model.overrides.isEmpty,after.first?.proxy == "Explicit",database.customRules.isEmpty else {
            throw LumaError.message("expired route remained active")
        }
        var smart = SessionRoute(profile:profile.id,rule:rule,service:.chatgpt,
            candidates:[ProbeTarget("JP-2"),ProbeTarget("JP-1")],
            selection:StableExit("JP-2",now:.distantPast))
        smart.next = .distantPast
        try await model.install(smart,on:store)
        for round in 1...3 {
            model.overrides[0].next = .distantPast
            model.scheduleProbe(store) { service,target,_ in
                target.name == "JP-2" ? ProbeResult(service.classify(http:503,body:"")) :
                    ProbeResult(service.classify(http:200,body:"<html>ChatGPT"))
            }
            await model.probeTask?.value
            await store.operation?.value
            let rules = try await store.api.rules()
            guard rules.first?.proxy == (round == 3 ? "JP-1" : "JP-2") else {
                throw LumaError.message("unexpected service exit on round \(round)")
            }
        }
        try await model.replace([],on:store)
        let scene = NetworkScene(name:"fixture",interface:"en0",gateways:["gw"],profile:profile.id,proxy:false,tun:false)
        precondition(scene.matches(.init(satisfied:true,primaryInterface:"en0",gateways:["gw"])))
        precondition(!scene.matches(.init(satisfied:true,primaryInterface:"en0",gateways:["other"])))
    }

    @MainActor static func inspectManagement(_ store:AppStore,_ root:URL) async throws {
        let model = store.management
        let previous = store.page
        let language = L10n.overrideLanguage
        defer { store.page = previous; L10n.overrideLanguage = language }
        L10n.overrideLanguage = "zh-Hans"
        let content: [(String,AnyView)] = [
            ("statistics",AnyView(StatisticsPage(model:model))),
            ("scenes",AnyView(ScenesPage(model:model))),
            ("quality",AnyView(QualityPage(model:model,nodes:Array(store.proxies.values.prefix(10))))),
            ("smart",AnyView(SmartSheet(checks:store.serviceChecks,model:model))),
            ("analysis",AnyView(AnalysisSheet(model:model,draft:[CustomRule(payload:"example.org")]))),
            ("events",AnyView(TimelineSheet(model:model)))
        ]
        for (name,page) in content {
            let window = NSWindow(contentRect:NSRect(x:0,y:0,width:680,height:590),styleMask:[.titled],backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(rootView:page.environmentObject(store).background(Color(nsColor:.windowBackgroundColor)))
            view.sizingOptions = []
            window.contentView = view
            window.orderBack(nil)
            try await Task.sleep(for:.milliseconds(100))
            view.layoutSubtreeIfNeeded()
            try snapshot(view,root.deletingLastPathComponent(),name)
            window.close()
        }
        for (page,name) in [(AppPage.statistics,"dashboard"),(.rules,"rules"),(.logs,"logs"),(.proxies,"proxies"),(.scenes,"network"),(.settings,"general")] {
            store.page = page
            try await capture(store,root,name,"en",true)
        }
    }
}
