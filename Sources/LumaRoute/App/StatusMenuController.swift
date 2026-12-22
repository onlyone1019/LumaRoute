import AppKit
import Combine
import OSLog
import LumaRouteCore

/// AppKit owns the menu presentation; AppStore remains the single source of proxy state.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private weak var store: AppStore?
    private let openMainWindow: () -> Void
    private let statusItem = NSStatusBar.system.statusItem(withLength:72)
    private let menu = NSMenu(title:"LumaRoute")
    private var observation: AnyCancellable?
    private var buttonUpdatePending = false
    private var buttonSignature = ""
    private let menuLogger = Logger(subsystem:"app.lumaroute.desktop",category:"MenuBar")
    private var columns: [ObjectIdentifier:(String,String,CGFloat)] = [:]
    private struct MenuContent {
        var stateUpdates: [(AppStore)->Void] = []
        var benchmarkItems: [NSMenuItem] = []
        var nodeItems: [(NSMenuItem,String)] = []
    }
    private var contents: [ObjectIdentifier:MenuContent] = [:]
    // Freeze membership for a root-menu session; live values still come from AppStore.
    private var groupMenus: [ObjectIdentifier:ProxyNode] = [:]
    private struct GroupShape: Equatable {
        let name: String
        let type: String
        let members: [String]
        let kinds: [String]
    }
    private struct ProfileShape: Equatable { let id: UUID; let name: String; let remote: Bool }
    private struct MenuShape: Equatable {
        let temporary: Int
        let groups: [GroupShape]
        let profiles: [ProfileShape]
        let core: String
        let mixedPort: Int
        let controllerPort: Int
    }
    private var shape: MenuShape?
    private struct ShortKey: Hashable { let text:String; let width:CGFloat }
    private var shortCache: [ShortKey:String] = [:]
    private var highlightedItems: [ObjectIdentifier:NSMenuItem] = [:]
    private var columnHighlights: Set<ObjectIdentifier> = []
    private var openMenus = Set<ObjectIdentifier>()
    private var trackingTimer: Timer?
    private var showSpeed: Bool {
        UserDefaults.standard.object(forKey:"menuBarShowSpeed") as? Bool ?? true
    }
    private let icon = MenuBarRateLayout.defaultIcon

    init(store:AppStore,openMainWindow:@escaping ()->Void) {
        self.store = store; self.openMainWindow = openMainWindow
        super.init()
        menu.autoenablesItems = false; menu.delegate = self
        statusItem.menu = menu
        statusItem.button?.setAccessibilityLabel("LumaRoute")
        observation = store.objectWillChange.merge(with:store.menuStateDidChange).sink { [weak self] _ in self?.scheduleButtonUpdate() }
        updateButton()
    }

    private func scheduleButtonUpdate() {
        guard !buttonUpdatePending else { return }
        buttonUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            self?.buttonUpdatePending = false
            self?.updateButton()
        }
    }

    private func updateButton() {
        guard let store else { return }
        let up = MenuBarRateLayout.format(store.traffic.up), down = MenuBarRateLayout.format(store.traffic.down)
        let signature = "\(showSpeed):\(store.connected):\(up):\(down):\(store.activeNode):\(store.coreReady)"
        guard signature != buttonSignature else { return }
        buttonSignature = signature
        let width:CGFloat = showSpeed ? MenuBarRateLayout.width:25
        if statusItem.length != width {
            statusItem.length = width
            menuLogger.info("Status item width changed: \(width) showSpeed=\(self.showSpeed)")
        }
        let image = MenuBarRateLayout.image(up:up,down:down,icon:self.icon,connected:store.connected,showSpeed:showSpeed)
        statusItem.button?.image = image
        statusItem.button?.imageScaling = .scaleNone
        statusItem.button?.toolTip = L10n.f("menubar.tooltip", store.connected ? L10n.t("status.network_active") : L10n.t("status.network_inactive"), up, down, L10n.displayGroupName(store.activeNode))
    }

    func menuNeedsUpdate(_ menu:NSMenu) {
        guard let store else { return }
        if menu !== self.menu {
            let id=ObjectIdentifier(menu)
            if let group=groupMenus[id],contents[id] == nil {
                contents[id]=MenuContent()
                populateGroup(group,in:menu,store:store,enabled:store.coreReady && !store.busy)
            }
            refreshContents(of:menu)
            return
        }
        let groups = store.groups
        let next = MenuShape(temporary:store.management.rules(for:store.database.activeProfileID).count,groups:groups.map { GroupShape(name:$0.name,type:$0.type,members:$0.all ?? [],kinds:($0.all ?? []).map { store.proxies[$0]?.type ?? "" }) },profiles:store.database.profiles.map { ProfileShape(id:$0.id,name:$0.name,remote:$0.isRemote) },core:store.coreVersion,mixedPort:store.database.settings.mixedPort,controllerPort:store.database.settings.controllerPort)
        if shape == next || !openMenus.isEmpty { refreshMenuState(); return }
        shape = next
        menu.removeAllItems(); columns.removeAll(); contents.removeAll(); groupMenus.removeAll()
        shortCache.removeAll(); highlightedItems.removeAll(); columnHighlights.removeAll()
        let ready = store.coreReady && !store.busy
        let toggleItem = add(store.connected ? L10n.t("action.pause_connection") : L10n.t("action.connect"),key:"p",enabled:store.connected || (ready && store.activeProfile != nil)) { store.toggleConnection() }
        toggleItem.keyEquivalentModifierMask = [.command,.shift]
        track(toggleItem) { item,store in
            item.title = store.connected ? L10n.t("action.pause_connection") : L10n.t("action.connect")
            item.isEnabled = store.connected || (store.coreReady && !store.busy && store.activeProfile != nil)
        }
        if next.temporary > 0 {
            add(L10n.t("nm.session")+" · "+String(next.temporary)+"…") { [weak self] in
                self?.show(.rules)
                self?.store?.showingSessionRoutes = true
            }
        }
        let mode = NSMenu(title:L10n.t("menubar.outbound_mode")); mode.autoenablesItems = false
        for (value,title,key) in [(RouteMode.global,L10n.t("menubar.mode.global"),"g"),(.rule,L10n.t("menubar.mode.rule"),"r"),(.direct,L10n.t("menubar.mode.direct"),"d")] {
            let item = add(title,to:mode,key:key,enabled:ready,checked:store.database.settings.mode == value) { store.setMode(value) }
            track(item) { item,store in item.isEnabled = store.coreReady && !store.busy; item.state = store.database.settings.mode == value ? .on:.off }
            item.keyEquivalentModifierMask = .option
        }
        let modeItem = submenu(L10n.f("menubar.outbound_mode_value", store.database.settings.mode.label),menu:mode)
        track(modeItem) { item,store in item.title = L10n.f("menubar.outbound_mode_value", store.database.settings.mode.label) }
        menu.addItem(.separator())
        if groups.count > 6 {
            for group in groups.prefix(5) { addGroup(group,store:store) }
            let extra = NSMenu(title:L10n.t("menubar.more_groups")); extra.autoenablesItems = false
            for group in groups.dropFirst(5) { addGroup(group,store:store,to:extra) }
            submenu(L10n.f("menubar.more_groups_count", groups.count - 5),menu:extra)
        } else {
            for group in groups { addGroup(group,store:store) }
        }
        if !groups.isEmpty { menu.addItem(.separator()) }
        let proxyItem = add(L10n.t("menubar.set_system_proxy"),key:"s",enabled:ready,checked:store.database.settings.systemProxy) { store.setNetwork(systemProxy:!store.database.settings.systemProxy) }
        track(proxyItem) { item,store in item.isEnabled = store.coreReady && !store.busy; item.state = store.database.settings.systemProxy ? .on:.off }
        let tunItem = add(L10n.t("menubar.tun_mode"),key:"e",enabled:ready,checked:store.database.settings.tun) { store.setNetwork(tun:!store.database.settings.tun) }
        track(tunItem) { item,store in item.isEnabled = store.coreReady && !store.busy; item.state = store.database.settings.tun ? .on:.off }
        add(L10n.t("menubar.copy_shell_command"),key:"c") {
            let port = store.database.settings.mixedPort
            let command = "export https_proxy=http://127.0.0.1:\(port) http_proxy=http://127.0.0.1:\(port) all_proxy=socks5h://127.0.0.1:\(port);"
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(command,forType:.string)
        }
        menu.addItem(.separator())
        let launchItem = add(L10n.t("menubar.launch_at_login"),enabled:!store.busy,checked:store.database.settings.autoLaunch) {
            store.perform { var settings = store.database.settings; settings.autoLaunch.toggle(); try await store.saveSettings(settings) }
        }
        track(launchItem) { item,store in item.isEnabled = !store.busy; item.state = store.database.settings.autoLaunch ? .on:.off }
        let speedItem = add(L10n.t("menubar.show_speed"),checked:showSpeed) { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(!self.showSpeed,forKey:"menuBarShowSpeed")
            self.updateButton()
        }
        track(speedItem) { item,_ in item.state = (UserDefaults.standard.object(forKey:"menuBarShowSpeed") as? Bool ?? true) ? .on:.off }
        menu.addItem(.separator())
        addBenchmark(key:"t",enabled:ready && !store.testRunning) { [weak self] in
            guard let self else { return }; store.testNodes(self.testableNodes(store:store))
        }
        add(L10n.t("menubar.dashboard"),key:"d") { [weak self] in self?.show(.overview) }
        let connections = add(L10n.t("menubar.connections"),key:"d") { [weak self] in self?.show(.connections) }
        connections.keyEquivalentModifierMask = [.shift,.command]
        menu.addItem(.separator())
        addConfiguration(store:store,enabled:ready)
        add(L10n.t("menubar.more_settings"),key:",") { [weak self] in self?.show(.settings) }
        let updateItem = add(L10n.t("menu.check_updates"),enabled:!store.checkingAppUpdate) { [weak self] in
            store.settingsTab = "更新与备份"; self?.show(.settings)
            Task { await store.checkAppUpdate() }
        }
        track(updateItem) { item,store in item.isEnabled = !store.checkingAppUpdate }
        addHelp(store:store)
        add(L10n.t("menubar.quit"),key:"q") { NSApp.terminate(nil) }
        refreshMenuState()
    }

    private func addGroup(_ group:ProxyNode,store:AppStore,to target:NSMenu? = nil) {
        let displayGroup = L10n.displayGroupName(group.name)
        let choices = NSMenu(title:displayGroup); choices.autoenablesItems = false; choices.delegate = self
        // Reserve the complete latency column, including its unit and trailing inset.
        choices.minimumWidth = 324
        groupMenus[ObjectIdentifier(choices)]=group
        let item = submenu(short(displayGroup,width:120),menu:choices,to:target)
        item.toolTip = displayGroup+" → "+store.selectionChain(for:group)
        setColumns(item,primary:short(displayGroup,width:100),secondary:short(group.now.map(L10n.displayGroupName) ?? L10n.t("status.not_selected"),width:100),columnEnd:210)
        track(item) { [weak self] item,store in
            guard let self,let live = store.proxies[group.name] else { return }
            let liveDisplay = L10n.displayGroupName(live.name)
            item.toolTip = liveDisplay+" → "+store.selectionChain(for:live)
            self.setColumns(item,primary:self.short(liveDisplay,width:100),secondary:self.short(live.now.map(L10n.displayGroupName) ?? L10n.t("status.not_selected"),width:100),columnEnd:210,highlighted:item.isHighlighted)
        }
    }

    private func populateGroup(_ group:ProxyNode,in choices:NSMenu,store:AppStore,enabled:Bool) {
        let measurable = testableNodes(store:store,names:group.all ?? [])
        if !measurable.isEmpty {
            addBenchmark(to:choices,enabled:enabled && !store.testRunning) { [weak self] in
                guard let self else { return }; store.testNodes(self.testableNodes(store:store,names:store.proxies[group.name]?.all ?? []))
            }
            choices.addItem(.separator())
        }
        if ["URLTest","Fallback"].contains(group.type) {
            let automatic = add(L10n.t("menubar.auto_select"),to:choices,enabled:enabled,checked:group.fixed?.isEmpty != false) { store.resumeAuto(group:group.name) }
            track(automatic) { item,store in item.isEnabled = store.coreReady && !store.busy; item.state = store.proxies[group.name]?.fixed?.isEmpty != false ? .on:.off }
            choices.addItem(.separator())
        }
        let selectable = ["Selector","URLTest","Fallback"].contains(group.type)
        for name in group.all ?? [] {
            let node = store.proxies[name]
            let displayName = L10n.displayGroupName(name)
            let item = add(short(displayName,width:230),to:choices,enabled:enabled && selectable,checked:group.now == name) { store.select(group:group.name,node:name) }
            track(item) { item,store in item.isEnabled = store.coreReady && !store.busy && selectable; item.state = store.proxies[group.name]?.now == name ? .on:.off }
            item.toolTip = displayName
            if let node, !node.isGroup {
                contents[ObjectIdentifier(choices),default:MenuContent()].nodeItems.append((item,name))
                let detail = node.delay.map { "\($0)\u{00A0}ms" } ?? (node.alive == false ? L10n.t("status.timeout") : "")
                if !detail.isEmpty { setColumns(item,primary:short(displayName,width:210),secondary:detail) }
                item.toolTip = detail.isEmpty ? displayName:displayName+" · "+detail
            }
        }
    }

    private func addConfiguration(store:AppStore,enabled:Bool) {
        let config = NSMenu(title:L10n.t("menubar.config")); config.autoenablesItems = false
        for profile in store.database.profiles {
            let item = add(short(profile.name,width:240),to:config,enabled:enabled,checked:profile.id == store.database.activeProfileID) {
                guard let current = store.database.profiles.first(where:{$0.id == profile.id}) else { return }
                store.perform { try await store.activate(current) }
            }
            track(item) { item,store in item.isEnabled = store.coreReady && !store.busy; item.state = store.database.activeProfileID == profile.id ? .on:.off }
            item.toolTip = profile.name
        }
        config.addItem(.separator())
        let reload = add(L10n.t("menubar.reload_config"),to:config,key:"r",enabled:enabled) { store.perform(L10n.t("busy.reloading_config")) { try await store.applyConfiguration() } }
        track(reload) { item,store in item.isEnabled = store.coreReady && !store.busy }
        add(L10n.t("menubar.manage_subscriptions"),to:config,key:"m") { [weak self] in self?.show(.subscriptions) }
        let update = add(L10n.t("menubar.update_all_subscriptions"),to:config,key:"u",enabled:!store.busy && store.canRefreshSubscriptions) { store.perform(L10n.t("busy.updating_all_subscriptions")) { try await store.updateAll() } }
        track(update) { item,store in item.isEnabled = !store.busy && store.canRefreshSubscriptions }
        submenu(L10n.t("menubar.config"),menu:config)
    }

    private func addHelp(store:AppStore) {
        let help = NSMenu(title:L10n.t("menubar.help")); help.autoenablesItems = false
        add(L10n.t("menubar.about"),to:help) { NSApp.orderFrontStandardAboutPanel(nil); NSApp.activate(ignoringOtherApps:true) }
        add(L10n.t("menubar.show_logs"),to:help,key:"l") { [weak self] in self?.show(.logs) }
        let ports = NSMenu(title:L10n.t("menubar.ports")); ports.autoenablesItems = false
        add("HTTP: \(store.database.settings.mixedPort)",to:ports,enabled:false) {}
        add("SOCKS: \(store.database.settings.mixedPort)",to:ports,enabled:false) {}
        add("API: \(store.database.settings.controllerPort)",to:ports,enabled:false) {}
        submenu(L10n.t("menubar.ports"),menu:ports,to:help)
        add(L10n.f("menubar.core_version", store.coreVersion),to:help,enabled:false) {}
        submenu(L10n.t("menubar.help"),menu:help)
    }

    private func testableNodes(store:AppStore,names:[String]? = nil)->[ProxyNode] {
        let candidates = names.map { $0.compactMap { store.proxies[$0] } } ?? Array(store.proxies.values)
        return candidates.filter { !$0.isGroup && !["Direct","Reject","RejectDrop","Pass","Compatible"].contains($0.type) }.sorted { $0.name < $1.name }
    }

    private func show(_ page:AppPage) {
        store?.page = page
        openMainWindow()
    }

    @discardableResult
    private func add(_ title:String,to target:NSMenu? = nil,key:String = "",enabled:Bool = true,checked:Bool = false,action:@escaping ()->Void)->NSMenuItem {
        let item = StatusActionItem(title:title,key:key,handler:action)
        item.isEnabled = enabled; item.state = checked ? .on:.off
        (target ?? menu).addItem(item)
        return item
    }
    @discardableResult
    private func submenu(_ title:String,menu child:NSMenu,to target:NSMenu? = nil)->NSMenuItem {
        let item = NSMenuItem(title:title,action:nil,keyEquivalent:"")
        child.delegate = self
        item.submenu = child; (target ?? menu).addItem(item)
        return item
    }

    private func short(_ value:String,width:CGFloat)->String {
        let key = ShortKey(text:value,width:width)
        if let cached = shortCache[key] { return cached }
        var text = String(value.replacingOccurrences(of:"\t",with:" ").replacingOccurrences(of:"\n",with:" ").prefix(30))
        let font = NSFont.menuFont(ofSize:0)
        while (text as NSString).size(withAttributes:[.font:font]).width > width && text.count > 1 { text.removeLast() }
        let result = text == value ? text:text+"…"
        if shortCache.count >= 2048 { shortCache.removeAll(keepingCapacity:true) }
        shortCache[key] = result
        return result
    }
    private func setColumns(_ item:NSMenuItem,primary:String,secondary:String,columnEnd:CGFloat = 270,highlighted:Bool = false) {
        let id = ObjectIdentifier(item)
        if let old = columns[id],old == (primary,secondary,columnEnd),columnHighlights.contains(id) == highlighted { return }
        columns[id] = (primary,secondary,columnEnd)
        if highlighted { columnHighlights.insert(id) } else { columnHighlights.remove(id) }
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment:.right,location:columnEnd,options:[:])]
        paragraph.lineBreakMode = .byClipping
        let title = NSMutableAttributedString(string:primary+"\t"+secondary,attributes:[.font:NSFont.menuFont(ofSize:0),.paragraphStyle:paragraph,.foregroundColor:highlighted ? NSColor.selectedMenuItemTextColor:NSColor.labelColor])
        title.addAttributes([.font:NSFont.menuFont(ofSize:11),.foregroundColor:highlighted ? NSColor.selectedMenuItemTextColor:NSColor.secondaryLabelColor],range:NSRange(location:primary.utf16.count+1,length:secondary.utf16.count))
        item.attributedTitle = title
    }
    func menu(_ menu:NSMenu,willHighlight item:NSMenuItem?) {
        let id = ObjectIdentifier(menu)
        let previous = highlightedItems[id]
        guard previous !== item else { return }
        for entry in [previous,item].compactMap({$0}) {
            let highlighted = entry === item
            (entry.view as? PersistentMenuActionView)?.menuHighlighted = highlighted
            if let (primary,secondary,columnEnd) = columns[ObjectIdentifier(entry)] { setColumns(entry,primary:primary,secondary:secondary,columnEnd:columnEnd,highlighted:highlighted) }
        }
        highlightedItems[id] = item
    }

    private func track(_ item:NSMenuItem,update:@escaping (NSMenuItem,AppStore)->Void) {
        guard let menu=item.menu else { return }
        contents[ObjectIdentifier(menu),default:MenuContent()].stateUpdates.append { store in update(item,store) }
    }
    @objc private func refreshMenuState() {
        guard let store else { return }
        // Eager command menus keep keyboard shortcuts current. Large node menus
        // only need work while visible; menuNeedsUpdate catches them up on entry.
        for (id,content) in contents where groupMenus[id] == nil || openMenus.contains(id) {
            for update in content.stateUpdates {
                #if PERFORMANCE_REGRESSION
                Probe.menuUpdates += 1
                #endif
                update(store)
            }
            refreshTrackingMenu(content,store:store)
        }
    }
    private func refreshContents(of menu:NSMenu) {
        guard let store,let content=contents[ObjectIdentifier(menu)] else { return }
        for update in content.stateUpdates {
            #if PERFORMANCE_REGRESSION
            Probe.menuUpdates += 1
            #endif
            update(store)
        }
        refreshTrackingMenu(content,store:store)
    }

    private func addBenchmark(to target:NSMenu? = nil,key:String = "",enabled:Bool,action:@escaping ()->Void) {
        let item = add(L10n.t("menubar.latency_test"),to:target,key:key,enabled:enabled,action:action)
        item.view = PersistentMenuActionView(shortcut:key.isEmpty ? "":"⌘T") { [weak self, weak item] in
            guard item?.isEnabled == true else { return }
            action()
            self?.refreshMenuState()
        }
        contents[ObjectIdentifier(target ?? menu),default:MenuContent()].benchmarkItems.append(item)
    }

    func menuWillOpen(_ menu:NSMenu) {
        openMenus.insert(ObjectIdentifier(menu))
        if trackingTimer == nil {
            let timer = Timer(timeInterval:0.15,target:self,selector:#selector(refreshMenuState),userInfo:nil,repeats:true)
            trackingTimer = timer
            RunLoop.main.add(timer,forMode:.common)
            RunLoop.main.add(timer,forMode:.eventTracking)
        }
        refreshMenuState()
    }
    func menuDidClose(_ menu:NSMenu) {
        self.menu(menu,willHighlight:nil)
        for item in menu.items { (item.view as? PersistentMenuActionView)?.menuHighlighted = false }
        openMenus.remove(ObjectIdentifier(menu))
        if menu === self.menu { openMenus.removeAll() }
        if openMenus.isEmpty { trackingTimer?.invalidate(); trackingTimer = nil }
    }
    private func refreshTrackingMenu(_ content:MenuContent,store:AppStore) {
        let title = store.testRunning ? L10n.f("menubar.testing_progress", store.testProgress, store.testTotal) : L10n.t("menubar.latency_test")
        for item in content.benchmarkItems {
            let enabled = store.coreReady && !store.busy && !store.testRunning
            if item.title != title || item.isEnabled != enabled {
                item.title = title; item.isEnabled = enabled; item.view?.needsDisplay = true
            }
        }
        // Update existing items, preserving the open submenu and its scroll position.
        for (item,name) in content.nodeItems {
            guard let node = store.proxies[name] else { continue }
            let detail = store.nodeErrors[name] != nil ? L10n.t("status.timeout") : node.delay.map { "\($0)\u{00A0}ms" } ?? (node.alive == false ? L10n.t("status.timeout") : "")
            let displayName = L10n.displayGroupName(name)
            let primary = short(displayName,width:210)
            if let old = columns[ObjectIdentifier(item)], old.0 == primary && old.1 == detail { continue }
            setColumns(item,primary:primary,secondary:detail,highlighted:item.isHighlighted)
            item.toolTip = detail.isEmpty ? displayName:displayName+" · "+detail
        }
    }
}

