import COllamaProc
import Darwin
import Foundation

public struct CommandExecutionResult: Equatable, Sendable {
    public let command: String
    public let cwd: String
    public let exitCode: Int32
    public let timedOut: Bool
    public let cancelled: Bool
    public let durationMs: Int64
    public let outputForModel: String
    public let outputForUI: String
    public let truncated: Bool

    public var succeeded: Bool {
        !timedOut && !cancelled && exitCode == 0
    }

    public init(
        command: String,
        cwd: String,
        exitCode: Int32,
        timedOut: Bool,
        cancelled: Bool,
        durationMs: Int64,
        outputForModel: String,
        outputForUI: String,
        truncated: Bool
    ) {
        self.command = command
        self.cwd = cwd
        self.exitCode = exitCode
        self.timedOut = timedOut
        self.cancelled = cancelled
        self.durationMs = durationMs
        self.outputForModel = outputForModel
        self.outputForUI = outputForUI
        self.truncated = truncated
    }
}

/// Process-group-safe ring-buffered shell command handle.
/// Calling `terminate()` kills the entire spawned process tree (`-pgid`).
public final class RunningCommandHandle: @unchecked Sendable {
    public let id: String
    public let conversationId: String
    public let command: String
    public let cwd: String
    public let isDaemon: Bool
    public let pid: pid_t

    private let lock = NSLock()
    private var terminated = false
    private var exitCode: Int32?

    init(id: String, conversationId: String, command: String, cwd: String, isDaemon: Bool, pid: pid_t) {
        self.id = id
        self.conversationId = conversationId
        self.command = command
        self.cwd = cwd
        self.isDaemon = isDaemon
        self.pid = pid
    }

    public var isRunning: Bool {
        lock.lock()
        let done = exitCode != nil
        lock.unlock()
        if done { return false }
        return ollamac_proc_pid_is_alive(pid) != 0
    }

    fileprivate func markExited(code: Int32) {
        lock.lock()
        exitCode = code
        lock.unlock()
    }

    fileprivate func wasTerminated() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return terminated
    }

    public func terminate(graceMs: Int32 = 400) {
        lock.lock()
        let alreadyTerminated = terminated
        terminated = true
        let alreadyExited = exitCode != nil
        lock.unlock()
        if !alreadyTerminated && !alreadyExited && pid > 0 {
            _ = ollamac_proc_terminate_pgid(pid, graceMs)
        }
    }
}

/// Global tracker ensuring Stop / App Quit kills all active agent commands and daemons cleanly.
public final class ActiveProcessRegistry: @unchecked Sendable {
    public static let shared = ActiveProcessRegistry()

    private let lock = NSLock()
    private var commands: [String: RunningCommandHandle] = [:]
    private var ptys: [String: PTYSession] = [:]

    private init() {}

    public func register(_ handle: RunningCommandHandle) {
        lock.lock()
        commands[handle.id] = handle
        lock.unlock()
    }

    public func unregisterCommand(id: String) {
        lock.lock()
        commands.removeValue(forKey: id)
        lock.unlock()
    }

    public func register(_ pty: PTYSession) {
        lock.lock()
        ptys[pty.id] = pty
        lock.unlock()
    }

    public func unregisterPTY(id: String) {
        lock.lock()
        ptys.removeValue(forKey: id)
        lock.unlock()
    }

    public func activeCommands(for conversationId: String? = nil) -> [RunningCommandHandle] {
        lock.lock()
        let all = Array(commands.values)
        lock.unlock()
        if let conversationId {
            return all.filter { $0.conversationId == conversationId }
        }
        return all
    }

    public func stopCommands(for conversationId: String) {
        let targets = activeCommands(for: conversationId)
        for handle in targets {
            handle.terminate(graceMs: 300)
        }
    }

