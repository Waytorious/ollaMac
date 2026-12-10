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

private final class SwipeTrackerNSView: NSView {
    enum AxisLock {
        case horizontal
        case vertical
    }

    var enabled: Bool = false
    var onOffsetChanged: ((CGFloat) -> Void)?
    var onSpringBack: (() -> Void)?
    var onTriggerReply: (() -> Void)?

    private var monitor: Any?
    private var axisLock: AxisLock?
    private var rawAccumulatedX: CGFloat = 0
    private var didCrossThreshold = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.handleScrollEvent(event)
            }
        } else if window == nil {
            removeMonitor()
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func handleScrollEvent(_ event: NSEvent) -> NSEvent? {
        guard enabled, let window, event.window === window else {
            return event
        }
        guard event.hasPreciseScrollingDeltas, event.momentumPhase == [] else {
            return event
        }

        let phase = event.phase
        if phase == .began {
            axisLock = nil
            rawAccumulatedX = 0
            didCrossThreshold = false
            return event
        }

        if phase == .ended || phase == .cancelled {
            let wasHorizontal = (axisLock == .horizontal)
            let triggered = didCrossThreshold
            axisLock = nil
            rawAccumulatedX = 0
            didCrossThreshold = false
            if wasHorizontal {
                DispatchQueue.main.async {
                    self.onSpringBack?()
                    if triggered {
                        self.onTriggerReply?()
                    }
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

        let locationInView = convert(event.locationInWindow, from: nil)
        if axisLock == nil {
            guard bounds.contains(locationInView) else {
                return event
            }
            let dx = normalizedFingerDeltaX(event)
            let dy = event.scrollingDeltaY
            if abs(dy) > abs(dx) && abs(dy) > 1.2 {
                axisLock = .vertical
                return event
            }
            if dx < -1.5 && abs(dx) > abs(dy) * 1.25 {
                axisLock = .horizontal
            } else {
                return event
            }
        }

        let dx = normalizedFingerDeltaX(event)
        rawAccumulatedX = min(0, rawAccumulatedX + dx)
        let visualOffset = max(-62, rawAccumulatedX * 0.65)
        if visualOffset <= -38 && !didCrossThreshold {
            didCrossThreshold = true
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        } else if visualOffset > -34 {
            didCrossThreshold = false
        }

        DispatchQueue.main.async {
            self.onOffsetChanged?(visualOffset)
        }
        return nil
    }

    private func normalizedFingerDeltaX(_ event: NSEvent) -> CGFloat {
        event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
    }
}
