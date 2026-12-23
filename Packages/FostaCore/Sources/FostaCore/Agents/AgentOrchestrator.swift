import Foundation

// MARK: - Agent Roles, Guardrails & Checkpoint Models

public enum AgentRole: String, Codable, CaseIterable, Sendable, Identifiable {
    case lead = "lead"
    case research = "research"
    case coding = "coding"
    case analysis = "analysis"
    case planning = "planning"
    case review = "review"
    case testing = "testing"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lead: return "Lead Agent"
        case .research: return "Research Agent"
        case .coding: return "Coding Agent"
        case .analysis: return "Analysis Agent"
        case .planning: return "Planning Agent"
        case .review: return "Review Agent"
        case .testing: return "Testing Agent"
        case .custom: return "Custom Agent"
        }
    }

    public var defaultSystemPrompt: String {
        switch self {
        case .lead:
            return "You are the Lead Agent of Fosta AI. Decompose complex user goals into clear subtasks, assign appropriate specialist agents, synthesize outputs, and ensure high factual and technical rigor."
        case .research:
            return "You are the Research Agent. Gather verified facts from documents, knowledge base, and web tools. Always cite sources and explicitly note missing information."
        case .coding:
            return "You are the Coding Agent. Produce clean, idiomatic, secure, production-ready code and concrete diffs. Never fabricate build or execution results."
        case .analysis:
            return "You are the Analysis Agent. Perform rigorous quantitative and structural analysis using calculator and data_analysis tools where needed."
        case .planning:
            return "You are the Planning Agent. Create actionable, sequenced technical architectures, risks, and acceptance criteria."
        case .review:
            return "You are the Review Agent. Critically inspect outputs from other agents for logical flaws, missing edge cases, security issues, and unverified claims."
        case .testing:
            return "You are the Testing Agent. Design thorough unit, integration, and edge-case verification matrices and test cases."
        case .custom:
            return "You are a specialized Custom Agent configured by the user."
        }
    }
}

public struct CustomAgentProfile: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var role: AgentRole
    public var systemPrompt: String
    public var allowedTools: [String]
    public var preferredModelID: String?

    public init(
        id: UUID = UUID(),
        name: String,
        role: AgentRole = .custom,
        systemPrompt: String,
        allowedTools: [String] = [],
        preferredModelID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.systemPrompt = systemPrompt
        self.allowedTools = allowedTools
        self.preferredModelID = preferredModelID
    }
}

public struct AgentGuardrails: Codable, Hashable, Sendable {
    public var maxIterations: Int
    public var maxDurationSeconds: TimeInterval
    public var maxTotalTokens: Int
    public var maxCostUSD: Double?

    public init(
        maxIterations: Int = 8,
        maxDurationSeconds: TimeInterval = 180,
        maxTotalTokens: Int = 120_000,
        maxCostUSD: Double? = nil
    ) {
        self.maxIterations = max(1, min(30, maxIterations))
        self.maxDurationSeconds = max(15, maxDurationSeconds)
        self.maxTotalTokens = max(2_000, maxTotalTokens)
        self.maxCostUSD = maxCostUSD
    }
}

public enum AgentTaskStatus: String, Codable, Sendable {
    case pending
    case running
    case completed
    case failed
    case pausedByGuardrail
    case cancelled
}

public struct AgentSubtask: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var instructions: String
    public var assignedRole: AgentRole
    public var dependsOnIDs: [String]
    public var status: AgentTaskStatus
    public var output: String?
    public var errorMessage: String?
    public var tokensUsed: Int
    public var startedAt: Date?
    public var finishedAt: Date?

    public init(
        id: String = UUID().uuidString,
        title: String,
        instructions: String,
        assignedRole: AgentRole,
        dependsOnIDs: [String] = [],
        status: AgentTaskStatus = .pending,
        output: String? = nil,
        errorMessage: String? = nil,
        tokensUsed: Int = 0,
        startedAt: Date? = nil,
        finishedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.instructions = instructions
        self.assignedRole = assignedRole
        self.dependsOnIDs = dependsOnIDs
        self.status = status
        self.output = output
        self.errorMessage = errorMessage
        self.tokensUsed = tokensUsed
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }
}

