import AppKit
import Foundation
import OllamaKit
import SwiftUI

struct TerminalTab: Identifiable, Equatable {
    enum Kind: Equatable {
        case shell
        case command(command: String, cwd: String, isDaemon: Bool)
    }

    let id: String
    var title: String
    let conversationId: String
    let kind: Kind
    var isRunning: Bool
    var exitCode: Int32?
    var outputText: String
    var startedAt: Date
    var createdWithWorkspace: Bool = false
}

@MainActor
final class TerminalManager: ObservableObject {
    @Published private(set) var tabs: [TerminalTab] = []
    @Published var activeTabId: String?

    private var ptySessions: [String: PTYSession] = [:]
    private var commandHandles: [String: RunningCommandHandle] = [:]
    private var lastCommandOutputByEventId: [String: String] = [:]
    private var boundController: ChatController?

    nonisolated static let maxDisplayedBytes = 100_000

    init() {}

    func bind(to chatController: ChatController) {
        guard boundController !== chatController else { return }
        boundController = chatController
        chatController.onCommandHandleCreated = { [weak self] convId, eventId, handle in
            Task { @MainActor [weak self] in
                self?.registerCommandHandle(conversationId: convId, eventId: eventId, handle: handle)
            }
        }
        chatController.onCommandOutputSnapshot = { [weak self] convId, eventId, snapshot in
            let capped = Self.capForDisplay(snapshot)
            Task { @MainActor [weak self] in
                self?.updateCommandOutput(conversationId: convId, eventId: eventId, snapshot: capped)
            }
        }
    }

    var activeTab: TerminalTab? {
        guard let activeTabId else { return nil }
        return tabs.first(where: { $0.id == activeTabId })
    }

    var activeDaemonTabs: [TerminalTab] {
        tabs.filter { tab in
            if case .command(_, _, let isDaemon) = tab.kind, isDaemon && tab.isRunning {
                return true
            }
            return false
        }
    }

    func tabs(for conversationId: String) -> [TerminalTab] {
        tabs.filter { $0.conversationId == conversationId || $0.conversationId.isEmpty }
    }

    func ptySession(for tabId: String) -> PTYSession? {
        ptySessions[tabId]
    }

    func ensureShellTab(conversationId: String, cwd: String, shellPath: String, maxBufferBytes: Int) {
        let hasWorkspace = !cwd.isEmpty && FileManager.default.fileExists(atPath: cwd)
        if let idx = tabs.firstIndex(where: { tab in
            if case .shell = tab.kind, tab.conversationId == conversationId {
                return true
            }
            return false
        }) {
            // If an initial shell opened in ~ before a workspace folder was selected, replace it so it starts inside the project.
            if hasWorkspace && !tabs[idx].createdWithWorkspace && tabs[idx].outputText.count < 200 {
                let staleId = tabs[idx].id
                closeTab(id: staleId)
                createShellTab(conversationId: conversationId, cwd: cwd, shellPath: shellPath, maxBufferBytes: maxBufferBytes)
                return
            }
            if activeTabId == nil {
                activeTabId = tabs[idx].id
            }
            return
        }
        createShellTab(conversationId: conversationId, cwd: cwd, shellPath: shellPath, maxBufferBytes: maxBufferBytes)
    }

    @discardableResult
    func createShellTab(
        conversationId: String,
        cwd: String,
        shellPath: String,
        maxBufferBytes: Int = 2_097_152
    ) -> String {
        let effectiveCwd = (!cwd.isEmpty && FileManager.default.fileExists(atPath: cwd))
            ? cwd
            : NSHomeDirectory()
        let tabId = "pty-\(UUID().uuidString)"
        let shellName = URL(fileURLWithPath: shellPath).lastPathComponent
        let pty = PTYSession(
            id: tabId,
            title: shellName,
            shellPath: shellPath,
            cwd: effectiveCwd,
            maxBufferBytes: maxBufferBytes
        )

        pty.onOutputSnapshot = { [weak self] snap in
            let capped = Self.capForDisplay(snap)
            Task { @MainActor [weak self] in
                guard let self, let idx = self.tabs.firstIndex(where: { $0.id == tabId }) else { return }
                self.tabs[idx].outputText = capped
            }
        }
        pty.onExit = { [weak self] code in
            Task { @MainActor [weak self] in
                guard let self, let idx = self.tabs.firstIndex(where: { $0.id == tabId }) else { return }
                self.tabs[idx].isRunning = false
                self.tabs[idx].exitCode = code
            }
        }

        let shellCount = tabs.filter {
            if case .shell = $0.kind, $0.conversationId == conversationId { return true }
            return false
        }.count
        let title = shellCount == 0 ? shellName : "\(shellName) \(shellCount + 1)"

        let hasValidWorkspace = !cwd.isEmpty && FileManager.default.fileExists(atPath: cwd)
        let tab = TerminalTab(
            id: tabId,
            title: title,
            conversationId: conversationId,
            kind: .shell,
            isRunning: true,
            exitCode: nil,
            outputText: "",
            startedAt: Date(),
            createdWithWorkspace: hasValidWorkspace
        )
        tabs.append(tab)
        activeTabId = tabId
        ptySessions[tabId] = pty

        do {
            try pty.start(rows: 24, cols: 80)
        } catch {
            if let idx = tabs.firstIndex(where: { $0.id == tabId }) {
                tabs[idx].isRunning = false
                tabs[idx].outputText = "Failed to start shell \(shellPath): \(error.localizedDescription)\n"
            }
            ptySessions.removeValue(forKey: tabId)
        }
        return tabId
    }

