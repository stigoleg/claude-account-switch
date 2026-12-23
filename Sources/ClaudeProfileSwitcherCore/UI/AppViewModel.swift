import AppKit
import Foundation
import Observation
import SwiftUI

/// The single source of truth wired up to the menu bar UI.
/// Owns ProfileStore + ProfileManager and exposes loading/error state.
@MainActor
@Observable
public final class AppViewModel {
    public let store: ProfileStore
    public let manager: ProfileManager
    private let launchAtLogin = LaunchAtLoginService()
    public let shellIntegration: ShellIntegrationService
    public let sync: ProfileSyncService
    public let desktopHint: DesktopHintWatcher
    /// Which Claude surfaces (Desktop / CLI) are installed on this machine.
    /// The UI reads this to hide or disable impossible options.
    public let surfaces: SurfaceAvailability
    public let diagnostics: DiagnosticsService
    public let sharedConfig: SharedConfigService
    public let updates: UpdateService
    private var updateTask: Task<Void, Never>?

    public var isSwitching = false
    public var lastError: String?
    /// Good news or information; never shown as an error.
    public var notice: String?
    /// Tracked by ProfilesWindow's onAppear/onDisappear so `reportError` knows
    /// whether the window-scoped alert will actually be seen.
    public var profilesWindowVisible = false
    /// The pane that was open last is shown the next time too.
    public var selectedTab: WindowTab {
        didSet { if savesSettings { UserDefaults.standard.set(selectedTab.rawValue, forKey: Self.selectedTabKey) } }
    }
    /// The one sheet on the window. Setting another replaces it, so a
    /// follow-up never opens on top of the sheet that led to it.
    public var sheet: WindowSheet?
    /// Shown inside the setup sheet, which stays open to try again.
    public private(set) var setupError: String?
    public var signInPhase: ProfileManager.SignInPhase?
    public var signingInProfileID: UUID?
    /// When a sign-in started — drives the elapsed-time display.
    public var signInStartedAt: Date?
    /// Set when a sign-in fails; shown in the profile's row with Try Again.
    public var signInFailure: SignInFailure?
    private var signInTask: Task<Void, Never>?
    /// Profiles whose sign-in the user is completing in a terminal window.
    private var terminalSignIns: [UUID: Task<Void, Never>] = [:]
    /// Numbers the badge refreshes, so an older answer never replaces a newer.
    private var startedRefreshes = 0
    private var appliedRefreshes: [UUID: Int] = [:]

    public struct SignInFailure: Equatable {
        public let profileID: UUID
        public let method: ProfileManager.SignInMethod
        public let message: String
    }
    public private(set) var loginStatuses: [UUID: ProfileLoginStatus] = [:]
    public private(set) var terminalState = TerminalState.checking
    /// Result of the last "Pin a folder" action, shown next to the button.
    public private(set) var pinResult: String?
    public var backupVerificationMessage: String?
    public private(set) var diagnosticFindings: [DiagnosticFinding] = []
    private var diagnosticsTask: Task<Void, Never>?
    public private(set) var isDiagnosing = false
    public private(set) var sharedConfigStatuses: [UUID: SharedConfigStatus] = [:]

    /// False in the sandbox, which must not change the real app's settings.
    private let savesSettings: Bool
    public private(set) var launchAtLoginEnabled: Bool
    /// macOS keeps the app out of the login items until the user allows it.
    public private(set) var launchAtLoginNeedsApproval = false

    // Toggle state must live as stored properties so @Observable can track
    // it. The earlier computed-property version wrapped UserDefaults and
    // SwiftUI never saw the value change — checkboxes appeared dead.
    public var syncEnabled: Bool {
        didSet {
            guard syncEnabled != oldValue else { return }
            if savesSettings { UserDefaults.standard.set(syncEnabled, forKey: Self.syncEnabledKey) }
            if syncEnabled { startSync() } else { sync.stop() }
        }
    }
    public var desktopHintsEnabled: Bool {
        didSet {
            guard desktopHintsEnabled != oldValue else { return }
            if savesSettings { UserDefaults.standard.set(desktopHintsEnabled, forKey: Self.desktopHintsKey) }
            if desktopHintsEnabled { desktopHint.start() } else { desktopHint.stop() }
        }
    }

    private static let selectedTabKey = "com.stigole.ClaudeProfileSwitcher.selectedTab"
    private static let syncEnabledKey = "com.stigole.ClaudeProfileSwitcher.iCloudSyncEnabled"
    private static let desktopHintsKey = "com.stigole.ClaudeProfileSwitcher.desktopHintsEnabled"

    public var signInStatusText: String? {
        guard let phase = signInPhase else { return nil }
        switch phase {
        case .quittingDesktop: return "Closing Claude Desktop…"
        case .launchingDesktop: return "Opening Claude Desktop…"
        case .waitingForDesktop:
            return "Complete the sign-in in the Claude Desktop window. This updates when you are done."
        case .launchingCLI: return "Opening Terminal…"
        case .done: return nil
        }
    }

