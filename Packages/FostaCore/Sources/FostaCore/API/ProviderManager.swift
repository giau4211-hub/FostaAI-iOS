import Foundation

/// Manages multiple AI providers simultaneously (with Fosta API prioritized as the initial template),
/// coordinates Keychain API key storage, model auto-discovery, manual model registration, and connection verification.
public actor ProviderManager {
    private let database: SQLiteDatabase
    private let security: SecurityManager
    private let gateway: APIGateway

    private var providers: [APIProviderConfig] = []
    private var modelsByProvider: [UUID: [AIModelDescriptor]] = [:]
    private var activeProviderID: UUID?
    private var activeModelID: String?

    public init(database: SQLiteDatabase, security: SecurityManager, gateway: APIGateway) {
        self.database = database
        self.security = security
        self.gateway = gateway
    }

    public func bootstrap() async throws {
        var loaded = try await database.loadProviders()
        if loaded.isEmpty {
            let fostaDefault = APIProviderConfig.defaultFostaTemplate()
            try await database.saveProvider(fostaDefault)
            loaded = [fostaDefault]
        }
        self.providers = loaded

        let allModels = try await database.loadModels()
        var grouped: [UUID: [AIModelDescriptor]] = [:]
        for model in allModels {
            grouped[model.providerID, default: []].append(model)
        }
        self.modelsByProvider = grouped

        if let savedProv = try await database.getKV(key: "active_provider_id"),
           let uuid = UUID(uuidString: savedProv),
           loaded.contains(where: { $0.id == uuid }) {
            self.activeProviderID = uuid
        } else {
            self.activeProviderID = loaded.first(where: { $0.isDefault })?.id ?? loaded.first?.id
        }

        if let savedModel = try await database.getKV(key: "active_model_id"), !savedModel.isEmpty {
            self.activeModelID = savedModel
        } else if let pid = activeProviderID {
            self.activeModelID = grouped[pid]?.first?.id
        }
    }

    public func allProviders() -> [APIProviderConfig] {
        providers
    }

    public func provider(id: UUID) -> APIProviderConfig? {
        providers.first(where: { $0.id == id })
    }

    public func models(forProviderID providerID: UUID) -> [AIModelDescriptor] {
        modelsByProvider[providerID] ?? []
    }

    public func allModels() -> [AIModelDescriptor] {
        providers.flatMap { modelsByProvider[$0.id] ?? [] }
    }

    public func currentSelection() -> (provider: APIProviderConfig, model: AIModelDescriptor)? {
        guard let pid = activeProviderID, let provider = provider(id: pid) else { return nil }
        let providerModels = modelsByProvider[pid] ?? []
        if let mid = activeModelID, let found = providerModels.first(where: { $0.id == mid }) {
            return (provider, found)
        }
        if let first = providerModels.first {
            return (provider, first)
        }
        return nil
    }

    public func select(providerID: UUID, modelID: String) async throws {
        guard providers.contains(where: { $0.id == providerID }) else {
            throw FostaAPIError.invalidConfiguration(message: "Nhà cung cấp không tồn tại.")
        }
        activeProviderID = providerID
        activeModelID = modelID
        try await database.setKV(key: "active_provider_id", value: providerID.uuidString)
        try await database.setKV(key: "active_model_id", value: modelID)
    }

    public func upsertProvider(_ config: APIProviderConfig, apiKey: String? = nil) async throws {
        var updated = config
        updated.updatedAt = Date()

        if updated.isDefault {
            for idx in providers.indices where providers[idx].id != updated.id && providers[idx].isDefault {
                providers[idx].isDefault = false
                try await database.saveProvider(providers[idx])
            }
        }

        try await database.saveProvider(updated)
        if let apiKey {
            try await security.setAPIKey(apiKey, forProviderID: updated.id)
        }

        if let index = providers.firstIndex(where: { $0.id == updated.id }) {
            providers[index] = updated
        } else {
            providers.append(updated)
        }

        if activeProviderID == nil || updated.isDefault {
            activeProviderID = updated.id
            try await database.setKV(key: "active_provider_id", value: updated.id.uuidString)
        }
    }

    public func deleteProvider(id: UUID) async throws {
        try await security.deleteAPIKey(forProviderID: id)
        try await database.deleteProvider(id: id)
        providers.removeAll { $0.id == id }
        modelsByProvider.removeValue(forKey: id)
        if activeProviderID == id {
            activeProviderID = providers.first?.id
            activeModelID = activeProviderID.flatMap { modelsByProvider[$0]?.first?.id }
        }
    }

    public func hasAPIKey(forProviderID providerID: UUID) async -> Bool {
        await security.hasAPIKey(forProviderID: providerID)
    }

    public func fetchAndSyncModels(forProviderID providerID: UUID) async throws -> [AIModelDescriptor] {
        guard let provider = provider(id: providerID) else {
            throw FostaAPIError.invalidConfiguration(message: "Không tìm thấy cấu hình nhà cung cấp.")
        }
        let discovered = try await gateway.fetchModels(for: provider)
        try await database.replaceDiscoveredModels(discovered, forProviderID: providerID)
        let refreshed = try await database.loadModels(forProviderID: providerID)
        modelsByProvider[providerID] = refreshed
        if activeProviderID == providerID && (activeModelID == nil || !refreshed.contains(where: { $0.id == activeModelID })) {
            activeModelID = refreshed.first?.id
            if let mid = activeModelID {
                try await database.setKV(key: "active_model_id", value: mid)
            }
        }
        return refreshed
    }

    public func addManualModel(
        id modelID: String,
        displayName: String? = nil,
        providerID: UUID,
        capabilities: ModelCapabilities? = nil
    ) async throws -> AIModelDescriptor {
        guard let provider = provider(id: providerID) else {
            throw FostaAPIError.invalidConfiguration(message: "Không tìm thấy nhà cung cấp.")
        }
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FostaAPIError.invalidConfiguration(message: "Model ID không được để trống.")
        }
        let resolvedCaps = capabilities ?? ModelCapabilities.inferred(for: trimmed, protocolType: provider.protocolType)
        let descriptor = AIModelDescriptor(
            id: trimmed,
            providerID: providerID,
            displayName: (displayName?.isEmpty == false ? displayName : trimmed),
            isManual: true,
            capabilities: resolvedCaps
        )
        try await database.saveModel(descriptor)
        var list = modelsByProvider[providerID] ?? []
        list.removeAll { $0.id == descriptor.id }
        list.insert(descriptor, at: 0)
        modelsByProvider[providerID] = list

        if activeProviderID == providerID && activeModelID == nil {
            activeModelID = descriptor.id
            try await database.setKV(key: "active_model_id", value: descriptor.id)
        }
        return descriptor
    }

    public func updateModelCapabilities(_ model: AIModelDescriptor) async throws {
        try await database.saveModel(model)
        var list = modelsByProvider[model.providerID] ?? []
        if let idx = list.firstIndex(where: { $0.id == model.id }) {
            list[idx] = model
        } else {
            list.append(model)
        }
        modelsByProvider[model.providerID] = list
    }

    public func deleteModel(providerID: UUID, modelID: String) async throws {
        try await database.deleteModel(providerID: providerID, modelID: modelID)
        modelsByProvider[providerID]?.removeAll { $0.id == modelID }
        if activeProviderID == providerID && activeModelID == modelID {
            activeModelID = modelsByProvider[providerID]?.first?.id
        }
    }

    public func testConnection(forProviderID providerID: UUID, sampleModelID: String? = nil) async -> ConnectionTestResult {
        guard let provider = provider(id: providerID) else {
            return ConnectionTestResult(isSuccess: false, latencyMs: 0, summaryMessage: "Không tìm thấy nhà cung cấp.", errorCategory: .endpoint)
        }
        let modelHint = sampleModelID ?? modelsByProvider[providerID]?.first?.id
        return await gateway.testConnection(for: provider, sampleModelID: modelHint)
    }

    public func verifyModel(providerID: UUID, modelID: String) async throws -> AIModelDescriptor {
        guard let provider = provider(id: providerID) else {
            throw FostaAPIError.invalidConfiguration(message: "Không tìm thấy nhà cung cấp.")
        }
        let existing = (modelsByProvider[providerID] ?? []).first(where: { $0.id == modelID })
            ?? AIModelDescriptor(id: modelID, providerID: providerID, isManual: true, capabilities: ModelCapabilities.inferred(for: modelID, protocolType: provider.protocolType))
        let verified = try await gateway.verifyModel(existing, on: provider)
        try await updateModelCapabilities(verified)
        return verified
    }
}
