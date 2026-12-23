import AppKit
import ClaudeProfileSwitcherCore
import SwiftUI

/// Started by `ClaudeProfileSwitcherEntry` unless `--doctor` was passed.
struct ClaudeProfileSwitcherApp: App {
    @State private var vm: AppViewModel
    private let instanceLock: SingleInstanceLock
    private let testMode: Bool

    init() {
        do {
            let environment = ProcessInfo.processInfo.environment
            self.testMode = environment["CPS_TEST_ROOT"] != nil
            let lockURL = environment["CPS_TEST_ROOT"].map {
                URL(fileURLWithPath: $0).appendingPathComponent("support/app.lock")
            }
            self.instanceLock = try SingleInstanceLock(
                lockFileURL: lockURL ?? ProfileStore.supportDirectory.appendingPathComponent("app.lock"))
            self._vm = State(initialValue: AppViewModel())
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

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(vm: vm)
        } label: {
            menuBarLabel
                // Setup must not wait for the user to find the menu bar icon.
                .background(WindowOpener(enabled: testMode || vm.sheet == .setup))
        }
        .menuBarExtraStyle(.menu)

        Window("Settings", id: "profiles") {
            ProfilesWindow(vm: vm)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 600, height: 640)
        .commands {
            CommandGroup(replacing: .newItem) {}
            // Strip CMD+Q from app-level menus. The menu bar dropdown still
            // exposes Quit explicitly, but a stray CMD+Q while typing in
            // a form won't terminate the whole app any more.
            CommandGroup(replacing: .appTermination) {}
        }

        Window("Diagnose & Repair", id: "diagnostics") {
            DiagnosticsView(vm: vm)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 600, height: 560)
    }

    /// The menu bar status item label. `MenuBarExtra` is picky about its
    /// label content — custom SwiftUI shapes (ZStack of `Circle().fill()`)
    /// often render at zero size or not at all because the status item lays
    /// out an NSImage, not a SwiftUI view. We pre-bake the brand mark to an
    /// `NSImage`. Text alongside it is fine — `MenuBarExtra` renders text
    /// labels reliably.
    @ViewBuilder
    private var menuBarLabel: some View {
        let active = vm.store.activeProfile
        HStack(spacing: 5) {
            Image(nsImage: ProfileMenuBarIcon.image)
                .accessibilityLabel("Claude Profile Switcher")
            if vm.diagnosticsHasErrors {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityLabel("Problems found")
            }
            if let active {
                Text(active.name)
            }
        }
    }
}

/// Opens the window once, right after launch.
private struct WindowOpener: View {
    let enabled: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .task {
                guard enabled else { return }
                openWindow(id: "profiles")
                NSApp.activate(ignoringOtherApps: true)
            }
    }
}

/// The app icon's two overlapping circles as a menu bar icon. A template
/// image, so the system gives it the right color on any menu bar.
@MainActor
enum ProfileMenuBarIcon {
    static let image: NSImage = {
        // y grows up. The 11×11 circles overlap by about 4 pt at the center.
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            NSBezierPath(ovalIn: NSRect(x: 0, y: 7, width: 11, height: 11)).fill()
            // Inset by half the line, so both circles look equally large.
            let lineWidth: CGFloat = 1.6
            let outline = NSBezierPath(
                ovalIn: NSRect(x: 7, y: 0, width: 11, height: 11).insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
            outline.lineWidth = lineWidth
            outline.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
