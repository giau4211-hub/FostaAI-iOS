import Foundation
import SwiftUI
import Observation
import FostaCore

public enum FostaAppSection: String, CaseIterable, Identifiable {
    case chat
    case agents
    case workspace
    case memory
    case toolsAndSkills
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .chat: return "Trò chuyện"
        case .agents: return "AI Agents"
        case .workspace: return "Coding Workspace"
        case .memory: return "Bộ nhớ"
        case .toolsAndSkills: return "Tools & Skills"
        case .settings: return "API & Cài đặt"
        }
    }

    public var systemImage: String {
        switch self {
        case .chat: return "bubble.left.and.text.bubble.right"
        case .agents: return "cpu"
        case .workspace: return "chevron.left.forwardslash.chevron.right"
        case .memory: return "brain.head.profile"
        case .toolsAndSkills: return "wrench.and.screwdriver"
        case .settings: return "slider.horizontal.3"
        }
    }
}

public struct PendingToolConfirmation: Identifiable {
    public let id = UUID()
    public let toolName: String
    public let argumentsJSON: String
    private let continuation: CheckedContinuation<Bool, Never>

    public init(toolName: String, argumentsJSON: String, continuation: CheckedContinuation<Bool, Never>) {
        self.toolName = toolName
        self.argumentsJSON = argumentsJSON
        self.continuation = continuation
    }

    public func resolve(_ approved: Bool) {
        continuation.resume(returning: approved)
    }
}

/// Main `@Observable` state store connecting all SwiftUI screens to `FostaContainer`.
/// Uses throttled streaming coalescing so rapid SSE tokens never drop frames on iOS.
@MainActor
@Observable
public final class FostaAppStore {
    public let container: FostaContainer
    public let platformCoordinator = FostaPlatformCoordinator()

    // Navigation & Theme
    public var selectedSection: FostaAppSection = .chat
    public var preferredColorScheme: ColorScheme? = nil // nil = System
    public var isSidebarPresented: Bool = false

    // Providers & Models
    public var providers: [APIProviderConfig] = []
    public var modelsByProvider: [UUID: [AIModelDescriptor]] = [:]
    public var activeProviderID: UUID?
    public var activeModelID: String?
    public var providerHasKey: [UUID: Bool] = [:]

    // Conversations & Active Chat
    public var conversations: [Conversation] = []
    public var searchQuery: String = ""
    public var selectedConversationID: UUID?
    public var messages: [ChatMessage] = []
    public var pendingAttachments: [AttachmentReference] = []
    public var isImportingFiles: Bool = false
    public var generationParameters = GenerationParameters()

    // Live Streaming State
    public var isStreaming: Bool = false
    public var streamingMessageID: UUID?
    public var streamingContent: String = ""
    public var streamingReasoning: String = ""
    public var activeToolBanner: String?
    public var lastErrorMessage: String?
    public var pendingToolConfirmation: PendingToolConfirmation?

    // Memory, Documents, Skills, Tools, Agents, Workspace
    public var isMemoryEnabled: Bool = true
    public var memories: [MemoryItem] = []
    public var documents: [IndexedDocument] = []
    public var skills: [SkillDefinition] = []
    public var registeredTools: [(name: String, displayName: String, description: String, enabled: Bool, permission: ToolPermissionPolicy)] = []
    public var mcpServers: [MCPServerConfig] = []
    public var customRESTTools: [CustomRESTToolConfig] = []
    public var agentRuns: [AgentRunState] = []
    public var resumableRunsCount: Int = 0
    public var workspaceProjects: [WorkspaceProject] = []
    public var diagnosticLogs: [DiagnosticLogEntry] = []

