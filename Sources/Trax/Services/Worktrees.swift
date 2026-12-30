import Foundation

/// Gives a branch its own copy of the code: a git worktree on a new git branch, starting from what the parent sees now,
/// including uncommitted edits. The parent's files, index and stash list are never changed.
enum Worktrees {
    static let maxUntracked = 5_000

    static func root(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".trax/worktrees", isDirectory: true)
    }

    /// The repository containing `dir`, or nil. Refuses one that contains the home folder (a dotfiles repository).
    static func repository(of dir: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        guard let top = try? git(["rev-parse", "--show-toplevel"], in: dir), !top.isEmpty,
              (try? git(["rev-parse", "--verify", "HEAD"], in: dir)) != nil else { return nil }      // no commits yet
        let h = real(home.path)
        return top == "/" || h == top || h.hasPrefix(top + "/") ? nil : top
    }

    /// realpath(3), as git and claude report paths. Foundation's resolvingSymlinksInPath() turns /private/tmp back into /tmp.
    private static func real(_ path: String) -> String {
        guard let p = realpath(path, nil) else { return path }
        defer { free(p) }
        return String(cString: p)
    }

    static func slug(_ name: String) -> String {
        let s = name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        let joined = String(s).split(separator: "-").joined(separator: "-")
        return joined.isEmpty ? "branch" : String(joined.prefix(32))
    }

    /// Returns the worktree and the directory inside it that matches `dir` (which may be below the repository's top).
    static func create(from dir: String, name: String, id: String,
                       home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> (info: WorktreeInfo, workDir: String) {
        guard let repo = repository(of: dir, home: home) else {
            throw BranchError.git("\(dir) isn't in a git repository Trax can branch (it needs at least one commit, and can't contain your home folder).")
        }
        let fm = FileManager.default
        let prefix = try git(["rev-parse", "--show-prefix"], in: dir)
        let untracked = try git(["ls-files", "--others", "--exclude-standard", "-z"], in: repo)
            .split(separator: "\0").map(String.init)
        guard untracked.count <= maxUntracked else {
            throw BranchError.git("there are \(untracked.count) untracked files to copy. Ignore some of them, or fork without a worktree.")
        }

        let short = String(id.prefix(8)).lowercased()
        var branch = "trax/\(slug(name))"
        if (try? git(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: repo)) != nil { branch += "-\(short)" }
        try fm.createDirectory(at: root(home: home), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = real(root(home: home).path) + "/\(slug(name))-\(short)"

        // A commit object holding the tracked changes. Unlike `git stash push` it touches neither the files nor the stash list.
        let snapshot = try git(["-c", "user.name=Trax", "-c", "user.email=trax@localhost", "stash", "create"], in: repo)
        _ = try git(["worktree", "add", "--quiet", "-b", branch, path, "HEAD"], in: repo)
        do {
            if !snapshot.isEmpty { _ = try git(["stash", "apply", "--quiet", snapshot], in: path) }
            for rel in untracked {
                let from = URL(fileURLWithPath: repo).appendingPathComponent(rel)
                let to = URL(fileURLWithPath: path).appendingPathComponent(rel)
                guard !fm.fileExists(atPath: to.path) else { continue }
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: from, to: to)
            }
            let work = prefix.isEmpty ? path : path + "/" + prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            try fm.createDirectory(atPath: work, withIntermediateDirectories: true)
            return (WorktreeInfo(repo: repo, path: path, gitBranch: branch), work)
        } catch {
            undo(WorktreeInfo(repo: repo, path: path, gitBranch: branch))
            throw error
        }
    }

    /// Takes back a worktree that was created moments ago and never used. Not for anything a session has run in.
    static func undo(_ w: WorktreeInfo) {
        guard let store = try? gitDir(of: w) else { return }
        _ = try? git(["--git-dir", store, "worktree", "remove", "--force", w.path], in: "/")
        _ = try? git(["--git-dir", store, "branch", "--quiet", "-D", w.gitBranch], in: "/")
    }

    /// Removes the worktree's folder. git refuses if it holds uncommitted or untracked files, and the git branch is kept.
    static func remove(_ w: WorktreeInfo) throws {
        _ = try git(["--git-dir", gitDir(of: w), "worktree", "remove", w.path], in: "/")
    }

    /// The shared repository, asked of the worktree itself: `repo` may be another worktree that is gone by now.
    private static func gitDir(of w: WorktreeInfo) throws -> String {
        try git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: w.path)
    }

    /// "2 commits, 3 uncommitted files" on the branch, for the merge sheet.
    static func summary(_ w: WorktreeInfo) -> String? {
        guard FileManager.default.fileExists(atPath: w.path),
              let status = try? git(["status", "--porcelain"], in: w.path),
              let ahead = try? git(["rev-list", "--count", "\(w.gitBranch)", "--not", "HEAD"], in: w.repo) else { return nil }
        let dirty = status.split(separator: "\n").count
        return "\(ahead) commit\(ahead == "1" ? "" : "s") not in the parent, \(dirty) uncommitted file\(dirty == 1 ? "" : "s")"
    }

    static func git(_ args: [String], in dir: String) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-c", "core.hooksPath=/dev/null"] + args
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_TERMINAL_PROMPT"] = "0"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = err
        do { try p.run() } catch { throw BranchError.git(error.localizedDescription) }
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw BranchError.git(String(decoding: e, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return String(decoding: o, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
}
