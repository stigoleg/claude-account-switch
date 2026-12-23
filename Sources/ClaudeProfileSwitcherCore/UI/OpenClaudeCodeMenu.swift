import SwiftUI

/// Start Claude Code with any profile, without switching.
struct OpenClaudeCodeMenu: View {
    @Bindable var vm: AppViewModel
    /// Nil lists all profiles.
    var profile: Profile?

    var body: some View {
        Menu("Open Claude Code") {
            if let profile {
                folders(profile)
            } else {
                ForEach(vm.store.profiles) { profile in
                    Menu(profile.name) { folders(profile) }
                        .disabled(vm.localState(for: profile) == .setupRequired)
                }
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
        Button("Choose Folder…") {
            guard
                let folder = chooseFolder(
                    message: "Choose the folder to work in with “\(profile.name)”.", "Open Claude Code")
            else { return }
            vm.openClaudeCode(with: profile, in: folder)
        }
    }
}
