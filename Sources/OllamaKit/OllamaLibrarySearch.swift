import Foundation

public struct LibraryModelResult: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let description: String
    public let capabilities: [String]
    public let sizes: [String]
    public let pulls: String
    public let contextWindow: String

    public init(
        name: String,
        description: String,
        capabilities: [String] = [],
        sizes: [String] = [],
        pulls: String = "",
        contextWindow: String = ""
    ) {
        self.name = name
        self.description = description
        self.capabilities = capabilities
        self.sizes = sizes
        self.pulls = pulls
        self.contextWindow = contextWindow
    }
}

public struct LibraryModelTag: Identifiable, Equatable, Sendable {
    public var id: String { fullTag }
    public let fullTag: String
    public let tagName: String
    public let sizeDescription: String

    public init(fullTag: String, tagName: String, sizeDescription: String) {
        self.fullTag = fullTag
        self.tagName = tagName
        self.sizeDescription = sizeDescription
    }
}

public enum OllamaLibrarySearch {
    public static func search(query: String) async throws -> [LibraryModelResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var components = URLComponents(string: "https://ollama.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        guard let url = components?.url else {
            throw URLError(.badURL)
        }

        let html = try await fetchHTML(url: url)
        return parseSearchHTML(html)
    }

    public static func fetchTags(forModel name: String) async throws -> [LibraryModelTag] {
        let baseName = name.split(separator: ":", maxSplits: 1).first.map(String.init) ?? name
        let trimmed = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://ollama.com/library/\(encoded)/tags") else {
            throw URLError(.badURL)
        }

        let html = try await fetchHTML(url: url)
        return parseTagsHTML(html, modelName: trimmed)
    }

    public static func parseSearchHTML(_ html: String) -> [LibraryModelResult] {
        let searchScope: String
        if let listRange = html.range(of: #"<ul[^>]*role="list""#, options: .regularExpression) {
            searchScope = String(html[listRange.lowerBound...])
        } else {
            searchScope = html
        }

        let rawBlocks = searchScope.components(separatedBy: "<li")
        var results: [LibraryModelResult] = []
        var seenNames: Set<String> = []

        for rawBlock in rawBlocks.dropFirst() {
            let block: String
            if let endLi = rawBlock.range(of: "</li>") {
                block = String(rawBlock[..<endLi.lowerBound])
            } else {
                block = rawBlock
            }

            guard let name = firstCapture(#"href="/library/([^"/:?#]+)""#, in: block),
                  !name.isEmpty,
                  !seenNames.contains(name) else {
                continue
            }
            seenNames.insert(name)

            let rawDesc = firstCapture(#"<p[^>]*line-clamp-2[^>]*>(.*?)</p>"#, in: block, dotMatchesNewlines: true) ?? ""
            let description = decodeEntities(stripTags(rawDesc)).trimmingCharacters(in: .whitespacesAndNewlines)

            let capabilities = allCaptures(#"text-indigo-600[^>]*>([^<]+)<"#, in: block)
                .map { decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            let sizes = allCaptures(#"text-blue-600[^>]*>([^<]+)<"#, in: block)
                .map { decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            let pulls = firstCapture(#"downloads"[^>]*>.*?</svg>\s*<span[^>]*>([^<]+)</span>"#, in: block, dotMatchesNewlines: true)
                .map { decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""

            let contextWindow = firstCapture(#"title="Context window"[^>]*>.*?</svg>\s*<span[^>]*>([^<]+)</span>"#, in: block, dotMatchesNewlines: true)
                .map { decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""

            results.append(LibraryModelResult(
                name: decodeEntities(name),
                description: description,
                capabilities: deduplicatedPreservingOrder(capabilities),
                sizes: deduplicatedPreservingOrder(sizes),
                pulls: pulls,
                contextWindow: contextWindow
            ))
        }

        return results
    }

    public static func parseTagsHTML(_ html: String, modelName: String) -> [LibraryModelTag] {
        let escapedModel = NSRegularExpression.escapedPattern(for: modelName)
        let pattern = #"href="/library/\#(escapedModel):([^"/]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return []
        }

        let nsHTML = html as NSString
        let matches = regex.matches(in: html, options: [], range: NSRange(location: 0, length: nsHTML.length))

        var sizeByTag: [String: String] = [:]
        var orderedTags: [String] = []

        for (index, match) in matches.enumerated() {
            guard match.numberOfRanges > 1 else { continue }
            let tagRange = match.range(at: 1)
            guard tagRange.location != NSNotFound else { continue }
            let tagName = decodeEntities(nsHTML.substring(with: tagRange)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tagName.isEmpty else { continue }

            if sizeByTag[tagName] == nil {
                orderedTags.append(tagName)
                sizeByTag[tagName] = ""
            }

            let snippetStart = match.range.location
            let nextAnchorLoc = (index + 1 < matches.count) ? matches[index + 1].range.location : nsHTML.length
            let snippetLen = min(700, max(0, nextAnchorLoc - snippetStart))
            if snippetLen > 0 {
                let snippet = nsHTML.substring(with: NSRange(location: snippetStart, length: snippetLen))
                if let sizeMatch = firstCapture(
                    #"(\d+(?:\.\d+)?\s*(?:GB|MB|TB)(?:\s*-\s*\d+(?:\.\d+)?\s*(?:GB|MB|TB))?)"#,
                    in: snippet
                ) {
                    let normalized = sizeMatch.trimmingCharacters(in: .whitespacesAndNewlines)
                    if (sizeByTag[tagName] ?? "").isEmpty {
                        sizeByTag[tagName] = normalized
                    }
                }
            }
        }

        let filteredTags = orderedTags.filter { $0.lowercased() != "cloud" }
        let finalTags = filteredTags.isEmpty ? orderedTags : filteredTags

        return finalTags.map { tagName in
            LibraryModelTag(
                fullTag: "\(modelName):\(tagName)",
                tagName: tagName,
                sizeDescription: sizeByTag[tagName] ?? ""
            )
        }
    }

    // MARK: - Networking

    private static func fetchHTML(url: URL) async throws -> String {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("OllaMac/0.1", forHTTPHeaderField: "User-Agent")

        return try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    continuation.resume(throwing: URLError(.badServerResponse))
                    return
                }
                guard let data,
                      let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
                    continuation.resume(throwing: URLError(.cannotDecodeContentData))
                    return
                }
                continuation.resume(returning: html)
            }
            task.resume()
        }
    }

    // MARK: - Parsing Helpers

    private static func firstCapture(
        _ pattern: String,
        in text: String,
        dotMatchesNewlines: Bool = false
    ) -> String? {
        let options: NSRegularExpression.Options = dotMatchesNewlines ? [.dotMatchesLineSeparators] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        let nsText = text as NSString
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: nsText.length)),
              match.numberOfRanges > 1 else {
            return nil
        }
        let r = match.range(at: 1)
        guard r.location != NSNotFound else { return nil }
        return nsText.substring(with: r)
    }

    private static func allCaptures(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return []
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        return matches.compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            let r = match.range(at: 1)
            guard r.location != NSNotFound else { return nil }
            return nsText.substring(with: r)
        }
    }

    private static func stripTags(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "<[^>]+>", options: []) else {
            return input
        }
        let range = NSRange(location: 0, length: (input as NSString).length)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
    }

    private static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        return input
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private static func deduplicatedPreservingOrder(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for item in items where !seen.contains(item) {
            seen.insert(item)
            result.append(item)
        }
        return result
    }
}
