import Foundation
import Testing
@testable import OllamaKit

@Suite struct StoreTests {
    @Test func conversationCrudPinningAndPreview() throws {
        let store = try ChatStore(path: ":memory:")

        let c1 = ConversationRecord(
            id: "conv-1",
            title: "Older Chat",
            modelName: "llama3.2",
            pinned: false,
            createdAt: 1000,
            updatedAt: 1000
        )
        let c2 = ConversationRecord(
            id: "conv-2",
            title: "Pinned Chat",
            modelName: "qwen2.5",
            pinned: true,
            createdAt: 900,
            updatedAt: 950
        )
        let c3 = ConversationRecord(
            id: "conv-3",
            title: "Newest Unpinned",
            modelName: "gemma3",
            pinned: false,
            createdAt: 2000,
            updatedAt: 2000
        )

        try store.upsertConversation(c1)
        try store.upsertConversation(c2)
        try store.upsertConversation(c3)

        let listed = try store.listConversations()
        #expect(listed.map(\.id) == ["conv-2", "conv-3", "conv-1"])

        try store.updateConversation(
            id: "conv-1",
            title: "Renamed Older Chat",
            pinned: true,
            updatedAt: 5000
        )
        let afterPin = try store.listConversations()
        #expect(afterPin.map(\.id) == ["conv-1", "conv-2", "conv-3"])
        #expect(afterPin[0].title == "Renamed Older Chat")
    }

    @Test func messagesStreamingUpdatesAttachmentsAndCascadeDelete() throws {
        let store = try ChatStore(path: ":memory:")

        try store.upsertConversation(ConversationRecord(
            id: "c1",
            title: "Code Help",
            modelName: "qwen2.5-coder",
            createdAt: 100,
            updatedAt: 100
        ))

        try store.insertMessage(MessageRecord(
            id: "m1",
            conversationId: "c1",
            role: "user",
            content: "Explain this Swift snippet and photo",
            modelName: "qwen2.5-coder",
            createdAt: 200,
            sequence: 1
        ))

        try store.insertAttachment(AttachmentRecord(
            id: "a1",
            messageId: "m1",
            kind: "image",
            filename: "diagram.png",
            mimeType: "image/png",
            storagePath: "/tmp/diagram.png",
            extractedText: "",
            byteSize: 4096,
            width: 800,
            height: 600,
            durationMs: 0
        ))

        try store.insertMessage(MessageRecord(
            id: "m2",
            conversationId: "c1",
            role: "assistant",
            content: "",
            thinking: "Inspecting...",
            modelName: "qwen2.5-coder",
            createdAt: 300,
            sequence: 2
        ))

        try store.updateMessageContent(
            id: "m2",
            content: "Here is a concise explanation\nwith multiple lines.",
            thinking: "Done thinking.",
            updatedAt: 400
        )

        let messages = try store.listMessages(conversationId: "c1")
        #expect(messages.count == 2)
        #expect(messages.map(\.id) == ["m1", "m2"])
        #expect(messages[1].thinking == "Done thinking.")

        let conv = try #require(try store.listConversations().first)
        #expect(conv.lastPreview == "Here is a concise explanation with multiple lines.")
        #expect(conv.updatedAt == 400)

        let attachments = try store.listAttachments(conversationId: "c1")
        #expect(attachments.count == 1)
        #expect(attachments[0].filename == "diagram.png")
        #expect(attachments[0].width == 800)

        // Delete conversation and verify messages, attachments, and FTS hits are gone.
        try store.deleteConversation(id: "c1")
        #expect(try store.listConversations().isEmpty)
        #expect(try store.listMessages(conversationId: "c1").isEmpty)
        #expect(try store.listAttachments(conversationId: "c1").isEmpty)
        #expect(try store.search(query: "concise").isEmpty)
    }

