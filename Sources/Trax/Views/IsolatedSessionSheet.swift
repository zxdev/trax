import SwiftUI

@MainActor
final class IsolatedForm: ObservableObject {
    @Published var instructions = """
    # Test instructions

    You are running in an isolated sandbox: a throwaway copy of the project. Experiment freely, but:
    - Report what you changed and why at the end of every task.
    - Do not try to reach files outside this working directory.
    """
    var task: Task<Void, Never>?
    @Published var busy = false
    @Published var error: String?
}

struct IsolatedSessionSheet: View {
    let project: String
    @ObservedObject var discovery: SessionDiscoveryService
    @ObservedObject var forge: ForgeService
    @ObservedObject var keystore: KeystoreService
    @ObservedObject var ui: UIState
    @StateObject private var form = IsolatedForm()

    private var projectName: String { URL(fileURLWithPath: project).lastPathComponent }
    private var granted: Int { keystore.secrets.filter { $0.allowIsolated && ($0.projects.isEmpty || $0.projects.contains(project)) }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("New isolated session — \(projectName)", systemImage: "lock.shield").font(.title3.bold())
            VStack(alignment: .leading, spacing: 4) {
                Text("• Starts fresh on a copy-on-write clone of the project; the original is never written to.")
                Text("• Blind to your other Claude sessions: their transcripts, the live-session list, history and Trax's own state are unreadable, and the peer tools are removed.")
                Text("• Starts with a minimal environment. Secrets granted to isolated sessions: \(granted).")
                Text("• Enforced by Claude Code's own sandbox, not a hard security boundary: the network is open.")
                    .foregroundStyle(.orange)
            }.font(.callout).foregroundStyle(.secondary)

            HStack {
                Text("Test instructions").font(.headline)
                Spacer()
                let sources = forge.items.filter { $0.kind == .instruction || $0.kind == .prompt }
                if !sources.isEmpty {
                    Menu("Load from Forge") {
                        ForEach(sources) { item in
                            Button("\(item.forge) / \(item.name)") { loadForge(item) }
                        }
                    }.fixedSize()
                }
            }
            TextEditor(text: $form.instructions)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 160)
                .border(Color.secondary.opacity(0.3))
            if let e = form.error { Text(e).font(.caption).foregroundStyle(.red) }
            HStack {
                if form.busy { ProgressView().controlSize(.small); Text("Cloning project…").font(.caption) }
                Spacer()
                Button("Cancel") { ui.isolatedProject = nil }        // closing the sheet cancels the clone
                Button("Start Isolated Session") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(form.busy || form.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 560)
        .onDisappear { form.task?.cancel() }
    }

    private func loadForge(_ item: ForgeItem) {
        if let text = try? String(contentsOf: item.url, encoding: .utf8) { form.instructions = Frontmatter.split(text).1 }
    }

    private func start() {
        form.busy = true; form.error = nil
        form.task = Task {
            do { try await discovery.startIsolated(project: project, instructions: form.instructions); ui.isolatedProject = nil }
            catch is CancellationError {}
            catch { form.error = error.localizedDescription }
            form.busy = false
        }
    }
}
