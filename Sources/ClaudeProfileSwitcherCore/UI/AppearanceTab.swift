import SwiftUI

struct AppearanceTab: View {
    @Bindable var vm: AppViewModel

    var body: some View {
        Form {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 14)], spacing: 14) {
                    ForEach(AppTheme.allCases) { ThemeChoice(vm: vm, choice: $0) }
                }
                .padding(.vertical, 6)
            } header: {
                Text("Theme")
            } footer: {
                Text(
                    "Colors the window and the panel in the menu bar. With Profile Color, they change when you switch. Profiles keep their own colors in every theme."
                )
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ThemeChoice: View {
    @Bindable var vm: AppViewModel
    let choice: AppTheme
    @Environment(\.theme) private var theme

    var body: some View {
        let isSelected = vm.theme == choice
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Button {
            vm.theme = choice
        } label: {
            VStack(spacing: 7) {
                ThemePreview(profiles: vm.store.profiles, activeID: vm.store.activeProfileID)
                    .themed(choice.palette ?? ThemePalette(vm.frameHex))
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(.primary.opacity(0.15), lineWidth: 0.5) }
                    .padding(3)
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(theme.tint.color, lineWidth: 2)
                        }
                    }
                HStack(spacing: 4) {
                    if isSelected {
                        Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(theme.tint.color)
                    }
                    Text(choice.name).fontWeight(isSelected ? .semibold : .regular).lineLimit(1)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(choice.name)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { vm.theme = choice }
    }
}

/// The window in miniature, in the colors around it.
private struct ThemePreview: View {
    let profiles: [Profile]
    let activeID: UUID?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(shown) { profile in
                    let isActive = profile.id == shown.first?.id
                    HStack(spacing: 3) {
                        Orb(name: "", hex: profile.colorHex, isActive: isActive, size: 7, onFrame: true)
                        line(theme.onFrame, opacity: isActive ? 0.75 : 0.45).frame(width: isActive ? 13 : 11)
                    }
                    .padding(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.selection.color.opacity(isActive ? 1 : 0), in: .rect(cornerRadius: 3))
                }
                Spacer(minLength: 0)
            }
            .padding(4)
            .frame(width: 36)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Orb(name: "", hex: shown.first?.colorHex ?? ProfileTheme.brand, isActive: true, size: 14)
                    line(.init(lightness: 0.5, chroma: 0, hue: 0), opacity: 0.7).frame(width: 18)
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 2).fill(theme.button.color).frame(width: 13, height: 7)
                }
                UsageBar(used: 0.6, height: 3)
                line(.init(lightness: 0.5, chroma: 0, hue: 0), opacity: 0.3)
                line(.init(lightness: 0.5, chroma: 0, hue: 0), opacity: 0.3).padding(.trailing, 16)
            }
            .padding(7)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(theme.page.color, in: .rect(cornerRadius: 5, style: .continuous))
            .padding([.vertical, .trailing], 4)
        }
        .frame(height: 68)
        .background(
            LinearGradient(
                colors: [theme.frameTop.color, theme.frameBottom.color], startPoint: .topLeading,
                endPoint: .bottomTrailing))
    }

    /// The active one first, and never more than there is room for.
    private var shown: [Profile] {
        Array((profiles.filter { $0.id == activeID } + profiles.filter { $0.id != activeID }).prefix(3))
    }

    private func line(_ color: ThemeColor, opacity: Double) -> some View {
        Capsule().fill(color.color.opacity(opacity)).frame(height: 3)
    }
}
