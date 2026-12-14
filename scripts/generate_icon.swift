#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation

struct IconSpec {
    let filename: String
    let pixels: Int
}

let specs: [IconSpec] = [
    IconSpec(filename: "icon_16x16.png", pixels: 16),
    IconSpec(filename: "icon_16x16@2x.png", pixels: 32),
    IconSpec(filename: "icon_32x32.png", pixels: 32),
    IconSpec(filename: "icon_32x32@2x.png", pixels: 64),
    IconSpec(filename: "icon_128x128.png", pixels: 128),
    IconSpec(filename: "icon_128x128@2x.png", pixels: 256),
    IconSpec(filename: "icon_256x256.png", pixels: 256),
    IconSpec(filename: "icon_256x256@2x.png", pixels: 512),
    IconSpec(filename: "icon_512x512.png", pixels: 512),
    IconSpec(filename: "icon_512x512@2x.png", pixels: 1024),
]

func squirclePath(in rect: CGRect, cornerRadius: CGFloat) -> CGPath {
    NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).cgPathCompat
}

extension NSBezierPath {
    var cgPathCompat: CGPath {
        let path = CGMutablePath()
        var points = [NSPoint](repeating: .zero, count: 3)
        for index in 0..<elementCount {
            let type = element(at: index, associatedPoints: &points)
            switch type {
            case .moveTo:
                path.move(to: points[0])
            case .lineTo:
                path.addLine(to: points[0])
            case .curveTo, .cubicCurveTo:
                path.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .quadraticCurveTo:
                path.addQuadCurve(to: points[1], control: points[0])
            case .closePath:
                path.closeSubpath()
            @unknown default:
                break
            }
        }
        return path
    }
}

func makeSpeechCardPath(in rect: CGRect, tailOnLeft: Bool = true) -> CGPath {
    let w = rect.width
    let h = rect.height
    let x = rect.minX
    let y = rect.minY
    let r = min(w, h) * 0.30
    let bodyBottom = y + h * 0.12
    let bodyRect = CGRect(x: x, y: bodyBottom, width: w, height: h * 0.88)

    let path = CGMutablePath()
    path.move(to: CGPoint(x: bodyRect.minX + r, y: bodyRect.maxY))
    path.addLine(to: CGPoint(x: bodyRect.maxX - r, y: bodyRect.maxY))
    path.addArc(tangent1End: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY),
                tangent2End: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - r),
                radius: r)
    path.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.minY + r))
    path.addArc(tangent1End: CGPoint(x: bodyRect.maxX, y: bodyRect.minY),
                tangent2End: CGPoint(x: bodyRect.maxX - r, y: bodyRect.minY),
                radius: r)

    path.addLine(to: CGPoint(x: x + w * 0.36, y: bodyRect.minY))
    path.addCurve(
        to: CGPoint(x: x + w * 0.14, y: y),
        control1: CGPoint(x: x + w * 0.27, y: bodyRect.minY - h * 0.04),
        control2: CGPoint(x: x + w * 0.19, y: y + h * 0.01)
    )
    path.addCurve(
        to: CGPoint(x: x + w * 0.21, y: bodyRect.minY + h * 0.03),
        control1: CGPoint(x: x + w * 0.16, y: y + h * 0.07),
        control2: CGPoint(x: x + w * 0.18, y: bodyRect.minY)
    )
    path.addCurve(
        to: CGPoint(x: bodyRect.minX, y: bodyRect.minY + r),
        control1: CGPoint(x: bodyRect.minX + r * 0.45, y: bodyRect.minY + h * 0.04),
        control2: CGPoint(x: bodyRect.minX, y: bodyRect.minY + r * 0.5)
    )
    path.addLine(to: CGPoint(x: bodyRect.minX, y: bodyRect.maxY - r))
    path.addArc(tangent1End: CGPoint(x: bodyRect.minX, y: bodyRect.maxY),
                tangent2End: CGPoint(x: bodyRect.minX + r, y: bodyRect.maxY),
                radius: r)
    path.closeSubpath()

    if !tailOnLeft {
        var transform = CGAffineTransform(translationX: rect.minX * 2 + w, y: 0).scaledBy(x: -1, y: 1)
        return path.copy(using: &transform) ?? path
    }
    return path
}

func makeSparkPath(center: CGPoint, radius: CGFloat, innerRatio: CGFloat = 0.24) -> CGPath {
    let p = CGMutablePath()
    let inner = radius * innerRatio
    p.move(to: CGPoint(x: center.x, y: center.y + radius))
    p.addQuadCurve(to: CGPoint(x: center.x + radius, y: center.y),
                   control: CGPoint(x: center.x + inner, y: center.y + inner))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y - radius),
                   control: CGPoint(x: center.x + inner, y: center.y - inner))
    p.addQuadCurve(to: CGPoint(x: center.x - radius, y: center.y),
                   control: CGPoint(x: center.x - inner, y: center.y - inner))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y + radius),
                   control: CGPoint(x: center.x - inner, y: center.y + inner))
    p.closeSubpath()
    return p
}

