import AppKit
import OllamaKit
import SwiftUI

// MARK: - Rich Text & Markdown Block Render Cache

@MainActor
final class RichTextRenderCache {
    static let shared = RichTextRenderCache()

    private final class ParsedBlocksEntry: NSObject {
        let content: String
        let thinking: String
        let blocks: [MarkdownBlock]

        init(content: String, thinking: String, blocks: [MarkdownBlock]) {
            self.content = content
            self.thinking = thinking
            self.blocks = blocks
        }
    }

    private final class AttributedEntry: NSObject {
        let attributedString: NSAttributedString

        init(_ attributedString: NSAttributedString) {
            self.attributedString = attributedString
        }
    }

    private final class SizeEntry: NSObject {
        let size: CGSize

        init(_ size: CGSize) {
            self.size = size
        }
    }

    private let parsedBlocksCache = NSCache<NSString, ParsedBlocksEntry>()
    private let attributedCache = NSCache<NSString, AttributedEntry>()
    private let sizeCache = NSCache<NSString, SizeEntry>()

    private init() {
        parsedBlocksCache.countLimit = 400
        attributedCache.countLimit = 600
        sizeCache.countLimit = 1200
    }

    func parsedBlocks(for message: MessageRecord) -> [MarkdownBlock] {
        let key = message.id as NSString
        if let entry = parsedBlocksCache.object(forKey: key),
           entry.content == message.content,
           entry.thinking == message.thinking {
            return entry.blocks
        }
        let parser = IncrementalMarkdownParser()
        if !message.thinking.isEmpty {
            parser.appendThinking(message.thinking)
        }
        if !message.content.isEmpty {
            parser.append(message.content)
        }
        parser.finish()
        let blocks = parser.blocks
        parsedBlocksCache.setObject(
            ParsedBlocksEntry(content: message.content, thinking: message.thinking, blocks: blocks),
            forKey: key
        )
        return blocks
    }

    func coalescedDocument(for blocks: [MarkdownBlock], cacheKey: String) -> NSAttributedString {
        let key = cacheKey as NSString
        if let cached = attributedCache.object(forKey: key) {
            return cached.attributedString
        }
        let built = InlineRichTextBuilder.buildCoalescedDocument(blocks: blocks)
        attributedCache.setObject(AttributedEntry(built), forKey: key)
        return built
    }

    func plainMessage(text: String, color: NSColor, size: CGFloat, cacheKey: String) -> NSAttributedString {
        let key = cacheKey as NSString
        if let cached = attributedCache.object(forKey: key) {
            return cached.attributedString
        }
        let built = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: size),
                .foregroundColor: color
            ]
        )
        attributedCache.setObject(AttributedEntry(built), forKey: key)
        return built
    }

    func measuredSize(forKey cacheKey: String, attributedString: NSAttributedString, maxWidth: CGFloat) -> CGSize {
        let bucketWidth = max(40, ceil(maxWidth))
        let sizeKey = "\(cacheKey)@\(Int(bucketWidth))" as NSString
        if let cached = sizeCache.object(forKey: sizeKey) {
            return cached.size
        }

        let measured: CGSize
        if attributedString.length == 0 {
            measured = CGSize(width: 1, height: 16)
        } else {
            let storage = NSTextStorage(attributedString: attributedString)
            let lm = NSLayoutManager()
            let tc = NSTextContainer(size: NSSize(width: bucketWidth, height: .greatestFiniteMagnitude))
            tc.lineFragmentPadding = 0
            lm.addTextContainer(tc)
            storage.addLayoutManager(lm)
            lm.ensureLayout(for: tc)
            let rect = lm.usedRect(for: tc)
            measured = CGSize(
                width: min(bucketWidth, ceil(rect.width) + 2),
                height: max(14, ceil(rect.height))
            )
        }

        sizeCache.setObject(SizeEntry(measured), forKey: sizeKey)
        return measured
    }
}

// MARK: - Inline Rich Text Builder (Markdown + HTML + Inline LaTeX Math)