public struct AgentRunState: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var goal: String
    public var status: AgentTaskStatus
    public var subtasks: [AgentSubtask]
    public var sharedBlackboard: [String: String]
    public var finalReport: String?
    public var reviewNotes: String?
    public var guardrails: AgentGuardrails
    public var iterationsExecuted: Int
    public var totalTokensUsed: Int
    public var estimatedCostUSD: Double
    public var checkpointVersion: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var failureReason: String?

    public init(
        id: UUID = UUID(),
        goal: String,
        status: AgentTaskStatus = .pending,
        subtasks: [AgentSubtask] = [],
        sharedBlackboard: [String: String] = [:],
        finalReport: String? = nil,
        reviewNotes: String? = nil,
        guardrails: AgentGuardrails = AgentGuardrails(),
        iterationsExecuted: Int = 0,
        totalTokensUsed: Int = 0,
        estimatedCostUSD: Double = 0,
        checkpointVersion: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        failureReason: String? = nil
    ) {
        self.id = id
        self.goal = goal
        self.status = status
        self.subtasks = subtasks
        self.sharedBlackboard = sharedBlackboard
        self.finalReport = finalReport
        self.reviewNotes = reviewNotes
        self.guardrails = guardrails
        self.iterationsExecuted = iterationsExecuted
        self.totalTokensUsed = totalTokensUsed
        self.estimatedCostUSD = estimatedCostUSD
        self.checkpointVersion = checkpointVersion
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.failureReason = failureReason
    }
}

// MARK: - Multi-Agent Orchestrator

