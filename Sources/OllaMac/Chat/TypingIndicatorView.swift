import AppKit
import SwiftUI

struct TypingIndicatorView: View {
    @State private var phase: Int = 0
    private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private let timer = Timer.publish(every: 0.35, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Color(NSColor.secondaryLabelColor))
                    .frame(width: 7, height: 7)
                    .opacity(dotOpacity(for: index))
                    .scaleEffect(dotScale(for: index))
            }
        }
        .padding(.leading, 19)
        .padding(.trailing, 13)
        .padding(.vertical, 11)
        .background(
            ChatBubbleShape(isOutgoing: false, showTail: true)
                .fill(AppTheme.incomingBubble)
        )
        .onReceive(timer) { _ in
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                phase = (phase + 1) % 3
            }
        }
        .accessibilityLabel("Model is typing")
    }

    private func dotOpacity(for index: Int) -> Double {
        if reduceMotion { return 0.65 }
        return phase == index ? 0.95 : 0.32
    }

    private func dotScale(for index: Int) -> CGFloat {
        if reduceMotion { return 1.0 }
        return phase == index ? 1.15 : 0.9
    }
}
