import SwiftUI

struct SidebarView: View {
    @ObservedObject var discovery: SessionDiscoveryService
    @ObservedObject var configStore: ConfigStoreService
    @ObservedObject var forge: ForgeService
    @ObservedObject var tabs: EditorTabs
    @ObservedObject var terminals: TerminalTabs
    @ObservedObject var branches: BranchService
    let graph: GraphModel
    @ObservedObject var ui: UIState

    var body: some View {
        let stats = discovery.teammateStats
        // Stacked, not a safe-area inset: the list scrolled under the inset when the waiting block appeared.
        VStack(spacing: 0) {
            SidebarTopBar(ui: ui, sessions: discovery.allSessions, openIDs: Set(terminals.open))
            waitingBlock
            Divider()
            List(selection: $discovery.selectedID) {
                if ui.sidebarMode == .recent { recentContent } else { projectsContent(stats) }
            }
            .listStyle(.sidebar)
        }
        .frame(minWidth: 280)
    }

    @ViewBuilder private func projectsContent(_ stats: [String: TeammateStats]) -> some View {
            let sections = ui.filter.searched(discovery.projectSections)
            if sections.isEmpty && ui.filter.isSearching && discovery.listed == .all {
                Text("No sessions match.").foregroundStyle(.secondary).font(.callout)
            }
            ForEach(sections) { section in
                // The header is an ordinary first row, not a Section header: macOS adds its own hover-only
                // chevron to every section header (and `.collapsible(false)` doesn't remove it here).
                Section {
                    HStack {
                        CollapseToggle(id: section.path, title: section.name.uppercased(), count: section.sessions.count, ui: ui)
                        Spacer()
                        Button {
                            tabs.open(URL(fileURLWithPath: section.path).appendingPathComponent("CLAUDE.md"))
                            ui.showMarkdownPane = true
                        } label: { Image(systemName: "doc.text") }
                            .buttonStyle(.plain).help("Edit \(section.name)/CLAUDE.md")
                        if section.isPinned {
                            Button { discovery.removeProject(path: section.path) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain).help("Remove project section")
                        }
                        Button { discovery.newShell(in: section.path) } label: { Image(systemName: "terminal") }
                            .buttonStyle(.plain).help("New shell in \(section.name)")
                        Button { ui.isolatedProject = section.path } label: { Image(systemName: "lock.shield") }
                            .buttonStyle(.plain).help("New isolated (sandboxed) session in \(section.name)")
                        Button { discovery.createNewSession(in: section.path) } label: { Image(systemName: "plus") }
                            .buttonStyle(.plain).help("New Claude session in \(section.name)")
                    }
                    .sidebarHeaderRow()

                    // A search opens collapsed projects, or its matches would stay hidden.
                    ForEach(ui.isCollapsed(section.path) && !ui.filter.isSearching ? [] : section.sessions) { session in
                        sessionRow(session)
                    }
                }
            }

            loadingRow
            if !ui.filter.isSearching { libraryContent(stats) }
    }

