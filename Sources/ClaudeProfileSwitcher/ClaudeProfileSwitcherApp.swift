import AppKit
import ClaudeProfileSwitcherCore

/// Started by `ClaudeProfileSwitcherEntry` unless `--doctor` was passed.
@MainActor
enum ClaudeProfileSwitcherApp {
    static func main() {
        let app = NSApplication.shared
        do {
            let environment = ProcessInfo.processInfo.environment
            let lockURL = environment["CPS_TEST_ROOT"].map {
                URL(fileURLWithPath: $0).appendingPathComponent("support/app.lock")
            }
            let instanceLock = try SingleInstanceLock(
                lockFileURL: lockURL ?? ProfileStore.supportDirectory.appendingPathComponent("app.lock"))
            let vm = AppViewModel()
            // Setup must not wait for the user to find the icon.
            let shell = AppShell(
                vm: vm, opensWindowAtLaunch: environment["CPS_TEST_ROOT"] != nil || vm.sheet == .setup)
            app.delegate = shell
            withExtendedLifetime((instanceLock, shell)) { app.run() }
        } catch {
            if let existing = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.stigole.ClaudeProfileSwitcher"
            ).first(where: { $0.processIdentifier != getpid() }) {
                existing.activate(options: [.activateAllWindows])
            }
            fputs("\(error.localizedDescription)\n", stderr)
            exit(EXIT_SUCCESS)
        }
    }
}
