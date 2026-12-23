import Foundation

public struct SkillDefinition: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var description: String
    public var systemPrompt: String
    public var allowedTools: [String]
    public var isEnabled: Bool
    public var sourceMarkdown: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        description: String,
        systemPrompt: String,
        allowedTools: [String] = [],
        isEnabled: Bool = true,
        sourceMarkdown: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.systemPrompt = systemPrompt
        self.allowedTools = allowedTools
        self.isEnabled = isEnabled
        self.sourceMarkdown = sourceMarkdown
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Manages extensible Skills: create, import from Markdown (`.md` with YAML frontmatter),
/// enable/disable, edit system prompt, and compose active Skill instructions into inference prompts.
public actor SkillsManager {
    private let database: SQLiteDatabase
    private var skills: [SkillDefinition] = []

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func bootstrap() async throws {
        let payloads = try await database.queryStrings("SELECT payload_json FROM skills ORDER BY name ASC;")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.skills = try payloads.map { try decoder.decode(SkillDefinition.self, from: Data($0.utf8)) }

        if skills.isEmpty {
            let defaults = [
                SkillDefinition(
                    name: "Deep Researcher",
                    description: "Phân tích tài liệu, tổng hợp dẫn chứng có trích dẫn nguồn rõ ràng.",
                    systemPrompt: "When researching or analyzing documents, verify claims against retrieved chunks, cite exact filenames and page/line numbers, and clearly distinguish confirmed facts from assumptions.",
                    allowedTools: ["file_reader", "web_search", "web_page_reader", "knowledge_base"],
                    isEnabled: true
                ),
                SkillDefinition(
                    name: "Swift & iOS Architect",
                    description: "Tư vấn và viết mã Swift, SwiftUI, Swift Concurrency chuẩn production.",
                    systemPrompt: "Follow Swift 6 concurrency safety, clean MVVM/Clean Architecture, zero unnecessary dependencies, and explicit error handling.",
                    allowedTools: ["file_reader", "file_generator", "github_integration"],
                    isEnabled: false
                ),
                SkillDefinition(
                    name: "Data Analyst",
                    description: "Phân tích bảng CSV/JSON, tính toán thống kê và trực quan hóa dữ liệu.",
                    systemPrompt: "Always run calculator or data_analysis tools on numerical datasets rather than estimating math mentally. Present findings in clean Markdown tables and optional fosta-chart JSON blocks when helpful.",
                    allowedTools: ["calculator", "data_analysis", "file_reader", "file_generator"],
                    isEnabled: true
                )
            ]
            for skill in defaults {
                try await upsert(skill)
            }
        }
    }

    public func allSkills() -> [SkillDefinition] {
        skills
    }

    public func enabledSkills() -> [SkillDefinition] {
        skills.filter { $0.isEnabled }
    }

    public func upsert(_ skill: SkillDefinition) async throws {
        var updated = skill
        updated.updatedAt = Date()
        let json = try await database.encodeJSON(updated)
        try await database.execute(
            """
            INSERT INTO skills (id, name, is_enabled, payload_json, updated_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                is_enabled = excluded.is_enabled,
                payload_json = excluded.payload_json,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(updated.id.uuidString),
                .text(updated.name),
                .int(updated.isEnabled ? 1 : 0),
                .text(json),
                .double(updated.updatedAt.timeIntervalSince1970)
            ]
        )
        if let idx = skills.firstIndex(where: { $0.id == updated.id }) {
            skills[idx] = updated
        } else {
            skills.append(updated)
            skills.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    public func setEnabled(_ enabled: Bool, id: UUID) async throws {
        guard var skill = skills.first(where: { $0.id == id }) else { return }
        skill.isEnabled = enabled
        try await upsert(skill)
    }

    public func deleteSkill(id: UUID) async throws {
        try await database.execute("DELETE FROM skills WHERE id = ?;", bindings: [.text(id.uuidString)])
        skills.removeAll { $0.id == id }
    }

    /// Parses a Markdown skill file (supporting optional YAML frontmatter with `name`, `description`, `tools`).
    public func importFromMarkdown(_ markdown: String, fallbackName: String = "Imported Skill") async throws -> SkillDefinition {
        let parsed = Self.parseMarkdownSkill(markdown, fallbackName: fallbackName)
        try await upsert(parsed)
        return parsed
    }

    public func composedSystemInstructions() -> String {
        let active = enabledSkills()
        guard !active.isEmpty else { return "" }
        let blocks = active.map { skill in
            "### Skill: \(skill.name)\n\(skill.systemPrompt)"
        }
        return "[Active Fosta Skills]\n" + blocks.joined(separator: "\n\n")
    }

    public static func parseMarkdownSkill(_ markdown: String, fallbackName: String = "Custom Skill") -> SkillDefinition {
        var name = fallbackName
        var description = "Skill nhập từ Markdown"
        var allowedTools: [String] = []
        var body = markdown.trimmingCharacters(in: .whitespacesAndNewlines)

        if body.hasPrefix("---") {
            let parts = body.components(separatedBy: "\n---")
            if parts.count >= 2 {
                let frontmatter = parts[0].replacingOccurrences(of: "---", with: "")
                body = parts.dropFirst().joined(separator: "\n---").trimmingCharacters(in: .whitespacesAndNewlines)
                for line in frontmatter.components(separatedBy: .newlines) {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.lowercased().hasPrefix("name:") {
                        let val = trimmed.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                        if !val.isEmpty { name = val }
                    } else if trimmed.lowercased().hasPrefix("description:") {
                        let val = trimmed.dropFirst(12).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                        if !val.isEmpty { description = val }
                    } else if trimmed.lowercased().hasPrefix("tools:") {
                        let raw = trimmed.dropFirst(6).trimmingCharacters(in: CharacterSet(charactersIn: " []\"'"))
                        allowedTools = raw.split(separator: ",").map {
                            $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                        }.filter { !$0.isEmpty }
                    }
                }
            }
        } else if let firstHeading = body.components(separatedBy: .newlines).first(where: { $0.hasPrefix("# ") }) {
            name = String(firstHeading.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }

        return SkillDefinition(
            name: name,
            description: description,
            systemPrompt: body,
            allowedTools: allowedTools,
            isEnabled: true,
            sourceMarkdown: markdown
        )
    }
}
