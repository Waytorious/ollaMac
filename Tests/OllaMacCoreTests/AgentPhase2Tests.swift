import COllamaProc
import Darwin
import Foundation
@testable import OllamaKit
import Testing

struct AgentPhase2Tests {
    @Test func commandRunnerKillsEntireChildTreeOnTimeoutAndCancel() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pidFile = tempDir.appendingPathComponent("grandchild.pid")
        let cmd = "sleep 30 & echo $! > \"\(pidFile.path)\"; wait"
        let result = try await CommandRunner.run(
            command: cmd,
            shellPath: "/bin/sh",
            cwd: tempDir.path,
            timeoutSeconds: 1
        )
        #expect(result.timedOut == true)
        #expect(result.succeeded == false)

        if let rawPID = try? String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let grandchildPID = Int32(rawPID) {
            usleep(150_000)
            #expect(ollamac_proc_pid_is_alive(grandchildPID) == 0)
        } else {
            Issue.record("Expected grandchild pid file to be written")
        }

        // Also verify Swift Task cancellation kills the entire process group cleanly.
        let pidFile2 = tempDir.appendingPathComponent("grandchild2.pid")
        let cmd2 = "sleep 30 & echo $! > \"\(pidFile2.path)\"; wait"
        let task = Task {
            try await CommandRunner.run(
                command: cmd2,
                shellPath: "/bin/sh",
                cwd: tempDir.path,
                timeoutSeconds: 30
            )
        }
        for _ in 0..<25 {
            if FileManager.default.fileExists(atPath: pidFile2.path) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        task.cancel()
        let cancelResult = try await task.value
        #expect(cancelResult.cancelled == true)
        if let rawPID2 = try? String(contentsOf: pidFile2, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let g2 = Int32(rawPID2) {
            usleep(150_000)
            #expect(ollamac_proc_pid_is_alive(g2) == 0)
        } else {
            Issue.record("Expected grandchild2 pid file to be written")
        }
    }

    @Test func commandRunnerTruncatesHeadAndTailAndStripsANSI() {
        let colored = "\u{1B}[32mPASS\u{1B}[0m \u{1B}]0;title\u{07}done"
        #expect(CommandRunner.stripANSI(colored) == "PASS done")

        let big = String(repeating: "A", count: 3000) + String(repeating: "Z", count: 3000)
        let (truncated, didTruncate) = CommandRunner.headAndTailTruncate(big, maxBytes: 1200)
        #expect(didTruncate == true)
        #expect(truncated.hasPrefix("AAA"))
        #expect(truncated.hasSuffix("ZZZ"))
        #expect(truncated.contains("bytes omitted"))
    }

    @Test func ptySessionInteractiveRoundTripAndANSIParsing() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pty = PTYSession(shellPath: "/bin/sh", cwd: tempDir.path)
        try pty.start(rows: 30, cols: 100)
        pty.resize(rows: 36, cols: 110)
        pty.sendInput("echo OLLAMAC_PTY_READY\n")

        var found = false
        for _ in 0..<40 {
            if pty.snapshot().contains("OLLAMAC_PTY_READY") {
                found = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        pty.stop(graceMs: 300)
        #expect(found == true)
        #expect(pty.isRunning == false)

        let lines = ANSITextParser.parseLines("\u{1B}[1;31mError\u{1B}[0m: bad\r\nprogress 10%\rprogress 100%")
        #expect(lines.count == 2)
        #expect(lines[0].plainText == "Error: bad")
        #expect(lines[0].spans.first?.isBold == true)
        #expect(lines[0].spans.first?.foregroundCode == 31)
        #expect(lines[1].plainText == "progress 100%")
    }

    @Test func workspaceToolsCRUDAtomicEditAndApprovals() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let ws = base.appendingPathComponent("ws", isDirectory: true)
        let cpDir = base.appendingPathComponent("cps", isDirectory: true)
        try FileManager.default.createDirectory(at: ws.appendingPathComponent("node_modules/pkg"), withIntermediateDirectories: true)
        try Data("*.log\n".utf8).write(to: ws.appendingPathComponent(".gitignore"))
        try Data("ignored".utf8).write(to: ws.appendingPathComponent("debug.log"))
        try Data("pkg".utf8).write(to: ws.appendingPathComponent("node_modules/pkg/index.js"))

        let store = try ChatStore(path: ":memory:")
        try store.upsertConversation(ConversationRecord(id: "c-ws", title: "WS", modelName: "m", mode: .code, workspacePath: ws.path))
        let jail = try WorkspaceJail(rootURL: ws)
        let cpStore = CheckpointStore(store: store, storageDirectory: cpDir)

        let allowBox = LockedStringSets()
        let eventLog = LockedEventBox()
        let denyCtx = WorkspaceToolContext(
            conversationId: "c-ws",
            messageId: "m-1",
            jail: jail,
            checkpointStore: cpStore,
            approvalMode: .ask,
            agentSettings: OllamaAgentSettings(defaultShell: "/bin/sh"),
            onRequestApproval: { _ in .deny },
            onSessionAllowExact: { cmd in allowBox.addExact(cmd) },
            onSessionAllowPrefix: { p in allowBox.addPrefix(p) },
            onReadSessionAllows: { allowBox.read() },
            onEventUpdate: { ev in eventLog.upsert(ev) }
        )

        // Write a new file and verify list_files skips node_modules and *.log.
        let writeOut = await WorkspaceTools.execute(
            call: OllamaToolCall(name: "write_file", argumentsJSON: "{\"path\":\"src/app.swift\",\"content\":\"let a = 1\\nlet b = 2\\n\"}"),
            context: denyCtx
        )
        #expect(writeOut.failed == false)
        #expect(writeOut.event.additions == 2)

        let listOut = await WorkspaceTools.execute(
            call: OllamaToolCall(name: "list_files", argumentsJSON: "{}"),
            context: denyCtx
        )
        #expect(listOut.toolOutput.contains("src/app.swift"))
        #expect(!listOut.toolOutput.contains("node_modules"))
        #expect(!listOut.toolOutput.contains("debug.log"))

        let searchOut = await WorkspaceTools.execute(
            call: OllamaToolCall(name: "search_text", argumentsJSON: "{\"query\":\"let b\"}"),
            context: denyCtx
        )
        #expect(searchOut.toolOutput.contains("src/app.swift:2:"))

        // Atomic edit rejects missing second target without mutating the file.
        let badEdit = await WorkspaceTools.execute(
            call: OllamaToolCall(
                name: "edit_file",
                argumentsJSON: "{\"path\":\"src/app.swift\",\"edits\":[{\"target\":\"let a = 1\",\"replacement\":\"let a = 10\"},{\"target\":\"NO_SUCH_LINE\",\"replacement\":\"x\"}]}"
            ),
            context: denyCtx
        )
        #expect(badEdit.failed == true)
        let unchanged = try String(contentsOf: ws.appendingPathComponent("src/app.swift"), encoding: .utf8)
        #expect(unchanged == "let a = 1\nlet b = 2\n")

        // Valid edit succeeds and records diff.
        let goodEdit = await WorkspaceTools.execute(
            call: OllamaToolCall(
                name: "edit_file",
                argumentsJSON: "{\"path\":\"src/app.swift\",\"target\":\"let a = 1\",\"replacement\":\"let a = 42\"}"
            ),
            context: denyCtx
        )
        #expect(goodEdit.failed == false)
        #expect(goodEdit.event.additions == 1)
        #expect(goodEdit.event.deletions == 1)

        let readOut = await WorkspaceTools.execute(
            call: OllamaToolCall(name: "read_file", argumentsJSON: "{\"path\":\"src/app.swift\"}"),
            context: denyCtx
        )
        #expect(readOut.toolOutput.contains("1: let a = 42"))

        // Workspace escape rejected.
        let escapeRead = await WorkspaceTools.execute(
            call: OllamaToolCall(name: "read_file", argumentsJSON: "{\"path\":\"../outside.txt\"}"),
            context: denyCtx
        )
        #expect(escapeRead.failed == true)

        // Command denied under Ask mode.
        let deniedCmd = await WorkspaceTools.execute(
            call: OllamaToolCall(name: "run_command", argumentsJSON: "{\"command\":\"echo HI\"}"),
            context: denyCtx
        )
        #expect(deniedCmd.failed == true)
        #expect(deniedCmd.event.status == .denied)

        // Allow prefix caches approval across subsequent command calls.
        let approveCtx = WorkspaceToolContext(
            conversationId: "c-ws",
            messageId: "m-1",
            jail: jail,
            checkpointStore: cpStore,
            approvalMode: .ask,
            agentSettings: OllamaAgentSettings(defaultShell: "/bin/sh"),
            onRequestApproval: { _ in .allowPrefix("echo") },
            onSessionAllowExact: { cmd in allowBox.addExact(cmd) },
            onSessionAllowPrefix: { p in allowBox.addPrefix(p) },
            onReadSessionAllows: { allowBox.read() },
            onEventUpdate: { ev in eventLog.upsert(ev) }
        )
        let okCmd = await WorkspaceTools.execute(
            call: OllamaToolCall(name: "run_command", argumentsJSON: "{\"command\":\"echo HELLO_WS\"}"),
            context: approveCtx
        )
        #expect(okCmd.failed == false)
        #expect(okCmd.toolOutput.contains("HELLO_WS"))
        #expect(allowBox.read().prefixes.contains("echo"))
    }

    @Test func agentLoopMultiRoundApprovalCircuitBreakerAndNonTool() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let ws = base.appendingPathComponent("repo", isDirectory: true)
        let cpDir = base.appendingPathComponent("cps", isDirectory: true)
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)

