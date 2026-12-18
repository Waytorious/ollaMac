import AppKit
import OllamaKit
import SwiftUI

struct TerminalPaneView: View {
    @ObservedObject var terminalManager: TerminalManager
    @ObservedObject var chatController: ChatController
    @ObservedObject var settingsStore: OllamaSettingsStore
    let conversationId: String
    let workspacePath: String

    @State private var showDaemonsPopover = false

    private var visibleTabs: [TerminalTab] {
        terminalManager.tabs(for: conversationId)
    }

    private var activeTab: TerminalTab? {
        if let id = terminalManager.activeTabId,
           let tab = visibleTabs.first(where: { $0.id == id }) {
            return tab
        }
        return visibleTabs.first
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider().opacity(0.45)

            if let tab = activeTab {
                if case .command(let cmd, let cwd, let isDaemon) = tab.kind {
                    commandMetaStrip(tab: tab, command: cmd, cwd: cwd, isDaemon: isDaemon)
                    Divider().opacity(0.35)
                }

                TerminalOutputRepresentable(
                    tabId: tab.id,
                    outputText: tab.outputText,
                    isInteractive: {
                        if case .shell = tab.kind { return tab.isRunning }
                        return false
                    }(),
                    ptySession: terminalManager.ptySession(for: tab.id)
                )
                .id(tab.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyTerminalView
            }
        }
        .background(AppTheme.codeBackground)
        .onAppear {
            terminalManager.bind(to: chatController)
            terminalManager.ensureShellTab(
                conversationId: conversationId,
                cwd: workspacePath,
                shellPath: settingsStore.agent.resolvedShellPath,
                maxBufferBytes: settingsStore.agent.effectiveMaxTerminalBufferBytes
            )
            terminalManager.syncCommandStatuses(from: chatController.toolEventsByMessageId)
        }
        .onChange(of: conversationId) { newId in
            terminalManager.ensureShellTab(
                conversationId: newId,
                cwd: workspacePath,
                shellPath: settingsStore.agent.resolvedShellPath,
                maxBufferBytes: settingsStore.agent.effectiveMaxTerminalBufferBytes
            )
            if let first = terminalManager.tabs(for: newId).first,
               terminalManager.activeTabId == nil || !terminalManager.tabs(for: newId).contains(where: { $0.id == terminalManager.activeTabId }) {
                terminalManager.activeTabId = first.id
            }
        }
        .onChange(of: workspacePath) { newPath in
            terminalManager.ensureShellTab(
                conversationId: conversationId,
                cwd: newPath,
                shellPath: settingsStore.agent.resolvedShellPath,
                maxBufferBytes: settingsStore.agent.effectiveMaxTerminalBufferBytes
            )
        }
        .onReceive(chatController.$toolEventsByMessageId) { map in
            terminalManager.syncCommandStatuses(from: map)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(visibleTabs) { tab in
                        TerminalTabChip(
                            tab: tab,
                            isActive: tab.id == activeTab?.id,
                            onSelect: { terminalManager.activeTabId = tab.id },
                            onClose: { terminalManager.closeTab(id: tab.id) }
                        )
                    }
                }
            }

            Spacer(minLength: 4)

