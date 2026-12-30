import Foundation

/// What a merge carries between conversations: durable outcomes, not raw text.
enum RecordKind: String, Codable, CaseIterable, Sendable {
    case decision, fact, constraint, rejected, question, artifact

    var label: String {
        switch self {
        case .decision: "Decision"
        case .fact: "Fact"
        case .constraint: "Constraint"
        case .rejected: "Rejected option"
        case .question: "Open question"
        case .artifact: "Artifact"
        }
    }
}

/// A verbatim excerpt from a session. Only quotes actually found in the transcript are kept (see `ClaudeExtractor`).
struct SourceRef: Codable, Hashable, Sendable {
    var sessionID: String
    var quote: String
}

struct MergeRecord: Codable, Hashable, Sendable, Identifiable {
    var id: String              // inherited from the merge base when the record came from there, else a fresh UUID
    var kind: RecordKind
    var topic: String           // short key, e.g. "storage-format"
    var statement: String
    var rationale: String
    var sources: [SourceRef] = []

    var topicKey: String {
        topic.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
    }

    /// Same meaning-bearing fields. Sources are provenance, not content.
    func sameContent(as o: MergeRecord) -> Bool {
        kind == o.kind && topicKey == o.topicKey && statement == o.statement && rationale == o.rationale
    }
}

/// A git worktree Trax made for a branch, so its edits don't collide with the parent's.
struct WorktreeInfo: Codable, Hashable, Sendable {
    var repo: String            // top level of the repository it was made from
    var path: String            // ~/.trax/worktrees/<id>
    var gitBranch: String
}

/// A Claude session forked from another one. Trax keeps the link; Claude's transcripts don't record it.
struct SessionBranch: Codable, Hashable, Sendable, Identifiable {
    enum Status: String, Codable, Sendable { case active, merged, abandoned }

    /// The last merge into the parent. `agreed` is the base for the next one, once the parent has really seen the note.
    struct LastMerge: Codable, Hashable, Sendable {
        var id: String          // appears in the note, so the parent's transcript shows whether it was submitted
        var date: Date
        var agreed: [MergeRecord]
    }

    var id: String              // Claude session UUID, chosen by Trax at fork time
    var name: String
    var intent: String
    var parentID: String        // Claude session UUID of the parent
    var projectPath: String     // the project it is listed under
    var workDir: String         // where claude runs: the worktree, or the parent's own directory
    var worktree: WorktreeInfo?
    var createdAt: Date
    var status: Status = .active
    var lastMerge: LastMerge?
    /// Merges before that one: a later note may never be sent, and then an earlier one is still what the parent knows.
    var earlierMerges: [LastMerge]?
}

struct MergeConflict: Hashable, Sendable, Identifiable {
    enum Reason: String, Sendable {
        case bothChanged = "Both sides changed this"
        case changedAndWithdrawn = "One side changed this, the other withdrew it"
        case sameTopic = "Both sides added something on this topic"
    }
    var id: String
    var reason: Reason
    var base: MergeRecord?
    var parent: [MergeRecord]
    var branch: [MergeRecord]
}

/// What the parent would learn from the branch. Things the parent already knows are not listed.
struct MergeResult: Hashable, Sendable {
    var incoming: [MergeRecord] = []        // added or revised in the branch
    var withdrawn: [MergeRecord] = []       // explicitly withdrawn in the branch, untouched in the parent
    var conflicts: [MergeConflict] = []
    var isEmpty: Bool { incoming.isEmpty && withdrawn.isEmpty && conflicts.isEmpty }
}

enum ConflictChoice: Hashable, Sendable {
    case unresolved, keepParent, takeBranch, keepBoth, custom(String)

    var isResolved: Bool {
        switch self {
        case .unresolved: false
        case .custom(let s): !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: true
        }
    }
}

enum BranchTree {
    /// Puts each branch directly under its parent, keeping the incoming order otherwise. A branch whose parent isn't
    /// in the list stays at the top level.
    static func arrange(_ sessions: [ClaudeSession]) -> [ClaudeSession] {
        let present = Set(sessions.compactMap(\.claudeSessionId))
        var children: [String: [ClaudeSession]] = [:]
        var roots: [ClaudeSession] = []
        for s in sessions {
            if let p = s.branch?.parentID, present.contains(p), p != s.claudeSessionId { children[p, default: []].append(s) }
            else { roots.append(s) }
        }
        guard !children.isEmpty else { return sessions }
        var out: [ClaudeSession] = [], placed = Set<String>()
        func place(_ s: ClaudeSession, _ depth: Int) {
            guard placed.insert(s.id).inserted else { return }
            var s = s
            s.depth = depth
            out.append(s)
            if let id = s.claudeSessionId { for c in children[id] ?? [] { place(c, depth + 1) } }
        }
        for r in roots { place(r, 0) }
        for s in sessions { place(s, 0) }       // a corrupt store could hold a cycle; never lose a session to one
        return out
    }
}
