import COllamaProc
import Foundation
import Testing
@testable import OllamaKit

@Suite(.serialized)
struct SettingsTests {
    @Test func generationOptionsDictionaryOmitsDefaultsAndEmitsOverrides() {
        let defaults = OllamaGenerationSettings()
        #expect(defaults.ollamaOptionsDictionary().isEmpty)

        var custom = OllamaGenerationSettings()
        custom.contextLength = 32768
        custom.maxOutputTokens = 2048
        custom.temperature = 0.7
        custom.topP = 0.9
        custom.topK = 40
        custom.minP = 0.05
        custom.repeatPenalty = 1.15
        custom.repeatLastN = 64
        custom.seed = 42
        custom.stopSequences = ["END", ""]
        custom.numThread = 8
        custom.numGPU = 32

        let dict = custom.ollamaOptionsDictionary()
        #expect(dict["num_ctx"] as? Int == 32768)
        #expect(dict["num_predict"] as? Int == 2048)
        #expect(dict["temperature"] as? Double == 0.7)
        #expect(dict["top_p"] as? Double == 0.9)
        #expect(dict["top_k"] as? Int == 40)
        #expect(dict["min_p"] as? Double == 0.05)
        #expect(dict["repeat_penalty"] as? Double == 1.15)
        #expect(dict["repeat_last_n"] as? Int == 64)
        #expect(dict["seed"] as? Int == 42)
        #expect(dict["stop"] as? [String] == ["END"])
        #expect(dict["num_thread"] as? Int == 8)
        #expect(dict["num_gpu"] as? Int == 32)
    }

    @Test func serverEnvironmentOverridesOmitAutoAndEmitSetVars() {
        let defaults = OllamaServerSettings()
        #expect(defaults.environmentOverrides().isEmpty)

        var custom = OllamaServerSettings()
        custom.modelsDirectory = "/Volumes/Models/ollama"
        custom.flashAttention = true
        custom.kvCacheType = .q8_0
        custom.maxLoadedModels = 2
        custom.numParallel = 4
        custom.defaultKeepAlive = "15m"

        let env = custom.environmentOverrides()
        #expect(env.contains("OLLAMA_MODELS=/Volumes/Models/ollama"))
        #expect(env.contains("OLLAMA_FLASH_ATTENTION=1"))
        #expect(env.contains("OLLAMA_KV_CACHE_TYPE=q8_0"))
        #expect(env.contains("OLLAMA_MAX_LOADED_MODELS=2"))
        #expect(env.contains("OLLAMA_NUM_PARALLEL=4"))
        #expect(env.contains("OLLAMA_KEEP_ALIVE=15m"))
    }

    @Test func supervisorInjectsExtraEnvironmentVariablesIntoChild() async throws {
        let sup = try #require(ollamac_supervisor_create())
        defer { ollamac_supervisor_destroy(sup) }

        let envEntries = [
            "OLLAMA_FLASH_ATTENTION=1",
            "OLLAMA_KV_CACHE_TYPE=q8_0"
        ]
        var cEnvPtrs: [UnsafeMutablePointer<CChar>?] = envEntries.map { strdup($0) }
        cEnvPtrs.append(nil)
        defer {
            for p in cEnvPtrs where p != nil { free(p) }
        }

        let script = "echo ENV:$OLLAMA_FLASH_ATTENTION:$OLLAMA_KV_CACHE_TYPE:$OLLAMA_HOST"
        var errBuf = [CChar](repeating: 0, count: 512)

        let rc: Int32 = "/bin/sh".withCString { binPtr in
            "127.0.0.1:19999".withCString { hostPtr in
                "-c".withCString { arg1 in
                    script.withCString { arg2 in
                        var args: [UnsafePointer<CChar>?] = [arg1, arg2, nil]
                        return args.withUnsafeMutableBufferPointer { argsBuf in
                            cEnvPtrs.withUnsafeBufferPointer { envBuf in
                                envBuf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: cEnvPtrs.count) { typedEnv in
                                    var opts = ollamac_start_options_t(
                                        binary_path: binPtr,
                                        watchdog_path: nil,
                                        host: hostPtr,
                                        args: argsBuf.baseAddress,
                                        extra_env: typedEnv,
                                        terminate_existing_first: 0,
                                        kill_grace_ms: 500
                                    )
                                    return ollamac_supervisor_start(sup, &opts, &errBuf, errBuf.count)
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(rc == 0, "Start failed: \(String(cString: errBuf))")

        var captured = ""
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            var buf = [CChar](repeating: 0, count: 4096)
            _ = ollamac_supervisor_copy_logs(sup, &buf, buf.count)
            captured = String(cString: buf)
            if captured.contains("ENV:") {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(captured.contains("ENV:1:q8_0:127.0.0.1:19999"))
        _ = ollamac_supervisor_stop(sup, 0)
    }

    @Test @MainActor func settingsStorePersistenceAndReset() {
        let suiteName = "ollamac.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = OllamaSettingsStore(defaults: defaults)
        store.appearance = .dark
        store.generation.contextLength = 16384
        store.generation.temperature = 0.35
        store.generation.hideThinkingByDefault = true
        store.generation.webAccessDefaultEnabled = true
        store.server.flashAttention = true
        store.server.kvCacheType = .q4_0
        store.defaultModelName = "qwen2.5:7b"

        let reloaded = OllamaSettingsStore(defaults: defaults)
        #expect(reloaded.appearance == .dark)
        #expect(reloaded.generation.contextLength == 16384)
        #expect(reloaded.generation.temperature == 0.35)
        #expect(reloaded.generation.hideThinkingByDefault == true)
        #expect(reloaded.generation.webAccessDefaultEnabled == true)
        #expect(reloaded.server.flashAttention == true)
        #expect(reloaded.server.kvCacheType == .q4_0)
        #expect(reloaded.defaultModelName == "qwen2.5:7b")

        var presetServer = OllamaServerSettings()
        presetServer.applyLowMemoryPreset()
        #expect(presetServer.flashAttention == true)
        #expect(presetServer.kvCacheType == .q8_0)
        #expect(presetServer.maxLoadedModels == 1)
        #expect(presetServer.defaultKeepAlive == "15m")

        reloaded.resetAllToDefaults()
        #expect(reloaded.appearance == .system)
        #expect(reloaded.generation == OllamaGenerationSettings())
        #expect(reloaded.server == OllamaServerSettings())
        #expect(reloaded.defaultModelName == "")
    }
}
