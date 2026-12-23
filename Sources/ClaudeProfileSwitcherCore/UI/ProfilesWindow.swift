import SwiftUI

public enum WindowSheet: Identifiable, Equatable {
    case setup
    case newProfile
    case signIn(Profile)
    case copyConfig(Profile)
    case sharedSetup(Profile)
    case update

    public var id: String {
        switch self {
        case .setup: return "setup"
        case .newProfile: return "new-profile"
        case .signIn(let profile): return "sign-in-\(profile.id)"
        case .copyConfig(let profile): return "copy-\(profile.id)"
        case .sharedSetup(let profile): return "shared-\(profile.id)"
        case .update: return "update"
        }
    }
}

/// The app's window. Its frame has the active profile's color, or the theme's;
/// the page on it shows one profile or the settings.
public struct ProfilesWindow: View {
    @Bindable var vm: AppViewModel
    @State private var activeOrb = CGPoint(x: 28, y: 70)

    public init(vm: AppViewModel) {
        self._vm = Bindable(wrappedValue: vm)
    }

    public var body: some View {
        // Setup fills the window; the rest are sheets on it.
        let sheet = Binding<WindowSheet?>(
            get: { vm.sheet == .setup ? nil : vm.sheet },
            set: { new in if vm.sheet != .setup { vm.sheet = new } })
        Group {
            if vm.sheet == .setup {
                SetupView(vm: vm)
            } else {
                HStack(spacing: 0) {
                    Sidebar(vm: vm).frame(width: 212)
                    Page(vm: vm).padding([.vertical, .trailing], 8)
                }
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 800, minHeight: 520)
        .background { FrameBackground(palette: vm.framePalette, origin: activeOrb).ignoresSafeArea() }
        .onPreferenceChange(ActiveOrbPosition.self) { position in
            MainActor.assumeIsolated { if let position { activeOrb = position } }
        }
        .themed(vm.framePalette)
        .sheet(item: sheet) { sheet in
            Group {
                switch sheet {
                case .setup: EmptyView()
                case .newProfile: NewProfileSheet(vm: vm)
                case .signIn(let profile):
                    SignInSheet(vm: vm, profile: profile).themed(vm.palette(for: profile.colorHex))
                case .copyConfig(let profile):
                    CopyConfigSheet(vm: vm, target: profile) { vm.sheet = nil }
                        .themed(vm.palette(for: profile.colorHex))
                case .sharedSetup(let profile):
                    SharedConfigSheet(vm: vm, profile: profile) { vm.sheet = nil }
                        .themed(vm.palette(for: profile.colorHex))
                case .update: UpdateSheet(vm: vm)
                }
            }
            // A sheet doesn't get the window's colors by itself.
            .themed(vm.framePalette)
            .messageAlerts(vm)
        }
        .messageAlerts(vm, isCovered: sheet.wrappedValue != nil)
        .background(
            WindowTracker { isOpen in
                vm.profilesWindowVisible = isOpen
                guard isOpen else { return }
                vm.refreshForWindow()
                if vm.shownPage == .settings(.repair) { vm.runDiagnostics() }
            })
    }
}

/// The white (or almost black) sheet of paper on the colored frame.
private struct Page: View {
    @Bindable var vm: AppViewModel

    var body: some View {
        Group {
            switch vm.shownPage {
            case .profile(let id):
                if let profile = vm.store.profiles.first(where: { $0.id == id }) {
                    // Its own state for each profile, such as an unfinished name.
                    ProfilePage(vm: vm, profile: profile).id(id).themed(vm.palette(for: profile.colorHex))
                }
            case .settings(let section): SettingsPage(vm: vm, section: section)
            case nil: NoProfiles(vm: vm)
            }
        }
        .modifier(Paper())
    }
}

struct Paper: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.page.color)
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.06), radius: 4, y: 1)
            .accessibilityElement(children: .contain)
    }
}

private struct NoProfiles: View {
    @Bindable var vm: AppViewModel

    var body: some View {
        ContentUnavailableView {
            Label("No Profiles", systemImage: "circle.dashed").font(.friendly(.title2))
        } description: {
            Text("Create one for each Claude account you want to use.")
        } actions: {
            switch vm.layoutHealth {
            case .healthy: Button("New Profile…") { vm.sheet = .newProfile }
            case .migrationRequired: Button("Set Up…") { vm.sheet = .setup }
            case .turnedOff: Button("Turn On…") { vm.sheet = .setup }
            case .recoveryRequired, .unsupportedFilesystem:
                Button("Diagnose & Repair…") { vm.page = .settings(.repair) }
            }
        }
        .buttonStyle(MainButtonStyle())
        .controlSize(.large)
    }
}

extension View {
    /// A window can't show an alert while a sheet covers it, so the sheet does.
    fileprivate func messageAlerts(_ vm: AppViewModel, isCovered: Bool = false) -> some View {
        @Bindable var vm = vm
        return messageAlert(isCovered ? .constant(nil) : $vm.lastError)
            .messageAlert(isCovered ? .constant(nil) : $vm.notice)
    }

    private func messageAlert(_ message: Binding<String?>) -> some View {
        let text = AlertText(message.wrappedValue ?? "")
        return alert(
            text.title,
            isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })
        ) {
        } message: {
            if !text.detail.isEmpty { Text(text.detail) }
        }
    }
}
