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

func speechBubblePath(in rect: CGRect) -> CGPath {
    let minX = rect.minX
    let maxX = rect.maxX
    let minY = rect.minY
    let maxY = rect.maxY
    let width = rect.width
    let height = rect.height

    let bodyRect = CGRect(
        x: minX,
        y: minY + height * 0.08,
        width: width,
        height: height * 0.92
    )
    let rx = bodyRect.width * 0.44
    let ry = bodyRect.height * 0.48
    let oval = CGMutablePath()
    oval.addEllipse(in: bodyRect)

    // Classic Apple Messages bottom-left tail merged cleanly with the oval body.
    let tail = CGMutablePath()
    let startX = minX + width * 0.25
    let startY = bodyRect.minY + bodyRect.height * 0.16
    tail.move(to: CGPoint(x: startX, y: startY))
    tail.addCurve(
        to: CGPoint(x: minX + width * 0.03, y: minY),
        control1: CGPoint(x: minX + width * 0.19, y: minY + height * 0.03),
        control2: CGPoint(x: minX + width * 0.10, y: minY - height * 0.01)
    )
    tail.addCurve(
        to: CGPoint(x: minX + width * 0.39, y: bodyRect.minY + bodyRect.height * 0.04),
        control1: CGPoint(x: minX + width * 0.16, y: minY + height * 0.01),
        control2: CGPoint(x: minX + width * 0.29, y: bodyRect.minY - height * 0.01)
    )
    tail.closeSubpath()

    _ = rx
    _ = ry

    let combined = CGMutablePath()
    combined.addPath(oval)
    combined.addPath(tail)
    let _ = (maxX, maxY)
    return combined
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

    // macOS HIG squircle inset (~10% padding around icon tile)
    let inset = size * 0.098
    let tileRect = canvas.insetBy(dx: inset, dy: inset)
    let cornerRadius = tileRect.width * 0.225
    let tilePath = squirclePath(in: tileRect, cornerRadius: cornerRadius)

    // Soft drop shadow beneath squircle
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.018),
        blur: size * 0.035,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.28)
    )
    ctx.addPath(tilePath)
    ctx.setFillColor(CGColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Gradient fill inside clipped squircle
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let gradientColors = [
        CGColor(red: 0.24, green: 0.76, blue: 1.00, alpha: 1.0),
        CGColor(red: 0.00, green: 0.47, blue: 0.99, alpha: 1.0)
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors, locations: [0.0, 1.0]) {
        // CoreGraphics Y goes bottom->top, so top is tileRect.maxY
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
            end: CGPoint(x: tileRect.midX, y: tileRect.minY),
            options: []
        )
    }

    // Subtle top specular highlight
    let highlightColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.24),
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.0)
    ] as CFArray
    if let highlight = CGGradient(colorsSpace: colorSpace, colors: highlightColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            highlight,
            start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
            end: CGPoint(x: tileRect.midX, y: tileRect.midY + tileRect.height * 0.08),
            options: []
        )
    }

    // Crisp white Apple Messages speech bubble
    let bubbleW = tileRect.width * 0.64
    let bubbleH = tileRect.height * 0.56
    let bubbleRect = CGRect(
        x: tileRect.midX - bubbleW * 0.50,
        y: tileRect.midY - bubbleH * 0.52,
        width: bubbleW,
        height: bubbleH
    )
    let bubblePath = speechBubblePath(in: bubbleRect)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.012),
        blur: size * 0.025,
        color: CGColor(red: 0.0, green: 0.16, blue: 0.45, alpha: 0.24)
    )
    ctx.addPath(bubblePath)
    ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.98))
    ctx.fillPath()
    ctx.restoreGState()

    // Three clean AI-typing / Messages dots inside the bubble
    let dotRadius = bubbleW * 0.068
    let dotCenterY = bubbleRect.minY + bubbleRect.height * 0.54
    let dotOffsets: [CGFloat] = [-bubbleW * 0.19, 0.0, bubbleW * 0.19]
    let dotAlphas: [CGFloat] = [0.55, 0.78, 1.0]

    for (offset, alpha) in zip(dotOffsets, dotAlphas) {
        let dotRect = CGRect(
            x: bubbleRect.midX + offset - dotRadius,
            y: dotCenterY - dotRadius,
            width: dotRadius * 2.0,
            height: dotRadius * 2.0
        )
        ctx.setFillColor(CGColor(red: 0.00, green: 0.48, blue: 1.00, alpha: alpha))
        ctx.fillEllipse(in: dotRect)
    }

    // Subtle inner 1px rim around squircle for HIG crispness
    ctx.addPath(tilePath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.18))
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
