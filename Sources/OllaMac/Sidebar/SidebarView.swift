import AppKit
import OllamaKit
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let ollamacFocusSearch = Notification.Name("OllaMac.focusSearch")
    static let ollamacFocusComposer = Notification.Name("OllaMac.focusComposer")
    static let ollamacInsertComposerReference = Notification.Name("OllaMac.insertComposerReference")
    static let ollamacFindInEditor = Notification.Name("OllaMac.findInEditor")
    static let ollamacSaveEditor = Notification.Name("OllaMac.saveEditor")
    static let ollamacCheckpointsDidChange = Notification.Name("OllaMac.checkpointsDidChange")
    static let ollamacOpenCodeFile = Notification.Name("OllaMac.openCodeFile")
    static let ollamacOpenCodeDiff = Notification.Name("OllaMac.openCodeDiff")
    static let ollamacFocusTerminalTab = Notification.Name("OllaMac.focusTerminalTab")
}

enum ChatExportFormat: Int, CaseIterable {
    case visualMarkdown = 0
    case htmlDocument = 1
    case plainMarkdown = 2

    var displayName: String {
        switch self {
        case .visualMarkdown: return "Visual Markdown — Blue & Grey Bubbles (.md)"
        case .htmlDocument: return "HTML Document (.html)"
        case .plainMarkdown: return "Plain Markdown (.md)"
        }
    }

    var fileExtension: String {
        switch self {
        case .visualMarkdown, .plainMarkdown: return "md"
        case .htmlDocument: return "html"
        }
    }
}

@MainActor
enum ConversationExporter {
    @MainActor
    private final class ExportAccessoryHandler: NSObject {
        weak var savePanel: NSSavePanel?
        weak var popup: NSPopUpButton?
        let baseName: String

        init(savePanel: NSSavePanel, baseName: String) {
            self.savePanel = savePanel
            self.baseName = baseName
        }

        @objc func formatChanged(_ sender: NSPopUpButton) {
            guard let panel = savePanel else { return }
            let format = ChatExportFormat(rawValue: sender.indexOfSelectedItem) ?? .visualMarkdown
            let ext = format.fileExtension
            panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .plainText]
            panel.nameFieldStringValue = "\(baseName).\(ext)"
        }
    }

    static func exportConversation(id: String, controller: ChatController) {
        let rawTitle = controller.conversations.first(where: { $0.id == id })?.title ?? "Conversation"
        let sanitized = rawTitle
            .components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = sanitized.isEmpty ? "Conversation" : sanitized

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(baseName).md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 390, height: 42))
        let label = NSTextField(labelWithString: "Format:")
        label.font = NSFont.systemFont(ofSize: 12)
        label.translatesAutoresizingMaskIntoConstraints = false

        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for fmt in ChatExportFormat.allCases {
            popup.addItem(withTitle: fmt.displayName)
        }
        popup.selectItem(at: 0)
        popup.translatesAutoresizingMaskIntoConstraints = false

        let handler = ExportAccessoryHandler(savePanel: panel, baseName: baseName)
        handler.popup = popup
        popup.target = handler
        popup.action = #selector(ExportAccessoryHandler.formatChanged(_:))

        accessory.addSubview(label)
        accessory.addSubview(popup)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: accessory.leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: accessory.centerYAnchor),
            popup.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
            popup.trailingAnchor.constraint(equalTo: accessory.trailingAnchor, constant: -12),
            popup.centerYAnchor.constraint(equalTo: accessory.centerYAnchor)
        ])
        panel.accessoryView = accessory

        withExtendedLifetime(handler) {
            if panel.runModal() == .OK, let dest = panel.url {
                let selectedFormat = ChatExportFormat(rawValue: popup.indexOfSelectedItem) ?? .visualMarkdown
                let output: String?
                switch selectedFormat {
                case .visualMarkdown:
                    output = controller.exportConversationVisualMarkdown(id: id)
                case .htmlDocument:
                    output = controller.exportConversationHTML(id: id)
                case .plainMarkdown:
                    output = controller.exportConversationMarkdown(id: id)
                }
                if let output {
                    try? Data(output.utf8).write(to: dest, options: .atomic)
                }
            }
        }
    }
}

struct SidebarView: View {
    @ObservedObject var chatController: ChatController

    @State private var searchText: String = ""
    @State private var searchHits: [SearchHitRecord] = []
    @State private var editingConversationId: String?
    @State private var renameDraft: String = ""

