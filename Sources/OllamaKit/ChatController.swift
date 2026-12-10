import Foundation

public struct ReplyTarget: Equatable, Sendable {
    public let messageId: String
    public let senderLabel: String
    public let excerpt: String
    public let isPartialQuote: Bool

    public init(messageId: String, senderLabel: String, excerpt: String, isPartialQuote: Bool) {
        self.messageId = messageId
        self.senderLabel = senderLabel
        self.excerpt = excerpt
        self.isPartialQuote = isPartialQuote
    }

    public static func make(from message: MessageRecord, quotedText: String? = nil) -> ReplyTarget {
        let sender = message.role == "user"
            ? "You"
            : (message.modelName.isEmpty ? "Assistant" : message.modelName)

        if let quotedText {
            let trimmed = quotedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let capped = trimmed.count > 600 ? String(trimmed.prefix(599)) + "…" : trimmed
                return ReplyTarget(
                    messageId: message.id,
                    senderLabel: sender,
                    excerpt: capped,
                    isPartialQuote: true
                )
            }
        }

        let singleLine = message.content
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = singleLine.isEmpty ? "Attachment" : singleLine
        let capped = fallback.count > 240 ? String(fallback.prefix(239)) + "…" : fallback
        return ReplyTarget(
            messageId: message.id,
            senderLabel: sender,
            excerpt: capped,
            isPartialQuote: false
        )
    }
}

public struct ModelPullState: Equatable, Sendable {
    public let modelName: String
    public let status: String
    public let completedBytes: Int64
    public let totalBytes: Int64
    public let bytesPerSecond: Double

    public init(
        modelName: String,
        status: String,
        completedBytes: Int64,
        totalBytes: Int64,
        bytesPerSecond: Double = 0
    ) {
        self.modelName = modelName
        self.status = status
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.bytesPerSecond = bytesPerSecond
    }

    public var fractionCompleted: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedBytes) / Double(totalBytes)))
    }

    public var formattedSpeedAndETA: String? {
        guard bytesPerSecond > 1024 else { return nil }
        let speedStr = ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
        guard totalBytes > completedBytes else { return speedStr }
        let remainingSeconds = max(1, Int((Double(totalBytes - completedBytes) / bytesPerSecond).rounded()))
        let etaStr: String
        if remainingSeconds >= 3600 {
            let hrs = remainingSeconds / 3600
            let mins = (remainingSeconds % 3600) / 60
            etaStr = "~\(hrs)h \(mins)m left"
        } else if remainingSeconds >= 60 {
            let mins = remainingSeconds / 60
            let secs = remainingSeconds % 60
            etaStr = "~\(mins)m \(secs)s left"
        } else {
            etaStr = "~\(remainingSeconds)s left"
        }
        return "\(speedStr) · \(etaStr)"
    }
}

@MainActor
public final class StreamingSessionState: ObservableObject {
    @Published public var messageId: String?
    @Published public var blocks: [MarkdownBlock] = []
    @Published public var thinking: String = ""
    @Published public var isWaitingForFirstToken: Bool = false

    public init() {}
}

@MainActor
public final class ChatController: ObservableObject {
    @Published public private(set) var conversations: [ConversationRecord] = []
    @Published public private(set) var selectedConversationId: String?
    @Published public private(set) var messages: [MessageRecord] = []
    @Published public private(set) var attachmentsByMessageId: [String: [AttachmentRecord]] = [:]

    @Published public private(set) var models: [OllamaModelInfo] = []
    @Published public private(set) var runningModels: [RunningModelInfo] = []
    @Published public var selectedModelName: String = ""

    @Published public private(set) var generatingConversationIds: Set<String> = []

    public func isGenerating(conversationId: String?) -> Bool {
        guard let conversationId else { return false }
        return generatingConversationIds.contains(conversationId)
    }

    public var isGenerating: Bool {
        isGenerating(conversationId: selectedConversationId)
    }

    public var hasAnyActiveGeneration: Bool {
        !generatingConversationIds.isEmpty
    }

