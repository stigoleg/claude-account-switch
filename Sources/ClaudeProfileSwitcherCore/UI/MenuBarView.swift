import SwiftUI

public struct MenuBarView: View {
    @Bindable var vm: AppViewModel

    public init(vm: AppViewModel) {
        self._vm = Bindable(wrappedValue: vm)
    }

    public var body: some View {
        let health = vm.layoutHealth
        switch health {
        case .turnedOff:
            Text("Profiles are turned off")
            Button("Turn On Again…") { vm.showWindow(sheet: .setup) }
        case .migrationRequired:
            Button("Finish Setup…") { vm.showWindow(sheet: .setup) }
        case .healthy, .recoveryRequired, .unsupportedFilesystem:
            Section("Profiles") {
                ForEach(Array(vm.store.profiles.enumerated()), id: \.element.id) { index, profile in
                    // A toggle in a menu shows the system's own checkmark.
                    Toggle(
                        isOn: Binding(
                            get: { profile.id == vm.store.activeProfileID },
                            set: { _ in vm.requestSwitch(to: profile) })
                    ) {
                        Image(nsImage: profile.menuDot)
                        Text(profile.name)
                        if let note = vm.menuNote(for: profile) { Text(note) }
                    }
                    .keyboardShortcut(
                        index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)"))) : nil
                    )
                    .disabled(!vm.canSwitch(to: profile))
                }
            }
        }

        Divider()

        Button("New Profile…") { vm.showWindow(sheet: .newProfile) }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(health != .healthy)
            // The menu is rebuilt each time it opens; keep the items accurate.
            .onAppear {
                vm.surfaces.refreshSoon()
                vm.refreshFromDisk()
                vm.refreshPinnedFolders()
            }
        Divider()

        Button("Open Claude Desktop") { vm.openClaudeDesktop() }
            .disabled(vm.surfaces.desktop == .notInstalled)
        OpenClaudeCodeMenu(vm: vm)

        Divider()

        if let update = vm.updates.available {
            Button("Update to Version \(update.version.description)…") {
                vm.showWindow(.settings(.general), sheet: .update)
            }
        }
        Button(vm.diagnosticsHasErrors ? "Problems Found…" : "Diagnose & Repair…") {
            vm.showWindow(.settings(.repair))
        }
        Button("Settings…") { vm.showWindow(.settings(.general)) }
            .keyboardShortcut(",", modifiers: .command)

        Divider()

        Button("Quit Claude Profile Switcher") {
            // Work behind a sheet, such as setup, still keeps the app open.
            if vm.isSwitching { NSApp.terminate(nil) } else { NSApp.quit() }
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}
