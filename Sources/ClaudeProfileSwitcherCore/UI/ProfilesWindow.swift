import SwiftUI

public enum WindowSheet: Identifiable, Equatable {
    case setup
    case newProfile
    case details(Profile)
    case signIn(Profile)
    case copyConfig(Profile)
    case sharedSetup(Profile)
    case update

    public var id: String {
        switch self {
        case .setup: return "setup"
        case .newProfile: return "new-profile"
        case .details(let profile): return "details-\(profile.id)"
        case .signIn(let profile): return "sign-in-\(profile.id)"
        case .copyConfig(let profile): return "copy-\(profile.id)"
        case .sharedSetup(let profile): return "shared-\(profile.id)"
        case .update: return "update"
        }
    }
}

public struct ProfilesWindow: View {
    @Bindable var vm: AppViewModel

    public init(vm: AppViewModel) {
        self._vm = Bindable(wrappedValue: vm)
    }

    public var body: some View {
        Group {
            switch vm.selectedTab {
            case .general: GeneralTab(vm: vm)
            case .profiles: ProfilesTab(vm: vm)
            case .terminal: TerminalTab(vm: vm)
            }
        }
        .background(PaneToolbar(selection: $vm.selectedTab))
        .navigationTitle(vm.selectedTab.title)
        // As wide as System Settings' panes; only the height can change.
        .frame(minWidth: 600, maxWidth: 600, minHeight: 420, maxHeight: .infinity)
        .sheet(item: $vm.sheet) { sheet in
            Group {
                switch sheet {
                case .setup: SetupView(vm: vm)
                case .newProfile: NewProfileSheet(vm: vm)
                case .details(let profile): ProfileDetailSheet(vm: vm, profile: profile)
                case .signIn(let profile): SignInSheet(vm: vm, profile: profile)
                case .copyConfig(let profile): CopyConfigSheet(vm: vm, target: profile) { vm.sheet = nil }
                case .sharedSetup(let profile): SharedConfigSheet(vm: vm, profile: profile) { vm.sheet = nil }
                case .update: UpdateSheet(vm: vm)
                }
            }
            .messageAlerts(vm)
        }
        .messageAlerts(vm, isCovered: vm.sheet != nil)
        .onAppear {
            vm.profilesWindowVisible = true
            vm.refreshForWindow()
        }
        .onDisappear {
            vm.profilesWindowVisible = false
        }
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
