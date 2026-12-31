import SwiftUI

/// Window-level UI flags. An ObservableObject rather than @State so the package builds
/// with Command Line Tools alone (the SwiftUI @State macro plugin ships only with Xcode).
enum SidebarMode: String { case projects, recent }

@MainActor
final class UIState: ObservableObject {
    @Published var showMarkdownPane = true
    @Published var showOrganizer = false
    @Published var showAddForge = false
    @Published var showKeystore = false
    @Published var isolatedProject: String?      // project path the isolated-session sheet is for
    @Published var takeoverCandidate: ClaudeSession?
    @Published var discardCandidate: ClaudeSession?
    @Published var renameCandidate: ClaudeSession?
    @Published var newName = ""

    /// Projects = sessions grouped by project; Recent = one flat list, newest first, with search and filters.
    @Published var sidebarMode = SidebarMode(rawValue: UserDefaults.standard.string(forKey: "trax.sidebarMode") ?? "") ?? .projects {
        didSet { UserDefaults.standard.set(sidebarMode.rawValue, forKey: "trax.sidebarMode") }
    }
    @Published var filter = SessionFilter()

    /// Sidebar sections the user has collapsed (project path, or TEAMMATES / SKILLS / FORGES); remembered.
    @Published private(set) var collapsed = Set(UserDefaults.standard.stringArray(forKey: "trax.collapsedSections") ?? [])
    func isCollapsed(_ id: String) -> Bool { collapsed.contains(id) }
    func toggleSection(_ id: String) {
        if !collapsed.insert(id).inserted { collapsed.remove(id) }
        UserDefaults.standard.set(Array(collapsed).sorted(), forKey: "trax.collapsedSections")
    }
}

@MainActor func chooseFolder(prompt: String? = nil) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    if let prompt { panel.prompt = prompt }
    return panel.runModal() == .OK ? panel.url : nil
}

struct MainWorkspaceView: View {
    @ObservedObject var discovery: SessionDiscoveryService
    @ObservedObject var terminals: TerminalTabs
    @ObservedObject var fonts: FontSettings
    @ObservedObject var branches: BranchService
    let graph: GraphModel
    @Environment(\.openWindow) private var openWindow
    @StateObject private var configStore = ConfigStoreService()
    @StateObject private var forge = ForgeService()
    @StateObject private var keystore = KeystoreService()
    @ObservedObject var tabs: EditorTabs
    @StateObject private var ui = UIState()