    private var activeGenerationTask: Task<Void, Never>?
    private var lastStreamUIUpdate: Date = .distantPast

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dataRoot = appSupport.appendingPathComponent("FostaAI", isDirectory: true)
        do {
            self.container = try FostaContainer(
                baseDirectory: dataRoot,
                ocrProvider: VisionImageOCRProvider(),
                mediaProvider: AVMediaMetadataProvider()
            )
        } catch {
            fatalError("Failed to initialize FostaContainer: \(error)")
        }
    }

    public func bootstrap() async {
        do {
            try await container.bootstrap()
            await platformCoordinator.requestNotificationPermission()
            platformCoordinator.registerBackgroundTasks { [weak self] in
                await self?.resumeInterruptedAgentsInBackground()
            }
            await refreshAllState()
            await importPendingSharedInboxFiles()

            if conversations.isEmpty {
                await createNewConversation()
            } else if selectedConversationID == nil {
                selectedConversationID = conversations.first?.id
                if let id = selectedConversationID {
                    await loadMessages(for: id)
                }
            }
        } catch {
            lastErrorMessage = "Khởi tạo dữ liệu thất bại: \(error.localizedDescription)"
        }
    }

    public func refreshAllState() async {
        providers = await container.providerManager.allProviders()
        var map: [UUID: [AIModelDescriptor]] = [:]
        var keyMap: [UUID: Bool] = [:]
        for p in providers {
            map[p.id] = await container.providerManager.models(forProviderID: p.id)
            keyMap[p.id] = await container.providerManager.hasAPIKey(forProviderID: p.id)
        }
        modelsByProvider = map
        providerHasKey = keyMap

        if let sel = await container.providerManager.currentSelection() {
            activeProviderID = sel.provider.id
            activeModelID = sel.model.id
        } else {
            activeProviderID = providers.first?.id
            activeModelID = activeProviderID.flatMap { map[$0]?.first?.id }
        }

        conversations = (try? await (searchQuery.isEmpty
            ? container.conversationEngine.listConversations()
            : container.conversationEngine.searchConversations(query: searchQuery))) ?? []

        isMemoryEnabled = await container.memoryEngine.isEnabled()
        memories = (try? await container.memoryEngine.allMemories()) ?? []
        documents = (try? await container.fileEngine.allDocuments()) ?? []
        skills = await container.skillsManager.allSkills()
        registeredTools = await container.toolRuntime.listRegisteredTools()
        agentRuns = (try? await container.agentOrchestrator.listRuns()) ?? []
        resumableRunsCount = ((try? await container.backgroundManager.resumableAgentRuns()) ?? []).count
        workspaceProjects = await container.codingWorkspace.allProjects()
        diagnosticLogs = await container.security.recentLogs()

        // Restore persisted MCP & Custom REST tool configs
        if let rawMCP = try? await container.database.getKV(key: "mcp_servers_json"),
           let data = rawMCP.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([MCPServerConfig].self, from: data) {
            mcpServers = decoded
        }
        if let rawREST = try? await container.database.getKV(key: "custom_rest_tools_json"),
           let data = rawREST.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([CustomRESTToolConfig].self, from: data) {
            customRESTTools = decoded
            for cfg in decoded where cfg.isEnabled {
                await container.toolRuntime.register(CustomRESTEndpointTool(config: cfg), defaultPermission: cfg.isWriteAction ? .ask : .allow, enabled: true)
            }
        }
    }

    // MARK: - Provider & Model Actions

    public var activeProvider: APIProviderConfig? {
        providers.first(where: { $0.id == activeProviderID })
    }

    public var activeModel: AIModelDescriptor? {
        guard let pid = activeProviderID, let mid = activeModelID else { return nil }
        return modelsByProvider[pid]?.first(where: { $0.id == mid })
    }

    public func selectModel(providerID: UUID, modelID: String) async {
        do {
            try await container.providerManager.select(providerID: providerID, modelID: modelID)
            activeProviderID = providerID
            activeModelID = modelID
            if let convID = selectedConversationID {
                try await container.conversationEngine.updateConversationModel(
                    conversationID: convID,
                    providerID: providerID,
                    modelID: modelID
                )
            }
            FostaHaptics.impact(.light)
            await refreshAllState()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func saveProvider(_ config: APIProviderConfig, apiKey: String?) async {
        do {
            try await container.providerManager.upsertProvider(config, apiKey: apiKey)
            FostaHaptics.notification(.success)
            await refreshAllState()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func deleteProvider(id: UUID) async {
        do {
            try await container.providerManager.deleteProvider(id: id)
            await refreshAllState()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func fetchModels(forProviderID id: UUID) async -> Result<Int, Error> {
        do {
            let list = try await container.providerManager.fetchAndSyncModels(forProviderID: id)
            await refreshAllState()
            FostaHaptics.notification(.success)
            return .success(list.count)
        } catch {
            FostaHaptics.notification(.error)
            return .failure(error)
        }
    }

    public func addManualModel(providerID: UUID, modelID: String, displayName: String, capabilities: ModelCapabilities? = nil) async {
        do {
            _ = try await container.providerManager.addManualModel(
                id: modelID,
                displayName: displayName.isEmpty ? nil : displayName,
                providerID: providerID,
                capabilities: capabilities
            )
            await refreshAllState()
            FostaHaptics.notification(.success)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func testConnection(forProviderID id: UUID, sampleModelID: String? = nil) async -> ConnectionTestResult {
        let res = await container.providerManager.testConnection(forProviderID: id, sampleModelID: sampleModelID)
        diagnosticLogs = await container.security.recentLogs()
        FostaHaptics.notification(res.isSuccess ? .success : .error)
        return res
    }

    // MARK: - Conversation Actions

    public func createNewConversation() async {
        do {
            let conv = try await container.conversationEngine.createConversation()
            selectedConversationID = conv.id
            messages = []
            pendingAttachments = []
            selectedSection = .chat
            FostaHaptics.impact(.light)
            await refreshAllState()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func selectConversation(_ conversation: Conversation) async {
        selectedConversationID = conversation.id
        selectedSection = .chat
        if let pid = conversation.providerID, let mid = conversation.modelID {
            activeProviderID = pid
            activeModelID = mid
        }
        await loadMessages(for: conversation.id)
    }

    public func loadMessages(for conversationID: UUID) async {
        messages = (try? await container.conversationEngine.messages(for: conversationID)) ?? []
    }

    public func renameConversation(id: UUID, title: String) async {
        try? await container.conversationEngine.renameConversation(id: id, newTitle: title)
        await refreshAllState()
    }

    public func togglePinConversation(_ conv: Conversation) async {
        try? await container.conversationEngine.setPinned(!conv.isPinned, conversationID: conv.id)
        FostaHaptics.impact(.light)
        await refreshAllState()
    }

    public func deleteConversation(id: UUID) async {
        try? await container.conversationEngine.deleteConversation(id: id)
        if selectedConversationID == id {
            selectedConversationID = nil
            messages = []
        }
        await refreshAllState()
        if selectedConversationID == nil, let first = conversations.first {
            await selectConversation(first)
        }
    }

    public func branchConversation(atMessageID messageID: UUID) async {
        guard let currentID = selectedConversationID else { return }
        do {
            let branched = try await container.conversationEngine.branchConversation(from: currentID, atMessageID: messageID)
            FostaHaptics.notification(.success)
            await refreshAllState()
            await selectConversation(branched)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Sending, Streaming, Edit, Regenerate & Stop

    public func sendUserMessage(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !pendingAttachments.isEmpty else { return }
        guard !isStreaming else { return }

        lastErrorMessage = nil
        let attachmentsSnapshot = pendingAttachments
        pendingAttachments = []

        activeGenerationTask = Task {
            if selectedConversationID == nil {
                await createNewConversation()
            }
            guard let convID = selectedConversationID else { return }

            isStreaming = true
            streamingContent = ""
            streamingReasoning = ""
            activeToolBanner = nil
            FostaHaptics.impact(.medium)

            do {
                _ = try await container.conversationEngine.sendMessage(
                    conversationID: convID,
                    userText: trimmed.isEmpty ? "Hãy phân tích các tệp đính kèm." : trimmed,
                    attachments: attachmentsSnapshot,
                    parameters: generationParameters,
                    onProgress: { [weak self] snapshot in
                        await self?.handleStreamProgress(snapshot)
                    },
                    onToolConfirm: { [weak self] toolName, argsJSON in
                        await self?.requestToolConfirmation(toolName: toolName, argumentsJSON: argsJSON) ?? false
                    }
                )
                await finishStreaming(conversationID: convID)
                FostaHaptics.notification(.success)
            } catch {
                await finishStreaming(conversationID: convID)
                if (error as? FostaAPIError) != .cancelled {
                    lastErrorMessage = error.localizedDescription
                    FostaHaptics.notification(.error)
                }
            }
        }
    }

    public func editAndResend(messageID: UUID, newContent: String) {
        guard let convID = selectedConversationID, !isStreaming else { return }
        lastErrorMessage = nil

        activeGenerationTask = Task {
            isStreaming = true
            streamingContent = ""
            streamingReasoning = ""
            do {
                _ = try await container.conversationEngine.editAndResend(
                    conversationID: convID,
                    messageID: messageID,
                    newContent: newContent,
                    parameters: generationParameters,
                    onProgress: { [weak self] snapshot in
                        await self?.handleStreamProgress(snapshot)
                    },
                    onToolConfirm: { [weak self] toolName, argsJSON in
                        await self?.requestToolConfirmation(toolName: toolName, argumentsJSON: argsJSON) ?? false
                    }
                )
                await finishStreaming(conversationID: convID)
            } catch {
                await finishStreaming(conversationID: convID)
                if (error as? FostaAPIError) != .cancelled {
                    lastErrorMessage = error.localizedDescription
                }
            }
        }
    }

    public func regenerateResponse(messageID: UUID? = nil) {
        guard let convID = selectedConversationID, !isStreaming else { return }
        lastErrorMessage = nil

        activeGenerationTask = Task {
            isStreaming = true
            streamingContent = ""
            streamingReasoning = ""
            do {
                _ = try await container.conversationEngine.regenerateResponse(
                    conversationID: convID,
                    targetAssistantMessageID: messageID,
                    parameters: generationParameters,
                    onProgress: { [weak self] snapshot in
                        await self?.handleStreamProgress(snapshot)
                    },
                    onToolConfirm: { [weak self] toolName, argsJSON in
                        await self?.requestToolConfirmation(toolName: toolName, argumentsJSON: argsJSON) ?? false
                    }
                )
                await finishStreaming(conversationID: convID)
            } catch {
                await finishStreaming(conversationID: convID)
                if (error as? FostaAPIError) != .cancelled {
                    lastErrorMessage = error.localizedDescription
                }
            }
        }
    }

    public func stopGeneration() {
        activeGenerationTask?.cancel()
        activeGenerationTask = nil
        if let convID = selectedConversationID {
            Task {
                await container.conversationEngine.cancelGeneration(for: convID)
                await finishStreaming(conversationID: convID)
            }
        }
        FostaHaptics.impact(.soft)
    }

    private func handleStreamProgress(_ snapshot: StreamingProgressSnapshot) async {
        let now = Date()
        // Coalesce UI updates to ~25fps during fast token bursts to eliminate SwiftUI lag
        if !snapshot.isCompleted && snapshot.activeToolName == nil && now.timeIntervalSince(lastStreamUIUpdate) < 0.04 {
            return
        }
        lastStreamUIUpdate = now
        streamingMessageID = snapshot.assistantMessageID
        streamingContent = snapshot.content
        streamingReasoning = snapshot.reasoningContent
        activeToolBanner = snapshot.activeToolName
    }

    private func finishStreaming(conversationID: UUID) async {
        isStreaming = false
        streamingMessageID = nil
        streamingContent = ""
        streamingReasoning = ""
        activeToolBanner = nil
        await loadMessages(for: conversationID)
        await refreshAllState()
    }

    private func requestToolConfirmation(toolName: String, argumentsJSON: String) async -> Bool {
        await withCheckedContinuation { continuation in
            pendingToolConfirmation = PendingToolConfirmation(
                toolName: toolName,
                argumentsJSON: argumentsJSON,
                continuation: continuation
            )
        }
    }

    // MARK: - File Ingestion (Coordinated iOS Security-Scoped & iCloud Drive Access)

    public func importFilesFromPicker(urls: [URL]) async {
        guard !urls.isEmpty else { return }
        isImportingFiles = true
        lastErrorMessage = nil
        defer { isImportingFiles = false }

        var errors: [String] = []
        for url in urls {
            do {
                let (data, filename) = try FostaFileReaderHelper.readCoordinatedData(from: url)
                let doc = try await container.fileEngine.ingestData(data, filename: filename)
                let isImage = ["jpg", "jpeg", "png", "heic", "webp"].contains(doc.fileExtension.lowercased())
                pendingAttachments.append(AttachmentReference(
                    id: doc.id,
                    filename: doc.filename,
                    mimeType: doc.mimeType,
                    fileSizeBytes: doc.fileSizeBytes,
                    localRelativePath: doc.localRelativePath,
                    extractedSummary: doc.summary,
                    pageCount: doc.pageCount,
                    isImage: isImage,
                    extractionStatus: doc.status
                ))
            } catch {
                errors.append("'\(url.lastPathComponent)': \(error.localizedDescription)")
            }
        }

        await refreshAllState()
        if errors.isEmpty {
            FostaHaptics.notification(.success)
        } else {
            lastErrorMessage = "Lỗi khi thêm tệp — " + errors.joined(separator: "; ")
            FostaHaptics.notification(.error)
        }
    }

    public func importFileFromPicker(url: URL) async {
        await importFilesFromPicker(urls: [url])
    }

    public func importImageData(_ data: Data, filename: String) async {
        isImportingFiles = true
        defer { isImportingFiles = false }
        do {
            let doc = try await container.fileEngine.ingestData(data, filename: filename)
            pendingAttachments.append(AttachmentReference(
                id: doc.id,
                filename: doc.filename,
                mimeType: doc.mimeType,
                fileSizeBytes: doc.fileSizeBytes,
                localRelativePath: doc.localRelativePath,
                extractedSummary: doc.summary,
                pageCount: doc.pageCount,
                isImage: true,
                extractionStatus: doc.status
            ))
            await refreshAllState()
            FostaHaptics.notification(.success)
        } catch {
            lastErrorMessage = "Lỗi xử lý hình ảnh: \(error.localizedDescription)"
            FostaHaptics.notification(.error)
        }
    }

    private func importPendingSharedInboxFiles() async {
        let sharedURLs = platformCoordinator.consumeSharedInboxFiles()
        for url in sharedURLs {
            if let doc = try? await container.fileEngine.ingestFile(at: url) {
                let isImage = ["jpg", "jpeg", "png", "heic", "webp"].contains(doc.fileExtension.lowercased())
                pendingAttachments.append(AttachmentReference(
                    id: doc.id,
                    filename: doc.filename,
                    mimeType: doc.mimeType,
                    fileSizeBytes: doc.fileSizeBytes,
                    localRelativePath: doc.localRelativePath,
                    extractedSummary: doc.summary,
                    pageCount: doc.pageCount,
                    isImage: isImage,
                    extractionStatus: doc.status
                ))
            }
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Agents & Background Resume

    public func startAgentRun(goal: String, guardrails: AgentGuardrails) {
        platformCoordinator.scheduleBackgroundProcessingIfNeeded()
        Task {
            do {
                let result = try await container.agentOrchestrator.startRun(
                    goal: goal,
                    guardrails: guardrails,
                    onStateChange: { [weak self] _ in
                        await self?.reloadAgentRuns()
                    },
                    onToolConfirm: { [weak self] toolName, argsJSON in
                        await self?.requestToolConfirmation(toolName: toolName, argumentsJSON: argsJSON) ?? false
                    }
                )
                await reloadAgentRuns()
                platformCoordinator.postLocalNotification(
                    title: "Fosta Agent hoàn tất",
                    body: "Tác vụ '\(result.goal.prefix(60))' kết thúc với trạng thái: \(result.status.rawValue)"
                )
            } catch {
                lastErrorMessage = "Agent gặp lỗi: \(error.localizedDescription)"
                await reloadAgentRuns()
            }
        }
    }

    public func resumeAgentRun(id: UUID) {
        Task {
            do {
                _ = try await container.agentOrchestrator.resumeRun(
                    id: id,
                    onStateChange: { [weak self] _ in
                        await self?.reloadAgentRuns()
                    },
                    onToolConfirm: { [weak self] toolName, argsJSON in
                        await self?.requestToolConfirmation(toolName: toolName, argumentsJSON: argsJSON) ?? false
                    }
                )
                await reloadAgentRuns()
            } catch {
                lastErrorMessage = "Không thể khôi phục Agent: \(error.localizedDescription)"
                await reloadAgentRuns()
            }
        }
    }

    private func reloadAgentRuns() async {
        agentRuns = (try? await container.agentOrchestrator.listRuns()) ?? []
        resumableRunsCount = ((try? await container.backgroundManager.resumableAgentRuns()) ?? []).count
    }

    private func resumeInterruptedAgentsInBackground() async {
        let resumable = (try? await container.backgroundManager.resumableAgentRuns()) ?? []
        for run in resumable.prefix(1) {
            _ = try? await container.agentOrchestrator.resumeRun(id: run.id, onStateChange: { _ in })
        }
    }

    // MARK: - MCP & Custom REST Persistence

    public func saveMCPServers(_ list: [MCPServerConfig]) async {
        mcpServers = list
        if let data = try? JSONEncoder().encode(list), let str = String(data: data, encoding: .utf8) {
            try? await container.database.setKV(key: "mcp_servers_json", value: str)
        }
    }

    public func saveCustomRESTTools(_ list: [CustomRESTToolConfig]) async {
        customRESTTools = list
        if let data = try? JSONEncoder().encode(list), let str = String(data: data, encoding: .utf8) {
            try? await container.database.setKV(key: "custom_rest_tools_json", value: str)
        }
        for cfg in list where cfg.isEnabled {
            await container.toolRuntime.register(CustomRESTEndpointTool(config: cfg), defaultPermission: cfg.isWriteAction ? .ask : .allow, enabled: true)
        }
        registeredTools = await container.toolRuntime.listRegisteredTools()
    }

    // MARK: - Wipe All Data

    public func wipeAllData() async {
        stopGeneration()
        do {
            try await container.wipeAllUserData()
            selectedConversationID = nil
            messages = []
            pendingAttachments = []
            mcpServers = []
            customRESTTools = []
            await refreshAllState()
            await createNewConversation()
            FostaHaptics.notification(.success)
        } catch {
            lastErrorMessage = "Lỗi xóa dữ liệu: \(error.localizedDescription)"
        }
    }
}
