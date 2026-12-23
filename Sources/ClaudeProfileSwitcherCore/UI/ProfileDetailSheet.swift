import SwiftUI

/// Everything about one profile, and everything you can do with it.
struct ProfileDetailSheet: View {
    @Bindable var vm: AppViewModel
    /// As it was when the sheet opened; `profile` is what it is now.
    let opened: Profile
    @State private var name: String
    @State private var problem: String?
    @State private var confirmsDelete = false

    init(vm: AppViewModel, profile: Profile) {
        self._vm = Bindable(wrappedValue: vm)
        self.opened = profile
        self._name = State(initialValue: profile.name)
    }

    private var profile: Profile { vm.store.profiles.first { $0.id == opened.id } ?? opened }
    private var isActive: Bool { profile.id == vm.store.activeProfileID }
    private var canChange: Bool {
        vm.layoutHealth == .healthy && !vm.isSwitching && vm.localState(for: profile) != .setupRequired
    }

    var body: some View {
        let status = vm.status(for: profile)
        SheetLayout(profile.name) {
            Section {
                HStack(spacing: 12) {
                    ProfileIcon(name: profile.name, color: profile.color, size: 40)
                    TextField("Name", text: $name).onSubmit { save() }
                }
                LabeledContent("Color") {
                    ProfileColorPicker(hex: profile.colorHex) { vm.setColor(profile, hex: $0) }
                }
                if let problem { ProblemLabel(problem) }
            }

            Section("Sign-In") {
                signIn("Claude Desktop", status.desktop, installed: vm.surfaces.desktop != .notInstalled, .desktop)
                signIn("Claude Code", status.cli, installed: vm.surfaces.cli != .notInstalled, .cli)
            }

            if let usage = vm.planUsage[profile.id] {
                LabeledContent {
                    VStack(alignment: .trailing) {
                        if let limit = usage.fiveHour { limitText("5-hour limit", limit) }
                        if let limit = usage.sevenDay { limitText("Weekly limit", limit) }
                    }
                } label: {
                    Text("Usage")
                    Text("As of \(PlanUsage.time(usage.readAt)), from Claude Code")
                }
                .help("Updates while you use Claude Code in a terminal")
            }

            Section {
                sharedSetup
                LabeledContent("Copy settings from another profile") {
                    Button("Copy…") { open(WindowSheet.copyConfig) }
                        .accessibilityLabel("Copy settings from another profile")
                        .disabled(!canChange || vm.store.profiles.count < 2)
                }
                LabeledContent("Files") {
                    Button("Show in Finder") { vm.showInFinder(profile) }
                }
            }
        } buttons: {
            Button("Delete Profile…") { confirmsDelete = true }
                .disabled(isActive || vm.layoutHealth != .healthy || vm.isSwitching)
                .help(isActive ? "Switch to another profile to delete this one." : "")
            Spacer()
            Button("Done") { if save() { vm.sheet = nil } }
                .keyboardShortcut(.defaultAction)
        }
        .confirmsDeletion(of: profile, isPresented: $confirmsDelete, vm: vm) { vm.sheet = nil }
        // Esc closes without keeping an unfinished name.
        .background {
            Button("Close") { vm.sheet = nil }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    /// Another sheet takes this one's place, so keep the name first.
    private func open(_ sheet: (Profile) -> WindowSheet) {
        if save() { vm.sheet = sheet(profile) }
    }

    @discardableResult
    private func save() -> Bool {
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard new != profile.name else { return true }
        do {
            try vm.rename(profile, to: new)
            problem = nil
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    private func signIn(_ app: String, _ status: SurfaceStatus, installed: Bool, _ surface: Surface) -> some View {
        LabeledContent {
            if installed, status.isSignedIn {
                Button("Sign Out…") { vm.requestSignOut(profile, surface: surface) }
                    .accessibilityLabel("Sign out of \(app)")
                    .disabled(!canChange)
            } else {
                Button("Sign In…") { open(WindowSheet.signIn) }
                    .accessibilityLabel("Sign in to \(app)")
                    .disabled(!canChange)
            }
        } label: {
            Text(app)
            Text(signInText(status, installed: installed))
        }
        .help(status.note ?? "")
    }

    private func limitText(_ name: String, _ limit: PlanUsage.Limit) -> some View {
        Text("\(name) \(limit.percentText), resets \(PlanUsage.time(limit.resetsAt))")
    }

    private func signInText(_ status: SurfaceStatus, installed: Bool) -> String {
        switch status.state {
        case _ where !installed: return "Not installed"
        case .signedIn: return "Signed in"
        case .signedOut: return "Not signed in"
        case .checking: return "Checking…"
        case .unknown: return "Can’t check right now"
        }
    }

    @ViewBuilder
    private var sharedSetup: some View {
        let shared = vm.sharedConfigStatus(for: profile)
        LabeledContent {
            if shared == .notInstalled {
                Button("Add…") { open(WindowSheet.sharedSetup) }
                    .accessibilityLabel("Add the shared Claude setup")
            } else {
                Button("Update…") { open(WindowSheet.sharedSetup) }
                    .accessibilityLabel("Update the shared Claude setup")
                Button("Remove…") { vm.requestRemoveSharedConfig(profile) }
                    .accessibilityLabel("Remove the shared Claude setup")
            }
        } label: {
            Text("Shared Claude setup")
            Text(sharedSetupText(shared))
        }
        .disabled(!canChange || !vm.sharedConfig.isAvailable)
        if vm.sharedConfig.isYoloEnabled(profileID: profile.id) {
            StatusLabel(
                "Claude Code edits files and runs commands in this profile without asking.",
                symbol: "exclamationmark.shield.fill", color: .orange)
        }
    }

    private func sharedSetupText(_ status: SharedConfigStatus) -> String {
        switch status {
        case .notInstalled: return "Ready-made instructions, agents and skills for Claude Code"
        case .outdated: return "An update is available"
        case .broken(let problems): return "Needs repair: \(problems.joined(separator: ", "))"
        default: return "Added"
        }
    }
}