        let server = try Phase2LoopbackServer()
        defer { server.stop() }
        server.setJSONRoute(
            path: "/api/tags",
            body: "{\"models\":[{\"name\":\"coder-model\",\"digest\":\"sha256:c1\",\"size\":1000,\"details\":{\"family\":\"test\",\"parameter_size\":\"8B\",\"quantization_level\":\"Q4\"}},{\"name\":\"plain-model\",\"digest\":\"sha256:p1\",\"size\":500,\"details\":{\"family\":\"plain\",\"parameter_size\":\"3B\",\"quantization_level\":\"Q4\"}}]}"
        )
        server.setJSONRoute(
            path: "/api/ps",
            body: "{\"models\":[]}"
        )
        server.setDynamicJSONRoute(path: "/api/show") { body in
            if body.contains("coder-model") {
                return "{\"capabilities\":[\"completion\",\"tools\"]}"
            }
            return "{\"capabilities\":[\"completion\"]}"
        }

        // Round 1: write_file, Round 2: run_command requiring approval, Round 3: final answer.
        server.enqueueChunked(["{\"model\":\"coder-model\",\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[{\"function\":{\"name\":\"write_file\",\"arguments\":{\"path\":\"greet.txt\",\"content\":\"hello agent\"}}}]},\"done\":false}\n", "{\"model\":\"coder-model\",\"message\":{\"role\":\"assistant\",\"content\":\"\"},\"done\":true}\n"])
        server.enqueueChunked(["{\"model\":\"coder-model\",\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[{\"function\":{\"name\":\"run_command\",\"arguments\":{\"command\":\"echo APPROVED_OK\"}}}]},\"done\":false}\n", "{\"model\":\"coder-model\",\"message\":{\"role\":\"assistant\",\"content\":\"\"},\"done\":true}\n"])
        server.enqueueChunked(["{\"model\":\"coder-model\",\"message\":{\"role\":\"assistant\",\"content\":\"All done cleanly.\"},\"done\":true}\n"])

