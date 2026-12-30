import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class EditorDoc: ObservableObject, @MainActor Identifiable {
    let url: URL
    @Published var text: String
    @Published var isDirty = false
    var id: URL { url }
    var name: String { url.lastPathComponent }

    /// What was last read from or written to the file; nil while there is none.
    private var onDisk: String?

    init(url: URL) throws {
        self.url = url
        // A file that doesn't exist yet (e.g. a project's CLAUDE.md) opens empty; saving creates it.
        let found = try TextFile.read(url)
        onDisk = found
        text = found ?? ""
    }

    /// Picks up what Claude or a forge wrote since. Edits of your own are never replaced.
    func reload() {
        guard !isDirty, let found = try? TextFile.read(url), found != text else { return }
        onDisk = found
        text = found
    }

    @discardableResult
    func save(overwriting confirm: @MainActor (String) -> Bool = EditorDoc.askToOverwrite) -> Bool {
        do {
            let found = try TextFile.read(url)
            if !isDirty, found != nil { reload(); return true }       // nothing of yours to write
            if found != onDisk, found != nil, found != text, !confirm(name) { return false }
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try TextFile.write(text, to: url)
            onDisk = text
            isDirty = false
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    static func askToOverwrite(_ name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "\(name) has changed on disk"
        alert.informativeText = "Something else wrote to it since you opened it. Overwriting discards those changes."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Overwrite").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// What the editor pane shows of a Markdown file.
enum EditorMode: String, CaseIterable {
    case edit = "Edit", split = "Split", preview = "Preview"

    var icon: String {
        switch self { case .edit: "pencil"; case .split: "rectangle.split.2x1"; case .preview: "eye" }
    }
}

@MainActor
final class EditorTabs: ObservableObject {
    @Published var docs: [EditorDoc] = []
    @Published var activeID: URL?
    @Published var mode: EditorMode { didSet { defaults.set(mode.rawValue, forKey: "trax.editorMode") } }
    private let defaults: UserDefaults
    /// Brings the editor pane into view; set by the window that owns it.
    var reveal: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = defaults.string(forKey: "trax.editorMode").flatMap(EditorMode.init) ?? .edit
    }

    var active: EditorDoc? { docs.first { $0.id == activeID } }

    /// "CLAUDE.md", or "projA/CLAUDE.md" when another open tab has the same file name.
    func label(for doc: EditorDoc) -> String {
        guard docs.contains(where: { $0.id != doc.id && $0.name == doc.name }) else { return doc.name }
        return doc.url.deletingLastPathComponent().lastPathComponent + "/" + doc.name
    }

    func open(_ url: URL) {
        let url = url.standardizedFileURL
        if let doc = docs.first(where: { $0.url == url }) { doc.reload() }
        else {
            do { docs.append(try EditorDoc(url: url)) }
            catch { NSAlert(error: error).runModal(); return }
        }
        activeID = url
    }

    /// False if the user cancels, or wants to save and it fails.
    private func mayDiscard(_ doc: EditorDoc) -> Bool {
        guard doc.isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to \(label(for: doc))?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return doc.save()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    /// Before quitting: asks about every unsaved document.
    func mayQuit() -> Bool { docs.allSatisfy(mayDiscard) }

    func close(_ doc: EditorDoc) {
        guard mayDiscard(doc) else { return }
        guard let i = docs.firstIndex(where: { $0.id == doc.id }) else { return }
        docs.remove(at: i)
        if activeID == doc.id { activeID = docs.isEmpty ? nil : docs[min(i, docs.count - 1)].id }
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.plainText, .text, .sourceCode, .json, .yaml]
        if panel.runModal() == .OK { panel.urls.forEach(open) }
    }
}

struct MarkdownEditorView: View {
    @ObservedObject var tabs: EditorTabs
    var fontSize: Double = 13
    var showGraph: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()
            if let doc = tabs.active {
                DocEditor(doc: doc, mode: MarkdownHTML.canPreview(doc.url) ? tabs.mode : .edit, fontSize: fontSize, openFile: tabs.open)
                    .id(doc.id)
            } else {
                ContentUnavailableView(
                    "No Document Open", systemImage: "doc.text",
                    description: Text("Open CLAUDE.md, a skill, an agent or any text file from the sidebar, or use Open."))
            }
        }
    }

    private var tabBar: some View {
        VStack(spacing: 0) {
            if !tabs.docs.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 1) {
                    ForEach(tabs.docs) { doc in
                        TabButton(doc: doc, label: tabs.label(for: doc), isActive: doc.id == tabs.activeID,
                                  select: { tabs.activeID = doc.id },
                                  close: { tabs.close(doc) })
                    }
                }
                .padding(.horizontal, 6)
            }
            .frame(height: 34)
            }
            HStack {
                Button("Open…") { tabs.openPanel() }
                ViewThatFits(in: .horizontal) { modePicker(icons: false); modePicker(icons: true) }
                    .disabled(tabs.active.map { !MarkdownHTML.canPreview($0.url) } ?? true)
                Button("Graph") { showGraph() }
                    .help("Map the related concepts in this document's folder (⌃⌘G)")
                Spacer()
                Button("Save") { tabs.active?.save() }   // Cmd+S is the File ▸ Save menu command
                    .disabled(tabs.active == nil)
            }
            .padding(.horizontal, 6).padding(.bottom, 6)
        }
        .background(.bar)
    }

    private func modePicker(icons: Bool) -> some View {
        Picker("View", selection: $tabs.mode) {
            ForEach(EditorMode.allCases, id: \.self) { mode in
                if icons { Image(systemName: mode.icon).accessibilityLabel(mode.rawValue) } else { Text(mode.rawValue) }
            }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .help("Show the Markdown, the formatted page, or both side by side")
    }
}

private struct TabButton: View {
    @ObservedObject var doc: EditorDoc
    let label: String
    let isActive: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(label).lineLimit(1)
            if doc.isDirty { Circle().fill(.orange).frame(width: 7, height: 7) }
            Button(action: close) { Image(systemName: "xmark").font(.caption2) }
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(isActive ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .help(doc.url.path)
    }
}

private struct DocEditor: View {
    @ObservedObject var doc: EditorDoc
    let mode: EditorMode
    let fontSize: Double
    let openFile: (URL) -> Void

    var body: some View {
        Group {
            switch mode {
            case .edit: source
            case .preview: preview
            case .split: HSplitView {
                source.frame(minWidth: 160, maxWidth: .infinity, maxHeight: .infinity)
                preview.frame(minWidth: 160, maxWidth: .infinity, maxHeight: .infinity)
            }
            }
        }
        .onAppear { doc.reload() }
    }

    private var source: some View {
        TextEditor(text: Binding(
            get: { doc.text },
            set: { if $0 != doc.text { doc.text = $0; doc.isDirty = true } }))
            .font(.system(size: fontSize, design: .monospaced))
            .padding(6)
    }

    private var preview: some View {
        MarkdownPreview(text: doc.text, file: doc.url, fontSize: fontSize, openFile: openFile)
    }
}
