import Foundation

// MARK: - Stream Events

public enum StreamEvent: Sendable, Equatable {
    case textDelta(String)
    case reasoningDelta(String)
    case toolCallDelta(index: Int, id: String?, name: String?, argumentsDelta: String)
    case usage(TokenUsage)
    case finishReason(String)
    case completed
}

public struct RawSSEEvent: Equatable, Sendable {
    public var event: String?
    public var data: String
    public var id: String?

    public init(event: String? = nil, data: String, id: String? = nil) {
        self.event = event
        self.data = data
        self.id = id
    }
}

/// Chunk-safe Server-Sent Events (SSE) parser supporting `\r\n` and `\n` delimiters,
/// multi-line `data:` blocks, UTF-8 boundary preservation across arbitrary TCP chunks, and comments.
public struct SSEParser: Sendable {
    private var byteBuffer = Data()
    private var currentEventName: String?
    private var currentDataLines: [String] = []
    private var currentID: String?

    public init() {}

    public mutating func feed(_ chunk: Data) -> [RawSSEEvent] {
        byteBuffer.append(chunk)
        var events: [RawSSEEvent] = []

        while let newlineIndex = byteBuffer.firstIndex(of: 0x0A) { // '\n'
            var lineData = byteBuffer[..<newlineIndex]
            if lineData.last == 0x0D { // '\r'
                lineData = lineData.dropLast()
            }
            let line = String(data: lineData, encoding: .utf8) ?? ""
            byteBuffer.removeSubrange(...newlineIndex)

            if let event = processLine(line) {
                events.append(event)
            }
        }
        return events
    }

    public mutating func finish() -> [RawSSEEvent] {
        var events: [RawSSEEvent] = []
        if !byteBuffer.isEmpty {
            let line = String(data: byteBuffer, encoding: .utf8) ?? ""
            byteBuffer.removeAll()
            if let event = processLine(line) {
                events.append(event)
            }
        }
        if let trailing = flushCurrentEvent() {
            events.append(trailing)
        }
        return events
    }

    private mutating func processLine(_ line: String) -> RawSSEEvent? {
        if line.isEmpty {
            return flushCurrentEvent()
        }
        if line.hasPrefix(":") {
            // SSE heartbeat / comment line
            return nil
        }

        let field: String
        let value: String
        if let colonIndex = line.firstIndex(of: ":") {
            field = String(line[..<colonIndex])
            var rest = line[line.index(after: colonIndex)...]
            if rest.first == " " {
                rest = rest.dropFirst()
            }
            value = String(rest)
        } else {
            field = line
            value = ""
        }

        switch field {
        case "event":
            currentEventName = value
        case "data":
            currentDataLines.append(value)
        case "id":
            currentID = value
        default:
            break
        }
        return nil
    }

    private mutating func flushCurrentEvent() -> RawSSEEvent? {
        guard !currentDataLines.isEmpty else {
            currentEventName = nil
            currentID = nil
            return nil
        }
        let payload = currentDataLines.joined(separator: "\n")
        let evt = RawSSEEvent(event: currentEventName, data: payload, id: currentID)
        currentEventName = nil
        currentDataLines.removeAll(keepingCapacity: true)
        currentID = nil
        return evt
    }
}

// MARK: - Protocol-Specific SSE Event Decoder

public struct ProtocolStreamDecoder: Sendable {
    private let protocolType: APIProtocolType
    private var anthropicBlockIndexToToolInfo: [Int: (id: String, name: String)] = [:]
    private var responsesItemIDToIndex: [String: Int] = [:]
    private var nextResponsesToolIndex: Int = 0
    private var anthropicInputTokens: Int = 0

    public init(protocolType: APIProtocolType) {
        self.protocolType = protocolType
    }

    public mutating func decode(_ raw: RawSSEEvent) throws -> [StreamEvent] {
        let trimmed = raw.data.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "[DONE]" {
            return [.completed]
        }
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return []
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        // Check for mid-stream provider error object
        if let errorObj = json["error"] as? [String: Any],
           let errMsg = errorObj["message"] as? String {
            throw FostaAPIError.streamingInterrupted(partialText: "", reason: errMsg)
        }

        switch protocolType {
        case .openAIChatCompletions:
            return decodeOpenAIChatCompletions(json)
        case .openAIResponses:
            return decodeOpenAIResponses(json, eventType: raw.event)
        case .anthropicMessages:
            return decodeAnthropicMessages(json, eventType: raw.event)
        }
    }

    private func decodeOpenAIChatCompletions(_ json: [String: Any]) -> [StreamEvent] {
        var output: [StreamEvent] = []

        if let usageObj = json["usage"] as? [String: Any] {
            let prompt = usageObj["prompt_tokens"] as? Int ?? 0
            let completion = usageObj["completion_tokens"] as? Int ?? 0
            let total = usageObj["total_tokens"] as? Int ?? (prompt + completion)
            let completionDetails = usageObj["completion_tokens_details"] as? [String: Any]
            let reasoning = completionDetails?["reasoning_tokens"] as? Int ?? 0
            let promptDetails = usageObj["prompt_tokens_details"] as? [String: Any]
            let cached = promptDetails?["cached_tokens"] as? Int ?? 0
            output.append(.usage(TokenUsage(
                promptTokens: prompt,
                completionTokens: completion,
                reasoningTokens: reasoning,
                cachedTokens: cached,
                totalTokens: total
            )))
        }

        guard let choices = json["choices"] as? [[String: Any]], let first = choices.first else {
            return output
        }

        if let delta = first["delta"] as? [String: Any] {
            if let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !reasoning.isEmpty {
                output.append(.reasoningDelta(reasoning))
            }
            if let content = delta["content"] as? String, !content.isEmpty {
                output.append(.textDelta(content))
            }
            if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                for tc in toolCalls {
                    let idx = tc["index"] as? Int ?? 0
                    let id = tc["id"] as? String
                    let fn = tc["function"] as? [String: Any]
                    let name = fn?["name"] as? String
                    let args = fn?["arguments"] as? String ?? ""
                    output.append(.toolCallDelta(index: idx, id: id, name: name, argumentsDelta: args))
                }
            }
        }

