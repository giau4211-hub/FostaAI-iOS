import Foundation

public enum MemoryScope: String, Codable, CaseIterable, Sendable, Identifiable {
    case shortTerm = "short_term"
    case longTerm = "long_term"
    case userPreference = "user_preference"
    case conversationSummary = "conversation_summary"
    case projectMemory = "project_memory"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .shortTerm: return "Ngắn hạn"
        case .longTerm: return "Dài hạn"
        case .userPreference: return "Sở thích người dùng"
        case .conversationSummary: return "Tóm tắt hội thoại"
        case .projectMemory: return "Bộ nhớ dự án"
        }
    }
}

public struct MemoryItem: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var scope: MemoryScope
    public var title: String
    public var content: String
    public var tags: [String]
    public var importance: Double // 0.0 ... 1.0
    public var isEnabled: Bool
    public var projectID: UUID?
    public var conversationID: UUID?
    public var embeddingVector: [Double]?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        scope: MemoryScope,
        title: String,
        content: String,
        tags: [String] = [],
        importance: Double = 0.7,
        isEnabled: Bool = true,
        projectID: UUID? = nil,
        conversationID: UUID? = nil,
        embeddingVector: [Double]? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.scope = scope
        self.title = title
        self.content = content
        self.tags = tags
        self.importance = min(1.0, max(0.0, importance))
        self.isEnabled = isEnabled
        self.projectID = projectID
        self.conversationID = conversationID
        self.embeddingVector = embeddingVector
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct RetrievedMemory: Hashable, Sendable {
    public var item: MemoryItem
    public var score: Double

    public init(item: MemoryItem, score: Double) {
        self.item = item
        self.score = score
    }
}

