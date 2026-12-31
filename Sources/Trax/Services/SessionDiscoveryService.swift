import Foundation
import Darwin
import AppKit

private struct DaemonMetadata: Codable {
    let sessionId: String
    let pid: Int32
    let projectPath: String
    let startedAt: TimeInterval
    let socketPath: String
    let isolated: Bool?
    let sandboxDir: String?
    let sourceProject: String?
    let shell: Bool?
}

/// ~/.claude/sessions/<pid>.json, written by every running `claude` process.
private struct LiveClaude {
    let pid: Int32
    let sessionId: String
    let cwd: String
    let name: String?
    let status: String?
    let updatedAt: Date
}

private func processInfo(_ pid: Int32) -> proc_bsdinfo? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
}

private func parentPID(of pid: Int32) -> Int32? { processInfo(pid).map { Int32($0.pbi_ppid) } }

/// A process id gets reused. One that started after the session file was last written isn't the session's.
private func startedBy(_ date: Date, pid: Int32) -> Bool {
    processInfo(pid).map { Double($0.pbi_start_tvsec) <= date.timeIntervalSince1970 + 1 } ?? false
}

private func isAlive(_ pid: Int32) -> Bool {
    kill(pid, 0) == 0 || errno == EPERM
}

/// Everything that touches the disk lives here, off the main thread.
final class SessionScanner: @unchecked Sendable {
    let home: URL
    var socketsDir: URL { home.appendingPathComponent(".trax/sockets", isDirectory: true) }
    var claudeProjects: URL { home.appendingPathComponent(".claude/projects", isDirectory: true) }
    var claudeSessions: URL { home.appendingPathComponent(".claude/sessions", isDirectory: true) }
    var projectsFile: URL { home.appendingPathComponent(".trax/projects.json") }

    private let index = TranscriptIndex()
    private let historyPerProject = 8

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

    func loadPinned() -> [String] {
        guard let data = try? Data(contentsOf: projectsFile),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list
    }

