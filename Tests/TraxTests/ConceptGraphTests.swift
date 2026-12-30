import Foundation
import Testing
@testable import Trax

private func index(_ notes: [(String, String)]) -> ConceptIndex {
    ConceptIndex(notes.map { ConceptIndex.Source(url: URL(fileURLWithPath: "/n/" + $0.0), parts: [$0.1]) })
}
private extension ConceptIndex {
    func id(_ label: String) -> Int? { terms.firstIndex { $0.label.lowercased() == label } }
    func names(_ r: [Related]) -> [String] { r.map { terms[$0.id].label } }
}
/// Paragraphs of nothing but filler, so that "more than chance" has something to be measured against.
private func filler(_ n: Int) -> String { (0..<n).map { "zebra\($0) quartz\($0) lemon\($0)" }.joined(separator: "\n\n") }

@Suite struct MarkdownTextTests {
    private func words(_ s: String) -> [String] { MarkdownText(s).passages.flatMap(\.runs).flatMap { $0 }.map(\.text) }

    @Test func leavesOutCodeUrlsHtmlAndImages() {
        let md = """
        Before `SessionStore` and `ls -la | wc`.
        ```swift
        let hidden = 1
        ```
        See https://example.com/path?q=1 or <b class="x">bold</b> ![alt words](pic.png) ![[embed]] after.
        """
        #expect(words(md) == ["Before", "SessionStore", "and", "See", "or", "bold", "after"])
    }

    @Test func linksAndTagsAreMarkedAndCollected() {
        let md = MarkdownText("---\ntitle: x\ntags: [alpha, \"beta\"]\n---\nA [[folder/Merge Base#Why|the base]] and [a guide](docs/My%20Guide.md \"t\") #tag/sub not#tag")
        #expect(md.wikiLinks == ["folder/Merge Base"])
        #expect(md.fileLinks == ["docs/My%20Guide.md \"t\""])
        let marked = md.passages.flatMap(\.runs).flatMap { $0 }.filter(\.marked).map(\.text)
        #expect(marked == ["alpha", "beta", "Merge Base", "tag/sub"])
        #expect(md.passages.last?.text == "A the base and a guide #tag/sub not#tag")
    }

    @Test func punctuationEndsARunButEmphasisDoesNot() {
        #expect(MarkdownText("one **two** _three_. four (five)").passages[0].runs.map { $0.map(\.text) } == [["one", "two", "three"], ["four"], ["five"]])
    }

    @Test func eachItemHeadingAndRowIsItsOwnPassage() {
        #expect(MarkdownText("# Head\ntext\nwraps\n- one\n- two\n  more\n\n| a | b |\n| c | d |").passages.map(\.text) == ["Head", "text wraps", "- one", "- two more", "a b", "c d"])
    }

    @Test func brokenMarkdownDoesNotTrap() {
        for s in ["", "[", "[[", "[[]]", "[[|]]", "![", "](", "](x", "`", "``a`", "<", "<a", "#", "---", "---\n", "```", "\u{0}", "[[a|b", "é̀", "👩‍👩‍👧"] { _ = MarkdownText(s) }
        _ = MarkdownText(String(repeating: "[(<`", count: 5_000))
    }
}

@Suite struct ConceptIndexTests {
    @Test func relatesWordsThatOccurTogetherAndNotThoseThatDoNot() {
        let ix = index([("a.md", (0..<5).map { "daemon, item\($0), socket" }.joined(separator: "\n\n") + "\n\n" + (0..<5).map { "forge, item\($0), clones, plugin" }.joined(separator: "\n\n") + "\n\n" + filler(40))])
        let d = ix.id("daemon")!
        #expect(Set(ix.names(ix.related(toTerm: d))).isSuperset(of: ["socket"]))
        #expect(!ix.names(ix.related(toTerm: d)).contains { ["forge", "clones", "plugin"].contains($0) })
    }

