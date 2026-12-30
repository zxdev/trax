import Foundation

enum GraphMode: String, CaseIterable, Identifiable, Sendable {
    case concepts = "Concepts", notes = "Notes"
    var id: String { rawValue }
}

struct GraphNode: Hashable, Sendable, Identifiable {
    let id: Int                 // a term or note number in the index that made it
    let label: String
    let weight: Double          // passages it appears in, or connections it has
}

struct GraphEdge: Hashable, Sendable {
    let a: Int, b: Int          // positions in `ConceptGraph.nodes`
    let strength: Double        // 0…1
    let isLink: Bool            // written by the author, as opposed to found by Trax
}

struct ConceptGraph: Hashable, Sendable {
    var nodes: [GraphNode] = []
    var edges: [GraphEdge] = []
}

struct Related: Hashable, Sendable, Identifiable {
    let id: Int
    let strength: Double
    let count: Int              // passages in common
    var isLink = false          // written by the author, or one came from the other (a fork, a memory a session wrote)
    var shared: [Int] = []      // for notes: the terms that make them similar
}

/// Finds the concepts in a set of notes (Markdown files, or Claude sessions and memories) and how they relate, by counting: no model, no network, same result each time.
///
/// Two concepts are related when they turn up in the same passage more often than chance would explain. Raw counts would
/// only say that common words are common, so a pair must pass a significance test (Dunning's G²), and is then ranked by
/// how exclusive the pairing is (normalized pointwise mutual information).
struct ConceptIndex: Sendable {
    enum Kind: Hashable, Sendable {
        case file, memory
        case session(id: String, project: String, date: Date)
        var isSession: Bool { if case .session = self { return true } else { return false } }
    }
    struct Note: Hashable, Sendable { let url: URL; var name: String; var kind = Kind.file }
    struct Term: Hashable, Sendable { let label: String; let marked: Bool; let passages: [Int]; let notes: Int }
    struct Source: Sendable {
        let url: URL
        var parts: [String]             // read separately, so an unclosed code block in one can't swallow the next
        var name: String? = nil         // nil = the file's name
        var group: String? = nil        // tells apart notes of the same name; nil = the parent folder
        var kind = Kind.file
        var links: [URL] = []           // besides those written in the text
    }

    private(set) var notes: [Note] = []
    private(set) var terms: [Term] = []                 // most informative first
    private(set) var passageNote: [Int] = []
    private(set) var passageText: [String] = []
    private var passageTerms: [[Int]] = []              // each sorted
    private var noteTerms: [[(term: Int, weight: Double)]] = []     // strongest first, unit length
    private var links: [Set<Int>] = []                  // both directions

    // MARK: reading a folder

    static let maxNotes = 5_000, maxBytes = 1_000_000