    public func stopAll() {
        lock.lock()
        let cmdList = Array(commands.values)
        let ptyList = Array(ptys.values)
        commands.removeAll()
        ptys.removeAll()
        lock.unlock()

        for handle in cmdList {
            handle.terminate(graceMs: 300)
        }
        for pty in ptyList {
            pty.stop(graceMs: 300)
        }
    }
}

public enum CommandRunnerError: LocalizedError, Sendable {
    case spawnFailed(String)

    public var errorDescription: String? {
        switch self {
        case .spawnFailed(let msg):
            return "Failed to start command: \(msg)"
        }
    }
}

/// Runs shell commands isolated in their own POSIX process group, streaming output through
/// a bounded ring buffer flushed at ~18 Hz so runaway logs never saturate the UI thread.
public enum CommandRunner {
    public static func run(
        id: String = UUID().uuidString,
        conversationId: String = "",
        command: String,
        shellPath: String,
        cwd: String,
        timeoutSeconds: Int = 120,
        maxModelOutputBytes: Int = 16_384,
        maxUIBufferBytes: Int = 2_097_152,
        isDaemon: Bool = false,
        onHandleCreated: (@Sendable (RunningCommandHandle) -> Void)? = nil,
        onOutputSnapshot: (@Sendable (String) -> Void)? = nil
    ) async throws -> CommandExecutionResult {
        let startNs = DispatchTime.now().uptimeNanoseconds

        var pid: pid_t = -1
        var outFD: Int32 = -1
        var errFD: Int32 = -1

        let envPairs = mergedEnvironmentStrings()
        let spawnRC = withCStringArray(envPairs) { envPtr in
            shellPath.withCString { shPtr in
                command.withCString { cmdPtr in
                    cwd.withCString { cwdPtr in
                        ollamac_proc_spawn_pgid(shPtr, cmdPtr, cwdPtr, envPtr, &pid, &outFD, &errFD)
                    }
                }
            }
        }
        guard spawnRC == 0, pid > 0, outFD >= 0, errFD >= 0 else {
            throw CommandRunnerError.spawnFailed(command)
        }

        let handle = RunningCommandHandle(
            id: id,
            conversationId: conversationId,
            command: command,
            cwd: cwd,
            isDaemon: isDaemon,
            pid: pid
        )
        ActiveProcessRegistry.shared.register(handle)
        onHandleCreated?(handle)

        let ioQueue = DispatchQueue(label: "dev.ollamac.cmd.\(id)", qos: .userInitiated)
        let state = CommandIOState(
            pid: pid,
            outFD: outFD,
            errFD: errFD,
            maxUIBufferBytes: max(65_536, maxUIBufferBytes),
            maxHeadTailCaptureBytes: max(maxModelOutputBytes * 2, 65_536),
            onOutputSnapshot: onOutputSnapshot
        )

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.start(
                    on: ioQueue,
                    timeoutSeconds: isDaemon ? nil : Double(max(1, timeoutSeconds)),
                    handle: handle
                ) { exitCode, timedOut, cancelled in
                    ActiveProcessRegistry.shared.unregisterCommand(id: id)
                    handle.markExited(code: exitCode)

                    let elapsedMs = Int64((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000)
                    let uiText = state.uiSnapshotString()
                    let modelRaw = state.modelCombinedBytes()
                    let (modelText, truncated) = headAndTailTruncate(
                        stripANSI(String(decoding: modelRaw, as: UTF8.self)),
                        maxBytes: max(1024, maxModelOutputBytes)
                    )

                    let result = CommandExecutionResult(
                        command: command,
                        cwd: cwd,
                        exitCode: exitCode,
                        timedOut: timedOut,
                        cancelled: cancelled,
                        durationMs: max(0, elapsedMs),
                        outputForModel: modelText,
                        outputForUI: uiText,
                        truncated: truncated || state.didTruncateModelCapture()
                    )
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            handle.terminate(graceMs: 300)
        }
    }

    public static func stripANSI(_ input: String) -> String {
        guard input.contains("\u{1B}") else { return input }
        var output = ""
        output.reserveCapacity(input.count)
        let scalars = Array(input.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if s.value == 0x1B && i + 1 < scalars.count {
                let next = scalars[i + 1].value
                if next == 0x5B { // CSI '[' ... final byte 0x40..0x7E
                    i += 2
                    while i < scalars.count {
                        let v = scalars[i].value
                        i += 1
                        if v >= 0x40 && v <= 0x7E { break }
                    }
                    continue
                } else if next == 0x5D { // OSC ']' ... BEL or ST
                    i += 2
                    while i < scalars.count {
                        let v = scalars[i].value
                        if v == 0x07 { i += 1; break }
                        if v == 0x1B && i + 1 < scalars.count && scalars[i + 1].value == 0x5C {
                            i += 2
                            break
                        }
                        i += 1
                    }
                    continue
                }
            }
            output.unicodeScalars.append(s)
            i += 1
        }
        return output
    }

    public static func headAndTailTruncate(_ text: String, maxBytes: Int) -> (text: String, truncated: Bool) {
        let utf8 = Array(text.utf8)
        guard utf8.count > maxBytes else {
            return (text, false)
        }
        let headBudget = maxBytes / 2
        let tailBudget = maxBytes - headBudget
        let headBytes = safeUTF8Prefix(utf8, maxBytes: headBudget)
        let tailBytes = safeUTF8Suffix(utf8, maxBytes: tailBudget)
        let omitted = utf8.count - headBytes.count - tailBytes.count
        let combined = String(decoding: headBytes, as: UTF8.self)
            + "\n\n... [\(omitted) bytes omitted] ...\n\n"
            + String(decoding: tailBytes, as: UTF8.self)
        return (combined, true)
    }

    static func mergedEnvironmentStrings() -> [String] {
        var env = ProcessInfo.processInfo.environment
        let currentPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        var parts = currentPath.split(separator: ":").map(String.init)
        for extra in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"] {
            if !parts.contains(extra) {
                parts.append(extra)
            }
        }
        env["PATH"] = parts.joined(separator: ":")
        if env["TERM"] == nil {
            env["TERM"] = "xterm-256color"
        }
        if env["NO_COLOR"] == nil && env["CLICOLOR"] == nil {
            env["CLICOLOR"] = "1"
        }
        return env.map { "\($0.key)=\($0.value)" }
    }

