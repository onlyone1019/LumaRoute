import AppKit
import SwiftUI
import LumaRouteCore

struct CheckMatrix: NSViewRepresentable {
    let store: AppStore
    @ObservedObject var model: ServiceCheckManager
    let rows: [ProbeTarget]
    let columns: [ServiceCheck]

    func makeNSView(context:Context) -> CheckMatrixView { CheckMatrixView() }
    func updateNSView(_ view:CheckMatrixView,context:Context) {
        view.appearance = NSAppearance(named:context.environment.colorScheme == .dark ? .darkAqua : .aqua)
        view.update(self)
    }
}

private class MatrixPlane: NSView {
    override var isFlipped: Bool { true }
    override func scrollWheel(with event:NSEvent) {
        if let owner = superview as? CheckMatrixView { owner.scroll.scrollWheel(with:event) }
        else { super.scrollWheel(with:event) }
    }
}

private final class MatrixButton: NSButton {
    var key: CheckKey?
    struct Content: Equatable {
        let date: Date?
        let cached: Bool
        let pending: Bool
        let language: String
    }
    var content: Content?
    var service: ServiceCheck?
    var display: String?
    override var acceptsFirstResponder: Bool { isEnabled }
    override func keyDown(with event:NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { performClick(nil) }
        else { super.keyDown(with:event) }
    }

    init(_ owner:CheckMatrixView,action:Selector) {
        super.init(frame:.zero)
        self.target = owner
        self.action = action
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .exterior
        font = .systemFont(ofSize:12,weight:.medium)
    }
    required init?(coder:NSCoder) { fatalError() }

    func show(_ text:String,_ color:NSColor,_ label:String) {
        let identity = text + "\n" + label
        guard display != identity else { return }
        display = identity
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        attributedTitle = NSAttributedString(string:text,attributes:[
            .foregroundColor:color,.font:font!, .paragraphStyle:style
        ])
        toolTip = label
        setAccessibilityLabel(label)
    }
}

private extension ServiceCheck {
    var compactName: String {
        switch self {
        case .chatgpt: "ChatGPT"
        case .muse: "Muse"
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .studio: "AI Studio"
        case .prime: "Prime"
        case .youtube: "YouTube"
        case .mainland,.regional: L10n.t("check.short."+rawValue)
        case .bahamut: "Bahamut"
        default: title
        }
    }
}

@MainActor private final class MatrixRow {
    let name = NSTextField(labelWithString:"")
    let score = NSTextField(labelWithString:"")
    let line = NSBox()
    let fixedLine = NSBox()
    let cells: [MatrixButton]

