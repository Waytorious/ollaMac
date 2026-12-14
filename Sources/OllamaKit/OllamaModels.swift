import Foundation

public enum AttachmentKind: String, Equatable, Sendable, CaseIterable {
    case image
    case video
    case document
}

public enum AttachmentSupportStatus: Equatable, Sendable {
    case supported
    case unsupported(reason: String)

    public var isSupported: Bool {
        if case .supported = self { return true }
        return false
    }

    public var reason: String? {
        if case .unsupported(let reason) = self { return reason }
        return nil
    }
}

public struct OllamaModelInfo: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let size: Int64
    public let digest: String
    public let modifiedAt: String
    public let parameterSize: String
    public let quantizationLevel: String
    public let family: String
    public var capabilities: ModelCapabilityRecord

    public init(
        name: String,
        size: Int64,
        digest: String,
        modifiedAt: String,
        parameterSize: String = "",
        quantizationLevel: String = "",
        family: String = "",
        capabilities: ModelCapabilityRecord
    ) {
        self.name = name
        self.size = size
        self.digest = digest
        self.modifiedAt = modifiedAt
        self.parameterSize = parameterSize
        self.quantizationLevel = quantizationLevel
        self.family = family
        self.capabilities = capabilities
    }

    public var displayName: String {
        if name.hasSuffix(":latest") {
            return String(name.dropLast(":latest".count))
        }
        return name
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    public var supportsImages: Bool {
        capabilities.supportsVision && !capabilities.isEmbeddingOnly
    }

    public var supportsVideos: Bool {
        capabilities.supportsVision && !capabilities.isEmbeddingOnly
    }

    public var supportsDocuments: Bool {
        !capabilities.isEmbeddingOnly
    }

    public var isChatCapable: Bool {
        !capabilities.isEmbeddingOnly
    }

    public func supportStatus(for kind: AttachmentKind) -> AttachmentSupportStatus {
        if capabilities.isEmbeddingOnly {
            return .unsupported(reason: "\(displayName) is an embedding model and cannot chat.")
        }
        switch kind {
        case .image:
            return supportsImages
                ? .supported
                : .unsupported(reason: "\(displayName) doesn't support images.")
        case .video:
            return supportsVideos
                ? .supported
                : .unsupported(reason: "\(displayName) doesn't support videos.")
        case .document:
            return .supported
        }
    }
}

public struct RunningModelInfo: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let size: Int64
    public let sizeVram: Int64
    public let digest: String
    public let expiresAt: String

    public init(
        name: String,
        size: Int64,
        sizeVram: Int64,
        digest: String,
        expiresAt: String
    ) {
        self.name = name
        self.size = size
        self.sizeVram = sizeVram
        self.digest = digest
        self.expiresAt = expiresAt
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .memory)
    }
}

public struct OllamaToolCall: Equatable, Sendable {
    public let id: String?
    public let index: Int?
    public let name: String
    public let argumentsJSON: String

    public init(id: String? = nil, index: Int? = nil, name: String, argumentsJSON: String = "{}") {
        self.id = id
        self.index = index
        self.name = name
        self.argumentsJSON = argumentsJSON
    }

    public func argumentsDictionary() -> [String: Any] {
        guard let data = argumentsJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    public func stringArgument(_ key: String) -> String? {
        let dict = argumentsDictionary()
        if let s = dict[key] as? String {
            return s
        }
        return nil
    }

    public func toPayloadDictionary() -> [String: Any] {
        var fn: [String: Any] = [
            "name": name,
            "arguments": argumentsDictionary()
        ]
        if let index {
            fn["index"] = index
        }
        var dict: [String: Any] = ["function": fn]
        if let id {
            dict["id"] = id
        }
        return dict
    }
}

public struct OllamaChatMessage: Equatable, Sendable {
    public let role: String
    public let content: String
    public let images: [String]
    public let toolCalls: [OllamaToolCall]
    public let toolName: String