enum InlineRichTextBuilder {
    static func buildCoalescedDocument(blocks: [MarkdownBlock]) -> NSAttributedString {
        let doc = NSMutableAttributedString()

        for (blockIdx, block) in blocks.enumerated() {
            let isLastBlock = (blockIdx == blocks.count - 1)
            if blockIdx > 0 {
                doc.append(NSAttributedString(string: "\n"))
            }

            switch block.kind {
            case .heading:
                let hSize = headingFontSize(for: block.headingLevel)
                let attr = build(block.text, size: hSize, isBold: true)
                let mutable = NSMutableAttributedString(attributedString: attr)
                let style = NSMutableParagraphStyle()
                style.paragraphSpacing = isLastBlock ? 0 : 6
                mutable.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: mutable.length))
                doc.append(mutable)

            case .blockquote:
                let attr = build(block.text, size: 13.5, isItalic: true, color: .secondaryLabelColor)
                let mutable = NSMutableAttributedString(attributedString: attr)
                let style = NSMutableParagraphStyle()
                style.firstLineHeadIndent = 10
                style.headIndent = 10
                style.paragraphSpacing = isLastBlock ? 0 : 8
                mutable.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: mutable.length))
                doc.append(mutable)

            case .bulletList:
                let items = extractBulletItems(from: block.text)
                for (itemIdx, item) in items.enumerated() {
                    if itemIdx > 0 {
                        doc.append(NSAttributedString(string: "\n"))
                    }
                    let isFinalLine = isLastBlock && (itemIdx == items.count - 1)
                    let line = NSMutableAttributedString()
                    line.append(NSAttributedString(
                        string: "•\t",
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 13.5, weight: .bold),
                            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.75)
                        ]
                    ))
                    line.append(build(item, size: 13.5))
                    let style = NSMutableParagraphStyle()
                    style.firstLineHeadIndent = 0
                    style.headIndent = 15
                    style.tabStops = [NSTextTab(textAlignment: .left, location: 15)]
                    style.paragraphSpacing = isFinalLine ? 0 : (itemIdx == items.count - 1 ? 8 : 3.5)
                    line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
                    doc.append(line)
                }

            case .orderedList:
                let pairs = extractOrderedItems(from: block.text)
                for (itemIdx, pair) in pairs.enumerated() {
                    if itemIdx > 0 {
                        doc.append(NSAttributedString(string: "\n"))
                    }
                    let isFinalLine = isLastBlock && (itemIdx == pairs.count - 1)
                    let line = NSMutableAttributedString()
                    line.append(NSAttributedString(
                        string: "\(pair.prefix)\t",
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.78)
                        ]
                    ))
                    line.append(build(pair.body, size: 13.5))
                    let style = NSMutableParagraphStyle()
                    style.firstLineHeadIndent = 0
                    style.headIndent = 21
                    style.tabStops = [NSTextTab(textAlignment: .left, location: 21)]
                    style.paragraphSpacing = isFinalLine ? 0 : (itemIdx == pairs.count - 1 ? 8 : 3.5)
                    line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
                    doc.append(line)
                }

            default:
                let attr = build(block.text, size: 13.5)
                let mutable = NSMutableAttributedString(attributedString: attr)
                let style = NSMutableParagraphStyle()
                style.paragraphSpacing = isLastBlock ? 0 : 8
                mutable.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: mutable.length))
                doc.append(mutable)
            }
        }

        return doc
    }

    private static func headingFontSize(for level: Int) -> CGFloat {
        switch level {
        case 1: return 17.5
        case 2: return 15.5
        case 3: return 14.5
        default: return 13.5
        }
    }

    static func extractBulletItems(from text: String) -> [String] {
        text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                    return String(trimmed.dropFirst(2))
                }
                return trimmed
            }
    }

    static func extractOrderedItems(from text: String) -> [(prefix: String, body: String)] {
        text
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

    static func buildSwiftUIText(
        _ input: String,
        size: CGFloat,
        isBold: Bool = false,
        isItalic: Bool = false,
        color: NSColor = .labelColor,
        codeColor: NSColor = .labelColor
    ) -> Text {
        let attributed = build(
            input,
            size: size,
            isBold: isBold,
            isItalic: isItalic,
            color: color,
            codeColor: codeColor
        )
        return swiftUIText(from: attributed, fallbackSize: size)
    }

    private static func swiftUIText(from attributed: NSAttributedString, fallbackSize: CGFloat) -> Text {
        let length = attributed.length
        guard length > 0 else { return Text("") }

        let nsStr = attributed.string as NSString
        var combined: Text?
        attributed.enumerateAttributes(in: NSRange(location: 0, length: length), options: []) { attrs, range, _ in
            let pieceStr = nsStr.substring(with: range)
            let font = attrs[.font] as? NSFont
            let pointSize = font?.pointSize ?? fallbackSize
            let symTraits = font?.fontDescriptor.symbolicTraits ?? []
            let mgrTraits = font.map { NSFontManager.shared.traits(of: $0) } ?? []
            let bold = symTraits.contains(.bold) || mgrTraits.contains(.boldFontMask)
            let italic = symTraits.contains(.italic) || mgrTraits.contains(.italicFontMask)
            let mono = symTraits.contains(.monoSpace)
            let serif = (font?.familyName?.lowercased().contains("georgia") == true)
            let strike = ((attrs[.strikethroughStyle] as? Int) ?? 0) != 0
            let underline = ((attrs[.underlineStyle] as? Int) ?? 0) != 0
            let baseline = (attrs[.baselineOffset] as? CGFloat) ?? 0
            let fgColor = (attrs[.foregroundColor] as? NSColor) ?? .labelColor

            let swiftFont: Font
            if mono {
                swiftFont = .system(size: pointSize, weight: bold ? .bold : .regular, design: .monospaced)
            } else if serif {
                swiftFont = .system(size: pointSize, weight: bold ? .bold : .regular, design: .serif)
            } else {
                swiftFont = .system(size: pointSize, weight: bold ? .bold : .regular, design: .default)
            }

            var runText = Text(pieceStr)
                .font(swiftFont)
                .foregroundColor(Color(fgColor))
            if italic {
                runText = runText.italic()
            }
            if strike {
                runText = runText.strikethrough()
            }
            if underline {
                runText = runText.underline()
            }
            if abs(baseline) > 0.1 {
                runText = runText.baselineOffset(baseline)
            }
            combined = combined.map { $0 + runText } ?? runText
        }
        return combined ?? Text("")
    }

    static func build(
        _ input: String,
        size: CGFloat,
        isBold: Bool = false,
        isItalic: Bool = false,
        color: NSColor = .labelColor,
        codeColor: NSColor = .labelColor
    ) -> NSAttributedString {
        let output = NSMutableAttributedString()
        appendRichSegments(
            input,
            to: output,
            size: size,
            isBold: isBold,
            isItalic: isItalic,
            isStrike: false,
            baselineOffset: 0,
            color: color,
            codeColor: codeColor
        )
        return output
    }

    private static func makeFont(size: CGFloat, bold: Bool, italic: Bool, monospaced: Bool = false, serif: Bool = false) -> NSFont {
        var font: NSFont
        if monospaced {
            font = NSFont.monospacedSystemFont(ofSize: max(10, size - 1), weight: bold ? .bold : .regular)
        } else if serif {
            font = NSFont(name: "Georgia", size: size) ?? NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
            if bold {
                font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            }
        } else {
            font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        }
        if italic {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        return font
    }

    private static func makeAttributes(
        size: CGFloat,
        bold: Bool,
        italic: Bool,
        strike: Bool,
        baselineOffset: CGFloat,
        color: NSColor,
        monospaced: Bool = false,
        serif: Bool = false
    ) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [
            .font: makeFont(size: size, bold: bold, italic: italic, monospaced: monospaced, serif: serif),
            .foregroundColor: color
        ]
        if abs(baselineOffset) > 0.1 {
            attrs[.baselineOffset] = baselineOffset
        }
        if strike {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        return attrs
    }

    private static func appendRichSegments(
        _ input: String,
        to output: NSMutableAttributedString,
        size: CGFloat,
        isBold: Bool,
        isItalic: Bool,
        isStrike: Bool,
        baselineOffset: CGFloat,
        color: NSColor,
        codeColor: NSColor,
        depth: Int = 0
    ) {
        if input.isEmpty { return }
        if depth > 8 {
            output.append(NSAttributedString(
                string: decodeHtmlEntities(input),
                attributes: makeAttributes(size: size, bold: isBold, italic: isItalic, strike: isStrike, baselineOffset: baselineOffset, color: color)
            ))
            return
        }

        var idx = input.startIndex
        var plainBuffer = ""

        func flushPlain() {
            guard !plainBuffer.isEmpty else { return }
            let decoded = decodeHtmlEntities(plainBuffer)
            output.append(NSAttributedString(
                string: decoded,
                attributes: makeAttributes(
                    size: size,
                    bold: isBold,
                    italic: isItalic,
                    strike: isStrike,
                    baselineOffset: baselineOffset,
                    color: color
                )
            ))
            plainBuffer.removeAll(keepingCapacity: true)
        }

        while idx < input.endIndex {
            let ch = input[idx]

            // 1. Escaped inline math \( ... \)
            if input[idx...].hasPrefix("\\("),
               let close = findClosingLatexParen(in: input, from: input.index(idx, offsetBy: 2)) {
                flushPlain()
                let mathStr = String(input[input.index(idx, offsetBy: 2)..<close.lowerBound])
                appendInlineLatexMath(
                    mathStr,
                    to: output,
                    size: size,
                    isBold: isBold,
                    baselineOffset: baselineOffset,
                    color: color
                )
                idx = close.upperBound
                continue
            }

            // 2. Inline code `...`
            if ch == "`" {
                let afterTick = input.index(after: idx)
                if let close = input[afterTick...].firstIndex(of: "`") {
                    flushPlain()
                    let code = String(input[afterTick..<close])
                    var attrs = makeAttributes(
                        size: size,
                        bold: isBold,
                        italic: false,
                        strike: isStrike,
                        baselineOffset: baselineOffset,
                        color: codeColor,
                        monospaced: true
                    )
                    attrs[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.06)
                    output.append(NSAttributedString(string: code, attributes: attrs))
                    idx = input.index(after: close)
                    continue
                }
            }

            // 3. Inline LaTeX $...$ (with currency guard)
            if ch == "$", !(input[idx...].hasPrefix("$$")) {
                let afterDollar = input.index(after: idx)
                if afterDollar < input.endIndex,
                   let close = findClosingSingleDollar(in: input, from: afterDollar) {
                    let candidate = String(input[afterDollar..<close])
                    if isLikelyInlineMath(candidate) {
                        flushPlain()
                        appendInlineLatexMath(
                            candidate,
                            to: output,
                            size: size,
                            isBold: isBold,
                            baselineOffset: baselineOffset,
                            color: color
                        )
                        idx = input.index(after: close)
                        continue
                    }
                }
            }

            // 4. Inline HTML tags (<sup>, <sub>, <b>, <strong>, <i>, <em>, <code>, <s>, <del>, <br>)
            if ch == "<" {
                if let brEnd = matchLineBreakTag(in: input, at: idx) {
                    flushPlain()
                    plainBuffer.append("\n")
                    idx = brEnd
                    continue
                }
                if let matched = matchPairedHtmlTag(in: input, at: idx) {
                    flushPlain()
                    switch matched.tagName {
                    case "sup":
                        appendRichSegments(
                            matched.inner,
                            to: output,
                            size: max(8.5, size * 0.72),
                            isBold: isBold,
                            isItalic: isItalic,
                            isStrike: isStrike,
                            baselineOffset: baselineOffset + size * 0.34,
                            color: color,
                            codeColor: codeColor,
                            depth: depth + 1
                        )
                    case "sub":
                        appendRichSegments(
                            matched.inner,
                            to: output,
                            size: max(8.5, size * 0.72),
                            isBold: isBold,
                            isItalic: isItalic,
                            isStrike: isStrike,
                            baselineOffset: baselineOffset - size * 0.22,
                            color: color,
                            codeColor: codeColor,
                            depth: depth + 1
                        )
                    case "b", "strong":
                        appendRichSegments(
                            matched.inner,
                            to: output,
                            size: size,
                            isBold: true,
                            isItalic: isItalic,
                            isStrike: isStrike,
                            baselineOffset: baselineOffset,
                            color: color,
                            codeColor: codeColor,
                            depth: depth + 1
                        )
                    case "i", "em":
                        appendRichSegments(
                            matched.inner,
                            to: output,
                            size: size,
                            isBold: isBold,
                            isItalic: true,
                            isStrike: isStrike,
                            baselineOffset: baselineOffset,
                            color: color,
                            codeColor: codeColor,
                            depth: depth + 1
                        )
                    case "s", "del":
                        appendRichSegments(
                            matched.inner,
                            to: output,
                            size: size,
                            isBold: isBold,
                            isItalic: isItalic,
                            isStrike: true,
                            baselineOffset: baselineOffset,
                            color: color,
                            codeColor: codeColor,
                            depth: depth + 1
                        )
                    case "code":
                        var attrs = makeAttributes(
                            size: size,
                            bold: isBold,
                            italic: false,
                            strike: isStrike,
                            baselineOffset: baselineOffset,
                            color: codeColor,
                            monospaced: true
                        )
                        attrs[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.06)
                        output.append(NSAttributedString(string: decodeHtmlEntities(matched.inner), attributes: attrs))
                    default:
                        break
                    }
                    idx = matched.endIndex
                    continue
                }
            }

            // 5. Markdown **bold** and __bold__
            if input[idx...].hasPrefix("**") || input[idx...].hasPrefix("__") {
                let delim = String(input[idx..<input.index(idx, offsetBy: 2)])
                let afterOpen = input.index(idx, offsetBy: 2)
                if let closeRange = input[afterOpen...].range(of: delim),
                   closeRange.lowerBound > afterOpen {
                    flushPlain()
                    let inner = String(input[afterOpen..<closeRange.lowerBound])
                    appendRichSegments(
                        inner,
                        to: output,
                        size: size,
                        isBold: true,
                        isItalic: isItalic,
                        isStrike: isStrike,
                        baselineOffset: baselineOffset,
                        color: color,
                        codeColor: codeColor,
                        depth: depth + 1
                    )
                    idx = closeRange.upperBound
                    continue
                }
            }

            // 6. Markdown ~~strikethrough~~
            if input[idx...].hasPrefix("~~") {
                let afterOpen = input.index(idx, offsetBy: 2)
                if let closeRange = input[afterOpen...].range(of: "~~"),
                   closeRange.lowerBound > afterOpen {
                    flushPlain()
                    let inner = String(input[afterOpen..<closeRange.lowerBound])
                    appendRichSegments(
                        inner,
                        to: output,
                        size: size,
                        isBold: isBold,
                        isItalic: isItalic,
                        isStrike: true,
                        baselineOffset: baselineOffset,
                        color: color,
                        codeColor: codeColor,
                        depth: depth + 1
                    )
                    idx = closeRange.upperBound
                    continue
                }
            }

            // 7. Markdown *italic*
            if ch == "*" {
                let afterOpen = input.index(after: idx)
                if let close = input[afterOpen...].firstIndex(of: "*") {
                    let inner = String(input[afterOpen..<close])
                    if !inner.isEmpty && !inner.hasPrefix(" ") && !inner.hasSuffix(" ") {
                        flushPlain()
                        appendRichSegments(
                            inner,
                            to: output,
                            size: size,
                            isBold: isBold,
                            isItalic: true,
                            isStrike: isStrike,
                            baselineOffset: baselineOffset,
                            color: color,
                            codeColor: codeColor,
                            depth: depth + 1
                        )
                        idx = input.index(after: close)
                        continue
                    }
                }
            }

            // 7b. Markdown [label](url)
            if ch == "[" {
                let afterOpen = input.index(after: idx)
                if let closeBracket = input[afterOpen...].firstIndex(of: "]") {
                    let afterBracket = input.index(after: closeBracket)
                    if afterBracket < input.endIndex && input[afterBracket] == "(" {
                        let afterParen = input.index(after: afterBracket)
                        if let closeParen = input[afterParen...].firstIndex(of: ")") {
                            let urlCandidate = String(input[afterParen..<closeParen]).trimmingCharacters(in: .whitespaces)
                            if urlCandidate.hasPrefix("http://") || urlCandidate.hasPrefix("https://"),
                               let url = URL(string: urlCandidate) {
                                flushPlain()
                                let linkLabel = String(input[afterOpen..<closeBracket])
                                var attrs = makeAttributes(
                                    size: size,
                                    bold: isBold,
                                    italic: isItalic,
                                    strike: isStrike,
                                    baselineOffset: baselineOffset,
                                    color: .linkColor
                                )
                                attrs[.link] = url
                                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                                output.append(NSAttributedString(string: decodeHtmlEntities(linkLabel), attributes: attrs))
                                idx = input.index(after: closeParen)
                                continue
                            }
                        }
                    }
                }
            }

            // 8. Bare Unicode math operator scripts (e.g. ∑_(n=1)^∞, ∫_0^1)
            if ch == "∑" || ch == "∏" || ch == "∫" || ch == "∬" || ch == "∭" || ch == "∮" {
                let afterOp = input.index(after: idx)
                if afterOp < input.endIndex && (input[afterOp] == "_" || input[afterOp] == "^") {
                    flushPlain()
                    output.append(NSAttributedString(
                        string: String(ch),
                        attributes: makeAttributes(
                            size: size,
                            bold: isBold,
                            italic: false,
                            strike: isStrike,
                            baselineOffset: baselineOffset,
                            color: color,
                            serif: true
                        )
                    ))
                    var scan = afterOp
                    var sawSub = false
                    var sawSup = false
                    while scan < input.endIndex {
                        let marker = input[scan]
                        if marker == "_" && !sawSub {
                            sawSub = true
                            let (scriptBody, nextPos) = readBareScriptToken(in: input, from: input.index(after: scan))
                            if !scriptBody.isEmpty {
                                appendRichSegments(
                                    scriptBody,
                                    to: output,
                                    size: max(8.5, size * 0.72),
                                    isBold: isBold,
                                    isItalic: isItalic,
                                    isStrike: isStrike,
                                    baselineOffset: baselineOffset - size * 0.22,
                                    color: color,
                                    codeColor: codeColor,
                                    depth: depth + 1
                                )
                            }
                            scan = nextPos
                        } else if marker == "^" && !sawSup {
                            sawSup = true
                            let (scriptBody, nextPos) = readBareScriptToken(in: input, from: input.index(after: scan))
                            if !scriptBody.isEmpty {
                                appendRichSegments(
                                    scriptBody,
                                    to: output,
                                    size: max(8.5, size * 0.72),
                                    isBold: isBold,
                                    isItalic: isItalic,
                                    isStrike: isStrike,
                                    baselineOffset: baselineOffset + size * 0.34,
                                    color: color,
                                    codeColor: codeColor,
                                    depth: depth + 1
                                )
                            }
                            scan = nextPos
                        } else {
                            break
                        }
                    }
                    idx = scan
                    continue
                }
            }

            plainBuffer.append(ch)
            idx = input.index(after: idx)
        }

        flushPlain()
    }

    private static func readBareScriptToken(in s: String, from start: String.Index) -> (String, String.Index) {
        guard start < s.endIndex else { return ("", start) }
        if s[start] == "(" {
            var depth = 0
            var i = start
            let contentStart = s.index(after: start)
            while i < s.endIndex {
                if s[i] == "(" {
                    depth += 1
                } else if s[i] == ")" {
                    depth -= 1
                    if depth == 0 {
                        return (String(s[contentStart..<i]), s.index(after: i))
                    }
                }
                i = s.index(after: i)
            }
            return (String(s[contentStart...]), s.endIndex)
        }
        if s[start] == "{" {
            return readBracedGroup(in: s, from: start)
        }
        var end = start
        while end < s.endIndex {
            let c = s[end]
            if c.isWhitespace || c == "^" || c == "_" || c == "," || c == "." {
                break
            }
            end = s.index(after: end)
        }
        return (String(s[start..<end]), end)
    }

    // MARK: - Inline LaTeX Math Formatting

    private static func appendInlineLatexMath(
        _ rawMath: String,
        to output: NSMutableAttributedString,
        size: CGFloat,
        isBold: Bool,
        baselineOffset: CGFloat,
        color: NSColor,
        depth: Int = 0
    ) {
        if rawMath.isEmpty { return }
        if depth > 6 {
            output.append(NSAttributedString(
                string: rawMath,
                attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)
            ))
            return
        }

        let math = rawMath.trimmingCharacters(in: .whitespaces)
        var idx = math.startIndex

        while idx < math.endIndex {
            let ch = math[idx]

            // Superscript ^
            if ch == "^" {
                let after = math.index(after: idx)
                let (arg, nextIdx) = readLatexArg(in: math, from: after)
                appendInlineLatexMath(
                    arg,
                    to: output,
                    size: max(8.5, size * 0.72),
                    isBold: isBold,
                    baselineOffset: baselineOffset + size * 0.34,
                    color: color,
                    depth: depth + 1
                )
                idx = nextIdx
                continue
            }

            // Subscript _
            if ch == "_" {
                let after = math.index(after: idx)
                let (arg, nextIdx) = readLatexArg(in: math, from: after)
                appendInlineLatexMath(
                    arg,
                    to: output,
                    size: max(8.5, size * 0.72),
                    isBold: isBold,
                    baselineOffset: baselineOffset - size * 0.22,
                    color: color,
                    depth: depth + 1
                )
                idx = nextIdx
                continue
            }

            // Braced group {...}
            if ch == "{" {
                let (inner, nextIdx) = readBracedGroup(in: math, from: idx)
                appendInlineLatexMath(
                    inner,
                    to: output,
                    size: size,
                    isBold: isBold,
                    baselineOffset: baselineOffset,
                    color: color,
                    depth: depth + 1
                )
                idx = nextIdx
                continue
            }

            // LaTeX command \...
            if ch == "\\" {
                let afterSlash = math.index(after: idx)
                if afterSlash == math.endIndex {
                    idx = afterSlash
                    continue
                }
                let nextCh = math[afterSlash]
                if !nextCh.isLetter {
                    let sym = LatexSymbols.escapedChar(nextCh)
                    output.append(NSAttributedString(
                        string: sym,
                        attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)
                    ))
                    idx = math.index(after: afterSlash)
                    continue
                }

                var cmdEnd = afterSlash
                while cmdEnd < math.endIndex && math[cmdEnd].isLetter {
                    cmdEnd = math.index(after: cmdEnd)
                }
                let cmd = String(math[afterSlash..<cmdEnd])
                idx = cmdEnd

                if cmd == "frac" || cmd == "dfrac" || cmd == "tfrac" {
                    let (num, afterNum) = readLatexArg(in: math, from: idx)
                    let (den, afterDen) = readLatexArg(in: math, from: afterNum)
                    idx = afterDen
                    if let unicodeFrac = LatexSymbols.unicodeFraction(num: num.trimmingCharacters(in: .whitespaces), den: den.trimmingCharacters(in: .whitespaces)) {
                        output.append(NSAttributedString(
                            string: unicodeFrac,
                            attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)
                        ))
                    } else {
                        let wrapNum = num.contains(" ") || num.contains("+") || num.contains("-")
                        let wrapDen = den.contains(" ") || den.contains("+") || den.contains("-")
                        if wrapNum {
                            output.append(NSAttributedString(string: "(", attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)))
                        }
                        appendInlineLatexMath(num, to: output, size: size, isBold: isBold, baselineOffset: baselineOffset, color: color, depth: depth + 1)
                        if wrapNum {
                            output.append(NSAttributedString(string: ")", attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)))
                        }
                        output.append(NSAttributedString(string: "/", attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)))
                        if wrapDen {
                            output.append(NSAttributedString(string: "(", attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)))
                        }
                        appendInlineLatexMath(den, to: output, size: size, isBold: isBold, baselineOffset: baselineOffset, color: color, depth: depth + 1)
                        if wrapDen {
                            output.append(NSAttributedString(string: ")", attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)))
                        }
                    }
                    continue
                }

                if cmd == "sqrt" {
                    let scan = skipSpaces(in: math, from: idx)
                    if scan < math.endIndex && math[scan] == "[" {
                        if let closeBracket = math[scan...].firstIndex(of: "]") {
                            let rootIdx = String(math[math.index(after: scan)..<closeBracket])
                            appendInlineLatexMath(
                                rootIdx,
                                to: output,
                                size: max(8.5, size * 0.65),
                                isBold: isBold,
                                baselineOffset: baselineOffset + size * 0.34,
                                color: color,
                                depth: depth + 1
                            )
                            idx = math.index(after: closeBracket)
                        }
                    }
                    let (radicand, afterRad) = readLatexArg(in: math, from: idx)
                    idx = afterRad
                    output.append(NSAttributedString(
                        string: "√",
                        attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)
                    ))
                    let needsParens = radicand.count > 1 && !radicand.allSatisfy { $0.isNumber || $0.isLetter }
                    if needsParens {
                        output.append(NSAttributedString(string: "(", attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)))
                    }
                    appendInlineLatexMath(radicand, to: output, size: size, isBold: isBold, baselineOffset: baselineOffset, color: color, depth: depth + 1)
                    if needsParens {
                        output.append(NSAttributedString(string: ")", attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)))
                    }
                    continue
                }

                if cmd == "text" || cmd == "mathrm" || cmd == "operatorname" || cmd == "textrm" {
                    let (arg, nextIdx) = readLatexArg(in: math, from: idx)
                    idx = nextIdx
                    output.append(NSAttributedString(
                        string: arg,
                        attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color)
                    ))
                    continue
                }

                if cmd == "mathbf" || cmd == "boldsymbol" || cmd == "textbf" {
                    let (arg, nextIdx) = readLatexArg(in: math, from: idx)
                    idx = nextIdx
                    appendInlineLatexMath(arg, to: output, size: size, isBold: true, baselineOffset: baselineOffset, color: color, depth: depth + 1)
                    continue
                }

                if cmd == "mathbb" {
                    let (arg, nextIdx) = readLatexArg(in: math, from: idx)
                    idx = nextIdx
                    let mapped = LatexSymbols.blackboardBold(arg)
                    output.append(NSAttributedString(
                        string: mapped,
                        attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)
                    ))
                    continue
                }

                if cmd == "left" || cmd == "right" {
                    idx = skipSpaces(in: math, from: idx)
                    if idx < math.endIndex && math[idx] == "." {
                        idx = math.index(after: idx)
                    }
                    continue
                }

                if let sym = LatexSymbols.commands[cmd] {
                    output.append(NSAttributedString(
                        string: sym,
                        attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)
                    ))
                    continue
                }

                if LatexSymbols.uprightFunctions.contains(cmd) {
                    output.append(NSAttributedString(
                        string: cmd,
                        attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)
                    ))
                    continue
                }

                // Fallback: emit unknown command name cleanly without raw backslash clutter
                output.append(NSAttributedString(
                    string: cmd,
                    attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)
                ))
                continue
            }

            // Regular characters inside math
            if ch.isLetter && ch.isASCII {
                output.append(NSAttributedString(
                    string: String(ch),
                    attributes: makeAttributes(size: size, bold: isBold, italic: true, strike: false, baselineOffset: baselineOffset, color: color, serif: true)
                ))
            } else if ch == "*" {
                output.append(NSAttributedString(
                    string: "⋅",
                    attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)
                ))
            } else if ch == "-" {
                output.append(NSAttributedString(
                    string: "−",
                    attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)
                ))
            } else {
                output.append(NSAttributedString(
                    string: String(ch),
                    attributes: makeAttributes(size: size, bold: isBold, italic: false, strike: false, baselineOffset: baselineOffset, color: color, serif: true)
                ))
            }
            idx = math.index(after: idx)
        }
    }

    // MARK: - Inline Scanning Helpers

    private static func findClosingLatexParen(in s: String, from start: String.Index) -> Range<String.Index>? {
        return s[start...].range(of: "\\)")
    }

    private static func findClosingSingleDollar(in s: String, from start: String.Index) -> String.Index? {
        var i = start
        while i < s.endIndex {
            if s[i] == "\n" { return nil }
            if s[i] == "\\" {
                let next = s.index(after: i)
                if next < s.endIndex {
                    i = s.index(after: next)
                    continue
                }
            }
            if s[i] == "$" {
                let next = s.index(after: i)
                if next < s.endIndex && s[next] == "$" {
                    return nil
                }
                return i
            }
            i = s.index(after: i)
        }
        return nil
    }

    private static func isLikelyInlineMath(_ candidate: String) -> Bool {
        guard !candidate.isEmpty else { return false }
        if candidate.first == " " || candidate.last == " " {
            return false
        }
        // Reject currency spans such as "$5 and $10" or "$12.50 to $20.00"
        if let first = candidate.first, first.isNumber {
            let hasLatexOrMathOp = candidate.contains("\\") || candidate.contains("^") || candidate.contains("_")
                || candidate.contains("=") || candidate.contains("+") || candidate.contains("*")
                || candidate.contains("/") || candidate.contains("<") || candidate.contains(">")
                || candidate.contains("{")
            if !hasLatexOrMathOp && candidate.contains(" ") {
                return false
            }
        }
        return true
    }

    private static func matchLineBreakTag(in s: String, at idx: String.Index) -> String.Index? {
        let slice = s[idx...]
        for prefix in ["<br>", "<br/>", "<br />", "<BR>", "<BR/>", "<BR />"] {
            if slice.hasPrefix(prefix) {
                return s.index(idx, offsetBy: prefix.count)
            }
        }
        return nil
    }

    private struct MatchedHtmlTag {
        let tagName: String
        let inner: String
        let endIndex: String.Index
    }

    private static let supportedHtmlTags = ["sup", "sub", "strong", "em", "b", "i", "code", "s", "del"]

    private static func matchPairedHtmlTag(in s: String, at idx: String.Index) -> MatchedHtmlTag? {
        let lowerTail = s[idx...].lowercased()
        for tag in supportedHtmlTags {
            let open = "<\(tag)>"
            let close = "</\(tag)>"
            if lowerTail.hasPrefix(open) {
                let innerStart = s.index(idx, offsetBy: open.count)
                if let closeRange = s[innerStart...].range(of: close, options: .caseInsensitive) {
                    let inner = String(s[innerStart..<closeRange.lowerBound])
                    return MatchedHtmlTag(tagName: tag, inner: inner, endIndex: closeRange.upperBound)
                }
            }
        }
        return nil
    }

    private static func skipSpaces(in s: String, from idx: String.Index) -> String.Index {
        var i = idx
        while i < s.endIndex && (s[i] == " " || s[i] == "\t") {
            i = s.index(after: i)
        }
        return i
    }

    private static func readBracedGroup(in s: String, from idx: String.Index) -> (String, String.Index) {
        guard idx < s.endIndex, s[idx] == "{" else { return ("", idx) }
        var depth = 0
        var i = idx
        let contentStart = s.index(after: idx)
        while i < s.endIndex {
            let ch = s[i]
            if ch == "\\" {
                let next = s.index(after: i)
                if next < s.endIndex {
                    i = s.index(after: next)
                    continue
                }
            }
            if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return (String(s[contentStart..<i]), s.index(after: i))
                }
            }
            i = s.index(after: i)
        }
        return (String(s[contentStart...]), s.endIndex)
    }

    private static func readLatexArg(in s: String, from idx: String.Index) -> (String, String.Index) {
        let i = skipSpaces(in: s, from: idx)
        guard i < s.endIndex else { return ("", i) }
        if s[i] == "{" {
            return readBracedGroup(in: s, from: i)
        }
        if s[i] == "\\" {
            var end = s.index(after: i)
            while end < s.endIndex && s[end].isLetter {
                end = s.index(after: end)
            }
            if end == s.index(after: i), end < s.endIndex {
                end = s.index(after: end)
            }
            return (String(s[i..<end]), end)
        }
        return (String(s[i]), s.index(after: i))
    }

    static func decodeHtmlEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var result = ""
        result.reserveCapacity(input.count)
        var i = input.startIndex
        while i < input.endIndex {
            if input[i] == "&", let semi = input[i...].firstIndex(of: ";") {
                let distance = input.distance(from: i, to: semi)
                if distance >= 2 && distance <= 12 {
                    let entity = String(input[i...semi])
                    if let replacement = LatexSymbols.htmlEntities[entity] {
                        result.append(replacement)
                        i = input.index(after: semi)
                        continue
                    }
                    if entity.hasPrefix("&#x") || entity.hasPrefix("&#X") {
                        let hex = String(entity.dropFirst(3).dropLast())
                        if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) {
                            result.append(Character(scalar))
                            i = input.index(after: semi)
                            continue
                        }
                    } else if entity.hasPrefix("&#") {
                        let dec = String(entity.dropFirst(2).dropLast())
                        if let code = UInt32(dec, radix: 10), let scalar = UnicodeScalar(code) {
                            result.append(Character(scalar))
                            i = input.index(after: semi)
                            continue
                        }
                    }
                }
            }
            result.append(input[i])
            i = input.index(after: i)
        }
        return result
    }
}

