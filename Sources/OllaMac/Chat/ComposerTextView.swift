import AppKit
import SwiftUI

struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var dynamicHeight: CGFloat
    let placeholder: String
    let isDisabled: Bool
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let onPasteFileURLs: ([URL]) -> Void
    let onPasteImageData: (Data) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            dynamicHeight: $dynamicHeight,
            onSubmit: onSubmit,
            onCancel: onCancel,
            onPasteFileURLs: onPasteFileURLs,
            onPasteImageData: onPasteImageData
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = OllaComposerNSTextView()
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 13.5)
        textView.textColor = NSColor.labelColor
        textView.insertionPointColor = NSColor.controlAccentColor
        textView.textContainerInset = NSSize(width: 2, height: 5)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        textView.placeholderString = placeholder
        textView.onLayoutWidthChanged = { [weak coordinator = context.coordinator, weak textView, weak scrollView] in
            guard let textView, let scrollView else { return }
            coordinator?.recalculateHeight(textView: textView, scrollView: scrollView)
        }

        scrollView.documentView = textView
        context.coordinator.observeFocus(textView: textView)
        if text.isEmpty {
            DispatchQueue.main.async {
                if abs(self.dynamicHeight - 28) > 0.5 {
                    self.dynamicHeight = 28
                }
            }
        }
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? OllaComposerNSTextView else { return }
        textView.placeholderString = placeholder
        textView.isEditable = !isDisabled

        let targetWidth = max(40, nsView.contentSize.width)
        if abs(textView.frame.width - targetWidth) > 0.5 {
            textView.setFrameSize(NSSize(width: targetWidth, height: max(28, textView.frame.height)))
        }

        if textView.string != text {
            textView.string = text
            textView.needsDisplay = true
            context.coordinator.recalculateHeight(textView: textView, scrollView: nsView)
            if text.isEmpty {
                let minH = max(28, nsView.contentSize.height)
                textView.setFrameSize(NSSize(width: targetWidth, height: minH))
                nsView.contentView.scroll(to: .zero)
            }
        } else {
            context.coordinator.recalculateHeight(textView: textView, scrollView: nsView)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        @Binding var dynamicHeight: CGFloat
        let onSubmit: () -> Void
        let onCancel: () -> Void
        let onPasteFileURLs: ([URL]) -> Void
        let onPasteImageData: (Data) -> Void
        private var focusObserver: NSObjectProtocol?

        init(
            text: Binding<String>,
            dynamicHeight: Binding<CGFloat>,
            onSubmit: @escaping () -> Void,
            onCancel: @escaping () -> Void,
            onPasteFileURLs: @escaping ([URL]) -> Void,
            onPasteImageData: @escaping (Data) -> Void
        ) {
            _text = text
            _dynamicHeight = dynamicHeight
            self.onSubmit = onSubmit
            self.onCancel = onCancel
            self.onPasteFileURLs = onPasteFileURLs
            self.onPasteImageData = onPasteImageData
        }

        deinit {
            if let focusObserver {
                NotificationCenter.default.removeObserver(focusObserver)
            }
        }

        func observeFocus(textView: NSTextView) {
            focusObserver = NotificationCenter.default.addObserver(
                forName: .ollamacFocusComposer,
                object: nil,
                queue: .main
            ) { [weak textView] _ in
                guard let textView else { return }
                textView.window?.makeFirstResponder(textView)
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? OllaComposerNSTextView else { return }
            text = textView.string
            textView.needsDisplay = true
            recalculateHeight(textView: textView, scrollView: textView.enclosingScrollView)
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                onCancel()
                return true
            }
            return false
        }

        func recalculateHeight(textView: NSTextView, scrollView: NSScrollView? = nil) {
            let minSingleLineHeight: CGFloat = 28
            let currentScrollView = scrollView ?? textView.enclosingScrollView
            let availableWidth = currentScrollView?.contentSize.width ?? textView.bounds.width

            let currentString = textView.string
            if currentString.isEmpty {
                if abs(minSingleLineHeight - dynamicHeight) > 0.5 {
                    DispatchQueue.main.async {
                        self.dynamicHeight = minSingleLineHeight
                    }
                }
                if availableWidth > 40 {
                    textView.setFrameSize(NSSize(width: availableWidth, height: minSingleLineHeight))
                }
                return
            }

            guard availableWidth > 40 else { return }

            let font = textView.font ?? NSFont.systemFont(ofSize: 13.5)
            let inset = textView.textContainerInset
            let linePadding = textView.textContainer?.lineFragmentPadding ?? 5.0
            let containerWidth = max(40, availableWidth - inset.width * 2.0)

            // Measure offscreen via an isolated NSTextStorage + NSLayoutManager so shrinking text
            // NEVER suffers from live NSTextView frame/usedRect caching or stale container heights.
            let storage = NSTextStorage(string: currentString, attributes: [.font: font])
            let layoutManager = NSLayoutManager()
            let container = NSTextContainer(containerSize: NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = linePadding
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            layoutManager.ensureLayout(for: container)

            let usedRect = layoutManager.usedRect(for: container)
            let trailingLineExtra: CGFloat = currentString.hasSuffix("\n")
                ? layoutManager.defaultLineHeight(for: font)
                : 0
            let measured = ceil(usedRect.height + trailingLineExtra + inset.height * 2.0)
            let clamped = min(130, max(minSingleLineHeight, measured))

            let targetTextHeight = max(clamped, currentScrollView?.contentSize.height ?? clamped)
            if currentString.count > 0 && measured <= 130, abs(textView.frame.height - targetTextHeight) > 0.5 {
                textView.setFrameSize(NSSize(width: availableWidth, height: targetTextHeight))
            }

            if abs(clamped - dynamicHeight) > 0.5 {
                DispatchQueue.main.async {
                    self.dynamicHeight = clamped
                }
            }
        }
    }
}

private final class OllaComposerNSTextView: NSTextView {
    weak var coordinator: ComposerTextView.Coordinator?
    var onLayoutWidthChanged: (() -> Void)?
    private var lastLayoutWidth: CGFloat = 0

    var placeholderString: String = "" {
        didSet {
            if oldValue != placeholderString {
                needsDisplay = true
            }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - lastLayoutWidth) > 2.0 {
            lastLayoutWidth = newSize.width
            onLayoutWidthChanged?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !placeholderString.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 13.5),
                .foregroundColor: NSColor.placeholderTextColor
            ]
            let origin = NSPoint(x: textContainerInset.width + 5, y: textContainerInset.height)
            (placeholderString as NSString).draw(at: origin, withAttributes: attrs)
        }
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            coordinator?.onPasteFileURLs(urls)
            return
        }
        let pngType = NSPasteboard.PasteboardType("public.png")
        let jpegType = NSPasteboard.PasteboardType("public.jpeg")
        if let imgData = pb.data(forType: pngType) ?? pb.data(forType: jpegType) ?? pb.data(forType: .tiff) ?? pb.data(forType: .png) {
            coordinator?.onPasteImageData(imgData)
            return
        }
        super.paste(sender)
    }
}
