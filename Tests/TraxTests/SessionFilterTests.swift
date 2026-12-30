import Foundation
import Testing
@testable import Trax

@Suite struct SessionFilterTests {
    private func session(_ id: String, _ title: String, project: String = "/p/alpha", branch: String = "main",
                         status: SessionStatus = .idle) -> ClaudeSession {
        ClaudeSession(id: id, title: title, projectPath: project, gitBranch: branch, status: status, kind: .history,
                      claudeSessionId: nil, usage: TokenUsage(), runs: [], lastUpdated: Date())
    }

    @Test func emptyFilterMatchesEverything() {
        #expect(SessionFilter().matches(session("a", "x"), openIDs: []))
        #expect(!SessionFilter().isActive)
    }

    @Test func searchIsCaseInsensitiveAcrossTitleProjectAndBranch() {
        var f = SessionFilter(); f.query = "ALP"
        #expect(f.matches(session("a", "x"), openIDs: []))                          // project alpha
        f.query = "dns"
        #expect(f.matches(session("a", "Threat intel from DNS"), openIDs: []))      // title
        #expect(f.matches(session("a", "x", branch: "fix-dns"), openIDs: []))       // branch
        #expect(!f.matches(session("a", "x"), openIDs: []))
        f.query = "   "
        #expect(f.matches(session("a", "x"), openIDs: []))                          // blank = no search
    }

    @Test func statusChoicesAreORdAndGroupsAreANDd() {
        var f = SessionFilter(); f.statuses = [.working, .needsInput]
        #expect(f.matches(session("a", "x", status: .working), openIDs: []))
        #expect(f.matches(session("b", "x", status: .needsInput), openIDs: []))
        #expect(!f.matches(session("c", "x", status: .idle), openIDs: []))
        f.tabs = [.open]
        #expect(!f.matches(session("a", "x", status: .working), openIDs: []))      // not open
        #expect(f.matches(session("a", "x", status: .working), openIDs: ["a"]))
        f.query = "nomatch"
        #expect(!f.matches(session("a", "x", status: .working), openIDs: ["a"]))
    }

    @Test func clearKeepsTheSearchText() {
        var f = SessionFilter(); f.query = "q"; f.statuses = [.idle]; f.tabs = [.closed]
        f.clear()
        #expect(!f.isActive); #expect(f.query == "q")
    }

    @Test func compactAgeBoundaries() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func age(_ s: Double) -> String { compactAge(now.addingTimeInterval(-s), now: now) }
        #expect(age(5) == "now"); #expect(age(59) == "now")
        #expect(age(60) == "1m"); #expect(age(3_599) == "59m")
        #expect(age(3_600) == "1h"); #expect(age(86_399) == "23h")
        #expect(age(86_400) == "1d"); #expect(age(6 * 86_400) == "6d")
        #expect(age(7 * 86_400) == "1w"); #expect(age(-100) == "now")
    }

    @Test func searchingKeepsOnlyMatchingSessionsAndTheirProjects() {
        let sections = [ProjectSection(id: "/a", name: "a", path: "/a", isPinned: false,
                                       sessions: [session("1", "alpha"), session("2", "beta")]),
                        ProjectSection(id: "/b", name: "b", path: "/b", isPinned: true, sessions: [])]
        var f = SessionFilter()
        #expect(f.searched(sections).map(\.id) == ["/a", "/b"])
        f.query = "BET"; f.statuses = [.working]      // the status choice is Recent's, not the search's
        #expect(f.searched(sections).map(\.id) == ["/a"])
        #expect(f.searched(sections).first?.sessions.map(\.id) == ["2"])
        f.query = "nothing"
        #expect(f.searched(sections).isEmpty)
    }
}
