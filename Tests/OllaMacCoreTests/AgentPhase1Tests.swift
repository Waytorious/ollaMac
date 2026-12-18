import Foundation
@testable import OllamaKit
import SQLite3
import Testing

struct AgentPhase1Tests {
    @Test func schemaV4MigrationAndWorkspacePersistence() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("legacy_v3.sqlite")
        // Create a legacy v3 database without v4 columns or file_checkpoints table.
        var rawDB: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &rawDB) == SQLITE_OK)
        let v3SQL = """
        CREATE TABLE conversations (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            model_name TEXT NOT NULL,
            pinned INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            last_preview TEXT NOT NULL DEFAULT ''
        );
        INSERT INTO conversations (id, title, model_name, pinned, created_at, updated_at, last_preview)
        VALUES ('old-1', 'Legacy Chat', 'model-a', 1, 100, 200, 'Hi');
        CREATE TABLE messages (
            id TEXT PRIMARY KEY,
            conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
            role TEXT NOT NULL,
            content TEXT NOT NULL DEFAULT '',
            thinking TEXT NOT NULL DEFAULT '',
            model_name TEXT NOT NULL DEFAULT '',
            reply_to_message_id TEXT NOT NULL DEFAULT '',
            reply_quote TEXT NOT NULL DEFAULT '',
            web_sources_json TEXT NOT NULL DEFAULT '',
            created_at INTEGER NOT NULL,
            sequence INTEGER NOT NULL
        );
        INSERT INTO messages (id, conversation_id, role, content, created_at, sequence)
        VALUES ('m-old', 'old-1', 'user', 'Hello v3', 100, 1);
        PRAGMA user_version = 3;
        """
        #expect(sqlite3_exec(rawDB, v3SQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(rawDB)

        let store = try ChatStore(path: dbURL.path)
        let migratedConvs = try store.listConversations()
        #expect(migratedConvs.count == 1)
        #expect(migratedConvs[0].id == "old-1")
        #expect(migratedConvs[0].mode == .chat)
        #expect(migratedConvs[0].workspacePath == "")
        #expect(migratedConvs[0].approvalMode == .safe)
        #expect(migratedConvs[0].pinned == true)

        // Create a Code conversation and persist tool state + checkpoints.
        let codeConv = ConversationRecord(
            id: "code-1",
            title: "Fix Build",
            modelName: "model-b",
            mode: .code,
            workspacePath: tempDir.path,
            approvalMode: .ask,
            createdAt: 300,
            updatedAt: 400
        )
        try store.upsertConversation(codeConv)
        try store.updateConversationWorkspace(id: "code-1", approvalMode: .auto, updatedAt: 500)

        let msg = MessageRecord(
            id: "m-code",
            conversationId: "code-1",
            role: "assistant",
            content: "Applied fix.",
            modelName: "model-b",
            toolCallsJSON: "[{\"name\":\"edit_file\"}]",
            toolName: "edit_file",
            toolEventsJSON: "[{\"kind\":\"edit\"}]",
            createdAt: 510,
            sequence: 1
        )
        try store.insertMessage(msg)
        try store.updateMessageToolState(id: "m-code", toolEventsJSON: "[{\"kind\":\"edit\",\"status\":\"ok\"}]")

        let loadedMsgs = try store.listMessages(conversationId: "code-1")
        #expect(loadedMsgs.count == 1)
        #expect(loadedMsgs[0].toolCallsJSON == "[{\"name\":\"edit_file\"}]")
        #expect(loadedMsgs[0].toolName == "edit_file")
        #expect(loadedMsgs[0].toolEventsJSON == "[{\"kind\":\"edit\",\"status\":\"ok\"}]")

        let updatedConvs = try store.listConversations()
        let loadedCode = try #require(updatedConvs.first(where: { $0.id == "code-1" }))
        #expect(loadedCode.mode == .code)
        #expect(loadedCode.workspacePath == tempDir.path)
        #expect(loadedCode.approvalMode == .auto)

        let cp = FileCheckpointRecord(
            id: "cp-1",
            conversationId: "code-1",
            messageId: "m-code",
            relPath: "src/main.swift",
            backupPath: "/tmp/fake.blob",
            existed: true,
            originalSize: 42,
            createdAt: 520
        )
        try store.insertCheckpoint(cp)
        #expect((try store.listCheckpoints(conversationId: "code-1")).count == 1)
        #expect((try store.listCheckpoints(conversationId: "code-1", messageId: "m-code")).count == 1)

        // Cascade delete removes checkpoints cleanly.
        try store.deleteConversation(id: "code-1")
        #expect((try store.listCheckpoints(conversationId: "code-1")).isEmpty)
    }

    @Test func workspaceJailPreventsEscapesAndDetectsBinary() throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }

        let root = base.appendingPathComponent("proj", isDirectory: true)
        let sibling = base.appendingPathComponent("proj2", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("src"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)

        let secretURL = sibling.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: secretURL)
        let validFile = root.appendingPathComponent("src/app.swift")
        try Data("print(\"hi\")\n".utf8).write(to: validFile)
        let binaryFile = root.appendingPathComponent("blob.bin")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02]).write(to: binaryFile)

        // Create escaping symlinks (both file and directory).
        let escapeFileLink = root.appendingPathComponent("escape.txt")
        try FileManager.default.createSymbolicLink(at: escapeFileLink, withDestinationURL: secretURL)
        let escapeDirLink = root.appendingPathComponent("escape_dir")
        try FileManager.default.createSymbolicLink(at: escapeDirLink, withDestinationURL: sibling)

        let jail = try WorkspaceJail(rootURL: root)

        let ok = try jail.resolveFileForRead("src/app.swift")
        #expect(ok.relativePath == "src/app.swift")
        #expect(ok.exists == true)

        let nestedNew = try jail.resolveFileForWrite("src/new/feature.swift")
        #expect(nestedNew.relativePath == "src/new/feature.swift")
        #expect(nestedNew.exists == false)

        let rootResolved = try jail.resolveDirectory(".")
        #expect(rootResolved.relativePath == ".")

        #expect(throws: WorkspaceJailError.self) { _ = try jail.resolve("../proj2/secret.txt") }
        #expect(throws: WorkspaceJailError.self) { _ = try jail.resolve("src/../../proj2/secret.txt") }
        #expect(throws: WorkspaceJailError.self) { _ = try jail.resolve(secretURL.path) }
        #expect(throws: WorkspaceJailError.self) { _ = try jail.resolve("/etc/passwd") }
        #expect(throws: WorkspaceJailError.self) { _ = try jail.resolve("escape.txt") }
        #expect(throws: WorkspaceJailError.self) { _ = try jail.resolve("escape_dir/new_pwn.txt") }
        #expect(throws: WorkspaceJailError.self) { _ = try jail.resolve("src/app.swift\0.txt") }

        #expect(WorkspaceJail.isBinaryFile(at: binaryFile) == true)
        #expect(WorkspaceJail.isBinaryFile(at: validFile) == false)
    }

    @Test func diffEngineAccuracyAndLargeFallback() {
        let same = DiffEngine.diff(relativePath: "a.txt", oldText: "one\ntwo\n", newText: "one\ntwo\n")
        #expect(same.hasChanges == false)

        let oldText = (1...10).map { "line \($0)" }.joined(separator: "\n") + "\n"
        var newLines = (1...10).map { "line \($0)" }
        newLines[4] = "line 5 modified"
        let newText = newLines.joined(separator: "\n") + "\n"

        let diff = DiffEngine.diff(relativePath: "sample.txt", oldText: oldText, newText: newText, contextLines: 2)
        #expect(diff.additions == 1)
        #expect(diff.deletions == 1)
        #expect(diff.unifiedText.contains("--- a/sample.txt"))
        #expect(diff.unifiedText.contains("+++ b/sample.txt"))
        #expect(diff.unifiedText.contains("-line 5"))
        #expect(diff.unifiedText.contains("+line 5 modified"))

        let created = DiffEngine.diff(relativePath: "new.txt", oldText: "", newText: "hello\nworld\n", isNewFile: true)
        #expect(created.additions == 2)
        #expect(created.deletions == 0)
        #expect(created.unifiedText.contains("--- /dev/null"))

        // Exceed DP budget with 600 completely replaced lines and ensure bounded truncation.
        let bigOld = (0..<600).map { "old_\($0)" }.joined(separator: "\n")
        let bigNew = (0..<600).map { "new_\($0)" }.joined(separator: "\n")
        let bigDiff = DiffEngine.diff(relativePath: "big.txt", oldText: bigOld, newText: bigNew, maxOutputLines: 120)
        #expect(bigDiff.additions == 600)
        #expect(bigDiff.deletions == 600)
        #expect(bigDiff.isTruncated == true)
    }

    @Test func checkpointStorePreservesOriginalAndRevertsTurn() throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }

        let root = base.appendingPathComponent("ws", isDirectory: true)
        let cpDir = base.appendingPathComponent("checkpoints", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let existingURL = root.appendingPathComponent("hello.txt")
        try Data("original content".utf8).write(to: existingURL)
        let newURL = root.appendingPathComponent("created.txt")

        let store = try ChatStore(path: ":memory:")
        try store.upsertConversation(ConversationRecord(id: "c1", title: "Code", modelName: "m", mode: .code, workspacePath: root.path))
        let jail = try WorkspaceJail(rootURL: root)
        let cpStore = CheckpointStore(store: store, storageDirectory: cpDir)

        let resolvedExisting = try jail.resolveFileForWrite("hello.txt")
        let cp1 = try cpStore.recordPreEdit(conversationId: "c1", messageId: "m1", resolved: resolvedExisting)
        try Data("edit 1".utf8).write(to: existingURL)

        // Second edit in same turn must keep original pre-turn backup.
        let cp2 = try cpStore.recordPreEdit(conversationId: "c1", messageId: "m1", resolved: resolvedExisting)
        #expect(cp1.id == cp2.id)
        try Data("edit 2".utf8).write(to: existingURL)

        let resolvedNew = try jail.resolveFileForWrite("created.txt")
        _ = try cpStore.recordPreEdit(conversationId: "c1", messageId: "m1", resolved: resolvedNew)
        try Data("brand new".utf8).write(to: newURL)

        // Tampered checkpoint escaping root must be rejected.
        let tampered = FileCheckpointRecord(
            id: "bad-cp",
            conversationId: "c1",
            messageId: "m1",
            relPath: "../evil.txt",
            backupPath: cp1.backupPath,
            existed: true
        )
        #expect(throws: WorkspaceJailError.self) {
            try cpStore.revert(checkpoint: tampered, jail: jail)
        }

        let reverted = try cpStore.revertTurn(conversationId: "c1", messageId: "m1", jail: jail)
        #expect(Set(reverted) == Set(["hello.txt", "created.txt"]))
        #expect((try String(contentsOf: existingURL, encoding: .utf8)) == "original content")
        #expect(!FileManager.default.fileExists(atPath: newURL.path))
        #expect((try store.listCheckpoints(conversationId: "c1")).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: cp1.backupPath))
    }

    @Test func commandPolicyEnforcesModesAndBlocksInjection() {
        // Ask mode prompts for safe commands too unless approved.
        if case .allow = CommandPolicy.evaluate(command: "ls -la", mode: .ask) {
            Issue.record("Ask mode must not auto-allow unapproved commands")
        }
        if case .requireApproval = CommandPolicy.evaluate(
            command: "swift test",
            mode: .ask,
            sessionAllowedPrefixes: ["swift test"]
        ) {
            Issue.record("Session-approved prefix should allow command")
        }

        // Full Auto allows even destructive commands.
        if case .requireApproval = CommandPolicy.evaluate(command: "rm -rf build", mode: .auto) {
            Issue.record("Full Auto mode should allow command")
        }

        // Safe mode allows clean read-only / build / test commands.
        let allowed = [
            "pwd",
            "ls -la",
            "git status",
            "git --no-optional-locks diff",
            "swift build",
            "swift test",
            "cargo check",
            "go test ./...",
            "pytest",
            "npm test",
            "npm run build",
            "grep 'foo|bar' file.txt"
        ]
        for cmd in allowed {
            if case .requireApproval(let reason, _) = CommandPolicy.evaluate(command: cmd, mode: .safe) {
                Issue.record("Expected Safe mode to allow '\(cmd)', got prompt: \(reason)")
            }
        }

        // Safe mode must prompt on chaining, substitution, redirection, and destructive commands.
        let blocked = [
            "ls && rm -rf /",
            "pwd; whoami",
            "ls | head -n 5",
            "echo $(id)",
            "echo `whoami`",
            "echo \"$HOME\"",
            "cat a > b",
            "rm foo.txt",
            "sudo ls",
            "find . -delete",
            "find . -exec rm {} ;",
            "rg --pre sh foo",
            "fd -x rm",
            "git reset --hard",
            "git push --force",
            "git -c core.pager=sh log",
            "git branch -D main",
            "make clean",
            "eslint --fix .",
            "curl https://example.com",
            "python3 -c \"print(1)\"",
            "ls\nwhoami"
        ]
        for cmd in blocked {
            if case .allow(let reason) = CommandPolicy.evaluate(command: cmd, mode: .safe) {
                Issue.record("Expected Safe mode to block '\(cmd)', got allow: \(reason)")
            }
        }
    }

    @Test func gitStatusReaderParsesAndHandlesNonRepo() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let nonRepo = await GitStatusReader.readStatus(workspaceURL: tempDir)
        #expect(nonRepo.isRepository == false)

        let parsed = GitStatusReader.parsePorcelainStatus("""
        ## main...origin/main
         M Sources/App.swift
        A  Sources/New.swift
        ?? README.md
        R  old.txt -> new.txt
        UU conflict.swift
        """)
        #expect(parsed.isRepository == true)
        #expect(parsed.branch == "main")
        #expect(parsed.fileStatuses["Sources/App.swift"] == .modified)
        #expect(parsed.fileStatuses["Sources/New.swift"] == .added)
        #expect(parsed.fileStatuses["README.md"] == .untracked)
        #expect(parsed.fileStatuses["new.txt"] == .renamed)
        #expect(parsed.fileStatuses["conflict.swift"] == .conflict)

        // Real git repository smoke check.
        let initProc = Process()
        initProc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        initProc.arguments = ["git", "init", "-q"]
        initProc.currentDirectoryURL = tempDir
        try initProc.run()
        initProc.waitUntilExit()
        if initProc.terminationStatus == 0 {
            try Data("hello\n".utf8).write(to: tempDir.appendingPathComponent("note.txt"))
            let live = await GitStatusReader.readStatus(workspaceURL: tempDir)
            #expect(live.isRepository == true)
            #expect(live.fileStatuses["note.txt"] == .untracked)
        }
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ollamac_agent_p1_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