/// A view receives the click directly, so AppKit does not dismiss the menu as it
/// does after a regular menu-item action. Node selection still uses native actions.
#if PERFORMANCE_REGRESSION || MANAGEMENT_UI_CHECK
extension StatusMenuController {
    func testMenu() -> NSMenu { menuNeedsUpdate(menu); return menu }
    func testShow(at view: NSView) {
        menu.popUp(positioning:nil,at:NSPoint(x:20,y:view.bounds.height-20),in:view)
    }
    func testTick() { refreshMenuState() }
    var testTimerRunning: Bool { trackingTimer != nil }
    func testDispose() {
        trackingTimer?.invalidate()
        NSStatusBar.system.removeStatusItem(statusItem)
    }
}
#endif

@MainActor
private final class PersistentMenuActionView: NSView {
    private let shortcut:String
    private let handler:()->Void
    var menuHighlighted = false { didSet { if menuHighlighted != oldValue { needsDisplay = true } } }
    private let selection = NSVisualEffectView()
    private let titleLabel = NSTextField(labelWithString:"")
    private let shortcutLabel = NSTextField(labelWithString:"")
    init(shortcut:String,handler:@escaping ()->Void) {
        self.shortcut = shortcut; self.handler = handler
        super.init(frame:NSRect(x:0,y:0,width:220,height:22))
        autoresizingMask = [.width]
        selection.material = .selection; selection.state = .active
        selection.blendingMode = .behindWindow; selection.isEmphasized = true
        selection.wantsLayer = true; selection.layer?.cornerRadius = 4
        selection.layer?.masksToBounds = true; selection.isHidden = true
        addSubview(selection); addSubview(titleLabel); addSubview(shortcutLabel)
        titleLabel.font = .menuFont(ofSize:0); shortcutLabel.font = .menuFont(ofSize:0)
        shortcutLabel.stringValue = shortcut
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder:NSCoder) { fatalError("Constructed programmatically") }
    override func layout() {
        super.layout()
        selection.frame = bounds.insetBy(dx:4,dy:0)
        let keyWidth = shortcutLabel.intrinsicContentSize.width
        // Match the native menu's state/checkmark column before the title.
        titleLabel.frame = NSRect(x:28,y:1,width:bounds.width-keyWidth-50,height:20)
        shortcutLabel.frame = NSRect(x:bounds.width-18-keyWidth,y:1,width:keyWidth,height:20)
    }
    override func hitTest(_ point:NSPoint)->NSView? { super.hitTest(point) == nil ? nil:self }
    override func mouseUp(with event:NSEvent) {
        guard bounds.contains(convert(event.locationInWindow,from:nil)),enclosingMenuItem?.isEnabled == true else { return }
        handler()
    }
    override func accessibilityPerformPress()->Bool {
        guard enclosingMenuItem?.isEnabled == true else { return false }
        handler(); return true
    }
    override func draw(_ dirtyRect:NSRect) {
        guard let item = enclosingMenuItem else { return }
        let selected = item.isEnabled && menuHighlighted
        selection.isHidden = !selected
        let color:NSColor = !item.isEnabled ? .disabledControlTextColor:selected ? .selectedMenuItemTextColor:.labelColor
        titleLabel.stringValue = item.title
        titleLabel.textColor = color; shortcutLabel.textColor = color
        setAccessibilityLabel(item.title)
        setAccessibilityEnabled(item.isEnabled)
    }
}

@MainActor
private final class StatusActionItem: NSMenuItem {
    private let handler: ()->Void
    init(title:String,key:String,handler:@escaping ()->Void) {
        self.handler = handler
        super.init(title:title,action:#selector(invoke),keyEquivalent:key)
        target = self
    }
    required init(coder:NSCoder) { fatalError("StatusActionItem is constructed programmatically") }
    @objc private func invoke() { handler() }
}