/// Executes multi-step autonomous workflows using Lead + Specialist Agents, parallel execution,
/// shared context blackboard, self-review, persistent SQLite checkpoints, resume capability, and strict cost/time/iteration guardrails.
public actor AgentOrchestrator {
    private let database: SQLiteDatabase
    private let gateway: APIGateway
    private let providerManager: ProviderManager
    private let toolRuntime: ToolRuntime
    private var activeRunTasks: [UUID: Task<Void, Never>] = [:]
    private var customProfiles: [CustomAgentProfile] = []

    public init(
        database: SQLiteDatabase,
        gateway: APIGateway,
        providerManager: ProviderManager,
        toolRuntime: ToolRuntime
    ) {
        self.database = database
        self.gateway = gateway
        self.providerManager = providerManager
        self.toolRuntime = toolRuntime
    }

    public func registerCustomProfile(_ profile: CustomAgentProfile) {
        customProfiles.removeAll { $0.id == profile.id }
        customProfiles.append(profile)
    }

    public func allCustomProfiles() -> [CustomAgentProfile] {
        customProfiles
    }

    public func listRuns() async throws -> [AgentRunState] {
        let payloads = try await database.queryStrings("SELECT payload_json FROM agent_runs ORDER BY updated_at DESC;")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try payloads.map { try decoder.decode(AgentRunState.self, from: Data($0.utf8)) }
    }

    public func loadRun(id: UUID) async throws -> AgentRunState? {
        let payloads = try await database.queryStrings(
            "SELECT payload_json FROM agent_runs WHERE id = ? LIMIT 1;",
            bindings: [.text(id.uuidString)]
        )
        guard let first = payloads.first else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AgentRunState.self, from: Data(first.utf8))
    }

    public func cancelRun(id: UUID) async throws {
        activeRunTasks[id]?.cancel()
        activeRunTasks.removeValue(forKey: id)
        if var run = try await loadRun(id: id), run.status == .running || run.status == .pending {
            run.status = .cancelled
            run.updatedAt = Date()
            try await saveCheckpoint(run)
        }
    }

    public func deleteRun(id: UUID) async throws {
        try await cancelRun(id: id)
        try await database.execute("DELETE FROM agent_runs WHERE id = ?;", bindings: [.text(id.uuidString)])
    }

    /// Starts a fresh multi-agent workflow from a user goal.
    public func startRun(
        goal: String,
        guardrails: AgentGuardrails = AgentGuardrails(),
        onStateChange: @escaping @Sendable (AgentRunState) async -> Void,
        onToolConfirm: ToolConfirmationHandler? = nil
    ) async throws -> AgentRunState {
        let initial = AgentRunState(goal: goal, status: .running, guardrails: guardrails)
        try await saveCheckpoint(initial)
        await onStateChange(initial)
        return try await executeFromState(initial, onStateChange: onStateChange, onToolConfirm: onToolConfirm)
    }

    /// Resumes an interrupted, paused, or checkpointed run directly from its latest saved SQLite checkpoint.
    public func resumeRun(
        id: UUID,
        onStateChange: @escaping @Sendable (AgentRunState) async -> Void,
        onToolConfirm: ToolConfirmationHandler? = nil
    ) async throws -> AgentRunState {
        guard var saved = try await loadRun(id: id) else {
            throw FostaAPIError.invalidConfiguration(message: "Không tìm thấy checkpoint của Agent Run.")
        }
        saved.status = .running
        saved.failureReason = nil
        // Reset any subtasks that were mid-flight when interrupted
        for idx in saved.subtasks.indices where saved.subtasks[idx].status == .running {
            saved.subtasks[idx].status = .pending
        }
        try await saveCheckpoint(saved)
        await onStateChange(saved)
        return try await executeFromState(saved, onStateChange: onStateChange, onToolConfirm: onToolConfirm)
    }

    // MARK: - Execution Pipeline

    private func executeFromState(
        _ initialState: AgentRunState,
        onStateChange: @escaping @Sendable (AgentRunState) async -> Void,
        onToolConfirm: ToolConfirmationHandler?
    ) async throws -> AgentRunState {
        guard let selection = await providerManager.currentSelection() else {
            throw FostaAPIError.invalidConfiguration(message: "Cần chọn nhà cung cấp và model AI trước khi chạy Agent.")
        }
        let provider = selection.provider
        let model = selection.model
        let startTime = Date()
        var state = initialState

        do {
            // Phase 1: Planning by Lead Agent (skipped if resuming after plan already exists)
            if state.subtasks.isEmpty {
                try checkGuardrails(state: state, elapsed: Date().timeIntervalSince(startTime))
                let planResult = try await planSubtasks(goal: state.goal, provider: provider, model: model)
                state.subtasks = planResult.subtasks
                state.iterationsExecuted += 1
                state.totalTokensUsed += planResult.tokens
                state.estimatedCostUSD += planResult.cost
                state = try await persistAndNotify(state, onStateChange: onStateChange)
            }

            // Phase 2: Dependency-ordered + Parallel Execution of Specialist Agents
            while true {
                try Task.checkCancellation()
                try checkGuardrails(state: state, elapsed: Date().timeIntervalSince(startTime))

                let completedIDs = Set(state.subtasks.filter { $0.status == .completed }.map { $0.id })
                let readyIndices = state.subtasks.indices.filter { idx in
                    let t = state.subtasks[idx]
                    return t.status == .pending && Set(t.dependsOnIDs).isSubset(of: completedIDs)
                }

                if readyIndices.isEmpty {
                    break
                }

                // Mark ready batch as running
                for idx in readyIndices {
                    state.subtasks[idx].status = .running
                    state.subtasks[idx].startedAt = Date()
                }
                state = try await persistAndNotify(state, onStateChange: onStateChange)

                let sharedContextSnapshot = state.sharedBlackboard
                let goalSnapshot = state.goal
                let batch = readyIndices.map { (index: $0, task: state.subtasks[$0]) }

                // Parallel execution across independent specialist subtasks
                let results = await withTaskGroup(of: (Int, Result<(output: String, tokens: Int, cost: Double), Error>).self) { group in
                    for item in batch {
                        group.addTask {
                            do {
                                let res = try await self.runSpecialistSubtask(
                                    item.task,
                                    goal: goalSnapshot,
                                    blackboard: sharedContextSnapshot,
                                    provider: provider,
                                    model: model,
                                    onToolConfirm: onToolConfirm
                                )
                                return (item.index, .success(res))
                            } catch {
                                return (item.index, .failure(error))
                            }
                        }
                    }

                    var collected: [(Int, Result<(output: String, tokens: Int, cost: Double), Error>)] = []
                    for await pair in group {
                        collected.append(pair)
                    }
                    return collected
                }

                for (idx, result) in results {
                    state.iterationsExecuted += 1
                    state.subtasks[idx].finishedAt = Date()
                    switch result {
                    case .success(let payload):
                        state.subtasks[idx].status = .completed
                        state.subtasks[idx].output = payload.output
                        state.subtasks[idx].tokensUsed = payload.tokens
                        state.totalTokensUsed += payload.tokens
                        state.estimatedCostUSD += payload.cost
                        state.sharedBlackboard[state.subtasks[idx].title] = payload.output
                    case .failure(let err):
                        state.subtasks[idx].status = .failed
                        state.subtasks[idx].errorMessage = err.localizedDescription
                    }
                }

                state = try await persistAndNotify(state, onStateChange: onStateChange)
            }

            // Phase 3: Self-Review by Review Agent + Final Synthesis by Lead Agent
            try checkGuardrails(state: state, elapsed: Date().timeIntervalSince(startTime))
            let reviewResult = try await runReviewAndSynthesis(state: state, provider: provider, model: model)
            state.reviewNotes = reviewResult.reviewNotes
            state.finalReport = reviewResult.finalReport
            state.iterationsExecuted += 1
            state.totalTokensUsed += reviewResult.tokens
            state.estimatedCostUSD += reviewResult.cost
            state.status = .completed
            state = try await persistAndNotify(state, onStateChange: onStateChange)
            return state

        } catch let guardErr as GuardrailViolationError {
            state.status = .pausedByGuardrail
            state.failureReason = guardErr.localizedDescription
            state = try await persistAndNotify(state, onStateChange: onStateChange)
            return state
        } catch is CancellationError {
            state.status = .cancelled
            state.failureReason = "Người dùng đã hủy tiến trình Agent."
            state = try await persistAndNotify(state, onStateChange: onStateChange)
            return state
        } catch {
            state.status = .failed
            state.failureReason = error.localizedDescription
            state = try await persistAndNotify(state, onStateChange: onStateChange)
            throw error
        }
    }

    private struct GuardrailViolationError: Error, LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    private func checkGuardrails(state: AgentRunState, elapsed: TimeInterval) throws {
        if state.iterationsExecuted >= state.guardrails.maxIterations {
            throw GuardrailViolationError(reason: "Đạt giới hạn số vòng lặp (\(state.guardrails.maxIterations)). Đã lưu checkpoint để tránh tiêu tốn API.")
        }
        if elapsed >= state.guardrails.maxDurationSeconds {
            throw GuardrailViolationError(reason: "Đạt giới hạn thời gian thực thi (\(Int(state.guardrails.maxDurationSeconds))s). Đã lưu checkpoint.")
        }
        if state.totalTokensUsed >= state.guardrails.maxTotalTokens {
            throw GuardrailViolationError(reason: "Đạt giới hạn ngân sách token (\(state.guardrails.maxTotalTokens)). Đã lưu checkpoint.")
        }
        if let maxCost = state.guardrails.maxCostUSD, state.estimatedCostUSD >= maxCost {
            throw GuardrailViolationError(reason: String(format: "Đạt giới hạn chi phí ($%.4f). Đã lưu checkpoint.", maxCost))
        }
    }

    private func planSubtasks(
        goal: String,
        provider: APIProviderConfig,
        model: AIModelDescriptor
    ) async throws -> (subtasks: [AgentSubtask], tokens: Int, cost: Double) {
        let prompt = """
        Decompose the following goal into 2 to 4 focused subtasks for specialist agents.
        Available roles: research, planning, analysis, coding, testing, review.
        Return ONLY valid JSON with shape:
        {"subtasks":[{"id":"s1","title":"...","role":"research","instructions":"...","depends_on":[]}]}
        Goal: \(goal)
        """
        var params = GenerationParameters(
            systemPrompt: AgentRole.lead.defaultSystemPrompt,
            temperature: 0.2,
            maxTokens: 1200,
            stream: false,
            enableMemory: false,
            enableTools: false
        )
        params.stream = false
        let spec = InferenceRequestSpec(
            provider: provider,
            model: model,
            messages: [InferenceMessageInput(role: .user, content: prompt)],
            parameters: params
        )
        let result = try await gateway.complete(spec: spec)
        let tokens = result.usage?.totalTokens ?? 0
        let cost = result.usage?.estimatedCostUSD ?? 0

        let parsed = Self.parseSubtasksJSON(result.text, fallbackGoal: goal)
        return (parsed, tokens, cost)
    }

    private func runSpecialistSubtask(
        _ subtask: AgentSubtask,
        goal: String,
        blackboard: [String: String],
        provider: APIProviderConfig,
        model: AIModelDescriptor,
        onToolConfirm: ToolConfirmationHandler?
    ) async throws -> (output: String, tokens: Int, cost: Double) {
        let sharedContext = blackboard.isEmpty
            ? "Chưa có dữ liệu chia sẻ từ bước trước."
            : blackboard.map { "### \($0.key)\n\($0.value)" }.joined(separator: "\n\n")

        let userPrompt = """
        Overall Goal: \(goal)
        Your Assigned Subtask: \(subtask.title)
        Instructions: \(subtask.instructions)

        Shared Context from Previous Agents:
        \(sharedContext)
        """

        var params = GenerationParameters(
            systemPrompt: subtask.assignedRole.defaultSystemPrompt,
            temperature: 0.3,
            maxTokens: 2048,
            stream: false,
            enableMemory: false,
            enableTools: model.capabilities.supportsToolCalling
        )
        params.stream = false

        let tools = model.capabilities.supportsToolCalling ? await toolRuntime.activeToolSpecs() : []
        var messages = [InferenceMessageInput(role: .user, content: userPrompt)]
        var totalTokens = 0
        var totalCost = 0.0

        // Up to 3 tool-calling rounds inside each specialist subtask
        for _ in 0..<3 {
            try Task.checkCancellation()
            let spec = InferenceRequestSpec(
                provider: provider,
                model: model,
                messages: messages,
                parameters: params,
                tools: tools
            )
            let res = try await gateway.complete(spec: spec)
            totalTokens += res.usage?.totalTokens ?? 0
            totalCost += res.usage?.estimatedCostUSD ?? 0

            if res.toolCalls.isEmpty {
                return (res.text, totalTokens, totalCost)
            }

            messages.append(InferenceMessageInput(role: .assistant, content: res.text, toolCalls: res.toolCalls))
            for call in res.toolCalls {
                let execResult = await toolRuntime.executeToolCall(call, confirmationHandler: onToolConfirm)
                messages.append(InferenceMessageInput(role: .tool, content: execResult.output, toolCallID: call.id, toolName: call.name))
            }
        }

        let finalSpec = InferenceRequestSpec(provider: provider, model: model, messages: messages, parameters: params, tools: [])
        let finalRes = try await gateway.complete(spec: finalSpec)
        totalTokens += finalRes.usage?.totalTokens ?? 0
        totalCost += finalRes.usage?.estimatedCostUSD ?? 0
        return (finalRes.text, totalTokens, totalCost)
    }

    private func runReviewAndSynthesis(
        state: AgentRunState,
        provider: APIProviderConfig,
        model: AIModelDescriptor
    ) async throws -> (reviewNotes: String, finalReport: String, tokens: Int, cost: Double) {
        let outputsText = state.subtasks.map { task in
            let status = task.status.rawValue
            let body = task.output ?? task.errorMessage ?? "(No output)"
            return "### [\(task.assignedRole.displayName)] \(task.title) (\(status))\n\(body)"
        }.joined(separator: "\n\n")

        let reviewPrompt = """
        Goal: \(state.goal)

        Specialist Agent Outputs:
        \(outputsText)

        1. First provide a concise Self-Review checking accuracy, omissions, or contradictions.
        2. Then synthesize a clear, complete final response for the user.
        Separate sections with the marker: ===FINAL_REPORT===
        """

        var params = GenerationParameters(
            systemPrompt: AgentRole.review.defaultSystemPrompt + "\n" + AgentRole.lead.defaultSystemPrompt,
            temperature: 0.2,
            maxTokens: 2500,
            stream: false,
            enableMemory: false,
            enableTools: false
        )
        params.stream = false
        let spec = InferenceRequestSpec(
            provider: provider,
            model: model,
            messages: [InferenceMessageInput(role: .user, content: reviewPrompt)],
            parameters: params
        )
        let res = try await gateway.complete(spec: spec)
        let parts = res.text.components(separatedBy: "===FINAL_REPORT===")
        let reviewNotes = parts.count > 1 ? parts[0].trimmingCharacters(in: .whitespacesAndNewlines) : "Self-review hoàn tất."
        let finalReport = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : res.text
        return (reviewNotes, finalReport, res.usage?.totalTokens ?? 0, res.usage?.estimatedCostUSD ?? 0)
    }

    private func persistAndNotify(
        _ state: AgentRunState,
        onStateChange: @escaping @Sendable (AgentRunState) async -> Void
    ) async throws -> AgentRunState {
        var next = state
        next.checkpointVersion += 1
        next.updatedAt = Date()
        try await saveCheckpoint(next)
        await onStateChange(next)
        return next
    }

    private func saveCheckpoint(_ state: AgentRunState) async throws {
        let json = try await database.encodeJSON(state)
        try await database.execute(
            """
            INSERT INTO agent_runs (id, status, payload_json, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status,
                payload_json = excluded.payload_json,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(state.id.uuidString),
                .text(state.status.rawValue),
                .text(json),
                .double(state.updatedAt.timeIntervalSince1970)
            ]
        )
    }

    public static func parseSubtasksJSON(_ rawText: String, fallbackGoal: String) -> [AgentSubtask] {
        // Extract JSON block if wrapped in markdown fences
        let cleaned: String
        if let start = rawText.firstIndex(of: "{"), let end = rawText.lastIndex(of: "}") {
            cleaned = String(rawText[start...end])
        } else {
            cleaned = rawText
        }

        if let data = cleaned.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = root["subtasks"] as? [[String: Any]], !list.isEmpty {
            let mapped = list.compactMap { item -> AgentSubtask? in
                guard let title = item["title"] as? String,
                      let instructions = item["instructions"] as? String else { return nil }
                let id = (item["id"] as? String) ?? UUID().uuidString
                let roleRaw = (item["role"] as? String)?.lowercased() ?? "analysis"
                let role = AgentRole(rawValue: roleRaw) ?? .analysis
                let deps = (item["depends_on"] as? [String]) ?? []
                return AgentSubtask(id: id, title: title, instructions: instructions, assignedRole: role, dependsOnIDs: deps)
            }
            if !mapped.isEmpty { return mapped }
        }

        // Deterministic fallback plan if model returned unstructured text
        return [
            AgentSubtask(id: "s1", title: "Phân tích & nghiên cứu yêu cầu", instructions: fallbackGoal, assignedRole: .research),
            AgentSubtask(id: "s2", title: "Xây dựng giải pháp chi tiết", instructions: "Triển khai giải pháp đầy đủ dựa trên kết quả phân tích cho: \(fallbackGoal)", assignedRole: .analysis, dependsOnIDs: ["s1"])
        ]
    }
}
