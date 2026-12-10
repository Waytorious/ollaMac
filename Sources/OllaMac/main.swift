import AppKit
import SwiftUI
import OllamaKit

private struct Phase1SkeletonView: View {
    private let diagnostics = OllamaKitDiagnostics.current()

    private var architectureLabel: String {
        #if arch(arm64)
        return "arm64 (Apple Silicon)"
        #elseif arch(x86_64)
        return "x86_64 (Intel)"
        #else
        return "unknown"
        #endif
    }

    private var macOSVersionLabel: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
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
                    Text("Phase 1 Skeleton Ready")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Spacer()
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                DiagnosticRow(label: "Architecture", value: architectureLabel)
                DiagnosticRow(label: "Operating System", value: macOSVersionLabel)
                DiagnosticRow(label: "SQLite Engine", value: diagnostics.sqliteVersion)
                DiagnosticRow(label: "C++ Standard", value: "\(diagnostics.cppStandard)")
                DiagnosticRow(label: "COllamaProc ABI", value: "v\(diagnostics.procABIVersion)")
                DiagnosticRow(label: "CoreStream ABI", value: "v\(diagnostics.coreStreamABIVersion)")
            }

            Spacer()

            Text("Native macOS 12–15 Universal Build Pipeline Verified")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .padding(24)
        .frame(width: 640, height: 420)
        .background(Color(NSColor.windowBackgroundColor))
    }
}

private struct DiagnosticRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "OllaMac"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Phase1SkeletonView())
        window.center()
        window.makeKeyAndOrderFront(nil)

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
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

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
