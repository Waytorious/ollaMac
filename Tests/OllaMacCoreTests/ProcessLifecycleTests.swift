import COllamaProc
import Darwin
import Foundation
import Testing
@testable import OllamaKit

@Suite(.serialized)
struct ProcessLifecycleTests {
    @Test func binaryDiscovery() {
        #expect(OllamaProcessManager.discoverOllamaBinary(overridePath: "/bin/sh") == "/bin/sh")
        #expect(OllamaProcessManager.discoverOllamaBinary(overridePath: "/nonexistent/ollama_12345") == nil)

        if let detected = OllamaProcessManager.discoverOllamaBinary() {
            #expect(FileManager.default.isExecutableFile(atPath: detected))
        }
    }

    @Test func supervisorKillsEntireProcessGroupAndCapturesLogs() async throws {
        let sup = try #require(ollamac_supervisor_create())
        defer { ollamac_supervisor_destroy(sup) }

        let script = "echo hello-proc; sleep 30 & child=$!; echo CHILD:$child; wait"
        var errBuf = [CChar](repeating: 0, count: 512)

        let startRC: Int32 = "/bin/sh".withCString { binPtr in
            "-c".withCString { arg1 in
                script.withCString { arg2 in
                    var args: [UnsafePointer<CChar>?] = [arg1, arg2, nil]
                    return args.withUnsafeMutableBufferPointer { argsBuf in
                        var opts = ollamac_start_options_t(
                            binary_path: binPtr,
                            watchdog_path: nil,
                            host: nil,
                            args: argsBuf.baseAddress,
                            extra_env: nil,
                            terminate_existing_first: 0,
                            kill_grace_ms: 500
                        )
                        return ollamac_supervisor_start(sup, &opts, &errBuf, errBuf.count)
                    }
                }
            }
        }
        #expect(startRC == 0, "Start failed: \(String(cString: errBuf))")

        let parentPID = ollamac_supervisor_pid(sup)
        #expect(parentPID > 1)
        #expect(ollamac_supervisor_is_running(sup) == 1)

        var childPID: pid_t = 0
        var capturedLogs = ""
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            var logBuf = [CChar](repeating: 0, count: 8192)
            _ = ollamac_supervisor_copy_logs(sup, &logBuf, logBuf.count)
            capturedLogs = String(cString: logBuf)
            if let range = capturedLogs.range(of: "CHILD:") {
                let tail = capturedLogs[range.upperBound...]
                let digits = tail.prefix { $0.isNumber }
                if let parsed = Int32(digits), parsed > 1 {
                    childPID = parsed
                    break
                }
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        #expect(capturedLogs.contains("hello-proc"))
        #expect(childPID > 1)
        #expect(ollamac_proc_pid_is_alive(parentPID) == 1)
        #expect(ollamac_proc_pid_is_alive(childPID) == 1)

        let stopRC = ollamac_supervisor_stop(sup, 0)
        #expect(stopRC == 0)
        #expect(ollamac_supervisor_is_running(sup) == 0)
        #expect(ollamac_proc_pid_is_alive(parentPID) == 0)
        #expect(ollamac_proc_pid_is_alive(childPID) == 0)
    }

    @Test func watchdogKillsProcessGroupWhenParentReceivesSIGKILL() async throws {
        let watchdogURL = try #require(locateBuiltWatchdog())
        #expect(FileManager.default.isExecutableFile(atPath: watchdogURL.path))

        // 1. Spawn a simulated parent process that we will kill with SIGKILL.
        let dummyParent = Process()
        dummyParent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        dummyParent.arguments = ["60"]
        try dummyParent.run()
        let parentPID = dummyParent.processIdentifier
        defer {
            if dummyParent.isRunning {
                kill(parentPID, SIGKILL)
                dummyParent.waitUntilExit()
            }
        }

        // 2. Spawn a target process group with a grandchild process.
        let sup = try #require(ollamac_supervisor_create())
        defer { ollamac_supervisor_destroy(sup) }

        let script = "sleep 60 & child=$!; echo CHILD:$child; wait"
        var errBuf = [CChar](repeating: 0, count: 512)
        let startRC: Int32 = "/bin/sh".withCString { binPtr in
            "-c".withCString { arg1 in
                script.withCString { arg2 in
                    var args: [UnsafePointer<CChar>?] = [arg1, arg2, nil]
                    return args.withUnsafeMutableBufferPointer { argsBuf in
                        var opts = ollamac_start_options_t(
                            binary_path: binPtr,
                            watchdog_path: nil,
                            host: nil,
                            args: argsBuf.baseAddress,
                            extra_env: nil,
                            terminate_existing_first: 0,
                            kill_grace_ms: 500
                        )
                        return ollamac_supervisor_start(sup, &opts, &errBuf, errBuf.count)
                    }
                }
            }
        }
        #expect(startRC == 0)

        let targetPGID = ollamac_supervisor_pid(sup)
        #expect(targetPGID > 1)

        var grandchildPID: pid_t = 0
        let childDeadline = Date().addingTimeInterval(3.0)
        while Date() < childDeadline {
            var logBuf = [CChar](repeating: 0, count: 8192)
            _ = ollamac_supervisor_copy_logs(sup, &logBuf, logBuf.count)
            let logs = String(cString: logBuf)
            if let range = logs.range(of: "CHILD:") {
                let tail = logs[range.upperBound...]
                let digits = tail.prefix { $0.isNumber }
                if let parsed = Int32(digits), parsed > 1 {
                    grandchildPID = parsed
                    break
                }
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(grandchildPID > 1)
        #expect(ollamac_proc_pid_is_alive(grandchildPID) == 1)

        // 3. Launch OllamaWatchdog watching `parentPID` and guarding `targetPGID`.
        let watchdog = Process()
        watchdog.executableURL = watchdogURL
        watchdog.arguments = [
            "--parent-pid", "\(parentPID)",
            "--pgid", "\(targetPGID)",
            "--grace-ms", "400",
            "--sweep-ollama", "0"
        ]
        try watchdog.run()
        defer {
            if watchdog.isRunning {
                watchdog.terminate()
                watchdog.waitUntilExit()
            }
        }

        // Give kqueue registration a brief moment before killing dummy parent.
        try await Task.sleep(nanoseconds: 100_000_000)

        // 4. Hard-kill dummy parent (Force Quit / SIGKILL simulation) and reap it so it isn't a zombie.
        kill(parentPID, SIGKILL)
        dummyParent.waitUntilExit()

        // 5. Watchdog should detect NOTE_EXIT, tear down targetPGID + grandchild, and exit 0.
        let deadline = Date().addingTimeInterval(4.0)
        while Date() < deadline {
            let groupAlive = ollamac_proc_pid_is_alive(targetPGID) == 1
            let childAlive = ollamac_proc_pid_is_alive(grandchildPID) == 1
            if !groupAlive && !childAlive && !watchdog.isRunning {
                break
            }
            try await Task.sleep(nanoseconds: 40_000_000)
        }

        #expect(ollamac_proc_pid_is_alive(targetPGID) == 0)
        #expect(ollamac_proc_pid_is_alive(grandchildPID) == 0)
        #expect(!watchdog.isRunning)
        #expect(watchdog.terminationStatus == 0)
    }

    @Test func realOllamaServeStartHealthAndZeroLeftoverTeardown() async throws {
        let ollamaPath = try #require(OllamaProcessManager.discoverOllamaBinary())
        #expect(FileManager.default.isExecutableFile(atPath: ollamaPath))

        let watchdogURL = try #require(locateBuiltWatchdog())
        let manager = await MainActor.run {
            OllamaProcessManager(host: "127.0.0.1:11434")
        }

        await manager.start(binaryOverride: ollamaPath, watchdogPathOverride: watchdogURL.path)

        let state = await MainActor.run { manager.state }
        switch state {
        case .running(let pid, let version, let resolvedPath):
            #expect(pid > 1)
            #expect(!version.isEmpty)
            #expect(resolvedPath == ollamaPath)
        default:
            let logs = await MainActor.run { manager.recentLogs() }
            Issue.record("Expected running Ollama state, got \(state). Logs:\n\(logs)")
        }

        #expect(OllamaProcessManager.runningOllamaProcessCount() >= 1)

        await MainActor.run {
            manager.stop()
        }

        let stoppedState = await MainActor.run { manager.state }
        #expect(stoppedState == .stopped)
        #expect(OllamaProcessManager.runningOllamaProcessCount() == 0)
    }

    private func locateBuiltWatchdog() -> URL? {
        let fm = FileManager.default
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let candidates = [
            packageRoot.appendingPathComponent(".build/debug/OllamaWatchdog"),
            packageRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/OllamaWatchdog"),
            packageRoot.appendingPathComponent(".build/x86_64-apple-macosx/debug/OllamaWatchdog"),
            packageRoot.appendingPathComponent(".build/release/OllamaWatchdog"),
        ]

        for candidate in candidates where fm.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        return nil
    }
}
