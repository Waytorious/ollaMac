import COllamaProc
import Foundation

/// Manages the lifecycle of the local `ollama serve` process on behalf of OllaMac.
@MainActor
public final class OllamaProcessManager: ObservableObject {
    public enum ServiceState: Equatable {
        case stopped
        case starting
        case running(pid: Int32, version: String, binaryPath: String)
        case failed(message: String, logs: String)
    }

    @Published public private(set) var state: ServiceState = .stopped

    public private(set) var host: String

    private var supervisor: OpaquePointer?
    private var startupTask: Task<Void, Never>?
    private let session: URLSession

    public init(host: String = "127.0.0.1:11434") {
        self.host = host
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        config.timeoutIntervalForResource = 2.0
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
        self.supervisor = ollamac_supervisor_create()
    }

    deinit {
        if let sup = supervisor {
            ollamac_supervisor_destroy(sup)
        }
    }

    /// Starts Ollama immediately (stopping any pre-existing Ollama instances first)
    /// and waits until `/api/version` responds cleanly.
    public func start(
        binaryOverride: String? = nil,
        watchdogPathOverride: String? = nil,
        extraEnvironment: [String] = []
    ) async {
        startupTask?.cancel()
        startupTask = nil

        guard let sup = supervisor else {
            state = .failed(message: "Failed to initialize Ollama supervisor.", logs: "")
            return
        }

        state = .starting

        let hostValue = self.host
        let watchdogPath = watchdogPathOverride ?? Self.discoverWatchdogPath()

        let startResult: Result<String, StartupFailure> = await Task.detached(priority: .userInitiated) {
            var errBuf = [CChar](repeating: 0, count: 1024)
            let rc: Int32 = withOptionalCString(binaryOverride) { binPtr in
                withOptionalCString(watchdogPath) { wdPtr in
                    hostValue.withCString { hostPtr in
                        withCStringArray(extraEnvironment) { envPtr in
                            var opts = ollamac_start_options_t(
                                binary_path: binPtr,
                                watchdog_path: wdPtr,
                                host: hostPtr,
                                args: nil,
                                extra_env: envPtr,
                                terminate_existing_first: 1,
                                kill_grace_ms: 2000
                            )
                            return ollamac_supervisor_start(sup, &opts, &errBuf, errBuf.count)
                        }
                    }
                }
            }

            if rc != 0 {
                let message = String(cString: errBuf)
                return .failure(StartupFailure(message: message.isEmpty ? "Failed to start Ollama." : message))
            }

            var pathBuf = [CChar](repeating: 0, count: Int(PATH_MAX))
            if ollamac_supervisor_resolved_binary(sup, &pathBuf, pathBuf.count) == 0 {
                return .success(String(cString: pathBuf))
            }
            return .success("ollama")
        }.value

        let resolvedBinary: String
        switch startResult {
        case .success(let path):
            resolvedBinary = path
        case .failure(let err):
            state = .failed(message: err.message, logs: recentLogs())
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            await self.pollUntilReady(resolvedBinary: resolvedBinary)
        }
        startupTask = task
        await task.value
    }

    public func start(serverSettings: OllamaServerSettings, watchdogPathOverride: String? = nil) async {
        self.host = serverSettings.effectiveHost
        let override = serverSettings.binaryPathOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        await start(
            binaryOverride: override.isEmpty ? nil : override,
            watchdogPathOverride: watchdogPathOverride,
            extraEnvironment: serverSettings.environmentOverrides()
        )
    }

    /// Stops the supervised Ollama process group and sweeps any remaining Ollama processes.
    public func stop() {
        startupTask?.cancel()
        startupTask = nil

        if let sup = supervisor {
            ollamac_supervisor_stop(sup, 1)
        }
        state = .stopped
    }

    /// Returns up to the most recent 64 KB of Ollama stdout/stderr logs.
    public func recentLogs() -> String {
        guard let sup = supervisor else {
            return ""
        }
        var buf = [CChar](repeating: 0, count: 64 * 1024)
        let written = ollamac_supervisor_copy_logs(sup, &buf, buf.count)
        if written == 0 {
            return ""
        }
        return String(cString: buf)
    }

