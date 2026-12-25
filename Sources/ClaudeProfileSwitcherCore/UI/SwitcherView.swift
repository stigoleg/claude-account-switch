import SwiftUI

struct SwitcherView: View {
    static let width: CGFloat = 360

    @Bindable var model: SwitcherModel
    /// The panel follows the size of its content.
    let onResize: (CGSize) -> Void
    @State private var activeOrb = CGPoint(x: 30, y: 30)
    @FocusState private var searchFocused: Bool

    private var vm: AppViewModel { model.vm }

    var body: some View {
        FittedHeight(max: model.maxHeight) {
            if let profile = model.progress {
                SwitchProgress(vm: vm, profile: profile)
            } else {
                content
            }
        }
        .frame(width: Self.width)
        .background { FrameBackground(palette: vm.framePalette, origin: activeOrb) }
        .onPreferenceChange(ActiveOrbPosition.self) { position in
            MainActor.assumeIsolated { if let position { activeOrb = position } }
        }
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
        }
        .themed(vm.framePalette)
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            onResize($0)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 2) {
            if model.showsProfiles {
                SearchField(query: $model.query).focused($searchFocused).onAppear { searchFocused = true }
                profiles
                if model.rows.isEmpty { FrameNote("No profile has that name.") }
                if vm.layoutHealth == .healthy, let profile = model.usageProfile {
                    UsageDetails(vm: vm, profile: profile).modifier(OnPage()).themed(vm.palette(for: profile.colorHex))
                        .padding(.top, 6)
                }
            } else {
                setup
            }
            if vm.diagnosticsHasErrors {
                FrameButton("Problems Found…", symbol: "exclamationmark.triangle.fill") { model.perform(.repair) }
            }
            Rectangle().fill(.primary.opacity(0.1)).frame(height: 1).padding(.vertical, 6).padding(.horizontal, 10)
            FrameButton("Open Claude Desktop", symbol: "macwindow") { model.perform(.openDesktop) }
                .disabled(vm.surfaces.desktop == .notInstalled)
            OpenClaudeCodeMenu(vm: vm, look: .row)
            if let update = vm.updates.available {
                FrameButton("Update to Version \(update.version.description)…", symbol: "arrow.down.circle") {
                    model.perform(.update)
                }
            }
            footer
        }
        .padding(8)
    }

    // MARK: - Profiles

    @ViewBuilder
    private var profiles: some View {
        let list = VStack(spacing: 2) {
            ForEach(model.rows) { SwitcherRow(model: model, row: $0) }
        }
        let count = model.rows.count
        // Fewer fit on every screen.
        if count > 4 {
            ScrollViewReader { scroll in
                // Half a row shows that there are more.
                ScrollView { list }.scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: count > 7 ? 7.5 * 50 : CGFloat(count) * 50 - 2)
                    .onChange(of: model.arrowSelection) { _, id in
                        // An optional is a different id from the row's own.
                        if let id { scroll.scrollTo(id) }
                    }
            }
        } else {
            list
        }
    }

    @ViewBuilder
    private var setup: some View {
        if vm.layoutHealth == .turnedOff {
            FrameNote("Profiles are turned off")
            FrameButton("Turn On Again…", symbol: "power") { model.perform(.setup) }
        } else {
            FrameNote("Finish setup to use profiles")
            FrameButton("Finish Setup…", symbol: "arrow.right.circle") { model.perform(.setup) }
        }
    }

    // MARK: - The rest

    private var footer: some View {
        HStack(spacing: 2) {
            FrameButton("New Profile", symbol: "plus") { model.perform(.newProfile) }
                .disabled(vm.layoutHealth != .healthy)
            FrameButton("Settings", symbol: "gearshape") { model.perform(.settings) }
            Button {
                model.perform(.quit)
            } label: {
                Image(systemName: "power").frame(maxWidth: .infinity)
            }
            .buttonStyle(FrameButtonStyle())
            .frame(width: 40)
            .help("Quit Claude Profile Switcher")
            .accessibilityLabel("Quit Claude Profile Switcher")
        }
    }
}

