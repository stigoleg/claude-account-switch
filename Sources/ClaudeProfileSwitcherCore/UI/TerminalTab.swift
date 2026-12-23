import SwiftUI

public enum TerminalState: Equatable {
    case checking, off, on, needsRepair

    init(shells: [CLIIntegrationStatus], helperWorks: Bool) {
        if !shells.contains(where: \.installed) {
            self = .off
        } else {
            self = helperWorks && shells.allSatisfy(\.installed) ? .on : .needsRepair
        }
    }
}

struct TerminalTab: View {
    @Bindable var vm: AppViewModel
    @State private var pinProfileID: UUID?

    var body: some View {
        let isUsable = vm.layoutHealth == .healthy
        Form {
            Section {
                Toggle(
                    isOn: Binding(
                        get: { vm.terminalState == .on || vm.terminalState == .needsRepair },
                        set: { $0 ? vm.turnOnTerminal() : vm.turnOffTerminal() })
                ) {
                    Text("Use profiles in Terminal")
                    Text("The `claude` command uses your active profile. Open sessions keep the one they started with.")
                }
                .disabled(!isUsable || vm.terminalState == .checking)

                if vm.terminalState == .on || vm.terminalState == .needsRepair {
                    LabeledContent("Shells") {
                        HStack(spacing: 14) {
                            ForEach(vm.cliIntegrationStatuses, id: \.shell, content: shell)
                        }
                    }
                }
                if vm.terminalState == .needsRepair {
                    HStack {
                        StatusLabel(
                            "This doesn’t work everywhere yet.", symbol: "exclamationmark.triangle.fill",
                            color: .orange)
                        Spacer()
                        Button("Repair") { vm.turnOnTerminal() }.disabled(!isUsable)
                    }
                }
            } footer: {
                footnote(
                    "Adds one line to the startup files of zsh, bash and fish. Open a new terminal window after a change."
                )
            }

            Section {
                Picker("Always use", selection: $pinProfileID) {
                    Text("Choose a profile").tag(UUID?.none)
                    ForEach(vm.store.profiles) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                LabeledContent("In this folder and everything in it") {
                    Button("Choose Folder…", action: chooseFolder)
                        .disabled(pinProfile == nil)
                }
                if let result = vm.pinResult {
                    StatusLabel(result, symbol: "checkmark.circle.fill", color: .green)
                }
            } header: {
                Text("Pin a Folder to a Profile")
            } footer: {
                footnote(
                    "Saves a small file named `.claude-profile` in the folder. Delete it to remove the pin."
                        + (vm.terminalState == .off ? " Pins work when profiles in Terminal are on." : ""))
            }
        }
        .formStyle(.grouped)
    }

    private var pinProfile: Profile? { vm.store.profiles.first { $0.id == pinProfileID } }

    private func shell(_ status: CLIIntegrationStatus) -> some View {
        HStack(spacing: 4) {
            Image(systemName: status.installed ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(status.installed ? Color.green : Color.secondary)
            Text(status.shell.rawValue)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(status.shell.rawValue): \(status.installed ? "on" : "off")")
    }

    private func chooseFolder() {
        guard let profile = pinProfile else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose a folder that should always use “\(profile.name)”."
        panel.prompt = "Pin Folder"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        vm.pinFolder(folder, to: profile)
    }
}
