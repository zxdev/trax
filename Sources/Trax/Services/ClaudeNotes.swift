import Foundation

/// Which of Claude's own records to map.
struct ClaudeScope: Hashable, Sendable {
    var sessions = true, memories = true
    var project: String? = nil          // a project's path; nil = all of them
}

/// Reads Claude Code sessions and memories as notes for `ConceptIndex`. Only reads: nothing under ~/.claude is changed.
///
/// A session is what you and Claude said to each other. Tool calls, their output, thinking and system text are left out;
/// they are most of a transcript's bytes and would bury the conversation.
final class ClaudeNotes: @unchecked Sendable {
    static let maxSessions = 500
    private static let maxTranscript = 300_000_000, maxMessage = 20_000

    private let home: URL
    private let lock = NSLock()
    private var cache: [String: (stamp: Date, size: Int, secrets: [String: String], talk: Talk)] = [:]     // so ↻ only reads what has changed

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

    private var projectsDir: URL { home.appendingPathComponent(".claude/projects", isDirectory: true) }

    struct Library: Sendable {
        var sources: [ConceptIndex.Source] = []
        var skipped = 0
        var projects: [String] = []         // every project seen, whatever the scope
    }

    func read(_ scope: ClaudeScope, branches: BranchIndex = BranchIndex(), redacting secrets: [String: String] = [:]) -> Library {
        var out = Library(), sessions: [ConceptIndex.Source] = [], memories: [ConceptIndex.Source] = []
        let dirs = Self.list(projectsDir).filter { Self.info($0).isDirectory == true }
        var transcripts: [(url: URL, made: Date, changed: Date, size: Int)] = []
        var roots: [String: String] = [:]       // ~/.claude/projects/<dir> → project path
        for dir in dirs {
            let files = Self.list(dir).filter { $0.pathExtension == "jsonl" }.compactMap { u -> (url: URL, made: Date, changed: Date, size: Int)? in
                let v = Self.info(u)
                guard let changed = v.contentModificationDate, let size = v.fileSize, size > 0 else { return nil }
                return (u, v.creationDate ?? changed, changed, size)
            }
            // The directory's name is a lossy form of its path; the exact one is inside any transcript.
            for f in files.sorted(by: { $0.changed > $1.changed }) {
                if let cwd = Self.workingDirectory(of: f.url) { roots[dir.path] = project(of: cwd, branches); break }
            }
            if roots[dir.path] != nil { transcripts += files }
        }
        out.projects = Set(roots.values).sorted()

        if scope.sessions {
            let wanted = transcripts.filter { scope.project == nil || roots[$0.url.deletingLastPathComponent().path] == scope.project }
                .sorted { ($0.changed, $1.url.path) > ($1.changed, $0.url.path) }
            out.skipped += max(0, wanted.count - Self.maxSessions)
            // Oldest first. A fork begins with a copy of its parent's messages; each message belongs to whoever had it first.
            var owner: [String: URL] = [:]
            for f in wanted.prefix(Self.maxSessions).sorted(by: { ($0.made, $0.url.path) < ($1.made, $1.url.path) }) {
                if Task.isCancelled { return out }
                guard f.size <= Self.maxTranscript, let talk = talk(f.url, f.changed, f.size, redacting: secrets) else { out.skipped += 1; continue }
                let id = f.url.deletingPathExtension().lastPathComponent
                var parts: [String] = [], parent: URL?
                for m in talk.messages {
                    if let id = m.id, let first = owner[id] { parent = first; continue }
                    if let id = m.id { owner[id] = f.url }
                    parts.append(m.text)
                }
                guard !parts.isEmpty else { continue }
                let project = roots[f.url.deletingLastPathComponent().path] ?? ""
                sessions.append(.init(url: f.url, parts: parts, name: branches.byID[id]?.name ?? talk.title ?? "Session \(id.prefix(8))",
                                      group: Self.last(project), kind: .session(id: id, project: project, date: f.changed),
                                      links: talk.wrote.map { URL(fileURLWithPath: $0).standardizedFileURL } + (parent.map { [$0] } ?? [])))
            }
        }
        if scope.memories {
            let shown = scope.project.map { [$0] } ?? out.projects
            memories = readMemories(roots, projects: shown, everywhere: scope.project == nil)
        }
        out.sources = (memories + sessions).map { s in
            guard !secrets.isEmpty else { return s }
            var s = s
            s.parts = s.parts.map { TranscriptExporter.redact($0, secrets) }
            s.name = s.name.map { TranscriptExporter.redact($0, secrets) }
            return s
        }
        return out
    }

