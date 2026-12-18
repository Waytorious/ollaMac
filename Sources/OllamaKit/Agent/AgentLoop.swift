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
}
