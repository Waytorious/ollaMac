import Foundation

public struct DiffLine: Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case context
        case added
        case removed
        case hunkHeader
    }

    public let id: Int
    public let kind: Kind
    public let oldLineNumber: Int?
    public let newLineNumber: Int?
    public let text: String

    public init(id: Int, kind: Kind, oldLineNumber: Int?, newLineNumber: Int?, text: String) {
        self.id = id
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.text = text
    }
}

public struct FileDiff: Equatable, Sendable {
    public let relativePath: String
    public let lines: [DiffLine]
    public let additions: Int
    public let deletions: Int
    public let isNewFile: Bool
    public let isDeletedFile: Bool
    public let isTruncated: Bool
    public let unifiedText: String

    public init(
        relativePath: String,
        lines: [DiffLine],
        additions: Int,
        deletions: Int,
        isNewFile: Bool,
        isDeletedFile: Bool,
        isTruncated: Bool,
        unifiedText: String
    ) {
        self.relativePath = relativePath
        self.lines = lines
        self.additions = additions
        self.deletions = deletions
        self.isNewFile = isNewFile
        self.isDeletedFile = isDeletedFile
        self.isTruncated = isTruncated
        self.unifiedText = unifiedText
    }

    public var hasChanges: Bool {
        additions > 0 || deletions > 0
    }
}

/// Pure Swift line diff generator (zero external subprocess dependencies) with prefix/suffix trimming
/// and bounded DP memory for large edits.
public enum DiffEngine {
    private static let maxDPProduct = 250_000

    public static func diff(
        relativePath: String,
        oldText: String,
        newText: String,
        isNewFile: Bool = false,
        isDeletedFile: Bool = false,
        contextLines: Int = 3,
        maxOutputLines: Int = 600
    ) -> FileDiff {
        if oldText == newText {
            return FileDiff(
                relativePath: relativePath,
                lines: [],
                additions: 0,
                deletions: 0,
                isNewFile: isNewFile,
                isDeletedFile: isDeletedFile,
                isTruncated: false,
                unifiedText: ""
            )
        }

        let oldLines = splitLines(oldText)
        let newLines = splitLines(newText)

        var prefix = 0
        let minLen = min(oldLines.count, newLines.count)
        while prefix < minLen && oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }

        var oldEnd = oldLines.count
        var newEnd = newLines.count
        while oldEnd > prefix && newEnd > prefix && oldLines[oldEnd - 1] == newLines[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }

        let midOld = Array(oldLines[prefix..<oldEnd])
        let midNew = Array(newLines[prefix..<newEnd])

        enum RawOp: Equatable {
            case equal(oldIdx: Int, newIdx: Int, text: String)
            case remove(oldIdx: Int, text: String)
            case add(newIdx: Int, text: String)
        }

        var ops: [RawOp] = []
        ops.reserveCapacity(oldLines.count + midNew.count)

        for i in 0..<prefix {
            ops.append(.equal(oldIdx: i, newIdx: i, text: oldLines[i]))
        }

        if midOld.count * midNew.count <= maxDPProduct {
            let m = midOld.count
            let n = midNew.count
            var dp = Array(repeating: Int32(0), count: (m + 1) * (n + 1))
            let stride = n + 1

            if m > 0 && n > 0 {
                for i in (0..<m).reversed() {
                    let rowBase = i * stride
                    let nextBase = (i + 1) * stride
                    for j in (0..<n).reversed() {
                        if midOld[i] == midNew[j] {
                            dp[rowBase + j] = dp[nextBase + j + 1] + 1
                        } else {
                            let down = dp[nextBase + j]
                            let right = dp[rowBase + j + 1]
                            dp[rowBase + j] = down >= right ? down : right
                        }
                    }
                }
            }

            var i = 0
            var j = 0
            while i < m || j < n {
                if i < m && j < n && midOld[i] == midNew[j] {
                    ops.append(.equal(oldIdx: prefix + i, newIdx: prefix + j, text: midOld[i]))
                    i += 1
                    j += 1
                } else if i < m && (j == n || dp[(i + 1) * stride + j] >= dp[i * stride + j + 1]) {
                    ops.append(.remove(oldIdx: prefix + i, text: midOld[i]))
                    i += 1
                } else {
                    ops.append(.add(newIdx: prefix + j, text: midNew[j]))
                    j += 1
                }
            }
        } else {
            // Bounded fallback for gigantic completely rewritten files.
            for (offset, text) in midOld.enumerated() {
                ops.append(.remove(oldIdx: prefix + offset, text: text))
            }
            for (offset, text) in midNew.enumerated() {
                ops.append(.add(newIdx: prefix + offset, text: text))
            }
        }

