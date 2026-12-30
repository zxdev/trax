import SwiftUI

enum OrganizerPage: String, CaseIterable, Identifiable {
    case teammates = "Teammates", skills = "Skills", mcp = "MCP Servers"
    var id: String { rawValue }
    var symbol: String {
        switch self { case .teammates: "person.3"; case .skills: "wand.and.stars"; case .mcp: "wrench.and.screwdriver" }
    }
}

@MainActor
final class OrganizerForm: ObservableObject {
    @Published var error: String?
    @Published var agentName = ""
    @Published var agentDesc = ""
    @Published var agentModel = "sonnet"
    @Published var agentPrompt = "You are a specialized code reviewer focusing on security and concurrency."
    @Published var skillName = ""
    @Published var skillDesc = ""
    @Published var page = OrganizerPage.teammates
    @Published var skillBody = "Analyze the current git diff and generate a concise architectural summary."
}

struct OrganizerSheetView: View {
    @ObservedObject var configStore: ConfigStoreService
    @ObservedObject var ui: UIState
    @StateObject private var form = OrganizerForm()

    var body: some View {
        VStack(spacing: 0) {
            // A segmented picker, not TabView: SwiftUI's macOS TabView truncates its labels ("T… S… M…") at this width.
            HStack(spacing: 8) {
                ForEach(OrganizerPage.allCases) { page in
                    Button { form.page = page } label: {
                        Label(page.rawValue, systemImage: page.symbol)
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .background(form.page == page ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(form.page == page ? Color.accentColor : .clear, lineWidth: 1.5))
                }
            }
            .padding([.horizontal, .top], 14)
            Group {
                switch form.page {
                case .teammates: teammatesPage
                case .skills: skillsPage
                case .mcp: mcpPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack { Spacer(); Button("Done") { ui.showOrganizer = false }.keyboardShortcut(.defaultAction) }
                .padding(10)
        }
        .frame(width: 600, height: 500)
    }

    private var teammatesPage: some View {
        Form {
            Section("Create specialized teammate (~/.claude/agents/)") {
                TextField("Name (e.g. security-auditor)", text: $form.agentName)
                TextField("Description", text: $form.agentDesc)
                Picker("Model", selection: $form.agentModel) {
                    ForEach(["sonnet", "opus", "haiku", "inherit"], id: \.self) { Text($0) }
                }
                TextEditor(text: $form.agentPrompt).frame(height: 120).font(.system(.body, design: .monospaced))
                Button("Save Teammate") {
                    save { try configStore.saveTeammate(AgentTeammate(
                        id: form.agentName, name: form.agentName, description: form.agentDesc,
                        model: form.agentModel, tools: ["Read", "Grep", "Glob", "Bash"],
                        systemPrompt: form.agentPrompt, fileURL: URL(fileURLWithPath: "/")))
                        form.agentName = ""; form.agentDesc = ""
                    }
                }
                .disabled(!Self.isSlug(form.agentName))
                if let e = form.error { Text(e).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }

    private func save(_ write: () throws -> Void) {
        do { try write(); form.error = nil } catch { form.error = error.localizedDescription }
    }

    private var skillsPage: some View {
        Form {
            Section("Create reusable skill (~/.claude/skills/)") {
                TextField("Slug (e.g. pr-summary)", text: $form.skillName)
                TextField("When to trigger", text: $form.skillDesc)
                TextEditor(text: $form.skillBody).frame(height: 120).font(.system(.body, design: .monospaced))
                Button("Save Skill") {
                    save {
                        try configStore.createSkill(name: form.skillName, description: form.skillDesc, body: form.skillBody)
                        form.skillName = ""; form.skillDesc = ""
                    }
                }
                .disabled(!Self.isSlug(form.skillName))
                if let e = form.error { Text(e).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var mcpPage: some View {
        Group {
            if configStore.mcpServers.isEmpty {
                ContentUnavailableView(
                    "No MCP servers", systemImage: "wrench.and.screwdriver",
                    description: Text("None are defined at the top level of ~/.claude.json. Connectors hosted by claude.ai aren't listed here."))
            } else {
                List(configStore.mcpServers) { server in
                    VStack(alignment: .leading) {
                        Text(server.id).font(.headline)
                        Text("\(server.command) \(server.args.joined(separator: " "))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// Names become file/directory names: keep them to a safe slug.
    private static func isSlug(_ s: String) -> Bool {
        !s.isEmpty && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }
}
