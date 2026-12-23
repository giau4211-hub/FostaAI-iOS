import Foundation

/// Central Application Core container wiring all modular FostaCore engines cleanly.
public final class FostaContainer: @unchecked Sendable {
    public let baseDirectory: URL
    public let database: SQLiteDatabase
    public let security: SecurityManager
    public let gateway: APIGateway
    public let providerManager: ProviderManager
    public let memoryEngine: MemoryEngine
    public let fileEngine: FileIntelligenceEngine
    public let toolRuntime: ToolRuntime
    public let mcpClient: MCPClient
    public let skillsManager: SkillsManager
    public let conversationEngine: ConversationEngine
    public let agentOrchestrator: AgentOrchestrator
    public let codingWorkspace: CodingWorkspaceEngine
    public let backgroundManager: BackgroundTaskManager

    private let webSearchConfigBox = LockedBox(WebSearchConfig())

    public init(
        baseDirectory: URL,
        transport: HTTPTransporting = URLSessionHTTPTransport(),
        secretStore: SecretStoring? = nil,
        ocrProvider: ImageOCRProviding? = nil,
        mediaProvider: MediaMetadataProviding? = nil
    ) throws {
        self.baseDirectory = baseDirectory
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)

        let dbPath = baseDirectory.appendingPathComponent("fosta_ai.sqlite").path
        self.database = try SQLiteDatabase(path: dbPath)
        self.security = secretStore.map { SecurityManager(store: $0) } ?? SecurityManager.makeDefault()
        self.gateway = APIGateway(transport: transport, security: security)
        self.providerManager = ProviderManager(database: database, security: security, gateway: gateway)
        self.memoryEngine = MemoryEngine(database: database)
        self.fileEngine = try FileIntelligenceEngine(
            database: database,
            storageRoot: baseDirectory.appendingPathComponent("files"),
            ocrProvider: ocrProvider,
            mediaProvider: mediaProvider
        )
        self.toolRuntime = ToolRuntime(security: security)
        self.mcpClient = MCPClient(transport: transport, security: security)
        self.skillsManager = SkillsManager(database: database)
        self.conversationEngine = ConversationEngine(
            database: database,
            gateway: gateway,
            providerManager: providerManager,
            memoryEngine: memoryEngine,
            fileEngine: fileEngine,
            toolRuntime: toolRuntime,
            skillsManager: skillsManager
        )
        self.agentOrchestrator = AgentOrchestrator(
            database: database,
            gateway: gateway,
            providerManager: providerManager,
            toolRuntime: toolRuntime
        )
        self.codingWorkspace = try CodingWorkspaceEngine(
            workspaceRoot: baseDirectory.appendingPathComponent("workspaces"),
            security: security,
            transport: transport
        )
        self.backgroundManager = BackgroundTaskManager(
            database: database,
            orchestrator: agentOrchestrator,
            security: security,
            transport: transport
        )
    }

    public func bootstrap() async throws {
        try await providerManager.bootstrap()
        try await memoryEngine.bootstrap()
        try await skillsManager.bootstrap()
        try await codingWorkspace.bootstrap()
        try await backgroundManager.bootstrap()

        // Restore WebSearchConfig if persisted
        if let raw = try await database.getKV(key: "web_search_config"),
           let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(WebSearchConfig.self, from: data) {
            webSearchConfigBox.set(decoded)
        }

        // Register real built-in tools
        let searchBox = webSearchConfigBox
        await toolRuntime.register(CalculatorTool(), defaultPermission: .allow, enabled: true)
        await toolRuntime.register(DataAnalysisTool(), defaultPermission: .allow, enabled: true)
        await toolRuntime.register(FileReaderTool(fileEngine: fileEngine), defaultPermission: .allow, enabled: true)
        await toolRuntime.register(KnowledgeBaseTool(memoryEngine: memoryEngine, fileEngine: fileEngine), defaultPermission: .allow, enabled: true)
        await toolRuntime.register(FileGeneratorTool(outputDirectory: baseDirectory.appendingPathComponent("generated_files")), defaultPermission: .ask, enabled: true)
        await toolRuntime.register(WebPageReaderTool(), defaultPermission: .allow, enabled: true)
        await toolRuntime.register(
            WebSearchTool(configProvider: { searchBox.get() }, security: security),
            defaultPermission: .allow,
            enabled: true
        )
        await toolRuntime.register(GitHubIntegrationTool(security: security), defaultPermission: .ask, enabled: true)
    }

    public func updateWebSearchConfig(_ config: WebSearchConfig, apiKey: String?) async throws {
        webSearchConfigBox.set(config)
        if let data = try? JSONEncoder().encode(config), let str = String(data: data, encoding: .utf8) {
            try await database.setKV(key: "web_search_config", value: str)
        }
        if let apiKey {
            try await security.setToolSecret(apiKey, key: "web_search_api_key")
        }
    }

    public func currentWebSearchConfig() -> WebSearchConfig {
        webSearchConfigBox.get()
    }

    /// Permanently erases all local user data, conversations, memories, files, workspaces, and Keychain secrets.
    public func wipeAllUserData() async throws {
        try await database.wipeAllData()
        try await security.wipeAllSecrets()
        for folder in ["files", "generated_files", "workspaces"] {
            let dir = baseDirectory.appendingPathComponent(folder)
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try await providerManager.bootstrap()
        try await skillsManager.bootstrap()
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: T) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}
