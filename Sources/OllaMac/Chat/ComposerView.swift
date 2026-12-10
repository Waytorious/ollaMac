import AppKit
import OllamaKit
import SwiftUI
import UniformTypeIdentifiers

struct ComposerView: View {
    @ObservedObject var chatController: ChatController
    @Binding var replyTarget: ReplyTarget?
    @Binding var editingMessage: MessageRecord?
    @Binding var pendingDroppedURLs: [URL]
    let onNotice: (String) -> Void
    let onSendMessage: (String, [PreparedAttachment]) -> Void
    let onSubmitEdit: (MessageRecord, String) -> Void
    let onStop: () -> Void

    @State private var draftText: String = ""
    @State private var stagedAttachments: [PreparedAttachment] = []
    @State private var editorHeight: CGFloat = 28

    private var activeModel: OllamaModelInfo? {
        chatController.selectedModel
    }

    private var placeholderText: String {
        if editingMessage != nil {
            return "Edit message…"
        }
        if let model = activeModel {
            return "Message \(model.displayName)…"
        }
        return "Message…"
    }

    private var canSend: Bool {
        let hasText = !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if editingMessage != nil {
            return !chatController.isGenerating && hasText
        }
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
            if let editMsg = editingMessage {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.accentColor)
                        .frame(width: 3, height: 28)
                    Image(systemName: "pencil")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Editing Message")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(Color.accentColor)
                        Text(editMsg.content)
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button(action: {
                        editingMessage = nil
                        draftText = ""
                    }) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help("Cancel Edit")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(NSColor.controlBackgroundColor).opacity(0.6))
                )
            } else if let reply = replyTarget {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.accentColor)
                        .frame(width: 3, height: 30)
                    Image(systemName: reply.isPartialQuote ? "quote.bubble" : "arrowshape.turn.up.left")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(reply.isPartialQuote ? "Quoting \(reply.senderLabel)" : "Replying to \(reply.senderLabel)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(Color.accentColor)
                        Text(reply.excerpt)
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button(action: {
                        replyTarget = nil
                    }) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help("Cancel Reply")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(NSColor.controlBackgroundColor).opacity(0.6))
                )
            }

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
                        ForEach(Array(stagedAttachments.enumerated()), id: \.element.id) { idx, item in
                            StagedAttachmentChip(
                                attachment: item,
                                isUnsupported: unsupportedStagedAttachments.contains(where: { $0.id == item.id }),
                                onPreview: {
                                    QuickLookPreviewManager.shared.present(
                                        urls: stagedAttachments.map(\.storageURL),
                                        initialIndex: idx
                                    )
                                },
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
                    isDisabled: chatController.selectedModelName.isEmpty || editingMessage != nil,
                    entries: attachMenuEntries
                ) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 25))
                        .foregroundColor(
                            (chatController.selectedModelName.isEmpty || editingMessage != nil)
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
                    onSubmit: triggerSubmit,
                    onCancel: handleCancelShortcut,
                    onPasteFileURLs: handleIncomingURLs,
                    onPasteImageData: handlePastedImageData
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
                    Button(action: triggerSubmit) {
                        Image(systemName: editingMessage != nil ? "checkmark.circle.fill" : "arrow.up.circle.fill")
                            .font(.system(size: 26))
                            .foregroundColor(canSend ? Color.accentColor : Color(NSColor.tertiaryLabelColor))
                            .frame(width: 30, height: 34)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(!canSend)
                    .help(editingMessage != nil ? "Save & Resend" : "Send")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(AppTheme.chatBackground)
        .overlay(
            Rectangle()
                .fill(AppTheme.hairline.opacity(0.5))
                .frame(height: 0.5),
            alignment: .top
        )
        .onChange(of: editingMessage?.id) { newId in
            if newId != nil, let edit = editingMessage {
                draftText = edit.content
            }
        }
        .onChange(of: pendingDroppedURLs) { urls in
            guard !urls.isEmpty else { return }
            let incoming = urls
            pendingDroppedURLs = []
            handleIncomingURLs(incoming)
        }
    }

    private func triggerSubmit() {
        guard canSend else { return }
        if let editTarget = editingMessage {
            let updatedText = draftText
            editingMessage = nil
            draftText = ""
            onSubmitEdit(editTarget, updatedText)
            return
        }

        let text = draftText
        let attachments = stagedAttachments
        draftText = ""
        stagedAttachments = []
        onSendMessage(text, attachments)
    }

    private func handleCancelShortcut() {
        if editingMessage != nil {
            editingMessage = nil
            draftText = ""
        } else if replyTarget != nil {
            replyTarget = nil
        }
    }

    private func handleIncomingURLs(_ urls: [URL]) {
        Task { @MainActor in
            for url in urls {
                guard let kind = AttachmentProcessor.classify(url: url) else {
                    onNotice("Unsupported file type: \(url.lastPathComponent).")
                    continue
                }
                if let model = chatController.selectedModel,
                   case .unsupported(let reason) = model.supportStatus(for: kind) {
                    onNotice(reason)
                    continue
                }
                do {
                    let prepared = try await chatController.attachmentProcessor.process(url: url)
                    stagedAttachments.append(prepared)
                } catch {
                    onNotice(error.localizedDescription)
                }
            }
        }
    }

    private func handlePastedImageData(_ data: Data) {
        Task { @MainActor in
            if let model = chatController.selectedModel,
               case .unsupported(let reason) = model.supportStatus(for: .image) {
                onNotice(reason)
                return
            }
            do {
                let prepared = try await chatController.attachmentProcessor.processImageData(data)
                stagedAttachments.append(prepared)
            } catch {
                onNotice(error.localizedDescription)
            }
        }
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
            handleIncomingURLs(panel.urls)
        }
    }
}

