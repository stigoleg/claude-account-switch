import AppKit
import Foundation
import Observation

public struct AppUpdate: Equatable, Sendable {
    public let version: AppVersion
    /// The release on GitHub, with the list of changes.
    public let page: URL
    let archive: URL
}

/// Looks for new releases on GitHub and installs them when the user says so.
@MainActor
@Observable
public final class UpdateService {
    public enum Activity: Equatable {
        case checking, downloading, installing
    }

    /// Leaves out drafts and prereleases.
    static let releaseFeed = URL(
        string: "https://api.github.com/repos/stigoleg/claude-account-switch/releases/latest")!

    public private(set) var activity: Activity?
    public internal(set) var available: AppUpdate?
    /// Why the last thing the user asked for did not work.
    public private(set) var problem: String?
    public private(set) var lastChecked: Date?
    /// Nil when the app can't update itself: a development build, or not an app.
    public let currentVersion: AppVersion?

    public var checksAutomatically: Bool {
        didSet {
            guard checksAutomatically != oldValue else { return }
            settings?.set(checksAutomatically, forKey: Self.automaticKey)
            if checksAutomatically { startAutomaticChecks() } else { automaticChecks?.cancel() }
        }
    }

    private let feed: URL
    private let installer: UpdateInstaller?
    /// Nil in the sandbox, which must not change the real app's settings.
    private let settings: UserDefaults?
    private var automaticChecks: Task<Void, Never>?
    /// Replaced in tests, which must not quit.
    var restart: (URL) throws -> Void

    private static let automaticKey = "com.stigole.ClaudeProfileSwitcher.checksForUpdates"

    init(
        feed: URL, currentVersion: AppVersion?, installer: UpdateInstaller?, settings: UserDefaults?,
        restart: @escaping (URL) throws -> Void
    ) {
        self.feed = feed
        self.currentVersion = currentVersion
        self.installer = installer
        self.settings = settings
        self.restart = restart
        self.checksAutomatically = settings?.object(forKey: Self.automaticKey) as? Bool ?? true
        if checksAutomatically { startAutomaticChecks() }
    }

    /// In the sandbox the release feed is a file, and a restart stays there.
    static func forRunningApp(testRoot: URL?) -> UpdateService {
        let info = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let version = Bundle.main.bundleURL.pathExtension == "app" ? info.flatMap(AppVersion.init) : nil
        let canUpdate = version?.isDevelopmentBuild == false
        return UpdateService(
            feed: testRoot?.appendingPathComponent("update/latest.json") ?? releaseFeed,
            currentVersion: canUpdate ? version : nil,
            installer: canUpdate ? .runningApp() : nil,
            settings: testRoot == nil ? .standard : nil,
            restart: { app in
                try quitAndOpen(app, options: testRoot.map { ["--env", "CPS_TEST_ROOT=\($0.path)"] } ?? [])
            })
    }

    public var statusText: String {
        if currentVersion == nil { return "It does not update itself." }
        if activity == .checking { return "Checking…" }
        if let problem { return problem }
        if let available { return "Version \(available.version) is available." }
        guard let lastChecked else { return "Not checked for updates yet." }
        return "Up to date. Checked \(lastChecked.formatted(date: .abbreviated, time: .shortened))."
    }

    // MARK: - Checking

    private func startAutomaticChecks() {
        automaticChecks?.cancel()
        guard currentVersion != nil else { return }
        automaticChecks = Task { [weak self] in
            while !Task.isCancelled {
                guard let answered = await self?.check(reportsProblems: false) else { return }
                // Once a day, or again in an hour when the Mac was offline.
                try? await Task.sleep(for: .seconds(answered ? 24 * 60 * 60 : 60 * 60))
            }
        }
    }

    /// An automatic check that fails says nothing; being offline is normal.
    /// Returns whether GitHub answered.
    @discardableResult
    public func check(reportsProblems: Bool = true) async -> Bool {
        guard let currentVersion, activity == nil else { return false }
        activity = .checking
        defer { activity = nil }
        do {
            let latest = try await latestRelease()
            available = latest.version > currentVersion ? latest : nil
            problem = nil
            lastChecked = Date()
            return true
        } catch {
            if reportsProblems { problem = "Couldn’t check for updates. \(error.localizedDescription)" }
            return false
        }
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadUrl: URL
        }
        let tagName: String
        let htmlUrl: URL
        let assets: [Asset]
    }

    private func latestRelease() async throws -> AppUpdate {
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // GitHub requires a name. It says nothing about the user or this Mac.
        request.setValue("ClaudeProfileSwitcher", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.checkStatus(response)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let release = try decoder.decode(Release.self, from: data)
        guard let version = AppVersion(release.tagName),
            let archive = release.assets.first(where: { $0.name == "ClaudeProfileSwitcher-\(version).zip" })
        else { throw UpdateError.noDownload(release.tagName) }
        return AppUpdate(version: version, page: release.htmlUrl, archive: archive.browserDownloadUrl)
    }

    private static func checkStatus(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode != 200 else { return }
        throw UpdateError.unexpectedAnswer(http.statusCode)
    }

    // MARK: - Installing

    /// Downloads, checks and installs the update, and restarts the app.
    public func install() async {
        guard let update = available, let installer, activity == nil else { return }
        problem = nil
        activity = .downloading
        defer { activity = nil }
        do {
            try installer.checkLocation()
            let (archive, response) = try await URLSession.shared.download(from: update.archive)
            defer { try? FileManager.default.removeItem(at: archive) }
            try Self.checkStatus(response)
            try Task.checkCancellation()
            activity = .installing
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    done.resume(with: Result { try installer.install(archive: archive, version: update.version) })
                }
            }
            try restart(installer.appURL)
        } catch is CancellationError {
            // The user pressed Cancel.
        } catch let error as URLError where error.code == .cancelled {
            // The same, while downloading.
        } catch UpdateError.notRestarted {
            problem = UpdateError.notRestarted.localizedDescription
        } catch {
            problem = "Couldn’t install version \(update.version). \(error.localizedDescription)"
        }
    }

    /// The new version can't start while this one holds the single-instance
    /// lock, so a small helper waits for it to quit.
    private static func quitAndOpen(_ app: URL, options: [String]) throws {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments =
            [
                "-c",
                #"pid=$1; shift; while /bin/kill -0 "$pid" 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open "$@""#,
                "sh", String(getpid()),
            ] + options + [app.path]
        do { try helper.run() } catch { throw UpdateError.notRestarted }
        NSApp.quit()
        // Only reached when something kept the app from quitting.
        throw UpdateError.notRestarted
    }
}

extension NSApplication {
    /// `terminate` alone does nothing while a sheet is open.
    func quit() {
        for window in windows { window.preventsApplicationTerminationWhenModal = false }
        terminate(nil)
    }
}
