import OllamaKit
import SwiftUI

struct ChatHeaderView: View {
    @ObservedObject var processManager: OllamaProcessManager
    @ObservedObject var chatController: ChatController
    let onOpenModels: () -> Void
    let onOpenSettings: () -> Void

    private var activeModel: OllamaModelInfo? {
        chatController.selectedModel
    }

    private var headerTitle: String {
        if let model = activeModel {
            return model.displayName
        }
        if !chatController.selectedModelName.isEmpty {
            return chatController.selectedModelName
        }
        return "Select a Model"
    }

    private var statusDotColor: Color {
        switch processManager.state {
        case .running:
            return Color(NSColor.systemGreen)
        case .starting:
            return Color(NSColor.systemOrange)
        case .failed:
            return Color(NSColor.systemRed)
        case .stopped:
            return Color(NSColor.secondaryLabelColor)
        }
    }

    var body: some View {
        ZStack {
            AdaptiveSurfaceView(role: .header)

            HStack(spacing: 12) {
                Menu {
                    if chatController.chatModels.isEmpty {
                        Text("No models installed")
                    } else {
                        ForEach(chatController.chatModels) { model in
                            Button(action: {
                                chatController.selectModel(model.name)
                            }) {
                                HStack {
                                    Text(modelLabel(for: model))
                                    if model.name == chatController.selectedModelName {
                                        Spacer()
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }

                    Divider()

                    Button("Manage Models…", action: onOpenModels)
                } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 7, height: 7)

                        Text(headerTitle)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(Color(NSColor.labelColor))

                        if let model = activeModel {
                            if model.supportsImages {
                                Image(systemName: "eye")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                            if model.capabilities.supportsThinking {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                        }

                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color(NSColor.controlBackgroundColor).opacity(0.55))
                    )
                }
                .menuStyle(BorderlessButtonMenuStyle())
                .fixedSize()
                .help("Choose Model")

                Spacer()

                if chatController.isWaitingForFirstToken {
                    HStack(spacing: 5) {
                        ProgressView()
                            .scaleEffect(0.55)
                            .frame(width: 14, height: 14)
                        Text("Loading model…")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }

                Button(action: onOpenModels) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(NSColor.secondaryLabelColor))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(PlainButtonStyle())
                .help("Manage Models (⌘M)")

                Button(action: onOpenSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(NSColor.secondaryLabelColor))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(PlainButtonStyle())
                .help("Settings (⌘,)")
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 50)
        .overlay(
            Rectangle()
                .fill(AppTheme.hairline)
                .frame(height: 0.5),
            alignment: .bottom
        )
    }

    private func modelLabel(for model: OllamaModelInfo) -> String {
        var tags: [String] = []
        if model.supportsImages { tags.append("Vision") }
        if model.capabilities.supportsThinking { tags.append("Thinking") }
        let suffix = tags.isEmpty ? model.formattedSize : "\(tags.joined(separator: " · ")) · \(model.formattedSize)"
        return "\(model.name) (\(suffix))"
    }
}
