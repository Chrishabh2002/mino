#!/usr/bin/env swift
// Generate Mino's macOS AppIcon.icns: the napping glass drop on a pale tile.
// The same drawing as assets/brand/mino-mark.svg (its 240 x 240 coordinates);
// CoreSVG paints that file's inner light solid white, so it is drawn here.
// Usage: swift app/scripts/make_icon.swift [output.icns]
import AppKit
import CoreGraphics
import Foundation

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "app/Resources/AppIcon.icns"

func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    CGColor(
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        components: [
            CGFloat((hex >> 16) & 0xFF) / 255.0,
            CGFloat((hex >> 8) & 0xFF) / 255.0,
            CGFloat(hex & 0xFF) / 255.0,
            alpha,
        ]
    )!
}

func drawIcon(size px: Int) -> NSBitmapImageRep {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: s, height: s)

    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    // Flip to top-left origin so DropShape coordinates match SwiftUI directly.
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: 1, y: -1)

    // Standard macOS Big Sur+ icon inset (~9.7% margin, continuous-feel rounded rect).
    let inset = s * (100.0 / 1024.0)
    let box = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = box.width * 0.225
    let squircle = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Subtle outer elevation shadow.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.014), blur: s * 0.028, color: color(0x10326E, alpha: 0.34))
    ctx.addPath(squircle)
    ctx.setFillColor(color(0xE6EEFA))
    ctx.fillPath()
    ctx.restoreGState()

    func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
        CGGradient(colorsSpace: cs, colors: stops.map { color($0.0, alpha: $0.1) } as CFArray, locations: stops.map(\.2))!
    }
    func vertical(_ g: CGGradient, _ y0: CGFloat, _ y1: CGFloat) {
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: y0), end: CGPoint(x: 0, y: y1),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    // Pale tile with a light top edge.
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    vertical(gradient([(0xF8FBFF, 1, 0), (0xD3E2F7, 1, 1)]), box.minY, box.maxY)
    ctx.addPath(squircle)
    ctx.setStrokeColor(color(0xFFFFFF, alpha: 0.9))
    ctx.setLineWidth(max(1, s * 0.006))
    ctx.strokePath()
    ctx.restoreGState()

    // Logo coordinates. Under 48 px the bubble and the z's are specks: the
    // drop fills the tile on its own, with a bolder face.
    let small = px < 48
    let view = small ? CGRect(x: 24, y: 32, width: 186, height: 186) : CGRect(x: 7, y: -15, width: 252, height: 252)
    let k = box.width / view.width
    ctx.saveGState()
    ctx.translateBy(x: box.minX - view.minX * k, y: box.minY - view.minY * k)
    ctx.scaleBy(x: k, y: k)

    // Shabnam's outline: round part at (138, 132), radius 72, scaled 0.9 and moved by (2, 18).
    func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * 0.9 + 2, y: y * 0.9 + 18) }
    let drop = CGMutablePath()
    drop.move(to: at(66.2, 40.4))
    drop.addLine(to: at(155, 62))
    drop.addArc(center: at(138, 132), radius: 64.8, startAngle: atan2(62 - 132, 155 - 138), endAngle: atan2(149 - 132, 68 - 138),
                clockwise: false)
    drop.addLine(to: at(46.4, 60.2))
    drop.addQuadCurve(to: at(66.2, 40.4), control: at(40, 34))
    drop.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6 * k), blur: 11 * k, color: color(0x1C4FB0, alpha: 0.36))
    ctx.addPath(drop)
    ctx.setFillColor(color(0x2798FF))
    ctx.fillPath()
    ctx.restoreGState()

    // Glass: sky blue to deep blue, a cyan glow, then white light inside the edge.
    ctx.saveGState()
    ctx.addPath(drop)
    ctx.clip()
    vertical(gradient([(0x8AE6FF, 1, 0), (0x3CBCFF, 1, 0.42), (0x2798FF, 1, 0.78), (0x1F7DFA, 1, 1)]), 28, 212)
    ctx.drawRadialGradient(gradient([(0x63EBFF, 0.95, 0), (0x63EBFF, 0, 1)]), startCenter: CGPoint(x: 152, y: 88), startRadius: 0,
                           endCenter: CGPoint(x: 152, y: 88), endRadius: 92, options: [])
    ctx.drawRadialGradient(gradient([(0x1663F0, 0.5, 0), (0x1663F0, 0, 1)]), startCenter: CGPoint(x: 126, y: 188), startRadius: 0,
                           endCenter: CGPoint(x: 126, y: 188), endRadius: 78, options: [])
    let rim: [(CGFloat, CGFloat)] = [
        (48, 0.045), (43, 0.05), (38, 0.055), (33.5, 0.06), (29, 0.07), (25, 0.08), (21, 0.1), (17.5, 0.12), (14, 0.16),
        (11, 0.22), (8, 0.32), (4.5, 0.55),
    ]
    for (w, a) in rim {
        ctx.addPath(drop)
        ctx.setStrokeColor(color(0xFFFFFF, alpha: a))
        ctx.setLineWidth(w)
        ctx.strokePath()
    }
    ctx.restoreGState()
    ctx.addPath(drop)
    ctx.setStrokeColor(color(0x3F86E8, alpha: 0.7))
    ctx.setLineWidth(small ? 3 : 1.8)
    ctx.strokePath()

    // Cheeks, closed eyes, smile.
    ctx.setFillColor(color(0xD6F6FF, alpha: 0.62))
    for x in [85.0, 159] { ctx.fillEllipse(in: CGRect(x: x - 9, y: 152 - 5.6, width: 18, height: 11.2)) }
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    func line(_ hex: UInt32, _ width: CGFloat) {
        ctx.setStrokeColor(color(hex))
        ctx.setLineWidth(width)
        ctx.strokePath()
    }
    for x in [91.0, 133] {
        ctx.move(to: CGPoint(x: x, y: 130))
        ctx.addQuadCurve(to: CGPoint(x: x + 20, y: 130), control: CGPoint(x: x + 10, y: 145))
    }
    line(0x0B2C86, small ? 11 : 8)
    ctx.move(to: CGPoint(x: 116, y: 153))
    ctx.addQuadCurve(to: CGPoint(x: 128, y: 153), control: CGPoint(x: 122, y: 159.6))
    line(0x0B2C86, small ? 8 : 6)

    if !small {
        for (x, y, z) in [(176.0, 46.0, 1.0), (208, 18, 0.78)] {
            ctx.move(to: CGPoint(x: x, y: y))
            ctx.addLine(to: CGPoint(x: x + 18 * z, y: y))
            ctx.addLine(to: CGPoint(x: x, y: y + 20 * z))
            ctx.addLine(to: CGPoint(x: x + 18 * z, y: y + 20 * z))
        }
        line(0x4DBEFF, 6.5)
        let bubble = CGRect(x: 159, y: 129, width: 42, height: 42)
        ctx.saveGState()
        ctx.addEllipse(in: bubble)
        ctx.clip()
        vertical(gradient([(0xFFFFFF, 1, 0), (0xD3EDFF, 1, 1)]), 84, 176)
        ctx.restoreGState()
        ctx.addEllipse(in: bubble)
        line(0x5FA8F2, 2.5)
        ctx.move(to: CGPoint(x: 169, y: 145))
        ctx.addQuadCurve(to: CGPoint(x: 180, y: 135), control: CGPoint(x: 172, y: 137))
        line(0x8FDCFF, 4)
    }
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let fm = FileManager.default
let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Mino-\(ProcessInfo.processInfo.processIdentifier).iconset")
try? fm.removeItem(at: tmpDir)
try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)

// iconset names: icon_<pt>x<pt>.png and the 2x variant with an "@2x" suffix.
let specs: [(String, Int)] = [16, 32, 128, 256, 512].flatMap { pt in
    [1, 2].map { scale in ("icon_\(pt)x\(pt)\(scale == 2 ? "@" + "2x" : "").png", pt * scale) }
}

for (name, px) in specs {
    let rep = drawIcon(size: px)
    let data = rep.representation(using: .png, properties: [:])!
    try data.write(to: tmpDir.appendingPathComponent(name))
}

let outURL = URL(fileURLWithPath: outPath)
try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tmpDir.path, "-o", outURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}

// Keep a 512px preview copy only if MINO_ICON_PREVIEW is set.
if let preview = ProcessInfo.processInfo.environment["MINO_ICON_PREVIEW"], !preview.isEmpty {
    try? fm.removeItem(atPath: preview)
    try fm.copyItem(at: tmpDir.appendingPathComponent("icon_512x512.png"), to: URL(fileURLWithPath: preview))
}

try? fm.removeItem(at: tmpDir)
print("wrote \(outURL.path)")
