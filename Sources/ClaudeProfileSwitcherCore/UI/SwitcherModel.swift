import AppKit
import Observation

/// What the panel shows and what its keys do. The same panel opens from the
/// menu bar and with the shortcut.
@MainActor
@Observable
final class SwitcherModel {
    enum Action: Equatable {
        case close
        case switchTo(UUID)
        case openClaudeCode(UUID)
        case openDesktop, newProfile, settings, repair, setup, update, quit
    }

    enum Key: Equatable {
        case up, down, escape
        case enter(option: Bool)
        case command(Character)
    }

    struct Row: Identifiable, Equatable {
        let profile: Profile
        /// The same one as in the window, whatever is searched for.
        let number: Int
        var id: UUID { profile.id }
    }

    let vm: AppViewModel
    @ObservationIgnored var perform: (Action) -> Void = { _ in }
    /// Replaced in tests.
    @ObservationIgnored var pointer: () -> CGPoint = { NSEvent.mouseLocation }
    @ObservationIgnored private var restingPointer = CGPoint.zero
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            restingPointer = pointer()
            selection = choices.first?.id
            hasLooked = !query.isEmpty
        }
    }
    private(set) var selection: UUID?
    /// Where the arrow keys went, so that the list can follow. The pointer must
    /// not move it: the next row would slide in under it.
    private(set) var arrowSelection: UUID?
    /// True once someone went to a profile, with the pointer, the arrow keys or
    /// a search.
    private var hasLooked = false
    /// While a switch is under way, and just after it.
    var progress: Profile?
    /// What the screen has room for.
    var maxHeight = CGFloat.infinity

    init(vm: AppViewModel) { self.vm = vm }

    /// There is nothing to switch between while profiles are off.
    var showsProfiles: Bool {
        switch vm.layoutHealth {
        case .turnedOff, .migrationRequired: return false
        case .healthy, .recoveryRequired, .unsupportedFilesystem: return true
        }
    }

    var rows: [Row] {
        guard showsProfiles else { return [] }
        let words = query.trimmingCharacters(in: .whitespaces)
        return vm.store.profiles.enumerated().map { Row(profile: $1, number: $0 + 1) }
            .filter { words.isEmpty || $0.profile.name.localizedStandardContains(words) }
    }

    /// Whose usage is below the list: the active one until another is looked at.
    var usageProfile: Profile? {
        let looked = hasLooked ? rows.first { $0.id == selection }?.profile : nil
        return looked ?? vm.store.activeProfile
    }

    /// The active one can be chosen too, to open Claude Code with it.
    private var choices: [Row] { rows.filter { vm.isActive($0.profile) || vm.canSwitch(to: $0.profile) } }

    func open() {
        query = ""
        progress = vm.store.profiles.first { $0.id == vm.switchingTo }
        arrowSelection = nil
        hasLooked = false
        restingPointer = pointer()
        // The one you most likely want, so that Return alone switches.
        selection = (choices.first { !vm.isActive($0.profile) } ?? choices.first)?.id
    }

    /// Only for a pointer that moved. One that lies still also ends up over
    /// another row, when the panel opens or the list changes under it, and must
    /// not decide what Return does.
    func hover(_ id: UUID) {
        guard pointer() != restingPointer else { return }
        restingPointer = pointer()
        guard choices.contains(where: { $0.id == id }) else { return }
        selection = id
        hasLooked = true
    }

    func choose(_ id: UUID) {
        guard let row = choices.first(where: { $0.id == id }) else { return }
        perform(vm.isActive(row.profile) ? .close : .switchTo(id))
    }

    /// False leaves the key to the search field.
    func handle(_ key: Key) -> Bool {
        guard progress == nil else { return true }
        switch key {
        case .up: move(by: -1)
        case .down: move(by: 1)
        case .escape:
            if query.isEmpty { perform(.close) } else { query = "" }
        case .enter(let option):
            guard let selection else { return true }
            if option { openClaudeCode(selection) } else { choose(selection) }
        case .command(let character):
            switch character {
            case "1"..."9":
                guard let number = character.wholeNumberValue, vm.store.profiles.indices.contains(number - 1),
                    showsProfiles
                else { return true }
                query = ""
                choose(vm.store.profiles[number - 1].id)
            case ",": perform(.settings)
            case "n": if vm.layoutHealth == .healthy { perform(.newProfile) }
            case "q": perform(.quit)
            case "w": perform(.close)
            default: return false
            }
        }
        return true
    }

    func canOpenClaudeCode(_ profile: Profile) -> Bool {
        vm.layoutHealth == .healthy && vm.surfaces.cli != .notInstalled
            && vm.localState(for: profile) != .setupRequired
    }

    private func openClaudeCode(_ id: UUID) {
        guard let row = choices.first(where: { $0.id == id }), canOpenClaudeCode(row.profile) else { return }
        perform(.openClaudeCode(id))
    }

    private func move(by step: Int) {
        let choices = choices
        guard !choices.isEmpty else { return selection = nil }
        let current = choices.firstIndex { $0.id == selection }
        // Around the ends, as in menus with the arrow keys held.
        let next = current.map { ($0 + step + choices.count) % choices.count } ?? 0
        restingPointer = pointer()
        selection = choices[next].id
        arrowSelection = selection
        hasLooked = true
        let profile = choices[next].profile
        // VoiceOver stays in the search field, so say where the arrows went.
        announce(
            [profile.name, vm.isActive(profile) ? "active" : nil, vm.spokenNote(for: profile)].compactMap { $0 }
                .joined(separator: ", "))
    }
}

/// Has VoiceOver say something that is only seen.
@MainActor
func announce(_ text: String) {
    NSAccessibility.post(
        element: NSApplication.shared.keyWindow ?? NSApplication.shared, notification: .announcementRequested,
        userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
}