        let suffixCount = oldLines.count - oldEnd
        for k in 0..<suffixCount {
            ops.append(.equal(oldIdx: oldEnd + k, newIdx: newEnd + k, text: oldLines[oldEnd + k]))
        }

        var additions = 0
        var deletions = 0
        var changeIndices: [Int] = []
        for (idx, op) in ops.enumerated() {
            switch op {
            case .equal:
                break
            case .remove:
                deletions += 1
                changeIndices.append(idx)
            case .add:
                additions += 1
                changeIndices.append(idx)
            }
        }

        guard !changeIndices.isEmpty else {
            return FileDiff(
                relativePath: relativePath,
                lines: [],
                additions: 0,
                deletions: 0,
                isNewFile: isNewFile,
                isDeletedFile: isDeletedFile,
                isTruncated: false,
                unifiedText: ""
            )
        }

        // Merge nearby changes into unified diff hunks.
        var hunks: [(start: Int, end: Int)] = []
        let ctx = max(0, contextLines)
        for ci in changeIndices {
            let hunkStart = max(0, ci - ctx)
            let hunkEnd = min(ops.count - 1, ci + ctx)
            if let last = hunks.last, hunkStart <= last.end + 1 {
                hunks[hunks.count - 1].end = max(last.end, hunkEnd)
            } else {
                hunks.append((start: hunkStart, end: hunkEnd))
            }
        }

        var outputLines: [DiffLine] = []
        var textLines: [String] = [
            "--- \(isNewFile ? "/dev/null" : "a/\(relativePath)")",
            "+++ \(isDeletedFile ? "/dev/null" : "b/\(relativePath)")"
        ]
        var nextId = 0
        var truncated = false

        outer: for hunk in hunks {
            var oldStart = 0
            var oldCount = 0
            var newStart = 0
            var newCount = 0
            var gotOldStart = false
            var gotNewStart = false

            for idx in hunk.start...hunk.end {
                switch ops[idx] {
                case .equal(let oi, let ni, _):
                    if !gotOldStart { oldStart = oi + 1; gotOldStart = true }
                    if !gotNewStart { newStart = ni + 1; gotNewStart = true }
                    oldCount += 1
                    newCount += 1
                case .remove(let oi, _):
                    if !gotOldStart { oldStart = oi + 1; gotOldStart = true }
                    oldCount += 1
                case .add(let ni, _):
                    if !gotNewStart { newStart = ni + 1; gotNewStart = true }
                    newCount += 1
                }
            }
            if !gotOldStart { oldStart = isNewFile ? 0 : 1 }
            if !gotNewStart { newStart = isDeletedFile ? 0 : 1 }

            let header = "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@"
            outputLines.append(DiffLine(id: nextId, kind: .hunkHeader, oldLineNumber: nil, newLineNumber: nil, text: header))
            textLines.append(header)
            nextId += 1

            for idx in hunk.start...hunk.end {
                if outputLines.count >= maxOutputLines {
                    truncated = true
                    textLines.append("... (diff truncated)")
                    break outer
                }
                switch ops[idx] {
                case .equal(let oi, let ni, let text):
                    outputLines.append(DiffLine(id: nextId, kind: .context, oldLineNumber: oi + 1, newLineNumber: ni + 1, text: text))
                    textLines.append(" " + text)
                case .remove(let oi, let text):
                    outputLines.append(DiffLine(id: nextId, kind: .removed, oldLineNumber: oi + 1, newLineNumber: nil, text: text))
                    textLines.append("-" + text)
                case .add(let ni, let text):
                    outputLines.append(DiffLine(id: nextId, kind: .added, oldLineNumber: nil, newLineNumber: ni + 1, text: text))
                    textLines.append("+" + text)
                }
                nextId += 1
            }
        }

        return FileDiff(
            relativePath: relativePath,
            lines: outputLines,
            additions: additions,
            deletions: deletions,
            isNewFile: isNewFile,
            isDeletedFile: isDeletedFile,
            isTruncated: truncated,
            unifiedText: textLines.joined(separator: "\n")
        )
    }

    private static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" && text.hasSuffix("\n") {
            lines.removeLast()
        }
        return lines
    }
}
