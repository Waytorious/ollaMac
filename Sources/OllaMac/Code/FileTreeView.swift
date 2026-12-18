import AppKit
import OllamaKit
import SwiftUI

struct FileTreeNode: Identifiable, Equatable, Sendable {
    var id: String { relativePath }
    let name: String
    let relativePath: String
    let absolutePath: String
    let isDirectory: Bool
    let isSymlink: Bool
    let depth: Int
}

struct FileTreeView: View {
    @ObservedObject var chatController: ChatController
    @ObservedObject var workspaceState: CodeWorkspaceState
    let workspacePath: String
    let conversationId: String
    let onPickWorkspace: () -> Void

    @State private var filterText: String = ""
    @State private var expandedDirs: Set<String> = []
    @State private var childrenByDir: [String: [FileTreeNode]] = [:]
    @State private var loadingDirs: Set<String> = []
    @State private var filterResults: [FileTreeNode] = []
    @State private var isFiltering: Bool = false
    @State private var checkpoints: [FileCheckpointRecord] = []
    @State private var isChangesExpanded: Bool = true
    @State private var gitignoreRules: [String] = []
    @State private var rootLoadError: String?
    @State private var filterTask: Task<Void, Never>?

    private var gitStatus: GitWorkspaceStatus {
        chatController.workspaceGitStatusByConversationId[conversationId] ?? .notARepo
    }

    private var dirtyParentDirs: Set<String> {
        var dirs = Set<String>()
        for path in gitStatus.fileStatuses.keys {
            var components = path.split(separator: "/").dropLast()
            while !components.isEmpty {
                dirs.insert(components.joined(separator: "/"))
                components = components.dropLast()
            }
        }
        return dirs
    }

