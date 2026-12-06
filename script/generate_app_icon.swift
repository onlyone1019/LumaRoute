import AppKit
import CoreGraphics
import SwiftUI

// Generate the 1024x1024 macOS app icon (Option B — Dimensional Glass) into Resources/AppIcon/LumaRoute-icon.png.
let root = URL(fileURLWithPath: CommandLine.arguments[0])
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let outputURL = root.appendingPathComponent("Resources/AppIcon/LumaRoute-icon.png")

let colorSpace = CGColorSpaceCreateDeviceRGB()
let nodeCenter = CGPoint(x: 722, y: 310)

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [r / 255.0, g / 255.0, b / 255.0, a])!
}

func makeSquirclePath(in rect: CGRect) -> CGPath {
    RoundedRectangle(cornerRadius: rect.width * 0.2237, style: .continuous).path(in: rect).cgPath
}

func makeRoutePath() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 302, y: 354))
    p.addLine(to: CGPoint(x: 302, y: 646))
    p.addCurve(to: CGPoint(x: 372, y: 714), control1: CGPoint(x: 302, y: 694), control2: CGPoint(x: 324, y: 714))
    p.addLine(to: CGPoint(x: 468, y: 714))
    p.addCurve(to: CGPoint(x: 568, y: 584), control1: CGPoint(x: 534, y: 714), control2: CGPoint(x: 568, y: 666))
    p.addCurve(to: nodeCenter, control1: CGPoint(x: 568, y: 454), control2: CGPoint(x: 656, y: 396))
    return p
}

let size = 1024
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
rep.size = NSSize(width: size, height: size)

NSGraphicsContext.saveGraphicsState()
let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = nsCtx
let ctx = nsCtx.cgContext
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)
ctx.interpolationQuality = .high
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

let bodyRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = makeSquirclePath(in: bodyRect)

// 1. Standard macOS outer drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 16), blur: 28, color: rgba(3, 12, 48, 0.36))
ctx.addPath(squircle)
ctx.setFillColor(rgba(6, 44, 148, 1.0))
ctx.fillPath()
ctx.restoreGState()

// 2. Squircle background, ambient glow, and inner rim highlight
ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()

let bgGrad = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(20, 108, 246), rgba(8, 60, 192), rgba(4, 24, 94)] as CFArray,
    locations: [0.0, 0.52, 1.0]
)!
ctx.drawLinearGradient(
    bgGrad,
    start: CGPoint(x: 300, y: 100),
    end: CGPoint(x: 720, y: 924),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)

let ambient = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(42, 228, 255, 0.44), rgba(18, 152, 255, 0.16), rgba(10, 80, 220, 0.0)] as CFArray,
    locations: [0.0, 0.42, 1.0]
)!
ctx.drawRadialGradient(ambient, startCenter: nodeCenter, startRadius: 0, endCenter: nodeCenter, endRadius: 370, options: [])

let topLight = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(140, 210, 255, 0.22), rgba(140, 210, 255, 0.0)] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawRadialGradient(
    topLight,
    startCenter: CGPoint(x: 330, y: 120),
    startRadius: 0,
    endCenter: CGPoint(x: 330, y: 120),
    endRadius: 500,
    options: []
)

// Cyan-kissed inner rim highlight
ctx.saveGState()
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
ctx.addPath(squircle)
ctx.setLineWidth(6.5)
ctx.setStrokeColor(rgba(255, 255, 255, 1.0))
ctx.strokePath()
ctx.setBlendMode(.sourceIn)
let rimGrad = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(165, 240, 255, 0.62), rgba(140, 205, 255, 0.22), rgba(80, 150, 255, 0.0)] as CFArray,
    locations: [0.0, 0.42, 1.0]
)!
ctx.drawLinearGradient(
    rimGrad,
    start: CGPoint(x: 680, y: 100),
    end: CGPoint(x: 420, y: 924),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)
ctx.endTransparencyLayer()
ctx.restoreGState()

// 3. Unified porcelain-white route + node collar
let outerR: CGFloat = 100
let innerR: CGFloat = 62
let outerCircleRect = CGRect(x: nodeCenter.x - outerR, y: nodeCenter.y - outerR, width: outerR * 2, height: outerR * 2)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 18), blur: 28, color: rgba(2, 14, 62, 0.50))
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
ctx.setStrokeColor(rgba(255, 255, 255, 1.0))
ctx.setFillColor(rgba(255, 255, 255, 1.0))
ctx.setLineWidth(142)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.addPath(makeRoutePath())
ctx.strokePath()
ctx.fillEllipse(in: outerCircleRect)

ctx.setBlendMode(.sourceAtop)
let porcelainGrad = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(255, 255, 255), rgba(243, 250, 255), rgba(208, 231, 255)] as CFArray,
    locations: [0.0, 0.56, 1.0]
)!
ctx.drawLinearGradient(
    porcelainGrad,
    start: CGPoint(x: 420, y: 210),
    end: CGPoint(x: 560, y: 790),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)
let bounce = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(125, 245, 255, 0.30), rgba(125, 245, 255, 0.0)] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawRadialGradient(bounce, startCenter: nodeCenter, startRadius: 54, endCenter: nodeCenter, endRadius: 165, options: [])
ctx.endTransparencyLayer()
ctx.restoreGState()

// 4. Luminous glass cyan orb
let orbRect = CGRect(x: nodeCenter.x - innerR, y: nodeCenter.y - innerR, width: innerR * 2, height: innerR * 2)
ctx.saveGState()
ctx.addEllipse(in: orbRect)
ctx.clip()
let glassOrb = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(182, 254, 255), rgba(28, 218, 255), rgba(0, 134, 240)] as CFArray,
    locations: [0.0, 0.44, 1.0]
)!
ctx.drawRadialGradient(
    glassOrb,
    startCenter: CGPoint(x: nodeCenter.x - 18, y: nodeCenter.y - 22),
    startRadius: 4,
    endCenter: nodeCenter,
    endRadius: innerR * 1.12,
    options: [.drawsAfterEndLocation]
)
let glint = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(255, 255, 255, 0.68), rgba(255, 255, 255, 0.0)] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawRadialGradient(
    glint,
    startCenter: CGPoint(x: nodeCenter.x - 20, y: nodeCenter.y - 24),
    startRadius: 2,
    endCenter: CGPoint(x: nodeCenter.x - 20, y: nodeCenter.y - 24),
    endRadius: 30,
    options: []
)
ctx.restoreGState()

ctx.restoreGState()
NSGraphicsContext.restoreGraphicsState()

guard let data = rep.representation(using: .png, properties: [:]) else {
    fatalError("Failed to encode PNG")
}
try data.write(to: outputURL)
print("Generated \(outputURL.path): \(size)x\(size)")