        let store = try ChatStore(path: ":memory:")
        let suiteName = "ollamac.p2.\(UUID().uuidString)"
        let client = OllamaClient(host: "http://127.0.0.1:\(server.port)")
        let cpStore = CheckpointStore(store: store, storageDirectory: cpDir)

        let approvedCommands = LockedStringArray()
        let (ctrl, convId) = await MainActor.run { () -> (ChatController, String) in
            let defaults = UserDefaults(suiteName: suiteName)!
            let settings = OllamaSettingsStore(defaults: defaults)
            settings.generation.systemPrompt = "Be precise."
            settings.agent.defaultShell = "/bin/sh"
            let c = ChatController(store: store, client: client, settingsStore: settings, checkpointStore: cpStore)
            c.approvalHandlerOverride = { req in
                approvedCommands.append(req.command)
                return .approveOnce
            }
            let conv = c.createNewConversation(modelName: "coder-model", mode: .code, workspacePath: ws.path, approvalMode: .ask)
            return (c, conv.id)
        }

        await ctrl.refreshModels()
        await MainActor.run { ctrl.selectModel("coder-model") }
        await ctrl.sendMessage(text: "Create greet.txt and echo check", conversationId: convId)

        let (msgs, toolEventsMap) = await MainActor.run { (ctrl.messages, ctrl.toolEventsByMessageId) }
        let lastAssistant = try #require(msgs.last(where: { $0.role == "assistant" }))
        #expect(lastAssistant.content == "All done cleanly.")
        #expect(approvedCommands.get() == ["echo APPROVED_OK"])
        #expect((try String(contentsOf: ws.appendingPathComponent("greet.txt"), encoding: .utf8)) == "hello agent")
        #expect((toolEventsMap[lastAssistant.id] ?? []).count == 2)

