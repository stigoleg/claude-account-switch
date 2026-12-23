import SwiftUI

/// Everything about one profile, and everything you can do with it.
struct ProfilePage: View {
    @Bindable var vm: AppViewModel
    let profile: Profile
    @State private var isEditing = false
    @State private var confirmsDelete = false
    @Environment(\.theme) private var theme

    private var isActive: Bool { vm.isActive(profile) }
    private var needsLocalSetup: Bool { vm.localState(for: profile) == .setupRequired }
    private var canChange: Bool { vm.layoutHealth == .healthy && !vm.isSwitching && !needsLocalSetup }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageNotices(vm: vm)
                hero.padding(.vertical, 10)
                progress
                if vm.showsPins(of: profile) {
                    HStack(spacing: 14) {
                        app("Claude Desktop", "macwindow", .desktop, installed: vm.surfaces.desktop != .notInstalled)
                        app("Claude Code", "terminal", .cli, installed: vm.surfaces.cli != .notInstalled)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if let usage = vm.planUsage[profile.id] { self.usage(usage) }
                    ProfileFolders(vm: vm, profile: profile)
                }
                more
            }
            .padding(24)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .confirmsDeletion(of: profile, isPresented: $confirmsDelete, vm: vm)
    }

    // MARK: - Who

    private var hero: some View {
        HStack(alignment: .center, spacing: 18) {
            Orb(name: profile.name, hex: profile.colorHex, isActive: isActive, size: 84, ring: ring)
            if isEditing {
                ProfileEditor(vm: vm, profile: profile) { isEditing = false }
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(profile.name)
                            .font(.friendly(.largeTitle, .bold))
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(profile.name)
                            .accessibilityAddTraits(.isHeader)
                            .onTapGesture { isEditing = true }
                        Button {
                            isEditing = true
                        } label: {
                            Image(systemName: "pencil").foregroundStyle(theme.tint.color).padding(4)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help("Change the name and color")
                        .accessibilityLabel("Change the name and color")
                    }
                    Text(status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                nextStep
            }
        }
    }

    private var ring: Orb.Ring {
        if vm.isBusy(profile) { return .busy }
        return vm.planUsage[profile.id]?.fiveHour.map { .usage($0.usedPercentage / 100) } ?? .none
    }

    private var status: String {
        if vm.switchingTo == profile.id { return "Switching…" }
        guard vm.layoutHealth == .healthy else { return "Not in use" }
        if needsLocalSetup { return "Created on another Mac" }
        return isActive ? "Active now, in Claude Desktop and new terminal sessions" : "Not active"
    }

    /// One button: what makes this profile the one in use.
    @ViewBuilder
    private var nextStep: some View {
        Group {
            if vm.layoutHealth != .healthy {
                EmptyView()
            } else if needsLocalSetup {
                Button("Set Up on This Mac") { vm.setupLocalProfile(profile) }
            } else if !isActive {
                Button("Switch to This Profile") { vm.requestSwitch(to: profile) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel("Switch to \(profile.name)")
            }
        }
        .buttonStyle(MainButtonStyle())
        .controlSize(.large)
        .disabled(vm.isSwitching)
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
            Card {
                HStack(alignment: .firstTextBaseline) {
                    ProblemLabel(failure.message)
                    Spacer(minLength: 8)
                    Button("Try Again") { vm.signIn(profile, method: failure.method) }
                    Button("Dismiss") { vm.signInFailure = nil }
                }
            }
        }
    }

    private func waiting(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        Card {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(button, action: action)
            }
        }
    }

    // MARK: - Sign-in

    private func app(_ name: String, _ symbol: String, _ surface: Surface, installed: Bool) -> some View {
        let status = surface == .desktop ? vm.status(for: profile).desktop : vm.status(for: profile).cli
        let isSignedIn = installed && status.isSignedIn
        return Card {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(theme.tint.color).accessibilityHidden(true)
                Text(name).font(.friendly(.headline))
            }
            HStack(spacing: 6) {
                if isSignedIn {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                }
                Text(text(status, installed: installed)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if isSignedIn {
                    Button("Sign Out…") { vm.requestSignOut(profile, surface: surface) }
                        .accessibilityLabel("Sign out of \(name)")
                } else {
                    Button("Sign In…") { vm.sheet = .signIn(profile) }
                        .accessibilityLabel("Sign in to \(name)")
                }
            }
            .disabled(!canChange)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .help(status.note ?? "")
    }

    private func text(_ status: SurfaceStatus, installed: Bool) -> String {
        switch status.state {
        case _ where !installed: return "Not installed"
        case .signedIn: return "Signed in"
        case .signedOut: return "Not signed in"
        case .checking: return "Checking…"
        case .unknown: return "Can’t check right now"
        }
    }

    // MARK: - Usage

    private func usage(_ usage: PlanUsage) -> some View {
        Card {
            CardHeader("Usage", note: "As of \(PlanUsage.time(usage.readAt)), from Claude Code")
            HStack(alignment: .top, spacing: 24) {
                if let limit = usage.fiveHour { bar("5-hour limit", limit) }
                if let limit = usage.sevenDay { bar("Weekly limit", limit) }
            }
        }
        .help("Updates while you use Claude Code in a terminal")
    }

    private func bar(_ name: String, _ limit: PlanUsage.Limit) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(name)
                Spacer(minLength: 8)
                Text(limit.percentText).font(.friendly(.title3)).monospacedDigit()
            }
            UsageBar(used: limit.usedPercentage / 100)
            Text("Resets \(PlanUsage.time(limit.resetsAt))").font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - The rest

    private var more: some View {
        Card(spacing: 0) {
            if !needsLocalSetup {
                sharedSetup
                Divider().padding(.vertical, 10)
                PageRow("Copy settings from another profile", "MCP servers, plugins, skills and settings") {
                    Button("Copy…") { vm.sheet = .copyConfig(profile) }
                        .accessibilityLabel("Copy settings from another profile")
                        .disabled(!canChange || vm.store.profiles.count < 2)
                }
                Divider().padding(.vertical, 10)
            }
            PageRow("Files") {
                Button("Show in Finder") { vm.showInFinder(profile) }
            }
            Divider().padding(.vertical, 10)
            PageRow(
                "Delete this profile",
                isActive ? "Switch to another profile to delete this one." : "Its files are moved to the Trash."
            ) {
                Button("Delete…") { confirmsDelete = true }
                    .accessibilityLabel("Delete \(profile.name)")
                    .disabled(isActive || vm.layoutHealth != .healthy || vm.isSwitching)
            }
        }
    }

    @ViewBuilder
    private var sharedSetup: some View {
        let shared = vm.sharedConfigStatus(for: profile)
        PageRow("Shared Claude setup", sharedSetupText(shared)) {
            Group {
                if shared == .notInstalled {
                    Button("Add…") { vm.sheet = .sharedSetup(profile) }
                        .accessibilityLabel("Add the shared Claude setup")
                } else {
                    Button("Update…") { vm.sheet = .sharedSetup(profile) }
                        .accessibilityLabel("Update the shared Claude setup")
                    Button("Remove…") { vm.requestRemoveSharedConfig(profile) }
                        .accessibilityLabel("Remove the shared Claude setup")
                }
            }
            .disabled(!canChange || !vm.sharedConfig.isAvailable)
        }
        if case .broken = shared {
            StatusLabel("This needs repair. Choose Update.", symbol: "exclamationmark.triangle.fill", color: .orange)
                .padding(.top, 8)
        }
        if vm.sharedConfig.isYoloEnabled(profileID: profile.id) {
            StatusLabel(
                "Claude Code edits files and runs commands in this profile without asking.",
                symbol: "exclamationmark.shield.fill", color: .orange
            )
            .padding(.top, 8)
        }
    }

    private func sharedSetupText(_ status: SharedConfigStatus) -> String {
        switch status {
        case .notInstalled: return "Ready-made instructions, agents and skills for Claude Code"
        case .outdated: return "An update is available"
        case .broken(let problems): return "Missing or changed: \(problems.joined(separator: ", "))"
        default: return "Added"
        }
    }
}

