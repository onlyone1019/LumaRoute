import AppKit
import CoreGraphics

// Render the pure-vector LumaRoute menu bar template icon at 18x18 (@1x) and 36x36 (@2x).
let root = URL(fileURLWithPath: CommandLine.arguments[0])
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let folder = root.appendingPathComponent("Resources/MenuBar")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func drawVectorLumaRoute(in ctx: CGContext) {
    let node = CGPoint(x: 13.6, y: 4.5)
    let route = CGMutablePath()
    route.move(to: CGPoint(x: 4.0, y: 5.5))
    route.addLine(to: CGPoint(x: 4.0, y: 12.3))
    route.addCurve(to: CGPoint(x: 5.7, y: 14.0), control1: CGPoint(x: 4.0, y: 13.5), control2: CGPoint(x: 4.5, y: 14.0))
    route.addLine(to: CGPoint(x: 7.9, y: 14.0))
    route.addCurve(to: CGPoint(x: 10.2, y: 11.0), control1: CGPoint(x: 9.4, y: 14.0), control2: CGPoint(x: 10.2, y: 12.9))
    route.addCurve(to: node, control1: CGPoint(x: 10.2, y: 7.9), control2: CGPoint(x: 12.1, y: 6.6))

    let outerR: CGFloat = 2.85
    let innerR: CGFloat = 1.35

    ctx.saveGState()
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.setStrokeColor(NSColor.black.cgColor)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.setLineWidth(2.65)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.addPath(route)
    ctx.strokePath()
    ctx.fillEllipse(in: CGRect(x: node.x - outerR, y: node.y - outerR, width: outerR * 2, height: outerR * 2))
    ctx.setBlendMode(.clear)
    ctx.fillEllipse(in: CGRect(x: node.x - innerR, y: node.y - innerR, width: innerR * 2, height: innerR * 2))
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

for scale in [1, 2] {
    let pixels = 18 * scale
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    drawVectorLumaRoute(in: ctx)
    NSGraphicsContext.restoreGraphicsState()
    rep.size = NSSize(width: 18, height: 18)
    let name = "LumaRoute-menu-icon" + (scale == 1 ? "" : "@2x") + ".png"
    try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    print("Generated \(name): \(pixels)x\(pixels), pure vector template")
}