    /// Markdown files below `folder`, and how many were passed over for being too many or too large.
    static func markdownFiles(in folder: URL) -> (files: [URL], skipped: Int) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return ([], 0) }
        var files: [URL] = [], skipped = 0, seen = 0
        for case let url as URL in walk {
            seen += 1
            if seen > 200_000 || Task.isCancelled { break }
            let v = try? url.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true { if url.lastPathComponent == "node_modules" { walk.skipDescendants() }; continue }
            guard v?.isRegularFile == true, ["md", "markdown"].contains(url.pathExtension.lowercased()) else { continue }
            if files.count >= maxNotes || (v?.fileSize ?? 0) > maxBytes { skipped += 1 } else { files.append(url.standardizedFileURL) }
        }
        return (files.sorted { $0.path < $1.path }, skipped)
    }

    static func read(_ files: [URL]) -> [Source] {
        files.compactMap { u in
            if Task.isCancelled { return nil }
            return (try? String(contentsOf: u, encoding: .utf8)).map { Source(url: u, parts: [$0]) }
        }
    }

    // MARK: building

    init(_ sources: [Source]) {
        // 1. Words. Each distinct lowercase form ("key") gets a number, and so does each spelling of it, so that most
        //    words cost one dictionary lookup.
        var ids: [String: Int] = [:], keys: [String] = [], shown: [[String: Int]] = [], marked: [Bool] = [], count: [Int] = []
        var spellingIDs: [MarkdownText.Word: Int] = [:], spelling: [String] = [], spellingKey: [Int] = []
        func number(_ w: MarkdownText.Word) -> Int {
            let s: Int
            if let known = spellingIDs[w] { s = known } else if let key = Self.key(w) {
                s = spelling.count
                spelling.append(Self.withoutPossessive(w.text))
                if ids[key] == nil { ids[key] = keys.count; keys.append(key); shown.append([:]); marked.append(false); count.append(0) }
                spellingKey.append(ids[key]!)
                spellingIDs[w] = s
            } else { spellingIDs[w] = -1; return -1 }
            guard s >= 0 else { return -1 }
            let id = spellingKey[s]
            shown[id][spelling[s], default: 0] += 1; count[id] += 1
            if w.marked { marked[id] = true }
            return s
        }
        var raw: [[[Int]]] = []         // passage → run → spelling; -1 is a word that isn't a candidate, and separates its neighbours
        var parsed: [MarkdownText] = []
        for (n, s) in sources.enumerated() {
            if Task.isCancelled { return }
            var links = MarkdownText("")
            for part in s.parts {
                let md = MarkdownText(part)
                for p in md.passages {
                    raw.append(p.runs.map { $0.map(number) })
                    passageText.append(p.text.count > 280 ? String(p.text.prefix(280)) + "…" : p.text)
                    passageNote.append(n)
                }
                links.addLinks(of: md)
            }
            parsed.append(links)
        }
        notes = Self.name(sources)

        // 2. Fold "borrowing" and "borrows" into "borrow", but only onto a form these notes also use: no guessing at
        //    "analysis" or "Kubernetes". The group is shown under its commonest form.
        let up = keys.map { k in Self.baseForms(of: k).lazy.compactMap { ids[$0] }.first }
        let fold = keys.indices.map { i in var r = i; while let u = up[r] { r = u }; return r }      // bases are shorter, so this ends
        for i in keys.indices where fold[i] != i {
            count[fold[i]] += count[i]
            if marked[i] { marked[fold[i]] = true }
            for (s, c) in shown[i] { shown[fold[i]][s, default: 0] += c }
        }

        // 3. Phrases: neighbours that belong together ("merge base"), not merely two common words side by side.
        struct Pair: Hashable { let a: Int, b: Int }
        var pairs: [Pair: Int] = [:], total = 0
        let word = spellingKey.map { fold[$0] }
        for passage in raw {
            for run in passage {
                total += run.count
                for (a, b) in zip(run, run.dropFirst()) where a >= 0 && b >= 0 && word[a] != word[b] { pairs[Pair(a: word[a], b: word[b]), default: 0] += 1 }
            }
        }
        var phrase: [Pair: Int] = [:]
        for (p, c) in pairs.sorted(by: { ($0.key.a, $0.key.b) < ($1.key.a, $1.key.b) }) where c >= 3 {
            guard Double(c) >= 0.25 * Double(min(count[p.a], count[p.b])),
                  Self.significance(both: c, a: count[p.a], b: count[p.b], of: total) > 10.83 else { continue }
            phrase[p] = keys.count
            keys.append(keys[p.a] + " " + keys[p.b]); shown.append([:]); marked.append(false)
        }
        // A [[Merge bases]] link and the words "merge base" are one concept, named as the link has it.
        let byKey = Dictionary(uniqueKeysWithValues: phrase.values.map { (keys[$0], $0) })
        var alias: [Int: Int] = [:]
        for m in marked.indices where marked[m] && m < fold.count && fold[m] == m && keys[m].contains(" ") {
            let plain = keys[m].split(separator: " ").map { w in
                ([String(w)] + Self.baseForms(of: String(w))).lazy.compactMap { ids[$0] }.first.map { keys[fold[$0]] } ?? String(w)
            }.joined(separator: " ")
            if let id = byKey[plain] { alias[m] = id; shown[id] = shown[m]; marked[id] = true }
        }

        // 4. Which passages mention what.
        let named = Set(alias.values)
        var where_: [[Int]] = Array(repeating: [], count: keys.count)
        var mentions: [Set<Int>] = []
        for (i, passage) in raw.enumerated() {
            if Task.isCancelled { return }
            var here = Set<Int>()
            for spelled in passage {
                let run = spelled.map { $0 < 0 ? -1 : word[$0] }
                var w = 0
                while w < run.count {
                    let a = run[w]
                    if a < 0 { w += 1; continue }
                    if w + 1 < run.count, run[w + 1] >= 0, let ph = phrase[Pair(a: a, b: run[w + 1])] {
                        // "git merge base": take the stronger of the two overlapping phrases.
                        let next = w + 2 < run.count && run[w + 2] >= 0 && phrase[Pair(a: run[w + 1], b: run[w + 2])] != nil
                            ? pairs[Pair(a: run[w + 1], b: run[w + 2])] ?? 0 : 0
                        if (pairs[Pair(a: a, b: run[w + 1])] ?? 0) >= next {
                            here.insert(ph)
                            if !named.contains(ph) { shown[ph][spelling[spelled[w]] + " " + spelling[spelled[w + 1]], default: 0] += 1 }
                            w += 2; continue
                        }
                    }
                    here.insert(alias[a] ?? a); w += 1
                }
            }
            mentions.append(here)
            for t in here { where_[t].append(i) }
        }

        // 5. Keep what recurs, and put the most informative first: frequent, but not in every passage.
        let all = Double(max(raw.count, 1)), few = sources.count <= 3
        var kept: [(old: Int, term: Term, score: Double)] = []
        for (id, at) in where_.enumerated() where !at.isEmpty {
            let inNotes = Set(at.lazy.map { [passageNote] in passageNote[$0] }).count
            guard at.count >= 3 || inNotes >= 2 || (at.count >= 2 && (few || marked[id])) else { continue }
            let label = Self.mostCommon(shown[id]) ?? keys[id]
            let score = Double(at.count) * log((all + 1) / Double(at.count)) * (marked[id] ? 1.5 : 1)
            kept.append((id, Term(label: label, marked: marked[id], passages: at, notes: inNotes), score))
        }
        kept.sort { ($0.score, $1.term.label) > ($1.score, $0.term.label) }
        terms = kept.map(\.term)
        let new = Dictionary(uniqueKeysWithValues: kept.enumerated().map { ($1.old, $0) })
        passageTerms = mentions.map { $0.compactMap { new[$0] }.sorted() }

        // 6. Each note as a weighted list of its terms, and the links between notes.
        var tally: [[Int: Int]] = Array(repeating: [:], count: notes.count)
        for (i, ts) in passageTerms.enumerated() { for t in ts { tally[passageNote[i]][t, default: 0] += 1 } }
        let n = Double(notes.count)
        noteTerms = tally.map { counts in
            let w = counts.map { (term: $0.key, weight: (1 + log(Double($0.value))) * log((n + 1) / Double(terms[$0.key].notes))) }
                .filter { $0.weight > 0 }.sorted { ($0.weight, $1.term) > ($1.weight, $0.term) }.prefix(40)
            let length = w.reduce(0) { $0 + $1.weight * $1.weight }.squareRoot()
            return length == 0 ? [] : w.map { ($0.term, $0.weight / length) }
        }
        links = Self.resolveLinks(notes, parsed, sources.map(\.links))
    }

    // MARK: asking

    /// Concepts that share passages with `term` more than chance explains, strongest first.
    func related(toTerm term: Int, limit: Int = 15, hiding hidden: Set<Int> = []) -> [Related] {
        var both: [Int: Int] = [:]
        for p in terms[term].passages { for t in passageTerms[p] where t != term && !hidden.contains(t) { both[t, default: 0] += 1 } }
        return both.compactMap { t, c in bond(term, t, both: c).map { Related(id: t, strength: $0, count: c) } }
            .sorted { ($0.strength * log(1 + Double($0.count)), $1.id) > ($1.strength * log(1 + Double($1.count)), $0.id) }
            .prefix(limit).map { $0 }
    }

    /// Notes linked with this one, then notes that use the same distinctive vocabulary.
    func related(toNote note: Int, limit: Int = 15) -> [Related] {
        let mine = Dictionary(uniqueKeysWithValues: noteTerms[note].map { ($0.term, $0.weight) })
        var found: [Related] = []
        for other in notes.indices where other != note {
            let linked = links[note].contains(other)
            let common = noteTerms[other].compactMap { t in mine[t.term].map { (term: t.term, part: $0 * t.weight) } }
            let likeness = common.reduce(0) { $0 + $1.part }
            guard linked || likeness >= Self.minLikeness else { continue }
            let why = common.sorted { ($0.part, $1.term) > ($1.part, $0.term) }.prefix(4).map(\.term)
            found.append(Related(id: other, strength: min(likeness, 1), count: common.count, isLink: linked, shared: why))
        }
        return found.sorted { ($0.isLink ? 1 : 0, $0.strength, $1.id) > ($1.isLink ? 1 : 0, $1.strength, $0.id) }.prefix(limit).map { $0 }
    }

    func topTerms(ofNote note: Int, limit: Int = 12) -> [Int] { noteTerms[note].prefix(limit).map(\.term) }

    /// Passages that mention `term`, the ones richest in its related concepts first.
    func passages(ofTerm term: Int, limit: Int = 12) -> [Int] {
        let near = Set(related(toTerm: term, limit: 30).map(\.id))
        return terms[term].passages
            .map { p in (p, passageTerms[p].reduce(0) { $0 + (near.contains($1) ? 1 : 0) }) }
            .sorted { ($0.1, $1.0) > ($1.1, $0.0) }.prefix(limit).map(\.0)
    }

    /// Terms whose name contains the text; exact and prefix matches first.
    func search(_ query: String, limit: Int = 100, hiding hidden: Set<Int> = []) -> [Int] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return Array(terms.indices.lazy.filter { !hidden.contains($0) }.prefix(limit)) }
        func rank(_ s: String) -> Int? { s == q ? 0 : s.hasPrefix(q) ? 1 : s.contains(q) ? 2 : nil }
        return terms.indices.compactMap { i in rank(terms[i].label.lowercased()).map { ($0, i) } }.sorted { $0 < $1 }.prefix(limit).map(\.1)
    }

    // MARK: drawing

    /// The map to draw: up to `limit` nodes, each joined to its few strongest neighbours so the picture stays legible.
    /// `including` is always present, however minor.
    func graph(_ mode: GraphMode, limit: Int, including: Int? = nil, hiding hidden: Set<Int> = []) -> ConceptGraph {
        mode == .concepts ? conceptGraph(limit, including, hidden) : noteGraph(limit, including, hidden)
    }

    private func conceptGraph(_ limit: Int, _ including: Int?, _ hidden: Set<Int>) -> ConceptGraph {
        var chosen = Array(terms.indices.lazy.filter { !hidden.contains($0) }.prefix(limit))
        if let t = including, terms.indices.contains(t) {
            // Bring its neighbours too, or an off-map concept would arrive with nothing to connect to.
            for x in [t] + related(toTerm: t, limit: 8, hiding: hidden).map(\.id) where !chosen.contains(x) { chosen.append(x) }
        }
        let position = Dictionary(uniqueKeysWithValues: chosen.enumerated().map { ($1, $0) })
        var both: [Int: Int] = [:]                      // key: a * count + b, with a < b
        for ts in passageTerms {
            let here = ts.compactMap { position[$0] }.prefix(60)
            for (i, a) in here.enumerated() { for b in here.dropFirst(i + 1) { both[min(a, b) * chosen.count + max(a, b), default: 0] += 1 } }
        }
        let edges = both.compactMap { k, c -> GraphEdge? in
            let a = k / chosen.count, b = k % chosen.count
            return bond(chosen[a], chosen[b], both: c).map { GraphEdge(a: a, b: b, strength: $0, isLink: false) }
        }
        return Self.trim(chosen.map { GraphNode(id: $0, label: terms[$0].label, weight: Double(terms[$0].passages.count)) },
                         edges, perNode: 3, keep: including.flatMap { position[$0] })
    }

    static let minLikeness = 0.10

    private func noteGraph(_ limit: Int, _ including: Int?, _ hidden: Set<Int>) -> ConceptGraph {
        // Only notes that share a term can be alike, so go through the terms rather than every pair of notes.
        var users: [Int: [(note: Int, weight: Double)]] = [:]
        for (n, ts) in noteTerms.enumerated() where !hidden.contains(n) { for t in ts { users[t.term, default: []].append((n, t.weight)) } }
        var like: [Int: Double] = [:]
        for (_, u) in users.sorted(by: { $0.key < $1.key }) {
            for (i, x) in u.enumerated() { for y in u.dropFirst(i + 1) { like[x.note * notes.count + y.note, default: 0] += x.weight * y.weight } }
        }
        var edges = like.compactMap { k, v -> GraphEdge? in
            let a = k / notes.count, b = k % notes.count
            return v < Self.minLikeness || links[a].contains(b) ? nil : GraphEdge(a: a, b: b, strength: min(v, 1), isLink: false)
        }
        for a in notes.indices where !hidden.contains(a) { for b in links[a] where a < b && !hidden.contains(b) { edges.append(GraphEdge(a: a, b: b, strength: 1, isLink: true)) } }
        let all = notes.enumerated().map { GraphNode(id: $0, label: $1.name, weight: 1) }
        let full = Self.trim(all, edges, perNode: 2, keep: including)
        var degree = Array(repeating: 0, count: full.nodes.count)
        for e in full.edges { degree[e.a] += 1; degree[e.b] += 1 }
        let ranked = full.nodes.indices.sorted { (full.nodes[$0].id == including ? 1 : 0, degree[$0], $1) > (full.nodes[$1].id == including ? 1 : 0, degree[$1], $0) }
        let chosen = Set(ranked.prefix(limit))
        let sized = full.nodes.enumerated().map { GraphNode(id: $1.id, label: $1.label, weight: Double(degree[$0])) }
        return Self.trim(sized, full.edges.filter { chosen.contains($0.a) && chosen.contains($0.b) }, perNode: .max,
                         keep: full.nodes.firstIndex { $0.id == including })
    }

    /// Keeps an edge if it is among the strongest few of either end (author's links always), then drops nodes left alone.
    private static func trim(_ nodes: [GraphNode], _ edges: [GraphEdge], perNode: Int, keep: Int?) -> ConceptGraph {
        var used = Array(repeating: 0, count: nodes.count), found = used, kept: [GraphEdge] = []
        for e in edges.sorted(by: { ($0.isLink ? 1 : 0, $0.strength, $1.a, $1.b) > ($1.isLink ? 1 : 0, $1.strength, $0.a, $0.b) }) {
            // Links don't count towards the few, or well-linked notes would never show what else they resemble.
            if !e.isLink {
                guard found[e.a] < perNode || found[e.b] < perNode else { continue }
                found[e.a] += 1; found[e.b] += 1
            }
            used[e.a] += 1; used[e.b] += 1
            kept.append(e)
        }
        var place: [Int: Int] = [:], out = ConceptGraph()
        for i in nodes.indices where used[i] > 0 || i == keep { place[i] = out.nodes.count; out.nodes.append(nodes[i]) }
        out.edges = kept.map { GraphEdge(a: place[$0.a]!, b: place[$0.b]!, strength: $0.strength, isLink: $0.isLink) }
        return out
    }

    // MARK: statistics

    /// How strongly two terms belong together (0…1), or nil if chance could explain it.
    private func bond(_ a: Int, _ b: Int, both: Int) -> Double? {
        let n = passageTerms.count, x = terms[a].passages.count, y = terms[b].passages.count
        guard both >= 2, Double(both) * Double(n) > Double(x) * Double(y),
              Self.significance(both: both, a: x, b: y, of: n) > 6.63 else { return nil }      // p < 0.01
        if both == n { return 1 }
        let p = Double(both) / Double(n)
        return min(1, max(0, log(p / (Double(x) / Double(n) * Double(y) / Double(n))) / -log(p)))
    }

    /// Dunning's G² for a 2×2 table. Unlike chi-squared it holds up for the small counts that notes produce.
    static func significance(both k: Int, a: Int, b: Int, of n: Int) -> Double {
        let N = Double(n), cells = [(k, a, b), (a - k, a, n - b), (b - k, n - a, b), (n - a - b + k, n - a, n - b)]
        return 2 * cells.reduce(0) { sum, c in
            c.0 <= 0 || c.1 <= 0 || c.2 <= 0 ? sum : sum + Double(c.0) * log(Double(c.0) * N / (Double(c.1) * Double(c.2)))
        }
    }

    // MARK: words

    private static func withoutPossessive(_ s: String) -> String { s.hasSuffix("'s") || s.hasSuffix("’s") ? String(s.dropLast(2)) : s }

    /// The word's lookup key, or nil if it can't be a concept (a stop word, a number, too short).
    private static func key(_ w: MarkdownText.Word) -> String? {
        let t = withoutPossessive(w.text), k = t.lowercased()
        if w.marked { return k.isEmpty ? nil : k }
        guard t.count <= 40, t.contains(where: \.isLetter), !stopWords.contains(k.replacingOccurrences(of: "’", with: "'")) else { return nil }
        if t.count >= 3 { return t.first!.isNumber ? nil : k }
        return t.count == 2 && t.allSatisfy(\.isUppercase) ? k : nil       // "AI", "UI"
    }

    /// Shorter words this one could be a form of. Only used if one of them really occurs.
    static func baseForms(of k: String) -> [String] {
        func cut(_ n: Int) -> String { String(k.dropLast(n)) }
        var out: [String] = []
        if k.count >= 4, k.hasSuffix("s"), !k.hasSuffix("ss") {
            out = [cut(1)]
            if k.hasSuffix("ies") { out.append(cut(3) + "y") } else if k.hasSuffix("es") { out.append(cut(2)) }
        }
        // At least four letters must remain, or "string" would become "str".
        for (ending, n) in [("ing", 3), ("ed", 2)] where k.hasSuffix(ending) && k.count >= n + 4 {
            let stem = cut(n)
            out += [stem, stem + "e"]
            if stem.count >= 5, stem.last == stem.dropLast().last { out.append(String(stem.dropLast())) }     // "shipping"
        }
        return out.filter { $0.count < k.count }
    }

    /// The commonest spelling, but lowercase if that is at all usual: many words are only capitalized by starting a sentence.
    private static func mostCommon(_ forms: [String: Int]) -> String? {
        func best(_ f: [String: Int]) -> (key: String, value: Int)? { f.max { ($0.value, $1.key) < ($1.value, $0.key) } }
        let lower = forms.filter { $0.key == $0.key.lowercased() }, total = forms.values.reduce(0, +)
        return lower.values.reduce(0, +) * 4 >= total ? best(lower)?.key : best(forms)?.key
    }

    /// Names, with the parent folder (or project) added where two would look the same ("skills/README").
    private static func name(_ sources: [Source]) -> [Note] {
        let short = sources.map { $0.name ?? $0.url.deletingPathExtension().lastPathComponent }
        let uses = Dictionary(short.map { ($0.lowercased(), 1) }, uniquingKeysWith: +)
        return zip(sources, short).map { s, n in
            guard uses[n.lowercased()]! > 1 else { return Note(url: s.url, name: n, kind: s.kind) }
            // Sessions are often opened with the same words in the same project; only the id differs.
            if case .session(let id, _, _) = s.kind { return Note(url: s.url, name: n + " · " + id.prefix(4), kind: s.kind) }
            return Note(url: s.url, name: (s.group ?? s.url.deletingLastPathComponent().lastPathComponent) + "/" + n, kind: s.kind)
        }
    }

    private static func resolveLinks(_ notes: [Note], _ parsed: [MarkdownText], _ given: [[URL]]) -> [Set<Int>] {
        var byPath: [String: Int] = [:], byName: [String: [Int]] = [:]
        for (i, n) in notes.enumerated() {
            byPath[n.url.path] = i
            byName[n.url.deletingPathExtension().lastPathComponent.lowercased(), default: []].append(i)
        }
        var out: [Set<Int>] = Array(repeating: [], count: notes.count)
        func join(_ a: Int, _ b: Int?) { if let b, a != b { out[a].insert(b); out[b].insert(a) } }
        for (i, urls) in given.enumerated() { for u in urls { join(i, byPath[u.path]) } }
        for (i, md) in parsed.enumerated() where !notes[i].kind.isSession {      // a path mentioned in passing isn't a link
            let dir = notes[i].url.deletingLastPathComponent()
            for link in md.wikiLinks {
                var t = link.lowercased()
                if t.hasSuffix(".md") { t.removeLast(3) }
                let hits = (byName[t.split(separator: "/").last.map(String.init) ?? t] ?? [])
                    .filter { !t.contains("/") || notes[$0].url.deletingPathExtension().path.lowercased().hasSuffix("/" + t) }
                // As Obsidian does, prefer a note in the same folder, then the one nearest the top.
                join(i, hits.min { x, y in
                    func far(_ n: Int) -> (Int, Int) { (notes[n].url.deletingLastPathComponent() == dir ? 0 : 1, notes[n].url.pathComponents.count) }
                    return far(x) < far(y)
                })
            }
            for link in md.fileLinks where !link.contains("://") && !link.hasPrefix("#") && !link.hasPrefix("mailto:") {
                var path = String(link.split(separator: "#", omittingEmptySubsequences: false)[0])
                if path.hasPrefix("<"), path.hasSuffix(">") { path = String(path.dropFirst().dropLast()) }
                else if let space = path.firstIndex(of: " ") { path = String(path[..<space]) }       // [x](a.md "title")
                path = path.removingPercentEncoding ?? path
                guard !path.isEmpty else { continue }
                join(i, byPath[dir.appendingPathComponent(path).standardizedFileURL.path])
            }
        }
        return out
    }

    /// English words that carry no topic. Notes in other languages still work, with more filler on the map.
    static let stopWords = Set("""
        a able about above according across actually add added adding after again against all allow allowed allows almost along already also although always am \
        among an and another any anyone anything are aren't around as ask at available away back based be became because become been before being below \
        best better between both bring but by call called calls came can can't cannot case cases certain change changed changes check choose clear come comes common \
        contain contains could couldn't create created creates creating current currently day default describe described did didn't different do does \
        doesn't doing don't done down during each easier easy either else end enough etc even ever every everything exactly example examples \
        existing far few find first follow following follows for found four from full further general get gets getting give given gives go goes going \
        good got great had happen happens has hasn't have haven't having he help helps her here hers him his how however i i'd i'll i'm i've if \
        important in include included includes including inside instead into is isn't it it'll it's its itself just keep keeps kind know known large last later \
        least left less let let's like likely list little long longer look looks lot made main make makes making many matter may maybe me mean \
        means might mine more most much multiple must my name named near need needed needs never new next no non none nor not note notes nothing now number of off often \
        ok okay old on once one ones only onto open or order other others otherwise our ours out over own part particular per perhaps place please plus point possible \
        provide provided provides put quite rather read real really reason right run running runs said same say says second section see seem seems seen \
        separate set sets several shall she should shouldn't show shown shows similar simple simply since single small so some someone something sometimes soon \
        specific specified specify start started starts step steps still stop such sure take taken takes tell than thank thanks that that's the their them \
        then there there's therefore these they they're thing things think this those though three through thus time times to today together too took top \
        toward true try turn two type typically under understand unless until up upon us use used useful user uses using usually value various very via want wants was wasn't way ways we \
        we'll we're we've well went were weren't what what's when where whether which while who whole whom whose why will with within without won't \
        word words work working works would wouldn't write written wrote yes yet you you'd you'll you're you've your yours yourself false e.g i.e vs
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}
