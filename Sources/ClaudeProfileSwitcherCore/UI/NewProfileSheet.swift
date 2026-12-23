import SwiftUI

struct NewProfileSheet: View {
    @Bindable var vm: AppViewModel
    @State private var name = ""
    @State private var installSharedConfig: Bool
    @State private var problem: String?
    @FocusState private var nameFocused: Bool

    init(vm: AppViewModel) {
        self._vm = Bindable(wrappedValue: vm)
        self._installSharedConfig = State(
            initialValue: vm.sharedConfig.isAvailable && vm.anyProfileHasSharedConfig)
    }

    var body: some View {
        SheetLayout("New Profile", message: "Create one for each Claude account you want to use.", width: 420) {
            Section {
                TextField("Name", text: $name, prompt: Text("Work"))
                    .focused($nameFocused)
                    .onSubmit(create)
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
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear { nameFocused = true }
    }

    private func create() {
        do {
            try vm.createProfile(named: name, installSharedConfig: installSharedConfig)
        } catch {
            problem = error.localizedDescription
        }
    }
}
