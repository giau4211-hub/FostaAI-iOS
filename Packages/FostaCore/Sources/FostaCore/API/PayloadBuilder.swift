import Foundation

public struct ToolDefinitionSpec: Codable, Hashable, Sendable {
    public var name: String
    public var description: String
    public var parametersSchema: JSONValue

    public init(name: String, description: String, parametersSchema: JSONValue) {
        self.name = name
        self.description = description
        self.parametersSchema = parametersSchema
    }
}

public struct ImageInputPayload: Hashable, Sendable {
    public var mimeType: String
    public var base64Data: String

    public init(mimeType: String, base64Data: String) {
        self.mimeType = mimeType
        self.base64Data = base64Data
    }
}

public struct InferenceMessageInput: Hashable, Sendable {
    public var role: MessageRole
    public var content: String
    public var images: [ImageInputPayload]
    public var toolCalls: [ToolCallRecord]
    public var toolCallID: String?
    public var toolName: String?

    public init(
        role: MessageRole,
        content: String,
        images: [ImageInputPayload] = [],
        toolCalls: [ToolCallRecord] = [],
        toolCallID: String? = nil,
        toolName: String? = nil
    ) {
        self.role = role
        self.content = content
        self.images = images
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.toolName = toolName
    }
}

public struct InferenceRequestSpec: Sendable {
    public var provider: APIProviderConfig
    public var model: AIModelDescriptor
    public var messages: [InferenceMessageInput]
    public var parameters: GenerationParameters
    public var tools: [ToolDefinitionSpec]

    public init(
        provider: APIProviderConfig,
        model: AIModelDescriptor,
        messages: [InferenceMessageInput],
        parameters: GenerationParameters,
        tools: [ToolDefinitionSpec] = []
    ) {
        self.provider = provider
        self.model = model
        self.messages = messages
        self.parameters = parameters
        self.tools = tools
    }
}

/// Builds protocol-compliant JSON request bodies while strictly honoring `ModelCapabilities`
/// so unsupported parameters are never sent to providers.
public enum APIPayloadBuilder {

    public static func buildRequestBody(for spec: InferenceRequestSpec) throws -> Data {
        switch spec.provider.protocolType {
        case .openAIChatCompletions:
            return try buildOpenAIChatCompletionsBody(spec)
        case .openAIResponses:
            return try buildOpenAIResponsesBody(spec)
        case .anthropicMessages:
            return try buildAnthropicMessagesBody(spec)
        }
    }

    // MARK: - OpenAI Chat Completions

    private static func buildOpenAIChatCompletionsBody(_ spec: InferenceRequestSpec) throws -> Data {
        let caps = spec.model.capabilities
        var payload: [String: Any] = [
            "model": spec.model.id
        ]

        if spec.parameters.stream && caps.supportsStreaming {
            payload["stream"] = true
            payload["stream_options"] = ["include_usage": true]
        } else {
            payload["stream"] = false
        }

        var formattedMessages: [[String: Any]] = []
        if caps.supportsSystemPrompt && !spec.parameters.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            formattedMessages.append([
                "role": "system",
                "content": spec.parameters.systemPrompt
            ])
        }

        for msg in spec.messages {
            switch msg.role {
            case .system:
                if caps.supportsSystemPrompt {
                    formattedMessages.append(["role": "system", "content": msg.content])
                }
            case .user:
                if caps.supportsVision && !msg.images.isEmpty {
                    var parts: [[String: Any]] = []
                    if !msg.content.isEmpty {
                        parts.append(["type": "text", "text": msg.content])
                    }
                    for img in msg.images {
                        parts.append([
                            "type": "image_url",
                            "image_url": ["url": "data:\(img.mimeType);base64,\(img.base64Data)"]
                        ])
                    }
                    formattedMessages.append(["role": "user", "content": parts])
                } else {
                    formattedMessages.append(["role": "user", "content": msg.content])
                }
            case .assistant:
                var dict: [String: Any] = ["role": "assistant"]
                if !msg.content.isEmpty || msg.toolCalls.isEmpty {
                    dict["content"] = msg.content
                }
                if !msg.toolCalls.isEmpty && caps.supportsToolCalling {
                    dict["tool_calls"] = msg.toolCalls.map { tc in
                        [
                            "id": tc.id,
                            "type": "function",
                            "function": [
                                "name": tc.name,
                                "arguments": tc.argumentsJSON
                            ]
                        ] as [String: Any]
                    }
                }
                formattedMessages.append(dict)
            case .tool:
                if caps.supportsToolCalling {
                    var dict: [String: Any] = [
                        "role": "tool",
                        "content": msg.content
                    ]
                    if let callID = msg.toolCallID {
                        dict["tool_call_id"] = callID
                    }
                    if let name = msg.toolName {
                        dict["name"] = name
                    }
                    formattedMessages.append(dict)
                }
            }
        }
        payload["messages"] = formattedMessages

