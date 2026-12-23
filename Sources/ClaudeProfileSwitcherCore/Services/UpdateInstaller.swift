import Foundation
import Security

public enum UpdateError: LocalizedError, Equatable {
    case unexpectedAnswer(Int)
    case noDownload(String)
    case translocated
    case folderNotWritable(String)
    case unreadableArchive
    case notTrusted
    case wrongVersion
    case needsNewerSystem(String)
    case notRestarted

    public var errorDescription: String? {
        switch self {
        case .unexpectedAnswer(let status):
            return "GitHub could not answer right now (error \(status)). Try again later."
        case .noDownload(let version):
            return "Version \(version) has no download for the app yet. Try again later."
        case .translocated:
            return "macOS runs the app from a temporary place. Quit it, move it to Applications and open it from there."
        case .folderNotWritable(let folder):
            return "You don’t have permission to change \(folder). Ask an administrator of this Mac to update the app."
        case .unreadableArchive:
            return "The download could not be opened. Nothing was changed."
        case .notTrusted:
            return
                "The download is not signed by the developer of this app or not approved by Apple. Nothing was changed."
        case .wrongVersion:
            return "The download contains another version than expected. Nothing was changed."
        case .needsNewerSystem(let version):
            return "The new version needs macOS \(version) or later."
        case .notRestarted:
            return "The new version is installed. Quit the app and open it again to use it."
        }
    }
}

/// Replaces the app on disk with a downloaded version. Nothing in the download
/// is trusted, and the installed app is not touched, before the signature has
/// been checked.
struct UpdateInstaller: Sendable {
    let appURL: URL
    /// Code signing requirement the new app must meet.
    let requirement: String

    /// The same app from the same developer as the one running, notarized by
    /// Apple. Nobody else can sign a version that passes, not even someone who
    /// can upload to the GitHub release.
    static func runningApp() -> UpdateInstaller? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var designated: SecRequirement?
        var text: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
            SecCodeCopyDesignatedRequirement(staticCode, [], &designated) == errSecSuccess, let designated,
            SecRequirementCopyString(designated, [], &text) == errSecSuccess, let text
        else { return nil }
        return UpdateInstaller(appURL: Bundle.main.bundleURL, requirement: "(\(text)) and notarized")
    }

    /// Say so before downloading when the app can't be replaced anyway.
    func checkLocation() throws {
        guard !appURL.path.contains("/AppTranslocation/") else { throw UpdateError.translocated }
        let folder = appURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: folder.path) else {
            throw UpdateError.folderNotWritable(folder.tildePath)
        }
    }

    /// Blocks while it unpacks and checks, so call it off the main actor.
    func install(archive: URL, version: AppVersion) throws {
        try checkLocation()
        let files = FileManager.default
        // On the same volume as the app, so that the replacement is a rename.
        let staging = try files.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: appURL, create: true)
        defer { try? files.removeItem(at: staging) }

        let unpack = try Subprocess.run(
            URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", archive.path, staging.path], timeout: 120)
        guard unpack.status == 0, !unpack.timedOut,
            let newApp = try files.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" })
        else { throw UpdateError.unreadableArchive }

        guard meetsRequirement(newApp) else { throw UpdateError.notTrusted }
        // The signature covers Info.plist, so it can be believed from here on.
        let info = Bundle(url: newApp)?.infoDictionary ?? [:]
        guard (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) == version else {
            throw UpdateError.wrongVersion
        }
        if let minimum = info["LSMinimumSystemVersion"] as? String, !Self.systemIs(atLeast: minimum) {
            throw UpdateError.needsNewerSystem(minimum)
        }
        _ = try files.replaceItemAt(appURL, withItemAt: newApp, options: .usingNewMetadataOnly)
    }

    private func meetsRequirement(_ app: URL) -> Bool {
        var code: SecStaticCode?
        var compiled: SecRequirement?
        let flags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess, let compiled
        else { return false }
        return SecStaticCodeCheckValidity(code, flags, compiled) == errSecSuccess
    }

    private static func systemIs(atLeast version: String) -> Bool {
        let parts = version.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2]))
    }
}