    nonisolated public static func discoverOllamaBinary(overridePath: String? = nil) -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let rc = withOptionalCString(overridePath) { ptr in
            ollamac_proc_find_binary(ptr, &buf, buf.count)
        }
        guard rc == 0 else { return nil }
        return String(cString: buf)
    }

    nonisolated public static func runningOllamaProcessCount() -> Int {
        Int(ollamac_proc_count_running_ollama())
    }

    nonisolated public static func discoverWatchdogPath() -> String? {
        let fm = FileManager.default
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/ollama-watchdog")
            .path
        if fm.isExecutableFile(atPath: bundled) {
            return bundled
        }

        if let arg0 = CommandLine.arguments.first {
            let argURL = URL(fileURLWithPath: arg0).standardizedFileURL
            let sibling = argURL.deletingLastPathComponent().appendingPathComponent("OllamaWatchdog").path
            if fm.isExecutableFile(atPath: sibling) {
                return sibling
            }
            let siblingLower = argURL.deletingLastPathComponent().appendingPathComponent("ollama-watchdog").path
            if fm.isExecutableFile(atPath: siblingLower) {
                return siblingLower
            }
        }

        return nil
    }

    private func pollUntilReady(resolvedBinary: String) async {
        guard let sup = supervisor else { return }
        guard let url = URL(string: "http://\(host)/api/version") else {
            state = .failed(message: "Invalid Ollama host: \(host)", logs: recentLogs())
            return
        }

        let delaysNs: [UInt64] = [
            15_000_000,
            30_000_000,
            60_000_000,
            120_000_000,
            200_000_000
        ]
        let deadline = Date().addingTimeInterval(15.0)
        var attempt = 0
        var lastProbeError = "no response"

        while !Task.isCancelled && Date() < deadline {
            if ollamac_supervisor_is_running(sup) == 0 {
                let exitCode = ollamac_supervisor_last_exit_status(sup)
                state = .failed(
                    message: "Ollama exited unexpectedly (status \(exitCode)).",
                    logs: recentLogs()
                )
                return
            }

            switch await fetchVersion(from: url) {
            case .success(let version):
                let pid = Int32(ollamac_supervisor_pid(sup))
                state = .running(pid: pid, version: version, binaryPath: resolvedBinary)
                return
            case .failure(let err):
                lastProbeError = err.message
            }

            let delay = delaysNs[min(attempt, delaysNs.count - 1)]
            attempt += 1
            try? await Task.sleep(nanoseconds: delay)
        }

        if Task.isCancelled {
            return
        }

        state = .failed(
            message: "Timed out waiting for Ollama API at http://\(host) (\(lastProbeError)).",
            logs: recentLogs()
        )
    }

    private func fetchVersion(from url: URL) async -> Result<String, StartupFailure> {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 1.5

        do {
            let (data, response) = try await performDataRequest(request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(StartupFailure(message: "non-HTTP response"))
            }
            guard http.statusCode == 200 else {
                return .failure(StartupFailure(message: "HTTP \(http.statusCode)"))
            }
            let decoded = try JSONDecoder().decode(VersionResponse.self, from: data)
            return .success(decoded.version)
        } catch {
            return .failure(StartupFailure(message: error.localizedDescription))
        }
    }

    private func performDataRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let taskBox = DataTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let data, let response else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                        return
                    }
                    continuation.resume(returning: (data, response))
                }
                taskBox.storeAndStart(task)
            }
        } onCancel: {
            taskBox.cancel()
        }
    }
}

private final class DataTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false

    func storeAndStart(_ task: URLSessionDataTask) {
        lock.lock()
        let shouldCancel = cancelled
        self.task = task
        lock.unlock()

        if shouldCancel {
            task.cancel()
        } else {
            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let currentTask = task
        lock.unlock()
        currentTask?.cancel()
    }
}

private struct VersionResponse: Decodable {
    let version: String
}

private struct StartupFailure: Error {
    let message: String
}

private func withOptionalCString<R>(_ string: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
    if let string, !string.isEmpty {
        return string.withCString(body)
    }
    return body(nil)
}

private func withCStringArray<R>(
    _ strings: [String],
    _ body: (UnsafePointer<UnsafePointer<CChar>?>?) -> R
) -> R {
    if strings.isEmpty {
        return body(nil)
    }
    var ptrs: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    ptrs.append(nil)
    defer {
        for ptr in ptrs where ptr != nil {
            free(ptr)
        }
    }
    return ptrs.withUnsafeBufferPointer { buf in
        buf.baseAddress?.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: ptrs.count) { typed in
            body(typed)
        } ?? body(nil)
    }
}
