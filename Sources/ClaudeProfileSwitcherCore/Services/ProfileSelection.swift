import Foundation

/// Decides which profile `claude` uses. The `claude` helper, `claude-profile`
/// and the app all ask here, so they can't disagree.
public struct ProfileSelection: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// Started with `claude-profile run`, or from inside such a session.
        case chosen
        /// This folder has the `.claude-profile` file.
        case pinned(URL)
        /// Started from inside a Claude session, which keeps its profile even
        /// if another one was made active in the meantime.
        case parentSession
        case active
    }

    public enum Failure: LocalizedError, Equatable {
        case noActiveProfile
        case unknownProfile(String, folder: URL)

        public var errorDescription: String? {
            switch self {
            case .noActiveProfile: return "No Claude profile is active. Select one in Claude Profile Switcher."
            case .unknownProfile(let value, let folder):
                return
                    "The .claude-profile value “\(value)” in \(folder.path) does not match a configured profile."
            }
        }
    }

    public let profile: CLIProfileDispatcherManifest.Entry
    public let reason: Reason

    public init(profile: CLIProfileDispatcherManifest.Entry, reason: Reason) {
        self.profile = profile
        self.reason = reason
    }

    /// Set in every session the helper starts.
    public static let sessionVariable = "CLAUDE_PROFILE_SWITCHER_DISPATCHED"
    /// The ID of the profile given to `claude-profile run`.
    public static let chosenVariable = "CLAUDE_PROFILE_SWITCHER_CHOSEN"

    public static func resolve(
        manifest: CLIProfileDispatcherManifest, directory: URL, environment: [String: String]
    ) throws -> ProfileSelection {
        if let chosen = environment[chosenVariable], let match = manifest.profile(matching: chosen) {
            return ProfileSelection(profile: match, reason: .chosen)
        }
        if let pin = try FolderPin.nearest(to: directory) {
            guard let match = manifest.profile(matching: pin.value) else {
                throw Failure.unknownProfile(pin.value, folder: pin.folder)
            }
            return ProfileSelection(profile: match, reason: .pinned(pin.folder))
        }
        if environment[sessionVariable]?.isEmpty == false, let current = environment["CLAUDE_CONFIG_DIR"],
            let match = manifest.profile(atCLIPath: current)
        {
            return ProfileSelection(profile: match, reason: .parentSession)
        }
        guard let match = manifest.profiles.first(where: { $0.id == manifest.activeProfileID }) else {
            throw Failure.noActiveProfile
        }
        return ProfileSelection(profile: match, reason: .active)
    }
}
