import COllamaProc
import Darwin
import Foundation

public struct ANSISpan: Equatable, Sendable {
    public let text: String
    public let foregroundCode: Int?
    public let backgroundCode: Int?
    public let isBold: Bool
    public let isDim: Bool
    public let isItalic: Bool
    public let isUnderline: Bool

    public init(
        text: String,
        foregroundCode: Int? = nil,
        backgroundCode: Int? = nil,
        isBold: Bool = false,
        isDim: Bool = false,
        isItalic: Bool = false,
        isUnderline: Bool = false
    ) {
        self.text = text
        self.foregroundCode = foregroundCode
        self.backgroundCode = backgroundCode
        self.isBold = isBold
        self.isDim = isDim
        self.isItalic = isItalic
        self.isUnderline = isUnderline
    }
}

public struct ANSILine: Identifiable, Equatable, Sendable {
    public let id: Int
    public let spans: [ANSISpan]

    public var plainText: String {
        spans.map(\.text).joined()
    }
}

/// Lightweight ANSI SGR/control-sequence interpreter for rendering terminal output cleanly without WebView.
public enum ANSITextParser {
    public static func parseLines(_ raw: String) -> [ANSILine] {
        var lines: [ANSILine] = []
        var currentSpans: [ANSISpan] = []
        var currentText = ""

        var fg: Int?
        var bg: Int?
        var bold = false
        var dim = false
        var italic = false
        var underline = false

        func flushText() {
            guard !currentText.isEmpty else { return }
            currentSpans.append(ANSISpan(
                text: currentText,
                foregroundCode: fg,
                backgroundCode: bg,
                isBold: bold,
                isDim: dim,
                isItalic: italic,
                isUnderline: underline
            ))
            currentText = ""
        }

        func commitLine() {
            flushText()
            lines.append(ANSILine(id: lines.count, spans: currentSpans))
            currentSpans = []
        }

        func applySGR(_ params: [Int]) {
            let codes = params.isEmpty ? [0] : params
            var i = 0
            while i < codes.count {
                let code = codes[i]
                switch code {
                case 0:
                    fg = nil; bg = nil; bold = false; dim = false; italic = false; underline = false
                case 1: bold = true
                case 2: dim = true
                case 3: italic = true
                case 4: underline = true
                case 22: bold = false; dim = false
                case 23: italic = false
                case 24: underline = false
                case 30...37, 90...97: fg = code
                case 39: fg = nil
                case 40...47, 100...107: bg = code
                case 49: bg = nil
                case 38, 48:
                    if i + 2 < codes.count && codes[i + 1] == 5 {
                        if code == 38 { fg = 2000 + codes[i + 2] } else { bg = 2000 + codes[i + 2] }
                        i += 2
                    } else if i + 4 < codes.count && codes[i + 1] == 2 {
                        i += 4
                    }
                default:
                    break
                }
                i += 1
            }
        }

        let scalars = Array(raw.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let v = scalars[i].value
            if v == 0x1B && i + 1 < scalars.count {
                let next = scalars[i + 1].value
                if next == 0x5B { // CSI
                    i += 2
                    var paramBuf = ""
                    var finalByte: UInt32 = 0
                    while i < scalars.count {
                        let c = scalars[i].value
                        i += 1
                        if c >= 0x40 && c <= 0x7E {
                            finalByte = c
                            break
                        }
                        paramBuf.unicodeScalars.append(UnicodeScalar(c)!)
                    }
                    if finalByte == 0x6D { // 'm' SGR
                        flushText()
                        let cleaned = paramBuf.replacingOccurrences(of: "?", with: "")
                        let params = cleaned.split(separator: ";").compactMap { Int($0) }
                        applySGR(params)
                    } else if finalByte == 0x4B { // 'K' erase in line (ignore tail)
                        if paramBuf == "2" {
                            currentText = ""
                            currentSpans = []
                        }
                    }
                    continue
                } else if next == 0x5D { // OSC title etc.
                    i += 2
                    while i < scalars.count {
                        let c = scalars[i].value
                        if c == 0x07 { i += 1; break }
                        if c == 0x1B && i + 1 < scalars.count && scalars[i + 1].value == 0x5C {
                            i += 2
                            break
                        }
                        i += 1
                    }
                    continue
                }
                i += 2
                continue
            }

            if v == 0x0D { // CR: handle CRLF cleanly, else rewrite current line
                if i + 1 < scalars.count && scalars[i + 1].value == 0x0A {
                    i += 1
                    continue
                }
                currentText = ""
                currentSpans = []
                i += 1
                continue
            }
            if v == 0x0A {
                commitLine()
                i += 1
                continue
            }
            if v == 0x08 { // BS
                if !currentText.isEmpty {
                    currentText.removeLast()
                }
                i += 1
                continue
            }
            if v == 0x09 || v >= 0x20 {
                currentText.unicodeScalars.append(scalars[i])
            }
            i += 1
        }

        if !currentText.isEmpty || !currentSpans.isEmpty || lines.isEmpty {
            commitLine()
        }
        return lines
    }
}

