import AppKit
import Foundation
import OllamaKit
import SwiftUI

enum CodeTabKind: Equatable {
    case file(absPath: String, relPath: String)
    case diff(
        title: String,
        relPath: String,
        workspacePath: String,
        unifiedDiff: String,
        additions: Int,
        deletions: Int,
        checkpointId: String?
    )
}

struct CodeTab: Identifiable, Equatable {
    let id: String
    var title: String
    var kind: CodeTabKind

    var filePath: String? {
        if case .file(let absPath, _) = kind {
            return absPath
        }
        return nil
    }

    var relativePath: String {
        switch kind {
        case .file(_, let relPath): return relPath
        case .diff(_, let relPath, _, _, _, _, _): return relPath
        }
    }
}

@MainActor
final class CodeWorkspaceState: ObservableObject {
    private enum Keys {
        static let showFiles = "OllaMac.code.v2.showFiles"
        static let showEditor = "OllaMac.code.v2.showEditor"
        static let showTerminal = "OllaMac.code.v2.showTerminal"
        static let showChat = "OllaMac.code.v2.showChat"
        static let filesWidth = "OllaMac.code.v2.filesWidth"
        static let chatWidth = "OllaMac.code.v2.chatWidth"
        static let terminalHeight = "OllaMac.code.v2.terminalHeight"
    }

    @Published var tabs: [CodeTab] = []
    @Published var activeTabId: String?
    @Published var dirtyFilePaths: Set<String> = []
    @Published var fileTreeRefreshToken: Int = 0
    @Published var checkpointsRefreshToken: Int = 0
    @Published var editorNotice: String?

    @Published var showFilesPane: Bool {
        didSet { UserDefaults.standard.set(showFilesPane, forKey: Keys.showFiles) }
    }
    @Published var showEditorPane: Bool {
        didSet { UserDefaults.standard.set(showEditorPane, forKey: Keys.showEditor) }
    }
    @Published var showTerminalPane: Bool {
        didSet { UserDefaults.standard.set(showTerminalPane, forKey: Keys.showTerminal) }
    }
    @Published var showChatPane: Bool {
        didSet { UserDefaults.standard.set(showChatPane, forKey: Keys.showChat) }
    }

    @Published var filesPaneWidth: CGFloat {
        didSet { UserDefaults.standard.set(Double(filesPaneWidth), forKey: Keys.filesWidth) }
    }
    @Published var chatPaneWidth: CGFloat {
        didSet { UserDefaults.standard.set(Double(chatPaneWidth), forKey: Keys.chatWidth) }
    }
    @Published var terminalPaneHeight: CGFloat {
        didSet { UserDefaults.standard.set(Double(terminalPaneHeight), forKey: Keys.terminalHeight) }
    }

    var activeWorkspacePath: String = ""

    init() {
        let ud = UserDefaults.standard
        // Chat-first layout: optional Explorer, Editor, and Terminal drawers stay collapsed until opened.
        self.showFilesPane = ud.object(forKey: Keys.showFiles) as? Bool ?? false
        self.showEditorPane = ud.object(forKey: Keys.showEditor) as? Bool ?? false
        self.showTerminalPane = ud.object(forKey: Keys.showTerminal) as? Bool ?? false
        self.showChatPane = ud.object(forKey: Keys.showChat) as? Bool ?? true

        let fw = ud.double(forKey: Keys.filesWidth)
        self.filesPaneWidth = fw >= 160 ? CGFloat(fw) : 230

        let cw = ud.double(forKey: Keys.chatWidth)
        self.chatPaneWidth = cw >= 280 ? CGFloat(cw) : 420

        let th = ud.double(forKey: Keys.terminalHeight)
        self.terminalPaneHeight = th >= 100 ? CGFloat(th) : 210
    }

    var activeTab: CodeTab? {
        guard let activeTabId else { return nil }
        return tabs.first(where: { $0.id == activeTabId })
    }

    func syncWorkspace(path: String) {
        let normalized = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized != activeWorkspacePath else { return }
        activeWorkspacePath = normalized
        tabs.removeAll()
        activeTabId = nil
        dirtyFilePaths.removeAll()
        fileTreeRefreshToken &+= 1
        checkpointsRefreshToken &+= 1
    }

    func openFile(workspacePath: String, relativePath: String) {
        let cleanedRel = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !workspacePath.isEmpty, !cleanedRel.isEmpty else { return }
        guard let jail = try? WorkspaceJail(rootPath: workspacePath),
              let resolved = try? jail.resolve(cleanedRel, mustExist: true, allowRoot: false),
              !resolved.isDirectory else {
            editorNotice = "Cannot open \(cleanedRel)."
            return
        }

        let tabId = "file:\(resolved.url.path)"
        if !tabs.contains(where: { $0.id == tabId }) {
            let name = resolved.url.lastPathComponent
            tabs.append(CodeTab(
                id: tabId,
                title: name,
                kind: .file(absPath: resolved.url.path, relPath: resolved.relativePath)
            ))
        }
        activeTabId = tabId
        showEditorPane = true
    }

