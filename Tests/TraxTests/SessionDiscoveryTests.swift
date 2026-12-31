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
}