/// Interactive pseudo-terminal shell session isolated in its own POSIX session/process group.
/// Uses DispatchSourceRead for zero idle CPU and flushes ring-buffered snapshots at ~18 Hz.
public final class PTYSession: @unchecked Sendable {
    public let id: String
    public let title: String
    public let shellPath: String
    public let cwd: String
    public let maxBufferBytes: Int

    private let lock = NSLock()
    private let queue: DispatchQueue
    private var pid: pid_t = -1
    private var masterFD: Int32 = -1
    private var ringBuffer = Data()
    private var readSource: DispatchSourceRead?
    private var waitTimer: DispatchSourceTimer?
    private var pendingFlushWork: DispatchWorkItem?
    private var lastFlushNs: UInt64 = 0
    private var stopped = false
    private var exitedCode: Int32?

    public var onOutputSnapshot: (@Sendable (String) -> Void)?
    public var onExit: (@Sendable (Int32) -> Void)?

    public init(
        id: String = UUID().uuidString,
        title: String? = nil,
        shellPath: String,
        cwd: String,
        rows: Int = 24,
        cols: Int = 80,
        maxBufferBytes: Int = 2_097_152
    ) {
        self.id = id
        self.shellPath = shellPath
        self.title = title ?? URL(fileURLWithPath: shellPath).lastPathComponent
        self.cwd = cwd
        self.maxBufferBytes = max(65_536, maxBufferBytes)
        self.queue = DispatchQueue(label: "dev.ollamac.pty.\(id)", qos: .userInitiated)
        _ = rows
        _ = cols
    }

    deinit {
        stop(graceMs: 200)
    }

    public var isRunning: Bool {
        lock.lock()
        let p = pid
        let done = exitedCode != nil || stopped
        lock.unlock()
        if done || p <= 0 { return false }
        return ollamac_proc_pid_is_alive(p) != 0
    }

