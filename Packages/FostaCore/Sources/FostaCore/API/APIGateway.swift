import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct RetryPolicy: Sendable {
    public var maxAttempts: Int
    public var baseDelaySeconds: TimeInterval
    public var maxDelaySeconds: TimeInterval

    public init(maxAttempts: Int = 3, baseDelaySeconds: TimeInterval = 0.8, maxDelaySeconds: TimeInterval = 12.0) {
        self.maxAttempts = max(1, maxAttempts)
        self.baseDelaySeconds = baseDelaySeconds
        self.maxDelaySeconds = maxDelaySeconds
    }

    public func delayForAttempt(_ attempt: Int, retryAfter: TimeInterval?) -> TimeInterval {
        if let retryAfter, retryAfter > 0 {
            return min(retryAfter, maxDelaySeconds)
        }
        let exponential = baseDelaySeconds * pow(2.0, Double(max(0, attempt - 1)))
        let jitter = Double.random(in: 0.85...1.15)
        return min(exponential * jitter, maxDelaySeconds)
    }
}

public struct ConnectionTestResult: Sendable, Equatable {
    public var isSuccess: Bool
    public var latencyMs: Int
    public var discoveredModelCount: Int
    public var summaryMessage: String
    public var errorCategory: FostaErrorCategory?

    public init(
        isSuccess: Bool,
        latencyMs: Int,
        discoveredModelCount: Int = 0,
        summaryMessage: String,
        errorCategory: FostaErrorCategory? = nil
    ) {
        self.isSuccess = isSuccess
        self.latencyMs = latencyMs
        self.discoveredModelCount = discoveredModelCount
        self.summaryMessage = summaryMessage
        self.errorCategory = errorCategory
    }
}

public struct InferenceCompletionResult: Sendable {
    public var text: String
    public var reasoningText: String
    public var toolCalls: [ToolCallRecord]
    public var usage: TokenUsage?
    public var finishReason: String?
    public var wasInterrupted: Bool

    public init(
        text: String,
        reasoningText: String = "",
        toolCalls: [ToolCallRecord] = [],
        usage: TokenUsage? = nil,
        finishReason: String? = nil,
        wasInterrupted: Bool = false
    ) {
        self.text = text
        self.reasoningText = reasoningText
        self.toolCalls = toolCalls
        self.usage = usage
        self.finishReason = finishReason
        self.wasInterrupted = wasInterrupted
    }
}

