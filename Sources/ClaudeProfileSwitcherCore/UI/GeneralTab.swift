import SwiftUI

struct GeneralTab: View {
    @Bindable var vm: AppViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Open at login",
                    isOn: Binding(get: { vm.launchAtLoginEnabled }, set: { vm.setLaunchAtLogin($0) }))
                if vm.launchAtLoginNeedsApproval {
                    problem("macOS needs your permission to open the app at login.") {
                        Button("Open System Settings…") { LaunchAtLoginService().openSystemSettings() }
                    }
                }
                Toggle(isOn: $vm.desktopHintsEnabled) {
                    Text("Suggest switching Claude Desktop")
                    Text("Get a notification when you use `claude` in a folder pinned to another profile.")
                }
                if vm.desktopHintsEnabled, vm.desktopHint.notificationsBlocked {
                    problem("Notifications for this app are turned off, so suggestions can’t be shown.") {
                        Button("Open System Settings…", action: openNotificationSettings)
                    }
                }
            }

            Section {
                LabeledContent {
                    ShortcutField(shortcut: vm.shortcut)
                } label: {
                    Text("Keyboard shortcut")
                    Text("Shows the list of profiles by the pointer, in any app.")
                }
                if let problem = vm.shortcut.problem {
                    StatusLabel(problem, symbol: "exclamationmark.triangle.fill", color: .orange)
                }
            }

            Section("iCloud") {
                Toggle(isOn: $vm.syncEnabled) {
                    Text("Sync the list of profiles between your Macs")
                    Text("Only names and colors. Sign-ins, settings and history stay on this Mac.")
                }
                if vm.syncEnabled { LabeledContent("Status", value: vm.syncStatusText) }
            }

            if let backup = vm.latestBackup {
                Section("Backup") {
                    LabeledContent {
                        Menu("Manage") {
                            Button("Check Backup") { vm.verifyLatestBackup() }
                            Button("Show in Finder") { vm.revealLatestBackup() }
                            Divider()
                            Button("Restore…") { vm.requestRestoreLatestBackup() }
                            Button("Move to Trash…", role: .destructive) { vm.requestTrashLatestBackup() }
                        }
                        .fixedSize()
                        .disabled(vm.isSwitching)
                    } label: {
                        Text("Made \(backup.createdAtText)")
                        Text(vm.backupVerificationMessage ?? "A copy of your Claude data from before setup changed it.")
                    }
                }
            }

            Section("Updates") {
                LabeledContent {
                    if vm.updates.available != nil {
                        Button("Update…") { vm.sheet = .update }
                    } else {
                        Button("Check Now") { Task { await vm.updates.check() } }
                            .disabled(vm.updates.activity != nil || vm.updates.currentVersion == nil)
                    }
                } label: {
                    Text(vm.updates.currentVersion.map { "Version \($0.description)" } ?? "Development build")
                    Text(vm.updates.statusText)
                }
                Toggle(isOn: Bindable(vm.updates).checksAutomatically) {
                    Text("Check for updates automatically")
                    Text("Asks GitHub for a new release at launch and once a day. Nothing about your profiles is sent.")
                }
                .disabled(vm.updates.currentVersion == nil)
                Toggle(isOn: Bindable(vm.updates).installsAutomatically) {
                    Text("Install updates automatically")
                    Text("The app restarts when none of its windows are open and nothing is running.")
                }
                .disabled(vm.updates.currentVersion == nil || !vm.updates.checksAutomatically)
            }

            Section("Help") {
                LabeledContent {
                    Button("Diagnose & Repair…") {
                        openWindow(id: "diagnostics")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                } label: {
                    Text("Something not working?")
                    Text(vm.diagnosticsSummary)
                }
                LabeledContent {
                    Button("Turn Off…") { vm.requestTurnOff() }
                        .disabled(vm.store.activeProfile == nil || vm.isSwitching)
                } label: {
                    Text("Turn off Claude Profile Switcher")
                    Text("Claude goes back to its standard folders. Your profiles are kept.")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func problem(_ text: String, @ViewBuilder action: () -> some View) -> some View {
        HStack {
            StatusLabel(text, symbol: "exclamationmark.triangle.fill", color: .orange)
            Spacer()
            action()
        }
    }

    private func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
        else { return }
        NSWorkspace.shared.open(url)
    }
}

extension MigrationBackup {
    var createdAtText: String { createdAt.formatted(date: .long, time: .shortened) }
}
