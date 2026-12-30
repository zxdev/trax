import SwiftUI
import AppKit

// MARK: - Fork

@MainActor
final class ForkForm: ObservableObject {
    @Published var name = ""
    @Published var intent = ""
    @Published var worktree = true
    @Published var canWorktree = false
    @Published var busy = false
    @Published var error: String?
}

struct ForkSheet: View {
    let session: ClaudeSession
    @ObservedObject var branches: BranchService
    @ObservedObject var discovery: SessionDiscoveryService
    @StateObject private var form = ForkForm()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Fork “\(session.title)”", systemImage: "arrow.triangle.branch").font(.title3.bold()).lineLimit(1)
            Text("Starts a new session with everything said so far. The original carries on unchanged, and you can merge what the branch learned back into it later.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Name, e.g. try-sqlite", text: $form.name)
            TextField("What should it explore? (optional; guides the merge)", text: $form.intent, axis: .vertical).lineLimit(2...5)
            Toggle("Give it its own copy of the code (git worktree)", isOn: $form.worktree).disabled(!form.canWorktree)
            Text(form.canWorktree
                 ? "Includes your uncommitted and untracked files, but not ignored ones such as .env or build output. Without this, both sessions edit the same files."
                 : "This folder isn't in a git repository with a commit, so both sessions will edit the same files.")
                .font(.caption).foregroundStyle(form.canWorktree && form.worktree ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
            if session.status == .working {
                Text("This session is working. The branch gets what has been written so far, which may stop mid-step.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let e = form.error { Text(e).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if form.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { branches.forkCandidate = nil }.keyboardShortcut(.cancelAction).disabled(form.busy)
                Button("Fork") { start() }.keyboardShortcut(.defaultAction)
                    .disabled(form.busy || form.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20).frame(width: 520)
        .interactiveDismissDisabled(form.busy)
        .task {
            let dir = session.launchDir
            form.canWorktree = await Task.detached { Worktrees.repository(of: dir) != nil }.value
        }
    }

    private func start() {
        form.busy = true; form.error = nil
        Task {
            do {
                let b = try await branches.fork(session, name: form.name, intent: form.intent,
                                                worktree: form.worktree && form.canWorktree)
                if discovery.startFork(b) { branches.forkCandidate = nil }
                else {
                    branches.undoFork(b)
                    form.error = discovery.lastError; discovery.lastError = nil
                }
            } catch { form.error = error.localizedDescription }
            form.busy = false
        }
    }
}

// MARK: - Merge

@MainActor
final class MergeForm: ObservableObject {
    enum Pick: Hashable { case none, parent, branch, both, custom }

    @Published var step = ""
    @Published var plan: MergePlan?
    @Published var picks: [String: Pick] = [:]
    @Published var texts: [String: String] = [:]
    @Published var excluded: Set<String> = []
    @Published var error: String?
    @Published var done: String?
    var task: Task<Void, Never>?

    var choices: [String: ConflictChoice] {
        picks.reduce(into: [:]) { out, p in
            switch p.value {
            case .none: out[p.key] = .unresolved
            case .parent: out[p.key] = .keepParent
            case .branch: out[p.key] = .takeBranch
            case .both: out[p.key] = .keepBoth
            case .custom: out[p.key] = .custom(texts[p.key] ?? "")
            }
        }
    }
    var unresolved: Int {
        let c = choices
        return plan?.result.conflicts.filter { !(c[$0.id] ?? .unresolved).isResolved }.count ?? 0
    }

    func pick(_ id: String) -> Binding<Pick> {
        Binding(get: { self.picks[id] ?? .none }, set: { self.picks[id] = $0 })
    }
    func text(_ id: String) -> Binding<String> {
        Binding(get: { self.texts[id] ?? "" }, set: { self.texts[id] = $0 })
    }
    func included(_ id: String) -> Binding<Bool> {
        Binding(get: { !self.excluded.contains(id) },
                set: { on in if on { self.excluded.remove(id) } else { self.excluded.insert(id) } })
    }
}

struct MergeSheet: View {
    let branch: SessionBranch
    @ObservedObject var branches: BranchService
    @ObservedObject var discovery: SessionDiscoveryService
    @StateObject private var form = MergeForm()

    private var parent: ClaudeSession? {
        let found = discovery.allSessions.filter { $0.claudeSessionId == branch.parentID }
        return found.first { $0.socketPath != nil } ?? found.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Merge “\(branch.name)” into \(parent.map { "“\($0.title)”" } ?? "its parent")", systemImage: "arrow.triangle.merge")
                .font(.title3.bold()).lineLimit(1)
            if let done = form.done {
                Text(done).fixedSize(horizontal: false, vertical: true)
            } else if let plan = form.plan {
                review(plan)
            } else {
                Text("Claude reads the branch, the fork point and, if it has moved on, the parent. That's up to three requests, each about as large as the conversation itself. Neither session is changed.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if form.task != nil {
                    HStack { ProgressView().controlSize(.small); Text(form.step).font(.callout) }
                }
            }
            if let e = form.error { Text(e).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            buttons
        }
        .padding(20).frame(width: 680)
        .onDisappear { form.task?.cancel() }
    }

    private var buttons: some View {
        HStack {
            if form.plan != nil && form.done == nil && form.unresolved > 0 {
                Text("\(form.unresolved) conflict\(form.unresolved == 1 ? "" : "s") left to settle").font(.caption).foregroundStyle(.orange)
            }
            Spacer()
            if form.done != nil {
                Button("Done") { branches.mergeCandidate = nil }.keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel") { form.task?.cancel(); branches.mergeCandidate = nil }.keyboardShortcut(.cancelAction)
                if let plan = form.plan {
                    if !plan.result.isEmpty {
                        Button("Copy Note") { deliver(plan, paste: false) }.disabled(form.unresolved > 0)
                        Button("Paste into Parent") { deliver(plan, paste: true) }.keyboardShortcut(.defaultAction)
                            .disabled(form.unresolved > 0 || parent?.socketPath == nil)
                            .help(parent?.socketPath == nil ? "Resume the parent in Trax first, or copy the note" : "Types the note into the parent for you to review; it isn't sent")
                    }
                } else {
                    Button("Compare") { compare() }.keyboardShortcut(.defaultAction).disabled(form.task != nil)
                }
            }
        }
    }

    @ViewBuilder private func review(_ plan: MergePlan) -> some View {
        if let code = plan.codeSummary, let w = branch.worktree {
            Label("Code stays on \(w.gitBranch): \(code). Merge it with git.", systemImage: "chevron.left.forwardslash.chevron.right")
                .font(.caption).foregroundStyle(.secondary)
        }
        if plan.result.isEmpty {
            Text("The branch has nothing the parent doesn't already know.")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !plan.result.conflicts.isEmpty {
                        Text("Conflicts").font(.headline)
                        ForEach(plan.result.conflicts) { conflict($0) }
                    }
                    if !plan.result.incoming.isEmpty {
                        Text("New from the branch").font(.headline)
                        ForEach(plan.result.incoming) { r in
                            Toggle(isOn: form.included(r.id)) { RecordView(record: r) }.toggleStyle(.checkbox)
                        }
                    }
                    if !plan.result.withdrawn.isEmpty {
                        Text("Withdrawn by the branch").font(.headline)
                        ForEach(plan.result.withdrawn) { r in
                            Toggle(isOn: form.included(r.id)) { RecordView(record: r, struck: true) }.toggleStyle(.checkbox)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 420)
        }
    }

    private func conflict(_ c: MergeConflict) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(c.reason.rawValue).font(.caption.bold()).foregroundStyle(.orange)
            side("Parent", c.parent)
            side("Branch", c.branch)
            Picker("Keep", selection: form.pick(c.id)) {
                Text("Choose…").tag(MergeForm.Pick.none)
                Text("Parent's").tag(MergeForm.Pick.parent)
                Text("Branch's").tag(MergeForm.Pick.branch)
                if !c.parent.isEmpty && !c.branch.isEmpty { Text("Both").tag(MergeForm.Pick.both) }
                Text("Write my own…").tag(MergeForm.Pick.custom)
            }
            .fixedSize()
            if form.picks[c.id] == .custom {
                TextField("What holds from now on", text: form.text(c.id), axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...4)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private func side(_ title: String, _ records: [MergeRecord]) -> some View {
        Text(title).font(.caption).foregroundStyle(.secondary)
        if records.isEmpty { Text("Withdrawn").italic() }
        ForEach(records) { RecordView(record: $0) }
    }

    private func compare() {
        let secrets: [String: String]
        do { secrets = try discovery.allSecretValues?() ?? [:] } catch { form.error = error.localizedDescription; return }
        form.error = nil; form.step = "Starting…"
        // The stored copy: this sheet may have been opened before an earlier merge was recorded.
        let current = branches.branches.first { $0.id == branch.id } ?? branch
        form.task = Task {
            do {
                let plan = try await branches.plan(current, redacting: secrets, progress: { form.step = $0 })
                if !Task.isCancelled { form.plan = plan }
            } catch {
                if !Task.isCancelled { form.error = error.localizedDescription }
            }
            form.task = nil
        }
    }

    private func deliver(_ plan: MergePlan, paste: Bool) {
        form.error = nil
        do {
            let note = try MergeNote.render(plan.result, choices: form.choices, excluded: form.excluded,
                                            branch: plan.branch, mergeID: plan.id)
            if paste, parent?.status == .needsInput {
                form.error = "The parent is waiting for an answer, and the note would be typed into that question. Answer it first, or copy the note."
                return
            }
            try branches.recordMerge(plan)
            // The daemon refuses frames over 1 MB, and a terminal is a poor place for a very long paste.
            if paste, note.utf8.count < 100_000, let parent, let socket = parent.socketPath, UnixSocket.paste(note, toSocket: socket) {
                discovery.selectedID = parent.id
                form.done = "The note is typed into the parent but not sent. Review it there and press Return."
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(note, forType: .string)
                form.done = (paste ? "The note couldn't be typed into the parent, so it's" : "The note is") + " on the clipboard. Paste it into the parent session and send it."
            }
        } catch { form.error = error.localizedDescription }
    }
}

private struct RecordView: View {
    let record: MergeRecord
    var struck = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(record.kind.label) · \(record.topic)").font(.caption).foregroundStyle(.secondary)
            Text(record.statement).strikethrough(struck).textSelection(.enabled)
            if !record.rationale.isEmpty { Text(record.rationale).font(.callout).foregroundStyle(.secondary) }
            if record.sources.isEmpty {
                Text("No matching quote found in the session").font(.caption).foregroundStyle(.orange)
            } else {
                ForEach(record.sources, id: \.self) { Text("“\($0.quote)”").font(.caption).italic().foregroundStyle(.secondary) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The branch commands for a session, shared by the sidebar's context menu and the detail view.
struct BranchActions: View {
    let session: ClaudeSession
    @ObservedObject var branches: BranchService
    @ObservedObject var discovery: SessionDiscoveryService

    var body: some View {
        if BranchService.canFork(session) {
            Button("Fork…") { branches.forkCandidate = session }
        }
        if let b = session.branch {
            Button("Merge into Parent…") { branches.mergeCandidate = b }
            if b.status == .abandoned {
                Button("Reopen Branch") { attempt { try branches.setAbandoned(b, false) } }
            } else {
                Button("Mark Branch Abandoned") { attempt { try branches.setAbandoned(b, true) } }
            }
            if let w = b.worktree, !session.isLive, FileManager.default.fileExists(atPath: w.path) {
                Button("Remove Worktree") { removeWorktree(b, w) }
            }
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work(); discovery.refresh() } catch { discovery.lastError = error.localizedDescription }
    }

    private func removeWorktree(_ b: SessionBranch, _ w: WorktreeInfo) {
        Task {
            do {
                try await branches.removeWorktree(b)
                discovery.notice = "Removed the worktree. The git branch \(w.gitBranch) and the conversation are kept."
                discovery.refresh()
            } catch { discovery.lastError = "The worktree wasn't removed. \(error.localizedDescription)" }
        }
    }
}
