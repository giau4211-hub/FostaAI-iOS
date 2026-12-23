import Foundation

// MARK: - Provider & Protocol Types

public enum APIProtocolType: String, Codable, CaseIterable, Sendable, Identifiable {
    case openAIChatCompletions = "openai_chat_completions"
    case openAIResponses = "openai_responses"
    case anthropicMessages = "anthropic_messages"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAIChatCompletions: return "OpenAI Chat Completions"
        case .openAIResponses: return "OpenAI Responses API"
        case .anthropicMessages: return "Anthropic Messages API"
        }
    }

    public var defaultEndpointSuffix: String {
        switch self {
        case .openAIChatCompletions: return "chat/completions"
        case .openAIResponses: return "responses"
        case .anthropicMessages: return "messages"
        }
    }
}

public enum ReasoningEffort: String, Codable, CaseIterable, Sendable, Identifiable {
    case minimal = "minimal"
    case low = "low"
    case medium = "medium"
    case high = "high"
    case extraHigh = "xhigh"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .minimal: return "Minimal"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .extraHigh: return "Extra High"
        }
    }

    /// Maps ReasoningEffort to Anthropic extended thinking token budget.
    public var anthropicThinkingBudget: Int {
        switch self {
        case .minimal: return 1024
        case .low: return 4096
        case .medium: return 8192
        case .high: return 16384
        case .extraHigh: return 32768
        }
    }
}

public struct ModelCapabilities: Codable, Hashable, Sendable {
    public var supportsStreaming: Bool
    public var supportsVision: Bool
    public var supportsToolCalling: Bool
    public var supportsReasoningEffort: Bool
    public var supportsStructuredOutput: Bool
    public var supportsTemperature: Bool
    public var supportsTopP: Bool
    public var supportsSystemPrompt: Bool
    public var contextWindow: Int
    public var maxOutputTokens: Int?
    public var inputCostPerMillionUSD: Double?
    public var outputCostPerMillionUSD: Double?

    public init(
        supportsStreaming: Bool = true,
        supportsVision: Bool = true,
        supportsToolCalling: Bool = true,
        supportsReasoningEffort: Bool = false,
        supportsStructuredOutput: Bool = true,
        supportsTemperature: Bool = true,
        supportsTopP: Bool = true,
        supportsSystemPrompt: Bool = true,
        contextWindow: Int = 128_000,
        maxOutputTokens: Int? = nil,
        inputCostPerMillionUSD: Double? = nil,
        outputCostPerMillionUSD: Double? = nil
    ) {
        self.supportsStreaming = supportsStreaming
        self.supportsVision = supportsVision
        self.supportsToolCalling = supportsToolCalling
        self.supportsReasoningEffort = supportsReasoningEffort
        self.supportsStructuredOutput = supportsStructuredOutput
        self.supportsTemperature = supportsTemperature
        self.supportsTopP = supportsTopP
        self.supportsSystemPrompt = supportsSystemPrompt
        self.contextWindow = contextWindow
        self.maxOutputTokens = maxOutputTokens
        self.inputCostPerMillionUSD = inputCostPerMillionUSD
        self.outputCostPerMillionUSD = outputCostPerMillionUSD
    }

    /// Infers sensible conservative defaults from a model identifier while allowing user override.
    public static func inferred(for modelId: String, protocolType: APIProtocolType) -> ModelCapabilities {
        let lower = modelId.lowercased()
        let isReasoningModel = lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4") ||
            lower.contains("gpt-5") || lower.contains("deepseek-r1") || lower.contains("thinking") ||
            lower.contains("reasoner") || lower.contains("claude-3-7") || lower.contains("claude-sonnet-4") ||
            lower.contains("claude-opus-4")
        let disallowsSamplingParams = lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4")
        let supportsVision = !lower.contains("deepseek-r1") && !lower.contains("coder") && !lower.contains("text-embedding")
        let contextWindow: Int
        if lower.contains("gemini") {
            contextWindow = 1_000_000
        } else if lower.contains("claude") {
            contextWindow = 200_000
        } else if lower.contains("gpt-4o") || lower.contains("gpt-5") || lower.contains("o3") || lower.contains("o4") {
            contextWindow = 128_000
        } else {
            contextWindow = 128_000
        }

        return ModelCapabilities(
            supportsStreaming: true,
            supportsVision: supportsVision,
            supportsToolCalling: !lower.contains("deepseek-r1"),
            supportsReasoningEffort: isReasoningModel,
            supportsStructuredOutput: protocolType != .anthropicMessages,
            supportsTemperature: !disallowsSamplingParams,
            supportsTopP: !disallowsSamplingParams,
            supportsSystemPrompt: true,
            contextWindow: contextWindow,
            maxOutputTokens: nil,
            inputCostPerMillionUSD: nil,
            outputCostPerMillionUSD: nil
        )
    }
}