private struct StagedAttachmentChip: View {
    let attachment: PreparedAttachment
    let isUnsupported: Bool
    let onPreview: () -> Void
    let onRemove: () -> Void

    @State private var thumbImage: NSImage?

    var body: some View {
        HStack(spacing: 6) {
            if attachment.kind == .image {
                Group {
                    if let img = thumbImage ?? AttachmentMediaHelper.shared.cachedImageThumbnail(for: attachment.storageURL.path) {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 24, height: 24)
                            .clipped()
                            .cornerRadius(4)
                    } else {
                        Image(systemName: "photo")
                            .font(.system(size: 13))
                            .foregroundColor(Color.accentColor)
                    }
                }
                .onAppear {
                    if thumbImage == nil && AttachmentMediaHelper.shared.cachedImageThumbnail(for: attachment.storageURL.path) == nil {
                        Task { @MainActor in
                            thumbImage = await AttachmentMediaHelper.shared.loadImageThumbnail(path: attachment.storageURL.path, maxPixelSize: 96)
                        }
                    }
                }
            } else if attachment.kind == .video {
                Group {
                    if let thumb = thumbImage ?? AttachmentMediaHelper.shared.cachedVideoThumbnail(for: attachment.storageURL.path) {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 24, height: 24)
                            .clipped()
                            .cornerRadius(4)
                    } else {
                        Image(systemName: "film")
                            .font(.system(size: 13))
                            .foregroundColor(isUnsupported ? Color(NSColor.systemOrange) : Color.accentColor)
                    }
                }
                .onAppear {
                    if thumbImage == nil && AttachmentMediaHelper.shared.cachedVideoThumbnail(for: attachment.storageURL.path) == nil {
                        Task { @MainActor in
                            thumbImage = await AttachmentMediaHelper.shared.loadVideoThumbnail(path: attachment.storageURL.path)
                        }
                    }
                }
            } else {
                Image(nsImage: AttachmentMediaHelper.shared.fileIcon(for: attachment.filename, path: attachment.storageURL.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 18, height: 18)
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
        .contentShape(Rectangle())
        .onTapGesture(perform: onPreview)
    }
}
