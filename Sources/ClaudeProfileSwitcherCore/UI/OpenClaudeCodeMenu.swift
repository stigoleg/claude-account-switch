import SwiftUI

/// Start Claude Code with any profile, without switching.
struct OpenClaudeCodeMenu: View {
    @Bindable var vm: AppViewModel
    /// Nil lists all profiles.
    var profile: Profile?
    /// In the panel it looks like the rows around it.
    var isRow = false

    var body: some View {
        if isRow {
            menu.menuStyle(.button).buttonStyle(FrameButtonStyle()).menuIndicator(.hidden)
        } else {
            menu
        }
    }

    private var menu: some View {
        Menu {
            if let profile {
                folders(profile)
            } else {
                ForEach(vm.store.profiles) { profile in
                    Menu(profile.name) { folders(profile) }
                        .disabled(vm.localState(for: profile) == .setupRequired)
                }
            }
        } label: {
            if isRow {
                HStack(spacing: 10) {
                    Image(systemName: "terminal").frame(width: 18).accessibilityHidden(true)
                    Text("Open Claude Code")
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
                }
            } else {
                Text("Open Claude Code")
            }
        }
        .disabled(vm.layoutHealth != .healthy || vm.surfaces.cli == .notInstalled)
    }

    @ViewBuilder
    private func folders(_ profile: Profile) -> some View {
        let pinned = vm.pinnedFolders.filter { vm.profile(for: $0)?.id == profile.id }
        ForEach(pinned) { pin in
            Button {
                vm.openClaudeCode(with: profile, in: pin.folder)
            } label: {
                Text(pin.folder.lastPathComponent)
                Text(pin.folder.deletingLastPathComponent().tildePath)
            }
        }
        if !pinned.isEmpty { Divider() }
        Button("Choose Folder…") { vm.chooseFolderForClaudeCode(profile) }
    }
}