    static func withCStringArray<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>?) -> R) -> R {
        let cStrings: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) } + [nil]
        defer {
            for ptr in cStrings {
                if let ptr { free(ptr) }
            }
        }
        return cStrings.withUnsafeBufferPointer { buf in
            let constBase = UnsafeRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
            return body(constBase)
        }
    }

    private static func safeUTF8Prefix(_ bytes: [UInt8], maxBytes: Int) -> ArraySlice<UInt8> {
        var end = min(bytes.count, maxBytes)
        while end > 0 && (bytes[end - 1] & 0xC0) == 0x80 {
            end -= 1
        }
        if end > 0 && bytes[end - 1] >= 0xC0 {
            end -= 1
        }
        return bytes[0..<end]
    }

    private static func safeUTF8Suffix(_ bytes: [UInt8], maxBytes: Int) -> ArraySlice<UInt8> {
        var start = max(0, bytes.count - maxBytes)
        while start < bytes.count && (bytes[start] & 0xC0) == 0x80 {
            start += 1
        }
        return bytes[start..<bytes.count]
    }
}

private final class CommandIOState: @unchecked Sendable {
    private let lock = NSLock()
    private let pid: pid_t
    private var outFD: Int32
    private var errFD: Int32
    private let maxUIBufferBytes: Int
    private let maxHeadTailCaptureBytes: Int
    private let onOutputSnapshot: (@Sendable (String) -> Void)?

