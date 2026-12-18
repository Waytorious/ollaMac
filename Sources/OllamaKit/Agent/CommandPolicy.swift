import Foundation

public enum CommandPolicyDecision: Equatable, Sendable {
    case allow(reason: String)
    case requireApproval(reason: String, suggestedAllowPrefix: String?)
}

/// Evaluates whether a shell command may run automatically under the active per-chat approval mode.
/// Under `safe` (default), any shell chaining, redirection, command substitution, privilege escalation,
/// or non-allowlisted command requires explicit user approval.
public enum CommandPolicy {
    public static func evaluate(
        command rawCommand: String,
        mode: CommandApprovalMode,
        sessionAllowedExact: Set<String> = [],
        sessionAllowedPrefixes: Set<String> = []
    ) -> CommandPolicyDecision {
        let command = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else {
            return .requireApproval(reason: "Empty command.", suggestedAllowPrefix: nil)
        }

        if mode == .auto {
            return .allow(reason: "Full Auto mode")
        }

        if sessionAllowedExact.contains(command) {
            return .allow(reason: "Approved for this session")
        }

        let scan = scanShellSafety(command)
        guard let tokens = scan.tokens, !tokens.isEmpty else {
            return .requireApproval(
                reason: scan.unsafeReason ?? "Command contains complex shell syntax.",
                suggestedAllowPrefix: nil
            )
        }

        if let unsafeReason = scan.unsafeReason {
            return .requireApproval(reason: unsafeReason, suggestedAllowPrefix: nil)
        }

        let suggestedPrefix = suggestPrefix(for: tokens)

        if let allowedPrefix = sessionAllowedPrefixes.first(where: { matchesPrefix(tokens: tokens, prefix: $0) }) {
            return .allow(reason: "Matches session-approved prefix '\(allowedPrefix)'")
        }

        if mode == .ask {
            return .requireApproval(
                reason: "Ask mode requires approval before running commands.",
                suggestedAllowPrefix: suggestedPrefix
            )
        }

        // Safe mode: only explicitly allowlisted read/inspection/build/test commands auto-run.
        if isSafeAllowlisted(tokens: tokens) {
            return .allow(reason: "Safe read-only or build/test command")
        }

        return .requireApproval(
            reason: "Command is not in the Safe auto-approve list.",
            suggestedAllowPrefix: suggestedPrefix
        )
    }

    // MARK: - Safe Command Allowlist

    private static let alwaysUnsafeExecutables: Set<String> = [
        "rm", "rmdir", "sudo", "su", "doas", "chmod", "chown", "chgrp",
        "mv", "cp", "ln", "dd", "mkfs", "diskutil", "mount", "umount",
        "kill", "pkill", "killall", "launchctl", "scutil", "defaults",
        "curl", "wget", "ssh", "scp", "sftp", "rsync", "nc", "netcat",
        "osascript", "open", "eval", "exec", "source", "xargs",
        "sh", "bash", "zsh", "fish", "dash", "ksh", "csh", "tcsh"
    ]

    private static let simpleReadOnlyCommands: Set<String> = [
        "pwd", "ls", "stat", "wc", "cat", "head", "tail", "file",
        "which", "whereis", "uname", "sw_vers", "arch", "whoami", "id",
        "echo", "printf", "dirname", "basename", "realpath", "diff",
        "cmp", "sort", "uniq", "cut", "tr", "grep", "egrep", "fgrep",
        "tree", "date", "true", "false"
    ]

    private static func isSafeAllowlisted(tokens: [String]) -> Bool {
        guard let rawExe = tokens.first, !rawExe.isEmpty else { return false }
        let exe = URL(fileURLWithPath: rawExe).lastPathComponent.lowercased()
        let args = Array(tokens.dropFirst())

        if alwaysUnsafeExecutables.contains(exe) {
            return false
        }

        // Disallow variable assignment prefixes like FOO=bar cmd
        if exe.contains("=") {
            return false
        }

        if simpleReadOnlyCommands.contains(exe) {
            return true
        }

        switch exe {
        case "rg":
            return !args.contains(where: { $0 == "--pre" || $0.hasPrefix("--pre=") })

        case "fd":
            let forbidden: Set<String> = ["-x", "-X", "--exec", "--exec-batch"]
            return !args.contains(where: { arg in
                forbidden.contains(arg) || arg.hasPrefix("--exec=") || arg.hasPrefix("--exec-batch=")
            })

        case "find":
            let forbidden: Set<String> = ["-exec", "-execdir", "-ok", "-okdir", "-delete", "-fprint", "-fprint0", "-fprintf", "-fls"]
            return !args.contains(where: { forbidden.contains($0) })

        case "git":
            return isSafeGitCommand(args: args)

        case "swift":
            guard let sub = firstSubcommand(args) else { return false }
            if sub == "--version" || sub == "-version" { return true }
            if sub == "build" || sub == "test" { return true }
            if sub == "package", args.count >= 2 {
                let pkgSub = args[1]
                return pkgSub == "resolve" || pkgSub == "show-dependencies" || pkgSub == "dump-package"
            }
            return false

        case "cargo":
            guard let sub = firstSubcommand(args) else { return false }
            return ["check", "build", "test", "metadata", "--version", "-V"].contains(sub)

        case "go":
            guard let sub = firstSubcommand(args) else { return false }
            return ["test", "vet", "build", "version", "list"].contains(sub)

        case "pytest":
            return true

        case "python", "python3":
            if args == ["--version"] || args == ["-V"] { return true }
            if args.count >= 2 && args[0] == "-m" && args[1] == "pytest" { return true }
            return false

        case "npm", "pnpm", "yarn":
            guard let sub = firstSubcommand(args) else { return false }
            if sub == "test" || sub == "--version" || sub == "-v" { return true }
            if exe == "npm", sub == "run", let script = args.dropFirst().first {
                return ["test", "build", "lint", "typecheck", "check"].contains(script)
            }
            if exe == "pnpm" || exe == "yarn" {
                return ["build", "lint", "typecheck", "check"].contains(sub)
            }
            return false

        case "make":
            if args.isEmpty { return false }
            return args.allSatisfy { ["test", "build", "check", "lint"].contains($0) }

        case "xcodebuild":
            return args == ["-version"] || args == ["-list"]

        case "tsc":
            return args.contains("--noEmit") && !args.contains("-w") && !args.contains("--watch")

        case "eslint":
            return !args.contains("--fix") && !args.contains("--fix-dry-run")

        case "node":
            return args == ["--version"] || args == ["-v"]

        default:
            return false
        }
    }

