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
    let onQuoteSelection: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let schemeTag = colorScheme == .dark ? "d" : "l"
        if isStreaming {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(blocks) { block in
                    StreamingMarkdownBlockItemView(
                        block: block,
                        isBlockStreaming: !block.isClosed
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
                        SpecialMarkdownBlockView(block: block, isBlockStreaming: false)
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

/// Lightweight pure-SwiftUI block renderer used only during active 120Hz streaming
/// (avoids spawning or mutating AppKit NSTextView instances on every token).
private struct StreamingMarkdownBlockItemView: View {
    let block: MarkdownBlock
    let isBlockStreaming: Bool

    var body: some View {
        switch block.kind {
        case .thinking, .mathBlock, .codeBlock, .horizontalRule:
            SpecialMarkdownBlockView(block: block, isBlockStreaming: isBlockStreaming)

        case .heading:
            Text(block.text)
                .font(.system(size: headingSize, weight: .bold))
                .foregroundColor(Color(NSColor.labelColor))
                .fixedSize(horizontal: false, vertical: true)

        case .blockquote:
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.accentColor.opacity(0.75))
                    .frame(width: 3)
                Text(block.text)
                    .font(.system(size: 13.5))
                    .foregroundColor(Color(NSColor.secondaryLabelColor))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)

        case .bulletList, .orderedList, .paragraph:
            Text(block.text)
                .font(.system(size: 13.5))
                .foregroundColor(Color(NSColor.labelColor))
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
    let block: MarkdownBlock
    let isBlockStreaming: Bool

    var body: some View {
        switch block.kind {
        case .thinking:
            ThinkingBlockView(text: block.text, isStreaming: isBlockStreaming)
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

private struct ThinkingBlockView: View {
    let text: String
    let isStreaming: Bool

    @State private var isExpanded: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isExpanded.toggle()
                }
            }) {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                    Text(isStreaming ? "Thinking…" : "Thought Process")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())

            if isExpanded || isStreaming {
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
