import AppKit
import OllamaKit
import Quartz
import SwiftUI

private extension NSToolbarItem.Identifier {
    static let ollamacSidebarActions = NSToolbarItem.Identifier("OllaMac.toolbar.sidebarActions")
    static let ollamacModelPicker = NSToolbarItem.Identifier("OllaMac.toolbar.modelPicker")
}

@MainActor
final class MainWindowController: NSWindowController, NSToolbarDelegate {
    let splitViewController: SplitViewController
    private let processManager: OllamaProcessManager
    private let chatController: ChatController
    private let onOpenModels: () -> Void
    private let onOpenSettings: () -> Void
    private var sidebarActionsContainer: NSView?
    private var sidebarActionsWidthConstraint: NSLayoutConstraint?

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

        splitVC.onSidebarCollapsedChanged = { [weak self] collapsed in
            self?.updateSidebarToolbarActions(isCollapsed: collapsed, animated: true)
        }
        if splitVC.isSidebarCollapsed {
            updateSidebarToolbarActions(isCollapsed: true, animated: false)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func toggleSidebar() {
        splitViewController.toggleSidebar(nil)
    }

    private func updateSidebarToolbarActions(isCollapsed: Bool, animated: Bool) {
        guard let container = sidebarActionsContainer,
              let widthConstraint = sidebarActionsWidthConstraint else {
            return
        }

        let targetAlpha: CGFloat = isCollapsed ? 0.0 : 1.0
        let targetWidth: CGFloat = isCollapsed ? 0.0 : 66.0

        if !animated {
            container.isHidden = isCollapsed
            container.alphaValue = targetAlpha
            widthConstraint.constant = targetWidth
            return
        }

        if !isCollapsed {
            container.isHidden = false
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            container.animator().alphaValue = targetAlpha
            widthConstraint.animator().constant = targetWidth
        }, completionHandler: { [weak self, weak container] in
            Task { @MainActor in
                if self?.splitViewController.isSidebarCollapsed == true {
                    container?.isHidden = true
                }
            }
        })
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .toggleSidebar,
            .ollamacSidebarActions,
            .sidebarTrackingSeparator,
            .ollamacModelPicker,
            .flexibleSpace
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
        case .ollamacSidebarActions:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Actions"
            item.paletteLabel = "Actions"

            let container = NSView()
            container.wantsLayer = true
            container.layer?.masksToBounds = true
            container.translatesAutoresizingMaskIntoConstraints = false

            let stack = NSStackView()
            stack.orientation = .horizontal
            stack.spacing = 2
            stack.translatesAutoresizingMaskIntoConstraints = false

            let modelsButton = makeSidebarToolbarButton(
                symbolName: "square.stack.3d.up",
                accessibilityLabel: "Manage Models",
                toolTip: "Manage Models (⇧⌘M)",
                action: #selector(toolbarModelsClicked(_:))
            )
            let settingsButton = makeSidebarToolbarButton(
                symbolName: "gearshape",
                accessibilityLabel: "Settings",
                toolTip: "Settings (⌘,)",
                action: #selector(toolbarSettingsClicked(_:))
            )
            stack.addArrangedSubview(modelsButton)
            stack.addArrangedSubview(settingsButton)
            container.addSubview(stack)

            let widthConstraint = container.widthAnchor.constraint(equalToConstant: 66)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                widthConstraint,
                container.heightAnchor.constraint(equalToConstant: 28)
            ])

            self.sidebarActionsContainer = container
            self.sidebarActionsWidthConstraint = widthConstraint
            item.view = container
            return item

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

        default:
            return nil
        }
    }

    private func makeSidebarToolbarButton(
        symbolName: String,
        accessibilityLabel: String,
        toolTip: String,
        action: Selector
    ) -> NSButton {
        let cfg = NSImage.SymbolConfiguration(pointSize: 16, weight: .regular, scale: .medium)
        let raw = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel) ?? NSImage()
        let img = raw.withSymbolConfiguration(cfg) ?? raw
        let btn = NSButton(image: img, target: self, action: action)
        btn.bezelStyle = .texturedRounded
        btn.isBordered = true
        btn.imageScaling = .scaleNone
        btn.toolTip = toolTip
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 32),
            btn.heightAnchor.constraint(equalToConstant: 28)
        ])
        return btn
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
