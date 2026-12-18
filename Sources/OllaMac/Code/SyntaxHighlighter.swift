import AppKit
import Foundation

enum SyntaxLanguage: Sendable {
    case swift
    case cFamily
    case python
    case javascript
    case rust
    case go
    case shell
    case json
    case yaml
    case markdown
    case markup
    case css
    case plain

    static func detect(filePath: String) -> SyntaxLanguage {
        let ext = (filePath as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": return .swift
        case "c", "h", "cpp", "cc", "cxx", "hpp", "m", "mm": return .cFamily
        case "py", "pyi": return .python
        case "js", "mjs", "cjs", "jsx", "ts", "tsx": return .javascript
        case "rs": return .rust
        case "go": return .go
        case "sh", "bash", "zsh": return .shell
        case "json": return .json
        case "yaml", "yml", "toml": return .yaml
        case "md", "markdown": return .markdown
        case "html", "htm", "xml", "plist", "svg": return .markup
        case "css", "scss": return .css
        default: return .plain
        }
    }
}

enum SyntaxTokenKind: Sendable {
    case keyword
    case string
    case comment
    case number
    case typeOrHeading
    case property
}

struct SyntaxSpan: Sendable {
    let location: Int
    let length: Int
    let kind: SyntaxTokenKind
}

enum SyntaxHighlighter {
    static let maxHighlightUTF16Length = 250_000