/// As tall as the content. When that is too tall, the list gets what is left.
private struct FittedHeight: Layout {
    let max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(.init(width: proposal.width, height: max)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .init(width: bounds.width, height: max))
    }
}

private struct SwitcherRow: View {
    @Bindable var model: SwitcherModel
    let row: SwitcherModel.Row
    @Environment(\.theme) private var theme

    private var vm: AppViewModel { model.vm }

    var body: some View {
        let profile = row.profile
        let isActive = vm.isActive(profile)
        let isSelected = model.selection == profile.id
        let note = vm.menuNote(for: profile)
        Button {
            model.choose(profile.id)
        } label: {
            HStack(spacing: 11) {
                Orb(
                    name: profile.name, hex: profile.colorHex, isActive: isActive, size: 36,
                    ring: vm.ring(for: profile), onFrame: true
                )
                .reportsPosition(when: isActive)
                VStack(alignment: .leading, spacing: 1) {
                    Text(profile.name).lineLimit(1)
                    if let note {
                        Text(note).font(.subheadline).foregroundStyle(theme.onFrameSecondary.color)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Group {
                    if isActive {
                        Text("Active")
                    } else if row.number < 10 {
                        Text("⌘\(row.number)")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(theme.onFrameSecondary.color)
            }
            .frame(height: 48)
        }
        .buttonStyle(FrameButtonStyle(isSelected: isSelected))
        .disabled(!isActive && !vm.canSwitch(to: profile))
        .onContinuousHover { if case .active = $0 { model.hover(profile.id) } }
        .contextMenu { OpenClaudeCodeMenu(vm: vm, profile: profile) }
        .help(isActive ? "" : "Switch to \(profile.name)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(profile.name)
        .accessibilityValue(
            [isActive ? "Active" : nil, vm.spokenNote(for: profile)].compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.choose(profile.id) }
    }
}

/// Stays while Claude Desktop closes and opens again.
private struct SwitchProgress: View {
    @Bindable var vm: AppViewModel
    let profile: Profile

    var body: some View {
        let isDone = vm.isActive(profile) && vm.switchingTo == nil
        HStack(spacing: 14) {
            Orb(
                name: profile.name, hex: profile.colorHex, isActive: vm.isActive(profile), size: 48,
                ring: isDone ? .none : .busy, onFrame: true
            )
            .reportsPosition(when: vm.isActive(profile))
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name).font(.friendly(.title2, .bold)).lineLimit(1)
                FrameNote(isDone ? "Active now" : "Switching…").padding(-10)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .accessibilityElement(children: .combine)
    }
}

private struct SearchField: View {
    @Binding var query: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(theme.onFrameSecondary.color)
                .accessibilityHidden(true)
            TextField(
                "Search profiles", text: $query,
                prompt: Text("Switch to…").foregroundStyle(theme.onFrameSecondary.color)
            )
            .textFieldStyle(.plain)
            .accessibilityLabel("Search profiles")
            .foregroundStyle(theme.onFrame.color)
        }
        .font(.friendly(.title3, .medium))
        .padding(.horizontal, 12)
        .frame(height: 38)
    }
}

private struct FrameNote: View {
    let text: String
    @Environment(\.theme) private var theme

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).foregroundStyle(theme.onFrameSecondary.color).padding(10)
    }
}

struct FrameButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    init(_ title: String, symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18).accessibilityHidden(true)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(FrameButtonStyle())
    }
}

extension View {
    /// The frame's color flows out from here.
    func reportsPosition(when isActive: Bool) -> some View {
        background {
            if isActive {
                GeometryReader { space in
                    let frame = space.frame(in: .global)
                    Color.clear.preference(key: ActiveOrbPosition.self, value: CGPoint(x: frame.midX, y: frame.midY))
                }
            }
        }
    }
}
