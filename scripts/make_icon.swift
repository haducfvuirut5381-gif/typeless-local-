#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: make_icon.swift <output_icns_path>\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])

func renderIconPNG(pixels: Int) -> Data {
    let size = NSSize(width: pixels, height: pixels)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(pixels) / 1024.0
    let rect = NSRect(origin: .zero, size: size)
    let inset = 74.0 * s
    let bgRect = rect.insetBy(dx: inset, dy: inset)
    let cornerRadius = 210.0 * s
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: cornerRadius, yRadius: cornerRadius)

    // 1. Deep Obsidian charcoal-black gradient base
    let bgGradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.14, green: 0.13, blue: 0.16, alpha: 1.0),
        NSColor(calibratedRed: 0.08, green: 0.07, blue: 0.10, alpha: 1.0),
        NSColor(calibratedRed: 0.04, green: 0.04, blue: 0.06, alpha: 1.0)
    ])!
    bgGradient.draw(in: bgPath, angle: -55)

    // 2. Subtle warm amber ambient glow in top-right quadrant (clipped to squircle)
    NSGraphicsContext.saveGraphicsState()
    bgPath.addClip()
    let glowCenter = NSPoint(x: 700 * s, y: 710 * s)
    let glowRadius = 460 * s
    if let radial = NSGradient(colors: [
        NSColor(calibratedRed: 1.0, green: 0.48, blue: 0.22, alpha: 0.24),
        NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.25, alpha: 0.08),
        NSColor.clear
    ]) {
        radial.draw(fromCenter: glowCenter, radius: 0, toCenter: glowCenter, radius: glowRadius, options: [])
    }
    NSGraphicsContext.restoreGraphicsState()

    // 3. Crisp subtle warm-gold rim border
    NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.48, alpha: 0.26).setStroke()
    bgPath.lineWidth = max(1.0, 9.0 * s)
    bgPath.stroke()

    // 4. Stylized geometric bold "T" in Coral-Orange to Warm Amber-Gold gradient
    let tPath = NSBezierPath()
    let topBarRect = NSRect(x: 248 * s, y: 618 * s, width: 454 * s, height: 114 * s)
    let stemRect = NSRect(x: 416 * s, y: 244 * s, width: 118 * s, height: 420 * s)
    tPath.append(NSBezierPath(roundedRect: topBarRect, xRadius: 46 * s, yRadius: 46 * s))
    tPath.append(NSBezierPath(roundedRect: stemRect, xRadius: 46 * s, yRadius: 46 * s))

    let tGradient = NSGradient(colors: [
        NSColor(calibratedRed: 1.00, green: 0.36, blue: 0.28, alpha: 1.0), // Coral
        NSColor(calibratedRed: 1.00, green: 0.56, blue: 0.18, alpha: 1.0), // Sunset Orange
        NSColor(calibratedRed: 1.00, green: 0.80, blue: 0.30, alpha: 1.0)  // Warm Amber Gold
    ])!
    tGradient.draw(in: tPath, angle: 35)

    // 5. Crisp 4-point AI sparkle star (✦) at upper-right of the "T"
    func starPath(center: NSPoint, outer: CGFloat, inner: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        let pts: [NSPoint] = [
            NSPoint(x: center.x, y: center.y + outer),
            NSPoint(x: center.x + inner, y: center.y + inner),
            NSPoint(x: center.x + outer, y: center.y),
            NSPoint(x: center.x + inner, y: center.y - inner),
            NSPoint(x: center.x, y: center.y - outer),
            NSPoint(x: center.x - inner, y: center.y - inner),
            NSPoint(x: center.x - outer, y: center.y),
            NSPoint(x: center.x - inner, y: center.y + inner)
        ]
        path.move(to: pts[0])
        for i in 1..<pts.count {
            path.line(to: pts[i])
        }
        path.close()
        return path
    }

    let bigStar = starPath(center: NSPoint(x: 748 * s, y: 500 * s), outer: 118 * s, inner: 30 * s)
    let starGradient = NSGradient(colors: [
        NSColor(calibratedRed: 1.0, green: 0.96, blue: 0.82, alpha: 1.0),
        NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.32, alpha: 1.0)
    ])!
    starGradient.draw(in: bigStar, angle: -45)

    // Smaller secondary accent spark
    let smallStar = starPath(center: NSPoint(x: 686 * s, y: 344 * s), outer: 48 * s, inner: 13 * s)
    NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.45, alpha: 0.92).setFill()
    smallStar.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

let chunks: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024),
    ("ic11", 32),
    ("ic12", 64),
    ("ic13", 256),
    ("ic14", 512),
]

var body = Data()
for (fourCC, px) in chunks {
    let png = renderIconPNG(pixels: px)
    body.append(contentsOf: fourCC.utf8)
    appendUInt32BE(&body, UInt32(8 + png.count))
    body.append(png)
}

var icns = Data("icns".utf8)
appendUInt32BE(&icns, UInt32(8 + body.count))
icns.append(body)

try icns.write(to: outputURL)
