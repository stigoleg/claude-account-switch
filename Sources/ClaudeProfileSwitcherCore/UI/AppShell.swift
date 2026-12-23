import AppKit
import SwiftUI

/// The parts of the app that are not SwiftUI: the icon and panel in the menu
/// bar, the window and the keyboard shortcuts. SwiftUI's own menu bar window
/// can't be opened or closed by the app, and an app with SwiftUI scenes opens
/// one of them at launch, wanted or not.
@MainActor
public final class AppShell: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let vm: AppViewModel
    private let opensWindowAtLaunch: Bool
    private var switcher: SwitcherController?
    private var window: NSWindow?

    public init(vm: AppViewModel, opensWindowAtLaunch: Bool) {
        self.vm = vm
        self.opensWindowAtLaunch = opensWindowAtLaunch
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        let switcher = SwitcherController(vm: vm)
        self.switcher = switcher
        vm.openWindow = { [weak self] in self?.openWindow() }
        vm.openSwitcher = { [weak switcher] in switcher?.openInTheMiddle() }
        vm.closeSwitcher = { [weak switcher] in switcher?.close() }
        if opensWindowAtLaunch { vm.showWindow() }
    }

    /// Someone opened the app in Finder or Spotlight while it is running.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        vm.showWindow()
        return false
    }

    /// Setup moves Claude's folders with Claude Desktop closed. It is over in a
    /// moment, and shows in the window how far it is.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard vm.isSettingUp else { return .terminateNow }
        vm.showWindow()
        return .terminateCancel
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool { !vm.isSettingUp }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Never seen, as the app is not in the Dock, but it is what makes the
    /// shortcuts work, also in text fields. Quit is in the panel: a stray
    /// Command-Q while typing in a form must not close the whole app.
    func makeMenu() -> NSMenu {
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            menu.items = items
            item.submenu = menu
            return item
        }
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        let menu = NSMenu()
        menu.items = [
            submenu("Claude Profile Switcher", [settings]),
            submenu(
                "Edit",
                [
                    NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"),
                    NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"),
                    NSMenuItem(title: "Cut", action: #selector(NSText.cut), keyEquivalent: "x"),
                    NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
                    NSMenuItem(title: "Paste", action: #selector(NSText.paste), keyEquivalent: "v"),
                    NSMenuItem(title: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a"),
                ]),
            submenu(
                "Window",
                [
                    NSMenuItem(title: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w"),
                    NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m"),
                ]),
        ]
        return menu
    }

    @objc private func openSettings() { vm.showWindow(.settings(.general)) }

    private func openWindow() {
        if self.window == nil {
            self.window = Self.makeWindow(vm)
            self.window?.setFrameAutosaveName("main")
            self.window?.delegate = self
        }
        guard let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    static func makeWindow(_ vm: AppViewModel) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        window.title = "Claude Profile Switcher"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        let content = NSHostingView(rootView: ProfilesWindow(vm: vm))
        // The smallest size comes from the view, also for apps that tile windows.
        content.sizingOptions = [.minSize]
        window.contentView = content
        window.center()
        return window
    }
}

/// The app icon's two circles as a menu bar icon. A template image, so the
/// system gives it the right color on any menu bar.
@MainActor
enum ProfileMenuBarIcon {
    static let image: NSImage = {
        // y grows up. The 11×11 circles overlap by about 4 pt at the center.
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            NSBezierPath(ovalIn: NSRect(x: 0, y: 7, width: 11, height: 11)).fill()
            // Inset by half the line, so both circles look equally large.
            let lineWidth: CGFloat = 1.6
            let outline = NSBezierPath(
                ovalIn: NSRect(x: 7, y: 0, width: 11, height: 11).insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
            outline.lineWidth = lineWidth
            outline.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
