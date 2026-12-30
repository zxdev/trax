import SwiftUI

/// The menu bar list: every session Trax is running, the ones waiting for you first.
struct SessionMenu: View {
    @ObservedObject var discovery: SessionDiscoveryService

    var body: some View {
        let waiting = Attention.waiting(in: discovery.allSessions)
        let others = discovery.allSessions.filter { $0.socketPath != nil && $0.status != .needsInput }
        if waiting.isEmpty && others.isEmpty { Text("No sessions running") }
        ForEach(waiting + others) { s in
            Button("\(s.title) · \(URL(fileURLWithPath: s.projectPath).lastPathComponent): \(s.isShell ? "Shell" : s.status.rawValue)") {
                discovery.selectedID = s.id
                AppDelegate.showMain?()
            }
        }
        Divider()
        Button("Open Trax") { AppDelegate.showMain?() }
        Button("Stop All Sessions…") { AppDelegate.confirmStopAll() }
        Button("Quit Trax") { NSApp.terminate(nil) }
    }
}