            if !terminalManager.activeDaemonTabs.isEmpty {
                Button(action: { showDaemonsPopover.toggle() }) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Color(NSColor.systemGreen))
                            .frame(width: 6, height: 6)
                        Text("\(terminalManager.activeDaemonTabs.count) Daemon\(terminalManager.activeDaemonTabs.count == 1 ? "" : "s")")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color(NSColor.systemGreen).opacity(0.14))
                    )
                }
                .buttonStyle(PlainButtonStyle())
                .popover(isPresented: $showDaemonsPopover, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Running Background Processes")
                            .font(.system(size: 11.5, weight: .semibold))
                        ForEach(terminalManager.activeDaemonTabs) { daemon in
                            HStack(spacing: 8) {
                                Text(daemon.title)
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineLimit(1)
                                Spacer()
                                Button("Open") {
                                    terminalManager.activeTabId = daemon.id
                                    showDaemonsPopover = false
                                }
                                .font(.system(size: 10.5))
                                Button("Kill") {
                                    terminalManager.killCommand(id: daemon.id)
                                }
                                .font(.system(size: 10.5))
                            }
                        }
                    }
                    .padding(10)
                    .frame(minWidth: 260)
                }
            }

            if let tab = activeTab {
                if case .command = tab.kind, tab.isRunning {
                    Button(action: { terminalManager.killCommand(id: tab.id) }) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10))
                            .foregroundColor(Color(NSColor.systemRed))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help("Stop running command")
                }

                Button(action: { terminalManager.clearTab(id: tab.id) }) {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(PlainButtonStyle())
                .help("Clear output")
            }

            Button(action: {
                _ = terminalManager.createShellTab(
                    conversationId: conversationId,
                    cwd: workspacePath,
                    shellPath: settingsStore.agent.resolvedShellPath,
                    maxBufferBytes: settingsStore.agent.effectiveMaxTerminalBufferBytes
                )
            }) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(PlainButtonStyle())
            .help("New Terminal Shell")
        }
        .padding(.horizontal, 6)
        .frame(height: 26)
        .background(AppTheme.codeHeaderBackground)
    }

    private func commandMetaStrip(tab: TerminalTab, command: String, cwd: String, isDaemon: Bool) -> some View {
        HStack(spacing: 6) {
            Text(command.isEmpty ? tab.title : "$ \(command)")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundColor(Color(NSColor.labelColor))
                .lineLimit(1)
                .truncationMode(.tail)
            if isDaemon {
                Text("DAEMON")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(Color(NSColor.systemGreen))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color(NSColor.systemGreen).opacity(0.14))
                    .cornerRadius(3)
            }
            Spacer(minLength: 4)
            if !cwd.isEmpty {
                Text(URL(fileURLWithPath: cwd).lastPathComponent)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            if tab.isRunning {
                ProgressView().scaleEffect(0.4).frame(width: 12, height: 12)
            } else if let code = tab.exitCode {
                Text("exit \(code)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(code == 0 ? Color(NSColor.systemGreen) : Color(NSColor.systemRed))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 20)
        .background(AppTheme.codeHeaderBackground.opacity(0.65))
    }

    private var emptyTerminalView: some View {
        VStack(spacing: 8) {
            Text("No open terminal sessions.")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            Button("New Shell") {
                _ = terminalManager.createShellTab(
                    conversationId: conversationId,
                    cwd: workspacePath,
                    shellPath: settingsStore.agent.resolvedShellPath,
                    maxBufferBytes: settingsStore.agent.effectiveMaxTerminalBufferBytes
                )
            }
            .font(.system(size: 11.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TerminalTabChip: View {
    let tab: TerminalTab
    let isActive: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovering = false

    private var iconName: String {
        switch tab.kind {
        case .shell: return "terminal"
        case .command: return "bolt.fill"
        }
    }

    private var dotColor: Color? {
        if tab.isRunning {
            if case .command = tab.kind {
                return Color(NSColor.systemGreen)
            }
            return nil
        }
        if let code = tab.exitCode {
            return code == 0 ? Color(NSColor.systemGreen).opacity(0.6) : Color(NSColor.systemRed)
        }
        return nil
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onSelect) {
                HStack(spacing: 4) {
                    if let dotColor {
                        Circle().fill(dotColor).frame(width: 5.5, height: 5.5)
                    } else {
                        Image(systemName: iconName)
                            .font(.system(size: 9.5))
                            .foregroundColor(isActive ? Color.accentColor : .secondary)
                    }
                    Text(tab.title)
                        .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                        .foregroundColor(isActive ? Color(NSColor.labelColor) : .secondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 13, height: 13)
            }
            .buttonStyle(PlainButtonStyle())
            .opacity(isHovering || isActive ? 1.0 : 0.0)
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(isActive ? AppTheme.codeBackground : Color.clear)
        .overlay(
            Rectangle()
                .fill(isActive ? Color.accentColor : Color.clear)
                .frame(height: 1.5),
            alignment: .bottom
        )
        .overlay(
            Rectangle()
                .fill(AppTheme.hairline.opacity(0.35))
                .frame(width: 0.75),
            alignment: .trailing
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

// MARK: - AppKit ANSI Terminal View

final class InteractiveTerminalTextView: NSTextView {
    weak var ptySession: PTYSession?
    var isInteractiveMode: Bool = false

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard isInteractiveMode, let pty = ptySession, pty.isRunning else {
            super.keyDown(with: event)
            return
        }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) {
            if let chars = event.charactersIgnoringModifiers?.lowercased() {
                if chars == "c" {
                    copy(nil)
                    return
                }
                if chars == "v" {
                    paste(nil)
                    return
                }
                if chars == "a" {
                    selectAll(nil)
                    return
                }
            }
            super.keyDown(with: event)
            return
        }

        if mods.contains(.control), let raw = event.charactersIgnoringModifiers?.lowercased(), let scalar = raw.unicodeScalars.first {
            let val = scalar.value
            if val >= 97 && val <= 122 {
                let ctrlByte = UInt8(val - 96)
                pty.sendData(Data([ctrlByte]))
                return
            }
            if raw == "[" {
                pty.sendData(Data([0x1B]))
                return
            }
        }

        switch event.keyCode {
        case 36, 76: pty.sendInput("\r")
        case 51: pty.sendData(Data([0x7F]))
        case 48: pty.sendInput("\t")
        case 53: pty.sendData(Data([0x1B]))
        case 126: pty.sendInput("\u{1B}[A") // Up
        case 125: pty.sendInput("\u{1B}[B") // Down
        case 124: pty.sendInput("\u{1B}[C") // Right
        case 123: pty.sendInput("\u{1B}[D") // Left
        case 115: pty.sendInput("\u{1B}[H") // Home
        case 119: pty.sendInput("\u{1B}[F") // End
        case 117: pty.sendInput("\u{1B}[3~") // Delete
        default:
            if let chars = event.characters, !chars.isEmpty {
                pty.sendInput(chars)
            }
        }
    }

    override func paste(_ sender: Any?) {
        if isInteractiveMode, let pty = ptySession, pty.isRunning,
           let str = NSPasteboard.general.string(forType: .string), !str.isEmpty {
            pty.sendInput(str)
            return
        }
        super.paste(sender)
    }

    override func mouseDown(with event: NSEvent) {
        if isInteractiveMode {
            window?.makeFirstResponder(self)
        }
        super.mouseDown(with: event)
    }
}

private struct TerminalOutputRepresentable: NSViewRepresentable {
    let tabId: String
    let outputText: String
    let isInteractive: Bool
    let ptySession: PTYSession?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(AppTheme.codeBackground)

        let textView = InteractiveTerminalTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = true
        textView.backgroundColor = NSColor(AppTheme.codeBackground)
        textView.textColor = NSColor.labelColor
        textView.textContainerInset = NSSize(width: 8, height: 6)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.ptySession = ptySession
        textView.isInteractiveMode = isInteractive

        scroll.documentView = textView
        context.coordinator.attach(scrollView: scroll, textView: textView, pty: ptySession)
        context.coordinator.render(outputText, in: textView, scrollView: scroll)
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? InteractiveTerminalTextView else { return }
        textView.ptySession = ptySession
        textView.isInteractiveMode = isInteractive
        context.coordinator.updatePTYResizeIfNeeded(scrollView: nsView, pty: ptySession)
        if context.coordinator.lastRenderedText != outputText {
            context.coordinator.render(outputText, in: textView, scrollView: nsView)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var lastRenderedText: String = ""
        private var lastRows: Int = 0
        private var lastCols: Int = 0
        private var frameObserver: NSObjectProtocol?
        private var isPinnedToBottom = true
        private var boundsObserver: NSObjectProtocol?

        deinit {
            if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        }

        func attach(scrollView: NSScrollView, textView: InteractiveTerminalTextView, pty: PTYSession?) {
            scrollView.postsFrameChangedNotifications = true
            scrollView.contentView.postsBoundsChangedNotifications = true

            frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView,
                queue: .main
            ) { [weak self, weak scrollView, weak textView] _ in
                Task { @MainActor [weak self, weak scrollView, weak textView] in
                    guard let self, let scrollView, let textView else { return }
                    self.updatePTYResizeIfNeeded(scrollView: scrollView, pty: textView.ptySession)
                }
            }

            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self, weak scrollView] _ in
                Task { @MainActor [weak self, weak scrollView] in
                    guard let self, let scrollView, let doc = scrollView.documentView else { return }
                    let visibleMaxY = scrollView.contentView.bounds.maxY
                    let docHeight = doc.bounds.height
                    self.isPinnedToBottom = (docHeight - visibleMaxY) < 40
                }
            }

            updatePTYResizeIfNeeded(scrollView: scrollView, pty: pty)
        }

        func updatePTYResizeIfNeeded(scrollView: NSScrollView, pty: PTYSession?) {
            guard let pty, pty.isRunning else { return }
            let size = scrollView.contentView.bounds.size
            guard size.width > 40 && size.height > 20 else { return }
            let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
            let charWidth = max(6.0, "M".size(withAttributes: [.font: font]).width)
            let lineHeight = max(13.0, font.ascender - font.descender + font.leading + 2)
            let cols = max(20, min(300, Int((size.width - 16) / charWidth)))
            let rows = max(4, min(150, Int((size.height - 12) / lineHeight)))
            if cols != lastCols || rows != lastRows {
                lastCols = cols
                lastRows = rows
                pty.resize(rows: rows, cols: cols)
            }
        }

        func render(_ text: String, in textView: NSTextView, scrollView: NSScrollView) {
            let shouldStickBottom = isPinnedToBottom
            lastRenderedText = text
            let attr = Self.buildAttributedTerminalText(text)
            textView.textStorage?.setAttributedString(attr)
            if shouldStickBottom {
                let endRange = NSRange(location: (textView.string as NSString).length, length: 0)
                textView.scrollRangeToVisible(endRange)
            }
        }

        private static func buildAttributedTerminalText(_ raw: String) -> NSAttributedString {
            let baseFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
            let boldFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .bold)
            let result = NSMutableAttributedString()
            let lines = ANSITextParser.parseLines(raw)

            for (idx, line) in lines.enumerated() {
                for span in line.spans {
                    var attrs: [NSAttributedString.Key: Any] = [
                        .font: span.isBold ? boldFont : baseFont,
                        .foregroundColor: span.foregroundCode.flatMap { ansiColor(code: $0) } ?? NSColor.labelColor
                    ]
                    if let bg = span.backgroundCode.flatMap({ ansiColor(code: $0, isBackground: true) }) {
                        attrs[.backgroundColor] = bg
                    }
                    if span.isUnderline {
                        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    }
                    if span.isDim {
                        let base = (attrs[.foregroundColor] as? NSColor) ?? NSColor.labelColor
                        attrs[.foregroundColor] = base.withAlphaComponent(0.6)
                    }
                    result.append(NSAttributedString(string: span.text, attributes: attrs))
                }
                if idx + 1 < lines.count {
                    result.append(NSAttributedString(string: "\n", attributes: [.font: baseFont, .foregroundColor: NSColor.labelColor]))
                }
            }
            return result
        }

        private static func ansiColor(code: Int, isBackground: Bool = false) -> NSColor? {
            if code >= 2000 && code <= 2255 {
                let c = code - 2000
                if c < 16 { return ansiBasicColor(index: c) }
                if c >= 232 {
                    let level = CGFloat(8 + (c - 232) * 10) / 255.0
                    return NSColor(srgbRed: level, green: level, blue: level, alpha: 1.0)
                }
                let idx = c - 16
                let r = CGFloat((idx / 36) % 6) / 5.0
                let g = CGFloat((idx / 6) % 6) / 5.0
                let b = CGFloat(idx % 6) / 5.0
                return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
            }
            let base = isBackground ? (code >= 100 ? code - 100 + 8 : code - 40) : (code >= 90 ? code - 90 + 8 : code - 30)
            guard base >= 0 && base < 16 else { return nil }
            return ansiBasicColor(index: base)
        }

        private static func ansiBasicColor(index: Int) -> NSColor {
            switch index {
            case 0: return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0.25, green: 0.25, blue: 0.27, alpha: 1) : NSColor.black }
            case 1: return NSColor.systemRed
            case 2: return NSColor.systemGreen
            case 3: return NSColor.systemYellow
            case 4: return NSColor.systemBlue
            case 5: return NSColor.systemPurple
            case 6: return NSColor.systemTeal
            case 7: return NSColor.labelColor
            case 8: return NSColor.secondaryLabelColor
            case 9: return NSColor(srgbRed: 1.0, green: 0.45, blue: 0.45, alpha: 1)
            case 10: return NSColor(srgbRed: 0.42, green: 0.90, blue: 0.52, alpha: 1)
            case 11: return NSColor(srgbRed: 1.0, green: 0.85, blue: 0.35, alpha: 1)
            case 12: return NSColor(srgbRed: 0.45, green: 0.72, blue: 1.0, alpha: 1)
            case 13: return NSColor(srgbRed: 0.86, green: 0.58, blue: 1.0, alpha: 1)
            case 14: return NSColor(srgbRed: 0.40, green: 0.90, blue: 0.94, alpha: 1)
            default: return NSColor.labelColor
            }
        }
    }
}