    func savePinned(_ list: [String]) {
        try? FileManager.default.createDirectory(
            at: projectsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(list) { try? data.write(to: projectsFile, options: .atomic) }
    }

    /// `runningOnly` lists the running sessions without opening a transcript, so without their token counts and subagents.
    func scan(pinned: [String], history: HistoryWindow, branches: BranchIndex, revealed: Set<String>,
              names: [String: String] = [:], runningOnly: Bool = false) -> [ProjectSection] {
        let historyCutoff = history.cutoff()
        let liveClaudes = readLiveClaudes()
        var sessions: [ClaudeSession] = []
        var liveIds = Set<String>()
        var seenFiles = Set<String>()

        // 1. Trax daemons (attachable).
        var daemonClaudePIDs = Set<Int32>()
        for meta in readDaemons() {
            // claude is the daemon's direct child (the login shell exec's it). Matching on cwd instead
            // would wrongly claim an unrelated claude running in the same directory.
            let claude = liveClaudes.first { parentPID(of: $0.pid) == meta.pid }
            if let claude { daemonClaudePIDs.insert(claude.pid); liveIds.insert(claude.sessionId) }
            let transcript = claude.flatMap { transcriptURL(sessionId: $0.sessionId, cwd: $0.cwd) }
            if let transcript { seenFiles.insert(transcript.path) }
            let info = runningOnly ? TranscriptInfo() : transcript.map(index.info(for:)) ?? TranscriptInfo()
            // A worktree is listed under the project it was forked from.
            let owner = branches.owner(of: meta.projectPath)
            let forked = claude.flatMap { branches.byID[$0.sessionId] }
            let place = meta.sourceProject ?? owner?.projectPath ?? meta.projectPath
            sessions.append(ClaudeSession(
                id: "trax:\(meta.sessionId)",
                title: meta.shell == true
                    ? "zsh · " + URL(fileURLWithPath: meta.projectPath).lastPathComponent + " #" + String(meta.sessionId.suffix(2))
                    : Self.isolatedTitle(forked?.name ?? claude?.name ?? info.title ?? meta.sessionId, isolated: meta.isolated ?? false,
                                         source: meta.sourceProject),
                projectPath: place,
                gitBranch: gitBranch(at: meta.sourceProject ?? owner?.worktree?.path ?? meta.projectPath),
                status: status(from: claude?.status, updated: claude?.updatedAt),
                kind: .trax(socketPath: meta.socketPath),
                claudeSessionId: claude?.sessionId,
                usage: info.usage, runs: info.runs,
                lastUpdated: claude?.updatedAt ?? Date(timeIntervalSince1970: meta.startedAt),
                isolated: meta.isolated ?? false, isShell: meta.shell ?? false,
                sandboxDir: meta.sandboxDir, transcriptPath: transcript?.path,
                workDir: owner == nil ? nil : meta.projectPath, branch: forked))
        }

        // 2. Claude running elsewhere (terminal, VS Code): takeover candidates.
        for claude in liveClaudes where !daemonClaudePIDs.contains(claude.pid) {
            liveIds.insert(claude.sessionId)
            let transcript = transcriptURL(sessionId: claude.sessionId, cwd: claude.cwd)
            if let transcript { seenFiles.insert(transcript.path) }
            let info = runningOnly ? TranscriptInfo() : transcript.map(index.info(for:)) ?? TranscriptInfo()
            let owner = branches.owner(of: claude.cwd), forked = branches.byID[claude.sessionId]
            sessions.append(ClaudeSession(
                id: "ext:\(claude.pid)",
                title: forked?.name ?? claude.name ?? info.title ?? String(claude.sessionId.prefix(8)),
                projectPath: owner?.projectPath ?? claude.cwd,
                gitBranch: gitBranch(at: owner?.worktree?.path ?? claude.cwd),
                status: status(from: claude.status, updated: claude.updatedAt),
                kind: .external(pid: claude.pid),
                claudeSessionId: claude.sessionId,
                usage: info.usage, runs: info.runs, lastUpdated: claude.updatedAt,
                transcriptPath: transcript?.path,
                workDir: owner == nil ? nil : claude.cwd, branch: forked))
        }

        // 3. History: newest transcripts per project, minus anything already live.
        let projectDirs = runningOnly ? [] : (try? FileManager.default.contentsOfDirectory(
            at: claudeProjects, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for dir in projectDirs {
            let dated = ((try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles])) ?? [])
                .filter { $0.pathExtension == "jsonl" }
                .map { ($0, modDate($0)) }
                .sorted { $0.1 > $1.1 }
            let recent = dated.filter { historyCutoff == nil || $0.1 >= historyCutoff! }.prefix(historyPerProject)
            // Older ones the user asked for by name (from the graph).
            let asked = revealed.isEmpty ? [] : dated.filter { d in
                revealed.contains(d.0.deletingPathExtension().lastPathComponent) && !recent.contains { $0.0 == d.0 }
            }
            for (file, mod) in recent + asked {
                let uuid = file.deletingPathExtension().lastPathComponent
                if liveIds.contains(uuid) { continue }
                seenFiles.insert(file.path)
                let info = index.info(for: file)
                // The directory name is a lossy encoding ("-" for "/" and for real hyphens); cwd in the file is exact.
                guard let cwd = info.cwd else { continue }
                // A transcript from an isolated session lives under the sandbox; show it under the real project.
                var projectPath = cwd, isolated = false, sandboxDir: String? = nil
                let sbRoot = Isolation.root(home: home).path + "/"
                if cwd.hasPrefix(sbRoot) {
                    let id = String(cwd.dropFirst(sbRoot.count).split(separator: "/").first ?? "")
                    guard let sb = Isolation.load(id: id, home: home) else { continue }   // sandbox was discarded
                    projectPath = sb.source; isolated = true; sandboxDir = sb.dir
                }
                let owner = isolated ? nil : branches.owner(of: cwd), forked = branches.byID[uuid]
                if let owner { projectPath = owner.projectPath }
                sessions.append(ClaudeSession(
                    id: "hist:\(uuid)",
                    title: forked?.name ?? info.title ?? "Session \(uuid.prefix(8))",
                    projectPath: projectPath,
                    gitBranch: owner?.worktree?.gitBranch ?? gitBranch(at: projectPath),
                    status: .detached, kind: .history,
                    claudeSessionId: uuid,
                    usage: info.usage,
                    // The session has ended, so a run still "active" can only have finished unobserved.
                    runs: info.runs.map { var r = $0; if r.status == .active { r.status = .complete }; return r },
                    lastUpdated: mod,
                    isolated: isolated, sandboxDir: sandboxDir, transcriptPath: file.path,
                    workDir: owner == nil ? nil : cwd, branch: forked))
            }
        }
        index.forget(except: seenFiles)

        for i in sessions.indices {
            if let name = sessions[i].nameKey.flatMap({ names[$0] }) { sessions[i].title = name }
        }

        // 4. Group by project, including user-pinned projects that have no sessions yet.
        var grouped: [String: [ClaudeSession]] = [:]
        for s in sessions { grouped[s.projectPath, default: []].append(s) }
        for p in pinned where grouped[p] == nil { grouped[p] = [] }
        let pinnedSet = Set(pinned)
        return grouped.map { path, list in
            ProjectSection(id: path, name: URL(fileURLWithPath: path).lastPathComponent, path: path,
                           isPinned: pinnedSet.contains(path),
                           sessions: BranchTree.arrange(list.sorted { $0.lastUpdated > $1.lastUpdated }))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: sources

    private func readDaemons() -> [DaemonMetadata] {
        let files = (try? FileManager.default.contentsOfDirectory(at: socketsDir, includingPropertiesForKeys: nil)) ?? []
        var result: [DaemonMetadata] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let meta = try? JSONDecoder().decode(DaemonMetadata.self, from: data) else { continue }
            if !RunningSessions.isRunning(pid: meta.pid) {   // stale: daemon died without cleanup
                try? FileManager.default.removeItem(at: file)
                unlink(meta.socketPath)
                continue
            }
            result.append(meta)
        }
        return result
    }

    private func readLiveClaudes() -> [LiveClaude] {
        let files = (try? FileManager.default.contentsOfDirectory(at: claudeSessions, includingPropertiesForKeys: nil)) ?? []
        var result: [LiveClaude] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let pid = (o["pid"] as? NSNumber)?.int32Value, isAlive(pid),
                  let sid = o["sessionId"] as? String, let cwd = o["cwd"] as? String else { continue }
            let updated = ((o["updatedAt"] as? NSNumber)?.doubleValue).map { Date(timeIntervalSince1970: $0 / 1000) } ?? modDate(file)
            guard startedBy(updated, pid: pid) else { continue }
            result.append(LiveClaude(pid: pid, sessionId: sid, cwd: cwd, name: o["name"] as? String,
                                     status: o["status"] as? String, updatedAt: updated))
        }
        return result
    }

    private func transcriptURL(sessionId: String, cwd: String) -> URL? {
        let direct = URL(fileURLWithPath: Isolation.transcriptDir(forWorkDir: cwd, home: home.path)).appendingPathComponent("\(sessionId).jsonl")
        return FileManager.default.fileExists(atPath: direct.path) ? direct : BranchService.transcript(sessionId, home: home)
    }

    /// claude names a session after its working directory, which for an isolated session is always "work-xx".
    private static func isolatedTitle(_ name: String, isolated: Bool, source: String?) -> String {
        guard isolated, let source, name.hasPrefix("work") else { return name }
        return URL(fileURLWithPath: source).lastPathComponent + "·iso" + name.dropFirst(4)
    }

    private func status(from raw: String?, updated: Date?) -> SessionStatus {
        let s = (raw ?? "").lowercased()
        if s == "busy" || s.contains("work") || s.contains("run") { return .working }
        if s.contains("wait") || s.contains("input") || s.contains("permission") || s.contains("block") { return .needsInput }
        if s == "idle" { return .idle }
        guard let updated else { return .idle }
        return Date().timeIntervalSince(updated) < 4 ? .working : .idle
    }

    private func modDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private func gitBranch(at path: String) -> String {
        var git = URL(fileURLWithPath: path).appendingPathComponent(".git")
        // In a worktree .git is a file: "gitdir: /repo/.git/worktrees/<name>".
        if let link = try? String(contentsOf: git, encoding: .utf8), link.hasPrefix("gitdir: ") {
            git = URL(fileURLWithPath: link.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespacesAndNewlines),
                      relativeTo: URL(fileURLWithPath: path, isDirectory: true))
        }
        let head = git.appendingPathComponent("HEAD")
        guard let text = try? String(contentsOf: head, encoding: .utf8) else { return "no-git" }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("ref: refs/heads/") ? String(t.dropFirst("ref: refs/heads/".count)) : String(t.prefix(8))
    }
}

