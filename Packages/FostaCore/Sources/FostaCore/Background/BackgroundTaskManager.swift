import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct RemoteWorkerConfig: Codable, Hashable, Sendable {
    public var endpointURL: String // User's self-hosted 24/7 worker endpoint
    public var isEnabled: Bool
    public var apnsDeviceToken: String?

    public init(endpointURL: String = "", isEnabled: Bool = false, apnsDeviceToken: String? = nil) {
        self.endpointURL = endpointURL
        self.isEnabled = isEnabled
        self.apnsDeviceToken = apnsDeviceToken
    }
}

public struct RemoteWorkerJobStatus: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var goal: String
    public var status: String
    public var progressMessage: String?
    public var finalOutput: String?

    public init(id: String, goal: String, status: String, progressMessage: String? = nil, finalOutput: String? = nil) {
        self.id = id
        self.goal = goal
        self.status = status
        self.progressMessage = progressMessage
        self.finalOutput = finalOutput
    }
}

/// Manages persistent task recovery, checkpoint resumption on app reopen, iOS Background Task coordination,
/// and optional 24/7 Remote Worker delegation (never falsely claiming iOS can run background tasks forever).
public actor BackgroundTaskManager {
    public static let processingTaskIdentifier = "ai.fosta.client.agent.processing"
    public static let refreshTaskIdentifier = "ai.fosta.client.agent.refresh"

    private let database: SQLiteDatabase
    private let orchestrator: AgentOrchestrator
    private let security: SecurityManager
    private let transport: HTTPTransporting
    private var remoteWorkerConfig = RemoteWorkerConfig()

    public init(
        database: SQLiteDatabase,
        orchestrator: AgentOrchestrator,
        security: SecurityManager,
        transport: HTTPTransporting = URLSessionHTTPTransport()
    ) {
        self.database = database
        self.orchestrator = orchestrator
        self.security = security
        self.transport = transport
    }

    public func bootstrap() async throws {
        if let raw = try await database.getKV(key: "remote_worker_config"),
           let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(RemoteWorkerConfig.self, from: data) {
            self.remoteWorkerConfig = decoded
        }
    }

    /// Returns all Agent runs that were interrupted, running, or paused and can be resumed seamlessly from SQLite checkpoint.
    public func resumableAgentRuns() async throws -> [AgentRunState] {
        let runs = try await orchestrator.listRuns()
        return runs.filter { run in
            run.status == .running || run.status == .pending || run.status == .pausedByGuardrail
        }
    }

    public func configureRemoteWorker(_ config: RemoteWorkerConfig, bearerToken: String?) async throws {
        self.remoteWorkerConfig = config
        if let data = try? JSONEncoder().encode(config), let str = String(data: data, encoding: .utf8) {
            try await database.setKV(key: "remote_worker_config", value: str)
        }
        if let bearerToken {
            try await security.setToolSecret(bearerToken, key: "remote_worker_token")
        }
    }

    public func currentRemoteWorkerConfig() -> RemoteWorkerConfig {
        remoteWorkerConfig
    }

    /// Dispatches a 24/7 autonomous task to the user's configured Remote Worker backend.
    public func dispatchToRemoteWorker(goal: String, guardrails: AgentGuardrails) async throws -> RemoteWorkerJobStatus {
        guard remoteWorkerConfig.isEnabled, let url = URL(string: remoteWorkerConfig.endpointURL) else {
            throw FostaAPIError.invalidConfiguration(
                message: "iOS giới hạn thời gian chạy nền của ứng dụng cục bộ. Để Agent chạy 24/7 ngay cả khi đóng ứng dụng, hãy cấu hình Remote Worker URL và Token."
            )
        }
        let token = try await security.toolSecret(forKey: "remote_worker_token") ?? ""
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        var payload: [String: Any] = [
            "goal": goal,
            "max_iterations": guardrails.maxIterations,
            "max_duration_seconds": guardrails.maxDurationSeconds,
            "max_tokens": guardrails.maxTotalTokens
        ]
        if let apns = remoteWorkerConfig.apnsDeviceToken {
            payload["apns_device_token"] = apns
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let resp = try await transport.data(for: request)
        guard (200...299).contains(resp.statusCode) else {
            throw FostaAPIError.serverError(statusCode: resp.statusCode, message: "Remote Worker trả về HTTP \(resp.statusCode)")
        }

        if let json = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any] {
            return RemoteWorkerJobStatus(
                id: (json["job_id"] as? String) ?? UUID().uuidString,
                goal: goal,
                status: (json["status"] as? String) ?? "queued",
                progressMessage: json["message"] as? String,
                finalOutput: json["output"] as? String
            )
        }
        return RemoteWorkerJobStatus(id: UUID().uuidString, goal: goal, status: "queued")
    }
}
