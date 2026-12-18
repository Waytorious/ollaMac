import Foundation

public enum AgentToolEventKind: String, Codable, Sendable {
    case listFiles = "list_files"
    case searchText = "search_text"
    case readFile = "read_file"
    case writeFile = "write_file"
    case editFile = "edit_file"
    case runCommand = "run_command"
    case webSearch = "web_search"
    case fetchWebpage = "fetch_webpage"
}

public enum AgentToolEventStatus: String, Codable, Sendable {
    case running
    case awaitingApproval = "awaiting_approval"
    case completed
    case denied
    case failed
    case timedOut = "timed_out"
    case cancelled
}

public struct AgentToolEvent: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let kind: AgentToolEventKind
    public var status: AgentToolEventStatus
    public var title: String
    public var detail: String
    public var filePath: String
    public var additions: Int
    public var deletions: Int
    public var unifiedDiff: String
    public var checkpointId: String
    public var command: String
    public var cwd: String
    public var exitCode: Int32?
    public var durationMs: Int64
    public var outputPreview: String
    public var approvalReason: String
    public var suggestedAllowPrefix: String?
    public var errorMessage: String

    public init(
        id: String = UUID().uuidString,
        kind: AgentToolEventKind,
        status: AgentToolEventStatus,
        title: String,
        detail: String = "",
        filePath: String = "",
        additions: Int = 0,
        deletions: Int = 0,
        unifiedDiff: String = "",
        checkpointId: String = "",
        command: String = "",
        cwd: String = "",
        exitCode: Int32? = nil,
        durationMs: Int64 = 0,
        outputPreview: String = "",
        approvalReason: String = "",
        suggestedAllowPrefix: String? = nil,
        errorMessage: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.status = status
        self.title = title
        self.detail = detail
        self.filePath = filePath
        self.additions = additions
        self.deletions = deletions
        self.unifiedDiff = unifiedDiff
        self.checkpointId = checkpointId
        self.command = command
        self.cwd = cwd
        self.exitCode = exitCode
        self.durationMs = durationMs
        self.outputPreview = outputPreview
        self.approvalReason = approvalReason
        self.suggestedAllowPrefix = suggestedAllowPrefix
        self.errorMessage = errorMessage
    }
}

public enum CommandApprovalResolution: Equatable, Sendable {
    case approveOnce
    case allowExact
    case allowPrefix(String)
    case deny
}

public struct PendingCommandApproval: Identifiable, Equatable, Sendable {
    public let id: String
    public let conversationId: String
    public let command: String
    public let cwd: String
    public let reason: String
    public let suggestedAllowPrefix: String?

    public init(
        id: String,
        conversationId: String,
        command: String,
        cwd: String,
        reason: String,
        suggestedAllowPrefix: String?
    ) {
        self.id = id
        self.conversationId = conversationId
        self.command = command
        self.cwd = cwd
        self.reason = reason
        self.suggestedAllowPrefix = suggestedAllowPrefix
    }
}

public struct WorkspaceToolContext: Sendable {
    public let conversationId: String
    public let messageId: String
    public let jail: WorkspaceJail
    public let checkpointStore: CheckpointStore
    public let approvalMode: CommandApprovalMode
    public let agentSettings: OllamaAgentSettings
    public let onRequestApproval: @Sendable (PendingCommandApproval) async -> CommandApprovalResolution
    public let onSessionAllowExact: @Sendable (String) async -> Void
    public let onSessionAllowPrefix: @Sendable (String) async -> Void
    public let onReadSessionAllows: @Sendable () async -> (exact: Set<String>, prefixes: Set<String>)
    public let onEventUpdate: @Sendable (AgentToolEvent) async -> Void
    public let onCommandHandle: (@Sendable (String, RunningCommandHandle) -> Void)?
    public let onCommandOutput: (@Sendable (String, String) -> Void)?

