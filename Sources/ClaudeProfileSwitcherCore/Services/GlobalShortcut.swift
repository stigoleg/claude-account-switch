import AppKit
import Carbon.HIToolbox
import Observation

/// A key with modifiers, as the user pressed it.
public struct KeyCombination: Codable, Equatable, Sendable {
    let keyCode: UInt32
    /// The raw value of `NSEvent.ModifierFlags`, with only the four below.
    let modifiers: UInt
    /// What is printed on the key.
    let key: String

    private static let symbols: [(flag: NSEvent.ModifierFlags, symbol: String, carbon: Int)] = [
        (.control, "⌃", controlKey), (.option, "⌥", optionKey), (.shift, "⇧", shiftKey), (.command, "⌘", cmdKey),
    ]
    /// Keys without a character of their own.
    private static let names: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?) {
        self.keyCode = UInt32(keyCode)
        self.modifiers = Self.symbols.reduce(0) { modifiers.contains($1.flag) ? $0 | $1.flag.rawValue : $0 }
        key = Self.names[Int(keyCode)] ?? characters?.uppercased() ?? ""
    }

    private var pressed: [(flag: NSEvent.ModifierFlags, symbol: String, carbon: Int)] {
        Self.symbols.filter { modifiers & $0.flag.rawValue != 0 }
    }

    public var text: String { pressed.map(\.symbol).joined() + key }

    /// With one modifier it would take a key such as ⌘C or ⌃C from all apps.
    var isUsable: Bool { pressed.count >= 2 && !key.isEmpty }

    var carbonModifiers: UInt32 { UInt32(pressed.reduce(0) { $0 | $1.carbon }) }

    /// Screenshots, Spotlight and so on, unless the user turned them off.
    var isUsedBySystem: Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
            let keys = list?.takeRetainedValue() as? [[String: Any]]
        else { return false }
        return keys.contains {
            $0[kHISymbolicHotKeyEnabled as String] as? Bool == true
                && $0[kHISymbolicHotKeyCode as String] as? Int == Int(keyCode)
                && $0[kHISymbolicHotKeyModifiers as String] as? Int == Int(carbonModifiers)
        }
    }
}

/// The optional shortcut that shows the list of profiles from any app.
@MainActor
@Observable
public final class GlobalShortcut {
    public private(set) var combination: KeyCombination?
    /// Why the last one that was recorded can't be used.
    public private(set) var problem: String?
    /// The current shortcut must reach the field that records a new one.
    public var isRecording = false {
        didSet {
            guard isRecording != oldValue else { return }
            if isRecording { problem = nil }
            activate()
        }
    }

    @ObservationIgnored var onPress: () -> Void = {}
    /// Active for as long as it exists.
    @ObservationIgnored private var hotKey: AnyObject?
    @ObservationIgnored private let settings: UserDefaults?
    @ObservationIgnored private let register: @MainActor (KeyCombination, @escaping @MainActor () -> Void) -> AnyObject?

    private static let settingsKey = "com.stigole.ClaudeProfileSwitcher.profileListShortcut"

    /// `settings` is nil in the sandbox, which must not change the real app's.
    init(
        settings: UserDefaults?,
        register: @escaping @MainActor (KeyCombination, @escaping @MainActor () -> Void) -> AnyObject? = {
            HotKey($0, onPress: $1)
        }
    ) {
        self.settings = settings
        self.register = register
        combination = settings?.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(KeyCombination.self, from: $0) }
        activate()
    }

    /// Nil turns it off. The old one stays when the new one can't be used.
    public func set(_ new: KeyCombination?) {
        problem = nil
        if let new {
            guard new.isUsable else {
                problem = "Use a key together with at least two of ⌃ ⌥ ⇧ ⌘."
                return
            }
            guard !new.isUsedBySystem else {
                problem = "macOS already uses \(new.text)."
                return
            }
        }
        let old = combination
        combination = new
        activate()
        if new != nil, hotKey == nil, !isRecording {
            combination = old
            activate()
            problem = "\(new?.text ?? "") can’t be used. Another app may have it."
            return
        }
        settings?.set(new.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.settingsKey)
    }

    private func activate() {
        hotKey = nil
        guard !isRecording, let combination else { return }
        hotKey = register(combination) { [weak self] in self?.onPress() }
    }
}

/// macOS's own hot keys. Unlike listening to the keyboard, they need no
/// permission, and the app never sees any other key.
@MainActor
private final class HotKey {
    private static let signature: OSType = 0x4350_5357  // "CPSW"
    private static var active: [UInt32: @MainActor () -> Void] = [:]
    private static var lastID: UInt32 = 0
    private static var handlerIsInstalled = false

    private let id: UInt32
    private nonisolated(unsafe) var reference: EventHotKeyRef?

    init?(_ combination: KeyCombination, onPress: @escaping @MainActor () -> Void) {
        Self.lastID += 1
        id = Self.lastID
        Self.installHandler()
        let status = RegisterEventHotKey(
            combination.keyCode, combination.carbonModifiers, EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), 0, &reference)
        guard status == noErr else { return nil }
        Self.active[id] = onPress
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        let id = id
        Task { @MainActor in Self.active[id] = nil }
    }

    private static func installHandler() {
        guard !handlerIsInstalled else { return }
        handlerIsInstalled = true
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var key = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &key)
                guard status == noErr else { return status }
                let id = key.id
                // A menu or a question must not open inside the event handler.
                RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { HotKey.active[id]?() } }
                return noErr
            }, 1, &pressed, nil, nil)
    }
}
