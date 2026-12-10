import AppKit
import OllamaKit
import Quartz
import SwiftUI

private extension NSToolbarItem.Identifier {
    static let ollamacModelPicker = NSToolbarItem.Identifier("OllaMac.toolbar.modelPicker")
    static let ollamacManageModels = NSToolbarItem.Identifier("OllaMac.toolbar.manageModels")
    static let ollamacSettings = NSToolbarItem.Identifier("OllaMac.toolbar.settings")
}

@MainActor
final class MainWindowController: NSWindowController, NSToolbarDelegate {
    let splitViewController: SplitViewController
    private let processManager: OllamaProcessManager
    private let chatController: ChatController
    private let onOpenModels: () -> Void
    private let onOpenSettings: () -> Void

    init(
        processManager: OllamaProcessManager,
        chatController: ChatController,
        settingsStore: OllamaSettingsStore,
        onOpenModels: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onRestartOllama: @escaping () -> Void,
        onFocusSearch: @escaping () -> Void
    ) {
        self.processManager = processManager
        self.chatController = chatController
        self.onOpenModels = onOpenModels
        self.onOpenSettings = onOpenSettings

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
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "OllaMac"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = false
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 780, height: 540)
        window.isReleasedWhenClosed = false
        window.contentViewController = splitVC

        super.init(window: window)

        let toolbar = NSToolbar(identifier: "OllaMacMainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar

        let frameRestored = window.setFrameUsingName("OllaMacMainWindow")
        if !frameRestored {
            window.setContentSize(NSSize(width: 1040, height: 720))
            window.center()
            splitVC.splitView.setPosition(260, ofDividerAt: 0)
        }
        window.setFrameAutosaveName("OllaMacMainWindow")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func toggleSidebar() {
        splitViewController.toggleSidebar(nil)
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .toggleSidebar,
            .sidebarTrackingSeparator,
            .ollamacModelPicker,
            .flexibleSpace,
            .ollamacManageModels,
            .ollamacSettings
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case .ollamacModelPicker:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Model"
            item.paletteLabel = "Model"
            let pickerView = ModelPickerToolbarView(
                processManager: processManager,
                chatController: chatController,
                onOpenModels: onOpenModels
            )
            let hosting = NSHostingView(rootView: pickerView)
            if #available(macOS 13.0, *) {
                hosting.sizingOptions = [.intrinsicContentSize]
            }
            hosting.translatesAutoresizingMaskIntoConstraints = false
            hosting.setContentHuggingPriority(.required, for: .horizontal)
            hosting.setContentHuggingPriority(.required, for: .vertical)
            hosting.setFrameSize(hosting.fittingSize)
            item.view = hosting
            return item

        case .ollamacManageModels:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Models"
            item.paletteLabel = "Models"
            item.toolTip = "Manage Models (⇧⌘M)"
            item.isBordered = true
            item.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Manage Models")
            item.target = self
            item.action = #selector(toolbarModelsClicked(_:))
            return item

        case .ollamacSettings:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Settings"
            item.paletteLabel = "Settings"
            item.toolTip = "Settings (⌘,)"
            item.isBordered = true
            item.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")
            item.target = self
            item.action = #selector(toolbarSettingsClicked(_:))
            return item

        default:
            return nil
        }
    }

    @objc private func toolbarModelsClicked(_ sender: Any?) {
        onOpenModels()
    }

    @objc private func toolbarSettingsClicked(_ sender: Any?) {
        onOpenSettings()
    }

    // MARK: - Quick Look Panel Control

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = QuickLookPreviewManager.shared
        panel.delegate = QuickLookPreviewManager.shared
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    }
}
