import SwiftUI

/// Click it and press the keys, as in System Settings.
struct ShortcutField: View {
    @Bindable var shortcut: GlobalShortcut
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button(shortcut.isRecording ? "Press Keys…" : shortcut.combination?.text ?? "Record Shortcut") {
                if shortcut.isRecording { stop() } else { start() }
            }
            .accessibilityLabel(
                shortcut.isRecording
                    ? "Press the new shortcut, or Escape to cancel"
                    : shortcut.combination.map { "Shortcut \($0.text). Click to change it." } ?? "Record Shortcut")
            if shortcut.combination != nil, !shortcut.isRecording {
                Button {
                    shortcut.set(nil)
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Remove the shortcut")
                .accessibilityLabel("Remove the shortcut")
            }
        }
        .onDisappear(perform: stop)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private func start() {
        shortcut.isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let isEscape = event.keyCode == 53
            let combination = KeyCombination(
                keyCode: event.keyCode, modifiers: event.modifierFlags,
                characters: event.characters(byApplyingModifiers: []))
            stop()
            if !isEscape { shortcut.set(combination) }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        shortcut.isRecording = false
    }
}
