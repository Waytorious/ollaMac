import AppKit
import OllamaKit
import SwiftUI

struct ToolEventCardsView: View {
    let events: [AgentToolEvent]
    let conversationId: String
    let workspacePath: String
    let pendingApproval: PendingCommandApproval?
    let activeCheckpointIds: Set<String>
    let onResolveApproval: (CommandApprovalResolution) -> Void
    let onRevertCheckpoint: (String) -> Void
    let onStopCommand: (String) -> Void
    let onOpenFile: (String) -> Void
    let onOpenDiff: (AgentToolEvent) -> Void
    let onOpenInTerminal: (AgentToolEvent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(events) { ev in
                switch ev.kind {
                case .writeFile, .editFile:
                    FileEditToolCard(
                        event: ev,
                        workspacePath: workspacePath,
                        canRevert: !ev.checkpointId.isEmpty && activeCheckpointIds.contains(ev.checkpointId),
                        onOpenFile: { onOpenFile(ev.filePath) },
                        onOpenDiff: { onOpenDiff(ev) },
                        onRevert: { onRevertCheckpoint(ev.checkpointId) }
                    )
                case .runCommand:
                    CommandToolCard(
                        event: ev,
                        pendingApproval: (pendingApproval?.id == ev.id) ? pendingApproval : nil,
                        onResolveApproval: onResolveApproval,
                        onStop: { onStopCommand(ev.id) },
                        onOpenTerminal: { onOpenInTerminal(ev) }
                    )
                case .listFiles, .searchText, .readFile, .webSearch, .fetchWebpage:
                    CompactToolChip(event: ev, workspacePath: workspacePath, onOpenFile: onOpenFile)
                }
            }
        }
    }
}

private struct CompactToolChip: View {
    let event: AgentToolEvent
    let workspacePath: String
    let onOpenFile: (String) -> Void

    @State private var isExpanded = false

    private var symbolName: String {
        switch event.kind {
        case .listFiles: return "folder"
        case .searchText: return "magnifyingglass"
        case .readFile: return "doc.text"
        case .webSearch: return "globe"
        case .fetchWebpage: return "link"
        default: return "wrench"
        }
    }

    private var statusColor: Color {
        switch event.status {
        case .completed: return Color(NSColor.systemGreen)
        case .failed, .timedOut, .denied: return Color(NSColor.systemRed)
        case .cancelled: return Color.secondary
        case .running, .awaitingApproval: return Color.accentColor
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button(action: {
                if !event.errorMessage.isEmpty {
                    isExpanded.toggle()
                } else if event.kind == .readFile && !event.filePath.isEmpty && !workspacePath.isEmpty {
                    onOpenFile(event.filePath)
                } else if !event.detail.isEmpty {
                    isExpanded.toggle()
                }
            }) {
                HStack(spacing: 5) {
                    if event.status == .running {
                        ProgressView()
                            .scaleEffect(0.38)
                            .frame(width: 11, height: 11)
                    } else {
                        Image(systemName: symbolName)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(statusColor)
                            .frame(width: 11)
                    }
                    Text(event.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color(NSColor.labelColor))
                        .lineLimit(1)
                    if !event.detail.isEmpty {
                        Text(event.detail)
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(NSColor.controlBackgroundColor).opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(AppTheme.hairline.opacity(0.4), lineWidth: 0.5)
                )
            }
            .buttonStyle(PlainButtonStyle())

            if isExpanded && !event.errorMessage.isEmpty {
                Text(event.errorMessage)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(Color(NSColor.systemRed))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(NSColor.systemRed).opacity(0.08))
                    )
            }
        }
    }
}

private struct FileEditToolCard: View {
    let event: AgentToolEvent
    let workspacePath: String
    let canRevert: Bool
    let onOpenFile: () -> Void
    let onOpenDiff: () -> Void
    let onRevert: () -> Void

    @State private var isExpanded = false

