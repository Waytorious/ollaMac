import Foundation

public enum AppAppearancePreference: String, Codable, CaseIterable, Sendable {
    case system
    case light
    case dark

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

public enum ThinkingPreference: String, Codable, CaseIterable, Sendable {
    case auto
    case on
    case off

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .on: return "Always On"
        case .off: return "Off"
        }
    }
}

public enum KVCacheQuantization: String, Codable, CaseIterable, Sendable {
    case auto = ""
    case f16 = "f16"
    case q8_0 = "q8_0"
    case q4_0 = "q4_0"

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .f16: return "f16 (Full Precision)"
        case .q8_0: return "q8_0 (Balanced)"
        case .q4_0: return "q4_0 (Low Memory)"
        }
    }
}

public struct OllamaGenerationSettings: Codable, Equatable, Sendable {
    public var systemPrompt: String
    public var contextLength: Int?
    public var maxOutputTokens: Int?
    public var temperature: Double?
    public var topP: Double?
    public var topK: Int?
    public var minP: Double?
    public var repeatPenalty: Double?
    public var repeatLastN: Int?
    public var seed: Int?
    public var stopSequences: [String]
    public var numThread: Int?
    public var numGPU: Int?
    public var thinking: ThinkingPreference
    public var hideThinkingByDefault: Bool
    public var webAccessDefaultEnabled: Bool
    public var keepAlive: String

    public init(
        systemPrompt: String = "",
        contextLength: Int? = nil,
        maxOutputTokens: Int? = nil,
        temperature: Double? = nil,
        topP: Double? = nil,
        topK: Int? = nil,
        minP: Double? = nil,
        repeatPenalty: Double? = nil,
        repeatLastN: Int? = nil,
        seed: Int? = nil,
        stopSequences: [String] = [],
        numThread: Int? = nil,
        numGPU: Int? = nil,
        thinking: ThinkingPreference = .auto,
        hideThinkingByDefault: Bool = false,
        webAccessDefaultEnabled: Bool = false,
        keepAlive: String = ""
    ) {
        self.systemPrompt = systemPrompt
        self.contextLength = contextLength
        self.maxOutputTokens = maxOutputTokens
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.minP = minP
        self.repeatPenalty = repeatPenalty
        self.repeatLastN = repeatLastN
        self.seed = seed
        self.stopSequences = stopSequences
        self.numThread = numThread
        self.numGPU = numGPU
        self.thinking = thinking
        self.hideThinkingByDefault = hideThinkingByDefault
        self.webAccessDefaultEnabled = webAccessDefaultEnabled
        self.keepAlive = keepAlive
    }

    private enum CodingKeys: String, CodingKey {
        case systemPrompt
        case contextLength
        case maxOutputTokens
        case temperature
        case topP
        case topK
        case minP
        case repeatPenalty
        case repeatLastN
        case seed
        case stopSequences
        case numThread
        case numGPU
        case thinking
        case hideThinkingByDefault
        case webAccessDefaultEnabled
        case keepAlive
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? ""
        contextLength = try c.decodeIfPresent(Int.self, forKey: .contextLength)
        maxOutputTokens = try c.decodeIfPresent(Int.self, forKey: .maxOutputTokens)
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature)
        topP = try c.decodeIfPresent(Double.self, forKey: .topP)
        topK = try c.decodeIfPresent(Int.self, forKey: .topK)
        minP = try c.decodeIfPresent(Double.self, forKey: .minP)
        repeatPenalty = try c.decodeIfPresent(Double.self, forKey: .repeatPenalty)
        repeatLastN = try c.decodeIfPresent(Int.self, forKey: .repeatLastN)
        seed = try c.decodeIfPresent(Int.self, forKey: .seed)
        stopSequences = try c.decodeIfPresent([String].self, forKey: .stopSequences) ?? []
        numThread = try c.decodeIfPresent(Int.self, forKey: .numThread)
        numGPU = try c.decodeIfPresent(Int.self, forKey: .numGPU)
        thinking = try c.decodeIfPresent(ThinkingPreference.self, forKey: .thinking) ?? .auto
        hideThinkingByDefault = try c.decodeIfPresent(Bool.self, forKey: .hideThinkingByDefault) ?? false
        webAccessDefaultEnabled = try c.decodeIfPresent(Bool.self, forKey: .webAccessDefaultEnabled) ?? false
        keepAlive = try c.decodeIfPresent(String.self, forKey: .keepAlive) ?? ""
    }

    public func ollamaOptionsDictionary() -> [String: Any] {
        var opts: [String: Any] = [:]
        if let contextLength, contextLength > 0 {
            opts["num_ctx"] = contextLength
        }
        if let maxOutputTokens, maxOutputTokens != 0 {
            opts["num_predict"] = maxOutputTokens
        }
        if let temperature {
            opts["temperature"] = temperature
        }
        if let topP {
            opts["top_p"] = topP
        }
        if let topK, topK > 0 {
            opts["top_k"] = topK
        }
        if let minP {
            opts["min_p"] = minP
        }
        if let repeatPenalty {
            opts["repeat_penalty"] = repeatPenalty
        }
        if let repeatLastN {
            opts["repeat_last_n"] = repeatLastN
        }
        if let seed {
            opts["seed"] = seed
        }
        let nonEmptyStops = stopSequences.filter { !$0.isEmpty }
        if !nonEmptyStops.isEmpty {
            opts["stop"] = nonEmptyStops
        }
        if let numThread, numThread > 0 {
            opts["num_thread"] = numThread
        }
        if let numGPU, numGPU >= 0 {
            opts["num_gpu"] = numGPU
        }
        return opts
    }
}

