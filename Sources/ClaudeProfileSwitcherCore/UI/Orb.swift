import SwiftUI

/// A profile as a circle: filled when it is active, open when it isn't. The
/// app's icon and the menu bar use the same two.
struct Orb: View {
    enum Ring: Equatable {
        case none
        /// From 0 to 1.
        case usage(Double)
        case busy
    }

    let name: String
    let hex: String
    let isActive: Bool
    var size: CGFloat = 32
    var ring = Ring.none
    /// On the colored frame instead of the page.
    var onFrame = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var hasRing: Bool { ring != .none }
    private var lineWidth: CGFloat { max(2, size / 14) }

    var body: some View {
        // Its own color, also where another profile's is used around it.
        let theme = ProfileTheme(hex: hex, dark: colorScheme == .dark, increasedContrast: contrast == .increased)
        let color = (onFrame ? theme.frameMark : theme.mark).color
        ZStack {
            switch ring {
            case .none: EmptyView()
            case .usage(let used): UsageRing(used: used, color: color, track: theme.track.color, lineWidth: lineWidth)
            case .busy: BusyRing(color: color, track: theme.track.color, lineWidth: lineWidth)
            }
            circle(theme, color)
                .padding(hasRing ? lineWidth * 2 : 0)
        }
        .frame(width: size, height: size)
        .animation(.snappy, value: isActive)
        .animation(.snappy, value: ring)
        .accessibilityHidden(true)
    }

    private func circle(_ theme: ProfileTheme, _ color: Color) -> some View {
        Circle()
            .fill(isActive ? AnyShapeStyle(color.gradient) : AnyShapeStyle(.clear))
            .strokeBorder(color, lineWidth: isActive ? 0 : lineWidth)
            .overlay {
                if size >= 26 {
                    Text(name.prefix(1).uppercased())
                        .font(.system(size: size * (hasRing ? 0.36 : 0.44), weight: .semibold, design: .rounded))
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
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { space in
            Capsule().fill(theme.track.color)
            Capsule().fill(theme.mark.color)
                .frame(width: max(space.size.height, space.size.width * min(max(used, 0), 1)))
                .opacity(used > 0 ? 1 : 0)
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// A group on the page.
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
                    .strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0), lineWidth: 1)
            }
            // VoiceOver reads one card at a time, also when two are side by side.
            .accessibilityElement(children: .contain)
    }
}

extension Font {
    /// For names and headings.
    static func friendly(_ style: TextStyle, _ weight: Weight = .semibold) -> Font {
        .system(style, design: .rounded, weight: weight)
    }
}
