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
    var isEmbeddedInCodeMode: Bool = false

    @State private var attachmentNotice: String?
    @State private var replyTarget: ReplyTarget?
    @State private var editingMessage: MessageRecord?
    @State private var pendingDroppedItems: [DroppedChatItem] = []
    @State private var isDropTargeted: Bool = false
    @State private var highlightedMessageId: String?
    @State private var isPinnedToBottom: Bool = true
    @State private var visibleMessageLimit: Int = 80
    @State private var manualScrollToBottomToken: Int = 0
    @State private var loadedReplyConvId: String? = nil
    @State private var activeCheckpointIds: Set<String> = []

    private static let acceptedDropTypes: [UTType] = [
        .fileURL, .image, .png, .jpeg, .tiff, .gif,
        .pdf, .movie, .mpeg4Movie, .quickTimeMovie,
        .url, .plainText, .utf8PlainText, .text, .data, .item
    ]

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
                        replyTarget: $replyTarget,
                        editingMessage: $editingMessage,
                        pendingDroppedItems: $pendingDroppedItems,
                        onNotice: { notice in
                            attachmentNotice = notice
                        },
                        onSendMessage: { text, attachments in
                            let reply = replyTarget
                            replyTarget = nil
                            if let convId = chatController.selectedConversationId {
                                chatController.setReplyTarget(nil, for: convId)
                            }
                            isPinnedToBottom = true
                            manualScrollToBottomToken &+= 1
                            Task { @MainActor in
                                await chatController.sendMessage(text: text, attachments: attachments, replyTo: reply)
                            }
                        },
                        onSubmitEdit: { editTarget, updatedText in
                            isPinnedToBottom = true
                            manualScrollToBottomToken &+= 1
                            Task { @MainActor in
                                await chatController.editAndResend(userMessageId: editTarget.id, newText: updatedText)
                            }
                        },
                        onStop: { chatController.stopGenerating(conversationId: chatController.selectedConversationId) }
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
        .onAppear {
            syncReplyTarget(to: chatController.selectedConversationId)
            refreshActiveCheckpoints()
        }
        .onChange(of: chatController.selectedConversationId) { newId in
            syncReplyTarget(to: newId)
            editingMessage = nil
            visibleMessageLimit = 80
            isPinnedToBottom = true
            refreshActiveCheckpoints()
        }
        .onChange(of: chatController.checkpointsRevision) { _ in
            refreshActiveCheckpoints()
        }
        .onReceive(NotificationCenter.default.publisher(for: .ollamacCheckpointsDidChange)) { _ in
            refreshActiveCheckpoints()
        }
        .onChange(of: replyTarget) { newReply in
            if let convId = chatController.selectedConversationId {
                chatController.setReplyTarget(newReply, for: convId)
            }
        }
        .onDrop(of: Self.acceptedDropTypes, isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private func syncReplyTarget(to newId: String?) {
        guard loadedReplyConvId != newId else { return }
        if let oldId = loadedReplyConvId {
            chatController.setReplyTarget(replyTarget, for: oldId)
        }
        loadedReplyConvId = newId
        replyTarget = chatController.replyTarget(for: newId)
    }

    private func refreshActiveCheckpoints() {
        guard let convId = chatController.selectedConversationId else {
            activeCheckpointIds = []
            return
        }
        let cps = (try? chatController.store.listCheckpoints(conversationId: convId)) ?? []
        activeCheckpointIds = Set(cps.map(\.id))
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

                        Button(isEmbeddedInCodeMode ? "New Coding Session" : "New Chat") {
                            _ = chatController.createNewConversation(mode: isEmbeddedInCodeMode ? .code : .chat)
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
            let horizontalPadding: CGFloat = isEmbeddedInCodeMode ? 12 : 18
            let rowAvailableWidth = max(180, geo.size.width - horizontalPadding * 2)
            let rawWidth = isEmbeddedInCodeMode
                ? min(620, max(120, rowAvailableWidth - 68))
                : min(640, max(180, rowAvailableWidth - 110))
            let maxBubbleWidth = floor(rawWidth / 8.0) * 8.0
            let allMessages = chatController.messages
            let hiddenCount = max(0, allMessages.count - visibleMessageLimit)
            let visibleMessages = hiddenCount > 0 ? Array(allMessages.suffix(visibleMessageLimit)) : allMessages
            let lastAssistantId = allMessages.last(where: { $0.role == "assistant" })?.id
            let activeConvId = chatController.selectedConversationId
            let activeStreamingState = chatController.streamingState(for: activeConvId)
            let isCurrentChatGenerating = chatController.isGenerating(conversationId: activeConvId)
            let activeStreamingId = activeStreamingState.messageId
            let hideThinkingByDefault = settingsStore.generation.hideThinkingByDefault

            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            if hiddenCount > 0 {
                                HStack {
                                    Spacer()
                                    Button("Show Earlier Messages (\(hiddenCount))") {
                                        visibleMessageLimit += 60
                                    }
                                    .font(.system(size: 11.5, weight: .medium))
                                    .padding(.vertical, 6)
                                    Spacer()
                                }
                            }

                            ForEach(Array(visibleMessages.enumerated()), id: \.element.id) { index, msg in
                                if shouldShowTimestampDivider(in: visibleMessages, at: index) {
                                    Text(Self.messageTimestampString(msg.createdAt))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .center)
                                        .padding(.vertical, 8)
                                }

                                let isLastInGroup = isLastMessageInConsecutiveGroup(in: visibleMessages, at: index)
                                let isStreamingMsg = (msg.id == activeStreamingId)
                                let refMsg = msg.replyToMessageId.isEmpty
                                    ? nil
                                    : allMessages.first(where: { $0.id == msg.replyToMessageId })
                                let indexFromBottom = max(0, visibleMessages.count - 1 - index)
                                let msgSources = isStreamingMsg
                                    ? activeStreamingState.webSources
                                    : (chatController.webSourcesByMessageId[msg.id] ?? [])
                                let msgToolEvents = isStreamingMsg
                                    ? activeStreamingState.toolEvents
                                    : (chatController.toolEventsByMessageId[msg.id] ?? [])
                                let convWorkspacePath = activeConvId.flatMap { id in
                                    chatController.conversations.first(where: { $0.id == id })?.workspacePath
                                } ?? ""
                                let pendingApproval = activeConvId.flatMap { chatController.pendingApprovalsByConversationId[$0] }

                                MessageBubbleView(
                                    message: msg,
                                    conversationId: activeConvId ?? "",
                                    workspacePath: convWorkspacePath,
                                    attachments: chatController.attachmentsByMessageId[msg.id] ?? [],
                                    webSources: msgSources,
                                    toolEvents: msgToolEvents,
                                    pendingApproval: isStreamingMsg ? pendingApproval : nil,
                                    activeCheckpointIds: activeCheckpointIds,
                                    showTail: isLastInGroup,
                                    isStreaming: isStreamingMsg,
                                    streamingState: activeStreamingState,
                                    hideThinkingByDefault: hideThinkingByDefault,
                                    outgoingGradientDepth: indexFromBottom,
                                    maxContentWidth: maxBubbleWidth,
                                    rowWidth: rowAvailableWidth,
                                    referencedMessage: refMsg,
                                    isHighlighted: highlightedMessageId == msg.id,
                                    isLastAssistantMessage: msg.id == lastAssistantId,
                                    onResolveApproval: { resolution in
                                        if let convId = activeConvId {
                                            chatController.resolvePendingApproval(conversationId: convId, resolution: resolution)
                                        }
                                    },
                                    onRevertCheckpoint: { cpId in
                                        if let convId = activeConvId {
                                            do {
                                                try chatController.revertCheckpoint(checkpointId: cpId, conversationId: convId)
                                                refreshActiveCheckpoints()
                                                NotificationCenter.default.post(name: .ollamacCheckpointsDidChange, object: nil)
                                            } catch {
                                                attachmentNotice = error.localizedDescription
                                            }
                                        }
                                    },
                                    onStopCommand: { eventId in
                                        if let convId = activeConvId,
                                           let handle = ActiveProcessRegistry.shared.activeCommands(for: convId).first(where: { $0.id == eventId }) {
                                            handle.terminate(graceMs: 300)
                                        }
                                    },
                                    onOpenCodeFile: { relPath in
                                        NotificationCenter.default.post(
                                            name: .ollamacOpenCodeFile,
                                            object: nil,
                                            userInfo: ["workspacePath": convWorkspacePath, "relativePath": relPath]
                                        )
                                    },
                                    onOpenCodeDiff: { ev in
                                        let baseName = URL(fileURLWithPath: ev.filePath).lastPathComponent
                                        var info: [String: Any] = [
                                            "title": "\(baseName) (Diff)",
                                            "relativePath": ev.filePath,
                                            "workspacePath": convWorkspacePath,
                                            "unifiedDiff": ev.unifiedDiff,
                                            "additions": ev.additions,
                                            "deletions": ev.deletions
                                        ]
                                        if !ev.checkpointId.isEmpty {
                                            info["checkpointId"] = ev.checkpointId
                                        }
                                        NotificationCenter.default.post(
                                            name: .ollamacOpenCodeDiff,
                                            object: nil,
                                            userInfo: info
                                        )
                                    },
                                    onOpenInTerminal: { ev in
                                        NotificationCenter.default.post(
                                            name: .ollamacFocusTerminalTab,
                                            object: nil,
                                            userInfo: [
                                                "event": ev,
                                                "conversationId": activeConvId ?? ""
                                            ]
                                        )
                                    },
                                    onReply: { quoted in
                                        editingMessage = nil
                                        replyTarget = ReplyTarget.make(from: msg, quotedText: quoted)
                                        DispatchQueue.main.async {
                                            NotificationCenter.default.post(name: .ollamacFocusComposer, object: nil)
                                        }
                                    },
                                    onJumpToMessage: { targetId in
                                        isPinnedToBottom = false
                                        if !visibleMessages.contains(where: { $0.id == targetId }) {
                                            visibleMessageLimit = allMessages.count
                                        }
                                        DispatchQueue.main.async {
                                            withAnimation(.easeInOut(duration: 0.25)) {
                                                proxy.scrollTo(targetId, anchor: .center)
                                            }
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
                                    onRegenerate: msg.role == "assistant" && !isCurrentChatGenerating
                                        ? {
                                            isPinnedToBottom = true
                                            Task { @MainActor in
                                                await chatController.regenerateResponse(forAssistantMessageId: msg.id)
                                            }
                                        }
                                        : nil,
                                    onEditAndResend: msg.role == "user" && !isCurrentChatGenerating
                                        ? {
                                            replyTarget = nil
                                            editingMessage = msg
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

                            StreamingAutoScrollAnchor(
                                streamingState: activeStreamingState,
                                isPinnedToBottom: isPinnedToBottom
                            ) {
                                if isPinnedToBottom {
                                    proxy.scrollTo("transcript-bottom", anchor: .bottom)
                                }
                            }
                            .id("scroll-anchor-\(activeConvId ?? "none")")
                            .frame(height: 1)

                            Color.clear
                                .frame(height: 8)
                                .id("transcript-bottom")
                        }
                        .frame(width: geo.size.width, alignment: .leading)
                        .padding(.horizontal, horizontalPadding)
                        .padding(.top, 12)
                        .padding(.bottom, 6)
                        .background(
                            TranscriptScrollObserver(isPinnedToBottom: $isPinnedToBottom)
                        )
                    }
                    .onChange(of: chatController.messages.count) { _ in
                        if isPinnedToBottom {
                            scrollToBottom(proxy: proxy, animated: true)
                        }
                    }
                    .onChange(of: chatController.selectedConversationId) { _ in
                        isPinnedToBottom = true
                        DispatchQueue.main.async {
                            scrollToBottom(proxy: proxy, animated: false)
                        }
                    }
                    .onChange(of: manualScrollToBottomToken) { _ in
                        isPinnedToBottom = true
                        scrollToBottom(proxy: proxy, animated: true)
                    }

                    if !isPinnedToBottom && isCurrentChatGenerating {
                        Button(action: {
                            isPinnedToBottom = true
                            scrollToBottom(proxy: proxy, animated: true)
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Latest")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundColor(Color(NSColor.labelColor))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color(NSColor.windowBackgroundColor).opacity(0.95))
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(AppTheme.hairline.opacity(0.6), lineWidth: 0.75)
                            )
                            .shadow(color: Color.black.opacity(0.16), radius: 5, x: 0, y: 2)
                        }
                        .buttonStyle(PlainButtonStyle())
                        .padding(.trailing, 18)
                        .padding(.bottom, 12)
                        .help("Scroll to latest response")
                    }
                }
            }
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo("transcript-bottom", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("transcript-bottom", anchor: .bottom)
        }
    }

    private func shouldShowTimestampDivider(in list: [MessageRecord], at index: Int) -> Bool {
        if index == 0 { return true }
        let prev = list[index - 1].createdAt
        let curr = list[index].createdAt
        return (curr - prev) > 15 * 60 * 1000
    }

    private func isLastMessageInConsecutiveGroup(in list: [MessageRecord], at index: Int) -> Bool {
        if index + 1 >= list.count {
            return true
        }
        return list[index + 1].role != list[index].role
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard chatController.selectedConversationId != nil else { return false }
        var accepted = false
        for provider in providers {
            if enqueueDroppedProvider(provider) {
                accepted = true
            }
        }
        return accepted
    }

    private func enqueueDroppedProvider(_ provider: NSItemProvider) -> Bool {
        // 1. Direct file URL (Finder, Desktop, Dock, Xcode, Notes file attachments, etc.)
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var resolvedURL: URL?
                if let url = item as? URL {
                    resolvedURL = url
                } else if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let str = item as? String {
                    resolvedURL = URL(string: str)
                }
                guard let resolvedURL else { return }
                DispatchQueue.main.async {
                    pendingDroppedItems.append(.fileURL(resolvedURL, deleteTempOnFinish: false))
                }
            }
            return true
        }

        // 2. Promised file representation for media/documents from Photos, Preview, Safari, Mail, etc.
        let filePromiseTypes: [(UTType, String)] = [
            (.image, "png"),
            (.pdf, "pdf"),
            (.movie, "mov"),
            (.mpeg4Movie, "mp4"),
            (.quickTimeMovie, "mov")
        ]
        for (utType, fallbackExt) in filePromiseTypes where provider.hasItemConformingToTypeIdentifier(utType.identifier) {
            if utType == .image {
                provider.loadFileRepresentation(forTypeIdentifier: utType.identifier) { promisedURL, _ in
                    if let promisedURL, let tempCopy = copyPromisedFileToTemp(promisedURL, fallbackName: provider.suggestedName, fallbackExt: fallbackExt) {
                        DispatchQueue.main.async {
                            pendingDroppedItems.append(.fileURL(tempCopy, deleteTempOnFinish: true))
                        }
                        return
                    }
                    // Fallback to in-memory image data if app only vends raw TIFF/PNG bytes (e.g. Safari/Chrome image drag)
                    provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                        guard let data, !data.isEmpty else {
                            DispatchQueue.main.async {
                                pendingDroppedItems.append(.unsupportedNotice("Could not read dropped image from source app."))
                            }
                            return
                        }
                        let name = (provider.suggestedName?.isEmpty == false ? provider.suggestedName! : "DroppedImage") + ".png"
                        DispatchQueue.main.async {
                            pendingDroppedItems.append(.imageData(data, filename: name))
                        }
                    }
                }
                return true
            }

            provider.loadFileRepresentation(forTypeIdentifier: utType.identifier) { promisedURL, _ in
                if let promisedURL, let tempCopy = copyPromisedFileToTemp(promisedURL, fallbackName: provider.suggestedName, fallbackExt: fallbackExt) {
                    DispatchQueue.main.async {
                        pendingDroppedItems.append(.fileURL(tempCopy, deleteTempOnFinish: true))
                    }
                } else {
                    DispatchQueue.main.async {
                        pendingDroppedItems.append(.unsupportedNotice("Could not import dropped item from source app."))
                    }
                }
            }
            return true
        }

        // 3. Web URL or dragged link (e.g. image URL or webpage link from Safari/Chrome)
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                var resolvedURL: URL?
                if let url = item as? URL {
                    resolvedURL = url
                } else if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                }
                guard let resolvedURL else { return }
                if resolvedURL.isFileURL {
                    DispatchQueue.main.async {
                        pendingDroppedItems.append(.fileURL(resolvedURL, deleteTempOnFinish: false))
                    }
                } else {
                    DispatchQueue.main.async {
                        pendingDroppedItems.append(.textSnippet(resolvedURL.absoluteString))
                    }
                }
            }
            return true
        }

        // 4. Plain text snippet dropped from any app
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
            let textTypeId = provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
                ? UTType.utf8PlainText.identifier
                : UTType.plainText.identifier
            provider.loadDataRepresentation(forTypeIdentifier: textTypeId) { data, _ in
                if let data, let str = String(data: data, encoding: .utf8), !str.isEmpty {
                    DispatchQueue.main.async {
                        pendingDroppedItems.append(.textSnippet(str))
                    }
                }
            }
            return true
        }

        // 5. Generic file representation fallback (so unsupported files report clear notice!)
        let genericType = provider.registeredTypeIdentifiers.first ?? UTType.item.identifier
        provider.loadFileRepresentation(forTypeIdentifier: genericType) { promisedURL, _ in
            if let promisedURL, let tempCopy = copyPromisedFileToTemp(promisedURL, fallbackName: provider.suggestedName, fallbackExt: "bin") {
                DispatchQueue.main.async {
                    pendingDroppedItems.append(.fileURL(tempCopy, deleteTempOnFinish: true))
                }
            } else {
                let label = provider.suggestedName ?? "Dropped item"
                DispatchQueue.main.async {
                    pendingDroppedItems.append(.unsupportedNotice("\(label) cannot be attached (unsupported format)."))
                }
            }
        }
        return true
    }

    private func copyPromisedFileToTemp(_ sourceURL: URL, fallbackName: String?, fallbackExt: String) -> URL? {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("OllaMacDrops", isDirectory: true)
        try? fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let ext = sourceURL.pathExtension.isEmpty ? fallbackExt : sourceURL.pathExtension
        let baseName: String
        if !sourceURL.deletingPathExtension().lastPathComponent.isEmpty {
            baseName = sourceURL.deletingPathExtension().lastPathComponent
        } else if let fallbackName, !fallbackName.isEmpty {
            baseName = fallbackName
        } else {
            baseName = "DroppedFile"
        }
        let dest = stagingDir.appendingPathComponent("\(UUID().uuidString)_\(baseName).\(ext)")
        do {
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.copyItem(at: sourceURL, to: dest)
            return dest
        } catch {
            return nil
        }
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

private struct StreamingAutoScrollAnchor: View {
    @ObservedObject var streamingState: StreamingSessionState
    let isPinnedToBottom: Bool
    let onScrollTick: () -> Void

    @State private var lastScrollTimeNs: UInt64 = 0

    var body: some View {
        Color.clear
            .onChange(of: streamingState.blocks.last?.version) { _ in
                guard isPinnedToBottom else { return }
                let now = DispatchTime.now().uptimeNanoseconds
                if now &- lastScrollTimeNs >= 55_000_000 {
                    lastScrollTimeNs = now
                    onScrollTick()
                }
            }
    }
}

private struct ScrollEventBox: @unchecked Sendable {
    let event: NSEvent
}

private struct TranscriptScrollObserver: NSViewRepresentable {
    @Binding var isPinnedToBottom: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isPinnedToBottom: $isPinnedToBottom)
    }

    func makeNSView(context: Context) -> ScrollObserverNSView {
        let view = ScrollObserverNSView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: ScrollObserverNSView, context: Context) {
        context.coordinator.currentPinned = isPinnedToBottom
        context.coordinator.onPinChanged = { newVal in
            if isPinnedToBottom != newVal {
                isPinnedToBottom = newVal
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var currentPinned: Bool
        var onPinChanged: ((Bool) -> Void)?
        weak var observedScrollView: NSScrollView?
        private var boundsObserver: NSObjectProtocol?
        private var liveScrollObserver: NSObjectProtocol?
        private var wheelMonitor: Any?

        init(isPinnedToBottom: Binding<Bool>) {
            self.currentPinned = isPinnedToBottom.wrappedValue
            self.onPinChanged = { newVal in
                if isPinnedToBottom.wrappedValue != newVal {
                    isPinnedToBottom.wrappedValue = newVal
                }
            }
        }

        func attach(to view: NSView) {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                guard let scrollView = Self.findEnclosingScrollView(from: view) else { return }
                if self.observedScrollView === scrollView { return }
                self.detachCurrent()
                self.observedScrollView = scrollView
                scrollView.contentView.postsBoundsChangedNotifications = true

                self.boundsObserver = NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification,
                    object: scrollView.contentView,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.checkBottomStateFromScroll()
                    }
                }

                self.liveScrollObserver = NotificationCenter.default.addObserver(
                    forName: NSScrollView.willStartLiveScrollNotification,
                    object: scrollView,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.checkBottomStateFromScroll()
                    }
                }

                self.wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self, weak scrollView] event in
                    guard Thread.isMainThread, let self, let scrollView else { return event }
                    let box = ScrollEventBox(event: event)
                    MainActor.assumeIsolated {
                        self.handleWheelEvent(box.event, in: scrollView)
                    }
                    return event
                }
            }
        }

        func detachCurrent() {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
                self.boundsObserver = nil
            }
            if let liveScrollObserver {
                NotificationCenter.default.removeObserver(liveScrollObserver)
                self.liveScrollObserver = nil
            }
            if let wheelMonitor {
                NSEvent.removeMonitor(wheelMonitor)
                self.wheelMonitor = nil
            }
            observedScrollView = nil
        }

        private func setPinned(_ value: Bool) {
            guard currentPinned != value else { return }
            currentPinned = value
            onPinChanged?(value)
        }

        private func handleWheelEvent(_ event: NSEvent, in scrollView: NSScrollView) {
            guard event.window === scrollView.window,
                  abs(event.scrollingDeltaY) > 1.2,
                  abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else {
                return
            }
            let localPt = scrollView.convert(event.locationInWindow, from: nil)
            guard scrollView.bounds.contains(localPt) else { return }

            // Positive scrollingDeltaY always scrolls upward toward earlier messages regardless of Natural Scrolling.
            if event.scrollingDeltaY > 1.5, currentPinned {
                setPinned(false)
            }
        }

        private func checkBottomStateFromScroll() {
            guard let scrollView = observedScrollView,
                  let docView = scrollView.documentView else {
                return
            }
            let clipBounds = scrollView.contentView.bounds
            let docBounds = docView.bounds
            guard docBounds.height > clipBounds.height + 8 else {
                if !currentPinned {
                    setPinned(true)
                }
                return
            }
            let distanceFromBottom: CGFloat
            if docView.isFlipped {
                distanceFromBottom = docBounds.maxY - clipBounds.maxY
            } else {
                distanceFromBottom = clipBounds.minY - docBounds.minY
            }

            if distanceFromBottom <= 16 {
                if !currentPinned {
                    setPinned(true)
                }
            } else if distanceFromBottom > 48 && scrollView.inLiveGesture {
                if currentPinned {
                    setPinned(false)
                }
            }
        }

        private static func findEnclosingScrollView(from view: NSView) -> NSScrollView? {
            var current = view.superview
            while let v = current {
                if let sv = v as? NSScrollView {
                    return sv
                }
                current = v.superview
            }
            return nil
        }
    }

    final class ScrollObserverNSView: NSView {
        weak var coordinator: Coordinator?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                coordinator?.attach(to: self)
            } else {
                coordinator?.detachCurrent()
            }
        }
    }
}

private extension NSScrollView {
    var inLiveGesture: Bool {
        if let event = NSApp.currentEvent {
            return event.type == .scrollWheel || event.type == .leftMouseDragged
        }
        return false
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
