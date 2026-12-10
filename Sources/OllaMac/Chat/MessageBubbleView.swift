import AppKit
import OllamaKit
import SwiftUI

struct MessageBubbleView: View {
    let message: MessageRecord
    let attachments: [AttachmentRecord]
    let showTail: Bool
    let isStreaming: Bool
    let isWaitingForFirstToken: Bool
    let streamingBlocks: [MarkdownBlock]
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

    @State private var isHoveringRow = false
    @State private var didCopy = false

    private var isOutgoing: Bool {
        message.role == "user"
    }

    private var canInteract: Bool {
        !isStreaming && (!message.content.isEmpty || !attachments.isEmpty)
    }

    private var renderedBlocks: [MarkdownBlock] {
        if isStreaming {
            return streamingBlocks
        }
        let parser = IncrementalMarkdownParser()
        if !message.thinking.isEmpty {
            parser.appendThinking(message.thinking)
        }
        if !message.content.isEmpty {
            parser.append(message.content)
        }
        parser.finish()
        return parser.blocks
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

                if canInteract {
                    userActionControls
                }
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

                if !isOutgoing && isStreaming && isWaitingForFirstToken && streamingBlocks.isEmpty {
                    TypingIndicatorView()
                } else if isOutgoing {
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
                                SelectableRichText(
                                    attributedString: NSAttributedString(
                                        string: message.content,
                                        attributes: [
                                            .font: NSFont.systemFont(ofSize: 13.5),
                                            .foregroundColor: NSColor.white
                                        ]
                                    ),
                                    maxWidth: max(120, maxContentWidth - 34),
                                    onQuoteSelection: nil
                                )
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
                } else {
                    let blocks = renderedBlocks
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
                                blocks: blocks,
                                maxContentWidth: max(120, maxContentWidth - 34),
                                isStreaming: isStreaming,
                                onQuoteSelection: isStreaming ? nil : { selectedQuote in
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
                    assistantActionControls
                }

                Spacer(minLength: 70)
            }
        }
        .onHover { hovering in
            isHoveringRow = hovering
        }
        .swipeToReply(enabled: canInteract) {
            onReply(nil)
        }
    }

    private var assistantActionControls: some View {
        HStack(spacing: 4) {
            copyIconButton

            Button(action: { onReply(nil) }) {
                Image(systemName: "arrowshape.turn.up.left")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(NSColor.secondaryLabelColor))
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(Color(NSColor.controlBackgroundColor).opacity(isHoveringRow ? 0.9 : 0.55))
                    )
                    .overlay(
                        Circle()
                            .stroke(AppTheme.hairline.opacity(isHoveringRow ? 0.55 : 0.3), lineWidth: 0.5)
                    )
            }
            .buttonStyle(PlainButtonStyle())
            .help("Reply to Message")

            if isHoveringRow || isLastAssistantMessage, let onRegenerate {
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
        .opacity(isHoveringRow || didCopy ? 1.0 : 0.72)
        .padding(.bottom, 2)
    }

    private var userActionControls: some View {
        HStack(spacing: 4) {
            copyIconButton
        }
        .opacity(isHoveringRow || didCopy ? 1.0 : 0.65)
        .padding(.bottom, 2)
    }

    private var copyIconButton: some View {
        Button(action: copyMessageText) {
            Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(didCopy ? Color(NSColor.systemGreen) : Color(NSColor.secondaryLabelColor))
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(Color(NSColor.controlBackgroundColor).opacity(isHoveringRow || didCopy ? 0.9 : 0.55))
                )
                .overlay(
                    Circle()
                        .stroke(AppTheme.hairline.opacity(isHoveringRow || didCopy ? 0.55 : 0.3), lineWidth: 0.5)
                )
        }
        .buttonStyle(PlainButtonStyle())
        .help("Copy Message")
    }

    private func copyMessageText() {
        guard !message.content.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.content, forType: .string)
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

    @State private var videoThumbnail: NSImage?

    var body: some View {
        Group {
            if attachment.kind == AttachmentKind.image.rawValue,
               let nsImage = NSImage(contentsOfFile: attachment.storagePath) {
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
