import Foundation

/// Tracks repeated identical failing tool calls so smaller models don't spin infinitely.
public struct RepeatedFailureGuard: Sendable {
    public let threshold: Int
    private var lastSignature: String?
    private var consecutiveCount: Int = 0

    public init(threshold: Int = 3) {
        self.threshold = max(2, threshold)
    }

    public mutating func record(toolName: String, argumentsJSON: String, failed: Bool) -> Bool {
        guard failed else {
            lastSignature = nil
            consecutiveCount = 0
            return false
        }
        let sig = "\(toolName)::\(argumentsJSON)"
        if sig == lastSignature {
            consecutiveCount += 1
        } else {
            lastSignature = sig
            consecutiveCount = 1
        }
        return consecutiveCount >= threshold
    }
}

public enum AgentLoop {
    /// Builds the single unified index-0 `role: "system"` content merging user instructions,
    /// optional workspace rules (Code mode), and optional web guidance.
    public static func buildUnifiedSystemMessage(
        userSystemPrompt: String,
        workspaceContext: (rootPath: String, shellPath: String, approvalMode: CommandApprovalMode, gitBranch: String?)?,
        webAccessEnabled: Bool,
        modelSupportsTools: Bool,
        fallbackWebPromptBlock: String?
    ) -> String? {
        var sections: [String] = []
        let trimmedUser = userSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedUser.isEmpty {
            sections.append(trimmedUser)
        }

        if let ws = workspaceContext, modelSupportsTools {
            var lines = [
                "Workspace Coding Mode:",
                "- Root directory: \(ws.rootPath)",
                "- Shell: \(ws.shellPath)",
                "- Command approval policy: \(ws.approvalMode.displayName)"
            ]
            if let branch = ws.gitBranch, !branch.isEmpty {
                lines.append("- Git branch: \(branch)")
            }
            lines.append("- Use relative paths inside the workspace. Inspect files before editing, apply minimal exact edits via edit_file, verify changes with run_command when helpful, and never repeat an identical failing tool call without changing approach.")
            sections.append(lines.joined(separator: "\n"))
        }

        if webAccessEnabled {
            if modelSupportsTools {
                sections.append(
                    """
                    Web Access Enabled (Today is \(OllamaWebSearch.todayDateString())):
                    You have access to `web_search` and `fetch_webpage` tools.
                    Call them only when current events, live facts, URLs, or external lookup are actually needed; otherwise answer directly without calling tools.
                    When citing tool results, reference sources concisely using [n].
                    """
                )
            } else if let fallbackWebPromptBlock, !fallbackWebPromptBlock.isEmpty {
                sections.append(fallbackWebPromptBlock)
            }
        }

        guard !sections.isEmpty else { return nil }
        return sections.joined(separator: "\n\n")
    }

    public static func encodeToolEvents(_ events: [AgentToolEvent]) -> String {
        guard !events.isEmpty,
              let data = try? JSONEncoder().encode(events),
              let json = String(data: data, encoding: .utf8) else {
            return ""
        }
        return json
    }

    public static func decodeToolEvents(_ json: String) -> [AgentToolEvent] {
        guard !json.isEmpty,
              let data = json.data(using: .utf8),
              let events = try? JSONDecoder().decode([AgentToolEvent].self, from: data) else {
            return []
        }
        return events
    }

    /// Formats a concise, model-agnostic summary of prior-turn tool actions so subsequent turns
    /// remember exactly which files were inspected/modified and which commands ran and exited.
    public static func formatToolEventsSummaryForHistory(_ events: [AgentToolEvent], maxChars: Int = 1400) -> String {
        guard !events.isEmpty else { return "" }
        var lines: [String] = []
        var total = 0

        for ev in events {
            let line: String
            switch ev.kind {
            case .writeFile, .editFile:
                let target = ev.filePath.isEmpty ? ev.title : ev.filePath
                let stats = (ev.additions > 0 || ev.deletions > 0) ? " (+\(ev.additions) -\(ev.deletions))" : ""
                let err = ev.errorMessage.isEmpty ? "" : " error: \(compactOneLine(ev.errorMessage, maxLen: 120))"
                line = "- \(ev.kind.rawValue) '\(target)'\(stats) [\(ev.status.rawValue)]\(err)"
            case .runCommand:
                let cmd = compactOneLine(ev.command.isEmpty ? ev.title : ev.command, maxLen: 120)
                let exitInfo = ev.exitCode.map { " exit=\($0)" } ?? ""
                let outSnippet = ev.outputPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? ""
                    : " output: \"\(compactOneLine(ev.outputPreview, maxLen: 140))\""
                let err = ev.errorMessage.isEmpty ? "" : " error: \(compactOneLine(ev.errorMessage, maxLen: 120))"
                line = "- run_command '\(cmd)' [\(ev.status.rawValue)\(exitInfo)]\(outSnippet)\(err)"
            case .listFiles, .searchText, .readFile, .webSearch, .fetchWebpage:
                let detail = ev.detail.isEmpty ? "" : " (\(compactOneLine(ev.detail, maxLen: 80)))"
                let err = ev.errorMessage.isEmpty ? "" : " error: \(compactOneLine(ev.errorMessage, maxLen: 100))"
                line = "- \(ev.kind.rawValue): \(compactOneLine(ev.title, maxLen: 100))\(detail) [\(ev.status.rawValue)]\(err)"
            }
            if total + line.count + 1 > maxChars && !lines.isEmpty {
                lines.append("- ... (\(events.count - lines.count) more actions omitted)")
                break
            }
            lines.append(line)
            total += line.count + 1
        }
        return "[Actions executed in this turn:\n" + lines.joined(separator: "\n") + "]"
    }

    private static func compactOneLine(_ text: String, maxLen: Int) -> String {
        let single = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if single.count <= maxLen { return single }
        return String(single.prefix(max(1, maxLen - 1))) + "…"
    }
}
