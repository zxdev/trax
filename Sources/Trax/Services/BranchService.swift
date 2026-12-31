import Foundation
import Combine

/// Looks sessions up by their Claude UUID or by the worktree they run in.
struct BranchIndex: Sendable {
    let byID: [String: SessionBranch]
    private let names: [String: String]
    private let worktrees: [(path: String, branch: SessionBranch)]

    init(_ branches: [SessionBranch] = [], names: [String: String] = [:]) {
        self.names = names
        byID = Dictionary(branches.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        worktrees = branches.compactMap { b in b.worktree.map { ($0.path, b) } }
    }

    /// The name the user gave a session, by renaming or forking it.
    func name(of id: String) -> String? { names[id] ?? byID[id]?.name }

    /// The branch whose worktree contains `dir`.
    func owner(of dir: String) -> SessionBranch? {
        worktrees.first { dir == $0.path || dir.hasPrefix($0.path + "/") }?.branch
    }
}

/// Everything the merge sheet needs, plus what to remember once the note is delivered.
struct MergePlan: Sendable {
    let id: String
    let branch: SessionBranch
    let result: MergeResult
    let agreed: [MergeRecord]
    let codeSummary: String?
}

@MainActor
final class BranchService: ObservableObject {
    @Published private(set) var branches: [SessionBranch] = []
    /// Set if branches.json exists but can't be read. Nothing is saved then, so the file isn't overwritten.
    @Published private(set) var loadError: String?
    /// The session or branch the fork / merge sheet is open for.
    @Published var forkCandidate: ClaudeSession?
    @Published var mergeCandidate: SessionBranch?

    private let home: URL
    private var file: URL { home.appendingPathComponent(".trax/branches.json") }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        do { branches = try dec.decode([SessionBranch].self, from: Data(contentsOf: file)) }
        catch { loadError = "~/.trax/branches.json can't be read, so branches are off until it's repaired or moved away." }
    }

