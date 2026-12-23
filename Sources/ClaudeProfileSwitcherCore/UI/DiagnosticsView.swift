import SwiftUI

/// The Diagnose & Repair window: what was found, with a repair where there is
/// one, and a plain-text report for support.
public struct DiagnosticsView: View {
    @Bindable var vm: AppViewModel
    @Environment(\.openWindow) private var openWindow

    public init(vm: AppViewModel) {
        self._vm = Bindable(wrappedValue: vm)
    }

    public var body: some View {
        let problems = vm.diagnosticFindings.filter { $0.severity != .ok }
        let passed = vm.diagnosticFindings.filter { $0.severity == .ok }
        Form {
            Section {
                HStack(spacing: 12) {
                    summaryIcon(problems)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(vm.diagnosticsSummary).font(.headline)
                        Text("Checks your profiles, Claude Desktop, the claude command and the shared setup.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if vm.isDiagnosing { ProgressView().controlSize(.small) }
                    Button("Check Again") { vm.runDiagnostics() }
                        .disabled(vm.isDiagnosing)
                }
            }
            if !problems.isEmpty {
                Section("Needs Attention") { ForEach(problems, content: row) }
            }
            if !passed.isEmpty {
                Section("Checked") { ForEach(passed, content: row) }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) { buttons }
        .frame(minWidth: 600, maxWidth: 600, minHeight: 420, maxHeight: .infinity)
        .background(WindowTracker { isOpen in if isOpen { vm.runDiagnostics() } })
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button("Copy Report") { vm.copyDiagnosticsReport() }
            if vm.repairsFolderExists {
                Button("Show Moved Folders") { vm.revealRepairsFolder() }
                    .help("Folders that repairs moved aside. Delete them when Claude Desktop works again.")
            }
            Spacer()
            if !vm.safeRepairActions.isEmpty {
                Button("Repair All") { vm.applySafeRepairs() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(vm.isSwitching)
                    .help("Applies every repair that can’t lose any data.")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.windowBackground)
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder
    private func summaryIcon(_ problems: [DiagnosticFinding]) -> some View {
        Group {
            if vm.diagnosticFindings.isEmpty {
                Image(systemName: "stethoscope").foregroundStyle(.secondary)
            } else {
                icon(problems.contains { $0.severity == .error } ? .error : problems.isEmpty ? .ok : .warning)
            }
        }
        .font(.largeTitle)
        .accessibilityHidden(true)
    }

    private func row(_ finding: DiagnosticFinding) -> some View {
        HStack(alignment: .top, spacing: 10) {
            icon(finding.severity).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.title)
                Text(finding.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let repair = finding.repair {
                Button(repair.title) { fix(repair) }
                    .accessibilityHint(finding.title)
                    .disabled(vm.isSwitching)
            }
        }
        .padding(.vertical, 2)
    }

    private func icon(_ severity: DiagnosticSeverity) -> some View {
        switch severity {
        case .error:
            return Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .warning:
            return Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .ok:
            return Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
    }

    private func fix(_ repair: RepairAction) {
        guard repair == .runMigration else {
            vm.applyRepair(repair)
            return
        }
        // Setup is a sheet in the settings window.
        vm.selectedTab = .profiles
        openWindow(id: "profiles")
        vm.sheet = .setup
        NSApp.activate(ignoringOtherApps: true)
    }
}
