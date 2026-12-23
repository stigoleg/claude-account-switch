import AppKit
import SwiftUI

/// The profiles by the pointer, for the keyboard shortcut. SwiftUI can't open
/// the menu in the menu bar.
@MainActor
enum ProfileListMenu {
    static func make(_ vm: AppViewModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        switch vm.layoutHealth {
        case .turnedOff: menu.addItem(.sectionHeader(title: "Profiles are turned off"))
        case .migrationRequired: menu.addItem(.sectionHeader(title: "Finish setup to use profiles"))
        case .healthy, .recoveryRequired, .unsupportedFilesystem:
            menu.addItem(.sectionHeader(title: "Switch Profile"))
            for (index, profile) in vm.store.profiles.enumerated() {
                let item = ActionItem(profile.name) { vm.requestSwitch(to: profile) }
                item.image = profile.menuDot
                item.state = profile.id == vm.store.activeProfileID ? .on : .off
                item.isEnabled = vm.canSwitch(to: profile)
                if index < 9 { item.keyEquivalent = String(index + 1) }
                if #available(macOS 14.4, *) { item.subtitle = vm.menuNote(for: profile) }
                menu.addItem(item)
            }
        }
        return menu
    }

    static func show(_ vm: AppViewModel) {
        let menu = make(vm)
        let active = menu.items.first { $0.state == .on }
        menu.popUp(positioning: active, at: NSEvent.mouseLocation, in: nil)
    }
}

private final class ActionItem: NSMenuItem {
    private let perform: () -> Void

    init(_ title: String, perform: @escaping () -> Void) {
        self.perform = perform
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not in a nib") }

    @objc private func run() { perform() }
}

extension Profile {
    /// Menus draw images as they are, without SwiftUI's colors.
    @MainActor var menuDot: NSImage {
        let color = NSColor(color)
        return NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }
}
