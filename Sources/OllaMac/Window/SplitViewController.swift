import AppKit
import OllamaKit
import SwiftUI

@MainActor
final class SplitViewController: NSSplitViewController {
    private let sidebarItem: NSSplitViewItem
    private let chatItem: NSSplitViewItem
    private var collapseObservation: NSKeyValueObservation?
    var onSidebarCollapsedChanged: ((Bool) -> Void)?

    var isSidebarCollapsed: Bool {
        sidebarItem.isCollapsed
    }

    init(
        processManager: OllamaProcessManager,
        chatController: ChatController,
        settingsStore: OllamaSettingsStore,
        onOpenModels: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onRestartOllama: @escaping () -> Void,
        onFocusSearch: @escaping () -> Void
    ) {
        let sidebarRoot = SidebarView(chatController: chatController)
        let sidebarHost = NSHostingController(rootView: sidebarRoot)
        if #available(macOS 13.0, *) {
            sidebarHost.sizingOptions = []
        }
        sidebarHost.view.wantsLayer = true
        sidebarHost.view.layer?.backgroundColor = NSColor.clear.cgColor
        self.sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarHost)
        self.sidebarItem.minimumThickness = 230
        self.sidebarItem.maximumThickness = 360
        self.sidebarItem.canCollapse = true
        self.sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        self.sidebarItem.titlebarSeparatorStyle = .none

        let detailRoot = DetailContainerView(
            processManager: processManager,
            chatController: chatController,
            settingsStore: settingsStore,
            onOpenModels: onOpenModels,
            onOpenSettings: onOpenSettings,
            onRestartOllama: onRestartOllama
        )
        let chatHost = NSHostingController(rootView: detailRoot)
        if #available(macOS 13.0, *) {
            chatHost.sizingOptions = []
        }
        self.chatItem = NSSplitViewItem(viewController: chatHost)
        self.chatItem.minimumThickness = 420
        self.chatItem.holdingPriority = NSLayoutConstraint.Priority(249)
        self.chatItem.titlebarSeparatorStyle = .line

        super.init(nibName: nil, bundle: nil)

        let _ = onFocusSearch
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        addSplitViewItem(sidebarItem)
        addSplitViewItem(chatItem)

        collapseObservation = sidebarItem.observe(\.isCollapsed, options: [.new]) { [weak self] _, change in
            let collapsed = change.newValue ?? false
            Task { @MainActor [weak self] in
                self?.onSidebarCollapsedChanged?(collapsed)
            }
        }
    }

    override func toggleSidebar(_ sender: Any?) {
        super.toggleSidebar(sender)
    }
}

private struct DetailContainerView: View {
    @ObservedObject var processManager: OllamaProcessManager
    @ObservedObject var chatController: ChatController
    @ObservedObject var settingsStore: OllamaSettingsStore
    let onOpenModels: () -> Void
    let onOpenSettings: () -> Void
    let onRestartOllama: () -> Void

    @StateObject private var codeWorkspaceState = CodeWorkspaceState()
    @StateObject private var terminalManager = TerminalManager()

    var body: some View {
        Group {
            if chatController.activeMode == .code {
                CodeWorkspaceView(
                    processManager: processManager,
                    chatController: chatController,
                    settingsStore: settingsStore,
                    workspaceState: codeWorkspaceState,
                    terminalManager: terminalManager,
                    onOpenModels: onOpenModels,
                    onOpenSettings: onOpenSettings,
                    onRestartOllama: onRestartOllama
                )
            } else {
                ChatPaneView(
                    processManager: processManager,
                    chatController: chatController,
                    settingsStore: settingsStore,
                    onOpenModels: onOpenModels,
                    onOpenSettings: onOpenSettings,
                    onRestartOllama: onRestartOllama
                )
            }
        }
        .onAppear {
            terminalManager.bind(to: chatController)
        }
    }
}