    @ViewBuilder private func libraryContent(_ stats: [String: TeammateStats]) -> some View {
            Section {
                CollapseToggle(id: "TEAMMATES", title: "TEAMMATES", count: teammateNames(stats).count, ui: ui)
                    .sidebarHeaderRow()
                ForEach(ui.isCollapsed("TEAMMATES") ? [] : teammateNames(stats), id: \.self) { name in
                    let agent = configStore.teammates.first { $0.name == name }
                    let s = stats[name] ?? TeammateStats()
                    HStack {
                        Circle().fill(s.status?.color ?? .gray).frame(width: 9, height: 9)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(name)
                            Text(subtitle(agent: agent, stats: s)).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if agent != nil {
                            Button("Spawn") {
                                discovery.createNewSession(in: discovery.currentProject, agentName: name)
                            }
                            .buttonStyle(.bordered).controlSize(.mini)
                        }
                    }
                    .contextMenu {
                        if let agent { Button("Edit Agent Markdown") { open(agent.fileURL) } }
                    }
                }
            }

            ForgeSectionView(forge: forge, discovery: discovery, tabs: tabs, ui: ui)

            Section {
                CollapseToggle(id: "SKILLS", title: "SKILLS & TOOLS", count: configStore.skills.count, ui: ui)
                    .sidebarHeaderRow()
                ForEach(ui.isCollapsed("SKILLS") ? [] : configStore.skills) { skill in
                    Button { open(skill.fileURL) } label: {
                        HStack {
                            Image(systemName: "wand.and.stars").foregroundStyle(.blue)
                            Text("/\(skill.name)")
                            if skill.isProjectScoped { Text("project").font(.caption2).foregroundStyle(.secondary) }
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                }
                if !ui.isCollapsed("SKILLS") {
                    Button { ui.showOrganizer = true } label: {
                        Label("Manage Skills, Agents & MCPs", systemImage: "slider.horizontal.3")
                    }
                }
            }
    }

    /// Pinned above the list so it shows however far you've scrolled, and whatever the search says.
    @ViewBuilder private var waitingBlock: some View {
        let waiting = discovery.allSessions.filter { $0.status == .needsInput }
        if !waiting.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("WAITING FOR YOU · \(waiting.count)").font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(waiting) { session in
                            Button { discovery.selectedID = session.id } label: {
                                SessionRow(session: session, showProject: true)
                                    .padding(4)
                                    .background(session.id == discovery.selectedID ? Color.accentColor.opacity(0.22) : .clear,
                                                in: RoundedRectangle(cornerRadius: 5))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
        }
    }

    /// Every session in one list, newest first, narrowed by the search box and filters.
    @ViewBuilder private var recentContent: some View {
        let openIDs = Set(terminals.open)
        let rows = discovery.allSessions
            .filter { ui.filter.matches($0, openIDs: openIDs) }
            .sorted { $0.lastUpdated > $1.lastUpdated }
        ForEach(rows) { sessionRow($0, showProject: true) }
        loadingRow
        if rows.isEmpty && discovery.listed == .all {
            Text(discovery.allSessions.isEmpty ? "No sessions yet." : "No sessions match.")
                .foregroundStyle(.secondary).font(.callout)
        }
    }

    /// Running sessions are listed at once; reading the ended ones takes a few seconds after launch.
    @ViewBuilder private var loadingRow: some View {
        if discovery.listed != .all {
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Loading sessions…") }
                .foregroundStyle(.secondary).font(.callout)
        }
    }

    private func sessionRow(_ session: ClaudeSession, showProject: Bool = false) -> some View {
        SessionRow(session: session, showProject: showProject)
            .tag(session.id)
            .contextMenu {
                if case .history = session.kind {
                    Button("Resume in Trax") { discovery.resume(session) }
                }
                if case .external = session.kind {
                    Button("Take Over…") { ui.takeoverCandidate = session }
                }
                if case .trax = session.kind {
                    Button("Stop Session", role: .destructive) { discovery.stop(session) }
                }
                if session.nameKey != nil {
                    Button("Rename…") { ui.newName = session.title; ui.renameCandidate = session }
                }
                GraphSessionButton(session: session, graph: graph)
                BranchActions(session: session, branches: branches, discovery: discovery)
                if session.transcriptPath != nil {
                    Button("Export Transcript…") { discovery.exportTranscript(session) }
                }
                if session.isolated && !session.isLive {
                    Button("Discard Sandbox…", role: .destructive) { ui.discardCandidate = session }
                }
            }
    }

    private func open(_ url: URL) {
        tabs.open(url)
        ui.showMarkdownPane = true
    }

    /// Defined agents first, then any subagent types seen in transcripts (e.g. built-in "general-purpose").
    private func teammateNames(_ stats: [String: TeammateStats]) -> [String] {
        let defined = configStore.teammates.map(\.name)
        let extra = stats.keys.filter { !defined.contains($0) }.sorted()
        return defined + extra
    }

    private func subtitle(agent: AgentTeammate?, stats: TeammateStats) -> String {
        var parts = [stats.status?.rawValue ?? "Idle"]
        if stats.active + stats.complete + stats.failed > 0 {
            parts.append("\(stats.active) active / \(stats.complete) done")
            parts.append("\(TokenUsage.compact(stats.tokens)) tok")
        }
        if let agent { parts.append(agent.model) }
        return parts.joined(separator: " · ")
    }
}

extension RunStatus {
    var color: Color {
        switch self { case .active: .green; case .complete: .blue; case .failed: .red }
    }
}

extension View {
    /// Makes a first-row header look like a sidebar section header.
    func sidebarHeaderRow() -> some View {
        self.font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.top, 4)
    }
}

/// A section title with a chevron that is always visible: › when collapsed, rotating to ⌄ when open.
/// Used as an ordinary row (see `sidebarHeaderRow`) so the system's hover-only chevron never appears.
struct CollapseToggle: View {
    let id: String
    let title: String
    let count: Int
    @ObservedObject var ui: UIState

    var body: some View {
        let open = !ui.isCollapsed(id)
        Button { withAnimation(.easeInOut(duration: 0.15)) { ui.toggleSection(id) } } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right").font(.caption.weight(.bold))
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                Text(title)
                if !open { Text("\(count)").foregroundStyle(.tertiary) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(open ? "Collapse \(title.capitalized)" : "Expand \(title.capitalized)")
    }
}

private struct SessionRow: View {
    let session: ClaudeSession
    var showProject = false

    var body: some View {
        HStack(spacing: 8) {
            if session.branch != nil {
                Image(systemName: "arrow.turn.down.right").font(.caption).foregroundStyle(.tertiary)
                    .padding(.leading, showProject ? 0 : CGFloat(max(0, min(session.depth, 6) - 1)) * 14)
            }
            indicator
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title).font(.system(.body, design: .monospaced)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(showProject ? URL(fileURLWithPath: session.projectPath).lastPathComponent : session.gitBranch)
                    badge
                    if session.totalTokens > 0 {
                        Text("\(TokenUsage.compact(session.totalTokens)) tok").help(session.usage.detail)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            if showProject {
                Spacer(minLength: 4)
                Text(compactAge(session.lastUpdated)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    @ViewBuilder private var badge: some View {
        if session.isolated { tag("ISOLATED", .purple) }
        if let b = session.branch {
            tag(b.status == .active ? "BRANCH" : b.status.rawValue.uppercased(), b.status == .abandoned ? .gray : .indigo)
                .help(b.intent.isEmpty ? "Forked from another session" : "Explores: \(b.intent)")
        }
        switch session.kind {
        case .trax: tag(session.isShell ? "SHELL" : "LIVE", session.isShell ? .teal : .green)
        case .external: tag("EXTERNAL", .orange)
        case .history: EmptyView()
        }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.bold()).padding(.horizontal, 4)
            .background(color.opacity(0.2)).clipShape(RoundedRectangle(cornerRadius: 3))
    }

    @ViewBuilder private var indicator: some View {
        switch session.status {
        case .working: Circle().fill(.green).frame(width: 9, height: 9)
        case .needsInput: Circle().fill(.orange).frame(width: 9, height: 9)
        case .idle: Circle().fill(.blue).frame(width: 9, height: 9)
        case .detached: Circle().stroke(.secondary, lineWidth: 1.5).frame(width: 9, height: 9)
        }
    }
}

/// Projects | Recent switch and the search box, plus the filter menu when Recent is showing.
private struct SidebarTopBar: View {
    @ObservedObject var ui: UIState
    let sessions: [ClaudeSession]
    let openIDs: Set<String>

    var body: some View {
        VStack(spacing: 6) {
            Picker("View", selection: $ui.sidebarMode) {
                Label("Projects", systemImage: "folder").tag(SidebarMode.projects)
                Label("Recent", systemImage: "clock").tag(SidebarMode.recent)
            }
            .pickerStyle(.segmented).labelsHidden()

            HStack(spacing: 6) {
                if ui.sidebarMode == .recent { filterMenu }
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search sessions", text: $ui.filter.query).textFieldStyle(.plain)
                    if !ui.filter.query.isEmpty {
                        Button { ui.filter.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.bar)
    }

    private func count(_ status: SessionStatus) -> Int { sessions.filter { $0.status == status }.count }
    private func count(_ tab: TabState) -> Int { sessions.filter { openIDs.contains($0.id) == (tab == .open) }.count }

    private func toggle<T: Hashable>(_ keyPath: WritableKeyPath<SessionFilter, Set<T>>, _ value: T) -> Binding<Bool> {
        Binding(get: { ui.filter[keyPath: keyPath].contains(value) },
                set: { on in
                    if on { ui.filter[keyPath: keyPath].insert(value) } else { ui.filter[keyPath: keyPath].remove(value) }
                })
    }

    private var filterMenu: some View {
        Menu {
            Section("Status") {
                Toggle("Needs input · \(count(.needsInput))", isOn: toggle(\.statuses, .needsInput))
                Toggle("Working · \(count(.working))", isOn: toggle(\.statuses, .working))
                Toggle("Idle · \(count(.idle))", isOn: toggle(\.statuses, .idle))
                Toggle("Not running · \(count(.detached))", isOn: toggle(\.statuses, .detached))
            }
            Section("Tabs") {
                Toggle("Open · \(count(.open))", isOn: toggle(\.tabs, .open))
                Toggle("Closed · \(count(.closed))", isOn: toggle(\.tabs, .closed))
            }
            if ui.filter.isActive {
                Divider()
                Button("Clear filters") { ui.filter.clear() }
            }
        } label: {
            Image(systemName: ui.filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Filter by status and open tabs")
    }
}
