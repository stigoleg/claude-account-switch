import SwiftUI

/// A profile as a circle: filled when it is active, open when it isn't. The
/// app's icon and the menu bar use the same two.
struct Orb: View {
    enum Ring: Equatable {
        case none
        /// From 0 to 1, the outer ring first. Nil keeps the place of a limit
        /// that is not known, so that a ring always means the same.
        case usage([Double?])
        case busy
    }

    let name: String
    let hex: String
    let isActive: Bool
    var size: CGFloat = 32
    var ring = Ring.none
    /// On the colored frame instead of the page.
    var onFrame = false
    @Environment(\.theme) private var surroundings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var lineWidth: CGFloat { max(2, size / 14) }
    private var ringWidth: CGFloat { lineWidth * 1.5 }
    private var ringCount: Int {
        switch ring {
        case .none: return 0
        case .usage(let limits): return limits.count
        case .busy: return 1
        }
    }
    /// Without the rings and the space around them.
    private var inset: CGFloat { ringCount == 0 ? 0 : CGFloat(ringCount) * ringWidth + lineWidth / 2 }

    var body: some View {
        // Its own color, also where another profile's is used around it.
        let theme = ProfileTheme(hex: hex, dark: colorScheme == .dark, increasedContrast: contrast == .increased)
        let color = (onFrame ? theme.frameMark : theme.mark).color
        // The usual one is as light as the frame.
        let track = onFrame ? surroundings.onFrame.color.opacity(0.16) : theme.track.color
        ZStack {
            switch ring {
            case .none: EmptyView()
            case .usage(let limits):
                ForEach(Array(limits.enumerated()), id: \.offset) { index, used in
                    UsageRing(used: used ?? 0, color: color, track: track, lineWidth: lineWidth)
                        .padding(CGFloat(index) * ringWidth)
                }
            case .busy: BusyRing(color: color, track: track, lineWidth: lineWidth)
            }
            circle(theme, color).padding(inset)
        }
        .frame(width: size, height: size)
        .animation(.snappy, value: isActive)
        .animation(.snappy, value: ring)
        .accessibilityHidden(true)
    }

    private func circle(_ theme: ProfileTheme, _ color: Color) -> some View {
        Circle()
            // Between rings, an open circle would look like one more of them.
            .fill(isActive ? color : ringCount == 0 ? .clear : color.opacity(0.18))
            .strokeBorder(color, lineWidth: isActive ? 0 : ringCount == 0 ? lineWidth : lineWidth / 2)
            .overlay {
                // The same for every circle of a list, whatever is around it.
                if size >= 32 {
                    let inside = size - 2 * inset
                    Text(name.prefix(1).uppercased())
                        .font(
                            .system(size: inside * (ringCount == 0 ? 0.44 : 0.52), weight: .semibold, design: .rounded)
                        )
                        .foregroundStyle(isActive ? theme.onMark.color : color)
                }
            }
    }
}

private struct UsageRing: View {
    let used: Double
    let color: Color
    let track: Color
    let lineWidth: CGFloat

    var body: some View {
        ZStack {
            Circle().inset(by: lineWidth / 2).stroke(track, lineWidth: lineWidth)
            Circle().inset(by: lineWidth / 2)
                .trim(from: 0, to: min(max(used, 0), 1))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                // The round end alone would be a dot.
                .opacity(used > 0 ? 1 : 0)
        }
    }
}

private struct BusyRing: View {
    let color: Color
    let track: Color
    let lineWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().inset(by: lineWidth / 2).stroke(track, lineWidth: lineWidth)
            // Slow enough to be calm; a few steps instead when motion is reduced.
            TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1 / 60)) { context in
                let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                Circle().inset(by: lineWidth / 2)
                    .trim(from: 0, to: 0.28)
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(reduceMotion ? -90 : turn * 360))
            }
        }
    }
}

/// How much of a limit is used.
struct UsageBar: View {
    let used: Double
    var height: CGFloat = 6
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { space in
            Capsule().fill(theme.track.color)
            Capsule().fill(theme.mark.color)
                .frame(width: max(space.size.height, space.size.width * min(max(used, 0), 1)))
                .opacity(used > 0 ? 1 : 0)
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// A group on the page, in the same style as the groups in Settings.
struct Card<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.card.color, in: .rect(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.1), lineWidth: 0.5)
            }
            // VoiceOver reads one card at a time, also when two are side by side.
            .accessibilityElement(children: .contain)
    }
}

/// The most important button of a page or a sheet, flat and in the profile's
/// color. macOS makes its own darker and adds a gradient.
struct MainButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.controlActiveState) private var window
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: controlSize == .large ? 7 : 5, style: .continuous)
        // Gray in a window in the background, like the buttons next to it.
        let isColored = isEnabled && window != .inactive
        configuration.label
            .foregroundStyle(isColored ? theme.onButton.color : .primary)
            .opacity(isEnabled ? 1 : 0.4)
            .padding(.horizontal, controlSize == .large ? 12 : 9)
            .frame(minHeight: controlSize == .large ? 28 : 20)
            .background(isColored ? theme.button.color : .primary.opacity(0.1), in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0), lineWidth: 1) }
            .overlay { shape.fill(.black.opacity(configuration.isPressed ? 0.15 : 0)) }
            .contentShape(shape)
    }
}

/// A flat switch in the profile's color, for the same reason.
struct FlatSwitchStyle: ToggleStyle {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlActiveState) private var window
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let isColored = configuration.isOn && window != .inactive
        LabeledContent {
            Button {
                configuration.isOn.toggle()
            } label: {
                Capsule()
                    .fill(isColored ? theme.mark.color : .primary.opacity(configuration.isOn ? 0.4 : 0.16))
                    .overlay {
                        Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0), lineWidth: 1)
                    }
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5).padding(1.5)
                    }
                    .frame(width: 28, height: 16)
                    .contentShape(.capsule)
                    .animation(.snappy(duration: 0.18), value: configuration.isOn)
            }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1 : 0.5)
        } label: {
            configuration.label
        }
        // A real switch for VoiceOver.
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

extension Font {
    /// For names and headings.
    static func friendly(_ style: TextStyle, _ weight: Weight = .semibold) -> Font {
        .system(style, design: .rounded, weight: weight)
    }
}
