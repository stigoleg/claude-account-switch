import SwiftUI

/// The profiles, and below them what is not about one of them.
struct Sidebar: View {
    @Bindable var vm: AppViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        let shown = vm.shownPage
        VStack(alignment: .leading, spacing: 2) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(vm.store.profiles.enumerated()), id: \.element.id) { index, profile in
                        ProfileItem(vm: vm, profile: profile, number: index + 1, isShown: shown == .profile(profile.id))
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollBounceBehavior(.basedOnSize)

            if vm.isWaitingForClaudeCode {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for Claude Code…").font(.callout).foregroundStyle(theme.onFrameSecondary.color)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 6)
            }
            Group {
                Button {
                    vm.sheet = .newProfile
                } label: {
                    label("New Profile", symbol: "plus")
                }
                .buttonStyle(FrameButtonStyle())
                .keyboardShortcut("n", modifiers: .command)
                .disabled(vm.layoutHealth != .healthy)

                Button {
                    if case .settings = shown { return }
                    vm.page = .settings(vm.diagnosticsHasErrors ? .repair : .general)
                } label: {
                    HStack {
                        label("Settings", symbol: "gearshape")
                        Spacer(minLength: 0)
                        if vm.diagnosticsHasErrors {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .accessibilityLabel("Problems found")
                        }
                    }
                }
                .buttonStyle(FrameButtonStyle(isSelected: isSettings(shown)))
                .accessibilityAddTraits(isSettings(shown) ? .isSelected : [])
                .keyboardShortcut(",", modifiers: .command)
            }
            .padding(.horizontal, 10)
        }
        // Below the window's own buttons.
        .padding(.top, 46)
        .padding(.bottom, 12)
        // VoiceOver reads this side first, and not line by line across the window.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Profiles")
        // The window keeps its views when it is closed.
        .task(id: vm.profilesWindowVisible) {
            // It was just opened, which macOS takes a moment to notice.
            var isSeen = true
            while vm.profilesWindowVisible, !Task.isCancelled {
                if isSeen { await vm.refreshUsage() }
                try? await Task.sleep(for: .seconds(isSeen ? 30 : 3))
                // Nobody looks while it is minimized or behind other windows.
                isSeen = NSApp.windows.contains {
                    $0.styleMask.contains(.titled) && $0.occlusionState.contains(.visible)
                }
            }
        }
    }

    private func isSettings(_ page: WindowPage?) -> Bool {
        if case .settings = page { return true }
        return false
    }

    private func label(_ text: String, symbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 28).accessibilityHidden(true)
            Text(text)
        }
    }
}

private struct ProfileItem: View {
    @Bindable var vm: AppViewModel
    let profile: Profile
    let number: Int
    let isShown: Bool
    @State private var confirmsDelete = false

    var body: some View {
        let isActive = vm.isActive(profile)
        Button {
            vm.page = .profile(profile.id)
        } label: {
            HStack(spacing: 10) {
                let ring = vm.ring(for: profile)
                Orb(
                    name: profile.name, hex: profile.colorHex, isActive: isActive, size: ring == .none ? 18 : 28,
                    ring: ring, onFrame: true
                )
                .frame(width: 28)
                .reportsPosition(when: isActive)
                Text(profile.name).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if vm.layoutHealth == .healthy, let note = vm.signInNote(for: profile) {
                    Image(systemName: "exclamationmark.circle").help(note)
                }
            }
        }
        .buttonStyle(FrameButtonStyle(isSelected: isShown))
        .keyboardShortcut(number < 10 ? KeyboardShortcut(KeyEquivalent(Character("\(number)"))) : nil)
        .modifier(UsageOnHover(vm: vm, profile: profile))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(profile.name)
        .accessibilityValue(
            [isActive ? "Active" : nil, vm.layoutHealth == .healthy ? vm.spokenNote(for: profile) : nil]
                .compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityAddTraits(isShown ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { vm.page = .profile(profile.id) }
        .contextMenu { if vm.layoutHealth == .healthy { menu(isActive) } }
        .confirmsDeletion(of: profile, isPresented: $confirmsDelete, vm: vm)
    }

    /// The same as on the page, for people who Control-click.
    @ViewBuilder
    private func menu(_ isActive: Bool) -> some View {
        if vm.localState(for: profile) != .setupRequired {
            Button("Switch to “\(profile.name)”") { vm.requestSwitch(to: profile) }
                .disabled(isActive || !vm.canSwitch(to: profile))
            OpenClaudeCodeMenu(vm: vm, profile: profile)
            Button("Sign In…") { vm.sheet = .signIn(profile) }
                .disabled(vm.isSwitching)
            Divider()
        }
        Button("Show in Finder") { vm.showInFinder(profile) }
        Divider()
        Button("Delete…", role: .destructive) { confirmsDelete = true }
            .disabled(isActive || vm.isSwitching)
    }
}

/// A row on the colored frame.
struct FrameButtonStyle: ButtonStyle {
    var isSelected = false
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.friendly(.body, isSelected ? .semibold : .medium))
            .foregroundStyle(theme.onFrame.color)
            .opacity(isEnabled ? 1 : 0.45)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .background(
                theme.selection.color.opacity(isSelected ? 1 : isHovered && isEnabled ? 0.45 : 0),
                in: .rect(cornerRadius: 9, style: .continuous)
            )
            .contentShape(.rect(cornerRadius: 9))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.snappy(duration: 0.18), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

extension View {
    func confirmsDeletion(of profile: Profile, isPresented: Binding<Bool>, vm: AppViewModel) -> some View {
        confirmationDialog("Delete “\(profile.name)”?", isPresented: isPresented) {
            Button("Move to Trash") { vm.delete(profile) }
        } message: {
            Text("Its settings, history and sign-in are moved to the Trash.")
        }
    }
}