    static func color(for kind: SyntaxTokenKind) -> NSColor {
        switch kind {
        case .keyword:
            return NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.99, green: 0.42, blue: 0.64, alpha: 1.0)
                    : NSColor(srgbRed: 0.61, green: 0.14, blue: 0.58, alpha: 1.0)
            }
        case .string:
            return NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.99, green: 0.55, blue: 0.43, alpha: 1.0)
                    : NSColor(srgbRed: 0.77, green: 0.10, blue: 0.09, alpha: 1.0)
            }
        case .comment:
            return NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.49, green: 0.55, blue: 0.60, alpha: 1.0)
                    : NSColor(srgbRed: 0.42, green: 0.47, blue: 0.53, alpha: 1.0)
            }
        case .number:
            return NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.82, green: 0.75, blue: 0.41, alpha: 1.0)
                    : NSColor(srgbRed: 0.11, green: 0.00, blue: 0.81, alpha: 1.0)
            }
        case .typeOrHeading:
            return NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.42, green: 0.77, blue: 0.99, alpha: 1.0)
                    : NSColor(srgbRed: 0.22, green: 0.42, blue: 0.62, alpha: 1.0)
            }
        case .property:
            return NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.60, green: 0.86, blue: 0.67, alpha: 1.0)
                    : NSColor(srgbRed: 0.06, green: 0.41, blue: 0.36, alpha: 1.0)
            }
        }
    }

    static func highlight(_ text: String, language: SyntaxLanguage) -> [SyntaxSpan] {
        guard language != .plain else { return [] }
        let units = Array(text.utf16)
        guard units.count <= maxHighlightUTF16Length else { return [] }

        switch language {
        case .markdown:
            return highlightMarkdown(units)
        case .markup:
            return highlightMarkup(units)
        default:
            return highlightCode(units, language: language)
        }
    }

    // MARK: - Generic Code Scanner

    private static func highlightCode(_ u: [UTF16.CodeUnit], language: SyntaxLanguage) -> [SyntaxSpan] {
        let keywords = keywordSet(for: language)
        let usesSlashComments = language != .python && language != .shell && language != .yaml
        let usesHashComments = language == .python || language == .shell || language == .yaml
        let usesBlockComments = usesSlashComments && language != .json
        let supportsSingleQuoteStrings = language == .python || language == .javascript || language == .shell || language == .yaml || language == .css

        var spans: [SyntaxSpan] = []
        let n = u.count
        var i = 0

        while i < n {
            let c = u[i]

            // Line comments // or #
            if usesSlashComments && language != .json && c == 47 /* / */ && i + 1 < n && u[i + 1] == 47 {
                let start = i
                i += 2
                while i < n && u[i] != 10 { i += 1 }
                spans.append(SyntaxSpan(location: start, length: i - start, kind: .comment))
                continue
            }
            if usesHashComments && c == 35 /* # */ {
                let start = i
                i += 1
                while i < n && u[i] != 10 { i += 1 }
                spans.append(SyntaxSpan(location: start, length: i - start, kind: .comment))
                continue
            }

            // Block comments /* ... */
            if usesBlockComments && c == 47 && i + 1 < n && u[i + 1] == 42 /* * */ {
                let start = i
                i += 2
                while i + 1 < n && !(u[i] == 42 && u[i + 1] == 47) { i += 1 }
                i = min(n, i + 2)
                spans.append(SyntaxSpan(location: start, length: i - start, kind: .comment))
                continue
            }

            // Strings ("..." or '...' or `...`)
            if c == 34 /* " */ || (supportsSingleQuoteStrings && c == 39 /* ' */) || (language == .javascript && c == 96 /* ` */) {
                let quote = c
                let start = i
                i += 1
                while i < n {
                    let ch = u[i]
                    if ch == 92 /* \ */ {
                        i = min(n, i + 2)
                        continue
                    }
                    if ch == quote {
                        i += 1
                        break
                    }
                    if ch == 10 && quote != 96 {
                        break
                    }
                    i += 1
                }
                // JSON key check
                if language == .json {
                    var k = i
                    while k < n && (u[k] == 32 || u[k] == 9) { k += 1 }
                    if k < n && u[k] == 58 /* : */ {
                        spans.append(SyntaxSpan(location: start, length: i - start, kind: .property))
                        continue
                    }
                }
                spans.append(SyntaxSpan(location: start, length: i - start, kind: .string))
                continue
            }

            // Numbers
            if isDigit(c) {
                let start = i
                i += 1
                while i < n && (isIdentContinue(u[i]) || u[i] == 46 /* . */) { i += 1 }
                spans.append(SyntaxSpan(location: start, length: i - start, kind: .number))
                continue
            }

            // Directives / attributes (@foo, #include)
            if (language == .swift && c == 64 /* @ */) || (language == .cFamily && c == 35 /* # */) {
                let start = i
                i += 1
                while i < n && isIdentContinue(u[i]) { i += 1 }
                if i > start + 1 {
                    spans.append(SyntaxSpan(location: start, length: i - start, kind: .keyword))
                    continue
                }
            }

            // Identifiers / keywords / types
            if isIdentStart(c) {
                let start = i
                i += 1
                while i < n && (isIdentContinue(u[i]) || (language == .yaml && u[i] == 45 /* - */)) { i += 1 }
                let len = i - start
                let word = String(utf16CodeUnits: Array(u[start..<i]), count: len)

                if language == .yaml {
                    var k = i
                    while k < n && (u[k] == 32 || u[k] == 9) { k += 1 }
                    if k < n && u[k] == 58 {
                        spans.append(SyntaxSpan(location: start, length: len, kind: .property))
                        continue
                    }
                }

                if keywords.contains(word) {
                    spans.append(SyntaxSpan(location: start, length: len, kind: .keyword))
                } else if language != .json && language != .shell && language != .yaml,
                          let first = u[start] as UTF16.CodeUnit?,
                          first >= 65 && first <= 90,
                          len > 1 {
                    spans.append(SyntaxSpan(location: start, length: len, kind: .typeOrHeading))
                }
                continue
            }

            i += 1
        }

        return spans
    }

    private static func highlightMarkdown(_ u: [UTF16.CodeUnit]) -> [SyntaxSpan] {
        var spans: [SyntaxSpan] = []
        let n = u.count
        var i = 0
        var inFence = false

        while i < n {
            let lineStart = i
            while i < n && u[i] != 10 { i += 1 }
            let lineEnd = i
            if i < n { i += 1 }

            guard lineEnd > lineStart else { continue }
            var first = lineStart
            while first < lineEnd && (u[first] == 32 || u[first] == 9) { first += 1 }
            guard first < lineEnd else { continue }

            if first + 2 < lineEnd && u[first] == 96 && u[first + 1] == 96 && u[first + 2] == 96 {
                inFence.toggle()
                spans.append(SyntaxSpan(location: lineStart, length: lineEnd - lineStart, kind: .comment))
                continue
            }
            if inFence {
                spans.append(SyntaxSpan(location: lineStart, length: lineEnd - lineStart, kind: .property))
                continue
            }
            if u[first] == 35 /* # */ {
                spans.append(SyntaxSpan(location: lineStart, length: lineEnd - lineStart, kind: .typeOrHeading))
                continue
            }
            // Inline backtick code spans
            var j = first
            while j < lineEnd {
                if u[j] == 96 {
                    let s = j
                    j += 1
                    while j < lineEnd && u[j] != 96 { j += 1 }
                    if j < lineEnd {
                        j += 1
                        spans.append(SyntaxSpan(location: s, length: j - s, kind: .property))
                        continue
                    }
                }
                j += 1
            }
        }
        return spans
    }

    private static func highlightMarkup(_ u: [UTF16.CodeUnit]) -> [SyntaxSpan] {
        var spans: [SyntaxSpan] = []
        let n = u.count
        var i = 0
        while i < n {
            if u[i] == 60 /* < */ {
                if i + 3 < n && u[i + 1] == 33 && u[i + 2] == 45 && u[i + 3] == 45 {
                    let start = i
                    i += 4
                    while i + 2 < n && !(u[i] == 45 && u[i + 1] == 45 && u[i + 2] == 62) { i += 1 }
                    i = min(n, i + 3)
                    spans.append(SyntaxSpan(location: start, length: i - start, kind: .comment))
                    continue
                }
                let start = i
                i += 1
                while i < n && u[i] != 62 /* > */ {
                    if u[i] == 34 {
                        let ss = i
                        i += 1
                        while i < n && u[i] != 34 { i += 1 }
                        i = min(n, i + 1)
                        spans.append(SyntaxSpan(location: ss, length: i - ss, kind: .string))
                        continue
                    }
                    i += 1
                }
                if i < n { i += 1 }
                let tagLen = min(i - start, 24)
                if tagLen > 1 && spans.last?.location != start {
                    spans.append(SyntaxSpan(location: start, length: 1, kind: .keyword))
                }
                continue
            }
            i += 1
        }
        return spans
    }

    private static func isDigit(_ c: UTF16.CodeUnit) -> Bool {
        c >= 48 && c <= 57
    }

    private static func isIdentStart(_ c: UTF16.CodeUnit) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
    }

    private static func isIdentContinue(_ c: UTF16.CodeUnit) -> Bool {
        isIdentStart(c) || isDigit(c)
    }

    private static func keywordSet(for language: SyntaxLanguage) -> Set<String> {
        switch language {
        case .swift:
            return [
                "import", "func", "let", "var", "struct", "class", "enum", "protocol", "extension",
                "return", "if", "else", "switch", "case", "default", "for", "in", "while", "repeat",
                "guard", "defer", "do", "try", "catch", "throw", "throws", "async", "await", "actor",
                "private", "fileprivate", "internal", "public", "open", "static", "final", "override",
                "mutating", "init", "deinit", "self", "Self", "super", "nil", "true", "false", "as", "is",
                "where", "some", "any", "weak", "unowned", "inout", "typealias", "associatedtype", "break", "continue"
            ]
        case .cFamily:
            return [
                "if", "else", "for", "while", "do", "switch", "case", "default", "break", "continue",
                "return", "struct", "enum", "union", "typedef", "const", "static", "extern", "volatile",
                "sizeof", "void", "int", "char", "short", "long", "float", "double", "unsigned", "signed",
                "bool", "true", "false", "NULL", "nullptr", "class", "public", "private", "protected",
                "template", "typename", "namespace", "auto", "inline", "virtual", "override", "using", "new", "delete"
            ]
        case .python:
            return [
                "def", "class", "import", "from", "as", "return", "if", "elif", "else", "for", "while",
                "in", "and", "or", "not", "is", "None", "True", "False", "try", "except", "finally",
                "raise", "with", "yield", "lambda", "pass", "break", "continue", "async", "await", "global", "nonlocal"
            ]
        case .javascript:
            return [
                "import", "export", "from", "default", "function", "const", "let", "var", "return",
                "if", "else", "switch", "case", "for", "of", "in", "while", "do", "break", "continue",
                "try", "catch", "finally", "throw", "async", "await", "new", "class", "extends", "this",
                "super", "true", "false", "null", "undefined", "typeof", "instanceof", "interface", "type", "enum"
            ]
        case .rust:
            return [
                "fn", "let", "mut", "pub", "struct", "enum", "impl", "trait", "mod", "use", "crate",
                "return", "if", "else", "match", "for", "in", "while", "loop", "break", "continue",
                "async", "await", "move", "ref", "self", "Self", "super", "true", "false", "where", "as", "unsafe", "const", "static"
            ]
        case .go:
            return [
                "package", "import", "func", "var", "const", "type", "struct", "interface", "map", "chan",
                "return", "if", "else", "switch", "case", "default", "for", "range", "break", "continue",
                "go", "defer", "select", "nil", "true", "false", "fallthrough"
            ]
        case .shell:
            return [
                "if", "then", "elif", "else", "fi", "for", "in", "do", "done", "while", "until", "case",
                "esac", "function", "return", "exit", "export", "local", "readonly", "echo", "cd", "set", "true", "false"
            ]
        case .json, .yaml:
            return ["true", "false", "null", "yes", "no"]
        case .css:
            return ["import", "media", "supports", "keyframes", "from", "to", "important"]
        default:
            return []
        }
    }
}