public struct OllamaServerSettings: Codable, Equatable, Sendable {
    public var host: String
    public var binaryPathOverride: String
    public var modelsDirectory: String
    public var flashAttention: Bool?
    public var kvCacheType: KVCacheQuantization
    public var maxLoadedModels: Int?
    public var numParallel: Int?
    public var defaultKeepAlive: String

    public init(
        host: String = "127.0.0.1:11434",
        binaryPathOverride: String = "",
        modelsDirectory: String = "",
        flashAttention: Bool? = nil,
        kvCacheType: KVCacheQuantization = .auto,
        maxLoadedModels: Int? = nil,
        numParallel: Int? = nil,
        defaultKeepAlive: String = ""
    ) {
        self.host = host
        self.binaryPathOverride = binaryPathOverride
        self.modelsDirectory = modelsDirectory
        self.flashAttention = flashAttention
        self.kvCacheType = kvCacheType
        self.maxLoadedModels = maxLoadedModels
        self.numParallel = numParallel
        self.defaultKeepAlive = defaultKeepAlive
    }

    public var effectiveHost: String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "127.0.0.1:11434" : trimmed
    }

    public static var isConstrainedMemoryMac: Bool {
        ProcessInfo.processInfo.physicalMemory <= 17_179_869_184 // <= 16 GiB
    }

    public mutating func applyLowMemoryPreset() {
        flashAttention = true
        kvCacheType = .q8_0
        maxLoadedModels = 1
        if defaultKeepAlive.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            defaultKeepAlive = "15m"
        }
    }

    public func environmentOverrides() -> [String] {
        var env: [String] = []
        let trimmedModels = modelsDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedModels.isEmpty {
            env.append("OLLAMA_MODELS=\(trimmedModels)")
        }
        if let flashAttention {
            env.append("OLLAMA_FLASH_ATTENTION=\(flashAttention ? "1" : "0")")
        }
        if kvCacheType != .auto {
            env.append("OLLAMA_KV_CACHE_TYPE=\(kvCacheType.rawValue)")
        }
        if let maxLoadedModels, maxLoadedModels > 0 {
            env.append("OLLAMA_MAX_LOADED_MODELS=\(maxLoadedModels)")
        }
        if let numParallel, numParallel > 0 {
            env.append("OLLAMA_NUM_PARALLEL=\(numParallel)")
        }
        let trimmedKeepAlive = defaultKeepAlive.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKeepAlive.isEmpty {
            env.append("OLLAMA_KEEP_ALIVE=\(trimmedKeepAlive)")
        }
        return env
    }
}

public struct OllamaAgentSettings: Codable, Equatable, Sendable {
    /// Empty string uses `$SHELL` (falling back to `/bin/zsh`).
    public var defaultShell: String
    public var defaultApprovalMode: CommandApprovalMode
    public var commandTimeoutSeconds: Int
    public var maxToolSteps: Int
    public var maxModelOutputBytes: Int
    public var maxTerminalBufferBytes: Int

    public init(
        defaultShell: String = "",
        defaultApprovalMode: CommandApprovalMode = .safe,
        commandTimeoutSeconds: Int = 120,
        maxToolSteps: Int = 25,
        maxModelOutputBytes: Int = 16_384,
        maxTerminalBufferBytes: Int = 2_097_152
    ) {
        self.defaultShell = defaultShell
        self.defaultApprovalMode = defaultApprovalMode
        self.commandTimeoutSeconds = commandTimeoutSeconds
        self.maxToolSteps = maxToolSteps
        self.maxModelOutputBytes = maxModelOutputBytes
        self.maxTerminalBufferBytes = maxTerminalBufferBytes
    }