    var body: some View {
        NavigationSplitView {
            SidebarView(discovery: discovery, configStore: configStore, forge: forge, tabs: tabs, terminals: terminals, branches: branches, graph: graph, ui: ui)
        } detail: {
            HSplitView {
                sessionPane
                    .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                if ui.showMarkdownPane {
                    MarkdownEditorView(tabs: tabs, fontSize: fonts.editor,
                                       showGraph: { graph.show(document: tabs.activeID); openWindow(id: GraphWindowView.id) })
                        .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { discovery.newShell() } label: { Label("New Shell", systemImage: "terminal") }
                    .help("New shell in the selected session's project, or your home folder if none is selected (⌘T)")
                Button { discovery.newClaude() } label: { Label("New Claude Session", systemImage: "plus.bubble") }
                    .help("New Claude session in the selected session's project, or your home folder if none is selected (⇧⌘N)")
                Button { addProject() } label: { Label("Add Project", systemImage: "folder.badge.plus") }
                Picker(selection: $discovery.historyWindow) {
                    ForEach(HistoryWindow.allCases) { Text($0.label).tag($0) }
                } label: { Label("Previous Sessions", systemImage: "clock.arrow.circlepath") }
                    .pickerStyle(.menu)
                    .frame(minWidth: 184)       // the widest choice; on a first launch the toolbar otherwise shrinks it to a blank button
                    .help("How far back to list ended sessions in the sidebar (live sessions always show)")
                Button { refreshAll() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                Button { if let s = discovery.selectedSession { discovery.exportTranscript(s) } } label: { Label("Export Transcript", systemImage: "square.and.arrow.up") }
                    .disabled(discovery.selectedSession?.transcriptPath == nil)
                Button { ui.showKeystore = true } label: { Label("Secrets", systemImage: "key") }
                Button { ui.showOrganizer = true } label: { Label("Agents & Skills", systemImage: "cpu") }
                Button { ui.showMarkdownPane.toggle() } label: { Label("Toggle Editor", systemImage: "sidebar.right") }
            }
        }
        .sheet(isPresented: $ui.showOrganizer) {
            OrganizerSheetView(configStore: configStore, ui: ui)
        }
        .sheet(isPresented: .isSet($ui.isolatedProject)) {
            if let project = ui.isolatedProject {
                IsolatedSessionSheet(project: project, discovery: discovery, forge: forge, keystore: keystore, ui: ui)
            }
        }
        .sheet(item: $branches.forkCandidate) { ForkSheet(session: $0, branches: branches, discovery: discovery) }
        .sheet(item: $branches.mergeCandidate) { MergeSheet(branch: $0, branches: branches, discovery: discovery) }
        .sheet(isPresented: $ui.showKeystore) { KeystoreSheet(keystore: keystore, discovery: discovery, ui: ui) }
        .sheet(isPresented: $ui.showAddForge) { AddForgeSheet(forge: forge, ui: ui) }
        .noticeAlert("Forge", $forge.notice)
        .alert("Take over this session?", isPresented: .isSet($ui.takeoverCandidate)) {
            Button("Take Over", role: .destructive) {
                if let s = ui.takeoverCandidate { discovery.takeOver(s) }
                ui.takeoverCandidate = nil
            }
            Button("Cancel", role: .cancel) { ui.takeoverCandidate = nil }
        } message: {
            Text("This stops the running claude process (SIGTERM) and resumes the same conversation inside Trax. Unsaved work in that terminal or editor is not protected.")
        }
        .alert("Discard this sandbox?", isPresented: .isSet($ui.discardCandidate)) {
            Button("Discard", role: .destructive) {
                if let s = ui.discardCandidate { discovery.discardSandbox(s) }
                ui.discardCandidate = nil
            }
            Button("Cancel", role: .cancel) { ui.discardCandidate = nil }
        } message: {
            Text("This permanently deletes the copy of the project, with any changes made in it, and its conversation, including transcripts exported from it. The original project isn't touched.")
        }
        .alert("Rename session", isPresented: .isSet($ui.renameCandidate), presenting: ui.renameCandidate) { session in
            TextField("Name", text: $ui.newName)
            Button("Rename") { rename(session, to: ui.newName) }
            Button("Cancel", role: .cancel) {}
        } message: { session in
            Text(session.branch == nil
                 ? "The name is only used in Trax. Leave it empty to go back to the session's own title."
                 : "The name is only used in Trax. The git branch and folder keep theirs.")
        }
        .noticeAlert("Trax", $discovery.notice)
        .noticeAlert("Trax", $discovery.lastError)
        .onAppear {
            configStore.loadAll(projectPath: nil)
            AppDelegate.showMain = { [openWindow] in openWindow(id: "main"); NSApp.activate() }
            discovery.secretEnv = { [keystore] project, isolated in keystore.env(for: project, isolated: isolated) }
            discovery.allSecretValues = { [keystore] in try keystore.allValues() }
            discovery.branchIndex = { [branches] in BranchIndex(branches.branches) }
            graph.branchIndex = { [branches, discovery] in BranchIndex(branches.branches, names: discovery.names.byKey) }
            graph.allSecretValues = { [keystore] in try keystore.allValues() }
            tabs.reveal = { [ui] in ui.showMarkdownPane = true; AppDelegate.showMain?() }
            let unreadable = [branches.loadError, keystore.loadError, forge.loadError, discovery.names.loadError].compactMap { $0 }
            if !unreadable.isEmpty { discovery.lastError = unreadable.joined(separator: "\n\n") }
        }
        .onChange(of: discovery.selectedID) { _, id in
            configStore.loadAll(projectPath: discovery.selectedSession?.projectPath)
            if let s = discovery.selectedSession, s.socketPath != nil { terminals.show(s.id) }
        }
        .onReceive(discovery.$projectSections) { sections in
            let live = sections.flatMap(\.sessions).filter { $0.socketPath != nil }.map(\.id)
            terminals.prune(live: Set(live))
            // The selection can be set before the list refreshes (a session just launched), so open its tab here too.
            if let id = discovery.selectedID, live.contains(id) { terminals.show(id) }
        }
    }

    /// Every open terminal stays alive in a stack (so switching keeps scrollback and is instant); only the selected one
    /// is visible. A selected session that can't be attached yet (history, external) shows its detail view instead.
    @ViewBuilder
    private var sessionPane: some View {
        let selected = discovery.selectedSession
        VStack(spacing: 0) {
            if !terminals.open.isEmpty { TerminalTabStrip(terminals: terminals, discovery: discovery); Divider() }
            ZStack {
                ForEach(terminals.open, id: \.self) { id in
                    if let s = discovery.allSessions.first(where: { $0.id == id }), let socket = s.socketPath {
                        TerminalPaneView(socketPath: socket, isActive: id == discovery.selectedID, fontSize: fonts.terminal)
                            .opacity(id == discovery.selectedID ? 1 : 0)
                            .allowsHitTesting(id == discovery.selectedID)
                    }
                }
                if let selected, selected.socketPath == nil {
                    SessionDetailView(session: selected, discovery: discovery, branches: branches, graph: graph, ui: ui)
                } else if selected == nil {
                    ContentUnavailableView(
                        "No Session Selected", systemImage: "terminal",
                        description: Text("Pick a session on the left, or open a new Claude session or shell with the + button (⌘⇧N / ⌘T)."))
                }
            }
        }
    }

    private func rename(_ session: ClaudeSession, to name: String) {
        guard name != session.title else { return }         // unchanged: don't pin a title that may still improve
        do {
            if let b = session.branch {
                guard !name.allSatisfy(\.isWhitespace) else { return }
                try branches.rename(b, to: name)
                try discovery.rename(session, to: "")      // a label from before it was known to be a fork would hide this
            } else { try discovery.rename(session, to: name) }
        } catch { discovery.lastError = error.localizedDescription }
    }

    private func addProject() {
        if let url = chooseFolder(prompt: "Add Project") { discovery.addProject(path: url.path) }
    }

    private func refreshAll() {
        discovery.refresh()
        configStore.loadAll(projectPath: discovery.selectedSession?.projectPath)
    }
}

private extension Binding where Value == Bool {
    /// True while `value` holds something; dismissing clears it.
    static func isSet<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

private extension View {
    func noticeAlert(_ title: String, _ message: Binding<String?>) -> some View {
        alert(title, isPresented: .isSet(message)) {
            Button("OK") { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}

/// Shown for sessions that aren't attachable yet: resume history, or take over an external one.
struct SessionDetailView: View {
    let session: ClaudeSession
    @ObservedObject var discovery: SessionDiscoveryService
    @ObservedObject var branches: BranchService
    let graph: GraphModel
    @ObservedObject var ui: UIState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(session.title).font(.title2.bold()).lineLimit(2)
            Label(session.projectPath, systemImage: "folder").foregroundStyle(.secondary)
            Label(session.gitBranch, systemImage: "arrow.triangle.branch").foregroundStyle(.secondary)
            Label("\(session.totalTokens.formatted()) tokens", systemImage: "number")
                .help(session.usage.detail)

            switch session.kind {
            case .history:
                Button { discovery.resume(session) } label: {
                    Label("Resume in Trax", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(session.claudeSessionId == nil)
            case .external(let pid):
                Text("Running outside Trax (pid \(String(pid))).").foregroundStyle(.secondary)
                Button { ui.takeoverCandidate = session } label: {
                    Label("Take Over", systemImage: "arrow.right.circle.fill")
                }
                .buttonStyle(.borderedProminent)
            case .trax:
                EmptyView()
            }
            HStack {
                GraphSessionButton(session: session, graph: graph)
                BranchActions(session: session, branches: branches, discovery: discovery)
            }

            if !session.runs.isEmpty {
                Divider()
                Text("Teammate runs").font(.headline)
                ForEach(session.runs) { run in
                    HStack {
                        Circle().fill(run.status.color).frame(width: 8, height: 8)
                        Text(run.type).bold()
                        Text(run.summary).lineLimit(1).foregroundStyle(.secondary)
                        Spacer()
                        Text(run.status.rawValue).font(.caption)
                        if run.tokens > 0 { Text(TokenUsage.compact(run.tokens)).font(.caption).monospacedDigit() }
                    }
                }
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