        if let finish = first["finish_reason"] as? String, !finish.isEmpty {
            output.append(.finishReason(finish))
        }

        return output
    }

    private mutating func decodeOpenAIResponses(_ json: [String: Any], eventType: String?) -> [StreamEvent] {
        let type = (json["type"] as? String) ?? eventType ?? ""
        var output: [StreamEvent] = []

        switch type {
        case "response.output_text.delta":
            if let delta = json["delta"] as? String, !delta.isEmpty {
                output.append(.textDelta(delta))
            }
        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
            if let delta = json["delta"] as? String, !delta.isEmpty {
                output.append(.reasoningDelta(delta))
            }
        case "response.output_item.added":
            if let item = json["item"] as? [String: Any],
               (item["type"] as? String) == "function_call" {
                let itemID = (item["id"] as? String) ?? (item["call_id"] as? String) ?? UUID().uuidString
                let callID = (item["call_id"] as? String) ?? itemID
                let name = item["name"] as? String
                let idx = nextResponsesToolIndex
                nextResponsesToolIndex += 1
                responsesItemIDToIndex[itemID] = idx
                output.append(.toolCallDelta(index: idx, id: callID, name: name, argumentsDelta: ""))
            }
        case "response.function_call_arguments.delta":
            let itemID = (json["item_id"] as? String) ?? ""
            let idx = responsesItemIDToIndex[itemID] ?? 0
            let delta = (json["delta"] as? String) ?? ""
            output.append(.toolCallDelta(index: idx, id: nil, name: nil, argumentsDelta: delta))
        case "response.completed":
            if let response = json["response"] as? [String: Any],
               let usageObj = response["usage"] as? [String: Any] {
                let input = usageObj["input_tokens"] as? Int ?? 0
                let out = usageObj["output_tokens"] as? Int ?? 0
                let total = usageObj["total_tokens"] as? Int ?? (input + out)
                let outDetails = usageObj["output_tokens_details"] as? [String: Any]
                let reasoning = outDetails?["reasoning_tokens"] as? Int ?? 0
                let inDetails = usageObj["input_tokens_details"] as? [String: Any]
                let cached = inDetails?["cached_tokens"] as? Int ?? 0
                output.append(.usage(TokenUsage(
                    promptTokens: input,
                    completionTokens: out,
                    reasoningTokens: reasoning,
                    cachedTokens: cached,
                    totalTokens: total
                )))
            }
            output.append(.completed)
        default:
            break
        }
        return output
    }

    private mutating func decodeAnthropicMessages(_ json: [String: Any], eventType: String?) -> [StreamEvent] {
        let type = (json["type"] as? String) ?? eventType ?? ""
        var output: [StreamEvent] = []

        switch type {
        case "message_start":
            if let msg = json["message"] as? [String: Any],
               let usage = msg["usage"] as? [String: Any] {
                anthropicInputTokens = usage["input_tokens"] as? Int ?? 0
            }
        case "content_block_start":
            let index = json["index"] as? Int ?? 0
            if let block = json["content_block"] as? [String: Any],
               (block["type"] as? String) == "tool_use" {
                let id = block["id"] as? String ?? UUID().uuidString
                let name = block["name"] as? String ?? ""
                anthropicBlockIndexToToolInfo[index] = (id, name)
                output.append(.toolCallDelta(index: index, id: id, name: name, argumentsDelta: ""))
            }
        case "content_block_delta":
            let index = json["index"] as? Int ?? 0
            if let delta = json["delta"] as? [String: Any] {
                let deltaType = delta["type"] as? String ?? ""
                switch deltaType {
                case "text_delta":
                    if let text = delta["text"] as? String, !text.isEmpty {
                        output.append(.textDelta(text))
                    }
                case "thinking_delta":
                    if let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                        output.append(.reasoningDelta(thinking))
                    }
                case "input_json_delta":
                    let partialJSON = delta["partial_json"] as? String ?? ""
                    let info = anthropicBlockIndexToToolInfo[index]
                    output.append(.toolCallDelta(index: index, id: info?.id, name: info?.name, argumentsDelta: partialJSON))
                default:
                    break
                }
            }
        case "message_delta":
            if let delta = json["delta"] as? [String: Any],
               let stopReason = delta["stop_reason"] as? String {
                output.append(.finishReason(stopReason))
            }
            if let usage = json["usage"] as? [String: Any] {
                let outTokens = usage["output_tokens"] as? Int ?? 0
                output.append(.usage(TokenUsage(
                    promptTokens: anthropicInputTokens,
                    completionTokens: outTokens,
                    totalTokens: anthropicInputTokens + outTokens
                )))
            }
        case "message_stop":
            output.append(.completed)
        default:
            break
        }

        return output
    }
}
