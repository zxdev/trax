import Foundation

enum SessionStatus: String {
    case working = "Working"
    case needsInput = "Needs Input"
    case idle = "Idle"
    case detached = "Resumable"
}

enum SessionKind: Hashable {
    /// Running under a Trax PTY daemon: attachable at any time.
    case trax(socketPath: String)
    /// Running in some other terminal/IDE: can be taken over (stopped, then resumed under Trax).
    case external(pid: Int32)
    /// Not running: a transcript on disk that can be resumed.
    case history
}

struct TokenUsage: Hashable {
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0

    var total: Int { input + output + cacheRead + cacheWrite }
    /// Excludes cache reads, which re-count the same context every turn and dwarf everything else.
    var fresh: Int { input + output + cacheWrite }

    static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, output: a.output + b.output,
                   cacheRead: a.cacheRead + b.cacheRead, cacheWrite: a.cacheWrite + b.cacheWrite)
    }

    var detail: String {
        "in \(Self.compact(input)) · out \(Self.compact(output)) · cache read \(Self.compact(cacheRead)) · cache write \(Self.compact(cacheWrite))"
    }

    static func compact(_ n: Int) -> String {
        switch n {
        case ..<1_000: return "\(n)"
        case ..<1_000_000: return String(format: "%.1fk", Double(n) / 1_000)
        default: return String(format: "%.2fM", Double(n) / 1_000_000)
        }
    }
}

enum RunStatus: String {
    case active = "Active"
    case complete = "Complete"
    case failed = "Failed"
}

/// One subagent ("teammate") invocation found in a session transcript.
struct SubagentRun: Identifiable, Hashable {
    let id: String          // tool_use id
    let type: String        // subagent_type, matches an agent definition name
    let summary: String
    var status: RunStatus
    var tokens: Int
}

struct ClaudeSession: Identifiable, Hashable {
    let id: String
    var title: String
    var projectPath: String
    var gitBranch: String
    var status: SessionStatus
    var kind: SessionKind
    /// Claude's own session UUID, when known (needed to resume).
    var claudeSessionId: String?
    var usage: TokenUsage
    var runs: [SubagentRun]
    var lastUpdated: Date
    /// Isolated: ran (or runs) in a sandboxed clone of `projectPath`.
    var isolated = false
    /// A plain login shell in the project (no claude).
    var isShell = false
    var sandboxDir: String? = nil
    var transcriptPath: String? = nil
    /// Where it actually runs, if that isn't `projectPath` (a branch's worktree).
    var workDir: String? = nil
    /// Set when Trax forked this session from another one.
    var branch: SessionBranch? = nil
    /// Nesting under its parent in the Projects list.
    var depth = 0

    /// The directory to start claude in for this session. A worktree may have been removed since; the project then does.
    var launchDir: String {
        guard let workDir, FileManager.default.fileExists(atPath: workDir) else { return projectPath }
        return workDir
    }
    var socketPath: String? {
        if case .trax(let path) = kind { return path }
        return nil
    }
    /// What a name given with Rename… is kept under: the conversation, or the shell. Nil until claude has started one.
    var nameKey: String? { isShell ? id : claudeSessionId }
    var isLive: Bool { if case .history = kind { return false } else { return true } }
    var totalTokens: Int { usage.fresh + runs.reduce(0) { $0 + $1.tokens } }
}

struct ProjectSection: Identifiable {
    let id: String
    let name: String
    let path: String
    let isPinned: Bool
    var sessions: [ClaudeSession]
}

struct AgentTeammate: Identifiable, Hashable {
    let id: String
    var name: String
    var description: String
    var model: String
    var tools: [String]
    var systemPrompt: String
    let fileURL: URL
}

/// Aggregated activity of one teammate type across all known sessions.
struct TeammateStats {
    var active = 0
    var complete = 0
    var failed = 0
    var tokens = 0

    /// Active beats failed beats complete; nil means idle.
    var status: RunStatus? {
        if active > 0 { return .active }
        if failed > 0 && complete == 0 { return .failed }
        return complete > 0 ? .complete : nil
    }
}

struct ClaudeSkill: Identifiable, Hashable {
    let id: String
    var name: String
    var description: String
    let fileURL: URL
    var isProjectScoped: Bool
}

struct MCPServerConfig: Identifiable, Hashable {
    let id: String
    var command: String
    var args: [String]
}

/// How much ended ("history") sessions the sidebar shows. Live sessions are always shown.
enum HistoryWindow: String, CaseIterable, Identifiable, Sendable {
    case none, day, week, month, all
    static let `default`: HistoryWindow = .week

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: "Current only"
        case .day: "Last 24 hours"
        case .week: "Last 7 days"
        case .month: "Last 30 days"
        case .all: "All (newest 8 per project)"
        }
    }

    /// Transcripts last modified before this are hidden; nil = no age limit. `.none` hides all history.
    func cutoff(now: Date = Date()) -> Date? {
        switch self {
        case .none: .distantFuture
        case .day: now.addingTimeInterval(-86_400)
        case .week: now.addingTimeInterval(-7 * 86_400)
        case .month: now.addingTimeInterval(-30 * 86_400)
        case .all: nil
        }
    }

    static func stored(in defaults: UserDefaults = .standard) -> HistoryWindow {
        defaults.string(forKey: "trax.historyWindow").flatMap(HistoryWindow.init(rawValue:)) ?? .default
    }
}

enum TabState: Hashable { case open, closed }

/// The Recent list's search and filters. Empty sets and an empty query mean "everything".
/// Within a group (status, tabs) choices are OR'd; the groups and the search text are AND'd.
struct SessionFilter: Equatable {
    var query = ""
    var statuses: Set<SessionStatus> = []
    var tabs: Set<TabState> = []

    var isActive: Bool { !statuses.isEmpty || !tabs.isEmpty }
    var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    mutating func clear() { statuses = []; tabs = [] }

    func matches(_ s: ClaudeSession, openIDs: Set<String>) -> Bool {
        if !statuses.isEmpty && !statuses.contains(s.status) { return false }
        if !tabs.isEmpty && !tabs.contains(openIDs.contains(s.id) ? .open : .closed) { return false }
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        let project = URL(fileURLWithPath: s.projectPath).lastPathComponent
        return [s.title, project, s.gitBranch].contains { $0.localizedCaseInsensitiveContains(q) }
    }
}

extension SessionFilter {
    /// The Projects view under the search box: only matching sessions, and only projects that have one.
    /// The filter menu's status and tab choices belong to Recent, so they don't apply here.
    func searched(_ sections: [ProjectSection]) -> [ProjectSection] {
        guard isSearching else { return sections }
        let search = SessionFilter(query: query)
        return sections.compactMap { section in
            var found = section
            found.sessions = section.sessions.filter { search.matches($0, openIDs: []) }
            return found.sessions.isEmpty ? nil : found
        }
    }
}

/// "now", "4m", "10h", "3d", "6w": the short age shown beside a session in the Recent list.
func compactAge(_ date: Date, now: Date = Date()) -> String {
    let s = max(0, Int(now.timeIntervalSince(date)))
    switch s {
    case ..<60: return "now"
    case ..<3_600: return "\(s / 60)m"
    case ..<86_400: return "\(s / 3_600)h"
    case ..<(7 * 86_400): return "\(s / 86_400)d"
    default: return "\(s / (7 * 86_400))w"
    }
}
