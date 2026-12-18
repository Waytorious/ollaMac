import AppKit
import OllamaKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settingsStore: OllamaSettingsStore
    @ObservedObject var processManager: OllamaProcessManager
    @ObservedObject var chatController: ChatController
    let onRestartOllama: () -> Void

    @State private var selectedTab: Int = 0
    @State private var copiedLogs = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                Text("General").tag(0)
                Text("Generation").tag(1)
                Text("Agent").tag(2)
                Text("Server & Hardware").tag(3)
            }
            .pickerStyle(SegmentedPickerStyle())
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch selectedTab {
                    case 0:
                        generalTab
                    case 1:
                        generationTab
                    case 2:
                        agentTab
                    default:
                        serverTab
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                Button("Reset All to Defaults") {
                    settingsStore.resetAllToDefaults()
                    AppearanceManager.apply(settingsStore.appearance)
                }
                Spacer()
                if selectedTab == 3 {
                    Button("Restart Ollama to Apply", action: onRestartOllama)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 560, height: 520)
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionBox("Appearance") {
                Picker("Theme", selection: Binding(
                    get: { settingsStore.appearance },
                    set: { newVal in
                        settingsStore.appearance = newVal
                        AppearanceManager.apply(newVal)
                    }
                )) {
                    ForEach(AppAppearancePreference.allCases, id: \.self) { pref in
                        Text(pref.displayName).tag(pref)
                    }
                }
                .pickerStyle(SegmentedPickerStyle())
            }

            sectionBox("Default Model") {
                Picker("New Conversations", selection: $settingsStore.defaultModelName) {
                    Text("Automatic").tag("")
                    ForEach(chatController.chatModels) { model in
                        Text(model.name).tag(model.name)
                    }
                }
            }

            sectionBox("System Instructions") {
                HStack(alignment: .firstTextBaseline) {
                    Text("Optional background instructions applied silently at index 0 of requests (not sent as a user message).")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Spacer()
                    if !settingsStore.generation.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Clear") {
                            settingsStore.generation.systemPrompt = ""
                        }
                        .font(.system(size: 11))
                    }
                }
                TextEditor(text: $settingsStore.generation.systemPrompt)
                    .font(.system(size: 12.5))
                    .frame(height: 110)
                    .padding(4)
                    .background(Color(NSColor.textBackgroundColor))
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppTheme.hairline.opacity(0.6), lineWidth: 0.5)
                    )
            }
        }
    }

    private var generationTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Leave fields blank to use each model's built-in defaults.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                Spacer()
                Button("Reset Generation") {
                    settingsStore.resetGenerationToDefaults()
                }
                .font(.system(size: 11.5))
            }

            sectionBox("Context & Response Length") {
                HStack {
                    Text("Context Window (num_ctx)")
                    Spacer()
                    Menu(settingsStore.generation.contextLength.map { "\($0)" } ?? "Auto") {
                        Button("Auto") { settingsStore.generation.contextLength = nil }
                        Divider()
                        ForEach([2048, 4096, 8192, 16384, 32768, 65536, 131072], id: \.self) { ctx in
                            Button("\(ctx) (\(ctx / 1024)K)") {
                                settingsStore.generation.contextLength = ctx
                            }
                        }
                    }
                    .frame(width: 140)
                }

                optionalIntRow(
                    label: "Custom num_ctx",
                    placeholder: "Auto",
                    value: $settingsStore.generation.contextLength
                )
                optionalIntRow(
                    label: "Max Output Tokens (num_predict)",
                    placeholder: "Auto",
                    value: $settingsStore.generation.maxOutputTokens
                )
                HStack {
                    Text("Thinking Mode")
                    Spacer()
                    Picker("", selection: $settingsStore.generation.thinking) {
                        ForEach(ThinkingPreference.allCases, id: \.self) { pref in
                            Text(pref.displayName).tag(pref)
                        }
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .frame(width: 240)
                }
                Toggle("Hide thought process by default", isOn: $settingsStore.generation.hideThinkingByDefault)
                Toggle("Enable Web Access by default for chats", isOn: $settingsStore.generation.webAccessDefaultEnabled)
                HStack {
                    Text("Keep Alive (e.g. 5m, 15m, 1h, -1)")
                    Spacer()
                    TextField("Auto", text: $settingsStore.generation.keepAlive)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .frame(width: 120)
                }
            }

            sectionBox("Sampling") {
                optionalDoubleRow(label: "Temperature", placeholder: "Auto", value: $settingsStore.generation.temperature)
                optionalDoubleRow(label: "Top-P", placeholder: "Auto", value: $settingsStore.generation.topP)
                optionalIntRow(label: "Top-K", placeholder: "Auto", value: $settingsStore.generation.topK)
                optionalDoubleRow(label: "Min-P", placeholder: "Auto", value: $settingsStore.generation.minP)
                optionalDoubleRow(label: "Repeat Penalty", placeholder: "Auto", value: $settingsStore.generation.repeatPenalty)
                optionalIntRow(label: "Repeat Last N", placeholder: "Auto", value: $settingsStore.generation.repeatLastN)
                optionalIntRow(label: "Seed", placeholder: "Random", value: $settingsStore.generation.seed)
                HStack {
                    Text("Stop Sequences (comma-separated)")
                    Spacer()
                    TextField("None", text: Binding(
                        get: { settingsStore.generation.stopSequences.joined(separator: ", ") },
                        set: { raw in
                            settingsStore.generation.stopSequences = raw
                                .split(separator: ",")
                                .map { $0.trimmingCharacters(in: .whitespaces) }
                                .filter { !$0.isEmpty }
                        }
                    ))
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .frame(width: 180)
                }
            }

            sectionBox("Per-Request Compute") {
                optionalIntRow(label: "CPU Threads (num_thread)", placeholder: "Auto", value: $settingsStore.generation.numThread)
                optionalIntRow(label: "GPU Layers (num_gpu, 0 = CPU only)", placeholder: "Auto", value: $settingsStore.generation.numGPU)
            }
        }
    }

    private var serverTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Server settings apply when Ollama restarts.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                Spacer()
                Button("Reset Server") {
                    settingsStore.resetServerToDefaults()
                }
                .font(.system(size: 11.5))
            }

            sectionBox("Connection & Paths") {
                HStack {
                    Text("Ollama Host")
                    Spacer()
                    TextField("127.0.0.1:11434", text: $settingsStore.server.host)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .frame(width: 220)
                }

                pathRow(
                    label: "Ollama Binary",
                    value: $settingsStore.server.binaryPathOverride,
                    fallbackPlaceholder: OllamaProcessManager.discoverOllamaBinary() ?? "Auto-detect",
                    chooseDirectories: false
                )

                pathRow(
                    label: "Models Folder (OLLAMA_MODELS)",
                    value: $settingsStore.server.modelsDirectory,
                    fallbackPlaceholder: "~/.ollama/models",
                    chooseDirectories: true
                )
            }

            sectionBox("Memory, Cache & Concurrency") {
                HStack {
                    Text("Flash Attention")
                    Spacer()
                    Picker("", selection: Binding(
                        get: {
                            switch settingsStore.server.flashAttention {
                            case .none: return 0
                            case .some(true): return 1
                            case .some(false): return 2
                            }
                        },
                        set: { idx in
                            switch idx {
                            case 1: settingsStore.server.flashAttention = true
                            case 2: settingsStore.server.flashAttention = false
                            default: settingsStore.server.flashAttention = nil
                            }
                        }
                    )) {
                        Text("Auto").tag(0)
                        Text("On").tag(1)
                        Text("Off").tag(2)
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .frame(width: 190)
                }

                HStack {
                    Text("KV Cache Quantization")
                    Spacer()
                    Picker("", selection: $settingsStore.server.kvCacheType) {
                        ForEach(KVCacheQuantization.allCases, id: \.self) { quant in
                            Text(quant.displayName).tag(quant)
                        }
                    }
                    .frame(width: 190)
                }

                optionalIntRow(label: "Max Loaded Models", placeholder: "Auto", value: $settingsStore.server.maxLoadedModels)
                optionalIntRow(label: "Parallel Requests", placeholder: "Auto", value: $settingsStore.server.numParallel)

                HStack {
                    Text("Server Default Keep Alive")
                    Spacer()
                    TextField("5m", text: $settingsStore.server.defaultKeepAlive)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .frame(width: 120)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("16 GB Unified Memory Optimization")
                            .font(.system(size: 12, weight: .medium))
                        Text("Enables Flash Attention, q8_0 KV cache, 1 loaded model, and 15m keep-alive to prevent slow reloads.")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("Apply Preset") {
                        settingsStore.server.applyLowMemoryPreset()
                    }
                }
                .padding(.top, 2)
            }

            sectionBox("Diagnostics") {
                HStack {
                    Text(statusSummary)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(copiedLogs ? "Copied Logs" : "Copy Server Logs") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(processManager.recentLogs(), forType: .string)
                        copiedLogs = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedLogs = false
                        }
                    }
                }
            }
        }
    }

    private var statusSummary: String {
        switch processManager.state {
        case .running(let pid, let version, _):
            return "Running v\(version) (PID \(pid))"
        case .starting:
            return "Starting…"
        case .stopped:
            return "Stopped"
        case .failed(let message, _):
            return "Error: \(message)"
        }
    }

    private func sectionBox<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(NSColor.controlBackgroundColor))
            )
        }
    }

    private func optionalIntRow(label: String, placeholder: String, value: Binding<Int?>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(placeholder, text: Binding(
                get: { value.wrappedValue.map(String.init) ?? "" },
                set: { raw in
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    value.wrappedValue = trimmed.isEmpty ? nil : Int(trimmed)
                }
            ))
            .textFieldStyle(RoundedBorderTextFieldStyle())
            .frame(width: 120)
        }
    }

    private func optionalDoubleRow(label: String, placeholder: String, value: Binding<Double?>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(placeholder, text: Binding(
                get: { value.wrappedValue.map { String($0) } ?? "" },
                set: { raw in
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    value.wrappedValue = trimmed.isEmpty ? nil : Double(trimmed)
                }
            ))
            .textFieldStyle(RoundedBorderTextFieldStyle())
            .frame(width: 120)
        }
    }

    private func pathRow(
        label: String,
        value: Binding<String>,
        fallbackPlaceholder: String,
        chooseDirectories: Bool
    ) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .lineLimit(1)
            Spacer()
            TextField(fallbackPlaceholder, text: value)
                .textFieldStyle(RoundedBorderTextFieldStyle())
                .frame(width: 180)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = !chooseDirectories
                panel.canChooseDirectories = chooseDirectories
                panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let url = panel.url {
                    value.wrappedValue = url.path
                }
            }
        }
    }

    private var agentTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Defaults for new Code mode conversations. Each chat can switch approval mode independently.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                Spacer()
                Button("Reset Agent") {
                    settingsStore.resetAgentToDefaults()
                }
                .font(.system(size: 11.5))
            }

            sectionBox("Command Approvals") {
                Picker("Default Policy", selection: $settingsStore.agent.defaultApprovalMode) {
                    ForEach(CommandApprovalMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(SegmentedPickerStyle())

                Text("Ask prompts before every command. Safe auto-approves simple read, inspection, build, and test commands while prompting for chaining or destructive operations. Full Auto runs commands without prompting.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            sectionBox("Shell & Execution") {
                pathRow(
                    label: "Default Shell",
                    value: $settingsStore.agent.defaultShell,
                    fallbackPlaceholder: "Auto ($SHELL / /bin/zsh)",
                    chooseDirectories: false
                )
                HStack {
                    Text("Command Timeout (seconds)")
                    Spacer()
                    TextField("120", value: $settingsStore.agent.commandTimeoutSeconds, formatter: Self.intFormatter)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .frame(width: 90)
                }
                HStack {
                    Text("Max Tool Steps per Turn")
                    Spacer()
                    TextField("25", value: $settingsStore.agent.maxToolSteps, formatter: Self.intFormatter)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .frame(width: 90)
                }
                HStack {
                    Text("Model Output Cap (bytes)")
                    Spacer()
                    TextField("16384", value: $settingsStore.agent.maxModelOutputBytes, formatter: Self.intFormatter)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .frame(width: 90)
                }
            }
        }
    }

    private static let intFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .none
        f.allowsFloats = false
        f.minimum = 1
        return f
    }()
}
