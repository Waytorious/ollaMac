import Foundation

public struct ModelPullState: Equatable, Sendable {
    public let modelName: String
    public let status: String
    public let completedBytes: Int64
    public let totalBytes: Int64

    public var fractionCompleted: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedBytes) / Double(totalBytes)))
    }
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

    @Published public private(set) var isGenerating: Bool = false
    @Published public private(set) var isWaitingForFirstToken: Bool = false
    @Published public private(set) var streamingMessageId: String?
    @Published public private(set) var streamingBlocks: [MarkdownBlock] = []
    @Published public private(set) var streamingThinking: String = ""

    @Published public private(set) var pullState: ModelPullState?
    @Published public var lastError: String?

    public let store: ChatStore
    public private(set) var client: OllamaClient
    public let attachmentProcessor: AttachmentProcessor
    public let settingsStore: OllamaSettingsStore

    private var generationTask: Task<Void, Never>?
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
            do {
                for try await event in client.pullModel(name: trimmed) {
                    if Task.isCancelled { break }
                    if case .pullProgress(let status, _, let completed, let total) = event {
                        self.pullState = ModelPullState(
                            modelName: trimmed,
                            status: status,
                            completedBytes: completed,
                            totalBytes: total
                        )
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
            } else if let first = conversations.first {
                selectConversation(id: first.id)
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
        if isGenerating, selectedConversationId == id {
            stopGenerating()
        }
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

    // MARK: - Chat Streaming

    public func sendMessage(text: String, attachments: [PreparedAttachment] = []) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        guard !isGenerating else { return }

        let activeModel = selectedModelName.isEmpty ? defaultModelForNewConversation() : selectedModelName
        guard !activeModel.isEmpty else {
            lastError = "No model selected. Download a model to start chatting."
            return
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
        let isFirstTurn: Bool
        if let existing = selectedConversationId,
           conversations.contains(where: { $0.id == existing }) {
            convId = existing
            isFirstTurn = messages.isEmpty
        } else {
            let created = createNewConversation(modelName: activeModel)
            convId = created.id
            isFirstTurn = true
        }

        let now = Self.nowMs()
        let nextSeq = (messages.last?.sequence ?? 0) + 1
        let userMessage = MessageRecord(
            conversationId: convId,
            role: "user",
            content: trimmed,
            thinking: "",
            modelName: activeModel,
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
            loadMessagesAndAttachments(for: convId)
            conversations = try store.listConversations()
        } catch {
            lastError = error.localizedDescription
            return
        }

        var historyPayload = await buildChatHistory(
            for: messages.dropLast(),
            currentMessageId: userMessage.id,
            currentAttachments: attachments
        )

        let genSettings = settingsStore.generation
        let trimmedSystem = genSettings.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSystem.isEmpty {
            historyPayload.insert(OllamaChatMessage(role: "system", content: trimmedSystem), at: 0)
        }

        isGenerating = true
        isWaitingForFirstToken = true
        streamingMessageId = assistantMessage.id
        streamingBlocks = []
        streamingThinking = ""
        lastError = nil

        let thinkParam: Bool?
        switch genSettings.thinking {
        case .auto:
            thinkParam = activeCapabilities.supportsThinking ? true : nil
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
            let throttleIntervalNs: UInt64 = 16_000_000 // ~60 Hz UI refresh cap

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
                        if !thinkingDelta.isEmpty {
                            isWaitingForFirstToken = false
                            accumulatedThinking.append(thinkingDelta)
                            mdParser.appendThinking(thinkingDelta)
                        }
                        if !contentDelta.isEmpty {
                            isWaitingForFirstToken = false
                            accumulatedContent.append(contentDelta)
                            mdParser.append(contentDelta)
                        }

                        let nowNs = DispatchTime.now().uptimeNanoseconds
                        if done || nowNs - lastPublishTime >= throttleIntervalNs {
                            self.streamingThinking = accumulatedThinking
                            self.streamingBlocks = mdParser.blocks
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
            self.streamingBlocks = finalBlocks
            self.streamingThinking = accumulatedThinking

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
            self.isGenerating = false
            self.isWaitingForFirstToken = false
            self.streamingMessageId = nil
            self.loadMessagesAndAttachments(for: convId)
            if let updatedConvs = try? self.store.listConversations() {
                self.conversations = updatedConvs
            }
            await self.refreshRunningModels()
        }

        generationTask = task
        await task.value
    }

    public func stopGenerating() {
        generationTask?.cancel()
        generationTask = nil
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
        currentMessageId: String,
        currentAttachments: [PreparedAttachment]
    ) async -> [OllamaChatMessage] {
        var result: [OllamaChatMessage] = []
        result.reserveCapacity(priorMessages.count)

        for msg in priorMessages {
            if msg.id == currentMessageId {
                let payload = AttachmentProcessor.composePromptPayload(
                    userText: msg.content,
                    attachments: currentAttachments
                )
                result.append(OllamaChatMessage(
                    role: msg.role,
                    content: payload.content,
                    images: payload.images
                ))
                continue
            }

            let attachedRecords = attachmentsByMessageId[msg.id] ?? []
            if attachedRecords.isEmpty {
                result.append(OllamaChatMessage(role: msg.role, content: msg.content))
                continue
            }

            var textParts: [String] = []
            if !msg.content.isEmpty {
                textParts.append(msg.content)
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
