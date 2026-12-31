import Combine
import Foundation
import Testing
@testable import Trax

@Suite @MainActor struct SessionDiscoveryTests {
    /// A home folder with one running session (this test process stands in for its claude) and one that has ended.
    private func home() -> TempDir {
        let t = TempDir()
        func transcript(_ id: String, _ title: String) {
            t.write(".claude/projects/-p/\(id).jsonl", """
            {"type":"assistant","cwd":"/p","message":{"id":"m","usage":{"output_tokens":5}}}
            {"type":"custom-title","customTitle":"\(title)","sessionId":"\(id)"}

            """)
        }
        transcript("live", "Not used while it runs")
        transcript("done", "Ended one")
        t.write(".claude/sessions/1.json", """
        {"pid":\(getpid()),"sessionId":"live","cwd":"/p","name":"Running one","status":"busy","updatedAt":\(Int(Date().timeIntervalSince1970 * 1000))}
        """)
        return t
    }

    /// The timer is off (an hour), so only what the test does can cause a scan.
    private func service(_ t: TempDir, _ defaults: UserDefaults) -> SessionDiscoveryService {
        SessionDiscoveryService(scanner: SessionScanner(home: t.url), defaults: defaults, interval: 3_600)
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(done())
    }

    @Test func runningSessionsAreListedWithoutReadingTranscripts() {
        let t = home(), scanner = SessionScanner(home: t.url)
        func scan(_ runningOnly: Bool) -> [ClaudeSession] {
            scanner.scan(pinned: ["/pinned"], history: .week, branches: BranchIndex(), revealed: ["done"], runningOnly: runningOnly).flatMap(\.sessions)
        }
        let quick = scan(true)
        #expect(quick.map(\.title) == ["Running one"] && quick.map(\.totalTokens) == [0])
        #expect(quick.first?.transcriptPath != nil)

        let full = scan(false)
        #expect(Set(full.map(\.title)) == ["Running one", "Ended one"] && full.map(\.totalTokens) == [5, 5])
        #expect(full.first { $0.isLive }?.id == quick.first?.id)      // the same row, so a selection survives
    }

    @Test func launchListsRunningSessionsFirstThenTheRest() async throws {
        let t = home(), defaults = TempDefaults(), service = service(t, defaults)
        #expect(service.listed == .nothing && service.allSessions.isEmpty)
        var lists: [Set<String>] = []
        let sink = service.$projectSections.dropFirst().sink { lists.append(Set($0.flatMap(\.sessions).map(\.title))) }
        defer { sink.cancel() }
        try await wait { service.listed == .all }
        #expect(lists == [["Running one"], ["Running one", "Ended one"]])
    }

    @Test func aChangeDuringAScanIsAppliedWhenItEnds() async throws {
        let t = home(), defaults = TempDefaults(), service = service(t, defaults)
        try await wait { service.listed == .all }
        #expect(service.allSessions.count == 2)

        // Both on the main actor with nothing awaited between, so the scan can't have ended when the window changes.
        service.refresh()
        service.historyWindow = .none
        try await wait { service.allSessions.count == 1 }
        #expect(service.allSessions.map(\.title) == ["Running one"])
        #expect(HistoryWindow.stored(in: defaults) == .none)
    }

    @Test func aRenamedSessionKeepsItsNameUntilItIsCleared() async throws {
        let t = home(), defaults = TempDefaults(), service = service(t, defaults)
        func title(_ id: String) -> String? { service.allSessions.first { $0.claudeSessionId == id }?.title }
        try await wait { service.listed == .all }
        try service.rename(#require(service.allSessions.first { $0.claudeSessionId == "live" }), to: "  My\n name ")
        try service.rename(#require(service.allSessions.first { $0.claudeSessionId == "done" }), to: String(repeating: "é", count: 99))
        try await wait { title("live") == "My name" && title("done")?.count == 60 }
        let mode = try FileManager.default.attributesOfItem(atPath: t.path + "/.trax/names.json")[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)

        // The next launch, from its very first list.
        let next = self.service(t, defaults)
        try await wait { !next.allSessions.isEmpty }
        #expect(next.allSessions.first { $0.claudeSessionId == "live" }?.title == "My name")

        try service.rename(#require(service.allSessions.first { $0.claudeSessionId == "live" }), to: " ")
        try await wait { title("live") == "Running one" }
        #expect(title("done")?.count == 60)
    }

    @Test func shellsAreNamedByIdAndASessionWithoutAConversationCannotBe() {
        func s(_ claude: String?, shell: Bool) -> ClaudeSession {
            ClaudeSession(id: "trax:1", title: "", projectPath: "/p", gitBranch: "", status: .idle, kind: .trax(socketPath: "/s"),
                          claudeSessionId: claude, usage: TokenUsage(), runs: [], lastUpdated: .distantPast, isShell: shell)
        }
        #expect(s(nil, shell: true).nameKey == "trax:1" && s("c", shell: false).nameKey == "c" && s(nil, shell: false).nameKey == nil)
    }
}
