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
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        textView.placeholderString = placeholder
        textView.onLayoutWidthChanged = { [weak coordinator = context.coordinator, weak textView] in
            guard let textView else { return }
            coordinator?.recalculateHeight(textView: textView)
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

        if textView.string != text {
            textView.string = text
            textView.needsDisplay = true
            context.coordinator.recalculateHeight(textView: textView)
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
            recalculateHeight(textView: textView)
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

        func recalculateHeight(textView: NSTextView) {
            let minSingleLineHeight: CGFloat = 28
            if textView.string.isEmpty {
                if abs(minSingleLineHeight - dynamicHeight) > 0.5 {
                    DispatchQueue.main.async {
                        self.dynamicHeight = minSingleLineHeight
                    }
                }
                return
            }

            guard let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer,
                  textView.bounds.width > 40 else {
                return
            }

            let containerWidth = max(40, textView.bounds.width - textView.textContainerInset.width * 2.0)
            if abs(textContainer.containerSize.width - containerWidth) > 1.0 {
                textContainer.containerSize = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
            }

            layoutManager.ensureLayout(for: textContainer)
            let usedRect = layoutManager.usedRect(for: textContainer)
            let inset = textView.textContainerInset
            let measured = ceil(usedRect.height + inset.height * 2.0)
            let clamped = min(130, max(minSingleLineHeight, measured))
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
