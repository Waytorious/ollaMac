import COllamaStore
import Foundation

public enum ConversationMode: String, Codable, CaseIterable, Sendable {
    case chat
    case code
}

public enum CommandApprovalMode: String, Codable, CaseIterable, Sendable {
    case ask
    case safe
    case auto

    public var displayName: String {
        switch self {
        case .ask: return "Ask"
        case .safe: return "Safe"
        case .auto: return "Full Auto"
        }
    }
}

public struct ConversationRecord: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var modelName: String
    public var lastPreview: String
    public var mode: ConversationMode
    public var workspacePath: String
    public var approvalMode: CommandApprovalMode
    public var pinned: Bool
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: String = UUID().uuidString,
        title: String,
        modelName: String,
        lastPreview: String = "",
        mode: ConversationMode = .chat,
        workspacePath: String = "",
        approvalMode: CommandApprovalMode = .safe,
        pinned: Bool = false,
        createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        updatedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.id = id
        self.title = title
        self.modelName = modelName
        self.lastPreview = lastPreview
        self.mode = mode
        self.workspacePath = workspacePath
        self.approvalMode = approvalMode
        self.pinned = pinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct MessageRecord: Identifiable, Equatable, Sendable {
    public var id: String
    public var conversationId: String
    public var role: String
    public var content: String
    public var thinking: String
    public var modelName: String
    public var replyToMessageId: String
    public var replyQuote: String
    public var webSourcesJSON: String
    public var toolCallsJSON: String
    public var toolName: String
    public var toolEventsJSON: String
    public var createdAt: Int64
    public var sequence: Int64

    public init(
        id: String = UUID().uuidString,
        conversationId: String,
        role: String,
        content: String,
        thinking: String = "",
        modelName: String = "",
        replyToMessageId: String = "",
        replyQuote: String = "",
        webSourcesJSON: String = "",
        toolCallsJSON: String = "",
        toolName: String = "",
        toolEventsJSON: String = "",
        createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        sequence: Int64
    ) {
        self.id = id
        self.conversationId = conversationId
        self.role = role
        self.content = content
        self.thinking = thinking
        self.modelName = modelName
        self.replyToMessageId = replyToMessageId
        self.replyQuote = replyQuote
        self.webSourcesJSON = webSourcesJSON
        self.toolCallsJSON = toolCallsJSON
        self.toolName = toolName
        self.toolEventsJSON = toolEventsJSON
        self.createdAt = createdAt
        self.sequence = sequence
    }
}

public struct FileCheckpointRecord: Identifiable, Equatable, Sendable {
    public var id: String
    public var conversationId: String
    public var messageId: String
    public var relPath: String
    public var backupPath: String
    public var existed: Bool
    public var originalSize: Int64
    public var createdAt: Int64

    public init(
        id: String = UUID().uuidString,
        conversationId: String,
        messageId: String,
        relPath: String,
        backupPath: String = "",
        existed: Bool,
        originalSize: Int64 = 0,
        createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.id = id
        self.conversationId = conversationId
        self.messageId = messageId
        self.relPath = relPath
        self.backupPath = backupPath
        self.existed = existed
        self.originalSize = originalSize
        self.createdAt = createdAt
    }
}

public struct AttachmentRecord: Identifiable, Equatable, Sendable {
    public var id: String
    public var messageId: String
    public var kind: String
    public var filename: String
    public var mimeType: String
    public var storagePath: String
    public var extractedText: String
    public var byteSize: Int64
    public var width: Int
    public var height: Int
    public var durationMs: Int64

    public init(
        id: String = UUID().uuidString,
        messageId: String,
        kind: String,
        filename: String,
        mimeType: String,
        storagePath: String,
        extractedText: String = "",
        byteSize: Int64 = 0,
        width: Int = 0,
        height: Int = 0,
        durationMs: Int64 = 0
    ) {
        self.id = id
        self.messageId = messageId
        self.kind = kind
        self.filename = filename
        self.mimeType = mimeType
        self.storagePath = storagePath
        self.extractedText = extractedText
        self.byteSize = byteSize
        self.width = width
        self.height = height
        self.durationMs = durationMs
    }
}

public struct SearchHitRecord: Identifiable, Equatable, Sendable {
    public var id: String { "\(conversationId):\(messageId)" }
    public let conversationId: String
    public let messageId: String
    public let conversationTitle: String
    public let snippet: String
    public let updatedAt: Int64
}