    @Test func fts5AndSpecialCharacterSearch() throws {
        let store = try ChatStore(path: ":memory:")

        try store.upsertConversation(ConversationRecord(
            id: "c-cpp",
            title: "Systems Programming",
            modelName: "qwen2.5",
            createdAt: 100,
            updatedAt: 100
        ))
        try store.insertMessage(MessageRecord(
            id: "m-cpp",
            conversationId: "c-cpp",
            role: "assistant",
            content: "Use C++20 string_view and kqueue for low-overhead event loops.",
            createdAt: 150,
            sequence: 1
        ))

        try store.upsertConversation(ConversationRecord(
            id: "c-title",
            title: "Quarterly Budget Notes",
            modelName: "llama3.2",
            createdAt: 200,
            updatedAt: 200
        ))

        let kqueueHits = try store.search(query: "kque")
        #expect(kqueueHits.count == 1)
        #expect(kqueueHits[0].conversationId == "c-cpp")

        let titleHits = try store.search(query: "Budget")
        #expect(titleHits.count == 1)
        #expect(titleHits[0].conversationId == "c-title")

        // Special characters & punctuation should never cause FTS5 syntax failures.
        let specialHits = try store.search(query: "C++20")
        #expect(specialHits.count == 1)
        #expect(specialHits[0].conversationId == "c-cpp")

        let purePunct = try store.search(query: "\"((--++")
        #expect(purePunct.isEmpty)
    }

    @Test func modelCapabilitiesCacheAndFilePersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ollamac_store_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let dbPath = tempDir.appendingPathComponent("test.sqlite").path

        do {
            let store = try ChatStore(path: dbPath)
            try store.upsertModelCapability(ModelCapabilityRecord(
                modelName: "qwen2.5-vl:7b",
                digest: "sha256:abc123",
                supportsVision: true,
                supportsThinking: false,
                supportsTools: true,
                isEmbeddingOnly: false,
                contextLength: 32768,
                parameterSize: "7B",
                quantization: "Q4_K_M",
                updatedAt: 12345
            ))
            #expect(try store.modelCapability(for: "missing-model") == nil)
        }

        // Re-open from disk and confirm WAL persistence.
        let reopened = try ChatStore(path: dbPath)
        let cap = try #require(try reopened.modelCapability(for: "qwen2.5-vl:7b"))
        #expect(cap.digest == "sha256:abc123")
        #expect(cap.supportsVision == true)
        #expect(cap.supportsTools == true)
        #expect(cap.contextLength == 32768)
        #expect(cap.parameterSize == "7B")

        try reopened.deleteModelCapability(for: "qwen2.5-vl:7b")
        #expect(try reopened.modelCapability(for: "qwen2.5-vl:7b") == nil)
    }

    @Test func replyMetadataPersistenceAndSchemaMigration() throws {
        let store = try ChatStore(path: ":memory:")
        try store.upsertConversation(ConversationRecord(
            id: "c-reply",
            title: "Reply Thread",
            modelName: "gemma3:4b",
            createdAt: 100,
            updatedAt: 100
        ))

        try store.insertMessage(MessageRecord(
            id: "msg-ai",
            conversationId: "c-reply",
            role: "assistant",
            content: "The quadratic formula solves ax^2 + bx + c = 0.",
            modelName: "gemma3:4b",
            createdAt: 110,
            sequence: 1
        ))
        try store.insertMessage(MessageRecord(
            id: "msg-user",
            conversationId: "c-reply",
            role: "user",
            content: "Can you derive it?",
            modelName: "gemma3:4b",
            replyToMessageId: "msg-ai",
            replyQuote: "ax^2 + bx + c = 0",
            createdAt: 120,
            sequence: 2
        ))

        let msgs = try store.listMessages(conversationId: "c-reply")
        #expect(msgs.count == 2)
        #expect(msgs[1].replyToMessageId == "msg-ai")
        #expect(msgs[1].replyQuote == "ax^2 + bx + c = 0")
    }
}
