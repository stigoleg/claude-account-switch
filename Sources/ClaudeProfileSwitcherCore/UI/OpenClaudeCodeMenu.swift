import SwiftUI

/// Start Claude Code with any profile, without switching.
struct OpenClaudeCodeMenu: View {
    @Bindable var vm: AppViewModel
    /// Nil lists all profiles.
    var profile: Profile?
    var look = Look.submenu

    enum Look {
        case submenu, button
        /// Like the rows around it in the panel.
        case row
    }

    var body: some View {
        switch look {
        case .submenu: menu
        case .button: menu.menuStyle(.button).menuIndicator(.hidden)
        case .row: menu.menuStyle(.button).buttonStyle(FrameButtonStyle()).menuIndicator(.hidden)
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
            switch look {
            case .submenu: Text("Open Claude Code")
            // The standard arrow has a darker color than the rest.
            case .button:
                Text("Open Claude Code \(Image(systemName: "chevron.down"))")
                    .accessibilityLabel("Open Claude Code")
            case .row:
                HStack(spacing: 10) {
                    Image(systemName: "terminal").frame(width: 18).accessibilityHidden(true)
                    Text("Open Claude Code")
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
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
        Button("Choose Folder…") { vm.chooseFolderForClaudeCode(profile) }
    }
}
