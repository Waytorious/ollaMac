import Foundation

public enum OllamaClientError: Error, LocalizedError, Equatable {
    case invalidURL
    case httpError(Int, String)
    case decodingFailed(String)
    case streamError(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid Ollama server URL."
        case .httpError(let code, let message):
            return message.isEmpty ? "Ollama HTTP error \(code)." : "Ollama error (\(code)): \(message)"
        case .decodingFailed(let message):
            return "Failed to decode Ollama response: \(message)"
        case .streamError(let message):
            return message
        case .networkError(let message):
            return message
        }
    }
}

public struct OllamaShowMetadata: Equatable, Sendable {
    public let capabilities: ModelCapabilityRecord
    public let rawJSON: Data
}

public enum OllamaCapabilityDetector {
    private static let visionFamilies: [String] = [
        "clip", "mllama", "qwen2vl", "qwen25vl", "llava",
        "gemma3", "pixtral", "minicpmv", "internvl", "bakllava", "moondream"
    ]

    private static let thinkingKeywords: [String] = [
        "deepseek-r1", "qwq", "qwen3", "openthinker", "r1-"
    ]

    private static let embeddingKeywords: [String] = [
        "nomic-embed", "mxbai-embed", "all-minilm", "bge-", "snowflake-arctic-embed", "embed"
    ]

    /// Inspects `/api/show` JSON output using both modern `capabilities` arrays and legacy
    /// `projector_info` / `model_info` metadata keys.
    public static func detect(
        modelName: String,
        digest: String,
        showData: Data,
        fallbackParameterSize: String = "",
        fallbackQuantization: String = "",
        fallbackFamily: String = ""
    ) -> ModelCapabilityRecord {
        let lowerName = modelName.lowercased()
        let root = (try? JSONSerialization.jsonObject(with: showData) as? [String: Any]) ?? [:]

        let details = root["details"] as? [String: Any] ?? [:]
        let paramSize = (details["parameter_size"] as? String) ?? fallbackParameterSize
        let quantization = (details["quantization_level"] as? String) ?? fallbackQuantization
        let detailFamily = ((details["family"] as? String) ?? fallbackFamily).lowercased()

        let families = (details["families"] as? [String] ?? []).map { $0.lowercased() }
        let capsArray = (root["capabilities"] as? [String] ?? []).map { $0.lowercased() }
        let modelInfo = root["model_info"] as? [String: Any] ?? [:]
        let projectorInfo = root["projector_info"] as? [String: Any] ?? [:]

        var supportsVision = capsArray.contains("vision")
        var supportsThinking = capsArray.contains("thinking")
        let supportsTools = capsArray.contains("tools")
        var isEmbeddingOnly = false

        if capsArray.contains("embedding") && !capsArray.contains("completion") {
            isEmbeddingOnly = true
        }

        if !supportsVision {
            if !projectorInfo.isEmpty {
                supportsVision = true
            }
        }

        var contextLength: Int64 = 0
        for (rawKey, rawValue) in modelInfo {
            let key = rawKey.lowercased()
            if key.hasSuffix(".context_length") {
                if let intVal = rawValue as? Int64 {
                    contextLength = max(contextLength, intVal)
                } else if let intVal = rawValue as? Int {
                    contextLength = max(contextLength, Int64(intVal))
                } else if let numVal = rawValue as? NSNumber {
                    contextLength = max(contextLength, numVal.int64Value)
                }
            }
            if !supportsVision && (key.contains(".vision.") || key.contains("clip.") || key.contains("mmproj")) {
                supportsVision = true
            }
        }

        if !supportsVision {
            let arch = ((modelInfo["general.architecture"] as? String) ?? "").lowercased()
            let allFamilyStrings = [detailFamily, arch] + families
            if allFamilyStrings.contains(where: { fam in
                visionFamilies.contains(where: { fam.contains($0) })
            }) {
                supportsVision = true
            }
        }

        if !supportsThinking {
            if thinkingKeywords.contains(where: { lowerName.contains($0) || detailFamily.contains($0) }) {
                supportsThinking = true
            }
        }

        if !isEmbeddingOnly && capsArray.isEmpty {
            if embeddingKeywords.contains(where: { lowerName.contains($0) || detailFamily.contains($0) }) {
                isEmbeddingOnly = true
            }
        }

        return ModelCapabilityRecord(
            modelName: modelName,
            digest: digest,
            supportsVision: supportsVision,
            supportsThinking: supportsThinking,
            supportsTools: supportsTools,
            isEmbeddingOnly: isEmbeddingOnly,
            contextLength: contextLength,
            parameterSize: paramSize,
            quantization: quantization
        )
    }
}

