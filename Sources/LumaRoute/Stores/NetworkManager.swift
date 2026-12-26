import Foundation
import Combine
import LumaRouteCore
import Carbon

struct NodeNote: Codable {
    var favorite = false
    var tags = ""
    var note = ""
}
struct NetworkEvent: Codable, Identifiable {
    enum Kind: String, Codable {
        case general = "clock", core = "power", route = "arrow.triangle.branch"
        case warning = "exclamationmark.triangle", sleep = "moon", wake = "sun.max"
        case subscription = "tray.full", network = "network", legacyScene = "rectangle.3.group"
    }
    var kind: Kind?
    var id = UUID()
    var date = Date()
    var text: String
}
struct NetworkPreferences: Codable {
    var collect = false
    var shortcut = false
    // Round-trip earlier trial preferences without using them to change the network.
    private struct LegacyScene: Codable {
        let id: UUID
        let name: String
        let interface: String
        let gateways: [String]
        let profile: UUID
        let proxy: Bool
        let tun: Bool
        let automatic: Bool
    }
    private var scenes = [LegacyScene]()
    var notes = [String:NodeNote]()
    var budgetGB = 0
}
struct NetworkRecords: Codable {
    var days = [UsageDay]()
    var events = [NetworkEvent]()
    var samples = [String:[QualitySample]]()
    // Legacy alerts were stored once for the entire history.
    var warned: Date?
    var warnedBudgetGB: Int?

    mutating func migrateHistory(calendar: Calendar = .current) {
        for index in days.indices { days[index].anchorLegacyDate(in:calendar) }
        guard let warned else { return }
        if let index = days.firstIndex(where:{ $0.date == warned }) {
            // Date-only records prove only that the minimum 1 GB limit was met.
            // Recheck larger limits once rather than suppress a newly raised alert.
            days[index].warnedBudgetGB = max(days[index].warnedBudgetGB ?? 0, warnedBudgetGB ?? 1)
        }
        self.warned = nil
        warnedBudgetGB = nil
    }

    func shouldAlert(budgetGB: Int, on today: Date, calendar: Calendar) -> Bool {
        guard budgetGB > 0 else { return false }
        // Keep original rows intact, but use the same daily sum as the overview.
        var bytes: Int64 = 0
        for day in days where day.startOfDay(in:calendar) == today {
            if (day.warnedBudgetGB ?? 0) >= budgetGB { return false }
            bytes += day.upload + day.download
        }
        return Double(bytes) >= Double(budgetGB) * 1e9
    }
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
    @Published var shortcutError = false
    private var meter = UsageMeter()
    private var history: NetworkHistory?
    weak var app: AppStore?
    private var task: Task<Void,Never>?
    private var dirty = false
    private var lastRoute: NetworkRouteSnapshot?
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
            records.migrateHistory()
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
                    recordNetworkChange(app)
                    checkExpiration(app)
                    if !app.busy,preferences.collect,ticks.isMultiple(of:2) { await sample(app) }
                } else if !app.coreReady { meter = UsageMeter() }
                if ticks.isMultiple(of:12) { await flush() }
            }
        }
    }
    func stop() async {
        task?.cancel()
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
        let calendar = Calendar.current
        let earliest = calendar.startOfDay(for:calendar.date(byAdding:.day,value:-29,to:now)!)
        if records.days.contains(where:{ $0.startOfDay(in:calendar) < earliest }) {
            records.days.removeAll { $0.startOfDay(in:calendar) < earliest }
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
        let calendar = Calendar.current
        let today = calendar.startOfDay(for:Date())
        let index: Int
        if let existing = records.days.firstIndex(where:{ $0.startOfDay(in:calendar) == today }) {
            index = existing
        } else {
            records.days.insert(UsageDay(today,calendar:calendar),at:0)
            index = 0
        }
        meter.record(response,into:&records.days[index],profile:app.activeProfile?.name ?? "—")
        if records.shouldAlert(budgetGB:preferences.budgetGB,on:today,calendar:calendar) {
            records.days[index].warnedBudgetGB = preferences.budgetGB
            app.notice = L10n.t("nm.budgetReached")
            event(L10n.t("nm.budgetReached"),kind:.warning)
        }
        dirty = true
    }
    private func recordNetworkChange(_ app: AppStore) {
        guard let route = app.network.lastRouteSnapshot,route != lastRoute else { return }
        lastRoute = route
        event(L10n.t("nm.network") + " · " + (route.primaryInterface ?? "—"),kind:.network)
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
