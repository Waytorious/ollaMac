import CoreStream
import Foundation

// MARK: - Fast Base64

public enum FastBase64 {
    public static func encode(_ data: Data) -> String {
        if data.isEmpty {
            return ""
        }
        let encodedLen = ollamac_base64_encoded_size(data.count)
        var out = [CChar](repeating: 0, count: encodedLen + 1)
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            _ = ollamac_base64_encode(base, data.count, &out, out.count)
        }
        return String(cString: out)
    }

    public static func decode(_ string: String) -> Data? {
        if string.isEmpty {
            return Data()
        }
        return string.withCString { cPtr in
            let inputLen = strlen(cPtr)
            let maxOut = ((inputLen + 3) / 4) * 3 + 1
            var out = [UInt8](repeating: 0, count: maxOut)
            var written = 0
            let rc = ollamac_base64_decode(cPtr, inputLen, &out, out.count, &written)
            guard rc == 0 else {
                return nil
            }
            return Data(out.prefix(written))
        }
    }
}

// MARK: - NDJSON Stream Parser

public enum OllamaStreamEvent: Equatable, Sendable {
    case chatDelta(
        content: String,
        thinking: String,
        done: Bool,
        doneReason: String,
        evalCount: Int64,
        evalDuration: Int64
    )
    case toolCalls([OllamaToolCall])
    case pullProgress(
        status: String,
        digest: String,
        completed: Int64,
        total: Int64
    )
    case error(String)
}

private final class EventCollector {
    var events: [OllamaStreamEvent] = []
}

private let ndjsonEventTrampoline: ollamac_ndjson_callback_t = { evPtr, userData in
    guard let evPtr, let userData else { return }
    let collector = Unmanaged<EventCollector>.fromOpaque(userData).takeUnretainedValue()
    let ev = evPtr.pointee

    switch ev.kind {
    case OLLAMAC_EVENT_ERROR:
        let message = ev.error.map { String(cString: $0) } ?? "Unknown stream error"
        collector.events.append(.error(message))
    case OLLAMAC_EVENT_PULL_PROGRESS:
        let status = ev.status.map { String(cString: $0) } ?? ""
        let digest = ev.digest.map { String(cString: $0) } ?? ""
        collector.events.append(.pullProgress(
            status: status,
            digest: digest,
            completed: ev.completed,
            total: ev.total
        ))
    default:
        let content = ev.content.map { String(cString: $0) } ?? ""
        let thinking = ev.thinking.map { String(cString: $0) } ?? ""
        let doneReason = ev.done_reason.map { String(cString: $0) } ?? ""
        collector.events.append(.chatDelta(
            content: content,
            thinking: thinking,
            done: ev.done != 0,
            doneReason: doneReason,
            evalCount: ev.eval_count,
            evalDuration: ev.eval_duration
        ))
    }
}

public final class NDJSONStreamParser {
    private let handle: OpaquePointer

    public init() {
        self.handle = ollamac_ndjson_create()
    }

    deinit {
        ollamac_ndjson_destroy(handle)
    }

    public func reset() {
        ollamac_ndjson_reset(handle)
    }

    public func feed(_ data: Data) -> [OllamaStreamEvent] {
        guard !data.isEmpty else { return [] }
        let collector = EventCollector()
        let userData = Unmanaged.passUnretained(collector).toOpaque()
        data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: CChar.self).baseAddress else { return }
            _ = ollamac_ndjson_feed(handle, ptr, data.count, ndjsonEventTrampoline, userData)
        }
        return collector.events
    }

    public func feed(_ string: String) -> [OllamaStreamEvent] {
        feed(Data(string.utf8))
    }

    public func finish() -> [OllamaStreamEvent] {
        let collector = EventCollector()
        let userData = Unmanaged.passUnretained(collector).toOpaque()
        _ = ollamac_ndjson_finish(handle, ndjsonEventTrampoline, userData)
        return collector.events
    }
}

// MARK: - Incremental Markdown + Thinking Lexer

public enum MarkdownBlockKind: Int, Equatable, Sendable {
    case paragraph = 1
    case heading = 2
    case codeBlock = 3
    case blockquote = 4
    case bulletList = 5
    case orderedList = 6
    case horizontalRule = 7
    case thinking = 8
    case mathBlock = 9
}

public struct MarkdownBlock: Identifiable, Equatable, Sendable {
    public let id: UInt64
    public let version: UInt32
    public let kind: MarkdownBlockKind
    public let headingLevel: Int
    public let isClosed: Bool
    public let language: String
    public let text: String
}

public final class IncrementalMarkdownParser {
    private let handle: OpaquePointer

    public init() {
        self.handle = ollamac_md_create()
    }

    deinit {
        ollamac_md_destroy(handle)
    }

    public func reset() {
        ollamac_md_reset(handle)
    }

    public func append(_ text: String) {
        guard !text.isEmpty else { return }
        text.withCString { ptr in
            ollamac_md_append(handle, ptr, strlen(ptr))
        }
    }

    public func appendThinking(_ thinking: String) {
        guard !thinking.isEmpty else { return }
        thinking.withCString { ptr in
            ollamac_md_append_thinking(handle, ptr, strlen(ptr))
        }
    }

    public func finish() {
        ollamac_md_finish(handle)
    }

    public var blocks: [MarkdownBlock] {
        let count = ollamac_md_block_count(handle)
        guard count > 0 else { return [] }
        var result: [MarkdownBlock] = []
        result.reserveCapacity(count)

        for idx in 0..<count {
            var raw = ollamac_md_block_t()
            guard ollamac_md_get_block(handle, idx, &raw) == 0 else { continue }
            let kind = MarkdownBlockKind(rawValue: Int(raw.kind.rawValue)) ?? .paragraph
            let lang = raw.language.map { String(cString: $0) } ?? ""
            let text = raw.text.map { String(cString: $0) } ?? ""
            result.append(MarkdownBlock(
                id: raw.id,
                version: raw.version,
                kind: kind,
                headingLevel: Int(raw.heading_level),
                isClosed: raw.is_closed != 0,
                language: lang,
                text: text
            ))
        }
        return result
    }
}
