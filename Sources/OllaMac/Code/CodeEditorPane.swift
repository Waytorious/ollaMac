import AppKit
import OllamaKit
import SwiftUI

struct CodeEditorPane: View {
    @ObservedObject var chatController: ChatController
    @ObservedObject var workspaceState: CodeWorkspaceState
    let conversationId: String

    var body: some View {
        VStack(spacing: 0) {
            if !workspaceState.tabs.isEmpty {
                tabBar
                Divider().opacity(0.45)
            }

            if let tab = workspaceState.activeTab {
                switch tab.kind {
                case .file(let absPath, let relPath):
                    FileEditorContainerView(
                        chatController: chatController,
                        workspaceState: workspaceState,
                        conversationId: conversationId,
                        absPath: absPath,
                        relPath: relPath
                    )
                    .id(tab.id)
                case .diff(let title, let relPath, let wsPath, let unifiedDiff, let additions, let deletions, let checkpointId):
                    DiffViewerPane(
                        title: title,
                        relativePath: relPath,
                        workspacePath: wsPath,
                        unifiedDiff: unifiedDiff,
                        additions: additions,
                        deletions: deletions,
                        checkpointId: checkpointId,
                        onOpenFile: {
                            workspaceState.openFile(workspacePath: wsPath, relativePath: relPath)
                        },
                        onRevert: checkpointId.map { cpId in
                            {
                                do {
                                    try chatController.revertCheckpoint(checkpointId: cpId, conversationId: conversationId)
                                    workspaceState.closeDiffTabForCheckpoint(checkpointId: cpId)
                                    workspaceState.bumpRefresh()
                                    NotificationCenter.default.post(name: .ollamacCheckpointsDidChange, object: nil)
                                } catch {
                                    workspaceState.editorNotice = error.localizedDescription
                                }
                            }
                        }
                    )
                    .id(tab.id)
                }
            } else {
                emptyEditorView
            }
        }
        .background(AppTheme.codeBackground)
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(workspaceState.tabs) { tab in
                    let isActive = tab.id == workspaceState.activeTabId
                    let isDirty = tab.filePath.map { workspaceState.dirtyFilePaths.contains($0) } ?? false
                    CodeTabChipView(
                        tab: tab,
                        isActive: isActive,
                        isDirty: isDirty,
                        onSelect: { workspaceState.activeTabId = tab.id },
                        onClose: { workspaceState.closeTab(id: tab.id) }
                    )
                }
            }
        }
        .frame(height: 28)
        .background(AppTheme.codeHeaderBackground)
    }

    private var emptyEditorView: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 30))
                .foregroundColor(Color(NSColor.tertiaryLabelColor))
            Text("No file open")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
            Text("Select a file from the Explorer to inspect or edit. Use ⌘F to find and ⌘S to save.")
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.codeBackground)
    }
}

private struct CodeTabChipView: View {
    let tab: CodeTab
    let isActive: Bool
    let isDirty: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovering = false

