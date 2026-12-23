import SwiftUI

/// The shape all sheets share: what it is about, the content, and the buttons
/// at the bottom right.
struct SheetLayout<Content: View, Buttons: View>: View {
    let title: String
    let message: String?
    let orb: Orb?
    let width: CGFloat
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    init(
        _ title: String, message: String? = nil, orb: Orb? = nil, width: CGFloat = 480,
        @ViewBuilder content: () -> Content, @ViewBuilder buttons: () -> Buttons
    ) {
        self.title = title
        self.message = message
        self.orb = orb
        self.width = width
        self.content = content()
        self.buttons = buttons()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                orb
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.friendly(.title3, .bold)).accessibilityAddTraits(.isHeader)
                    if let message { Text(message).foregroundStyle(.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding([.horizontal, .top], 20)

            Form { content }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .scrollContentBackground(.hidden)
                .toggleStyle(FlatSwitchStyle())

            HStack(spacing: 8) { buttons }
                .padding([.horizontal, .bottom], 20)
        }
        .frame(width: width)
        // Grow with the content instead of squeezing the text.
        .fixedSize(horizontal: false, vertical: true)
        .modifier(SheetBackground())
    }
}

/// The standard one takes on the colors of the wallpaper in Dark Mode.
struct SheetBackground: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View { content.presentationBackground(theme.sheet.color) }
}

/// Something is running, next to the buttons.
struct ProgressLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// An error inside a sheet, where the user can fix it.
struct ProblemLabel: View {
    let message: String

    init(_ message: String) { self.message = message }

    var body: some View {
        StatusLabel(message, symbol: "exclamationmark.triangle.fill", color: .red)
            .textSelection(.enabled)
    }
}

/// A colored symbol with text in the normal color, so it stays readable.
struct StatusLabel: View {
    let text: String
    let symbol: String
    let color: Color

    init(_ text: String, symbol: String, color: Color) {
        self.text = text
        self.symbol = symbol
        self.color = color
    }

    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Explains a group of settings, below it.
func footnote(_ text: String) -> some View {
    Text(.init(text))
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
}
