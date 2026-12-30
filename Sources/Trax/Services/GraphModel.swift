import Foundation
import Combine

/// Pan and zoom of the map. Positions are in layout units; zoom 1 fits the whole map in the window.
struct GraphViewport: Equatable {
    var zoom = 1.0
    var pan = CGSize.zero

    static let zoomRange = 0.3...12.0

    struct Frame: Equatable {
        var scale: Double, origin: SIMD2<Double>      // where layout (0, 0) lands
        func place(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: origin.x + p.x * scale, y: origin.y + p.y * scale) }
        func unplace(_ p: CGPoint) -> SIMD2<Double> { SIMD2((p.x - origin.x) / scale, (p.y - origin.y) / scale) }
    }

    func frame(for at: [SIMD2<Double>], in size: CGSize) -> Frame {
        guard let first = at.first else { return Frame(scale: 1, origin: .zero) }
        var lo = first, hi = first
        for p in at { lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) }
        let fit = min(max(size.width - 140, 50) / max(hi.x - lo.x, 1), max(size.height - 90, 50) / max(hi.y - lo.y, 1), 2.5)
        let scale = fit * zoom, mid = (lo + hi) / 2
        return Frame(scale: scale, origin: SIMD2(size.width / 2 + pan.width - mid.x * scale, size.height / 2 + pan.height - mid.y * scale))
    }

    /// Zooms so that whatever is under `point` stays there.
    mutating func zoom(by factor: Double, around point: CGPoint, in size: CGSize) {
        let new = min(max(zoom * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound), f = new / zoom
        let dx = point.x - size.width / 2, dy = point.y - size.height / 2
        pan = CGSize(width: dx - (dx - pan.width) * f, height: dy - (dy - pan.height) * f)
        zoom = new
    }
}

/// The part of the map that changes with every movement of the pointer. Kept apart from `GraphModel` so that panning
/// redraws only the canvas, not the side list.
@MainActor
final class GraphMap: ObservableObject {
    @Published var positions: [SIMD2<Double>] = []      // one per graph.nodes
    @Published var viewport = GraphViewport()
    @Published var hover: Int?                          // position in graph.nodes

    /// For gestures; not published, as nothing is drawn from them.
    var canvasSize = CGSize.zero
    var pointer: CGPoint?

    func move(_ node: Int, to p: SIMD2<Double>) { if positions.indices.contains(node) { positions[node] = p } }
    func clear() { positions = []; viewport = GraphViewport(); hover = nil }
}

enum GraphSource: Hashable, Sendable {
    case folder(URL)
    case claude(ClaudeScope)
}

@MainActor
final class GraphModel: ObservableObject {
    let map = GraphMap()
    @Published private(set) var source: GraphSource?
    /// Projects that have Claude sessions, for the menu. Known once sessions or memories have been read.
    @Published private(set) var projects: [String] = []
    @Published private(set) var notice: String?
    @Published private(set) var index: ConceptIndex?
    @Published private(set) var graph = ConceptGraph()
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var skipped = 0
    @Published private(set) var selection: Int?         // a term or note number, depending on `mode`
    @Published var query = ""
    @Published var mode = GraphMode.concepts { didSet { if mode != oldValue { selection = nil; startOver() } } }
    @Published var limit = 80.0 { didSet { if limit != oldValue { redraw() } } }

    /// Things the user has hidden: "word:listing", "note:/path/to/file.md". Remembered.
    @Published private(set) var hidden: Set<String> {
        didSet { defaults.set(hidden.sorted(), forKey: "trax.graph.hidden") }
    }

    /// Supplied by the main window: which sessions are forks, and the stored secrets, so that none turns up as a "concept".
    var branchIndex: (() -> BranchIndex)?
    var allSecretValues: (() throws -> [String: String])?

