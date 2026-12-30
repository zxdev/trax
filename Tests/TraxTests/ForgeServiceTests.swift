import Foundation
import Testing
@testable import Trax

@MainActor @Suite struct ForgeServiceTests {
    /// A git repo laid out like a forge, a fake HOME for Trax, and a project to load things into.
    private struct World {
        let tmp = TempDir()
        let forge: String, home: URL, project: String
        init() throws {
            forge = tmp.mkdir("forge"); project = tmp.mkdir("proj")
            home = tmp.url.appendingPathComponent("home"); _ = tmp.mkdir("home")
            tmp.write("forge/agents/a.md", "---\nname: a\ndescription: Reviews code\nmodel: sonnet\n---\nBody A\n")
            tmp.write("forge/agents/bad name.md", "unsafe name\n"); tmp.write("forge/agents/.hidden.md", "hidden\n")
            tmp.write("forge/skills/s/SKILL.md", "---\nname: s\ndescription: A skill\n---\nSkill body\n")
            tmp.write("forge/skills/s/scripts/x.sh", "echo hi\n")
            try FileManager.default.createSymbolicLink(atPath: forge + "/skills/s/leak.txt", withDestinationPath: "/etc/passwd")
            tmp.write("forge/instructions/i.md", "# Rules\nAlways test first.\n")
            tmp.write("forge/prompts/p.md", "Summarize the diff in 5 bullets.\n")
            try run("/usr/bin/git", ["init", "-q"], in: forge)
            try run("/usr/bin/git", ["add", "-A"], in: forge)
            try run("/usr/bin/git", ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "init"], in: forge)
        }
        @MainActor func service() -> ForgeService { ForgeService(home: home) }
    }

    @Test func scanFindsOnlySafeItemsWithDescriptions() async throws {
        let w = try World(); let f = w.service()
        try await f.add(source: w.forge)
        #expect(Set(f.items.map { "\($0.kind.rawValue):\($0.name)" }) == ["agent:a", "skill:s", "instruction:i", "prompt:p"])
        #expect(f.items.first { $0.name == "a" }?.description == "Reviews code")
        #expect(f.items.first { $0.name == "p" }?.description == "Summarize the diff in 5 bullets.")   // first line when no frontmatter
    }

    @Test func installCopiesRecordsAndUninstallsExactly() async throws {
        let w = try World(); let f = w.service()
        try await f.add(source: w.forge)
        for item in f.items where item.kind != .prompt { try await f.install(item, into: w.project) }
        let fm = FileManager.default
        #expect(fm.fileExists(atPath: w.project + "/.claude/agents/a.md"))
        #expect(fm.fileExists(atPath: w.project + "/.claude/skills/s/scripts/x.sh"))
        #expect(!fm.fileExists(atPath: w.project + "/.claude/skills/s/leak.txt"), "symlinks must not be copied")
        #expect(try String(contentsOfFile: w.project + "/CLAUDE.md", encoding: .utf8) == "@.claude/forge/i.md\n")
        let lock = f.loaded(in: w.project)
        #expect(lock.count == 3 && lock.allSatisfy { $0.commit.count >= 7 && $0.commit != "local" })

        try await f.install(f.items.first { $0.name == "i" }!, into: w.project)      // idempotent
        #expect(try String(contentsOfFile: w.project + "/CLAUDE.md", encoding: .utf8) == "@.claude/forge/i.md\n")
        #expect(f.loaded(in: w.project).count == 3)

        for e in f.loaded(in: w.project) { try f.uninstall(e, from: w.project) }
        #expect(!fm.fileExists(atPath: w.project + "/.claude/agents/a.md") && !fm.fileExists(atPath: w.project + "/.claude/skills/s"))
        #expect(try String(contentsOfFile: w.project + "/CLAUDE.md", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(f.loaded(in: w.project).isEmpty)
    }

    @Test func neverOverwritesTheUsersOwnFile() async throws {
        let w = try World(); let f = w.service()
        try await f.add(source: w.forge)
        w.tmp.write("proj/.claude/agents/a.md", "MINE\n")                           // same name, not loaded from a forge
        await #expect(throws: (any Error).self) { try await f.install(f.items.first { $0.name == "a" }!, into: w.project) }
        #expect(try String(contentsOfFile: w.project + "/.claude/agents/a.md", encoding: .utf8) == "MINE\n")
    }

    @Test(arguments: ["../x", "a/b", ".hid", "", "a b", "..", "x\ny"])
    func unsafeNamesAreRejected(name: String) { #expect(!ForgeService.isSafeName(name)) }

    @Test(arguments: ["ext::sh -c 'touch PWNED'", "-oProxyCommand=touch PWNED2", "EXT::sh -c id"])
    func hostileSourcesAreRejectedAndNothingRuns(source: String) async throws {
        let w = try World(); let f = w.service()
        await #expect(throws: (any Error).self) { try await f.add(source: source) }
        #expect(!FileManager.default.fileExists(atPath: "PWNED") && !FileManager.default.fileExists(atPath: "PWNED2"))
        #expect(f.forges.isEmpty)
    }

    @Test func cloneRefreshesAndRemoveDeletesOnlyClones() async throws {
        let w = try World(); let f = w.service()
        try await f.add(source: w.forge)                                            // local folder, used in place
        // clone the same repo under another name through a file:// URL
        let alias = w.tmp.path + "/cloneme"
        try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: w.forge)
        try await f.add(source: "file://" + alias)
        let clone = try #require(f.forges.first { $0.source != nil })
        #expect(FileManager.default.fileExists(atPath: clone.path + "/agents/a.md"))
        await f.pull(clone)
        #expect(f.notice == "cloneme is up to date.")

        f.remove(clone)
        #expect(!FileManager.default.fileExists(atPath: clone.path))                // a clone Trax made is deleted
        let local = try #require(f.forges.first { $0.source == nil })
        f.remove(local)
        #expect(FileManager.default.fileExists(atPath: w.forge + "/agents/a.md"))   // a local folder is NEVER deleted
    }

    @Test func duplicateNamesAreRefused() async throws {
        let w = try World(); let f = w.service()
        try await f.add(source: w.forge)
        await #expect(throws: ForgeError.self) { try await f.add(source: w.forge) }
    }

    @Test func registryPersistsAcrossInstances() async throws {
        let w = try World()
        try await w.service().add(source: w.forge)
        #expect(w.service().forges.map(\.name) == ["forge"])
        #expect(w.service().items.count == 4)
    }
}
