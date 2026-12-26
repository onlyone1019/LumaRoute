import AppKit
import SwiftUI
import LumaRouteCore

extension ServiceCheckQA {
    private static func verifyDailyAlerts() throws {
        var pacific = Calendar(identifier:.gregorian)
        pacific.timeZone = TimeZone(identifier:"America/Los_Angeles")!
        var shanghai = pacific
        shanghai.timeZone = TimeZone(identifier:"Asia/Shanghai")!
        let date = DateComponents(year:2026,month:12,day:22)
        let original = shanghai.date(from:date)!
        let today = pacific.date(from:date)!
        // The old format contained a midnight timestamp without its UTC offset.
        let json = """
        {"date":\(original.timeIntervalSinceReferenceDate),"upload":0,"download":1200000000,"ranking":{}}
        """
        let legacy = try JSONDecoder().decode(UsageDay.self,from:Data(json.utf8))
        var local = UsageDay(today,calendar:pacific)
        local.upload = 800_000_000
        var records = NetworkRecords()
        records.days = [local,legacy]
        records.warned = original
        records.migrateHistory(calendar:pacific)
        guard records.days[1].startOfDay(in:pacific) == today,
              !records.shouldAlert(budgetGB:1,on:today,calendar:pacific),
              records.shouldAlert(budgetGB:2,on:today,calendar:pacific),
              !records.shouldAlert(budgetGB:3,on:today,calendar:pacific) else {
            throw LumaError.message("Daily alert disagrees with combined usage after migration")
        }
        records.days[0].warnedBudgetGB = 2
        let data = try JSONEncoder().encode(records)
        var restored = try JSONDecoder().decode(NetworkRecords.self,from:data)
        restored.migrateHistory(calendar:shanghai)
        guard restored.days.allSatisfy({ $0.startOfDay(in:shanghai) == original }),
              !restored.shouldAlert(budgetGB:2,on:original,calendar:shanghai) else {
            throw LumaError.message("Daily alert repeated after a time zone change")
        }
    }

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

    @MainActor static func verifyHistory(_ host:AppStore,_ root:URL) async throws {
        let app = AppStore()
        let folder = root.appendingPathComponent("history")
        app.store = try LocalStore(root:folder)
        app.runner = CoreRunner(binary:await host.runner.binary,home:folder.appendingPathComponent("runtime"),secret:host.secret)
        try verifyDailyAlerts()
        try await verifyIdleHistory(app)
        await app.management.stop()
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
        try await model.install(SessionRoute(profile:profile.id,rule:rule),on:store)
        try await verifyEndConfirmation(store)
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
            guard window.attachedSheet == nil,model.overrides.count == (cancel ? 1 : 0),rules.first?.proxy == (cancel ? "JP-2" : "Explicit") else {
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
        let owner = model.app, setup = store.serviceSetup
        defer {
            model.preferences = prefs
            model.records = records
            model.overrides = overlays
            model.app = owner
            store.serviceSetup = setup
        }
        model.app = store
        store.serviceSetup = .ready
        store.notice = nil
        model.preferences.collect = true
        model.preferences.budgetGB = 20
        let id = store.database.activeProfileID!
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
        store.page = .overview
        try await capture(store,root,"overview-live-wide","zh-Hans",false)
        try await capture(store,root,"overview-live-compact","zh-Hans",false,contentSize:NSSize(width:880,height:620))
        store.serviceSetup = previousSetup
        store.helper.networkSetup = previousSetup
        L10n.overrideLanguage = "zh-Hans"
        let empty = NetworkManager()
        let content: [(String,AnyView)] = [
            ("stats-empty",AnyView(TrafficHistory(model:empty,period:7,coreReady:true))),
            ("stats-week",AnyView(TrafficHistory(model:model,period:7,coreReady:true,expanded:true))),
            ("stats-today",AnyView(OverviewTraffic(period:1))),
            ("events-empty",AnyView(TimelineSheet(model:empty))),
            ("quality-empty",AnyView(QualityPage(model:empty,nodes:[]))),
            ("notes",AnyView(NodeNoteEditor(name:"JP-1",note:NodeNote(favorite:true,tags:"AI",note:"稳定出口")) { _ in })),
            ("app-route",AnyView(RoutingRuleSheet(rule:CustomRule(type:"PROCESS-NAME",payload:"Codex",target:"Explicit"),profileID:id,duration:60))),
            ("monthly",AnyView(OverviewTraffic(period:30))),
            ("temporary",AnyView(RoutingRuleSheet(rule:CustomRule(type:"DOMAIN",payload:"chatgpt.com",target:"Explicit"),profileID:id))),
            ("quality",AnyView(QualityPage(model:model,nodes:Array(nodes)))),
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
        for (page,name) in [(AppPage.overview,"dashboard"),(.rules,"rules"),(.logs,"logs"),(.proxies,"proxies"),(.settings,"general")] {
            store.page = page
            try await capture(store,root,name,"en",true)
        }
    }
}
