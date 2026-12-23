import SwiftUI

public enum TerminalState: Equatable {
    case checking, off, on, needsRepair

    init(shells: [CLIIntegrationStatus], helperWorks: Bool) {
        if !shells.contains(where: \.installed) {
            self = .off
        } else {
            self = helperWorks && shells.allSatisfy { $0.installed || !$0.wanted } ? .on : .needsRepair
        }
    }
}

struct TerminalTab: View {
    @Bindable var vm: AppViewModel

    private var isOn: Bool { vm.terminalState == .on || vm.terminalState == .needsRepair }

    var body: some View {
        let isUsable = vm.layoutHealth == .healthy
        Form {
            Section {
                Toggle(isOn: Binding(get: { isOn }, set: { $0 ? vm.turnOnTerminal() : vm.turnOffTerminal() })) {
                    Text("Use profiles in Terminal")
                    Text("The `claude` command uses your active profile. Open sessions keep the one they started with.")
                }
                .disabled(!isUsable || vm.terminalState == .checking)

                if vm.terminalState == .needsRepair {
                    HStack {
                        StatusLabel(
                            "This doesn’t work everywhere yet.", symbol: "exclamationmark.triangle.fill",
                            color: .orange)
                        Spacer()
                        Button("Repair") { vm.turnOnTerminal() }.disabled(!isUsable)
                    }
                }
                if isOn {
                    DisclosureGroup {
                        VStack(spacing: 8) {
                            ForEach(vm.shells, id: \.shell) {
                                Divider()
                                shell($0).disabled(!isUsable)
                            }
                        }
                        .padding(.top, 8)
                    } label: {
                        LabeledContent("Shells") {
                            Text(vm.shells.filter(\.installed).map(\.shell.rawValue).formatted(.list(type: .and)))
                        }
                    }
                }
            } footer: {
                footnote(
                    isOn
                        ? "Open a new terminal window after a change. To list, switch or pin profiles from the command line, run `claude-profile help`."
                        : "Adds one line to the startup files of zsh, bash and fish. You can choose which afterwards."
                )
            }

            if vm.terminal.installed.count > 1 {
                Section {
                    Picker("Open Claude Code in", selection: Bindable(vm.terminal).selected) {
                        ForEach(vm.terminal.installed) { Text($0.name).tag($0) }
                    }
                } footer: {
                    if vm.terminal.selected.asksEachTime {
                        footnote("\(vm.terminal.selected.name) asks you to allow it each time.")
                    }
                }
            }

            Section {
                ForEach(vm.pinnedFolders, content: pinned)
                if vm.pinnedFolders.isEmpty {
                    Text("No pinned folders").foregroundStyle(.secondary)
                }
            } header: {
                Text("Pinned Folders")
            } footer: {
                VStack(alignment: .trailing, spacing: 12) {
                    footnote(
                        "`claude` always uses the chosen profile in a pinned folder and everything in it. The pin is a file named `.claude-profile` with the profile’s name on the first line, so you can also make one yourself."
                            + (vm.terminalState == .off ? " Pins work when profiles in Terminal are on." : ""))
                    Menu("Add Folder") {
                        Section("Always use") {
                            ForEach(vm.store.profiles) { profile in
                                Button("\(profile.name)…") { addFolder(for: profile) }
                            }
                        }
                    }
                    .fixedSize()
                    .disabled(vm.store.profiles.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .task { await vm.checkPinnedFolders() }
    }

    private func shell(_ status: CLIIntegrationStatus) -> some View {
        let name = status.shell.rawValue
        return LabeledContent {
            HStack(spacing: 10) {
                Button("Show File") { vm.showStartupFile(status.shell) }
                    .accessibilityLabel("Show the startup file for \(name)")
                    .disabled(!status.installed)
                // A switch with a hidden label can't be pressed with VoiceOver.
                Toggle("", isOn: Binding(get: { status.installed }, set: { vm.setShell(status.shell, on: $0) }))
                    .accessibilityLabel(name)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
        } label: {
            Text(name)
            Text(vm.shellIntegration.startupFile(for: status.shell).tildePath).lineLimit(1).truncationMode(.middle)
        }
    }

    private func pinned(_ pin: PinnedFolder) -> some View {
        let name = pin.folder.lastPathComponent
        return LabeledContent {
            HStack(spacing: 10) {
                Picker(
                    "Profile for \(name)",
                    selection: Binding(
                        get: { vm.profile(for: pin)?.id },
                        set: { id in
                            guard let profile = vm.store.profiles.first(where: { $0.id == id }) else { return }
                            vm.pinFolder(pin.folder, to: profile)
                        })
                ) {
                    if vm.profile(for: pin) == nil { Text("“\(pin.value)” is missing").tag(UUID?.none) }
                    ForEach(vm.store.profiles) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                .labelsHidden()
                .fixedSize()
                Button {
                    vm.unpin(pin)
                } label: {
                    Image(systemName: "minus.circle").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Remove the pin")
                .accessibilityLabel("Remove the pin from \(name)")
            }
        } label: {
            Text(name)
            Text(pin.isMissing ? "Folder not found" : pin.folder.deletingLastPathComponent().tildePath)
                .lineLimit(1).truncationMode(.middle)
        }
        .help(pin.folder.tildePath)
    }

    private func addFolder(for profile: Profile) {
        guard
            let folder = chooseFolder(
                message: "Choose a folder that should always use “\(profile.name)”.", "Pin Folder")
        else { return }
        vm.pinFolder(folder, to: profile)
    }
}

@MainActor
func chooseFolder(message: String, _ button: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.message = message
    panel.prompt = button
    NSApp.activate(ignoringOtherApps: true)
    return panel.runModal() == .OK ? panel.url : nil
}