    private var isDiff: Bool {
        if case .diff = tab.kind { return true }
        return false
    }

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onSelect) {
                HStack(spacing: 4) {
                    Image(systemName: isDiff ? "arrow.left.arrow.right" : "doc.text")
                        .font(.system(size: 10))
                        .foregroundColor(isActive ? Color.accentColor : .secondary)
                    Text(tab.title)
                        .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                        .foregroundColor(isActive ? Color(NSColor.labelColor) : .secondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())

            if isDirty && !isHovering {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
            } else {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(PlainButtonStyle())
                .opacity(isHovering || isActive ? 1.0 : 0.0)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(isActive ? AppTheme.codeBackground : Color.clear)
        .overlay(
            Rectangle()
                .fill(isActive ? Color.accentColor : Color.clear)
                .frame(height: 1.5),
            alignment: .bottom
        )
        .overlay(
            Rectangle()
                .fill(AppTheme.hairline.opacity(0.4))
                .frame(width: 0.75),
            alignment: .trailing
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

private struct FileEditorContainerView: View {
    @ObservedObject var chatController: ChatController
    @ObservedObject var workspaceState: CodeWorkspaceState
    let conversationId: String
    let absPath: String
    let relPath: String

    private static let maxEditableBytes: Int = 2 * 1024 * 1024

    @State private var loadedText: String = ""
    @State private var currentText: String = ""
    @State private var isLoaded: Bool = false
    @State private var loadError: String?
    @State private var isBinaryOrTooLarge: Bool = false
    @State private var fileModDate: Date?
    @State private var fileSizeBytes: Int = 0
    @State private var showExternalChangeBanner: Bool = false
    @State private var reloadToken: Int = 0

    private var isDirty: Bool {
        workspaceState.dirtyFilePaths.contains(absPath)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Breadcrumb + Save status strip
            HStack(spacing: 6) {
                Text(relPath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                if isDirty {
                    Button("Save") {
                        saveFile()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .help("Save file (⌘S)")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(AppTheme.codeHeaderBackground.opacity(0.75))

            if showExternalChangeBanner {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11))
                        .foregroundColor(Color(NSColor.systemOrange))
                    Text("This file changed on disk.")
                        .font(.system(size: 11))
                        .foregroundColor(Color(NSColor.labelColor))
                    Spacer()
                    Button("Reload") {
                        showExternalChangeBanner = false
                        loadFileFromDisk()
                    }
                    .font(.system(size: 11, weight: .medium))
                    Button("Keep Mine") {
                        showExternalChangeBanner = false
                        refreshDiskStamp()
                    }
                    .font(.system(size: 11))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(NSColor.systemOrange).opacity(0.12))
                Divider().opacity(0.4)
            }

            Divider().opacity(0.35)

            if let err = loadError {
                VStack(spacing: 8) {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: absPath)])
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isBinaryOrTooLarge {
                VStack(spacing: 8) {
                    Image(systemName: "doc.zipper")
                        .font(.system(size: 28))
                        .foregroundColor(.secondary)
                    Text("Binary or large file (> 2 MB) cannot be edited inline.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: absPath)])
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !isLoaded {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.6).frame(width: 14, height: 14)
                    Text("Loading…")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CodeEditorRepresentable(
                    text: $currentText,
                    filePath: absPath,
                    reloadToken: reloadToken,
                    onTextEdited: { newVal in
                        let dirty = (newVal != loadedText)
                        workspaceState.markDirty(absPath, isDirty: dirty)
                    },
                    onSaveShortcut: {
                        saveFile()
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            loadFileFromDisk()
        }
        .onChange(of: workspaceState.fileTreeRefreshToken) { _ in
            checkExternalDiskChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            checkExternalDiskChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .ollamacSaveEditor)) { _ in
            guard workspaceState.activeTab?.filePath == absPath else { return }
            saveFile()
        }
    }

    private func loadFileFromDisk() {
        let url = URL(fileURLWithPath: absPath)
        let path = absPath
        let maxBytes = Self.maxEditableBytes
        Task { @MainActor in
            enum LoadResult: Sendable {
                case loaded(String, Int, Date?)
                case binaryOrTooLarge(Int, Date?)
                case failed(String)
            }
            let result = await Task.detached(priority: .userInitiated) { () -> LoadResult in
                do {
                    let attrs = try FileManager.default.attributesOfItem(atPath: path)
                    let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
                    let mtime = attrs[.modificationDate] as? Date
                    if size > maxBytes || WorkspaceJail.isBinaryFile(at: url) {
                        return .binaryOrTooLarge(size, mtime)
                    }
                    let data = try Data(contentsOf: url)
                    guard let str = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                        return .binaryOrTooLarge(size, mtime)
                    }
                    return .loaded(str, size, mtime)
                } catch {
                    return .failed("Unable to open file: \(error.localizedDescription)")
                }
            }.value

            switch result {
            case .binaryOrTooLarge(let size, let mtime):
                self.isBinaryOrTooLarge = true
                self.loadError = nil
                self.fileSizeBytes = size
                self.fileModDate = mtime
                self.isLoaded = true
            case .loaded(let str, let size, let mtime):
                self.isBinaryOrTooLarge = false
                self.loadError = nil
                self.loadedText = str
                self.currentText = str
                self.fileSizeBytes = size
                self.fileModDate = mtime
                self.showExternalChangeBanner = false
                self.workspaceState.markDirty(path, isDirty: false)
                self.isLoaded = true
                self.reloadToken &+= 1
            case .failed(let message):
                self.loadError = message
                self.isLoaded = true
            }
        }
    }

    private func saveFile() {
        guard isLoaded, !isBinaryOrTooLarge, loadError == nil else { return }
        let wsPath = workspaceState.activeWorkspacePath
        if !wsPath.isEmpty {
            guard let jail = try? WorkspaceJail(rootPath: wsPath),
                  (try? jail.resolve(relPath, mustExist: false, allowRoot: false)) != nil else {
                workspaceState.editorNotice = "Refused to save outside workspace."
                return
            }
        }
        let targetURL = URL(fileURLWithPath: absPath)
        let snapshot = currentText
        do {
            try Data(snapshot.utf8).write(to: targetURL, options: [.atomic])
            loadedText = snapshot
            workspaceState.markDirty(absPath, isDirty: false)
            refreshDiskStamp()
            chatController.refreshWorkspaceGitStatus(for: conversationId)
        } catch {
            workspaceState.editorNotice = "Save failed: \(error.localizedDescription)"
        }
    }

    private func refreshDiskStamp() {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: absPath) {
            fileModDate = attrs[.modificationDate] as? Date
            fileSizeBytes = (attrs[.size] as? NSNumber)?.intValue ?? 0
        }
    }

    private func checkExternalDiskChange() {
        guard isLoaded, !isBinaryOrTooLarge,
              let attrs = try? FileManager.default.attributesOfItem(atPath: absPath) else { return }
        let mtime = attrs[.modificationDate] as? Date
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        if mtime != fileModDate || size != fileSizeBytes {
            if isDirty {
                showExternalChangeBanner = true
            } else {
                loadFileFromDisk()
            }
        }
    }
}

// MARK: - AppKit Editor & Line Number Gutter

final class CodeEditorTextView: NSTextView {
    var onSaveShortcut: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
            if chars == "s" {
                onSaveShortcut?()
                return true
            }
            if chars == "f" {
                openFindBar()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func insertTab(_ sender: Any?) {
        insertText("    ", replacementRange: selectedRange())
    }

    func openFindBar() {
        let item = NSMenuItem()
        item.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
        performFindPanelAction(item)
    }
}

final class LineNumberRulerView: NSRulerView {
    private weak var textView: NSTextView?

    init(scrollView: NSScrollView, textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        self.clientView = textView
        self.ruleThickness = 44
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer,
              let scrollView else {
            return
        }

        let bg = NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.10, green: 0.10, blue: 0.11, alpha: 1.0)
                : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1.0)
        }
        bg.setFill()
        rect.fill()

        NSColor.separatorColor.withAlphaComponent(0.35).setFill()
        NSRect(x: bounds.width - 0.75, y: rect.minY, width: 0.75, height: rect.height).fill()

        let visibleRect = scrollView.contentView.bounds
        let origin = textView.textContainerOrigin
        let glyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: container)
        let string = textView.string as NSString

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor
        ]

        // Count line number at start of visible range
        var lineNumber = 1
        let startChar = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil).location
        if startChar > 0 {
            let prefixRange = NSRange(location: 0, length: min(startChar, string.length))
            string.enumerateSubstrings(in: prefixRange, options: [.byLines, .substringNotRequired]) { _, _, _, _ in
                lineNumber += 1
            }
        }

        var idx = glyphRange.location
        let maxGlyph = NSMaxRange(glyphRange)
        while idx < maxGlyph {
            let charIdx = layoutManager.characterIndexForGlyph(at: idx)
            let lineRange = string.lineRange(for: NSRange(location: charIdx, length: 0))
            let lineGlyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: idx, effectiveRange: nil)
            let yPos = lineRect.minY + origin.y - visibleRect.minY

            let label = "\(lineNumber)" as NSString
            let labelSize = label.size(withAttributes: attrs)
            let drawPoint = NSPoint(
                x: ruleThickness - labelSize.width - 8,
                y: yPos + (lineRect.height - labelSize.height) * 0.5
            )
            label.draw(at: drawPoint, withAttributes: attrs)

            idx = NSMaxRange(lineGlyphRange)
            if idx == glyphRange.location { break }
            lineNumber += 1
        }
    }
}

