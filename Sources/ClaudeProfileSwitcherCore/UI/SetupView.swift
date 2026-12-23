import SwiftUI

/// First-time setup, the update from version 1, or turning profiles on again.
struct SetupView: View {
    @Bindable var vm: AppViewModel
    @State private var name = "Personal"
    @Environment(\.theme) private var theme

    var body: some View {
        let setup = vm.plannedSetup
        // The shape of the window that follows, so that it feels like one place.
        HStack(spacing: 0) {
            welcome(setup).frame(width: 290)
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if setup == .adopt { firstProfile }
                        points
                    }
                    .padding(28)
                }
                .scrollBounceBehavior(.basedOnSize)
                buttons(setup).padding([.horizontal, .bottom], 28).padding(.top, 12)
            }
            .modifier(Paper())
            .padding([.vertical, .trailing], 8)
        }
    }

    private func welcome(_ setup: ProfileManager.Setup?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Orb(
                name: orbName(setup), hex: vm.frameHex, isActive: true, size: 96,
                ring: vm.isSwitching ? .busy : .none, onFrame: true
            )
            .reportsPosition(when: true)
            .padding(.bottom, 8)
            Text(title(setup)).font(.friendly(.largeTitle, .bold)).foregroundStyle(theme.onFrame.color)
                .accessibilityAddTraits(.isHeader)
            Text(introduction(setup)).font(.title3).foregroundStyle(theme.onFrameSecondary.color)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var firstProfile: some View {
        Card(spacing: 12) {
            CardHeader("Your first profile")
            TextField("Name of your first profile", text: $name, prompt: Text("Name"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .accessibilityLabel("Name of your first profile")
            ProfileColorPicker(hex: vm.setupColor) { vm.setupColor = $0 }
        }
        .disabled(vm.isSwitching)
    }

    private var points: some View {
        VStack(alignment: .leading, spacing: 18) {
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
    }

    private func buttons(_ setup: ProfileManager.Setup?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem = vm.setupError { ProblemLabel(problem) }
            HStack(spacing: 8) {
                if vm.isSwitching { ProgressLabel("Backing up and setting up…") }
                Spacer()
                Button("Not Now", role: .cancel) { vm.sheet = nil }
                    .keyboardShortcut(.cancelAction)
                    .disabled(vm.isSwitching)
                Button(isTurningOn(setup) ? "Turn On" : "Set Up") { vm.performSetup(profileName: name) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        vm.isSwitching
                            || setup == .adopt && name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .controlSize(.large)
        }
    }

    private func orbName(_ setup: ProfileManager.Setup?) -> String {
        switch setup {
        case .convert(let profile), .turnOn(let profile): return profile.name
        case .adopt, nil: return name.trimmingCharacters(in: .whitespaces)
        }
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
                .foregroundStyle(theme.tint.color)
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.friendly(.headline))
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
