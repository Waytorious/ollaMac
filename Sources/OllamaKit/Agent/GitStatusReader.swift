import Foundation

public enum GitFileChangeKind: String, Codable, Equatable, Sendable {
    case modified = "M"
    case added = "A"
    case deleted = "D"
    case renamed = "R"
    case untracked = "?"
    case conflict = "U"
}

public struct GitWorkspaceStatus: Equatable, Sendable {
    public let isRepository: Bool
    public let branch: String
    public let fileStatuses: [String: GitFileChangeKind]

    public static let notARepo = GitWorkspaceStatus(isRepository: false, branch: "", fileStatuses: [:])

    public var dirtyCount: Int {
        fileStatuses.count
    }

    public init(isRepository: Bool, branch: String, fileStatuses: [String: GitFileChangeKind]) {
        self.isRepository = isRepository
        self.branch = branch
        self.fileStatuses = fileStatuses
    }
}

/// Non-blocking Git workspace status and diff reader. Returns immediately when `.git` is absent.
public enum GitStatusReader {
    public static func readStatus(workspaceURL: URL, timeoutSeconds: TimeInterval = 3.0) async -> GitWorkspaceStatus {
        guard hasGitMarker(in: workspaceURL) else {
            return .notARepo
        }
        return await Task.detached(priority: .utility) {
            guard let output = runGit(
                arguments: ["--no-optional-locks", "status", "--porcelain=v1", "-b", "-uall"],
                in: workspaceURL,
                timeoutSeconds: timeoutSeconds
            ) else {
                return .notARepo
            }
            return parsePorcelainStatus(output)
        }.value
    }

    public static func diffAgainstHEAD(
        workspaceURL: URL,
        relativePath: String,
        timeoutSeconds: TimeInterval = 3.0
    ) async -> String? {
        guard hasGitMarker(in: workspaceURL) else {
            return nil
        }
        return await Task.detached(priority: .utility) {
            runGit(
                arguments: ["--no-optional-locks", "diff", "HEAD", "--", relativePath],
                in: workspaceURL,
                timeoutSeconds: timeoutSeconds
            )
        }.value
    }

    public static func parsePorcelainStatus(_ output: String) -> GitWorkspaceStatus {
        var branch = ""
        var statuses: [String: GitFileChangeKind] = [:]
        let lines = output.components(separatedBy: "\n")

        for rawLine in lines {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            guard !line.isEmpty else { continue }
            if line.hasPrefix("## ") {
                let header = String(line.dropFirst(3))
                if let dots = header.range(of: "...") {
                    branch = String(header[..<dots.lowerBound])
                } else if header.hasPrefix("HEAD (no branch)") {
                    branch = "HEAD"
                } else if let space = header.firstIndex(of: " ") {
                    branch = String(header[..<space])
                } else {
                    branch = header
                }
                continue
            }

            guard line.count >= 4 else { continue }
            let chars = Array(line)
            let x = chars[0]
            let y = chars[1]
            var pathPart = String(chars[3...])
            if let arrow = pathPart.range(of: " -> ") {
                pathPart = String(pathPart[arrow.upperBound...])
            }
            if pathPart.hasPrefix("\"") && pathPart.hasSuffix("\"") && pathPart.count >= 2 {
                pathPart = String(pathPart.dropFirst().dropLast())
            }
            guard !pathPart.isEmpty else { continue }

            let kind: GitFileChangeKind
            if x == "?" && y == "?" {
                kind = .untracked
            } else if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") {
                kind = .conflict
            } else if x == "R" || y == "R" {
                kind = .renamed
            } else if x == "D" || y == "D" {
                kind = .deleted
            } else if x == "A" || y == "A" {
                kind = .added
            } else {
                kind = .modified
            }
            statuses[pathPart] = kind
            if statuses.count >= 5000 {
                break
            }
        }

        return GitWorkspaceStatus(isRepository: true, branch: branch, fileStatuses: statuses)
    }

    private static func hasGitMarker(in workspaceURL: URL) -> Bool {
        let fm = FileManager.default
        var cursor = workspaceURL.standardizedFileURL
        while true {
            let marker = cursor.appendingPathComponent(".git").path
            if fm.fileExists(atPath: marker) {
                return true
            }
            let currentPath = cursor.path
            if currentPath == "/" || currentPath.isEmpty {
                break
            }
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            if parent.path == currentPath {
                break
            }
            cursor = parent
        }
        return false
    }

    private static func runGit(
        arguments: [String],
        in workspaceURL: URL,
        timeoutSeconds: TimeInterval
    ) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["git"] + arguments
        proc.currentDirectoryURL = workspaceURL
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        proc.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        do {
            try proc.run()
        } catch {
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            return nil
        }

        // Close parent write-ends immediately so readDataToEndOfFile always receives EOF.
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        let outDataBox = LockedDataBox()
        let group = DispatchGroup()
        let outHandle = stdoutPipe.fileHandleForReading
        let errHandle = stderrPipe.fileHandleForReading

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = outHandle.readDataToEndOfFile()
            outDataBox.set(data)
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            _ = errHandle.readDataToEndOfFile()
            group.leave()
        }

        let timedOutBox = LockedBoolBox()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + timeoutSeconds)
        timer.setEventHandler {
            if proc.isRunning {
                timedOutBox.set(true)
                proc.terminate()
            }
        }
        timer.resume()

        proc.waitUntilExit()
        timer.cancel()
        group.wait()

        if timedOutBox.get() || proc.terminationStatus != 0 {
            return nil
        }
        return String(data: outDataBox.get(), encoding: .utf8)
    }
}

private final class LockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}

private final class LockedBoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}
