import SwiftUI

/// First-time setup, the update from version 1, or turning profiles on again.
struct SetupView: View {
    @Bindable var vm: AppViewModel
    @State private var name = "Personal"

    var body: some View {
        let setup = vm.plannedSetup
        VStack(spacing: 24) {
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                Text(title(setup)).font(.largeTitle).bold()
                Text(introduction(setup)).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 16) {
                point(
                    "externaldrive.badge.checkmark", "Your data is safe",
                    "Your Claude data is backed up first. Nothing is deleted.")
                point(
                    "terminal", "Works in Terminal",
                    "A line is added to your shell startup files, so that claude uses the right profile. Close open Claude Code sessions before you continue."
                )
                point(
                    "person.badge.key", "One more sign-in",
                    "Each profile has its own, so you sign in to Claude Code again. Claude Desktop stays signed in.")
            }

            if setup == .adopt {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Name of your first profile").accessibilityHidden(true)
                    TextField("Name of your first profile", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.large)
                }
            }
            if let problem = vm.setupError { ProblemLabel(problem) }

            HStack(spacing: 8) {
                if vm.isSwitching { ProgressLabel("Backing up and setting up…") }
                Spacer()
                Button("Not Now", role: .cancel) { vm.sheet = nil }
                    .keyboardShortcut(.cancelAction)
                    .disabled(vm.isSwitching)
                Button(isTurningOn(setup) ? "Turn On" : "Set Up") { vm.performSetup(profileName: name) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        vm.isSwitching
                            || setup == .adopt && name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .controlSize(.large)
        }
        .padding(28)
        .frame(width: 480)
        // Grow with the content instead of squeezing the text.
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(vm.isSwitching)
    }

    private func isTurningOn(_ setup: ProfileManager.Setup?) -> Bool {
        if case .turnOn = setup { return true }
        return false
    }

    private func title(_ setup: ProfileManager.Setup?) -> String {
        switch setup {
        case .convert: return "Update Your Profiles"
        case .turnOn: return "Turn Profiles On Again"
        case .adopt, nil: return "Welcome to Claude Profile Switcher"
        }
    }

    private func introduction(_ setup: ProfileManager.Setup?) -> String {
        switch setup {
        case .convert:
            return "This version stores profiles in a new way that also works with Cowork. Your profiles are kept."
        case .turnOn(let profile):
            return "“\(profile.name)” becomes your active profile, with the Claude data you use now."
        case .adopt, nil:
            return
                "Use several Claude accounts on one Mac, each with its own profile. What you have in Claude now becomes the first one."
        }
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title)
                .foregroundStyle(.tint)
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
