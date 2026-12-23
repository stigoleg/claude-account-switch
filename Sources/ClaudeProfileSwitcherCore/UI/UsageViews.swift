import SwiftUI

/// One limit: how much is used, how much is left, and when it starts over.
struct LimitMeter: View {
    let name: String
    /// Nil when it was reset after Claude Code last told about it.
    let limit: PlanUsage.Limit?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name)
            UsageBar(used: (limit?.usedPercentage ?? 0) / 100)
            if let limit {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(limit.percentText) used").foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text("\(limit.leftText) left").fontWeight(.semibold)
                }
                .monospacedDigit()
            }
            Text(limit.map { "Resets \(PlanUsage.time($0.resetsAt))" } ?? "No new numbers since the last reset")
                .foregroundStyle(.secondary)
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
        HStack(alignment: .top, spacing: spacing) {
            LimitMeter(name: "5-hour limit", limit: usage.fiveHour)
            LimitMeter(name: "Weekly limit", limit: usage.sevenDay)
        }
    }
}

/// On a profile's page.
struct UsageCard: View {
    @Bindable var vm: AppViewModel
    let profile: Profile
    let canChange: Bool

    var body: some View {
        let usage = vm.planUsage[profile.id]
        Card(spacing: 12) {
            CardHeader("Usage", note: usage.map { "Limits as of \(PlanUsage.time($0.readAt)), from Claude Code" })
            if let usage {
                LimitMeters(usage: usage)
            } else {
                missing(vm.missingLimits(for: profile))
            }
            Divider()
            tokens
        }
        // The window keeps its views when it is closed.
        .task(id: vm.profilesWindowVisible) {
            while vm.profilesWindowVisible, !Task.isCancelled {
                await vm.refreshUsage()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func missing(_ reason: MissingLimits) -> some View {
        HStack(spacing: 8) {
            Text(reason.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let button = reason.button {
                Button(button) { vm.sheet = .sharedSetup(profile) }
                    .accessibilityLabel("\(button.dropLast()) the shared Claude setup")
                    .disabled(!canChange || !vm.sharedConfig.isAvailable)
            }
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
                "Counted from this profile’s Claude Code sessions in a terminal on this Mac. Claude says how much is left in percent, not in tokens."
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

/// For the active profile, in the panel.
struct PanelUsage: View {
    @Bindable var vm: AppViewModel
    let profile: Profile
    let onSetup: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        let usage = vm.planUsage[profile.id]
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Usage of \(profile.name)").font(.friendly(.body)).lineLimit(1)
                Spacer(minLength: 0)
                if let usage {
                    Text("As of \(PlanUsage.time(usage.readAt))").font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .accessibilityElement(children: .combine)
            if let usage {
                LimitMeters(usage: usage, spacing: 16)
            } else {
                missing(vm.missingLimits(for: profile))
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
        .background(theme.page.color, in: .rect(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Usage of \(profile.name)")
    }

    private func missing(_ reason: MissingLimits) -> some View {
        HStack(spacing: 8) {
            Text(reason.text).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let button = reason.button {
                Button(button, action: onSetup).accessibilityLabel("\(button.dropLast()) the shared Claude setup")
            }
        }
    }

    private var tokens: String {
        guard let usage = vm.tokenUsage[profile.id] else { return "Counting…" }
        return
            "\(TokenUsage.text(usage.today.total)) today, \(TokenUsage.text(usage.lastSevenDays.total)) in 7 days"
    }
}
