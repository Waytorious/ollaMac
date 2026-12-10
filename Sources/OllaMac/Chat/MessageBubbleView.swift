import AppKit
import OllamaKit
import SwiftUI

struct MessageBubbleView: View {
    let message: MessageRecord
    let attachments: [AttachmentRecord]
    let showTail: Bool
    let isStreaming: Bool
    let streamingState: StreamingSessionState
    let maxContentWidth: CGFloat
    let referencedMessage: MessageRecord?
    let isHighlighted: Bool
    let isLastAssistantMessage: Bool
    let onReply: (String?) -> Void
    let onJumpToMessage: (String) -> Void
    let onQuickLookAttachments: ([AttachmentRecord], Int) -> Void
    let onRegenerate: (() -> Void)?
    let onEditAndResend: (() -> Void)?
    let onDelete: () -> Void

    private var isOutgoing: Bool {
        message.role == "user"
    }

    private var canInteract: Bool {
        !isStreaming && (!message.content.isEmpty || !attachments.isEmpty)
    }

    private var referencedSenderLabel: String {
        guard let ref = referencedMessage else {
            return isOutgoing ? "Assistant" : "Message"
        }
        if ref.role == "user" {
            return "You"
        }
        return ref.modelName.isEmpty ? "Assistant" : ref.modelName
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if isOutgoing {
                Spacer(minLength: 70)
            }

            VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 6) {
                if !attachments.isEmpty {
                    VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 6) {
                        ForEach(Array(attachments.enumerated()), id: \.element.id) { idx, att in
                            AttachmentChipRow(
                                attachment: att,
                                isOutgoing: isOutgoing,
                                onQuickLook: {
                                    onQuickLookAttachments(attachments, idx)
                                }
                            )
                        }
                    }
                }

                if isOutgoing {
                    if !message.content.isEmpty || !message.replyQuote.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            if !message.replyQuote.isEmpty {
                                QuotedReplyPreviewBubble(
                                    senderLabel: referencedSenderLabel,
                                    excerpt: message.replyQuote,
                                    isOutgoing: true,
                                    onTap: {
                                        if !message.replyToMessageId.isEmpty {
                                            onJumpToMessage(message.replyToMessageId)
                                        }
                                    }
                                )
                            }

                            if !message.content.isEmpty {
                                Text(message.content)
                                    .font(.system(size: 13.5))
                                    .foregroundColor(AppTheme.outgoingText)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .selectableTextIfAvailable()
                            }
                        }
                        .padding(.leading, 13)
                        .padding(.trailing, showTail ? 19 : 13)
                        .padding(.vertical, 9)
                        .background(
                            ChatBubbleShape(isOutgoing: true, showTail: showTail)
                                .fill(AppTheme.outgoingBubble)
                        )
                    }
                } else if isStreaming {
                    StreamingAssistantContentView(
                        messageId: message.id,
                        streamingState: streamingState,
                        showTail: showTail,
                        maxContentWidth: max(120, maxContentWidth - 34)
                    )
                } else {
                    let blocks = RichTextRenderCache.shared.parsedBlocks(for: message)
                    if !blocks.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            if !message.replyQuote.isEmpty {
                                QuotedReplyPreviewBubble(
                                    senderLabel: referencedSenderLabel,
                                    excerpt: message.replyQuote,
                                    isOutgoing: false,
                                    onTap: {
                                        if !message.replyToMessageId.isEmpty {
                                            onJumpToMessage(message.replyToMessageId)
                                        }
                                    }
                                )
                            }

                            MarkdownBlocksView(
                                messageId: message.id,
                                blocks: blocks,
                                maxContentWidth: max(120, maxContentWidth - 34),
                                isStreaming: false,
                                onQuoteSelection: { selectedQuote in
                                    onReply(selectedQuote)
                                }
                            )
                        }
                        .padding(.leading, showTail ? 19 : 13)
                        .padding(.trailing, 13)
                        .padding(.vertical, 10)
                        .background(
                            ChatBubbleShape(isOutgoing: false, showTail: showTail)
                                .fill(AppTheme.incomingBubble)
                        )
                    }
                }
            }
            .frame(maxWidth: maxContentWidth, alignment: isOutgoing ? .trailing : .leading)
            .overlay(
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .stroke(Color.accentColor.opacity(isHighlighted ? 0.75 : 0.0), lineWidth: 2)
                    .animation(.easeOut(duration: 0.25), value: isHighlighted)
            )
            .contextMenu {
                if !message.content.isEmpty {
                    Button("Copy Text", action: copyMessageText)
                }
                if canInteract {
                    Button("Reply") {
                        onReply(nil)
                    }
                }
                if !isOutgoing, !isStreaming, let onRegenerate {
                    Button("Regenerate Response", action: onRegenerate)
                }
                if isOutgoing, !isStreaming, let onEditAndResend {
                    Button("Edit & Resend…", action: onEditAndResend)
                }
                if !isStreaming {
                    Divider()
                    Button("Delete Message", action: onDelete)
                }
            }

            if !isOutgoing {
                if canInteract {
                    AssistantActionControlsView(
                        messageContent: message.content,
                        showRegenerateAlways: isLastAssistantMessage,
                        onReply: { onReply(nil) },
                        onRegenerate: onRegenerate
                    )
                }

                Spacer(minLength: 70)
            }
        }
        .swipeToReply(enabled: canInteract) {
            onReply(nil)
        }
    }

    private func copyMessageText() {
        guard !message.content.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.content, forType: .string)
    }
}