// MARK: - 2D Display Math AST & Parser

indirect enum MathNode {
    case sequence([MathNode])
    case lines([[MathNode]])
    case text(String, isVariable: Bool, isBold: Bool)
    case fraction(num: MathNode, den: MathNode)
    case sqrt(index: MathNode?, radicand: MathNode)
    case script(base: MathNode, sup: MathNode?, sub: MathNode?)
    case bigOp(symbol: String, lower: MathNode?, upper: MathNode?)
    case delimited(left: String, right: String, body: MathNode)
    case matrix(left: String, right: String, rows: [[MathNode]])
    case overline(MathNode)
    case accent(String, MathNode)
    case space(CGFloat)
}

enum MathLatexParser {
    static func parse(_ input: String) -> MathNode {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var parser = ParserState(trimmed)
        let rows = parser.parseLineSequence(stopAtEnvironmentEnd: nil)
        if rows.count <= 1 {
            return .sequence(rows.first ?? [])
        }
        return .lines(rows)
    }

    private struct ParserState {
        let chars: [Character]
        var pos: Int = 0

        init(_ str: String) {
            self.chars = Array(str)
        }

        var isAtEnd: Bool { pos >= chars.count }

        func peek(_ offset: Int = 0) -> Character? {
            let target = pos + offset
            return target < chars.count ? chars[target] : nil
        }