    private var flattenedNodes: [FileTreeNode] {
        var out: [FileTreeNode] = []
        func appendChildren(of dirRel: String) {
            guard let kids = childrenByDir[dirRel] else { return }
            for node in kids {
                out.append(node)
                if node.isDirectory && expandedDirs.contains(node.relativePath) {
                    appendChildren(of: node.relativePath)
                }
            }
        }
        appendChildren(of: "")
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider().opacity(0.45)

            if workspacePath.isEmpty {
                noWorkspaceView
            } else {
                filterBar

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if !checkpoints.isEmpty {
                            changesSection
                        }

                        if !filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            filteredSection
                        } else if let err = rootLoadError {
                            Text(err)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .padding(10)
                        } else if flattenedNodes.isEmpty && loadingDirs.contains("") {
                            HStack(spacing: 6) {
                                ProgressView().scaleEffect(0.55).frame(width: 14, height: 14)
                                Text("Loading files…")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                            .padding(10)
                        } else if flattenedNodes.isEmpty {
                            Text("Empty folder")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .padding(10)
                        } else {
                            ForEach(flattenedNodes) { node in
                                fileRow(node, indentDepth: node.depth)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 4)
                }
            }
        }
        .background(AdaptiveSurfaceView(role: .sidebar))
        .onAppear {
            reloadAll()
        }
        .onChange(of: workspacePath) { _ in
            expandedDirs.removeAll()
            childrenByDir.removeAll()
            filterText = ""
            filterResults = []
            reloadAll()
        }
        .onChange(of: workspaceState.fileTreeRefreshToken) { _ in
            reloadAll()
        }
        .onChange(of: workspaceState.checkpointsRefreshToken) { _ in
            loadCheckpoints()
        }
        .onChange(of: conversationId) { _ in
            loadCheckpoints()
        }
        .onChange(of: chatController.toolEventsByMessageId.count) { _ in
            loadCheckpoints()
        }
        .onChange(of: chatController.checkpointsRevision) { _ in
            loadCheckpoints()
        }
        .onChange(of: filterText) { newQuery in
            scheduleFilter(query: newQuery)
        }
        .onReceive(NotificationCenter.default.publisher(for: .ollamacCheckpointsDidChange)) { _ in
            loadCheckpoints()
        }
    }

    // MARK: - Subviews

    private var headerBar: some View {
        HStack(spacing: 6) {
            Text("EXPLORER")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Color(NSColor.tertiaryLabelColor))
            Spacer()
            if !workspacePath.isEmpty {
                Button(action: {
                    workspaceState.bumpRefresh()
                    chatController.refreshWorkspaceGitStatus(for: conversationId)
                }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(PlainButtonStyle())
                .help("Refresh Explorer")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(AppTheme.codeHeaderBackground)
    }

    private var filterBar: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
            TextField("Filter files…", text: $filterText)
                .textFieldStyle(PlainTextFieldStyle())
                .font(.system(size: 11.5))
            if !filterText.isEmpty {
                Button(action: { filterText = "" }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(NSColor.textBackgroundColor).opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(AppTheme.hairline.opacity(0.45), lineWidth: 0.75)
        )
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
    }

    private var noWorkspaceView: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder")
                .font(.system(size: 26))
                .foregroundColor(Color(NSColor.tertiaryLabelColor))
            Text("No folder open")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)
            Button("Open Folder…", action: onPickWorkspace)
                .font(.system(size: 11.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
    }

    private var changesSection: some View {
        VStack(alignment: .leading, spacing: 1) {
            Button(action: { isChangesExpanded.toggle() }) {
                HStack(spacing: 4) {
                    Image(systemName: isChangesExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 10)
                    Text("CHANGES (\(checkpoints.count))")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color(NSColor.tertiaryLabelColor))
                    Spacer()
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())

            if isChangesExpanded {
                ForEach(checkpoints) { cp in
                    ChangeRowView(
                        checkpoint: cp,
                        onOpenDiff: {
                            workspaceState.openCheckpointDiff(checkpoint: cp, workspacePath: workspacePath)
                        },
                        onRevert: {
                            revertCheckpoint(cp)
                        }
                    )
                }
                Divider()
                    .opacity(0.4)
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
            }
        }
    }

    @ViewBuilder
    private var filteredSection: some View {
        if isFiltering {
            HStack(spacing: 6) {
                ProgressView().scaleEffect(0.5).frame(width: 12, height: 12)
                Text("Searching…")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            .padding(8)
        } else if filterResults.isEmpty {
            Text("No matching files")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .padding(8)
        } else {
            ForEach(filterResults) { node in
                fileRow(node, indentDepth: 0, showRelativePathHint: true)
            }
        }
    }

    private func fileRow(_ node: FileTreeNode, indentDepth: Int, showRelativePathHint: Bool = false) -> some View {
        let isActive: Bool = {
            guard let tab = workspaceState.activeTab else { return false }
            return tab.relativePath == node.relativePath
        }()
        let gitBadge = gitStatus.fileStatuses[node.relativePath]
        let hasDirtyDescendant = node.isDirectory && dirtyParentDirs.contains(node.relativePath)

        return FileTreeRowView(
            node: node,
            indentDepth: indentDepth,
            isExpanded: expandedDirs.contains(node.relativePath),
            isLoading: loadingDirs.contains(node.relativePath),
            isActive: isActive,
            isDirtyEditor: workspaceState.dirtyFilePaths.contains(node.absolutePath),
            gitBadge: gitBadge,
            hasDirtyDescendant: hasDirtyDescendant,
            showRelativePathHint: showRelativePathHint,
            onClick: {
                if node.isDirectory {
                    toggleDirectory(node)
                } else {
                    workspaceState.openFile(workspacePath: workspacePath, relativePath: node.relativePath)
                }
            },
            onOpenDiffAgainstHEAD: gitBadge != nil && !node.isDirectory
                ? {
                    workspaceState.openGitDiff(relativePath: node.relativePath, workspacePath: workspacePath)
                }
                : nil,
            onRevealInFinder: {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: node.absolutePath)])
            },
            onCopyRelativePath: {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(node.relativePath, forType: .string)
            },
            onReferenceInChat: {
                NotificationCenter.default.post(
                    name: .ollamacInsertComposerReference,
                    object: "@\(node.relativePath) "
                )
            }
        )
    }

    // MARK: - Loading Logic

    private func reloadAll() {
        loadCheckpoints()
        guard !workspacePath.isEmpty else {
            childrenByDir = [:]
            rootLoadError = nil
            return
        }
        let wsURL = URL(fileURLWithPath: workspacePath)
        let currentExpanded = expandedDirs
        loadingDirs.insert("")

        Task { @MainActor in
            let loaded = await Task.detached(priority: .utility) {
                let rules = WorkspaceTools.loadGitignoreRules(workspaceURL: wsURL)
                let rootResult = FileTreeScanner.readDirectory(workspaceURL: wsURL, relPath: "", depth: 0, gitignoreRules: rules)
                var reloadedMap: [String: [FileTreeNode]] = ["": rootResult.nodes]
                for dirRel in currentExpanded {
                    let res = FileTreeScanner.readDirectory(
                        workspaceURL: wsURL,
                        relPath: dirRel,
                        depth: dirRel.split(separator: "/").count,
                        gitignoreRules: rules
                    )
                    reloadedMap[dirRel] = res.nodes
                }
                return (rules, reloadedMap, rootResult.error)
            }.value
            self.gitignoreRules = loaded.0
            self.childrenByDir = loaded.1
            self.rootLoadError = loaded.2
            self.loadingDirs.remove("")
        }
    }

    private func toggleDirectory(_ node: FileTreeNode) {
        if expandedDirs.contains(node.relativePath) {
            expandedDirs.remove(node.relativePath)
            return
        }
        expandedDirs.insert(node.relativePath)
        if childrenByDir[node.relativePath] != nil {
            return
        }
        loadDirectory(relPath: node.relativePath, depth: node.depth + 1)
    }

    private func loadDirectory(relPath: String, depth: Int) {
        guard !workspacePath.isEmpty else { return }
        let wsURL = URL(fileURLWithPath: workspacePath)
        let rules = gitignoreRules
        loadingDirs.insert(relPath)

        Task { @MainActor in
            let nodes = await Task.detached(priority: .utility) {
                FileTreeScanner.readDirectory(workspaceURL: wsURL, relPath: relPath, depth: depth, gitignoreRules: rules).nodes
            }.value
            self.childrenByDir[relPath] = nodes
            self.loadingDirs.remove(relPath)
        }
    }

    private func scheduleFilter(query: String) {
        filterTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !workspacePath.isEmpty else {
            isFiltering = false
            filterResults = []
            return
        }
        isFiltering = true
        let wsURL = URL(fileURLWithPath: workspacePath)
        let rules = gitignoreRules
        let needle = trimmed.lowercased()

        filterTask = Task { @MainActor in
            let matches = await Task.detached(priority: .utility) {
                FileTreeScanner.scanMatchingFiles(
                    workspaceURL: wsURL,
                    needle: needle,
                    gitignoreRules: rules,
                    maxMatches: 120,
                    maxVisited: 3000
                )
            }.value
            if Task.isCancelled { return }
            self.filterResults = matches
            self.isFiltering = false
        }
    }

    private func loadCheckpoints() {
        guard !conversationId.isEmpty else {
            checkpoints = []
            return
        }
        let fetched = (try? chatController.store.listCheckpoints(conversationId: conversationId)) ?? []
        checkpoints = fetched.sorted(by: { $0.createdAt > $1.createdAt })
    }

    private func revertCheckpoint(_ cp: FileCheckpointRecord) {
        do {
            try chatController.revertCheckpoint(checkpointId: cp.id, conversationId: conversationId)
            workspaceState.closeDiffTabForCheckpoint(checkpointId: cp.id)
            workspaceState.bumpRefresh()
            loadCheckpoints()
        } catch {
            workspaceState.editorNotice = error.localizedDescription
        }
    }
}