public final class OllamaClient: @unchecked Sendable {
    public let baseURL: URL
    private let unarySession: URLSession

    public init(baseURL: URL = URL(string: "http://127.0.0.1:11434")!) {
        self.baseURL = baseURL

        let unaryConfig = URLSessionConfiguration.ephemeral
        unaryConfig.timeoutIntervalForRequest = 30
        unaryConfig.timeoutIntervalForResource = 60
        unaryConfig.waitsForConnectivity = false
        self.unarySession = URLSession(configuration: unaryConfig)
    }

    public convenience init(host: String) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlString = trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
            ? trimmed
            : "http://\(trimmed)"
        let url = URL(string: urlString) ?? URL(string: "http://127.0.0.1:11434")!
        self.init(baseURL: url)
    }

    deinit {
        unarySession.invalidateAndCancel()
    }

    // MARK: - Unary Endpoints

    public func fetchVersion() async throws -> String {
        let data = try await sendUnary(path: "/api/version", method: "GET")
        let decoded = try JSONDecoder().decode(VersionPayload.self, from: data)
        return decoded.version
    }

    public func listModels() async throws -> [OllamaModelInfo] {
        let data = try await sendUnary(path: "/api/tags", method: "GET")
        let decoded: TagsPayload
        do {
            decoded = try JSONDecoder().decode(TagsPayload.self, from: data)
        } catch {
            throw OllamaClientError.decodingFailed(error.localizedDescription)
        }

        return (decoded.models ?? []).map { entry in
            let paramSize = entry.details?.parameterSize ?? ""
            let quant = entry.details?.quantizationLevel ?? ""
            let family = entry.details?.family ?? ""
            let fallbackCaps = ModelCapabilityRecord(
                modelName: entry.name,
                digest: entry.digest ?? "",
                supportsVision: false,
                supportsThinking: false,
                supportsTools: false,
                isEmbeddingOnly: false,
                contextLength: 0,
                parameterSize: paramSize,
                quantization: quant
            )
            return OllamaModelInfo(
                name: entry.name,
                size: entry.size ?? 0,
                digest: entry.digest ?? "",
                modifiedAt: entry.modifiedAt ?? "",
                parameterSize: paramSize,
                quantizationLevel: quant,
                family: family,
                capabilities: fallbackCaps
            )
        }
    }

    public func listRunningModels() async throws -> [RunningModelInfo] {
        let data = try await sendUnary(path: "/api/ps", method: "GET")
        let decoded: PsPayload
        do {
            decoded = try JSONDecoder().decode(PsPayload.self, from: data)
        } catch {
            throw OllamaClientError.decodingFailed(error.localizedDescription)
        }

        return (decoded.models ?? []).map { entry in
            RunningModelInfo(
                name: entry.name,
                size: entry.size ?? 0,
                sizeVram: entry.sizeVram ?? 0,
                digest: entry.digest ?? "",
                expiresAt: entry.expiresAt ?? ""
            )
        }
    }

    public func showModel(
        name: String,
        digest: String = "",
        fallbackParameterSize: String = "",
        fallbackQuantization: String = "",
        fallbackFamily: String = ""
    ) async throws -> OllamaShowMetadata {
        let body = try JSONEncoder().encode(["name": name])
        let data = try await sendUnary(path: "/api/show", method: "POST", body: body)
        let caps = OllamaCapabilityDetector.detect(
            modelName: name,
            digest: digest,
            showData: data,
            fallbackParameterSize: fallbackParameterSize,
            fallbackQuantization: fallbackQuantization,
            fallbackFamily: fallbackFamily
        )
        return OllamaShowMetadata(capabilities: caps, rawJSON: data)
    }

    public func deleteModel(name: String) async throws {
        let body = try JSONEncoder().encode(["name": name])
        _ = try await sendUnary(path: "/api/delete", method: "DELETE", body: body)
    }

    /// Immediately unloads a loaded model from memory/VRAM (`keep_alive: 0`).
    public func unloadModel(name: String) async throws {
        let payload: [String: Any] = [
            "model": name,
            "messages": [],
            "keep_alive": 0,
            "stream": false
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await sendUnary(path: "/api/chat", method: "POST", body: body)
    }

    public func probeCapabilities(
        for model: OllamaModelInfo,
        store: ChatStore?
    ) async -> ModelCapabilityRecord {
        if let store,
           let cached = try? store.modelCapability(for: model.name),
           !model.digest.isEmpty,
           cached.digest == model.digest {
            return cached
        }

        if let metadata = try? await showModel(
            name: model.name,
            digest: model.digest,
            fallbackParameterSize: model.parameterSize,
            fallbackQuantization: model.quantizationLevel,
            fallbackFamily: model.family
        ) {
            if let store {
                try? store.upsertModelCapability(metadata.capabilities)
            }
            return metadata.capabilities
        }

        return model.capabilities
    }

    public func listModelsWithCapabilities(store: ChatStore?) async throws -> [OllamaModelInfo] {
        let rawModels = try await listModels()
        var resolved = rawModels

        await withTaskGroup(of: (Int, ModelCapabilityRecord).self) { group in
            for (idx, model) in rawModels.enumerated() {
                group.addTask {
                    let cap = await self.probeCapabilities(for: model, store: store)
                    return (idx, cap)
                }
            }
            for await (idx, cap) in group {
                resolved[idx].capabilities = cap
            }
        }

        return resolved
    }

    // MARK: - Streaming Endpoints

    public func streamChat(
        model: String,
        messages: [OllamaChatMessage],
        think: Bool? = nil,
        options: [String: Any] = [:],
        keepAlive: String? = nil,
        tools: [[String: Any]] = []
    ) -> AsyncThrowingStream<OllamaStreamEvent, Error> {
        var payloadDict: [String: Any] = [
            "model": model,
            "stream": true,
            "messages": messages.map { msg -> [String: Any] in
                var item: [String: Any] = [
                    "role": msg.role,
                    "content": msg.content
                ]
                if !msg.images.isEmpty {
                    item["images"] = msg.images
                }
                if !msg.toolCalls.isEmpty {
                    item["tool_calls"] = msg.toolCalls.map { $0.toPayloadDictionary() }
                }
                if !msg.toolName.isEmpty {
                    item["tool_name"] = msg.toolName
                }
                return item
            }
        ]
        if let think {
            payloadDict["think"] = think
        }
        if !options.isEmpty {
            payloadDict["options"] = options
        }
        if let keepAlive {
            let trimmed = keepAlive.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                payloadDict["keep_alive"] = trimmed
            }
        }
        if !tools.isEmpty {
            payloadDict["tools"] = tools
        }

        guard let body = try? JSONSerialization.data(withJSONObject: payloadDict) else {
            return AsyncThrowingStream { $0.finish(throwing: OllamaClientError.decodingFailed("Invalid chat request")) }
        }
        return streamNDJSON(path: "/api/chat", method: "POST", body: body)
    }

    public func pullModel(name: String) -> AsyncThrowingStream<OllamaStreamEvent, Error> {
        let payloadDict: [String: Any] = [
            "name": name,
            "stream": true
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payloadDict) else {
            return AsyncThrowingStream { $0.finish(throwing: OllamaClientError.decodingFailed("Invalid pull request")) }
        }
        return streamNDJSON(path: "/api/pull", method: "POST", body: body)
    }

    // MARK: - Networking Helpers (macOS 11+ compatible)

    private func endpointURL(path: String) throws -> URL {
        guard let url = URL(string: path, relativeTo: baseURL)?.absoluteURL else {
            throw OllamaClientError.invalidURL
        }
        return url
    }

    private func sendUnary(path: String, method: String, body: Data? = nil) async throws -> Data {
        let url = try endpointURL(path: path)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response) = try await performDataRequest(request)
        guard let http = response as? HTTPURLResponse else {
            throw OllamaClientError.networkError("Invalid HTTP response.")
        }
        guard (200...299).contains(http.statusCode) else {
            let errMessage = Self.extractErrorMessage(from: data)
            throw OllamaClientError.httpError(http.statusCode, errMessage)
        }
        return data
    }

    private func performDataRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let box = UnaryTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = unarySession.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: OllamaClientError.networkError(error.localizedDescription))
                        return
                    }
                    guard let data, let response else {
                        continuation.resume(throwing: OllamaClientError.networkError("Empty server response."))
                        return
                    }
                    continuation.resume(returning: (data, response))
                }
                box.storeAndStart(task)
            }
        } onCancel: {
            box.cancel()
        }
    }

    private func streamNDJSON(
        path: String,
        method: String,
        body: Data
    ) -> AsyncThrowingStream<OllamaStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            guard let url = try? endpointURL(path: path) else {
                continuation.finish(throwing: OllamaClientError.invalidURL)
                return
            }

            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            request.timeoutInterval = 600

            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 600
            config.timeoutIntervalForResource = 0
            config.waitsForConnectivity = false

            let delegate = StreamingSessionDelegate(continuation: continuation)
            let streamSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            let task = streamSession.dataTask(with: request)
            delegate.attach(session: streamSession, task: task)

            continuation.onTermination = { _ in
                delegate.cancel()
            }
            task.resume()
        }
    }

    fileprivate static func extractErrorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = json["error"] as? String {
            return err
        }
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

