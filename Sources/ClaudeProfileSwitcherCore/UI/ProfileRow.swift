import SwiftUI

/// One profile in the list: who it is, whether it is ready, and the next step.
struct ProfileRow: View {
    @Bindable var vm: AppViewModel
    let profile: Profile
    /// False while profiles are off, not set up or in need of repair.
    let isUsable: Bool
    @State private var confirmsDelete = false

    private var isActive: Bool { profile.id == vm.store.activeProfileID }
    private var needsLocalSetup: Bool { vm.localState(for: profile) == .setupRequired }
    private var isSigningIn: Bool {
        vm.signingInProfileID == profile.id || vm.isWaitingForTerminalSignIn(profile)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ProfileIcon(name: profile.name, color: profile.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.name).lineLimit(1)
                    if isUsable { status }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                if isUsable { buttons }
            }
            if isUsable { progress }
        }
        .padding(.vertical, 2)
        .contextMenu { if isUsable { menu } }
        .confirmsDeletion(of: profile, isPresented: $confirmsDelete, vm: vm)
    }

    // MARK: - Status

    @ViewBuilder
    private var status: some View {
        HStack(spacing: 5) {
            if isActive {
                Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.green)
                    .accessibilityHidden(true)
            }
            Text(statusText).lineLimit(1)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        if case .broken = vm.sharedConfigStatus(for: profile) {
            StatusLabel("The shared Claude setup needs repair", symbol: "exclamationmark.triangle.fill", color: .orange)
                .font(.subheadline)
        }
    }

    private var statusText: String {
        isActive ? "Active – \(vm.signInText(for: profile))" : vm.signInText(for: profile)
    }

    // MARK: - Actions

    @ViewBuilder
    private var buttons: some View {
        Group {
            if needsLocalSetup {
                Button("Set Up") { vm.setupLocalProfile(profile) }
                    .accessibilityLabel("Set up \(profile.name) on this Mac")
            } else {
                if vm.signInNote(for: profile) != nil, !isSigningIn {
                    Button("Sign In…") { vm.sheet = .signIn(profile) }
                        .accessibilityLabel("Sign in to \(profile.name)")
                }
                if !isActive {
                    Button("Switch") { vm.requestSwitch(to: profile) }
                        .accessibilityLabel("Switch to \(profile.name)")
                }
            }
        }
        .disabled(vm.isSwitching)
        Button {
            vm.sheet = .details(profile)
        } label: {
            Image(systemName: "info.circle").imageScale(.large).foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help("Show details")
        .accessibilityLabel("Details for \(profile.name)")
    }

    /// The same as in the details, for people who Control-click.
    @ViewBuilder
    private var menu: some View {
        if !needsLocalSetup {
            Button("Switch to “\(profile.name)”") { vm.requestSwitch(to: profile) }
                .disabled(isActive || vm.isSwitching)
            OpenClaudeCodeMenu(vm: vm, profile: profile)
            Button("Sign In…") { vm.sheet = .signIn(profile) }
                .disabled(vm.isSwitching)
            Divider()
        }
        Button("Show Details") { vm.sheet = .details(profile) }
        Button("Show in Finder") { vm.showInFinder(profile) }
        Divider()
        Button("Delete…", role: .destructive) { confirmsDelete = true }
            .disabled(isActive || vm.isSwitching)
    }

    // MARK: - Progress

    @ViewBuilder
    private var progress: some View {
        if vm.signingInProfileID == profile.id, let text = vm.signInStatusText {
            waiting(text, button: "Cancel") { vm.cancelSignIn() }
        } else if vm.isWaitingForTerminalSignIn(profile) {
            waiting(
                "Complete the sign-in in the terminal window. This updates when you are done.", button: "Stop Waiting"
            ) { vm.stopWaitingForTerminalSignIn(profile) }
        }
        if let failure = vm.signInFailure, failure.profileID == profile.id {
            HStack(alignment: .firstTextBaseline) {
                ProblemLabel(failure.message).font(.callout)
                Spacer(minLength: 8)
                Button("Try Again") { vm.signIn(profile, method: failure.method) }
                Button("Dismiss") { vm.signInFailure = nil }
            }
        }
    }

    private func waiting(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(button, action: action)
        }
    }
}

extension View {
    func confirmsDeletion(
        of profile: Profile, isPresented: Binding<Bool>, vm: AppViewModel, then: @escaping () -> Void = {}
    ) -> some View {
        confirmationDialog("Delete “\(profile.name)”?", isPresented: isPresented) {
            Button("Move to Trash") {
                vm.delete(profile)
                then()
            }
        } message: {
            Text("Its settings, history and sign-in are moved to the Trash.")
        }
    }
}
