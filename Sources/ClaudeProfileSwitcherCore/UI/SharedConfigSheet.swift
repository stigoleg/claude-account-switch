import SwiftUI

/// Installs or updates the bundled shared Claude Code setup in one profile.
public struct SharedConfigSheet: View {
    @Bindable var vm: AppViewModel
    public let profile: Profile
    public let onDone: () -> Void

    @State private var yolo: Bool
    private let initialYolo: Bool
    @State private var documentSkills = false

    public init(vm: AppViewModel, profile: Profile, onDone: @escaping () -> Void) {
        self._vm = Bindable(wrappedValue: vm)
        self.profile = profile
        self.onDone = onDone
        let enabled = vm.sharedConfig.isYoloEnabled(profileID: profile.id)
        self.initialYolo = enabled
        self._yolo = State(initialValue: enabled)
    }

    private var isInstalled: Bool { vm.sharedConfigStatus(for: profile) != .notInstalled }

    public var body: some View {
        let contents = vm.sharedConfig.bundledContents()
        SheetLayout(
            isInstalled ? "Update Shared Claude Setup" : "Add Shared Claude Setup",
            message: isInstalled
                ? "Updates every profile that uses the setup."
                : "Gives Claude Code in “\(profile.name)” a ready-made setup.",
            orb: Orb(name: profile.name, hex: profile.colorHex, isActive: vm.isActive(profile), size: 48),
            width: 520
        ) {
            Section {
                item("Instructions", "How Claude communicates, plans and writes code")
                item("Agents", contents.agents.joined(separator: ", "))
                item("Skills", contents.skills.joined(separator: ", "))
                item("Settings", "A status line, a fallback model and a fixed model for subagents")
            } footer: {
                footnote(
                    "Your own skills, hooks and settings are kept, and settings.json is backed up first. The files are in \(vm.sharedConfig.deployedURL.tildePath)."
                )
            }

            Section {
                Toggle(isOn: $documentSkills) {
                    Text("Add Anthropic’s document skills")
                    Text("For Word, PowerPoint, Excel and PDF.")
                }
                .disabled(vm.surfaces.cli == .notInstalled)
                Toggle(isOn: $yolo) {
                    Text("No permission prompts")
                    Text(
                        "Claude Code edits files and runs commands in this profile without asking you first. Mistakes can delete or change your files."
                    )
                }
                if vm.sharedConfig.jqURL() == nil {
                    StatusLabel(
                        "The status line and the subagent model need jq. Install it with “brew install jq”.",
                        symbol: "exclamationmark.triangle.fill", color: .orange
                    )
                    .textSelection(.enabled)
                }
            }
        } buttons: {
            Spacer()
            Button("Cancel", role: .cancel, action: onDone)
                .keyboardShortcut(.cancelAction)
            Button(isInstalled ? "Update" : "Add") {
                // Only an explicit change touches the permission keys.
                vm.installSharedConfig(
                    profile, yolo: yolo == initialYolo ? nil : yolo, documentSkills: documentSkills)
                onDone()
            }
            .buttonStyle(MainButtonStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(vm.isSwitching)
        }
    }

    private func item(_ title: String, _ detail: String) -> some View {
        LabeledContent(title) {
            Text(detail).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
        }
    }
}