    private var uiRing = Data()
    private var modelHead = Data()
    private var modelTail = Data()
    private var truncatedModel = false
    private var openStreams = 2
    private var finished = false
    private var timedOut = false
    private var lastFlushNs: UInt64 = 0
    private var outSource: DispatchSourceRead?
    private var errSource: DispatchSourceRead?
    private var waitTimer: DispatchSourceTimer?
    private var timeoutTimer: DispatchSourceTimer?
    private var pendingFlushWork: DispatchWorkItem?
    private var completion: ((Int32, Bool, Bool) -> Void)?
    private weak var handleRef: RunningCommandHandle?

    init(
        pid: pid_t,
        outFD: Int32,
        errFD: Int32,
        maxUIBufferBytes: Int,
        maxHeadTailCaptureBytes: Int,
        onOutputSnapshot: (@Sendable (String) -> Void)?
    ) {
        self.pid = pid
        self.outFD = outFD
        self.errFD = errFD
        self.maxUIBufferBytes = maxUIBufferBytes
        self.maxHeadTailCaptureBytes = maxHeadTailCaptureBytes
        self.onOutputSnapshot = onOutputSnapshot
    }

    func start(
        on queue: DispatchQueue,
        timeoutSeconds: Double?,
        handle: RunningCommandHandle,
        completion: @escaping (Int32, Bool, Bool) -> Void
    ) {
        self.handleRef = handle
        self.completion = completion

        let outSrc = makeReadSource(fd: outFD, queue: queue, isStdout: true)
        let errSrc = makeReadSource(fd: errFD, queue: queue, isStdout: false)
        self.outSource = outSrc
        self.errSource = errSrc
        outSrc.resume()
        errSrc.resume()

        // Timeout timer kills the full process group cleanly.
        if let timeoutSeconds {
            let tTimer = DispatchSource.makeTimerSource(queue: queue)
            tTimer.schedule(deadline: .now() + timeoutSeconds)
            tTimer.setEventHandler { [weak self, weak handle] in
                guard let self else { return }
                self.lock.lock()
                let isDone = self.finished
                if !isDone { self.timedOut = true }
                self.lock.unlock()
                if !isDone {
                    handle?.terminate(graceMs: 300)
                }
            }
            tTimer.resume()
            self.timeoutTimer = tTimer
        }

        // Light reap check only while process is alive (stops immediately on exit).
        let wTimer = DispatchSource.makeTimerSource(queue: queue)
        wTimer.schedule(deadline: .now() + 0.05, repeating: 0.08)
        wTimer.setEventHandler { [weak self] in
            self?.checkExit(on: queue)
        }
        wTimer.resume()
        self.waitTimer = wTimer
    }

