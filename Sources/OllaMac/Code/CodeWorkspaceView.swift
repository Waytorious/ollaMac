import AppKit
import OllamaKit
import SwiftUI

struct CodeWorkspaceView: View {
    @ObservedObject var processManager: OllamaProcessManager
    @ObservedObject var chatController: ChatController
    @ObservedObject var settingsStore: OllamaSettingsStore
    @ObservedObject var workspaceState: CodeWorkspaceState
    @ObservedObject var terminalManager: TerminalManager
    let onOpenModels: () -> Void
    let onOpenSettings: () -> Void
    let onRestartOllama: () -> Void

    @State private var dragStartFilesWidth: CGFloat?
    @State private var dragStartChatWidth: CGFloat?
    @State private var dragStartTerminalHeight: CGFloat?
    @State private var activeCheckpointCount: Int = 0

    private var selectedConversation: ConversationRecord? {
        guard let id = chatController.selectedConversationId else { return nil }
        return chatController.conversations.first(where: { $0.id == id && $0.mode == .code })
    }

    private var workspacePath: String {
        selectedConversation?.workspacePath ?? ""
    }

    private var gitStatus: GitWorkspaceStatus {
        guard let convId = selectedConversation?.id else { return .notARepo }
        return chatController.workspaceGitStatusByConversationId[convId] ?? .notARepo
    }

    private var showNonToolWarning: Bool {
        guard selectedConversation != nil,
              chatController.selectedModel != nil else {
            return false
        }
        return !chatController.activeCapabilities.supportsTools
    }

    var body: some View {
        VStack(spacing: 0) {
            codeHeaderBar

            Divider()
                .opacity(0.6)

            if let notice = workspaceState.editorNotice {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                    Text(notice)
                        .font(.system(size: 11.5))
                        .foregroundColor(Color(NSColor.labelColor))
                        .lineLimit(1)
                    Spacer()
                    Button(action: { workspaceState.editorNotice = nil }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color(NSColor.controlBackgroundColor))
                Divider().opacity(0.4)
            }

            if selectedConversation == nil {
                emptyCodeSessionView
            } else {
                ideSplitBody
            }
        }
        .background(AppTheme.chatBackground)
        .onAppear {
            workspaceState.syncWorkspace(path: workspacePath)
            terminalManager.bind(to: chatController)
            refreshCheckpointCount()
        }
        .onChange(of: workspacePath) { newPath in
            workspaceState.syncWorkspace(path: newPath)
            refreshCheckpointCount()
        }
        .onChange(of: chatController.selectedConversationId) { _ in
            workspaceState.checkpointsRefreshToken &+= 1
            refreshCheckpointCount()
        }
        .onChange(of: chatController.checkpointsRevision) { _ in
            workspaceState.bumpRefresh()
            refreshCheckpointCount()
        }
        .onReceive(NotificationCenter.default.publisher(for: .ollamacOpenCodeFile)) { note in
            guard let info = note.userInfo,
                  let relPath = info["relativePath"] as? String else { return }
            let ws = (info["workspacePath"] as? String) ?? workspacePath
            workspaceState.openFile(workspacePath: ws, relativePath: relPath)
        }
        .onReceive(NotificationCenter.default.publisher(for: .ollamacOpenCodeDiff)) { note in
            guard let info = note.userInfo,
                  let title = info["title"] as? String,
                  let relPath = info["relativePath"] as? String,
                  let unifiedDiff = info["unifiedDiff"] as? String else { return }
            let ws = (info["workspacePath"] as? String) ?? workspacePath
            let additions = (info["additions"] as? Int) ?? 0
            let deletions = (info["deletions"] as? Int) ?? 0
            let checkpointId = info["checkpointId"] as? String
            workspaceState.openDiff(
                title: title,
                relativePath: relPath,
                workspacePath: ws,
                unifiedDiff: unifiedDiff,
                additions: additions,
                deletions: deletions,
                checkpointId: checkpointId
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .ollamacFocusTerminalTab)) { note in
            guard let info = note.userInfo,
                  let event = info["event"] as? AgentToolEvent else { return }
            let convId = (info["conversationId"] as? String) ?? (selectedConversation?.id ?? "")
            terminalManager.focusOrCreateCommandTab(event: event, conversationId: convId)
            workspaceState.showTerminalPane = true
        }
    }