@MainActor
final class SessionDiscoveryService: ObservableObject {
    @Published var projectSections: [ProjectSection] = []
    @Published var selectedID: String?
    @Published var lastError: String?
    /// Which ended sessions the sidebar lists; changing it rescans at once and is remembered.
    @Published var historyWindow: HistoryWindow {
        didSet {
            defaults.set(historyWindow.rawValue, forKey: "trax.historyWindow")
            refresh()
        }
    }

    /// How much of the list is in. The first full scan reads every listed transcript from the start, which takes seconds,
    /// so the running sessions are listed before it.
    enum Listed { case nothing, running, all }
    @Published private(set) var listed = Listed.nothing

    /// Supplies the secrets (name -> value) to inject for a project; set by the view that owns the keystore.
    var secretEnv: ((String, Bool) -> [String: String])?        // (project, isolated)
    var allSecretValues: (() throws -> [String: String])?         // for transcript redaction
    var branchIndex: (() -> BranchIndex)?                       // sessions Trax forked, from BranchService
    @Published var notice: String?
    private let scanner: SessionScanner
    private let defaults: UserDefaults
    private(set) var names: SessionNames
    private let attention = Attention()
    private var pinned: [String] = []
    private var revealed: Set<String> = []          // ended sessions to list even if they're older than `historyWindow`
    private var timer: Timer?
    private var scanning = false
    private var rescan = false                      // something changed during a scan, so its result is already out of date

