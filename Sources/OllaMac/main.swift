import AppKit
import COllamaProc
import OllamaKit
import SwiftUI

private struct StatusView: View {
    @ObservedObject var processManager: OllamaProcessManager

    private var statusColor: Color {
        switch processManager.state {
        case .stopped:
            return .secondary
        case .starting:
            return .orange
        case .running:
            return .green
        case .failed:
            return .red
        }
    }

    private var statusTitle: String {
        switch processManager.state {
        case .stopped:
            return "Ollama Stopped"
        case .starting:
            return "Starting Ollama…"
        case .running(let pid, let version, _):
            return "Ollama Running (v\(version), PID \(pid))"
        case .failed(let message, _):
            return "Failed: \(message)"
        }
    }

    private var resolvedBinary: String {
        switch processManager.state {
        case .running(_, _, let binaryPath):
            return binaryPath
        default:
            return OllamaProcessManager.discoverOllamaBinary() ?? "Not found"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.20, green: 0.72, blue: 1.0),
                                    Color(red: 0.00, green: 0.48, blue: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 52, height: 52)

                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(.white)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("OllaMac")
                        .font(.system(size: 24, weight: .bold))
                    HStack(spacing: 7) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 9, height: 9)
                        Text(statusTitle)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                Button("Restart Ollama") {
                    Task { @MainActor in
                        processManager.stop()
                        await processManager.start()
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 9) {
                StatusRow(label: "Ollama Binary", value: resolvedBinary)
                StatusRow(label: "Ollama Host", value: processManager.host)
            }

            if case .failed(_, let logs) = processManager.state, !logs.isEmpty {
                ScrollView {
                    Text(logs)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .selectableTextIfAvailable()
                }
                .frame(height: 80)
                .padding(8)
                .background(Color(NSColor.textBackgroundColor))
                .cornerRadius(8)
            }

            Spacer()

            Text("Ollama stops automatically when you quit OllaMac.")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .padding(24)
        .frame(width: 600, height: 320)
        .background(Color(NSColor.windowBackgroundColor))
    }
}

private struct StatusRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .selectableTextIfAvailable()
        }
    }
}

private extension View {
    @ViewBuilder
    func selectableTextIfAvailable() -> some View {
        if #available(macOS 12.0, *) {
            self.textSelection(.enabled)
        } else {
            self
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let processManager = OllamaProcessManager()
    private var window: NSWindow?
    private var signalSources: [DispatchSourceSignal] = []
    private var didStop = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        installSignalHandlers()
        Task { @MainActor in
            await processManager.start()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 320),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "OllaMac"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: StatusView(processManager: processManager))
        window.center()
        window.makeKeyAndOrderFront(nil)

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopOllamaOnce()
    }

    private func stopOllamaOnce() {
        guard !didStop else { return }
        didStop = true
        processManager.stop()
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.stopOllamaOnce()
                NSApp.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)

        let appMenu = NSMenu()
        let quitItem = NSMenuItem(
            title: "Quit OllaMac",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu

        NSApp.mainMenu = mainMenu
    }
}

atexit {
    _ = ollamac_proc_terminate_all_ollama(2000, 0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    app.run()
}