private struct CodeEditorRepresentable: NSViewRepresentable {
    @Binding var text: String
    let filePath: String
    let reloadToken: Int
    let onTextEdited: (String) -> Void
    let onSaveShortcut: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            language: SyntaxLanguage.detect(filePath: filePath),
            onTextEdited: onTextEdited
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(AppTheme.codeBackground)

        let textView = CodeEditorTextView()
        textView.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.drawsBackground = true
        textView.backgroundColor = NSColor(AppTheme.codeBackground)
        textView.textColor = NSColor.labelColor
        textView.insertionPointColor = NSColor.labelColor
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = context.coordinator
        textView.onSaveShortcut = onSaveShortcut

        scroll.documentView = textView
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        let ruler = LineNumberRulerView(scrollView: scroll, textView: textView)
        scroll.verticalRulerView = ruler

        context.coordinator.attach(textView: textView, scrollView: scroll, ruler: ruler)
        context.coordinator.setText(text, in: textView)
        context.coordinator.lastReloadToken = reloadToken
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? CodeEditorTextView else { return }
        textView.onSaveShortcut = onSaveShortcut
        context.coordinator.onTextEdited = onTextEdited
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            context.coordinator.setText(text, in: textView)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        let language: SyntaxLanguage
        var onTextEdited: (String) -> Void
        var lastReloadToken: Int = -1

