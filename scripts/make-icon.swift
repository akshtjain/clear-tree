// Draws the Clear Tree icon with CoreGraphics into an .iconset folder.
// Usage: swift scripts/make-icon.swift <out.iconset>
// Then:  iconutil -c icns <out.iconset> -o Resources/AppIcon.icns
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <out.iconset>\n".utf8))
    exit(2)
}
let outDir = CommandLine.arguments[1]
try? FileManager.default.removeItem(atPath: outDir)
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r / 255, g / 255, b / 255, a])!
}

/// Draws the icon on a 1024-unit canvas, scaled to `px` pixels.
func render(px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let gc = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = gc
    let ctx = gc.cgContext
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    // macOS icon grid: 824 square centred in 1024, corner radius about 185.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let path = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // Soft drop shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 24, color: rgb(0, 0, 0, 0.30))
    ctx.setFillColor(rgb(20, 90, 85))
    ctx.addPath(path)
    ctx.fillPath()
    ctx.restoreGState()

    // Green-teal gradient fill.
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [rgb(94, 196, 160), rgb(24, 112, 112)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Branching tree: a trunk rising from the bottom, three branches to the right.
    // Coordinates are y-up. The lowest branch is fading out (being cleared).
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    let white = { (a: CGFloat) in rgb(255, 255, 255, a) }
    let trunkX: CGFloat = 330
    let nodeR: CGFloat = 46

    func stroke(_ pts: [CGPoint], width: CGFloat, color: CGColor, dash: [CGFloat] = []) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineDash(phase: 0, lengths: dash)
        ctx.beginPath()
        ctx.move(to: pts[0])
        for p in pts.dropFirst() { ctx.addLine(to: p) }
        ctx.strokePath()
        ctx.restoreGState()
    }
    func node(_ c: CGPoint, color: CGColor, ring: Bool = false) {
        ctx.saveGState()
        if ring {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(22)
            ctx.strokeEllipse(in: CGRect(x: c.x - nodeR, y: c.y - nodeR, width: nodeR * 2, height: nodeR * 2))
        } else {
            ctx.setFillColor(color)
            ctx.fillEllipse(in: CGRect(x: c.x - nodeR, y: c.y - nodeR, width: nodeR * 2, height: nodeR * 2))
        }
        ctx.restoreGState()
    }

    let top = CGPoint(x: trunkX, y: 770)
    let bottom = CGPoint(x: trunkX, y: 270)
    let b1 = CGPoint(x: 700, y: 770)   // kept
    let b2 = CGPoint(x: 700, y: 560)   // kept
    let b3 = CGPoint(x: 700, y: 350)   // being cleared

    stroke([bottom, top], width: 38, color: white(1))
    // Kept branches: elbow from trunk, then run right.
    stroke([CGPoint(x: trunkX, y: 770), b1], width: 38, color: white(1))
    stroke([CGPoint(x: trunkX, y: 640), CGPoint(x: 450, y: 560), b2], width: 38, color: white(1))
    // Cleared branch: faded and dashed.
    stroke([CGPoint(x: trunkX, y: 430), CGPoint(x: 450, y: 350), CGPoint(x: 630, y: 350)], width: 38, color: rgb(150, 210, 195), dash: [8, 70])
    node(top, color: white(1))
    node(b1, color: white(1))
    node(b2, color: white(1))
    node(bottom, color: white(1))
    node(b3, color: rgb(150, 210, 195), ring: true)

    // Top sheen.
    let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: [rgb(255, 255, 255, 0.18), rgb(255, 255, 255, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 620), options: [])
    ctx.restoreGState()

    NSGraphicsContext.current = nil
    return rep.representation(using: .png, properties: [:])!
}

let sizes: [(name: String, px: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for s in sizes {
    try render(px: s.px).write(to: URL(fileURLWithPath: outDir).appendingPathComponent(s.name + ".png"))
}
print("wrote \(sizes.count) images to \(outDir)")