    init(owner:CheckMatrixView,labels:NSView,body:NSView,count:Int) {
        cells = (0..<count).map { _ in MatrixButton(owner,action:#selector(CheckMatrixView.openResult)) }
        for button in cells { body.addSubview(button) }
        for label in [name,score] {
            label.lineBreakMode = .byTruncatingMiddle
            label.maximumNumberOfLines = 1
            labels.addSubview(label)
        }
        name.font = .systemFont(ofSize:13,weight:.medium)
        score.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        score.alignment = .center
        for ruler in [line,fixedLine] { ruler.boxType = .separator }
        labels.addSubview(fixedLine)
        body.addSubview(line)
    }

    func remove() {
        for view in [name,score,line,fixedLine] as [NSView] { view.removeFromSuperview() }
        for button in cells { button.removeFromSuperview() }
    }
}

/// Only the service area scrolls. The other two clipped planes read its bounds,
/// so there is no second scroll position to synchronize during live resize.
final class CheckMatrixView: NSView {
    override var isFlipped: Bool { true }
    let scroll = NSScrollView()
    private let body = MatrixPlane()
    private let labels = MatrixPlane()
    private let titles = MatrixPlane()
    private let corner = NSTextField(labelWithString:"")
    private lazy var total = MatrixButton(self,action:#selector(changeSort))
    private var headers = [MatrixButton]()
    private var visible = [Int:MatrixRow]()
    private var source: CheckMatrix?
    private var initialOrigin: CGPoint?
    private var popover: NSPopover?
    private weak var senderCell: MatrixButton?
    private var language = ""
    private var resizing = false
    private let frozen: CGFloat = 236
    private let header: CGFloat = 52
    private let height: CGFloat = 38
    private var width: CGFloat = 84

    override init(frame:NSRect) {
        super.init(frame:frame)
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = body
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self,selector:#selector(scrolled),
            name:NSView.boundsDidChangeNotification,object:scroll.contentView)
        titles.clipsToBounds = true
        labels.clipsToBounds = true
        corner.font = .systemFont(ofSize:12,weight:.semibold)
        for view in [scroll,titles,labels,corner,total] as [NSView] { addSubview(view) }
    }
    required init?(coder:NSCoder) { fatalError() }

    override func draw(_ dirtyRect:NSRect) {
        NSColor.labelColor.withAlphaComponent(0.045).setFill()
        NSRect(x:0,y:0,width:bounds.width,height:header).fill()
        NSColor.separatorColor.setFill()
        NSRect(x:frozen-1,y:0,width:1,height:bounds.height).fill()
    }

    func update(_ next:CheckMatrix) {
        if source == nil || source?.model.matrixOrigin != scroll.contentView.bounds.origin {
            initialOrigin = next.model.matrixOrigin
        }
        if source?.columns != next.columns {
            headers.forEach { $0.removeFromSuperview() }
            headers = next.columns.map { service in
                let button = MatrixButton(self,action:#selector(changeSort))
                button.service = service
                button.imagePosition = .imageAbove
                button.imageScaling = .scaleNone
                titles.addSubview(button)
                return button
            }
            visible.values.forEach { $0.remove() }
            visible.removeAll()
            if source != nil { initialOrigin = .zero }
        }
        if popover?.isShown == true, let key = senderCell?.key, !next.rows.contains(where:{ $0 == key.target }) ||
            !next.columns.contains(key.service) || next.model.results[key] == nil {
            popover?.performClose(nil)
        }
        source = next
        language = L10n.activeLanguageCode
        corner.stringValue = L10n.t("check.exit")
        let sort = next.model.sort
        let dark = appearance?.name == .darkAqua
        for button in [total] + headers {
            if let service = button.service {
                let icon = CheckServiceIcon.image(for:service,size:16,dark:dark)
                if button.image !== icon { button.image = icon }
            }
            let active = sort.service == button.service
            let name = button.service?.compactName ?? L10n.t("check.short.reachable")
            let title = button.service?.title ?? L10n.t("check.scoring")
            let arrow = active ? (sort.reversed ? " ↑" : " ↓") : ""
            let help = active ? title+" · "+L10n.t(sort.reversed ? "check.sortLast" : "check.sortFirst") : title
            button.show(name+arrow,active ? .controlAccentColor : .labelColor,help)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let source, bounds.width > frozen, bounds.height > header else { return }
        resizing = true
        let old = scroll.contentView.bounds
        let atEnd = old.minX > 0 && old.maxX >= body.bounds.width - 1
        let column = old.minX / width
        scroll.frame = NSRect(x:frozen,y:header,width:bounds.width-frozen,height:bounds.height-header)
        corner.frame = NSRect(x:12,y:(header-18)/2,width:137,height:18)
        total.frame = NSRect(x:150,y:0,width:86,height:header)
        // Spread the remainder across full columns to avoid a sliver of clipped text.
        let available = scroll.contentSize.width
        width = max(84,available / max(1,floor(available/84)))
        body.setFrameSize(NSSize(width:max(scroll.contentSize.width,width*CGFloat(headers.count)),
                                 height:max(scroll.contentSize.height,height*CGFloat(source.rows.count))))
        labels.frame = NSRect(x:0,y:header,width:frozen,height:scroll.contentSize.height)
        titles.frame = NSRect(x:frozen,y:0,width:scroll.contentSize.width,height:header)
        for (index,button) in headers.enumerated() {
            button.frame = NSRect(x:CGFloat(index)*width,y:6,width:width,height:header-10)
        }
        let clip = scroll.contentView
        let x = atEnd ? body.bounds.width-clip.bounds.width : column*width
        let rect = NSRect(origin:initialOrigin ?? CGPoint(x:x,y:old.minY),size:clip.bounds.size)
        initialOrigin = nil
        clip.scroll(to:clip.constrainBoundsRect(rect).origin)
        scroll.reflectScrolledClipView(clip)
        resizing = false
        render(refresh:true)
    }

    @objc private func scrolled() {
        if !resizing { render(refresh:false) }
    }

    private func render(refresh:Bool) {
        guard let source,scroll.contentSize.height > 0 else { return }
        let rect = scroll.contentView.bounds
        source.model.matrixOrigin = rect.origin
        titles.setBoundsOrigin(NSPoint(x:rect.minX,y:0))
        labels.setBoundsOrigin(NSPoint(x:0,y:rect.minY))
        let start = max(0,Int(rect.minY/height)-1)
        let end = min(source.rows.count,Int(rect.maxY/height)+2)
        let range = start..<max(start,end)
        var pool = visible.keys.filter { !range.contains($0) }.compactMap { visible.removeValue(forKey:$0) }
        for index in range {
            if !refresh && visible[index] != nil { continue }
            let row = visible[index] ?? pool.popLast() ??
                MatrixRow(owner:self,labels:labels,body:body,count:headers.count)
            visible[index] = row
            configure(row,index:index,source:source)
        }
        pool.forEach { $0.remove() }
        if let senderCell, senderCell.superview == nil { popover?.performClose(nil) }
    }

    private func configure(_ row:MatrixRow,index:Int,source:CheckMatrix) {
        let target = source.rows[index], model = source.model
        let y = CGFloat(index)*height
        let name = target.title
        if row.name.stringValue != name {
            row.name.stringValue = name
            row.name.toolTip = name
        }
        row.name.frame = NSRect(x:12,y:y+10,width:136,height:18)
        row.score.frame = NSRect(x:150,y:y+10,width:86,height:18)
        let score = "\(model.scores[target,default:0]) / \(model.services.count)"
        if row.score.stringValue != score { row.score.stringValue = score }
        row.line.frame = NSRect(x:0,y:y+height-1,width:body.bounds.width,height:1)
        row.fixedLine.frame = NSRect(x:0,y:y+height-1,width:frozen,height:1)
        for (column,service) in source.columns.enumerated() {
            let button = row.cells[column]
            let key = CheckKey(target:target,service:service)
            if senderCell === button && key != button.key { popover?.performClose(nil) }
            button.frame = NSRect(x:CGFloat(column)*width,y:y,width:width,height:height-1)
            let result = model.results[key]
            let content = MatrixButton.Content(date:result?.date,cached:model.reused.contains(key),
                                               pending:model.pending.contains(key),language:language)
            if button.key == key && button.content == content { continue }
            if button.key != key && window?.firstResponder === button { window?.makeFirstResponder(nil) }
            button.content = content
            button.key = key
            button.isEnabled = result != nil
            let title = name+" · "+service.title+" · "
            if let result {
                let status = result.verdict.status
                let token: String = switch status {
                case .reachable,.sample: "✓"
                case .network,.limited: "!"
                case .restricted: "×"
                default: "?"
                }
                let label = [status.title,result.verdict.region,result.milliseconds.map { "\($0) ms" },
                             content.cached ? L10n.t("check.cached") : nil]
                    .compactMap { $0 }.joined(separator:" · ")
                button.show(token+" "+L10n.t("check.short."+status.rawValue),NSColor(status.checkColor),title+label)
            } else {
                let state = content.pending ? "waiting" : "idle"
                button.show("— "+L10n.t("check.short."+state),.secondaryLabelColor,title+L10n.t("check."+state))
            }
        }
    }

    var presentedKey: CheckKey? { popover?.isShown == true ? senderCell?.key : nil }

    func closeDetails() {
        popover?.performClose(nil)
        if let senderCell, senderCell.window != nil { window?.makeFirstResponder(senderCell) }
    }

    @objc private func changeSort(_ button:MatrixButton) { source?.model.sortBy(button.service) }

    @objc fileprivate func openResult(_ button:MatrixButton) {
        guard let source,let key = button.key,let result = source.model.results[key] else { return }
        popover?.performClose(nil)
        let popup = NSPopover()
        popup.behavior = .transient
        popup.animates = false
        popup.contentViewController = NSHostingController(rootView:CheckDetail(
            store:source.store,model:source.model,key:key,result:result
        ) { [weak self] in self?.closeDetails() })
        popover = popup
        senderCell = button
        popup.show(relativeTo:button.bounds,of:button,preferredEdge:.maxY)
    }
}
