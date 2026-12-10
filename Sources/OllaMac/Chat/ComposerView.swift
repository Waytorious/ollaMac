import AppKit
import OllamaKit
import SwiftUI
import UniformTypeIdentifiers

struct ComposerView: View {
    @ObservedObject var chatController: ChatController
    @Binding var draftText: String
    @Binding var stagedAttachments: [PreparedAttachment]
    let onAttachFiles: ([URL]) -> Void
    let onPasteImageData: (Data) -> Void
    let onSend: () -> Void
    let onStop: () -> Void

    @State private var editorHeight: CGFloat = 28

    private var activeModel: OllamaModelInfo? {
        chatController.selectedModel
    }

    private var placeholderText: String {
        if let model = activeModel {
            return "Message \(model.displayName)…"
        }
        return "Message…"
    }

    private var canSend: Bool {
        let hasText = !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasValidAttachments = !stagedAttachments.isEmpty && unsupportedStagedAttachments.isEmpty
        return !chatController.isGenerating && !chatController.selectedModelName.isEmpty && (hasText || hasValidAttachments) && unsupportedStagedAttachments.isEmpty
    }

    private var unsupportedStagedAttachments: [PreparedAttachment] {
        guard let model = activeModel else { return [] }
        return stagedAttachments.filter { !model.supportStatus(for: $0.kind).isSupported }
    }

    private var firstVisionModel: OllamaModelInfo? {
        chatController.chatModels.first(where: { $0.supportsImages })
    }

    var body: some View {
        VStack(spacing: 8) {
            if !unsupportedStagedAttachments.isEmpty, let firstBad = unsupportedStagedAttachments.first {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(Color(NSColor.systemOrange))
                        .font(.system(size: 12))
                    Text("\(activeModel?.displayName ?? "Selected model") doesn't support \(firstBad.kind.rawValue)s.")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color(NSColor.labelColor))
                    Spacer()
                    if let visionModel = firstVisionModel {
                        Button("Switch to \(visionModel.displayName)") {
                            chatController.selectModel(visionModel.name)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                    }
                    Button("Remove Unsupported") {
                        let badIDs = Set(unsupportedStagedAttachments.map(\.id))
                        stagedAttachments.removeAll { badIDs.contains($0.id) }
                    }
                    .font(.system(size: 11.5))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(NSColor.systemOrange).opacity(0.14))
                )
            }

            if !stagedAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(stagedAttachments) { item in
                            StagedAttachmentChip(
                                attachment: item,
                                isUnsupported: unsupportedStagedAttachments.contains(where: { $0.id == item.id }),
                                onRemove: {
                                    stagedAttachments.removeAll { $0.id == item.id }
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                NativeMenuButton(
                    anchorEdge: .top,
                    isDisabled: chatController.selectedModelName.isEmpty,
                    entries: attachMenuEntries
                ) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 25))
                        .foregroundColor(
                            chatController.selectedModelName.isEmpty
                                ? Color(NSColor.tertiaryLabelColor)
                                : Color(NSColor.secondaryLabelColor)
                        )
                        .frame(width: 30, height: 34)
                        .contentShape(Rectangle())
                }
                .help("Attach Photos, Videos, or Files")

                ComposerTextView(
                    text: $draftText,
                    dynamicHeight: $editorHeight,
                    placeholder: placeholderText,
                    isDisabled: chatController.selectedModelName.isEmpty,
                    onSubmit: {
                        if canSend {
                            onSend()
                        }
                    },
                    onPasteFileURLs: onAttachFiles,
                    onPasteImageData: onPasteImageData
                )
                .frame(height: editorHeight)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(AppTheme.composerFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(AppTheme.hairline.opacity(0.65), lineWidth: 0.75)
                )

                if chatController.isGenerating {
                    Button(action: onStop) {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 26))
                            .foregroundColor(Color(NSColor.systemRed))
                            .frame(width: 30, height: 34)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help("Stop Generating (⌘.)")
                } else {
                    Button(action: onSend) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 26))
                            .foregroundColor(canSend ? Color.accentColor : Color(NSColor.tertiaryLabelColor))
                            .frame(width: 30, height: 34)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(!canSend)
                    .help("Send")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            AdaptiveSurfaceView(role: .composer)
        )
        .overlay(
            Rectangle()
                .fill(AppTheme.hairline.opacity(0.5))
                .frame(height: 0.5),
            alignment: .top
        )
    }

    private func attachMenuEntries() -> [NativeMenuEntry] {
        [
            attachEntry(title: "Attach Photo…", kind: .image, systemImage: "photo"),
            attachEntry(title: "Attach Video…", kind: .video, systemImage: "film"),
            attachEntry(title: "Attach Document or File…", kind: .document, systemImage: "doc")
        ]
    }

    private func attachEntry(title: String, kind: AttachmentKind, systemImage: String) -> NativeMenuEntry {
        let status = activeModel?.supportStatus(for: kind) ?? .supported
        let labelText: String = {
            if case .unsupported = status {
                return "\(title) (Not supported by \(activeModel?.displayName ?? "model"))"
            }
            return title
        }()
        return .item(
            title: labelText,
            systemImage: systemImage,
            isEnabled: status.isSupported,
            action: {
                openFilePicker(for: kind)
            }
        )
    }

    private func openFilePicker(for kind: AttachmentKind) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = AttachmentProcessor.allowedContentTypes(
            for: chatController.activeCapabilities,
            categoryFilter: kind
        )
        if panel.runModal() == .OK {
            onAttachFiles(panel.urls)
        }
    }
}

private struct StagedAttachmentChip: View {
    let attachment: PreparedAttachment
    let isUnsupported: Bool
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if attachment.kind == .image, let img = NSImage(contentsOf: attachment.storageURL) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 24, height: 24)
                    .clipped()
                    .cornerRadius(4)
            } else {
                Image(systemName: attachment.kind == .video ? "film" : "doc.text")
                    .font(.system(size: 13))
                    .foregroundColor(isUnsupported ? Color(NSColor.systemOrange) : Color.accentColor)
            }

            Text(attachment.filename)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: 160)

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isUnsupported ? Color(NSColor.systemOrange).opacity(0.16) : Color(NSColor.controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isUnsupported ? Color(NSColor.systemOrange) : AppTheme.hairline.opacity(0.5), lineWidth: 0.75)
        )
    }
}