    private var modeConversations: [ConversationRecord] {
        chatController.conversations(for: chatController.activeMode)
    }

    private var pinnedConversations: [ConversationRecord] {
        modeConversations.filter(\.pinned)
    }

    private var recentConversations: [ConversationRecord] {
        modeConversations.filter { !$0.pinned }
    }

    private var modeBinding: Binding<ConversationMode> {
        Binding(
            get: { chatController.activeMode },
            set: { newMode in
                chatController.switchMode(newMode)
            }
        )
    }

    var body: some View {
        ZStack {
            AdaptiveSurfaceView(role: .sidebar)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Picker("", selection: modeBinding) {
                    Text("Chat").tag(ConversationMode.chat)
                    Text("Code").tag(ConversationMode.code)
                }
                .pickerStyle(SegmentedPickerStyle())
                .labelsHidden()
                .padding(.top, 6)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)

                SidebarSearchField(
                    text: $searchText,
                    placeholder: chatController.activeMode == .code ? "Search Sessions" : "Search"
                )
                    .frame(height: 26)
                    .padding(.top, 2)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)

                Divider()
                    .opacity(0.45)

                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            searchResultsSection
                        } else if modeConversations.isEmpty {
                            VStack(spacing: 8) {
                                Text(chatController.activeMode == .code ? "No Coding Sessions" : "No Conversations")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(.secondary)
                                Text(
                                    chatController.activeMode == .code
                                        ? "Press ⌘N or open a project folder to start coding."
                                        : "Press ⌘N or click the compose icon to start chatting."
                                )
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                            .padding(.horizontal, 16)
                        } else {
                            if !pinnedConversations.isEmpty {
                                sectionHeader("PINNED")
                                ForEach(pinnedConversations) { conv in
                                    conversationRow(conv)
                                }
                            }
                            if !recentConversations.isEmpty {
                                if !pinnedConversations.isEmpty {
                                    sectionHeader("RECENT")
                                }
                                ForEach(recentConversations) { conv in
                                    conversationRow(conv)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 8)
                }
            }
        }
        .onChange(of: searchText) { newValue in
            refreshSearchHits(query: newValue)
        }
        .onChange(of: chatController.activeMode) { _ in
            refreshSearchHits(query: searchText)
        }
        .onChange(of: chatController.conversations.count) { _ in
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                refreshSearchHits(query: searchText)
            }
        }
    }

    private func refreshSearchHits(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            searchHits = []
        } else {
            let allowedIds = Set(modeConversations.map(\.id))
            searchHits = chatController.searchConversations(query: trimmed)
                .filter { allowedIds.contains($0.conversationId) }
        }
    }

    @ViewBuilder
    private var searchResultsSection: some View {
        if searchHits.isEmpty {
            Text("No matching conversations")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 40)
        } else {
            sectionHeader("SEARCH RESULTS")
            ForEach(searchHits) { hit in
                Button(action: {
                    chatController.selectConversation(id: hit.conversationId)
                }) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(hit.conversationTitle)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(
                                    chatController.selectedConversationId == hit.conversationId
                                        ? .white
                                        : Color(NSColor.labelColor)
                                )
                                .lineLimit(1)
                            Spacer()
                            Text(Self.formatRelativeTimestamp(hit.updatedAt))
                                .font(.system(size: 11))
                                .foregroundColor(
                                    chatController.selectedConversationId == hit.conversationId
                                        ? Color.white.opacity(0.8)
                                        : .secondary
                                )
                        }
                        if !hit.snippet.isEmpty {
                            let hitSelected = chatController.selectedConversationId == hit.conversationId
                            let hitTextColor = hitSelected ? NSColor.white.withAlphaComponent(0.9) : NSColor.secondaryLabelColor
                            let hitCodeColor = hitSelected ? NSColor.white : NSColor.labelColor
                            InlineRichTextBuilder.buildSwiftUIText(
                                ConversationRowView.formattedSnippetSource(hit.snippet),
                                size: 11,
                                color: hitTextColor,
                                codeColor: hitCodeColor
                            )
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(
                                chatController.selectedConversationId == hit.conversationId
                                    ? Color.accentColor
                                    : Color.clear
                            )
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(Color(NSColor.tertiaryLabelColor))
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func conversationRow(_ conv: ConversationRecord) -> some View {
        let isSelected = chatController.selectedConversationId == conv.id
        let isEditing = editingConversationId == conv.id
        return ConversationRowView(
            conversation: conv,
            isSelected: isSelected,
            isGenerating: chatController.isGenerating(conversationId: conv.id),
            isEditingTitle: isEditing,
            renameDraft: isEditing ? $renameDraft : .constant(conv.title),
            timestampText: Self.formatRelativeTimestamp(conv.updatedAt),
            onSelect: {
                if !isEditing {
                    chatController.selectConversation(id: conv.id)
                }
            },
            onTogglePin: {
                chatController.togglePin(id: conv.id)
            },
            onBeginRename: {
                renameDraft = conv.title
                editingConversationId = conv.id
            },
            onCommitRename: { newTitle in
                chatController.renameConversation(id: conv.id, title: newTitle)
                editingConversationId = nil
            },
            onCancelRename: {
                editingConversationId = nil
            },
            onExport: {
                ConversationExporter.exportConversation(id: conv.id, controller: chatController)
            },
            onDelete: {
                if editingConversationId == conv.id {
                    editingConversationId = nil
                }
                chatController.deleteConversation(id: conv.id)
            }
        )
    }

    private static func formatRelativeTimestamp(_ epochMs: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(epochMs) / 1000.0)
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return DateFormatter.shortTimeFormatter.string(from: date)
        }
        if cal.isDateInYesterday(date) {
            return "Yesterday"
        }
        if let days = cal.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            return DateFormatter.weekdayFormatter.string(from: date)
        }
        return DateFormatter.shortDateFormatter.string(from: date)
    }
}

