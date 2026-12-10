import AppKit
import OllamaKit
import SwiftUI

struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    let textColor: Color
    let isStreaming: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks) { block in
                MarkdownBlockItemView(
                    block: block,
                    textColor: textColor,
                    isStreaming: isStreaming && !block.isClosed
                )
            }
        }
    }
}

private struct MarkdownBlockItemView: View {
    let block: MarkdownBlock
    let textColor: Color
    let isStreaming: Bool

    var body: some View {
        switch block.kind {
        case .thinking:
            ThinkingBlockView(text: block.text, isStreaming: isStreaming)
        case .heading:
            InlineMarkdownParser.richText(block.text, size: headingSize, weight: .bold, color: textColor)
                .fixedSize(horizontal: false, vertical: true)
                .selectableTextIfAvailable()
        case .codeBlock:
            CodeBlockView(language: block.language, code: block.text)
        case .blockquote:
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.accentColor.opacity(0.75))
                    .frame(width: 3)
                InlineMarkdownParser.richText(block.text, size: 13.5, weight: .regular, color: Color(NSColor.secondaryLabelColor))
                    .fixedSize(horizontal: false, vertical: true)
                    .selectableTextIfAvailable()
            }
            .padding(.vertical, 2)
        case .bulletList:
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(bulletItems.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 7) {
                        Text("•")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(textColor.opacity(0.75))
                        InlineMarkdownParser.richText(item, size: 13.5, weight: .regular, color: textColor)
                            .fixedSize(horizontal: false, vertical: true)
                            .selectableTextIfAvailable()
                    }
                }
            }
        case .orderedList:
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(orderedItems.enumerated()), id: \.offset) { _, pair in
                    HStack(alignment: .top, spacing: 6) {
                        Text(pair.prefix)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(textColor.opacity(0.75))
                        InlineMarkdownParser.richText(pair.body, size: 13.5, weight: .regular, color: textColor)
                            .fixedSize(horizontal: false, vertical: true)
                            .selectableTextIfAvailable()
                    }
                }
            }
        case .horizontalRule:
            Divider()
                .padding(.vertical, 4)
        case .paragraph:
            InlineMarkdownParser.richText(block.text, size: 13.5, weight: .regular, color: textColor)
                .fixedSize(horizontal: false, vertical: true)
                .selectableTextIfAvailable()
        }
    }

    private var headingSize: CGFloat {
        switch block.headingLevel {
        case 1: return 18
        case 2: return 16
        case 3: return 14.5
        default: return 13.5
        }
    }

    private var bulletItems: [String] {
        block.text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                    return String(trimmed.dropFirst(2))
                }
                return trimmed
            }
    }

    private var orderedItems: [(prefix: String, body: String)] {
        block.text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if let spaceIdx = trimmed.firstIndex(of: " ") {
                    let prefix = String(trimmed[..<spaceIdx])
                    let body = String(trimmed[trimmed.index(after: spaceIdx)...])
                    return (prefix, body)
                }
                return ("•", trimmed)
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

/// Inline markdown renderer (`**bold**`, `*italic*`, `` `code` ``) using SwiftUI Text concatenation.
private enum InlineMarkdownParser {
    static func richText(
        _ input: String,
        size: CGFloat,
        weight: Font.Weight,
        color: Color
    ) -> Text {
        if input.isEmpty {
            return Text("")
        }
        var result = Text("")
        var idx = input.startIndex
        var buffer = ""

        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            result = result + Text(buffer)
                .font(.system(size: size, weight: weight))
                .foregroundColor(color)
            buffer.removeAll(keepingCapacity: true)
        }

        while idx < input.endIndex {
            if input[idx] == "`" {
                let afterTick = input.index(after: idx)
                if let close = input[afterTick...].firstIndex(of: "`") {
                    flushBuffer()
                    let code = String(input[afterTick..<close])
                    result = result + Text(code)
                        .font(.system(size: max(11, size - 1), weight: weight, design: .monospaced))
                        .foregroundColor(color)
                    idx = input.index(after: close)
                    continue
                }
            } else if input[idx...].hasPrefix("**") {
                let afterOpen = input.index(idx, offsetBy: 2)
                if let closeRange = input[afterOpen...].range(of: "**") {
                    flushBuffer()
                    let boldStr = String(input[afterOpen..<closeRange.lowerBound])
                    result = result + Text(boldStr)
                        .font(.system(size: size, weight: .bold))
                        .foregroundColor(color)
                    idx = closeRange.upperBound
                    continue
                }
            } else if input[idx] == "*" {
                let afterOpen = input.index(after: idx)
                if let close = input[afterOpen...].firstIndex(of: "*") {
                    let italicStr = String(input[afterOpen..<close])
                    if !italicStr.isEmpty && !italicStr.hasPrefix(" ") {
                        flushBuffer()
                        result = result + Text(italicStr)
                            .font(.system(size: size, weight: weight))
                            .italic()
                            .foregroundColor(color)
                        idx = input.index(after: close)
                        continue
                    }
                }
            }

            buffer.append(input[idx])
            idx = input.index(after: idx)
        }

        flushBuffer()
        return result
    }
}
