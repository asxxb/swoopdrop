#!/usr/bin/env swift
// Generate Swoopdrop's macOS AppIcon.icns from the SwoopCursor geometry.
// Usage: swift app/scripts/make_icon.swift [output.icns]
import AppKit
import CoreGraphics
import CoreImage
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

    // Flip to top-left origin so cursor coordinates match SwiftUI directly.
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: 1, y: -1)

    // Standard macOS Big Sur+ icon inset (~9.7% margin, continuous-feel rounded rect).
    let inset = s * (100.0 / 1024.0)
    let box = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = box.width * 0.225
    let squircle = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Subtle outer elevation shadow.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.032, color: color(0x000000, alpha: 0.32))
    ctx.addPath(squircle)
    ctx.setFillColor(color(0x0E1222))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle for background + glow + rim.
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Stratos midnight gradient background.
    let bgGrad = CGGradient(
        colorsSpace: cs,
        colors: [color(0x1C233B), color(0x12172A), color(0x0B0E1A)] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: box.minX, y: box.minY),
        end: CGPoint(x: box.maxX, y: box.maxY),
        options: []
    )

    // Soft cool ambient glow behind the cursor.
    let glowGrad = CGGradient(
        colorsSpace: cs,
        colors: [color(0xDDE6FF, alpha: 0.16), color(0xFFFFFF, alpha: 0.06), color(0xFFFFFF, alpha: 0.0)] as CFArray,
        locations: [0.0, 0.45, 1.0]
    )!
    let glowCenter = CGPoint(x: box.midX + box.width * 0.02, y: box.midY + box.height * 0.02)
    ctx.drawRadialGradient(
        glowGrad,
        startCenter: glowCenter,
        startRadius: 0,
        endCenter: glowCenter,
        endRadius: box.width * 0.56,
        options: []
    )

    // Subtle crisp glass inner rim.
    ctx.addPath(squircle)
    ctx.setStrokeColor(color(0xFFFFFF, alpha: 0.14))
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()

    // SwoopCursorShape geometry (584 x 554 design units anchored at (437, 195)).
    let designSize = CGSize(width: 584, height: 554)
    let cursorW = box.width * 0.68
    let k = cursorW / designSize.width
    let cursorH = designSize.height * k
    let cursorOrigin = CGPoint(
        x: box.midX - cursorW * 0.50,
        y: box.midY - cursorH * 0.50
    )
    func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: cursorOrigin.x + (x - 437.0) * k, y: cursorOrigin.y + (y - 195.0) * k)
    }

    let cursorPath = CGMutablePath()
    cursorPath.move(to: q(445, 272))
    cursorPath.addCurve(to: q(437, 240), control1: q(440, 258), control2: q(437, 250))
    cursorPath.addCurve(to: q(490, 195), control1: q(437, 215), control2: q(460, 195))
    cursorPath.addCurve(to: q(560, 212), control1: q(515, 195), control2: q(535, 201))
    cursorPath.addCurve(to: q(965, 440), control1: q(700, 275), control2: q(880, 380))
    cursorPath.addCurve(to: q(1021, 508), control1: q(1000, 465), control2: q(1021, 485))
    cursorPath.addCurve(to: q(965, 555), control1: q(1021, 535), control2: q(1000, 551))
    cursorPath.addLine(to: q(865, 568))
    cursorPath.addCurve(to: q(795, 610), control1: q(830, 573), control2: q(818, 585))
    cursorPath.addLine(to: q(697, 728))
    cursorPath.addCurve(to: q(652, 749), control1: q(682, 744), control2: q(670, 749))
    cursorPath.addCurve(to: q(605, 710), control1: q(628, 749), control2: q(615, 736))
    cursorPath.closeSubpath()

    // Outer elevation + luminous white halo around SwoopCursor.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.045, color: color(0x000000, alpha: 0.45))
    ctx.addPath(cursorPath)
    ctx.setFillColor(color(0x0A0A0A))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: cursorW * 0.10, color: color(0xFFFFFF, alpha: 0.65))
    ctx.addPath(cursorPath)
    ctx.setFillColor(color(0x141414))
    ctx.fillPath()
    ctx.restoreGState()

    // Clipped SwoopCursor interior: radial charcoal fill, inner glow, crisp white rim, thin dark outer edge.
    let rim = cursorW * 0.08
    let edge = max(cursorW * 0.012, s * 0.002)
    ctx.saveGState()
    ctx.addPath(cursorPath)
    ctx.clip()

    let bodyGrad = CGGradient(
        colorsSpace: cs,
        colors: [color(0x0A0A0A), color(0x383838)] as CFArray,
        locations: [0.0, 1.0]
    )!
    let bodyCenter = CGPoint(x: cursorOrigin.x + cursorW * 0.50, y: cursorOrigin.y + cursorH * 0.50)
    ctx.drawRadialGradient(
        bodyGrad,
        startCenter: bodyCenter,
        startRadius: 0,
        endCenter: bodyCenter,
        endRadius: cursorW * 0.55,
        options: [.drawsAfterEndLocation]
    )

    // Soft white inner bloom along the rim using CG shadow blur inside the clip.
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: cursorW * 0.06, color: color(0xFFFFFF, alpha: 0.72))
    ctx.addPath(cursorPath)
    ctx.setStrokeColor(color(0xFFFFFF, alpha: 0.45))
    ctx.setLineWidth(rim * 1.9)
    ctx.strokePath()
    ctx.restoreGState()

    // Crisp bright white rim (drawn centered, outer half clipped).
    ctx.addPath(cursorPath)
    ctx.setStrokeColor(color(0xFFFFFF, alpha: 1.0))
    ctx.setLineWidth((rim + edge) * 2.0)
    ctx.strokePath()

    // Thin dark outer edge for crisp definition.
    ctx.addPath(cursorPath)
    ctx.setStrokeColor(color(0x000000, alpha: 0.5))
    ctx.setLineWidth(edge * 2.0)
    ctx.strokePath()

    ctx.restoreGState()  // unclip cursor
    ctx.restoreGState()  // unclip squircle
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let fm = FileManager.default
let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Swoopdrop-\(ProcessInfo.processInfo.processIdentifier).iconset")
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

// Keep a 512px preview copy only if SWOOPDROP_ICON_PREVIEW is set.
if let preview = ProcessInfo.processInfo.environment["SWOOPDROP_ICON_PREVIEW"], !preview.isEmpty {
    try? fm.removeItem(atPath: preview)
    try fm.copyItem(at: tmpDir.appendingPathComponent("icon_512x512.png"), to: URL(fileURLWithPath: preview))
}

try? fm.removeItem(at: tmpDir)
print("wrote \(outURL.path)")
