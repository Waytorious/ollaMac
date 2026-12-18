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

public enum StreamingPhase: Equatable, Sendable {
    case loadingModel
    case searchingWeb
    case runningTool(String)
    case awaitingApproval(String)
    case generating
}

@MainActor
public final class StreamingSessionState: ObservableObject {
    @Published public var messageId: String?
    @Published public var blocks: [MarkdownBlock] = []
    @Published public var thinking: String = ""
    @Published public var isWaitingForFirstToken: Bool = false
    @Published public var phase: StreamingPhase = .loadingModel
    @Published public var activeModelName: String = ""
    @Published public var webSources: [WebSearchResultItem] = []
    @Published public var toolEvents: [AgentToolEvent] = []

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
    @Published public private(set) var webAccessOverrides: [String: Bool] = [:]
    @Published public private(set) var webSourcesByMessageId: [String: [WebSearchResultItem]] = [:]
    @Published public var activeMode: ConversationMode = .chat
    @Published public private(set) var toolEventsByMessageId: [String: [AgentToolEvent]] = [:]
    @Published public private(set) var pendingApprovalsByConversationId: [String: PendingCommandApproval] = [:]
    @Published public private(set) var workspaceGitStatusByConversationId: [String: GitWorkspaceStatus] = [:]
    @Published public private(set) var checkpointsRevision: Int = 0

    public let store: ChatStore
    public private(set) var client: OllamaClient
    public let attachmentProcessor: AttachmentProcessor
    public let settingsStore: OllamaSettingsStore
    public let checkpointStore: CheckpointStore

    public var approvalHandlerOverride: (@Sendable (PendingCommandApproval) async -> CommandApprovalResolution)?
    public var onCommandHandleCreated: (@Sendable (String, String, RunningCommandHandle) -> Void)?
    public var onCommandOutputSnapshot: (@Sendable (String, String, String) -> Void)?

    private var generationTasks: [String: Task<Void, Never>] = [:]
    private var generationRunIds: [String: UUID] = [:]
    private var draftsByConversationId: [String: String] = [:]
    private var stagedAttachmentsByConversationId: [String: [PreparedAttachment]] = [:]
    private var replyTargetsByConversationId: [String: ReplyTarget] = [:]
    private var pendingApprovalContinuations: [String: CheckedContinuation<CommandApprovalResolution, Never>] = [:]
    private var sessionAllowedExactByConversationId: [String: Set<String>] = [:]
    private var sessionAllowedPrefixesByConversationId: [String: Set<String>] = [:]
    private var pullTask: Task<Void, Never>?