    /// Where a session belongs: an isolated clone or a branch's worktree counts as the project it came from.
    private func project(of cwd: String, _ branches: BranchIndex) -> String {
        let sandboxes = Isolation.root(home: home).path + "/"
        if cwd.hasPrefix(sandboxes), let id = cwd.dropFirst(sandboxes.count).split(separator: "/").first,
           let sb = Isolation.load(id: String(id), home: home) { return sb.source }
        return branches.owner(of: cwd)?.projectPath ?? cwd
    }

    // MARK: memories

    /// What Claude wrote for itself (auto memory, subagents' memory) and what you wrote for it (CLAUDE.md, rules).
    private func readMemories(_ roots: [String: String], projects: [String], everywhere: Bool) -> [ConceptIndex.Source] {
        let claude = home.appendingPathComponent(".claude", isDirectory: true)
        var out: [ConceptIndex.Source] = [], seen = Set<String>()
        func add(_ url: URL, _ group: String) {
            let url = url.standardizedFileURL
            guard ["md", "markdown"].contains(url.pathExtension.lowercased()), (Self.info(url).fileSize ?? .max) <= ConceptIndex.maxBytes,
                  seen.insert(url.path).inserted, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
            let (front, _) = Frontmatter.split(text), stem = url.deletingPathExtension().lastPathComponent
            // The description is where a memory says what it is about.
            let parts = [front["description"], text].compactMap { $0 }
            let origin = Self.origin(text).flatMap { id in roots.keys.map { URL(fileURLWithPath: $0).appendingPathComponent(id + ".jsonl") }
                .first { FileManager.default.fileExists(atPath: $0.path) } }
            // "MEMORY" and "CLAUDE" say nothing on their own.
            let generic = stem == stem.uppercased() || stem.hasPrefix("CLAUDE.")
            out.append(.init(url: url, parts: parts, name: generic ? group + "/" + stem : stem, group: group, kind: .memory, links: origin.map { [$0] } ?? []))
        }
        func folder(_ dir: URL, _ group: String) {
            guard let walk = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return }
            for case let u as URL in walk { if out.count > ConceptIndex.maxNotes { return }; add(u, group) }
        }

