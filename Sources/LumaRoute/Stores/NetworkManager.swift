import Foundation
import Combine
import LumaRouteCore
import Carbon

struct NetworkScene: Codable, Identifiable {
    var id = UUID()
    var name: String
    var interface: String
    var gateways: [String]
    var profile: UUID
    var proxy: Bool
    var tun: Bool
    var automatic = false
    func matches(_ route: NetworkRouteSnapshot) -> Bool {
        route.satisfied && route.primaryInterface == interface && !gateways.isEmpty && gateways == route.gateways
    }
}
struct NodeNote: Codable {
    var favorite = false
    var tags = ""
    var note = ""
}
struct NetworkEvent: Codable, Identifiable {
    enum Kind: String, Codable {
        case general = "clock", core = "power", route = "arrow.triangle.branch"
        case warning = "exclamationmark.triangle", sleep = "moon", wake = "sun.max"
        case subscription = "tray.full", network = "network", scene = "rectangle.3.group"
    }
    var kind: Kind?
    var id = UUID()
    var date = Date()
    var text: String
}
struct NetworkPreferences: Codable {
    var collect = false
    var shortcut = false
    var scenes = [NetworkScene]()
    var notes = [String:NodeNote]()
    var budgetGB = 0
}
struct NetworkRecords: Codable {
    var days = [UsageDay]()
    var events = [NetworkEvent]()
    var samples = [String:[QualitySample]]()
    var warned: Date?
}

@MainActor final class NetworkManager: ObservableObject {
    @Published var preferences = NetworkPreferences() {
        didSet {
            if oldValue.collect != preferences.collect { meter = UsageMeter() }
            if oldValue.shortcut != preferences.shortcut { registerShortcut() }
            guard let history else { return }
            let prior = savedPreferences
            savedPreferences = Task { [preferences] in
                await prior?.value
                do { try await history.save(preferences,key:"preferences") }
                catch { app?.report(error) }
            }
        }
    }
    @Published var records = NetworkRecords()
    @Published var overrides = [SessionRoute]()
    @Published var currentRoute: NetworkRouteSnapshot?
    @Published var shortcutError = false
    private var meter = UsageMeter()
    private var history: NetworkHistory?
    weak var app: AppStore?
    private var task: Task<Void,Never>?
    private var dirty = false
    private var lastRoute: NetworkRouteSnapshot?
    private var appliedRoute: NetworkRouteSnapshot?
    private var lastProfile: UUID?
    private var savedPreferences: Task<Void,Never>?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var nextExpiryAttempt = Date.distantPast