public struct AIModelDescriptor: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var providerID: UUID
    public var displayName: String
    public var isManual: Bool
    public var capabilities: ModelCapabilities
    public var lastVerifiedAt: Date?

    public init(
        id: String,
        providerID: UUID,
        displayName: String? = nil,
        isManual: Bool = false,
        capabilities: ModelCapabilities = ModelCapabilities(),
        lastVerifiedAt: Date? = nil
    ) {
        self.id = id
        self.providerID = providerID
        self.displayName = displayName ?? id
        self.isManual = isManual
        self.capabilities = capabilities
        self.lastVerifiedAt = lastVerifiedAt
    }
}

public struct APIProviderConfig: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var baseURL: String
    public var protocolType: APIProtocolType
    public var customHeaders: [String: String]
    public var isDefault: Bool
    public var isFostaPrimary: Bool
    public var anthropicVersion: String
    public var timeoutSeconds: TimeInterval
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        protocolType: APIProtocolType = .openAIChatCompletions,
        customHeaders: [String: String] = [:],
        isDefault: Bool = false,
        isFostaPrimary: Bool = false,
        anthropicVersion: String = "2023-06-01",
        timeoutSeconds: TimeInterval = 120,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.protocolType = protocolType
        self.customHeaders = customHeaders
        self.isDefault = isDefault
        self.isFostaPrimary = isFostaPrimary
        self.anthropicVersion = anthropicVersion
        self.timeoutSeconds = timeoutSeconds
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Creates the preconfigured Fosta API provider template.
    /// Users supply their own Base URL and API Key; nothing is hardcoded or locked to Fosta.
    public static func defaultFostaTemplate() -> APIProviderConfig {
        APIProviderConfig(
            name: "Fosta API",
            baseURL: "https://api.fosta.ai/v1",
            protocolType: .openAIChatCompletions,
            customHeaders: [:],
            isDefault: true,
            isFostaPrimary: true
        )
    }
}

// MARK: - Token Usage & Generation Settings

public struct TokenUsage: Codable, Hashable, Sendable {
    public var promptTokens: Int
    public var completionTokens: Int
    public var reasoningTokens: Int
    public var cachedTokens: Int
    public var totalTokens: Int
    public var estimatedCostUSD: Double?

    public init(
        promptTokens: Int = 0,
        completionTokens: Int = 0,
        reasoningTokens: Int = 0,
        cachedTokens: Int = 0,
        totalTokens: Int? = nil,
        estimatedCostUSD: Double? = nil
    ) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.reasoningTokens = reasoningTokens
        self.cachedTokens = cachedTokens
        self.totalTokens = totalTokens ?? (promptTokens + completionTokens)
        self.estimatedCostUSD = estimatedCostUSD
    }

    public func withCalculatedCost(using capabilities: ModelCapabilities) -> TokenUsage {
        guard let inRate = capabilities.inputCostPerMillionUSD,
              let outRate = capabilities.outputCostPerMillionUSD else {
            return self
        }
        var copy = self
        let inputCost = (Double(promptTokens) / 1_000_000.0) * inRate
        let outputCost = (Double(completionTokens) / 1_000_000.0) * outRate
        copy.estimatedCostUSD = inputCost + outputCost
        return copy
    }
}

public struct StructuredOutputSchema: Codable, Hashable, Sendable {
    public var name: String
    public var description: String?
    public var schema: JSONValue
    public var strict: Bool

    public init(name: String, description: String? = nil, schema: JSONValue, strict: Bool = true) {
        self.name = name
        self.description = description
        self.schema = schema
        self.strict = strict
    }
}

public struct GenerationParameters: Codable, Hashable, Sendable {
    public var systemPrompt: String
    public var temperature: Double?
    public var topP: Double?
    public var maxTokens: Int?
    public var reasoningEffort: ReasoningEffort?
    public var stream: Bool
    public var structuredOutput: StructuredOutputSchema?
    public var enableMemory: Bool
    public var enableTools: Bool