    // MARK: - Header Bar

    private var codeHeaderBar: some View {
        HStack(spacing: 8) {
            Button(action: pickWorkspaceFolder) {
                HStack(spacing: 5) {
                    Image(systemName: workspacePath.isEmpty ? "folder.badge.plus" : "folder.fill")
                        .font(.system(size: 11.5))
                        .foregroundColor(workspacePath.isEmpty ? Color.accentColor : Color.secondary)
                    Text(
                        workspacePath.isEmpty
                            ? "Open Folder…"
                            : URL(fileURLWithPath: workspacePath).lastPathComponent
                    )
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color(NSColor.labelColor))
                    .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(NSColor.labelColor).opacity(0.05))
                )
            }
            .buttonStyle(PlainButtonStyle())
            .help(workspacePath.isEmpty ? "Choose project workspace folder" : workspacePath)

            if !workspacePath.isEmpty {
                Button(action: refreshWorkspace) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(PlainButtonStyle())
                .help("Refresh Files & Git Status")
            }

            if gitStatus.isRepository {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 10.5))
                    Text(gitStatus.branch.isEmpty ? "HEAD" : gitStatus.branch)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    if gitStatus.dirtyCount > 0 {
                        Text("· \(gitStatus.dirtyCount)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(NSColor.systemOrange))
                    }
                }
                .foregroundColor(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(NSColor.labelColor).opacity(0.045))
                )
                .help(gitStatus.dirtyCount == 0 ? "Clean working tree" : "\(gitStatus.dirtyCount) modified/untracked file(s)")
            }

            Spacer(minLength: 6)

            if activeCheckpointCount > 0 && !workspaceState.showFilesPane {
                Button(action: { workspaceState.showFilesPane = true }) {
                    HStack(spacing: 4) {
                        Image(systemName: "pencil.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundColor(Color(NSColor.systemOrange))
                        Text("\(activeCheckpointCount) Change\(activeCheckpointCount == 1 ? "" : "s")")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Color(NSColor.labelColor))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color(NSColor.systemOrange).opacity(0.12))
                    )
                }
                .buttonStyle(PlainButtonStyle())
                .help("Open Explorer to review or revert changed files")
            }

            if let conv = selectedConversation {
                Picker("", selection: approvalModeBinding(for: conv)) {
                    ForEach(CommandApprovalMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(SegmentedPickerStyle())
                .labelsHidden()
                .frame(width: 196)
                .help("Command approval policy for this session")
            }

            HStack(spacing: 2) {
                paneToggleButton(symbol: "sidebar.left", isActive: workspaceState.showFilesPane, tooltip: "Toggle Files Pane") {
                    workspaceState.showFilesPane.toggle()
                }
                paneToggleButton(symbol: "doc.text", isActive: workspaceState.showEditorPane, tooltip: "Toggle Editor Pane") {
                    workspaceState.showEditorPane.toggle()
                }
                paneToggleButton(symbol: "terminal", isActive: workspaceState.showTerminalPane, tooltip: "Toggle Terminal Pane") {
                    workspaceState.showTerminalPane.toggle()
                }
                paneToggleButton(symbol: "bubble.right", isActive: workspaceState.showChatPane, tooltip: "Toggle Agent Chat Pane") {
                    workspaceState.showChatPane.toggle()
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(AppTheme.codeHeaderBackground)
    }

    private func paneToggleButton(symbol: String, isActive: Bool, tooltip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(isActive ? Color.accentColor : Color.secondary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isActive ? Color.accentColor.opacity(0.14) : Color.clear)
                )
        }
        .buttonStyle(PlainButtonStyle())
        .help(tooltip)
    }

    private func approvalModeBinding(for conv: ConversationRecord) -> Binding<CommandApprovalMode> {
        Binding(
            get: {
                chatController.conversations.first(where: { $0.id == conv.id })?.approvalMode ?? conv.approvalMode
            },
            set: { newMode in
                chatController.setApprovalMode(newMode, for: conv.id)
            }
        )
    }

    // MARK: - Empty Session View

    private var emptyCodeSessionView: some View {
        VStack(spacing: 12) {
            Image(systemName: "chevron.left.slash.chevron.right")
                .font(.system(size: 36))
                .foregroundColor(Color(NSColor.tertiaryLabelColor))
            Text("Code Workspace")
                .font(.system(size: 17, weight: .semibold))
            Text("Open a project folder to inspect files, edit code, review diffs, and collaborate with a local model.")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            HStack(spacing: 10) {
                Button("Open Folder…") {
                    pickWorkspaceFolder()
                }
                Button("New Coding Session") {
                    _ = chatController.createNewConversation(mode: .code)
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: - Resizable IDE Split Body

    private var ideSplitBody: some View {
        GeometryReader { geo in
            let totalW = geo.size.width
            let totalH = geo.size.height
            let hasCenter = workspaceState.showEditorPane || workspaceState.showTerminalPane
            let anyVisible = workspaceState.showFilesPane || hasCenter || workspaceState.showChatPane

            let rawFilesW = workspaceState.showFilesPane ? workspaceState.filesPaneWidth : 0
            let rawChatW = workspaceState.showChatPane ? workspaceState.chatPaneWidth : 0
            let maxFilesW = max(160, min(420, totalW - (hasCenter ? 220 : 0) - (workspaceState.showChatPane ? 240 : 0)))
            let clampedFilesW: CGFloat = {
                guard workspaceState.showFilesPane else { return 0 }
                if !hasCenter && !workspaceState.showChatPane { return totalW }
                return min(maxFilesW, max(160, rawFilesW))
            }()
            let maxChatW = max(240, min(580, totalW - clampedFilesW - (hasCenter ? 220 : 0)))
            let clampedChatW: CGFloat = {
                guard workspaceState.showChatPane else { return 0 }
                if !hasCenter && !workspaceState.showFilesPane { return totalW }
                if !hasCenter { return max(240, totalW - clampedFilesW) }
                return min(maxChatW, max(240, rawChatW))
            }()

            if !anyVisible {
                VStack(spacing: 8) {
                    Text("All panes are hidden.")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                    Button("Restore Workspace Layout") {
                        workspaceState.showFilesPane = true
                        workspaceState.showEditorPane = true
                        workspaceState.showTerminalPane = true
                        workspaceState.showChatPane = true
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    if workspaceState.showFilesPane {
                        FileTreeView(
                            chatController: chatController,
                            workspaceState: workspaceState,
                            workspacePath: workspacePath,
                            conversationId: selectedConversation?.id ?? "",
                            onPickWorkspace: pickWorkspaceFolder
                        )
                        .frame(width: clampedFilesW, height: totalH)
                        .clipped()

                        if hasCenter || workspaceState.showChatPane {
                            ResizablePaneDivider(axis: .vertical) { delta in
                                if dragStartFilesWidth == nil {
                                    dragStartFilesWidth = clampedFilesW
                                }
                                let base = dragStartFilesWidth ?? clampedFilesW
                                workspaceState.filesPaneWidth = min(maxFilesW, max(160, base + delta))
                            } onEnd: {
                                dragStartFilesWidth = nil
                            }
                        }
                    }

                    if hasCenter {
                        centerPaneStack(totalHeight: totalH)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()

                        if workspaceState.showChatPane {
                            ResizablePaneDivider(axis: .vertical) { delta in
                                if dragStartChatWidth == nil {
                                    dragStartChatWidth = clampedChatW
                                }
                                let base = dragStartChatWidth ?? clampedChatW
                                workspaceState.chatPaneWidth = min(maxChatW, max(240, base - delta))
                            } onEnd: {
                                dragStartChatWidth = nil
                            }
                        }
                    }

                    if workspaceState.showChatPane {
                        let isSplitWithDrawers = workspaceState.showFilesPane || hasCenter
                        VStack(spacing: 0) {
                            if showNonToolWarning {
                                nonToolWarningBanner
                            }
                            ChatPaneView(
                                processManager: processManager,
                                chatController: chatController,
                                settingsStore: settingsStore,
                                onOpenModels: onOpenModels,
                                onOpenSettings: onOpenSettings,
                                onRestartOllama: onRestartOllama,
                                isEmbeddedInCodeMode: isSplitWithDrawers
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .frame(width: clampedChatW, height: totalH)
                        .clipped()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func centerPaneStack(totalHeight: CGFloat) -> some View {
        let showEditor = workspaceState.showEditorPane
        let showTerm = workspaceState.showTerminalPane
        let maxTermH = max(100, totalHeight - 140)
        let clampedTermH = min(maxTermH, max(96, workspaceState.terminalPaneHeight))

        VStack(spacing: 0) {
            if showEditor {
                CodeEditorPane(
                    chatController: chatController,
                    workspaceState: workspaceState,
                    conversationId: selectedConversation?.id ?? ""
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }

            if showEditor && showTerm {
                ResizablePaneDivider(axis: .horizontal) { delta in
                    if dragStartTerminalHeight == nil {
                        dragStartTerminalHeight = clampedTermH
                    }
                    let base = dragStartTerminalHeight ?? clampedTermH
                    workspaceState.terminalPaneHeight = min(maxTermH, max(96, base - delta))
                } onEnd: {
                    dragStartTerminalHeight = nil
                }
            }

            if showTerm {
                TerminalPaneView(
                    terminalManager: terminalManager,
                    chatController: chatController,
                    settingsStore: settingsStore,
                    conversationId: selectedConversation?.id ?? "",
                    workspacePath: workspacePath
                )
                .frame(height: showEditor ? clampedTermH : totalHeight)
                .frame(maxWidth: .infinity)
                .clipped()
            }
        }
    }

    private var nonToolWarningBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5))
                .foregroundColor(Color(NSColor.systemOrange))
            Text("'\(chatController.selectedModel?.displayName ?? chatController.selectedModelName)' doesn't advertise tool calling. File edits and commands won't run automatically; manual browsing, editing, and terminal remain available.")
                .font(.system(size: 11))
                .foregroundColor(Color(NSColor.labelColor))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Models…", action: onOpenModels)
                .font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(NSColor.systemOrange).opacity(0.12))
        .overlay(
            Rectangle()
                .fill(Color(NSColor.systemOrange).opacity(0.35))
                .frame(height: 0.75),
            alignment: .bottom
        )
    }

    // MARK: - Actions

    private func pickWorkspaceFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Open Workspace"
        if !workspacePath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: workspacePath)
        }
        if panel.runModal() == .OK, let chosen = panel.url {
            if let conv = selectedConversation {
                chatController.setWorkspacePath(chosen.path, for: conv.id)
            } else {
                _ = chatController.createNewConversation(mode: .code, workspacePath: chosen.path)
            }
            workspaceState.bumpRefresh()
        }
    }

    private func refreshWorkspace() {
        if let convId = selectedConversation?.id {
            chatController.refreshWorkspaceGitStatus(for: convId)
        }
        workspaceState.bumpRefresh()
        refreshCheckpointCount()
    }

    private func refreshCheckpointCount() {
        guard let convId = selectedConversation?.id else {
            activeCheckpointCount = 0
            return
        }
        activeCheckpointCount = ((try? chatController.store.listCheckpoints(conversationId: convId)) ?? []).count
    }
}

struct ResizablePaneDivider: View {
    enum Axis {
        case vertical
        case horizontal
    }

    let axis: Axis
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void

    @State private var isHovering = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(AppTheme.hairline.opacity(isHovering ? 0.9 : 0.55))
                .frame(
                    width: axis == .vertical ? 1 : nil,
                    height: axis == .horizontal ? 1 : nil
                )
        }
        .frame(
            width: axis == .vertical ? 6 : nil,
            height: axis == .horizontal ? 6 : nil
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering && !isHovering {
                isHovering = true
                if axis == .vertical {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.resizeUpDown.push()
                }
            } else if !hovering && isHovering {
                isHovering = false
                NSCursor.pop()
            }
        }
        .onDisappear {
            if isHovering {
                isHovering = false
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    onDrag(axis == .vertical ? value.translation.width : value.translation.height)
                }
                .onEnded { _ in
                    onEnd()
                }
        )
    }
}
