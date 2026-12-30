import Foundation
import Combine

enum ForgeError: LocalizedError {
    case badName(String), badSource(String), duplicate(String), git(String), notADirectory(String), exists(String), store(String)
    var errorDescription: String? {
        switch self {
        case .badName(let n): "Refusing unsafe name “\(n)”."
        case .badSource(let s): "Can't use “\(s)” as a forge source."
        case .duplicate(let n): "A forge named “\(n)” is already added."
        case .git(let m): "git: \(m)"
        case .notADirectory(let p): "\(p) is not a folder."
        case .exists(let p): "\(p) already exists and wasn't loaded from a forge."
        case .store(let m): m
        }
    }
}

/// Where each kind lives inside a forge. `.claude/…` is also scanned so an ordinary project repo works as a forge.
private let layout: [(ForgeKind, String)] = [
    (.agent, "agents"), (.agent, ".claude/agents"),
    (.skill, "skills"), (.skill, ".claude/skills"),
    (.instruction, "instructions"), (.prompt, "prompts"),
]

@MainActor
final class ForgeService: ObservableObject {
    @Published var forges: [Forge] = []
    @Published var items: [ForgeItem] = []
    @Published var busy: String?
    @Published var notice: String?
    /// Set if forges.json exists but can't be read. Nothing is saved then, so the file isn't overwritten.
    @Published private(set) var loadError: String?