        for (dir, project) in roots.sorted(by: { $0.key < $1.key }) where projects.contains(project) {
            folder(URL(fileURLWithPath: dir).appendingPathComponent("memory"), Self.last(project))
        }
        for p in projects {
            let root = URL(fileURLWithPath: p), name = Self.last(p)
            for f in ["CLAUDE.md", "CLAUDE.local.md", ".claude/CLAUDE.md"] { add(root.appendingPathComponent(f), name) }
            for d in ["rules", "agent-memory", "agent-memory-local"] { folder(root.appendingPathComponent(".claude/" + d), name) }
        }
        // Yours, for every project: shown with a single project too, since they apply there.
        add(claude.appendingPathComponent("CLAUDE.md"), "user")
        folder(claude.appendingPathComponent("rules"), "user")
        if everywhere {
            folder(claude.appendingPathComponent("agent-memory"), "user")
            if let data = try? Data(contentsOf: claude.appendingPathComponent("settings.json")),
               let set = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let dir = set["autoMemoryDirectory"] as? String {
                let path = dir.hasPrefix("~/") ? home.path + dir.dropFirst(1) : dir
                if path.hasPrefix("/"), !GraphModel.isTooBroad(URL(fileURLWithPath: path), home: home) { folder(URL(fileURLWithPath: path), "memory") }
            }
        }
        return out
    }

    /// `originSessionId` in a memory's front matter: the session that wrote it. Claude Code adds it but doesn't document it, so
    /// its absence is normal; `Talk.wrote` finds the same link from the other end.
    static func origin(_ text: String) -> String? {
        guard text.hasPrefix("---") else { return nil }
        for line in text.split(separator: "\n").dropFirst().prefix(40) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t == "---" { return nil }
            if t.hasPrefix("originSessionId:") {
                let id = t.dropFirst("originSessionId:".count).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                return UUID(uuidString: id) == nil ? nil : id
            }
        }
        return nil
    }

    // MARK: transcripts

    struct Talk: Sendable {
        var title: String?
        var messages: [(id: String?, text: String)] = []
        var wrote: Set<String> = []          // Markdown files this session created or edited
    }

    private func talk(_ url: URL, _ stamp: Date, _ size: Int, redacting secrets: [String: String]) -> Talk? {
        lock.lock()
        if let c = cache[url.path], c.stamp == stamp, c.size == size, c.secrets == secrets { lock.unlock(); return c.talk }
        lock.unlock()
        // Not memory-mapped: a live session may replace the file while it is being read, which would crash.
        guard let data = try? Data(contentsOf: url) else { return nil }
        let t = Self.parse(data, redacting: secrets)
        lock.lock(); cache[url.path] = (stamp, size, secrets, t); lock.unlock()
        return t
    }

    private static let user = Array(#""type":"user""#.utf8), assistant = Array(#""type":"assistant""#.utf8)
    private static let toolResult = Array(#""type":"tool_result""#.utf8), title = Array(#"title","#.utf8)

    /// Secrets are replaced before anything is cut to length: half a secret would no longer be recognised.
    static func parse(_ data: Data, redacting secrets: [String: String] = [:]) -> Talk {
        var out = Talk(), own: String?, given: String?, first: String?
        forEachLine(data) { line in
            // Most lines are tool output and bookkeeping. Quotes inside JSON strings are escaped, so these can't match by accident.
            let isUser = has(line, user), isAssistant = !isUser && has(line, assistant)
            if !isUser && !isAssistant {
                if line.count < 4_000, has(line, title), let o = object(line) {
                    if o["type"] as? String == "custom-title" { own = o["customTitle"] as? String ?? own }
                    if o["type"] as? String == "ai-title" { given = o["aiTitle"] as? String ?? given }
                }
                return true
            }
            if isUser && has(line, toolResult) { return true }
            guard let o = object(line), let type = o["type"] as? String, type == "user" || type == "assistant",
                  o["isMeta"] as? Bool != true, o["isSidechain"] as? Bool != true, o["isCompactSummary"] as? Bool != true,
                  let message = o["message"] as? [String: Any] else { return true }
            var text = message["content"] as? String ?? ""
            for b in message["content"] as? [[String: Any]] ?? [] {
                if b["type"] as? String == "text", let t = b["text"] as? String { text += (text.isEmpty ? "" : "\n\n") + t }
                if b["type"] as? String == "tool_use", ["Write", "Edit", "MultiEdit"].contains(b["name"] as? String ?? ""),
                   let path = (b["input"] as? [String: Any])?["file_path"] as? String, path.lowercased().hasSuffix(".md") { out.wrote.insert(path) }
            }
            text = TranscriptExporter.redact(withoutSystemText(text), secrets)
            guard !text.isEmpty else { return true }
            if type == "user", first == nil { first = text.split(whereSeparator: \.isNewline).first.map(String.init) }
            out.messages.append((o["uuid"] as? String, text.utf8.count > maxMessage ? String(text.prefix(maxMessage)) : text))
            return true
        }
        out.title = [own, given, first].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
            .map { TranscriptExporter.redact($0, secrets) }
            .map { $0.count > 60 ? $0.prefix(59) + "…" : $0 }
        return out
    }

    /// Removes blocks Claude Code adds to a message: `<system-reminder>…</system-reminder>` and the like.
    static func withoutSystemText(_ s: String) -> String {
        guard s.contains("<") else { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        var s = s
        for tag in ["system-reminder", "local-command-stdout", "local-command-stderr", "local-command-caveat", "command-message", "command-name",
                    "bash-stdout", "bash-stderr", "task-notification"] {
            while let a = s.range(of: "<\(tag)>") {
                let end = s.range(of: "</\(tag)>", range: a.upperBound..<s.endIndex)?.upperBound ?? s.endIndex
                s.removeSubrange(a.lowerBound..<end)
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// From the first records that have one, without reading the whole file.
    private static func workingDirectory(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 512 * 1024) else { return nil }
        var cwd: String?
        forEachLine(head) { line in cwd = object(line)?["cwd"] as? String; return cwd == nil }
        return cwd
    }

    // MARK: small things

    private typealias Line = UnsafeRawBufferPointer

    /// Calls `body` for each line until it returns false. memchr and memmem rather than Data's own searches, which go byte
    /// by byte: transcripts run to gigabytes, nearly all of it skipped.
    private static func forEachLine(_ data: Data, _ body: (Line) -> Bool) {
        data.withUnsafeBytes { (all: UnsafeRawBufferPointer) in
            guard let base = all.baseAddress else { return }
            var start = 0
            while start < all.count {
                if Task.isCancelled { return }
                let end = memchr(base + start, 0x0A, all.count - start).map { UnsafeRawPointer($0) - base } ?? all.count
                if end > start, !body(Line(start: base + start, count: end - start)) { return }
                start = end + 1
            }
        }
    }
    private static func has(_ line: Line, _ needle: [UInt8]) -> Bool { memmem(line.baseAddress!, line.count, needle, needle.count) != nil }
    private static func object(_ line: Line) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] }
    private static func list(_ dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []).sorted { $0.path < $1.path }
    }
    private static func info(_ u: URL) -> URLResourceValues {
        (try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey])) ?? URLResourceValues()
    }
    private static func last(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent }
}