    func registerCommandHandle(conversationId: String, eventId: String, handle: RunningCommandHandle) {
        commandHandles[eventId] = handle
        let shortTitle = Self.compactCommandTitle(handle.command)
        let buffered = lastCommandOutputByEventId[eventId] ?? ""
        if let idx = tabs.firstIndex(where: { $0.id == eventId }) {
            tabs[idx].isRunning = handle.isRunning
            if !buffered.isEmpty {
                tabs[idx].outputText = buffered
            }
        } else {
            let tab = TerminalTab(
                id: eventId,
                title: shortTitle,
                conversationId: conversationId,
                kind: .command(command: handle.command, cwd: handle.cwd, isDaemon: handle.isDaemon),
                isRunning: handle.isRunning,
                exitCode: nil,
                outputText: buffered,
                startedAt: Date()
            )
            tabs.append(tab)
            if handle.isDaemon || activeTabId == nil {
                activeTabId = eventId
            }
        }
    }

    func updateCommandOutput(conversationId: String, eventId: String, snapshot: String) {
        let capped = Self.capForDisplay(snapshot)
        lastCommandOutputByEventId[eventId] = capped
        if let idx = tabs.firstIndex(where: { $0.id == eventId }) {
            tabs[idx].outputText = capped
            if let handle = commandHandles[eventId] {
                tabs[idx].isRunning = handle.isRunning
                if !handle.isRunning {
                    commandHandles.removeValue(forKey: eventId)
                }
            }
        } else {
            let tab = TerminalTab(
                id: eventId,
                title: "Command",
                conversationId: conversationId,
                kind: .command(command: "", cwd: "", isDaemon: false),
                isRunning: commandHandles[eventId]?.isRunning ?? false,
                exitCode: nil,
                outputText: capped,
                startedAt: Date()
            )
            tabs.append(tab)
        }
    }

    func markCommandFinished(eventId: String, exitCode: Int32?) {
        commandHandles.removeValue(forKey: eventId)
        if let idx = tabs.firstIndex(where: { $0.id == eventId }) {
            tabs[idx].isRunning = false
            tabs[idx].exitCode = exitCode
        }
    }

    func syncCommandStatuses(from toolEventsByMessageId: [String: [AgentToolEvent]]) {
        var latestByEventId: [String: AgentToolEvent] = [:]
        for events in toolEventsByMessageId.values {
            for ev in events where ev.kind == .runCommand {
                latestByEventId[ev.id] = ev
            }
        }
        for idx in tabs.indices {
            if case .command = tabs[idx].kind, let ev = latestByEventId[tabs[idx].id] {
                let running = (ev.status == .running)
                if tabs[idx].isRunning != running {
                    tabs[idx].isRunning = running
                }
                if let code = ev.exitCode, tabs[idx].exitCode != code {
                    tabs[idx].exitCode = code
                }
                if !running && commandHandles[tabs[idx].id] != nil {
                    commandHandles.removeValue(forKey: tabs[idx].id)
                }
            }
        }
    }

    func focusOrCreateCommandTab(event: AgentToolEvent, conversationId: String) {
        if !tabs.contains(where: { $0.id == event.id }) {
            let tab = TerminalTab(
                id: event.id,
                title: Self.compactCommandTitle(event.command),
                conversationId: conversationId,
                kind: .command(command: event.command, cwd: event.cwd, isDaemon: false),
                isRunning: event.status == .running,
                exitCode: event.exitCode,
                outputText: event.outputPreview,
                startedAt: Date()
            )
            tabs.append(tab)
        }
        activeTabId = event.id
    }

    func killCommand(id: String) {
        if let handle = commandHandles[id] {
            handle.terminate(graceMs: 300)
        } else if let found = ActiveProcessRegistry.shared.activeCommands().first(where: { $0.id == id }) {
            found.terminate(graceMs: 300)
        }
        if let idx = tabs.firstIndex(where: { $0.id == id }) {
            tabs[idx].isRunning = false
        }
    }

    func clearTab(id: String) {
        if let pty = ptySessions[id] {
            pty.clearBuffer()
        }
        if let idx = tabs.firstIndex(where: { $0.id == id }) {
            tabs[idx].outputText = ""
        }
        lastCommandOutputByEventId.removeValue(forKey: id)
    }

    func closeTab(id: String) {
        if let pty = ptySessions.removeValue(forKey: id) {
            pty.stop(graceMs: 250)
        }
        if let handle = commandHandles.removeValue(forKey: id), handle.isRunning {
            handle.terminate(graceMs: 250)
        }
        lastCommandOutputByEventId.removeValue(forKey: id)
        if let idx = tabs.firstIndex(where: { $0.id == id }) {
            tabs.remove(at: idx)
            if activeTabId == id {
                activeTabId = tabs.isEmpty ? nil : tabs[min(idx, tabs.count - 1)].id
            }
        }
    }

    func stopAll() {
        for pty in ptySessions.values {
            pty.stop(graceMs: 250)
        }
        ptySessions.removeAll()
        for handle in commandHandles.values {
            handle.terminate(graceMs: 250)
        }
        commandHandles.removeAll()
    }

    private static func compactCommandTitle(_ cmd: String) -> String {
        let single = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
            .first ?? "Command"
        if single.isEmpty { return "Command" }
        return single.count > 22 ? String(single.prefix(21)) + "…" : single
    }

    nonisolated private static func capForDisplay(_ raw: String) -> String {
        let bytes = Array(raw.utf8)
        guard bytes.count > maxDisplayedBytes else { return raw }
        var start = bytes.count - maxDisplayedBytes
        while start < bytes.count && (bytes[start] & 0xC0) == 0x80 {
            start += 1
        }
        return "… [earlier output truncated] …\n" + String(decoding: bytes[start..<bytes.count], as: UTF8.self)
    }
}