        // Verify unified single system message at index 0 with workspace tools attached.
        let chatReqs = server.recordedRequests().filter { $0.path == "/api/chat" }
        #expect(chatReqs.count == 3)
        let firstJSON = try #require(JSONSerialization.jsonObject(with: Data(chatReqs[0].body.utf8)) as? [String: Any])
        let firstMsgs = try #require(firstJSON["messages"] as? [[String: Any]])
        #expect(firstMsgs[0]["role"] as? String == "system")
        #expect(firstMsgs[1]["role"] as? String == "user")
        let sysText = try #require(firstMsgs[0]["content"] as? String)
        #expect(sysText.contains("Be precise."))
        #expect(sysText.contains("Workspace Coding Mode:"))
        let sentTools = try #require(firstJSON["tools"] as? [[String: Any]])
        #expect(sentTools.contains { (($0["function"] as? [String: Any])?["name"] as? String) == "edit_file" })

        // Repeated-failure circuit breaker stops after 3 identical failed calls.
        server.clearRecordedRequests()
        for _ in 0..<4 {
            server.enqueueChunked(["{\"model\":\"coder-model\",\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[{\"function\":{\"name\":\"read_file\",\"arguments\":{\"path\":\"missing.txt\"}}}]},\"done\":false}\n", "{\"model\":\"coder-model\",\"message\":{\"role\":\"assistant\",\"content\":\"\"},\"done\":true}\n"])
        }
        await ctrl.sendMessage(text: "Try reading missing file", conversationId: convId)
        let afterLoop = await MainActor.run { ctrl.messages.last(where: { $0.role == "assistant" }) }
        #expect(afterLoop?.content.contains("Stopped automatic tool loop") == true)
        #expect(server.recordedRequests().filter { $0.path == "/api/chat" }.count == 3)

        // Verify Turn 2 history carries Turn 1's recorded tool actions so the model remembers them.
        server.clearQueuedAndRecorded()
        server.enqueueChunked(["{\"model\":\"coder-model\",\"message\":{\"role\":\"assistant\",\"content\":\"Yes, I remember creating hello.txt.\"},\"done\":true}\n"])
        await MainActor.run { ctrl.selectModel("coder-model") }
        await ctrl.sendMessage(text: "What did you just do?", conversationId: convId)
        let followUpReq = try #require(server.recordedRequests().last(where: { $0.path == "/api/chat" }))
        let followUpJSON = try #require(JSONSerialization.jsonObject(with: Data(followUpReq.body.utf8)) as? [String: Any])
        let followUpMsgs = try #require(followUpJSON["messages"] as? [[String: Any]])
        let priorAssistantTexts = followUpMsgs
            .filter { ($0["role"] as? String) == "assistant" }
            .compactMap { $0["content"] as? String }
            .joined(separator: "\n")
        #expect(priorAssistantTexts.contains("[Actions executed in this turn:"))
        #expect(priorAssistantTexts.contains("notes.txt") || priorAssistantTexts.contains("write_file") || priorAssistantTexts.contains("read_file"))

