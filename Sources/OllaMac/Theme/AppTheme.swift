import AppKit
import OllamaKit
import SwiftUI

enum AppTheme {
    static let chatBackground = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.11, green: 0.11, blue: 0.118, alpha: 1.0)
            }
            return NSColor.textBackgroundColor
        }
    )

    static let cardBackground = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.145, green: 0.145, blue: 0.157, alpha: 1.0)
            }
            return NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1.0)
        }
    )

    static let outgoingBubble = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)
            }
            return NSColor(calibratedRed: 0.0, green: 0.48, blue: 1.0, alpha: 1.0)
        }
    )

    /// Signature smooth vertical blue gradient: earlier visible messages higher up
    /// carry a slightly brighter luminous sky-blue tint, transitioning down into
    /// deep rich azure toward the newest messages at the bottom.
    static func outgoingBubbleGradient(depthFromBottom: Int) -> LinearGradient {
        let clampedDepth = min(14, max(0, depthFromBottom))
        let lift = Double(clampedDepth) / 14.0
        let topColor = Color(
            NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let r = (isDark ? 0.14 : 0.10) + 0.16 * lift
                let g = (isDark ? 0.59 : 0.56) + 0.21 * lift
                return NSColor(srgbRed: r, green: g, blue: 1.0, alpha: 1.0)
            }
        )
        let bottomColor = Color(
            NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let r = (isDark ? 0.04 : 0.00) + 0.10 * lift
                let g = (isDark ? 0.48 : 0.44) + 0.20 * lift
                return NSColor(srgbRed: r, green: g, blue: 0.99, alpha: 1.0)
            }
        )
        return LinearGradient(
            gradient: Gradient(colors: [topColor, bottomColor]),
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static let incomingBubble = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.227, green: 0.227, blue: 0.239, alpha: 1.0)
            }
            return NSColor(srgbRed: 0.914, green: 0.914, blue: 0.922, alpha: 1.0)
        }
    )

    static let outgoingText = Color.white
    static let incomingText = Color(NSColor.labelColor)

    static let codeBackground = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.086, green: 0.086, blue: 0.094, alpha: 1.0)
            }
            return NSColor(calibratedWhite: 1.0, alpha: 1.0)
        }
    )

    static let codeHeaderBackground = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.141, green: 0.141, blue: 0.153, alpha: 1.0)
            }
            return NSColor(srgbRed: 0.949, green: 0.949, blue: 0.961, alpha: 1.0)
        }
    )

    static let thinkingBackground = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.169, green: 0.169, blue: 0.180, alpha: 0.9)
            }
            return NSColor(srgbRed: 0.969, green: 0.969, blue: 0.976, alpha: 0.95)
        }
    )

    static let composerFill = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 0.14, alpha: 0.92)
            }
            return NSColor(calibratedWhite: 1.0, alpha: 0.96)
        }
    )

    static let hairline = Color(NSColor.separatorColor)

    static let avatarPalette: [Color] = [
        Color(red: 0.18, green: 0.54, blue: 0.96),
        Color(red: 0.22, green: 0.72, blue: 0.48),
        Color(red: 0.92, green: 0.52, blue: 0.18),
        Color(red: 0.62, green: 0.36, blue: 0.90),
        Color(red: 0.86, green: 0.32, blue: 0.44),
        Color(red: 0.16, green: 0.66, blue: 0.74)
    ]

    static func avatarColor(for seed: String) -> Color {
        var hash: UInt64 = 5381
        for byte in seed.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return avatarPalette[Int(hash % UInt64(avatarPalette.count))]
    }
}

enum AppearanceManager {
    @MainActor
    static func apply(_ preference: AppAppearancePreference) {
        switch preference {
        case .system:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

struct ChatBubbleShape: Shape {
    let isOutgoing: Bool
    let showTail: Bool

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        guard w > 0, h > 0 else { return Path() }

        let tailW: CGFloat = (showTail && h >= 20) ? 6 : 0
        let bodyW = max(0, w - tailW)
        let r = min(17, min(bodyW, h) * 0.5)

        if tailW == 0 {
            return Path(roundedRect: rect, cornerRadius: r, style: .continuous)
        }

        var path = Path()
        path.move(to: CGPoint(x: r, y: 0))
        path.addLine(to: CGPoint(x: bodyW - r, y: 0))
        path.addArc(
            center: CGPoint(x: bodyW - r, y: r),
            radius: r,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )

        let tailStartY = max(r, h - 13)
        path.addLine(to: CGPoint(x: bodyW, y: tailStartY))
        path.addCurve(
            to: CGPoint(x: w, y: h),
            control1: CGPoint(x: bodyW, y: h - 4.5),
            control2: CGPoint(x: bodyW + tailW * 0.5, y: h - 1.0)
        )
        path.addCurve(
            to: CGPoint(x: bodyW - 5.5, y: h - 3.0),
            control1: CGPoint(x: bodyW + 1.5, y: h),
            control2: CGPoint(x: bodyW - 2.0, y: h - 0.5)
        )
        path.addCurve(
            to: CGPoint(x: bodyW - r, y: h),
            control1: CGPoint(x: bodyW - 8.5, y: h - 0.5),
            control2: CGPoint(x: bodyW - r * 0.65, y: h)
        )

        path.addLine(to: CGPoint(x: r, y: h))
        path.addArc(
            center: CGPoint(x: r, y: h - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        path.addLine(to: CGPoint(x: 0, y: r))
        path.addArc(
            center: CGPoint(x: r, y: r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )
        path.closeSubpath()

        if !isOutgoing {
            path = path.applying(CGAffineTransform(translationX: w, y: 0).scaledBy(x: -1, y: 1))
        }
        if rect.minX != 0 || rect.minY != 0 {
            path = path.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY))
        }

        return path
    }
}

extension View {
    @ViewBuilder
    func selectableTextIfAvailable() -> some View {
        if #available(macOS 12.0, *) {
            self.textSelection(.enabled)
        } else {
            self
        }
    }
}