    private static func isSafeGitCommand(args: [String]) -> Bool {
        var idx = 0
        while idx < args.count {
            let a = args[idx]
            if a == "--no-optional-locks" || a == "--no-pager" {
                idx += 1
                continue
            }
            if a == "-C" || a == "-c" {
                return false
            }
            break
        }
        guard idx < args.count else { return false }
        let sub = args[idx]
        let rest = Array(args[(idx + 1)...])

        switch sub {
        case "status", "diff", "log", "show", "rev-parse", "ls-files", "blame", "--version":
            return !rest.contains(where: { $0 == "--ext-diff" || $0 == "--textconv" })
        case "branch":
            if rest.isEmpty { return true }
            let allowedFlags: Set<String> = ["-a", "--all", "-r", "--remotes", "-v", "-vv", "--list", "--show-current"]
            return rest.allSatisfy { allowedFlags.contains($0) }
        case "tag":
            if rest.isEmpty { return true }
            return rest.allSatisfy { $0 == "-l" || $0 == "--list" }
        case "remote":
            return rest.isEmpty || rest == ["-v"] || rest == ["--verbose"]
        default:
            return false
        }
    }

    private static func firstSubcommand(_ args: [String]) -> String? {
        args.first
    }

    private static func matchesPrefix(tokens: [String], prefix: String) -> Bool {
        let prefixTokens = prefix.split(separator: " ").map(String.init)
        guard !prefixTokens.isEmpty, tokens.count >= prefixTokens.count else { return false }
        for i in 0..<prefixTokens.count {
            if tokens[i] != prefixTokens[i] {
                return false
            }
        }
        return true
    }

    private static func suggestPrefix(for tokens: [String]) -> String? {
        guard let first = tokens.first else { return nil }
        let exe = URL(fileURLWithPath: first).lastPathComponent.lowercased()
        if alwaysUnsafeExecutables.contains(exe) {
            return nil
        }
        if tokens.count >= 2 && ["git", "swift", "npm", "pnpm", "yarn", "cargo", "go", "make"].contains(exe) {
            return "\(tokens[0]) \(tokens[1])"
        }
        return tokens[0]
    }

    // MARK: - POSIX Lexer & Shell Injection Guard

    private struct ScanResult {
        let tokens: [String]?
        let unsafeReason: String?
    }

    private static func scanShellSafety(_ command: String) -> ScanResult {
        var tokens: [String] = []
        var current = ""
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaped = false

        let chars = Array(command)
        var i = 0
        while i < chars.count {
            let ch = chars[i]

            if escaped {
                current.append(ch)
                escaped = false
                i += 1
                continue
            }

            if inSingleQuote {
                if ch == "'" {
                    inSingleQuote = false
                } else {
                    current.append(ch)
                }
                i += 1
                continue
            }

            if inDoubleQuote {
                if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDoubleQuote = false
                } else if ch == "`" {
                    return ScanResult(tokens: nil, unsafeReason: "Command substitution (`...`) requires approval.")
                } else if ch == "$" {
                    return ScanResult(tokens: nil, unsafeReason: "Shell variable or subshell expansion requires approval.")
                } else {
                    current.append(ch)
                }
                i += 1
                continue
            }

            switch ch {
            case "\\":
                escaped = true
            case "'":
                inSingleQuote = true
            case "\"":
                inDoubleQuote = true
            case " ", "\t":
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            case ";":
                return ScanResult(tokens: nil, unsafeReason: "Chained commands (;) require approval.")
            case "|":
                return ScanResult(tokens: nil, unsafeReason: "Piped or chained commands (|) require approval.")
            case "&":
                return ScanResult(tokens: nil, unsafeReason: "Background or chained commands (&) require approval.")
            case ">", "<":
                return ScanResult(tokens: nil, unsafeReason: "Shell redirection (\(ch)) requires approval.")
            case "`":
                return ScanResult(tokens: nil, unsafeReason: "Command substitution (`...`) requires approval.")
            case "$":
                return ScanResult(tokens: nil, unsafeReason: "Shell expansion ($) requires approval.")
            case "(", ")":
                return ScanResult(tokens: nil, unsafeReason: "Subshell grouping requires approval.")
            case "\n", "\r":
                return ScanResult(tokens: nil, unsafeReason: "Multi-line shell commands require approval.")
            default:
                current.append(ch)
            }
            i += 1
        }

        if escaped || inSingleQuote || inDoubleQuote {
            return ScanResult(tokens: nil, unsafeReason: "Unclosed quote or trailing escape requires approval.")
        }

        if !current.isEmpty {
            tokens.append(current)
        }
        return ScanResult(tokens: tokens, unsafeReason: nil)
    }
}