        mutating func skipSpaces() {
            while let ch = peek(), ch == " " || ch == "\t" || ch == "\n" || ch == "\r" {
                pos += 1
            }
        }

        func startsWith(_ str: String) -> Bool {
            let target = Array(str)
            guard pos + target.count <= chars.count else { return false }
            for i in 0..<target.count {
                if chars[pos + i] != target[i] { return false }
            }
            return true
        }

        mutating func parseLineSequence(stopAtEnvironmentEnd envName: String?) -> [[MathNode]] {
            var rows: [[MathNode]] = [[]]
            while !isAtEnd {
                skipSpaces()
                if isAtEnd { break }

                if let envName, startsWith("\\end{\(envName)}") {
                    pos += "\\end{\(envName)}".count
                    break
                }
                if startsWith("\\\\") {
                    pos += 2
                    // Skip optional [spacing] after \\
                    skipSpaces()
                    if peek() == "[" {
                        while let c = peek(), c != "]" { pos += 1 }
                        if peek() == "]" { pos += 1 }
                    }
                    rows.append([])
                    continue
                }

                if let node = parseNextItem(stopTokens: ["\\\\"], stopEnv: envName) {
                    rows[rows.count - 1].append(node)
                } else {
                    break
                }
            }
            return rows.filter { !$0.isEmpty }
        }

