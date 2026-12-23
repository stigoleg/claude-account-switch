import SwiftUI

public struct MenuBarView: View {
    @Bindable var vm: AppViewModel
    @Environment(\.openWindow) private var openWindow

    public init(vm: AppViewModel) {
        self._vm = Bindable(wrappedValue: vm)
    }

    public var body: some View {
        let health = vm.layoutHealth
        switch health {
        case .turnedOff:
            Text("Profiles are turned off")
            Button("Turn On Again…") { show(.setup) }
        case .migrationRequired:
            Button("Finish Setup…") { show(.setup) }
        case .healthy, .recoveryRequired, .unsupportedFilesystem:
            Section("Profiles") {
                ForEach(vm.store.profiles) { profile in
                    // A toggle in a menu shows the system's own checkmark.
                    Toggle(
                        isOn: Binding(
                            get: { profile.id == vm.store.activeProfileID },
                            set: { _ in vm.requestSwitch(to: profile) })
                    ) {
                        Image(nsImage: Self.dot(profile))
                        Text(profile.name)
                        if let note = vm.signInNote(for: profile) { Text(note) }
                    }
                    .disabled(
                        vm.isSwitching || health != .healthy || vm.localState(for: profile) == .setupRequired)
                }
            }
        }

        Divider()

        Button("New Profile…") { show(.newProfile) }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(health != .healthy)
            // The menu is rebuilt each time it opens; keep the items accurate.
            .onAppear {
                vm.surfaces.refreshSoon()
                vm.refreshFromDisk()
            }
        Divider()

        Button("Open Claude Desktop") { vm.openClaudeDesktop() }
            .disabled(vm.surfaces.desktop == .notInstalled)

        Divider()

        if let update = vm.updates.available {
            Button("Update to Version \(update.version.description)…") { show(.update, in: .general) }
        }
        Button(vm.diagnosticsHasErrors ? "Problems Found…" : "Diagnose & Repair…") {
            openWindow(id: "diagnostics")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Settings…") { show(nil, in: nil) }
            .keyboardShortcut(",", modifiers: .command)

        Divider()

        Button("Quit Claude Profile Switcher") {
            // Work behind a sheet, such as setup, still keeps the app open.
            if vm.isSwitching { NSApp.terminate(nil) } else { NSApp.quit() }
        }
        .keyboardShortcut("q", modifiers: .command)
    }

    /// Without a pane, the window shows the one that was open last.
    private func show(_ sheet: WindowSheet?, in tab: WindowTab? = .profiles) {
        if let tab { vm.selectedTab = tab }
        if let sheet { vm.sheet = sheet }
        openWindow(id: "profiles")
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Menus draw images as they are, without SwiftUI's colors.
    private static func dot(_ profile: Profile) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            NSColor(profile.color).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }
}