/// The folders where `claude` always uses this profile.
private struct ProfileFolders: View {
    @Bindable var vm: AppViewModel
    let profile: Profile
    @Environment(\.theme) private var theme

    var body: some View {
        let pins = vm.pinnedFolders.filter { vm.profile(for: $0)?.id == profile.id }
        Card {
            CardHeader(
                "Folders",
                note: vm.terminalState == .off
                    ? "Turn on profiles in Terminal, in Settings, to use pinned folders."
                    : "claude always uses “\(profile.name)” in these folders and everything in them.")
            ForEach(pins) { pin in
                Divider()
                row(pin)
            }
            HStack {
                Button("Pin a Folder…", action: add)
                Spacer(minLength: 8)
                OpenClaudeCodeMenu(vm: vm, profile: profile, look: .button).fixedSize()
            }
            .padding(.top, pins.isEmpty ? 0 : 4)
        }
        .task { await vm.checkPinnedFolders() }
    }

    private func row(_ pin: PinnedFolder) -> some View {
        let name = pin.folder.lastPathComponent
        return HStack(spacing: 10) {
            Image(systemName: pin.isMissing ? "questionmark.folder" : "folder.fill")
                .foregroundStyle(theme.tint.color).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(pin.isMissing ? "Folder not found" : pin.folder.deletingLastPathComponent().tildePath)
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .lineLimit(1).truncationMode(.middle)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Menu {
                Section("Use another profile") {
                    ForEach(vm.store.profiles.filter { $0.id != profile.id }) { other in
                        Button(other.name) { vm.pinFolder(pin.folder, to: other) }
                    }
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([pin.folder]) }
                    .disabled(pin.isMissing)
                Divider()
                Button("Remove the Pin") { vm.unpin(pin) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More for \(name)")
        }
        .help(pin.folder.tildePath)
    }

    private func add() {
        guard
            let folder = chooseFolder(
                message: "Choose a folder that should always use “\(profile.name)”.", "Pin Folder")
        else { return }
        vm.pinFolder(folder, to: profile)
    }
}

/// The name and color, in place of the heading.
struct ProfileEditor: View {
    @Bindable var vm: AppViewModel
    let profile: Profile
    let onDone: () -> Void
    @State private var name: String
    @State private var originalHex: String
    @State private var problem: String?
    @FocusState private var nameFocused: Bool

    init(vm: AppViewModel, profile: Profile, onDone: @escaping () -> Void) {
        self._vm = Bindable(wrappedValue: vm)
        self.profile = profile
        self.onDone = onDone
        self._name = State(initialValue: profile.name)
        self._originalHex = State(initialValue: profile.colorHex)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Name", text: $name)
                    .font(.friendly(.title2))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($nameFocused)
                    .onSubmit(save)
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Done", action: save)
                    .buttonStyle(MainButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            ProfileColorPicker(hex: profile.colorHex) { vm.setColor(profile, hex: $0) }
            if let problem { ProblemLabel(problem) }
        }
        .onAppear { nameFocused = true }
    }

    /// The color changes at once, so that you see it on the page.
    private func cancel() {
        if profile.colorHex != originalHex { vm.setColor(profile, hex: originalHex) }
        onDone()
    }

    private func save() {
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard new != profile.name else { return onDone() }
        do {
            try vm.rename(profile, to: new)
            onDone()
        } catch {
            problem = error.localizedDescription
        }
    }
}

struct CardHeader: View {
    let title: String
    let note: String?

    init(_ title: String, note: String? = nil) {
        self.title = title
        self.note = note
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.friendly(.headline)).accessibilityAddTraits(.isHeader)
            if let note {
                Text(note).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// What it is on the left, what you can do on the right.
struct PageRow<Actions: View>: View {
    let title: String
    let note: String?
    @ViewBuilder let actions: Actions

    init(_ title: String, _ note: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.note = note
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let note {
                    Text(note).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            actions
        }
    }
}

/// At the top of every profile's page, shown only when there is something to do.
struct PageNotices: View {
    @Bindable var vm: AppViewModel

    var body: some View {
        switch vm.layoutHealth {
        case .healthy:
            if vm.diagnosticsHasErrors { repair("Something needs repair.") }
        case .turnedOff:
            notice("Profiles are turned off. Claude uses its standard folders.", symbol: "power", color: .secondary) {
                Button("Turn On…") { vm.sheet = .setup }
            }
        case .migrationRequired:
            notice("Finish setup to start using profiles.", symbol: "info.circle.fill", color: .accentColor) {
                Button("Set Up…") { vm.sheet = .setup }
            }
        case .recoveryRequired: repair("Something needs repair before you can switch profiles.")
        case .unsupportedFilesystem(let detail): repair(detail)
        }
        ForEach(vm.pendingRemoteDeletionProfiles) { deletedElsewhere($0) }
    }

    private func repair(_ text: String) -> some View {
        notice(text, symbol: "exclamationmark.triangle.fill", color: .orange) {
            Button("Diagnose & Repair…") { vm.page = .settings(.repair) }
        }
    }

    private func deletedElsewhere(_ profile: Profile) -> some View {
        let isActive = profile.id == vm.store.activeProfileID
        return notice(
            "“\(profile.name)” was deleted on another Mac."
                + (isActive ? " Switch to another profile to delete it here too." : ""),
            symbol: "icloud", color: .secondary
        ) {
            Button("Keep") { vm.keepPendingRemoteProfile(profile) }
            Button("Move to Trash") { vm.acceptPendingRemoteDeletion(profile) }
                .disabled(isActive)
        }
    }

    private func notice(
        _ text: String, symbol: String, color: Color, @ViewBuilder actions: () -> some View
    ) -> some View {
        Card {
            HStack(spacing: 8) {
                StatusLabel(text, symbol: symbol, color: color)
                Spacer(minLength: 8)
                actions()
            }
        }
    }
}