        mutating func parseMatrixRows(envName: String) -> [[MathNode]] {
            var matrixRows: [[MathNode]] = []
            var currentRow: [MathNode] = []
            var currentCell: [MathNode] = []

            func commitCell() {
                currentRow.append(.sequence(currentCell))
                currentCell = []
            }

            while !isAtEnd {
                skipSpaces()
                if isAtEnd { break }

                if startsWith("\\end{\(envName)}") {
                    pos += "\\end{\(envName)}".count
                    commitCell()
                    if !currentRow.isEmpty {
                        matrixRows.append(currentRow)
                    }
                    return matrixRows
                }

                if peek() == "&" {
                    pos += 1
                    commitCell()
                    continue
                }

                if startsWith("\\\\") {
                    pos += 2
                    skipSpaces()
                    if peek() == "[" {
                        while let c = peek(), c != "]" { pos += 1 }
                        if peek() == "]" { pos += 1 }
                    }
                    commitCell()
                    matrixRows.append(currentRow)
                    currentRow = []
                    continue
                }

                if let node = parseNextItem(stopTokens: ["&", "\\\\"], stopEnv: envName) {
                    currentCell.append(node)
                } else {
                    break
                }
            }

            if !currentCell.isEmpty || !currentRow.isEmpty {
                commitCell()
                matrixRows.append(currentRow)
            }
            return matrixRows
        }