    public init(
        store: ChatStore,
        client: OllamaClient = OllamaClient(),
        attachmentProcessor: AttachmentProcessor = AttachmentProcessor(),
        settingsStore: OllamaSettingsStore? = nil,
        checkpointStore: CheckpointStore? = nil
    ) {
        self.store = store
        self.client = client
        self.attachmentProcessor = attachmentProcessor
        self.settingsStore = settingsStore ?? OllamaSettingsStore()
        self.checkpointStore = checkpointStore ?? CheckpointStore(store: store)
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
            if let updated = try? store.listConversations() {
                conversations = updated
            }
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

        let task: Task<Void, Never> = Task { [weak self] in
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

    public func switchMode(_ mode: ConversationMode) {
        guard activeMode != mode else { return }
        activeMode = mode
        if let selId = selectedConversationId,
           let sel = conversations.first(where: { $0.id == selId }),
           sel.mode != mode {
            selectedConversationId = nil
            messages = []
            attachmentsByMessageId = [:]
        }
    }

    public func conversations(for mode: ConversationMode) -> [ConversationRecord] {
        conversations.filter { $0.mode == mode }
    }

    public func setWorkspacePath(_ path: String, for conversationId: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try store.updateConversationWorkspace(id: conversationId, workspacePath: trimmed)
            conversations = try store.listConversations()
            if !trimmed.isEmpty {
                refreshWorkspaceGitStatus(for: conversationId)
            } else {
                workspaceGitStatusByConversationId.removeValue(forKey: conversationId)
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func setApprovalMode(_ mode: CommandApprovalMode, for conversationId: String) {
        do {
            try store.updateConversationWorkspace(id: conversationId, approvalMode: mode, updatedAt: 0)
            conversations = try store.listConversations()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func refreshWorkspaceGitStatus(for conversationId: String) {
        guard let conv = conversations.first(where: { $0.id == conversationId }),
              !conv.workspacePath.isEmpty else {
            workspaceGitStatusByConversationId.removeValue(forKey: conversationId)
            return
        }
        let wsURL = URL(fileURLWithPath: conv.workspacePath)
        Task { [weak self] in
            let status = await GitStatusReader.readStatus(workspaceURL: wsURL)
            self?.workspaceGitStatusByConversationId[conversationId] = status
        }
    }

    public func resolvePendingApproval(conversationId: String, resolution: CommandApprovalResolution) {
        pendingApprovalsByConversationId.removeValue(forKey: conversationId)
        if let cont = pendingApprovalContinuations.removeValue(forKey: conversationId) {
            cont.resume(returning: resolution)
        }
    }

    public func revertCheckpoint(checkpointId: String, conversationId: String) throws {
        guard let conv = conversations.first(where: { $0.id == conversationId }),
              !conv.workspacePath.isEmpty else {
            throw WorkspaceJailError.invalidWorkspaceRoot("No workspace assigned.")
        }
        let cps = try store.listCheckpoints(conversationId: conversationId)
        guard let target = cps.first(where: { $0.id == checkpointId }) else {
            throw CheckpointError.backupMissing(checkpointId)
        }
        let jail = try WorkspaceJail(rootPath: conv.workspacePath)
        try checkpointStore.revert(checkpoint: target, jail: jail)
        checkpointsRevision &+= 1
        refreshWorkspaceGitStatus(for: conversationId)
    }

    @discardableResult
    public func revertTurnCheckpoints(conversationId: String, messageId: String) throws -> [String] {
        guard let conv = conversations.first(where: { $0.id == conversationId }),
              !conv.workspacePath.isEmpty else {
            throw WorkspaceJailError.invalidWorkspaceRoot("No workspace assigned.")
        }
        let jail = try WorkspaceJail(rootPath: conv.workspacePath)
        let reverted = try checkpointStore.revertTurn(conversationId: conversationId, messageId: messageId, jail: jail)
        checkpointsRevision &+= 1
        refreshWorkspaceGitStatus(for: conversationId)
        return reverted
    }

    public func selectConversation(id: String) {
        selectedConversationId = id
        if let conv = conversations.first(where: { $0.id == id }) {
            activeMode = conv.mode
            if !conv.modelName.isEmpty, models.contains(where: { $0.name == conv.modelName }) {
                selectedModelName = conv.modelName
            }
            if conv.mode == .code && !conv.workspacePath.isEmpty {
                refreshWorkspaceGitStatus(for: id)
            }
        }
        loadMessagesAndAttachments(for: id)
    }

    @discardableResult
    public func createNewConversation(
        modelName: String? = nil,
        mode: ConversationMode? = nil,
        workspacePath: String = "",
        approvalMode: CommandApprovalMode? = nil
    ) -> ConversationRecord {
        let chosenModel = modelName ?? defaultModelForNewConversation()
        let chosenMode = mode ?? activeMode
        let chosenApproval = approvalMode ?? settingsStore.agent.defaultApprovalMode
        let now = Self.nowMs()
        let conv = ConversationRecord(
            title: chosenMode == .code ? "New Coding Session" : "New Chat",
            modelName: chosenModel,
            lastPreview: "",
            mode: chosenMode,
            workspacePath: workspacePath,
            approvalMode: chosenApproval,
            pinned: false,
            createdAt: now,
            updatedAt: now
        )
        do {
            try store.upsertConversation(conv)
            conversations = try store.listConversations()
            activeMode = chosenMode
            selectedConversationId = conv.id
            if !chosenModel.isEmpty {
                selectedModelName = chosenModel
            }
            messages = []
            attachmentsByMessageId = [:]
            if chosenMode == .code && !workspacePath.isEmpty {
                refreshWorkspaceGitStatus(for: conv.id)
            }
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

    public func isWebAccessEnabled(for conversationId: String?) -> Bool {
        if let conversationId, let override = webAccessOverrides[conversationId] {
            return override
        }
        return settingsStore.generation.webAccessDefaultEnabled
    }

    public var isWebAccessEnabledForSelectedConversation: Bool {
        isWebAccessEnabled(for: selectedConversationId)
    }

    public func setWebAccessEnabled(_ enabled: Bool, for conversationId: String?) {
        guard let conversationId else {
            settingsStore.generation.webAccessDefaultEnabled = enabled
            return
        }
        webAccessOverrides[conversationId] = enabled
    }

    public func toggleWebAccessForSelectedConversation() {
        let next = !isWebAccessEnabledForSelectedConversation
        setWebAccessEnabled(next, for: selectedConversationId)
    }

    // MARK: - Per-Conversation Composer Drafts

    public func draftText(for conversationId: String?) -> String {
        guard let conversationId else { return "" }
        return draftsByConversationId[conversationId] ?? ""
    }

    public func setDraftText(_ text: String, for conversationId: String?) {
        guard let conversationId else { return }
        if text.isEmpty {
            draftsByConversationId.removeValue(forKey: conversationId)
        } else {
            draftsByConversationId[conversationId] = text
        }
    }

    public func stagedAttachments(for conversationId: String?) -> [PreparedAttachment] {
        guard let conversationId else { return [] }
        return stagedAttachmentsByConversationId[conversationId] ?? []
    }

    public func setStagedAttachments(_ attachments: [PreparedAttachment], for conversationId: String?) {
        guard let conversationId else { return }
        if attachments.isEmpty {
            stagedAttachmentsByConversationId.removeValue(forKey: conversationId)
        } else {
            stagedAttachmentsByConversationId[conversationId] = attachments
        }
    }

    public func replyTarget(for conversationId: String?) -> ReplyTarget? {
        guard let conversationId else { return nil }
        return replyTargetsByConversationId[conversationId]
    }

    public func setReplyTarget(_ target: ReplyTarget?, for conversationId: String?) {
        guard let conversationId else { return }
        if let target {
            replyTargetsByConversationId[conversationId] = target
        } else {
            replyTargetsByConversationId.removeValue(forKey: conversationId)
        }
    }

    public func deleteConversation(id: String) {
        if isGenerating(conversationId: id) {
            stopGenerating(conversationId: id)
        }
        resolvePendingApproval(conversationId: id, resolution: .deny)
        ActiveProcessRegistry.shared.stopCommands(for: id)
        checkpointStore.cleanupConversation(conversationId: id)
        streamingStates.removeValue(forKey: id)
        generationRunIds.removeValue(forKey: id)
        generatingConversationIds.remove(id)
        draftsByConversationId.removeValue(forKey: id)
        stagedAttachmentsByConversationId.removeValue(forKey: id)
        replyTargetsByConversationId.removeValue(forKey: id)
        webAccessOverrides.removeValue(forKey: id)
        sessionAllowedExactByConversationId.removeValue(forKey: id)
        sessionAllowedPrefixesByConversationId.removeValue(forKey: id)
        workspaceGitStatusByConversationId.removeValue(forKey: id)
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

    /// Exports the conversation as Markdown with embedded styled HTML chat bubbles preserving
    /// outgoing blue bubbles, incoming grey bubbles, quoted replies, and collapsible thinking blocks.
    public func exportConversationVisualMarkdown(id: String) -> String? {
        guard let docData = buildVisualExportComponents(conversationId: id) else { return nil }
        var lines: [String] = []
        lines.append("<!-- OllaMac Visual Markdown Export -->")
        lines.append("<div style=\"max-width: 760px; margin: 0 auto; font-family: -apple-system, BlinkMacSystemFont, 'SF Pro Text', sans-serif;\">")
        lines.append("")
        lines.append("# \(docData.title)")
        lines.append("")
        lines.append("<div style=\"color: #8E8E93; font-size: 13px; margin-bottom: 18px;\">\(Self.escapeHTML(docData.subtitle))</div>")
        lines.append("")

        for msg in docData.messages {
            let escapedModel = Self.escapeHTML(msg.modelName.isEmpty ? "Assistant" : msg.modelName)
            let isUser = (msg.role == "user")
            if isUser {
                lines.append("<div style=\"display: flex; justify-content: flex-end; margin: 10px 0;\">")
                lines.append("<div style=\"max-width: 78%; background: linear-gradient(180deg, #3597FF 0%, #007AFF 100%); color: #FFFFFF; padding: 10px 14px; border-radius: 18px 18px 4px 18px; box-shadow: 0 1px 2px rgba(0,0,0,0.08);\">")
                if !msg.replyQuote.isEmpty {
                    lines.append("<div style=\"border-left: 2.5px solid rgba(255,255,255,0.85); background: rgba(0,0,0,0.14); border-radius: 8px; padding: 5px 8px; margin-bottom: 6px; font-size: 12px;\">\(Self.escapeHTML(msg.replyQuote))</div>")
                }
                for att in msg.attachments {
                    lines.append("<div style=\"font-size: 12px; opacity: 0.9; margin-bottom: 4px;\">📎 \(Self.escapeHTML(att.filename))</div>")
                }
                if !msg.content.isEmpty {
                    lines.append("")
                    lines.append(msg.content)
                    lines.append("")
                }
                lines.append("</div>")
                lines.append("</div>")
                lines.append("")
            } else {
                lines.append("<div style=\"display: flex; justify-content: flex-start; margin: 10px 0;\">")
                lines.append("<div style=\"max-width: 82%; background: #E9E9EB; color: #1C1C1E; padding: 10px 14px; border-radius: 18px 18px 18px 4px; box-shadow: 0 1px 2px rgba(0,0,0,0.05);\">")
                lines.append("<div style=\"font-size: 11px; font-weight: 600; color: #636366; margin-bottom: 4px;\">\(escapedModel)</div>")
                if !msg.replyQuote.isEmpty {
                    lines.append("<div style=\"border-left: 2.5px solid #007AFF; background: rgba(0,0,0,0.06); border-radius: 8px; padding: 5px 8px; margin-bottom: 6px; font-size: 12px; color: #3A3A3C;\">\(Self.escapeHTML(msg.replyQuote))</div>")
                }
                if !msg.thinking.isEmpty {
                    let safeThinking = Self.closeUnbalancedCodeFences(in: msg.thinking)
                    lines.append("<details style=\"margin-bottom: 8px; background: rgba(0,0,0,0.045); border-radius: 8px; padding: 6px 10px;\">")
                    lines.append("<summary style=\"cursor: pointer; font-size: 12px; font-weight: 600; color: #636366;\">Thought Process</summary>")
                    lines.append("")
                    lines.append(safeThinking)
                    lines.append("")
                    lines.append("</details>")
                    lines.append("")
                }
                if !msg.content.isEmpty {
                    lines.append("")
                    lines.append(msg.content)
                    lines.append("")
                }
                lines.append("</div>")
                lines.append("</div>")
                lines.append("")
            }
        }

        lines.append("</div>")
        return lines.joined(separator: "\n")
    }

    public func exportConversationHTML(id: String) -> String? {
        guard let docData = buildVisualExportComponents(conversationId: id) else { return nil }
        var bodyRows = ""
        for msg in docData.messages {
            let isUser = (msg.role == "user")
            let bubbleClass = isUser ? "msg-row user" : "msg-row assistant"
            let modelBadge = isUser ? "" : "<div class=\"model-tag\">\(Self.escapeHTML(msg.modelName.isEmpty ? "Assistant" : msg.modelName))</div>"
            let quoteHTML = msg.replyQuote.isEmpty
                ? ""
                : "<div class=\"reply-quote\">\(Self.escapeHTML(msg.replyQuote))</div>"
            let attHTML = msg.attachments
                .map { "<div class=\"att-badge\">📎 \(Self.escapeHTML($0.filename))</div>" }
                .joined()
            let thinkHTML = msg.thinking.isEmpty
                ? ""
                : "<details class=\"thinking\"><summary>Thought Process</summary><pre class=\"think-body\">\(Self.escapeHTML(msg.thinking))</pre></details>"
            let contentHTML = msg.content.isEmpty
                ? ""
                : "<div class=\"content\">\(Self.escapeHTML(msg.content).replacingOccurrences(of: "\n", with: "<br>"))</div>"

            bodyRows += """
            <div class="\(bubbleClass)">
              <div class="bubble">
                \(modelBadge)\(quoteHTML)\(attHTML)\(thinkHTML)\(contentHTML)
              </div>
            </div>
            """
        }

        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(Self.escapeHTML(docData.title))</title>
        <style>
          :root { color-scheme: light dark; }
          body {
            margin: 0; padding: 28px 18px;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
            background: #FFFFFF; color: #1C1C1E;
          }
          @media (prefers-color-scheme: dark) {
            body { background: #1C1C1E; color: #F2F2F7; }
            .assistant .bubble { background: #3A3A3C; color: #F2F2F7; }
            .model-tag { color: #AEAEB2; }
            .thinking { background: rgba(255,255,255,0.06); }
          }
          .container { max-width: 780px; margin: 0 auto; }
          h1 { margin: 0 0 4px 0; font-size: 22px; }
          .subtitle { color: #8E8E93; font-size: 13px; margin-bottom: 22px; }
          .msg-row { display: flex; margin: 10px 0; }
          .msg-row.user { justify-content: flex-end; }
          .msg-row.assistant { justify-content: flex-start; }
          .bubble {
            max-width: 78%; padding: 10px 14px; font-size: 14px; line-height: 1.48;
            word-wrap: break-word;
          }
          .user .bubble {
            background: linear-gradient(180deg, #3597FF 0%, #007AFF 100%);
            color: #FFFFFF;
            border-radius: 18px 18px 4px 18px;
          }
          .assistant .bubble {
            background: #E9E9EB; color: #1C1C1E;
            border-radius: 18px 18px 18px 4px;
          }
          .model-tag { font-size: 11px; font-weight: 600; color: #636366; margin-bottom: 4px; }
          .reply-quote {
            border-left: 2.5px solid #007AFF; background: rgba(0,0,0,0.08);
            border-radius: 7px; padding: 5px 8px; margin-bottom: 6px; font-size: 12px;
          }
          .user .reply-quote { border-left-color: rgba(255,255,255,0.85); background: rgba(0,0,0,0.16); }
          .att-badge { font-size: 12px; opacity: 0.9; margin-bottom: 4px; }
          .thinking { background: rgba(0,0,0,0.05); border-radius: 8px; padding: 6px 10px; margin-bottom: 8px; }
          .thinking summary { cursor: pointer; font-size: 12px; font-weight: 600; color: #8E8E93; }
          .think-body { white-space: pre-wrap; font-family: inherit; font-size: 12px; margin: 6px 0 0 0; }
        </style>
        </head>
        <body>
          <div class="container">
            <h1>\(Self.escapeHTML(docData.title))</h1>
            <div class="subtitle">\(Self.escapeHTML(docData.subtitle))</div>
            \(bodyRows)
          </div>
        </body>
        </html>
        """
    }

    private struct VisualExportMessageItem {
        let role: String
        let modelName: String
        let content: String
        let thinking: String
        let replyQuote: String
        let attachments: [AttachmentRecord]
    }

    private func buildVisualExportComponents(conversationId id: String) -> (title: String, subtitle: String, messages: [VisualExportMessageItem])? {
        let conv = conversations.first(where: { $0.id == id })
            ?? (try? store.listConversations().first(where: { $0.id == id }))
        guard let conv,
              let exportedMessages = try? store.listMessages(conversationId: id) else {
            return nil
        }
        let allAttachments = (try? store.listAttachments(conversationId: id)) ?? []
        let byMsg = Dictionary(grouping: allAttachments, by: \.messageId)

        let createdDate = Date(timeIntervalSince1970: TimeInterval(conv.createdAt) / 1000.0)
        let dateStr = ISO8601DateFormatter().string(from: createdDate)
        let subtitle = conv.modelName.isEmpty
            ? "Exported \(dateStr)"
            : "Model: \(conv.modelName) · Created: \(dateStr)"

        let items = exportedMessages.map { msg in
            let parsed = Self.stripInlineThinkTags(from: msg.content)
            let resolvedThinking = msg.thinking.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? parsed.thinking
                : msg.thinking
            return VisualExportMessageItem(
                role: msg.role,
                modelName: msg.modelName,
                content: parsed.answer,
                thinking: resolvedThinking,
                replyQuote: msg.replyQuote,
                attachments: byMsg[msg.id] ?? []
            )
        }
        return (conv.title, subtitle, items)
    }

    public static func stripInlineThinkTags(from raw: String) -> (thinking: String, answer: String) {
        guard raw.contains("<think>") else {
            return ("", raw)
        }
        var extractedThoughts: [String] = []
        var answerParts = ""
        var cursor = raw.startIndex

        while cursor < raw.endIndex {
            guard let openRange = raw.range(of: "<think>", range: cursor..<raw.endIndex) else {
                answerParts.append(contentsOf: raw[cursor..<raw.endIndex])
                break
            }
            answerParts.append(contentsOf: raw[cursor..<openRange.lowerBound])
            let afterOpen = openRange.upperBound
            if let closeRange = raw.range(of: "</think>", range: afterOpen..<raw.endIndex) {
                let thought = raw[afterOpen..<closeRange.lowerBound]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !thought.isEmpty {
                    extractedThoughts.append(thought)
                }
                cursor = closeRange.upperBound
            } else {
                let thought = raw[afterOpen..<raw.endIndex]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !thought.isEmpty {
                    extractedThoughts.append(thought)
                }
                break
            }
        }

        return (
            extractedThoughts.joined(separator: "\n\n"),
            answerParts.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private static func closeUnbalancedCodeFences(in text: String) -> String {
        var fenceCount = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                fenceCount += 1
            }
        }
        if fenceCount % 2 == 1 {
            return text + "\n```"
        }
        return text
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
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

        let webEnabled = isWebAccessEnabled(for: convId)
        let activeCap = models.first(where: { $0.name == activeModel })?.capabilities ?? activeCapabilities

        let sessionState = StreamingSessionState()
        sessionState.isWaitingForFirstToken = true
        sessionState.messageId = assistantMessage.id
        sessionState.activeModelName = activeModel
        sessionState.phase = (webEnabled && !activeCap.supportsTools && OllamaWebSearch.shouldSearchForNonToolModel(for: trimmed))
            ? .searchingWeb
            : (runningModels.contains(where: { $0.name == activeModel }) ? .generating : .loadingModel)
        sessionState.blocks = []
        sessionState.thinking = ""
        sessionState.webSources = []

        let runId = UUID()
        streamingStates[convId] = sessionState
        generationRunIds[convId] = runId
        generatingConversationIds.insert(convId)
        lastError = nil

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
            if generationRunIds[convId] == runId {
                streamingStates.removeValue(forKey: convId)
                generationRunIds.removeValue(forKey: convId)
                generatingConversationIds.remove(convId)
            }
            lastError = error.localizedDescription
            return
        }

        let convMessages = (try? store.listMessages(conversationId: convId)) ?? []
        await runGenerationTask(
            convId: convId,
            convTitle: conversations.first(where: { $0.id == convId })?.title ?? "Chat",
            activeModel: activeModel,
            priorMessages: convMessages.dropLast(),
            currentMessageId: userMessage.id,
            currentAttachments: attachments,
            webQueryText: webEnabled ? trimmed : nil,
            assistantMessage: assistantMessage,
            sessionState: sessionState,
            runId: runId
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

        let webEnabled = isWebAccessEnabled(for: convId)
        let activeCap = models.first(where: { $0.name == activeModel })?.capabilities ?? activeCapabilities
        let lastUserText = messages
            .filter { $0.sequence < target.sequence && $0.role == "user" }
            .last?.content

        let assistantMessage = MessageRecord(
            conversationId: convId,
            role: "assistant",
            content: "",
            thinking: "",
            modelName: activeModel,
            createdAt: Self.nowMs(),
            sequence: target.sequence
        )

        let sessionState = StreamingSessionState()
        sessionState.isWaitingForFirstToken = true
        sessionState.messageId = assistantMessage.id
        sessionState.activeModelName = activeModel
        sessionState.phase = (webEnabled && !activeCap.supportsTools && OllamaWebSearch.shouldSearchForNonToolModel(for: lastUserText ?? ""))
            ? .searchingWeb
            : (runningModels.contains(where: { $0.name == activeModel }) ? .generating : .loadingModel)
        sessionState.blocks = []
        sessionState.thinking = ""
        sessionState.webSources = []

        let runId = UUID()
        streamingStates[convId] = sessionState
        generationRunIds[convId] = runId
        generatingConversationIds.insert(convId)
        lastError = nil

        let toDelete = messages.filter { $0.sequence >= target.sequence }
        do {
            for msg in toDelete {
                try store.deleteMessage(id: msg.id)
            }
            try store.insertMessage(assistantMessage)
            if selectedConversationId == convId {
                loadMessagesAndAttachments(for: convId)
            }
            conversations = try store.listConversations()
        } catch {
            if generationRunIds[convId] == runId {
                streamingStates.removeValue(forKey: convId)
                generationRunIds.removeValue(forKey: convId)
                generatingConversationIds.remove(convId)
            }
            lastError = error.localizedDescription
            return
        }

        let convMessages = (try? store.listMessages(conversationId: convId)) ?? []
        await runGenerationTask(
            convId: convId,
            convTitle: conversations.first(where: { $0.id == convId })?.title ?? "Chat",
            activeModel: activeModel,
            priorMessages: convMessages.dropLast(),
            currentMessageId: "",
            currentAttachments: [],
            webQueryText: webEnabled ? lastUserText : nil,
            assistantMessage: assistantMessage,
            sessionState: sessionState,
            runId: runId
        )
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

    private func runGenerationTask(
        convId: String,
        convTitle: String,
        activeModel: String,
        priorMessages: ArraySlice<MessageRecord>,
        currentMessageId: String,
        currentAttachments: [PreparedAttachment],
        webQueryText: String?,
        assistantMessage: MessageRecord,
        sessionState: StreamingSessionState,
        runId: UUID
    ) async {
        let genSettings = settingsStore.generation
        let trimmedSystem = genSettings.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCaps = models.first(where: { $0.name == activeModel })?.capabilities ?? activeCapabilities
        let modelSupportsThinking = resolvedCaps.supportsThinking
        let modelSupportsTools = resolvedCaps.supportsTools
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
        let rawKeepAlive = genSettings.keepAlive.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackServerKeepAlive = settingsStore.server.defaultKeepAlive.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKeepAlive = rawKeepAlive.isEmpty ? fallbackServerKeepAlive : rawKeepAlive
        let recentUsers = priorMessages
            .dropLast()
            .filter { $0.role == "user" }
            .suffix(2)
            .map(\.content)

        let capturedCmdHandleCB = self.onCommandHandleCreated
        let capturedCmdOutputCB = self.onCommandOutputSnapshot
        let capturedApprovalOverride = self.approvalHandlerOverride

        let task: Task<Void, Never> = Task { [weak self] in
            guard let strongSelf = self else { return }

            var historyPayload = await strongSelf.buildChatHistory(
                for: priorMessages,
                conversationId: convId,
                currentMessageId: currentMessageId,
                currentAttachments: currentAttachments
            )

            // Keep at most ONE unified system message strictly at index 0 so templates
            // never mistake trailing instructions or web context for a user prompt.
            let convRecord = strongSelf.conversations.first(where: { $0.id == convId })
                ?? (try? strongSelf.store.listConversations().first(where: { $0.id == convId }))
            let isCodeMode = (convRecord?.mode == .code && !(convRecord?.workspacePath.isEmpty ?? true))
            var workspaceJail: WorkspaceJail?
            var workspaceBranch: String?
            if isCodeMode, let wsPath = convRecord?.workspacePath {
                do {
                    workspaceJail = try WorkspaceJail(rootPath: wsPath)
                    let gitStatus = await GitStatusReader.readStatus(workspaceURL: URL(fileURLWithPath: wsPath))
                    strongSelf.workspaceGitStatusByConversationId[convId] = gitStatus
                    workspaceBranch = gitStatus.isRepository ? gitStatus.branch : nil
                } catch {
                    strongSelf.lastError = error.localizedDescription
                }
            }
            let effectiveApprovalMode = convRecord?.approvalMode ?? strongSelf.settingsStore.agent.defaultApprovalMode
            let agentSettings = strongSelf.settingsStore.agent

            var executedSources: [WebSearchResultItem] = []
            var seenSourceURLs = Set<String>()
            var fallbackWebPromptBlock: String?

            if !Task.isCancelled, let webQueryText, !modelSupportsTools,
               OllamaWebSearch.shouldSearchForNonToolModel(for: webQueryText) {
                sessionState.phase = .searchingWeb
                if let webContext = await OllamaWebSearch.gatherContext(
                    for: webQueryText,
                    recentUserMessages: Array(recentUsers)
                ), !Task.isCancelled, !webContext.sources.isEmpty {
                    for src in webContext.sources {
                        seenSourceURLs.insert(src.url.lowercased())
                    }
                    executedSources = webContext.sources
                    sessionState.webSources = webContext.sources
                    strongSelf.webSourcesByMessageId[assistantMessage.id] = webContext.sources
                    fallbackWebPromptBlock = webContext.promptBlock
                }
            }

            let wsSystemInfo: (rootPath: String, shellPath: String, approvalMode: CommandApprovalMode, gitBranch: String?)? =
                workspaceJail.map { ($0.rootPath, agentSettings.resolvedShellPath, effectiveApprovalMode, workspaceBranch) }

            if let unifiedSystem = AgentLoop.buildUnifiedSystemMessage(
                userSystemPrompt: trimmedSystem,
                workspaceContext: wsSystemInfo,
                webAccessEnabled: webQueryText != nil,
                modelSupportsTools: modelSupportsTools,
                fallbackWebPromptBlock: fallbackWebPromptBlock
            ) {
                historyPayload.insert(OllamaChatMessage(role: "system", content: unifiedSystem), at: 0)
            }

            if !Task.isCancelled {
                let isAlreadyLoaded = strongSelf.runningModels.contains(where: { $0.name == activeModel })
                sessionState.phase = isAlreadyLoaded ? .generating : .loadingModel
            }

            let toolsPayload: [[String: Any]]
            if modelSupportsTools {
                if workspaceJail != nil {
                    toolsPayload = WorkspaceTools.ollamaToolDefinitions(includeWeb: webQueryText != nil)
                } else if webQueryText != nil {
                    toolsPayload = OllamaWebSearch.ollamaToolDefinitions
                } else {
                    toolsPayload = []
                }
            } else {
                toolsPayload = []
            }

            let mdParser = IncrementalMarkdownParser()
            var accumulatedContent = ""
            var accumulatedThinking = ""
            var lastPublishTime = DispatchTime.now().uptimeNanoseconds
            var lastPersistTime = lastPublishTime
            var didPublishFirstToken = false
            let publishThrottleNs: UInt64 = 16_000_000 // ~60 Hz smooth real-time rich formatting
            let persistCheckpointNs: UInt64 = 750_000_000

            var conversationMessages = historyPayload
            var trackedEvents: [AgentToolEvent] = []
            var failureGuard = RepeatedFailureGuard(threshold: 3)
            let maxToolRounds: Int
            if toolsPayload.isEmpty {
                maxToolRounds = 1
            } else if workspaceJail != nil {
                maxToolRounds = agentSettings.effectiveMaxToolSteps
            } else {
                maxToolRounds = 3
            }

            let upsertEvent: @Sendable (AgentToolEvent) async -> Void = { ev in
                await MainActor.run {
                    if let idx = trackedEvents.firstIndex(where: { $0.id == ev.id }) {
                        trackedEvents[idx] = ev
                    } else {
                        trackedEvents.append(ev)
                    }
                    sessionState.toolEvents = trackedEvents
                    strongSelf.toolEventsByMessageId[assistantMessage.id] = trackedEvents
                    switch ev.status {
                    case .awaitingApproval:
                        sessionState.phase = .awaitingApproval(ev.title)
                    case .running:
                        if ev.kind == .webSearch || ev.kind == .fetchWebpage {
                            sessionState.phase = .searchingWeb
                        } else {
                            sessionState.phase = .runningTool(ev.title)
                        }
                    default:
                        if ev.status == .completed && (ev.kind == .writeFile || ev.kind == .editFile) {
                            strongSelf.checkpointsRevision &+= 1
                            strongSelf.refreshWorkspaceGitStatus(for: convId)
                        }
                    }
                }
            }

            var workspaceContext: WorkspaceToolContext?
            if let workspaceJail {
                workspaceContext = WorkspaceToolContext(
                    conversationId: convId,
                    messageId: assistantMessage.id,
                    jail: workspaceJail,
                    checkpointStore: strongSelf.checkpointStore,
                    approvalMode: effectiveApprovalMode,
                    agentSettings: agentSettings,
                    onRequestApproval: { req in
                        if let capturedApprovalOverride {
                            return await capturedApprovalOverride(req)
                        }
                        await MainActor.run {
                            strongSelf.pendingApprovalsByConversationId[convId] = req
                            sessionState.phase = .awaitingApproval(req.command)
                        }
                        return await withCheckedContinuation { (cont: CheckedContinuation<CommandApprovalResolution, Never>) in
                            Task { @MainActor in
                                if Task.isCancelled {
                                    strongSelf.pendingApprovalsByConversationId.removeValue(forKey: convId)
                                    cont.resume(returning: .deny)
                                    return
                                }
                                strongSelf.pendingApprovalContinuations[convId] = cont
                            }
                        }
                    },
                    onSessionAllowExact: { cmd in
                        await MainActor.run {
                            _ = strongSelf.sessionAllowedExactByConversationId[convId, default: []].insert(cmd)
                        }
                    },
                    onSessionAllowPrefix: { prefix in
                        await MainActor.run {
                            _ = strongSelf.sessionAllowedPrefixesByConversationId[convId, default: []].insert(prefix)
                        }
                    },
                    onReadSessionAllows: {
                        await MainActor.run {
                            (
                                exact: strongSelf.sessionAllowedExactByConversationId[convId] ?? [],
                                prefixes: strongSelf.sessionAllowedPrefixesByConversationId[convId] ?? []
                            )
                        }
                    },
                    onEventUpdate: upsertEvent,
                    onCommandHandle: { eventId, handle in
                        capturedCmdHandleCB?(convId, eventId, handle)
                    },
                    onCommandOutput: { eventId, snapshot in
                        capturedCmdOutputCB?(convId, eventId, snapshot)
                    }
                )
            }

            if !Task.isCancelled {
                do {
                    var hitCircuitBreaker = false
                    for round in 0..<maxToolRounds {
                        if Task.isCancelled || hitCircuitBreaker { break }
                        var pendingToolCalls: [OllamaToolCall] = []
                        var roundContent = ""

                        for try await event in strongSelf.client.streamChat(
                            model: activeModel,
                            messages: conversationMessages,
                            think: thinkParam,
                            options: chatOptions,
                            keepAlive: effectiveKeepAlive.isEmpty ? nil : effectiveKeepAlive,
                            tools: toolsPayload
                        ) {
                            if Task.isCancelled { break }
                            switch event {
                            case .toolCalls(let calls):
                                for call in calls {
                                    if !pendingToolCalls.contains(call) {
                                        pendingToolCalls.append(call)
                                    }
                                }
                            case .chatDelta(let contentDelta, let thinkingDelta, let done, _, _, _):
                                var receivedDelta = false
                                if !thinkingDelta.isEmpty {
                                    sessionState.isWaitingForFirstToken = false
                                    sessionState.phase = .generating
                                    accumulatedThinking.append(thinkingDelta)
                                    mdParser.appendThinking(thinkingDelta)
                                    receivedDelta = true
                                }
                                if !contentDelta.isEmpty {
                                    sessionState.isWaitingForFirstToken = false
                                    sessionState.phase = .generating
                                    accumulatedContent.append(contentDelta)
                                    roundContent.append(contentDelta)
                                    mdParser.append(contentDelta)
                                    receivedDelta = true
                                }

                                let nowNs = DispatchTime.now().uptimeNanoseconds
                                if done || (!didPublishFirstToken && receivedDelta) || (nowNs - lastPublishTime >= publishThrottleNs) {
                                    sessionState.thinking = accumulatedThinking
                                    sessionState.blocks = mdParser.blocks
                                    if receivedDelta {
                                        didPublishFirstToken = true
                                    }
                                    lastPublishTime = nowNs
                                }

                                if !done && (nowNs - lastPersistTime >= persistCheckpointNs) {
                                    try? strongSelf.store.updateMessageContent(
                                        id: assistantMessage.id,
                                        content: accumulatedContent,
                                        thinking: accumulatedThinking,
                                        updatedAt: Self.nowMs()
                                    )
                                    lastPersistTime = nowNs
                                }
                            default:
                                break
                            }
                        }

                        if Task.isCancelled || pendingToolCalls.isEmpty || round + 1 >= maxToolRounds {
                            break
                        }

                        sessionState.isWaitingForFirstToken = false
                        conversationMessages.append(
                            OllamaChatMessage(
                                role: "assistant",
                                content: roundContent,
                                toolCalls: pendingToolCalls
                            )
                        )

                        for call in pendingToolCalls {
                            if Task.isCancelled { break }
                            let toolResultText: String
                            let didFail: Bool
                            let newSources: [WebSearchResultItem]

                            if let wsCtx = workspaceContext {
                                let res = await WorkspaceTools.execute(call: call, context: wsCtx)
                                toolResultText = res.toolOutput
                                didFail = res.failed
                                newSources = res.webSources
                            } else {
                                sessionState.phase = .searchingWeb
                                let (out, sources) = await OllamaWebSearch.executeToolCall(call)
                                toolResultText = out
                                didFail = false
                                newSources = sources
                            }

                            if Task.isCancelled { break }

                            for src in newSources {
                                let key = src.url.lowercased()
                                if seenSourceURLs.contains(key) { continue }
                                seenSourceURLs.insert(key)
                                executedSources.append(src)
                            }
                            conversationMessages.append(
                                OllamaChatMessage(role: "tool", content: toolResultText, toolName: call.name)
                            )

                            if failureGuard.record(toolName: call.name, argumentsJSON: call.argumentsJSON, failed: didFail) {
                                let notice = "\n\n*Stopped automatic tool loop after 3 identical failing calls to `\(call.name)`.*"
                                accumulatedContent.append(notice)
                                mdParser.append(notice)
                                sessionState.blocks = mdParser.blocks
                                hitCircuitBreaker = true
                                break
                            }
                        }

                        if !executedSources.isEmpty {
                            let cappedSources = Array(executedSources.prefix(6))
                            executedSources = cappedSources
                            sessionState.webSources = cappedSources
                            strongSelf.webSourcesByMessageId[assistantMessage.id] = cappedSources
                        }
                        if !Task.isCancelled {
                            sessionState.phase = .generating
                        }
                    }
                } catch {
                    if !Task.isCancelled {
                        if strongSelf.selectedConversationId == convId {
                            strongSelf.lastError = error.localizedDescription
                        } else {
                            strongSelf.lastError = "[\(convTitle)] \(error.localizedDescription)"
                        }
                    }
                }
            }

            if !trackedEvents.isEmpty {
                let encodedEvents = AgentLoop.encodeToolEvents(trackedEvents)
                if !encodedEvents.isEmpty {
                    try? strongSelf.store.updateMessageToolState(id: assistantMessage.id, toolEventsJSON: encodedEvents)
                }
            }
            if workspaceJail != nil {
                strongSelf.refreshWorkspaceGitStatus(for: convId)
            }

            if executedSources.isEmpty {
                sessionState.webSources = []
                strongSelf.webSourcesByMessageId.removeValue(forKey: assistantMessage.id)
            } else if let encoded = try? JSONEncoder().encode(executedSources),
                      let jsonStr = String(data: encoded, encoding: .utf8) {
                try? strongSelf.store.updateMessageWebSources(id: assistantMessage.id, webSourcesJSON: jsonStr)
            }

            mdParser.finish()
            let finalBlocks = mdParser.blocks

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

            strongSelf.finalizeGeneration(
                convId: convId,
                runId: runId,
                assistantMessageId: assistantMessage.id,
                sessionState: sessionState,
                finalBlocks: finalBlocks,
                accumulatedContent: accumulatedContent,
                persistedThinking: persistedThinking,
                hasToolEvents: !trackedEvents.isEmpty
            )
            await strongSelf.refreshRunningModels()
        }

        generationTasks[convId] = task
        await task.value
    }

    private func finalizeGeneration(
        convId: String,
        runId: UUID,
        assistantMessageId: String,
        sessionState: StreamingSessionState,
        finalBlocks: [MarkdownBlock],
        accumulatedContent: String,
        persistedThinking: String,
        hasToolEvents: Bool
    ) {
        sessionState.blocks = finalBlocks
        sessionState.thinking = persistedThinking
        sessionState.isWaitingForFirstToken = false
        sessionState.messageId = nil

        if accumulatedContent.isEmpty && persistedThinking.isEmpty && !hasToolEvents && Task.isCancelled {
            try? store.deleteMessage(id: assistantMessageId)
        } else {
            try? store.updateMessageContent(
                id: assistantMessageId,
                content: accumulatedContent,
                thinking: persistedThinking,
                updatedAt: Self.nowMs()
            )
        }

        if generationRunIds[convId] == runId {
            generationTasks.removeValue(forKey: convId)
            generationRunIds.removeValue(forKey: convId)
            streamingStates.removeValue(forKey: convId)
            generatingConversationIds.remove(convId)
        }

        if selectedConversationId == convId {
            loadMessagesAndAttachments(for: convId)
        }
        if let updatedConvs = try? store.listConversations() {
            conversations = updatedConvs
        }
    }

    public func stopGenerating(conversationId: String? = nil) {
        guard let targetId = conversationId ?? selectedConversationId else { return }
        generationTasks[targetId]?.cancel()
        generationTasks.removeValue(forKey: targetId)
        resolvePendingApproval(conversationId: targetId, resolution: .deny)
        ActiveProcessRegistry.shared.stopCommands(for: targetId)
    }

    public func stopAllGenerations() {
        let approvalIds = Array(pendingApprovalContinuations.keys)
        for id in approvalIds {
            resolvePendingApproval(conversationId: id, resolution: .deny)
        }
        for task in generationTasks.values {
            task.cancel()
        }
        generationTasks.removeAll()
        ActiveProcessRegistry.shared.stopAll()
    }

    // MARK: - Private Helpers

    private func loadMessagesAndAttachments(for conversationId: String) {
        do {
            let loaded = try store.listMessages(conversationId: conversationId)
            self.messages = loaded
            let decoder = JSONDecoder()
            for msg in loaded {
                if !msg.webSourcesJSON.isEmpty,
                   let data = msg.webSourcesJSON.data(using: .utf8),
                   let decoded = try? decoder.decode([WebSearchResultItem].self, from: data),
                   !decoded.isEmpty {
                    self.webSourcesByMessageId[msg.id] = decoded
                } else if streamingStates[conversationId]?.messageId != msg.id {
                    self.webSourcesByMessageId.removeValue(forKey: msg.id)
                }

                if !msg.toolEventsJSON.isEmpty {
                    let decodedEvents = AgentLoop.decodeToolEvents(msg.toolEventsJSON)
                    if !decodedEvents.isEmpty {
                        self.toolEventsByMessageId[msg.id] = decodedEvents
                    }
                } else if streamingStates[conversationId]?.messageId != msg.id {
                    self.toolEventsByMessageId.removeValue(forKey: msg.id)
                }
            }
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
            var historyContent = formattedText
            if msg.role == "assistant", !msg.toolEventsJSON.isEmpty {
                let events = AgentLoop.decodeToolEvents(msg.toolEventsJSON)
                let summary = AgentLoop.formatToolEventsSummaryForHistory(events)
                if !summary.isEmpty {
                    historyContent = historyContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? summary
                        : summary + "\n\n" + historyContent
                }
            }
            if msg.role == "assistant",
               historyContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               attachedRecords.isEmpty {
                continue
            }
            if attachedRecords.isEmpty {
                result.append(OllamaChatMessage(role: msg.role, content: historyContent))
                continue
            }

            var textParts: [String] = []
            if !historyContent.isEmpty {
                textParts.append(historyContent)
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
