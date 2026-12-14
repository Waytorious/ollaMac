import AVFoundation
import CoreGraphics
import CoreVideo
import Darwin
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import OllamaKit

@Suite(.serialized)
struct OllamaKitTests {
    @Test func capabilityDetectionModernAndLegacyFormats() throws {
        // 1. Modern Ollama `/api/show` with explicit `capabilities` array
        let modernJSON = Data("""
        {
          "details": {
            "family": "qwen25vl",
            "parameter_size": "7.6B",
            "quantization_level": "Q4_K_M"
          },
          "model_info": {
            "general.architecture": "qwen25vl",
            "qwen25vl.context_length": 32768
          },
          "capabilities": ["completion", "vision", "tools"]
        }
        """.utf8)

        let modern = OllamaCapabilityDetector.detect(
            modelName: "qwen2.5-vl:7b",
            digest: "sha256:111",
            showData: modernJSON
        )
        #expect(modern.supportsVision == true)
        #expect(modern.supportsTools == true)
        #expect(modern.supportsThinking == false)
        #expect(modern.isEmbeddingOnly == false)
        #expect(modern.contextLength == 32768)
        #expect(modern.parameterSize == "7.6B")
        #expect(modern.quantization == "Q4_K_M")

        // 2. Legacy `/api/show` without `capabilities` array, using `projector_info` + `clip.*`
        let legacyVisionJSON = Data("""
        {
          "details": {
            "family": "llama",
            "parameter_size": "7B",
            "quantization_level": "Q4_0"
          },
          "projector_info": {
            "clip.vision.image_size": 336
          },
          "model_info": {
            "llama.context_length": 4096
          }
        }
        """.utf8)

        let legacyVision = OllamaCapabilityDetector.detect(
            modelName: "llava:7b",
            digest: "sha256:222",
            showData: legacyVisionJSON
        )
        #expect(legacyVision.supportsVision == true)
        #expect(legacyVision.contextLength == 4096)

        // 3. Text-only model gating and allowedContentTypes
        let textOnlyJSON = Data("""
        {
          "details": {
            "family": "llama",
            "parameter_size": "3.2B",
            "quantization_level": "Q4_K_M"
          },
          "capabilities": ["completion"]
        }
        """.utf8)

        let textCaps = OllamaCapabilityDetector.detect(
            modelName: "llama3.2:3b",
            digest: "sha256:333",
            showData: textOnlyJSON
        )
        #expect(textCaps.supportsVision == false)
        #expect(textCaps.isEmbeddingOnly == false)

        let textModel = OllamaModelInfo(
            name: "llama3.2:3b",
            size: 2_000_000_000,
            digest: "sha256:333",
            modifiedAt: "",
            capabilities: textCaps
        )
        #expect(!textModel.supportStatus(for: .image).isSupported)
        #expect(!textModel.supportStatus(for: .video).isSupported)
        #expect(textModel.supportStatus(for: .document).isSupported)

        let textAllowed = AttachmentProcessor.allowedContentTypes(for: textCaps)
        #expect(!textAllowed.contains(.png))
        #expect(!textAllowed.contains(.mpeg4Movie))
        #expect(textAllowed.contains(.pdf))

        let visionAllowed = AttachmentProcessor.allowedContentTypes(for: modern)
        #expect(visionAllowed.contains(.png))
        #expect(visionAllowed.contains(.mpeg4Movie))
        #expect(visionAllowed.contains(.pdf))

        // 4. Embedding-only model
        let embedJSON = Data("""
        {
          "capabilities": ["embedding"]
        }
        """.utf8)
        let embedCaps = OllamaCapabilityDetector.detect(
            modelName: "nomic-embed-text:latest",
            digest: "sha256:444",
            showData: embedJSON
        )
        #expect(embedCaps.isEmbeddingOnly == true)
    }

    @Test func imageAttachmentDownscaleAndBase64() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let srcImage = tempDir.appendingPathComponent("large.png")
        try writeSyntheticPNG(to: srcImage, width: 2400, height: 1600)

        let processor = AttachmentProcessor(storageDirectory: tempDir.appendingPathComponent("Storage"))
        let prepared = try await processor.process(url: srcImage)

        #expect(prepared.kind == .image)
        #expect(prepared.width == 1536)
        #expect(prepared.height == 1024)
        #expect(prepared.base64Frames.count == 1)
        #expect(FileManager.default.fileExists(atPath: prepared.storageURL.path))