    private var previewLines: [String] {
        guard !event.unifiedDiff.isEmpty else { return [] }
        return Array(event.unifiedDiff.components(separatedBy: "\n").prefix(14))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button(action: {
                    if !previewLines.isEmpty {
                        withAnimation(.easeInOut(duration: 0.14)) { isExpanded.toggle() }
                    } else if !event.filePath.isEmpty {
                        onOpenFile()
                    }
                }) {
                    HStack(spacing: 5) {
                        if event.status == .running {
                            ProgressView().scaleEffect(0.38).frame(width: 11, height: 11)
                        } else {
                            Image(systemName: event.status == .failed ? "xmark.circle.fill" : "pencil.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(event.status == .failed ? Color(NSColor.systemRed) : Color(NSColor.systemBlue))
                        }
                        Text(event.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(NSColor.labelColor))
                            .lineLimit(1)
                        if event.additions > 0 {
                            Text("+\(event.additions)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(Color(NSColor.systemGreen))
                        }
                        if event.deletions > 0 {
                            Text("-\(event.deletions)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(Color(NSColor.systemRed))
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())

                if !event.unifiedDiff.isEmpty {
                    Button("Diff", action: onOpenDiff)
                        .font(.system(size: 10.5, weight: .medium))
                        .buttonStyle(PlainButtonStyle())
                        .foregroundColor(Color.accentColor)
                }
                if !workspacePath.isEmpty && !event.filePath.isEmpty && event.status != .failed {
                    Button("Open", action: onOpenFile)
                        .font(.system(size: 10.5))
                        .buttonStyle(PlainButtonStyle())
                        .foregroundColor(.secondary)
                }
                if canRevert {
                    Button(action: onRevert) {
                        HStack(spacing: 2) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("Revert")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundColor(Color(NSColor.systemOrange))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help("Revert file to before this edit")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)

            if !event.errorMessage.isEmpty {
                Divider().opacity(0.35)
                Text(event.errorMessage)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(Color(NSColor.systemRed))
                    .padding(7)
            } else if isExpanded && !previewLines.isEmpty {
                Divider().opacity(0.35)
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(previewLines.enumerated()), id: \.offset) { _, line in
                        Text(line.isEmpty ? " " : line)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(diffLineColor(line))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                            .background(diffLineBg(line))
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AppTheme.codeBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(AppTheme.hairline.opacity(0.5), lineWidth: 0.6)
        )
    }

    private func diffLineColor(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return Color(NSColor.systemGreen) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return Color(NSColor.systemRed) }
        if line.hasPrefix("@@") { return Color.accentColor }
        return Color(NSColor.secondaryLabelColor)
    }

    private func diffLineBg(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return Color(NSColor.systemGreen).opacity(0.10) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return Color(NSColor.systemRed).opacity(0.10) }
        if line.hasPrefix("@@") { return Color.accentColor.opacity(0.08) }
        return Color.clear
    }
}

private struct CommandToolCard: View {
    let event: AgentToolEvent
    let pendingApproval: PendingCommandApproval?
    let onResolveApproval: (CommandApprovalResolution) -> Void
    let onStop: () -> Void
    let onOpenTerminal: () -> Void

    @State private var isExpanded = false

    private var statusBadge: (text: String, color: Color) {
        switch event.status {
        case .running: return ("Running…", Color.accentColor)
        case .awaitingApproval: return ("Approval needed", Color(NSColor.systemOrange))
        case .completed:
            let sec = event.durationMs > 0 ? " · \(event.durationMs) ms" : ""
            return ("Exit \(event.exitCode ?? 0)\(sec)", Color(NSColor.systemGreen))
        case .denied: return ("Denied", Color(NSColor.systemRed))
        case .timedOut: return ("Timed out", Color(NSColor.systemOrange))
        case .cancelled: return ("Stopped", Color.secondary)
        case .failed:
            if let code = event.exitCode {
                return ("Exit \(code)", Color(NSColor.systemRed))
            }
            return ("Failed", Color(NSColor.systemRed))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if event.status == .running {
                    ProgressView().scaleEffect(0.38).frame(width: 11, height: 11)
                } else {
                    Image(systemName: "terminal")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(statusBadge.color)
                }

                Text(event.command.isEmpty ? event.title : event.command)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(NSColor.labelColor))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(statusBadge.text)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(statusBadge.color)

                if event.status == .running {
                    Button(action: onStop) {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(Color(NSColor.systemRed))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help("Stop running command")
                }

                Button("Terminal", action: onOpenTerminal)
                    .font(.system(size: 10))
                    .buttonStyle(PlainButtonStyle())
                    .foregroundColor(Color.accentColor)
                    .help("Open output in Terminal pane")

                if !event.outputPreview.isEmpty {
                    Button(action: { isExpanded.toggle() }) {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)

            if let req = pendingApproval {
                Divider().opacity(0.35)
                VStack(alignment: .leading, spacing: 6) {
                    Text(req.reason)
                        .font(.system(size: 11))
                        .foregroundColor(Color(NSColor.labelColor))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Button("Approve Once") {
                            onResolveApproval(.approveOnce)
                        }
                        .font(.system(size: 11, weight: .medium))

                        if let prefix = req.suggestedAllowPrefix, !prefix.isEmpty {
                            Button("Allow \"\(prefix)\"") {
                                onResolveApproval(.allowPrefix(prefix))
                            }
                            .font(.system(size: 11))
                        }

                        Button("Allow Exact") {
                            onResolveApproval(.allowExact)
                        }
                        .font(.system(size: 11))

                        Spacer(minLength: 4)

                        Button("Deny") {
                            onResolveApproval(.deny)
                        }
                        .font(.system(size: 11))
                        .foregroundColor(Color(NSColor.systemRed))
                    }
                }
                .padding(8)
                .background(Color(NSColor.systemOrange).opacity(0.11))
            } else if !event.errorMessage.isEmpty {
                Divider().opacity(0.35)
                Text(event.errorMessage)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(Color(NSColor.systemRed))
                    .padding(7)
            } else if (isExpanded || event.status == .running) && !event.outputPreview.isEmpty {
                Divider().opacity(0.35)
                ScrollView {
                    Text(event.outputPreview)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(Color(NSColor.secondaryLabelColor))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .selectableTextIfAvailable()
                        .padding(7)
                }
                .frame(maxHeight: 130)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AppTheme.codeBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(pendingApproval != nil ? Color(NSColor.systemOrange).opacity(0.65) : AppTheme.hairline.opacity(0.5), lineWidth: pendingApproval != nil ? 1.0 : 0.6)
        )
    }
}