private struct StreamingAssistantContentView: View {
    let messageId: String
    @ObservedObject var streamingState: StreamingSessionState
    let showTail: Bool
    let maxContentWidth: CGFloat

    var body: some View {
        if streamingState.isWaitingForFirstToken && streamingState.blocks.isEmpty {
            TypingIndicatorView()
        } else if !streamingState.blocks.isEmpty {
            MarkdownBlocksView(
                messageId: messageId,
                blocks: streamingState.blocks,
                maxContentWidth: maxContentWidth,
                isStreaming: true,
                onQuoteSelection: nil
            )
            .padding(.leading, showTail ? 19 : 13)
            .padding(.trailing, 13)
            .padding(.vertical, 10)
            .background(
                ChatBubbleShape(isOutgoing: false, showTail: showTail)
                    .fill(AppTheme.incomingBubble)
            )
        }
    }
}

private struct AssistantActionControlsView: View {
    let messageContent: String
    let showRegenerateAlways: Bool
    let onReply: () -> Void
    let onRegenerate: (() -> Void)?

    @State private var isHovering = false
    @State private var didCopy = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: copyMessageText) {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(didCopy ? Color(NSColor.systemGreen) : Color(NSColor.secondaryLabelColor))
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(Color(NSColor.controlBackgroundColor).opacity(isHovering || didCopy ? 0.9 : 0.55))
                    )
                    .overlay(
                        Circle()
                            .stroke(AppTheme.hairline.opacity(isHovering || didCopy ? 0.55 : 0.3), lineWidth: 0.5)
                    )
            }
            .buttonStyle(PlainButtonStyle())
            .help("Copy Message")

            Button(action: onReply) {
                Image(systemName: "arrowshape.turn.up.left")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(NSColor.secondaryLabelColor))
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(Color(NSColor.controlBackgroundColor).opacity(isHovering ? 0.9 : 0.55))
                    )
                    .overlay(
                        Circle()
                            .stroke(AppTheme.hairline.opacity(isHovering ? 0.55 : 0.3), lineWidth: 0.5)
                    )
            }
            .buttonStyle(PlainButtonStyle())
            .help("Reply to Message")

            if (isHovering || showRegenerateAlways), let onRegenerate {
                Button(action: onRegenerate) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(Color(NSColor.secondaryLabelColor))
                        .frame(width: 24, height: 24)
                        .background(
                            Circle()
                                .fill(Color(NSColor.controlBackgroundColor).opacity(0.8))
                        )
                        .overlay(
                            Circle()
                                .stroke(AppTheme.hairline.opacity(0.45), lineWidth: 0.5)
                        )
                }
                .buttonStyle(PlainButtonStyle())
                .help("Regenerate Response")
            }
        }
        .opacity(isHovering || didCopy ? 1.0 : 0.72)
        .padding(.bottom, 2)
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private func copyMessageText() {
        guard !messageContent.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(messageContent, forType: .string)
        didCopy = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            didCopy = false
        }
    }
}