        mutating func parseSequence(untilRightDelimiter: Bool = false, stopAtBrace: Bool = false) -> MathNode {
            var items: [MathNode] = []
            while !isAtEnd {
                skipSpaces()
                if isAtEnd { break }
                if stopAtBrace && peek() == "}" {
                    pos += 1
                    break
                }
                if untilRightDelimiter && startsWith("\\right") {
                    break
                }
                if let node = parseNextItem(stopTokens: untilRightDelimiter ? ["\\right"] : [], stopEnv: nil) {
                    items.append(node)
                } else {
                    break
                }
            }
            if items.count == 1 { return items[0] }
            return .sequence(items)
        }

        mutating func parseNextItem(stopTokens: [String], stopEnv: String?) -> MathNode? {
            skipSpaces()
            guard let ch = peek() else { return nil }
            for token in stopTokens where startsWith(token) {
                return nil
            }
            if let stopEnv, startsWith("\\end{\(stopEnv)}") {
                return nil
            }
            if ch == "}" {
                return nil
            }

            var base = parseAtom()
            guard let unwrapped = base else { return nil }
            base = attachScriptsIfNeeded(to: unwrapped)
            return base
        }

        mutating func attachScriptsIfNeeded(to base: MathNode) -> MathNode {
            var subNode: MathNode?
            var supNode: MathNode?

            while true {
                skipSpaces()
                if peek() == "^" && supNode == nil {
                    pos += 1
                    supNode = parseRequiredArgument()
                } else if peek() == "_" && subNode == nil {
                    pos += 1
                    subNode = parseRequiredArgument()
                } else {
                    break
                }
            }

            guard subNode != nil || supNode != nil else {
                return base
            }
            if case .bigOp(let sym, let existingLow, let existingHigh) = base {
                return .bigOp(symbol: sym, lower: existingLow ?? subNode, upper: existingHigh ?? supNode)
            }
            return .script(base: base, sup: supNode, sub: subNode)
        }

        mutating func parseRequiredArgument() -> MathNode {
            skipSpaces()
            guard let ch = peek() else { return .sequence([]) }
            if ch == "{" {
                pos += 1
                return parseSequence(stopAtBrace: true)
            }
            return parseAtom() ?? .sequence([])
        }

        mutating func readBracedRawString() -> String {
            skipSpaces()
            guard peek() == "{" else {
                if let ch = peek() {
                    pos += 1
                    return String(ch)
                }
                return ""
            }
            pos += 1
            var depth = 1
            var out = ""
            while let ch = peek() {
                pos += 1
                if ch == "\\" && peek() != nil {
                    out.append(ch)
                    if let next = peek() {
                        out.append(next)
                        pos += 1
                    }
                    continue
                }
                if ch == "{" {
                    depth += 1
                    out.append(ch)
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 { break }
                    out.append(ch)
                } else {
                    out.append(ch)
                }
            }
            return out
        }

        mutating func readBracketRawString() -> String? {
            skipSpaces()
            guard peek() == "[" else { return nil }
            pos += 1
            var depth = 1
            var out = ""
            while let ch = peek() {
                pos += 1
                if ch == "[" {
                    depth += 1
                    out.append(ch)
                } else if ch == "]" {
                    depth -= 1
                    if depth == 0 { return out }
                    out.append(ch)
                } else {
                    out.append(ch)
                }
            }
            return out
        }

        mutating func readCommandName() -> String {
            guard peek() == "\\" else { return "" }
            pos += 1
            guard let first = peek() else { return "" }
            if !first.isLetter {
                pos += 1
                return String(first)
            }
            var cmd = ""
            while let c = peek(), c.isLetter {
                cmd.append(c)
                pos += 1
            }
            return cmd
        }

        mutating func readDelimiterToken() -> String {
            skipSpaces()
            guard let ch = peek() else { return "" }
            if ch == "." {
                pos += 1
                return ""
            }
            if ch == "\\" {
                let cmd = readCommandName()
                return LatexSymbols.commands[cmd] ?? cmd
            }
            pos += 1
            return String(ch)
        }

