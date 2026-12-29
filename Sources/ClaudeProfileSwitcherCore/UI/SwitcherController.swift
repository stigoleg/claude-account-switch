import AppKit
import SwiftUI

/// The icon in the menu bar, and the panel that it and the shortcut open.
@MainActor
final class SwitcherController: NSObject {
    let vm: AppViewModel
    let model: SwitcherModel
    let panel = SwitcherPanel()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    /// The panel hangs from here, also when its height changes.
    private var topLeft = CGPoint.zero
    private var outsideClicks: Any?
    private var usageTask: Task<Void, Never>?
    private var lostFocusAt: TimeInterval = 0

    init(vm: AppViewModel) {
        self.vm = vm
        self.model = SwitcherModel(vm: vm)
        super.init()
        model.perform = { [weak self] in self?.perform($0) }
        panel.onKey = { [weak self] in self?.model.handle($0) ?? false }
        panel.onLostFocus = { [weak self] in
            // A switch opens Claude Desktop, which takes the focus.
            guard let self, model.progress == nil, panel.isVisible else { return }
            lostFocusAt = ProcessInfo.processInfo.systemUptime
            close()
        }
        let content = NSHostingView(
            rootView: SwitcherView(model: model) { [weak self] in self?.resize(to: $0) })
        content.sizingOptions = []
        panel.contentView = content

        statusItem.button?.target = self
        statusItem.button?.action = #selector(clicked)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        followStatus()
    }

    // MARK: - Menu bar

    /// Runs again each time something it reads has changed.
    private func followStatus() {
        withObservationTracking {
            let name = vm.store.activeProfile?.name
            let problems = vm.diagnosticsHasErrors
            guard let button = statusItem.button else { return }
            button.image =
                problems
                ? NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
                : ProfileMenuBarIcon.image
            button.title = name ?? ""
            button.imagePosition = name == nil ? .imageOnly : .imageLeading
            button.setAccessibilityLabel(
                ["Claude Profile Switcher", name, problems ? "problems found" : nil].compactMap { $0 }
                    .joined(separator: ", "))
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followStatus() }
        }
    }

    @objc private func clicked() {
        // A click on the icon can take the focus first, which already closed it.
        let justClosed = ProcessInfo.processInfo.systemUptime - lostFocusAt < 0.2
        if panel.isVisible { close() } else if !justClosed { openFromMenuBar() }
    }

    // MARK: - Open and close

    func openFromMenuBar() {
        let icon = statusItem.button.flatMap { button in
            button.window?.convertToScreen(button.convert(button.bounds, to: nil))
        }
        let isClick = [.leftMouseDown, .rightMouseDown].contains(NSApp.currentEvent?.type)
        guard
            let point = Self.place(
                below: icon ?? .zero, pointer: isClick ? NSEvent.mouseLocation : nil, screens: screens)
        else { return openInTheMiddle() }
        statusItem.button?.highlight(true)
        open(at: point)
    }

    /// Apps that tidy the menu bar hide icons, and then macOS doesn't say where
    /// ours is. The pointer is on it after a click. Nil when neither helps.
    static func place(below icon: CGRect, pointer: CGPoint?, screens: [(frame: CGRect, visible: CGRect)]) -> CGPoint? {
        func isInMenuBar(_ point: CGPoint, _ screen: CGRect) -> Bool {
            screen.insetBy(dx: 0, dy: -1).contains(point) && point.y > screen.maxY - 60
        }
        var x = icon.minX
        var screen = screens.first { icon.height > 0 && isInMenuBar(CGPoint(x: icon.midX, y: icon.midY), $0.frame) }
        if screen == nil, let pointer {
            x = pointer.x - 20
            screen = screens.first { isInMenuBar(pointer, $0.frame) }
        }
        guard let screen else { return nil }
        // A menu bar that hides itself is not counted in the visible part.
        let top = min(screen.visible.maxY, screen.frame.maxY - 24)
        return CGPoint(
            x: max(screen.frame.minX + 8, min(x, screen.frame.maxX - SwitcherView.width - 8)), y: top - 5)
    }

    /// On the screen with the pointer, a little above the middle.
    func openInTheMiddle() {
        if panel.isVisible { return close() }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        open(at: CGPoint(x: area.midX - SwitcherView.width / 2, y: area.maxY - area.height * 0.24))
    }

    private func open(at point: CGPoint) {
        vm.surfaces.refreshSoon()
        vm.refreshFromDisk()
        vm.refreshPinnedFolders()
        usageTask?.cancel()
        usageTask = Task { [vm] in
            while !Task.isCancelled {
                await vm.refreshUsage()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        model.open()
        show(at: point, takesFocus: true)
    }

    private func show(at point: CGPoint, takesFocus: Bool) {
        topLeft = point
        model.maxHeight = Self.area(for: point, screens: screens)?.height ?? .infinity
        // With the same content as last time, no new size is reported.
        placePanel(height: panel.frame.height)
        panel.alphaValue = 0
        if takesFocus { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        guard outsideClicks == nil else { return }
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { if self.model.progress == nil { self.close() } }
        }
    }

    func close() {
        usageTask?.cancel()
        usageTask = nil
        outsideClicks.map(NSEvent.removeMonitor)
        outsideClicks = nil
        statusItem.button?.highlight(false)
        panel.orderOut(nil)
    }

    private func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        panel.setContentSize(size)
        placePanel(height: size.height)
        panel.invalidateShadow()
    }

    private func placePanel(height: CGFloat) {
        panel.setFrameTopLeftPoint(Self.fit(topLeft, height: height, area: Self.area(for: topLeft, screens: screens)))
    }

    private var screens: [(frame: CGRect, visible: CGRect)] { NSScreen.screens.map { ($0.frame, $0.visibleFrame) } }

    /// Where the panel can be, on the screen that it is on.
    static func area(for topLeft: CGPoint, screens: [(frame: CGRect, visible: CGRect)]) -> CGRect? {
        let point = CGPoint(x: topLeft.x + SwitcherView.width / 2, y: topLeft.y - 1)
        guard let screen = screens.first(where: { $0.frame.contains(point) }) else { return nil }
        // A menu bar that hides itself is not counted in the visible part.
        let (top, bottom) = (min(screen.visible.maxY, screen.frame.maxY - 24) - 5, screen.visible.minY + 8)
        return CGRect(x: screen.visible.minX, y: bottom, width: screen.visible.width, height: top - bottom)
    }

    /// Higher up when it would reach below the screen, as with many profiles.
    static func fit(_ topLeft: CGPoint, height: CGFloat, area: CGRect?) -> CGPoint {
        guard let area else { return topLeft }
        return CGPoint(x: topLeft.x, y: min(max(topLeft.y, area.minY + height), max(topLeft.y, area.maxY)))
    }

    // MARK: - Actions

    private func perform(_ action: SwitcherModel.Action) {
        if case .switchTo(let id) = action { return switchTo(id) }
        close()
        switch action {
        case .close, .switchTo: break
        case .openClaudeCode(let id):
            if let profile = vm.store.profiles.first(where: { $0.id == id }) { vm.chooseFolderForClaudeCode(profile) }
        case .openDesktop: vm.openClaudeDesktop()
        case .newProfile: vm.showWindow(sheet: .newProfile)
        case .settings: vm.showWindow(.settings(.general))
        case .repair: vm.showWindow(.settings(.repair))
        case .setup: vm.showWindow(sheet: .setup)
        case .update: vm.showWindow(.settings(.general), sheet: .update)
        case .quit:
            // Work behind a sheet, such as setup, still keeps the app open.
            if vm.isSwitching { NSApp.terminate(nil) } else { NSApp.quit() }
        }
    }

    private func switchTo(_ id: UUID) {
        guard let profile = vm.store.profiles.first(where: { $0.id == id }) else { return close() }
        // The question about closing Claude Desktop must not be behind the panel.
        let asks = vm.asksBeforeSwitching
        if asks { close() }
        guard let switching = vm.requestSwitch(to: profile) else { return close() }
        // The progress is lower than the list, and stays where the list was.
        topLeft = CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
        model.progress = profile
        if asks { show(at: topLeft, takesFocus: false) }
        announce("Switching to \(profile.name)")
        Task {
            await switching.value
            if vm.isActive(profile) {
                announce("\(profile.name) is active")
                // Long enough to see the color arrive.
                try? await Task.sleep(for: .seconds(1.2))
            }
            // Someone may have closed the panel and opened it again since.
            guard model.progress?.id == id else { return }
            close()
            model.progress = nil
        }
    }
}