private enum FileTreeScanner {
    static func readDirectory(
        workspaceURL: URL,
        relPath: String,
        depth: Int,
        gitignoreRules: [String]
    ) -> (nodes: [FileTreeNode], error: String?) {
        let targetURL = relPath.isEmpty ? workspaceURL : workspaceURL.appendingPathComponent(relPath)
        let fm = FileManager.default
        let children: [URL]
        do {
            children = try fm.contentsOfDirectory(
                at: targetURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            )
        } catch {
            return ([], "Cannot read folder: \(error.localizedDescription)")
        }

        var nodes: [FileTreeNode] = []
        nodes.reserveCapacity(children.count)

        for url in children {
            let name = url.lastPathComponent
            if name == ".DS_Store" { continue }
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let isDir = vals?.isDirectory ?? false
            let isSymlink = vals?.isSymbolicLink ?? false
            let childRel = relPath.isEmpty ? name : "\(relPath)/\(name)"

            if WorkspaceTools.shouldIgnore(relPath: childRel, name: name, isDir: isDir, gitignoreRules: gitignoreRules) {
                continue
            }
            nodes.append(FileTreeNode(
                name: name,
                relativePath: childRel,
                absolutePath: url.path,
                isDirectory: isDir,
                isSymlink: isSymlink,
                depth: depth
            ))
        }

        nodes.sort { a, b in
            if a.isDirectory != b.isDirectory {
                return a.isDirectory && !b.isDirectory
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return (nodes, nil)
    }

    static func scanMatchingFiles(
        workspaceURL: URL,
        needle: String,
        gitignoreRules: [String],
        maxMatches: Int,
        maxVisited: Int
    ) -> [FileTreeNode] {
        var matches: [FileTreeNode] = []
        var visited = 0
        var stack: [(URL, String, Int)] = [(workspaceURL, "", 0)]
        let fm = FileManager.default

        while let (dirURL, dirRel, depth) = stack.popLast(), visited < maxVisited, matches.count < maxMatches {
            if Task.isCancelled { return [] }
            guard depth <= 8,
                  let children = try? fm.contentsOfDirectory(
                    at: dirURL,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: []
                  ) else { continue }

            for url in children {
                if Task.isCancelled { return [] }
                visited += 1
                if visited >= maxVisited { break }
                let name = url.lastPathComponent
                if name == ".DS_Store" { continue }
                let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let isDir = vals?.isDirectory ?? false
                let isSymlink = vals?.isSymbolicLink ?? false
                let childRel = dirRel.isEmpty ? name : "\(dirRel)/\(name)"

                if WorkspaceTools.shouldIgnore(relPath: childRel, name: name, isDir: isDir, gitignoreRules: gitignoreRules) {
                    continue
                }
                if !isDir && (name.lowercased().contains(needle) || childRel.lowercased().contains(needle)) {
                    matches.append(FileTreeNode(
                        name: name,
                        relativePath: childRel,
                        absolutePath: url.path,
                        isDirectory: false,
                        isSymlink: isSymlink,
                        depth: 0
                    ))
                    if matches.count >= maxMatches { break }
                } else if isDir && !isSymlink {
                    stack.append((url, childRel, depth + 1))
                }
            }
        }
        matches.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        return matches
    }
}

private struct ChangeRowView: View {
    let checkpoint: FileCheckpointRecord
    let onOpenDiff: () -> Void
    let onRevert: () -> Void

    @State private var isHovering = false

    private var fileName: String {
        URL(fileURLWithPath: checkpoint.relPath).lastPathComponent
    }

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onOpenDiff) {
                HStack(spacing: 5) {
                    Image(systemName: checkpoint.existed ? "pencil.circle.fill" : "doc.badge.plus")
                        .font(.system(size: 10.5))
                        .foregroundColor(checkpoint.existed ? Color(NSColor.systemOrange) : Color(NSColor.systemGreen))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(fileName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(Color(NSColor.labelColor))
                            .lineLimit(1)
                        if checkpoint.relPath != fileName {
                            Text(checkpoint.relPath)
                                .font(.system(size: 9.5))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())

            Button(action: onRevert) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(isHovering ? Color(NSColor.systemOrange) : Color.secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(PlainButtonStyle())
            .help("Revert \(checkpoint.relPath) to before this turn")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isHovering ? Color(NSColor.labelColor).opacity(0.06) : Color.clear)
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

private struct FileTreeRowView: View {
    let node: FileTreeNode
    let indentDepth: Int
    let isExpanded: Bool
    let isLoading: Bool
    let isActive: Bool
    let isDirtyEditor: Bool
    let gitBadge: GitFileChangeKind?
    let hasDirtyDescendant: Bool
    let showRelativePathHint: Bool
    let onClick: () -> Void
    let onOpenDiffAgainstHEAD: (() -> Void)?
    let onRevealInFinder: () -> Void
    let onCopyRelativePath: () -> Void
    let onReferenceInChat: () -> Void

    @State private var isHovering = false

    private var badgeColor: Color {
        guard let gitBadge else { return .secondary }
        switch gitBadge {
        case .modified: return Color(NSColor.systemOrange)
        case .added, .untracked: return Color(NSColor.systemGreen)
        case .deleted: return Color(NSColor.systemRed)
        case .renamed: return Color(NSColor.systemBlue)
        case .conflict: return Color(NSColor.systemYellow)
        }
    }

    var body: some View {
        Button(action: onClick) {
            HStack(spacing: 4) {
                Spacer()
                    .frame(width: CGFloat(indentDepth) * 12)

                if node.isDirectory {
                    if isLoading {
                        ProgressView().scaleEffect(0.38).frame(width: 12, height: 12)
                    } else {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 12)
                    }
                    Image(systemName: isExpanded ? "folder.fill" : "folder")
                        .font(.system(size: 11))
                        .foregroundColor(Color.accentColor.opacity(0.85))
                } else {
                    Spacer().frame(width: 12)
                    Image(systemName: fileIconName(for: node.name))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                VStack(alignment: .leading, spacing: 0) {
                    Text(node.name)
                        .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                        .foregroundColor(isActive ? .white : Color(NSColor.labelColor))
                        .lineLimit(1)
                    if showRelativePathHint && node.relativePath != node.name {
                        Text(node.relativePath)
                            .font(.system(size: 9.5))
                            .foregroundColor(isActive ? Color.white.opacity(0.8) : .secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }

                Spacer(minLength: 4)

                if isDirtyEditor {
                    Circle()
                        .fill(isActive ? Color.white : Color.accentColor)
                        .frame(width: 5.5, height: 5.5)
                }

                if let gitBadge {
                    Text(gitBadge.rawValue)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(isActive ? .white : badgeColor)
                } else if hasDirtyDescendant {
                    Circle()
                        .fill(isActive ? Color.white.opacity(0.85) : Color(NSColor.systemOrange))
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isActive ? Color.accentColor : (isHovering ? Color(NSColor.labelColor).opacity(0.06) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { hovering in
            isHovering = hovering
        }
        .onDrag {
            NSItemProvider(object: URL(fileURLWithPath: node.absolutePath) as NSURL)
        }
        .contextMenu {
            Button(node.isDirectory ? (isExpanded ? "Collapse" : "Expand") : "Open", action: onClick)
            if let onOpenDiffAgainstHEAD {
                Button("Open Diff vs HEAD", action: onOpenDiffAgainstHEAD)
            }
            Divider()
            Button("Reference in Chat", action: onReferenceInChat)
            Button("Copy Relative Path", action: onCopyRelativePath)
            Button("Reveal in Finder", action: onRevealInFinder)
        }
    }

    private func fileIconName(for name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "swift", "c", "h", "cpp", "cc", "m", "mm", "py", "js", "ts", "tsx", "jsx", "rs", "go", "java", "kt":
            return "doc.text"
        case "json", "yaml", "yml", "toml", "xml", "plist":
            return "curlybraces"
        case "md", "txt", "rst":
            return "doc.plaintext"
        case "sh", "bash", "zsh":
            return "terminal"
        default:
            return "doc"
        }
    }
}
