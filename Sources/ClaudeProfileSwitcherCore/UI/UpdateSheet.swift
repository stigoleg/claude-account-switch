import SwiftUI

struct UpdateSheet: View {
    @Bindable var vm: AppViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        let update = vm.updates.available
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                if let update {
                    Text("Claude Profile Switcher \(update.version.description) is available").font(
                        .friendly(.title3, .bold))
                    Text(
                        "You have version \(vm.updates.currentVersion?.description ?? "–"). The app closes and opens again. Your profiles and sign-ins stay as they are, and Claude keeps running."
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    Link("See What’s New…", destination: update.page).font(.callout)
                        .foregroundStyle(theme.tint.color)
                } else {
                    Text("You have the latest version").font(.friendly(.title3, .bold))
                }
                if let problem = vm.updates.problem { ProblemLabel(problem).font(.callout) }
                buttons(canUpdate: update != nil).padding(.top, 8)
            }
        }
        .padding(20)
        .frame(width: 460)
        // Grow with the content instead of squeezing the text.
        .fixedSize(horizontal: false, vertical: true)
        .modifier(SheetBackground())
        .interactiveDismissDisabled(isInstalling)
    }

    private var isInstalling: Bool {
        vm.updates.activity == .downloading || vm.updates.activity == .installing
    }

    private func buttons(canUpdate: Bool) -> some View {
        HStack(spacing: 8) {
            switch vm.updates.activity {
            case .downloading: ProgressLabel("Downloading…")
            case .installing: ProgressLabel("Installing…")
            case .checking, .waitingToRestart, nil: EmptyView()
            }
            Spacer()
            Button(canUpdate && !isInstalling ? "Not Now" : isInstalling ? "Cancel" : "Close", role: .cancel) {
                if isInstalling { vm.cancelUpdate() } else { vm.sheet = nil }
            }
            .keyboardShortcut(.cancelAction)
            .disabled(vm.updates.activity == .installing)
            if canUpdate {
                Button("Update and Restart") { vm.installUpdate() }
                    .buttonStyle(MainButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(vm.updates.activity != nil || vm.isSwitching)
            }
        }
    }
}
