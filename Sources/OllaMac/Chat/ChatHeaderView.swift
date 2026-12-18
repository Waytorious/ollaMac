import AppKit
import OllamaKit
import SwiftUI

struct ModelPickerToolbarView: View {
    @ObservedObject var processManager: OllamaProcessManager
    @ObservedObject var chatController: ChatController
    let onOpenModels: () -> Void

    @State private var isHovering = false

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
        HStack(spacing: 10) {
            NativeMenuButton(anchorEdge: .bottom, entries: menuEntries) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)

                    Text(headerTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color(NSColor.labelColor))
                        .lineLimit(1)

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
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            isHovering
                                ? Color(NSColor.labelColor).opacity(0.08)
                                : Color(NSColor.labelColor).opacity(0.04)
                        )
                )
            }
            .onHover { hovering in
                isHovering = hovering
            }
            .help("Choose Model")

            ModelLoadingIndicatorView(
                streamingState: chatController.streamingState(for: chatController.selectedConversationId)
            )
            .id(chatController.selectedConversationId ?? "none")

            if let convId = chatController.selectedConversationId,
               let conv = chatController.conversations.first(where: { $0.id == convId }) {
                Button(action: {
                    chatController.togglePin(id: convId)
                }) {
                    Image(systemName: conv.pinned ? "pin.fill" : "pin")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(conv.pinned ? Color.accentColor : Color(NSColor.secondaryLabelColor))
                        .frame(width: 24, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(conv.pinned ? Color.accentColor.opacity(0.12) : Color(NSColor.labelColor).opacity(0.04))
                        )
                }
                .buttonStyle(PlainButtonStyle())
                .help(conv.pinned ? "Unpin Chat (⇧⌘P)" : "Pin Chat (⇧⌘P)")
            }
        }
        .fixedSize()
    }

    private func menuEntries() -> [NativeMenuEntry] {
        var result: [NativeMenuEntry] = []

        if chatController.chatModels.isEmpty {
            result.append(.item(title: "No models installed", isEnabled: false, action: {}))
        } else {
            for model in chatController.chatModels {
                let modelName = model.name
                result.append(
                    .item(
                        title: modelLabel(for: model),
                        isEnabled: true,
                        isChecked: modelName == chatController.selectedModelName,
                        action: {
                            chatController.selectModel(modelName)
                        }
                    )
                )
            }
        }

        result.append(.separator)
        result.append(
            .item(
                title: "Manage Models…",
                systemImage: "square.stack.3d.up",
                isEnabled: true,
                action: onOpenModels
            )
        )
        return result
    }

    private func modelLabel(for model: OllamaModelInfo) -> String {
        var tags: [String] = []
        if model.supportsImages { tags.append("Vision") }
        if model.capabilities.supportsThinking { tags.append("Thinking") }
        let suffix = tags.isEmpty ? model.formattedSize : "\(tags.joined(separator: " · ")) · \(model.formattedSize)"
        return "\(model.name) (\(suffix))"
    }
}

private struct ModelLoadingIndicatorView: View {
    @ObservedObject var streamingState: StreamingSessionState

    private var statusText: String {
        switch streamingState.phase {
        case .searchingWeb:
            return "Searching the web…"
        case .runningTool(let title):
            return "Running \(title)…"
        case .awaitingApproval:
            return "Waiting for approval…"
        case .loadingModel:
            return "Loading model…"
        case .generating:
            return "Thinking…"
        }
    }

    private var shouldShow: Bool {
        if streamingState.isWaitingForFirstToken {
            return true
        }
        guard streamingState.messageId != nil else { return false }
        switch streamingState.phase {
        case .searchingWeb, .runningTool, .awaitingApproval:
            return true
        case .loadingModel, .generating:
            return false
        }
    }

    var body: some View {
        if shouldShow {
            HStack(spacing: 5) {
                ProgressView()
                    .scaleEffect(0.55)
                    .frame(width: 14, height: 14)
                Text(statusText)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
    }
}
