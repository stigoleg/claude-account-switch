import SwiftUI

struct ProfilesTab: View {
    @Bindable var vm: AppViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let health = vm.layoutHealth
        // Which one is active only means something while profiles work.
        let active = health == .healthy ? vm.store.activeProfile : nil
        let others = vm.store.profiles.filter { $0.id != active?.id }
        Form {
            notice(health)
            ForEach(vm.pendingRemoteDeletionProfiles) { deletedElsewhere($0) }

            if let active {
                Section {
                    ProfileRow(vm: vm, profile: active, isUsable: true)
                } footer: {
                    VStack(alignment: .trailing, spacing: 12) {
                        footnote("Claude Desktop and new Terminal sessions use the active profile.")
                        if others.isEmpty { newProfileButton }
                    }
                }
            }
            if !others.isEmpty {
                Section {
                    ForEach(others) { ProfileRow(vm: vm, profile: $0, isUsable: health == .healthy) }
                } header: {
                    Text(active == nil ? "Profiles" : "Other Profiles")
                } footer: {
                    newProfileButton.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
        .overlay { if vm.store.profiles.isEmpty { empty(health) } }
    }

    private var newProfileButton: some View {
        Button("New Profile…") { vm.sheet = .newProfile }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(vm.layoutHealth != .healthy)
    }

    // MARK: - Things to do first

    @ViewBuilder
    private func notice(_ health: LayoutHealth) -> some View {
        switch health {
        case .healthy:
            if vm.diagnosticsHasErrors { repairNotice("Something needs repair.") }
        case .turnedOff:
            Notice("Profiles are turned off. Claude uses its standard folders.", symbol: "power", color: .secondary) {
                Button("Turn On…") { vm.sheet = .setup }
            }
        case .migrationRequired:
            if !vm.store.profiles.isEmpty {
                Notice("Finish setup to start using profiles.", symbol: "info.circle.fill", color: .accentColor) {
                    Button("Set Up…") { vm.sheet = .setup }
                }
            }
        case .recoveryRequired:
            repairNotice("Something needs repair before you can switch profiles.")
        case .unsupportedFilesystem(let detail):
            repairNotice(detail)
        }
    }

    private func repairNotice(_ text: String) -> some View {
        Notice(text, symbol: "exclamationmark.triangle.fill", color: .orange) {
            Button("Diagnose & Repair…") {
                openWindow(id: "diagnostics")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private func deletedElsewhere(_ profile: Profile) -> some View {
        let isActive = profile.id == vm.store.activeProfileID
        return Notice(
            "“\(profile.name)” was deleted on another Mac."
                + (isActive ? " Switch to another profile to delete it here too." : ""),
            symbol: "icloud", color: .secondary
        ) {
            Button("Keep") { vm.keepPendingRemoteProfile(profile) }
            Button("Move to Trash") { vm.acceptPendingRemoteDeletion(profile) }
                .disabled(isActive)
        }
    }

    private func empty(_ health: LayoutHealth) -> some View {
        ContentUnavailableView {
            Label("No Profiles", systemImage: "person.2")
        } description: {
            Text("Create one for each Claude account you want to use.")
        } actions: {
            if health == .healthy {
                Button("New Profile…") { vm.sheet = .newProfile }
            } else if health == .migrationRequired {
                Button("Set Up…") { vm.sheet = .setup }
            }
        }
    }
}

/// A row at the top of the pane, shown only when there is something to do.
private struct Notice<Actions: View>: View {
    let text: String
    let symbol: String
    let color: Color
    @ViewBuilder let actions: Actions

    init(_ text: String, symbol: String, color: Color, @ViewBuilder actions: () -> Actions) {
        self.text = text
        self.symbol = symbol
        self.color = color
        self.actions = actions()
    }

    var body: some View {
        Section {
            HStack(spacing: 8) {
                StatusLabel(text, symbol: symbol, color: color)
                Spacer(minLength: 8)
                actions
            }
        }
    }
}

struct NewProfileSheet: View {
    @Bindable var vm: AppViewModel
    @State private var name = ""
    @State private var installSharedConfig: Bool
    @State private var problem: String?
    @FocusState private var nameFocused: Bool

    init(vm: AppViewModel) {
        self._vm = Bindable(wrappedValue: vm)
        self._installSharedConfig = State(
            initialValue: vm.sharedConfig.isAvailable && vm.anyProfileHasSharedConfig)
    }

    var body: some View {
        SheetLayout("New Profile", message: "Create one for each Claude account you want to use.", width: 420) {
            Section {
                TextField("Name", text: $name, prompt: Text("Work"))
                    .focused($nameFocused)
                    .onSubmit(create)
                if let problem { ProblemLabel(problem) }
            }
            if vm.sharedConfig.isAvailable {
                Toggle(isOn: $installSharedConfig) {
                    Text("Add the shared Claude setup")
                    Text("Ready-made instructions, agents and skills for Claude Code.")
                }
            }
        } buttons: {
            Spacer()
            Button("Cancel", role: .cancel) { vm.sheet = nil }
                .keyboardShortcut(.cancelAction)
            Button("Create", action: create)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear { nameFocused = true }
    }

    private func create() {
        do {
            try vm.createProfile(named: name, installSharedConfig: installSharedConfig)
        } catch {
            problem = error.localizedDescription
        }
    }
}