        if let temp = spec.parameters.temperature, caps.supportsTemperature {
            payload["temperature"] = temp
        }
        if let topP = spec.parameters.topP, caps.supportsTopP {
            payload["top_p"] = topP
        }
        if let maxTokens = spec.parameters.maxTokens, maxTokens > 0 {
            if caps.supportsReasoningEffort {
                payload["max_completion_tokens"] = maxTokens
            } else {
                payload["max_tokens"] = maxTokens
            }
        }
        if let effort = spec.parameters.reasoningEffort, caps.supportsReasoningEffort {
            payload["reasoning_effort"] = effort.rawValue
        }
        if spec.parameters.enableTools && caps.supportsToolCalling && !spec.tools.isEmpty {
            payload["tools"] = try spec.tools.map { tool -> [String: Any] in
                [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": try jsonValueToFoundation(tool.parametersSchema)
                    ]
                ]
            }
        }
        if let structured = spec.parameters.structuredOutput, caps.supportsStructuredOutput {
            var schemaPayload: [String: Any] = [
                "name": structured.name,
                "strict": structured.strict,
                "schema": try jsonValueToFoundation(structured.schema)
            ]
            if let desc = structured.description {
                schemaPayload["description"] = desc
            }
            payload["response_format"] = [
                "type": "json_schema",
                "json_schema": schemaPayload
            ]
        }

        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    // MARK: - OpenAI Responses API

    private static func buildOpenAIResponsesBody(_ spec: InferenceRequestSpec) throws -> Data {
        let caps = spec.model.capabilities
        var payload: [String: Any] = [
            "model": spec.model.id,
            "stream": spec.parameters.stream && caps.supportsStreaming
        ]

        if caps.supportsSystemPrompt && !spec.parameters.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["instructions"] = spec.parameters.systemPrompt
        }

        var inputItems: [[String: Any]] = []
        for msg in spec.messages {
            switch msg.role {
            case .system:
                if caps.supportsSystemPrompt {
                    inputItems.append([
                        "role": "developer",
                        "content": [["type": "input_text", "text": msg.content]]
                    ])
                }
            case .user:
                var contentParts: [[String: Any]] = []
                if !msg.content.isEmpty {
                    contentParts.append(["type": "input_text", "text": msg.content])
                }
                if caps.supportsVision {
                    for img in msg.images {
                        contentParts.append([
                            "type": "input_image",
                            "image_url": "data:\(img.mimeType);base64,\(img.base64Data)"
                        ])
                    }
                }
                inputItems.append(["role": "user", "content": contentParts])
            case .assistant:
                if !msg.content.isEmpty {
                    inputItems.append([
                        "role": "assistant",
                        "content": [["type": "output_text", "text": msg.content]]
                    ])
                }
                if caps.supportsToolCalling {
                    for tc in msg.toolCalls {
                        inputItems.append([
                            "type": "function_call",
                            "call_id": tc.id,
                            "name": tc.name,
                            "arguments": tc.argumentsJSON
                        ])
                    }
                }
            case .tool:
                if caps.supportsToolCalling, let callID = msg.toolCallID {
                    inputItems.append([
                        "type": "function_call_output",
                        "call_id": callID,
                        "output": msg.content
                    ])
                }
            }
        }
        payload["input"] = inputItems

        if let temp = spec.parameters.temperature, caps.supportsTemperature {
            payload["temperature"] = temp
        }
        if let topP = spec.parameters.topP, caps.supportsTopP {
            payload["top_p"] = topP
        }
        if let maxTokens = spec.parameters.maxTokens, maxTokens > 0 {
            payload["max_output_tokens"] = maxTokens
        }
        if let effort = spec.parameters.reasoningEffort, caps.supportsReasoningEffort {
            payload["reasoning"] = ["effort": effort.rawValue]
        }
        if spec.parameters.enableTools && caps.supportsToolCalling && !spec.tools.isEmpty {
            payload["tools"] = try spec.tools.map { tool -> [String: Any] in
                [
                    "type": "function",
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": try jsonValueToFoundation(tool.parametersSchema)
                ]
            }
        }
        if let structured = spec.parameters.structuredOutput, caps.supportsStructuredOutput {
            payload["text"] = [
                "format": [
                    "type": "json_schema",
                    "name": structured.name,
                    "strict": structured.strict,
                    "schema": try jsonValueToFoundation(structured.schema)
                ]
            ]
        }

        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    // MARK: - Anthropic Messages API

    private static func buildAnthropicMessagesBody(_ spec: InferenceRequestSpec) throws -> Data {
        let caps = spec.model.capabilities
        let effectiveMaxTokens = spec.parameters.maxTokens ?? caps.maxOutputTokens ?? 4096

        var payload: [String: Any] = [
            "model": spec.model.id,
            "max_tokens": effectiveMaxTokens,
            "stream": spec.parameters.stream && caps.supportsStreaming
        ]

        var systemParts: [String] = []
        if caps.supportsSystemPrompt && !spec.parameters.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            systemParts.append(spec.parameters.systemPrompt)
        }

        var anthropicMessages: [[String: Any]] = []
        for msg in spec.messages {
            switch msg.role {
            case .system:
                if caps.supportsSystemPrompt {
                    systemParts.append(msg.content)
                }
            case .user:
                var blocks: [[String: Any]] = []
                if caps.supportsVision {
                    for img in msg.images {
                        blocks.append([
                            "type": "image",
                            "source": [
                                "type": "base64",
                                "media_type": img.mimeType,
                                "data": img.base64Data
                            ]
                        ])
                    }
                }
                if !msg.content.isEmpty {
                    blocks.append(["type": "text", "text": msg.content])
                }
                anthropicMessages.append(["role": "user", "content": blocks])
            case .assistant:
                var blocks: [[String: Any]] = []
                if !msg.content.isEmpty {
                    blocks.append(["type": "text", "text": msg.content])
                }
                if caps.supportsToolCalling {
                    for tc in msg.toolCalls {
                        let parsedInput: Any
                        if let data = tc.argumentsJSON.data(using: .utf8),
                           let obj = try? JSONSerialization.jsonObject(with: data) {
                            parsedInput = obj
                        } else {
                            parsedInput = [String: Any]()
                        }
                        blocks.append([
                            "type": "tool_use",
                            "id": tc.id,
                            "name": tc.name,
                            "input": parsedInput
                        ])
                    }
                }
                anthropicMessages.append(["role": "assistant", "content": blocks])
            case .tool:
                if caps.supportsToolCalling, let callID = msg.toolCallID {
                    anthropicMessages.append([
                        "role": "user",
                        "content": [[
                            "type": "tool_result",
                            "tool_use_id": callID,
                            "content": msg.content
                        ]]
                    ])
                }
            }
        }

        if !systemParts.isEmpty {
            payload["system"] = systemParts.joined(separator: "\n\n")
        }
        payload["messages"] = anthropicMessages

        // Anthropic extended thinking disallows custom temperature
        let usingThinking = spec.parameters.reasoningEffort != nil && caps.supportsReasoningEffort
        if let effort = spec.parameters.reasoningEffort, caps.supportsReasoningEffort {
            let budget = min(effort.anthropicThinkingBudget, max(1024, effectiveMaxTokens - 256))
            if effectiveMaxTokens <= budget {
                payload["max_tokens"] = budget + 1024
            }
            payload["thinking"] = [
                "type": "enabled",
                "budget_tokens": budget
            ]
        } else {
            if let temp = spec.parameters.temperature, caps.supportsTemperature {
                payload["temperature"] = temp
            }
            if let topP = spec.parameters.topP, caps.supportsTopP {
                payload["top_p"] = topP
            }
        }
        _ = usingThinking

        if spec.parameters.enableTools && caps.supportsToolCalling && !spec.tools.isEmpty {
            payload["tools"] = try spec.tools.map { tool -> [String: Any] in
                [
                    "name": tool.name,
                    "description": tool.description,
                    "input_schema": try jsonValueToFoundation(tool.parametersSchema)
                ]
            }
        }

        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    private static func jsonValueToFoundation(_ value: JSONValue) throws -> Any {
        let data = try JSONEncoder().encode(value)
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }
}
