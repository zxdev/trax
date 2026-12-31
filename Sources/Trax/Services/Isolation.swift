import Foundation

struct Sandbox: Codable, Hashable {
    let id: String
    let source: String          // the real project the work copy was cloned from
    let dir: String             // ~/.trax/sandboxes/<id>
    var work: String { dir + "/work" }
    var settings: String { dir + "/settings.json" }
    var instructions: String { dir + "/test-instructions.md" }
    var exports: String { dir + "/exports" }
}

enum IsolationError: LocalizedError {
    case unsafeSource(String), cloneFailed(String), missing(String)
    var errorDescription: String? {
        switch self {
        case .unsafeSource(let m): m
        case .cloneFailed(let m): "Couldn't copy the project: \(m)"
        case .missing(let p): "\(p) doesn't exist."
        }
    }
}

/// Isolated mode: a fresh clone of the project, run by claude with a generated settings file that makes the session
/// BLIND to every other Claude session on the machine: their transcripts, the live-session registry, global history and
/// Trax's own state are unreadable, and the peer tools (ListAgents/SendMessage) are removed.
///
/// Enforcement is Claude Code's own supported sandbox (`sandbox.filesystem`) and permission rules, passed with
/// `--settings`; Trax does not call `sandbox-exec`. Scope, honestly: it governs the commands claude runs and its
/// file tools. It is not a security boundary against a determined attacker (the network is open).
enum Isolation {
    static func root(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".trax/sandboxes", isDirectory: true)
    }

    /// Where claude keeps the transcript and memory for a working directory (every non-alphanumeric becomes "-").
    static func transcriptDir(forWorkDir work: String, home: String) -> String {
        home + "/.claude/projects/" + String(work.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    /// Names a session or sandbox. The random part keeps two made in the same second apart.
    static func newID(for folder: String) -> String {
        let slug = String(URL(fileURLWithPath: folder).lastPathComponent.map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(16))
        return "\(slug)-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6))"
    }

    /// Both spellings of a path ("/tmp/x" and "/private/tmp/x"): the kernel matches resolved paths, users type either.
    private static func spellings(_ path: String) -> [String] {
        // realpath(3), not Foundation's resolvingSymlinksInPath(), which rewrites /private/tmp back to /tmp.
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let resolved = realpath(path, &buf) != nil ? String(cString: buf) : path
        return Array(Set([path, resolved])).sorted()
    }

    /// Read rules for Trax's own state. Not a blanket `~/.trax/**`: the sandbox's working directory lives under
    /// ~/.trax too, and a Read deny also stops the Write/Edit tools, which would cripple the session. So: the state
    /// files and folders by name, plus every OTHER sandbox that exists when this one is launched.
    static func traxsStateDenials(excluding id: String, home: String) -> [String] {
        let state = ["sockets/**", "forges/**", "exports/**", "worktrees/**", "branches.json", "names.json", "keystore.json", "forges.json", "projects.json"].map { "Read(~/.trax/\($0))" }
        let others = ((try? FileManager.default.contentsOfDirectory(atPath: home + "/.trax/sandboxes")) ?? [])
            .filter { $0 != id && !$0.hasPrefix(".") }.sorted().map { "Read(~/.trax/sandboxes/\($0)/**)" }
        return state + others
    }

    /// The `--settings` JSON for one sandbox.
    static func settings(for sb: Sandbox, home: String) -> Data {
        let own = transcriptDir(forWorkDir: sb.work, home: home)
        // These two lists feed both rules below: commands (sandbox) and the Read tool (permissions).
        let claudeDirs = ["projects", "sessions", "file-history", "session-env", "shell-snapshots", "todos", "tasks",
                          "plans", "paste-cache", "debug", "backups"]
        // .claude.json lists every project and the MCP servers, whose settings can hold keys; backups/ has old copies of it.
        let claudeFiles = [".claude/history.jsonl", ".claude.json", ".claude.json.backup"]
        let denyRead = claudeDirs.map { "\(home)/.claude/\($0)" }
            + claudeFiles.map { "\(home)/\($0)" }
            + ["\(home)/.trax", "/private/tmp/cc-socks", "/tmp/cc-socks"]
        let src = spellings(sb.source)
        let permissionDeny =
            claudeDirs.map { "Read(~/.claude/\($0)/**)" }
            + claudeFiles.map { "Read(~/\($0))" }
            + traxsStateDenials(excluding: sb.id, home: home)
            + src.map { "Edit(/\($0)/**)" }       // "//abs" is Claude's absolute-path syntax; Edit rules cover Write too
        let obj: [String: Any] = [
            "sandbox": [
                "enabled": true,
                "autoAllowBashIfSandboxed": true,
                "allowUnsandboxedCommands": false,                    // a command can't opt out of the sandbox
                "filesystem": [
                    "denyRead": denyRead,
                    "allowRead": [own, sb.dir],                       // its own transcript and sandbox stay readable
                    "denyWrite": src,                                 // the original project is never writable
                ],
            ] as [String: Any],
            "permissions": ["deny": permissionDeny],
            "plansDirectory": "./.claude/plans",                      // in the clone: a Read deny on ~/.claude/plans also stops writes
        ]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// Extra claude arguments that make a session isolated.
    static func claudeArguments(for sb: Sandbox) -> [String] {
        ["--settings", sb.settings,
         "--disallowedTools", "ListAgents,SendMessage",               // no discovering or messaging other sessions
         "--append-system-prompt-file", sb.instructions]
    }

    static func writeSettings(_ sb: Sandbox, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        try settings(for: sb, home: home.standardizedFileURL.path)
            .write(to: URL(fileURLWithPath: sb.settings), options: .atomic)
    }

    // MARK: prepare / discard

    /// Clones `project` (APFS copy-on-write, so large trees are instant) and writes the settings and instructions.
    static func prepare(project: String, instructions: String, id: String? = nil,
                        home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> Sandbox {
        let fm = FileManager.default
        let src = URL(fileURLWithPath: project).standardizedFileURL.path
        let homePath = home.standardizedFileURL.path
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: src, isDirectory: &isDir), isDir.boolValue else { throw IsolationError.missing(src) }
        // Cloning your home directory (or / ) would copy everything, including the sandbox being created.
        if src == "/" || homePath == src || homePath.hasPrefix(src + "/") {
            throw IsolationError.unsafeSource("“\(src)” contains your home folder, so it can't be cloned. Pick a project folder inside it.")
        }
        if src.hasPrefix(homePath + "/.trax") { throw IsolationError.unsafeSource("That folder is inside Trax's own storage.") }

        let sid = id ?? newID(for: src)
        // Keep the path as given (not standardized: /private/tmp would become /tmp) so sessions group under the same project.
        let given = project.count > 1 && project.hasSuffix("/") ? String(project.dropLast()) : project
        let sb = Sandbox(id: sid, source: given, dir: root(home: home).appendingPathComponent(sid).path)
        try fm.createDirectory(atPath: sb.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let cp = Process()
        cp.executableURL = URL(fileURLWithPath: "/bin/cp")
        cp.arguments = ["-cR", src, sb.work]               // -c: clonefile(2) where the volume supports it
        let err = Pipe(); cp.standardError = err
        try cp.run()
        let errors = err.fileHandleForReading.readDataToEndOfFile()     // before waiting: a full pipe would stall cp
        cp.waitUntilExit()
        guard cp.terminationStatus == 0 else {
            let msg = String(decoding: errors, as: UTF8.self)
            try? fm.removeItem(atPath: sb.dir)
            throw IsolationError.cloneFailed(msg.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        try writeSettings(sb, home: home)
        try instructions.write(toFile: sb.instructions, atomically: true, encoding: .utf8)
        try fm.createDirectory(atPath: sb.exports, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(sb).write(to: URL(fileURLWithPath: sb.dir + "/meta.json"))
        return sb
    }

    static func load(id: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Sandbox? {
        guard let data = try? Data(contentsOf: root(home: home).appendingPathComponent(id).appendingPathComponent("meta.json")) else { return nil }
        return try? JSONDecoder().decode(Sandbox.self, from: data)
    }

    /// Deletes a sandbox (only a directory directly inside ~/.trax/sandboxes) and the conversations held in it.
    /// The clone goes first, as the part most likely to fail: the sandbox and its conversation are then still there to retry.
    static func discard(_ sb: Sandbox, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let dir = URL(fileURLWithPath: sb.dir).standardizedFileURL
        guard dir.deletingLastPathComponent().path == root(home: home).standardizedFileURL.path,
              !sb.id.isEmpty, !sb.id.contains("/") else { throw IsolationError.unsafeSource("Refusing to delete \(sb.dir).") }
        let fm = FileManager.default
        if fm.fileExists(atPath: sb.work) { try fm.removeItem(atPath: sb.work) }
        try fm.removeItem(at: dir)
        let conversations = transcriptDir(forWorkDir: sb.work, home: home.standardizedFileURL.path)      // the clone's path is unique to it
        if fm.fileExists(atPath: conversations) { try fm.removeItem(atPath: conversations) }
    }
}
