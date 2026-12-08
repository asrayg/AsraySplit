// Renders an AsraySplit app icon (1024×1024, opaque, no alpha channel).
// Usage: swift scripts/make-app-icon.swift <output.png> [default|sunset|ocean|midnight|classic]
//
// "default", "sunset", "ocean" and "midnight" draw the split-coin mark: one coin cut in two along a "/" with the
// halves pulled apart — a shared cost, split fairly. "classic" draws the original S-monogram.
// The styles are the icons people can pick in Settings → App icon (see AppIconPicker.swift); regenerate all of
// them with scripts/make-app-icons.sh.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
                                            CGFloat(hex & 0xFF) / 255, a])!
}

struct Style {
    let backdrop: [CGColor]   // dark → light, drawn bottom-left → top-right
    let near: CGColor         // upper-left half of the coin
    let far: CGColor          // lower-right half
    let glow: CGColor
}
let styles: [String: Style] = [
    // Brand emerald with a mint half: matches Color.brand in the app.
    "default": Style(backdrop: [rgb(0x03201A), rgb(0x0A5F45), rgb(0x16A673)],
                     near: rgb(0xFFFFFF), far: rgb(0x7CF5C4), glow: rgb(0x7CF5C4)),
    "sunset": Style(backdrop: [rgb(0x3A0A2A), rgb(0xC2304F), rgb(0xFF9A4A)],
                    near: rgb(0xFFFBF5), far: rgb(0xFFD66B), glow: rgb(0xFFD66B)),
    "ocean": Style(backdrop: [rgb(0x041A33), rgb(0x0A5F8C), rgb(0x22B8C9)],
                   near: rgb(0xFFFFFF), far: rgb(0x9CF7E6), glow: rgb(0x9CF7E6)),
    "midnight": Style(backdrop: [rgb(0x050608), rgb(0x14161C), rgb(0x2A2D36)],
                      near: rgb(0xF5F5F7), far: rgb(0x7CF5C4), glow: rgb(0x7CF5C4)),
    "classic": Style(backdrop: [rgb(0x12173D), rgb(0x40299E), rgb(0x7840DB)],
                     near: rgb(0xF5FFFA), far: rgb(0x8AFAC2), glow: rgb(0x8AFAC2)),
]
let styleName = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "default"
guard let style = styles[styleName] else { fatalError("unknown style \(styleName); use one of \(styles.keys.sorted())") }

// Backdrop: diagonal gradient plus a soft top-left sheen so the icon isn't flat on the home screen.
let backdrop = CGGradient(colorsSpace: space, colors: style.backdrop as CFArray, locations: [0, 0.55, 1])!
ctx.setFillColor(style.backdrop[0])
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
ctx.drawLinearGradient(backdrop, start: CGPoint(x: 60, y: 40), end: CGPoint(x: 980, y: 1000),
                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
let sheen = CGGradient(colorsSpace: space, colors: [rgb(0xFFFFFF, 0.16), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(sheen, startCenter: CGPoint(x: 230, y: 860), startRadius: 0,
                       endCenter: CGPoint(x: 230, y: 860), endRadius: 620, options: [])
let glow = CGGradient(colorsSpace: space, colors: [style.glow.copy(alpha: 0.22)!, style.glow.copy(alpha: 0)!] as CFArray,
                      locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 512), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 512), endRadius: 500, options: [])

if styleName == "classic" {
    // The original monogram: an S-shaped shared path with two endpoints and a split bar.
    ctx.setStrokeColor(style.near)
    ctx.setLineWidth(126); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: 321, y: 292))
    ctx.addCurve(to: CGPoint(x: 512, y: 512), control1: CGPoint(x: 715, y: 292), control2: CGPoint(x: 715, y: 512))
    ctx.addCurve(to: CGPoint(x: 703, y: 732), control1: CGPoint(x: 309, y: 512), control2: CGPoint(x: 309, y: 732))
    ctx.strokePath()
    ctx.setStrokeColor(style.far); ctx.setLineWidth(52)
    ctx.beginPath(); ctx.move(to: CGPoint(x: 302, y: 512)); ctx.addLine(to: CGPoint(x: 722, y: 512)); ctx.strokePath()
    ctx.setFillColor(style.far)
    for p in [CGPoint(x: 254, y: 512), CGPoint(x: 770, y: 512)] {
        ctx.fillEllipse(in: CGRect(x: p.x - 34, y: p.y - 34, width: 68, height: 68))
    }
} else {
    // The split coin. CoreGraphics' y axis points up, so "upper-left" has +y.
    let center = CGPoint(x: 512, y: 512)
    let radius: CGFloat = 292
    let gap: CGFloat = 60          // width of the cut
    let pull: CGFloat = 26         // how far each half slides away from the cut
    let normal = CGPoint(x: -1 / 2.squareRoot(), y: 1 / 2.squareRoot())   // points to the upper-left half
    let along = CGPoint(x: 1 / 2.squareRoot(), y: 1 / 2.squareRoot())     // the "/" cut

    func half(_ side: CGFloat, fill: CGColor, innerRing: CGColor) {
        let offset = CGPoint(x: normal.x * side * pull, y: normal.y * side * pull)
        let c = CGPoint(x: center.x + offset.x, y: center.y + offset.y)
        // Half-plane beyond the cut, on this side.
        let edge = CGPoint(x: c.x + normal.x * side * gap / 2, y: c.y + normal.y * side * gap / 2)
        let far: CGFloat = 2000
        let plane = CGMutablePath()
        plane.move(to: CGPoint(x: edge.x - along.x * far, y: edge.y - along.y * far))
        plane.addLine(to: CGPoint(x: edge.x + along.x * far, y: edge.y + along.y * far))
        plane.addLine(to: CGPoint(x: edge.x + along.x * far + normal.x * side * far, y: edge.y + along.y * far + normal.y * side * far))
        plane.addLine(to: CGPoint(x: edge.x - along.x * far + normal.x * side * far, y: edge.y - along.y * far + normal.y * side * far))
        plane.closeSubpath()
        let disc = CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2)

        // Drop shadow, then the face.
        ctx.saveGState()
        ctx.addPath(plane); ctx.clip()
        ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 40, color: rgb(0x000000, 0.35))
        ctx.setFillColor(fill)
        ctx.fillEllipse(in: disc)
        ctx.restoreGState()

        // An inner ring gives it the read of a coin rather than a plain circle.
        ctx.saveGState()
        ctx.addPath(plane); ctx.clip()
        ctx.setStrokeColor(innerRing)
        ctx.setLineWidth(18)
        ctx.strokeEllipse(in: disc.insetBy(dx: 58, dy: 58))
        ctx.restoreGState()
    }
    half(1, fill: style.near, innerRing: style.far.copy(alpha: 0.55)!)
    half(-1, fill: style.far, innerRing: style.near.copy(alpha: 0.45)!)
}

let url = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png")
let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, ctx.makeImage()!, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("could not write \(url.path)") }