        mutating func parseAtom() -> MathNode? {
            skipSpaces()
            guard let ch = peek() else { return nil }

            if ch == "{" {
                pos += 1
                return parseSequence(stopAtBrace: true)
            }

            if ch == "\\" {
                let cmd = readCommandName()
                switch cmd {
                case "frac", "dfrac", "tfrac":
                    let num = parseRequiredArgument()
                    let den = parseRequiredArgument()
                    return .fraction(num: num, den: den)

                case "binom":
                    let num = parseRequiredArgument()
                    let den = parseRequiredArgument()
                    return .delimited(
                        left: "(",
                        right: ")",
                        body: .matrix(left: "", right: "", rows: [[num], [den]])
                    )

                case "sqrt":
                    let indexNode: MathNode? = readBracketRawString().map { MathLatexParser.parse($0) }
                    let rad = parseRequiredArgument()
                    return .sqrt(index: indexNode, radicand: rad)

                case "left":
                    let leftDelim = readDelimiterToken()
                    let body = parseSequence(untilRightDelimiter: true)
                    var rightDelim = ""
                    skipSpaces()
                    if startsWith("\\right") {
                        pos += "\\right".count
                        rightDelim = readDelimiterToken()
                    }
                    return .delimited(left: leftDelim, right: rightDelim, body: body)

                case "begin":
                    let envName = readBracedRawString().trimmingCharacters(in: .whitespaces)
                    let rows = parseMatrixRows(envName: envName)
                    switch envName {
                    case "pmatrix":
                        return .matrix(left: "(", right: ")", rows: rows)
                    case "bmatrix":
                        return .matrix(left: "[", right: "]", rows: rows)
                    case "Bmatrix":
                        return .matrix(left: "{", right: "}", rows: rows)
                    case "vmatrix":
                        return .matrix(left: "|", right: "|", rows: rows)
                    case "cases":
                        return .matrix(left: "{", right: "", rows: rows)
                    default:
                        return .matrix(left: "", right: "", rows: rows)
                    }

                case "overline":
                    return .overline(parseRequiredArgument())

                case "hat":
                    return .accent("\u{0302}", parseRequiredArgument())
                case "vec":
                    return .accent("\u{20D7}", parseRequiredArgument())
                case "bar":
                    return .accent("\u{0304}", parseRequiredArgument())
                case "tilde":
                    return .accent("\u{0303}", parseRequiredArgument())
                case "dot":
                    return .accent("\u{0307}", parseRequiredArgument())

                case "text", "mathrm", "operatorname", "textrm":
                    return .text(readBracedRawString(), isVariable: false, isBold: false)

                case "mathbf", "boldsymbol", "textbf":
                    return .text(readBracedRawString(), isVariable: false, isBold: true)

                case "mathbb":
                    let arg = readBracedRawString()
                    return .text(LatexSymbols.blackboardBold(arg), isVariable: false, isBold: false)

                case "sum", "prod", "int", "iint", "iiint", "oint", "bigcup", "bigcap":
                    let sym = LatexSymbols.commands[cmd] ?? cmd
                    return .bigOp(symbol: sym, lower: nil, upper: nil)

                case "lim", "limsup", "liminf", "sup", "inf", "min", "max":
                    return .bigOp(symbol: cmd, lower: nil, upper: nil)

                case ",":
                    return .space(3)
                case ":", ";":
                    return .space(5)
                case " ":
                    return .space(5)
                case "quad":
                    return .space(12)
                case "qquad":
                    return .space(20)
                case "!":
                    return .space(0)

                default:
                    if let sym = LatexSymbols.commands[cmd] {
                        return .text(sym, isVariable: false, isBold: false)
                    }
                    if LatexSymbols.uprightFunctions.contains(cmd) {
                        return .text(cmd, isVariable: false, isBold: false)
                    }
                    if cmd.count == 1, let c = cmd.first, !c.isLetter {
                        return .text(LatexSymbols.escapedChar(c), isVariable: false, isBold: false)
                    }
                    return .text(cmd, isVariable: false, isBold: false)
                }
            }

            // Number run
            if ch.isNumber {
                var numStr = ""
                while let c = peek(), c.isNumber || c == "." {
                    numStr.append(c)
                    pos += 1
                }
                return .text(numStr, isVariable: false, isBold: false)
            }

            pos += 1
            if ch.isLetter && ch.isASCII {
                return .text(String(ch), isVariable: true, isBold: false)
            }
            if ch == "-" {
                return .text("−", isVariable: false, isBold: false)
            }
            if ch == "*" {
                return .text("⋅", isVariable: false, isBold: false)
            }
            return .text(String(ch), isVariable: false, isBold: false)
        }
    }
}

// MARK: - SwiftUI 2D Display Math Renderer

struct DisplayMathBlockView: View {
    let latex: String

    @State private var copied = false

    var body: some View {
        let parsed = MathLatexParser.parse(latex)
        ZStack(alignment: .topTrailing) {
            ScrollView(.horizontal, showsIndicators: false) {
                MathNodeView(node: parsed, fontSize: 16, textColor: Color(NSColor.labelColor))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(minWidth: 120)
            }
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppTheme.codeBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(AppTheme.hairline.opacity(0.45), lineWidth: 0.5)
            )

            Button(action: copyLatex) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(copied ? Color(NSColor.systemGreen) : Color(NSColor.secondaryLabelColor))
                    .padding(5)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(AppTheme.codeHeaderBackground.opacity(0.9))
                    )
            }
            .buttonStyle(PlainButtonStyle())
            .padding(6)
            .help("Copy LaTeX")
        }
    }

    private func copyLatex() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(latex, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            copied = false
        }
    }
}

private struct MathWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct MathNodeView: View {
    let node: MathNode
    let fontSize: CGFloat
    let textColor: Color

    var body: some View {
        renderNode(node)
    }

    @ViewBuilder
    private func renderNode(_ node: MathNode) -> some View {
        switch node {
        case .sequence(let children):
            HStack(alignment: .center, spacing: 1.5) {
                ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                    MathNodeView(node: child, fontSize: fontSize, textColor: textColor)
                }
            }

        case .lines(let rows):
            VStack(alignment: .center, spacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    MathNodeView(node: .sequence(row), fontSize: fontSize, textColor: textColor)
                }
            }

        case .text(let str, let isVariable, let isBold):
            styledText(str, isVariable: isVariable, isBold: isBold)

        case .space(let width):
            Spacer()
                .frame(width: max(0, width * (fontSize / 16)))

        case .fraction(let num, let den):
            FractionNodeView(num: num, den: den, fontSize: fontSize, textColor: textColor)

        case .sqrt(let indexNode, let radicand):
            SqrtNodeView(indexNode: indexNode, radicand: radicand, fontSize: fontSize, textColor: textColor)

        case .script(let base, let sup, let sub):
            HStack(alignment: .center, spacing: 0.5) {
                MathNodeView(node: base, fontSize: fontSize, textColor: textColor)
                VStack(alignment: .leading, spacing: 1) {
                    if let sup {
                        MathNodeView(node: sup, fontSize: max(9, fontSize * 0.68), textColor: textColor)
                            .offset(y: -fontSize * 0.28)
                    }
                    if let sub {
                        MathNodeView(node: sub, fontSize: max(9, fontSize * 0.68), textColor: textColor)
                            .offset(y: fontSize * 0.22)
                    }
                }
            }

        case .bigOp(let symbol, let lower, let upper):
            VStack(spacing: 1) {
                if let upper {
                    MathNodeView(node: upper, fontSize: max(9, fontSize * 0.68), textColor: textColor)
                }
                Text(symbol)
                    .font(.system(size: symbol.count == 1 ? fontSize * 1.25 : fontSize, design: .serif))
                    .foregroundColor(textColor)
                if let lower {
                    MathNodeView(node: lower, fontSize: max(9, fontSize * 0.68), textColor: textColor)
                }
            }
            .padding(.horizontal, 2)

        case .delimited(let left, let right, let body):
            HStack(alignment: .center, spacing: 2) {
                if !left.isEmpty {
                    Text(left)
                        .font(.system(size: fontSize * 1.15, weight: .light, design: .serif))
                        .foregroundColor(textColor)
                }
                MathNodeView(node: body, fontSize: fontSize, textColor: textColor)
                if !right.isEmpty {
                    Text(right)
                        .font(.system(size: fontSize * 1.15, weight: .light, design: .serif))
                        .foregroundColor(textColor)
                }
            }

        case .matrix(let left, let right, let rows):
            HStack(alignment: .center, spacing: 4) {
                if !left.isEmpty {
                    Text(left)
                        .font(.system(size: fontSize * CGFloat(max(1, rows.count)) * 0.85, weight: .ultraLight, design: .serif))
                        .foregroundColor(textColor)
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 12) {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                MathNodeView(node: cell, fontSize: fontSize * 0.92, textColor: textColor)
                            }
                        }
                    }
                }
                if !right.isEmpty {
                    Text(right)
                        .font(.system(size: fontSize * CGFloat(max(1, rows.count)) * 0.85, weight: .ultraLight, design: .serif))
                        .foregroundColor(textColor)
                }
            }

        case .overline(let inner):
            OverlineNodeView(inner: inner, fontSize: fontSize, textColor: textColor)

        case .accent(let combining, let inner):
            VStack(spacing: -3) {
                Text(combining == "\u{20D7}" ? "→" : (combining == "\u{0302}" ? "^" : (combining == "\u{0303}" ? "~" : (combining == "\u{0307}" ? "˙" : "¯"))))
                    .font(.system(size: max(9, fontSize * 0.65), design: .serif))
                    .foregroundColor(textColor)
                MathNodeView(node: inner, fontSize: fontSize, textColor: textColor)
            }
        }
    }

    private func styledText(_ str: String, isVariable: Bool, isBold: Bool) -> Text {
        let base = Text(spacedOperator(str))
            .font(.system(size: fontSize, weight: isBold ? .bold : .regular, design: .serif))
            .foregroundColor(textColor)
        return isVariable ? base.italic() : base
    }

    private func spacedOperator(_ str: String) -> String {
        switch str {
        case "=", "+", "−", "±", "∓", "≤", "≥", "≠", "≈", "≡", "<", ">", "→", "←", "↔", "⇒", "⇔", "∈", "∉":
            return " \(str) "
        default:
            return str
        }
    }
}

