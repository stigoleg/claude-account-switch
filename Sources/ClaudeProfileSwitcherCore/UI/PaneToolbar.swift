import SwiftUI

public enum WindowTab: String, CaseIterable {
    case general, profiles, terminal

    var title: String {
        switch self {
        case .general: return "General"
        case .profiles: return "Profiles"
        case .terminal: return "Terminal"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .profiles: return "person.2"
        case .terminal: return "terminal"
        }
    }
}

/// The toolbar of a Mac settings window: one icon for each pane, always
/// visible. SwiftUI only offers it in a `Settings` scene, which a menu bar app
/// can't open reliably.
struct PaneToolbar: NSViewRepresentable {
    @Binding var selection: WindowTab

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSView {
        let view = WindowObserver()
        view.onWindow = context.coordinator.install
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.toolbar.selectedItemIdentifier = .init(selection.rawValue)
    }

    @MainActor
    final class Coordinator: NSObject, NSToolbarDelegate {
        let toolbar = NSToolbar(identifier: "panes")
        private let selection: Binding<WindowTab>

        init(selection: Binding<WindowTab>) {
            self.selection = selection
            super.init()
            toolbar.delegate = self
            toolbar.displayMode = .iconAndLabel
            toolbar.allowsUserCustomization = false
        }

        func install(in window: NSWindow) {
            window.toolbar = toolbar
            window.toolbarStyle = .preference
            // A settings window is quick to open, so it needs no place in the
            // Dock and no full screen.
            window.styleMask.remove(.miniaturizable)
            window.standardWindowButton(.zoomButton)?.isEnabled = false
        }

        private var identifiers: [NSToolbarItem.Identifier] { WindowTab.allCases.map { .init($0.rawValue) } }
        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }
        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }
        func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }

        func toolbar(
            _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
            willBeInsertedIntoToolbar flag: Bool
        ) -> NSToolbarItem? {
            guard let tab = WindowTab(rawValue: identifier.rawValue) else { return nil }
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
            item.target = self
            item.action = #selector(select)
            return item
        }

        @objc private func select(_ item: NSToolbarItem) {
            WindowTab(rawValue: item.itemIdentifier.rawValue).map { selection.wrappedValue = $0 }
        }
    }

    private final class WindowObserver: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