    /// Per-conversation isolated observable state updated up to 120 Hz during token generation so
    /// unrelated views (sidebar, toolbar, composer, older messages, other chats) never re-render per token.
    private var streamingStates: [String: StreamingSessionState] = [:]
    private let idleStreamingState = StreamingSessionState()

    public func streamingState(for conversationId: String?) -> StreamingSessionState {
        guard let conversationId else { return idleStreamingState }
        return streamingStates[conversationId] ?? idleStreamingState
    }

    public var streamingState: StreamingSessionState {
        streamingState(for: selectedConversationId)
    }

    public func streamingMessageId(for conversationId: String) -> String? {
        streamingStates[conversationId]?.messageId
    }

    public var isWaitingForFirstToken: Bool { streamingState.isWaitingForFirstToken }
    public var streamingMessageId: String? { streamingState.messageId }
    public var streamingBlocks: [MarkdownBlock] { streamingState.blocks }
    public var streamingThinking: String { streamingState.thinking }

    @Published public private(set) var pullState: ModelPullState?
    @Published public var lastError: String?

    public let store: ChatStore
    public private(set) var client: OllamaClient
    public let attachmentProcessor: AttachmentProcessor
    public let settingsStore: OllamaSettingsStore

    private var generationTasks: [String: Task<Void, Never>] = [:]
    private var generationRunIds: [String: UUID] = [:]
    private var pullTask: Task<Void, Never>?

    public init(
        store: ChatStore,
        client: OllamaClient = OllamaClient(),
        attachmentProcessor: AttachmentProcessor = AttachmentProcessor(),
        settingsStore: OllamaSettingsStore? = nil
    ) {
        self.store = store
        self.client = client
        self.attachmentProcessor = attachmentProcessor
        self.settingsStore = settingsStore ?? OllamaSettingsStore()
        reloadConversationsFromStore()
    }

    public func updateClientHost(_ host: String) {
        self.client = OllamaClient(host: host)
    }

    public var selectedModel: OllamaModelInfo? {
        models.first(where: { $0.name == selectedModelName })
    }

    public var chatModels: [OllamaModelInfo] {
        models.filter(\.isChatCapable)
    }

    public var activeCapabilities: ModelCapabilityRecord {
        if let model = selectedModel {
            return model.capabilities
        }
        return ModelCapabilityRecord(modelName: selectedModelName, digest: "")
    }

    // MARK: - Models