        // Non-tool model in Code mode must receive NO tools payload.
        server.clearQueuedAndRecorded()
        server.enqueueChunked(["{\"model\":\"plain-model\",\"message\":{\"role\":\"assistant\",\"content\":\"Manual response.\"},\"done\":true}\n"])
        await MainActor.run { ctrl.selectModel("plain-model") }
        await ctrl.sendMessage(text: "Hello plain model", conversationId: convId)
        let plainReq = try #require(server.recordedRequests().last(where: { $0.path == "/api/chat" }))
        let plainJSON = try #require(JSONSerialization.jsonObject(with: Data(plainReq.body.utf8)) as? [String: Any])
        #expect(plainJSON["tools"] == nil)
        let plainAssistant = await MainActor.run { ctrl.messages.last(where: { $0.role == "assistant" }) }
        #expect(plainAssistant?.content == "Manual response.")
    }

    @Test func agentSettingsDefaultsAndPersistence() async {
        let suiteName = "ollamac.agentsettings.\(UUID().uuidString)"
        let loaded = await MainActor.run { () -> OllamaAgentSettings in
            let defaults = UserDefaults(suiteName: suiteName)!
            let store = OllamaSettingsStore(defaults: defaults)
            #expect(store.agent.defaultApprovalMode == .safe)
            #expect(store.agent.maxToolSteps == 25)
            #expect(store.agent.commandTimeoutSeconds == 120)

            store.agent.defaultApprovalMode = .ask
            store.agent.commandTimeoutSeconds = 45
            store.agent.maxToolSteps = 10

            let reloaded = OllamaSettingsStore(defaults: defaults)
            return reloaded.agent
        }
        #expect(loaded.defaultApprovalMode == .ask)
        #expect(loaded.commandTimeoutSeconds == 45)
        #expect(loaded.maxToolSteps == 10)
    }

    @Test func commandRunnerHandlesTenThousandLinesWithoutBlowup() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let result = try await CommandRunner.run(
            command: "i=1; while [ $i -le 10000 ]; do echo \"line $i payload-0123456789\"; i=$((i+1)); done",
            shellPath: "/bin/sh",
            cwd: dir.path,
            timeoutSeconds: 15,
            maxModelOutputBytes: 4096,
            maxUIBufferBytes: 120_000
        )
        #expect(result.succeeded)
        #expect(result.truncated)
        #expect(result.outputForModel.contains("line 1 "))
        #expect(result.outputForModel.contains("line 10000 "))
        #expect(result.outputForUI.utf8.count <= 120_000)
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ollamac_agent_p2_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private final class LockedStringSets: @unchecked Sendable {
    private let lock = NSLock()
    private var exact = Set<String>()
    private var prefixes = Set<String>()
    func addExact(_ s: String) { lock.lock(); exact.insert(s); lock.unlock() }
    func addPrefix(_ s: String) { lock.lock(); prefixes.insert(s); lock.unlock() }
    func read() -> (exact: Set<String>, prefixes: Set<String>) { lock.lock(); defer { lock.unlock() }; return (exact, prefixes) }
}

private final class LockedEventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [AgentToolEvent] = []
    func upsert(_ ev: AgentToolEvent) {
        lock.lock()
        if let i = events.firstIndex(where: { $0.id == ev.id }) { events[i] = ev } else { events.append(ev) }
        lock.unlock()
    }
}

private final class LockedStringArray: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
    func get() -> [String] { lock.lock(); defer { lock.unlock() }; return items }
}