    public var resolvedShellPath: String {
        let trimmed = defaultShell.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, FileManager.default.isExecutableFile(atPath: trimmed) {
            return trimmed
        }
        if let envShell = ProcessInfo.processInfo.environment["SHELL"],
           !envShell.isEmpty,
           FileManager.default.isExecutableFile(atPath: envShell) {
            return envShell
        }
        if FileManager.default.isExecutableFile(atPath: "/bin/zsh") {
            return "/bin/zsh"
        }
        return "/bin/sh"
    }

    public var effectiveTimeoutSeconds: Int {
        min(3600, max(5, commandTimeoutSeconds))
    }

    public var effectiveMaxToolSteps: Int {
        min(100, max(1, maxToolSteps))
    }

    public var effectiveMaxModelOutputBytes: Int {
        min(131_072, max(2_048, maxModelOutputBytes))
    }

    public var effectiveMaxTerminalBufferBytes: Int {
        min(16_777_216, max(65_536, maxTerminalBufferBytes))
    }

    enum CodingKeys: String, CodingKey {
        case defaultShell
        case defaultApprovalMode
        case commandTimeoutSeconds
        case maxToolSteps
        case maxModelOutputBytes
        case maxTerminalBufferBytes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaultShell = try c.decodeIfPresent(String.self, forKey: .defaultShell) ?? ""
        defaultApprovalMode = try c.decodeIfPresent(CommandApprovalMode.self, forKey: .defaultApprovalMode) ?? .safe
        commandTimeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .commandTimeoutSeconds) ?? 120
        maxToolSteps = try c.decodeIfPresent(Int.self, forKey: .maxToolSteps) ?? 25
        maxModelOutputBytes = try c.decodeIfPresent(Int.self, forKey: .maxModelOutputBytes) ?? 16_384
        maxTerminalBufferBytes = try c.decodeIfPresent(Int.self, forKey: .maxTerminalBufferBytes) ?? 2_097_152
    }
}

@MainActor
public final class OllamaSettingsStore: ObservableObject {
    @Published public var appearance: AppAppearancePreference {
        didSet { persistAppearance() }
    }
    @Published public var generation: OllamaGenerationSettings {
        didSet { persistGeneration() }
    }
    @Published public var server: OllamaServerSettings {
        didSet { persistServer() }
    }
    @Published public var agent: OllamaAgentSettings {
        didSet { persistAgent() }
    }
    @Published public var defaultModelName: String {
        didSet { defaults.set(defaultModelName, forKey: Keys.defaultModelName) }
    }

    private let defaults: UserDefaults

    private enum Keys {
        static let appearance = "OllaMac.appearance"
        static let generation = "OllaMac.generationSettings"
        static let server = "OllaMac.serverSettings"
        static let agent = "OllaMac.agentSettings"
        static let defaultModelName = "OllaMac.defaultModelName"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if let rawApp = defaults.string(forKey: Keys.appearance),
           let parsedApp = AppAppearancePreference(rawValue: rawApp) {
            self.appearance = parsedApp
        } else {
            self.appearance = .system
        }

        if let genData = defaults.data(forKey: Keys.generation),
           let decodedGen = try? JSONDecoder().decode(OllamaGenerationSettings.self, from: genData) {
            self.generation = decodedGen
        } else {
            self.generation = OllamaGenerationSettings()
        }

        if let srvData = defaults.data(forKey: Keys.server),
           let decodedSrv = try? JSONDecoder().decode(OllamaServerSettings.self, from: srvData) {
            self.server = decodedSrv
        } else {
            self.server = OllamaServerSettings()
        }

        if let agentData = defaults.data(forKey: Keys.agent),
           let decodedAgent = try? JSONDecoder().decode(OllamaAgentSettings.self, from: agentData) {
            self.agent = decodedAgent
        } else {
            self.agent = OllamaAgentSettings()
        }

        self.defaultModelName = defaults.string(forKey: Keys.defaultModelName) ?? ""
    }

    public func resetGenerationToDefaults() {
        generation = OllamaGenerationSettings()
    }

    public func resetServerToDefaults() {
        server = OllamaServerSettings()
    }

    public func resetAgentToDefaults() {
        agent = OllamaAgentSettings()
    }

    public func resetAllToDefaults() {
        appearance = .system
        generation = OllamaGenerationSettings()
        server = OllamaServerSettings()
        agent = OllamaAgentSettings()
        defaultModelName = ""
    }

    private func persistAppearance() {
        defaults.set(appearance.rawValue, forKey: Keys.appearance)
    }

    private func persistGeneration() {
        if let data = try? JSONEncoder().encode(generation) {
            defaults.set(data, forKey: Keys.generation)
        }
    }

    private func persistServer() {
        if let data = try? JSONEncoder().encode(server) {
            defaults.set(data, forKey: Keys.server)
        }
    }

    private func persistAgent() {
        if let data = try? JSONEncoder().encode(agent) {
            defaults.set(data, forKey: Keys.agent)
        }
    }
}