    func start(_ app: AppStore) async {
        let storage = NetworkHistory(root:app.store.root)
        self.app = app
        do {
            let settings = try await storage.load(NetworkPreferences.self,key:"preferences") ?? NetworkPreferences()
            records = try await storage.load(NetworkRecords.self,key:"records") ?? NetworkRecords()
            preferences = settings
            history = storage
        } catch { app.report(error) }
        prune()
        dirty = true
        task = Task { [weak app] in
            var ticks = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(5)) } catch { break }
                guard let app,!app.shuttingDown,!app.network.sleeping else { continue }
                ticks += 1
                if !app.busy,app.coreReady {
                    checkScene(app)
                    if !app.busy { checkExpiration(app) }
                    if !app.busy,preferences.collect,ticks.isMultiple(of:2) { await sample(app) }
                    if !app.busy { scheduleProbe(app) }
                } else if !app.coreReady { meter = UsageMeter() }
                if ticks.isMultiple(of:12) { await flush() }
            }
        }
    }
    func stop() async {
        task?.cancel()
        probeTask?.cancel()
        await probeTask?.value
        await savedPreferences?.value
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        await flush()
    }
    func flush(now: Date = Date()) async {
        prune(now:now)
        guard dirty, let history else { return }
        dirty = false
        do { try await history.save(records,key:"records") }
        catch { dirty = true; app?.report(error) }
    }
    private func prune(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-7*86400)
        let earliest = Calendar.current.date(byAdding:.day,value:-29,to:Calendar.current.startOfDay(for:now))!
        if records.days.contains(where:{ $0.date < earliest }) {
            records.days.removeAll { $0.date < earliest }
            dirty = true
        }
        guard records.samples.values.contains(where:{ samples in samples.contains { $0.date < cutoff } }) else { return }
        dirty = true
        records.samples = records.samples.compactMapValues {
            let recent = $0.filter { $0.date >= cutoff }
            return recent.isEmpty ? nil : recent
        }
    }
    func clearHistory() async {
        meter = UsageMeter()
        records = NetworkRecords()
        dirty = true
        await flush()
    }
    func event(_ text: String,kind: NetworkEvent.Kind = .general) {
        records.events.insert(NetworkEvent(kind:kind,text:String(Redactor.clean(text).prefix(300))),at:0)
        if records.events.count > 200 { records.events.removeLast() }
        dirty = true
    }
    func key(_ node: String) -> String { (app?.database.activeProfileID?.uuidString ?? "-") + "/" + node }
    func measure(_ nodes: [String:ProxyNode]) {
        guard preferences.collect else { return }
        var samples = records.samples
        for (node,result) in nodes {
            let id = key(node)
            guard samples.count < 2000 || samples[id] != nil else { continue }
            samples[id] = Array(((samples[id] ?? []) + [QualitySample(result.delay ?? 0)]).suffix(100))
        }
        records.samples = samples
        dirty = true
    }
    private func sample(_ app: AppStore) async {
        let revision = app.coordinator.configurationRevision
        guard let response = try? await app.api.connections(), revision == app.coordinator.configurationRevision,
              !Task.isCancelled, preferences.collect,!app.busy else { meter = UsageMeter(); return }
        if app.database.activeProfileID != lastProfile { lastProfile = app.database.activeProfileID; meter = UsageMeter() }
        let today = Calendar.current.startOfDay(for:Date())
        if records.days.first?.date != today {
            records.days.removeAll { $0.date >= today }
            records.days.insert(UsageDay(today),at:0)
        }
        meter.record(response,into:&records.days[0],profile:app.activeProfile?.name ?? "—")
        let day = records.days[0]
        if preferences.budgetGB > 0,records.warned != today,
           Double(day.upload+day.download) >= Double(preferences.budgetGB)*1e9 {
            records.warned = today
            app.notice = L10n.t("nm.budgetReached")
            event(L10n.t("nm.budgetReached"),kind:.warning)
        }
        dirty = true
    }
    private func checkScene(_ app: AppStore) {
        guard let route = app.network.lastRouteSnapshot else { return }
        if route != lastRoute {
            lastRoute = route
            appliedRoute = nil
            event(L10n.t("nm.network") + " · " + (route.primaryInterface ?? "—"),kind:.network)
            return
        }
        guard appliedRoute != route, route.satisfied else { return }
        appliedRoute = route
        let matches = preferences.scenes.filter { $0.automatic && $0.matches(route) }
        if matches.count == 1 { activate(matches[0],on:app,expected:route) }
        else if matches.count > 1 { event(L10n.t("nm.ambiguous"),kind:.warning) }
    }
    func activate(_ scene: NetworkScene,on app: AppStore,expected: NetworkRouteSnapshot? = nil) {
        app.perform {
            guard let profile = app.database.profiles.first(where:{ $0.id == scene.profile }) else {
                throw LumaError.message(L10n.t("store.routing.profile_changed"))
            }
            if let expected,app.network.lastRouteSnapshot != expected { return }
            if (scene.proxy || scene.tun),app.helper.networkSetup != .ready {
                throw LumaError.message(L10n.t("app.error.auth_incomplete"))
            }
            let previous = app.database
            var next = previous
            next.activeProfileID = profile.id
            next.settings.systemProxy = scene.proxy
            next.settings.tun = scene.tun
            guard previous.activeProfileID != scene.profile || next.settings != previous.settings else { return }
            do {
                let applied = try await app.applyConfiguration(.init(settings:next.settings,profileID:profile.id,configuration:next,persistNodeSources:false,waitsForCommit:true))
                if let expected,app.network.lastRouteSnapshot != expected { throw CancellationError() }
                next.savedChoices = app.database.savedChoices
                try await app.store.commitAsync(next,profiles:[:],nodeSources:applied.nodeSources)
                await app.coordinator.confirm(app,next)
                self.event(L10n.t("nm.scenes")+" · "+scene.name,kind:.scene)
                app.notice = applied.warning ?? scene.name
            } catch {
                self.event(L10n.t("status.failed")+" · "+scene.name,kind:.warning)
                try await app.coordinator.rollback(app,previous:previous,cause:error)
                throw error
            }
        }
    }

    private func registerShortcut() {
        if let hotKey { UnregisterEventHotKey(hotKey); self.hotKey = nil }
        shortcutError = false
        guard preferences.shortcut else { return }
        if handler == nil {
            var spec = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _,event,context in
                var id = EventHotKeyID()
                guard let context,GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,
                    MemoryLayout<EventHotKeyID>.size,nil,&id) == noErr,id.signature == 0x4C554D41 else { return OSStatus(eventNotHandledErr) }
                MainActor.assumeIsolated {
                    let manager = Unmanaged<NetworkManager>.fromOpaque(context).takeUnretainedValue()
                    manager.app?.toggleConnection()
                }
                return noErr
            },1,&spec,Unmanaged.passUnretained(self).toOpaque(),&handler)
            guard status == noErr else { shortcutError = true; return }
        }
        shortcutError = RegisterEventHotKey(UInt32(kVK_ANSI_L),UInt32(cmdKey | optionKey | controlKey),
            EventHotKeyID(signature:0x4C554D41,id:1),GetApplicationEventTarget(),0,&hotKey) != noErr
    }
    var probeTask: Task<Void,Never>?
    func checkExpiration(_ app: AppStore) {
        guard Date() >= nextExpiryAttempt, overrides.contains(where:{ $0.expired }) else { return }
        if !overrides.contains(where:{ $0.expired && $0.profile == app.database.activeProfileID }) {
            overrides.removeAll { $0.expired }
            return
        }
        nextExpiryAttempt = Date().addingTimeInterval(30)
        app.perform { try await self.replace(self.overrides.filter { !$0.expired },on:app) }
    }
}
