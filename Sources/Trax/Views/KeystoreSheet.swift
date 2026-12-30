import SwiftUI

@MainActor
final class SecretForm: ObservableObject {
    @Published var selected: String?          // name of the secret being edited; nil = new
    @Published var name = ""
    @Published var value = ""
    @Published var note = ""
    @Published var scopeToProjects = false
    @Published var chosen: Set<String> = []
    @Published var allowIsolated = false
    @Published var showValue = false
    @Published var error: String?

    func load(_ s: SecretMeta) {
        selected = s.name; name = s.name; value = ""; note = s.note
        scopeToProjects = !s.projects.isEmpty; chosen = Set(s.projects)
        allowIsolated = s.allowIsolated; showValue = false; error = nil
    }
    func clear() {
        selected = nil; name = ""; value = ""; note = ""; scopeToProjects = false
        chosen = []; allowIsolated = false; showValue = false; error = nil
    }
}

struct KeystoreSheet: View {
    @ObservedObject var keystore: KeystoreService
    @ObservedObject var discovery: SessionDiscoveryService
    @ObservedObject var ui: UIState
    @StateObject private var form = SecretForm()

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                list.frame(width: 210)
                Divider()
                editor.padding(16).frame(width: 470, alignment: .topLeading)
            }
            Divider()
            HStack {
                Label("Values are stored in your macOS Keychain, never in a file.", systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { ui.showKeystore = false }.keyboardShortcut(.defaultAction)
            }.padding(10)
        }
        .frame(width: 690, height: 470)
    }

    private var list: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { form.selected }, set: { n in
                if let n, let s = keystore.secrets.first(where: { $0.name == n }) { form.load(s) } })) {
                ForEach(keystore.secrets) { s in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.name).font(.system(.body, design: .monospaced))
                        Text(s.scopeLabel + (s.allowIsolated ? " · isolated OK" : ""))
                            .font(.caption2).foregroundStyle(.secondary)
                    }.tag(s.name)
                }
            }
            Divider()
            HStack {
                Button { form.clear() } label: { Label("New", systemImage: "plus") }
                Spacer()
                Button(role: .destructive) {
                    guard let n = form.selected else { return }
                    do { try keystore.delete(n); form.clear() } catch { form.error = error.localizedDescription }
                } label: { Image(systemName: "trash") }.disabled(form.selected == nil)
            }.padding(8)
        }
    }

    private var editor: some View {
        Form {
            TextField("Variable name", text: $form.name)
                .font(.system(.body, design: .monospaced)).disabled(form.selected != nil)
            HStack {
                if form.showValue { TextField("Value", text: $form.value, prompt: Text(valuePrompt)) }
                else { SecureField("Value", text: $form.value, prompt: Text(valuePrompt)) }
                Button { form.showValue.toggle() } label: { Image(systemName: form.showValue ? "eye.slash" : "eye") }
                    .buttonStyle(.plain)
                if form.selected != nil {
                    Button("Reveal") {
                        if let n = form.selected, let v = keystore.reveal(n) { form.value = v; form.showValue = true }
                    }
                }
            }
            TextField("Note (optional)", text: $form.note)
            Toggle("Only for selected projects", isOn: $form.scopeToProjects)
            if form.scopeToProjects {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(discovery.projectSections) { p in
                            Toggle(p.name, isOn: Binding(
                                get: { form.chosen.contains(p.path) },
                                set: { on in if on { form.chosen.insert(p.path) } else { form.chosen.remove(p.path) } }))
                                .help(p.path)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 110)
            }
            Toggle("Allow in isolated sessions", isOn: $form.allowIsolated)
            Text("Isolated sessions receive no secrets unless this is on.").font(.caption).foregroundStyle(.secondary)
            if let e = form.error { Text(e).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(form.selected == nil ? "Add Secret" : "Save Changes") { save() }.disabled(!canSave)
            }
        }
    }

    private var valuePrompt: String { form.selected == nil ? "secret value" : "blank keeps current" }
    // Ticking no project would save the secret for every project.
    private var canSave: Bool {
        !form.name.isEmpty && (form.selected != nil || !form.value.isEmpty) && !(form.scopeToProjects && form.chosen.isEmpty)
    }

    private func save() {
        do {
            try keystore.save(name: form.name, value: form.value.isEmpty ? nil : form.value, note: form.note,
                              projects: form.scopeToProjects ? form.chosen.sorted() : [], allowIsolated: form.allowIsolated)
            form.clear()
        } catch { form.error = error.localizedDescription }
    }
}
