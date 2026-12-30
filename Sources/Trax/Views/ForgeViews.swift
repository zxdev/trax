import SwiftUI

@MainActor
final class ForgeForm: ObservableObject {
    @Published var source = ""
    @Published var error: String?
}

struct ForgeSectionView: View {
    @ObservedObject var forge: ForgeService
    @ObservedObject var discovery: SessionDiscoveryService
    @ObservedObject var tabs: EditorTabs
    @ObservedObject var ui: UIState

    var body: some View {
        Section {
            CollapseToggle(id: "FORGES", title: "FORGES", count: forge.forges.count, ui: ui)
                .sidebarHeaderRow()
            ForEach(ui.isCollapsed("FORGES") ? [] : forge.forges) { f in
                HStack {
                    Image(systemName: f.source == nil ? "folder" : "arrow.triangle.branch").foregroundStyle(.orange)
                    Text(f.name).bold()
                    Spacer()
                    if let busy = forge.busy { ProgressView().controlSize(.mini).help(busy) }
                    if f.source != nil {
                        Button { Task { await forge.pull(f) } } label: { Image(systemName: "arrow.down.circle") }
                            .buttonStyle(.plain).help("Pull latest")
                    }
                    Button { forge.remove(f) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).help(f.source == nil ? "Forget this folder (files are kept)" : "Remove forge and its clone")
                }
                ForEach(forge.items.filter { $0.forge == f.name }) { item in
                    ForgeItemRow(item: item, forge: forge, discovery: discovery, tabs: tabs, ui: ui)
                }
            }
            if !ui.isCollapsed("FORGES") {
                Button { ui.showAddForge = true } label: { Label("Add Forge…", systemImage: "plus.circle") }
                    .buttonStyle(.plain)
            }
        }
    }
}

private struct ForgeItemRow: View {
    let item: ForgeItem
    @ObservedObject var forge: ForgeService
    @ObservedObject var discovery: SessionDiscoveryService
    @ObservedObject var tabs: EditorTabs
    @ObservedObject var ui: UIState

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: item.kind.symbol).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                if !item.description.isEmpty {
                    Text(item.description).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Menu {
                actions
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
        }
        .contentShape(Rectangle())
        .onTapGesture { open() }
        .contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        Button("Open in Editor") { open() }
        if item.kind == .prompt {
            let socket = discovery.selectedSession?.socketPath
            Button("Paste into Selected Session") { paste(into: socket) }.disabled(socket == nil)
        } else {
            Menu("Load into Project") {
                ForEach(discovery.projectSections) { s in
                    Button(s.name) { load(into: s.path) }
                }
            }
            let holders = discovery.projectSections.filter { s in
                forge.loaded(in: s.path).contains { $0.forge == item.forge && $0.kind == item.kind && $0.name == item.name }
            }
            if !holders.isEmpty {
                Menu("Unload from Project") {
                    ForEach(holders) { s in Button(s.name) { unload(from: s.path) } }
                }
            }
        }
    }

    private func open() {
        tabs.open(item.kind == .skill ? item.url.appendingPathComponent("SKILL.md") : item.url)
        ui.showMarkdownPane = true
    }

    private func load(into project: String) {
        Task {
            do { try await forge.install(item, into: project); forge.notice = "Loaded \(item.kind.rawValue) “\(item.name)” into \(URL(fileURLWithPath: project).lastPathComponent)." }
            catch { forge.notice = error.localizedDescription }
        }
    }

    private func unload(from project: String) {
        guard let e = forge.loaded(in: project).first(where: { $0.forge == item.forge && $0.kind == item.kind && $0.name == item.name }) else { return }
        do { try forge.uninstall(e, from: project); forge.notice = "Unloaded “\(item.name)”." }
        catch { forge.notice = error.localizedDescription }
    }

    private func paste(into socket: String?) {
        guard let socket, let text = try? String(contentsOf: item.url, encoding: .utf8) else { return }
        let body = Frontmatter.split(text).1
        forge.notice = UnixSocket.paste(body, toSocket: socket)
            ? "Pasted “\(item.name)” into the session. Review it and press Return."
            : "Couldn't reach the session."
    }
}

struct AddForgeSheet: View {
    @ObservedObject var forge: ForgeService
    @ObservedObject var ui: UIState
    @StateObject private var form = ForgeForm()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Forge").font(.title3.bold())
            Text("A git repository with agents/, skills/, instructions/ and prompts/ folders. Paste a clone URL, or choose a folder on disk to use in place.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("https://github.com/you/forge.git  or  ~/path/to/folder", text: $form.source)
                .textFieldStyle(.roundedBorder)
            Text("Forge content is instructions and scripts that Claude will act on. Only add repositories you trust.")
                .font(.caption).foregroundStyle(.orange)
            if let e = form.error { Text(e).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Choose Folder…") {
                    if let u = chooseFolder() { form.source = u.path }
                }
                Spacer()
                Button("Cancel") { ui.showAddForge = false }
                Button("Add") {
                    Task {
                        do { try await forge.add(source: form.source); form.source = ""; form.error = nil; ui.showAddForge = false }
                        catch { form.error = error.localizedDescription }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(form.source.trimmingCharacters(in: .whitespaces).isEmpty || forge.busy != nil)
            }
        }
        .padding(20).frame(width: 520)
    }
}