    public func start(rows: Int = 24, cols: Int = 80) throws {
        lock.lock()
        guard pid <= 0 && !stopped else {
            lock.unlock()
            return
        }
        lock.unlock()

        var spawnedPID: pid_t = -1
        var spawnedMaster: Int32 = -1
        let envPairs = CommandRunner.mergedEnvironmentStrings()
        let rc = CommandRunner.withCStringArray(envPairs) { envPtr in
            shellPath.withCString { shPtr in
                cwd.withCString { cwdPtr in
                    ollamac_proc_spawn_pty(shPtr, cwdPtr, envPtr, Int32(rows), Int32(cols), &spawnedPID, &spawnedMaster)
                }
            }
        }
        guard rc == 0, spawnedPID > 0, spawnedMaster >= 0 else {
            throw CommandRunnerError.spawnFailed("PTY \(shellPath)")
        }

        lock.lock()
        self.pid = spawnedPID
        self.masterFD = spawnedMaster
        lock.unlock()

        ActiveProcessRegistry.shared.register(self)

        let src = DispatchSource.makeReadSource(fileDescriptor: spawnedMaster, queue: queue)
        src.setEventHandler { [weak self] in
            self?.drainMaster()
        }
        src.setCancelHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let fd = self.masterFD
            self.masterFD = -1
            self.lock.unlock()
            if fd >= 0 {
                close(fd)
            }
        }
        lock.lock()
        self.readSource = src
        lock.unlock()
        src.resume()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.15)
        timer.setEventHandler { [weak self] in
            self?.checkExit()
        }
        lock.lock()
        self.waitTimer = timer
        lock.unlock()
        timer.resume()
    }

    public func sendInput(_ text: String) {
        sendData(Data(text.utf8))
    }

    public func sendData(_ data: Data) {
        lock.lock()
        let fd = masterFD
        let active = !stopped && exitedCode == nil
        lock.unlock()
        guard active, fd >= 0, !data.isEmpty else { return }

        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let n = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if n > 0 {
                    offset += n
                } else if errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    public func resize(rows: Int, cols: Int) {
        lock.lock()
        let fd = masterFD
        lock.unlock()
        guard fd >= 0, rows > 0, cols > 0 else { return }
        _ = ollamac_proc_pty_resize(fd, Int32(rows), Int32(cols))
    }

    public func clearBuffer() {
        lock.lock()
        ringBuffer.removeAll(keepingCapacity: true)
        let cb = onOutputSnapshot
        lock.unlock()
        cb?("")
    }

    public func snapshot() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: ringBuffer, as: UTF8.self)
    }

    public func stop(graceMs: Int32 = 300) {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        let p = pid
        let src = readSource; readSource = nil
        let tim = waitTimer; waitTimer = nil
        let flush = pendingFlushWork; pendingFlushWork = nil
        lock.unlock()

        ActiveProcessRegistry.shared.unregisterPTY(id: id)
        flush?.cancel()
        tim?.cancel()
        src?.cancel()
        if p > 0 {
            _ = ollamac_proc_terminate_pgid(p, graceMs)
        }
    }

    private func drainMaster() {
        lock.lock()
        let fd = masterFD
        lock.unlock()
        guard fd >= 0 else { return }

        var buf = [UInt8](repeating: 0, count: 16_384)
        var gotData = false
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                gotData = true
                lock.lock()
                ringBuffer.append(Data(bytes: buf, count: n))
                if ringBuffer.count > maxBufferBytes {
                    ringBuffer.removeSubrange(0..<(ringBuffer.count - maxBufferBytes))
                }
                lock.unlock()
                if n < buf.count { break }
            } else if n == 0 {
                checkExit()
                break
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK { break }
                if errno == EINTR { continue }
                checkExit()
                break
            }
        }

        if gotData {
            scheduleFlush()
        }
    }

    private func scheduleFlush() {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let intervalNs: UInt64 = 55_000_000

        lock.lock()
        guard let cb = onOutputSnapshot, !stopped else {
            lock.unlock()
            return
        }
        if nowNs - lastFlushNs >= intervalNs {
            lastFlushNs = nowNs
            let snap = String(decoding: ringBuffer, as: UTF8.self)
            lock.unlock()
            cb(snap)
            return
        }
        if pendingFlushWork == nil {
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.pendingFlushWork = nil
                guard !self.stopped, let cb = self.onOutputSnapshot else {
                    self.lock.unlock()
                    return
                }
                self.lastFlushNs = DispatchTime.now().uptimeNanoseconds
                let snap = String(decoding: self.ringBuffer, as: UTF8.self)
                self.lock.unlock()
                cb(snap)
            }
            pendingFlushWork = item
            lock.unlock()
            queue.asyncAfter(deadline: .now() + .milliseconds(55), execute: item)
        } else {
            lock.unlock()
        }
    }

    private func checkExit() {
        lock.lock()
        let p = pid
        if exitedCode != nil || stopped || p <= 0 {
            lock.unlock()
            return
        }
        lock.unlock()

        var code: Int32 = 0
        let res = ollamac_proc_wait_pid_noblock(p, &code)
        if res == 0 { return }
        let finalCode: Int32 = (res == 1) ? code : -1

        lock.lock()
        guard exitedCode == nil else {
            lock.unlock()
            return
        }
        exitedCode = finalCode
        let finalSnap = String(decoding: ringBuffer, as: UTF8.self)
        let outCB = onOutputSnapshot
        let exitCB = onExit
        let src = readSource; readSource = nil
        let tim = waitTimer; waitTimer = nil
        let flush = pendingFlushWork; pendingFlushWork = nil
        lock.unlock()

        ActiveProcessRegistry.shared.unregisterPTY(id: id)
        flush?.cancel()
        tim?.cancel()
        src?.cancel()
        outCB?(finalSnap)
        exitCB?(finalCode)
    }
}
