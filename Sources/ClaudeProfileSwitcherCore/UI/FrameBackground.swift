import SwiftUI

/// The frame's color. A new one flows out from the active profile's circle, so
/// you see where it comes from.
struct FrameBackground: View {
    let palette: ThemePalette
    /// The active profile's circle, in the window.
    let origin: CGPoint
    /// What the new color still covers.
    @State private var previous: ThemePalette?
    /// From 0 to 1 while it does.
    @State private var progress = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { space in
            let own = space.frame(in: .global).origin
            let origin = CGPoint(x: origin.x - own.x, y: origin.y - own.y)
            ZStack {
                if let previous { FrameFill().themed(previous) }
                FrameFill().themed(palette)
                    .opacity(reduceMotion ? progress : 1)
                    .clipShape(Flow(origin: origin, progress: reduceMotion ? 1 : progress))
            }
        }
        .onChange(of: palette) { old, _ in
            previous = old
            progress = 0
            // In its own turn, or SwiftUI never sees the 0.
            Task {
                withAnimation(.easeInOut(duration: reduceMotion ? 0.25 : 0.7)) {
                    progress = 1
                } completion: {
                    if progress == 1 { previous = nil }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// A circle that grows from a point until it covers everything.
struct Flow: Shape {
    var origin: CGPoint
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard progress < 1 else { return Path(rect) }
        let farthest =
            [
                CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
            ].map { hypot($0.x - origin.x, $0.y - origin.y) }.max() ?? 0
        let radius = farthest * max(progress, 0)
        return Path(
            ellipseIn: CGRect(x: origin.x - radius, y: origin.y - radius, width: radius * 2, height: radius * 2))
    }
}

private struct FrameFill: View {
    @Environment(\.theme) private var theme

    var body: some View {
        LinearGradient(
            colors: [theme.frameTop.color, theme.frameBottom.color], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Where the active profile's circle is in the window.
struct ActiveOrbPosition: PreferenceKey {
    static let defaultValue: CGPoint? = nil
    static func reduce(value: inout CGPoint?, nextValue: () -> CGPoint?) { value = nextValue() ?? value }
}