    var allSessions: [ClaudeSession] { projectSections.flatMap(\.sessions) }
    var selectedSession: ClaudeSession? { allSessions.first { $0.id == selectedID } }

    /// Subagent activity per teammate type across every known session.
    var teammateStats: [String: TeammateStats] {
        var stats: [String: TeammateStats] = [:]
        var seen = Set<String>()        // a forked transcript repeats its parent's runs; count each once
        for run in allSessions.flatMap(\.runs) where seen.insert(run.id).inserted {
            var s = stats[run.type, default: TeammateStats()]
            switch run.status {
            case .active: s.active += 1
            case .complete: s.complete += 1
            case .failed: s.failed += 1
            }
            s.tokens += run.tokens
            stats[run.type] = s
        }
        return stats
    }

    init(scanner: SessionScanner = SessionScanner(), defaults: UserDefaults = .standard, interval: TimeInterval = 2) {
        self.scanner = scanner
        self.defaults = defaults
        names = SessionNames(home: scanner.home)
        _historyWindow = Published(initialValue: .stored(in: defaults))
        try? FileManager.default.createDirectory(
            at: scanner.socketsDir, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        pinned = scanner.loadPinned()
        refresh()
        attention.open = { [weak self] id in
            self?.selectedID = id
            AppDelegate.showMain?()
        }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                if let self, !self.scanning { self.refresh(priority: .utility) }
            }
        }
    }

    /// Someone is usually waiting for the result; only the timer asks for a low priority.
    func refresh(priority: TaskPriority = .userInitiated) {
        guard !scanning else { rescan = true; return }
        scanning = true
        rescan = false
        let runningOnly = listed == .nothing
        let scanner = self.scanner
        let pinned = self.pinned
        let history = self.historyWindow
        let branches = branchIndex?() ?? BranchIndex(), revealed = self.revealed, names = self.names.byKey
        Task.detached(priority: priority) {
            let sections = scanner.scan(pinned: pinned, history: history, branches: branches, revealed: revealed,
                                        names: names, runningOnly: runningOnly)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.projectSections = sections
                self.attention.update(self.allSessions, selected: self.selectedID)
                self.listed = runningOnly ? .running : .all
                self.scanning = false
                if runningOnly || self.rescan { self.refresh() }
            }
        }
    }

    // MARK: projects

    func addProject(path: String) {
        guard !pinned.contains(path) else { return }
        pinned.append(path)
        scanner.savePinned(pinned)
        refresh()
    }

    func removeProject(path: String) {
        pinned.removeAll { $0 == path }
        scanner.savePinned(pinned)
        refresh()
    }

    // MARK: launching, resuming, taking over

    /// Returns false if the daemon couldn't be started (`lastError` says why).
    @discardableResult
    func createNewSession(in projectPath: String, agentName: String? = nil, resumeId: String? = nil, sandbox: Sandbox? = nil,
                          shell: Bool = false, claudeArgs: [String] = []) -> Bool {
        let daemonId = Isolation.newID(for: sandbox?.source ?? projectPath)     // unique, or two would share a socket

        guard let daemonURL = daemonExecutable() else {
            lastError = "TraxPTYDaemon not found next to the Trax executable. Run `swift build` first."
            return false
        }
        var args = ["--daemon", daemonId, projectPath]
        if shell { args.append("--shell") }
        if let agentName, !agentName.isEmpty { args += ["--agent", agentName] }
        if let resumeId, !resumeId.isEmpty { args += ["--resume", resumeId] }
        if let sandbox {
            // Rewritten on every launch so a resumed sandbox never keeps older rules.
            do { try Isolation.writeSettings(sandbox) } catch { lastError = "Couldn't write the sandbox settings: \(error.localizedDescription)"; return false }
            args += ["--isolated", sandbox.dir, "--source", sandbox.source, "--scrub-env"]
            for a in Isolation.claudeArguments(for: sandbox) { args += ["--claude-arg", a] }
        }

        for a in claudeArgs { args += ["--claude-arg", a] }

        let proc = Process()
        proc.executableURL = daemonURL
        proc.arguments = args
        // Secrets go in the daemon's environment, not its arguments (which `ps` would show).
        // They are scoped by project, so a worktree gets those of the project it was forked from.
        let scope = branchIndex?().owner(of: projectPath)?.projectPath ?? projectPath
        let secrets = secretEnv?(sandbox?.source ?? scope, sandbox != nil) ?? [:]
        if !secrets.isEmpty {
            var env = ProcessInfo.processInfo.environment
            for (k, v) in secrets { env["TRAX_SECRET_\(k)"] = v }
            proc.environment = env
        }
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch {
            lastError = "Could not start daemon: \(error.localizedDescription)"
            return false
        }

        let sockPath = scanner.socketsDir.appendingPathComponent("\(daemonId).sock").path
        Task { @MainActor in
            for _ in 0..<80 where !FileManager.default.fileExists(atPath: sockPath) {
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            guard FileManager.default.fileExists(atPath: sockPath) else {
                lastError = "Daemon did not come up for \(projectPath)."
                return
            }
            selectedID = "trax:\(daemonId)"
            refresh()
        }
        return true
    }

    /// Starts the forked conversation `BranchService` has just recorded.
    func startFork(_ b: SessionBranch) -> Bool {
        createNewSession(in: b.workDir, resumeId: b.parentID, claudeArgs: BranchService.forkArguments(b))
    }

    /// Where a new session or shell starts: the selected session's project, otherwise the home directory.
    var currentProject: String {
        selectedSession?.projectPath ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    /// Selects a session by Claude's id, listing it first if it's too old to be in the sidebar.
    func show(session id: String) {
        if let s = allSessions.first(where: { $0.claudeSessionId == id }) { selectedID = s.id; return }
        revealed.insert(id)
        selectedID = "hist:\(id)"
        refresh()
    }

    /// An empty name goes back to the session's own title.
    func rename(_ session: ClaudeSession, to raw: String) throws {
        guard let key = session.nameKey else { return }
        let name = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        try names.set(name.isEmpty ? nil : String(name.prefix(60)), for: [key])
        refresh()
    }

    func newShell(in project: String? = nil) { createNewSession(in: project ?? currentProject, shell: true) }
    func newClaude(in project: String? = nil) { createNewSession(in: project ?? currentProject) }

    func resume(_ session: ClaudeSession) {
        guard let id = session.claudeSessionId else { return }
        if session.isolated, let sb = sandbox(of: session) {
            createNewSession(in: sb.work, resumeId: id, sandbox: sb)      // back into the same sandbox
        } else {
            createNewSession(in: session.launchDir, resumeId: id)
        }
    }

    /// Clones the project into a fresh sandbox and starts a sandboxed session there with the given test instructions.
    func startIsolated(project: String, instructions: String) async throws {
        let sb = try await Task.detached(priority: .userInitiated) {
            try Isolation.prepare(project: project, instructions: instructions)
        }.value
        if Task.isCancelled { try? Isolation.discard(sb); throw CancellationError() }
        createNewSession(in: sb.work, sandbox: sb)
    }

    func discardSandbox(_ session: ClaudeSession) {
        guard session.isolated, !session.isLive, let dir = session.sandboxDir, let sb = sandbox(of: session) else { return }
        // Another conversation may be running in the same sandbox.
        guard !allSessions.contains(where: { $0.isLive && ($0.sandboxDir == dir || $0.launchDir.hasPrefix(dir + "/")) }) else {
            lastError = "A session is still running in that sandbox. Stop it first."
            return
        }
        do {
            try Isolation.discard(sb)
            try? names.set(nil, for: allSessions.filter { $0.sandboxDir == dir }.compactMap(\.nameKey))
            notice = "Discarded sandbox \(sb.id) and its conversation. The original project was not touched."; refresh()
        } catch { lastError = "Couldn't finish discarding the sandbox: \(error.localizedDescription)"; refresh() }
    }

    private func sandbox(of session: ClaudeSession) -> Sandbox? {
        session.sandboxDir.flatMap { Isolation.load(id: URL(fileURLWithPath: $0).lastPathComponent) }
    }

    /// Writes a readable .md and a redacted .jsonl, then reveals them. Known secret values are replaced with «NAME».
    func exportTranscript(_ session: ClaudeSession) {
        guard let path = session.transcriptPath else { lastError = "This session has no transcript on disk yet."; return }
        let folder = session.sandboxDir.map { URL(fileURLWithPath: $0).appendingPathComponent("exports") }
            ?? scanner.home.appendingPathComponent(".trax/exports")
        do {
            let md = try TranscriptExporter.export(transcript: URL(fileURLWithPath: path), title: session.title,
                                                   to: folder, redacting: allSecretValues?() ?? [:])
            NSWorkspace.shared.activateFileViewerSelecting([md])
            notice = "Exported to \(folder.path.replacingOccurrences(of: scanner.home.path, with: "~")). Known secret values were redacted."
        } catch { lastError = "Export failed: \(error.localizedDescription)" }
    }

    /// Stop a `claude` running elsewhere, then resume the same conversation under a Trax daemon.
    func takeOver(_ session: ClaudeSession) {
        guard case .external(let pid) = session.kind, let id = session.claudeSessionId else { return }
        // The confirmation may have been open a while.
        guard startedBy(session.lastUpdated, pid: pid) else { lastError = "That process has already ended."; refresh(); return }
        kill(pid, SIGTERM)
        Task { @MainActor in
            for _ in 0..<60 where isAlive(pid) {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            if isAlive(pid) {
                lastError = "Process \(pid) did not exit after SIGTERM; not taking over."
                return
            }
            createNewSession(in: session.launchDir, resumeId: id)
        }
    }

    /// Ask a Trax-owned session to end (SIGTERM to its daemon, which hangs up claude).
    func stop(_ session: ClaudeSession) {
        guard case .trax(let sock) = session.kind else { return }
        let meta = URL(fileURLWithPath: sock).deletingPathExtension().appendingPathExtension("json")
        if let data = try? Data(contentsOf: meta),
           let m = try? JSONDecoder().decode(DaemonMetadata.self, from: data), RunningSessions.isRunning(pid: m.pid) {
            kill(m.pid, SIGTERM)
        }
    }

    private func daemonExecutable() -> URL? {
        let candidates = [
            ProcessInfo.processInfo.environment["TRAX_DAEMON"].map { URL(fileURLWithPath: $0) },
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("TraxPTYDaemon"),
            Bundle.main.resourceURL?.appendingPathComponent("TraxPTYDaemon"),
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}