    /// Both come from the disk, which can't tell the window that it changed.
    public private(set) var layoutHealth = LayoutHealth.healthy
    public private(set) var latestBackup: MigrationBackup?

    public func refreshFromDisk() {
        let health = manager.layoutHealth
        if health != layoutHealth { layoutHealth = health }
        let backup = manager.layout.availableBackups().first
        if backup != latestBackup { latestBackup = backup }
    }

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let testRoot = environment["CPS_TEST_ROOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        self.savesSettings = testRoot == nil
        let lastTab = testRoot == nil ? UserDefaults.standard.string(forKey: Self.selectedTabKey) : nil
        self.selectedTab = lastTab.flatMap(WindowTab.init) ?? .profiles
        self.launchAtLoginEnabled = testRoot == nil && launchAtLogin.isEnabled
        let s = ProfileStore(supportRoot: testRoot?.appendingPathComponent("support", isDirectory: true))
        s.load()
        self.store = s
        if let testRoot {
            let cli = testRoot.appendingPathComponent("home/.claude", isDirectory: true)
            let desktop = testRoot.appendingPathComponent(
                "home/Library/Application Support/Claude", isDirectory: true)
            self.manager = ProfileManager(
                store: s,
                claudeApp: TestModeClaudeAppController(desktopDirectory: desktop),
                surfaceLocator: TestModeSurfaceLocator(),
                cliCanonicalPath: cli,
                desktopCanonicalPath: desktop,
                claudeCodeRunner: TestModeClaudeCodeRunner(),
                openCLILogin: TestModeClaudeCodeRunner.completeLogin)
            self.shellIntegration = ShellIntegrationService(
                store: s,
                configDirectoryOverride: testRoot.appendingPathComponent("config"),
                zshrcOverride: testRoot.appendingPathComponent("home/.zshrc"),
                shellIsZshOverride: true,
                bashrcOverride: testRoot.appendingPathComponent("home/.bashrc"),
                bashProfileOverride: testRoot.appendingPathComponent("home/.bash_profile"),
                fishConfigOverride: testRoot.appendingPathComponent(
                    "home/.config/fish/conf.d/claude-profile-switcher.fish"))
            self.sync = ProfileSyncService(
                store: s, cloudDirectory: testRoot.appendingPathComponent("icloud"))
        } else {
            self.manager = ProfileManager(store: s)
            self.shellIntegration = ShellIntegrationService(store: s)
            self.sync = ProfileSyncService(store: s)
        }
        self.desktopHint = DesktopHintWatcher(store: s, hintFileURL: shellIntegration.desktopHintURL)
        let home =
            testRoot?.appendingPathComponent("home", isDirectory: true)
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        self.sharedConfig = SharedConfigService(
            bundleURL: SharedConfigService.bundledResourceURL,
            deployedURL: SharedConfigService.deployedURL(home: home),
            profilesDirectory: s.profilesDirectory,
            runner: testRoot == nil ? ClaudeCodeRunner(timeout: 300) : TestModeClaudeCodeRunner())
        self.diagnostics = DiagnosticsService(
            manager: manager,
            shellIntegration: shellIntegration,
            home: home,
            sharedConfig: sharedConfig)
        self.surfaces = SurfaceAvailability(locator: manager.surfaceLocator)
        self.updates = .forRunningApp(testRoot: testRoot)
        // Seed the toggle state from UserDefaults. didSet won't fire during
        // init, so we trigger the appropriate watchers/sync explicitly below.
        self.syncEnabled = testRoot == nil && UserDefaults.standard.bool(forKey: Self.syncEnabledKey)
        self.desktopHintsEnabled = testRoot == nil && UserDefaults.standard.bool(forKey: Self.desktopHintsKey)

        do {
            try self.manager.recoverLayoutIfNeeded()
            try self.manager.recoverConfigCopyIfNeeded()
        } catch {
            self.lastError = error.localizedDescription
        }
        if case .needed = manager.migrationState() {
            self.selectedTab = .profiles
            self.sheet = .setup
        }
        refreshLoginStatuses()
        refreshShellIntegrationState()
        Task { [weak self] in
            await self?.surfaces.refresh()
            // A claude found only through the user's shell must reach the dispatcher too.
            if let error = self?.shellIntegration.updateManifestIfClaudeMoved() { self?.reportError(error) }
        }
        // Clean up any temp symlinks orphaned by a crashed/failed swap.
        manager.symlinks.sweepStaleTempLinks(siblingsOf: manager.cliCanonicalPath)
        manager.symlinks.sweepStaleTempLinks(siblingsOf: manager.desktopCanonicalPath)

        // Wire the desktop hint callback so it goes through requestSwitch which
        // already handles the "Claude Desktop is running" confirmation.
        desktopHint.onProfileRequested = { [weak self] profile in
            guard let self else { return }
            self.requestSwitch(to: profile)
        }

        if syncEnabled { startSync() }
        if desktopHintsEnabled { desktopHint.start() }
        // Keep the shell integration's profile-paths manifest up to date whenever
        // the profile list changes; surface any persistence errors that came
        // from the last save.
        store.didPersist = { [weak self] in
            guard let self else { return }
            if let err = self.store.lastPersistError {
                self.reportError(err)
            }
            if let error = self.shellIntegration.writeProfilePathsManifest() {
                self.reportError(error)
            }
            self.sync.localDidChange()
        }
        if let error = shellIntegration.writeProfilePathsManifest() {
            lastError = error
        }
        do {
            if try shellIntegration.updateInstalledDispatcher() {
                store.appendLog("shell: updated the installed dispatcher")
            }
        } catch {
            store.appendLog("shell: could not update the installed dispatcher: \(error.localizedDescription)")
        }
        runDiagnostics()
    }