final class SwitcherPanel: NSPanel {
    /// True when the key was used.
    var onKey: (SwitcherModel.Key) -> Bool = { _ in false }
    var onLostFocus: () -> Void = {}

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: SwitcherView.width, height: 300),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        setAccessibilityLabel("Switch profile")
    }

    override var canBecomeKey: Bool { true }

    override func resignKey() {
        super.resignKey()
        onLostFocus()
    }

    /// Before the app's own menu, where Command-W and others would end up.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let key = Self.key(for: event), case .command = key, onKey(key) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        // Keys that finish a word in Japanese, for example, are not ours.
        let isComposing = (firstResponder as? NSTextView)?.hasMarkedText() == true
        if event.type == .keyDown, !isComposing, let key = Self.key(for: event), onKey(key) { return }
        super.sendEvent(event)
    }

    /// The row of digits. On a French keyboard, for example, they need Shift,
    /// and the keys give "&" and "é" without it.
    private static let digits: [UInt16: Character] = [
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
    ]

    static func key(for event: NSEvent) -> SwitcherModel.Key? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // With Command, `characters` is Latin also on a Russian keyboard.
        let typed = event.characters?.first
        if modifiers == .command || modifiers == [.command, .shift] {
            if let typed, ("1"..."9").contains(typed) { return .command(typed) }
            if let digit = digits[event.keyCode] { return .command(digit) }
        }
        switch (Int(event.keyCode), modifiers) {
        case (126, []): return .up
        case (125, []): return .down
        case (53, []): return .escape
        case (36, []), (76, []): return .enter(option: false)
        case (36, .option), (76, .option): return .enter(option: true)
        case (_, .command): return typed.map { .command($0) }
        default: return nil
        }
    }
}
