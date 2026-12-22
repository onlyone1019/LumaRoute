import AppKit
import SwiftUI
import LumaRouteCore

private actor Counter {
    var active = 0, peak = 0, calls = 0
    func sample(_ service:ServiceCheck,_ route:ProbeEndpoint) async throws -> ProbeResult {
        active += 1; calls += 1; peak = max(peak,active)
        defer { active -= 1 }
        try await Task.sleep(for:.milliseconds(2))
        let sample: (http:Int,body:String,challenge:Bool) = switch service {
        case .claude: (403,"Not available in your country",false)
        case .netflix: (200,#"<html>Netflix {"detectedCountry":"JP"}"#,false)
        case .chatgpt: (200,"<html>ChatGPT",false)
        case .openai,.anthropic: (401,"",false)
        case .gemini: (403,"",true)
        case .tiktok: (429,"",false)
        case .mainland: (200,#"{"code":0,"result":{"durl":[1]}}"#,false)
        case .muse: (200,"<title>Muse.ai</title>",false)
        case .spotify: (200,"<title>Spotify</title>",false)
        case .prime: (200,"<title>Prime Video</title>",false)
        case .youtube: (200,"<title>YouTube Premium</title>",false)
        case .disney: (200,"<title>Disney+</title>",false)
        case .studio: (200,"<title>Google AI Studio</title>",false)
        default: (503,"",false)
        }
        let verdict = service.classify(http:sample.http,body:sample.body,challenge:sample.challenge)
        let path = service == .mainland ? ["Shanghai B"] : service == .bahamut ? [] : ["Tokyo A"]
        return ProbeResult(verdict,http:sample.http,milliseconds:96+service.rawValue.count*43,path:path)
    }
}

private actor GatedRequests {
    private(set) var calls = 0
    private var released = false
    func release() { released = true }
    func sample(_ service:ServiceCheck) async throws -> ProbeResult {
        calls += 1
        while !released { try await Task.sleep(for:.milliseconds(5)) }
        let status = service == .chatgpt ? 429 : 503
        return ProbeResult(service.classify(http:status,body:""),http:status)
    }
}

@main struct ServiceCheckQA {
    @MainActor static func main() {
        let app = NSApplication.shared
        Task {
            let args = CommandLine.arguments
            let root = URL(fileURLWithPath:args[1])
            let store = AppStore()
            var report = ""
            do {
                store.store = try LocalStore(root:root)
                store.database.settings.mixedPort = Int(args[3])!
                store.database.settings.controllerPort = Int(args[4])!
                store.secret = "private-fixture"
                store.runner = CoreRunner(binary:URL(fileURLWithPath:args[2]),home:root.appendingPathComponent("runtime"),secret:store.secret)
                report = try await verify(store,root)
            } catch { report = "FAIL \(error)" }
            await store.shutdown()
            try? report.write(to:root.appendingPathComponent("report.txt"),atomically:true,encoding:.utf8)
            exit(0)
        }
        app.run()
    }

    @MainActor static func verify(_ store:AppStore,_ root:URL) async throws -> String {
        verifyPresentation()
        try verifyIcons()
        let profile = Profile(name:"Local",isRemote:false)
        store.database.activeProfileID = profile.id; store.database.profiles = [profile]
        let names = (1...100).map { "JP-\($0)" }
        let source = "proxies:\n"+names.map { name in
            let dialer = name == "JP-100" ? ", dialer-proxy: Front" : ""
            return "  - {name: \(name), type: http, server: 127.0.0.1, port: 9\(dialer)}"
        }.joined(separator:"\n")
            + "\nproxy-groups: [{name: Explicit, type: select, proxies: [JP-1, JP-2]}, {name: Front, type: select, proxies: [JP-1, JP-2]}]\nrules: ['MATCH,Explicit']"
        try store.store.commit(store.database,profiles:[profile.id:source])
        try await store.applyConfiguration(.init(source:source))
        try await verifySession(store,profile)
        try await verifyScene(store,root,profile,source)
        store.page = .checks
        let checks = store.serviceChecks, counter = Counter()
        checks.refresh(store)
        checks.comparing = true; checks.targets = checks.choices
        precondition(checks.targets.count == 100)
        let fetch:ServiceCheckManager.Fetch = { try await counter.sample($0,$1) }
        checks.start(store,fetch:fetch)
        store.page = .logs
        for _ in 0..<300 where checks.completed < 4 { try await Task.sleep(for:.milliseconds(10)) }
        let doneBeforeRefresh = checks.completed
        var live = store.proxies
        live["Explicit"]?.now = "JP-2"
        let unrelated = try JSONDecoder().decode(Provider.self,from:Data(#"{"name":"Other","vehicleType":"HTTP","updatedAt":"now"}"#.utf8))
        checks.routesChanged(live,providers:["Other":unrelated])
        guard checks.running && doneBeforeRefresh > 0 && checks.completed >= doneBeforeRefresh else {
            throw LumaError.message("unrelated refresh discarded the batch")
        }
        store.cancelTests()
        guard checks.completed >= doneBeforeRefresh else { throw LumaError.message("latency cancellation discarded the batch") }
        await checks.task?.value
        let peak = await counter.peak, calls = await counter.calls
        precondition(peak == 4 && calls == 1501 && checks.results.count == 1600 && checks.completed == 1600)
        precondition(checks.results.values.filter { $0.verdict.status == .restricted }.count == 100)
        precondition(checks.results.values.filter { $0.verdict.status == .limited }.count == 100)
        for (service,code) in [(ServiceCheck.claude,403),(.openai,401),(.tiktok,429),(.bahamut,503)] {
            precondition(checks.results[CheckKey(target:checks.targets.first,service:service)]?.http == code)
        }
        try await inspectManagement(store,root)
        let previous = checks.targets
        for name in ["DIRECT","REJECT"] {
            guard let node = store.proxies[name] else { throw LumaError.message("missing loopback fixture node") }
            store.openServiceChecks(node)
            guard store.page == .logs && previous == checks.targets else { throw LumaError.message("invalid shortcut replaced targets") }
        }
        store.page = .checks
        precondition(checks.matching(service:.claude,status:.restricted,search:"").count == 100)
        precondition(checks.matching(service:.claude,status:.reachable,search:"").isEmpty)
        precondition(checks.matching(service:.chatgpt,status:.reachable,search:"JP-100").count == 1)
        checks.choose(checks.targets,services:[.netflix,.chatgpt])
        checks.start(store,fetch:fetch)
        precondition(checks.reused.count == 200 && !checks.running)
        let one = CheckKey(target:checks.targets.first,service:.netflix)
        checks.start(store,only:one,fetch:fetch)
        await checks.task?.value
        precondition(!checks.reused.contains(one) && checks.completed == 1)
        checks.choose(checks.targets,services:Set(ServiceCheck.allCases))
        checks.comparing = false
        checks.start(store,fetch:fetch)
        await checks.task?.value
        let first = checks.results.count
        precondition(first == 1616)
        try await capture(store,root,"route","zh-Hans",false)
        let chat = CheckKey(target:nil,service:.chatgpt)
        if let result = checks.results[chat] {
            let detail = CheckDetail(store:store,model:checks,key:chat,result:result,close:{})
            let hosted = NSHostingView(rootView:detail.background(Color(nsColor:.windowBackgroundColor)))
            hosted.setFrameSize(hosted.fittingSize)
            hosted.layoutSubtreeIfNeeded()
            try snapshot(hosted,root.deletingLastPathComponent(),"check-detail")
        }
        try await capture(store,root,"route-wide","zh-Hans",false)
        try await capture(store,root,"route-dark","en",true)
        try await capture(store,root,"route-mid","zh-Hant",false)
        checks.category = .ai
        try await capture(store,root,"ai","en",false)
        checks.category = nil
        checks.comparing = true
        precondition(checks.total == 0)
        checks.start(store,fetch:fetch)
        await checks.task?.value
        precondition(checks.total == 1600 && checks.completed == checks.total)
        let key = CheckKey(target:ProbeTarget("JP-2"),service:.claude)
        let before = checks.scores[key.target!]!
        let order = checks.orderedTargets
        checks.start(store,only:key,fetch:{ service,_ in
            ProbeResult(service.classify(http:200,body:"<title>Claude</title>"),http:200,milliseconds:310)
        })
        precondition(checks.running && checks.orderedTargets == order)
        await checks.task?.value
        precondition(checks.scores[key.target!] == before+1 && checks.completed == 1 && checks.total == 1)
        precondition(checks.orderedTargets.first == key.target && checks.services.count == 16)
        try await capture(store,root,"matrix","en",true)
        try await capture(store,root,"matrix-wide","zh-Hans",false)
        try await capture(store,root,"traditional","zh-Hant",false)
        try await capture(store,root,"picker","zh-Hans",false)
        // Only JP-100 depends on Front. Unrelated cached exits stay usable.
        var changed = store.proxies
        changed["Front"]?.now = "JP-2"
        checks.routesChanged(changed,providers:store.monitor.cachedProviders)
        guard checks.results.count == 99*16, checks.results.keys.allSatisfy({ $0.target?.name != "JP-100" }) else {
            throw LumaError.message("wrong invalidation scope after changing Front")
        }
        checks.invalidate()
        checks.start(store,fetch:fetch)
        for _ in 0..<300 where checks.completed < 4 { try await Task.sleep(for:.milliseconds(10)) }
        checks.routesChanged(changed,providers:store.monitor.cachedProviders)
        await checks.task?.value
        guard checks.completed == 1600,checks.pending.isEmpty,checks.results.count == 1600,
              checks.results.values.filter({ $0.verdict.status == .unconfirmed }).count == 16 else {
            throw LumaError.message("changed in-flight target published an obsolete result")
        }
        // Flip the active route after the first four requests have been
        // dispatched. The old exit must stop, but its 429 still applies.
        let gate = GatedRequests()
        checks.invalidate()
        let front = ProbeTarget("JP-100"), ordinary = ProbeTarget("JP-1")
        checks.choose([front,ordinary],services:Set(ServiceCheck.allCases))
        checks.start(store,fetch:{ service,_ in try await gate.sample(service) })
        for _ in 0..<300 {
            if await gate.calls == 4 { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        let dispatched = await gate.calls
        checks.routesChanged(changed,providers:store.monitor.cachedProviders)
        await gate.release()
        await checks.task?.value
        let count = await gate.calls
        guard dispatched == 4,count == 4 + 15,checks.completed == 32,checks.results.count == 32,
              checks.results[CheckKey(target:ordinary,service:.chatgpt)]?.verdict.evidence == "paused",
              checks.results[CheckKey(target:front,service:.chatgpt)]?.verdict.status == .unconfirmed else {
            throw LumaError.message("stale requests or 429 lost, dispatched \(dispatched), total \(count)")
        }
        checks.choose(previous,services:Set(ServiceCheck.allCases))
        let delegate = AppDelegate()
        delegate.store = store
        delegate.applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification))
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:880,height:620),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        delegate.registerMainWindow(window)
        window.orderBack(nil)
        checks.invalidate()
        checks.start(store,fetch:fetch)
        for _ in 0..<300 where checks.completed < 4 { try await Task.sleep(for:.milliseconds(10)) }
        window.orderOut(nil)
        try await Task.sleep(for:.milliseconds(50))
        precondition(checks.running && !checks.stopped)
        window.close()
        precondition(checks.stopped)
        let done = checks.completed
        await checks.task?.value
        precondition(checks.stopped && !checks.running && checks.completed == done && done > 0 && done < 1600)
        precondition(!checks.cleanupFailed && checks.pending.isEmpty && checks.results.count == done)
        window.orderBack(nil)
        delegate.registerMainWindow(window)
        try await Task.sleep(for:.milliseconds(80))
        precondition(!checks.running && checks.completed == done && checks.results.count == done)
        window.close()
        checks.invalidate()
        precondition(checks.results.isEmpty && checks.total == 0)
        return "PASS session expiry, scene commit and rollback, 1600 results, \(calls) simulated requests, peak \(peak), in-flight 429 and stale queue, selective invalidation, independent cancellation, invalid shortcuts, HTTP codes, cache, retest, page switch, hide, last-window cancellation at \(done), native grid, stable sort, frozen headers, hit testing, live resize, page recreation"
    }

    @MainActor static func verifyIcons() throws {
        for dark in [false,true] {
            for size in [CGFloat(16),22,24] {
                var rendered = Set<Data>()
                for item in ServiceCheck.allCases {
                    let icon = CheckServiceIcon.image(for:item,size:size,dark:dark)
                    guard icon.isValid, icon.size == NSSize(width:size,height:size),
                          let data = icon.tiffRepresentation,
                          icon === CheckServiceIcon.image(for:item,size:size,dark:dark) else {
                        throw LumaError.message("Invalid service icon: \(item.rawValue) \(size) dark=\(dark)")
                    }
                    // A valid SVG can still collapse to a dot in the native renderer.
                    guard let bitmap = NSBitmapImageRep(data:data) else { throw LumaError.message("Icon bitmap") }
                    var visible = 0
                    for y in 0..<bitmap.pixelsHigh {
                        for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x:x,y:y)?.alphaComponent ?? 0) > 0.1 {
                            visible += 1
                        }
                    }
                    guard visible * 12 > bitmap.pixelsWide * bitmap.pixelsHigh else {
                        throw LumaError.message("Nearly empty icon: \(item.rawValue) at \(size) pt")
                    }
                    rendered.insert(data)
                }
                // Only the two regional Bilibili checks share identical artwork.
                guard rendered.count == 15 else { throw LumaError.message("Service icon collision: \(rendered.count)") }
            }
        }
    }

    @MainActor static func verifyPresentation() {
        precondition([683,684,915,916].map(CheckRouteGrid.columnCount) == [2,3,3,4])
        precondition(ServiceCheck.Status.allCases.filter(\.countsAsAccessible) == [.reachable,.sample])
        let targets = [ProbeTarget("Tokyo",provider:"A"),ProbeTarget("Osaka"),ProbeTarget("Tokyo",provider:"B")]
        let scores = [targets[0]:14,targets[1]:11,targets[2]:14]
        let ok = ProbeResult(ServiceCheck.claude.classify(http:200,body:"<title>Claude</title>"),path:["A"])
        let challenge = ProbeResult(ServiceCheck.claude.classify(http:403,body:"",challenge:true),path:["B"])
        var values = [CheckKey(target:targets[0],service:.claude):challenge,CheckKey(target:targets[1],service:.claude):ok]
        let normal = [targets[0],targets[2],targets[1]]
        precondition(CheckSort().ordered(targets,scores:scores,results:values) == normal)
        precondition(CheckSort(service:.claude).ordered(targets,scores:scores,results:values) == [targets[1],targets[0],targets[2]])
        precondition(CheckSort(service:.claude,reversed:true).ordered(targets,scores:scores,results:values) == normal)
        precondition(!RouteSummary(category:nil,results:values).hasTrace)
        values[CheckKey(target:nil,service:.claude)] = challenge
        values[CheckKey(target:nil,service:.chatgpt)] = ok
        precondition(RouteSummary(category:nil,results:values).primary == nil)
        values[CheckKey(target:nil,service:.mainland)] = ProbeResult(
            ServiceCheck.mainland.classify(http:200,body:#"{"code":0,"result":{"durl":[1]}}"#),path:["A"])
        values[CheckKey(target:nil,service:.openai)] = ProbeResult(ServiceCheck.openai.classify(http:401,body:""))
        let summary = RouteSummary(category:nil,results:values)
        precondition(summary.accessible == 2 && summary.remaining == 12 && summary.uncertain == 2)
        precondition(summary.primary == "A" && summary.exception(ok) == nil && summary.exception(challenge) != nil)
        precondition(ServiceCheck.Category.allCases.map { RouteSummary(category:$0,results:values).services.count } == [4,3,4,2,3])
        let ai = RouteSummary(category:.ai,results:values)
        precondition(ai.primary == "A" && ai.accessible == 1 && ai.uncertain == 1 && ai.remaining == 2)
    }

    @MainActor static func verifyMatrix(_ host:NSView,_ window:NSWindow,_ store:AppStore,_ folder:URL) async throws {
        func find<T:NSView>(_ type:T.Type,_ root:NSView) -> T? {
            if let result = root as? T { return result }
            for view in root.subviews { if let result = find(type,view) { return result } }
            return nil
        }
        func settle() async throws {
            try await Task.sleep(for:.milliseconds(140))
            host.layoutSubtreeIfNeeded()
        }
        let model = store.serviceChecks
        guard let matrix = find(CheckMatrixView.self,host) else { throw LumaError.message("matrix missing") }
        let scroll = matrix.scroll
        func button(_ x:CGFloat,_ y:CGFloat) throws -> NSButton {
            let point = matrix.convert(NSPoint(x:x,y:y),to:matrix.superview)
            guard let button = matrix.hitTest(point) as? NSButton else { throw LumaError.message("matrix hit test failed \(point)") }
            return button
        }
        let claude = try button(362,21)
        guard claude.image?.size == NSSize(width:16,height:16) else { throw LumaError.message("Missing header icon") }
        claude.performClick(nil)
        try await settle()
        // The first sort leaves the same rows in the same order. The arrow must still move.
        guard claude.attributedTitle.string.hasSuffix("↓"),
              try !button(190,21).attributedTitle.string.hasSuffix("↓") else {
            throw LumaError.message("Stale service header after sort")
        }
        try snapshot(host,folder,"sorted-claude")
        guard model.sort == CheckSort(service:.claude), model.orderedTargets.first?.name == "JP-2" else {
            throw LumaError.message("Claude sort missed expected exit")
        }
        claude.performClick(nil)
        try await settle()
        guard claude.attributedTitle.string.hasSuffix("↑"),model.sort.reversed,
              model.orderedTargets.first?.name != "JP-2" else {
            throw LumaError.message("Wrong reverse sort indicator")
        }
        try button(190,21).performClick(nil)
        try await settle()
        precondition(model.sort == CheckSort())
        for size in [NSSize(width:1280,height:850), NSSize(width:880,height:620)] {
            window.setContentSize(size)
            try await settle()
            let clip = scroll.contentView
            for n in 0...40 {
                let requested = NSPoint(x:CGFloat(n)*54,y:CGFloat(n)*100)
                clip.scroll(to:clip.constrainBoundsRect(NSRect(origin:requested,size:clip.bounds.size)).origin)
                scroll.reflectScrolledClipView(clip)
            }
            try await settle()
            let area = scroll.frame
            let x = area.minX + clip.bounds.width - 42
            let y = area.minY + clip.bounds.height - 19
            let header = try button(x,21), cell = try button(x,y)
            guard let last = model.orderedTargets.last,header.toolTip?.contains("Bahamut") == true,
                  cell.accessibilityLabel()?.hasPrefix(last.title+" · Bahamut") == true,
                  matrix.subviews.flatMap(\.subviews).contains(where:{ ($0 as? NSTextField)?.stringValue == last.title })
            else { throw LumaError.message("bottom right hit \(String(describing:cell.toolTip))") }
            if size.width == 880 {
                guard window.makeFirstResponder(cell),
                      let enter = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                        windowNumber:window.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",
                        isARepeat:false,keyCode:36) else { throw LumaError.message("keyboard focus") }
                cell.keyDown(with:enter)
            } else { cell.performClick(nil) }
            try await settle()
            guard matrix.presentedKey == CheckKey(target:last,service:.bahamut) else { throw LumaError.message("wrong detail") }
            matrix.closeDetails()
            try await settle()
            guard matrix.presentedKey == nil else { throw LumaError.message("detail still open") }
            try snapshot(host,folder,"scrolled-\(Int(size.width))")
        }
        let point = model.matrixOrigin
        guard let container = find(PageContainerView.self,host) else { throw LumaError.message("page host") }
        store.page = .logs
        try await settle()
        container.releaseInactivePages()
        store.page = .checks
        try await settle()
        guard let rebuilt = find(CheckMatrixView.self,host),rebuilt !== matrix,
              rebuilt.scroll.contentView.bounds.origin == point else {
            throw LumaError.message("matrix position lost \(point) -> \(model.matrixOrigin)")
        }
        model.filters = CheckFilters(search:"JP-2",status:.reachable,service:.claude)
        try await settle()
        precondition(model.visibleTargets == [ProbeTarget("JP-2")] && model.visibleServices == [.claude])
        precondition(model.services.count == 16)
        model.filters = CheckFilters()
        try await settle()
        let last = model.orderedTargets.last!
        let key = CheckKey(target:last,service:.bahamut)
        let previous = model.scores[last,default:0]
        let existing = model.results[CheckKey(target:model.orderedTargets.first,service:.bahamut)]?.date
        model.start(store,only:key,fetch:{ service,_ in
            ProbeResult(service.classify(http:200,body:"<title>動畫瘋</title>"),http:200)
        })
        await model.task?.value
        guard model.results[key]?.verdict.status == .reachable,model.scores[last] == previous+1,
              model.results[CheckKey(target:ProbeTarget("JP-2"),service:.bahamut)]?.date == existing,
              model.completed == 1,model.total == 1 else { throw LumaError.message("scrolled retest") }
        model.matrixOrigin = .zero
    }

    @MainActor static func snapshot(_ view:NSView,_ directory:URL,_ name:String) throws {
        guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw LumaError.message("bitmap") }
        view.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in:view.bounds,to:rep) }
        try rep.representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent(name+".png"))
    }

    @MainActor static func capture(_ store:AppStore,_ root:URL,_ name:String,_ locale:String,_ dark:Bool,contentSize:NSSize? = nil) async throws {
        L10n.overrideLanguage = locale
        store.database.settings.appearance = dark ? "dark" : "light"
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:880,height:620),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        NSApp.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
        window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
        let picker = name == "picker"
        let content = picker ? AnyView(ProbeSelectionSheet(model:store.serviceChecks,chosen:Set(store.serviceChecks.targets),services:store.serviceChecks.services).background(Color(nsColor:.windowBackgroundColor))) : AnyView(RootView().environmentObject(store))
        let view = NSHostingView(rootView:content.environment(\.colorScheme,dark ? .dark : .light))
        view.sizingOptions = []
        window.contentView = view
        let wide = name.hasSuffix("wide") || name == "route-dark"
        let size = wide ? NSSize(width:1280,height:850) : NSSize(width:name == "route-mid" ? 1080 : 880,height:620)
        window.setContentSize(contentSize ?? (picker ? NSSize(width:680,height:524) : size))
        window.orderBack(nil)
        try await Task.sleep(for:.milliseconds(350))
        view.layoutSubtreeIfNeeded()
        let directory = root.deletingLastPathComponent()
        try snapshot(view,directory,name)
        if name == "session-entry" {
            guard let sheet = window.attachedSheet,let sheetView = sheet.contentView else {
                throw LumaError.message("The session menu did not present a sheet")
            }
            try snapshot(sheetView,directory,"session-sheet")
            store.showingSessionRoutes = false
            try await Task.sleep(for:.milliseconds(300))
        }
        if name == "matrix-wide" { try await verifyMatrix(view,window,store,directory) }
        window.close()
    }
}

extension HelperClient { var supportsPrivilegedService: Bool { false } }
