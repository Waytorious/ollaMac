import AppKit
import SwiftUI

public enum AdaptiveSurfaceRole {
    case sidebar
    case header
    case composer
    case popover
}

/// Hosts an AppKit vibrancy surface (`NSVisualEffectView`), or native system glass on
/// newer macOS releases when available, with automatic fallback when Reduce Transparency is enabled.
public struct AdaptiveSurfaceView: NSViewRepresentable {
    public let role: AdaptiveSurfaceRole

    public init(role: AdaptiveSurfaceRole) {
        self.role = role
    }

    public func makeNSView(context: Context) -> NSView {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            return makeOpaqueFallbackView()
        }

        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26,
           let glassView = makeSystemGlassViewIfAvailable() {
            return glassView
        }

        let effectView = NSVisualEffectView()
        configureVisualEffect(effectView)
        return effectView
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        if let effectView = nsView as? NSVisualEffectView {
            configureVisualEffect(effectView)
        }
    }

    private func configureVisualEffect(_ view: NSVisualEffectView) {
        view.state = .followsWindowActiveState
        switch role {
        case .sidebar:
            view.material = .hudWindow
            view.blendingMode = .behindWindow
            view.isEmphasized = false
        case .header:
            view.material = .headerView
            view.blendingMode = .withinWindow
        case .composer:
            view.material = .contentBackground
            view.blendingMode = .withinWindow
        case .popover:
            view.material = .popover
            view.blendingMode = .behindWindow
        }
    }

    private func makeOpaqueFallbackView() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        return view
    }

    private func makeSystemGlassViewIfAvailable() -> NSView? {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            return glass
        }
        #endif
        if let cls = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            return cls.init(frame: .zero)
        }
        return nil
    }
}