/// Core independent API Engine handling multi-provider inference, SSE streaming,
/// model discovery, connection verification, retries, and duplicate request prevention.
public actor APIGateway {
    private let transport: HTTPTransporting
    private let security: SecurityManager
    private let retryPolicy: RetryPolicy
    private var activeRequestKeys: Set<String> = []

    public init(
        transport: HTTPTransporting = URLSessionHTTPTransport(),
        security: SecurityManager,
        retryPolicy: RetryPolicy = RetryPolicy()
    ) {
        self.transport = transport
        self.security = security
        self.retryPolicy = retryPolicy
    }

    // MARK: - Model Discovery

    public func fetchModels(for provider: APIProviderConfig) async throws -> [AIModelDescriptor] {
        let modelsURL = try URLNormalizer.resolveModelsURL(baseURL: provider.baseURL)
        let request = try await makeAuthorizedRequest(
            url: modelsURL,
            method: "GET",
            provider: provider,
            body: nil
        )

        let response = try await executeDataWithRetry(request: request, requestedModelID: nil)
        return try parseModelsList(from: response.data, provider: provider)
    }

    // MARK: - Connection & Auth Verification

    public func testConnection(for provider: APIProviderConfig, sampleModelID: String? = nil) async -> ConnectionTestResult {
        let start = Date()
        do {
            // First try /models endpoint (non-destructive, zero token consumption)
            let models = try await fetchModels(for: provider)
            let latency = Int(Date().timeIntervalSince(start) * 1000)
            await security.log(level: .info, category: "API", message: "Connection test succeeded for \(provider.name) (\(models.count) models, \(latency)ms)")
            return ConnectionTestResult(
                isSuccess: true,
                latencyMs: latency,
                discoveredModelCount: models.count,
                summaryMessage: "Kết nối thành công tới \(provider.name) (\(latency)ms). Tìm thấy \(models.count) model."
            )
        } catch let apiError as FostaAPIError {
            // Some Anthropic-compatible or custom gateways don't implement GET /models (404/405).
            // If user supplied a sampleModelID, run a minimal 1-token check against the inference endpoint.
            if (apiError.category == .endpoint), let modelID = sampleModelID, !modelID.isEmpty {
                do {
                    let probeModel = AIModelDescriptor(
                        id: modelID,
                        providerID: provider.id,
                        capabilities: ModelCapabilities.inferred(for: modelID, protocolType: provider.protocolType)
                    )
                    var params = GenerationParameters(systemPrompt: "", temperature: nil, maxTokens: 1, stream: false, enableMemory: false, enableTools: false)
                    params.stream = false
                    let spec = InferenceRequestSpec(
                        provider: provider,
                        model: probeModel,
                        messages: [InferenceMessageInput(role: .user, content: "ping")],
                        parameters: params
                    )
                    _ = try await complete(spec: spec)
                    let latency = Int(Date().timeIntervalSince(start) * 1000)
                    return ConnectionTestResult(
                        isSuccess: true,
                        latencyMs: latency,
                        discoveredModelCount: 0,
                        summaryMessage: "Kết nối thành công tới \(provider.name) qua model '\(modelID)' (\(latency)ms). Endpoint không hỗ trợ /models tự động."
                    )
                } catch let probeError as FostaAPIError {
                    let latency = Int(Date().timeIntervalSince(start) * 1000)
                    return ConnectionTestResult(
                        isSuccess: false,
                        latencyMs: latency,
                        summaryMessage: probeError.localizedDescription,
                        errorCategory: probeError.category
                    )
                } catch {
                    let latency = Int(Date().timeIntervalSince(start) * 1000)
                    let classified = FostaAPIError.classifyTransportError(error)
                    return ConnectionTestResult(
                        isSuccess: false,
                        latencyMs: latency,
                        summaryMessage: classified.localizedDescription,
                        errorCategory: classified.category
                    )
                }
            }

            let latency = Int(Date().timeIntervalSince(start) * 1000)
            await security.log(level: .error, category: "API", message: "Connection test failed for \(provider.name): \(apiError.localizedDescription)")
            return ConnectionTestResult(
                isSuccess: false,
                latencyMs: latency,
                summaryMessage: apiError.localizedDescription,
                errorCategory: apiError.category
            )
        } catch {
            let latency = Int(Date().timeIntervalSince(start) * 1000)
            let classified = FostaAPIError.classifyTransportError(error)
            return ConnectionTestResult(
                isSuccess: false,
                latencyMs: latency,
                summaryMessage: classified.localizedDescription,
                errorCategory: classified.category
            )
        }
    }

    // MARK: - Model Capability Probe

    /// Probes whether a specific model actually responds on the configured provider and refines verified metadata.
    public func verifyModel(_ model: AIModelDescriptor, on provider: APIProviderConfig) async throws -> AIModelDescriptor {
        var params = GenerationParameters(
            systemPrompt: "",
            temperature: nil,
            topP: nil,
            maxTokens: 4,
            reasoningEffort: nil,
            stream: false,
            enableMemory: false,
            enableTools: false
        )
        params.stream = false
        let spec = InferenceRequestSpec(
            provider: provider,
            model: model,
            messages: [InferenceMessageInput(role: .user, content: "OK")],
            parameters: params
        )
        _ = try await complete(spec: spec)
        var verified = model
        verified.lastVerifiedAt = Date()
        return verified
    }

    // MARK: - Non-Streaming Completion

    public func complete(spec: InferenceRequestSpec, deduplicationKey: String? = nil) async throws -> InferenceCompletionResult {
        if let key = deduplicationKey {
            guard !activeRequestKeys.contains(key) else {
                throw FostaAPIError.badRequest(message: "Yêu cầu đang được xử lý, đã chặn gửi trùng lặp.", rawCode: "duplicate_request")
            }
            activeRequestKeys.insert(key)
        }
        defer {
            if let key = deduplicationKey {
                activeRequestKeys.remove(key)
            }
        }

        var nonStreamSpec = spec
        nonStreamSpec.parameters.stream = false
        let endpointURL = try URLNormalizer.resolveEndpointURL(
            baseURL: nonStreamSpec.provider.baseURL,
            protocolType: nonStreamSpec.provider.protocolType
        )
        let bodyData = try APIPayloadBuilder.buildRequestBody(for: nonStreamSpec)
        let request = try await makeAuthorizedRequest(
            url: endpointURL,
            method: "POST",
            provider: nonStreamSpec.provider,
            body: bodyData
        )
        let response = try await executeDataWithRetry(request: request, requestedModelID: nonStreamSpec.model.id)
        return try parseNonStreamingResponse(
            data: response.data,
            protocolType: nonStreamSpec.provider.protocolType,
            capabilities: nonStreamSpec.model.capabilities
        )
    }

    // MARK: - Real-Time SSE Streaming

    public func stream(
        spec: InferenceRequestSpec,
        deduplicationKey: String? = nil
    ) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                if let key = deduplicationKey {
                    let inserted = self.acquireRequestKey(key)
                    if !inserted {
                        continuation.finish(throwing: FostaAPIError.badRequest(
                            message: "Yêu cầu đang chạy, đã chặn tạo request trùng lặp.",
                            rawCode: "duplicate_request"
                        ))
                        return
                    }
                }

                defer {
                    if let key = deduplicationKey {
                        Task { self.releaseRequestKey(key) }
                    }
                }

                do {
                    if !spec.parameters.stream || !spec.model.capabilities.supportsStreaming {
                        let result = try await self.complete(spec: spec)
                        if !result.reasoningText.isEmpty {
                            continuation.yield(.reasoningDelta(result.reasoningText))
                        }
                        if !result.text.isEmpty {
                            continuation.yield(.textDelta(result.text))
                        }
                        for (idx, tc) in result.toolCalls.enumerated() {
                            continuation.yield(.toolCallDelta(index: idx, id: tc.id, name: tc.name, argumentsDelta: tc.argumentsJSON))
                        }
                        if let usage = result.usage {
                            continuation.yield(.usage(usage))
                        }
                        if let finish = result.finishReason {
                            continuation.yield(.finishReason(finish))
                        }
                        continuation.yield(.completed)
                        continuation.finish()
                        return
                    }

                    let endpointURL = try URLNormalizer.resolveEndpointURL(
                        baseURL: spec.provider.baseURL,
                        protocolType: spec.provider.protocolType
                    )
                    let bodyData = try APIPayloadBuilder.buildRequestBody(for: spec)
                    let request = try await self.makeAuthorizedRequest(
                        url: endpointURL,
                        method: "POST",
                        provider: spec.provider,
                        body: bodyData,
                        acceptSSE: true
                    )

                    let streamResponse = try await self.openStreamWithRetry(
                        request: request,
                        requestedModelID: spec.model.id
                    )

                    var parser = SSEParser()
                    var decoder = ProtocolStreamDecoder(protocolType: spec.provider.protocolType)
                    var accumulatedText = ""
                    var didComplete = false

                    do {
                        for try await chunk in streamResponse.stream {
                            try Task.checkCancellation()
                            let rawEvents = parser.feed(chunk)
                            for raw in rawEvents {
                                let decodedEvents = try decoder.decode(raw)
                                for event in decodedEvents {
                                    switch event {
                                    case .textDelta(let text):
                                        accumulatedText += text
                                        continuation.yield(event)
                                    case .usage(let usage):
                                        continuation.yield(.usage(usage.withCalculatedCost(using: spec.model.capabilities)))
                                    case .completed:
                                        didComplete = true
                                        continuation.yield(.completed)
                                    default:
                                        continuation.yield(event)
                                    }
                                }
                            }
                        }

                        // Flush remaining buffered bytes at EOF
                        for raw in parser.finish() {
                            let decodedEvents = try decoder.decode(raw)
                            for event in decodedEvents {
                                if case .completed = event { didComplete = true }
                                continuation.yield(event)
                            }
                        }
                        if !didComplete {
                            continuation.yield(.completed)
                        }
                        continuation.finish()
                    } catch {
                        let classified = FostaAPIError.classifyTransportError(error)
                        if classified == .cancelled {
                            continuation.finish(throwing: FostaAPIError.cancelled)
                        } else if !accumulatedText.isEmpty {
                            continuation.finish(throwing: FostaAPIError.streamingInterrupted(
                                partialText: accumulatedText,
                                reason: classified.localizedDescription
                            ))
                        } else {
                            continuation.finish(throwing: classified)
                        }
                    }
                } catch {
                    continuation.finish(throwing: FostaAPIError.classifyTransportError(error))
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Internal Helpers

    private func acquireRequestKey(_ key: String) -> Bool {
        if activeRequestKeys.contains(key) { return false }
        activeRequestKeys.insert(key)
        return true
    }

    private func releaseRequestKey(_ key: String) {
        activeRequestKeys.remove(key)
    }

    private func makeAuthorizedRequest(
        url: URL,
        method: String,
        provider: APIProviderConfig,
        body: Data?,
        acceptSSE: Bool = false
    ) async throws -> URLRequest {
        // Strict per-provider host isolation check before attaching API key
        let apiKey = try await security.validatedAPIKey(for: provider, targetURL: url)

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = provider.timeoutSeconds
        request.httpBody = body

        // Apply user custom headers first, without letting custom headers override host auth silently unless intended
        for (headerKey, headerValue) in provider.customHeaders {
            request.setValue(headerValue, forHTTPHeaderField: headerKey)
        }

        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(acceptSSE ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        request.setValue("FostaAI-iOS/1.0", forHTTPHeaderField: "User-Agent")

        switch provider.protocolType {
        case .openAIChatCompletions, .openAIResponses:
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        case .anthropicMessages:
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue(provider.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        }

        return request
    }

    private func executeDataWithRetry(request: URLRequest, requestedModelID: String?) async throws -> HTTPDataResponse {
        var lastError: FostaAPIError = .networkUnavailable(message: "Unknown error")
        for attempt in 1...retryPolicy.maxAttempts {
            try Task.checkCancellation()
            do {
                let response = try await transport.data(for: request)
                if (200...299).contains(response.statusCode) {
                    return response
                }
                let apiError = FostaAPIError.classifyHTTP(
                    statusCode: response.statusCode,
                    body: response.data,
                    headers: response.headers,
                    requestURL: request.url,
                    requestedModelID: requestedModelID
                )
                if !apiError.isRetryable || attempt == retryPolicy.maxAttempts {
                    throw apiError
                }
                lastError = apiError
                let delay = retryPolicy.delayForAttempt(attempt, retryAfter: apiError.retryAfterSeconds)
                await security.log(level: .warning, category: "Retry", message: "Attempt \(attempt) failed (\(apiError.category.rawValue)), retrying in \(String(format: "%.1f", delay))s")
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                let classified = FostaAPIError.classifyTransportError(error)
                if !classified.isRetryable || attempt == retryPolicy.maxAttempts {
                    throw classified
                }
                lastError = classified
                let delay = retryPolicy.delayForAttempt(attempt, retryAfter: classified.retryAfterSeconds)
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
        throw lastError
    }

    private func openStreamWithRetry(request: URLRequest, requestedModelID: String?) async throws -> HTTPStreamResponse {
        var lastError: FostaAPIError = .networkUnavailable(message: "Unknown error")
        for attempt in 1...retryPolicy.maxAttempts {
            try Task.checkCancellation()
            do {
                let streamResponse = try await transport.stream(for: request)
                if (200...299).contains(streamResponse.statusCode) {
                    return streamResponse
                }
                // Collect error body from non-2xx stream
                var errorBody = Data()
                for try await chunk in streamResponse.stream {
                    errorBody.append(chunk)
                    if errorBody.count > 65_536 { break }
                }
                let apiError = FostaAPIError.classifyHTTP(
                    statusCode: streamResponse.statusCode,
                    body: errorBody,
                    headers: streamResponse.headers,
                    requestURL: request.url,
                    requestedModelID: requestedModelID
                )
                if !apiError.isRetryable || attempt == retryPolicy.maxAttempts {
                    throw apiError
                }
                lastError = apiError
                let delay = retryPolicy.delayForAttempt(attempt, retryAfter: apiError.retryAfterSeconds)
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                let classified = FostaAPIError.classifyTransportError(error)
                if !classified.isRetryable || attempt == retryPolicy.maxAttempts {
                    throw classified
                }
                lastError = classified
                let delay = retryPolicy.delayForAttempt(attempt, retryAfter: classified.retryAfterSeconds)
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
        throw lastError
    }

    // MARK: - Response Decoders

    private func parseModelsList(from data: Data, provider: APIProviderConfig) throws -> [AIModelDescriptor] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FostaAPIError.decodingFailure(message: "Dữ liệu danh sách model không phải JSON hợp lệ.")
        }

        let rawList: [[String: Any]]
        if let list = root["data"] as? [[String: Any]] {
            rawList = list
        } else if let list = root["models"] as? [[String: Any]] {
            rawList = list
        } else {
            throw FostaAPIError.decodingFailure(message: "Không tìm thấy trường 'data' hoặc 'models' trong phản hồi.")
        }

        var models: [AIModelDescriptor] = []
        var seen = Set<String>()
        for entry in rawList {
            guard let id = (entry["id"] as? String) ?? (entry["name"] as? String), !id.isEmpty else { continue }
            guard seen.insert(id).inserted else { continue }

            var caps = ModelCapabilities.inferred(for: id, protocolType: provider.protocolType)
            if let ctx = (entry["context_length"] as? Int) ?? (entry["context_window"] as? Int) {
                caps.contextWindow = ctx
            }
            if let pricing = entry["pricing"] as? [String: Any] {
                if let promptStr = pricing["prompt"] as? String, let perToken = Double(promptStr) {
                    caps.inputCostPerMillionUSD = perToken * 1_000_000
                }
                if let compStr = pricing["completion"] as? String, let perToken = Double(compStr) {
                    caps.outputCostPerMillionUSD = perToken * 1_000_000
                }
            }
            let displayName = (entry["display_name"] as? String) ?? id
            models.append(AIModelDescriptor(
                id: id,
                providerID: provider.id,
                displayName: displayName,
                isManual: false,
                capabilities: caps,
                lastVerifiedAt: Date()
            ))
        }
        return models.sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }

    private func parseNonStreamingResponse(
        data: Data,
        protocolType: APIProtocolType,
        capabilities: ModelCapabilities
    ) throws -> InferenceCompletionResult {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FostaAPIError.decodingFailure(message: "Phản hồi API không phải JSON hợp lệ.")
        }

        switch protocolType {
        case .openAIChatCompletions:
            var text = ""
            var reasoning = ""
            var toolCalls: [ToolCallRecord] = []
            var finishReason: String?

            if let choices = json["choices"] as? [[String: Any]], let first = choices.first {
                finishReason = first["finish_reason"] as? String
                if let msg = first["message"] as? [String: Any] {
                    text = msg["content"] as? String ?? ""
                    reasoning = (msg["reasoning_content"] as? String) ?? (msg["reasoning"] as? String) ?? ""
                    if let rawCalls = msg["tool_calls"] as? [[String: Any]] {
                        for tc in rawCalls {
                            let id = tc["id"] as? String ?? UUID().uuidString
                            let fn = tc["function"] as? [String: Any]
                            let name = fn?["name"] as? String ?? ""
                            let args = fn?["arguments"] as? String ?? "{}"
                            toolCalls.append(ToolCallRecord(id: id, name: name, argumentsJSON: args))
                        }
                    }
                }
            }

            var usage: TokenUsage?
            if let u = json["usage"] as? [String: Any] {
                let p = u["prompt_tokens"] as? Int ?? 0
                let c = u["completion_tokens"] as? Int ?? 0
                let t = u["total_tokens"] as? Int ?? (p + c)
                let r = (u["completion_tokens_details"] as? [String: Any])?["reasoning_tokens"] as? Int ?? 0
                let cached = (u["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
                usage = TokenUsage(promptTokens: p, completionTokens: c, reasoningTokens: r, cachedTokens: cached, totalTokens: t)
                    .withCalculatedCost(using: capabilities)
            }
            return InferenceCompletionResult(text: text, reasoningText: reasoning, toolCalls: toolCalls, usage: usage, finishReason: finishReason)

        case .openAIResponses:
            var text = (json["output_text"] as? String) ?? ""
            var reasoning = ""
            var toolCalls: [ToolCallRecord] = []
            if let outputs = json["output"] as? [[String: Any]] {
                for item in outputs {
                    let type = item["type"] as? String ?? ""
                    if type == "message", let contentArr = item["content"] as? [[String: Any]] {
                        for part in contentArr where (part["type"] as? String) == "output_text" {
                            if text.isEmpty, let t = part["text"] as? String {
                                text += t
                            }
                        }
                    } else if type == "reasoning", let summaryArr = item["summary"] as? [[String: Any]] {
                        for part in summaryArr {
                            if let t = part["text"] as? String {
                                reasoning += t
                            }
                        }
                    } else if type == "function_call" {
                        let id = (item["call_id"] as? String) ?? (item["id"] as? String) ?? UUID().uuidString
                        let name = item["name"] as? String ?? ""
                        let args = item["arguments"] as? String ?? "{}"
                        toolCalls.append(ToolCallRecord(id: id, name: name, argumentsJSON: args))
                    }
                }
            }
            var usage: TokenUsage?
            if let u = json["usage"] as? [String: Any] {
                let p = u["input_tokens"] as? Int ?? 0
                let c = u["output_tokens"] as? Int ?? 0
                let t = u["total_tokens"] as? Int ?? (p + c)
                let r = (u["output_tokens_details"] as? [String: Any])?["reasoning_tokens"] as? Int ?? 0
                usage = TokenUsage(promptTokens: p, completionTokens: c, reasoningTokens: r, totalTokens: t)
                    .withCalculatedCost(using: capabilities)
            }
            return InferenceCompletionResult(text: text, reasoningText: reasoning, toolCalls: toolCalls, usage: usage, finishReason: json["status"] as? String)

        case .anthropicMessages:
            var text = ""
            var reasoning = ""
            var toolCalls: [ToolCallRecord] = []
            if let blocks = json["content"] as? [[String: Any]] {
                for block in blocks {
                    let type = block["type"] as? String ?? ""
                    if type == "text", let t = block["text"] as? String {
                        text += t
                    } else if type == "thinking", let th = block["thinking"] as? String {
                        reasoning += th
                    } else if type == "tool_use" {
                        let id = block["id"] as? String ?? UUID().uuidString
                        let name = block["name"] as? String ?? ""
                        var argsJSON = "{}"
                        if let inputObj = block["input"],
                           let data = try? JSONSerialization.data(withJSONObject: inputObj),
                           let str = String(data: data, encoding: .utf8) {
                            argsJSON = str
                        }
                        toolCalls.append(ToolCallRecord(id: id, name: name, argumentsJSON: argsJSON))
                    }
                }
            }
            var usage: TokenUsage?
            if let u = json["usage"] as? [String: Any] {
                let p = u["input_tokens"] as? Int ?? 0
                let c = u["output_tokens"] as? Int ?? 0
                usage = TokenUsage(promptTokens: p, completionTokens: c, totalTokens: p + c)
                    .withCalculatedCost(using: capabilities)
            }
            return InferenceCompletionResult(text: text, reasoningText: reasoning, toolCalls: toolCalls, usage: usage, finishReason: json["stop_reason"] as? String)
        }
    }
}
