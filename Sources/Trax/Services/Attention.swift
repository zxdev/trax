import AppKit
import UserNotifications

/// Says when a session running in Trax is waiting for you: a Dock badge and a notification.
@MainActor
final class Attention: NSObject, UNUserNotificationCenterDelegate {
    /// Selects a session and brings Trax forward; called when its notification is clicked.
    var open: (String) -> Void = { _ in }
    private var waiting: Set<String> = []
    // Only the built app has a bundle of its own, and UNUserNotificationCenter traps without one (`swift run`, tests).
    private let center = Bundle.main.bundleIdentifier == "dev.zxdev.trax" ? UNUserNotificationCenter.current() : nil

    override init() {
        super.init()
        center?.delegate = self
    }

    /// Only sessions Trax runs: one in another terminal or editor tells you there.
    static func waiting(in sessions: [ClaudeSession]) -> [ClaudeSession] {
        sessions.filter { $0.status == .needsInput && $0.socketPath != nil }
    }

    func update(_ sessions: [ClaudeSession], selected: String?) {
        let now = Self.waiting(in: sessions)
        let ids = Set(now.map(\.id))
        guard ids != waiting else { return }
        NSApp?.dockTile.badgeLabel = ids.isEmpty ? nil : String(ids.count)
        center?.removeDeliveredNotifications(withIdentifiers: Array(waiting.subtracting(ids)))
        for s in now where !waiting.contains(s.id) {
            // No notification for the terminal you're looking at.
            if NSApp.isActive, NSApp.keyWindow != nil, s.id == selected { continue }
            notify(s)
        }
        waiting = ids
    }

    private func notify(_ s: ClaudeSession) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = "Needs your input"
        content.body = "\(s.title) · \(URL(fileURLWithPath: s.projectPath).lastPathComponent)"
        content.sound = .default
        let request = UNNotificationRequest(identifier: s.id, content: content, trigger: nil)
        Task {
            // macOS asks the first time; afterwards this just returns the answer.
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]       // also while Trax is frontmost, on another session
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        await MainActor.run { open(id) }
    }
}