    /// Everything the profile list shows. Call it after any change to profiles.
    public func refreshLoginStatuses() {
        refreshFromDisk()
        refreshSignInBadges(for: store.profiles)
        refreshSharedConfigStatuses()
    }

    /// Returns at once. Desktop is read from disk immediately; the terminal
    /// badge keeps its last known value until Claude Code has answered, so it
    /// never flashes "Not signed in" while a check is running.
    private func refreshSignInBadges(for profiles: [Profile]) {
        startedRefreshes += 1
        let refresh = startedRefreshes
        let inspector = manager.credentials
        let activeID = store.activeProfileID
        for profile in profiles {
            var status = inspector.status(for: profile, activeProfileID: activeID)
            if !status.cli.isSignedIn { status.cli = loginStatuses[profile.id]?.cli ?? .checking }
            loginStatuses[profile.id] = status
            Task { [weak self] in
                let status = await inspector.statusWithKeychain(for: profile, activeProfileID: activeID)
                self?.applySignInStatus(status, for: profile.id, refresh: refresh)
            }
        }
        let known = Set(store.profiles.map(\.id))
        loginStatuses = loginStatuses.filter { known.contains($0.key) }
    }

    private func applySignInStatus(_ status: ProfileLoginStatus, for id: UUID, refresh: Int) {
        guard refresh > appliedRefreshes[id, default: 0], loginStatuses[id] != nil else { return }
        appliedRefreshes[id] = refresh
        // Desktop was read from disk when the newest refresh started.
        loginStatuses[id]?.cli = status.cli
    }

    public func refreshShellIntegrationState() {
        let statuses = shellIntegration.integrationStatuses()
        Task { [weak self] in
            guard let self else { return }
            let signatureValid = await self.shellIntegration.verifyDispatcherSignature()
            self.terminalState = TerminalState(shells: statuses, helperWorks: signatureValid)
        }
    }

    public var cliIntegrationStatuses: [CLIIntegrationStatus] {
        shellIntegration.integrationStatuses()
    }

    public var syncStatusText: String {
        switch sync.status {
        case .disabled: return "Off"
        case .syncing: return "Syncing…"
        case .current: return "Up to date"
        case .offline(let message), .failed(let message): return message
        }
    }

    public var pendingRemoteDeletionProfiles: [Profile] {
        store.profiles.filter { sync.pendingRemoteDeletions.contains($0.id) }
    }

    public func keepPendingRemoteProfile(_ profile: Profile) {
        do {
            _ = try manager.keepOnThisMac(profile)
            sync.resolvePendingRemoteDeletion(for: profile.id)
            refreshLoginStatuses()
        } catch {
            reportError(error.localizedDescription)
        }
    }

    public func acceptPendingRemoteDeletion(_ profile: Profile) {
        guard profile.id != store.activeProfileID else {
            reportError("Switch to another profile before accepting deletion of “\(profile.name)”.")
            return
        }
        do {
            try manager.delete(profile)
            sync.resolvePendingRemoteDeletion(for: profile.id)
            refreshLoginStatuses()
        } catch {
            reportError(error.localizedDescription)
        }
    }

    public func verifyLatestBackup() {
        guard let backup = latestBackup else { return }
        let layout = manager.layout
        Task { [weak self] in
            do {
                let valid = try await Task.detached(priority: .utility) {
                    try layout.verifyBackup(backup)
                }.value
                self?.backupVerificationMessage =
                    valid ? "The backup is complete." : "The backup is damaged and can’t be restored."
            } catch {
                self?.backupVerificationMessage = "The backup could not be checked: \(error.localizedDescription)"
            }
        }
    }

    public func revealLatestBackup() {
        guard let backup = latestBackup else { return }
        NSWorkspace.shared.activateFileViewerSelecting([backup.directory])
    }

    public func requestRestoreLatestBackup() {
        guard let backup = latestBackup else { return }
        guard
            confirm(
                "Restore the backup from \(backup.createdAtText)?",
                "Your profiles go back to how they were then. What you have now is saved as a new backup first. Close all Claude Code sessions before you continue; Claude Desktop is closed for you. iCloud sync is turned off until you turn it on again.",
                button: "Restore")
        else { return }

        syncEnabled = false
        runExclusive { [self] in
            try await manager.restorePreV2Backup(backup)
            if let error = shellIntegration.writeProfilePathsManifest() {
                throw ShellIntegrationService.IntegrationError.manifest(error)
            }
            refreshLoginStatuses()
            backupVerificationMessage = "The backup was restored."
        }
    }

