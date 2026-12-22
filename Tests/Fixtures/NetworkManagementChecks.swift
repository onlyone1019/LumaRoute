import AppKit
import SwiftUI
import LumaRouteCore

extension ServiceCheckQA {
    @MainActor static func verifyIdleHistory(_ app:AppStore) async throws {
        let model = app.management
        await model.start(app)
        let now = Date()
        let today = Calendar.current.startOfDay(for:now)
        let oldDay = Calendar.current.date(byAdding:.day,value:-29,to:today)!
        model.records.days = [UsageDay(today),UsageDay(oldDay)]
        model.records.samples = ["node":[QualitySample(15,date:now.addingTimeInterval(-6*86400)),QualitySample(30,date:now)]]
        await model.flush(now:now)
        let db = NetworkHistory(root:app.store.root)
        let initial = try await db.load(NetworkRecords.self,key:"records")
        guard initial?.days.count == 2,initial?.samples["node"]?.count == 2 else {
            throw LumaError.message("History was pruned before expiry")
        }
        await model.flush(now:now.addingTimeInterval(2*86400))
        let pruned = try await db.load(NetworkRecords.self,key:"records")
        guard pruned?.days == [UsageDay(today)],pruned?.samples["node"]?.map(\.delay) == [30] else {
            throw LumaError.message("Idle history persisted past expiry")
        }
        app.busy = true
        await app.resumeAfterNetworkChange()
        guard !model.records.events.contains(where:{ $0.kind == .wake }) else {
            throw LumaError.message("Ordinary path change reported a wake")
        }
        app.network.sleeping = true
        await app.resumeAfterNetworkChange()
        await app.resumeAfterNetworkChange()
        app.network.pendingPostBusyNetworkResume = false
        app.busy = false
        guard model.records.events.filter({ $0.kind == .wake }).count == 1 else {
            throw LumaError.message("Wake event missing or duplicated")
        }
    }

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
        try await verifyIdleHistory(app)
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
        store.coreUpdates = try CoreUpdates(root:store.store.root.appendingPathComponent("cores"),bundled:await store.runner.binary)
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
            candidates:[ProbeTarget("JP-2"),ProbeTarget("Removed"),ProbeTarget("JP-1")],
            selection:StableExit("JP-2",now:.distantPast))
        smart.next = .distantPast
        try await model.install(smart,on:store)
        for round in 1...5 {
            let backupReady = round >= 4
            if round == 4 {
                store.helperActive = true
                store.helper.routingFailures = 1
            }
            model.overrides[0].next = .distantPast
            model.scheduleProbe(store) { service,target,_ in
                if round == 2 { return ProbeResult(service.classify(http:403,body:"not available in your region")) }
                return target.name == "JP-2" || !backupReady ? ProbeResult(service.classify(http:503,body:"")) :
                    ProbeResult(service.classify(http:200,body:"<html>ChatGPT"))
            }
            await model.probeTask?.value
            await store.operation?.value
            if round == 4 {
                store.helperActive = false
                guard store.helper.routingFailures == 0,store.error != nil,
                      model.overrides.first?.selection?.failures == 4 else {
                    throw LumaError.message("Rejected switch lost the primary failure count")
                }
                store.error = nil
            }
            let rules = try await store.api.rules()
            guard rules.first?.proxy == (round == 5 ? "JP-1" : "JP-2") else {
                throw LumaError.message("unexpected service exit on round \(round)")
            }
        }
        guard model.records.events.first?.text.hasSuffix(L10n.f("nm.failoverReason","5",ServiceCheck.Status.network.title)) == true else {
            throw LumaError.message("Wrong failure count after unavailable backups")
        }
        try await verifyEndConfirmation(store)
        let scene = NetworkScene(name:"fixture",interface:"en0",gateways:["gw"],profile:profile.id,proxy:false,tun:false)
        precondition(scene.matches(.init(satisfied:true,primaryInterface:"en0",gateways:["gw"])))
        precondition(!scene.matches(.init(satisfied:true,primaryInterface:"en0",gateways:["other"])))
    }

    @MainActor static func verifyEndConfirmation(_ store:AppStore) async throws {
        let model = store.management
        func findButton(_ view:NSView,_ title:String) -> NSButton? {
            if let button = view as? NSButton,button.title == title { return button }
            for child in view.subviews {
                if let hit = findButton(child,title) { return hit }
            }
            return nil
        }
        for cancel in [true,false] {
            // Start in the state immediately after pressing the row's trash button.
            let window = NSWindow(contentRect:NSRect(x:0,y:0,width:600,height:340),styleMask:[.titled],backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = NSHostingView(rootView:SessionList(model:model,ending:model.overrides.first).environmentObject(store))
            window.orderBack(nil)
            for _ in 0..<100 where window.attachedSheet == nil { try await Task.sleep(for:.milliseconds(25)) }
            try await Task.sleep(for:.milliseconds(300))
            guard let alert = window.attachedSheet?.contentView,model.overrides.count == 1 else {
                throw LumaError.message("Missing session route confirmation")
            }
            let action = L10n.t(cancel ? "action.cancel" : "nm.end")
            guard let button = findButton(alert,action) else {
                throw LumaError.message("Missing session route confirmation action "+action)
            }
            if cancel { try snapshot(alert,store.store.root.deletingLastPathComponent(),"end-confirm") }
            button.performClick(nil)
            for _ in 0..<100 where window.attachedSheet != nil { try await Task.sleep(for:.milliseconds(25)) }
            await store.operation?.value
            let rules = try await store.api.rules()
            guard window.attachedSheet == nil,model.overrides.count == (cancel ? 1 : 0),rules.first?.proxy == (cancel ? "JP-1" : "Explicit") else {
                throw LumaError.message("Session confirmation changed the wrong rules")
            }
        }
    }

    @MainActor static func inspectManagement(_ store:AppStore,_ root:URL) async throws {
        let model = store.management
        let previous = store.page
        let language = L10n.overrideLanguage
        defer { store.page = previous; L10n.overrideLanguage = language }
        L10n.overrideLanguage = "zh-Hans"
        let prefs = model.preferences, records = model.records, overlays = model.overrides
        let route = model.currentRoute, owner = model.app, setup = store.serviceSetup
        defer {
            model.preferences = prefs
            model.records = records
            model.overrides = overlays
            model.currentRoute = route
            model.app = owner
            store.serviceSetup = setup
        }
        model.app = store
        store.serviceSetup = .ready
        store.notice = nil
        model.preferences.collect = true
        model.preferences.budgetGB = 20
        let id = store.database.activeProfileID!
        let gateways = ["192.168.1.1:0","fe80::1%en0%en0.0"]
        precondition(gateways.map(SceneNetworkLabel.address) == ["192.168.1.1","fe80::1"])
        precondition(SceneNetworkLabel.address("[fe80::2%en0]:0") == "fe80::2")
        precondition(SceneNetworkLabel.address("2001:db8::1:0") == "2001:db8::1:0")
        model.currentRoute = .init(satisfied:true,primaryInterface:"en0",primaryKind:.wifi,gateways:gateways)
        model.preferences.scenes = [
            NetworkScene(name:"家庭网络 · MacBook Pro",interface:"en0",gateways:gateways,profile:id,
                         proxy:store.database.settings.systemProxy,tun:store.database.settings.tun,automatic:true),
            NetworkScene(name:"公司网络 · 办公室有线网络",interface:"en7",gateways:["10.10.0.1"],profile:id,proxy:false,tun:true)
        ]
        for i in 0..<7 {
            var day = UsageDay(Calendar.current.date(byAdding:.day,value:-i,to:Date())!)
            day.upload = 284000000
            day.download = Int64([8,3,4,1,7,2,6][i]) * 1000000000
            day.ranking = ["app":["Safari":day.download/2,"Claude":day.download/4,"Codex":day.download/6]]
            model.records.days.append(day)
        }
        let nodes = store.proxies.values.filter { $0.name.hasPrefix("JP-") }.sorted { $0.name < $1.name }.prefix(10)
        for (i,node) in nodes.enumerated() {
            model.records.samples[model.key(node.name)] = [QualitySample(30+i),QualitySample(38+i*3),QualitySample(i%2 == 0 ? 0:50)]
            if i == 0 { model.preferences.notes[model.key(node.name)] = NodeNote(favorite:true,tags:"AI  日本",note:"稳定出口") }
        }
        let example = CustomRule(type:"DOMAIN",payload:"chatgpt.com",target:"JP-1")
        model.overrides = [SessionRoute(profile:id,rule:example,until:Date().addingTimeInterval(3600))]
        for language in ["zh-Hant","zh-Hans"] {
            L10n.overrideLanguage = language
            precondition(AppPage.allCases.allSatisfy { $0.title.count == 2 })
        }
        let previousSetup = store.helper.networkSetup
        store.helper.networkSetup = .ready
        store.serviceSetup = .ready
        store.page = .statistics
        try await capture(store,root,"stats-wide","zh-Hans",false)
        let savedDays = model.records.days
        model.records.days = Array(savedDays.prefix(1))
        model.preferences.budgetGB = 0
        try await capture(store,root,"stats-first-wide","zh-Hans",false,contentSize:NSSize(width:1286,height:819))
        model.records.days = savedDays
        model.preferences.budgetGB = 20
        store.page = .scenes
        try await Task.sleep(for:.milliseconds(200))
        try await capture(store,root,"scenes-wide","zh-Hans",false)
        let savedScenes = model.preferences.scenes
        model.preferences.scenes = []
        let previousProxy = store.database.settings.systemProxy
        store.database.settings.systemProxy = true
        try await capture(store,root,"scenes-first-wide","zh-Hans",false,contentSize:NSSize(width:1286,height:819))
        store.database.settings.systemProxy = previousProxy
        store.serviceSetup = previousSetup
        store.helper.networkSetup = previousSetup
        try await capture(store,root,"scenes-first-compact","en",true)
        model.preferences.scenes = savedScenes
        L10n.overrideLanguage = "zh-Hans"
        let empty = NetworkManager()
        let unsampled = ServiceCheckManager()
        let content: [(String,AnyView)] = [
            ("stats-empty",AnyView(StatisticsPage(model:empty))),
            ("scenes-empty",AnyView(ScenesPage(model:empty))),
            ("events-empty",AnyView(TimelineSheet(model:empty))),
            ("smart-empty",AnyView(SmartSheet(checks:unsampled,model:empty))),
            ("quality-empty",AnyView(QualityPage(model:empty,nodes:[]))),
            ("notes",AnyView(NodeNoteEditor(name:"JP-1",note:NodeNote(favorite:true,tags:"AI",note:"稳定出口")) { _ in })),
            ("scene-editor",AnyView(SceneEditor(model:model,scene:model.preferences.scenes[0]))),
            ("app-route",AnyView(RoutingRuleSheet(rule:CustomRule(type:"PROCESS-NAME",payload:"Codex",target:"Explicit"),profileID:id,duration:60))),
            ("monthly",AnyView(UsageTrend(days:model.records.days,count:30,budgetGB:5))),
            ("temporary",AnyView(RoutingRuleSheet(rule:CustomRule(type:"DOMAIN",payload:"chatgpt.com",target:"Explicit"),profileID:id))),
            ("scenes",AnyView(ScenesPage(model:model))),
            ("quality",AnyView(QualityPage(model:model,nodes:Array(nodes)))),
            ("smart",AnyView(SmartSheet(checks:store.serviceChecks,model:model))),
            ("analysis",AnyView(AnalysisSheet(model:model,draft:[CustomRule(payload:"example.org"),CustomRule(payload:"api.example.org")]))),
            ("events",AnyView(TimelineSheet(model:model)))
        ]
        for dark in [false,true] {
          L10n.overrideLanguage = dark ? "en" : "zh-Hans"
          NSApp.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
          for (name,page) in content {
            let window = NSWindow(contentRect:NSRect(x:0,y:0,width:680,height:590),styleMask:[.titled],backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(rootView:page.environmentObject(store).controlSize(.large).background(Color(nsColor:.windowBackgroundColor)))
            view.sizingOptions = []
            window.contentView = view
            window.orderBack(nil)
            try await Task.sleep(for:.milliseconds(100))
            view.layoutSubtreeIfNeeded()
            try snapshot(view,root.deletingLastPathComponent(),name+(dark ? "-dark" : ""))
            window.close()
          }
        }
        #if MANAGEMENT_UI_CHECK
        var opened = false
        let controller = StatusMenuController(store:store,openMainWindow:{ opened = true })
        defer { controller.testDispose() }
        let menu = controller.testMenu()
        guard let index = menu.items.firstIndex(where:{ $0.title.hasPrefix(L10n.t("nm.session")) }) else {
            throw LumaError.message("Missing session menu item")
        }
        menu.performActionForItem(at:index)
        guard opened,store.page == .rules,store.showingSessionRoutes else {
            throw LumaError.message("Session shortcut did not request the rules sheet")
        }
        try await capture(store,root,"session-entry","en",true)
        store.showingSessionRoutes = false
        #endif
        for (page,name) in [(AppPage.statistics,"dashboard"),(.rules,"rules"),(.logs,"logs"),(.proxies,"proxies"),(.scenes,"network"),(.settings,"general")] {
            store.page = page
            try await capture(store,root,name,"en",true)
        }
    }
}