    public init(
        systemPrompt: String = "You are Fosta AI, a precise, helpful, and transparent AI assistant.",
        temperature: Double? = 0.7,
        topP: Double? = nil,
        maxTokens: Int? = nil,
        reasoningEffort: ReasoningEffort? = nil,
        stream: Bool = true,
        structuredOutput: StructuredOutputSchema? = nil,
        enableMemory: Bool = true,
        enableTools: Bool = true
    ) {
        self.systemPrompt = systemPrompt
        self.temperature = temperature
        self.topP = topP
        self.maxTokens = maxTokens
        self.reasoningEffort = reasoningEffort
        self.stream = stream
        self.structuredOutput = structuredOutput
        self.enableMemory = enableMemory
        self.enableTools = enableTools
    }
}

// MARK: - Conversation & Message Models

public enum MessageRole: String, Codable, Hashable, Sendable {
    case system
    case user
    case assistant
    case tool
}

public struct ToolCallRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var argumentsJSON: String

    public init(id: String, name: String, argumentsJSON: String) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

public struct AttachmentReference: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var filename: String
    public var mimeType: String
    public var fileSizeBytes: Int64
    public var localRelativePath: String
    public var extractedSummary: String?
    public var pageCount: Int?
    public var isImage: Bool
    public var extractionStatus: FileExtractionStatus

    public init(
        id: UUID = UUID(),
        filename: String,
        mimeType: String,
        fileSizeBytes: Int64,
        localRelativePath: String,
        extractedSummary: String? = nil,
        pageCount: Int? = nil,
        isImage: Bool = false,
        extractionStatus: FileExtractionStatus = .pending
    ) {
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
        self.fileSizeBytes = fileSizeBytes
        self.localRelativePath = localRelativePath
        self.extractedSummary = extractedSummary
        self.pageCount = pageCount
        self.isImage = isImage
        self.extractionStatus = extractionStatus
    }
}

public enum FileExtractionStatus: String, Codable, Hashable, Sendable {
    case pending
    case extracted
    case partialMetadataOnly
    case unsupported
    case failed
}

public struct ChatMessage: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var conversationID: UUID
    public var parentMessageID: UUID?
    public var role: MessageRole
    public var content: String
    public var reasoningContent: String?
    public var attachments: [AttachmentReference]
    public var toolCalls: [ToolCallRecord]
    public var toolCallID: String?
    public var toolName: String?
    public var modelID: String?
    public var providerID: UUID?
    public var usage: TokenUsage?
    public var isInterrupted: Bool
    public var errorSummary: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        conversationID: UUID,
        parentMessageID: UUID? = nil,
        role: MessageRole,
        content: String,
        reasoningContent: String? = nil,
        attachments: [AttachmentReference] = [],
        toolCalls: [ToolCallRecord] = [],
        toolCallID: String? = nil,
        toolName: String? = nil,
        modelID: String? = nil,
        providerID: UUID? = nil,
        usage: TokenUsage? = nil,
        isInterrupted: Bool = false,
        errorSummary: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.conversationID = conversationID
        self.parentMessageID = parentMessageID
        self.role = role
        self.content = content
        self.reasoningContent = reasoningContent
        self.attachments = attachments
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.modelID = modelID
        self.providerID = providerID
        self.usage = usage
        self.isInterrupted = isInterrupted
        self.errorSummary = errorSummary
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct Conversation: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var isPinned: Bool
    public var providerID: UUID?
    public var modelID: String?
    public var systemPromptOverride: String?
    public var projectID: UUID?
    public var branchedFromConversationID: UUID?
    public var branchedFromMessageID: UUID?
    public var summary: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String = "Cuộc trò chuyện mới",
        isPinned: Bool = false,
        providerID: UUID? = nil,
        modelID: String? = nil,
        systemPromptOverride: String? = nil,
        projectID: UUID? = nil,
        branchedFromConversationID: UUID? = nil,
        branchedFromMessageID: UUID? = nil,
        summary: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.isPinned = isPinned
        self.providerID = providerID
        self.modelID = modelID
        self.systemPromptOverride = systemPromptOverride
        self.projectID = projectID
        self.branchedFromConversationID = branchedFromConversationID
        self.branchedFromMessageID = branchedFromMessageID
        self.summary = summary
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