    public func requestTrashLatestBackup() {
        guard let backup = latestBackup else { return }
        guard
            confirm(
                "Move the backup to the Trash?",
                "You can no longer go back to how your profiles were on \(backup.createdAtText).",
                button: "Move to Trash")
        else { return }
        do {
            try manager.layout.moveBackupToTrash(backup)
            backupVerificationMessage = nil
            refreshFromDisk()
        } catch {
            reportError(error.localizedDescription)
        }
    }

    public func status(for profile: Profile) -> ProfileLoginStatus {
        loginStatuses[profile.id] ?? ProfileLoginStatus(cli: .checking, desktop: .checking)
    }

    // MARK: - Messages

    /// Show an error where the user can see it: on the window when it is open,
    /// which has an alert bound to `lastError`.
    public func reportError(_ message: String) {
        if profilesWindowVisible {
            lastError = message
        } else {
            showAlert(message, style: .warning)
        }
    }

    private func report(notice message: String) {
        if profilesWindowVisible {
            notice = message
        } else {
            showAlert(message, style: .informational)
        }
    }

    /// Replaced in tests, where a modal alert would wait forever.
    var runAlert: (NSAlert) -> NSApplication.ModalResponse = { alert in
        NSApp.activate(ignoringOtherApps: true)
        // Attached to the window or sheet the user is in, so that it can't end
        // up behind it.
        guard let window = NSApp.keyWindow, !(window is NSColorPanel) else { return alert.runModal() }
        alert.beginSheetModal(for: window) { NSApp.stopModal(withCode: $0) }
        return NSApp.runModal(for: alert.window)
    }

    private func showAlert(_ message: String, style: NSAlert.Style) {
        let text = AlertText(message)
        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.detail
        alert.alertStyle = style
        _ = runAlert(alert)
    }

    /// Ask before an action. True when the user chose `button`.
    private func confirm(_ title: String, _ text: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.alertStyle = .warning
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return runAlert(alert) == .alertFirstButtonReturn
    }

    /// Buttons are disabled while something runs, but menus and notifications
    /// can still get here. Never drop an action without saying so.
    private func reportBusy() {
        reportError(AppBusyError().localizedDescription)
    }

    // MARK: - Actions

    /// What setup will do, or nil when it can't run.
    public var plannedSetup: ProfileManager.Setup? { try? manager.plannedSetup() }

    public func performSetup(profileName: String) {
        setupError = nil
        let desktopWasOpen = manager.claudeApp.isClaudeRunning
        if desktopWasOpen {
            guard
                confirm(
                    "Close Claude Desktop?",
                    "Setup moves its files, so it can’t be open. It opens again afterwards. A message you have not sent may be lost.",
                    button: "Close and Continue")
            else { return }
        }
        runExclusive { [self] in
            do {
                if desktopWasOpen {
                    guard await manager.claudeApp.quitClaude() else { throw ProfileLayoutError.desktopStillRunning }
                }
                try await manager.runFirstRunMigrationAsync(profileName: profileName)
            } catch {
                setupError = error.localizedDescription
                // Desktop must not write into folders that still need repair.
                if desktopWasOpen, !manager.layout.hasPendingOperation() {
                    try? await manager.claudeApp.launchClaude()
                }
                return
            }
            do {
                try shellIntegration.installAllSupportedShells()
                try await manager.logoutLegacyGlobalCLI()
            } catch {
                reportError(
                    "Your profiles are ready, but profiles in Terminal need attention. Open Diagnose & Repair. \(error.localizedDescription)"
                )
            }
            if let error = shellIntegration.writeProfilePathsManifest() { reportError(error) }
            if desktopWasOpen { try? await manager.claudeApp.launchClaude() }
            refreshLoginStatuses()
            refreshShellIntegrationState()
            runDiagnostics()
            sheet = store.activeProfile.map(WindowSheet.signIn)
        }
    }

    /// Throws so the form can show the problem and stay open.
    public func createProfile(named name: String, installSharedConfig: Bool = false) throws {
        let profile = try manager.createProfile(name: name)
        refreshLoginStatuses()
        if installSharedConfig {
            self.installSharedConfig(profile, yolo: nil, documentSkills: false)
        }
        sheet = .signIn(profile)
    }

    public func setupLocalProfile(_ profile: Profile) {
        do {
            try manager.setupLocalProfile(profile)
            refreshLoginStatuses()
            sheet = .signIn(profile)
        } catch {
            reportError(error.localizedDescription)
        }
    }

    public func localState(for profile: Profile) -> LocalProfileState {
        manager.layout.localState(for: profile, activeProfileID: store.activeProfileID)
    }

    /// Throws so the form can show the problem and stay open.
    public func rename(_ profile: Profile, to name: String) throws {
        try manager.rename(profile, to: name)
    }

    public func showInFinder(_ profile: Profile) {
        NSWorkspace.shared.activateFileViewerSelecting([store.profileDirectory(profile)])
    }