    private func commit(_ list: [SessionBranch]) throws {
        if let loadError { throw BranchError.store(loadError) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(list).write(to: file, options: .atomic)
        chmod(file.path, 0o600)
        branches = list
    }

    private func change(_ id: String, _ edit: (inout SessionBranch) -> Void) throws {
        var list = branches
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        edit(&list[i])
        try commit(list)
    }

    // MARK: fork

    static func canFork(_ s: ClaudeSession) -> Bool {
        // An isolated session is meant to be blind to others, and others to it; branching would join them up.
        s.claudeSessionId != nil && s.transcriptPath != nil && !s.isolated && !s.isShell
    }

    /// Records the branch (and makes its worktree). The caller then launches it with `forkArguments`.
    func fork(_ session: ClaudeSession, name rawName: String, intent: String, worktree: Bool) async throws -> SessionBranch {
        guard Self.canFork(session), let parent = session.claudeSessionId else {
            throw BranchError.notForkable("This session can't be forked: it needs a conversation on disk, and can't be a shell or an isolated session.")
        }
        if let loadError { throw BranchError.store(loadError) }
        let name = Self.cleanName(rawName)
        let id = UUID().uuidString.lowercased(), dir = session.launchDir, home = self.home
        var made: (info: WorktreeInfo, workDir: String)?
        if worktree {
            made = try await Task.detached(priority: .userInitiated) {
                try Worktrees.create(from: dir, name: name, id: id, home: home)
            }.value
        }
        let b = SessionBranch(id: id, name: name, intent: intent.trimmingCharacters(in: .whitespacesAndNewlines),
                              parentID: parent, projectPath: session.projectPath, workDir: made?.workDir ?? dir,
                              worktree: made?.info, createdAt: Date())
        do { try commit(branches + [b]) } catch { if let made { Worktrees.undo(made.info) }; throw error }
        return b
    }

    /// Takes back a fork whose session never started.
    func undoFork(_ b: SessionBranch) {
        try? commit(branches.filter { $0.id != b.id })
        if let w = b.worktree { Worktrees.undo(w) }
    }

    nonisolated static func cleanName(_ raw: String) -> String {
        let s = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-").union(.whitespaces).union(.controlCharacters))      // a leading "-" would read as a flag
        return s.isEmpty ? "branch" : String(s.prefix(60))
    }

    nonisolated static func forkArguments(_ b: SessionBranch) -> [String] {
        ["--fork-session", "--session-id", b.id, "--name", b.name]
    }

    // MARK: merge

    nonisolated static func transcript(_ id: String, home: URL) -> URL? {
        guard !id.isEmpty, !id.contains("/") else { return nil }
        let root = home.appendingPathComponent(".claude/projects", isDirectory: true)
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.map { $0.appendingPathComponent("\(id).jsonl") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    typealias Runner = @Sendable (_ arguments: [String], _ input: String, _ dir: String) async throws -> Data

    /// Works out what the parent would learn from the branch. Changes nothing: not the sessions, not the store.
    func plan(_ b: SessionBranch, redacting secrets: [String: String], progress: @escaping @MainActor (String) -> Void,
              run: @escaping Runner = { try await ClaudeRunner.run($0, input: $1, in: $2) }) async throws -> MergePlan {
        let home = self.home
        guard let bURL = Self.transcript(b.id, home: home) else { throw BranchError.noTranscript(b.name) }
        guard let pURL = Self.transcript(b.parentID, home: home) else { throw BranchError.noTranscript("The parent session") }
        progress("Reading both conversations…")
        let (bText, pText) = try await Task.detached(priority: .userInitiated) {
            (try TranscriptText(url: bURL), try TranscriptText(url: pURL))
        }.value
        let fork = TranscriptText.forkPoint(parent: pText, branch: bText)
        let branchMoved = bText.assistantIDs.last != fork, parentMoved = pText.assistantIDs.last != fork
        guard branchMoved else { throw BranchError.notForkable("Nothing has happened in this branch since it was forked.") }

        @Sendable func extract(_ id: String, at point: String?, base: [MergeRecord], intent: String?,
                               _ text: TranscriptText, dir: String) async throws -> ExtractedState {
            let data = try await run(ClaudeExtractor.arguments(sessionID: id, upTo: point),
                                     try ClaudeExtractor.prompt(base: base, intent: intent), dir)
            return try ClaudeExtractor.decode(data, sessionID: id, base: base, transcript: text, redacting: secrets)
        }

        // The base: what both sides already share. After a merge that is what was merged, but only if the parent's
        // transcript shows the note was really submitted (it is pasted for review, so it may have been discarded).
        let base: [MergeRecord]
        let delivered = (b.earlierMerges ?? []) + [b.lastMerge].compactMap { $0 }
        if let last = delivered.last(where: { pText.contains(MergeNote.marker($0.id)) }) {
            base = last.agreed
        } else if let fork {
            progress("Asking Claude what was known at the fork point…")
            base = try await extract(b.parentID, at: fork, base: [], intent: nil, pText, dir: b.projectPath).records
        } else {
            base = []
        }
        try Task.checkCancellation()

        progress(parentMoved ? "Asking Claude what each side learned since…" : "Asking Claude what the branch learned…")
        async let theirs = extract(b.id, at: nil, base: base, intent: b.intent.isEmpty ? nil : b.intent, bText, dir: b.workDir)
        async let ours = parentMoved
            ? extract(b.parentID, at: nil, base: base, intent: nil, pText, dir: b.projectPath)
            : ExtractedState(records: [])
        let (t, o) = try await (theirs, ours)
        let code = await Task.detached { b.worktree.flatMap(Worktrees.summary) }.value
        return MergePlan(id: UUID().uuidString.lowercased(), branch: b,
                         result: ThreeWayMerge.merge(base: base, parent: o, branch: t),
                         agreed: ClaudeExtractor.fullState(base: base, t), codeSummary: code)
    }

    func recordMerge(_ plan: MergePlan) throws {
        try change(plan.branch.id) {
            $0.status = .merged
            if let old = $0.lastMerge, old.id != plan.id { $0.earlierMerges = ($0.earlierMerges ?? []) + [old] }
            $0.lastMerge = .init(id: plan.id, date: Date(), agreed: plan.agreed)
        }
    }

    func rename(_ b: SessionBranch, to name: String) throws {
        try change(b.id) { $0.name = Self.cleanName(name) }
    }

    // MARK: closing

    func setAbandoned(_ b: SessionBranch, _ on: Bool) throws {
        try change(b.id) { $0.status = on ? .abandoned : ($0.lastMerge == nil ? .active : .merged) }
    }

    /// Deletes the worktree folder if it has nothing uncommitted. The git branch and the conversation stay.
    func removeWorktree(_ b: SessionBranch) async throws {
        guard let w = b.worktree else { return }
        try await Task.detached(priority: .userInitiated) { try Worktrees.remove(w) }.value
    }
}
