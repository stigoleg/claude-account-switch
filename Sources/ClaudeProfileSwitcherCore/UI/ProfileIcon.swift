import SwiftUI

/// The profile's color with its first letter, like a contact without a photo.
struct ProfileIcon: View {
    let name: String
    let color: Color
    var size: CGFloat = 32

    var body: some View {
        Circle()
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Text(name.prefix(1).uppercased())
                    .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

/// A row of colors to choose from, like the accent color in System Settings.
struct ProfileColorPicker: View {
    let hex: String
    let onPick: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(ProfileColor.allCases, id: \.self, content: swatch)
            ColorPicker(
                "Custom color",
                selection: Binding(
                    get: { Color(hex: hex) ?? .accentColor },
                    set: { $0.hexString.map(onPick) }),
                supportsOpacity: false
            )
            .labelsHidden()
            .help("Custom color")
        }
    }

    private func swatch(_ preset: ProfileColor) -> some View {
        let isSelected = ProfileColor(hex: hex) == preset
        return Button {
            onPick(preset.rawValue)
        } label: {
            Circle()
                .fill(preset.color)
                .frame(width: 18, height: 18)
                .overlay { if isSelected { Circle().fill(.white).frame(width: 7, height: 7) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(preset.name)
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
