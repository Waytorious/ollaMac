import AppKit
import OllamaKit
import SwiftUI

enum AppTheme {
    static let outgoingBubble = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)
            }
            return NSColor(calibratedRed: 0.0, green: 0.48, blue: 1.0, alpha: 1.0)
        }
    )

    static let incomingBubble = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 0.17, alpha: 1.0)
            }
            return NSColor(calibratedRed: 0.91, green: 0.91, blue: 0.93, alpha: 1.0)
        }
    )

    static let outgoingText = Color.white
    static let incomingText = Color(NSColor.labelColor)

    static let codeBackground = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 0.11, alpha: 1.0)
            }
            return NSColor(calibratedWhite: 0.96, alpha: 1.0)
        }
    )

    static let codeHeaderBackground = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 0.15, alpha: 1.0)
            }
            return NSColor(calibratedWhite: 0.92, alpha: 1.0)
        }
    )

    static let thinkingBackground = Color(
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 0.13, alpha: 0.85)
            }
            return NSColor(calibratedWhite: 0.95, alpha: 0.9)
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
        let radius: CGFloat = min(17, min(rect.width, rect.height) * 0.5)
        let tailWidth: CGFloat = showTail ? 6 : 0
        let bodyRect = isOutgoing
            ? CGRect(x: rect.minX, y: rect.minY, width: max(0, rect.width - tailWidth), height: rect.height)
            : CGRect(x: rect.minX + tailWidth, y: rect.minY, width: max(0, rect.width - tailWidth), height: rect.height)

        var path = Path(roundedRect: bodyRect, cornerRadius: radius, style: .continuous)

        if showTail && rect.height >= 22 {
            if isOutgoing {
                let tailBaseX = bodyRect.maxX
                let tailTipX = rect.maxX
                let bottomY = rect.maxY
                var tail = Path()
                tail.move(to: CGPoint(x: tailBaseX - 6, y: bottomY - 2))
                tail.addQuadCurve(
                    to: CGPoint(x: tailTipX, y: bottomY),
                    control: CGPoint(x: tailBaseX + 1, y: bottomY)
                )
                tail.addQuadCurve(
                    to: CGPoint(x: tailBaseX, y: bottomY - 12),
                    control: CGPoint(x: tailBaseX + 1, y: bottomY - 4)
                )
                tail.closeSubpath()
                path.addPath(tail)
            } else {
                let tailBaseX = bodyRect.minX
                let tailTipX = rect.minX
                let bottomY = rect.maxY
                var tail = Path()
                tail.move(to: CGPoint(x: tailBaseX + 6, y: bottomY - 2))
                tail.addQuadCurve(
                    to: CGPoint(x: tailTipX, y: bottomY),
                    control: CGPoint(x: tailBaseX - 1, y: bottomY)
                )
                tail.addQuadCurve(
                    to: CGPoint(x: tailBaseX, y: bottomY - 12),
                    control: CGPoint(x: tailBaseX - 1, y: bottomY - 4)
                )
                tail.closeSubpath()
                path.addPath(tail)
            }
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
