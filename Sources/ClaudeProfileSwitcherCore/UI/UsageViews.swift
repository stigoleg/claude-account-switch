import SwiftUI

/// Which of the rings around the profile's circle it is, 0 being the outer one.
private struct RingKey: View {
    let index: Int
    let count: Int
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            ForEach(0..<count, id: \.self) { ring in
                Circle().inset(by: 1).stroke(ring == index ? theme.mark.color : theme.track.color, lineWidth: 2)
                    .padding(CGFloat(ring) * 3.5)
            }
        }
        .frame(width: 13, height: 13)
        .accessibilityHidden(true)
    }
}

/// One limit: how much is used, how much is left, and when it starts over.
private struct Meter: View {
    let name: String
    var ring: RingKey?
    /// From 0 to 1. Nil when there is nothing to measure against.
    var used: Double?
    var usedText: String?
    var leftText: String?
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                ring
                Text(name).lineLimit(1)
            }
            if let used { UsageBar(used: used) }
            if let usedText {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(usedText).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if let leftText { Text(leftText).fontWeight(.semibold) }
                }
                .monospacedDigit()
            }
            Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct LimitMeters: View {
    let usage: PlanUsage
    var spacing: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if usage.hasPlanLimits {
                HStack(alignment: .top, spacing: spacing) {
                    meter("5-hour limit", usage.fiveHour, ring: 0)
                    meter("Weekly limit", usage.sevenDay, ring: 1)
                }
            }
            if let spend = usage.spend { meter(spend) }
        }
    }

    private func meter(_ name: String, _ limit: PlanUsage.Limit?, ring: Int) -> some View {
        Meter(
            name: name, ring: RingKey(index: ring, count: 2), used: (limit?.usedPercentage ?? 0) / 100,
            usedText: limit?.usedText, leftText: limit?.leftText,
            // It was reset since, or doesn't count for this account right now.
            note: limit.map { $0.resetsAt.map { "Resets \(PlanUsage.time($0))" } ?? "No reset time yet" }
                ?? "Claude Code has no number for it now")
    }

    private func meter(_ spend: PlanUsage.Spend) -> some View {
        let period = spend.period.map { " \($0.now)" } ?? ""
        let hasLimit = spend.usedPercentage != nil
        let limit = spend.limitText.map { "The limit is \($0). " } ?? ""
        let resets =
            spend.isPaused
            ? "Can’t be used right now"
            : spend.resetsAt.map { "Resets \(PlanUsage.time($0))" } ?? "Starts over next month"
        return Meter(
            name: hasLimit ? "Spend limit\(period)" : "Spent\(period)",
            ring: hasLimit && !usage.hasPlanLimits ? RingKey(index: 0, count: 1) : nil,
            used: spend.usedPercentage.map { $0 / 100 }, usedText: spend.usedText, leftText: spend.leftText,
            note: hasLimit ? limit + resets : "There is no limit of your own")
    }
}

/// Everything in short: in the panel, and next to a profile in the window when
/// the pointer rests on it.
struct UsageDetails: View {
    @Bindable var vm: AppViewModel
    let profile: Profile
    var nameLines = 1

    /// As tall for every profile, so that nothing moves under the pointer.
    private var tallest: PlanUsage {
        var usage = PlanUsage(fiveHour: .init(usedPercentage: 0, resetsAt: .now), readAt: .now)
        usage.spend = vm.planUsage.values.first { $0.hasPlanLimits && $0.spend != nil }?.spend
        return usage
    }

    var body: some View {
        let usage = vm.planUsage[profile.id]
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Usage of \(profile.name)").font(.friendly(.body)).lineLimit(nameLines)
                Spacer(minLength: 0)
                if let usage {
                    Text("As of \(PlanUsage.time(usage.readAt))").font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .accessibilityElement(children: .combine)
            ZStack(alignment: .topLeading) {
                LimitMeters(usage: tallest, spacing: 16).hidden()
                if let usage {
                    LimitMeters(usage: usage, spacing: 16)
                } else {
                    Text(vm.missingLimits(for: profile).text).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 4) {
                Text("Tokens used").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(tokens).monospacedDigit()
            }
            .font(.subheadline)
            .accessibilityElement(children: .combine)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Usage of \(profile.name)")
    }

    private var tokens: String {
        guard let usage = vm.tokenUsage[profile.id] else { return "Counting…" }
        return
            "\(TokenUsage.text(usage.today.total)) today, \(TokenUsage.text(usage.lastSevenDays.total)) in 7 days"
    }
}

/// White or dark like the page in the window, so that the bars look the same.
struct OnPage: ViewModifier {
    var isPopover = false
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.background {
            if isPopover {
                // Also behind the arrow, which is outside of the content.
                theme.page.color.padding(-40)
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.page.color)
            }
        }
    }
}

