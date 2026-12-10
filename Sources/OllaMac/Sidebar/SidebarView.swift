import AppKit
import OllamaKit
import SwiftUI

extension Notification.Name {
    static let ollamacFocusSearch = Notification.Name("OllaMac.focusSearch")
    static let ollamacFocusComposer = Notification.Name("OllaMac.focusComposer")
}

struct SidebarView: View {
    @ObservedObject var processManager: OllamaProcessManager
    @ObservedObject var chatController: ChatController
    let onOpenModels: () -> Void

    @State private var searchText: String = ""
    @State private var searchHits: [SearchHitRecord] = []
    @State private var renamingConversation: ConversationRecord?
    @State private var renameDraft: String = ""

    private var pinnedConversations: [ConversationRecord] {
        chatController.conversations.filter(\.pinned)
    }

    private var recentConversations: [ConversationRecord] {
        chatController.conversations.filter { !$0.pinned }
    }

    private var statusColor: Color {
        switch processManager.state {
        case .running:
            return Color(NSColor.systemGreen)
        case .starting:
            return Color(NSColor.systemOrange)
        case .failed:
            return Color(NSColor.systemRed)
        case .stopped:
            return Color(NSColor.secondaryLabelColor)
        }
    }

    private var statusText: String {
        if let pull = chatController.pullState {
            let pct = Int((pull.fractionCompleted * 100).rounded())
            return pull.totalBytes > 0 ? "Downloading \(pull.modelName) (\(pct)%)" : "Downloading \(pull.modelName)…"
        }
        switch processManager.state {
        case .running(_, let version, _):
            let count = chatController.chatModels.count
            return "Ollama \(version) · \(count) model\(count == 1 ? "" : "s")"
        case .starting:
            return "Starting Ollama…"
        case .failed:
            return "Ollama Offline"
        case .stopped:
            return "Ollama Stopped"
        }
    }

    var body: some View {
        ZStack {
            AdaptiveSurfaceView(role: .sidebar)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Leave room for full-size titlebar traffic lights
                HStack(spacing: 8) {
                    SidebarSearchField(text: $searchText, placeholder: "Search")
                        .frame(height: 26)

                    Button(action: {
                        _ = chatController.createNewConversation()
                        DispatchQueue.main.async {
                            NotificationCenter.default.post(name: .ollamacFocusComposer, object: nil)
                        }
                    }) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(Color(NSColor.labelColor))
                            .frame(width: 28, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help("New Chat (⌘N)")
                }
                .padding(.top, 4)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

                Divider()
                    .opacity(0.45)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            searchResultsSection
                        } else if chatController.conversations.isEmpty {
                            VStack(spacing: 8) {
                                Text("No Conversations")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(.secondary)
                                Text("Press ⌘N or click the compose icon to start chatting.")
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

                Divider()
                    .opacity(0.45)

                Button(action: onOpenModels) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 8, height: 8)
                        Text(statusText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Color(NSColor.secondaryLabelColor))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer()
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11))
                            .foregroundColor(Color(NSColor.secondaryLabelColor))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
                .help("Manage Models (⌘M)")
            }
        }
        .onChange(of: searchText) { newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                searchHits = []
            } else {
                searchHits = chatController.searchConversations(query: trimmed)
            }
        }
        .sheet(item: $renamingConversation) { conv in
            RenameConversationSheet(
                title: $renameDraft,
                onCancel: { renamingConversation = nil },
                onSave: {
                    chatController.renameConversation(id: conv.id, title: renameDraft)
                    renamingConversation = nil
                }
            )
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
                            Text(hit.snippet)
                                .font(.system(size: 11))
                                .foregroundColor(
                                    chatController.selectedConversationId == hit.conversationId
                                        ? Color.white.opacity(0.85)
                                        : .secondary
                                )
                                .lineLimit(2)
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
        return ConversationRowView(
            conversation: conv,
            isSelected: isSelected,
            timestampText: Self.formatRelativeTimestamp(conv.updatedAt),
            onSelect: {
                chatController.selectConversation(id: conv.id)
            },
            onTogglePin: {
                chatController.togglePin(id: conv.id)
            },
            onRename: {
                renameDraft = conv.title
                renamingConversation = conv
            },
            onDelete: {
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
    let timestampText: String
    let onSelect: () -> Void
    let onTogglePin: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    private var avatarLetter: String {
        let source = conversation.modelName.isEmpty ? conversation.title : conversation.modelName
        return String(source.prefix(1)).uppercased()
    }

    private var previewText: String {
        if !conversation.lastPreview.isEmpty {
            return conversation.lastPreview
        }
        return conversation.modelName.isEmpty ? "No messages yet" : conversation.modelName
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    Circle()
                        .fill(AppTheme.avatarColor(for: conversation.modelName.isEmpty ? conversation.id : conversation.modelName))
                        .frame(width: 36, height: 36)
                    Text(avatarLetter.isEmpty ? "O" : avatarLetter)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        if conversation.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9))
                                .foregroundColor(isSelected ? Color.white.opacity(0.9) : Color.accentColor)
                        }
                        Text(conversation.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(isSelected ? .white : Color(NSColor.labelColor))
                            .lineLimit(1)
                        Spacer()
                        Text(timestampText)
                            .font(.system(size: 11))
                            .foregroundColor(isSelected ? Color.white.opacity(0.85) : Color(NSColor.secondaryLabelColor))
                    }

                    Text(previewText)
                        .font(.system(size: 11.5))
                        .foregroundColor(isSelected ? Color.white.opacity(0.85) : Color(NSColor.secondaryLabelColor))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .contextMenu {
            Button(conversation.pinned ? "Unpin" : "Pin", action: onTogglePin)
            Button("Rename…", action: onRename)
            Divider()
            Button("Delete", action: onDelete)
        }
    }
}

private struct RenameConversationSheet: View {
    @Binding var title: String
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename Conversation")
                .font(.headline)

            TextField("Title", text: $title, onCommit: onSave)
                .textFieldStyle(RoundedBorderTextFieldStyle())
                .frame(width: 280)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: onSave)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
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