    public init(
        conversationId: String,
        messageId: String,
        jail: WorkspaceJail,
        checkpointStore: CheckpointStore,
        approvalMode: CommandApprovalMode,
        agentSettings: OllamaAgentSettings,
        onRequestApproval: @escaping @Sendable (PendingCommandApproval) async -> CommandApprovalResolution,
        onSessionAllowExact: @escaping @Sendable (String) async -> Void,
        onSessionAllowPrefix: @escaping @Sendable (String) async -> Void,
        onReadSessionAllows: @escaping @Sendable () async -> (exact: Set<String>, prefixes: Set<String>),
        onEventUpdate: @escaping @Sendable (AgentToolEvent) async -> Void,
        onCommandHandle: (@Sendable (String, RunningCommandHandle) -> Void)? = nil,
        onCommandOutput: (@Sendable (String, String) -> Void)? = nil
    ) {
        self.conversationId = conversationId
        self.messageId = messageId
        self.jail = jail
        self.checkpointStore = checkpointStore
        self.approvalMode = approvalMode
        self.agentSettings = agentSettings
        self.onRequestApproval = onRequestApproval
        self.onSessionAllowExact = onSessionAllowExact
        self.onSessionAllowPrefix = onSessionAllowPrefix
        self.onReadSessionAllows = onReadSessionAllows
        self.onEventUpdate = onEventUpdate
        self.onCommandHandle = onCommandHandle
        self.onCommandOutput = onCommandOutput
    }
}

public struct ToolExecutionOutput: Sendable {
    public let toolOutput: String
    public let failed: Bool
    public let event: AgentToolEvent
    public let webSources: [WebSearchResultItem]

    public init(toolOutput: String, failed: Bool, event: AgentToolEvent, webSources: [WebSearchResultItem] = []) {
        self.toolOutput = toolOutput
        self.failed = failed
        self.event = event
        self.webSources = webSources
    }
}

public enum WorkspaceTools {
    public static let defaultIgnoredDirectories: Set<String> = [
        ".git", ".build", "DerivedData", "node_modules", "dist", "target",
        "__pycache__", ".venv", "venv", ".cache", ".swiftpm"
    ]

