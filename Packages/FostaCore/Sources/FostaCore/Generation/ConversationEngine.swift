import Foundation

public struct StreamingProgressSnapshot: Sendable {
    public var conversationID: UUID
    public var assistantMessageID: UUID
    public var content: String
    public var reasoningContent: String
    public var activeToolName: String?
    public var usage: TokenUsage?
    public var isCompleted: Bool

    public init(
        conversationID: UUID,
        assistantMessageID: UUID,
        content: String,
        reasoningContent: String,
        activeToolName: String? = nil,
        usage: TokenUsage? = nil,
        isCompleted: Bool = false
    ) {
        self.conversationID = conversationID
        self.assistantMessageID = assistantMessageID
        self.content = content
        self.reasoningContent = reasoningContent
        self.activeToolName = activeToolName
        self.usage = usage
        self.isCompleted = isCompleted
    }
}

/// Coordinates end-to-end conversations: persistence, branching, edit & resend, regenerate,
/// real-time SSE streaming, multi-step Tool Calling loops, Memory retrieval, File Intelligence, and Context Compression.
public actor ConversationEngine {
    private let database: SQLiteDatabase
    private let gateway: APIGateway
    private let providerManager: ProviderManager
    private let memoryEngine: MemoryEngine
    private let fileEngine: FileIntelligenceEngine
    private let toolRuntime: ToolRuntime
    private let skillsManager: SkillsManager

    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private let maxToolRoundsPerTurn = 6

    public init(
        database: SQLiteDatabase,
        gateway: APIGateway,
        providerManager: ProviderManager,
        memoryEngine: MemoryEngine,
        fileEngine: FileIntelligenceEngine,
        toolRuntime: ToolRuntime,
        skillsManager: SkillsManager
    ) {
        self.database = database
        self.gateway = gateway
        self.providerManager = providerManager
        self.memoryEngine = memoryEngine
        self.fileEngine = fileEngine
        self.toolRuntime = toolRuntime
        self.skillsManager = skillsManager
    }

    // MARK: - Conversation Management

    public func listConversations() async throws -> [Conversation] {
        try await database.loadConversations()
    }

    public func searchConversations(query: String) async throws -> [Conversation] {
        try await database.searchConversations(query: query)
    }

    public func createConversation(
        title: String = "Cuộc trò chuyện mới",
        providerID: UUID? = nil,
        modelID: String? = nil,
        projectID: UUID? = nil
    ) async throws -> Conversation {
        let selection = await providerManager.currentSelection()
        let conv = Conversation(
            title: title,
            providerID: providerID ?? selection?.provider.id,
            modelID: modelID ?? selection?.model.id,
            projectID: projectID
        )
        try await database.saveConversation(conv)
        return conv
    }

    public func renameConversation(id: UUID, newTitle: String) async throws {
        guard var conv = try await database.loadConversation(id: id) else { return }
        conv.title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        conv.updatedAt = Date()
        try await database.saveConversation(conv)
    }

    public func setPinned(_ pinned: Bool, conversationID: UUID) async throws {
        guard var conv = try await database.loadConversation(id: conversationID) else { return }
        conv.isPinned = pinned
        conv.updatedAt = Date()
        try await database.saveConversation(conv)
    }

    public func updateConversationModel(conversationID: UUID, providerID: UUID, modelID: String) async throws {
        guard var conv = try await database.loadConversation(id: conversationID) else { return }
        conv.providerID = providerID
        conv.modelID = modelID
        conv.updatedAt = Date()
        try await database.saveConversation(conv)
    }

    public func deleteConversation(id: UUID) async throws {
        cancelGeneration(for: id)
        try await database.deleteConversation(id: id)
    }

    public func messages(for conversationID: UUID) async throws -> [ChatMessage] {
        try await database.loadMessages(forConversationID: conversationID)
    }

    /// Creates a new independent branch conversation containing all messages up to and including `atMessageID`.
    public func branchConversation(from sourceConversationID: UUID, atMessageID: UUID) async throws -> Conversation {
        guard let source = try await database.loadConversation(id: sourceConversationID) else {
            throw FostaAPIError.invalidConfiguration(message: "Không tìm thấy cuộc trò chuyện gốc để tạo nhánh.")
        }
        let history = try await database.loadMessages(forConversationID: sourceConversationID)
        guard let cutIndex = history.firstIndex(where: { $0.id == atMessageID }) else {
            throw FostaAPIError.invalidConfiguration(message: "Không tìm thấy tin nhắn mốc để tách nhánh.")
        }

        let branched = Conversation(
            title: "\(source.title) (Nhánh)",
            isPinned: false,
            providerID: source.providerID,
            modelID: source.modelID,
            systemPromptOverride: source.systemPromptOverride,
            projectID: source.projectID,
            branchedFromConversationID: source.id,
            branchedFromMessageID: atMessageID
        )
        try await database.saveConversation(branched)

        let slice = history[...cutIndex]
        var previousNewID: UUID?
        for oldMsg in slice {
            var cloned = oldMsg
            cloned.id = UUID()
            cloned.conversationID = branched.id
            cloned.parentMessageID = previousNewID
            try await database.saveMessage(cloned)
            previousNewID = cloned.id
        }
        return branched
    }

    // MARK: - Stop / Cancel

    public func cancelGeneration(for conversationID: UUID) {
        activeTasks[conversationID]?.cancel()
        activeTasks.removeValue(forKey: conversationID)
    }

    // MARK: - Send, Edit & Resend, Regenerate

    public func sendMessage(
        conversationID: UUID,
        userText: String,
        attachments: [AttachmentReference] = [],
        parameters: GenerationParameters,
        onProgress: @escaping @Sendable (StreamingProgressSnapshot) async -> Void,
        onToolConfirm: ToolConfirmationHandler? = nil
    ) async throws -> ChatMessage {
        guard var conv = try await database.loadConversation(id: conversationID) else {
            throw FostaAPIError.invalidConfiguration(message: "Cuộc trò chuyện không tồn tại.")
        }

        let existing = try await database.loadMessages(forConversationID: conversationID)
        let userMessage = ChatMessage(
            conversationID: conversationID,
            parentMessageID: existing.last?.id,
            role: .user,
            content: userText,
            attachments: attachments
        )
        try await database.saveMessage(userMessage)

        if existing.isEmpty && conv.title == "Cuộc trò chuyện mới" {
            let cleanTitle = userText
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTitle.isEmpty {
                conv.title = String(cleanTitle.prefix(48))
            }
        }
        conv.updatedAt = Date()
        try await database.saveConversation(conv)

        if parameters.enableMemory {
            try? await memoryEngine.extractHeuristicPreferences(from: userText, conversationID: conversationID)
        }

        return try await generateAssistantResponse(
            for: conv,
            latestUserQuery: userText,
            parameters: parameters,
            onProgress: onProgress,
            onToolConfirm: onToolConfirm
        )
    }

    public func editAndResend(
        conversationID: UUID,
        messageID: UUID,
        newContent: String,
        parameters: GenerationParameters,
        onProgress: @escaping @Sendable (StreamingProgressSnapshot) async -> Void,
        onToolConfirm: ToolConfirmationHandler? = nil
    ) async throws -> ChatMessage {
        guard let conv = try await database.loadConversation(id: conversationID) else {
            throw FostaAPIError.invalidConfiguration(message: "Cuộc trò chuyện không tồn tại.")
        }
        let history = try await database.loadMessages(forConversationID: conversationID)
        guard var target = history.first(where: { $0.id == messageID && $0.role == .user }) else {
            throw FostaAPIError.invalidConfiguration(message: "Chỉ có thể chỉnh sửa tin nhắn của người dùng.")
        }

        // Remove downstream turns after the edited user message
        try await database.deleteMessagesAfter(timestamp: target.createdAt, inConversationID: conversationID)
        target.content = newContent
        target.updatedAt = Date()
        try await database.saveMessage(target)

        return try await generateAssistantResponse(
            for: conv,
            latestUserQuery: newContent,
            parameters: parameters,
            onProgress: onProgress,
            onToolConfirm: onToolConfirm
        )
    }

    public func regenerateResponse(
        conversationID: UUID,
        targetAssistantMessageID: UUID? = nil,
        parameters: GenerationParameters,
        onProgress: @escaping @Sendable (StreamingProgressSnapshot) async -> Void,
        onToolConfirm: ToolConfirmationHandler? = nil
    ) async throws -> ChatMessage {
        guard let conv = try await database.loadConversation(id: conversationID) else {
            throw FostaAPIError.invalidConfiguration(message: "Cuộc trò chuyện không tồn tại.")
        }
        let history = try await database.loadMessages(forConversationID: conversationID)
        let target: ChatMessage?
        if let specificID = targetAssistantMessageID {
            target = history.first(where: { $0.id == specificID })
        } else {
            target = history.last(where: { $0.role == .assistant })
        }

        if let target {
            try await database.deleteMessagesAfter(timestamp: target.createdAt, inConversationID: conversationID)
            try await database.deleteMessage(id: target.id)
        }

        let remaining = try await database.loadMessages(forConversationID: conversationID)
        let lastUserQuery = remaining.last(where: { $0.role == .user })?.content ?? ""

        return try await generateAssistantResponse(
            for: conv,
            latestUserQuery: lastUserQuery,
            parameters: parameters,
            onProgress: onProgress,
            onToolConfirm: onToolConfirm
        )
    }

    // MARK: - Core Streaming + Tool Loop

    private func generateAssistantResponse(
        for conversation: Conversation,
        latestUserQuery: String,
        parameters: GenerationParameters,
        onProgress: @escaping @Sendable (StreamingProgressSnapshot) async -> Void,
        onToolConfirm: ToolConfirmationHandler?
    ) async throws -> ChatMessage {
        let (provider, model) = try await resolveProviderAndModel(for: conversation)

        // Assemble system prompt: base + conversation override + active Skills + retrieved Memory + compressed summary
        var systemParts: [String] = []
        let baseSys = conversation.systemPromptOverride?.isEmpty == false ? conversation.systemPromptOverride! : parameters.systemPrompt
        if !baseSys.isEmpty {
            systemParts.append(baseSys)
        }
        let skillsAddendum = await skillsManager.composedSystemInstructions()
        if !skillsAddendum.isEmpty {
            systemParts.append(skillsAddendum)
        }
        if parameters.enableMemory {
            let memContext = try await memoryEngine.formatMemorySystemAddendum(
                for: latestUserQuery,
                conversationID: conversation.id,
                projectID: conversation.projectID
            )
            if !memContext.isEmpty {
                systemParts.append(memContext)
            }
        }

        var workingHistory = try await database.loadMessages(forConversationID: conversation.id)

        // Context compression if conversation approaches model context window
        let compressed = try await memoryEngine.compressConversationIfNeeded(
            conversationID: conversation.id,
            messages: workingHistory,
            contextWindowTokens: model.capabilities.contextWindow,
            gateway: gateway,
            provider: provider,
            model: model
        )
        if let summary = compressed.summary, !summary.isEmpty {
            systemParts.append("[Compressed Earlier Conversation Summary]\n\(summary)")
            workingHistory = compressed.retainedMessages
        }

        // Collect all referenced document IDs from recent user attachments (including OCR text extracted from images)
        var seenDocIDs = Set<UUID>()
        let attachedDocIDs = workingHistory
            .flatMap { $0.attachments }
            .map { $0.id }
            .filter { seenDocIDs.insert($0).inserted }
        if !attachedDocIDs.isEmpty {
            let fileContext = try await fileEngine.buildPromptContext(for: latestUserQuery, documentIDs: attachedDocIDs)
            if !fileContext.isEmpty {
                systemParts.append("[Attached Document Context]\n\(fileContext)")
            }
        }

        var effectiveParams = parameters
        effectiveParams.systemPrompt = systemParts.joined(separator: "\n\n")

        let activeTools = (parameters.enableTools && model.capabilities.supportsToolCalling)
            ? await toolRuntime.activeToolSpecs()
            : []

        var assistantMessage = ChatMessage(
            conversationID: conversation.id,
            parentMessageID: workingHistory.last?.id,
            role: .assistant,
            content: "",
            modelID: model.id,
            providerID: provider.id
        )
        try await database.saveMessage(assistantMessage)

        var inferenceMessages = try await buildInferenceInputs(from: workingHistory, supportsVision: model.capabilities.supportsVision)
        var accumulatedUsage = TokenUsage()

        for round in 0..<maxToolRoundsPerTurn {
            try Task.checkCancellation()

            let spec = InferenceRequestSpec(
                provider: provider,
                model: model,
                messages: inferenceMessages,
                parameters: effectiveParams,
                tools: activeTools
            )

            var roundText = ""
            var roundReasoning = ""
            var toolCallBuilders: [Int: (id: String, name: String, args: String)] = [:]
            var roundUsage: TokenUsage?

            let dedupKey = "conv-\(conversation.id.uuidString)-r\(round)"
            let stream = await gateway.stream(spec: spec, deduplicationKey: dedupKey)

            do {
                for try await event in stream {
                    switch event {
                    case .textDelta(let delta):
                        roundText += delta
                        assistantMessage.content = roundText
                        await onProgress(StreamingProgressSnapshot(
                            conversationID: conversation.id,
                            assistantMessageID: assistantMessage.id,
                            content: roundText,
                            reasoningContent: roundReasoning,
                            usage: roundUsage
                        ))
                    case .reasoningDelta(let delta):
                        roundReasoning += delta
                        assistantMessage.reasoningContent = roundReasoning
                        await onProgress(StreamingProgressSnapshot(
                            conversationID: conversation.id,
                            assistantMessageID: assistantMessage.id,
                            content: roundText,
                            reasoningContent: roundReasoning,
                            usage: roundUsage
                        ))
                    case .toolCallDelta(let idx, let id, let name, let argsDelta):
                        var entry = toolCallBuilders[idx] ?? (id: id ?? "call_\(idx)_\(UUID().uuidString.prefix(6))", name: "", args: "")
                        if let id, !id.isEmpty { entry.id = id }
                        if let name, !name.isEmpty { entry.name += name }
                        entry.args += argsDelta
                        toolCallBuilders[idx] = entry
                    case .usage(let u):
                        roundUsage = u
                    case .finishReason, .completed:
                        break
                    }
                }
            } catch let apiError as FostaAPIError {
                if case .streamingInterrupted(let partial, let reason) = apiError {
                    assistantMessage.content = roundText.isEmpty ? partial : roundText
                    assistantMessage.reasoningContent = roundReasoning.isEmpty ? nil : roundReasoning
                    assistantMessage.isInterrupted = true
                    assistantMessage.errorSummary = reason
                    assistantMessage.updatedAt = Date()
                    try await database.saveMessage(assistantMessage)
                    throw apiError
                } else if apiError == .cancelled {
                    assistantMessage.content = roundText
                    assistantMessage.reasoningContent = roundReasoning.isEmpty ? nil : roundReasoning
                    assistantMessage.isInterrupted = true
                    assistantMessage.updatedAt = Date()
                    try await database.saveMessage(assistantMessage)
                    return assistantMessage
                } else {
                    assistantMessage.errorSummary = apiError.localizedDescription
                    assistantMessage.updatedAt = Date()
                    try await database.saveMessage(assistantMessage)
                    throw apiError
                }
            }

            if let u = roundUsage {
                accumulatedUsage.promptTokens += u.promptTokens
                accumulatedUsage.completionTokens += u.completionTokens
                accumulatedUsage.reasoningTokens += u.reasoningTokens
                accumulatedUsage.cachedTokens += u.cachedTokens
                accumulatedUsage.totalTokens += u.totalTokens
                if let cost = u.estimatedCostUSD {
                    accumulatedUsage.estimatedCostUSD = (accumulatedUsage.estimatedCostUSD ?? 0) + cost
                }
            }

            let resolvedToolCalls = toolCallBuilders
                .sorted { $0.key < $1.key }
                .map { ToolCallRecord(id: $0.value.id, name: $0.value.name, argumentsJSON: $0.value.args) }
                .filter { !$0.name.isEmpty }

            if resolvedToolCalls.isEmpty {
                // Final assistant turn completed
                assistantMessage.content = roundText
                assistantMessage.reasoningContent = roundReasoning.isEmpty ? nil : roundReasoning
                assistantMessage.usage = accumulatedUsage.totalTokens > 0 ? accumulatedUsage : nil
                if !assistantMessage.toolCalls.isEmpty {
                    assistantMessage.createdAt = Date()
                }
                assistantMessage.updatedAt = Date()
                try await database.saveMessage(assistantMessage)

                var updatedConv = conversation
                updatedConv.updatedAt = Date()
                try await database.saveConversation(updatedConv)

                await onProgress(StreamingProgressSnapshot(
                    conversationID: conversation.id,
                    assistantMessageID: assistantMessage.id,
                    content: assistantMessage.content,
                    reasoningContent: assistantMessage.reasoningContent ?? "",
                    usage: assistantMessage.usage,
                    isCompleted: true
                ))
                return assistantMessage
            }

            // Execute requested tools and append tool results for the next inference round
            assistantMessage.toolCalls.append(contentsOf: resolvedToolCalls)
            inferenceMessages.append(InferenceMessageInput(
                role: .assistant,
                content: roundText,
                toolCalls: resolvedToolCalls
            ))

            for call in resolvedToolCalls {
                await onProgress(StreamingProgressSnapshot(
                    conversationID: conversation.id,
                    assistantMessageID: assistantMessage.id,
                    content: roundText,
                    reasoningContent: roundReasoning,
                    activeToolName: call.name,
                    usage: roundUsage
                ))

                let toolResult = await toolRuntime.executeToolCall(call, confirmationHandler: onToolConfirm)

                let toolMsg = ChatMessage(
                    conversationID: conversation.id,
                    parentMessageID: assistantMessage.id,
                    role: .tool,
                    content: toolResult.output,
                    toolCallID: call.id,
                    toolName: call.name
                )
                try await database.saveMessage(toolMsg)

                inferenceMessages.append(InferenceMessageInput(
                    role: .tool,
                    content: toolResult.output,
                    toolCallID: call.id,
                    toolName: call.name
                ))
            }
        }

        // If tool round limit reached, persist cleanly
        assistantMessage.usage = accumulatedUsage.totalTokens > 0 ? accumulatedUsage : nil
        assistantMessage.updatedAt = Date()
        try await database.saveMessage(assistantMessage)
        return assistantMessage
    }

    private func resolveProviderAndModel(for conversation: Conversation) async throws -> (APIProviderConfig, AIModelDescriptor) {
        if let pid = conversation.providerID, let provider = await providerManager.provider(id: pid) {
            let models = await providerManager.models(forProviderID: pid)
            if let mid = conversation.modelID, let model = models.first(where: { $0.id == mid }) {
                return (provider, model)
            }
            if let mid = conversation.modelID, !mid.isEmpty {
                return (provider, AIModelDescriptor(id: mid, providerID: pid, isManual: true, capabilities: ModelCapabilities.inferred(for: mid, protocolType: provider.protocolType)))
            }
            if let first = models.first {
                return (provider, first)
            }
        }

        if let selection = await providerManager.currentSelection() {
            return selection
        }

        throw FostaAPIError.invalidConfiguration(message: "Chưa chọn nhà cung cấp hoặc model AI. Hãy cấu hình Fosta API Key và thêm hoặc tải danh sách model trong Cài đặt.")
    }

    private func buildInferenceInputs(from messages: [ChatMessage], supportsVision: Bool) async throws -> [InferenceMessageInput] {
        var inputs: [InferenceMessageInput] = []
        for msg in messages {
            var images: [ImageInputPayload] = []
            if supportsVision && msg.role == .user {
                for attachment in msg.attachments where attachment.isImage {
                    if let payload = try? await fileEngine.loadImageBase64(for: attachment) {
                        images.append(payload)
                    }
                }
            }
            inputs.append(InferenceMessageInput(
                role: msg.role,
                content: msg.content,
                images: images,
                toolCalls: msg.toolCalls,
                toolCallID: msg.toolCallID,
                toolName: msg.toolName
            ))
        }
        return inputs
    }
}
