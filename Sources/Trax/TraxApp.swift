import SwiftUI

/// Launched as a bare executable (`swift run`, .build/…/Trax) the process isn't a regular
/// foreground app, so it would never become key and the terminal couldn't take keyboard input.
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var editor: EditorTabs?
    /// Opens the main window, or brings it forward. Set by its view, which is where `openWindow` is available.
    static var showMain: (() -> Void)?

    /// A click on the Dock icon. SwiftUI doesn't bring a closed `Window` back by itself.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        Self.showMain?()
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Sessions outlive the app, so say so when there is something to lose or to forget about.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if editor?.mayQuit() == false { return .terminateCancel }
        // Logging out, restarting or shutting down: don't hold it up with a question.
        if NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil {
            return .terminateNow
        }
        let running = RunningSessions.current()
        guard running.needsAsking else { running.stopAll(); return .terminateNow }     // only idle shells, or nothing

        let alert = NSAlert()
        alert.messageText = running.summary
        alert.informativeText = "Keep Running leaves them working in the background; reopen Trax to get them back. Stop All ends them now."
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Stop All").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .terminateNow
        case .alertSecondButtonReturn: running.stopAll(); return .terminateNow
        default: return .terminateCancel
        }
    }

    /// The same clean-up without quitting.
    static func confirmStopAll() {
        let running = RunningSessions.current()
        let alert = NSAlert()
        if running.daemons.isEmpty {
            alert.messageText = "No sessions are running"
        } else {
            alert.messageText = running.summary
            alert.informativeText = "Stop them all? Work in progress is interrupted. Claude conversations can be resumed later."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Stop All").hasDestructiveAction = true
        }
        if alert.runModal() == .alertSecondButtonReturn { running.stopAll() }
    }
}

@main
struct TraxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var tabs = EditorTabs()
    @StateObject private var discovery = SessionDiscoveryService()
    @StateObject private var terminals = TerminalTabs()
    @StateObject private var fonts = FontSettings()
    @StateObject private var branches = BranchService()
    @StateObject private var graph = GraphModel()

    var body: some Scene {
        // One main window: a second would keep its own secrets and forge lists, and overwrite the first's.
        Window("Trax", id: "main") {
            MainWorkspaceView(discovery: discovery, terminals: terminals, fonts: fonts, branches: branches, graph: graph, tabs: tabs)
                .frame(minWidth: 1100, minHeight: 700)
                .onAppear { appDelegate.editor = tabs }
        }
        .windowStyle(.titleBar)
        .commands {
            // Acts on whichever pane has the keyboard: the editor if a text view is focused, otherwise the terminal.
            CommandMenu("Text Size") {
                Button("Larger") { fonts.bump(by: 1) }.keyboardShortcut("=", modifiers: .command)
                // ⌘+ is ⌘⇧= on most keyboards; ⌘= alone is not the same key chord, so register both.
                Button("Larger (⌘+)") { fonts.bump(by: 1) }.keyboardShortcut("+", modifiers: .command)
                Button("Smaller") { fonts.bump(by: -1) }.keyboardShortcut("-", modifiers: .command)
                Button("Reset") { fonts.reset() }.keyboardShortcut("0", modifiers: .command)
                Divider()
                Button("Terminal Larger") { fonts.bump(.terminal, by: 1) }
                Button("Terminal Smaller") { fonts.bump(.terminal, by: -1) }
                Button("Editor Larger") { fonts.bump(.editor, by: 1) }
                Button("Editor Smaller") { fonts.bump(.editor, by: -1) }
            }
            CommandMenu("Session") {
                Button("New Claude Session") { discovery.newClaude() }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New Shell") { discovery.newShell() }.keyboardShortcut("t", modifiers: .command)
                Divider()
                Button("Fork Session…") {
                    if let s = discovery.selectedSession, BranchService.canFork(s) { branches.forkCandidate = s }
                    else { discovery.lastError = "Select a Claude session with a conversation to fork. Shells and isolated sessions can't be forked." }
                }.keyboardShortcut("b", modifiers: [.command, .shift])
                Button("Merge Branch into Parent…") {
                    if let b = discovery.selectedSession?.branch { branches.mergeCandidate = b }
                    else { discovery.lastError = "Select a session that was forked in Trax." }
                }.keyboardShortcut("m", modifiers: [.command, .shift])
                Divider()
                Button("Next Terminal Tab") { discovery.selectedID = terminals.neighbor(of: discovery.selectedID, step: 1) ?? discovery.selectedID }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Previous Terminal Tab") { discovery.selectedID = terminals.neighbor(of: discovery.selectedID, step: -1) ?? discovery.selectedID }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                Button("Close Terminal Tab") {
                    if let id = discovery.selectedID { discovery.selectedID = terminals.close(id, selected: id) }
                }.keyboardShortcut("w", modifiers: [.command, .shift])
                Divider()
                Button("Stop All Sessions…") { AppDelegate.confirmStopAll() }
            }
            CommandGroup(after: .sidebar) { GraphMenuItem(model: graph, document: { tabs.activeID }) }
            // A real menu item, so Cmd+S works wherever focus is (including inside the text editor).
            CommandGroup(replacing: .saveItem) {
                Button("Save") { tabs.active?.save() }
                    .keyboardShortcut("s", modifiers: .command)
            }
        }
        Window(GraphWindowView.title, id: GraphWindowView.id) {
            GraphWindowView(model: graph) { note in
                if case .session(let id, _, _) = note.kind { discovery.show(session: id); AppDelegate.showMain?() }
                else { tabs.open(note.url); tabs.reveal?() }
            }
        }
        .defaultSize(width: 1100, height: 720)
        MenuBarExtra("Trax sessions",
                     systemImage: Attention.waiting(in: discovery.allSessions).isEmpty ? "terminal" : "exclamationmark.bubble.fill") {
            SessionMenu(discovery: discovery)
        }
    }
}
