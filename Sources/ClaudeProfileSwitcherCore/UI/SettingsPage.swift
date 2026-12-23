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
                Picker("Section", selection: Binding(get: { section }, set: { vm.page = .settings($0) })) {
                    ForEach(SettingsSection.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 4)

            Group {
                switch section {
                case .general: GeneralTab(vm: vm)
                case .terminal: TerminalTab(vm: vm)
                case .repair: DiagnosticsView(vm: vm)
                }
            }
            .scrollContentBackground(.hidden)
        }
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
    }
}