    public static func ollamaToolDefinitions(includeWeb: Bool) -> [[String: Any]] {
        var defs: [[String: Any]] = [
            [
                "type": "function",
                "function": [
                    "name": "list_files",
                    "description": "List files and directories inside the workspace folder.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string", "description": "Relative directory path (defaults to '.')."],
                            "max_depth": ["type": "integer", "description": "Maximum traversal depth (1-6, default 3)."],
                            "include_hidden": ["type": "boolean", "description": "Include dotfiles and ignored build dirs."]
                        ]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "search_text",
                    "description": "Search UTF-8 text files inside the workspace for a query string.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "query": ["type": "string", "description": "Text substring to search for."],
                            "path": ["type": "string", "description": "Relative directory or file path (defaults to '.')."],
                            "case_sensitive": ["type": "boolean", "description": "Case-sensitive match (default false)."],
                            "max_results": ["type": "integer", "description": "Maximum matching lines to return (default 50)."]
                        ],
                        "required": ["query"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "read_file",
                    "description": "Read a line-numbered slice of a text file inside the workspace.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string", "description": "Relative file path inside the workspace."],
                            "start_line": ["type": "integer", "description": "1-based start line (default 1)."],
                            "end_line": ["type": "integer", "description": "1-based inclusive end line (optional)."]
                        ],
                        "required": ["path"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "write_file",
                    "description": "Create or overwrite a text file inside the workspace (auto-snapshotted for revert).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string", "description": "Relative file path inside the workspace."],
                            "content": ["type": "string", "description": "Full text content to write."],
                            "overwrite": ["type": "boolean", "description": "Overwrite if file already exists (default true)."]
                        ],
                        "required": ["path", "content"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "edit_file",
                    "description": "Replace exact text snippet(s) inside a file inside the workspace (atomic, auto-snapshotted).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string", "description": "Relative file path inside the workspace."],
                            "target": ["type": "string", "description": "Exact existing text to replace."],
                            "replacement": ["type": "string", "description": "Replacement text."],
                            "edits": [
                                "type": "array",
                                "description": "Optional batch of {target, replacement} replacements applied atomically.",
                                "items": [
                                    "type": "object",
                                    "properties": [
                                        "target": ["type": "string"],
                                        "replacement": ["type": "string"]
                                    ],
                                    "required": ["target", "replacement"]
                                ]
                            ]
                        ],
                        "required": ["path"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "run_command",
                    "description": "Run a shell command inside the workspace directory and return stdout/stderr and exit code.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "command": ["type": "string", "description": "Shell command line to run."],
                            "cwd": ["type": "string", "description": "Optional relative subdirectory inside workspace."],
                            "timeout_seconds": ["type": "integer", "description": "Optional timeout in seconds."],
                            "is_daemon": ["type": "boolean", "description": "Set true for long-running background dev servers."]
                        ],
                        "required": ["command"]
                    ]
                ]
            ]
        ]

        if includeWeb {
            defs.append(contentsOf: OllamaWebSearch.ollamaToolDefinitions)
        }
        return defs
    }

    public static func execute(
        call: OllamaToolCall,
        context: WorkspaceToolContext
    ) async -> ToolExecutionOutput {
        let args = call.argumentsDictionary()
        switch call.name {
        case "list_files":
            return await executeListFiles(args: args, context: context)
        case "search_text":
            return await executeSearchText(args: args, context: context)
        case "read_file":
            return await executeReadFile(args: args, context: context)
        case "write_file":
            return await executeWriteFile(args: args, context: context)
        case "edit_file":
            return await executeEditFile(args: args, context: context)
        case "run_command":
            return await executeRunCommand(args: args, context: context)
        case "web_search", "fetch_webpage":
            return await executeWebTool(call: call, context: context)
        default:
            let event = AgentToolEvent(
                kind: .runCommand,
                status: .failed,
                title: call.name,
                errorMessage: "Unknown tool: \(call.name)"
            )
            await context.onEventUpdate(event)
            return ToolExecutionOutput(toolOutput: "Error: Unknown tool '\(call.name)'.", failed: true, event: event)
        }
    }

    // MARK: - Workspace File Listing

    public static func loadGitignoreRules(workspaceURL: URL) -> [String] {
        let url = workspaceURL.appendingPathComponent(".gitignore")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("!") }
    }

    public static func shouldIgnore(relPath: String, name: String, isDir: Bool, gitignoreRules: [String]) -> Bool {
        if isDir && defaultIgnoredDirectories.contains(name) {
            return true
        }
        for rule in gitignoreRules {
            var pattern = rule
            let dirOnly = pattern.hasSuffix("/")
            if dirOnly {
                if !isDir { continue }
                pattern.removeLast()
            }
            if pattern.hasPrefix("/") {
                pattern.removeFirst()
                if matchesSimpleGlob(relPath, pattern: pattern) { return true }
            } else if pattern.contains("/") {
                if matchesSimpleGlob(relPath, pattern: pattern) { return true }
            } else {
                if matchesSimpleGlob(name, pattern: pattern) { return true }
            }
        }
        return false
    }

    private static func matchesSimpleGlob(_ text: String, pattern: String) -> Bool {
        if pattern == text { return true }
        if pattern.hasPrefix("*.") {
            return text.hasSuffix(String(pattern.dropFirst(1)))
        }
        if pattern.hasSuffix("*") && !pattern.dropLast().contains("*") {
            return text.hasPrefix(String(pattern.dropLast()))
        }
        return fnmatch(pattern, text, 0) == 0
    }

    private static func executeListFiles(args: [String: Any], context: WorkspaceToolContext) async -> ToolExecutionOutput {
        let rawPath = (args["path"] as? String) ?? "."
        let maxDepth = min(6, max(1, (args["max_depth"] as? Int) ?? 3))
        let includeHidden = (args["include_hidden"] as? Bool) ?? false

        var event = AgentToolEvent(kind: .listFiles, status: .running, title: "List \(rawPath)")
        await context.onEventUpdate(event)

        do {
            let dir = try context.jail.resolveDirectory(rawPath)
            let rules = includeHidden ? [] : loadGitignoreRules(workspaceURL: context.jail.rootURL)
            let fm = FileManager.default
            var entries: [String] = []
            let maxEntries = 300

            func walk(_ current: URL, depth: Int, prefixRel: String) {
                guard depth <= maxDepth, entries.count < maxEntries else { return }
                guard let children = try? fm.contentsOfDirectory(
                    at: current,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: []
                ) else { return }

                let sorted = children.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
                for child in sorted {
                    if entries.count >= maxEntries { break }
                    let name = child.lastPathComponent
                    if !includeHidden && name.hasPrefix(".") && name != ".gitignore" { continue }
                    let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    let isDir = vals?.isDirectory ?? false
                    let rel = prefixRel.isEmpty ? name : "\(prefixRel)/\(name)"
                    if !includeHidden && shouldIgnore(relPath: rel, name: name, isDir: isDir, gitignoreRules: rules) {
                        continue
                    }
                    entries.append(isDir ? "\(rel)/" : rel)
                    if isDir && !(vals?.isSymbolicLink ?? false) && depth < maxDepth {
                        walk(child, depth: depth + 1, prefixRel: rel)
                    }
                }
            }

            let baseRel = dir.relativePath == "." ? "" : dir.relativePath
            walk(dir.url, depth: 1, prefixRel: baseRel)

            let body = entries.isEmpty
                ? "(empty directory)"
                : entries.joined(separator: "\n") + (entries.count >= maxEntries ? "\n... (capped at \(maxEntries) entries)" : "")
            event.status = .completed
            event.detail = "\(entries.count) items"
            event.outputPreview = String(body.prefix(1000))
            await context.onEventUpdate(event)
            return ToolExecutionOutput(toolOutput: body, failed: false, event: event)
        } catch {
            event.status = .failed
            event.errorMessage = error.localizedDescription
            await context.onEventUpdate(event)
            return ToolExecutionOutput(toolOutput: "Error: \(error.localizedDescription)", failed: true, event: event)
        }
    }

    private static func executeSearchText(args: [String: Any], context: WorkspaceToolContext) async -> ToolExecutionOutput {
        let query = ((args["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPath = (args["path"] as? String) ?? "."
        let caseSensitive = (args["case_sensitive"] as? Bool) ?? false
        let maxResults = min(200, max(1, (args["max_results"] as? Int) ?? 50))

        guard !query.isEmpty else {
            let ev = AgentToolEvent(kind: .searchText, status: .failed, title: "Search", errorMessage: "Empty query.")
            await context.onEventUpdate(ev)
            return ToolExecutionOutput(toolOutput: "Error: empty search query.", failed: true, event: ev)
        }

        var event = AgentToolEvent(kind: .searchText, status: .running, title: "Search '\(query)'", detail: rawPath)
        await context.onEventUpdate(event)

        do {
            let target = try context.jail.resolve(rawPath, mustExist: true, allowRoot: true)
            let rules = loadGitignoreRules(workspaceURL: context.jail.rootURL)
            let needle = caseSensitive ? query : query.lowercased()
            let fm = FileManager.default
            var matches: [String] = []
            var filesScanned = 0

            func scanFile(_ fileURL: URL, rel: String) {
                guard filesScanned < 1500, matches.count < maxResults else { return }
                filesScanned += 1
                if WorkspaceJail.isBinaryFile(at: fileURL) { return }
                guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
                      let size = attrs[.size] as? Int64, size <= 2_000_000,
                      let content = try? String(contentsOf: fileURL, encoding: .utf8) else { return }

                let lines = content.components(separatedBy: "\n")
                for (idx, line) in lines.enumerated() {
                    let hay = caseSensitive ? line : line.lowercased()
                    if hay.contains(needle) {
                        let clipped = line.count > 220 ? String(line.prefix(219)) + "…" : line
                        matches.append("\(rel):\(idx + 1): \(clipped)")
                        if matches.count >= maxResults { break }
                    }
                }
            }

            if !target.isDirectory {
                scanFile(target.url, rel: target.relativePath)
            } else {
                func walk(_ dirURL: URL, prefixRel: String) {
                    guard filesScanned < 1500, matches.count < maxResults else { return }
                    guard let children = try? fm.contentsOfDirectory(
                        at: dirURL,
                        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                        options: []
                    ) else { return }
                    for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                        if matches.count >= maxResults || filesScanned >= 1500 { break }
                        let name = child.lastPathComponent
                        let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                        let isDir = vals?.isDirectory ?? false
                        let rel = prefixRel.isEmpty ? name : "\(prefixRel)/\(name)"
                        if shouldIgnore(relPath: rel, name: name, isDir: isDir, gitignoreRules: rules) { continue }
                        if isDir {
                            if !(vals?.isSymbolicLink ?? false) {
                                walk(child, prefixRel: rel)
                            }
                        } else {
                            scanFile(child, rel: rel)
                        }
                    }
                }
                walk(target.url, prefixRel: target.relativePath == "." ? "" : target.relativePath)
            }

            let out = matches.isEmpty ? "No matches found for '\(query)'." : matches.joined(separator: "\n")
            event.status = .completed
            event.detail = "\(matches.count) match\(matches.count == 1 ? "" : "es")"
            event.outputPreview = String(out.prefix(1200))
            await context.onEventUpdate(event)
            return ToolExecutionOutput(toolOutput: out, failed: false, event: event)
        } catch {
            event.status = .failed
            event.errorMessage = error.localizedDescription
            await context.onEventUpdate(event)
            return ToolExecutionOutput(toolOutput: "Error: \(error.localizedDescription)", failed: true, event: event)
        }
    }

    private static func executeReadFile(args: [String: Any], context: WorkspaceToolContext) async -> ToolExecutionOutput {
        let rawPath = (args["path"] as? String) ?? ""
        let startLine = max(1, (args["start_line"] as? Int) ?? 1)
        let requestedEnd = args["end_line"] as? Int

        var event = AgentToolEvent(kind: .readFile, status: .running, title: "Read \(rawPath)", filePath: rawPath)
        await context.onEventUpdate(event)

        do {
            let resolved = try context.jail.resolveFileForRead(rawPath)
            event.filePath = resolved.relativePath
            if WorkspaceJail.isBinaryFile(at: resolved.url) {
                throw WorkspaceJailError.invalidPath("Cannot read binary file as text: \(resolved.relativePath)")
            }

            let data = try Data(contentsOf: resolved.url)
            guard let text = String(data: data, encoding: .utf8) else {
                throw WorkspaceJailError.invalidPath("File is not valid UTF-8: \(resolved.relativePath)")
            }

            let lines = text.components(separatedBy: "\n")
            let totalLines = lines.count
            let maxLines = 800
            let maxBytes = 46_080

            let startIdx = min(max(0, startLine - 1), max(0, totalLines - 1))
            let endIdx = min(totalLines - 1, requestedEnd.map { max(startIdx, $0 - 1) } ?? (startIdx + maxLines - 1))

            var formatted: [String] = []
            var usedBytes = 0
            var lastShown = startIdx
            var truncated = false

            if totalLines > 0 && !text.isEmpty {
                for idx in startIdx...endIdx {
                    let row = "\(idx + 1): \(lines[idx])"
                    let bCount = row.utf8.count + 1
                    if formatted.count >= maxLines || usedBytes + bCount > maxBytes {
                        truncated = true
                        break
                    }
                    formatted.append(row)
                    usedBytes += bCount
                    lastShown = idx
                }
            }

            var header = "File: \(resolved.relativePath) (lines \(startIdx + 1)-\(lastShown + 1) of \(totalLines))"
            if truncated || lastShown + 1 < totalLines {
                header += " [truncated — call read_file with start_line=\(lastShown + 2) to continue]"
            }
            let body = formatted.isEmpty ? header : header + "\n" + formatted.joined(separator: "\n")

            event.status = .completed
            event.title = "Read \(resolved.relativePath)"
            event.detail = "Lines \(startIdx + 1)-\(lastShown + 1)"
            await context.onEventUpdate(event)
            return ToolExecutionOutput(toolOutput: body, failed: false, event: event)
        } catch {
            event.status = .failed
            event.errorMessage = error.localizedDescription
            await context.onEventUpdate(event)
            return ToolExecutionOutput(toolOutput: "Error: \(error.localizedDescription)", failed: true, event: event)
        }
    }

    private static func executeWriteFile(args: [String: Any], context: WorkspaceToolContext) async -> ToolExecutionOutput {
        let rawPath = (args["path"] as? String) ?? ""
        guard let content = args["content"] as? String else {
            let ev = AgentToolEvent(kind: .writeFile, status: .failed, title: "Write \(rawPath)", filePath: rawPath, errorMessage: "Missing 'content'.")
            await context.onEventUpdate(ev)
            return ToolExecutionOutput(toolOutput: "Error: missing 'content' parameter.", failed: true, event: ev)
        }
        let overwrite = (args["overwrite"] as? Bool) ?? true

        var event = AgentToolEvent(kind: .writeFile, status: .running, title: "Write \(rawPath)", filePath: rawPath)
        await context.onEventUpdate(event)

        do {
            let resolved = try context.jail.resolveFileForWrite(rawPath)
            event.filePath = resolved.relativePath
            if resolved.exists && !overwrite {
                throw WorkspaceJailError.invalidPath("File already exists and overwrite is false: \(resolved.relativePath)")
            }

            let oldText: String
            let isNew = !resolved.exists
            if resolved.exists {
                if WorkspaceJail.isBinaryFile(at: resolved.url) {
                    throw WorkspaceJailError.invalidPath("Refusing to overwrite binary file: \(resolved.relativePath)")
                }
                oldText = (try? String(contentsOf: resolved.url, encoding: .utf8)) ?? ""
            } else {
                oldText = ""
            }

            let checkpoint = try context.checkpointStore.recordPreEdit(
                conversationId: context.conversationId,
                messageId: context.messageId,
                resolved: resolved
            )

            let parent = resolved.url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try Data(content.utf8).write(to: resolved.url, options: [.atomic])

            let diff = DiffEngine.diff(
                relativePath: resolved.relativePath,
                oldText: oldText,
                newText: content,
                isNewFile: isNew
            )
            event.status = .completed
            event.title = isNew ? "Created \(resolved.relativePath)" : "Updated \(resolved.relativePath)"
            event.detail = "+\(diff.additions) -\(diff.deletions)"
            event.additions = diff.additions
            event.deletions = diff.deletions
            event.unifiedDiff = diff.unifiedText
            event.checkpointId = checkpoint.id
            await context.onEventUpdate(event)

            let summary = "Wrote \(resolved.relativePath) (+\(diff.additions) -\(diff.deletions) lines)."
            return ToolExecutionOutput(toolOutput: summary, failed: false, event: event)
        } catch {
            event.status = .failed
            event.errorMessage = error.localizedDescription
            await context.onEventUpdate(event)
            return ToolExecutionOutput(toolOutput: "Error: \(error.localizedDescription)", failed: true, event: event)
        }
    }

    private static func executeEditFile(args: [String: Any], context: WorkspaceToolContext) async -> ToolExecutionOutput {
        let rawPath = (args["path"] as? String) ?? ""
        var event = AgentToolEvent(kind: .editFile, status: .running, title: "Edit \(rawPath)", filePath: rawPath)
        await context.onEventUpdate(event)

        do {
            let resolved = try context.jail.resolveFileForRead(rawPath)
            event.filePath = resolved.relativePath
            if WorkspaceJail.isBinaryFile(at: resolved.url) {
                throw WorkspaceJailError.invalidPath("Cannot edit binary file: \(resolved.relativePath)")
            }

            let oldText = try String(contentsOf: resolved.url, encoding: .utf8)
            var pairs: [(target: String, replacement: String)] = []

            if let editList = args["edits"] as? [[String: Any]], !editList.isEmpty {
                for entry in editList {
                    guard let t = entry["target"] as? String, !t.isEmpty,
                          let r = entry["replacement"] as? String else {
                        throw WorkspaceJailError.invalidPath("Each edit requires non-empty 'target' and 'replacement'.")
                    }
                    pairs.append((t, r))
                }
            } else if let t = args["target"] as? String, !t.isEmpty,
                      let r = args["replacement"] as? String {
                pairs.append((t, r))
            } else {
                throw WorkspaceJailError.invalidPath("Provide 'target'/'replacement' or a non-empty 'edits' array.")
            }

            // Apply atomically against original content first.
            var updated = oldText
            for (idx, pair) in pairs.enumerated() {
                let occurrences = countOccurrences(of: pair.target, in: updated)
                if occurrences == 0 {
                    throw WorkspaceJailError.invalidPath("Edit \(idx + 1) target not found in \(resolved.relativePath).")
                }
                if occurrences > 1 {
                    throw WorkspaceJailError.invalidPath("Edit \(idx + 1) target matched \(occurrences) times in \(resolved.relativePath); include more context.")
                }
                if let range = updated.range(of: pair.target) {
                    updated.replaceSubrange(range, with: pair.replacement)
                }
            }

            let checkpoint = try context.checkpointStore.recordPreEdit(
                conversationId: context.conversationId,
                messageId: context.messageId,
                resolved: resolved
            )
            try Data(updated.utf8).write(to: resolved.url, options: [.atomic])

            let diff = DiffEngine.diff(relativePath: resolved.relativePath, oldText: oldText, newText: updated)
            event.status = .completed
            event.title = "Edited \(resolved.relativePath)"
            event.detail = "+\(diff.additions) -\(diff.deletions)"
            event.additions = diff.additions
            event.deletions = diff.deletions
            event.unifiedDiff = diff.unifiedText
            event.checkpointId = checkpoint.id
            await context.onEventUpdate(event)

            let out = "Edited \(resolved.relativePath) (+\(diff.additions) -\(diff.deletions) lines).\n\(diff.unifiedText)"
            return ToolExecutionOutput(toolOutput: out, failed: false, event: event)
        } catch {
            event.status = .failed
            event.errorMessage = error.localizedDescription
            await context.onEventUpdate(event)
            return ToolExecutionOutput(toolOutput: "Error: \(error.localizedDescription)", failed: true, event: event)
        }
    }

    private static func executeRunCommand(args: [String: Any], context: WorkspaceToolContext) async -> ToolExecutionOutput {
        let command = ((args["command"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawCwd = (args["cwd"] as? String) ?? "."
        let requestedTimeout = args["timeout_seconds"] as? Int
        let isDaemon = (args["is_daemon"] as? Bool) ?? false

        guard !command.isEmpty else {
            let ev = AgentToolEvent(kind: .runCommand, status: .failed, title: "Run command", errorMessage: "Empty command.")
            await context.onEventUpdate(ev)
            return ToolExecutionOutput(toolOutput: "Error: empty command.", failed: true, event: ev)
        }

        let resolvedCwd: ResolvedWorkspacePath
        do {
            resolvedCwd = try context.jail.resolveDirectory(rawCwd)
        } catch {
            let ev = AgentToolEvent(kind: .runCommand, status: .failed, title: command, command: command, errorMessage: error.localizedDescription)
            await context.onEventUpdate(ev)
            return ToolExecutionOutput(toolOutput: "Error: \(error.localizedDescription)", failed: true, event: ev)
        }

        var event = AgentToolEvent(
            kind: .runCommand,
            status: .running,
            title: command,
            command: command,
            cwd: resolvedCwd.url.path
        )

        let sessionAllows = await context.onReadSessionAllows()
        let decision = CommandPolicy.evaluate(
            command: command,
            mode: context.approvalMode,
            sessionAllowedExact: sessionAllows.exact,
            sessionAllowedPrefixes: sessionAllows.prefixes
        )

        if case .requireApproval(let reason, let suggestedPrefix) = decision {
            event.status = .awaitingApproval
            event.approvalReason = reason
            event.suggestedAllowPrefix = suggestedPrefix
            await context.onEventUpdate(event)

            let approvalReq = PendingCommandApproval(
                id: event.id,
                conversationId: context.conversationId,
                command: command,
                cwd: resolvedCwd.relativePath == "." ? context.jail.rootURL.lastPathComponent : resolvedCwd.relativePath,
                reason: reason,
                suggestedAllowPrefix: suggestedPrefix
            )
            let resolution = await context.onRequestApproval(approvalReq)
            switch resolution {
            case .deny:
                event.status = .denied
                event.detail = "Denied by user"
                await context.onEventUpdate(event)
                return ToolExecutionOutput(toolOutput: "Command was denied by the user.", failed: true, event: event)
            case .allowExact:
                await context.onSessionAllowExact(command)
            case .allowPrefix(let prefix):
                await context.onSessionAllowPrefix(prefix)
            case .approveOnce:
                break
            }
        }

        event.status = .running
        event.approvalReason = ""
        await context.onEventUpdate(event)

        let timeout = min(3600, max(5, requestedTimeout ?? context.agentSettings.effectiveTimeoutSeconds))
        let eventId = event.id
        let eventSnapshot = event

        do {
            let result = try await CommandRunner.run(
                id: eventId,
                conversationId: context.conversationId,
                command: command,
                shellPath: context.agentSettings.resolvedShellPath,
                cwd: resolvedCwd.url.path,
                timeoutSeconds: timeout,
                maxModelOutputBytes: context.agentSettings.effectiveMaxModelOutputBytes,
                maxUIBufferBytes: context.agentSettings.effectiveMaxTerminalBufferBytes,
                isDaemon: isDaemon,
                onHandleCreated: { handle in
                    context.onCommandHandle?(eventId, handle)
                },
                onOutputSnapshot: { snapshot in
                    context.onCommandOutput?(eventId, snapshot)
                    var updated = eventSnapshot
                    updated.status = .running
                    updated.outputPreview = String(snapshot.suffix(1200))
                    Task { await context.onEventUpdate(updated) }
                }
            )

            event.exitCode = result.exitCode
            event.durationMs = result.durationMs
            event.outputPreview = String(result.outputForUI.suffix(4000))
            if result.timedOut {
                event.status = .timedOut
                event.detail = "Timed out after \(timeout)s"
            } else if result.cancelled {
                event.status = .cancelled
                event.detail = "Stopped"
            } else if result.exitCode == 0 {
                event.status = .completed
                event.detail = "Exit 0 · \(result.durationMs) ms"
            } else {
                event.status = .failed
                event.detail = "Exit \(result.exitCode) · \(result.durationMs) ms"
            }
            await context.onEventUpdate(event)

            let body = """
            Exit code: \(result.exitCode)\(result.timedOut ? " (TIMED OUT)" : "")\(result.cancelled ? " (CANCELLED)" : "")
            Duration: \(result.durationMs) ms
            \(result.outputForModel.isEmpty ? "(no output)" : result.outputForModel)
            """
            return ToolExecutionOutput(toolOutput: body, failed: !result.succeeded, event: event)
        } catch {
            event.status = .failed
            event.errorMessage = error.localizedDescription
            await context.onEventUpdate(event)
            return ToolExecutionOutput(toolOutput: "Error: \(error.localizedDescription)", failed: true, event: event)
        }
    }

    private static func executeWebTool(call: OllamaToolCall, context: WorkspaceToolContext) async -> ToolExecutionOutput {
        let kind: AgentToolEventKind = (call.name == "fetch_webpage") ? .fetchWebpage : .webSearch
        let label = call.stringArgument("query") ?? call.stringArgument("url") ?? call.name
        var event = AgentToolEvent(kind: kind, status: .running, title: label)
        await context.onEventUpdate(event)

        let (output, sources) = await OllamaWebSearch.executeToolCall(call)
        event.status = .completed
        event.detail = sources.isEmpty ? "No results" : "\(sources.count) source\(sources.count == 1 ? "" : "s")"
        await context.onEventUpdate(event)
        return ToolExecutionOutput(toolOutput: output, failed: false, event: event, webSources: sources)
    }

    private static func countOccurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchRange = haystack.startIndex..<haystack.endIndex
        while let found = haystack.range(of: needle, range: searchRange) {
            count += 1
            searchRange = found.upperBound..<haystack.endIndex
        }
        return count
    }
}