    public func refreshModels() async {
        do {
            async let modelsTask = client.listModelsWithCapabilities(store: store)
            async let runningTask = client.listRunningModels()

            let fetchedModels = try await modelsTask
            let fetchedRunning = (try? await runningTask) ?? []

            self.models = fetchedModels
            self.runningModels = fetchedRunning

            ensureValidSelectedModel()
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    public func refreshRunningModels() async {
        if let running = try? await client.listRunningModels() {
            self.runningModels = running
        }
    }

    public func selectModel(_ modelName: String) {
        selectedModelName = modelName
        settingsStore.defaultModelName = modelName
        if let convId = selectedConversationId {
            try? store.updateConversation(id: convId, modelName: modelName, updatedAt: 0)
            reloadConversationsFromStore()
        }
    }

    public func pullModel(tag: String) async {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        pullTask?.cancel()
        pullState = ModelPullState(
            modelName: trimmed,
            status: "Starting download…",
            completedBytes: 0,
            totalBytes: 0
        )

        let task = Task { [weak self] in
            guard let self else { return }
            var sampleTimeNs = DispatchTime.now().uptimeNanoseconds
            var sampleBytes: Int64 = 0
            var smoothedRate: Double = 0
            var lastPublishNs: UInt64 = 0
            var lastStatus: String = ""

            do {
                for try await event in client.pullModel(name: trimmed) {
                    if Task.isCancelled { break }
                    if case .pullProgress(let status, _, let completed, let total) = event {
                        let nowNs = DispatchTime.now().uptimeNanoseconds
                        let elapsedSec = Double(nowNs &- sampleTimeNs) / 1_000_000_000.0
                        if completed > sampleBytes && elapsedSec >= 0.3 {
                            let instantRate = Double(completed - sampleBytes) / elapsedSec
                            smoothedRate = smoothedRate > 0
                                ? (smoothedRate * 0.65 + instantRate * 0.35)
                                : instantRate
                            sampleTimeNs = nowNs
                            sampleBytes = completed
                        } else if completed < sampleBytes {
                            sampleTimeNs = nowNs
                            sampleBytes = completed
                            smoothedRate = 0
                        }

                        let doneLayer = total > 0 && completed >= total
                        if status != lastStatus || doneLayer || (nowNs &- lastPublishNs) >= 100_000_000 {
                            lastStatus = status
                            lastPublishNs = nowNs
                            self.pullState = ModelPullState(
                                modelName: trimmed,
                                status: status,
                                completedBytes: completed,
                                totalBytes: total,
                                bytesPerSecond: smoothedRate
                            )
                        }
                    }
                }
                if !Task.isCancelled {
                    self.pullState = nil
                    await self.refreshModels()
                    if self.selectedModelName.isEmpty || !self.chatModels.contains(where: { $0.name == self.selectedModelName }) {
                        self.selectModel(trimmed)
                    }
                }
            } catch {
                if !Task.isCancelled {
                    self.pullState = nil
                    self.lastError = error.localizedDescription
                }
            }
        }
        pullTask = task
        await task.value
    }

    public func cancelPull() {
        pullTask?.cancel()
        pullTask = nil
        pullState = nil
    }

    public func deleteModel(name: String) async {
        do {
            try await client.deleteModel(name: name)
            try? store.deleteModelCapability(for: name)
            await refreshModels()
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    public func unloadModel(name: String) async {
        do {
            try await client.unloadModel(name: name)
            await refreshRunningModels()
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    // MARK: - Conversations

    public func reloadConversationsFromStore() {
        do {
            self.conversations = try store.listConversations()
            if let current = selectedConversationId,
               conversations.contains(where: { $0.id == current }) {
                loadMessagesAndAttachments(for: current)
            } else {
                selectedConversationId = nil
                messages = []
                attachmentsByMessageId = [:]
            }
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    public func selectConversation(id: String) {
        selectedConversationId = id
        if let conv = conversations.first(where: { $0.id == id }),
           !conv.modelName.isEmpty,
           models.contains(where: { $0.name == conv.modelName }) {
            selectedModelName = conv.modelName
        }
        loadMessagesAndAttachments(for: id)
    }

    @discardableResult
    public func createNewConversation(modelName: String? = nil) -> ConversationRecord {
        let chosenModel = modelName ?? defaultModelForNewConversation()
        let now = Self.nowMs()
        let conv = ConversationRecord(
            title: "New Chat",
            modelName: chosenModel,
            lastPreview: "",
            pinned: false,
            createdAt: now,
            updatedAt: now
        )
        do {
            try store.upsertConversation(conv)
            conversations = try store.listConversations()
            selectedConversationId = conv.id
            if !chosenModel.isEmpty {
                selectedModelName = chosenModel
            }
            messages = []
            attachmentsByMessageId = [:]
        } catch {
            lastError = error.localizedDescription
        }
        return conv
    }

    public func renameConversation(id: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try store.updateConversation(id: id, title: trimmed, updatedAt: 0)
            conversations = try store.listConversations()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func togglePin(id: String) {
        guard let conv = conversations.first(where: { $0.id == id }) else { return }
        do {
            try store.updateConversation(id: id, pinned: !conv.pinned, updatedAt: 0)
            conversations = try store.listConversations()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func deleteConversation(id: String) {
        if isGenerating(conversationId: id) {
            stopGenerating(conversationId: id)
        }
        streamingStates.removeValue(forKey: id)
        generationRunIds.removeValue(forKey: id)
        generatingConversationIds.remove(id)
        do {
            try store.deleteConversation(id: id)
            if selectedConversationId == id {
                selectedConversationId = nil
            }
            reloadConversationsFromStore()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func deleteMessage(id: String) {
        guard let convId = selectedConversationId else { return }
        if streamingStates[convId]?.messageId == id {
            stopGenerating(conversationId: convId)
        }
        do {
            try store.deleteMessage(id: id)
            loadMessagesAndAttachments(for: convId)
            conversations = try store.listConversations()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func searchConversations(query: String) -> [SearchHitRecord] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return (try? store.search(query: trimmed, limit: 50)) ?? []
    }

    public func exportConversationMarkdown(id: String) -> String? {
        let conv = conversations.first(where: { $0.id == id })
            ?? (try? store.listConversations().first(where: { $0.id == id }))
        guard let conv,
              let exportedMessages = try? store.listMessages(conversationId: id) else {
            return nil
        }

        var lines: [String] = []
        lines.append("# \(conv.title)")
        lines.append("")
        if !conv.modelName.isEmpty {
            lines.append("- Model: `\(conv.modelName)`")
        }
        let createdDate = Date(timeIntervalSince1970: TimeInterval(conv.createdAt) / 1000.0)
        lines.append("- Created: \(ISO8601DateFormatter().string(from: createdDate))")
        lines.append("")

        for msg in exportedMessages {
            let roleHeading: String
            if msg.role == "user" {
                roleHeading = "## You"
            } else {
                roleHeading = msg.modelName.isEmpty ? "## Assistant" : "## \(msg.modelName)"
            }
            lines.append(roleHeading)
            lines.append("")
            if !msg.replyQuote.isEmpty {
                let quoteLines = msg.replyQuote
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .map { "> \($0)" }
                    .joined(separator: "\n")
                lines.append(quoteLines)
                lines.append("")
            }
            if !msg.content.isEmpty {
                lines.append(msg.content)
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Chat Streaming

    public func sendMessage(
        text: String,
        attachments: [PreparedAttachment] = [],
        replyTo: ReplyTarget? = nil,
        conversationId: String? = nil
    ) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }

        let activeModel = selectedModelName.isEmpty ? defaultModelForNewConversation() : selectedModelName
        guard !activeModel.isEmpty else {
            lastError = "No model selected. Download a model to start chatting."
            return
        }

        let targetId = conversationId ?? selectedConversationId
        if let targetId {
            guard !isGenerating(conversationId: targetId) else { return }
        }

        if let modelInfo = models.first(where: { $0.name == activeModel }) {
            for att in attachments {
                if case .unsupported(let reason) = modelInfo.supportStatus(for: att.kind) {
                    lastError = reason
                    return
                }
            }
        }

        let convId: String
        let priorMessages: [MessageRecord]
        let isFirstTurn: Bool
        if let existing = targetId,
           conversations.contains(where: { $0.id == existing }) {
            convId = existing
            priorMessages = (selectedConversationId == convId)
                ? messages
                : ((try? store.listMessages(conversationId: convId)) ?? [])
            isFirstTurn = priorMessages.isEmpty
        } else {
            let created = createNewConversation(modelName: activeModel)
            convId = created.id
            priorMessages = []
            isFirstTurn = true
        }

        guard !isGenerating(conversationId: convId) else { return }

        let now = Self.nowMs()
        let nextSeq = (priorMessages.last?.sequence ?? 0) + 1
        let userMessage = MessageRecord(
            conversationId: convId,
            role: "user",
            content: trimmed,
            thinking: "",
            modelName: activeModel,
            replyToMessageId: replyTo?.messageId ?? "",
            replyQuote: replyTo?.excerpt ?? "",
            createdAt: now,
            sequence: nextSeq
        )
        let assistantMessage = MessageRecord(
            conversationId: convId,
            role: "assistant",
            content: "",
            thinking: "",
            modelName: activeModel,
            createdAt: now + 1,
            sequence: nextSeq + 1
        )

        do {
            try store.insertMessage(userMessage)
            let records = attachments.map { $0.toRecord(messageId: userMessage.id) }
            for record in records {
                try store.insertAttachment(record)
            }
            if isFirstTurn {
                let autoTitle = Self.generateTitle(from: trimmed, attachments: attachments)
                try store.updateConversation(id: convId, title: autoTitle, modelName: activeModel, updatedAt: now)
            } else {
                try store.updateConversation(id: convId, modelName: activeModel, updatedAt: now)
            }
            try store.insertMessage(assistantMessage)
            if selectedConversationId == convId {
                loadMessagesAndAttachments(for: convId)
            }
            conversations = try store.listConversations()
        } catch {
            lastError = error.localizedDescription
            return
        }

        let convMessages = (try? store.listMessages(conversationId: convId)) ?? []
        let historyPayload = await buildChatHistory(
            for: convMessages.dropLast(),
            conversationId: convId,
            currentMessageId: userMessage.id,
            currentAttachments: attachments
        )
        await streamAssistantReply(
            convId: convId,
            activeModel: activeModel,
            historyPayload: historyPayload,
            assistantMessage: assistantMessage
        )
    }

    public func regenerateResponse(forAssistantMessageId messageId: String) async {
        guard let convId = selectedConversationId,
              !isGenerating(conversationId: convId),
              let target = messages.first(where: { $0.id == messageId && $0.role == "assistant" }) else {
            return
        }

        let activeModel = !selectedModelName.isEmpty
            ? selectedModelName
            : (!target.modelName.isEmpty ? target.modelName : defaultModelForNewConversation())
        guard !activeModel.isEmpty else {
            lastError = "No model selected."
            return
        }

        let toDelete = messages.filter { $0.sequence >= target.sequence }
        do {
            for msg in toDelete {
                try store.deleteMessage(id: msg.id)
            }
            let assistantMessage = MessageRecord(
                conversationId: convId,
                role: "assistant",
                content: "",
                thinking: "",
                modelName: activeModel,
                createdAt: Self.nowMs(),
                sequence: target.sequence
            )
            try store.insertMessage(assistantMessage)
            if selectedConversationId == convId {
                loadMessagesAndAttachments(for: convId)
            }
            conversations = try store.listConversations()

            let convMessages = (try? store.listMessages(conversationId: convId)) ?? []
            let historyPayload = await buildChatHistory(
                for: convMessages.dropLast(),
                conversationId: convId,
                currentMessageId: "",
                currentAttachments: []
            )
            await streamAssistantReply(
                convId: convId,
                activeModel: activeModel,
                historyPayload: historyPayload,
                assistantMessage: assistantMessage
            )
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func editAndResend(userMessageId: String, newText: String) async {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let convId = selectedConversationId,
              !isGenerating(conversationId: convId),
              let target = messages.first(where: { $0.id == userMessageId && $0.role == "user" }) else {
            return
        }

        let preservedReply: ReplyTarget?
        if !target.replyQuote.isEmpty || !target.replyToMessageId.isEmpty {
            let sender = messages.first(where: { $0.id == target.replyToMessageId })
                .map { $0.role == "user" ? "You" : ($0.modelName.isEmpty ? "Assistant" : $0.modelName) }
                ?? "Message"
            preservedReply = ReplyTarget(
                messageId: target.replyToMessageId,
                senderLabel: sender,
                excerpt: target.replyQuote,
                isPartialQuote: true
            )
        } else {
            preservedReply = nil
        }

        let toDelete = messages.filter { $0.sequence >= target.sequence }
        do {
            for msg in toDelete {
                try store.deleteMessage(id: msg.id)
            }
            if selectedConversationId == convId {
                loadMessagesAndAttachments(for: convId)
            }
            conversations = try store.listConversations()
        } catch {
            lastError = error.localizedDescription
            return
        }

        await sendMessage(text: trimmed, attachments: [], replyTo: preservedReply, conversationId: convId)
    }

    private func streamAssistantReply(
        convId: String,
        activeModel: String,
        historyPayload initialPayload: [OllamaChatMessage],
        assistantMessage: MessageRecord
    ) async {
        var historyPayload = initialPayload
        let genSettings = settingsStore.generation
        let trimmedSystem = genSettings.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSystem.isEmpty {
            historyPayload.insert(OllamaChatMessage(role: "system", content: trimmedSystem), at: 0)
        }

        let sessionState = StreamingSessionState()
        sessionState.isWaitingForFirstToken = true
        sessionState.messageId = assistantMessage.id
        sessionState.blocks = []
        sessionState.thinking = ""

        let runId = UUID()
        streamingStates[convId] = sessionState
        generationRunIds[convId] = runId
        generatingConversationIds.insert(convId)
        lastError = nil

        let modelSupportsThinking = models.first(where: { $0.name == activeModel })?.capabilities.supportsThinking
            ?? activeCapabilities.supportsThinking
        let thinkParam: Bool?
        switch genSettings.thinking {
        case .auto:
            thinkParam = modelSupportsThinking ? true : nil
        case .on:
            thinkParam = true
        case .off:
            thinkParam = false
        }
        let chatOptions = genSettings.ollamaOptionsDictionary()
        let keepAliveParam = genSettings.keepAlive.trimmingCharacters(in: .whitespacesAndNewlines)

        let task = Task { [weak self] in
            guard let self else { return }
            let mdParser = IncrementalMarkdownParser()
            var accumulatedContent = ""
            var accumulatedThinking = ""
            var lastPublishTime = DispatchTime.now().uptimeNanoseconds
            var didPublishFirstToken = false
            let throttleIntervalNs: UInt64 = 8_000_000 // ~120 Hz ProMotion cap

            do {
                for try await event in client.streamChat(
                    model: activeModel,
                    messages: historyPayload,
                    think: thinkParam,
                    options: chatOptions,
                    keepAlive: keepAliveParam.isEmpty ? nil : keepAliveParam
                ) {
                    if Task.isCancelled { break }
                    if case .chatDelta(let contentDelta, let thinkingDelta, let done, _, _, _) = event {
                        var receivedDelta = false
                        if !thinkingDelta.isEmpty {
                            sessionState.isWaitingForFirstToken = false
                            accumulatedThinking.append(thinkingDelta)
                            mdParser.appendThinking(thinkingDelta)
                            receivedDelta = true
                        }
                        if !contentDelta.isEmpty {
                            sessionState.isWaitingForFirstToken = false
                            accumulatedContent.append(contentDelta)
                            mdParser.append(contentDelta)
                            receivedDelta = true
                        }

                        let nowNs = DispatchTime.now().uptimeNanoseconds
                        if done || (!didPublishFirstToken && receivedDelta) || (nowNs - lastPublishTime >= throttleIntervalNs) {
                            sessionState.thinking = accumulatedThinking
                            sessionState.blocks = mdParser.blocks
                            if receivedDelta {
                                didPublishFirstToken = true
                            }
                            lastPublishTime = nowNs
                        }
                    }
                }
            } catch {
                if !Task.isCancelled {
                    self.lastError = error.localizedDescription
                }
            }

            mdParser.finish()
            let finalBlocks = mdParser.blocks
            sessionState.blocks = finalBlocks
            sessionState.thinking = accumulatedThinking

            // Extract thinking from <think>...</think> blocks if model emitted inline tags.
            var persistedThinking = accumulatedThinking
            if persistedThinking.isEmpty {
                let thinkTexts = finalBlocks
                    .filter { $0.kind == .thinking }
                    .map(\.text)
                if !thinkTexts.isEmpty {
                    persistedThinking = thinkTexts.joined(separator: "\n\n")
                }
            }

            try? self.store.updateMessageContent(
                id: assistantMessage.id,
                content: accumulatedContent,
                thinking: persistedThinking,
                updatedAt: Self.nowMs()
            )

            sessionState.isWaitingForFirstToken = false
            sessionState.messageId = nil

            if self.generationRunIds[convId] == runId {
                self.generationTasks.removeValue(forKey: convId)
                self.generationRunIds.removeValue(forKey: convId)
                self.streamingStates.removeValue(forKey: convId)
                self.generatingConversationIds.remove(convId)
            }

            if self.selectedConversationId == convId {
                self.loadMessagesAndAttachments(for: convId)
            }
            if let updatedConvs = try? self.store.listConversations() {
                self.conversations = updatedConvs
            }
            await self.refreshRunningModels()
        }

        generationTasks[convId] = task
        await task.value
    }

    public func stopGenerating(conversationId: String? = nil) {
        guard let targetId = conversationId ?? selectedConversationId else { return }
        generationTasks[targetId]?.cancel()
        generationTasks.removeValue(forKey: targetId)
    }

    public func stopAllGenerations() {
        for task in generationTasks.values {
            task.cancel()
        }
        generationTasks.removeAll()
    }

    // MARK: - Private Helpers

    private func loadMessagesAndAttachments(for conversationId: String) {
        do {
            self.messages = try store.listMessages(conversationId: conversationId)
            let list = try store.listAttachments(conversationId: conversationId)
            var grouped: [String: [AttachmentRecord]] = [:]
            for item in list {
                grouped[item.messageId, default: []].append(item)
            }
            self.attachmentsByMessageId = grouped
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    private func ensureValidSelectedModel() {
        if !selectedModelName.isEmpty && chatModels.contains(where: { $0.name == selectedModelName }) {
            return
        }
        let saved = settingsStore.defaultModelName
        if !saved.isEmpty && chatModels.contains(where: { $0.name == saved }) {
            selectedModelName = saved
            return
        }
        selectedModelName = chatModels.first?.name ?? models.first?.name ?? ""
    }

    private func defaultModelForNewConversation() -> String {
        let saved = settingsStore.defaultModelName
        if !saved.isEmpty && chatModels.contains(where: { $0.name == saved }) {
            return saved
        }
        if !selectedModelName.isEmpty {
            return selectedModelName
        }
        return chatModels.first?.name ?? ""
    }

    private func buildChatHistory(
        for priorMessages: ArraySlice<MessageRecord>,
        conversationId: String,
        currentMessageId: String,
        currentAttachments: [PreparedAttachment]
    ) async -> [OllamaChatMessage] {
        let groupedAttachments: [String: [AttachmentRecord]]
        if selectedConversationId == conversationId {
            groupedAttachments = attachmentsByMessageId
        } else {
            let list = (try? store.listAttachments(conversationId: conversationId)) ?? []
            var grouped: [String: [AttachmentRecord]] = [:]
            for item in list {
                grouped[item.messageId, default: []].append(item)
            }
            groupedAttachments = grouped
        }

        var result: [OllamaChatMessage] = []
        result.reserveCapacity(priorMessages.count)

        for msg in priorMessages {
            let formattedText = Self.promptContent(for: msg)
            if msg.id == currentMessageId {
                let payload = AttachmentProcessor.composePromptPayload(
                    userText: formattedText,
                    attachments: currentAttachments
                )
                result.append(OllamaChatMessage(
                    role: msg.role,
                    content: payload.content,
                    images: payload.images
                ))
                continue
            }

            let attachedRecords = groupedAttachments[msg.id] ?? []
            if attachedRecords.isEmpty {
                result.append(OllamaChatMessage(role: msg.role, content: formattedText))
                continue
            }

            var textParts: [String] = []
            if !formattedText.isEmpty {
                textParts.append(formattedText)
            }
            var images: [String] = []
            for rec in attachedRecords {
                switch rec.kind {
                case AttachmentKind.image.rawValue:
                    images.append(contentsOf: await attachmentProcessor.reloadBase64Frames(for: rec))
                case AttachmentKind.video.rawValue:
                    images.append(contentsOf: await attachmentProcessor.reloadBase64Frames(for: rec))
                    if !rec.extractedText.isEmpty {
                        textParts.append("[Video Attachment: \(rec.filename)]\n\(rec.extractedText)")
                    }
                default:
                    if !rec.extractedText.isEmpty {
                        textParts.append("[Attached File: \(rec.filename)]\n\(rec.extractedText)")
                    }
                }
            }
            result.append(OllamaChatMessage(
                role: msg.role,
                content: textParts.joined(separator: "\n\n"),
                images: images
            ))
        }

        return result
    }

    private static func promptContent(for msg: MessageRecord) -> String {
        guard msg.role == "user" else { return msg.content }
        let quote = msg.replyQuote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty else { return msg.content }
        let body = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty {
            return "[Replying to previous message:\n> \(quote)]"
        }
        return "[Replying to previous message:\n> \(quote)]\n\n\(msg.content)"
    }

    private static func generateTitle(from text: String, attachments: [PreparedAttachment]) -> String {
        let singleLine = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !singleLine.isEmpty {
            if singleLine.count <= 42 {
                return singleLine
            }
            return String(singleLine.prefix(41)) + "…"
        }
        if let first = attachments.first {
            return first.filename
        }
        return "New Chat"
    }

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}