        let decodedData = try #require(FastBase64.decode(prepared.base64Frames[0]))
        let source = try #require(CGImageSourceCreateWithData(decodedData as CFData, nil))
        let cgImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(cgImage.width == 1536)
        #expect(cgImage.height == 1024)
    }

    @Test func videoAttachmentKeyframeExtraction() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let videoURL = tempDir.appendingPathComponent("sample.mp4")
        try await writeSyntheticMP4(to: videoURL, width: 320, height: 240, frameCount: 20, fps: 10)

        let processor = AttachmentProcessor(
            storageDirectory: tempDir.appendingPathComponent("Storage"),
            maxVideoFrames: 4
        )
        let prepared = try await processor.process(url: videoURL)

        #expect(prepared.kind == .video)
        #expect(prepared.width == 320)
        #expect(prepared.height == 240)
        #expect(prepared.durationMs >= 1500)
        #expect(prepared.base64Frames.count >= 2)
        #expect(prepared.extractedText.contains("Duration:"))

        for b64 in prepared.base64Frames {
            let frameData = try #require(FastBase64.decode(b64))
            let imgSource = try #require(CGImageSourceCreateWithData(frameData as CFData, nil))
            let cgImg = try #require(CGImageSourceCreateImageAtIndex(imgSource, 0, nil))
            #expect(cgImg.width > 0 && cgImg.height > 0)
        }
    }

    @Test func pdfTextAndBinaryAttachmentProcessing() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let processor = AttachmentProcessor(
            storageDirectory: tempDir.appendingPathComponent("Storage"),
            maxExtractedCharacters: 120
        )

        // 1. PDF extraction via PDFKit
        let pdfURL = tempDir.appendingPathComponent("notes.pdf")
        try writeSyntheticPDF(to: pdfURL, text: "OllaMac PDF Verification")
        let pdfPrepared = try await processor.process(url: pdfURL)
        #expect(pdfPrepared.kind == .document)
        #expect(pdfPrepared.extractedText.contains("OllaMac PDF Verification"))

        // 2. Source code text extraction + truncation
        let swiftURL = tempDir.appendingPathComponent("long.swift")
        let longCode = String(repeating: "let x = 1\n", count: 40)
        try Data(longCode.utf8).write(to: swiftURL)
        let swiftPrepared = try await processor.process(url: swiftURL)
        #expect(swiftPrepared.kind == .document)
        #expect(swiftPrepared.extractedText.contains("[Truncated at 120 characters]"))

        // 3. Binary file with NUL bytes rejected
        let binLogURL = tempDir.appendingPathComponent("fake.txt")
        try Data([0x48, 0x65, 0x00, 0x6C, 0x6F]).write(to: binLogURL)
        await #expect(throws: AttachmentError.binaryFileNotSupported("fake.txt")) {
            _ = try await processor.process(url: binLogURL)
        }

        // 4. Unsupported archive rejected
        let zipURL = tempDir.appendingPathComponent("archive.zip")
        try Data([0x50, 0x4B, 0x03, 0x04]).write(to: zipURL)
        await #expect(throws: AttachmentError.unsupportedFileType("archive.zip")) {
            _ = try await processor.process(url: zipURL)
        }
    }

    @Test func streamingClientCancellationAndChunkedNDJSON() async throws {
        let server = try LoopbackMockHTTPServer()
        defer { server.stop() }

        let client = OllamaClient(baseURL: URL(string: "http://127.0.0.1:\(server.port)")!)

        // 1. Chunked /api/chat stream
        let chatChunks = [
            "{\"model\":\"qwen3\",\"message\":{\"role\":\"assistant\",\"content\":\"Hel",
            "lo \",\"thinking\":\"Plan\"},\"done\":false}\n{\"model\":\"qwen3\",\"message\":{\"role\":\"assistant\",\"content\":\"world\"},\"done\":true,\"eval_count\":7}\n"
        ]
        server.enqueueResponse(chunks: chatChunks, delayBetweenChunksMs: 10)

        var events: [OllamaStreamEvent] = []
        for try await ev in client.streamChat(
            model: "qwen3",
            messages: [OllamaChatMessage(role: "user", content: "Hi")],
            think: true
        ) {
            events.append(ev)
        }

        #expect(events.count == 2)
        #expect(events[0] == .chatDelta(content: "Hello ", thinking: "Plan", done: false, doneReason: "", evalCount: 0, evalDuration: 0))
        #expect(events[1] == .chatDelta(content: "world", thinking: "", done: true, doneReason: "", evalCount: 7, evalDuration: 0))

        // 2. Chunked /api/pull progress stream
        server.enqueueResponse(chunks: [
            "{\"status\":\"pulling manifest\"}\n",
            "{\"status\":\"downloading\",\"digest\":\"sha256:aa\",\"total\":100,\"completed\":50}\n",
            "{\"status\":\"success\"}\n"
        ], delayBetweenChunksMs: 5)

        var pullEvents: [OllamaStreamEvent] = []
        for try await ev in client.pullModel(name: "llama3.2:3b") {
            pullEvents.append(ev)
        }
        #expect(pullEvents.count == 3)
        #expect(pullEvents[1] == .pullProgress(status: "downloading", digest: "sha256:aa", completed: 50, total: 100))

        // 3. Stream cancellation stops mid-flight without hanging
        server.enqueueResponse(chunks: [
            "{\"message\":{\"content\":\"first\"},\"done\":false}\n",
            "{\"message\":{\"content\":\"second\"},\"done\":false}\n",
            "{\"message\":{\"content\":\"third\"},\"done\":true}\n"
        ], delayBetweenChunksMs: 1200)

        let streamTask = Task {
            var count = 0
            for try await _ in client.streamChat(
                model: "qwen3",
                messages: [OllamaChatMessage(role: "user", content: "Cancel me")]
            ) {
                count += 1
                if count == 1 {
                    return count
                }
            }
            return count
        }

        let received = try await streamTask.value
        #expect(received == 1)
    }

    @Test func realOllamaClientAndChatControllerFlow() async throws {
        let ollamaPath = try #require(OllamaProcessManager.discoverOllamaBinary())
        let watchdogURL = locateBuiltWatchdog()

        let manager = await MainActor.run {
            OllamaProcessManager(host: "127.0.0.1:11434")
        }
        await manager.start(binaryOverride: ollamaPath, watchdogPathOverride: watchdogURL?.path)

        let store = try ChatStore(path: ":memory:")
        let client = OllamaClient(host: "127.0.0.1:11434")

        let version = try await client.fetchVersion()
        #expect(!version.isEmpty)

        let models = try await client.listModelsWithCapabilities(store: store)
        let running = try await client.listRunningModels()
        #expect(running.count >= 0)

        let controller = await MainActor.run {
            ChatController(store: store, client: client)
        }
        await controller.refreshModels()
        let controllerModels = await MainActor.run { controller.models }
        #expect(controllerModels == models)

        await MainActor.run {
            _ = controller.createNewConversation(modelName: "llama3.2:3b")
            manager.stop()
        }

        #expect(OllamaProcessManager.runningOllamaProcessCount() == 0)
    }

    @Test func replyTargetFormattingAndSelectionQuote() {
        let aiMsg = MessageRecord(
            id: "ai-1",
            conversationId: "conv-1",
            role: "assistant",
            content: "Line one.\nLine two with details.",
            modelName: "gemma3:4b",
            sequence: 1
        )
        let wholeReply = ReplyTarget.make(from: aiMsg)
        #expect(wholeReply.messageId == "ai-1")
        #expect(wholeReply.senderLabel == "gemma3:4b")
        #expect(wholeReply.excerpt == "Line one. Line two with details.")
        #expect(wholeReply.isPartialQuote == false)

        let partial = ReplyTarget.make(from: aiMsg, quotedText: "  with details  ")
        #expect(partial.excerpt == "with details")
        #expect(partial.isPartialQuote == true)

        let userMsg = MessageRecord(
            id: "u-1",
            conversationId: "conv-1",
            role: "user",
            content: "My question",
            sequence: 2
        )
        let userReply = ReplyTarget.make(from: userMsg)
        #expect(userReply.senderLabel == "You")
    }

    @Test func librarySearchHTMLAndTagsParsing() {
        let sampleSearchHTML = """
        <ul role="list" class="overflow-hidden">
          <li>
            <a href="/library/gemma4">
              <div><h2 title="gemma4"><span>gemma4</span></h2></div>
              <div>
                <span class="text-indigo-600">vision</span>
                <span class="text-indigo-600">thinking</span>
              </div>
              <p class="mt-1 line-clamp-2">Gemma 4 models &amp; reasoning support.</p>
              <div>
                <span title="30,919,881 downloads"><svg></svg><span>30.9M</span></span>
                <span title="Context window"><svg></svg><span>256K</span></span>
                <span class="text-blue-600">e2b</span>
                <span class="text-blue-600">e4b</span>
                <span class="text-blue-600">12b</span>
              </div>
            </a>
          </li>
        </ul>
        """

        let parsed = OllamaLibrarySearch.parseSearchHTML(sampleSearchHTML)
        #expect(parsed.count == 1)
        #expect(parsed[0].name == "gemma4")
        #expect(parsed[0].description == "Gemma 4 models & reasoning support.")
        #expect(parsed[0].capabilities == ["vision", "thinking"])
        #expect(parsed[0].sizes == ["e2b", "e4b", "12b"])
        #expect(parsed[0].pulls == "30.9M")
        #expect(parsed[0].contextWindow == "256K")

        let sampleTagsHTML = """
        <div>
          <a href="/library/gemma4:latest">gemma4:latest</a>
          <p>6.6GB - 9.5GB</p>
          <a href="/library/gemma4:cloud">gemma4:cloud</a>
          <a href="/library/gemma4:e2b">gemma4:e2b</a>
          <p>4.6GB - 7.5GB</p>
          <a href="/library/gemma4:12b">gemma4:12b</a>
          <p>7.7GB - 8.0GB</p>
        </div>
        """

        let parsedTags = OllamaLibrarySearch.parseTagsHTML(sampleTagsHTML, modelName: "gemma4")
        #expect(parsedTags.map(\.fullTag) == ["gemma4:latest", "gemma4:e2b", "gemma4:12b"])
        #expect(parsedTags[1].sizeDescription == "4.6GB - 7.5GB")
        #expect(parsedTags[2].sizeDescription == "7.7GB - 8.0GB")
    }

    @Test func exportConversationMarkdownFormatting() async throws {
        let store = try ChatStore(path: ":memory:")
        let conv = ConversationRecord(id: "conv-md", title: "Calculus Review", modelName: "gemma3:4b", createdAt: 1000, updatedAt: 2000)
        try store.upsertConversation(conv)
        try store.insertMessage(MessageRecord(
            id: "u1",
            conversationId: "conv-md",
            role: "user",
            content: "Explain the integral.",
            modelName: "gemma3:4b",
            replyToMessageId: "a0",
            replyQuote: "Integral of x^2",
            createdAt: 1100,
            sequence: 1
        ))
        try store.insertMessage(MessageRecord(
            id: "a1",
            conversationId: "conv-md",
            role: "assistant",
            content: "The antiderivative is $x^3 / 3 + C$.",
            modelName: "gemma3:4b",
            createdAt: 1200,
            sequence: 2
        ))

        let markdown = await MainActor.run {
            let controller = ChatController(store: store)
            return controller.exportConversationMarkdown(id: "conv-md")
        }
        let doc = try #require(markdown)
        #expect(doc.contains("# Calculus Review"))
        #expect(doc.contains("- Model: `gemma3:4b`"))
        #expect(doc.contains("## You"))
        #expect(doc.contains("> Integral of x^2"))
        #expect(doc.contains("Explain the integral."))
        #expect(doc.contains("## gemma3:4b"))
        #expect(doc.contains("The antiderivative is $x^3 / 3 + C$."))
    }

    @Test func modelPullStateSpeedAndETAFormatting() {
        let state = ModelPullState(
            modelName: "gemma4:e4b",
            status: "downloading",
            completedBytes: 50 * 1024 * 1024,
            totalBytes: 150 * 1024 * 1024,
            bytesPerSecond: 10 * 1024 * 1024
        )
        let formatted = state.formattedSpeedAndETA
        #expect(formatted != nil)
        #expect(formatted?.contains("/s") == true)
        #expect(formatted?.contains("left") == true)

        let idle = ModelPullState(modelName: "gemma4:e4b", status: "pulling", completedBytes: 0, totalBytes: 0)
        #expect(idle.formattedSpeedAndETA == nil)
    }

    @Test func backgroundGenerationContinuesAcrossConversationSwitch() async throws {
        let server = try LoopbackMockHTTPServer()
        defer { server.stop() }

        server.enqueueResponse(chunks: [
            "{\"model\":\"test-model\",\"message\":{\"role\":\"assistant\",\"thinking\":\"Step 1 \"},\"done\":false}\n",
            "{\"model\":\"test-model\",\"message\":{\"role\":\"assistant\",\"content\":\"Alpha \"},\"done\":false}\n",
            "{\"model\":\"test-model\",\"message\":{\"role\":\"assistant\",\"content\":\"Omega\"},\"done\":true}\n"
        ], delayBetweenChunksMs: 80)

        server.enqueueResponse(chunks: [
            "{\"model\":\"test-model\",\"message\":{\"role\":\"assistant\",\"content\":\"Beta \"},\"done\":false}\n",
            "{\"model\":\"test-model\",\"message\":{\"role\":\"assistant\",\"content\":\"Reply\"},\"done\":true}\n"
        ], delayBetweenChunksMs: 20)

        let store = try ChatStore(path: ":memory:")
        let client = OllamaClient(baseURL: URL(string: "http://127.0.0.1:\(server.port)")!)
        let suiteName = "ollamac.test.\(UUID().uuidString)"

        let (controller, convA, convB) = await MainActor.run {
            let defaults = UserDefaults(suiteName: suiteName)!
            let settingsStore = OllamaSettingsStore(defaults: defaults)
            let ctrl = ChatController(store: store, client: client, settingsStore: settingsStore)
            ctrl.selectedModelName = "test-model"
            let a = ctrl.createNewConversation(modelName: "test-model")
            let b = ctrl.createNewConversation(modelName: "test-model")
            ctrl.selectConversation(id: a.id)
            return (ctrl, a, b)
        }

        let taskA = Task { @MainActor in
            await controller.sendMessage(text: "Question A")
        }

        // Wait until Conversation A enters active generation.
        for _ in 0..<100 {
            let active = await MainActor.run { controller.isGenerating(conversationId: convA.id) }
            if active { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let isAGeneratingOnSwitch = await MainActor.run { () -> (Bool, Bool, Bool) in
            controller.selectConversation(id: convB.id)
            return (
                controller.isGenerating(conversationId: convA.id),
                controller.isGenerating(conversationId: convB.id),
                controller.isGenerating
            )
        }
        #expect(isAGeneratingOnSwitch.0 == true)
        #expect(isAGeneratingOnSwitch.1 == false)
        #expect(isAGeneratingOnSwitch.2 == false)

        // Start generating in Conversation B while Conversation A finishes in the background.
        let taskB = Task { @MainActor in
            await controller.sendMessage(text: "Question B")
        }

        await taskA.value
        await taskB.value

        let stateWhileOnB = await MainActor.run {
            (
                controller.selectedConversationId,
                controller.messages,
                controller.hasAnyActiveGeneration
            )
        }
        #expect(stateWhileOnB.0 == convB.id)
        #expect(stateWhileOnB.1.count == 2)
        #expect(stateWhileOnB.1.first?.content == "Question B")
        #expect(stateWhileOnB.1.last?.content == "Beta Reply")
        #expect(stateWhileOnB.2 == false)

        let persistedA = try store.listMessages(conversationId: convA.id)
        #expect(persistedA.count == 2)
        #expect(persistedA.last?.content == "Alpha Omega")
        #expect(persistedA.last?.thinking == "Step 1 ")

        let persistedB = try store.listMessages(conversationId: convB.id)
        #expect(persistedB.count == 2)
        #expect(persistedB.last?.content == "Beta Reply")

        let messagesBackOnA = await MainActor.run { () -> [MessageRecord] in
            controller.selectConversation(id: convA.id)
            return controller.messages
        }
        #expect(messagesBackOnA.count == 2)
        #expect(messagesBackOnA.last?.content == "Alpha Omega")
    }

    @Test func visualMarkdownAndHtmlExportPreservesBubbles() async throws {
        let store = try ChatStore(path: ":memory:")
        let conv = ConversationRecord(id: "conv-vis", title: "Visual Chat", modelName: "gemma4:12b", createdAt: 1000, updatedAt: 2000)
        try store.upsertConversation(conv)
        try store.insertMessage(MessageRecord(
            id: "u-vis",
            conversationId: "conv-vis",
            role: "user",
            content: "Compare Swift actors and GCD.",
            modelName: "gemma4:12b",
            replyToMessageId: "a-prev",
            replyQuote: "Earlier point",
            createdAt: 1100,
            sequence: 1
        ))
        try store.insertMessage(MessageRecord(
            id: "a-vis",
            conversationId: "conv-vis",
            role: "assistant",
            content: "Actors isolate mutable state cleanly.",
            thinking: "Verify Swift 6 isolation semantics.",
            modelName: "gemma4:12b",
            createdAt: 1200,
            sequence: 2
        ))

        let (visualMd, htmlDoc) = await MainActor.run {
            let controller = ChatController(store: store)
            return (
                controller.exportConversationVisualMarkdown(id: "conv-vis"),
                controller.exportConversationHTML(id: "conv-vis")
            )
        }

        let md = try #require(visualMd)
        #expect(md.contains("# Visual Chat"))
        #expect(md.contains("#007AFF"))
        #expect(md.contains("#E9E9EB"))
        #expect(md.contains("justify-content: flex-end"))
        #expect(md.contains("justify-content: flex-start"))
        #expect(md.contains("gemma4:12b"))
        #expect(md.contains("Earlier point"))
        #expect(md.contains("Thought Process"))

        let html = try #require(htmlDoc)
        #expect(html.contains("<html"))
        #expect(html.contains("#007AFF"))
        #expect(html.contains("#E9E9EB"))
        #expect(html.contains("Actors isolate mutable state cleanly."))
    }

    @Test func oversizedAttachmentRejectedAndPerConversationDraftsIsolated() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tinyLimitProcessor = AttachmentProcessor(
            storageDirectory: tempDir.appendingPathComponent("store", isDirectory: true),
            maxDocumentBytes: 10
        )
        let bigTextURL = tempDir.appendingPathComponent("notes.txt")
        try Data("This file definitely exceeds ten bytes.".utf8).write(to: bigTextURL)

        var caughtTooLarge = false
        do {
            _ = try await tinyLimitProcessor.process(url: bigTextURL)
        } catch AttachmentError.fileTooLarge(let name, _, _) {
            caughtTooLarge = (name == "notes.txt")
        }
        #expect(caughtTooLarge)

        let store = try ChatStore(path: ":memory:")
        let suiteName = "ollamac.test.\(UUID().uuidString)"
        let (draftA, draftB, webA, webB) = await MainActor.run {
            let defaults = UserDefaults(suiteName: suiteName)!
            let settingsStore = OllamaSettingsStore(defaults: defaults)
            let ctrl = ChatController(store: store, settingsStore: settingsStore)
            let a = ctrl.createNewConversation(modelName: "qwen3")
            let b = ctrl.createNewConversation(modelName: "gemma4")
            ctrl.setDraftText("Draft for A", for: a.id)
            ctrl.setDraftText("Draft for B", for: b.id)
            ctrl.setWebAccessEnabled(true, for: a.id)
            ctrl.setWebAccessEnabled(false, for: b.id)
            return (
                ctrl.draftText(for: a.id),
                ctrl.draftText(for: b.id),
                ctrl.isWebAccessEnabled(for: a.id),
                ctrl.isWebAccessEnabled(for: b.id)
            )
        }
        #expect(draftA == "Draft for A")
        #expect(draftB == "Draft for B")
        #expect(webA == true)
        #expect(webB == false)
    }

    @Test func webSearchParsersAndQueryHelpers() {
        let sampleRSS = """
        <?xml version="1.0" encoding="utf-8" ?>
        <rss version="2.0"><channel>
          <item>
            <title>Apple announces &amp; releases update</title>
            <link>https://example.com/news</link>
            <description>Summary with &lt;b&gt;bold&lt;/b&gt; text.</description>
          </item>
        </channel></rss>
        """
        let rssItems = OllamaWebSearch.parseRSSItems(data: Data(sampleRSS.utf8))
        #expect(rssItems.count == 1)
        #expect(rssItems[0].title == "Apple announces & releases update")
        #expect(rssItems[0].url == "https://example.com/news")
        #expect(rssItems[0].snippet == "Summary with bold text.")

        let sampleWiki = """
        {"query":{"search":[{"title":"iPhone 18 Pro","snippet":"The <span class=\\"searchmatch\\">iPhone</span> 18 Pro is a smartphone."}]}}
        """
        let wikiItems = OllamaWebSearch.parseWikipediaSearchJSON(Data(sampleWiki.utf8))
        #expect(wikiItems.count == 1)
        #expect(wikiItems[0].title == "iPhone 18 Pro")
        #expect(wikiItems[0].snippet == "The iPhone 18 Pro is a smartphone.")

        let derived = OllamaWebSearch.deriveSearchQuery(from: "and the price?", recentUserMessages: ["Tell me about iPhone 18 Pro"])
        #expect(derived.lowercased().contains("iphone 18 pro"))
        #expect(OllamaWebSearch.shouldSearchForNonToolModel(for: "hi") == false)
        #expect(OllamaWebSearch.shouldSearchForNonToolModel(for: "Try again") == false)
        #expect(OllamaWebSearch.shouldSearchForNonToolModel(for: "Explain recursion briefly.") == false)
        #expect(OllamaWebSearch.shouldSearchForNonToolModel(for: "What is the weather in Tokyo today?") == true)
        #expect(OllamaWebSearch.shouldSearchForNonToolModel(for: "Check https://ollama.com please") == true)
    }

    @Test func streamingToolCallsSystemOrderingAndWebGating() async throws {
        let server = try LoopbackMockHTTPServer()
        defer { server.stop() }

        // 1. Direct OllamaClient.streamChat decoding of streaming tool_calls
        server.enqueueResponse(
            chunks: [
                "{\"model\":\"gemma4:12b\",\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[{\"id\":\"call_1\",\"function\":{\"index\":0,\"name\":\"web_search\",\"arguments\":{\"query\":\"Tokyo weather today\"}}}]},\"done\":false}\n",
                "{\"model\":\"gemma4:12b\",\"message\":{\"role\":\"assistant\",\"content\":\"\"},\"done\":true,\"done_reason\":\"stop\"}\n"
            ],
            delayBetweenChunksMs: 0
        )

        let client = OllamaClient(host: "http://127.0.0.1:\(server.port)")
        var decodedCalls: [OllamaToolCall] = []
        for try await event in client.streamChat(
            model: "gemma4:12b",
            messages: [OllamaChatMessage(role: "user", content: "Weather in Tokyo?")],
            tools: OllamaWebSearch.ollamaToolDefinitions
        ) {
            if case .toolCalls(let calls) = event {
                decodedCalls.append(contentsOf: calls)
            }
        }
        #expect(decodedCalls.count == 1)
        #expect(decodedCalls[0].name == "web_search")
        #expect(decodedCalls[0].stringArgument("query") == "Tokyo weather today")

        // 2. ChatController with tool-capable model + Web ON + System Instructions set:
        //    - Uses deterministic route handlers so parallel /api/tags + /api/ps never race.
        //    - When model replies directly without calling web tools, webSources stays empty!
        //    - Outgoing /api/chat payload has ONLY ONE role=system at index 0, BEFORE role=user.
        server.clearRecordedRequests()
        server.setJSONRoute(
            path: "/api/tags",
            body: "{\"models\":[{\"name\":\"gemma4:12b\",\"digest\":\"sha256:g4\",\"size\":1000,\"details\":{\"family\":\"gemma4\",\"parameter_size\":\"12B\",\"quantization_level\":\"Q4\"}}]}"
        )
        server.setJSONRoute(
            path: "/api/show",
            body: "{\"capabilities\":[\"completion\",\"tools\",\"thinking\"]}"
        )
        server.setJSONRoute(
            path: "/api/ps",
            body: "{\"models\":[]}"
        )
        server.enqueueResponse(
            chunks: [
                "{\"model\":\"gemma4:12b\",\"message\":{\"role\":\"assistant\",\"content\":\"Hello directly without searching!\"},\"done\":true,\"done_reason\":\"stop\"}\n"
            ],
            delayBetweenChunksMs: 0
        )

        let store = try ChatStore(path: ":memory:")
        let suiteName = "ollamac.tooltest.\(UUID().uuidString)"
        let (controller, convId) = await MainActor.run { () -> (ChatController, String) in
            let defaults = UserDefaults(suiteName: suiteName)!
            let settings = OllamaSettingsStore(defaults: defaults)
            settings.generation.systemPrompt = "Keep answers crisp."
            let ctrl = ChatController(store: store, client: client, settingsStore: settings)
            let conv = ctrl.createNewConversation(modelName: "gemma4:12b")
            ctrl.setWebAccessEnabled(true, for: conv.id)
            ctrl.selectConversation(id: conv.id)
            return (ctrl, conv.id)
        }

        await controller.refreshModels()
        await controller.sendMessage(text: "Explain recursion briefly.", conversationId: convId)

        let (msgs, storedSources) = await MainActor.run {
            (controller.messages, controller.webSourcesByMessageId)
        }
        let assistantMsg = try #require(msgs.last(where: { $0.role == "assistant" }))
        #expect(assistantMsg.content == "Hello directly without searching!")
        #expect((storedSources[assistantMsg.id] ?? []).isEmpty)

        let recorded = server.recordedRequests()
        let chatBodyStr = try #require(recorded.last(where: { $0.path == "/api/chat" })?.body)
        let chatJSON = try #require(JSONSerialization.jsonObject(with: Data(chatBodyStr.utf8)) as? [String: Any])
        let sentTools = try #require(chatJSON["tools"] as? [[String: Any]])
        #expect(sentTools.count == 2)
        let sentMessages = try #require(chatJSON["messages"] as? [[String: Any]])
        #expect(sentMessages.count == 2)
        #expect(sentMessages[0]["role"] as? String == "system")
        #expect(sentMessages[1]["role"] as? String == "user")
        let sysContent = try #require(sentMessages[0]["content"] as? String)
        #expect(sysContent.contains("Keep answers crisp."))
        #expect(sysContent.contains("web_search"))

        // 3. Persistence round-trip for persisted web sources in ChatStore
        let item = WebSearchResultItem(
            title: "Swift Evolution",
            url: "https://swift.org",
            snippet: "Official Swift documentation.",
            sourceKind: "Web"
        )
        let encoded = String(data: try JSONEncoder().encode([item]), encoding: .utf8) ?? ""
        try store.updateMessageWebSources(id: assistantMsg.id, webSourcesJSON: encoded)
        await MainActor.run {
            controller.selectConversation(id: convId)
        }
        let reloadedSources = await MainActor.run {
            controller.webSourcesByMessageId[assistantMsg.id] ?? []
        }
        #expect(reloadedSources.count == 1)
        #expect(reloadedSources[0].url == "https://swift.org")
    }

    @Test func visualMarkdownExportClosesDetailsOutsideAnswerAndPreservesPreview() async throws {
        let store = try ChatStore(path: ":memory:")
        let suiteName = "ollamac.exporttest.\(UUID().uuidString)"
        let exported: String = try await MainActor.run {
            let defaults = UserDefaults(suiteName: suiteName)!
            let ctrl = ChatController(store: store, settingsStore: OllamaSettingsStore(defaults: defaults))
            let conv = ctrl.createNewConversation(modelName: "gemma4:12b")

            try store.insertMessage(MessageRecord(
                conversationId: conv.id,
                role: "user",
                content: "How does gravity work?",
                modelName: "",
                createdAt: 1000,
                sequence: 1
            ))
            try store.insertMessage(MessageRecord(
                conversationId: conv.id,
                role: "assistant",
                content: "<think>Check equation:\n```swift\nlet g = 9.81\n</think>\nGravity curves spacetime around mass.",
                thinking: "",
                modelName: "gemma4:12b",
                createdAt: 1001,
                sequence: 2
            ))
            try store.insertMessage(MessageRecord(
                conversationId: conv.id,
                role: "assistant",
                content: "Final visible conclusion.",
                thinking: "Internal note with unclosed fence:\n```python\nx = 1",
                modelName: "gemma4:12b",
                createdAt: 1002,
                sequence: 3
            ))

            guard let md = ctrl.exportConversationVisualMarkdown(id: conv.id) else {
                throw CancellationError()
            }
            return md
        }

        // Verify no 4-space indented HTML tags that CommonMark would turn into code blocks
        for line in exported.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("<details") || trimmed.hasPrefix("</details>") || trimmed.hasPrefix("<summary") {
                #expect(!line.hasPrefix("    "))
            }
        }

        let detailsRange = try #require(exported.range(of: "</details>", options: .backwards))
        let answerRange = try #require(exported.range(of: "Final visible conclusion."))
        #expect(answerRange.lowerBound > detailsRange.upperBound)
        #expect(exported.contains("Gravity curves spacetime around mass."))
        #expect(!exported.contains("<think>"))

        // Verify SQLite last_preview skips leading <think> block and preserves visible formatting
        let convs = try store.listConversations()
        #expect(convs.count == 1)
        let msgForPreview = MessageRecord(
            conversationId: convs[0].id,
            role: "assistant",
            content: "<think>Hidden chain of thought</think>\nHere is **important** `code`!",
            modelName: "gemma4:12b",
            createdAt: 1003,
            sequence: 4
        )
        try store.insertMessage(msgForPreview)
        let updatedConvs = try store.listConversations()
        #expect(updatedConvs[0].lastPreview == "Here is **important** `code`!")
    }

    @Test func webSearchRelevanceFilteringAndDuckDuckGoParsing() {
        let items = [
            WebSearchResultItem(
                title: "Elijah Higgins - Wikipedia",
                url: "https://en.wikipedia.org/wiki/Elijah_Higgins",
                snippet: "Elijah Higgins is an American football tight end for the Arizona Cardinals.",
                sourceKind: "Web"
            ),
            WebSearchResultItem(
                title: "2026 Ford Mustang Dark Horse specs and track review",
                url: "https://example.com/mustang",
                snippet: "The 2026 Ford Mustang Dark Horse features a naturally aspirated 5.0L V8.",
                sourceKind: "News"
            ),
            WebSearchResultItem(
                title: "American Idol season finale recap",
                url: "https://example.com/idol",
                snippet: "Singers competed for the championship title.",
                sourceKind: "News"
            )
        ]

        let filtered = OllamaWebSearch.filterByRelevance(items: items, query: "2026 Ford Mustang")
        #expect(filtered.count == 1)
        #expect(filtered[0].url == "https://example.com/mustang")

        let ddgSample = """
        {
          "Heading": "Ollama",
          "AbstractText": "Ollama is a tool for running large language models locally.",
          "AbstractURL": "https://ollama.com",
          "RelatedTopics": [
            {"Text": "Llama 3 - Open-weights language model by Meta.", "FirstURL": "https://example.com/llama3"}
          ]
        }
        """
        let ddgItems = OllamaWebSearch.parseDuckDuckGoJSON(Data(ddgSample.utf8))
        #expect(ddgItems.count == 2)
        #expect(ddgItems[0].title == "Ollama")
        #expect(ddgItems[0].url == "https://ollama.com")
        #expect(ddgItems[1].sourceKind == "Knowledge")
    }

    // MARK: - Test Fixtures

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ollamac_kit_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeSyntheticPNG(to url: URL, width: Int, height: Int) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.9, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    private func writeSyntheticPDF(to url: URL, text: String) throws {
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        let ctx = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        let nsStr = text as NSString
        let attr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 18)
        ]
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        nsStr.draw(at: CGPoint(x: 36, y: 120), withAttributes: attr)
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
    }

    private func writeSyntheticMP4(
        to url: URL,
        width: Int,
        height: Int,
        frameCount: Int,
        fps: Int32
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for frameIdx in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var pixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                nil,
                &pixelBuffer
            )
            #expect(status == kCVReturnSuccess)
            if let pb = pixelBuffer {
                CVPixelBufferLockBaseAddress(pb, [])
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
                    memset(base, Int32((frameIdx * 20) & 0xFF), bytesPerRow * height)
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                let pts = CMTime(value: Int64(frameIdx), timescale: fps)
                adaptor.append(pb, withPresentationTime: pts)
            }
        }

        input.markAsFinished()
        await withCheckedContinuation { cont in
            writer.finishWriting {
                cont.resume()
            }
        }
        #expect(writer.status == .completed)
    }

    private func locateBuiltWatchdog() -> URL? {
        let fm = FileManager.default
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidates = [
            packageRoot.appendingPathComponent(".build/debug/OllamaWatchdog"),
            packageRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/OllamaWatchdog"),
            packageRoot.appendingPathComponent(".build/x86_64-apple-macosx/debug/OllamaWatchdog")
        ]
        return candidates.first(where: { fm.isExecutableFile(atPath: $0.path) })
    }
}