/// Else the popover could take the pointer from the profile it is about, close
/// for that reason, and open again.
private struct PointerPassesThrough: NSViewRepresentable {
    final class PassingView: NSView {
        override func viewDidMoveToWindow() { window?.ignoresMouseEvents = true }
    }

    func makeNSView(context: Context) -> PassingView { PassingView() }
    func updateNSView(_ view: PassingView, context: Context) {}
}

/// Shows it while the pointer rests on a profile in the window.
struct UsageOnHover: ViewModifier {
    @Bindable var vm: AppViewModel
    let profile: Profile
    @State private var isHovered = false
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .help(vm.showsPins(of: profile) ? "" : profile.name)
            .onHover { isHovered = $0 }
            .task(id: isHovered) {
                // Not while the pointer only passes by.
                if isHovered { try? await Task.sleep(for: .seconds(0.4)) }
                if !Task.isCancelled { isShown = isHovered && vm.showsPins(of: profile) && vm.sheet == nil }
            }
            // The page has the same, and a sheet or a closed window hides the row
            // without the pointer leaving it.
            .onChange(of: vm.page) { isHovered = false }
            .onChange(of: vm.sheet) { isHovered = false }
            .onChange(of: vm.profilesWindowVisible) { isHovered = false }
            .popover(isPresented: $isShown, arrowEdge: .trailing) {
                UsageDetails(vm: vm, profile: profile, nameLines: 3).frame(width: 320).modifier(OnPage(isPopover: true))
                    .background { PointerPassesThrough() }
                    .themed(vm.palette(for: profile.colorHex))
            }
    }
}

/// On a profile's page.
struct UsageCard: View {
    @Bindable var vm: AppViewModel
    let profile: Profile

    var body: some View {
        let usage = vm.planUsage[profile.id]
        Card(spacing: 12) {
            CardHeader("Usage", note: usage.map { "Limits as of \(PlanUsage.time($0.readAt)), from Claude Code" })
            if let usage {
                LimitMeters(usage: usage)
            } else {
                Text(vm.missingLimits(for: profile).text).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            tokens
        }
    }

    private var tokens: some View {
        let usage = vm.tokenUsage[profile.id]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                Text("Tokens used")
                Spacer(minLength: 8)
                Text("Today").frame(width: 80, alignment: .trailing)
                Text("Last 7 days").frame(width: 100, alignment: .trailing)
            }
            .font(.subheadline).foregroundStyle(.secondary).accessibilityHidden(true)
            row("Total", usage, \.total).fontWeight(.semibold)
            row("Sent to Claude", usage, \.sent)
            row("Written by Claude", usage, \.written)
            row("Reused from cache, not in the total", usage, \.reused).foregroundStyle(.secondary)
            Text(
                "Counted from this profile’s Claude Code sessions in a terminal on this Mac. Claude says how much is left in percent or money, not in tokens."
            )
            .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
        }
    }

    private func row(_ name: String, _ usage: TokenUsage?, _ part: KeyPath<TokenUsage.Count, Int>) -> some View {
        let today = usage.map { TokenUsage.text($0.today[keyPath: part]) }
        let week = usage.map { TokenUsage.text($0.lastSevenDays[keyPath: part]) }
        return HStack(spacing: 0) {
            Text(name)
            Spacer(minLength: 8)
            Text(today ?? "…").frame(width: 80, alignment: .trailing)
            Text(week ?? "…").frame(width: 100, alignment: .trailing)
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tokens used: \(name)")
        .accessibilityValue(today.map { "\($0) today, \(week ?? "") in the last 7 days" } ?? "Counting")
    }
}
