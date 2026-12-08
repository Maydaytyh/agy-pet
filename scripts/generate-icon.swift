#!/usr/bin/env swift
// Procedurally renders AgyPet's macOS AppIcon.iconset (16px..1024px) via AppKit/CoreGraphics.

import Cocoa

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output.iconset>\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> Data {
    let s = CGFloat(pixelSize)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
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
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high

    // Rounded macOS squircle tile background
    let pad = s * 0.08
    let bgRect = NSRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: bgRect.width * 0.225, yRadius: bgRect.height * 0.225)
    let bgGrad = NSGradient(
        starting: NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.24, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.05, green: 0.06, blue: 0.14, alpha: 1.0)
    )
    bgGrad?.draw(in: bgPath, angle: -60)

    // Subtle cosmic aura behind cat
    let auraRect = NSRect(x: s * 0.16, y: s * 0.16, width: s * 0.68, height: s * 0.68)
    NSColor(calibratedRed: 0.34, green: 0.56, blue: 1.0, alpha: 0.28).setFill()
    NSBezierPath(ovalIn: auraRect).fill()

    // Cosmic Cat body
    let bodyW = s * 0.56
    let bodyH = bodyW * 0.94
    let bodyRect = NSRect(x: (s - bodyW) / 2, y: s * 0.20, width: bodyW, height: bodyH)

    // Cat ears
    let leftEar = NSBezierPath()
    leftEar.move(to: NSPoint(x: bodyRect.minX + bodyW * 0.11, y: bodyRect.maxY - bodyH * 0.22))
    leftEar.line(to: NSPoint(x: bodyRect.minX + bodyW * 0.07, y: bodyRect.maxY + bodyH * 0.11))
    leftEar.line(to: NSPoint(x: bodyRect.minX + bodyW * 0.37, y: bodyRect.maxY - bodyH * 0.05))
    leftEar.close()
    NSColor(calibratedRed: 0.42, green: 0.56, blue: 1.0, alpha: 1.0).setFill()
    leftEar.fill()

    let rightEar = NSBezierPath()
    rightEar.move(to: NSPoint(x: bodyRect.maxX - bodyW * 0.11, y: bodyRect.maxY - bodyH * 0.22))
    rightEar.line(to: NSPoint(x: bodyRect.maxX - bodyW * 0.07, y: bodyRect.maxY + bodyH * 0.11))
    rightEar.line(to: NSPoint(x: bodyRect.maxX - bodyW * 0.37, y: bodyRect.maxY - bodyH * 0.05))
    rightEar.close()
    NSColor(calibratedRed: 0.42, green: 0.56, blue: 1.0, alpha: 1.0).setFill()
    rightEar.fill()

    let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: bodyW * 0.46, yRadius: bodyH * 0.46)
    let bodyGrad = NSGradient(
        starting: NSColor(calibratedRed: 0.36, green: 0.64, blue: 1.0, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.52, green: 0.33, blue: 0.98, alpha: 1.0)
    )
    bodyGrad?.draw(in: bodyPath, angle: -55)

    // Top highlight
    let hl = NSRect(x: bodyRect.minX + bodyW * 0.20, y: bodyRect.maxY - bodyH * 0.22, width: bodyW * 0.60, height: bodyH * 0.13)
    NSColor.white.withAlphaComponent(0.28).setFill()
    NSBezierPath(ovalIn: hl).fill()

    // Visor
    let visor = NSRect(
        x: bodyRect.minX + bodyW * 0.13,
        y: bodyRect.minY + bodyH * 0.20,
        width: bodyW * 0.74,
        height: bodyH * 0.48
    )
    NSColor(calibratedWhite: 0.07, alpha: 0.92).setFill()
    NSBezierPath(roundedRect: visor, xRadius: visor.height * 0.48, yRadius: visor.height * 0.48).fill()

    // Happy smiling cyan-mint eyes "^ ^"
    let eyeColor = NSColor(calibratedRed: 0.44, green: 0.98, blue: 0.84, alpha: 1.0)
    eyeColor.setStroke()
    let leftX = visor.minX + visor.width * 0.28
    let rightX = visor.maxX - visor.width * 0.28
    let midY = visor.midY + visor.height * 0.04
    for cx in [leftX, rightX] {
        let arc = NSBezierPath()
        arc.move(to: NSPoint(x: cx - visor.width * 0.11, y: midY - visor.height * 0.05))
        arc.curve(
            to: NSPoint(x: cx + visor.width * 0.11, y: midY - visor.height * 0.05),
            controlPoint1: NSPoint(x: cx - visor.width * 0.05, y: midY + visor.height * 0.18),
            controlPoint2: NSPoint(x: cx + visor.width * 0.05, y: midY + visor.height * 0.18)
        )
        arc.lineWidth = max(1.5, s * 0.028)
        arc.lineCapStyle = .round
        arc.stroke()
    }

    // Cute blush cheeks
    NSColor(calibratedRed: 1.0, green: 0.52, blue: 0.72, alpha: 0.60).setFill()
    let bw = visor.width * 0.15
    let bh = visor.height * 0.12
    NSBezierPath(ovalIn: NSRect(x: leftX - bw * 1.0, y: midY - visor.height * 0.28, width: bw, height: bh)).fill()
    NSBezierPath(ovalIn: NSRect(x: rightX + bw * 0.0, y: midY - visor.height * 0.28, width: bw, height: bh)).fill()

    // Green checkmark badge at top-right of icon
    let badgeSize = s * 0.24
    let badgeRect = NSRect(x: bodyRect.maxX - badgeSize * 0.55, y: bodyRect.maxY - badgeSize * 0.55, width: badgeSize, height: badgeSize)
    NSColor(calibratedRed: 0.18, green: 0.80, blue: 0.48, alpha: 1.0).setFill()
    NSBezierPath(ovalIn: badgeRect).fill()

    NSColor.white.setStroke()
    let ring = NSBezierPath(ovalIn: badgeRect)
    ring.lineWidth = max(1.0, s * 0.022)
    ring.stroke()

    let check = NSBezierPath()
    check.move(to: NSPoint(x: badgeRect.midX - badgeSize * 0.22, y: badgeRect.midY - badgeSize * 0.01))
    check.line(to: NSPoint(x: badgeRect.midX - badgeSize * 0.05, y: badgeRect.midY - badgeSize * 0.18))
    check.line(to: NSPoint(x: badgeRect.midX + badgeSize * 0.24, y: badgeRect.midY + badgeSize * 0.17))
    check.lineWidth = max(1.2, s * 0.028)
    check.lineCapStyle = .round
    check.lineJoinStyle = .round
    check.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in specs {
    let data = renderIcon(pixelSize: px)
    try data.write(to: iconsetURL.appendingPathComponent(name))
}
