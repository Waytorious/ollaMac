import AppKit
import SwiftUI

struct SwipeToReplyModifier: ViewModifier {
    let enabled: Bool
    let onReply: () -> Void

    @State private var offsetX: CGFloat = 0

    func body(content: Content) -> some View {
        ZStack(alignment: .trailing) {
            if enabled && offsetX < -3 {
                let progress = min(1.0, abs(offsetX) / 38.0)
                Image(systemName: "arrowshape.turn.up.left.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(progress >= 1.0 ? Color.accentColor : Color(NSColor.tertiaryLabelColor))
                    )
                    .scaleEffect(0.6 + 0.4 * progress)
                    .opacity(Double(progress))
                    .padding(.trailing, 8)
            }

            content
                .offset(x: offsetX)
        }
        .background(
            SwipeScrollMonitorRepresentable(
                enabled: enabled,
                onOffsetChanged: { newOffset in
                    offsetX = newOffset
                },
                onSpringBack: {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                        offsetX = 0
                    }
                },
                onTriggerReply: onReply
            )
        )
    }
}

extension View {
    func swipeToReply(enabled: Bool, onReply: @escaping () -> Void) -> some View {
        modifier(SwipeToReplyModifier(enabled: enabled, onReply: onReply))
    }
}

private struct SwipeScrollMonitorRepresentable: NSViewRepresentable {
    let enabled: Bool
    let onOffsetChanged: (CGFloat) -> Void
    let onSpringBack: () -> Void
    let onTriggerReply: () -> Void

    func makeNSView(context: Context) -> SwipeTrackerNSView {
        let view = SwipeTrackerNSView()
        view.enabled = enabled
        view.onOffsetChanged = onOffsetChanged
        view.onSpringBack = onSpringBack
        view.onTriggerReply = onTriggerReply
        return view
    }

    func updateNSView(_ nsView: SwipeTrackerNSView, context: Context) {
        nsView.enabled = enabled
        nsView.onOffsetChanged = onOffsetChanged
        nsView.onSpringBack = onSpringBack
        nsView.onTriggerReply = onTriggerReply
    }
}

private struct UncheckedEventBox: @unchecked Sendable {
    let event: NSEvent
}

@MainActor
private final class SwipeMonitorCenter {
    static let shared = SwipeMonitorCenter()

    enum AxisLock {
        case horizontal
        case vertical
    }

    private let trackedViews = NSHashTable<SwipeTrackerNSView>.weakObjects()
    private var monitor: Any?
    private weak var activeView: SwipeTrackerNSView?
    private var axisLock: AxisLock?
    private var rawAccumulatedX: CGFloat = 0
    private var didCrossThreshold = false

    func register(_ view: SwipeTrackerNSView) {
        if !trackedViews.contains(view) {
            trackedViews.add(view)
        }
        installMonitorIfNeeded()
    }

    func unregister(_ view: SwipeTrackerNSView) {
        trackedViews.remove(view)
        if activeView === view {
            activeView = nil
            axisLock = nil
            rawAccumulatedX = 0
            didCrossThreshold = false
        }
        if trackedViews.allObjects.isEmpty, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            if Thread.isMainThread {
                let box = UncheckedEventBox(event: event)
                let handled = MainActor.assumeIsolated {
                    SwipeMonitorCenter.shared.handleScrollEvent(box.event) != nil
                }
                return handled ? event : nil
            }
            return event
        }
    }

    private func handleScrollEvent(_ event: NSEvent) -> NSEvent? {
        guard event.hasPreciseScrollingDeltas, event.momentumPhase == [] else {
            return event
        }

        let phase = event.phase
        if phase == .began {
            activeView = nil
            axisLock = nil
            rawAccumulatedX = 0
            didCrossThreshold = false
            return event
        }

        if phase == .ended || phase == .cancelled {
            let wasHorizontal = (axisLock == .horizontal)
            let triggered = didCrossThreshold
            let target = activeView
            activeView = nil
            axisLock = nil
            rawAccumulatedX = 0
            didCrossThreshold = false
            if wasHorizontal, let target {
                target.onSpringBack?()
                if triggered {
                    target.onTriggerReply?()
                }
                return nil
            }
            return event
        }

        guard phase == .changed else {
            return event
        }

        if axisLock == .vertical {
            return event
        }

        let dx = normalizedFingerDeltaX(event)
        if axisLock == nil {
            let dy = event.scrollingDeltaY
            if abs(dy) > abs(dx) && abs(dy) > 1.2 {
                axisLock = .vertical
                return event
            }
            guard dx < -1.5 && abs(dx) > abs(dy) * 1.25, let eventWindow = event.window else {
                return event
            }

            let windowPoint = event.locationInWindow
            if let hit = trackedViews.allObjects.first(where: { view in
                guard view.enabled,
                      let w = view.window,
                      w === eventWindow,
                      !view.isHiddenOrHasHiddenAncestor else {
                    return false
                }
                let localPt = view.convert(windowPoint, from: nil)
                return view.bounds.contains(localPt)
            }) {
                activeView = hit
                axisLock = .horizontal
            } else {
                axisLock = .vertical
                return event
            }
        }

        guard let target = activeView else {
            return event
        }

        rawAccumulatedX = min(0, rawAccumulatedX + dx)
        let visualOffset = max(-62, rawAccumulatedX * 0.65)
        if visualOffset <= -38 && !didCrossThreshold {
            didCrossThreshold = true
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        } else if visualOffset > -34 {
            didCrossThreshold = false
        }

        target.onOffsetChanged?(visualOffset)
        return nil
    }

    private func normalizedFingerDeltaX(_ event: NSEvent) -> CGFloat {
        event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
    }
}

private final class SwipeTrackerNSView: NSView {
    var enabled: Bool = false
    var onOffsetChanged: ((CGFloat) -> Void)?
    var onSpringBack: (() -> Void)?
    var onTriggerReply: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            SwipeMonitorCenter.shared.register(self)
        } else {
            SwipeMonitorCenter.shared.unregister(self)
        }
    }
}