public struct ModelCapabilityRecord: Equatable, Sendable {
    public var modelName: String
    public var digest: String
    public var supportsVision: Bool
    public var supportsThinking: Bool
    public var supportsTools: Bool
    public var isEmbeddingOnly: Bool
    public var contextLength: Int64
    public var parameterSize: String
    public var quantization: String
    public var updatedAt: Int64

    public init(
        modelName: String,
        digest: String,
        supportsVision: Bool = false,
        supportsThinking: Bool = false,
        supportsTools: Bool = false,
        isEmbeddingOnly: Bool = false,
        contextLength: Int64 = 0,
        parameterSize: String = "",
        quantization: String = "",
        updatedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.modelName = modelName
        self.digest = digest
        self.supportsVision = supportsVision
        self.supportsThinking = supportsThinking
        self.supportsTools = supportsTools
        self.isEmbeddingOnly = isEmbeddingOnly
        self.contextLength = contextLength
        self.parameterSize = parameterSize
        self.quantization = quantization
        self.updatedAt = updatedAt
    }
}

public enum ChatStoreError: Error, LocalizedError, Equatable {
    case openFailed(String)
    case operationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let message), .operationFailed(let message):
            return message
        }
    }
}

/// Thread-safe Swift wrapper around the C11/SQLite3 `COllamaStore` engine.
public final class ChatStore: @unchecked Sendable {
    private let handle: OpaquePointer

    public init(path: String) throws {
        if path != ":memory:" {
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        var errBuf = [CChar](repeating: 0, count: 1024)
        guard let opened = path.withCString({ ptr in
            ollamac_store_open(ptr, &errBuf, errBuf.count)
        }) else {
            let msg = String(cString: errBuf)
            throw ChatStoreError.openFailed(msg.isEmpty ? "Unable to open database." : msg)
        }
        self.handle = opened
    }

    deinit {
        ollamac_store_close(handle)
    }

    public static func defaultDatabaseURL(appName: String = "OllaMac") -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent(appName, isDirectory: true)
            .appendingPathComponent("ollamac.sqlite", isDirectory: false)
    }

    // MARK: - Conversations

