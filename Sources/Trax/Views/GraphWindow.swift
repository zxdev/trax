import SwiftUI
import AppKit

/// A map of the concepts in a folder of Markdown or in Claude's sessions and memories, or of those notes themselves. Lives in its own window, beside the editor.
struct GraphWindowView: View {
    static let id = "graph", title = "Graph"

    @ObservedObject var model: GraphModel
    let openNote: (ConceptIndex.Note) -> Void

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            HSplitView {
                map.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                GraphInspector(model: model, openNote: openNote)
                    .frame(minWidth: 240, idealWidth: 300, maxWidth: 420, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 760, minHeight: 460)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Menu {
                Section("Claude") {
                    ForEach(scopes, id: \.self) { s in Button(GraphModel.name(s)) { model.open(.claude(s)) } }
                }
                if let scope = model.scope, !model.projects.isEmpty {
                    Menu("Project") {
                        Button("All Projects") { narrow(scope, to: nil) }
                        Divider()
                        ForEach(model.projects, id: \.self) { p in
                            Button(URL(fileURLWithPath: p).lastPathComponent) { narrow(scope, to: p) }
                        }
                    }
                }
                Divider()
                Button("Choose Folder…") { pickFolder() }
                if let up = model.folder?.deletingLastPathComponent(), !GraphModel.isTooBroad(up) {
                    Button("Widen to “\(up.lastPathComponent)”") { model.open(.folder(up)) }
                }
            } label: { Label(model.title, systemImage: model.scope == nil ? "folder" : "bubble.left.and.bubble.right") }
                .fixedSize().help(model.folder?.path ?? model.scope?.project ?? "What to map: Claude's sessions and memories, or a folder of Markdown")
            Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
                .disabled(model.index == nil || model.busy).help("Read the files again (uses saved text)")
            Picker("Show", selection: $model.mode) { ForEach(GraphMode.allCases) { Text(model.label($0)).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("Concepts: words and phrases that occur together. The other view: whole notes, sessions or memories that are linked or share vocabulary.")
            TextField("Find", text: $model.query).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                .onSubmit { model.selectBestMatch() }
            Spacer(minLength: 0)
            Slider(value: $model.limit, in: 20...200, step: 10).frame(width: 110).help("How many to draw: \(Int(model.limit))")
            Text("\(model.graph.nodes.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Button { zoom(1 / 1.3) } label: { Image(systemName: "minus.magnifyingglass") }.help("Zoom out")
            Button { zoom(1.3) } label: { Image(systemName: "plus.magnifyingglass") }.help("Zoom in")
            Button("Fit") { model.map.viewport = GraphViewport() }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(.bar)
    }

    @ViewBuilder private var map: some View {
        if let m = model.message {
            ContentUnavailableView("Nothing to Map", systemImage: "point.3.connected.trianglepath.dotted", description: Text(m))
        } else if model.source == nil {
            ContentUnavailableView("Nothing Chosen", systemImage: "point.3.connected.trianglepath.dotted",
                                   description: Text("Use the menu above to map Claude's sessions and memories, or a folder of Markdown."))
        } else if model.index == nil {
            VStack(spacing: 8) { ProgressView(); Text(model.scope == nil ? "Reading notes…" : "Reading what Claude has on record…").foregroundStyle(.secondary) }
        } else if model.index?.terms.isEmpty == true && model.mode == .concepts {
            ContentUnavailableView("Not Enough Text", systemImage: "point.3.connected.trianglepath.dotted",
                                   description: Text("No word or phrase recurs often enough here to map."))
        } else {
            GraphCanvas(model: model, map: model.map, openNote: openNote)
        }
    }

    private var scopes: [ClaudeScope] {
        [ClaudeScope(), ClaudeScope(memories: false), ClaudeScope(sessions: false)]
            .map { var s = $0; s.project = model.scope?.project; return s }
    }

    private func narrow(_ scope: ClaudeScope, to project: String?) {
        var s = scope
        s.project = project
        model.open(.claude(s))
    }

    private func zoom(_ f: Double) {
        let s = model.map.canvasSize
        model.map.viewport.zoom(by: f, around: CGPoint(x: s.width / 2, y: s.height / 2), in: s)
    }

    private func pickFolder() {
        if let url = chooseFolder(prompt: "Map") { model.open(.folder(url)) }
    }
}

// MARK: - The map

/// What the pointer is dragging, and the scroll-wheel hook. A class because the package avoids @State (see architecture.md).
@MainActor
private final class GraphPointer: ObservableObject {
    enum Drag { case node(Int), map(CGSize) }
    var drag: Drag?
    var pinchFrom: Double?
    var monitor: Any?
}

private struct GraphCanvas: View {
    @ObservedObject var model: GraphModel
    @ObservedObject var map: GraphMap
    let openNote: (ConceptIndex.Note) -> Void
    @StateObject private var pointer = GraphPointer()

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in draw(ctx, size) }
                .background(Color(nsColor: .textBackgroundColor))
                .contentShape(Rectangle())
                .onTapGesture { tap($0, geo.size) }
                .gesture(drag(geo.size))
                .simultaneousGesture(pinch(geo.size))
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        map.pointer = p
                        let n = node(at: p, geo.size)
                        if n != map.hover { map.hover = n }
                    case .ended:
                        map.pointer = nil
                        if map.hover != nil { map.hover = nil }
                    }
                }
                .onAppear { map.canvasSize = geo.size; watchScrolling() }
                .onChange(of: geo.size) { _, s in map.canvasSize = s }
                .onDisappear {
                    if let m = pointer.monitor { NSEvent.removeMonitor(m) }
                    pointer.monitor = nil; map.pointer = nil
                }
                .accessibilityLabel("Graph of \(model.graph.nodes.count) \(model.mode.rawValue.lowercased()). The list beside it has the same items.")
        }
    }

    // MARK: drawing

    private func radius(_ n: GraphNode, _ largest: Double) -> Double { 4 + 9 * (n.weight / max(largest, 1)).squareRoot() }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let g = model.graph, at = map.positions
        guard at.count == g.nodes.count, !at.isEmpty else { return }
        let f = map.viewport.frame(for: at, in: size), p = at.map(f.place), largest = g.nodes.map(\.weight).max() ?? 1

        // Pointing at a node, or selecting one, brings it and its neighbours forward and lets the rest recede.
        let selected = model.selection.flatMap { s in g.nodes.firstIndex { $0.id == s } }
        let focus = map.hover.flatMap { g.nodes.indices.contains($0) ? $0 : nil } ?? selected
        var near = Set<Int>()
        if let focus { near.insert(focus); for e in g.edges { if e.a == focus { near.insert(e.b) } else if e.b == focus { near.insert(e.a) } } }
        let q = model.query.trimmingCharacters(in: .whitespaces)
        func lit(_ i: Int) -> Bool {
            if focus != nil { return near.contains(i) }
            return q.isEmpty || g.nodes[i].label.localizedCaseInsensitiveContains(q)
        }

        for e in g.edges {
            var line = Path()
            line.move(to: p[e.a]); line.addLine(to: p[e.b])
            let mine = focus != nil && (e.a == focus || e.b == focus)
            let faint = focus == nil && q.isEmpty ? 0.12 + 0.35 * e.strength : 0.07
            // Solid: the author linked them. Dashed, among notes: only the vocabulary is shared.
            let dash: [CGFloat] = model.mode == .notes && !e.isLink ? [4, 3] : []
            ctx.stroke(line, with: .color(mine ? .accentColor.opacity(0.75) : .primary.opacity(faint)),
                       style: StrokeStyle(lineWidth: mine ? 1.8 : 1, dash: dash))
        }
        for i in g.nodes.indices {
            let r = radius(g.nodes[i], largest), box = CGRect(x: p[i].x - r, y: p[i].y - r, width: 2 * r, height: 2 * r)
            // Memories are square, sessions and files round. A shape, not a colour: see the note on colour in architecture.md.
            let square = model.mode == .notes && model.index?.notes[g.nodes[i].id].kind == .memory
            func outline(_ grow: CGFloat) -> Path {
                let b = box.insetBy(dx: -grow, dy: -grow)
                return square ? Path(roundedRect: b.insetBy(dx: r * 0.12, dy: r * 0.12), cornerRadius: 2.5) : Path(ellipseIn: b)
            }
            ctx.fill(outline(2), with: .color(Color(nsColor: .textBackgroundColor)))
            let isFocus = i == focus || i == selected
            ctx.fill(outline(0), with: .color(isFocus ? .accentColor : .primary.opacity(lit(i) ? 0.55 : 0.15)))
            if i == selected { ctx.stroke(outline(4), with: .color(.accentColor), lineWidth: 1.5) }
        }

        // Names, most important first. One that would cover another is left out; zooming in makes room for it.
        var taken: [CGRect] = []
        let order = g.nodes.indices.sorted { a, b in
            func rank(_ i: Int) -> (Int, Double) { (i == focus || i == selected ? 2 : focus != nil && near.contains(i) ? 1 : 0, g.nodes[i].weight) }
            return rank(a) > rank(b)
        }
        for i in order where lit(i) || i == selected {
            let r = radius(g.nodes[i], largest), strong = i == focus || i == selected
            guard p[i].x > -80, p[i].y > -20, p[i].x < size.width + 80, p[i].y < size.height + 20 else { continue }
            let name = g.nodes[i].label
            let text = ctx.resolve(Text(name.count > 34 ? String(name.prefix(33)) + "…" : name)
                .font(.system(size: 11, weight: strong ? .semibold : .regular)).foregroundColor(.primary))
            let s = text.measure(in: CGSize(width: 400, height: 40)), top = CGPoint(x: p[i].x, y: p[i].y + r + 3)
            let box = CGRect(x: top.x - s.width / 2, y: top.y, width: s.width, height: s.height)
            if !strong, taken.contains(where: { $0.intersects(box) }) { continue }
            taken.append(box.insetBy(dx: -3, dy: -1))
            ctx.draw(text, at: top, anchor: .top)
        }
    }

    // MARK: pointer

    private func node(at point: CGPoint, _ size: CGSize) -> Int? {
        let at = map.positions, g = model.graph
        guard at.count == g.nodes.count, !at.isEmpty else { return nil }
        let f = map.viewport.frame(for: at, in: size), largest = g.nodes.map(\.weight).max() ?? 1
        var best: (Int, Double)?
        for i in at.indices {
            let p = f.place(at[i]), d = Double(hypot(p.x - point.x, p.y - point.y))
            if d <= radius(g.nodes[i], largest) + 6, d < best?.1 ?? .infinity { best = (i, d) }
        }
        return best?.0
    }

    private func tap(_ point: CGPoint, _ size: CGSize) {
        guard let i = node(at: point, size) else { model.select(nil); return }
        let id = model.graph.nodes[i].id
        if model.mode == .notes, NSApp.currentEvent?.clickCount == 2, let note = model.index?.notes[id] { openNote(note) }
        model.select(id)
    }

    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { v in
                if pointer.drag == nil { pointer.drag = node(at: v.startLocation, size).map { .node($0) } ?? .map(map.viewport.pan) }
                switch pointer.drag {
                case .node(let i): map.move(i, to: map.viewport.frame(for: map.positions, in: size).unplace(v.location))
                case .map(let from): map.viewport.pan = CGSize(width: from.width + v.translation.width, height: from.height + v.translation.height)
                case nil: break
                }
            }
            .onEnded { _ in pointer.drag = nil }
    }

    private func pinch(_ size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { v in
                let from = pointer.pinchFrom ?? map.viewport.zoom
                pointer.pinchFrom = from
                map.viewport.zoom(by: from * v.magnification / map.viewport.zoom, around: v.startLocation, in: size)
            }
            .onEnded { _ in pointer.pinchFrom = nil }
    }

    /// SwiftUI has no scroll-wheel gesture. A wheel (or ⌘-scroll) zooms at the pointer; two fingers on a trackpad pan.
    private func watchScrolling() {
        guard pointer.monitor == nil else { return }
        pointer.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [map] event in
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            let pans = event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command)
            let speed = event.hasPreciseScrollingDeltas ? 0.01 : 0.1
            let used = MainActor.assumeIsolated { () -> Bool in
                guard let p = map.pointer else { return false }       // not over the map
                if pans { map.viewport.pan.width += dx; map.viewport.pan.height += dy }
                else { map.viewport.zoom(by: exp(Double(dy) * speed), around: p, in: map.canvasSize) }
                return true
            }
            return used ? nil : event
        }
    }
}

