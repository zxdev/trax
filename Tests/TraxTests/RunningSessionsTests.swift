import Foundation
import Testing
@testable import Trax

@Suite struct RunningSessionsTests {
    private typealias Daemon = RunningSessions.Daemon

    @Test func onlyIdleShellsAreClosedWithoutAsking() {
        let idle = Daemon(pid: 10, isShell: true, isIdle: true)
        #expect(!RunningSessions().needsAsking && !RunningSessions(daemons: [idle, idle]).needsAsking)
        for other in [Daemon(pid: 11, isShell: false, isIdle: false), Daemon(pid: 12, isShell: true, isIdle: false)] {
            #expect(RunningSessions(daemons: [idle, other]).needsAsking)
        }
    }

    @Test func saysWhatIsRunning() {
        let claude = Daemon(pid: 1, isShell: false, isIdle: false), shell = Daemon(pid: 2, isShell: true, isIdle: true)
        #expect(RunningSessions(daemons: [claude]).summary == "1 Claude session is still running")
        #expect(RunningSessions(daemons: [claude, claude, shell]).summary == "2 Claude sessions and 1 shell are still running")
    }

    /// Real processes: a shell standing in for the daemon, its child for the daemon's program.
    @Test func readsWhetherAShellIsBusyAndIgnoresReusedProcessIds() async throws {
        func start(_ script: String) throws -> Process {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = ["-c", script]
            try p.run()
            return p
        }
        // "; :" stops bash from exec'ing the last command in place of itself.
        let idle = try start("/bin/sleep 20; :"), busy = try start("/bin/bash -c '/bin/sleep 20; :'; :")
        defer { for p in [idle, busy] { _ = try? run("/usr/bin/pkill", ["-P", "\(p.processIdentifier)"]); p.terminate() } }
        try await Task.sleep(nanoseconds: 500_000_000)

        let dir = TempDir()
        dir.write("a.json", "{\"pid\": \(idle.processIdentifier), \"shell\": true}")
        dir.write("b.json", "{\"pid\": \(busy.processIdentifier), \"shell\": true}")
        dir.write("c.json", "{\"pid\": \(getpid()), \"shell\": true}")         // alive, but not a daemon
        dir.write("d.json", "not json")
        let found = RunningSessions.current(in: dir.url, daemonName: "bash").daemons
        #expect(Set(found.map(\.pid)) == [idle.processIdentifier, busy.processIdentifier])
        #expect(found.first { $0.pid == idle.processIdentifier }?.isIdle == true)
        #expect(found.first { $0.pid == busy.processIdentifier }?.isIdle == false)
    }
}
