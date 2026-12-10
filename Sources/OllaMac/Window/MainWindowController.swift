import AppKit
import OllamaKit

@MainActor
final class MainWindowController: NSWindowController {
    let splitViewController: SplitViewController

    init(
        processManager: OllamaProcessManager,
        chatController: ChatController,
        settingsStore: OllamaSettingsStore,
        onOpenModels: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onRestartOllama: @escaping () -> Void,
        onFocusSearch: @escaping () -> Void
    ) {
        let splitVC = SplitViewController(
            processManager: processManager,
            chatController: chatController,
            settingsStore: settingsStore,
            onOpenModels: onOpenModels,
            onOpenSettings: onOpenSettings,
            onRestartOllama: onRestartOllama,
            onFocusSearch: onFocusSearch
        )
        self.splitViewController = splitVC

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "OllaMac"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 740, height: 480)
        window.isReleasedWhenClosed = false
        window.contentViewController = splitVC
        window.center()
        window.setFrameAutosaveName("OllaMacMainWindow")

        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func toggleSidebar() {
        splitViewController.toggleSidebar(nil)
    }
}