    let root: URL                       // ~/.trax/forges (clones live here)
    private let registry: URL           // ~/.trax/forges.json
    private let fm = FileManager.default

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        root = home.appendingPathComponent(".trax/forges", isDirectory: true)
        registry = home.appendingPathComponent(".trax/forges.json")
        if fm.fileExists(atPath: registry.path) {
            do { forges = try JSONDecoder().decode([Forge].self, from: Data(contentsOf: registry)) }
            catch { loadError = "~/.trax/forges.json can't be read, so forges are off until it's repaired or moved away." }
        }
        rescan()
    }

    // MARK: names and paths

    /// Names become file and directory names inside a user's project, so keep them to a plain slug.
    nonisolated static func isSafeName(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 100, !s.hasPrefix("."), s != "..", s != "." else { return false }
        return s.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) }
    }

    // MARK: registry

    private func persist() throws {
        if let loadError { throw ForgeError.store(loadError) }
        try fm.createDirectory(at: registry.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(forges).write(to: registry, options: .atomic)
    }

    func rescan() {
        items = forges.flatMap { scan($0) }
    }

    private func scan(_ forge: Forge) -> [ForgeItem] {
        let base = URL(fileURLWithPath: forge.path)
        var found: [ForgeItem] = []
        var seen = Set<String>()
        for (kind, rel) in layout {
            let dir = base.appendingPathComponent(rel, isDirectory: true)
            let entries = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let isLink = (try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
                if isLink { continue }                       // never follow links out of the forge
                var name = entry.lastPathComponent
                var file = entry
                if kind == .skill {
                    file = entry.appendingPathComponent("SKILL.md")
                    guard fm.fileExists(atPath: file.path) else { continue }
                } else {
                    guard entry.pathExtension == "md" else { continue }
                    name = entry.deletingPathExtension().lastPathComponent
                }
                guard Self.isSafeName(name), seen.insert("\(kind.rawValue)/\(name)").inserted else { continue }
                let raw = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                let (front, body) = Frontmatter.split(raw)
                let desc = front["description"]
                    ?? String(body.split(separator: "\n").first(where: { !$0.hasPrefix("#") && !$0.isEmpty })?.prefix(90) ?? "")
                found.append(ForgeItem(forge: forge.name, kind: kind, name: name, description: desc, url: entry))
            }
        }
        return found
    }

    // MARK: git

    /// Runs git with remote-command transports disabled (a hostile URL such as `ext::sh -c …` would otherwise execute).
    nonisolated private static func git(_ args: [String], in dir: String? = nil) async throws -> String {
        try await Task.detached(priority: .utility) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-c", "protocol.ext.allow=never", "-c", "core.hooksPath=/dev/null"] + args
            if let dir { p.currentDirectoryURL = URL(fileURLWithPath: dir) }
            var env = ProcessInfo.processInfo.environment
            env["GIT_ALLOW_PROTOCOL"] = "https:ssh:git:file"
            env["GIT_TERMINAL_PROMPT"] = "0"
            p.environment = env
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err
            try p.run()
            let o = out.fileHandleForReading.readDataToEndOfFile()
            let e = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                throw ForgeError.git(String(decoding: e, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return String(decoding: o, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }

    func commit(of forge: Forge) async -> String {
        (try? await Self.git(["rev-parse", "--short", "HEAD"], in: forge.path)) ?? "local"
    }

    // MARK: add / pull / remove

    func add(source raw: String) async throws {
        if let loadError { throw ForgeError.store(loadError) }       // before cloning anything
        let source = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, !source.hasPrefix("-") else { throw ForgeError.badSource(raw) }
        busy = "Adding forge…"; defer { busy = nil }

        let isRemote = source.contains("://") || source.hasPrefix("git@")
        var forge: Forge
        if isRemote {
            guard !source.lowercased().hasPrefix("ext:") else { throw ForgeError.badSource(source) }
            let slug = Self.slug(from: source)
            guard Self.isSafeName(slug) else { throw ForgeError.badSource(source) }
            guard !forges.contains(where: { $0.name == slug }) else { throw ForgeError.duplicate(slug) }
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let dest = root.appendingPathComponent(slug).path
            _ = try await Self.git(["clone", "--depth", "1", "--", source, dest])
            forge = Forge(name: slug, source: source, path: dest)
        } else {
            let path = (source as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { throw ForgeError.notADirectory(path) }
            let name = URL(fileURLWithPath: path).lastPathComponent
            guard Self.isSafeName(name) else { throw ForgeError.badSource(source) }
            guard !forges.contains(where: { $0.name == name }) else { throw ForgeError.duplicate(name) }
            forge = Forge(name: name, source: nil, path: path)
        }
        forges.append(forge); rescan()
        try persist()
    }

    func pull(_ forge: Forge) async {
        guard forge.source != nil else { notice = "\(forge.name) is a local folder; nothing to pull."; return }
        busy = "Pulling \(forge.name)…"; defer { busy = nil }
        do { _ = try await Self.git(["pull", "--ff-only"], in: forge.path); rescan(); notice = "\(forge.name) is up to date." }
        catch { notice = error.localizedDescription }
    }

    /// Removes the registration; deletes the clone only if Trax made it (never a local folder).
    func remove(_ forge: Forge) {
        forges.removeAll { $0.id == forge.id }
        if forge.source != nil, URL(fileURLWithPath: forge.path).deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL {
            try? fm.removeItem(atPath: forge.path)
        }
        rescan()
        do { try persist() } catch { notice = error.localizedDescription }
    }

    nonisolated static func slug(from source: String) -> String {
        var last = source.split(whereSeparator: { "/:".contains($0) }).last.map(String.init) ?? "forge"
        if last.hasSuffix(".git") { last.removeLast(4) }
        return String(last.map { $0.isLetter || $0.isNumber || "-_.".contains($0) ? $0 : "-" }).trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    // MARK: loading into projects

    private func lockURL(_ project: String) -> URL {
        URL(fileURLWithPath: project).appendingPathComponent(".claude/forge.lock.json")
    }

    func loaded(in project: String) -> [ForgeLockEntry] { (try? readLock(project)) ?? [] }

    /// Throws if the lock file is there but can't be read, so that it's never replaced by a shorter one.
    private func readLock(_ project: String) throws -> [ForgeLockEntry] {
        guard fm.fileExists(atPath: lockURL(project).path) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        do { return try dec.decode([ForgeLockEntry].self, from: Data(contentsOf: lockURL(project))) }
        catch { throw ForgeError.store("\(lockURL(project).path) can't be read. Repair it or move it away, then try again.") }
    }

    private func saveLock(_ entries: [ForgeLockEntry], project: String) throws {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try fm.createDirectory(at: lockURL(project).deletingLastPathComponent(), withIntermediateDirectories: true)
        try enc.encode(entries).write(to: lockURL(project), options: .atomic)
    }

    /// Copies an agent, skill or instruction into the project. Prompts aren't installed; paste them into a session.
    func install(_ item: ForgeItem, into project: String) async throws {
        guard Self.isSafeName(item.name) else { throw ForgeError.badName(item.name) }
        guard let forge = forges.first(where: { $0.name == item.forge }) else { throw ForgeError.badSource(item.forge) }
        let proj = URL(fileURLWithPath: project)
        let claude = proj.appendingPathComponent(".claude", isDirectory: true)
        var lock = try readLock(project)
        let already = lock.contains { $0.forge == item.forge && $0.kind == item.kind && $0.name == item.name }

        switch item.kind {
        case .agent:
            let dest = claude.appendingPathComponent("agents/\(item.name).md")
            try replaceFile(from: item.url, to: dest, overwrite: already)
        case .skill:
            let dest = claude.appendingPathComponent("skills/\(item.name)", isDirectory: true)
            try replaceTree(from: item.url, to: dest, overwrite: already)
        case .instruction:
            let dest = claude.appendingPathComponent("forge/\(item.name).md")
            _ = try TextFile.read(proj.appendingPathComponent("CLAUDE.md"))     // fail before copying anything
            try replaceFile(from: item.url, to: dest, overwrite: already)
            try ensureImport("@.claude/forge/\(item.name).md", in: proj.appendingPathComponent("CLAUDE.md"))
        case .prompt:
            throw ForgeError.badName("prompts are pasted into a session, not installed")
        }
        lock.removeAll { $0.forge == item.forge && $0.kind == item.kind && $0.name == item.name }
        lock.append(ForgeLockEntry(forge: item.forge, kind: item.kind, name: item.name,
                                   commit: await commit(of: forge), installedAt: Date()))
        try saveLock(lock, project: project)
        rescan()
    }

    func uninstall(_ entry: ForgeLockEntry, from project: String) throws {
        guard Self.isSafeName(entry.name) else { throw ForgeError.badName(entry.name) }
        let lock = try readLock(project)                                         // before removing anything
        let proj = URL(fileURLWithPath: project), claude = proj.appendingPathComponent(".claude")
        switch entry.kind {
        case .agent: try? fm.removeItem(at: claude.appendingPathComponent("agents/\(entry.name).md"))
        case .skill: try? fm.removeItem(at: claude.appendingPathComponent("skills/\(entry.name)"))
        case .instruction:
            try? fm.removeItem(at: claude.appendingPathComponent("forge/\(entry.name).md"))
            try removeImport("@.claude/forge/\(entry.name).md", in: proj.appendingPathComponent("CLAUDE.md"))
        case .prompt: break
        }
        try saveLock(lock.filter { $0 != entry }, project: project)
    }

    // MARK: file helpers

    private func replaceFile(from src: URL, to dest: URL, overwrite: Bool) throws {
        if fm.fileExists(atPath: dest.path) {
            guard overwrite else { throw ForgeError.exists(dest.path) }   // don't clobber the user's own file
            try fm.removeItem(at: dest)
        }
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: src, to: dest)
    }

    /// Copies a directory, skipping symlinks so a forge can't smuggle in links to files elsewhere.
    private func replaceTree(from src: URL, to dest: URL, overwrite: Bool) throws {
        if fm.fileExists(atPath: dest.path) {
            guard overwrite else { throw ForgeError.exists(dest.path) }
            try fm.removeItem(at: dest)
        }
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let base = src.standardizedFileURL.path
        guard let walker = fm.enumerator(at: src, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey]) else { return }
        for case let url as URL in walker {
            let v = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            // Skip links. (Don't call skipDescendants() here: on a non-directory it skips the remaining siblings.)
            if v.isSymbolicLink == true { continue }
            let rel = String(url.standardizedFileURL.path.dropFirst(base.count + 1))
            guard !rel.hasPrefix(".git"), !rel.contains("..") else { continue }
            let target = dest.appendingPathComponent(rel)
            if v.isDirectory == true { try fm.createDirectory(at: target, withIntermediateDirectories: true) }
            else { try fm.copyItem(at: url, to: target) }
        }
    }

    private func ensureImport(_ line: String, in file: URL) throws {
        var text = try TextFile.read(file) ?? ""
        guard !text.components(separatedBy: "\n").contains(line) else { return }
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        try TextFile.write(text + line + "\n", to: file)
    }

    private func removeImport(_ line: String, in file: URL) throws {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let kept = text.components(separatedBy: "\n").filter { $0 != line }.joined(separator: "\n")
        try TextFile.write(kept, to: file)
    }
}