private struct QuotedReplyPreviewBubble: View {
    let senderLabel: String
    let excerpt: String
    let isOutgoing: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 7) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isOutgoing ? Color.white.opacity(0.85) : Color.accentColor)
                    .frame(width: 2.5)

                VStack(alignment: .leading, spacing: 1) {
                    Text(senderLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(isOutgoing ? Color.white.opacity(0.95) : Color.accentColor)
                        .lineLimit(1)
                    Text(excerpt)
                        .font(.system(size: 11.5))
                        .foregroundColor(isOutgoing ? Color.white.opacity(0.82) : Color(NSColor.secondaryLabelColor))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isOutgoing ? Color.black.opacity(0.14) : Color(NSColor.controlBackgroundColor).opacity(0.55))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }
}

private struct AttachmentChipRow: View {
    let attachment: AttachmentRecord
    let isOutgoing: Bool
    let onQuickLook: () -> Void

    @State private var loadedImageThumb: NSImage?
    @State private var videoThumbnail: NSImage?

    var body: some View {
        Group {
            if attachment.kind == AttachmentKind.image.rawValue {
                imageCard
            } else if attachment.kind == AttachmentKind.video.rawValue {
                videoCard
            } else {
                documentCard
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onQuickLook)
        .contextMenu {
            Button("Quick Look", action: onQuickLook)
            Button("Reveal in Finder") {
                let url = URL(fileURLWithPath: attachment.storagePath)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        .help("Click to preview \(attachment.filename)")
    }

    private var imageCard: some View {
        ZStack {
            if let nsImage = loadedImageThumb ?? AttachmentMediaHelper.shared.cachedImageThumbnail(for: attachment.storagePath) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: 250, maxHeight: 190)
                    .clipped()
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(AppTheme.hairline.opacity(0.4), lineWidth: 0.5)
                    )
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.cardBackground)
                    .frame(width: 180, height: 120)
                    .overlay(
                        Image(systemName: "photo")
                            .font(.system(size: 24))
                            .foregroundColor(.secondary)
                    )
            }
        }
        .onAppear {
            if loadedImageThumb == nil && AttachmentMediaHelper.shared.cachedImageThumbnail(for: attachment.storagePath) == nil {
                Task { @MainActor in
                    loadedImageThumb = await AttachmentMediaHelper.shared.loadImageThumbnail(path: attachment.storagePath)
                }
            }
        }
    }

    private var videoCard: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let thumb = videoThumbnail ?? AttachmentMediaHelper.shared.cachedVideoThumbnail(for: attachment.storagePath) {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 230, height: 140)
                        .clipped()
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.black.opacity(0.8))
                        .frame(width: 230, height: 140)
                }
            }
            .cornerRadius(12)

            Image(systemName: "play.circle.fill")
                .font(.system(size: 36))
                .foregroundColor(.white.opacity(0.92))
                .shadow(color: .black.opacity(0.45), radius: 6, x: 0, y: 2)
                .frame(width: 230, height: 140)

            HStack(spacing: 6) {
                Image(systemName: "film")
                    .font(.system(size: 10.5))
                Text(attachment.filename)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Spacer()
                if let duration = AttachmentMediaHelper.formattedDuration(ms: attachment.durationMs) {
                    Text(duration)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                }
            }
            .foregroundColor(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.55))
            .cornerRadius(8)
            .padding(6)
        }
        .frame(width: 230, height: 140)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(AppTheme.hairline.opacity(0.45), lineWidth: 0.5)
        )
        .onAppear {
            if videoThumbnail == nil && AttachmentMediaHelper.shared.cachedVideoThumbnail(for: attachment.storagePath) == nil {
                Task { @MainActor in
                    videoThumbnail = await AttachmentMediaHelper.shared.loadVideoThumbnail(path: attachment.storagePath)
                }
            }
        }
    }

    private var documentCard: some View {
        let icon = AttachmentMediaHelper.shared.fileIcon(for: attachment.filename, path: attachment.storagePath)
        return HStack(spacing: 9) {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.filename)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(isOutgoing ? .white : Color(NSColor.labelColor))
                    .lineLimit(1)
                Text(ByteCountFormatter.string(fromByteCount: attachment.byteSize, countStyle: .file))
                    .font(.system(size: 10.5))
                    .foregroundColor(isOutgoing ? Color.white.opacity(0.8) : .secondary)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isOutgoing ? AppTheme.outgoingBubble.opacity(0.92) : AppTheme.incomingBubble)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.hairline.opacity(0.35), lineWidth: 0.5)
        )
    }
}
