import Foundation
import Darwin

/// The daemons running right now, and what quitting should do about them.
struct RunningSessions {
    struct Daemon: Equatable {
        let pid: Int32
        let isShell: Bool
        /// A shell with nothing running in it: stopping it loses no work.
        let isIdle: Bool
    }

    var daemons: [Daemon] = []

    /// Claude sessions are never treated as idle: one may have background work going.
    var needsAsking: Bool { daemons.contains { !$0.isIdle } }

    var summary: String {
        let shells = daemons.filter(\.isShell).count, claudes = daemons.count - shells
        let parts = [(claudes, "Claude session"), (shells, "shell")].filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return parts.joined(separator: " and ") + (daemons.count == 1 ? " is" : " are") + " still running"
    }

    /// Reads the daemons' metadata. A file left behind by a dead daemon may name a process id that now belongs to
    /// something else, so only processes that really are a daemon count.
    static func current(in sockets: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".trax/sockets"),
                        daemonName: String = "TraxPTYDaemon") -> RunningSessions {
        let files = (try? FileManager.default.contentsOfDirectory(at: sockets, includingPropertiesForKeys: nil)) ?? []
        let daemons = files.filter { $0.pathExtension == "json" }.compactMap { file -> Daemon? in
            guard let data = try? Data(contentsOf: file),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let pid = (o["pid"] as? NSNumber)?.int32Value, pid > 1, isRunning(daemonName, pid: pid) else { return nil }
            let shell = o["shell"] as? Bool ?? false
            // The daemon's one child is the shell; anything the shell is running is a child of that.
            return Daemon(pid: pid, isShell: shell, isIdle: shell && children(of: pid).allSatisfy { children(of: $0).isEmpty })
        }
        return RunningSessions(daemons: daemons.sorted { $0.pid < $1.pid })
    }

    /// SIGTERM: each daemon hangs up its program and removes its socket.
    func stopAll() {
        for d in daemons { kill(d.pid, SIGTERM) }
    }

    /// Whether `pid` is (still) a process of that name.
    static func isRunning(_ name: String = "TraxPTYDaemon", pid: Int32) -> Bool {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) == name
    }

    private static func children(of pid: Int32) -> [Int32] {
        var pids = [Int32](repeating: 0, count: 1024)
        let n = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<Int32>.stride))
        return n > 0 ? pids.prefix(Int(n)).filter { $0 > 0 } : []
    }
}