// MARK: - The side list

/// Everything on the map in words: all concepts or notes, or what the selected one is related to and why.
private struct GraphInspector: View {
    @ObservedObject var model: GraphModel
    let openNote: (ConceptIndex.Note) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if let index = model.index {
                    if let id = model.selection {
                        if model.mode == .concepts { concept(index, id) } else { note(index, id) }
                    } else { overview(index) }
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func overview(_ index: ConceptIndex) -> some View {
        Text("\(count(index)), \(index.terms.count) concepts").font(.headline)
        if let n = model.notice { Text(n).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        if model.skipped > 0 {
            Text(model.scope == nil ? "\(model.skipped) files were left out (over 1 MB, or past the first \(ConceptIndex.maxNotes))."
                                    : "\(model.skipped) older sessions were left out (the newest \(ClaudeNotes.maxSessions) are read).")
                .font(.caption).foregroundStyle(.orange)
        }
        let out = model.hiddenIDs(model.mode).count
        if out > 0 { HStack { Text("\(out) hidden").font(.caption).foregroundStyle(.secondary); Button("Show Again") { model.unhideAll() }.controlSize(.small) } }
        let found = model.matches()
        ForEach(found.prefix(200), id: \.self) { i in
            if model.mode == .concepts { row(index.terms[i].label, "\(index.terms[i].passages.count)") { model.select(i, reveal: true) } }
            else { row(index.notes[i].name, trailing(index.notes[i])) { model.select(i, reveal: true) } }
        }
        if found.isEmpty { Text("No match.").foregroundStyle(.secondary) }
    }

    @ViewBuilder private func concept(_ index: ConceptIndex, _ id: Int) -> some View {
        let t = index.terms[id]
        header(t.label, "\(t.passages.count) passages in \(t.notes) \(noun(t.notes))", id)
        let related = index.related(toTerm: id, hiding: model.hiddenIDs(.concepts))
        Text("Related concepts").font(.subheadline.bold()).padding(.top, 6)
        if related.isEmpty { Text("Nothing occurs with it more than chance would explain.").font(.callout).foregroundStyle(.secondary) }
        ForEach(related) { r in
            row(index.terms[r.id].label, "\(r.count) together") { model.select(r.id, reveal: true) }
        }
        Text("Passages").font(.subheadline.bold()).padding(.top, 6)
        ForEach(index.passages(ofTerm: id), id: \.self) { p in
            let n = index.notes[index.passageNote[p]]
            VStack(alignment: .leading, spacing: 2) {
                Button(n.name) { openNote(n) }.buttonStyle(.link).lineLimit(1).help(about(n))
                Text(index.passageText[p]).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 4)
        }
    }

    @ViewBuilder private func note(_ index: ConceptIndex, _ id: Int) -> some View {
        let n = index.notes[id], related = index.related(toNote: id).filter { !model.hiddenIDs(.notes).contains($0.id) }
        header(n.name, about(n), id)
        Button(n.kind.isSession ? "Go to Session" : "Open in Editor") { openNote(n) }
        group("Linked", related.filter(\.isLink), index, from: n)
        group("Similar, not linked", related.filter { !$0.isLink }, index, from: n)
        if related.isEmpty { Text("No links, and nothing else shares enough of its vocabulary.").font(.callout).foregroundStyle(.secondary) }
        let terms = index.topTerms(ofNote: id)
        if !terms.isEmpty { Text("What sets it apart").font(.subheadline.bold()).padding(.top, 6) }
        ForEach(terms, id: \.self) { t in row(index.terms[t].label, nil) { model.jump(to: .concepts, t) } }
    }

    @ViewBuilder private func group(_ title: String, _ related: [Related], _ index: ConceptIndex, from n: ConceptIndex.Note) -> some View {
        if !related.isEmpty {
            Text(title).font(.subheadline.bold()).padding(.top, 6)
            ForEach(related) { r in
                let other = index.notes[r.id], both = r.shared.map { index.terms[$0].label }.joined(separator: ", ")
                let why = [r.isLink ? Self.link(n.kind, other.kind) : nil, both.isEmpty ? nil : "Both: " + both].compactMap { $0 }
                row(other.name, trailing(other), why.isEmpty ? nil : why.joined(separator: " · ")) {
                    model.select(r.id, reveal: true)
                }
            }
        }
    }

    // MARK: wording

    /// Why two of Claude's records are joined. Two files need no explanation: someone wrote the link.
    private static func link(_ a: ConceptIndex.Kind, _ b: ConceptIndex.Kind) -> String? {
        switch (a.isSession, b.isSession) {
        case (true, true): "One was forked from the other"
        case (true, false): "Written in this session"
        case (false, true): "The session that wrote this"
        case (false, false): nil
        }
    }

    private func about(_ n: ConceptIndex.Note) -> String {
        guard case .session(_, let project, let date) = n.kind else { return n.url.path }
        return "\(URL(fileURLWithPath: project).lastPathComponent) · last active \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private func trailing(_ n: ConceptIndex.Note) -> String? {
        if case .session(_, _, let date) = n.kind { return compactAge(date) }
        return n.kind == .memory ? "memory" : nil
    }

    private func count(_ index: ConceptIndex) -> String {
        let s = index.notes.filter(\.kind.isSession).count, m = index.notes.filter { $0.kind == .memory }.count
        guard s + m > 0 else { return "\(index.notes.count) notes" }
        return [s > 0 ? "\(s) sessions" : nil, m > 0 ? "\(m) memories" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private func noun(_ n: Int) -> String {
        guard let s = model.scope else { return n == 1 ? "note" : "notes" }
        if s.sessions && s.memories { return n == 1 ? "place" : "places" }
        return s.sessions ? (n == 1 ? "session" : "sessions") : (n == 1 ? "memory" : "memories")
    }

    private func header(_ title: String, _ detail: String, _ id: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { model.select(nil) } label: { Label("All \(model.label(model.mode).lowercased())", systemImage: "chevron.left") }
                .buttonStyle(.link)
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title3.bold()).textSelection(.enabled)
                Spacer()
                Button("Hide") { model.hide(id) }.controlSize(.small).help("Leave this off the map from now on")
            }
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private func row(_ title: String, _ trailing: String?, _ detail: String? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text(title).lineLimit(1)
                    Spacer()
                    if let trailing { Text(trailing).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                }
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The menu command. A view of its own because `openWindow` comes from the environment.
struct GraphMenuItem: View {
    let model: GraphModel
    let document: () -> URL?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Graph of Notes") { model.show(document: document()); openWindow(id: GraphWindowView.id) }
            .keyboardShortcut("g", modifiers: [.command, .control])
        Button("Graph of Sessions and Memories") {
            if model.scope == nil { model.open(.claude(ClaudeScope())) }
            openWindow(id: GraphWindowView.id)
        }
        .keyboardShortcut("g", modifiers: [.command, .option])
    }
}

/// "Find Related" for one session, in the sidebar's context menu and the detail view.
struct GraphSessionButton: View {
    let session: ClaudeSession
    let graph: GraphModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let id = session.claudeSessionId, session.transcriptPath != nil, !session.isShell {
            Button("Find Related") { graph.show(session: id); openWindow(id: GraphWindowView.id) }
                .help("Other sessions and memories about the same things")
        }
    }
}
