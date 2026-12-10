import Foundation
import Testing
@testable import OllamaKit

@Suite struct CoreStreamTests {
    @Test func fastBase64ParityAndRoundTrip() {
        let lengths = [0, 1, 2, 3, 4, 5, 17, 1024, 65537]
        for length in lengths {
            var bytes = [UInt8](repeating: 0, count: length)
            for i in 0..<length {
                bytes[i] = UInt8((i * 131 + 17) & 0xFF)
            }
            let data = Data(bytes)
            let encoded = FastBase64.encode(data)
            #expect(encoded == data.base64EncodedString())

            let decoded = FastBase64.decode(encoded)
            #expect(decoded == data)
        }

        // Whitespace tolerance & invalid input rejection
        #expect(FastBase64.decode("SGVs\nbG8=\r\n") == Data("Hello".utf8))
        #expect(FastBase64.decode("!!!") == nil)
        #expect(FastBase64.decode("ABC") == nil)
    }

    @Test func ndjsonOneByteStreamingChatPullAndErrors() {
        let streamLines = [
            #"{"model":"qwen3","message":{"role":"assistant","content":"","thinking":"Let me check \uD83D\uDE80"},"done":false}"#,
            #"{"model":"qwen3","message":{"role":"assistant","content":"Hello \"world\"\nLine 2"},"done":false}"#,
            #"{"model":"qwen3","message":{"role":"assistant","content":""},"done":true,"done_reason":"stop","eval_count":42,"eval_duration":123456}"#,
            #"{"status":"downloading digestname","digest":"sha256:1234","total":1000,"completed":500}"#,
            #"{"error":"model 'nope' not found"}"#
        ]
        let payload = streamLines.joined(separator: "\r\n") + "\r\n"

        let parser = NDJSONStreamParser()
        var events: [OllamaStreamEvent] = []
        for byte in Data(payload.utf8) {
            events.append(contentsOf: parser.feed(Data([byte])))
        }
        events.append(contentsOf: parser.finish())

        #expect(events.count == 5)
        #expect(events[0] == .chatDelta(
            content: "",
            thinking: "Let me check 🚀",
            done: false,
            doneReason: "",
            evalCount: 0,
            evalDuration: 0
        ))
        #expect(events[1] == .chatDelta(
            content: "Hello \"world\"\nLine 2",
            thinking: "",
            done: false,
            doneReason: "",
            evalCount: 0,
            evalDuration: 0
        ))
        #expect(events[2] == .chatDelta(
            content: "",
            thinking: "",
            done: true,
            doneReason: "stop",
            evalCount: 42,
            evalDuration: 123456
        ))
        #expect(events[3] == .pullProgress(
            status: "downloading digestname",
            digest: "sha256:1234",
            completed: 500,
            total: 1000
        ))
        #expect(events[4] == .error("model 'nope' not found"))

        // Trailing line without newline should flush on finish()
        parser.reset()
        #expect(parser.feed(#"{"message":{"content":"tail"},"done":true}"#).isEmpty)
        let flushed = parser.finish()
        #expect(flushed == [
            .chatDelta(content: "tail", thinking: "", done: true, doneReason: "", evalCount: 0, evalDuration: 0)
        ])
    }

    @Test func incrementalMarkdownLexerBlocksAndStability() {
        let lexer = IncrementalMarkdownParser()

        // Stream a response token-by-token, including <think> split across chunks.
        let tokens = [
            "<thi",
            "nk>Step 1: verify\nStep 2: respond</th",
            "ink>",
            "## Summary\n",
            "\n",
            "First paragraph line 1.\n",
            "First paragraph line 2.\n",
            "\n",
            "```swift\n",
            "let x = 42\n",
            "print(x)\n",
            "```\n",
            "\n",
            "> Quoted note\n",
            "\n",
            "- Alpha\n",
            "- Beta\n",
            "\n",
            "1. One\n",
            "2. Two\n",
            "\n",
            "---\n"
        ]

        var snapshotAfterParagraph: [MarkdownBlock] = []
        for (idx, tok) in tokens.enumerated() {
            lexer.append(tok)
            if idx == 7 {
                // Capture ID & version of already-finalized blocks (thinking, heading, paragraph)
                snapshotAfterParagraph = lexer.blocks
            }
        }
        lexer.finish()

        let finalBlocks = lexer.blocks
        #expect(finalBlocks.count == 8)

        // Finalized blocks captured mid-stream must retain exact same id & version at the end!
        #expect(snapshotAfterParagraph.count == 3)
        for i in 0..<3 {
            #expect(finalBlocks[i].id == snapshotAfterParagraph[i].id)
            #expect(finalBlocks[i].version == snapshotAfterParagraph[i].version)
            #expect(finalBlocks[i].isClosed == true)
        }

        #expect(finalBlocks[0].kind == .thinking)
        #expect(finalBlocks[0].text == "Step 1: verify\nStep 2: respond")

        #expect(finalBlocks[1].kind == .heading)
        #expect(finalBlocks[1].headingLevel == 2)
        #expect(finalBlocks[1].text == "Summary")

        #expect(finalBlocks[2].kind == .paragraph)
        #expect(finalBlocks[2].text == "First paragraph line 1.\nFirst paragraph line 2.")

        #expect(finalBlocks[3].kind == .codeBlock)
        #expect(finalBlocks[3].language == "swift")
        #expect(finalBlocks[3].isClosed == true)
        #expect(finalBlocks[3].text == "let x = 42\nprint(x)")

        #expect(finalBlocks[4].kind == .blockquote)
        #expect(finalBlocks[4].text == "Quoted note")

        #expect(finalBlocks[5].kind == .bulletList)
        #expect(finalBlocks[5].text == "- Alpha\n- Beta")

        #expect(finalBlocks[6].kind == .orderedList)
        #expect(finalBlocks[6].text == "1. One\n2. Two")

        #expect(finalBlocks[7].kind == .horizontalRule)
    }

    @Test func nativeThinkingChannelTransitionsCleanlyToBody() {
        let lexer = IncrementalMarkdownParser()
        lexer.appendThinking("Analyzing prompt...")
        lexer.appendThinking(" Ready.")
        lexer.append("Here is your answer.")
        lexer.finish()

        let blocks = lexer.blocks
        #expect(blocks.count == 2)
        #expect(blocks[0].kind == .thinking)
        #expect(blocks[0].isClosed == true)
        #expect(blocks[0].text == "Analyzing prompt... Ready.")

        #expect(blocks[1].kind == .paragraph)
        #expect(blocks[1].isClosed == true)
        #expect(blocks[1].text == "Here is your answer.")
    }

    @Test func displayMathBlocksStreamSingleAndMultiLineCleanly() {
        let lexer = IncrementalMarkdownParser()
        let stream = """
        Consider the formula:

        $$
        x = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}
        $$

        And Euler's identity:

        \\[ e^{i\\pi} + 1 = 0 \\]

        Done.
        """
        for byte in stream.utf8 {
            lexer.append(String(decoding: [byte], as: UTF8.self))
        }
        lexer.finish()

        let blocks = lexer.blocks
        #expect(blocks.count == 5)
        #expect(blocks[0].kind == .paragraph)
        #expect(blocks[1].kind == .mathBlock)
        #expect(blocks[1].isClosed == true)
        #expect(blocks[1].text == "x = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}")
        #expect(blocks[2].kind == .paragraph)
        #expect(blocks[3].kind == .mathBlock)
        #expect(blocks[3].isClosed == true)
        #expect(blocks[3].text == "e^{i\\pi} + 1 = 0")
        #expect(blocks[4].kind == .paragraph)
    }
}