// MARK: - Streaming Delegate & Request Boxes

private final class UnaryTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var isCancelled = false

    func storeAndStart(_ task: URLSessionDataTask) {
        lock.lock()
        let cancelNow = isCancelled
        self.task = task
        lock.unlock()

        if cancelNow {
            task.cancel()
        } else {
            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let current = task
        lock.unlock()
        current?.cancel()
    }
}

private final class StreamingSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let parser = NDJSONStreamParser()
    private var toolLineBuffer = Data()
    private static let toolCallsMarker = Data("\"tool_calls\"".utf8)
    private var continuation: AsyncThrowingStream<OllamaStreamEvent, Error>.Continuation
    private weak var session: URLSession?
    private weak var task: URLSessionDataTask?
    private var statusCode: Int = 200
    private var errorBody = Data()
    private var finished = false

    init(continuation: AsyncThrowingStream<OllamaStreamEvent, Error>.Continuation) {
        self.continuation = continuation
    }

    func attach(session: URLSession, task: URLSessionDataTask) {
        lock.lock()
        self.session = session
        self.task = task
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let currentTask = task
        let currentSession = session
        finished = true
        lock.unlock()

        currentTask?.cancel()
        currentSession?.invalidateAndCancel()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            lock.lock()
            self.statusCode = http.statusCode
            lock.unlock()
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        if !(200...299).contains(statusCode) {
            errorBody.append(data)
            lock.unlock()
            return
        }
        let events = parser.feed(data)
        let parsedToolCalls = extractToolCallsLocked(fromNewChunk: data)
        lock.unlock()

        for event in events {
            if case .error(let message) = event {
                finishWith(error: OllamaClientError.streamError(message))
                return
            }
            continuation.yield(event)
        }
        if !parsedToolCalls.isEmpty {
            continuation.yield(.toolCalls(parsedToolCalls))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if finished {
            lock.unlock()
            session.finishTasksAndInvalidate()
            return
        }

        let code = statusCode
        let errData = errorBody
        let trailingEvents = (200...299).contains(code) ? parser.finish() : []
        let trailingToolCalls = (200...299).contains(code) ? flushTrailingToolCallsLocked() : []
        finished = true
        lock.unlock()

        defer { session.finishTasksAndInvalidate() }

        if let error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                continuation.finish()
            } else {
                continuation.finish(throwing: OllamaClientError.networkError(error.localizedDescription))
            }
            return
        }

        if !(200...299).contains(code) {
            let message = OllamaClient.extractErrorMessage(from: errData)
            continuation.finish(throwing: OllamaClientError.httpError(code, message))
            return
        }

        for event in trailingEvents {
            if case .error(let message) = event {
                continuation.finish(throwing: OllamaClientError.streamError(message))
                return
            }
            continuation.yield(event)
        }
        if !trailingToolCalls.isEmpty {
            continuation.yield(.toolCalls(trailingToolCalls))
        }
        continuation.finish()
    }

    private func extractToolCallsLocked(fromNewChunk chunk: Data) -> [OllamaToolCall] {
        toolLineBuffer.append(chunk)
        var collected: [OllamaToolCall] = []
        while let nlRange = toolLineBuffer.range(of: Data([0x0A])) {
            let lineData = toolLineBuffer.subdata(in: toolLineBuffer.startIndex..<nlRange.lowerBound)
            toolLineBuffer.removeSubrange(toolLineBuffer.startIndex..<nlRange.upperBound)
            if lineData.range(of: Self.toolCallsMarker) != nil {
                collected.append(contentsOf: Self.decodeToolCalls(fromLineData: lineData))
            }
        }
        return collected
    }

    private func flushTrailingToolCallsLocked() -> [OllamaToolCall] {
        guard !toolLineBuffer.isEmpty else { return [] }
        let remaining = toolLineBuffer
        toolLineBuffer.removeAll()
        if remaining.range(of: Self.toolCallsMarker) != nil {
            return Self.decodeToolCalls(fromLineData: remaining)
        }
        return []
    }

    private static func decodeToolCalls(fromLineData data: Data) -> [OllamaToolCall] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = root["message"] as? [String: Any],
              let rawCalls = message["tool_calls"] as? [[String: Any]] else {
            return []
        }

        var result: [OllamaToolCall] = []
        result.reserveCapacity(rawCalls.count)
        for entry in rawCalls {
            let callId = entry["id"] as? String
            guard let fn = entry["function"] as? [String: Any],
                  let fnName = fn["name"] as? String, !fnName.isEmpty else {
                continue
            }
            let fnIndex = fn["index"] as? Int
            let argsString: String
            if let argDict = fn["arguments"] as? [String: Any],
               let serialized = try? JSONSerialization.data(withJSONObject: argDict, options: [.sortedKeys]),
               let str = String(data: serialized, encoding: .utf8) {
                argsString = str
            } else if let argStr = fn["arguments"] as? String {
                argsString = argStr
            } else {
                argsString = "{}"
            }
            result.append(OllamaToolCall(id: callId, index: fnIndex, name: fnName, argumentsJSON: argsString))
        }
        return result
    }

    private func finishWith(error: Error) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let currentTask = task
        let currentSession = session
        lock.unlock()

        continuation.finish(throwing: error)
        currentTask?.cancel()
        currentSession?.invalidateAndCancel()
    }
}

// MARK: - JSON Payloads

private struct VersionPayload: Decodable {
    let version: String
}

private struct TagsPayload: Decodable {
    let models: [TagModelEntry]?
}

private struct TagModelEntry: Decodable {
    let name: String
    let modifiedAt: String?
    let size: Int64?
    let digest: String?
    let details: TagModelDetails?

    enum CodingKeys: String, CodingKey {
        case name
        case modifiedAt = "modified_at"
        case size
        case digest
        case details
    }
}

private struct TagModelDetails: Decodable {
    let family: String?
    let parameterSize: String?
    let quantizationLevel: String?

    enum CodingKeys: String, CodingKey {
        case family
        case parameterSize = "parameter_size"
        case quantizationLevel = "quantization_level"
    }
}

private struct PsPayload: Decodable {
    let models: [PsModelEntry]?
}

private struct PsModelEntry: Decodable {
    let name: String
    let size: Int64?
    let digest: String?
    let expiresAt: String?
    let sizeVram: Int64?

    enum CodingKeys: String, CodingKey {
        case name
        case size
        case digest
        case expiresAt = "expires_at"
        case sizeVram = "size_vram"
    }
}