/// Advanced Memory System supporting Short-term, Long-term, User Preferences, Conversation Summary,
/// Project Memory, hybrid Semantic + FTS5 Retrieval, Context Compression, and full user CRUD/toggle controls.
public actor MemoryEngine {
    private let database: SQLiteDatabase
    private var globalEnabled: Bool = true

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func bootstrap() async throws {
        if let saved = try await database.getKV(key: "memory_global_enabled") {
            self.globalEnabled = (saved == "true")
        }
    }

    public func isEnabled() -> Bool {
        globalEnabled
    }

    public func setGlobalEnabled(_ enabled: Bool) async throws {
        self.globalEnabled = enabled
        try await database.setKV(key: "memory_global_enabled", value: enabled ? "true" : "false")
    }

    // MARK: - CRUD

    public func upsert(_ item: MemoryItem) async throws {
        var updated = item
        updated.updatedAt = Date()
        let json = try await database.encodeJSON(updated)
        try await database.execute(
            """
            INSERT INTO memories (id, scope, project_id, conversation_id, is_enabled, importance, content, payload_json, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                scope = excluded.scope,
                project_id = excluded.project_id,
                conversation_id = excluded.conversation_id,
                is_enabled = excluded.is_enabled,
                importance = excluded.importance,
                content = excluded.content,
                payload_json = excluded.payload_json,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(updated.id.uuidString),
                .text(updated.scope.rawValue),
                updated.projectID.map { .text($0.uuidString) } ?? .null,
                updated.conversationID.map { .text($0.uuidString) } ?? .null,
                .int(updated.isEnabled ? 1 : 0),
                .double(updated.importance),
                .text("\(updated.title) \(updated.content) \(updated.tags.joined(separator: " "))"),
                .text(json),
                .double(updated.updatedAt.timeIntervalSince1970)
            ]
        )
        try await database.execute("DELETE FROM memories_fts WHERE memory_id = ?;", bindings: [.text(updated.id.uuidString)])
        try await database.execute(
            "INSERT INTO memories_fts (memory_id, content) VALUES (?, ?);",
            bindings: [.text(updated.id.uuidString), .text("\(updated.title)\n\(updated.content)\n\(updated.tags.joined(separator: " "))")]
        )
    }

    public func allMemories(scope: MemoryScope? = nil) async throws -> [MemoryItem] {
        let payloads: [String]
        if let scope {
            payloads = try await database.queryStrings(
                "SELECT payload_json FROM memories WHERE scope = ? ORDER BY updated_at DESC;",
                bindings: [.text(scope.rawValue)]
            )
        } else {
            payloads = try await database.queryStrings("SELECT payload_json FROM memories ORDER BY updated_at DESC;")
        }
        return try payloads.map { try decodeMemory($0) }
    }

    public func deleteMemory(id: UUID) async throws {
        try await database.execute("DELETE FROM memories_fts WHERE memory_id = ?;", bindings: [.text(id.uuidString)])
        try await database.execute("DELETE FROM memories WHERE id = ?;", bindings: [.text(id.uuidString)])
    }

    public func toggleMemory(id: UUID, isEnabled: Bool) async throws {
        guard var item = try await allMemories().first(where: { $0.id == id }) else { return }
        item.isEnabled = isEnabled
        try await upsert(item)
    }

    // MARK: - Hybrid Semantic & Lexical Retrieval

    /// Retrieves only the most relevant memories for a query using hybrid scoring:
    /// FTS5 lexical match + local character/token cosine similarity + embedding cosine (if present) + importance & recency decay.
    public func retrieveRelevantMemories(
        for query: String,
        conversationID: UUID? = nil,
        projectID: UUID? = nil,
        limit: Int = 6
    ) async throws -> [RetrievedMemory] {
        guard globalEnabled else { return [] }

        let all = try await allMemories().filter { item in
            guard item.isEnabled else { return false }
            if item.scope == .projectMemory, let itemProj = item.projectID {
                return projectID == itemProj
            }
            if item.scope == .conversationSummary, let itemConv = item.conversationID {
                return conversationID == itemConv
            }
            return true
        }
        guard !all.isEmpty else { return [] }

        let sanitizedFTS = await database.sanitizeFTSQuery(query)
        var ftsMatchedIDs = Set<String>()
        if !sanitizedFTS.isEmpty {
            let ids = (try? await database.queryStrings(
                "SELECT memory_id FROM memories_fts WHERE memories_fts MATCH ? LIMIT 40;",
                bindings: [.text(sanitizedFTS)]
            )) ?? []
            ftsMatchedIDs = Set(ids)
        }

        let queryVector = Self.localSemanticFeatureVector(for: query)
        let now = Date()

        var scored: [RetrievedMemory] = []
        for item in all {
            let docVector = Self.localSemanticFeatureVector(for: "\(item.title) \(item.content) \(item.tags.joined(separator: " "))")
            let semanticScore = Self.sparseCosineSimilarity(queryVector, docVector)
            let ftsBoost = ftsMatchedIDs.contains(item.id.uuidString) ? 0.35 : 0.0
            let prefBoost = item.scope == .userPreference ? 0.25 : 0.0
            let summaryBoost = (item.scope == .conversationSummary && item.conversationID == conversationID) ? 0.40 : 0.0
            let daysOld = max(0, now.timeIntervalSince(item.updatedAt) / 86_400.0)
            let recencyFactor = 1.0 / (1.0 + daysOld * 0.02)

            let totalScore = (semanticScore * 0.55) + ftsBoost + prefBoost + summaryBoost + (item.importance * 0.15 * recencyFactor)
            if totalScore > 0.14 || item.scope == .userPreference || summaryBoost > 0 {
                scored.append(RetrievedMemory(item: item, score: totalScore))
            }
        }

        return Array(scored.sorted { $0.score > $1.score }.prefix(limit))
    }

    public func formatMemorySystemAddendum(
        for query: String,
        conversationID: UUID? = nil,
        projectID: UUID? = nil
    ) async throws -> String {
        let hits = try await retrieveRelevantMemories(
            for: query,
            conversationID: conversationID,
            projectID: projectID,
            limit: 6
        )
        guard !hits.isEmpty else { return "" }

        var lines = ["[Fosta Memory Context — Relevant User & Project Knowledge]"]
        for hit in hits {
            lines.append("- (\(hit.item.scope.displayName)) \(hit.item.title): \(hit.item.content)")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Automatic Fact Extraction & Context Compression

    /// Extracts explicit user preferences or persistent facts from a user message without extra API calls.
    public func extractHeuristicPreferences(from userMessage: String, conversationID: UUID) async throws {
        guard globalEnabled else { return }
        let trimmed = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 12 && trimmed.count <= 400 else { return }

        let triggers = [
            "hãy nhớ rằng", "ghi nhớ giúp", "nhớ giúp tôi", "tôi thích", "tôi là ", "tôi đang dùng",
            "remember that", "please remember", "my preference is", "i prefer ", "always reply in"
        ]
        let lower = trimmed.lowercased()
        guard triggers.contains(where: { lower.contains($0) }) else { return }

        let existing = try await allMemories(scope: .userPreference)
        if existing.contains(where: { $0.content.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return
        }

        let item = MemoryItem(
            scope: .userPreference,
            title: "Ghi nhớ từ hội thoại",
            content: trimmed,
            tags: ["auto-detected"],
            importance: 0.85,
            conversationID: conversationID
        )
        try await upsert(item)
    }

    /// Compresses older conversation turns so we never wastefully send the entire raw history when
    /// approaching the model's context window. Uses the active AI provider when supplied, or deterministic
    /// extractive compression as a zero-token fallback.
    public func compressConversationIfNeeded(
        conversationID: UUID,
        messages: [ChatMessage],
        contextWindowTokens: Int,
        gateway: APIGateway? = nil,
        provider: APIProviderConfig? = nil,
        model: AIModelDescriptor? = nil
    ) async throws -> (summary: String?, retainedMessages: [ChatMessage]) {
        let budgetChars = max(12_000, Int(Double(contextWindowTokens) * 2.2))
        let totalChars = messages.reduce(0) { $0 + $1.content.count }

        guard totalChars > budgetChars, messages.count > 8 else {
            return (nil, messages)
        }

        // Keep the latest 6 messages verbatim (short-term memory), summarize older messages
        let splitIndex = max(1, messages.count - 6)
        let older = Array(messages[..<splitIndex])
        let recent = Array(messages[splitIndex...])

        let summaryText: String
        if let gateway, let provider, let model {
            let transcript = older.map { "\($0.role.rawValue.uppercased()): \(String($0.content.prefix(800)))" }
                .joined(separator: "\n")
            var params = GenerationParameters(
                systemPrompt: "Summarize the key facts, user goals, technical decisions, and open questions from this conversation concisely in bullet points. Preserve exact identifiers, filenames, and requirements.",
                temperature: 0.2,
                maxTokens: 600,
                stream: false,
                enableMemory: false,
                enableTools: false
            )
            params.stream = false
            let spec = InferenceRequestSpec(
                provider: provider,
                model: model,
                messages: [InferenceMessageInput(role: .user, content: transcript)],
                parameters: params
            )
            if let result = try? await gateway.complete(spec: spec), !result.text.isEmpty {
                summaryText = result.text
            } else {
                summaryText = Self.extractiveSummary(of: older)
            }
        } else {
            summaryText = Self.extractiveSummary(of: older)
        }

        if globalEnabled {
            let existingSummaries = try await allMemories(scope: .conversationSummary)
                .filter { $0.conversationID == conversationID }
            let summaryID = existingSummaries.first?.id ?? UUID()
            let item = MemoryItem(
                id: summaryID,
                scope: .conversationSummary,
                title: "Tóm tắt ngữ cảnh nén",
                content: summaryText,
                tags: ["compressed-context"],
                importance: 0.9,
                conversationID: conversationID
            )
            try await upsert(item)
        }

        return (summaryText, recent)
    }

    public static func extractiveSummary(of messages: [ChatMessage]) -> String {
        let lines = messages.compactMap { msg -> String? in
            let snippet = msg.content
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !snippet.isEmpty else { return nil }
            return "- [\(msg.role.rawValue)] \(String(snippet.prefix(200)))"
        }
        return lines.suffix(12).joined(separator: "\n")
    }

    // MARK: - Local Semantic Vectorization (Word + Char Trigram Hashing)

    public static func localSemanticFeatureVector(for text: String) -> [String: Double] {
        let normalized = text.lowercased()
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let tokens = normalized
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }

        var weights: [String: Double] = [:]
        for token in tokens {
            weights["w:\(token)", default: 0] += 1.0
            if token.count >= 4 {
                let chars = Array(token)
                for i in 0...(chars.count - 3) {
                    let tri = String(chars[i..<(i + 3)])
                    weights["g:\(tri)", default: 0] += 0.35
                }
            }
        }
        return weights
    }

    public static func sparseCosineSimilarity(_ a: [String: Double], _ b: [String: Double]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var dot = 0.0
        for (k, v) in a {
            if let bv = b[k] {
                dot += v * bv
            }
        }
        if dot == 0 { return 0 }
        let normA = sqrt(a.values.reduce(0) { $0 + $1 * $1 })
        let normB = sqrt(b.values.reduce(0) { $0 + $1 * $1 })
        guard normA > 0, normB > 0 else { return 0 }
        return dot / (normA * normB)
    }

    private func decodeMemory(_ json: String) throws -> MemoryItem {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(MemoryItem.self, from: Data(json.utf8))
    }
}
