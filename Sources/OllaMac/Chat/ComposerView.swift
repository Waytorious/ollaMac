import AppKit
import OllamaKit
import SwiftUI
import UniformTypeIdentifiers

enum DroppedChatItem: Equatable {
    case fileURL(URL, deleteTempOnFinish: Bool)
    case imageData(Data, filename: String)
    case textSnippet(String)
    case unsupportedNotice(String)
}

struct ComposerView: View {
    @ObservedObject var chatController: ChatController
    @Binding var replyTarget: ReplyTarget?
    @Binding var editingMessage: MessageRecord?
    @Binding var pendingDroppedItems: [DroppedChatItem]
    let onNotice: (String) -> Void
    let onSendMessage: (String, [PreparedAttachment]) -> Void
    let onSubmitEdit: (MessageRecord, String) -> Void
    let onStop: () -> Void

    @State private var draftText: String = ""
    @State private var stagedAttachments: [PreparedAttachment] = []
    @State private var editorHeight: CGFloat = 28
    @State private var loadedConversationId: String? = nil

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
                        .font(.system(size: 24))
                        .foregroundColor(
                            (chatController.selectedModelName.isEmpty || editingMessage != nil)
                                ? Color(NSColor.tertiaryLabelColor)
                                : Color(NSColor.secondaryLabelColor)
                        )
                        .frame(width: 28, height: 34)
                        .contentShape(Rectangle())
                }
                .help("Attach Photos, Videos, or Files")

                let webEnabled = chatController.isWebAccessEnabledForSelectedConversation
                Button(action: {
                    chatController.toggleWebAccessForSelectedConversation()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "globe")
                            .font(.system(size: 13.5, weight: webEnabled ? .semibold : .regular))
                    }
                    .foregroundColor(webEnabled ? Color.accentColor : Color(NSColor.secondaryLabelColor))
                    .frame(width: 28, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .fill(webEnabled ? Color.accentColor.opacity(0.14) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .stroke(webEnabled ? Color.accentColor.opacity(0.45) : AppTheme.hairline.opacity(0.4), lineWidth: 0.75)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(chatController.selectedModelName.isEmpty || editingMessage != nil)
                .help(webEnabled ? "Web Access On (click to turn off · ⇧⌘W)" : "Web Access Off (click to enable live web search · ⇧⌘W)")
                .padding(.bottom, 2)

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
                .padding(.horizontal, 10)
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
        .onAppear {
            syncComposerState(to: chatController.selectedConversationId)
        }
        .onChange(of: chatController.selectedConversationId) { newId in
            syncComposerState(to: newId)
        }
        .onChange(of: draftText) { newValue in
            if newValue.isEmpty && editorHeight > 28 {
                editorHeight = 28
            }
            if editingMessage == nil, let convId = chatController.selectedConversationId {
                chatController.setDraftText(newValue, for: convId)
            }
        }
        .onChange(of: stagedAttachments) { newAttachments in
            if editingMessage == nil, let convId = chatController.selectedConversationId {
                chatController.setStagedAttachments(newAttachments, for: convId)
            }
        }
        .onChange(of: editingMessage?.id) { newId in
            if newId != nil, let edit = editingMessage {
                draftText = edit.content
            } else if let convId = chatController.selectedConversationId {
                draftText = chatController.draftText(for: convId)
            }
        }
        .onChange(of: pendingDroppedItems) { items in
            guard !items.isEmpty else { return }
            let incoming = items
            pendingDroppedItems = []
            handleDroppedItems(incoming)
        }
        .onReceive(NotificationCenter.default.publisher(for: .ollamacInsertComposerReference)) { note in
            guard let ref = note.object as? String, !ref.isEmpty else { return }
            guard chatController.selectedConversationId != nil else { return }
            if !draftText.isEmpty && !draftText.hasSuffix(" ") && !draftText.hasSuffix("\n") {
                draftText.append(" ")
            }
            draftText.append(ref)
            NotificationCenter.default.post(name: .ollamacFocusComposer, object: nil)
        }
    }

    private func syncComposerState(to newConversationId: String?) {
        guard loadedConversationId != newConversationId else { return }
        if editingMessage == nil, let oldId = loadedConversationId {
            chatController.setDraftText(draftText, for: oldId)
            chatController.setStagedAttachments(stagedAttachments, for: oldId)
        }
        loadedConversationId = newConversationId
        if editingMessage == nil {
            draftText = chatController.draftText(for: newConversationId)
            stagedAttachments = chatController.stagedAttachments(for: newConversationId)
        }
        if draftText.isEmpty {
            editorHeight = 28
        }
    }

    private func triggerSubmit() {
        guard canSend else { return }
        if let editTarget = editingMessage {
            let updatedText = draftText
            editingMessage = nil
            draftText = ""
            editorHeight = 28
            onSubmitEdit(editTarget, updatedText)
            return
        }

        let text = draftText
        let attachments = stagedAttachments
        draftText = ""
        editorHeight = 28
        stagedAttachments = []
        if let convId = chatController.selectedConversationId {
            chatController.setDraftText("", for: convId)
            chatController.setStagedAttachments([], for: convId)
        }
        onSendMessage(text, attachments)
    }

    private func handleCancelShortcut() {
        if editingMessage != nil {
            editingMessage = nil
            draftText = ""
            editorHeight = 28
        } else if replyTarget != nil {
            replyTarget = nil
        }
    }

    private func handleDroppedItems(_ items: [DroppedChatItem]) {
        Task { @MainActor in
            for item in items {
                switch item {
                case .fileURL(let url, let deleteTempOnFinish):
                    await processIncomingURL(url, deleteWhenFinished: deleteTempOnFinish)
                case .imageData(let data, let filename):
                    await processIncomingImageData(data, filename: filename)
                case .textSnippet(let snippet):
                    let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    if draftText.isEmpty {
                        draftText = trimmed
                    } else if draftText.hasSuffix(" ") || draftText.hasSuffix("\n") {
                        draftText += trimmed
                    } else {
                        draftText += "\n" + trimmed
                    }
                case .unsupportedNotice(let msg):
                    onNotice(msg)
                }
            }
        }
    }

    private func handleIncomingURLs(_ urls: [URL]) {
        Task { @MainActor in
            for url in urls {
                await processIncomingURL(url, deleteWhenFinished: false)
            }
        }
    }

    private func processIncomingURL(_ url: URL, deleteWhenFinished: Bool) async {
        defer {
            if deleteWhenFinished {
                try? FileManager.default.removeItem(at: url)
            }
        }
        guard let kind = AttachmentProcessor.classify(url: url) else {
            onNotice("Unsupported file type: \(url.lastPathComponent).")
            return
        }
        if let model = chatController.selectedModel,
           case .unsupported(let reason) = model.supportStatus(for: kind) {
            onNotice(reason)
            return
        }
        do {
            let prepared = try await chatController.attachmentProcessor.process(url: url)
            stagedAttachments.append(prepared)
        } catch {
            onNotice(error.localizedDescription)
        }
    }

    private func handlePastedImageData(_ data: Data) {
        Task { @MainActor in
            await processIncomingImageData(data, filename: "Clipboard.png")
        }
    }

    private func processIncomingImageData(_ data: Data, filename: String) async {
        if let model = chatController.selectedModel,
           case .unsupported(let reason) = model.supportStatus(for: .image) {
            onNotice(reason)
            return
        }
        do {
            let prepared = try await chatController.attachmentProcessor.processImageData(data, filename: filename)
            stagedAttachments.append(prepared)
        } catch {
            onNotice(error.localizedDescription)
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
                    if let img = thumbImage ?? AttachmentMediaHelper.shared.cachedImageThumbnail(for: attachment.storageURL.path, maxPixelSize: 128) {
                        Image(nsImage: img)
                            .resizable()
                            .interpolation(.high)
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
                    if thumbImage == nil && AttachmentMediaHelper.shared.cachedImageThumbnail(for: attachment.storageURL.path, maxPixelSize: 128) == nil {
                        Task { @MainActor in
                            thumbImage = await AttachmentMediaHelper.shared.loadImageThumbnail(path: attachment.storageURL.path, maxPixelSize: 128)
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
