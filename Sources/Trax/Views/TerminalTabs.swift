import SwiftUI

/// The terminals currently open as tabs. A tab is a view onto a running session; closing it detaches the view and
/// leaves the session running (it stays in the sidebar). Open terminals stay connected, so switching is instant.
@MainActor
final class TerminalTabs: ObservableObject {
    @Published private(set) var open: [String] = []     // session ids, in tab order

    func show(_ id: String) { if !open.contains(id) { open.append(id) } }

    /// Closes a tab; returns the id that should be selected next (nil if none remain).
    func close(_ id: String, selected: String?) -> String? {
        guard let i = open.firstIndex(of: id) else { return selected }
        open.remove(at: i)
        guard selected == id else { return selected }
        return open.isEmpty ? nil : open[min(i, open.count - 1)]
    }

    /// Drops tabs whose session no longer exists (it ended).
    func prune(live: Set<String>) { open.removeAll { !live.contains($0) } }

    func neighbor(of id: String?, step: Int) -> String? {
        guard !open.isEmpty else { return nil }
        guard let id, let i = open.firstIndex(of: id) else { return open.first }
        return open[(i + step + open.count) % open.count]
    }
}

struct TerminalTabStrip: View {
    @ObservedObject var terminals: TerminalTabs
    @ObservedObject var discovery: SessionDiscoveryService

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 1) {
                    ForEach(terminals.open, id: \.self) { id in
                        if let s = discovery.allSessions.first(where: { $0.id == id }) {
                            TerminalTab(session: s, isActive: id == discovery.selectedID,
                                        select: { discovery.selectedID = id },
                                        close: { discovery.selectedID = terminals.close(id, selected: discovery.selectedID) },
                                        stop: { discovery.stop(s) })
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            Spacer(minLength: 4)
            Menu {
                Button("New Claude Session") { discovery.newClaude() }
                Button("New Shell") { discovery.newShell() }
                Divider()
                Menu("In Project") {
                    ForEach(discovery.projectSections) { p in
                        Button("Claude — \(p.name)") { discovery.newClaude(in: p.path) }
                        Button("Shell — \(p.name)") { discovery.newShell(in: p.path) }
                    }
                }
            } label: { Image(systemName: "plus") }
                .menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 8)
                .help("New terminal tab")
        }
        .frame(height: 34)
        .background(.bar)
    }
}

private struct TerminalTab: View {
    let session: ClaudeSession
    let isActive: Bool
    let select: () -> Void
    let close: () -> Void
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: session.isShell ? "terminal" : "sparkle").font(.caption)
                .foregroundStyle(session.isolated ? .purple : .secondary)
            Text(session.title).lineLimit(1).frame(maxWidth: 160)
            Button(action: close) { Image(systemName: "xmark").font(.caption2) }
                .buttonStyle(.plain).help("Close tab (the session keeps running)")
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(isActive ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .contextMenu {
            Button("Close Tab", action: close)
            Button("Stop Session", role: .destructive, action: stop)
        }
    }
}