func renderIconPNG(pixels: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(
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
    ) else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }
    rep.size = NSSize(width: pixels, height: pixels)

    guard let nsContext = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "IconGen", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsContext
    defer { NSGraphicsContext.restoreGraphicsState() }

    let ctx = nsContext.cgContext
    let size = CGFloat(pixels)
    let canvas = CGRect(x: 0, y: 0, width: size, height: size)
    ctx.clear(canvas)

    let inset = size * 0.098
    let tileRect = canvas.insetBy(dx: inset, dy: inset)
    let cornerRadius = tileRect.width * 0.225
    let tilePath = squirclePath(in: tileRect, cornerRadius: cornerRadius)

    // Outer elevation shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.018),
        blur: size * 0.036,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.34)
    )
    ctx.addPath(tilePath)
    ctx.setFillColor(CGColor(red: 0.04, green: 0.14, blue: 0.36, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        CGColor(red: 0.15, green: 0.68, blue: 1.00, alpha: 1.0),
        CGColor(red: 0.03, green: 0.42, blue: 0.96, alpha: 1.0),
        CGColor(red: 0.03, green: 0.19, blue: 0.64, alpha: 1.0)
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
            end: CGPoint(x: tileRect.midX, y: tileRect.minY),
            options: []
        )
    }

    // Subtle upper highlight
    let glowColors = [
        CGColor(red: 0.65, green: 0.92, blue: 1.0, alpha: 0.30),
        CGColor(red: 0.15, green: 0.55, blue: 1.0, alpha: 0.0)
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: tileRect.midX - tileRect.width * 0.1, y: tileRect.maxY - tileRect.height * 0.12),
            startRadius: 0,
            endCenter: CGPoint(x: tileRect.midX - tileRect.width * 0.1, y: tileRect.maxY - tileRect.height * 0.12),
            endRadius: tileRect.width * 0.72,
            options: []
        )
    }

    // Secondary translucent frost bubble tucked behind upper-right
    let backW = tileRect.width * 0.48
    let backH = tileRect.height * 0.42
    let backRect = CGRect(
        x: tileRect.maxX - tileRect.width * 0.14 - backW,
        y: tileRect.maxY - tileRect.height * 0.16 - backH,
        width: backW,
        height: backH
    )
    let backPath = makeSpeechCardPath(in: backRect, tailOnLeft: false)
    ctx.saveGState()
    ctx.addPath(backPath)
    ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.28))
    ctx.fillPath()
    ctx.restoreGState()

    // Main luminous foreground bubble
    let frontW = tileRect.width * 0.61
    let frontH = tileRect.height * 0.54
    let frontRect = CGRect(
        x: tileRect.minX + tileRect.width * 0.14,
        y: tileRect.minY + tileRect.height * 0.18,
        width: frontW,
        height: frontH
    )
    let frontPath = makeSpeechCardPath(in: frontRect, tailOnLeft: true)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.014),
        blur: size * 0.032,
        color: CGColor(red: 0.0, green: 0.12, blue: 0.42, alpha: 0.34)
    )
    ctx.addPath(frontPath)
    ctx.setFillColor(CGColor(red: 0.99, green: 0.995, blue: 1.0, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(frontPath)
    ctx.clip()
    let frontGradColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
        CGColor(red: 0.89, green: 0.94, blue: 1.0, alpha: 1.0)
    ] as CFArray
    if let frontGrad = CGGradient(colorsSpace: colorSpace, colors: frontGradColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            frontGrad,
            start: CGPoint(x: frontRect.midX, y: frontRect.maxY),
            end: CGPoint(x: frontRect.midX, y: frontRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // Crisp dual 4-point intelligence sparkles inside main bubble
    let bubbleBodyMidY = frontRect.minY + frontH * 0.56
    let primarySparkCenter = CGPoint(x: frontRect.midX - frontW * 0.06, y: bubbleBodyMidY)
    let secondarySparkCenter = CGPoint(x: frontRect.midX + frontW * 0.21, y: bubbleBodyMidY + frontH * 0.15)
    let primarySpark = makeSparkPath(center: primarySparkCenter, radius: frontW * 0.22, innerRatio: 0.26)
    let secondarySpark = makeSparkPath(center: secondarySparkCenter, radius: frontW * 0.095, innerRatio: 0.28)

    for spark in [primarySpark, secondarySpark] {
        ctx.saveGState()
        ctx.addPath(spark)
        ctx.clip()
        let sparkColors = [
            CGColor(red: 0.14, green: 0.62, blue: 1.0, alpha: 1.0),
            CGColor(red: 0.02, green: 0.36, blue: 0.92, alpha: 1.0)
        ] as CFArray
        if let sg = CGGradient(colorsSpace: colorSpace, colors: sparkColors, locations: [0.0, 1.0]) {
            let b = spark.boundingBox
            ctx.drawLinearGradient(
                sg,
                start: CGPoint(x: b.midX, y: b.maxY),
                end: CGPoint(x: b.midX, y: b.minY),
                options: []
            )
        }
        ctx.restoreGState()
    }

    // Crisp HIG inner border rim
    ctx.addPath(tilePath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.24))
    ctx.setLineWidth(max(1.0, size * 0.004))
    ctx.strokePath()

    ctx.restoreGState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try pngData.write(to: url)
}

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate_icon.swift <output.icns>\n", stderr)
    exit(2)
}

let outputICNS = URL(fileURLWithPath: CommandLine.arguments[1])
let fileManager = FileManager.default
try fileManager.createDirectory(at: outputICNS.deletingLastPathComponent(), withIntermediateDirectories: true)

let tempDir = fileManager.temporaryDirectory.appendingPathComponent("ollamac_icon_\(UUID().uuidString)")
let iconsetDir = tempDir.appendingPathComponent("AppIcon.iconset")
try fileManager.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
defer { try? fileManager.removeItem(at: tempDir) }

for spec in specs {
    try renderIconPNG(pixels: spec.pixels, to: iconsetDir.appendingPathComponent(spec.filename))
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
try process.run()
process.waitUntilExit()

guard process.terminationStatus == 0 else {
    fputs("iconutil failed with status \(process.terminationStatus)\n", stderr)
    exit(1)
}

let attrs = try fileManager.attributesOfItem(atPath: outputICNS.path)
let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
guard fileSize > 0 else {
    fputs("Generated .icns is empty\n", stderr)
    exit(1)
}

print("Generated icon: \(outputICNS.path) (\(fileSize) bytes)")