    public init(
        role: String,
        content: String,
        images: [String] = [],
        toolCalls: [OllamaToolCall] = [],
        toolName: String = ""
    ) {
        self.role = role
        self.content = content
        self.images = images
        self.toolCalls = toolCalls
        self.toolName = toolName
    }
}

public struct PreparedAttachment: Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: AttachmentKind
    public let filename: String
    public let mimeType: String
    public let storageURL: URL
    public let byteSize: Int64
    public let width: Int
    public let height: Int
    public let durationMs: Int64
    public let extractedText: String
    public let base64Frames: [String]

    public init(
        id: String = UUID().uuidString,
        kind: AttachmentKind,
        filename: String,
        mimeType: String,
        storageURL: URL,
        byteSize: Int64,
        width: Int = 0,
        height: Int = 0,
        durationMs: Int64 = 0,
        extractedText: String = "",
        base64Frames: [String] = []
    ) {
        self.id = id
        self.kind = kind
        self.filename = filename
        self.mimeType = mimeType
        self.storageURL = storageURL
        self.byteSize = byteSize
        self.width = width
        self.height = height
        self.durationMs = durationMs
        self.extractedText = extractedText
        self.base64Frames = base64Frames
    }

    public func toRecord(messageId: String) -> AttachmentRecord {
        AttachmentRecord(
            id: id,
            messageId: messageId,
            kind: kind.rawValue,
            filename: filename,
            mimeType: mimeType,
            storagePath: storageURL.path,
            extractedText: extractedText,
            byteSize: byteSize,
            width: width,
            height: height,
            durationMs: durationMs
        )
    }
}

public struct CuratedModelOption: Identifiable, Equatable, Sendable {
    public enum Category: String, Equatable, Sendable, CaseIterable {
        case fast = "Fast & Light"
        case general = "Everyday Chat"
        case vision = "Vision & Media"
        case coding = "Coding"
        case reasoning = "Reasoning"
    }

    public var id: String { tag }
    public let tag: String
    public let title: String
    public let summary: String
    public let approximateSize: String
    public let category: Category
    public let supportsVision: Bool
    public let supportsThinking: Bool

    public init(
        tag: String,
        title: String,
        summary: String,
        approximateSize: String,
        category: Category,
        supportsVision: Bool = false,
        supportsThinking: Bool = false
    ) {
        self.tag = tag
        self.title = title
        self.summary = summary
        self.approximateSize = approximateSize
        self.category = category
        self.supportsVision = supportsVision
        self.supportsThinking = supportsThinking
    }
}

public enum OllamaModelCatalog {
    public static let recommended: [CuratedModelOption] = [
        CuratedModelOption(
            tag: "llama3.2:3b",
            title: "Llama 3.2 (3B)",
            summary: "Quick, responsive everyday chat with a small footprint.",
            approximateSize: "2.0 GB",
            category: .fast
        ),
        CuratedModelOption(
            tag: "gemma3:4b",
            title: "Gemma 3 (4B)",
            summary: "Compact multimodal model supporting text and images.",
            approximateSize: "3.3 GB",
            category: .vision,
            supportsVision: true
        ),
        CuratedModelOption(
            tag: "qwen2.5-vl:7b",
            title: "Qwen 2.5 VL (7B)",
            summary: "Strong visual understanding for photos, screenshots, and video frames.",
            approximateSize: "6.0 GB",
            category: .vision,
            supportsVision: true
        ),
        CuratedModelOption(
            tag: "qwen2.5-coder:7b",
            title: "Qwen 2.5 Coder (7B)",
            summary: "Focused on programming, debugging, and code review.",
            approximateSize: "4.7 GB",
            category: .coding
        ),
        CuratedModelOption(
            tag: "deepseek-r1:8b",
            title: "DeepSeek R1 (8B)",
            summary: "Step-by-step reasoning with visible thought process.",
            approximateSize: "4.9 GB",
            category: .reasoning,
            supportsThinking: true
        ),
        CuratedModelOption(
            tag: "llama3.1:8b",
            title: "Llama 3.1 (8B)",
            summary: "Balanced general-purpose assistant for writing and analysis.",
            approximateSize: "4.9 GB",
            category: .general
        )
    ]
}
