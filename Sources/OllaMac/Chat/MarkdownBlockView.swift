import AppKit
import OllamaKit
import SwiftUI

private enum MarkdownRenderSegment: Identifiable {
    case textRun(id: String, blocks: [MarkdownBlock])
    case block(MarkdownBlock)

    var id: String {
        switch self {
        case .textRun(let id, _):
            return id
        case .block(let blk):
            return "blk-\(blk.id)"
        }
    }
}

struct MarkdownBlocksView: View {
    let messageId: String
    let blocks: [MarkdownBlock]
    let maxContentWidth: CGFloat
    let isStreaming: Bool
    let hideThinkingByDefault: Bool
    let onQuoteSelection: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let schemeTag = colorScheme == .dark ? "d" : "l"
        if isStreaming {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(blocks) { block in
                    StreamingMarkdownBlockItemView(
                        messageId: messageId,
                        block: block,
                        isBlockStreaming: !block.isClosed,
                        hideThinkingByDefault: hideThinkingByDefault
                    )
                }
            }
        } else {
            let segments = groupIntoRenderSegments(blocks)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(segments) { segment in
                    switch segment {
                    case .textRun(let runKey, let runBlocks):
                        let fullKey = "\(messageId)|\(schemeTag)|\(runKey)"
                        let doc = RichTextRenderCache.shared.coalescedDocument(for: runBlocks, cacheKey: fullKey)
                        SelectableRichText(
                            cacheKey: fullKey,
                            attributedString: doc,
                            maxWidth: maxContentWidth,
                            onQuoteSelection: onQuoteSelection
                        )

                    case .block(let block):
                        SpecialMarkdownBlockView(
                            messageId: messageId,
                            block: block,
                            isBlockStreaming: false,
                            hideThinkingByDefault: hideThinkingByDefault
                        )
                    }
                }
            }
        }
    }

    private func groupIntoRenderSegments(_ blocks: [MarkdownBlock]) -> [MarkdownRenderSegment] {
        var segments: [MarkdownRenderSegment] = []
        var currentTextRun: [MarkdownBlock] = []

        func flushTextRun() {
            guard !currentTextRun.isEmpty else { return }
            let key = currentTextRun.map { "\($0.id):\($0.version)" }.joined(separator: ",")
            segments.append(.textRun(id: key, blocks: currentTextRun))
            currentTextRun.removeAll(keepingCapacity: true)
        }

        for block in blocks {
            switch block.kind {
            case .paragraph, .heading, .bulletList, .orderedList, .blockquote:
                currentTextRun.append(block)
            case .thinking, .mathBlock, .codeBlock, .horizontalRule:
                flushTextRun()
                segments.append(.block(block))
            }
        }
        flushTextRun()
        return segments
    }
}

/// Real-time formatted pure-SwiftUI block renderer used during streaming so
/// bold, italic, code, inline math, lists, headings, and links render live per token.
private struct StreamingMarkdownBlockItemView: View {
    let messageId: String
    let block: MarkdownBlock
    let isBlockStreaming: Bool
    let hideThinkingByDefault: Bool

    var body: some View {
        switch block.kind {
        case .thinking, .mathBlock, .codeBlock, .horizontalRule:
            SpecialMarkdownBlockView(
                messageId: messageId,
                block: block,
                isBlockStreaming: isBlockStreaming,
                hideThinkingByDefault: hideThinkingByDefault
            )

        case .heading:
            InlineRichTextBuilder.buildSwiftUIText(block.text, size: headingSize, isBold: true)
                .fixedSize(horizontal: false, vertical: true)

        case .blockquote:
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.accentColor.opacity(0.75))
                    .frame(width: 3)
                InlineRichTextBuilder.buildSwiftUIText(
                    block.text,
                    size: 13.5,
                    isItalic: true,
                    color: .secondaryLabelColor
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)

        case .bulletList:
            let items = InlineRichTextBuilder.extractBulletItems(from: block.text)
            VStack(alignment: .leading, spacing: 3.5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(Color(NSColor.labelColor).opacity(0.75))
                        InlineRichTextBuilder.buildSwiftUIText(item, size: 13.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case .orderedList:
            let pairs = InlineRichTextBuilder.extractOrderedItems(from: block.text)
            VStack(alignment: .leading, spacing: 3.5) {
                ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(pair.prefix)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Color(NSColor.labelColor).opacity(0.78))
                        InlineRichTextBuilder.buildSwiftUIText(pair.body, size: 13.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case .paragraph:
            InlineRichTextBuilder.buildSwiftUIText(block.text, size: 13.5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headingSize: CGFloat {
        switch block.headingLevel {
        case 1: return 17.5
        case 2: return 15.5
        case 3: return 14.5
        default: return 13.5
        }
    }
}

private struct SpecialMarkdownBlockView: View {
    let messageId: String
    let block: MarkdownBlock
    let isBlockStreaming: Bool
    let hideThinkingByDefault: Bool

    var body: some View {
        switch block.kind {
        case .thinking:
            ThinkingBlockView(
                stateKey: "\(messageId)-\(block.id)",
                text: block.text,
                isStreaming: isBlockStreaming,
                hideByDefault: hideThinkingByDefault
            )
        case .mathBlock:
            DisplayMathBlockView(latex: block.text)
        case .codeBlock:
            CodeBlockView(language: block.language, code: block.text)
        case .horizontalRule:
            Divider()
                .padding(.vertical, 4)
        default:
            EmptyView()
        }
    }
}

private struct CodeBlockView: View {
    let language: String
    let code: String

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
                Button(action: copyCode) {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                        Text(copied ? "Copied" : "Copy")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(copied ? Color(NSColor.systemGreen) : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(AppTheme.codeHeaderBackground)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Color(NSColor.labelColor))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .selectableTextIfAvailable()
            }
        }
        .background(AppTheme.codeBackground)
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(AppTheme.hairline.opacity(0.5), lineWidth: 0.5)
        )
    }

    private func copyCode() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copied = false
        }
    }
}

@MainActor
private final class ThinkingExpansionStore {
    static let shared = ThinkingExpansionStore()
    var manualStates: [String: Bool] = [:]
}

private struct ThinkingBlockView: View {
    let stateKey: String
    let text: String
    let isStreaming: Bool
    let hideByDefault: Bool

    @State private var manualOverride: Bool? = nil

    private var effectiveExpanded: Bool {
        if let manual = manualOverride ?? ThinkingExpansionStore.shared.manualStates[stateKey] {
            return manual
        }
        return isStreaming && !hideByDefault
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.15)) {
                    let next = !effectiveExpanded
                    manualOverride = next
                    ThinkingExpansionStore.shared.manualStates[stateKey] = next
                }
            }) {
                HStack(spacing: 6) {
                    Image(systemName: effectiveExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                    Text(isStreaming ? "Thinking…" : "Thought Process")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.secondary)
                    if isStreaming && !effectiveExpanded {
                        ProgressView()
                            .scaleEffect(0.42)
                            .frame(width: 12, height: 12)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())

            if effectiveExpanded {
                Text(text)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .selectableTextIfAvailable()
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AppTheme.thinkingBackground)
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(AppTheme.hairline.opacity(0.45), lineWidth: 0.5)
        )
    }
}