        private weak var textView: CodeEditorTextView?
        private weak var ruler: LineNumberRulerView?
        private var boundsObserver: NSObjectProtocol?
        private var findObserver: NSObjectProtocol?
        private var highlightTask: Task<Void, Never>?
        private var highlightGeneration: Int = 0
        private var isApplyingProgrammaticText = false

        init(text: Binding<String>, language: SyntaxLanguage, onTextEdited: @escaping (String) -> Void) {
            _text = text
            self.language = language
            self.onTextEdited = onTextEdited
        }

        deinit {
            highlightTask?.cancel()
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
            if let findObserver { NotificationCenter.default.removeObserver(findObserver) }
        }

        func attach(textView: CodeEditorTextView, scrollView: NSScrollView, ruler: LineNumberRulerView) {
            self.textView = textView
            self.ruler = ruler
            scrollView.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak ruler] _ in
                ruler?.needsDisplay = true
            }
            findObserver = NotificationCenter.default.addObserver(
                forName: .ollamacFindInEditor,
                object: nil,
                queue: .main
            ) { [weak textView] _ in
                textView?.openFindBar()
            }
        }

        func setText(_ newValue: String, in textView: NSTextView) {
            isApplyingProgrammaticText = true
            textView.string = newValue
            isApplyingProgrammaticText = false
            textView.textStorage?.setAttributes([
                .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
                .foregroundColor: NSColor.labelColor
            ], range: NSRange(location: 0, length: (newValue as NSString).length))
            ruler?.needsDisplay = true
            scheduleHighlight(text: newValue, delayMs: 0)
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingProgrammaticText, let tv = textView else { return }
            let newText = tv.string
            text = newText
            onTextEdited(newText)
            ruler?.needsDisplay = true
            scheduleHighlight(text: newText, delayMs: 60)
        }

        private func scheduleHighlight(text: String, delayMs: UInt64) {
            highlightTask?.cancel()
            guard language != .plain else { return }
            highlightGeneration &+= 1
            let gen = highlightGeneration
            let lang = language
            highlightTask = Task.detached(priority: .utility) { [weak self] in
                if delayMs > 0 {
                    try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                }
                if Task.isCancelled { return }
                let spans = SyntaxHighlighter.highlight(text, language: lang)
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    guard let self, gen == self.highlightGeneration, let tv = self.textView, let storage = tv.textStorage else { return }
                    let fullLen = storage.length
                    guard fullLen == (text as NSString).length else { return }
                    tv.undoManager?.disableUndoRegistration()
                    storage.beginEditing()
                    storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location: 0, length: fullLen))
                    for span in spans {
                        if span.location >= 0 && span.location + span.length <= fullLen {
                            storage.addAttribute(
                                .foregroundColor,
                                value: SyntaxHighlighter.color(for: span.kind),
                                range: NSRange(location: span.location, length: span.length)
                            )
                        }
                    }
                    storage.endEditing()
                    tv.undoManager?.enableUndoRegistration()
                }
            }
        }
    }
}
