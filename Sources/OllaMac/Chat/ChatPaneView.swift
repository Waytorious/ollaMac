import AppKit
import OllamaKit
import SwiftUI
import UniformTypeIdentifiers

struct ChatPaneView: View {
    @ObservedObject var processManager: OllamaProcessManager
    @ObservedObject var chatController: ChatController
    @ObservedObject var settingsStore: OllamaSettingsStore
    let onOpenModels: () -> Void
    let onOpenSettings: () -> Void
    let onRestartOllama: () -> Void

    @State private var draftText: String = ""
    @State private var stagedAttachments: [PreparedAttachment] = []
    @State private var attachmentNotice: String?
    @State private var replyTarget: ReplyTarget?
    @State private var editingMessage: MessageRecord?
    @State private var isDropTargeted: Bool = false
    @State private var highlightedMessageId: String?

    var body: some View {
        ZStack {
            AppTheme.chatBackground
                .ignoresSafeArea()

            VStack(spacing: 0) {
                if let err = chatController.lastError ?? attachmentNotice {
                    ErrorBannerView(message: err) {
                        chatController.lastError = nil
                        attachmentNotice = nil
                    }
                }

                transcriptOrEmptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if shouldShowComposer {
                    ComposerView(
                        chatController: chatController,
                        draftText: $draftText,
                        stagedAttachments: $stagedAttachments,
                        replyTarget: $replyTarget,
                        editingMessage: $editingMessage,
                        onAttachFiles: handleIncomingURLs,
                        onPasteImageData: handlePastedImageData,
                        onSend: sendDraft,
                        onStop: { chatController.stopGenerating() }
                    )
                    .layoutPriority(1)
                }
            }

            if isDropTargeted && chatController.selectedConversationId != nil {
                DropTargetOverlayView(
                    supportsVision: chatController.selectedModel?.supportsImages ?? true
                )
            }
        }
        .onChange(of: chatController.selectedConversationId) { _ in
            replyTarget = nil
            editingMessage = nil
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private var shouldShowComposer: Bool {
        guard chatController.selectedConversationId != nil else { return false }
        if case .failed = processManager.state {
            return false
        }
        return true
    }

    @ViewBuilder
    private var transcriptOrEmptyState: some View {
        switch processManager.state {
        case .failed(let message, let logs):
            centeredScrollContainer {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 34))
                        .foregroundColor(Color(NSColor.systemOrange))
                    Text("Ollama Could Not Start")
                        .font(.system(size: 16, weight: .semibold))
                    Text(message)
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    if !logs.isEmpty {
                        ScrollView {
                            Text(logs)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .selectableTextIfAvailable()
                        }
                        .frame(maxWidth: 480, maxHeight: 120)
                        .padding(8)
                        .background(AppTheme.cardBackground)
                        .cornerRadius(8)
                    }
                    HStack(spacing: 10) {
                        Button("Retry Launch", action: onRestartOllama)
                        Button("Open Settings…", action: onOpenSettings)
                    }
                }
                .padding(24)
            }

        case .running where chatController.models.isEmpty && chatController.messages.isEmpty:
            centeredScrollContainer {
                ZeroModelsWelcomeView(chatController: chatController, onOpenModels: onOpenModels)
            }

        default:
            if chatController.selectedConversationId == nil {
                centeredScrollContainer {
                    VStack(spacing: 12) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 38))
                            .foregroundColor(Color(NSColor.tertiaryLabelColor))
                        Text(chatController.conversations.isEmpty ? "No Conversations" : "Select a Chat")
                            .font(.system(size: 17, weight: .semibold))
                        Text(
                            chatController.conversations.isEmpty
                                ? "Start a new chat to begin messaging."
                                : "Choose a conversation from the sidebar or start a new chat."
                        )
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 340)

