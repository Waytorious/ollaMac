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
    let onDelete: () -> Void

    private var isOutgoing: Bool {
        message.role == "user"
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

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            if isOutgoing {
                Spacer(minLength: 90)
            }

            VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 6) {
                if !attachments.isEmpty {
                    VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 6) {
                        ForEach(attachments) { att in
                            AttachmentChipRow(attachment: att, isOutgoing: isOutgoing)
                        }
                    }
                }

                if !isOutgoing && isStreaming && isWaitingForFirstToken && streamingBlocks.isEmpty {
                    TypingIndicatorView()
                } else if isOutgoing {
                    if !message.content.isEmpty {
                        Text(message.content)
                            .font(.system(size: 13.5))
                            .foregroundColor(AppTheme.outgoingText)
                            .fixedSize(horizontal: false, vertical: true)
                            .selectableTextIfAvailable()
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
                        MarkdownBlocksView(
                            blocks: blocks,
                            textColor: AppTheme.incomingText,
                            isStreaming: isStreaming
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
            .frame(maxWidth: 620, alignment: isOutgoing ? .trailing : .leading)
            .contextMenu {
                if !message.content.isEmpty {
                    Button("Copy Text") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(message.content, forType: .string)
                    }
                }
                if !isStreaming {
                    Divider()
                    Button("Delete Message", action: onDelete)
                }
            }

            if !isOutgoing {
                Spacer(minLength: 90)
            }
        }
    }
}

private struct AttachmentChipRow: View {
    let attachment: AttachmentRecord
    let isOutgoing: Bool

    var body: some View {
        HStack(spacing: 8) {
            if attachment.kind == AttachmentKind.image.rawValue,
               let nsImage = NSImage(contentsOfFile: attachment.storagePath) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: 240, maxHeight: 180)
                    .clipped()
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(AppTheme.hairline.opacity(0.4), lineWidth: 0.5)
                    )
            } else {
                HStack(spacing: 8) {
                    Image(systemName: iconName)
                        .font(.system(size: 16))
                        .foregroundColor(isOutgoing ? .white : Color.accentColor)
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
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isOutgoing ? AppTheme.outgoingBubble.opacity(0.9) : AppTheme.incomingBubble)
                )
            }
        }
    }

    private var iconName: String {
        switch attachment.kind {
        case AttachmentKind.video.rawValue:
            return "film"
        case AttachmentKind.image.rawValue:
            return "photo"
        default:
            return "doc.text"
        }
    }
}