private final class Phase2LoopbackServer: @unchecked Sendable {
    struct Req: Sendable { let path: String; let body: String }
    let port: UInt16
    private let listenFD: Int32
    private let lock = NSLock()
    private var queued: [[String]] = []
    private var jsonRoutes: [String: String] = [:]
    private var dynamicRoutes: [String: (String) -> String] = [:]
    private var captured: [Req] = []
    private var stopped = false
    private var thread: Thread?

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0, Darwin.listen(fd, 8) == 0 else { Darwin.close(fd); throw POSIXError(.EADDRINUSE) }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(fd, $0, &len) }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: bound.sin_port)
        let t = Thread { [weak self] in self?.loop() }
        t.start()
        self.thread = t
    }

    func enqueueChunked(_ chunks: [String]) { lock.lock(); queued.append(chunks); lock.unlock() }
    func setJSONRoute(path: String, body: String) { lock.lock(); jsonRoutes[path] = body; lock.unlock() }
    func setDynamicJSONRoute(path: String, handler: @escaping (String) -> String) { lock.lock(); dynamicRoutes[path] = handler; lock.unlock() }
    func clearRecordedRequests() { lock.lock(); captured.removeAll(); lock.unlock() }
    func clearQueuedAndRecorded() { lock.lock(); queued.removeAll(); captured.removeAll(); lock.unlock() }
    func recordedRequests() -> [Req] { lock.lock(); defer { lock.unlock() }; return captured }
    func stop() { lock.lock(); stopped = true; lock.unlock(); Darwin.close(listenFD) }

    private func loop() {
        signal(SIGPIPE, SIG_IGN)
        while true {
            lock.lock(); let done = stopped; lock.unlock()
            if done { break }
            let fd = Darwin.accept(listenFD, nil, nil)
            if fd < 0 { break }
            let req = readReq(fd)
            lock.lock()
            captured.append(req)
            let dyn = dynamicRoutes[req.path]
            let fixed = jsonRoutes[req.path]
            let chunkResp = (dyn == nil && fixed == nil) ? (queued.isEmpty ? ["{\"done\":true}\n"] : queued.removeFirst()) : nil
            lock.unlock()

            if let dyn {
                let body = dyn(req.body)
                send(fd, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body)
            } else if let fixed {
                send(fd, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(fixed.utf8.count)\r\nConnection: close\r\n\r\n" + fixed)
            } else if let chunks = chunkResp {
                send(fd, "HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n")
                for c in chunks {
                    send(fd, "\(String(c.utf8.count, radix: 16))\r\n\(c)\r\n")
                }
                send(fd, "0\r\n\r\n")
            }
            Darwin.close(fd)
        }
    }

    private func readReq(_ fd: Int32) -> Req {
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var raw = Data()
        var headerEnd: Int?
        var contentLen = 0
        var buf = [UInt8](repeating: 0, count: 8192)
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        while true {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            raw.append(contentsOf: buf[0..<n])
            if headerEnd == nil, let r = raw.range(of: sep) {
                headerEnd = r.upperBound
                let hdr = String(data: raw[..<r.lowerBound], encoding: .utf8) ?? ""
                for line in hdr.components(separatedBy: "\r\n") where line.lowercased().hasPrefix("content-length:") {
                    contentLen = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0
                }
            }
            if let end = headerEnd, raw.count >= end + contentLen { break }
        }
        let hdr = headerEnd.flatMap { String(data: raw[..<$0], encoding: .utf8) } ?? ""
        let parts = (hdr.components(separatedBy: "\r\n").first ?? "").components(separatedBy: " ")
        let path = parts.count >= 2 ? parts[1] : ""
        let body = headerEnd.map { end -> String in
            guard end < raw.count else { return "" }
            return String(data: raw[end..<min(raw.count, end + contentLen)], encoding: .utf8) ?? ""
        } ?? ""
        return Req(path: path, body: body)
    }

    private func send(_ fd: Int32, _ s: String) {
        let bytes = Array(s.utf8)
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < bytes.count {
                let n = Darwin.send(fd, base.advanced(by: sent), bytes.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}