    @Test func aWordThatIsEverywhereIsNotRelatedToEverything() {
        // "project" is in every passage, so finding it beside "daemon" says nothing.
        let ix = index([("a.md", (0..<30).map { "project thing\($0). " + ($0 < 6 ? "daemon with socket" : "") }.joined(separator: "\n\n"))])
        #expect(ix.names(ix.related(toTerm: ix.id("daemon")!)) == ["socket"])
    }

    @Test func formsOfAWordAreOneConceptOnlyIfTheBaseIsUsed() {
        let ix = index([("a.md", "borrow. borrowing. borrows. kubernetes. kubernetes. kubernetes. string. string. string. str. str. shipping. ship. ship".replacingOccurrences(of: ". ", with: "\n\n"))])
        #expect(ix.terms.first { $0.label == "borrow" } != nil && ix.id("borrowing") == nil && ix.id("borrows") == nil)
        #expect(ix.id("kubernetes") != nil && ix.id("string") != nil && ix.id("shipping") == nil)
        #expect(ConceptIndex.baseForms(of: "string").isEmpty)
        for w in ["s", "es", "ing", "bing", "aaaas", "eeeed"] { #expect(ConceptIndex.baseForms(of: w).allSatisfy { $0.count < w.count }) }
    }

    @Test func findsPhrasesAndUnitesThemWithLinks() {
        let ix = index([("a.md", (0..<4).map { "the merge base is commit\($0)" }.joined(separator: "\n\n") + "\n\n[[Merge bases]]\n\n" + filler(20))])
        let t = ix.terms.filter { $0.label.lowercased().hasPrefix("merge") }
        #expect(t.count == 1 && t[0].label == "Merge bases" && t[0].marked && t[0].passages.count == 5)
    }

    @Test func significanceMatchesAWorkedExample() {
        // 2×2 table 10/10/10/70: G² = 2 Σ O ln(O/E), with E = 4, 16, 16, 64.
        let g = 2 * (10 * log(10.0 / 4) + 10 * log(10.0 / 16) * 2 + 70 * log(70.0 / 64))
        #expect(abs(ConceptIndex.significance(both: 10, a: 20, b: 20, of: 100) - g) < 1e-9)
        #expect(abs(ConceptIndex.significance(both: 4, a: 20, b: 20, of: 100)) < 1e-9)      // exactly what chance predicts
    }

    @Test func linksResolveByNameByPathAndRelatively() {
        let ix = index([("a.md", "[[Target]] [x](sub/other.md#part) [web](https://e.com/sub/deep.md)"), ("target.md", "x"), ("sub/target.md", "x"),
                        ("sub/other.md", "[[sub/target]] [up](../b%20c.md)"), ("b c.md", "x"), ("sub/deep.md", "x")])
        func linked(_ n: String) -> Set<String> {
            let i = ix.notes.firstIndex { $0.url.path == "/n/" + n }!
            return Set(ix.related(toNote: i).filter(\.isLink).map { String(ix.notes[$0.id].url.path.dropFirst(3)) })
        }
        #expect(linked("a.md") == ["target.md", "sub/other.md"])
        #expect(linked("sub/other.md") == ["a.md", "sub/target.md", "b c.md"])
        #expect(linked("sub/deep.md").isEmpty)
        #expect(Set(ix.notes.map(\.name)).isSuperset(of: ["n/target", "sub/target", "other"]))          // duplicates get their folder
    }

    @Test func notesWithTheSameVocabularyAreSimilarAndSayWhy() {
        let sync = "replication conflict quorum. replication lag quorum. conflict resolution.", food = "sourdough starter oven. starter flour oven. sourdough crust."
        let ix = index([("s1.md", sync), ("s2.md", "quorum replication. conflict replication."), ("f1.md", food), ("f2.md", "oven flour starter. sourdough flour.")])
        let r = ix.related(toNote: ix.notes.firstIndex { $0.name == "s1" }!)
        #expect(r.map { ix.notes[$0.id].name } == ["s2"] && !r[0].isLink)
        #expect(Set(r[0].shared.map { ix.terms[$0].label }).isSuperset(of: ["quorum", "conflict"]))
        #expect(ix.graph(.notes, limit: 10).edges.count == 2)
    }

    @Test func graphsAreRepeatableBoundedAndHonourHiding() {
        let text = (0..<60).map { "alpha\($0 % 12) beta\($0 % 12) gamma\($0 % 6)" }.joined(separator: "\n\n")
        let a = index([("a.md", text)]), b = index([("a.md", text)])
        #expect(a.graph(.concepts, limit: 20) == b.graph(.concepts, limit: 20))
        let g = a.graph(.concepts, limit: 20)
        #expect(g.nodes.count <= 20 && !g.edges.isEmpty)
        #expect(g.edges.allSatisfy { g.nodes.indices.contains($0.a) && g.nodes.indices.contains($0.b) && $0.a != $0.b && (0...1).contains($0.strength) })
        let gone = g.nodes[0].id
        #expect(!a.graph(.concepts, limit: 20, hiding: [gone]).nodes.contains { $0.id == gone })
        let last = a.terms.count - 1
        #expect(a.graph(.concepts, limit: 5, including: last).nodes.contains { $0.id == last })
    }

    @Test func emptyAndTinyFoldersAreFine() {
        for ix in [index([]), index([("a.md", "")]), index([("a.md", "one word")])] {
            for m in GraphMode.allCases { #expect(GraphLayout.positions(for: ix.graph(m, limit: 50)).count == ix.graph(m, limit: 50).nodes.count) }
            #expect(ix.search("x").isEmpty)
        }
    }

    @Test func onlyMarkdownIsReadAndDependenciesAreSkipped() {
        let t = TempDir()
        for f in ["a.md", "b.markdown", "c.txt", "sub/d.MD", ".git/e.md", "node_modules/x/f.md"] { t.write(f, "x") }
        t.write("huge.md", String(repeating: "x", count: ConceptIndex.maxBytes + 1))
        let (files, skipped) = ConceptIndex.markdownFiles(in: t.url)
        #expect(Set(files.map(\.lastPathComponent)) == ["a.md", "b.markdown", "d.MD"] && skipped == 1)
    }
}

@Suite struct GraphLayoutTests {
    private func graph(_ n: Int, _ e: [(Int, Int)]) -> ConceptGraph {
        ConceptGraph(nodes: (0..<n).map { GraphNode(id: $0, label: "\($0)", weight: 1) }, edges: e.map { GraphEdge(a: $0.0, b: $0.1, strength: 1, isLink: false) })
    }
    private func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { ((a - b) * (a - b)).sum().squareRoot() }

    @Test func connectedNodesEndUpCloserAndNothingOverlaps() {
        // Two triangles with no edge between them.
        let p = GraphLayout.positions(for: graph(6, [(0, 1), (1, 2), (0, 2), (3, 4), (4, 5), (3, 5)]))
        let inside = max(distance(p[0], p[1]), distance(p[3], p[4])), across = (distance(p[0], p[3]) + distance(p[1], p[4]) + distance(p[2], p[5])) / 3
        #expect(inside < across)
        for i in 0..<6 { for j in 0..<i { #expect(distance(p[i], p[j]) > 20) } }
        #expect(p.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    @Test func aSmallChangeMovesTheMapOnlyALittle() {
        let ring = (0..<20).map { ($0, ($0 + 1) % 20) }
        let before = GraphLayout.positions(for: graph(20, ring))
        let after = GraphLayout.positions(for: graph(21, ring + [(20, 3)]), start: Dictionary(uniqueKeysWithValues: before.enumerated().map { ($0, $1) }))
        #expect((0..<20).map { distance(before[$0], after[$0]) }.max()! < 2 * GraphLayout.spacing)
        #expect(distance(after[20], after[3]) < 3 * GraphLayout.spacing)
    }

    @Test func anUnchangedMapStaysPut() {
        let g = graph(20, (0..<20).map { ($0, ($0 + 1) % 20) })
        let before = GraphLayout.positions(for: g)
        let after = GraphLayout.positions(for: g, start: Dictionary(uniqueKeysWithValues: before.enumerated().map { ($0, $1) }))
        #expect((0..<20).map { distance(before[$0], after[$0]) }.max()! < GraphLayout.spacing / 2)
    }

    @Test func coincidentNodesSeparate() {
        let p = GraphLayout.positions(for: graph(3, []), start: [0: .zero, 1: .zero, 2: .zero])
        #expect(distance(p[0], p[1]) > 10 && distance(p[1], p[2]) > 10)
    }

    @Test func zoomKeepsThePointUnderTheCursor() {
        let at: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(300, 100), SIMD2(-50, 220)], size = CGSize(width: 800, height: 600), cursor = CGPoint(x: 610, y: 95)
        var v = GraphViewport(); v.pan = CGSize(width: 40, height: -25)
        let under = v.frame(for: at, in: size).unplace(cursor)
        v.zoom(by: 1.7, around: cursor, in: size); v.zoom(by: 100, around: cursor, in: size)
        #expect(v.zoom == GraphViewport.zoomRange.upperBound)
        let back = v.frame(for: at, in: size).place(under)
        #expect(abs(back.x - cursor.x) < 1e-6 && abs(back.y - cursor.y) < 1e-6)
    }
}

@MainActor @Suite struct GraphModelTests {
    private func model() -> GraphModel { GraphModel(defaults: TempDefaults()) }
    private func settle(_ m: GraphModel, until done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(done())
    }

    @Test func refusesToMapTheWholeHomeFolder() {
        let home = URL(fileURLWithPath: "/Users/me")
        for p in ["/", "/Users", "/Users/me", "/Users/me/"] { #expect(GraphModel.isTooBroad(URL(fileURLWithPath: p), home: home)) }
        for p in ["/Users/me/notes", "/Users/mel", "/Volumes/disk/notes"] { #expect(!GraphModel.isTooBroad(URL(fileURLWithPath: p), home: home)) }
    }

    @Test func mapsAFolderSelectsAndHides() async throws {
        let t = TempDir()
        t.write("a.md", (0..<5).map { "daemon, item\($0), socket" }.joined(separator: "\n\n") + "\n\n" + filler(30)); t.write("sub/b.md", "daemon with socket. [[a]]")
        let m = model()
        m.show(document: t.url.appendingPathComponent("a.md"))
        try await settle(m) { !m.map.positions.isEmpty }
        #expect(m.graph.nodes.map(\.label).sorted() == ["daemon", "socket"] && m.map.positions.count == 2)

        // A document already on the map doesn't restart it.
        let before = m.folder
        m.show(document: t.url.appendingPathComponent("sub/b.md"))
        #expect(m.folder == before && m.index != nil)

        m.query = "sock"; m.selectBestMatch()
        #expect(m.selection.map(m.name(of:)) == "socket")
        m.reload()
        try await settle(m) { !m.busy }
        #expect(m.selection.map(m.name(of:)) == "socket")

        m.hide(m.selection!)
        try await settle(m) { m.graph.nodes.isEmpty }
        #expect(m.hidden == ["word:socket"] && m.selection == nil)
        m.unhideAll()
        try await settle(m) { m.graph.nodes.count == 2 }

        m.mode = .notes
        try await settle(m) { m.graph.edges.first?.isLink == true }
        #expect(m.graph.nodes.map(\.label).sorted() == ["a", "b"])
    }

    @Test func anEmptyFolderSaysSo() async throws {
        let t = TempDir(), m = model()
        m.open(.folder(t.url))
        try await settle(m) { m.message != nil }
        #expect(!m.busy && m.graph.nodes.isEmpty)
    }
}
