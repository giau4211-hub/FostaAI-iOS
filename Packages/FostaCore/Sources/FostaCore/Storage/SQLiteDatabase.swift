import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite)
import CSQLite
#endif

public enum SQLiteError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case invalidData(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare failed: \(msg)"
        case .stepFailed(let msg): return "SQLite step failed: \(msg)"
        case .invalidData(let msg): return "SQLite data error: \(msg)"
        }
    }
}

public enum SQLiteBindValue: Sendable {
    case text(String)
    case int(Int64)
    case double(Double)
    case blob(Data)
    case null
}

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Production, zero-dependency, actor-isolated SQLite3 database with WAL journaling and FTS5 indexing.
/// Persists conversations, messages, providers, models, memories, document chunks, skills, and agent checkpoints.
public actor SQLiteDatabase {
    private var db: OpaquePointer?
    public let path: String
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(path: String) throws {
        self.path = path
        self.encoder = JSONEncoder()
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601

        if path != ":memory:" {
            let dirURL = URL(fileURLWithPath: path).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw SQLiteError.openFailed(msg)
        }
        self.db = opened
        try Self.bootstrapSchema(db: opened)
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    // MARK: - Schema & Migrations

    private static func bootstrapSchema(db: OpaquePointer) throws {
        let statements = [
            "PRAGMA journal_mode = WAL;",
            "PRAGMA synchronous = NORMAL;",
            "PRAGMA foreign_keys = ON;",
            "PRAGMA busy_timeout = 5000;",

            """
            CREATE TABLE IF NOT EXISTS providers (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                base_url TEXT NOT NULL,
                protocol_type TEXT NOT NULL,
                is_default INTEGER NOT NULL DEFAULT 0,
                is_fosta_primary INTEGER NOT NULL DEFAULT 0,
                payload_json TEXT NOT NULL,
                updated_at REAL NOT NULL
            );
            """,

            """
            CREATE TABLE IF NOT EXISTS models (
                provider_id TEXT NOT NULL,
                model_id TEXT NOT NULL,
                display_name TEXT NOT NULL,
                is_manual INTEGER NOT NULL DEFAULT 0,
                payload_json TEXT NOT NULL,
                PRIMARY KEY (provider_id, model_id),
                FOREIGN KEY (provider_id) REFERENCES providers(id) ON DELETE CASCADE
            );
            """,

            """
            CREATE TABLE IF NOT EXISTS conversations (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                is_pinned INTEGER NOT NULL DEFAULT 0,
                project_id TEXT,
                payload_json TEXT NOT NULL,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            """,

            """
            CREATE TABLE IF NOT EXISTS messages (
                id TEXT PRIMARY KEY,
                conversation_id TEXT NOT NULL,
                role TEXT NOT NULL,
                content TEXT NOT NULL,
                payload_json TEXT NOT NULL,
                created_at REAL NOT NULL,
                FOREIGN KEY (conversation_id) REFERENCES conversations(id) ON DELETE CASCADE
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_messages_conv_created ON messages(conversation_id, created_at);",

            """
            CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
                message_id UNINDEXED,
                conversation_id UNINDEXED,
                content
            );
            """,

            """
            CREATE TABLE IF NOT EXISTS memories (
                id TEXT PRIMARY KEY,
                scope TEXT NOT NULL,
                project_id TEXT,
                conversation_id TEXT,
                is_enabled INTEGER NOT NULL DEFAULT 1,
                importance REAL NOT NULL DEFAULT 0.5,
                content TEXT NOT NULL,
                payload_json TEXT NOT NULL,
                updated_at REAL NOT NULL
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_memories_scope ON memories(scope, is_enabled);",

            """
            CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(
                memory_id UNINDEXED,
                content
            );
            """,

            """
            CREATE TABLE IF NOT EXISTS documents (
                id TEXT PRIMARY KEY,
                filename TEXT NOT NULL,
                mime_type TEXT NOT NULL,
                payload_json TEXT NOT NULL,
                created_at REAL NOT NULL
            );
            """,

            """
            CREATE TABLE IF NOT EXISTS document_chunks (
                id TEXT PRIMARY KEY,
                document_id TEXT NOT NULL,
                chunk_index INTEGER NOT NULL,
                page_number INTEGER,
                line_start INTEGER,
                line_end INTEGER,
                content TEXT NOT NULL,
                FOREIGN KEY (document_id) REFERENCES documents(id) ON DELETE CASCADE
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_doc_chunks_doc ON document_chunks(document_id, chunk_index);",

            """
            CREATE VIRTUAL TABLE IF NOT EXISTS document_chunks_fts USING fts5(
                chunk_id UNINDEXED,
                document_id UNINDEXED,
                content
            );
            """,

            """
            CREATE TABLE IF NOT EXISTS skills (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                is_enabled INTEGER NOT NULL DEFAULT 1,
                payload_json TEXT NOT NULL,
                updated_at REAL NOT NULL
            );
            """,

            """
            CREATE TABLE IF NOT EXISTS agent_runs (
                id TEXT PRIMARY KEY,
                status TEXT NOT NULL,
                payload_json TEXT NOT NULL,
                updated_at REAL NOT NULL
            );
            """,

            """
            CREATE TABLE IF NOT EXISTS app_kv (
                key TEXT PRIMARY KEY,
                value_text TEXT NOT NULL,
                updated_at REAL NOT NULL
            );
            """
        ]

        for sql in statements {
            try execRaw(db: db, sql: sql)
        }
    }

    private static func execRaw(db: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error \(rc)"
            if let errMsg { sqlite3_free(errMsg) }
            throw SQLiteError.stepFailed(msg)
        }
    }

    // MARK: - Generic Query Helpers

    public func execute(_ sql: String, bindings: [SQLiteBindValue] = []) throws {
        guard let db else { throw SQLiteError.openFailed("Database closed") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
            throw SQLiteError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)
        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw SQLiteError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    public func queryStrings(_ sql: String, bindings: [SQLiteBindValue] = [], column: Int32 = 0) throws -> [String] {
        guard let db else { throw SQLiteError.openFailed("Database closed") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
            throw SQLiteError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)

        var results: [String] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_ROW {
                if let cStr = sqlite3_column_text(statement, column) {
                    results.append(String(cString: cStr))
                }
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SQLiteError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }
        }
        return results
    }

    public func queryRows(_ sql: String, bindings: [SQLiteBindValue] = [], columnCount: Int32) throws -> [[String?]] {
        guard let db else { throw SQLiteError.openFailed("Database closed") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
            throw SQLiteError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        try bind(bindings, to: statement)

        var rows: [[String?]] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_ROW {
                var row: [String?] = []
                for idx in 0..<columnCount {
                    if let cStr = sqlite3_column_text(statement, idx) {
                        row.append(String(cString: cStr))
                    } else {
                        row.append(nil)
                    }
                }
                rows.append(row)
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SQLiteError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }
        }
        return rows
    }

    private func bind(_ values: [SQLiteBindValue], to stmt: OpaquePointer) throws {
        for (idx, val) in values.enumerated() {
            let pos = Int32(idx + 1)
            switch val {
            case .text(let s):
                sqlite3_bind_text(stmt, pos, s, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            case .int(let i):
                sqlite3_bind_int64(stmt, pos, i)
            case .double(let d):
                sqlite3_bind_double(stmt, pos, d)
            case .blob(let data):
                _ = data.withUnsafeBytes { rawBuf in
                    sqlite3_bind_blob(stmt, pos, rawBuf.baseAddress, Int32(data.count), SQLITE_TRANSIENT_DESTRUCTOR)
                }
            case .null:
                sqlite3_bind_null(stmt, pos)
            }
        }
    }

    // MARK: - JSON Encoding Helpers

    public func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let data = try encoder.encode(value)
        guard let str = String(data: data, encoding: .utf8) else {
            throw SQLiteError.invalidData("Unable to encode UTF-8 JSON")
        }
        return str
    }

    public func decodeJSON<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        guard let data = text.data(using: .utf8) else {
            throw SQLiteError.invalidData("Invalid UTF-8 JSON")
        }
        return try decoder.decode(type, from: data)
    }

    // MARK: - Providers & Models CRUD

    public func saveProvider(_ provider: APIProviderConfig) throws {
        let json = try encodeJSON(provider)
        try execute(
            """
            INSERT INTO providers (id, name, base_url, protocol_type, is_default, is_fosta_primary, payload_json, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                base_url = excluded.base_url,
                protocol_type = excluded.protocol_type,
                is_default = excluded.is_default,
                is_fosta_primary = excluded.is_fosta_primary,
                payload_json = excluded.payload_json,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(provider.id.uuidString),
                .text(provider.name),
                .text(provider.baseURL),
                .text(provider.protocolType.rawValue),
                .int(provider.isDefault ? 1 : 0),
                .int(provider.isFostaPrimary ? 1 : 0),
                .text(json),
                .double(provider.updatedAt.timeIntervalSince1970)
            ]
        )
    }

    public func loadProviders() throws -> [APIProviderConfig] {
        let payloads = try queryStrings("SELECT payload_json FROM providers ORDER BY is_fosta_primary DESC, is_default DESC, name ASC;")
        return try payloads.map { try decodeJSON(APIProviderConfig.self, from: $0) }
    }

    public func deleteProvider(id: UUID) throws {
        try execute("DELETE FROM providers WHERE id = ?;", bindings: [.text(id.uuidString)])
    }

    public func saveModel(_ model: AIModelDescriptor) throws {
        let json = try encodeJSON(model)
        try execute(
            """
            INSERT INTO models (provider_id, model_id, display_name, is_manual, payload_json)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(provider_id, model_id) DO UPDATE SET
                display_name = excluded.display_name,
                is_manual = excluded.is_manual,
                payload_json = excluded.payload_json;
            """,
            bindings: [
                .text(model.providerID.uuidString),
                .text(model.id),
                .text(model.displayName),
                .int(model.isManual ? 1 : 0),
                .text(json)
            ]
        )
    }

    public func replaceDiscoveredModels(_ models: [AIModelDescriptor], forProviderID providerID: UUID) throws {
        try execute("DELETE FROM models WHERE provider_id = ? AND is_manual = 0;", bindings: [.text(providerID.uuidString)])
        for model in models {
            try saveModel(model)
        }
    }

    public func loadModels(forProviderID providerID: UUID? = nil) throws -> [AIModelDescriptor] {
        let payloads: [String]
        if let providerID {
            payloads = try queryStrings(
                "SELECT payload_json FROM models WHERE provider_id = ? ORDER BY is_manual DESC, model_id ASC;",
                bindings: [.text(providerID.uuidString)]
            )
        } else {
            payloads = try queryStrings("SELECT payload_json FROM models ORDER BY is_manual DESC, model_id ASC;")
        }
        return try payloads.map { try decodeJSON(AIModelDescriptor.self, from: $0) }
    }

    public func deleteModel(providerID: UUID, modelID: String) throws {
        try execute(
            "DELETE FROM models WHERE provider_id = ? AND model_id = ?;",
            bindings: [.text(providerID.uuidString), .text(modelID)]
        )
    }

    // MARK: - Conversations & Messages CRUD

    public func saveConversation(_ conversation: Conversation) throws {
        let json = try encodeJSON(conversation)
        try execute(
            """
            INSERT INTO conversations (id, title, is_pinned, project_id, payload_json, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                is_pinned = excluded.is_pinned,
                project_id = excluded.project_id,
                payload_json = excluded.payload_json,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(conversation.id.uuidString),
                .text(conversation.title),
                .int(conversation.isPinned ? 1 : 0),
                conversation.projectID.map { .text($0.uuidString) } ?? .null,
                .text(json),
                .double(conversation.createdAt.timeIntervalSince1970),
                .double(conversation.updatedAt.timeIntervalSince1970)
            ]
        )
    }

    public func loadConversations() throws -> [Conversation] {
        let payloads = try queryStrings("SELECT payload_json FROM conversations ORDER BY is_pinned DESC, updated_at DESC;")
        return try payloads.map { try decodeJSON(Conversation.self, from: $0) }
    }

    public func loadConversation(id: UUID) throws -> Conversation? {
        let payloads = try queryStrings("SELECT payload_json FROM conversations WHERE id = ? LIMIT 1;", bindings: [.text(id.uuidString)])
        guard let first = payloads.first else { return nil }
        return try decodeJSON(Conversation.self, from: first)
    }

    public func deleteConversation(id: UUID) throws {
        try execute("DELETE FROM messages_fts WHERE conversation_id = ?;", bindings: [.text(id.uuidString)])
        try execute("DELETE FROM conversations WHERE id = ?;", bindings: [.text(id.uuidString)])
    }

    public func saveMessage(_ message: ChatMessage) throws {
        let json = try encodeJSON(message)
        try execute(
            """
            INSERT INTO messages (id, conversation_id, role, content, payload_json, created_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                content = excluded.content,
                payload_json = excluded.payload_json,
                created_at = excluded.created_at;
            """,
            bindings: [
                .text(message.id.uuidString),
                .text(message.conversationID.uuidString),
                .text(message.role.rawValue),
                .text(message.content),
                .text(json),
                .double(message.createdAt.timeIntervalSince1970)
            ]
        )
        try execute("DELETE FROM messages_fts WHERE message_id = ?;", bindings: [.text(message.id.uuidString)])
        if !message.content.isEmpty {
            try execute(
                "INSERT INTO messages_fts (message_id, conversation_id, content) VALUES (?, ?, ?);",
                bindings: [.text(message.id.uuidString), .text(message.conversationID.uuidString), .text(message.content)]
            )
        }
    }

    public func loadMessages(forConversationID conversationID: UUID) throws -> [ChatMessage] {
        let payloads = try queryStrings(
            "SELECT payload_json FROM messages WHERE conversation_id = ? ORDER BY created_at ASC;",
            bindings: [.text(conversationID.uuidString)]
        )
        return try payloads.map { try decodeJSON(ChatMessage.self, from: $0) }
    }

    public func deleteMessagesAfter(timestamp: Date, inConversationID conversationID: UUID) throws {
        let ids = try queryStrings(
            "SELECT id FROM messages WHERE conversation_id = ? AND created_at > ?;",
            bindings: [.text(conversationID.uuidString), .double(timestamp.timeIntervalSince1970)]
        )
        for id in ids {
            try execute("DELETE FROM messages_fts WHERE message_id = ?;", bindings: [.text(id)])
        }
        try execute(
            "DELETE FROM messages WHERE conversation_id = ? AND created_at > ?;",
            bindings: [.text(conversationID.uuidString), .double(timestamp.timeIntervalSince1970)]
        )
    }

    public func deleteMessage(id: UUID) throws {
        try execute("DELETE FROM messages_fts WHERE message_id = ?;", bindings: [.text(id.uuidString)])
        try execute("DELETE FROM messages WHERE id = ?;", bindings: [.text(id.uuidString)])
    }

    public func searchConversations(query: String) throws -> [Conversation] {
        let clean = sanitizeFTSQuery(query)
        guard !clean.isEmpty else { return try loadConversations() }

        let titleMatches = try queryStrings(
            "SELECT id FROM conversations WHERE title LIKE ?;",
            bindings: [.text("%\(query)%")]
        )
        let ftsMatches = (try? queryStrings(
            "SELECT DISTINCT conversation_id FROM messages_fts WHERE messages_fts MATCH ? LIMIT 50;",
            bindings: [.text(clean)]
        )) ?? []

        let combined = Set(titleMatches).union(ftsMatches)
        guard !combined.isEmpty else { return [] }
        let all = try loadConversations()
        return all.filter { combined.contains($0.id.uuidString) }
    }

    // MARK: - Key-Value Settings

    public func setKV(key: String, value: String) throws {
        try execute(
            """
            INSERT INTO app_kv (key, value_text, updated_at)
            VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value_text = excluded.value_text, updated_at = excluded.updated_at;
            """,
            bindings: [.text(key), .text(value), .double(Date().timeIntervalSince1970)]
        )
    }

    public func getKV(key: String) throws -> String? {
        try queryStrings("SELECT value_text FROM app_kv WHERE key = ? LIMIT 1;", bindings: [.text(key)]).first
    }

    // MARK: - Wipe All User Data

    public func wipeAllData() throws {
        let tables = [
            "messages_fts", "messages", "conversations",
            "memories_fts", "memories",
            "document_chunks_fts", "document_chunks", "documents",
            "skills", "agent_runs", "models", "providers", "app_kv"
        ]
        for table in tables {
            try execute("DELETE FROM \(table);")
        }
    }

    // MARK: - FTS Helper

    public func sanitizeFTSQuery(_ raw: String) -> String {
        let tokens = raw
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
        guard !tokens.isEmpty else { return "" }
        return tokens.prefix(12).map { "\"\($0)\"*" }.joined(separator: " OR ")
    }
}