    func openDiff(
        title: String,
        relativePath: String,
        workspacePath: String,
        unifiedDiff: String,
        additions: Int,
        deletions: Int,
        checkpointId: String? = nil
    ) {
        let tabId = "diff:\(checkpointId ?? relativePath):\(title)"
        let newTab = CodeTab(
            id: tabId,
            title: title,
            kind: .diff(
                title: title,
                relPath: relativePath,
                workspacePath: workspacePath,
                unifiedDiff: unifiedDiff,
                additions: additions,
                deletions: deletions,
                checkpointId: checkpointId
            )
        )
        if let idx = tabs.firstIndex(where: { $0.id == tabId }) {
            tabs[idx] = newTab
        } else {
            tabs.append(newTab)
        }
        activeTabId = tabId
        showEditorPane = true
    }

    func openCheckpointDiff(checkpoint: FileCheckpointRecord, workspacePath: String) {
        guard !workspacePath.isEmpty else { return }
        let relPath = checkpoint.relPath
        let existed = checkpoint.existed
        let backupPath = checkpoint.backupPath
        let cpId = checkpoint.id

        Task { @MainActor [weak self] in
            let diff = await Task.detached(priority: .utility) {
                let oldText: String
                if existed && !backupPath.isEmpty {
                    oldText = (try? String(contentsOfFile: backupPath, encoding: .utf8)) ?? ""
                } else {
                    oldText = ""
                }

                let newText: String
                var isDeleted = false
                if let jail = try? WorkspaceJail(rootPath: workspacePath),
                   let resolved = try? jail.resolve(relPath, mustExist: false, allowRoot: false) {
                    if resolved.exists && !resolved.isDirectory {
                        newText = (try? String(contentsOf: resolved.url, encoding: .utf8)) ?? ""
                    } else {
                        newText = ""
                        isDeleted = existed
                    }
                } else {
                    newText = ""
                }

                return DiffEngine.diff(
                    relativePath: relPath,
                    oldText: oldText,
                    newText: newText,
                    isNewFile: !existed,
                    isDeletedFile: isDeleted
                )
            }.value

            let baseName = URL(fileURLWithPath: relPath).lastPathComponent
            self?.openDiff(
                title: "\(baseName) (Diff)",
                relativePath: relPath,
                workspacePath: workspacePath,
                unifiedDiff: diff.unifiedText,
                additions: diff.additions,
                deletions: diff.deletions,
                checkpointId: cpId
            )
        }
    }

    func openGitDiff(relativePath: String, workspacePath: String) {
        guard !workspacePath.isEmpty else { return }
        let wsURL = URL(fileURLWithPath: workspacePath)
        Task { [weak self] in
            guard let diffText = await GitStatusReader.diffAgainstHEAD(workspaceURL: wsURL, relativePath: relativePath),
                  !diffText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                await MainActor.run {
                    self?.editorNotice = "No Git diff available against HEAD for \(relativePath)."
                }
                return
            }
            var additions = 0
            var deletions = 0
            for line in diffText.components(separatedBy: "\n") {
                if line.hasPrefix("+") && !line.hasPrefix("+++") { additions += 1 }
                else if line.hasPrefix("-") && !line.hasPrefix("---") { deletions += 1 }
            }
            let baseName = URL(fileURLWithPath: relativePath).lastPathComponent
            self?.openDiff(
                title: "\(baseName) (HEAD)",
                relativePath: relativePath,
                workspacePath: workspacePath,
                unifiedDiff: diffText,
                additions: additions,
                deletions: deletions,
                checkpointId: nil
            )
        }
    }

    func closeTab(id: String) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let removed = tabs.remove(at: idx)
        if let filePath = removed.filePath {
            dirtyFilePaths.remove(filePath)
        }
        if activeTabId == id {
            if tabs.isEmpty {
                activeTabId = nil
            } else {
                let nextIdx = min(idx, tabs.count - 1)
                activeTabId = tabs[nextIdx].id
            }
        }
    }

    func closeDiffTabForCheckpoint(checkpointId: String) {
        let matchingIds = tabs.compactMap { tab -> String? in
            if case .diff(_, _, _, _, _, _, let cpId) = tab.kind, cpId == checkpointId {
                return tab.id
            }
            return nil
        }
        for id in matchingIds {
            closeTab(id: id)
        }
    }

    func markDirty(_ filePath: String, isDirty: Bool) {
        if isDirty {
            dirtyFilePaths.insert(filePath)
        } else {
            dirtyFilePaths.remove(filePath)
        }
    }

    func bumpRefresh() {
        fileTreeRefreshToken &+= 1
        checkpointsRefreshToken &+= 1
    }
}