                        Button("New Chat") {
                            _ = chatController.createNewConversation()
                            DispatchQueue.main.async {
                                NotificationCenter.default.post(name: .ollamacFocusComposer, object: nil)
                            }
                        }
                        .padding(.top, 2)
                    }
                    .padding(24)
                }
            } else if chatController.messages.isEmpty {
                centeredScrollContainer {
                    VStack(spacing: 10) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 36))
                            .foregroundColor(Color(NSColor.tertiaryLabelColor))
                        Text(chatController.selectedModel?.displayName ?? "OllaMac")
                            .font(.system(size: 17, weight: .semibold))
                        Text("Type a message below or attach a file to start a conversation.")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                    }
                    .padding(24)
                }
            } else {
                transcriptScrollView
            }
        }
    }

    private func centeredScrollContainer<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
        GeometryReader { geo in
            ScrollView {
                VStack {
                    Spacer(minLength: 12)
                    content()
                    Spacer(minLength: 12)
                }
                .frame(minWidth: geo.size.width, minHeight: geo.size.height)
            }
        }
    }

    private var transcriptScrollView: some View {
        GeometryReader { geo in
            let maxBubbleWidth = min(580, max(240, geo.size.width - 150))
            let lastAssistantId = chatController.messages.last(where: { $0.role == "assistant" })?.id

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(chatController.messages.enumerated()), id: \.element.id) { index, msg in
                            if shouldShowTimestampDivider(at: index) {
                                Text(Self.messageTimestampString(msg.createdAt))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.vertical, 8)
                            }

                            let isLastInGroup = isLastMessageInConsecutiveGroup(at: index)
                            let isStreamingMsg = (msg.id == chatController.streamingMessageId)
                            let refMsg = msg.replyToMessageId.isEmpty
                                ? nil
                                : chatController.messages.first(where: { $0.id == msg.replyToMessageId })

                            MessageBubbleView(
                                message: msg,
                                attachments: chatController.attachmentsByMessageId[msg.id] ?? [],
                                showTail: isLastInGroup,
                                isStreaming: isStreamingMsg,
                                isWaitingForFirstToken: isStreamingMsg && chatController.isWaitingForFirstToken,
                                streamingBlocks: isStreamingMsg ? chatController.streamingBlocks : [],
                                maxContentWidth: maxBubbleWidth,
                                referencedMessage: refMsg,
                                isHighlighted: highlightedMessageId == msg.id,
                                isLastAssistantMessage: msg.id == lastAssistantId,
                                onReply: { quoted in
                                    editingMessage = nil
                                    replyTarget = ReplyTarget.make(from: msg, quotedText: quoted)
                                    DispatchQueue.main.async {
                                        NotificationCenter.default.post(name: .ollamacFocusComposer, object: nil)
                                    }
                                },
                                onJumpToMessage: { targetId in
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        proxy.scrollTo(targetId, anchor: .center)
                                    }
                                    highlightedMessageId = targetId
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                        if highlightedMessageId == targetId {
                                            highlightedMessageId = nil
                                        }
                                    }
                                },
                                onQuickLookAttachments: { atts, clickedIdx in
                                    let urls = atts.map { URL(fileURLWithPath: $0.storagePath) }
                                    QuickLookPreviewManager.shared.present(urls: urls, initialIndex: clickedIdx)
                                },
                                onRegenerate: msg.role == "assistant" && !chatController.isGenerating
                                    ? {
                                        Task { @MainActor in
                                            await chatController.regenerateResponse(forAssistantMessageId: msg.id)
                                        }
                                    }
                                    : nil,
                                onEditAndResend: msg.role == "user" && !chatController.isGenerating
                                    ? {
                                        replyTarget = nil
                                        editingMessage = msg
                                        draftText = msg.content
                                        DispatchQueue.main.async {
                                            NotificationCenter.default.post(name: .ollamacFocusComposer, object: nil)
                                        }
                                    }
                                    : nil,
                                onDelete: {
                                    chatController.deleteMessage(id: msg.id)
                                }
                            )
                            .id(msg.id)
                        }

                        Color.clear
                            .frame(height: 8)
                            .id("transcript-bottom")
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                }
                .onChange(of: chatController.messages.count) { _ in
                    scrollToBottom(proxy: proxy, animated: true)
                }
                .onChange(of: chatController.streamingBlocks.count) { _ in
                    scrollToBottom(proxy: proxy, animated: false)
                }
                .onChange(of: chatController.streamingBlocks.last?.version) { _ in
                    scrollToBottom(proxy: proxy, animated: false)
                }
                .onChange(of: chatController.selectedConversationId) { _ in
                    scrollToBottom(proxy: proxy, animated: false)
                }
            }
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("transcript-bottom", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("transcript-bottom", anchor: .bottom)
        }
    }

    private func shouldShowTimestampDivider(at index: Int) -> Bool {
        if index == 0 { return true }
        let prev = chatController.messages[index - 1].createdAt
        let curr = chatController.messages[index].createdAt
        return (curr - prev) > 15 * 60 * 1000
    }

    private func isLastMessageInConsecutiveGroup(at index: Int) -> Bool {
        let msgs = chatController.messages
        if index + 1 >= msgs.count {
            return true
        }
        return msgs[index + 1].role != msgs[index].role
    }

    private func sendDraft() {
        if let editTarget = editingMessage {
            let updatedText = draftText
            guard !updatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return
            }
            editingMessage = nil
            draftText = ""
            Task { @MainActor in
                await chatController.editAndResend(userMessageId: editTarget.id, newText: updatedText)
            }
            return
        }

        let text = draftText
        let attachments = stagedAttachments
        let reply = replyTarget
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else {
            return
        }
        draftText = ""
        stagedAttachments = []
        replyTarget = nil
        Task { @MainActor in
            await chatController.sendMessage(text: text, attachments: attachments, replyTo: reply)
        }
    }

    private func handleIncomingURLs(_ urls: [URL]) {
        Task { @MainActor in
            for url in urls {
                guard let kind = AttachmentProcessor.classify(url: url) else {
                    attachmentNotice = "Unsupported file type: \(url.lastPathComponent)."
                    continue
                }
                if let model = chatController.selectedModel,
                   case .unsupported(let reason) = model.supportStatus(for: kind) {
                    attachmentNotice = reason
                    continue
                }
                do {
                    let prepared = try await chatController.attachmentProcessor.process(url: url)
                    stagedAttachments.append(prepared)
                } catch {
                    attachmentNotice = error.localizedDescription
                }
            }
        }
    }

    private func handlePastedImageData(_ data: Data) {
        Task { @MainActor in
            if let model = chatController.selectedModel,
               case .unsupported(let reason) = model.supportStatus(for: .image) {
                attachmentNotice = reason
                return
            }
            do {
                let prepared = try await chatController.attachmentProcessor.processImageData(data)
                stagedAttachments.append(prepared)
            } catch {
                attachmentNotice = error.localizedDescription
            }
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard chatController.selectedConversationId != nil else { return false }
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else {
                    return
                }
                DispatchQueue.main.async {
                    handleIncomingURLs([url])
                }
            }
        }
        return accepted
    }

    private static func messageTimestampString(_ epochMs: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(epochMs) / 1000.0)
        return DateFormatter.transcriptFormatter.string(from: date)
    }
}