    public func upsertConversation(_ conversation: ConversationRecord) throws {
        let rc: Int32 = withCStrings(
            conversation.id,
            conversation.title,
            conversation.modelName,
            conversation.lastPreview
        ) { idPtr, titlePtr, modelPtr, previewPtr in
            conversation.mode.rawValue.withCString { modePtr in
                conversation.workspacePath.withCString { workspacePtr in
                    conversation.approvalMode.rawValue.withCString { approvalPtr in
                        var c = ollamac_conversation_t(
                            id: UnsafeMutablePointer(mutating: idPtr),
                            title: UnsafeMutablePointer(mutating: titlePtr),
                            model_name: UnsafeMutablePointer(mutating: modelPtr),
                            last_preview: UnsafeMutablePointer(mutating: previewPtr),
                            mode: UnsafeMutablePointer(mutating: modePtr),
                            workspace_path: UnsafeMutablePointer(mutating: workspacePtr),
                            approval_mode: UnsafeMutablePointer(mutating: approvalPtr),
                            pinned: conversation.pinned ? 1 : 0,
                            created_at: conversation.createdAt,
                            updated_at: conversation.updatedAt
                        )
                        return ollamac_store_upsert_conversation(handle, &c)
                    }
                }
            }
        }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to upsert conversation.")
        }
    }

    public func updateConversation(
        id: String,
        title: String? = nil,
        modelName: String? = nil,
        pinned: Bool? = nil,
        lastPreview: String? = nil,
        updatedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws {
        let pinnedArg: Int32 = pinned.map { $0 ? 1 : 0 } ?? -1
        let rc: Int32 = id.withCString { idPtr in
            withOptionalCString(title) { titlePtr in
                withOptionalCString(modelName) { modelPtr in
                    withOptionalCString(lastPreview) { previewPtr in
                        ollamac_store_update_conversation(
                            handle,
                            idPtr,
                            titlePtr,
                            modelPtr,
                            pinnedArg,
                            previewPtr,
                            updatedAt
                        )
                    }
                }
            }
        }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to update conversation.")
        }
    }

    public func updateConversationWorkspace(
        id: String,
        mode: ConversationMode? = nil,
        workspacePath: String? = nil,
        approvalMode: CommandApprovalMode? = nil,
        updatedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws {
        let rc: Int32 = id.withCString { idPtr in
            withOptionalCString(mode?.rawValue) { modePtr in
                withOptionalCString(workspacePath) { wsPtr in
                    withOptionalCString(approvalMode?.rawValue) { approvalPtr in
                        ollamac_store_update_conversation_workspace(
                            handle,
                            idPtr,
                            modePtr,
                            wsPtr,
                            approvalPtr,
                            updatedAt
                        )
                    }
                }
            }
        }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to update conversation workspace.")
        }
    }

    public func deleteConversation(id: String) throws {
        let rc = id.withCString { ollamac_store_delete_conversation(handle, $0) }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to delete conversation.")
        }
    }

    public func listConversations() throws -> [ConversationRecord] {
        var itemsPtr: UnsafeMutablePointer<ollamac_conversation_t>?
        var count: Int = 0
        let rc = ollamac_store_list_conversations(handle, &itemsPtr, &count)
        guard rc == 0 else {
            throw ChatStoreError.operationFailed("Failed to list conversations.")
        }
        defer { ollamac_store_free_conversations(itemsPtr, count) }

        guard let itemsPtr, count > 0 else { return [] }
        return (0..<count).map { idx in
            let item = itemsPtr[idx]
            let modeStr = item.mode.map { String(cString: $0) } ?? "chat"
            let approvalStr = item.approval_mode.map { String(cString: $0) } ?? "safe"
            return ConversationRecord(
                id: String(cString: item.id),
                title: String(cString: item.title),
                modelName: String(cString: item.model_name),
                lastPreview: String(cString: item.last_preview),
                mode: ConversationMode(rawValue: modeStr) ?? .chat,
                workspacePath: item.workspace_path.map { String(cString: $0) } ?? "",
                approvalMode: CommandApprovalMode(rawValue: approvalStr) ?? .safe,
                pinned: item.pinned != 0,
                createdAt: item.created_at,
                updatedAt: item.updated_at
            )
        }
    }

    // MARK: - Messages

    public func insertMessage(_ message: MessageRecord) throws {
        let rc: Int32 = withCStrings(
            message.id,
            message.conversationId,
            message.role,
            message.content,
            message.thinking,
            message.modelName
        ) { idPtr, convPtr, rolePtr, contentPtr, thinkingPtr, modelPtr in
            withCStrings(
                message.replyToMessageId,
                message.replyQuote,
                message.webSourcesJSON,
                message.toolCallsJSON,
                message.toolName,
                message.toolEventsJSON
            ) { replyIdPtr, replyQuotePtr, webSourcesPtr, toolCallsPtr, toolNamePtr, toolEventsPtr in
                var m = ollamac_message_t(
                    id: UnsafeMutablePointer(mutating: idPtr),
                    conversation_id: UnsafeMutablePointer(mutating: convPtr),
                    role: UnsafeMutablePointer(mutating: rolePtr),
                    content: UnsafeMutablePointer(mutating: contentPtr),
                    thinking: UnsafeMutablePointer(mutating: thinkingPtr),
                    model_name: UnsafeMutablePointer(mutating: modelPtr),
                    reply_to_message_id: UnsafeMutablePointer(mutating: replyIdPtr),
                    reply_quote: UnsafeMutablePointer(mutating: replyQuotePtr),
                    web_sources_json: UnsafeMutablePointer(mutating: webSourcesPtr),
                    tool_calls_json: UnsafeMutablePointer(mutating: toolCallsPtr),
                    tool_name: UnsafeMutablePointer(mutating: toolNamePtr),
                    tool_events_json: UnsafeMutablePointer(mutating: toolEventsPtr),
                    created_at: message.createdAt,
                    sequence: message.sequence
                )
                return ollamac_store_insert_message(handle, &m)
            }
        }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to insert message.")
        }
    }

    public func updateMessageContent(
        id: String,
        content: String,
        thinking: String,
        updatedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws {
        let rc: Int32 = withCStrings(id, content, thinking) { idPtr, contentPtr, thinkingPtr in
            ollamac_store_update_message_content(handle, idPtr, contentPtr, thinkingPtr, updatedAt)
        }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to update message.")
        }
    }

    public func updateMessageWebSources(id: String, webSourcesJSON: String) throws {
        let rc = id.withCString { idPtr in
            webSourcesJSON.withCString { jsonPtr in
                ollamac_store_update_message_web_sources(handle, idPtr, jsonPtr)
            }
        }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to update message web sources.")
        }
    }

    public func updateMessageToolState(
        id: String,
        toolCallsJSON: String? = nil,
        toolName: String? = nil,
        toolEventsJSON: String? = nil
    ) throws {
        let rc = id.withCString { idPtr in
            withOptionalCString(toolCallsJSON) { callsPtr in
                withOptionalCString(toolName) { namePtr in
                    withOptionalCString(toolEventsJSON) { eventsPtr in
                        ollamac_store_update_message_tool_state(handle, idPtr, callsPtr, namePtr, eventsPtr)
                    }
                }
            }
        }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to update message tool state.")
        }
    }

    public func deleteMessage(id: String) throws {
        let rc = id.withCString { ollamac_store_delete_message(handle, $0) }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to delete message.")
        }
    }

    public func listMessages(conversationId: String) throws -> [MessageRecord] {
        var itemsPtr: UnsafeMutablePointer<ollamac_message_t>?
        var count: Int = 0
        let rc = conversationId.withCString { convPtr in
            ollamac_store_list_messages(handle, convPtr, &itemsPtr, &count)
        }
        guard rc == 0 else {
            throw ChatStoreError.operationFailed("Failed to list messages.")
        }
        defer { ollamac_store_free_messages(itemsPtr, count) }

        guard let itemsPtr, count > 0 else { return [] }
        return (0..<count).map { idx in
            let item = itemsPtr[idx]
            return MessageRecord(
                id: String(cString: item.id),
                conversationId: String(cString: item.conversation_id),
                role: String(cString: item.role),
                content: String(cString: item.content),
                thinking: String(cString: item.thinking),
                modelName: String(cString: item.model_name),
                replyToMessageId: String(cString: item.reply_to_message_id),
                replyQuote: String(cString: item.reply_quote),
                webSourcesJSON: String(cString: item.web_sources_json),
                toolCallsJSON: item.tool_calls_json.map { String(cString: $0) } ?? "",
                toolName: item.tool_name.map { String(cString: $0) } ?? "",
                toolEventsJSON: item.tool_events_json.map { String(cString: $0) } ?? "",
                createdAt: item.created_at,
                sequence: item.sequence
            )
        }
    }

    // MARK: - File Checkpoints

    public func insertCheckpoint(_ checkpoint: FileCheckpointRecord) throws {
        let rc: Int32 = withCStrings(
            checkpoint.id,
            checkpoint.conversationId,
            checkpoint.messageId,
            checkpoint.relPath
        ) { idPtr, convPtr, msgPtr, relPtr in
            checkpoint.backupPath.withCString { backupPtr in
                var cp = ollamac_file_checkpoint_t(
                    id: UnsafeMutablePointer(mutating: idPtr),
                    conversation_id: UnsafeMutablePointer(mutating: convPtr),
                    message_id: UnsafeMutablePointer(mutating: msgPtr),
                    rel_path: UnsafeMutablePointer(mutating: relPtr),
                    backup_path: UnsafeMutablePointer(mutating: backupPtr),
                    existed: checkpoint.existed ? 1 : 0,
                    original_size: checkpoint.originalSize,
                    created_at: checkpoint.createdAt
                )
                return ollamac_store_insert_checkpoint(handle, &cp)
            }
        }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to insert file checkpoint.")
        }
    }

    public func listCheckpoints(conversationId: String) throws -> [FileCheckpointRecord] {
        var itemsPtr: UnsafeMutablePointer<ollamac_file_checkpoint_t>?
        var count: Int = 0
        let rc = conversationId.withCString { convPtr in
            ollamac_store_list_checkpoints_for_conversation(handle, convPtr, &itemsPtr, &count)
        }
        guard rc == 0 else {
            throw ChatStoreError.operationFailed("Failed to list file checkpoints.")
        }
        defer { ollamac_store_free_checkpoints(itemsPtr, count) }
        return Self.decodeCheckpoints(itemsPtr: itemsPtr, count: count)
    }

    public func listCheckpoints(conversationId: String, messageId: String) throws -> [FileCheckpointRecord] {
        var itemsPtr: UnsafeMutablePointer<ollamac_file_checkpoint_t>?
        var count: Int = 0
        let rc = conversationId.withCString { convPtr in
            messageId.withCString { msgPtr in
                ollamac_store_list_checkpoints_for_message(handle, convPtr, msgPtr, &itemsPtr, &count)
            }
        }
        guard rc == 0 else {
            throw ChatStoreError.operationFailed("Failed to list message checkpoints.")
        }
        defer { ollamac_store_free_checkpoints(itemsPtr, count) }
        return Self.decodeCheckpoints(itemsPtr: itemsPtr, count: count)
    }

    public func deleteCheckpoint(id: String) throws {
        let rc = id.withCString { ollamac_store_delete_checkpoint(handle, $0) }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to delete file checkpoint.")
        }
    }

    private static func decodeCheckpoints(
        itemsPtr: UnsafeMutablePointer<ollamac_file_checkpoint_t>?,
        count: Int
    ) -> [FileCheckpointRecord] {
        guard let itemsPtr, count > 0 else { return [] }
        return (0..<count).map { idx in
            let item = itemsPtr[idx]
            return FileCheckpointRecord(
                id: String(cString: item.id),
                conversationId: String(cString: item.conversation_id),
                messageId: String(cString: item.message_id),
                relPath: String(cString: item.rel_path),
                backupPath: String(cString: item.backup_path),
                existed: item.existed != 0,
                originalSize: item.original_size,
                createdAt: item.created_at
            )
        }
    }

    // MARK: - Attachments

    public func insertAttachment(_ attachment: AttachmentRecord) throws {
        let rc: Int32 = withCStrings(
            attachment.id,
            attachment.messageId,
            attachment.kind,
            attachment.filename,
            attachment.mimeType,
            attachment.storagePath,
            attachment.extractedText
        ) { idPtr, msgPtr, kindPtr, filePtr, mimePtr, pathPtr, textPtr in
            var a = ollamac_attachment_t(
                id: UnsafeMutablePointer(mutating: idPtr),
                message_id: UnsafeMutablePointer(mutating: msgPtr),
                kind: UnsafeMutablePointer(mutating: kindPtr),
                filename: UnsafeMutablePointer(mutating: filePtr),
                mime_type: UnsafeMutablePointer(mutating: mimePtr),
                storage_path: UnsafeMutablePointer(mutating: pathPtr),
                extracted_text: UnsafeMutablePointer(mutating: textPtr),
                byte_size: attachment.byteSize,
                duration_ms: attachment.durationMs,
                width: Int32(attachment.width),
                height: Int32(attachment.height)
            )
            return ollamac_store_insert_attachment(handle, &a)
        }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to insert attachment.")
        }
    }

    public func listAttachments(conversationId: String) throws -> [AttachmentRecord] {
        var itemsPtr: UnsafeMutablePointer<ollamac_attachment_t>?
        var count: Int = 0
        let rc = conversationId.withCString { convPtr in
            ollamac_store_list_attachments_for_conversation(handle, convPtr, &itemsPtr, &count)
        }
        guard rc == 0 else {
            throw ChatStoreError.operationFailed("Failed to list attachments.")
        }
        defer { ollamac_store_free_attachments(itemsPtr, count) }

        guard let itemsPtr, count > 0 else { return [] }
        return (0..<count).map { idx in
            let item = itemsPtr[idx]
            return AttachmentRecord(
                id: String(cString: item.id),
                messageId: String(cString: item.message_id),
                kind: String(cString: item.kind),
                filename: String(cString: item.filename),
                mimeType: String(cString: item.mime_type),
                storagePath: String(cString: item.storage_path),
                extractedText: String(cString: item.extracted_text),
                byteSize: item.byte_size,
                width: Int(item.width),
                height: Int(item.height),
                durationMs: item.duration_ms
            )
        }
    }

    // MARK: - Search

    public func search(query: String, limit: Int = 50) throws -> [SearchHitRecord] {
        var hitsPtr: UnsafeMutablePointer<ollamac_search_hit_t>?
        var count: Int = 0
        let rc = query.withCString { qPtr in
            ollamac_store_search(handle, qPtr, Int32(limit), &hitsPtr, &count)
        }
        guard rc == 0 else {
            throw ChatStoreError.operationFailed("Search failed.")
        }
        defer { ollamac_store_free_search_hits(hitsPtr, count) }

        guard let hitsPtr, count > 0 else { return [] }
        return (0..<count).map { idx in
            let item = hitsPtr[idx]
            return SearchHitRecord(
                conversationId: String(cString: item.conversation_id),
                messageId: String(cString: item.message_id),
                conversationTitle: String(cString: item.conversation_title),
                snippet: String(cString: item.snippet),
                updatedAt: item.updated_at
            )
        }
    }

    // MARK: - Model Capabilities

    public func upsertModelCapability(_ cap: ModelCapabilityRecord) throws {
        let rc: Int32 = withCStrings(
            cap.modelName,
            cap.digest,
            cap.parameterSize,
            cap.quantization
        ) { namePtr, digestPtr, paramPtr, quantPtr in
            var c = ollamac_model_cap_t(
                model_name: UnsafeMutablePointer(mutating: namePtr),
                digest: UnsafeMutablePointer(mutating: digestPtr),
                parameter_size: UnsafeMutablePointer(mutating: paramPtr),
                quantization: UnsafeMutablePointer(mutating: quantPtr),
                supports_vision: cap.supportsVision ? 1 : 0,
                supports_thinking: cap.supportsThinking ? 1 : 0,
                supports_tools: cap.supportsTools ? 1 : 0,
                is_embedding_only: cap.isEmbeddingOnly ? 1 : 0,
                context_length: cap.contextLength,
                updated_at: cap.updatedAt
            )
            return ollamac_store_upsert_model_cap(handle, &c)
        }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to cache model capabilities.")
        }
    }

    public func modelCapability(for modelName: String) throws -> ModelCapabilityRecord? {
        var cap = ollamac_model_cap_t()
        let rc = modelName.withCString { ollamac_store_get_model_cap(handle, $0, &cap) }
        if rc == 1 {
            return nil
        }
        guard rc == 0 else {
            throw ChatStoreError.operationFailed("Failed to read cached model capability.")
        }
        defer { ollamac_store_free_model_cap(&cap) }
        return ModelCapabilityRecord(
            modelName: String(cString: cap.model_name),
            digest: String(cString: cap.digest),
            supportsVision: cap.supports_vision != 0,
            supportsThinking: cap.supports_thinking != 0,
            supportsTools: cap.supports_tools != 0,
            isEmbeddingOnly: cap.is_embedding_only != 0,
            contextLength: cap.context_length,
            parameterSize: String(cString: cap.parameter_size),
            quantization: String(cString: cap.quantization),
            updatedAt: cap.updated_at
        )
    }

    public func deleteModelCapability(for modelName: String) throws {
        let rc = modelName.withCString { ollamac_store_delete_model_cap(handle, $0) }
        if rc != 0 {
            throw ChatStoreError.operationFailed("Failed to delete cached model capability.")
        }
    }
}