private struct ConversationRowView: View {
    let conversation: ConversationRecord
    let isSelected: Bool
    let isGenerating: Bool
    let isEditingTitle: Bool
    @Binding var renameDraft: String
    let timestampText: String
    let onSelect: () -> Void
    let onTogglePin: () -> Void
    let onBeginRename: () -> Void
    let onCommitRename: (String) -> Void
    let onCancelRename: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    private var previewText: String {
        if !conversation.lastPreview.isEmpty {
            return Self.formattedSnippetSource(conversation.lastPreview)
        }
        return conversation.modelName.isEmpty ? "No messages yet" : conversation.modelName
    }

    private var workspaceBadgeLabel: String? {
        guard conversation.mode == .code else { return nil }
        let trimmed = conversation.workspacePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "No folder" }
        return URL(fileURLWithPath: trimmed).lastPathComponent
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if conversation.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9.5))
                            .foregroundColor(isSelected ? Color.white.opacity(0.9) : Color.accentColor)
                    }

                    if isEditingTitle {
                        InlineRenameTextField(
                            text: $renameDraft,
                            isSelectedRow: isSelected,
                            onCommit: onCommitRename,
                            onCancel: onCancelRename
                        )
                        .frame(height: 18)
                    } else {
                        Text(conversation.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(isSelected ? .white : Color(NSColor.labelColor))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if isGenerating {
                        ProgressView()
                            .scaleEffect(0.45)
                            .frame(width: 12, height: 12)
                            .help("Generating response…")
                    }

                    if !isEditingTitle && isHovering {
                        Button(action: onTogglePin) {
                            Image(systemName: conversation.pinned ? "pin.slash" : "pin")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(isSelected ? Color.white.opacity(0.9) : Color(NSColor.secondaryLabelColor))
                                .frame(width: 16, height: 16)
                        }
                        .buttonStyle(PlainButtonStyle())
                        .help(conversation.pinned ? "Unpin Chat" : "Pin Chat")
                    }

                    Text(timestampText)
                        .font(.system(size: 11))
                        .foregroundColor(isSelected ? Color.white.opacity(0.85) : Color(NSColor.secondaryLabelColor))
                }

                if let badge = workspaceBadgeLabel {
                    HStack(spacing: 4) {
                        Image(systemName: conversation.workspacePath.isEmpty ? "folder" : "folder.fill")
                            .font(.system(size: 9.5))
                            .foregroundColor(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                        Text(badge)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                            .lineLimit(1)
                    }
                }

                let previewColor = isSelected ? NSColor.white.withAlphaComponent(0.9) : NSColor.secondaryLabelColor
                let previewCodeColor = isSelected ? NSColor.white : NSColor.labelColor
                InlineRichTextBuilder.buildSwiftUIText(
                    previewText,
                    size: 11.5,
                    color: previewColor,
                    codeColor: previewCodeColor
                )
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor : (isHovering ? Color(NSColor.labelColor).opacity(0.05) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { hovering in
            isHovering = hovering
        }
        .contextMenu {
            Button(conversation.pinned ? "Unpin" : "Pin", action: onTogglePin)
            Button("Rename", action: onBeginRename)
            Button("Export Chat…", action: onExport)
            Divider()
            Button("Delete", action: onDelete)
        }
    }

    static func formattedSnippetSource(_ raw: String) -> String {
        let stripped = ChatController.stripInlineThinkTags(from: raw)
        let base = stripped.answer.isEmpty ? stripped.thinking : stripped.answer
        var cleanedLines: [String] = []
        for rawLine in base.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("```") {
                continue
            }
            while line.hasPrefix("#") {
                line.removeFirst()
            }
            if line.hasPrefix("> ") {
                line.removeFirst(2)
            } else if line == ">" {
                continue
            }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                line = "• " + line.dropFirst(2)
            }
            line = line.replacingOccurrences(of: "$$", with: "$")
            if !line.isEmpty {
                cleanedLines.append(line)
            }
        }
        var joined = cleanedLines.joined(separator: " ")
        if joined.contains("**") {
            let boldParts = joined.components(separatedBy: "**").count - 1
            if boldParts % 2 == 1 {
                joined.append("**")
            }
        }
        if joined.contains("`") {
            let tickCount = joined.filter { $0 == "`" }.count
            if tickCount % 2 == 1 {
                joined.append("`")
            }
        }
        return joined.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct InlineRenameTextField: NSViewRepresentable {
    @Binding var text: String
    let isSelectedRow: Bool
    let onCommit: (String) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onCommit: onCommit, onCancel: onCancel)
    }

    func makeNSView(context: Context) -> NSTextField {
        let tf = NSTextField()
        tf.stringValue = text
        tf.isBordered = true
        tf.isBezeled = true
        tf.bezelStyle = .roundedBezel
        tf.focusRingType = .none
        tf.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        tf.delegate = context.coordinator
        tf.drawsBackground = true
        tf.backgroundColor = NSColor.textBackgroundColor
        tf.textColor = NSColor.labelColor
        DispatchQueue.main.async {
            tf.window?.makeFirstResponder(tf)
            tf.currentEditor()?.selectAll(nil)
        }
        return tf
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.onCommit = onCommit
        context.coordinator.onCancel = onCancel
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        @Binding var text: String
        var onCommit: (String) -> Void
        var onCancel: () -> Void
        private var didFinish = false

        init(
            text: Binding<String>,
            onCommit: @escaping (String) -> Void,
            onCancel: @escaping () -> Void
        ) {
            _text = text
            self.onCommit = onCommit
            self.onCancel = onCancel
        }

        func controlTextDidChange(_ obj: Notification) {
            if let tf = obj.object as? NSTextField {
                text = tf.stringValue
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard !didFinish else { return }
            didFinish = true
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                onCancel()
            } else {
                onCommit(trimmed)
            }
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                guard !didFinish else { return true }
                didFinish = true
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    onCancel()
                } else {
                    onCommit(trimmed)
                }
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                guard !didFinish else { return true }
                didFinish = true
                onCancel()
                return true
            }
            return false
        }
    }
}

private struct SidebarSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = placeholder
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.delegate = context.coordinator
        context.coordinator.observeFocus(field: field)
        return field
    }

    func updateNSView(_ nsView: NSSearchField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        @Binding var text: String
        private var observer: NSObjectProtocol?

        init(text: Binding<String>) {
            _text = text
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func observeFocus(field: NSSearchField) {
            observer = NotificationCenter.default.addObserver(
                forName: .ollamacFocusSearch,
                object: nil,
                queue: .main
            ) { [weak field] _ in
                guard let field else { return }
                field.window?.makeFirstResponder(field)
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField else { return }
            text = field.stringValue
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                text = ""
                if let field = control as? NSSearchField {
                    field.stringValue = ""
                }
                control.window?.makeFirstResponder(nil)
                return true
            }
            return false
        }
    }
}

private extension DateFormatter {
    static let shortTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .none
        df.timeStyle = .short
        return df
    }()

    static let weekdayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "EEE"
        return df
    }()

    static let shortDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .none
        return df
    }()
}
