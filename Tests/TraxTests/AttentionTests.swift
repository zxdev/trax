import Foundation
import Testing
@testable import Trax

@Suite @MainActor struct AttentionTests {
    private func session(_ id: String, _ status: SessionStatus, _ kind: SessionKind) -> ClaudeSession {
        ClaudeSession(id: id, title: id, projectPath: "/p", gitBranch: "main", status: status, kind: kind,
                      usage: TokenUsage(), runs: [], lastUpdated: .distantPast)
    }

    @Test func onlySessionsTraxRunsAndThatAreWaitingCount() {
        let trax = SessionKind.trax(socketPath: "/s")
        let sessions = [session("waiting", .needsInput, trax),
                        session("working", .working, trax),
                        session("elsewhere", .needsInput, .external(pid: 1)),
                        session("ended", .detached, .history)]
        #expect(Attention.waiting(in: sessions).map(\.id) == ["waiting"])
    }
}
