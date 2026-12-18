import AppKit
import OllamaKit
import SwiftUI

struct DiffViewerPane: View {
    let title: String
    let relativePath: String
    let workspacePath: String
    let unifiedDiff: String
    let additions: Int
    let deletions: Int
    let checkpointId: String?
    let onOpenFile: () -> Void
    let onRevert: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.left.arrow.right.square")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                Text(relativePath.isEmpty ? title : relativePath)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(NSColor.labelColor))
                    .lineLimit(1)
                    .truncationMode(.head)

                if additions > 0 {
                    Text("+\(additions)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(Color(NSColor.systemGreen))
                }
                if deletions > 0 {
                    Text("-\(deletions)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(Color(NSColor.systemRed))
                }

                Spacer(minLength: 8)

                if !workspacePath.isEmpty && !relativePath.isEmpty {
                    Button("Open File", action: onOpenFile)
                        .font(.system(size: 11))
                }
                if let onRevert, checkpointId != nil {
                    Button(action: onRevert) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Revert")
                                .font(.system(size: 11, weight: .medium))
                        }
                    }
                    .help("Revert this file to before the agent turn")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(AppTheme.codeHeaderBackground)

            Divider().opacity(0.45)

            if unifiedDiff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(spacing: 6) {
                    Text("No line differences.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.codeBackground)
            } else {
                DiffTextViewRepresentable(unifiedDiff: unifiedDiff)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct DiffTextViewRepresentable: NSViewRepresentable {
    let unifiedDiff: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(AppTheme.codeBackground)

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = true
        textView.backgroundColor = NSColor(AppTheme.codeBackground)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        scroll.documentView = textView
        applyDiffText(to: textView)
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        if textView.string != unifiedDiff {
            applyDiffText(to: textView)
        }
    }

    private func applyDiffText(to textView: NSTextView) {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let boldFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
        let result = NSMutableAttributedString()

        let addedBg = NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.12, green: 0.31, blue: 0.18, alpha: 0.55)
                : NSColor(srgbRed: 0.86, green: 0.96, blue: 0.87, alpha: 1.0)
        }
        let removedBg = NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.38, green: 0.14, blue: 0.16, alpha: 0.55)
                : NSColor(srgbRed: 0.99, green: 0.89, blue: 0.89, alpha: 1.0)
        }
        let hunkBg = NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.16, green: 0.22, blue: 0.34, alpha: 0.65)
                : NSColor(srgbRed: 0.90, green: 0.94, blue: 0.99, alpha: 1.0)
        }
        let addedFg = NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.66, green: 0.94, blue: 0.72, alpha: 1.0)
                : NSColor(srgbRed: 0.08, green: 0.38, blue: 0.14, alpha: 1.0)
        }
        let removedFg = NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.99, green: 0.66, blue: 0.66, alpha: 1.0)
                : NSColor(srgbRed: 0.58, green: 0.09, blue: 0.09, alpha: 1.0)
        }

        let lines = unifiedDiff.components(separatedBy: "\n")
        for (idx, line) in lines.enumerated() {
            let lineStr = idx + 1 < lines.count ? line + "\n" : line
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.labelColor
            ]
            if line.hasPrefix("@@") {
                attrs[.font] = boldFont
                attrs[.foregroundColor] = NSColor.controlAccentColor
                attrs[.backgroundColor] = hunkBg
            } else if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
                attrs[.font] = boldFont
                attrs[.foregroundColor] = NSColor.secondaryLabelColor
            } else if line.hasPrefix("+") {
                attrs[.foregroundColor] = addedFg
                attrs[.backgroundColor] = addedBg
            } else if line.hasPrefix("-") {
                attrs[.foregroundColor] = removedFg
                attrs[.backgroundColor] = removedBg
            }
            result.append(NSAttributedString(string: lineStr, attributes: attrs))
        }

        textView.textStorage?.setAttributedString(result)
    }
}
