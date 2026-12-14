import Foundation

public struct WebSearchResultItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let url: String
    public let snippet: String
    public let sourceKind: String

    public init(title: String, url: String, snippet: String, sourceKind: String = "Web") {
        self.id = url.isEmpty ? UUID().uuidString : url
        self.title = title
        self.url = url
        self.snippet = snippet
        self.sourceKind = sourceKind
    }
}

public struct WebGroundContext: Equatable, Sendable {
    public let query: String
    public let sources: [WebSearchResultItem]
    public let promptBlock: String

    public init(query: String, sources: [WebSearchResultItem], promptBlock: String) {
        self.query = query
        self.sources = sources
        self.promptBlock = promptBlock
    }
}

public enum OllamaWebSearch {
    private static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    public static func shouldSearchWeb(for prompt: String) -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if !extractHTTPURLs(from: trimmed).isEmpty {
            return true
        }
        let lower = trimmed.lowercased()
        let trivialGreetings: Set<String> = [
            "hi", "hello", "hey", "yo", "sup", "thanks", "thank you",
            "ok", "okay", "yes", "no", "bye", "goodbye", "lol", "nice"
        ]
        if trivialGreetings.contains(lower) {
            return false
        }
        return true
    }

    public static func gatherContext(
        for prompt: String,
        recentUserMessages: [String] = []
    ) async -> WebGroundContext? {
        let directURLs = extractHTTPURLs(from: prompt)
        let query = deriveSearchQuery(from: prompt, recentUserMessages: recentUserMessages)
        guard !directURLs.isEmpty || !query.isEmpty else { return nil }

        var allSources: [WebSearchResultItem] = []

        // 1. Fetch any URLs pasted directly into the message.
        if !directURLs.isEmpty {
            await withTaskGroup(of: WebSearchResultItem?.self) { group in
                for url in directURLs.prefix(3) {
                    group.addTask {
                        await fetchPageSummary(url: url, fallbackTitle: url.host ?? url.absoluteString)
                    }
                }
                for await item in group {
                    if let item {
                        allSources.append(item)
                    }
                }
            }
        }

        // 2. Run multi-provider web search (Bing Web RSS, Wikipedia API, Google News RSS).
        if !query.isEmpty {
            async let webHits = searchBingRSS(query: query)
            async let wikiHits = searchWikipedia(query: query)
            async let newsHits = searchGoogleNewsRSS(query: query)

            let fetchedWeb = await webHits
            let fetchedWiki = await wikiHits
            let fetchedNews = await newsHits

            var seenURLs = Set(allSources.map { normalizeURLForDedup($0.url) })
            for item in (fetchedWeb + fetchedWiki + fetchedNews) {
                let norm = normalizeURLForDedup(item.url)
                if seenURLs.contains(norm) { continue }
                seenURLs.insert(norm)
                allSources.append(item)
                if allSources.count >= 6 { break }
            }

            // Enrich top 2 web hits by fetching brief readable page excerpts when snippets are short.
            if !fetchedWeb.isEmpty {
                let enrichTargets = Array(allSources.prefix(2))
                var enrichedByURL: [String: String] = [:]
                await withTaskGroup(of: (String, String?).self) { group in
                    for item in enrichTargets where item.sourceKind == "Web" && item.snippet.count < 260 {
                        guard let u = URL(string: item.url) else { continue }
                        group.addTask {
                            let summary = await fetchPageSummary(url: u, fallbackTitle: item.title)
                            return (item.url, summary?.snippet)
                        }
                    }
                    for await (urlStr, excerpt) in group {
                        if let excerpt, excerpt.count > 120 {
                            enrichedByURL[urlStr] = excerpt
                        }
                    }
                }
                if !enrichedByURL.isEmpty {
                    allSources = allSources.map { item in
                        if let richer = enrichedByURL[item.url], richer.count > item.snippet.count {
                            return WebSearchResultItem(
                                title: item.title,
                                url: item.url,
                                snippet: richer,
                                sourceKind: item.sourceKind
                            )
                        }
                        return item
                    }
                }
            }
        }

        guard !allSources.isEmpty else { return nil }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let todayStr = dateFormatter.string(from: Date())

        var lines: [String] = []
        lines.append("[Web Access Context — Today's Date: \(todayStr)]")
        if !query.isEmpty {
            lines.append("Search Query: \(query)")
        }
        lines.append("Use the following live web results when relevant, cite source numbers like [1], and be transparent if sources lack a detail:")
        lines.append("")
        for (idx, item) in allSources.enumerated() {
            lines.append("[\(idx + 1)] \(item.title)")
            if !item.url.isEmpty {
                lines.append("URL: \(item.url)")
            }
            if !item.snippet.isEmpty {
                lines.append("Excerpt: \(item.snippet)")
            }
            lines.append("")
        }
        return WebGroundContext(
            query: query,
            sources: allSources,
            promptBlock: lines.joined(separator: "\n")
        )
    }

    // MARK: - Search Providers

    public static func searchBingRSS(query: String) async -> [WebSearchResultItem] {
        var components = URLComponents(string: "https://www.bing.com/search")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "format", value: "rss"),
            URLQueryItem(name: "mkt", value: "en-US")
        ]
        guard let url = components.url,
              let data = await fetchData(url: url, timeout: 4.5, userAgent: browserUserAgent) else {
            return []
        }
        return parseRSSItems(data: data, sourceKind: "Web", maxItems: 5)
    }

    public static func searchGoogleNewsRSS(query: String) async -> [WebSearchResultItem] {
        var components = URLComponents(string: "https://news.google.com/rss/search")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "hl", value: "en-US"),
            URLQueryItem(name: "gl", value: "US"),
            URLQueryItem(name: "ceid", value: "US:en")
        ]
        guard let url = components.url,
              let data = await fetchData(url: url, timeout: 4.5, userAgent: "OllaMac/1.1") else {
            return []
        }
        return parseRSSItems(data: data, sourceKind: "News", maxItems: 3)
    }

    public static func searchWikipedia(query: String) async -> [WebSearchResultItem] {
        var components = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "list", value: "search"),
            URLQueryItem(name: "srsearch", value: query),
            URLQueryItem(name: "srlimit", value: "3"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components.url,
              let data = await fetchData(url: url, timeout: 4.0, userAgent: "OllaMac/1.1 (https://github.com/Waytorious/ollaMac)") else {
            return []
        }
        return parseWikipediaSearchJSON(data)
    }

    // MARK: - Parsers (Testable Pure Functions)

    public static func parseRSSItems(
        data: Data,
        sourceKind: String = "Web",
        maxItems: Int = 5
    ) -> [WebSearchResultItem] {
        let delegate = RSSParserDelegate(sourceKind: sourceKind, maxItems: maxItems)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.items
    }

    public static func parseWikipediaSearchJSON(_ data: Data) -> [WebSearchResultItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let queryObj = root["query"] as? [String: Any],
              let searchArr = queryObj["search"] as? [[String: Any]] else {
            return []
        }

        return searchArr.prefix(3).compactMap { entry in
            guard let title = entry["title"] as? String, !title.isEmpty else { return nil }
            let rawSnippet = (entry["snippet"] as? String) ?? ""
            let cleanedSnippet = cleanHTMLText(rawSnippet)
            let slug = title
                .replacingOccurrences(of: " ", with: "_")
                .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
            let pageURL = "https://en.wikipedia.org/wiki/\(slug)"
            return WebSearchResultItem(
                title: title,
                url: pageURL,
                snippet: cleanedSnippet,
                sourceKind: "Wikipedia"
            )
        }
    }

    public static func extractReadableText(fromHTML html: String, maxCharacters: Int = 1800) -> String {
        var stripped = removeTagSection(html, tagName: "script")
        stripped = removeTagSection(stripped, tagName: "style")
        stripped = removeTagSection(stripped, tagName: "noscript")
        stripped = removeTagSection(stripped, tagName: "svg")
        let plain = cleanHTMLText(stripped)
        if plain.count <= maxCharacters {
            return plain
        }
        return String(plain.prefix(maxCharacters)) + "…"
    }

    public static func deriveSearchQuery(from prompt: String, recentUserMessages: [String]) -> String {
        var text = prompt
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Remove explicit URLs before creating keyword search query.
        for url in extractHTTPURLs(from: text) {
            text = text.replacingOccurrences(of: url.absoluteString, with: " ")
        }
        text = collapseWhitespace(text)

        let words = text.split(separator: " ")
        if words.count <= 4, let prev = recentUserMessages.last?.trimmingCharacters(in: .whitespacesAndNewlines), !prev.isEmpty {
            let prevWords = prev.split(separator: " ").prefix(8).joined(separator: " ")
            let combined = collapseWhitespace("\(prevWords) \(text)")
            return String(combined.prefix(160))
        }
        return String(text.prefix(160))
    }

    public static func extractHTTPURLs(from text: String) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return []
        }
        let ns = text as NSString
        let matches = detector.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        var urls: [URL] = []
        for match in matches {
            if let url = match.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https",
               let host = url.host?.lowercased(),
               host != "localhost" && host != "127.0.0.1" && !host.hasPrefix("127.") {
                urls.append(url)
            }
        }
        return urls
    }

    // MARK: - Networking & Cleaning Helpers

    private static func fetchPageSummary(url: URL, fallbackTitle: String) async -> WebSearchResultItem? {
        guard let data = await fetchData(url: url, timeout: 3.0, userAgent: browserUserAgent) else {
            return nil
        }
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }
        let title = extractHTMLTitle(html) ?? fallbackTitle
        let excerpt = extractReadableText(fromHTML: html, maxCharacters: 1600)
        guard !excerpt.isEmpty else { return nil }
        return WebSearchResultItem(title: title, url: url.absoluteString, snippet: excerpt, sourceKind: "Web")
    }

    private static func fetchData(url: URL, timeout: TimeInterval, userAgent: String) async -> Data? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        return await withCheckedContinuation { continuation in
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = timeout + 1.0
            let session = URLSession(configuration: config)
            let task = session.dataTask(with: request) { data, response, error in
                defer { session.finishTasksAndInvalidate() }
                if error != nil {
                    continuation.resume(returning: nil)
                    return
                }
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: data)
            }
            task.resume()
        }
    }

    private static func extractHTMLTitle(_ html: String) -> String? {
        guard let openRange = html.range(of: "<title", options: .caseInsensitive),
              let tagClose = html[openRange.upperBound...].firstIndex(of: ">"),
              let closeRange = html.range(of: "</title>", options: .caseInsensitive, range: tagClose..<html.endIndex) else {
            return nil
        }
        let raw = String(html[html.index(after: tagClose)..<closeRange.lowerBound])
        let cleaned = cleanHTMLText(raw)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func removeTagSection(_ html: String, tagName: String) -> String {
        var current = html
        let openToken = "<\(tagName)"
        let closeToken = "</\(tagName)>"
        while let start = current.range(of: openToken, options: .caseInsensitive),
              let end = current.range(of: closeToken, options: .caseInsensitive, range: start.upperBound..<current.endIndex) {
            current.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return current
    }

    static func cleanHTMLText(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        var inTag = false
        for ch in raw {
            if ch == "<" {
                inTag = true
                out.append(" ")
            } else if ch == ">" {
                inTag = false
            } else if !inTag {
                out.append(ch)
            }
        }

        let entities: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&nbsp;", " "),
            ("&ndash;", "–"),
            ("&mdash;", "—")
        ]
        for (k, v) in entities {
            out = out.replacingOccurrences(of: k, with: v)
        }
        return collapseWhitespace(out)
    }

    private static func collapseWhitespace(_ s: String) -> String {
        s.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func normalizeURLForDedup(_ url: String) -> String {
        url.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    }
}

private final class RSSParserDelegate: NSObject, XMLParserDelegate {
    let sourceKind: String
    let maxItems: Int
    var items: [WebSearchResultItem] = []

    private var insideItem = false
    private var currentElement = ""
    private var currentTitle = ""
    private var currentLink = ""
    private var currentDescription = ""

    init(sourceKind: String, maxItems: Int) {
        self.sourceKind = sourceKind
        self.maxItems = maxItems
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName.lowercased()
        if currentElement == "item" {
            insideItem = true
            currentTitle = ""
            currentLink = ""
            currentDescription = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard insideItem else { return }
        switch currentElement {
        case "title":
            currentTitle += string
        case "link":
            currentLink += string
        case "description":
            currentDescription += string
        default:
            break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard elementName.lowercased() == "item", insideItem else { return }
        insideItem = false

        let title = OllamaWebSearch.cleanHTMLText(currentTitle)
        let link = currentLink.trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = OllamaWebSearch.cleanHTMLText(currentDescription)
        if !title.isEmpty && !link.isEmpty {
            items.append(WebSearchResultItem(
                title: title,
                url: link,
                snippet: desc,
                sourceKind: sourceKind
            ))
            if items.count >= maxItems {
                parser.abortParsing()
            }
        }
    }
}
