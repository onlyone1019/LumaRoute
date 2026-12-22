import AppKit
import SwiftUI

/// Keep quick return navigation warm; reclaim inactive live-data pages after idle.
/// The bridge owns view lifetime; AppStore still owns navigation and business data.
struct PageHostView: NSViewRepresentable {
    @EnvironmentObject var store: AppStore
    func makeNSView(context: Context) -> PageContainerView { PageContainerView() }
    func updateNSView(_ view: PageContainerView,context: Context) {
        view.show(store.page,store:store,appearance:store.database.settings.appearance)
    }
}

@MainActor final class PageContainerView: NSView {
    private var pages: [AppPage:NSHostingView<AnyView>] = [:]
    private var current: AppPage?
    private weak var owner: AppStore?
    private var evictionTask: Task<Void,Never>?
    private var scrollPositions: [AppPage:NSPoint] = [:]
    private var connectionColumnWidths: [CGFloat] = []
    private(set) var logsState = LogsPageState()
    private(set) var connectionsState = ConnectionsPageState()
    deinit { evictionTask?.cancel() }
    private func resolvedAppearance(_ value: String) -> NSAppearance? {
        switch value {
        case "dark": return NSAppearance(named: .darkAqua)
        case "light": return NSAppearance(named: .aqua)
        default: return nil
        }
    }
    func show(_ page: AppPage,store: AppStore,appearance: String) {
        let targetAppearance = resolvedAppearance(appearance)
        if owner !== store {
            evictionTask?.cancel()
            subviews.forEach { $0.removeFromSuperview() }
            pages.removeAll(); scrollPositions.removeAll(); connectionColumnWidths=[]
            logsState=LogsPageState(); connectionsState=ConnectionsPageState()
            current = nil; owner = store
        }
        if current == page {
            for hosted in pages.values where hosted.appearance?.name != targetAppearance?.name {
                hosted.appearance = targetAppearance
            }
            return
        }
        window?.makeFirstResponder(nil)
        if let current,let hosted=pages[current] {
            if current == .connections,let scroll=tableScrollView(in:hosted) {
                scrollPositions[current]=scroll.contentView.bounds.origin
                if let table=scroll.documentView as? NSTableView {
                    connectionColumnWidths=table.tableColumns.map(\.width)
                }
            } else if current == .logs,let scroll=scrollView(in:hosted) {
                scrollPositions[current]=scroll.contentView.bounds.origin
            }
        }
        subviews.forEach { $0.removeFromSuperview() }
        let hosted: NSHostingView<AnyView>
        let rebuilding = pages[page] == nil
        if let cached = pages[page] { hosted = cached }
        else {
            hosted = NSHostingView(rootView:AnyView(HostedPage(page:page,logsState:logsState,connectionsState:connectionsState).environmentObject(store)))
            // The outer SwiftUI layout supplies our bounds. Avoid measuring
            // each page at minimum, ideal and maximum sizes on every switch.
            hosted.sizingOptions = []
            hosted.autoresizingMask = [.width,.height]
            pages[page] = hosted
        }
        if hosted.appearance?.name != targetAppearance?.name {
            hosted.appearance = targetAppearance
        }
        hosted.frame = bounds
        addSubview(hosted)
        current = page
        if rebuilding,let origin=scrollPositions[page],page == .connections || (page == .logs && !logsState.autoScroll) {
            hosted.layoutSubtreeIfNeeded()
            if let scroll=(page == .connections ? tableScrollView(in:hosted) : scrollView(in:hosted)) {
                if page == .connections,let table=scroll.documentView as? NSTableView {
                    for (column,width) in zip(table.tableColumns,connectionColumnWidths) { column.width=width }
                }
                scroll.contentView.scroll(to:origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        evictionTask?.cancel()
        evictionTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds:60_000_000_000) } catch { return }
            self?.releaseInactivePages()
        }
    }
    func releaseInactivePages() {
        // Editing pages stay intact so drafts, expanded groups and focus survive.
        // Session state and running checks outlive their rendering trees.
        if current != .checks { pages.removeValue(forKey:.checks) }
        if current != .logs && !logsState.exporting { pages.removeValue(forKey:.logs) }
        if current != .connections && connectionsState.routingRule == nil { pages.removeValue(forKey:.connections) }
    }
    private func tableScrollView(in view:NSView) -> NSScrollView? {
        if let scroll=view as? NSScrollView,scroll.documentView is NSTableView { return scroll }
        return view.subviews.lazy.compactMap { self.tableScrollView(in:$0) }.first
    }
    private func scrollView(in view:NSView) -> NSScrollView? {
        if let scroll=view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in:$0) }.first
    }
    override func layout() {
        super.layout()
        if let hosted = subviews.first,hosted.frame != bounds { hosted.frame = bounds }
    }
}

private struct HostedPage: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var systemColorScheme
    let page: AppPage
    let logsState: LogsPageState
    let connectionsState: ConnectionsPageState
    var body: some View {
        Group {
            switch page {
            case .overview: OverviewPage()
            case .subscriptions: SubscriptionsPage()
            case .proxies: ProxiesPage()
            case .scenes: ScenesPage(model:store.management)
            case .statistics: StatisticsPage(model:store.management)
            case .checks: ServiceChecksPage(model:store.serviceChecks)
            case .connections: ConnectionsPage(state:connectionsState)
            case .rules: RulesPage()
            case .logs: LogsPage(state:logsState)
            case .settings: SettingsPage()
            }
        }
        .controlSize(.large)
        .environment(\.colorScheme,store.database.settings.appearance == "light" ? .light:store.database.settings.appearance == "dark" ? .dark:systemColorScheme)
    }
}