    private let claude: ClaudeNotes
    private var wanted: String?                         // a session to select once it has been read
    private let defaults: UserDefaults
    private var reading: Task<Void, Never>?, drawing: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.defaults = defaults
        claude = ClaudeNotes(home: home)
        hidden = Set(defaults.stringArray(forKey: "trax.graph.hidden") ?? [])
    }

    // MARK: what is shown

    var folder: URL? { if case .folder(let u) = source { return u } else { return nil } }
    var scope: ClaudeScope? { if case .claude(let s) = source { return s } else { return nil } }

    var title: String {
        switch source {
        case nil: "Choose What to Map"
        case .folder(let u): u.lastPathComponent
        case .claude(let s): Self.name(s) + (s.project.map { " · " + URL(fileURLWithPath: $0).lastPathComponent } ?? "")
        }
    }
    static func name(_ s: ClaudeScope) -> String { s.sessions && s.memories ? "Sessions and Memories" : s.sessions ? "Sessions" : "Memories" }

    /// "Notes" by the name that fits what is shown.
    func label(_ mode: GraphMode) -> String {
        guard mode == .notes, let scope else { return mode.rawValue }
        return Self.name(scope)
    }

    /// Your home folder or a whole disk would take minutes, and macOS would ask about every protected folder on the way.
    nonisolated static func isTooBroad(_ folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let f = folder.standardizedFileURL.path, h = home.standardizedFileURL.path
        return f == "/" || f == "/Users" || f == "/Volumes" || f == h || h.hasPrefix(f + "/")
    }

    /// Shows the notes in the document's folder, unless they're already part of what is shown.
    func show(document: URL?) {
        guard let document else { return }
        let dir = document.standardizedFileURL.deletingLastPathComponent()
        if let folder = self.folder, index != nil || busy, (dir.path + "/").hasPrefix(folder.path + "/") { return }
        open(.folder(dir))
    }

    /// Opens the map of everything Claude has on record, with this session selected.
    func show(session id: String) {
        if let scope, scope.sessions, scope.project == nil, let index, !busy, let i = Self.find(session: id, in: index) {
            mode = .notes; select(i, reveal: true)
            reload()                                    // it may have said more since
        } else {
            open(.claude(ClaudeScope()))
            wanted = id
        }
    }

    private static func find(session id: String, in index: ConceptIndex) -> Int? {
        index.notes.firstIndex { if case .session(id, _, _) = $0.kind { return true } else { return false } }
    }

    func open(_ new: GraphSource) {
        reading?.cancel(); drawing?.cancel()
        source = new; index = nil; graph = ConceptGraph(); map.clear(); selection = nil; wanted = nil
        skipped = 0; message = nil; notice = nil; busy = false
        if let folder, Self.isTooBroad(folder) {
            message = "“\(folder.path)” is too broad to map. Choose a folder of notes inside it."
            return
        }
        read(new)
    }

    /// Reads the folder again, keeping the selection if it's still there.
    func reload() { if let source, folder.map({ !Self.isTooBroad($0) }) ?? true { read(source) } }

    private func read(_ source: GraphSource) {
        reading?.cancel()
        busy = true; notice = nil; message = nil
        let claude = claude, branches = branchIndex?() ?? BranchIndex()
        let secrets: [String: String]
        do { secrets = scope == nil ? [:] : try allSecretValues?() ?? [:] } catch {
            // Without the stored values, a secret could turn up as a "concept".
            index = nil; selection = nil; graph = ConceptGraph(); map.clear(); wanted = nil
            busy = false; message = error.localizedDescription
            return
        }
        let work = Task.detached(priority: .userInitiated) { () -> (ConceptIndex, Int, [String]?) in
            switch source {
            case .folder(let url):
                let found = ConceptIndex.markdownFiles(in: url)
                return (ConceptIndex(ConceptIndex.read(found.files)), found.skipped, nil)
            case .claude(let scope):
                let found = claude.read(scope, branches: branches, redacting: secrets)
                return (ConceptIndex(found.sources), found.skipped, found.projects)
            }
        }
        reading = Task {
            let (new, skipped, projects) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            let concept = mode == .concepts ? selection.map(name(of:)) : nil
            let note = mode == .notes ? selection.flatMap { index?.notes[$0].url } : nil
            selection = nil
            index = new; self.skipped = skipped; busy = false
            if let projects { self.projects = projects }
            if new.notes.isEmpty {
                graph = ConceptGraph(); map.clear(); wanted = nil
                message = scope == nil ? "There are no Markdown files in this folder." : "Claude Code has nothing on record here yet."
                return
            }
            if let id = wanted {
                wanted = nil
                mode = .notes                           // before selecting: changing it clears the selection
                selection = Self.find(session: id, in: new)
                if selection == nil { notice = "That session has nothing of its own to compare yet, or isn't among the newest \(ClaudeNotes.maxSessions)." }
            } else {
                selection = concept.flatMap { w in new.terms.firstIndex { $0.label == w } } ?? note.flatMap { u in new.notes.firstIndex { $0.url == u } }
            }
            startOver()
        }
    }

    // MARK: drawing

    private func startOver() { graph = ConceptGraph(); map.clear(); redraw() }

    private func redraw() {
        guard let index else { return }
        drawing?.cancel()
        let mode = mode, limit = Int(limit), including = selection, hiding = hiddenIDs(mode)
        let start = Dictionary(zip(graph.nodes.map(\.id), map.positions), uniquingKeysWith: { a, _ in a })
        let work = Task.detached(priority: .userInitiated) { () -> (ConceptGraph, [SIMD2<Double>]) in
            let g = index.graph(mode, limit: limit, including: including, hiding: hiding)
            return (g, GraphLayout.positions(for: g, start: start))
        }
        drawing = Task {
            let (g, at) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            map.hover = nil; graph = g; map.positions = at
        }
    }

    // MARK: selecting

    func name(of id: Int) -> String { mode == .concepts ? index?.terms[id].label ?? "" : index?.notes[id].name ?? "" }

    /// Selects a term or note by number. One that isn't on the map is added, along with its closest neighbours.
    func select(_ id: Int?, reveal: Bool = false) {
        selection = id
        guard let id else { return }
        guard let i = graph.nodes.firstIndex(where: { $0.id == id }) else { redraw(); return }
        let size = map.canvasSize
        if reveal, size.width > 0, map.positions.indices.contains(i) {
            let p = map.viewport.frame(for: map.positions, in: size).place(map.positions[i])
            // Only move the map if the node is out of view.
            if !CGRect(origin: .zero, size: size).insetBy(dx: 40, dy: 40).contains(p) {
                map.viewport.pan.width += size.width / 2 - p.x; map.viewport.pan.height += size.height / 2 - p.y
            }
        }
    }

    /// From a note's list of concepts, or a passage's note, to the other view.
    func jump(to mode: GraphMode, _ id: Int) { self.mode = mode; select(id) }

    func selectBestMatch() { if let first = matches().first { select(first, reveal: true) } }

    /// What the side list shows when nothing is selected.
    func matches() -> [Int] {
        guard let index else { return [] }
        if mode == .concepts { return index.search(query, hiding: query.isEmpty ? hiddenIDs(.concepts) : []) }
        let q = query.trimmingCharacters(in: .whitespaces)
        let out = hiddenIDs(.notes)
        return index.notes.indices.filter { q.isEmpty ? !out.contains($0) : index.notes[$0].name.localizedCaseInsensitiveContains(q) }
    }

    // MARK: hiding

    private func hiddenKey(_ id: Int) -> String? {
        guard let index else { return nil }
        return mode == .concepts ? "word:" + index.terms[id].label.lowercased() : "note:" + index.notes[id].url.path
    }

    func hiddenIDs(_ mode: GraphMode) -> Set<Int> {
        guard let index, !hidden.isEmpty else { return [] }
        return mode == .concepts
            ? Set(index.terms.indices.filter { hidden.contains("word:" + index.terms[$0].label.lowercased()) })
            : Set(index.notes.indices.filter { hidden.contains("note:" + index.notes[$0].url.path) })
    }

    func hide(_ id: Int) {
        guard let k = hiddenKey(id) else { return }
        hidden.insert(k); selection = nil; redraw()
    }

    /// Brings back what is hidden in the current view of this folder; other folders keep theirs.
    func unhideAll() {
        guard let index else { return }
        for i in hiddenIDs(mode) { hidden.remove(mode == .concepts ? "word:" + index.terms[i].label.lowercased() : "note:" + index.notes[i].url.path) }
        redraw()
    }
}
