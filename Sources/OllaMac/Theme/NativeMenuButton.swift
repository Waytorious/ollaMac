import AppKit
import SwiftUI

enum NativeMenuEntry {
    case item(
        title: String,
        systemImage: String? = nil,
        isEnabled: Bool = true,
        isChecked: Bool = false,
        action: () -> Void
    )
    case separator
}

enum NativeMenuAnchorEdge {
    case bottom
    case top
}

struct NativeMenuButton<Label: View>: View {
    let anchorEdge: NativeMenuAnchorEdge
    let isDisabled: Bool
    let entries: () -> [NativeMenuEntry]
    @ViewBuilder let label: () -> Label

    @StateObject private var controller = NativeMenuController()

    init(
        anchorEdge: NativeMenuAnchorEdge = .bottom,
        isDisabled: Bool = false,
        entries: @escaping () -> [NativeMenuEntry],
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.anchorEdge = anchorEdge
        self.isDisabled = isDisabled
        self.entries = entries
        self.label = label
    }

    var body: some View {
        Button(action: {
            controller.presentMenu(entries: entries(), anchorEdge: anchorEdge)
        }) {
            label()
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(isDisabled)
        .background(MenuAnchorRepresentable(controller: controller))
    }
}

@MainActor
private final class NativeMenuController: ObservableObject {
    weak var anchorView: MenuAnchorNSView?
    private var trampolines: [MenuActionTrampoline] = []

    func presentMenu(entries: [NativeMenuEntry], anchorEdge: NativeMenuAnchorEdge) {
        guard let anchorView else { return }

        let menu = NSMenu()
        menu.autoenablesItems = false
        var activeTrampolines: [MenuActionTrampoline] = []

        for entry in entries {
            switch entry {
            case .separator:
                menu.addItem(NSMenuItem.separator())

            case .item(let title, let systemImage, let isEnabled, let isChecked, let action):
                let trampoline = MenuActionTrampoline(action: action)
                activeTrampolines.append(trampoline)

                let menuItem = NSMenuItem(
                    title: title,
                    action: #selector(MenuActionTrampoline.invoke(_:)),
                    keyEquivalent: ""
                )
                menuItem.target = trampoline
                menuItem.isEnabled = isEnabled
                menuItem.state = isChecked ? .on : .off
                if let systemImage {
                    menuItem.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: title)
                }
                menu.addItem(menuItem)
            }
        }

        self.trampolines = activeTrampolines
        menu.update()

        let point: NSPoint
        switch anchorEdge {
        case .bottom:
            point = NSPoint(x: 0, y: anchorView.bounds.height + 4)
        case .top:
            let menuHeight = menu.size.height
            point = NSPoint(x: 0, y: menuHeight > 0 ? -(menuHeight + 4) : -4)
        }

        menu.popUp(positioning: nil, at: point, in: anchorView)
    }
}

private final class MenuActionTrampoline: NSObject {
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
    }

    @objc func invoke(_ sender: Any?) {
        action()
    }
}

private final class MenuAnchorNSView: NSView {
    override var isFlipped: Bool { true }
}

private struct MenuAnchorRepresentable: NSViewRepresentable {
    let controller: NativeMenuController

    func makeNSView(context: Context) -> MenuAnchorNSView {
        let view = MenuAnchorNSView()
        controller.anchorView = view
        return view
    }

    func updateNSView(_ nsView: MenuAnchorNSView, context: Context) {
        controller.anchorView = nsView
    }
}
