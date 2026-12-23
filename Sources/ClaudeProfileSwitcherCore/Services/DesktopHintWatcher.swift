import AppKit
import Foundation
import Observation
import UserNotifications
import os

/// Watches `~/.config/claude-profile-switcher/desktop-hint` for updates from
/// the shell function. When the named profile differs from the currently
/// active Desktop profile, it asks the user (via a macOS notification)
/// whether to switch.
///
/// Auto-switching Desktop on a `cd` would be too aggressive — the user may be
/// mid-conversation with another account. We always confirm before swapping.
@MainActor
@Observable
public final class DesktopHintWatcher {
    /// The user has turned off this app's notifications in System Settings, so
    /// suggestions can't be shown.
    public private(set) var notificationsBlocked = false

    @ObservationIgnored private let store: ProfileStore
    @ObservationIgnored private let hintFileURL: URL
    /// Replaces the system notification in tests, where there is no app bundle.
    @ObservationIgnored private let suggest: ((Profile) -> Void)?
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var lastSeenHint: String?

    /// Called when the hint indicates the user wants a profile that isn't
    /// active. The view model wires this through `requestSwitch` so the
    /// existing "Claude Desktop is running" confirmation still fires.
    @ObservationIgnored public var onProfileRequested: ((Profile) -> Void)?

    public init(store: ProfileStore, hintFileURL: URL, suggest: ((Profile) -> Void)? = nil) {
        self.store = store
        self.hintFileURL = hintFileURL
        self.suggest = suggest
    }

    public func start() {
        guard watcher == nil else { return }
        let folder = hintFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Other files in the folder change too; an old hint is not news.
        lastSeenHint = try? String(contentsOf: hintFileURL, encoding: .utf8)
        watcher = FolderWatcher(folder) { [weak self] in self?.handleHintChanged() }

        guard suggest == nil else { return }
        NotificationDelegate.shared.setHandler { [weak self] profileID in
            guard let self, let profile = self.store.profiles.first(where: { $0.id == profileID }) else { return }
            self.onProfileRequested?(profile)
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = NotificationDelegate.shared
        Task {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            await refreshNotificationPermission()
        }
    }

    public func stop() {
        watcher?.cancel()
        watcher = nil
    }

    public func refreshNotificationPermission() async {
        guard suggest == nil, watcher != nil else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsBlocked = settings.authorizationStatus == .denied
    }

    private func handleHintChanged() {
        guard let contents = try? String(contentsOf: hintFileURL, encoding: .utf8) else { return }
        // Format: <profile-name>\n<unix-timestamp>\n
        let firstLine =
            contents
            .split(separator: "\n", omittingEmptySubsequences: false)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !firstLine.isEmpty else { return }
        guard contents != lastSeenHint else { return }
        lastSeenHint = contents

        let profile: Profile?
        if let id = UUID(uuidString: firstLine) {
            profile = store.profiles.first(where: { $0.id == id })
        } else {
            profile = store.profiles.first {
                $0.name.caseInsensitiveCompare(firstLine) == .orderedSame
                    || $0.aliases.contains { $0.caseInsensitiveCompare(firstLine) == .orderedSame }
            }
        }
        guard let profile else {
            return
        }
        // Already on this profile? Nothing to do.
        if store.activeProfileID == profile.id { return }

        if let suggest { suggest(profile) } else { notify(profile: profile) }
    }

    private func notify(profile: Profile) {
        let content = UNMutableNotificationContent()
        content.title = "Switch Claude Desktop to “\(profile.name)”?"
        content.body = "You are working in a folder pinned to this profile."
        content.categoryIdentifier = "claude-profile-switch"
        content.userInfo = ["profileID": profile.id.uuidString]
        content.sound = .default

        let switchAction = UNNotificationAction(
            identifier: "switch",
            title: "Switch",
            options: [.foreground]
        )
        let dismissAction = UNNotificationAction(
            identifier: "dismiss",
            title: "Not now",
            options: []
        )
        let category = UNNotificationCategory(
            identifier: "claude-profile-switch",
            actions: [switchAction, dismissAction],
            intentIdentifiers: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])

        let request = UNNotificationRequest(
            identifier: "hint-\(profile.id.uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}

/// Bridge between UNUserNotificationCenter (which uses NSObject delegates and
/// may call back from any thread) and our `@MainActor` handler closure.
///
/// State lives behind an `OSAllocatedUnfairLock` so the class is genuinely
/// `Sendable` without `@unchecked`. The handler hop to MainActor is done with
/// `Task { @MainActor in }` inside the delegate callback.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationDelegate()

    private let state = OSAllocatedUnfairLock<(@MainActor @Sendable (UUID) -> Void)?>(initialState: nil)

    func setHandler(_ h: (@MainActor @Sendable (UUID) -> Void)?) {
        state.withLock { current in current = h }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }
        guard
            response.actionIdentifier == "switch" || response.actionIdentifier == UNNotificationDefaultActionIdentifier
        else { return }
        guard let idString = response.notification.request.content.userInfo["profileID"] as? String,
            let id = UUID(uuidString: idString)
        else { return }
        let handler = state.withLock { $0 }
        guard let handler else { return }
        Task { @MainActor in
            handler(id)
        }
    }
}