/// Minimal in-process loopback HTTP/1.1 mock server for chunked NDJSON tests.
private final class LoopbackMockHTTPServer: @unchecked Sendable {
    struct RecordedRequest: Sendable {
        let path: String
        let body: String
    }

    private enum QueuedResponse {
        case chunked(chunks: [String], delayMs: Int)
        case json(body: String)
    }

    let port: UInt16
    private let listenFD: Int32
    private let lock = NSLock()
    private var queued: [QueuedResponse] = []
    private var jsonRoutes: [String: String] = [:]
    private var capturedRequests: [RecordedRequest] = []
    private var stopped = false
    private var thread: Thread?

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(.EIO)
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRC == 0, Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EADDRINUSE)
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.getsockname(fd, saPtr, &len)
            }
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)

        let t = Thread { [weak self] in
            self?.acceptLoop()
        }
        t.start()
        self.thread = t
    }

    func enqueueResponse(chunks: [String], delayBetweenChunksMs: Int) {
        lock.lock()
        queued.append(.chunked(chunks: chunks, delayMs: delayBetweenChunksMs))
        lock.unlock()
    }

    func enqueueJSONResponse(_ body: String) {
        lock.lock()
        queued.append(.json(body: body))
        lock.unlock()
    }

    func setJSONRoute(path: String, body: String) {
        lock.lock()
        jsonRoutes[path] = body
        lock.unlock()
    }

    func clearRecordedRequests() {
        lock.lock()
        capturedRequests.removeAll()
        lock.unlock()
    }

    func recordedRequests() -> [RecordedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return capturedRequests
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        Darwin.close(listenFD)
    }

    private func readRequest(from clientFD: Int32) -> RecordedRequest {
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var rawData = Data()
        var headerEndOffset: Int?
        var contentLength = 0
        var buf = [UInt8](repeating: 0, count: 8192)
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])

        while true {
            let n = Darwin.recv(clientFD, &buf, buf.count, 0)
            if n <= 0 { break }
            rawData.append(contentsOf: buf[0..<n])
            if headerEndOffset == nil, let range = rawData.range(of: sep) {
                headerEndOffset = range.upperBound
                let headerStr = String(data: rawData[..<range.lowerBound], encoding: .utf8) ?? ""
                for line in headerStr.components(separatedBy: "\r\n") {
                    if line.lowercased().hasPrefix("content-length:") {
                        let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                        contentLength = Int(val) ?? 0
                    }
                }
            }
            if let end = headerEndOffset, rawData.count >= end + contentLength {
                break
            }
        }

        let headerText = headerEndOffset.flatMap { String(data: rawData[..<$0], encoding: .utf8) } ?? ""
        let firstLine = headerText.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.components(separatedBy: " ")
        let path = parts.count >= 2 ? parts[1] : ""
        let body: String
        if let end = headerEndOffset, end < rawData.count {
            let bodyEnd = min(rawData.count, end + contentLength)
            body = String(data: rawData[end..<bodyEnd], encoding: .utf8) ?? ""
        } else {
            body = ""
        }
        return RecordedRequest(path: path, body: body)
    }

    private func acceptLoop() {
        signal(SIGPIPE, SIG_IGN)
        while true {
            lock.lock()
            let isStopped = stopped
            lock.unlock()
            if isStopped { break }

            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                break
            }

            let req = readRequest(from: clientFD)
            lock.lock()
            capturedRequests.append(req)
            let next: QueuedResponse
            if let routeBody = jsonRoutes[req.path] {
                next = .json(body: routeBody)
            } else {
                next = queued.isEmpty ? .chunked(chunks: ["{\"done\":true}\n"], delayMs: 0) : queued.removeFirst()
            }
            lock.unlock()

            switch next {
            case .chunked(let chunks, let delayMs):
                let header = "HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
                sendAll(fd: clientFD, string: header)

                for chunk in chunks {
                    let hexLen = String(chunk.utf8.count, radix: 16)
                    sendAll(fd: clientFD, string: "\(hexLen)\r\n\(chunk)\r\n")
                    if delayMs > 0 {
                        usleep(useconds_t(delayMs * 1000))
                    }
                }
                sendAll(fd: clientFD, string: "0\r\n\r\n")
            case .json(let body):
                let bodyLen = body.utf8.count
                let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(bodyLen)\r\nConnection: close\r\n\r\n"
                sendAll(fd: clientFD, string: header + body)
            }
            Darwin.close(clientFD)
        }
    }

    private func sendAll(fd: Int32, string: String) {
        let data = Array(string.utf8)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}
