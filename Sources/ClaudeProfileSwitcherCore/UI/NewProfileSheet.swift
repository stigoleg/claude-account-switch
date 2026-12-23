import SwiftUI

struct NewProfileSheet: View {
    @Bindable var vm: AppViewModel
    @State private var name = ""
    @State private var hex: String
    @State private var installSharedConfig: Bool
    @State private var problem: String?
    @FocusState private var nameFocused: Bool

    init(vm: AppViewModel) {
        self._vm = Bindable(wrappedValue: vm)
        self._hex = State(initialValue: vm.store.unusedColor())
        self._installSharedConfig = State(
            initialValue: vm.sharedConfig.isAvailable && vm.anyProfileHasSharedConfig)
    }

    var body: some View {
        SheetLayout(
            "New Profile", message: "Create one for each Claude account you want to use.",
            orb: Orb(name: name.trimmingCharacters(in: .whitespaces), hex: hex, isActive: false, size: 48), width: 440
        ) {
            Section {
                TextField("Name", text: $name, prompt: Text("Work"))
                    .focused($nameFocused)
                    .onSubmit(create)
                LabeledContent("Color") { ProfileColorPicker(hex: hex) { hex = $0 } }
                if let problem { ProblemLabel(problem) }
            }
            if vm.sharedConfig.isAvailable {
                Toggle(isOn: $installSharedConfig) {
                    Text("Add the shared Claude setup")
                    Text("Ready-made instructions, agents and skills for Claude Code.")
                }
            }
        } buttons: {
            Spacer()
            Button("Cancel", role: .cancel) { vm.sheet = nil }
                .keyboardShortcut(.cancelAction)
            Button("Create", action: create)
                .buttonStyle(MainButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .themed(vm.palette(for: hex))
        .onAppear { nameFocused = true }
    }

    private func create() {
        do {
            try vm.createProfile(named: name, colorHex: hex, installSharedConfig: installSharedConfig)
        } catch {
            problem = error.localizedDescription
        }
    }
}
