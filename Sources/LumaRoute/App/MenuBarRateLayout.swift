import AppKit

/// Keep the status-item footprint stable across digit counts and rate units.
@MainActor enum MenuBarRateLayout {
    static let font = NSFont.menuBarFont(ofSize:9)
    static let textOrigin:CGFloat = 24 // 3-point inset + 18-point icon + 3-point minimum gap.
    static let trailingInset:CGFloat = 2
    private static let units = ["B/s","K/s","M/s","G/s","T/s","P/s","E/s"]
    static let width:CGFloat = {
        let samples = units.flatMap { unit in ["999"+unit,"9.9"+unit] }
        let textWidth = samples.map { ($0 as NSString).size(withAttributes:[.font:font]).width }.max() ?? 0
        return ceil(textOrigin+textWidth+trailingInset)
    }()
    static func format(_ bytes:Int64)->String {
        guard bytes > 0 else { return "0KB/s" }
        var value = Double(bytes)
        var unit = 0
        // Promote before rounding could create a fourth integer digit.
        while value >= 999.5 && unit < units.count-1 { value /= 1024; unit += 1 }
        return String(format:unit > 0 && value < 9.95 ? "%.1f":"%.0f",value)+units[unit]
    }
    static let defaultIcon:NSImage = {
        let image = NSImage(size:NSSize(width:18,height:18),flipped:true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let node = CGPoint(x:13.6,y:4.5)
            let route = CGMutablePath()
            route.move(to:CGPoint(x:4.0,y:5.5))
            route.addLine(to:CGPoint(x:4.0,y:12.3))
            route.addCurve(to:CGPoint(x:5.7,y:14.0),control1:CGPoint(x:4.0,y:13.5),control2:CGPoint(x:4.5,y:14.0))
            route.addLine(to:CGPoint(x:7.9,y:14.0))
            route.addCurve(to:CGPoint(x:10.2,y:11.0),control1:CGPoint(x:9.4,y:14.0),control2:CGPoint(x:10.2,y:12.9))
            route.addCurve(to:node,control1:CGPoint(x:10.2,y:7.9),control2:CGPoint(x:12.1,y:6.6))
            let outerR:CGFloat = 2.85, innerR:CGFloat = 1.35
            ctx.saveGState()
            ctx.beginTransparencyLayer(auxiliaryInfo:nil)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.setLineWidth(2.65)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(route)
            ctx.strokePath()
            ctx.fillEllipse(in:CGRect(x:node.x-outerR,y:node.y-outerR,width:outerR*2,height:outerR*2))
            ctx.setBlendMode(.clear)
            ctx.fillEllipse(in:CGRect(x:node.x-innerR,y:node.y-innerR,width:innerR*2,height:innerR*2))
            ctx.endTransparencyLayer()
            ctx.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }()
    static func image(up:String,down:String,icon:NSImage?,connected:Bool,showSpeed:Bool)->NSImage {
        let width:CGFloat = showSpeed ? self.width:25
        let attributes:[NSAttributedString.Key:Any] = [.font:font,.foregroundColor:NSColor.black]
        let image = NSImage(size:NSSize(width:width,height:22),flipped:false) { _ in
            icon?.draw(in:NSRect(x:3,y:2,width:18,height:18),from:.zero,operation:.sourceOver,fraction:connected ? 1:0.5)
            if showSpeed {
                for (value,y) in [(up,CGFloat(11)),(down,CGFloat(1))] {
                    let text = value as NSString
                    let textWidth = text.size(withAttributes:attributes).width
                    text.draw(at:NSPoint(x:width-trailingInset-textWidth,y:y),withAttributes:attributes)
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
