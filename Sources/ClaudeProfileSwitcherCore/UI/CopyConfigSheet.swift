import SwiftUI

/// Three-step sheet for copying configuration (MCP servers, plugins, skills,
/// settings) from another profile into `target`:
/// configure → review (with per-conflict resolution) → done.
public struct CopyConfigSheet: View {
    @Bindable var vm: AppViewModel
    public let target: Profile
    public let onDone: () -> Void

    private enum Step {
        case configure
        case review(CopyPlan)
        case done(CopySummary)
    }

    @State private var step: Step = .configure
    @State private var source: Profile?
    @State private var available: Set<CopyCategory> = []
    @State private var categories: Set<CopyCategory> = []
    @State private var mode: CopyMode = .merge
    @State private var resolutions: [CopyItem.ID: ConflictResolution] = [:]
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var secretWarningAccepted = false

    public init(vm: AppViewModel, target: Profile, onDone: @escaping () -> Void) {
        self._vm = Bindable(wrappedValue: vm)
        self.target = target
        self.onDone = onDone
    }

    private var sourceCandidates: [Profile] {
        vm.store.profiles.filter { $0.id != target.id }
    }

    public var body: some View {
        Group {
            switch step {
            case .configure: configureStep
            case .review(let plan): reviewStep(plan)
            case .done(let summary): doneStep(summary)
            }
        }
        .interactiveDismissDisabled(isWorking)
        .onAppear {
            source =
                sourceCandidates.first { $0.id == vm.store.activeProfileID }
                ?? (sourceCandidates.count == 1 ? sourceCandidates[0] : nil)
        }
    }

    // MARK: - Step 1: configure