private struct FractionNodeView: View {
    let num: MathNode
    let den: MathNode
    let fontSize: CGFloat
    let textColor: Color

    @State private var measuredWidth: CGFloat = 14

    var body: some View {
        let subSize = max(10, fontSize * 0.84)
        VStack(spacing: 2) {
            MathNodeView(node: num, fontSize: subSize, textColor: textColor)
                .padding(.horizontal, 3)
            Rectangle()
                .fill(textColor)
                .frame(width: max(10, measuredWidth), height: 1)
            MathNodeView(node: den, fontSize: subSize, textColor: textColor)
                .padding(.horizontal, 3)
        }
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: MathWidthPreferenceKey.self, value: geo.size.width)
            }
        )
        .onPreferenceChange(MathWidthPreferenceKey.self) { newWidth in
            if newWidth > 0 && abs(newWidth - measuredWidth) > 0.5 {
                measuredWidth = newWidth
            }
        }
        .padding(.horizontal, 2)
    }
}

private struct SqrtNodeView: View {
    let indexNode: MathNode?
    let radicand: MathNode
    let fontSize: CGFloat
    let textColor: Color

    @State private var barWidth: CGFloat = 12

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            if let indexNode {
                MathNodeView(node: indexNode, fontSize: max(8.5, fontSize * 0.6), textColor: textColor)
                    .offset(x: 3, y: -fontSize * 0.35)
            }
            Text("√")
                .font(.system(size: fontSize * 1.08, design: .serif))
                .foregroundColor(textColor)
            VStack(spacing: 1) {
                Rectangle()
                    .fill(textColor)
                    .frame(width: max(8, barWidth), height: 1)
                MathNodeView(node: radicand, fontSize: fontSize * 0.94, textColor: textColor)
                    .padding(.horizontal, 2)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: MathWidthPreferenceKey.self, value: geo.size.width)
                        }
                    )
            }
            .onPreferenceChange(MathWidthPreferenceKey.self) { newWidth in
                if newWidth > 0 && abs(newWidth - barWidth) > 0.5 {
                    barWidth = newWidth
                }
            }
        }
    }
}

private struct OverlineNodeView: View {
    let inner: MathNode
    let fontSize: CGFloat
    let textColor: Color

    @State private var barWidth: CGFloat = 10

    var body: some View {
        VStack(spacing: 1) {
            Rectangle()
                .fill(textColor)
                .frame(width: max(8, barWidth), height: 1)
            MathNodeView(node: inner, fontSize: fontSize, textColor: textColor)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: MathWidthPreferenceKey.self, value: geo.size.width)
                    }
                )
        }
        .onPreferenceChange(MathWidthPreferenceKey.self) { newWidth in
            if newWidth > 0 && abs(newWidth - barWidth) > 0.5 {
                barWidth = newWidth
            }
        }
    }
}

// MARK: - Symbol Tables

enum LatexSymbols {
    static let uprightFunctions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc",
        "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh",
        "log", "ln", "exp", "lim", "limsup", "liminf",
        "det", "dim", "ker", "deg", "min", "max", "sup", "inf",
        "arg", "gcd", "lcm", "mod", "bmod", "pmod", "Pr"
    ]

    static let commands: [String: String] = [
        // Greek lowercase
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ",
        "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
        "pi": "π", "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ",
        "sigma": "σ", "varsigma": "ς", "tau": "τ", "upsilon": "υ",
        "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        // Greek uppercase
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ",
        "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ",
        "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        // Binary operators & relations
        "times": "×", "div": "÷", "cdot": "⋅", "pm": "±", "mp": "∓",
        "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥",
        "neq": "≠", "ne": "≠", "approx": "≈", "equiv": "≡",
        "sim": "∼", "simeq": "≃", "cong": "≅", "propto": "∝",
        "infty": "∞", "partial": "∂", "nabla": "∇",
        "forall": "∀", "exists": "∃", "nexists": "∄",
        "in": "∈", "notin": "∉", "ni": "∋",
        "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇",
        "cup": "∪", "cap": "∩", "emptyset": "∅", "varnothing": "∅",
        "to": "→", "rightarrow": "→", "leftarrow": "←", "leftrightarrow": "↔",
        "Rightarrow": "⇒", "Leftarrow": "⇐", "Leftrightarrow": "⇔",
        "implies": "⟹", "iff": "⟺", "mapsto": "↦",
        "angle": "∠", "perp": "⊥", "parallel": "∥", "triangle": "△",
        "circ": "∘", "degree": "°",
        "ldots": "…", "cdots": "⋯", "dots": "…", "vdots": "⋮", "ddots": "⋱",
        "sum": "∑", "prod": "∏", "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮",
        "bigcup": "⋃", "bigcap": "⋂",
        "hbar": "ℏ", "ell": "ℓ", "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ",
        "neg": "¬", "lnot": "¬", "land": "∧", "lor": "∨",
        "oplus": "⊕", "otimes": "⊗", "dagger": "†", "star": "⋆", "bullet": "•",
        "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋",
        "lceil": "⌈", "rceil": "⌉",
        "quad": " ", "qquad": "  "
    ]

    static func escapedChar(_ ch: Character) -> String {
        switch ch {
        case "{", "}", "%", "$", "&", "_", "#":
            return String(ch)
        case "|":
            return "∥"
        case ",", ":", ";", " ":
            return " "
        default:
            return String(ch)
        }
    }

    static func blackboardBold(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        var out = ""
        for ch in trimmed {
            switch ch {
            case "R": out.append("ℝ")
            case "N": out.append("ℕ")
            case "Z": out.append("ℤ")
            case "Q": out.append("ℚ")
            case "C": out.append("ℂ")
            case "H": out.append("ℍ")
            case "P": out.append("ℙ")
            case "E": out.append("𝔼")
            default: out.append(ch)
            }
        }
        return out
    }

    static func unicodeFraction(num: String, den: String) -> String? {
        switch (num, den) {
        case ("1", "2"): return "½"
        case ("1", "3"): return "⅓"
        case ("2", "3"): return "⅔"
        case ("1", "4"): return "¼"
        case ("3", "4"): return "¾"
        case ("1", "5"): return "⅕"
        case ("2", "5"): return "⅖"
        case ("3", "5"): return "⅗"
        case ("4", "5"): return "⅘"
        case ("1", "6"): return "⅙"
        case ("5", "6"): return "⅚"
        case ("1", "8"): return "⅛"
        case ("3", "8"): return "⅜"
        case ("5", "8"): return "⅝"
        case ("7", "8"): return "⅞"
        default: return nil
        }
    }

    static let htmlEntities: [String: String] = [
        "&amp;": "&",
        "&lt;": "<",
        "&gt;": ">",
        "&quot;": "\"",
        "&apos;": "'",
        "&nbsp;": "\u{00A0}",
        "&times;": "×",
        "&divide;": "÷",
        "&plusmn;": "±",
        "&minus;": "−",
        "&le;": "≤",
        "&ge;": "≥",
        "&ne;": "≠",
        "&approx;": "≈",
        "&infin;": "∞",
        "&radic;": "√",
        "&sup1;": "¹",
        "&sup2;": "²",
        "&sup3;": "³",
        "&deg;": "°",
        "&pi;": "π",
        "&alpha;": "α",
        "&beta;": "β",
        "&theta;": "θ",
        "&Delta;": "Δ",
        "&Sigma;": "Σ",
        "&Omega;": "Ω",
        "&rarr;": "→",
        "&larr;": "←",
        "&harr;": "↔",
        "&rArr;": "⇒"
    ]
}