    public func setColor(_ profile: Profile, hex: String) {
        do {
            try manager.setColor(profile, hex: hex)
        } catch {
            reportError(error.localizedDescription)
        }
    }

    public func delete(_ profile: Profile) {
        do {
            try manager.delete(profile)
            refreshLoginStatuses()
        } catch {
            reportError(error.localizedDescription)
        }
    }

    /// Entry point used by every UI surface. Confirms with the user before
    /// switching if Claude Desktop is currently running — otherwise the swap
    /// would terminate their in-flight chat.
    public func requestSwitch(to profile: Profile) {
        if profile.id == store.activeProfileID { return }
        if manager.claudeApp.isClaudeRunning {
            guard
                confirm(
                    "Switch to “\(profile.name)”?",
                    "Claude Desktop closes and opens again with this profile. A message you have not sent may be lost.",
                    button: "Switch")
            else { return }
        }
        switchTo(profile)
    }

    /// Run a mutually-exclusive async operation behind the `isSwitching` flag.
    /// The flag is always reset (even when `op` throws or an unexpected error
    /// escapes), errors are routed through `reportError`, and a user-initiated
    /// cancellation is swallowed silently.
    @discardableResult
    private func runExclusive(_ op: @escaping @MainActor () async throws -> Void) -> Task<Void, Never>? {
        guard !isSwitching else {
            reportBusy()
            return nil
        }
        isSwitching = true
        return Task { [weak self] in
            defer { self?.isSwitching = false }
            do {
                try await op()
            } catch is CancellationError {
                // User cancelled — not an error.
            } catch {
                self?.reportError(error.localizedDescription)
            }
        }
    }

    public func switchTo(_ profile: Profile, relaunchDesktop: Bool = true) {
        runExclusive { [self] in
            defer {
                refreshLoginStatuses()
                // Refresh after profile changes in case the available real
                // Claude binary came from a profile-local installation.
                surfaces.refreshSoon(force: true)
            }
            let result = try await manager.switchTo(profile, relaunchDesktop: relaunchDesktop)
            if let relaunchError = result.relaunchError {
                reportError(
                    "Switched to “\(profile.name)”, but Claude Desktop couldn’t be reopened: \(relaunchError)"
                )
            }
        }
    }

    /// Confirms, then puts the active profile back in Claude's standard
    /// folders. The other profiles and the backups stay on disk.
    public func requestTurnOff() {
        guard let active = store.activeProfile else { return reportError("There is no active profile.") }
        guard
            confirm(
                "Turn off Claude Profile Switcher?",
                "Claude goes back to its standard folders with the data from “\(active.name)”, and the line the app added to your shell startup files is removed. Claude Desktop is closed first. Your other profiles are kept, and you can turn this on again later.",
                button: "Turn Off")
        else { return }

        runExclusive { [self] in
            try await manager.disableAndRestore(targetProfile: active)
            try shellIntegration.uninstallAllSupportedShells()
            refreshLoginStatuses()
            refreshShellIntegrationState()
            runDiagnostics()
            report(
                notice:
                    "Profiles are turned off. To use Claude Code, open a new terminal window and sign in with “claude auth login”. You can now quit or delete this app; your other profiles stay on disk."
            )
        }
    }

    public func signIn(_ profile: Profile, method: ProfileManager.SignInMethod) {
        // One sign-in at a time — a second click while in flight is a no-op
        // rather than a competing flow racing for the same credential files.
        guard signInTask == nil, !isSwitching else { return reportBusy() }
        isSwitching = true
        signingInProfileID = profile.id
        signInPhase = nil
        signInStartedAt = Date()
        signInFailure = nil

        signInTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.signInTask = nil
                self.refreshLoginStatuses()
                self.signInPhase = nil
                self.signingInProfileID = nil
                self.signInStartedAt = nil
                self.isSwitching = false
            }

