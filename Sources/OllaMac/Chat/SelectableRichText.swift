import AppKit
import SwiftUI

/// Read-only selectable AppKit text view with tight intrinsic wrapping and optional
/// selection-driven Quote action on macOS 11 through macOS 27.
struct SelectableRichText: View {
    let attributedString: NSAttributedString
    let maxWidth: CGFloat
    let onQuoteSelection: ((String) -> Void)?

    @State private var selectedText: String = ""
    @State private var selectionRect: CGRect = .zero

    private var measuredSize: CGSize {
        Self.measure(attributedString: attributedString, maxWidth: max(40, maxWidth))
    }

    var body: some View {
        let size = measuredSize
        SelectableTextRepresentable(
            attributedString: attributedString,
            targetSize: size,
            onQuoteSelection: onQuoteSelection,
            onSelectionChanged: { text, rect in
                selectedText = text
                selectionRect = rect
            }
        )
        .frame(width: size.width, height: size.height)
        .overlay(quoteFloatingPill, alignment: .topLeading)
    }

    @ViewBuilder
    private var quoteFloatingPill: some View {
        if let onQuoteSelection, !selectedText.isEmpty {
            let maxX = max(8, measuredSize.width - 70)
            let pillX = min(max(selectionRect.midX - 30, 0), maxX)
            let pillY = max(-28, selectionRect.minY - 28)

            Button(action: {
                let captured = selectedText
                selectedText = ""
                NSApp.sendAction(#selector(BubbleNSTextView.clearSelection(_:)), to: nil, from: nil)
                onQuoteSelection(captured)
            }) {
                HStack(spacing: 4) {
                    Image(systemName: "quote.bubble.fill")
                        .font(.system(size: 10.5))
                    Text("Quote")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.accentColor)
                )
                .shadow(color: Color.black.opacity(0.22), radius: 4, x: 0, y: 2)
            }
            .buttonStyle(PlainButtonStyle())
            .offset(x: pillX, y: pillY)
            .zIndex(50)
            .help("Quote selected text in reply")
        }
    }

    private static func measure(attributedString: NSAttributedString, maxWidth: CGFloat) -> CGSize {
        if attributedString.length == 0 {
            return CGSize(width: 1, height: 16)
        }
        let storage = NSTextStorage(attributedString: attributedString)
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: NSSize(width: maxWidth, height: .greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
        lm.ensureLayout(for: tc)
        let rect = lm.usedRect(for: tc)
        return CGSize(
            width: min(maxWidth, ceil(rect.width) + 2),
            height: max(14, ceil(rect.height))
        )
    }
}

private struct SelectableTextRepresentable: NSViewRepresentable {
    let attributedString: NSAttributedString
    let targetSize: CGSize
    let onQuoteSelection: ((String) -> Void)?
    let onSelectionChanged: (String, CGRect) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectionChanged: onSelectionChanged)
    }

    func makeNSView(context: Context) -> BubbleNSTextView {
        let textView = BubbleNSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true
        textView.importsGraphics = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: targetSize.width, height: .greatestFiniteMagnitude)
        textView.delegate = context.coordinator
        textView.onQuoteSelection = onQuoteSelection
        textView.onDidResignFocus = { [weak coordinator = context.coordinator] in
            coordinator?.clearSelectionNotification()
        }
        textView.textStorage?.setAttributedString(attributedString)
        return textView
    }

    func updateNSView(_ nsView: BubbleNSTextView, context: Context) {
        context.coordinator.onSelectionChanged = onSelectionChanged
        nsView.onQuoteSelection = onQuoteSelection
        nsView.textContainer?.containerSize = NSSize(width: targetSize.width, height: .greatestFiniteMagnitude)

        if let storage = nsView.textStorage, !storage.isEqual(to: attributedString) {
            let currentRange = nsView.selectedRange()
            storage.setAttributedString(attributedString)
            let clampedLoc = min(currentRange.location, storage.length)
            let clampedLen = min(currentRange.length, max(0, storage.length - clampedLoc))
            if currentRange.length > 0 && clampedLen > 0 {
                nsView.setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
            }
        }
        nsView.invalidateIntrinsicContentSize()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onSelectionChanged: (String, CGRect) -> Void

        init(onSelectionChanged: @escaping (String, CGRect) -> Void) {
            self.onSelectionChanged = onSelectionChanged
        }

        func clearSelectionNotification() {
            DispatchQueue.main.async {
                self.onSelectionChanged("", .zero)
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let range = textView.selectedRange()
            guard range.length > 0,
                  let fullStr = textView.string as NSString?,
                  range.location + range.length <= fullStr.length else {
                clearSelectionNotification()
                return
            }

            let selected = fullStr.substring(with: range)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selected.isEmpty else {
                clearSelectionNotification()
                return
            }

            var bounding = CGRect.zero
            if let lm = textView.layoutManager, let tc = textView.textContainer {
                let glyphRange = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                bounding = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
            }
            DispatchQueue.main.async {
                self.onSelectionChanged(selected, bounding)
            }
        }
    }
}

private final class BubbleNSTextView: NSTextView {
    var onQuoteSelection: ((String) -> Void)?
    var onDidResignFocus: (() -> Void)?

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            setSelectedRange(NSRange(location: 0, length: 0))
            onDidResignFocus?()
        }
        return ok
    }

    @objc func clearSelection(_ sender: Any?) {
        setSelectedRange(NSRange(location: 0, length: 0))
        onDidResignFocus?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let range = selectedRange()
        if range.length > 0,
           let onQuoteSelection,
           let text = (string as NSString?)?.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            let item = NSMenuItem(title: "Quote in Reply", action: #selector(quoteMenuClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = text
            item.image = NSImage(systemSymbolName: "quote.bubble", accessibilityDescription: "Quote in Reply")
            let _ = onQuoteSelection
            menu.insertItem(item, at: 0)
            menu.insertItem(NSMenuItem.separator(), at: 1)
        }
        return menu
    }

    @objc private func quoteMenuClicked(_ sender: NSMenuItem) {
        guard let quote = sender.representedObject as? String, !quote.isEmpty else { return }
        onQuoteSelection?(quote)
        clearSelection(nil)
    }
}
