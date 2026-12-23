import SwiftUI

/// Sign in to one or both apps. Says what each needs, and what signing in
/// closes or switches.
struct SignInSheet: View {
    @Bindable var vm: AppViewModel
    let profile: Profile
    @State private var copied = false
    @Environment(\.theme) private var theme

    private static let installCommand = "curl -fsSL https://claude.ai/install.sh | bash"

    // `.unknown` counts as installed, so a slow check never hides an option.
    // The sign-in itself catches an app that really is missing.
    private var hasDesktop: Bool { vm.surfaces.desktop != .notInstalled }
    private var hasTerminal: Bool { vm.surfaces.cli != .notInstalled }

    var body: some View {
        let status = vm.status(for: profile)
        SheetLayout(
            "Sign In to “\(profile.name)”", message: "Claude Desktop and Claude Code each have their own sign-in.",
            orb: Orb(name: profile.name, hex: profile.colorHex, isActive: vm.isActive(profile), size: 48)
        ) {
            row("Claude Desktop", symbol: "macwindow", isSignedIn: hasDesktop && status.desktop.isSignedIn, desktopNote)
            {
                if hasDesktop {
                    Button(status.desktop.isSignedIn ? "Sign In Again" : "Sign In") { signIn(.desktop) }
                        .accessibilityLabel("Sign in to Claude Desktop")
                } else {
                    Link("Download…", destination: URL(string: "https://claude.ai/download")!)
                        .foregroundStyle(theme.tint.color)
                }
            }
            row(
                "Claude Code", symbol: "terminal", isSignedIn: hasTerminal && status.cli.isSignedIn,
                hasTerminal
                    ? "Opens a Terminal window." : "To install it, paste this in Terminal:\n\(Self.installCommand)"
            ) {
                if hasTerminal {
                    Button(status.cli.isSignedIn ? "Sign In Again" : "Sign In") { signIn(.cli) }
                        .accessibilityLabel("Sign in to Claude Code")
                } else {
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(Self.installCommand, forType: .string)
                    }
                    .accessibilityLabel("Copy the install command")
                }
            }
        } buttons: {
            if !hasDesktop || !hasTerminal {
                Button("Check Again") { vm.surfaces.refreshSoon(force: true) }
            }
            Spacer()
            Button(status.bothSignedIn ? "Close" : "Not Now", role: .cancel) { vm.sheet = nil }
                .keyboardShortcut(.cancelAction)
            if hasDesktop, hasTerminal, !status.desktop.isSignedIn, !status.cli.isSignedIn {
                Button("Sign In to Both") { signIn(.both) }
                    .buttonStyle(MainButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { vm.surfaces.refreshSoon() }
    }

    private var desktopNote: String {
        let switches = vm.store.activeProfileID != profile.id
        switch (switches, vm.manager.claudeApp.isClaudeRunning) {
        case _ where !hasDesktop: return "Not installed on this Mac."
        case (true, true): return "Switches to this profile. Claude Desktop closes and opens again."
        case (true, false): return "Switches to this profile and opens Claude Desktop."
        case (false, true): return "Claude Desktop closes and opens again."
        case (false, false): return "Opens Claude Desktop."
        }
    }

    private func row(
        _ name: String, symbol: String, isSignedIn: Bool, _ note: String, @ViewBuilder action: () -> some View
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(theme.tint.color)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                    if isSignedIn {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            .accessibilityLabel("Signed in")
                    }
                }
                Text(verbatim: note)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action()
        }
        .padding(.vertical, 2)
    }

    private func signIn(_ method: ProfileManager.SignInMethod) {
        vm.sheet = nil
        vm.signIn(profile, method: method)
    }
}
