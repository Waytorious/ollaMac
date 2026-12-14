import Foundation

public struct WebSearchResultItem: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let title: String
    public let url: String
    public let snippet: String
    public let sourceKind: String

    public init(
        id: String? = nil,
        title: String,
        url: String,
        snippet: String,
        sourceKind: String = "Web"
    ) {
        self.id = id ?? (url.isEmpty ? UUID().uuidString : url)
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
    private static let appUserAgent = "OllaMac/1.2 (https://github.com/Waytorious/ollaMac)"

    public static var ollamaToolDefinitions: [[String: Any]] {
        [
            [
                "type": "function",
                "function": [
                    "name": "web_search",
                    "description": "Search live web sources (Wikipedia, news, knowledge bases, and weather) only when up-to-date facts or external information are needed.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "query": [
                                "type": "string",
                                "description": "Focused keyword search query (avoid conversational filler)."
                            ]
                        ],
                        "required": ["query"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "fetch_webpage",
                    "description": "Fetch and read readable text from a specific public http or https URL.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "url": [
                                "type": "string",
                                "description": "Full http or https URL to fetch."
                            ]
                        ],
                        "required": ["url"]
                    ]
                ]
            ]
        ]
    }

    public static func todayDateString() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: Date())
    }

    public static func executeToolCall(_ call: OllamaToolCall) async -> (toolOutput: String, sources: [WebSearchResultItem]) {
        switch call.name {
        case "web_search":
            let query = (call.stringArgument("query") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                return ("Error: empty search query.", [])
            }
            let results = await searchWeb(query: query)
            if results.isEmpty {
                return ("No relevant public web results were found for \"\(query)\".", [])
            }
            return (formatResultsForTool(query: query, results: results), results)

        case "fetch_webpage":
            let rawURL = (call.stringArgument("url") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: rawURL), isAllowedPublicHTTPURL(url) else {
                return ("Invalid or disallowed URL: \(rawURL)", [])
            }
            if let page = await fetchPageSummary(url: url, fallbackTitle: url.host ?? rawURL) {
                return (formatResultsForTool(query: rawURL, results: [page]), [page])
            }
            return ("Could not fetch readable content from \(rawURL).", [])

        default:
            return ("Unknown tool: \(call.name)", [])
        }
    }

    public static func searchWeb(query rawQuery: String) async -> [WebSearchResultItem] {
        let query = normalizeSearchQuery(rawQuery)
        guard !query.isEmpty else { return [] }

        async let weatherTask = searchWeatherIfApplicable(query: query)
        async let wikiTask = searchWikipediaWithExtracts(query: query)
        async let ddgTask = searchDuckDuckGoInstant(query: query)
        async let newsTask = searchGoogleNewsRSS(query: query)

        let weatherItems = await weatherTask
        let wikiItems = await wikiTask
        let ddgItems = await ddgTask
        let newsItems = await newsTask

        var combined: [WebSearchResultItem] = []
        var seenURLs = Set<String>()

        func appendUnique(_ items: [WebSearchResultItem], maxToAdd: Int) {
            var added = 0
            for item in items {
                let norm = normalizeURLForDedup(item.url)
                if !norm.isEmpty && seenURLs.contains(norm) { continue }
                if !norm.isEmpty { seenURLs.insert(norm) }
                combined.append(item)
                added += 1
                if added >= maxToAdd || combined.count >= 6 { break }
            }
        }

        appendUnique(weatherItems, maxToAdd: 2)
        appendUnique(wikiItems, maxToAdd: 3)
        appendUnique(ddgItems, maxToAdd: 2)
        appendUnique(filterByRelevance(items: newsItems, query: query), maxToAdd: 3)

        return Array(combined.prefix(6))
    }

    /// Fallback automatic search only for models without native tool calling.
    /// Triggers only when the prompt contains a URL or clear web/current-info intent,
    /// avoiding bogus web searches on general coding/creative/conversational turns.
    public static func shouldSearchForNonToolModel(for prompt: String) -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if !extractHTTPURLs(from: trimmed).isEmpty {
            return true
        }
        let lower = trimmed.lowercased()
        let explicitWebPhrases = [
            "search ", "search?", "look up", "lookup", "google ", "browse",
            "check the web", "use web", "use search", "from the web", "online",
            "wikipedia", "latest", "recent", "news", "today", "currently",
            "right now", "this week", "this month", "this year", "weather",
            "forecast", "temperature", "price", "stock", "score", "release date",
            "announced", "what happened", "who won", "who is ", "where is ",
            "when did ", "when was ", "2024", "2025", "2026", "2027"
        ]
        if explicitWebPhrases.contains(where: { lower.contains($0) }) {
            return true
        }
        return false
    }

    public static func gatherContext(
        for prompt: String,
        recentUserMessages: [String] = []
    ) async -> WebGroundContext? {
        let directURLs = extractHTTPURLs(from: prompt)
        let query = deriveSearchQuery(from: prompt, recentUserMessages: recentUserMessages)
        guard !directURLs.isEmpty || !query.isEmpty else { return nil }

        var allSources: [WebSearchResultItem] = []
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

        if !query.isEmpty {
            let webResults = await searchWeb(query: query)
            var seenURLs = Set(allSources.map { normalizeURLForDedup($0.url) })
            for item in webResults {
                let norm = normalizeURLForDedup(item.url)
                if !norm.isEmpty && seenURLs.contains(norm) { continue }
                if !norm.isEmpty { seenURLs.insert(norm) }
                allSources.append(item)
                if allSources.count >= 5 { break }
            }
        }

        guard !allSources.isEmpty else { return nil }
        return WebGroundContext(
            query: query,
            sources: allSources,
            promptBlock: formatResultsForTool(query: query, results: allSources)
        )
    }

    // MARK: - Providers

    public static func searchWikipediaWithExtracts(query: String) async -> [WebSearchResultItem] {
        let searchHits = await searchWikipedia(query: query)
        guard !searchHits.isEmpty else { return [] }

        // Fetch full summary extract for the top match to maximize concrete factual coverage.
        if let first = searchHits.first,
           let slug = first.url.components(separatedBy: "/wiki/").last?.removingPercentEncoding,
           let detailed = await fetchWikipediaExtract(title: slug) {
            var updated = searchHits
            updated[0] = WebSearchResultItem(
                title: first.title,
                url: first.url,
                snippet: detailed.count > first.snippet.count ? detailed : first.snippet,
                sourceKind: "Wikipedia"
            )
            return updated
        }
        return searchHits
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
              let data = await fetchData(url: url, timeout: 4.0, userAgent: appUserAgent) else {
            return []
        }
        return parseWikipediaSearchJSON(data)
    }

    private static func fetchWikipediaExtract(title: String) async -> String? {
        var components = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "prop", value: "extracts"),
            URLQueryItem(name: "exintro", value: "1"),
            URLQueryItem(name: "explaintext", value: "1"),
            URLQueryItem(name: "exchars", value: "1800"),
            URLQueryItem(name: "titles", value: title),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components.url,
              let data = await fetchData(url: url, timeout: 4.0, userAgent: appUserAgent),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let queryObj = root["query"] as? [String: Any],
              let pages = queryObj["pages"] as? [String: Any] else {
            return nil
        }
        for (_, value) in pages {
            if let page = value as? [String: Any],
               let extract = page["extract"] as? String,
               !extract.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return collapseWhitespace(extract)
            }
        }
        return nil
    }

    public static func searchDuckDuckGoInstant(query: String) async -> [WebSearchResultItem] {
        var components = URLComponents(string: "https://api.duckduckgo.com/")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "no_html", value: "1"),
            URLQueryItem(name: "skip_disambig", value: "1")
        ]
        guard let url = components.url,
              let data = await fetchData(url: url, timeout: 3.5, userAgent: appUserAgent) else {
            return []
        }
        return parseDuckDuckGoJSON(data)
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
              let data = await fetchData(url: url, timeout: 4.5, userAgent: appUserAgent) else {
            return []
        }
        return parseRSSItems(data: data, sourceKind: "News", maxItems: 6)
    }

    private static func searchWeatherIfApplicable(query: String) async -> [WebSearchResultItem] {
        let lower = query.lowercased()
        guard lower.contains("weather") || lower.contains("temperature") || lower.contains("forecast") else {
            return []
        }
        let place = extractLocationCandidate(from: query)
        guard !place.isEmpty else { return [] }

        var geoComponents = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        geoComponents.queryItems = [
            URLQueryItem(name: "name", value: place),
            URLQueryItem(name: "count", value: "1"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let geoURL = geoComponents.url,
              let geoData = await fetchData(url: geoURL, timeout: 3.5, userAgent: appUserAgent),
              let geoRoot = try? JSONSerialization.jsonObject(with: geoData) as? [String: Any],
              let results = geoRoot["results"] as? [[String: Any]],
              let top = results.first,
              let lat = top["latitude"] as? Double,
              let lon = top["longitude"] as? Double else {
            return []
        }

        let placeName = (top["name"] as? String) ?? place
        let country = (top["country"] as? String) ?? ""
        let label = country.isEmpty ? placeName : "\(placeName), \(country)"

        var wxComponents = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        wxComponents.queryItems = [
            URLQueryItem(name: "latitude", value: String(lat)),
            URLQueryItem(name: "longitude", value: String(lon)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,weather_code"),
            URLQueryItem(name: "timezone", value: "auto")
        ]
        guard let wxURL = wxComponents.url,
              let wxData = await fetchData(url: wxURL, timeout: 3.5, userAgent: appUserAgent),
              let wxRoot = try? JSONSerialization.jsonObject(with: wxData) as? [String: Any],
              let current = wxRoot["current"] as? [String: Any],
              let tempC = current["temperature_2m"] as? Double else {
            return []
        }

        let feelsC = current["apparent_temperature"] as? Double
        let humidity = current["relative_humidity_2m"] as? Int
        let wind = current["wind_speed_10m"] as? Double
        let code = current["weather_code"] as? Int ?? -1
        let tempF = (tempC * 9.0 / 5.0) + 32.0
        var details: [String] = [
            String(format: "%.1f°C (%.0f°F)", tempC, tempF),
            weatherDescription(for: code)
        ]
        if let feelsC {
            details.append(String(format: "feels like %.1f°C", feelsC))
        }
        if let humidity {
            details.append("humidity \(humidity)%")
        }
        if let wind {
            details.append(String(format: "wind %.1f km/h", wind))
        }

        return [
            WebSearchResultItem(
                title: "Live Weather for \(label) (Open-Meteo)",
                url: "https://open-meteo.com/",
                snippet: details.joined(separator: ", "),
                sourceKind: "Weather"
            )
        ]
    }

    // MARK: - Parsers & Filters (Testable Pure Functions)

    public static func parseRSSItems(
        data: Data,
        sourceKind: String = "Web",
        maxItems: Int = 6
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

    public static func parseDuckDuckGoJSON(_ data: Data) -> [WebSearchResultItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var items: [WebSearchResultItem] = []

        if let abstractText = root["AbstractText"] as? String,
           !abstractText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let heading = (root["Heading"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "DuckDuckGo Abstract"
            let url = (root["AbstractURL"] as? String) ?? "https://duckduckgo.com/"
            items.append(WebSearchResultItem(
                title: heading,
                url: url,
                snippet: cleanHTMLText(abstractText),
                sourceKind: "Knowledge"
            ))
        }

        if let answer = root["Answer"] as? String,
           !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(WebSearchResultItem(
                title: "Direct Answer",
                url: "https://duckduckgo.com/",
                snippet: cleanHTMLText(answer),
                sourceKind: "Knowledge"
            ))
        }

        if let topics = root["RelatedTopics"] as? [[String: Any]] {
            for topic in topics.prefix(2) {
                if let text = topic["Text"] as? String,
                   let firstURL = topic["FirstURL"] as? String,
                   !text.isEmpty {
                    let title = text.components(separatedBy: " - ").first ?? text
                    items.append(WebSearchResultItem(
                        title: String(title.prefix(80)),
                        url: firstURL,
                        snippet: cleanHTMLText(text),
                        sourceKind: "Knowledge"
                    ))
                }
            }
        }
        return items
    }

    public static func filterByRelevance(items: [WebSearchResultItem], query: String) -> [WebSearchResultItem] {
        let keywords = extractKeywords(from: query)
        guard !keywords.isEmpty else { return [] }
        let minRequiredMatches = keywords.count == 1 ? 1 : max(1, (keywords.count + 1) / 2)

        return items.filter { item in
            let haystack = "\(item.title) \(item.snippet)".lowercased()
            var hits = 0
            for kw in keywords where haystack.contains(kw) {
                hits += 1
            }
            return hits >= minRequiredMatches
        }
    }

    public static func extractReadableText(fromHTML html: String, maxCharacters: Int = 2200) -> String {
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

        for url in extractHTTPURLs(from: text) {
            text = text.replacingOccurrences(of: url.absoluteString, with: " ")
        }
        text = normalizeSearchQuery(text)

        let words = text.split(separator: " ")
        if words.count <= 3, let prev = recentUserMessages.last?.trimmingCharacters(in: .whitespacesAndNewlines), !prev.isEmpty {
            let prevClean = normalizeSearchQuery(prev).split(separator: " ").prefix(6).joined(separator: " ")
            let combined = collapseWhitespace("\(prevClean) \(text)")
            return String(combined.prefix(120))
        }
        return String(text.prefix(120))
    }

    public static func extractHTTPURLs(from text: String) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return []
        }
        let ns = text as NSString
        let matches = detector.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        var urls: [URL] = []
        for match in matches {
            if let url = match.url, isAllowedPublicHTTPURL(url) {
                urls.append(url)
            }
        }
        return urls
    }

    public static func isAllowedPublicHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              host != "localhost",
              host != "127.0.0.1",
              !host.hasPrefix("127."),
              host != "::1" else {
            return false
        }
        return true
    }

    // MARK: - Formatting & Helpers

    private static func formatResultsForTool(query: String, results: [WebSearchResultItem]) -> String {
        var lines: [String] = []
        lines.append("Web results for \"\(query)\" (Date: \(todayDateString())):")
        for (idx, item) in results.enumerated() {
            lines.append("[\(idx + 1)] \(item.title) (\(item.sourceKind))")
            if !item.url.isEmpty {
                lines.append("URL: \(item.url)")
            }
            if !item.snippet.isEmpty {
                lines.append("Summary: \(item.snippet)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private static func extractLocationCandidate(from query: String) -> String {
        let stopTokens: Set<String> = [
            "what", "whats", "what's", "is", "are", "the", "current", "now", "today",
            "right", "weather", "temperature", "forecast", "in", "at", "for", "of",
            "outside", "please", "check", "tell", "me"
        ]
        let cleaned = query
            .components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted)
            .joined(separator: " ")
        let kept = cleaned
            .split(separator: " ")
            .map(String.init)
            .filter { !stopTokens.contains($0.lowercased()) }
        return kept.joined(separator: " ")
    }

    private static func weatherDescription(for code: Int) -> String {
        switch code {
        case 0: return "Clear sky"
        case 1, 2, 3: return "Partly cloudy"
        case 45, 48: return "Foggy"
        case 51, 53, 55: return "Drizzle"
        case 61, 63, 65: return "Rain"
        case 71, 73, 75: return "Snow"
        case 80, 81, 82: return "Rain showers"
        case 95, 96, 99: return "Thunderstorm"
        default: return "Conditions code \(code)"
        }
    }

    private static func normalizeSearchQuery(_ raw: String) -> String {
        let keywords = extractKeywords(from: raw)
        if keywords.isEmpty {
            return collapseWhitespace(raw)
        }
        return keywords.prefix(8).joined(separator: " ")
    }

    private static let stopwords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "but", "by", "can", "could",
        "did", "do", "does", "for", "from", "get", "give", "had", "has", "have",
        "he", "her", "here", "how", "i", "if", "in", "into", "is", "it", "its",
        "just", "me", "more", "my", "no", "not", "of", "on", "or", "our", "out",
        "please", "really", "search", "should", "so", "some", "tell", "than",
        "that", "the", "their", "them", "then", "there", "these", "they", "this",
        "those", "to", "too", "try", "up", "use", "very", "was", "we", "were",
        "what", "whats", "when", "where", "which", "who", "why", "will", "with",
        "would", "you", "your", "again", "pinpoint"
    ]

    static func extractKeywords(from text: String) -> [String] {
        let cleaned = text
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted)
            .joined(separator: " ")
        var out: [String] = []
        var seen = Set<String>()
        for word in cleaned.split(separator: " ").map(String.init) {
            if word.count >= 2 && !stopwords.contains(word) && !seen.contains(word) {
                seen.insert(word)
                out.append(word)
            }
        }
        return out
    }

    private static func fetchPageSummary(url: URL, fallbackTitle: String) async -> WebSearchResultItem? {
        guard let data = await fetchData(url: url, timeout: 4.0, userAgent: browserUserAgent) else {
            return nil
        }
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }
        let title = extractHTMLTitle(html) ?? fallbackTitle
        let excerpt = extractReadableText(fromHTML: html, maxCharacters: 2000)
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
