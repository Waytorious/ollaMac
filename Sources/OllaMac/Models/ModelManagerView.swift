import AppKit
import OllamaKit
import SwiftUI

struct ModelManagerView: View {
    @ObservedObject var chatController: ChatController
    let onClose: () -> Void

    @State private var selectedTab: Int = 0
    @State private var customTag: String = ""
    @State private var modelToDelete: OllamaModelInfo?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Models")
                    .font(.system(size: 16, weight: .bold))

                Spacer()

                Picker("", selection: $selectedTab) {
                    Text("Installed (\(chatController.models.count))").tag(0)
                    Text("Download").tag(1)
                }
                .pickerStyle(SegmentedPickerStyle())
                .frame(width: 240)

                Spacer()

                Button("Refresh") {
                    Task { @MainActor in
                        await chatController.refreshModels()
                    }
                }
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)

            Divider()

            if let pull = chatController.pullState {
                pullBanner(pull)
                Divider()
            }

            if selectedTab == 0 {
                installedListView
            } else {
                downloadCatalogView
            }
        }
        .frame(width: 620, height: 500)
        .alert(item: $modelToDelete) { model in
            Alert(
                title: Text("Delete \(model.name)?"),
                message: Text("This removes the model weights from disk. You can re-download it later."),
                primaryButton: .destructive(Text("Delete")) {
                    Task { @MainActor in
                        await chatController.deleteModel(name: model.name)
                    }
                },
                secondaryButton: .cancel()
            )
        }
    }

    private func pullBanner(_ pull: ModelPullState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Downloading \(pull.modelName)")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if pull.totalBytes > 0 {
                    let done = ByteCountFormatter.string(fromByteCount: pull.completedBytes, countStyle: .file)
                    let total = ByteCountFormatter.string(fromByteCount: pull.totalBytes, countStyle: .file)
                    Text("\(done) / \(total)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                Button("Cancel") {
                    chatController.cancelPull()
                }
                .font(.system(size: 11.5))
            }

            ProgressView(value: pull.totalBytes > 0 ? pull.fractionCompleted : nil)

            Text(pull.status)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(NSColor.controlBackgroundColor))
    }

    @ViewBuilder
    private var installedListView: some View {
        if chatController.models.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "tray")
                    .font(.system(size: 32))
                    .foregroundColor(.secondary)
                Text("No Installed Models")
                    .font(.system(size: 15, weight: .semibold))
                Text("Switch to the Download tab to pull a model.")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                Button("Browse Downloads") {
                    selectedTab = 1
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(chatController.models) { model in
                        installedModelRow(model)
                    }
                }
                .padding(16)
            }
        }
    }

    private func installedModelRow(_ model: OllamaModelInfo) -> some View {
        let runningInfo = chatController.runningModels.first(where: { $0.name == model.name })
        let isActive = chatController.selectedModelName == model.name

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(model.name)
                        .font(.system(size: 13.5, weight: .semibold))
                    if isActive {
                        badge("Active", color: Color.accentColor)
                    }
                    if runningInfo != nil {
                        badge("Loaded", color: Color(NSColor.systemGreen))
                    }
                }

                HStack(spacing: 8) {
                    Text(model.formattedSize)
                    if !model.parameterSize.isEmpty {
                        Text("· \(model.parameterSize)")
                    }
                    if !model.quantizationLevel.isEmpty {
                        Text("· \(model.quantizationLevel)")
                    }
                    if model.capabilities.contextLength > 0 {
                        Text("· \(model.capabilities.contextLength / 1024)K ctx")
                    }
                }
                .font(.system(size: 11))
                .foregroundColor(.secondary)

                HStack(spacing: 6) {
                    if model.supportsImages {
                        badge("Vision", color: Color(NSColor.systemBlue))
                    }
                    if model.capabilities.supportsThinking {
                        badge("Thinking", color: Color(NSColor.systemPurple))
                    }
                    if model.capabilities.supportsTools {
                        badge("Tools", color: Color(NSColor.systemTeal))
                    }
                    if model.capabilities.isEmbeddingOnly {
                        badge("Embedding", color: Color(NSColor.systemGray))
                    }
                }
            }

            Spacer()

            HStack(spacing: 8) {
                if runningInfo != nil {
                    Button("Unload") {
                        Task { @MainActor in
                            await chatController.unloadModel(name: model.name)
                        }
                    }
                    .help("Unload from memory")
                }

                if model.isChatCapable && !isActive {
                    Button("Use") {
                        chatController.selectModel(model.name)
                        onClose()
                    }
                }

                Button(action: {
                    modelToDelete = model
                }) {
                    Image(systemName: "trash")
                        .foregroundColor(Color(NSColor.systemRed))
                }
                .buttonStyle(PlainButtonStyle())
                .help("Delete \(model.name)")
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(NSColor.controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isActive ? Color.accentColor.opacity(0.6) : AppTheme.hairline.opacity(0.4), lineWidth: 0.75)
        )
    }

    private var downloadCatalogView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Enter any Ollama model tag (e.g. llama3.2:3b, qwen2.5-vl:7b)", text: $customTag, onCommit: startCustomPull)
                    .textFieldStyle(RoundedBorderTextFieldStyle())

                Button("Download", action: startCustomPull)
                    .disabled(customTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || chatController.pullState != nil)
            }
            .padding(16)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    Text("Recommended Models")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)

                    ForEach(OllamaModelCatalog.recommended) { option in
                        let alreadyInstalled = chatController.models.contains(where: { $0.name == option.tag })
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(option.title)
                                        .font(.system(size: 13.5, weight: .semibold))
                                    Text(option.tag)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.secondary)
                                    badge(option.category.rawValue, color: Color.accentColor)
                                    if option.supportsVision {
                                        badge("Vision", color: Color(NSColor.systemBlue))
                                    }
                                    if option.supportsThinking {
                                        badge("Thinking", color: Color(NSColor.systemPurple))
                                    }
                                }
                                Text(option.summary)
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Text(option.approximateSize)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)

                            if alreadyInstalled {
                                Text("Installed")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(Color(NSColor.systemGreen))
                            } else {
                                Button("Download") {
                                    Task { @MainActor in
                                        await chatController.pullModel(tag: option.tag)
                                    }
                                }
                                .disabled(chatController.pullState != nil)
                            }
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(NSColor.controlBackgroundColor))
                        )
                    }
                }
                .padding(16)
            }
        }
    }

    private func startCustomPull() {
        let tag = customTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty, chatController.pullState == nil else { return }
        Task { @MainActor in
            await chatController.pullModel(tag: tag)
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(color.opacity(0.14))
            )
    }
}