    private var configureStep: some View {
        SheetLayout(
            "Copy Settings to “\(target.name)”", message: "Sign-ins and history are never copied.",
            orb: Orb(name: target.name, hex: target.colorHex, isActive: vm.isActive(target), size: 48), width: 520
        ) {
            Picker("Copy from", selection: $source) {
                Text("Choose a Profile").tag(Profile?.none)
                ForEach(sourceCandidates) { profile in
                    Text(profile.name).tag(Profile?.some(profile))
                }
            }
            .onChange(of: source) { _, _ in
                // Everything there is, except settings.json: permissions and hooks
                // are the most surprising things to change unnoticed.
                available = source.map { vm.manager.copyConfigAvailability(source: $0) } ?? []
                categories = available.subtracting([.cliSettings])
            }

            Section {
                ForEach(CopyCategory.allCases) { category in
                    Toggle(
                        isOn: Binding(
                            get: { categories.contains(category) },
                            set: { on in
                                if on { categories.insert(category) } else { categories.remove(category) }
                            })
                    ) {
                        Text(category.displayName)
                        Text(category.explanation)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(!available.contains(category))
                }
            }

            Section {
                Picker("How to copy", selection: $mode) {
                    Text("Add what is missing").tag(CopyMode.merge)
                    Text("Replace everything").tag(CopyMode.overwrite)
                }
            } footer: {
                footnote(
                    mode == .merge
                        ? "If both profiles have the same item, you choose which one to use."
                        : "What you select is replaced in “\(target.name)”. The old items are moved to the Trash.")
            }
            if let errorMessage { ProblemLabel(errorMessage) }
        } buttons: {
            if isWorking { ProgressLabel("Comparing the profiles…") }
            Spacer()
            Button("Cancel", role: .cancel) { onDone() }
                .keyboardShortcut(.cancelAction)
            Button("Continue") { runPlan() }
                .buttonStyle(MainButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(source == nil || categories.isEmpty || isWorking)
        }
    }

    private func runPlan() {
        guard let source else { return }
        errorMessage = nil
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let plan = try await vm.planConfigCopy(
                    from: source, to: target, categories: categories, mode: mode)
                // Nothing in the target changes unless the user asks for it.
                resolutions = Dictionary(
                    uniqueKeysWithValues: plan.allConflicts.map { ($0.id, ConflictResolution.keepTarget) })
                secretWarningAccepted = false
                step = .review(plan)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Step 2: review

    private func reviewStep(_ plan: CopyPlan) -> some View {
        SheetLayout("Review the Copy to “\(target.name)”", width: 520) {
            Section {
                ForEach(plan.categories, id: \.category) { categoryPlan in
                    LabeledContent(
                        categoryPlan.category.displayName, value: summaryLine(categoryPlan, mode: plan.mode))
                }
                if plan.isEmpty {
                    StatusLabel(
                        "Nothing to copy. The profiles already have the same.", symbol: "checkmark.circle.fill",
                        color: .green)
                }
            }

            if plan.mode == .merge, !plan.allConflicts.isEmpty {
                Section {
                    // The form itself doesn't scroll, so a long list has to.
                    if plan.allConflicts.count > 4 {
                        ScrollView { conflicts(plan) }.frame(height: 240)
                    } else {
                        conflicts(plan)
                    }
                } header: {
                    HStack {
                        Text("Different in Each Profile")
                        Spacer()
                        Menu("Use for All") {
                            Button("“\(target.name)” (No Change)") { resolveAll(plan, .keepTarget) }
                            Button("“\(source?.name ?? "")”") { resolveAll(plan, .useSource) }
                        }
                        .fixedSize()
                        .controlSize(.small)
                    }
                }
            }

            if shouldWarnDesktopQuit(plan) {
                StatusLabel(
                    "Claude Desktop is closed first. A message you have not sent may be lost.",
                    symbol: "info.circle.fill", color: .accentColor)
            }
            if plan.containsPotentialSecrets {
                Toggle(isOn: $secretWarningAccepted) {
                    Text("Copy even if it contains passwords or keys")
                    Text("MCP servers, for example, often have them in their settings.")
                }
                .toggleStyle(.checkbox)
            }
            if let errorMessage { ProblemLabel(errorMessage) }
        } buttons: {
            Button("Back") {
                errorMessage = nil
                step = .configure
            }
            .disabled(isWorking)
            if isWorking { ProgressLabel("Copying…") }
            Spacer()
            Button("Cancel", role: .cancel) { onDone() }
                .keyboardShortcut(.cancelAction)
                .disabled(isWorking)
            Button("Copy") { runExecute(plan) }
                .buttonStyle(MainButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(
                    vm.isSwitching || isWorking || plan.isEmpty
                        || (plan.containsPotentialSecrets && !secretWarningAccepted))
        }
    }

    private func conflicts(_ plan: CopyPlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(plan.allConflicts, content: conflictRow)
        }
    }

    private func resolveAll(_ plan: CopyPlan, _ resolution: ConflictResolution) {
        for conflict in plan.allConflicts { resolutions[conflict.id] = resolution }
    }

    private func conflictRow(_ conflict: CopyConflict) -> some View {
        Picker(
            selection: Binding(
                get: { resolutions[conflict.id] ?? .keepTarget },
                set: { resolutions[conflict.id] = $0 })
        ) {
            Text("Keep “\(target.name)”").tag(ConflictResolution.keepTarget)
            Text("Use “\(source?.name ?? "")”").tag(ConflictResolution.useSource)
        } label: {
            Text(conflict.item.displayName)
            Text("“\(target.name)” – \(conflict.targetDetail)\n“\(source?.name ?? "")” – \(conflict.sourceDetail)")
        }
    }

    private func summaryLine(_ categoryPlan: CopyPlan.CategoryPlan, mode: CopyMode) -> String {
        var parts: [String] = []
        if !categoryPlan.additions.isEmpty { parts.append("\(categoryPlan.additions.count) to copy") }
        if !categoryPlan.conflicts.isEmpty { parts.append("\(categoryPlan.conflicts.count) different") }
        if mode == .overwrite, !categoryPlan.replacements.isEmpty {
            parts.append("\(categoryPlan.replacements.count) to replace")
        }
        if !categoryPlan.identical.isEmpty { parts.append("\(categoryPlan.identical.count) the same") }
        return parts.isEmpty ? "nothing to copy" : parts.joined(separator: ", ")
    }

    private func shouldWarnDesktopQuit(_ plan: CopyPlan) -> Bool {
        plan.mutatesDesktop
            && vm.store.activeProfileID == target.id
            && vm.manager.claudeApp.isClaudeRunning
    }

    private func runExecute(_ plan: CopyPlan) {
        guard let source else { return }
        errorMessage = nil
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                step = .done(
                    try await vm.performConfigCopy(
                        plan: plan, resolutions: resolutions, source: source, target: target))
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Step 3: done

    private func doneStep(_ summary: CopySummary) -> some View {
        SheetLayout("Copied to “\(target.name)”", width: 400) {
            count("Copied", summary.copied.count)
            count("Kept as they were", summary.keptTarget.count)
            count("Already the same", summary.skippedIdentical.count)
            count("Moved to the Trash", summary.trashed.count)
        } buttons: {
            Spacer()
            Button("Done") { onDone() }
                .buttonStyle(MainButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder
    private func count(_ label: String, _ count: Int) -> some View {
        if count > 0 { LabeledContent(label, value: count.formatted()) }
    }
}
