import SwiftUI

/// What is not about one profile.
struct SettingsPage: View {
    @Bindable var vm: AppViewModel
    let section: SettingsSection

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Text("Settings").font(.friendly(.largeTitle, .bold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 16)
                HStack(spacing: 2) {
                    ForEach(SettingsSection.allCases, id: \.self) { choice in
                        Button(choice.title) { vm.page = .settings(choice) }
                            .buttonStyle(SectionButtonStyle(isSelected: choice == section))
                            .accessibilityAddTraits(choice == section ? .isSelected : [])
                    }
                }
            }
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 4)

            Group {
                switch section {
                case .general: GeneralTab(vm: vm)
                case .appearance: AppearanceTab(vm: vm)
                case .terminal: TerminalTab(vm: vm)
                case .repair: DiagnosticsView(vm: vm)
                }
            }
            .scrollContentBackground(.hidden)
            .toggleStyle(FlatSwitchStyle())
        }
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
    }
}

private struct SectionButtonStyle: ButtonStyle {
    let isSelected: Bool
    @Environment(\.theme) private var theme
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(isSelected ? .semibold : .regular)
            .padding(.horizontal, 12)
            .frame(minHeight: 26)
            .background(theme.track.color.opacity(isSelected ? 1 : isHovered ? 0.45 : 0), in: .capsule)
            .contentShape(.capsule)
            .onHover { isHovered = $0 }
    }
}
