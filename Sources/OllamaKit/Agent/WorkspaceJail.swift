import Foundation

public enum WorkspaceJailError: LocalizedError, Equatable, Sendable {
    case invalidWorkspaceRoot(String)
    case invalidPath(String)
    case escapesWorkspace(String)
    case fileNotFound(String)
    case isDirectory(String)
    case notADirectory(String)

    public var errorDescription: String? {
        switch self {
        case .invalidWorkspaceRoot(let path):
            return "Invalid workspace directory: \(path)"
        case .invalidPath(let path):
            return "Invalid path: \(path)"
        case .escapesWorkspace(let path):
            return "Path escapes the workspace folder: \(path)"
        case .fileNotFound(let path):
            return "File not found: \(path)"
        case .isDirectory(let path):
            return "Path is a directory: \(path)"
        case .notADirectory(let path):
            return "Path is not a directory: \(path)"
        }
    }
}

public struct ResolvedWorkspacePath: Equatable, Sendable {
    public let url: URL
    public let relativePath: String
    public let exists: Bool
    public let isDirectory: Bool

    public init(url: URL, relativePath: String, exists: Bool, isDirectory: Bool) {
        self.url = url
        self.relativePath = relativePath
        self.exists = exists
        self.isDirectory = isDirectory
    }
}

/// Canonical filesystem boundary enforcer preventing `..`, symlink, and prefix-collision escapes.
public struct WorkspaceJail: Sendable {
    public let rootURL: URL
    public let rootPath: String

    public init(rootURL: URL) throws {
        let fm = FileManager.default
        let standardized = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: standardized.path, isDirectory: &isDir), isDir.boolValue else {
            throw WorkspaceJailError.invalidWorkspaceRoot(rootURL.path)
        }
        self.rootURL = standardized
        self.rootPath = Self.normalizePath(standardized.path)
    }

    public init(rootPath: String) throws {
        guard !rootPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WorkspaceJailError.invalidWorkspaceRoot(rootPath)
        }
        try self.init(rootURL: URL(fileURLWithPath: rootPath))
    }

    public func resolve(
        _ rawPath: String,
        mustExist: Bool = false,
        allowRoot: Bool = false
    ) throws -> ResolvedWorkspacePath {
        if rawPath.contains("\0") {
            throw WorkspaceJailError.invalidPath(rawPath)
        }

        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if allowRoot {
                return ResolvedWorkspacePath(url: rootURL, relativePath: ".", exists: true, isDirectory: true)
            }
            throw WorkspaceJailError.invalidPath(rawPath)
        }

        let candidateURL: URL
        if trimmed.hasPrefix("/") {
            candidateURL = URL(fileURLWithPath: trimmed)
        } else if trimmed == "." {
            candidateURL = rootURL
        } else {
            candidateURL = rootURL.appendingPathComponent(trimmed)
        }

        let canonicalURL = try Self.canonicalizePossiblyMissing(url: candidateURL)
        let canonicalPath = Self.normalizePath(canonicalURL.path)

        guard Self.isWithinRoot(canonicalPath: canonicalPath, rootPath: rootPath) else {
            throw WorkspaceJailError.escapesWorkspace(rawPath)
        }

        if canonicalPath == rootPath && !allowRoot {
            throw WorkspaceJailError.invalidPath(rawPath)
        }

        let relPath = Self.makeRelativePath(canonicalPath: canonicalPath, rootPath: rootPath)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: canonicalPath, isDirectory: &isDir)

        if mustExist && !exists {
            throw WorkspaceJailError.fileNotFound(relPath)
        }

        return ResolvedWorkspacePath(
            url: canonicalURL,
            relativePath: relPath,
            exists: exists,
            isDirectory: exists && isDir.boolValue
        )
    }

    public func resolveFileForRead(_ rawPath: String) throws -> ResolvedWorkspacePath {
        let resolved = try resolve(rawPath, mustExist: true, allowRoot: false)
        if resolved.isDirectory {
            throw WorkspaceJailError.isDirectory(resolved.relativePath)
        }
        return resolved
    }

    public func resolveFileForWrite(_ rawPath: String) throws -> ResolvedWorkspacePath {
        let resolved = try resolve(rawPath, mustExist: false, allowRoot: false)
        if resolved.exists && resolved.isDirectory {
            throw WorkspaceJailError.isDirectory(resolved.relativePath)
        }
        return resolved
    }

    public func resolveDirectory(_ rawPath: String) throws -> ResolvedWorkspacePath {
        let resolved = try resolve(rawPath.isEmpty ? "." : rawPath, mustExist: true, allowRoot: true)
        if !resolved.isDirectory {
            throw WorkspaceJailError.notADirectory(resolved.relativePath)
        }
        return resolved
    }

    /// Returns true if the file appears to contain binary content rather than UTF-8 text.
    public static func isBinaryFile(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }

        let sample: Data
        if #available(macOS 10.15.4, *) {
            sample = (try? handle.read(upToCount: 8192)) ?? Data()
        } else {
            sample = handle.readData(ofLength: 8192)
        }
        guard !sample.isEmpty else { return false }

        var controlCount = 0
        for byte in sample {
            if byte == 0x00 {
                return true
            }
            if byte < 0x09 || (byte > 0x0D && byte < 0x20) {
                controlCount += 1
            }
        }
        return Double(controlCount) / Double(sample.count) > 0.30
    }

    /// Resolves symlinks along the deepest existing ancestor even when leaf components do not exist yet.
    private static func canonicalizePossiblyMissing(url: URL) throws -> URL {
        let fm = FileManager.default
        let standardized = url.standardizedFileURL

        if fm.fileExists(atPath: standardized.path) || Self.symlinkExists(atPath: standardized.path) {
            return standardized.resolvingSymlinksInPath()
        }

        var cursor = standardized
        var missingTail: [String] = []
        while true {
            if cursor.path == "/" || cursor.path.isEmpty {
                break
            }
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            if parent.path == cursor.path {
                break
            }
            let leaf = cursor.lastPathComponent
            if leaf == ".." || leaf == "." {
                throw WorkspaceJailError.invalidPath(url.path)
            }
            missingTail.append(leaf)
            cursor = parent
            if fm.fileExists(atPath: cursor.path) || Self.symlinkExists(atPath: cursor.path) {
                break
            }
        }

        var resolved = cursor.resolvingSymlinksInPath()
        for component in missingTail.reversed() {
            resolved.appendPathComponent(component, isDirectory: false)
        }
        return resolved.standardizedFileURL
    }

    private static func symlinkExists(atPath path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func isWithinRoot(canonicalPath: String, rootPath: String) -> Bool {
        if canonicalPath == rootPath {
            return true
        }
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        return canonicalPath.hasPrefix(prefix)
    }

    private static func makeRelativePath(canonicalPath: String, rootPath: String) -> String {
        if canonicalPath == rootPath {
            return "."
        }
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        if canonicalPath.hasPrefix(prefix) {
            return String(canonicalPath.dropFirst(prefix.count))
        }
        return canonicalPath
    }

    private static func normalizePath(_ path: String) -> String {
        guard path.count > 1, path.hasSuffix("/") else { return path }
        var trimmed = path
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }
}
