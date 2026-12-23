import AppKit
import Carbon.HIToolbox
import XCTest

@testable import ClaudeProfileSwitcherCore

/// Never registers a real hot key, which would take it from the whole Mac.
@MainActor
final class ShortcutTests: XCTestCase {
    private final class Registration {
        let combination: KeyCombination
        let press: @MainActor () -> Void
        init(_ combination: KeyCombination, _ press: @escaping @MainActor () -> Void) {
            self.combination = combination
            self.press = press
        }
    }
    private weak var active: Registration?
    private var isTaken = false

    private func makeShortcut(_ settings: UserDefaults?) -> GlobalShortcut {
        GlobalShortcut(settings: settings) { [unowned self] combination, press in
            guard !isTaken else { return nil }
            let registration = Registration(combination, press)
            active = registration
            return registration
        }
    }

    private func keys(_ code: Int, _ modifiers: NSEvent.ModifierFlags, _ characters: String) -> KeyCombination {
        KeyCombination(keyCode: UInt16(code), modifiers: modifiers, characters: characters)
    }

    func testKeyCombinations() {
        let p = keys(kVK_ANSI_P, [.command, .option, .control, .capsLock, .function], "p")
        XCTAssertEqual(p.text, "⌃⌥⌘P")
        XCTAssertEqual(p.carbonModifiers, UInt32(cmdKey | optionKey | controlKey))
        XCTAssertTrue(p.isUsable)
        XCTAssertEqual(keys(kVK_Space, [.shift, .command], " ").text, "⇧⌘Space")
        // These would take copying, typing and stopping a command from all apps.
        for modifiers: NSEvent.ModifierFlags in [.command, .control, .shift, []] {
            XCTAssertFalse(keys(kVK_ANSI_C, modifiers, "c").isUsable)
        }
    }

    func testShortcutIsRememberedAndCanBeRemoved() throws {
        let suite = "ShortcutTests-\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let shortcut = makeShortcut(settings)
        XCTAssertNil(shortcut.combination, "off until the user records one")
        XCTAssertNil(active)

        var presses = 0
        shortcut.onPress = { presses += 1 }
        let p = keys(kVK_ANSI_P, [.command, .option, .control], "p")
        shortcut.set(p)
        XCTAssertNil(shortcut.problem)
        active?.press()
        XCTAssertEqual(presses, 1)

        // The field that records a new one must get the keys.
        shortcut.isRecording = true
        XCTAssertNil(active)
        shortcut.isRecording = false
        XCTAssertEqual(active?.combination, p)

        shortcut.set(keys(kVK_ANSI_C, .command, "c"))
        XCTAssertNotNil(shortcut.problem)
        XCTAssertEqual(active?.combination, p, "the old one stays")

        isTaken = true
        shortcut.set(keys(kVK_ANSI_O, [.command, .option, .control], "o"))
        XCTAssertNotNil(shortcut.problem)
        XCTAssertEqual(shortcut.combination, p)
        isTaken = false

        XCTAssertEqual(makeShortcut(settings).combination, p)
        shortcut.set(nil)
        XCTAssertNil(shortcut.combination)
        XCTAssertNil(makeShortcut(settings).combination)
    }
}

@MainActor
final class WindowTrackerTests: XCTestCase {
    /// Not put on the screen of whoever runs the tests.
    private final class Window: NSWindow {
        var shown = false
        override var isVisible: Bool { shown }
    }

    func testFollowsTheWindowAndNotTheHiddenApp() {
        _ = NSApplication.shared
        let window = Window(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        var changes: [Bool] = []
        let tracker = WindowTracker.TrackerView { changes.append($0) }
        window.contentView?.addSubview(tracker)
        let post = { (name: Notification.Name) in NotificationCenter.default.post(name: name, object: window) }
        XCTAssertEqual(changes, [], "not on screen yet")

        window.shown = true
        post(NSWindow.didChangeOcclusionStateNotification)
        post(NSWindow.didBecomeKeyNotification)
        XCTAssertEqual(changes, [true], "told once")

        // Command-H
        window.shown = false
        post(NSWindow.didChangeOcclusionStateNotification)
        XCTAssertEqual(changes, [true])

        post(NSWindow.willCloseNotification)
        post(NSWindow.didChangeOcclusionStateNotification)
        XCTAssertEqual(changes, [true, false])

        window.shown = true
        post(NSWindow.didBecomeKeyNotification)
        XCTAssertEqual(changes, [true, false, true], "the same window can be opened again")
    }
}