            // Refresh the badge once a second while the sign-in is in progress
            // so the green check appears the moment the token lands on disk.
            // Lives inside the sign-in task so cancelSignIn() kills both.
            let refresher = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled { break }
                    self?.refreshSignInBadges(for: [profile])
                }
            }
            defer { refresher.cancel() }

            do {
                try await self.manager.signIn(profile, method: method) { phase in
                    self.signInPhase = phase
                }
                if method != .desktop { self.followTerminalSignIn(profile) }
            } catch is CancellationError {
                // User cancelled — leave quietly, no failure row.
            } catch {
                self.signInFailure = SignInFailure(
                    profileID: profile.id, method: method, message: error.localizedDescription)
                if !self.profilesWindowVisible {
                    self.reportError(error.localizedDescription)
                }
            }
        }
    }

    /// Cancel an in-flight sign-in (and its badge refresher). Safe to call
    /// when nothing is running.
    public func cancelSignIn() {
        signInTask?.cancel()
    }

    public func isWaitingForTerminalSignIn(_ profile: Profile) -> Bool {
        terminalSignIns[profile.id] != nil
    }

    /// Update the badge when the user finishes in the terminal. Doesn't hold
    /// `isSwitching`: that can take minutes, and the app stays usable.
    private func followTerminalSignIn(_ profile: Profile) {
        terminalSignIns[profile.id]?.cancel()
        terminalSignIns[profile.id] = Task { [weak self] in
            _ = await self?.manager.waitForCLISignIn(profile)
            guard !Task.isCancelled, let self else { return }
            self.terminalSignIns[profile.id] = nil
            self.refreshSignInBadges(for: [profile])
        }
    }

    /// Stop following; the terminal window itself is left alone.
    public func stopWaitingForTerminalSignIn(_ profile: Profile) {
        terminalSignIns.removeValue(forKey: profile.id)?.cancel()
        refreshSignInBadges(for: [profile])
    }

    public func requestSignOut(_ profile: Profile, surface: Surface) {
        let closesDesktop =
            surface == .desktop && profile.id == store.activeProfileID && manager.claudeApp.isClaudeRunning
        guard
            confirm(
                "Sign “\(profile.name)” out of \(surface == .desktop ? "Claude Desktop" : "Claude Code")?",
                "Settings and history are kept. You need to sign in again to use this profile there."
                    + (closesDesktop ? " Claude Desktop is closed." : ""),
                button: "Sign Out")
        else { return }
        signOut(profile, surfaces: [surface])
    }

    public func signOut(_ profile: Profile, surfaces: Set<Surface> = [.cli, .desktop]) {
        if surfaces.contains(.cli) { terminalSignIns.removeValue(forKey: profile.id)?.cancel() }
        runExclusive { [self] in
            defer { refreshLoginStatuses() }
            try await manager.signOut(profile, surfaces: surfaces)
        }
    }

    // MARK: - Copy configuration

    /// Read-only dry run for the copy sheet, which shows the errors itself.
    public func planConfigCopy(
        from source: Profile, to target: Profile,
        categories: Set<CopyCategory>, mode: CopyMode
    ) async throws -> CopyPlan {
        try await manager.copyConfigPlan(from: source, to: target, categories: categories, mode: mode)
    }

    public func performConfigCopy(
        plan: CopyPlan, resolutions: [CopyItem.ID: ConflictResolution],
        source: Profile, target: Profile
    ) async throws -> CopySummary {
        guard !isSwitching else { throw AppBusyError() }
        isSwitching = true
        defer {
            isSwitching = false
            refreshLoginStatuses()
        }
        return try await manager.performConfigCopy(plan, resolutions: resolutions, from: source, to: target)
    }

    // MARK: - Shared Claude setup

    public func refreshSharedConfigStatuses() {
        var next: [UUID: SharedConfigStatus] = [:]
        for p in store.profiles {
            next[p.id] = sharedConfig.status(profileID: p.id)
        }
        sharedConfigStatuses = next
    }

    public func sharedConfigStatus(for profile: Profile) -> SharedConfigStatus {
        sharedConfigStatuses[profile.id] ?? .notInstalled
    }

    /// Default for the new-profile checkbox.
    public var anyProfileHasSharedConfig: Bool {
        sharedConfigStatuses.values.contains { $0 != .notInstalled }
    }

    /// Install or update the shared setup in one profile. `yolo`: true sets
    /// the permission keys, false removes them (sheet unchecked), nil leaves
    /// them alone.
    public func installSharedConfig(_ profile: Profile, yolo: Bool?, documentSkills: Bool) {
        var overwrite = false
        if sharedConfig.deployedHasLocalEdits() {
            guard confirmOverwriteSharedEdits() else { return }
            overwrite = true
        }
        runExclusive { [self] in
            defer {
                refreshSharedConfigStatuses()
                runDiagnostics()
            }
            let outcome = try sharedConfig.install(profileID: profile.id, yolo: yolo, overwriteLocalEdits: overwrite)
            store.appendLog("shared-config: installed in \(profile.id) (yolo: \(yolo.map(String.init) ?? "unchanged"))")
            reportKeptSharedCopy(outcome)
            guard documentSkills else { return }
            let failures = await sharedConfig.installDocumentSkills(profileID: profile.id)
            if !failures.isEmpty {
                reportError(
                    "The shared Claude setup was installed in “\(profile.name)”, but the Anthropic document skills were not:\n"
                        + failures.joined(separator: "\n"))
            }
        }
    }

    public func requestRemoveSharedConfig(_ profile: Profile) {
        guard
            confirm(
                "Remove the shared Claude setup from “\(profile.name)”?",
                "Its instructions, agents and skills are removed from this profile, and the settings it added are taken out (settings.json is backed up first). Your own skills, settings and model choice stay. Other profiles are not changed.",
                button: "Remove")
        else { return }
        runExclusive { [self] in
            defer {
                refreshSharedConfigStatuses()
                runDiagnostics()
            }
            try sharedConfig.uninstall(profileID: profile.id)
            store.appendLog("shared-config: removed from \(profile.id)")
        }
    }

    private func confirmOverwriteSharedEdits() -> Bool {
        confirm(
            "Replace your changes to the shared Claude setup?",
            "The files in \(sharedConfig.deployedURL.tildePath) are not the ones this app installed. They are replaced for every profile that uses the shared setup. Your version is kept in a backup folder next to it.",
            button: "Replace")
    }

    private func reportKeptSharedCopy(_ outcome: SharedConfigDeployOutcome) {
        guard case .deployed(let kept?) = outcome else { return }
        store.appendLog("shared-config: kept the edited copy at \(kept.path)")
        report(notice: "The shared Claude setup was updated. Your own version was kept in \(kept.tildePath).")
    }

    /// Spells out what a doctor reinstall changes before it runs.
    private func confirmSharedReinstall(_ profileID: UUID, overwriteLocalEdits: Bool) -> Bool {
        let name = store.profiles.first { $0.id == profileID }?.name ?? profileID.uuidString
        return confirm(
            "Reinstall the shared Claude setup in “\(name)”?",
            "Its instructions, agents and skills are linked to \(sharedConfig.deployedURL.tildePath) again. A file of your own with the same name is renamed, not deleted. settings.json is backed up before the status line, fallback model and subagent hook are added. Permission settings are not changed."
                + (overwriteLocalEdits
                    ? " Your changes in the shared folder are replaced, and your version is kept in a backup folder next to it."
                    : ""),
            button: "Reinstall")
    }

    // MARK: - Terminal

    public func turnOnTerminal() {
        do {
            try shellIntegration.installAllSupportedShells()
            terminalState = .checking
        } catch {
            reportError("Couldn’t turn on profiles in Terminal. \(error.localizedDescription)")
        }
        refreshShellIntegrationState()
    }

    public func turnOffTerminal() {
        do {
            try shellIntegration.uninstallAllSupportedShells()
            terminalState = .off
        } catch {
            reportError("Couldn’t turn off profiles in Terminal. \(error.localizedDescription)")
        }
        refreshShellIntegrationState()
    }

    /// Make `claude` use one profile in `folder` and everything below it.
    public func pinFolder(_ folder: URL, to profile: Profile) {
        pinResult = nil
        do {
            if let current = try FolderPin.read(in: folder), current != profile.name {
                guard
                    confirm(
                        "Change the profile for “\(folder.lastPathComponent)”?",
                        "The folder is pinned to “\(current)” now.", button: "Use “\(profile.name)”")
                else { return }
            }
            try FolderPin.write(profile.name, in: folder)
            pinResult = "“\(folder.lastPathComponent)” now uses “\(profile.name)”."
        } catch {
            reportError("Couldn’t pin the folder. \(error.localizedDescription)")
        }
    }

    /// Never claims more than what is known.
    public func signInText(for profile: Profile) -> String {
        if let note = signInNote(for: profile) { return note }
        let status = status(for: profile)
        var states: [SurfaceStatus.State] = []
        if surfaces.desktop != .notInstalled { states.append(status.desktop.state) }
        if surfaces.cli != .notInstalled { states.append(status.cli.state) }
        if states.isEmpty { return "Claude is not installed" }
        if states.contains(.checking) { return "Checking…" }
        return states.contains(.unknown) ? "Can’t check the sign-in right now" : "Signed in"
    }

    /// What is missing before the profile can be used, in a few words.
    public func signInNote(for profile: Profile) -> String? {
        if localState(for: profile) == .setupRequired { return "Not set up on this Mac" }
        let status = status(for: profile)
        let desktop = surfaces.desktop != .notInstalled && status.desktop.state == .signedOut
        let terminal = surfaces.cli != .notInstalled && status.cli.state == .signedOut
        switch (desktop, terminal) {
        case (true, false) where status.cli.isSignedIn: return "Not signed in to Claude Desktop"
        case (false, true) where status.desktop.isSignedIn: return "Not signed in to Claude Code"
        case (true, _), (_, true): return "Not signed in"
        case (false, false): return nil
        }
    }

    // MARK: - Diagnose & Repair

    public var diagnosticsHasErrors: Bool {
        diagnosticFindings.contains { $0.severity == .error }
    }

    public var diagnosticsSummary: String {
        let count = diagnosticFindings.count { $0.severity != .ok }
        if isDiagnosing, diagnosticFindings.isEmpty { return "Checking…" }
        return count == 0 ? "No problems found" : "Found \(counted(count, "thing")) to look at"
    }

    /// Distinct repairs that "Fix all safe issues" would apply.
    public var safeRepairActions: [RepairAction] {
        var seen: Set<RepairAction> = []
        return diagnosticFindings.compactMap(\.repair).filter { $0.isSafe && seen.insert($0).inserted }
    }

    public func runDiagnostics() {
        diagnosticsTask?.cancel()
        isDiagnosing = true
        diagnosticsTask = Task { [weak self] in
            guard let findings = await self?.diagnostics.runInBackground(), !Task.isCancelled else { return }
            self?.diagnosticFindings = findings
            self?.refreshFromDisk()
            self?.isDiagnosing = false
        }
    }

    /// `.runMigration` is handled by the caller, which opens the setup sheet;
    /// every other repair is confirmed where needed and applied here.
    public func applyRepair(_ action: RepairAction) {
        switch action {
        case .moveAside(let url, _):
            guard confirmMoveAside([url]) else { return }
        case .overwriteSharedConfig:
            guard confirmOverwriteSharedEdits() else { return }
        case .installSharedConfig(let profileID, let overwriteLocalEdits):
            guard confirmSharedReinstall(profileID, overwriteLocalEdits: overwriteLocalEdits) else { return }
        case .restoreProfileList, .useCurrentDesktop:
            guard confirmRepair(action) else { return }
        default:
            break
        }
        runRepairs([action])
    }

    public func applySafeRepairs() {
        let actions = safeRepairActions
        let moves = actions.compactMap { action -> URL? in
            if case .moveAside(let url, _) = action { return url }
            return nil
        }
        guard !actions.isEmpty, moves.isEmpty || confirmMoveAside(moves) else { return }
        runRepairs(actions)
    }

    public var repairsFolderExists: Bool {
        FileManager.default.fileExists(atPath: diagnostics.repairsDirectory.path)
    }

    public func revealRepairsFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([diagnostics.repairsDirectory])
    }

    public func copyDiagnosticsReport() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(DiagnosticsService.textReport(diagnosticFindings), forType: .string)
    }

    /// The finding already says what the repair does; repeat it before acting.
    private func confirmRepair(_ action: RepairAction) -> Bool {
        guard let finding = diagnosticFindings.first(where: { $0.repair == action }) else { return false }
        return confirm(
            action.title.replacingOccurrences(of: "…", with: "") + "?", finding.detail, button: "Repair")
    }

    private func confirmMoveAside(_ urls: [URL]) -> Bool {
        let running = manager.claudeApp.isClaudeRunning
        return confirm(
            urls.count == 1 ? "Move “\(urls[0].lastPathComponent)” aside?" : "Move \(urls.count) folders aside?",
            urls.map(\.path).joined(separator: "\n")
                + "\n\nThey are moved to \(diagnostics.repairsDirectory.tildePath), not deleted, and can take up many GB there. Claude Desktop downloads new copies the next time Cowork starts. Delete the moved folders when it works again."
                + (running ? " Claude Desktop is closed first." : ""),
            button: running ? "Close Claude and Move" : "Move Aside")
    }

    private func runRepairs(_ actions: [RepairAction]) {
        runExclusive { [self] in
            defer {
                runDiagnostics()
                refreshShellIntegrationState()
                refreshLoginStatuses()
            }
            let movesAside = actions.contains { action in
                if case .moveAside = action { return true }
                return false
            }
            if movesAside, manager.claudeApp.isClaudeRunning {
                guard await manager.claudeApp.quitClaude() else { throw ProfileLayoutError.desktopStillRunning }
            }
            var failures: [String] = []
            for action in actions {
                do {
                    try diagnostics.apply(action)
                } catch {
                    failures.append(error.localizedDescription)
                }
            }
            if !failures.isEmpty {
                reportError(failures.joined(separator: "\n"))
            }
        }
    }

    // MARK: - Updates

    /// Exclusive, because the app restarts: that must not interrupt a switch.
    public func installUpdate() {
        updateTask = runExclusive { [self] in await updates.install() }
    }

    public func cancelUpdate() { updateTask?.cancel() }

    // MARK: - Sync

    private func startSync() {
        sync.start { [weak self] in
            guard let self else { return }
            self.refreshLoginStatuses()
            if let error = self.shellIntegration.writeProfilePathsManifest() { self.reportError(error) }
        }
    }

    // MARK: - Convenience

    public func openClaudeDesktop() {
        Task {
            do {
                try await manager.claudeApp.launchClaude(activate: true)
            } catch {
                reportError(error.localizedDescription)
            }
        }
    }

    /// The window came to the front: things may have changed outside the app.
    public func refreshForWindow() {
        refreshLoginStatuses()
        refreshShellIntegrationState()
        surfaces.refreshSoon()
        refreshLaunchAtLogin()
        if syncEnabled { sync.syncNow() }
        Task { await desktopHint.refreshNotificationPermission() }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        guard savesSettings else { return launchAtLoginEnabled = enabled }
        do {
            try launchAtLogin.setEnabled(enabled)
        } catch {
            reportError("Couldn’t change whether the app opens at login. \(error.localizedDescription)")
        }
        refreshLaunchAtLogin()
    }

    private func refreshLaunchAtLogin() {
        guard savesSettings else { return }
        launchAtLoginNeedsApproval = launchAtLogin.requiresUserApproval
        launchAtLoginEnabled = launchAtLogin.isEnabled || launchAtLoginNeedsApproval
    }
}

private struct AppBusyError: LocalizedError {
    var errorDescription: String? { "Another change is still in progress. Try again when it has finished." }
}

/// An alert says what happened in its title, and the rest below it.
struct AlertText {
    let title: String
    let detail: String

    init(_ message: String) {
        var end = message.endIndex
        message.enumerateSubstrings(in: message.startIndex..., options: .bySentences) { _, _, sentence, stop in
            end = sentence.upperBound
            stop = true
        }
        title = message[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        detail = message[end...].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