    private func makeReadSource(fd: Int32, queue: DispatchQueue, isStdout: Bool) -> DispatchSourceRead {
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in
            self?.drainFD(fd: fd, isStdout: isStdout, source: src, queue: queue)
        }
        src.setCancelHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let fdToClose = isStdout ? self.outFD : self.errFD
            if isStdout { self.outFD = -1 } else { self.errFD = -1 }
            self.lock.unlock()
            if fdToClose >= 0 {
                close(fdToClose)
            }
        }
        return src
    }

    private func drainFD(fd: Int32, isStdout: Bool, source: DispatchSourceRead, queue: DispatchQueue) {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var gotBytes = false
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                gotBytes = true
                appendBytes(Data(bytes: buffer, count: n))
                if n < buffer.count { break }
            } else if n == 0 {
                source.cancel()
                lock.lock()
                openStreams -= 1
                lock.unlock()
                checkExit(on: queue)
                break
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    break
                }
                if errno == EINTR {
                    continue
                }
                source.cancel()
                lock.lock()
                openStreams -= 1
                lock.unlock()
                checkExit(on: queue)
                break
            }
        }

        if gotBytes {
            scheduleThrottledFlush(on: queue)
        }
    }

    private func appendBytes(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }

        uiRing.append(chunk)
        if uiRing.count > maxUIBufferBytes {
            uiRing.removeSubrange(0..<(uiRing.count - maxUIBufferBytes))
        }

        let half = maxHeadTailCaptureBytes / 2
        if modelHead.count < half {
            let needed = half - modelHead.count
            if chunk.count <= needed {
                modelHead.append(chunk)
            } else {
                modelHead.append(chunk.prefix(needed))
                let rem = chunk.dropFirst(needed)
                modelTail.append(rem)
                if modelTail.count > half {
                    truncatedModel = true
                    modelTail.removeSubrange(0..<(modelTail.count - half))
                }
            }
        } else {
            modelTail.append(chunk)
            if modelTail.count > half {
                truncatedModel = true
                modelTail.removeSubrange(0..<(modelTail.count - half))
            }
        }
    }

    private func scheduleThrottledFlush(on queue: DispatchQueue) {
        guard let onOutputSnapshot else { return }
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let intervalNs: UInt64 = 55_000_000 // ~18 Hz

        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        if nowNs - lastFlushNs >= intervalNs {
            lastFlushNs = nowNs
            let snap = String(decoding: uiRing, as: UTF8.self)
            lock.unlock()
            onOutputSnapshot(snap)
            return
        }
        if pendingFlushWork == nil {
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.pendingFlushWork = nil
                guard !self.finished else {
                    self.lock.unlock()
                    return
                }
                self.lastFlushNs = DispatchTime.now().uptimeNanoseconds
                let snap = String(decoding: self.uiRing, as: UTF8.self)
                self.lock.unlock()
                onOutputSnapshot(snap)
            }
            pendingFlushWork = item
            lock.unlock()
            queue.asyncAfter(deadline: .now() + .milliseconds(55), execute: item)
        } else {
            lock.unlock()
        }
    }

    private func checkExit(on queue: DispatchQueue) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        lock.unlock()

        var code: Int32 = 0
        let waitRes = ollamac_proc_wait_pid_noblock(pid, &code)
        if waitRes == 0 {
            return
        }

        // Wait briefly for remaining buffered pipe output to drain if child exited while pipes had bytes.
        let finalCode: Int32 = (waitRes == 1) ? code : -1
        drainRemainingSync()

        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let wasTimedOut = timedOut
        let wasCancelled = handleRef?.wasTerminated() ?? false
        let finalSnapshot = String(decoding: uiRing, as: UTF8.self)
        let doneCallback = completion
        let flushWork = pendingFlushWork
        pendingFlushWork = nil
        let oSrc = outSource; outSource = nil
        let eSrc = errSource; errSource = nil
        let wTim = waitTimer; waitTimer = nil
        let tTim = timeoutTimer; timeoutTimer = nil
        completion = nil
        lock.unlock()

        flushWork?.cancel()
        wTim?.cancel()
        tTim?.cancel()
        oSrc?.cancel()
        eSrc?.cancel()

        // Ensure no grandchildren survive even if the shell exited cleanly after spawning a stray bg child.
        if wasTimedOut || wasCancelled {
            _ = ollamac_proc_terminate_pgid(pid, 150)
        }

        onOutputSnapshot?(finalSnapshot)
        doneCallback?(finalCode, wasTimedOut, wasCancelled)
    }

    private func drainRemainingSync() {
        lock.lock()
        let o = outFD
        let e = errFD
        lock.unlock()

        for fd in [o, e] where fd >= 0 {
            var buf = [UInt8](repeating: 0, count: 16_384)
            var reads = 0
            while reads < 16 {
                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 {
                    appendBytes(Data(bytes: buf, count: n))
                    reads += 1
                } else {
                    break
                }
            }
        }
    }

    func uiSnapshotString() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: uiRing, as: UTF8.self)
    }

    func modelCombinedBytes() -> Data {
        lock.lock()
        defer { lock.unlock() }
        var combined = modelHead
        if truncatedModel {
            combined.append(Data("\n\n... [output truncated] ...\n\n".utf8))
        }
        combined.append(modelTail)
        return combined
    }

    func didTruncateModelCapture() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return truncatedModel
    }
}
