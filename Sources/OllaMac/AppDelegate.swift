import AppKit
import Combine
import OllamaKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settingsStore: OllamaSettingsStore
    private let chatStore: ChatStore
    private let processManager: OllamaProcessManager
    private let chatController: ChatController

    private var mainWindowController: MainWindowController?
    private var settingsWindowController: SettingsWindowController?
    private var modelManagerWindow: NSWindow?
    private var stateCancellable: AnyCancellable?
    private var signalSources: [DispatchSourceSignal] = []
    private var didStop = false

    override init() {
        let settings = OllamaSettingsStore()
        self.settingsStore = settings

        let dbPath = ChatStore.defaultDatabaseURL().path
        let store: ChatStore
        do {
            store = try ChatStore(path: dbPath)
        } catch {
            // Fallback to in-memory store if Application Support cannot be written.
            store = try! ChatStore(path: ":memory:")
        }
        self.chatStore = store

        let host = settings.server.effectiveHost
        self.processManager = OllamaProcessManager(host: host)
        self.chatController = ChatController(
            store: store,
            client: OllamaClient(host: host),
            attachmentProcessor: AttachmentProcessor(),
            settingsStore: settings
        )
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppearanceManager.apply(settingsStore.appearance)
        installSignalHandlers()
        observeProcessState()
        startManagedOllama()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()

        let mainWC = MainWindowController(
            processManager: processManager,
            chatController: chatController,
            settingsStore: settingsStore,
            onOpenModels: { [weak self] in self?.openModelManager() },
            onOpenSettings: { [weak self] in self?.openSettings() },
            onNewChat: { [weak self] in self?.newChatAction(nil) },
            onRestartOllama: { [weak self] in self?.restartManagedOllama() },
            onFocusSearch: { NotificationCenter.default.post(name: .ollamacFocusSearch, object: nil) }
        )
        self.mainWindowController = mainWC
        showMainWindow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        ActiveProcessRegistry.shared.stopAll()
        stopOllamaOnce()
    }

    private func showMainWindow() {
        mainWindowController?.showWindow(nil)
        mainWindowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Ollama Lifecycle

    private func startManagedOllama() {
        let serverSettings = settingsStore.server
        chatController.updateClientHost(serverSettings.effectiveHost)
        Task { @MainActor in
            await processManager.start(serverSettings: serverSettings)
        }
    }

    private func restartManagedOllama() {
        processManager.stop()
        startManagedOllama()
    }

    private func stopOllamaOnce() {
        guard !didStop else { return }
        didStop = true
        chatController.stopAllGenerations()
        chatController.cancelPull()
        processManager.stop()
    }

    private func observeProcessState() {
        stateCancellable = processManager.$state
            .removeDuplicates()
            .sink { [weak self] newState in
                guard let self else { return }
                if case .running = newState {
                    Task { @MainActor in
                        await self.chatController.refreshModels()
                    }
                }
            }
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

    // MARK: - Windows & Sheets

    @objc private func openSettingsMenuAction(_ sender: Any?) {
        openSettings()
    }

    private func openSettings() {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(
                settingsStore: settingsStore,
                processManager: processManager,
                chatController: chatController,
                onRestartOllama: { [weak self] in
                    self?.restartManagedOllama()
                }
            )
        }
        settingsWindowController?.showAndFocus()
    }

    @objc private func openModelsMenuAction(_ sender: Any?) {
        openModelManager()
    }

    private func openModelManager() {
        showMainWindow()
        guard let parentWindow = mainWindowController?.window else { return }
        if let existing = modelManagerWindow {
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let sheetWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 500),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let managerView = ModelManagerView(chatController: chatController) { [weak self, weak sheetWindow] in
            guard let self, let sheetWindow else { return }
            parentWindow.endSheet(sheetWindow)
            self.modelManagerWindow = nil
        }
        sheetWindow.contentViewController = NSHostingController(rootView: managerView)
        self.modelManagerWindow = sheetWindow

        parentWindow.beginSheet(sheetWindow) { [weak self] _ in
            self?.modelManagerWindow = nil
        }
    }

    // MARK: - Menu Actions

    @objc private func showMainWindowAction(_ sender: Any?) {
        showMainWindow()
    }

    @objc private func newChatAction(_ sender: Any?) {
        showMainWindow()
        if chatController.activeMode == .code {
            let currentWorkspace: String
            if let selId = chatController.selectedConversationId,
               let conv = chatController.conversations.first(where: { $0.id == selId }),
               conv.mode == .code {
                currentWorkspace = conv.workspacePath
            } else {
                currentWorkspace = ""
            }
            _ = chatController.createNewConversation(mode: .code, workspacePath: currentWorkspace)
        } else {
            _ = chatController.createNewConversation(mode: .chat)
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .ollamacFocusComposer, object: nil)
        }
    }

    @objc private func exportChatAction(_ sender: Any?) {
        showMainWindow()
        guard let convId = chatController.selectedConversationId else { return }
        ConversationExporter.exportConversation(id: convId, controller: chatController)
    }

    @objc private func focusSearchAction(_ sender: Any?) {
        showMainWindow()
        if let responder = mainWindowController?.window?.firstResponder as? NSView,
           responder.className.contains("CodeEditorTextView") {
            NotificationCenter.default.post(name: .ollamacFindInEditor, object: nil)
            return
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .ollamacFocusSearch, object: nil)
        }
    }

    @objc private func saveActiveEditorAction(_ sender: Any?) {
        NotificationCenter.default.post(name: .ollamacSaveEditor, object: nil)
    }

    @objc private func toggleSidebarAction(_ sender: Any?) {
        showMainWindow()
        mainWindowController?.toggleSidebar()
    }

    @objc private func stopGeneratingAction(_ sender: Any?) {
        chatController.stopGenerating()
    }

    @objc private func togglePinAction(_ sender: Any?) {
        guard let convId = chatController.selectedConversationId else { return }
        chatController.togglePin(id: convId)
    }

    @objc private func toggleWebAccessAction(_ sender: Any?) {
        chatController.toggleWebAccessForSelectedConversation()
    }

    @objc private func refreshModelsAction(_ sender: Any?) {
        Task { @MainActor in
            await chatController.refreshModels()
        }
    }

    @objc private func restartOllamaAction(_ sender: Any?) {
        restartManagedOllama()
    }

    @objc private func setAppearanceSystem(_ sender: Any?) {
        settingsStore.appearance = .system
        AppearanceManager.apply(.system)
    }

    @objc private func setAppearanceLight(_ sender: Any?) {
        settingsStore.appearance = .light
        AppearanceManager.apply(.light)
    }

    @objc private func setAppearanceDark(_ sender: Any?) {
        settingsStore.appearance = .dark
        AppearanceManager.apply(.dark)
    }

    // MARK: - Native Menu Bar

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "About OllaMac", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""))
        appMenu.addItem(NSMenuItem.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsMenuAction(_:)), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(NSMenuItem(title: "Hide OllaMac", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""))
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(NSMenuItem(title: "Quit OllaMac", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu

        // File Menu
        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "File")
        let newChatItem = NSMenuItem(title: "New Chat", action: #selector(newChatAction(_:)), keyEquivalent: "n")
        newChatItem.target = self
        fileMenu.addItem(newChatItem)
        let saveFileItem = NSMenuItem(title: "Save File", action: #selector(saveActiveEditorAction(_:)), keyEquivalent: "s")
        saveFileItem.target = self
        fileMenu.addItem(saveFileItem)
        let exportItem = NSMenuItem(title: "Export Chat…", action: #selector(exportChatAction(_:)), keyEquivalent: "E")
        exportItem.keyEquivalentModifierMask = [.command, .shift]
        exportItem.target = self
        fileMenu.addItem(exportItem)
        fileMenu.addItem(NSMenuItem.separator())
        fileMenu.addItem(NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        fileMenuItem.submenu = fileMenu

        // Edit Menu
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(redoItem)
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenu.addItem(NSMenuItem.separator())
        let findItem = NSMenuItem(title: "Search Conversations", action: #selector(focusSearchAction(_:)), keyEquivalent: "f")
        findItem.target = self
        editMenu.addItem(findItem)
        editMenuItem.submenu = editMenu

        // View Menu
        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: "View")
        let toggleSidebarItem = NSMenuItem(title: "Toggle Sidebar", action: #selector(toggleSidebarAction(_:)), keyEquivalent: "s")
        toggleSidebarItem.keyEquivalentModifierMask = [.command, .control]
        toggleSidebarItem.target = self
        viewMenu.addItem(toggleSidebarItem)
        viewMenu.addItem(NSMenuItem.separator())

        let appearanceMenuItem = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        let appearanceSubmenu = NSMenu(title: "Appearance")
        let sysItem = NSMenuItem(title: "System", action: #selector(setAppearanceSystem(_:)), keyEquivalent: "")
        sysItem.target = self
        let lightItem = NSMenuItem(title: "Light", action: #selector(setAppearanceLight(_:)), keyEquivalent: "")
        lightItem.target = self
        let darkItem = NSMenuItem(title: "Dark", action: #selector(setAppearanceDark(_:)), keyEquivalent: "")
        darkItem.target = self
        appearanceSubmenu.addItem(sysItem)
        appearanceSubmenu.addItem(lightItem)
        appearanceSubmenu.addItem(darkItem)
        appearanceMenuItem.submenu = appearanceSubmenu
        viewMenu.addItem(appearanceMenuItem)
        viewMenuItem.submenu = viewMenu

        // Models Menu
        let modelsMenuItem = NSMenuItem()
        mainMenu.addItem(modelsMenuItem)
        let modelsMenu = NSMenu(title: "Models")
        let manageItem = NSMenuItem(title: "Manage Models…", action: #selector(openModelsMenuAction(_:)), keyEquivalent: "M")
        manageItem.keyEquivalentModifierMask = [.command, .shift]
        manageItem.target = self
        modelsMenu.addItem(manageItem)
        let refreshItem = NSMenuItem(title: "Refresh Models", action: #selector(refreshModelsAction(_:)), keyEquivalent: "r")
        refreshItem.target = self
        modelsMenu.addItem(refreshItem)
        modelsMenu.addItem(NSMenuItem.separator())
        let restartItem = NSMenuItem(title: "Restart Ollama Server", action: #selector(restartOllamaAction(_:)), keyEquivalent: "")
        restartItem.target = self
        modelsMenu.addItem(restartItem)
        modelsMenuItem.submenu = modelsMenu

        // Chat Menu
        let chatMenuItem = NSMenuItem()
        mainMenu.addItem(chatMenuItem)
        let chatMenu = NSMenu(title: "Chat")
        let pinItem = NSMenuItem(title: "Pin Conversation", action: #selector(togglePinAction(_:)), keyEquivalent: "P")
        pinItem.keyEquivalentModifierMask = [.command, .shift]
        pinItem.target = self
        chatMenu.addItem(pinItem)
        let webItem = NSMenuItem(title: "Toggle Web Access", action: #selector(toggleWebAccessAction(_:)), keyEquivalent: "W")
        webItem.keyEquivalentModifierMask = [.command, .shift]
        webItem.target = self
        chatMenu.addItem(webItem)
        chatMenu.addItem(NSMenuItem.separator())
        let stopItem = NSMenuItem(title: "Stop Generating", action: #selector(stopGeneratingAction(_:)), keyEquivalent: ".")
        stopItem.target = self
        chatMenu.addItem(stopItem)
        chatMenuItem.submenu = chatMenu

        // Window Menu
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        let mainWindowItem = NSMenuItem(title: "Main Window", action: #selector(showMainWindowAction(_:)), keyEquivalent: "0")
        mainWindowItem.target = self
        windowMenu.addItem(mainWindowItem)
        windowMenu.addItem(NSMenuItem.separator())
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenu.addItem(NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""))
        windowMenu.addItem(NSMenuItem.separator())
        windowMenu.addItem(NSMenuItem(title: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: ""))
        windowMenuItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }
}