// MARK: - C String Helpers

private func withOptionalCString<R>(_ value: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
    if let value {
        return value.withCString(body)
    }
    return body(nil)
}

private func withCStrings<R>(
    _ s1: String, _ s2: String, _ s3: String,
    _ body: (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> R
) -> R {
    s1.withCString { p1 in
        s2.withCString { p2 in
            s3.withCString { p3 in
                body(p1, p2, p3)
            }
        }
    }
}

private func withCStrings<R>(
    _ s1: String, _ s2: String, _ s3: String, _ s4: String,
    _ body: (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> R
) -> R {
    s1.withCString { p1 in
        s2.withCString { p2 in
            s3.withCString { p3 in
                s4.withCString { p4 in
                    body(p1, p2, p3, p4)
                }
            }
        }
    }
}

private func withCStrings<R>(
    _ s1: String, _ s2: String, _ s3: String, _ s4: String, _ s5: String, _ s6: String,
    _ body: (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> R
) -> R {
    s1.withCString { p1 in
        s2.withCString { p2 in
            s3.withCString { p3 in
                s4.withCString { p4 in
                    s5.withCString { p5 in
                        s6.withCString { p6 in
                            body(p1, p2, p3, p4, p5, p6)
                        }
                    }
                }
            }
        }
    }
}

private func withCStrings<R>(
    _ s1: String, _ s2: String, _ s3: String, _ s4: String, _ s5: String, _ s6: String, _ s7: String,
    _ body: (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> R
) -> R {
    s1.withCString { p1 in
        s2.withCString { p2 in
            s3.withCString { p3 in
                s4.withCString { p4 in
                    s5.withCString { p5 in
                        s6.withCString { p6 in
                            s7.withCString { p7 in
                                body(p1, p2, p3, p4, p5, p6, p7)
                            }
                        }
                    }
                }
            }
        }
    }
}