private struct ZeroModelsWelcomeView: View {
    @ObservedObject var chatController: ChatController
    let onOpenModels: () -> Void

    private let starterPicks = Array(OllamaModelCatalog.recommended.prefix(3))

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 34))
                .foregroundColor(Color.accentColor)

            Text("Welcome to OllaMac")
                .font(.system(size: 18, weight: .bold))

            Text("No local models are installed yet. Pick a starter model to download and start chatting.")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            if let pull = chatController.pullState {
                VStack(spacing: 6) {
                    ProgressView(value: pull.totalBytes > 0 ? pull.fractionCompleted : nil)
                        .frame(width: 280)
                    HStack {
                        Text("\(pull.modelName): \(pull.status)")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                        Button("Cancel") {
                            chatController.cancelPull()
                        }
                        .font(.system(size: 11.5))
                    }
                }
                .padding(.top, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach(starterPicks) { option in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(option.title)
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(option.approximateSize)
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }
                                Text(option.summary)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button("Download") {
                                Task { @MainActor in
                                    await chatController.pullModel(tag: option.tag)
                                }
                            }
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(AppTheme.cardBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(AppTheme.hairline.opacity(0.45), lineWidth: 0.75)
                        )
                    }
                }
                .frame(maxWidth: 460)
            }

            Button("Browse All Models…", action: onOpenModels)
                .font(.system(size: 12))
        }
        .padding(24)
    }
}

private struct DropTargetOverlayView: View {
    let supportsVision: Bool

    var body: some View {
        ZStack {
            Color(NSColor.windowBackgroundColor).opacity(0.75)
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundColor(Color.accentColor)
                .padding(20)

            VStack(spacing: 10) {
                Image(systemName: "arrow.down.doc")
                    .font(.system(size: 36, weight: .medium))
                    .foregroundColor(Color.accentColor)
                Text("Drop Files to Attach")
                    .font(.system(size: 16, weight: .semibold))
                Text(
                    supportsVision
                        ? "Images, videos, PDFs, and code files are supported."
                        : "Documents and code files are supported by this model."
                )
                .font(.system(size: 12.5))
                .foregroundColor(.secondary)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct ErrorBannerView: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundColor(Color(NSColor.systemRed))
            Text(message)
                .font(.system(size: 12))
                .foregroundColor(Color(NSColor.labelColor))
                .lineLimit(2)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(NSColor.systemRed).opacity(0.12))
    }
}

private extension DateFormatter {
    static let transcriptFormatter: DateFormatter = {
        let df = DateFormatter()
        df.doesRelativeDateFormatting = true
        df.dateStyle = .medium
        df.timeStyle = .short
        return df
    }()
}
