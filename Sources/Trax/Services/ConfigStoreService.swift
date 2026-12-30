import Foundation

@MainActor
final class ConfigStoreService: ObservableObject {
    @Published var teammates: [AgentTeammate] = []
    @Published var skills: [ClaudeSkill] = []
    @Published var mcpServers: [MCPServerConfig] = []

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var homeClaude: URL { home.appendingPathComponent(".claude") }

    func loadAll(projectPath: String?) {
        loadTeammates(projectPath: projectPath)
        loadSkills(projectPath: projectPath)
        loadMCPServers()
    }

    // MARK: teammates (~/.claude/agents/*.md and <project>/.claude/agents/*.md)

    func loadTeammates(projectPath: String?) {
        var dirs = [homeClaude.appendingPathComponent("agents")]
        if let projectPath {
            dirs.append(URL(fileURLWithPath: projectPath).appendingPathComponent(".claude/agents"))
        }
        var byName: [String: AgentTeammate] = [:]          // later (project) definitions override global
        for dir in dirs {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "md" {
                let raw = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                let (front, body) = Frontmatter.split(raw)
                let name = front["name"] ?? file.deletingPathExtension().lastPathComponent
                let tools = (front["tools"] ?? "").split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                byName[name] = AgentTeammate(
                    id: name, name: name,
                    description: front["description"] ?? "Specialized subagent",
                    model: front["model"] ?? "inherit",
                    tools: tools, systemPrompt: body, fileURL: file)
            }
        }
        teammates = byName.values.sorted { $0.name < $1.name }
    }

    func saveTeammate(_ agent: AgentTeammate) throws {
        let content = """
        ---
        name: \(Self.oneLine(agent.name))
        description: \(Self.oneLine(agent.description))
        model: \(Self.oneLine(agent.model))
        tools: \(agent.tools.joined(separator: ", "))
        ---

        \(agent.systemPrompt)
        """
        try Self.create(homeClaude.appendingPathComponent("agents/\(agent.name).md"), content)
        loadTeammates(projectPath: nil)
    }

    // MARK: skills (~/.claude/skills/<name>/SKILL.md and <project>/.claude/skills/...)

    func loadSkills(projectPath: String?) {
        var baseDirs: [(URL, Bool)] = [(homeClaude.appendingPathComponent("skills"), false)]
        if let projectPath {
            baseDirs.append((URL(fileURLWithPath: projectPath).appendingPathComponent(".claude/skills"), true))
        }
        var loaded: [ClaudeSkill] = []
        for (baseDir, isProject) in baseDirs {
            let subdirs = (try? FileManager.default.contentsOfDirectory(at: baseDir, includingPropertiesForKeys: nil)) ?? []
            for dir in subdirs {
                let skillFile = dir.appendingPathComponent("SKILL.md")
                guard let raw = try? String(contentsOf: skillFile, encoding: .utf8) else { continue }
                let name = dir.lastPathComponent
                loaded.append(ClaudeSkill(
                    id: "\(isProject ? "proj" : "global")-\(name)", name: name,
                    description: Frontmatter.split(raw).0["description"] ?? "Custom skill",
                    fileURL: skillFile, isProjectScoped: isProject))
            }
        }
        skills = loaded.sorted { $0.name < $1.name }
    }

    func createSkill(name: String, description: String, body: String) throws {
        let markdown = """
        ---
        name: \(Self.oneLine(name))
        description: \(Self.oneLine(description))
        ---

        \(body)
        """
        try Self.create(homeClaude.appendingPathComponent("skills/\(name)/SKILL.md"), markdown)
        loadSkills(projectPath: nil)
    }

    // MARK: MCP servers (~/.claude.json, top level)

    func loadMCPServers() {
        let url = home.appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: url),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let servers = root["mcpServers"] as? [String: [String: Any]] else {
            mcpServers = []
            return
        }
        mcpServers = servers.map { key, val in
            MCPServerConfig(id: key, command: val["command"] as? String ?? (val["url"] as? String ?? ""),
                            args: val["args"] as? [String] ?? [])
        }.sorted { $0.id < $1.id }
    }

    // MARK: helpers

    /// Never replaces a file that is already there: it may be one you wrote by hand.
    private static func create(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
    }

    private static func oneLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }
}
