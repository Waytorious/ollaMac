import Foundation

public enum CheckpointError: LocalizedError, Sendable {
    case backupMissing(String)
    case restoreFailed(String)

    public var errorDescription: String? {
        switch self {
        case .backupMissing(let relPath):
            return "Checkpoint backup missing for \(relPath)"
        case .restoreFailed(let detail):
            return "Failed to revert file: \(detail)"
        }
    }
}

/// Persists pre-edit file snapshots per `(conversation, message, relativePath)` so any file edit
/// or full agent turn can be reverted in one click, even outside Git repositories.
public final class CheckpointStore: @unchecked Sendable {
    public let store: ChatStore
    public let storageDirectory: URL
    private let fm = FileManager.default
    private let lock = NSLock()

    public init(store: ChatStore, storageDirectory: URL? = nil) {
        self.store = store
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.storageDirectory = appSupport
                .appendingPathComponent("OllaMac", isDirectory: true)
                .appendingPathComponent("checkpoints", isDirectory: true)
        }
    }

    public static func defaultStorageDirectory(appName: String = "OllaMac") -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return appSupport
            .appendingPathComponent(appName, isDirectory: true)
            .appendingPathComponent("checkpoints", isDirectory: true)
    }

    /// Captures the pre-edit state of `resolved` for this turn.
    /// If a checkpoint already exists for `(conversationId, messageId, relPath)`, the original
    /// pre-turn snapshot is preserved unchanged.
    @discardableResult
    public func recordPreEdit(
        conversationId: String,
        messageId: String,
        resolved: ResolvedWorkspacePath
    ) throws -> FileCheckpointRecord {
        lock.lock()
        defer { lock.unlock() }

        let existingForMsg = try store.listCheckpoints(conversationId: conversationId, messageId: messageId)
        if let existing = existingForMsg.first(where: { $0.relPath == resolved.relativePath }) {
            return existing
        }

        let convDir = storageDirectory.appendingPathComponent(Self.safeDirectoryName(conversationId), isDirectory: true)
        var backupPath = ""
        var existed = false
        var originalSize: Int64 = 0

        if resolved.exists && !resolved.isDirectory {
            try fm.createDirectory(at: convDir, withIntermediateDirectories: true)
            let data = try Data(contentsOf: resolved.url)
            existed = true
            originalSize = Int64(data.count)
            let blobURL = convDir.appendingPathComponent("\(UUID().uuidString).blob", isDirectory: false)
            try data.write(to: blobURL, options: [.atomic])
            backupPath = blobURL.path
        }

        let record = FileCheckpointRecord(
            conversationId: conversationId,
            messageId: messageId,
            relPath: resolved.relativePath,
            backupPath: backupPath,
            existed: existed,
            originalSize: originalSize
        )
        try store.insertCheckpoint(record)
        return record
    }

    /// Reverts a single checkpointed file cleanly within `jail`, then removes the checkpoint entry & blob.
    public func revert(checkpoint: FileCheckpointRecord, jail: WorkspaceJail) throws {
        lock.lock()
        defer { lock.unlock() }

        let resolved = try jail.resolve(checkpoint.relPath, mustExist: false, allowRoot: false)
        if checkpoint.existed {
            guard !checkpoint.backupPath.isEmpty, fm.fileExists(atPath: checkpoint.backupPath) else {
                throw CheckpointError.backupMissing(checkpoint.relPath)
            }
            let backupData = try Data(contentsOf: URL(fileURLWithPath: checkpoint.backupPath))
            let parentDir = resolved.url.deletingLastPathComponent()
            if !fm.fileExists(atPath: parentDir.path) {
                try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            }
            try backupData.write(to: resolved.url, options: [.atomic])
            try? fm.removeItem(atPath: checkpoint.backupPath)
        } else {
            if fm.fileExists(atPath: resolved.url.path) {
                try fm.removeItem(at: resolved.url)
            }
        }

        try store.deleteCheckpoint(id: checkpoint.id)
    }

    /// Reverts every file modified during a specific agent message turn.
    @discardableResult
    public func revertTurn(
        conversationId: String,
        messageId: String,
        jail: WorkspaceJail
    ) throws -> [String] {
        let checkpoints = try store.listCheckpoints(conversationId: conversationId, messageId: messageId)
        var reverted: [String] = []
        for cp in checkpoints {
            try revert(checkpoint: cp, jail: jail)
            reverted.append(cp.relPath)
        }
        return reverted
    }

    /// Removes all saved backup blobs on disk for a conversation (call when deleting a conversation).
    public func cleanupConversation(conversationId: String) {
        lock.lock()
        defer { lock.unlock() }
        let convDir = storageDirectory.appendingPathComponent(Self.safeDirectoryName(conversationId), isDirectory: true)
        if fm.fileExists(atPath: convDir.path) {
            try? fm.removeItem(at: convDir)
        }
    }

    /// Reads the original pre-edit UTF-8 text stored in a checkpoint (returns `nil` for new or binary files).
    public func originalText(for checkpoint: FileCheckpointRecord) -> String? {
        guard checkpoint.existed, !checkpoint.backupPath.isEmpty else {
            return ""
        }
        let url = URL(fileURLWithPath: checkpoint.backupPath)
        guard fm.fileExists(atPath: url.path), !WorkspaceJail.isBinaryFile(at: url),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func safeDirectoryName(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return String(id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }
}
