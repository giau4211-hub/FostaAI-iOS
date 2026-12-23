import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct MCPServerConfig: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var endpointURL: String
    public var customHeaders: [String: String]
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        endpointURL: String,
        customHeaders: [String: String] = [:],
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.endpointURL = endpointURL
        self.customHeaders = customHeaders
        self.isEnabled = isEnabled
    }
}

public struct MCPDiscoveredTool: Codable, Hashable, Sendable {
    public var serverID: UUID
    public var serverName: String
    public var name: String
    public var description: String
    public var inputSchema: JSONValue

    public init(serverID: UUID, serverName: String, name: String, description: String, inputSchema: JSONValue) {
        self.serverID = serverID
        self.serverName = serverName
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

/// Real Model Context Protocol (MCP) JSON-RPC 2.0 Client over Streamable HTTP.
/// Supports `initialize`, `tools/list`, and `tools/call`, dynamically binding discovered tools into `ToolRuntime`.
public actor MCPClient {
    private let transport: HTTPTransporting
    private let security: SecurityManager
    private var requestCounter: Int = 0
    private var sessionIDs: [UUID: String] = [:]

    public init(transport: HTTPTransporting = URLSessionHTTPTransport(), security: SecurityManager) {
        self.transport = transport
        self.security = security
    }

    public func initializeAndDiscoverTools(server: MCPServerConfig) async throws -> [MCPDiscoveredTool] {
        _ = try await sendRPC(
            server: server,
            method: "initialize",
            params: .object([
                "protocolVersion": .string("2025-03-26"),
                "capabilities": .object([:]),
                "clientInfo": .object([
                    "name": .string("FostaAI-iOS"),
                    "version": .string("1.0.0")
                ])
            ])
        )

        let toolsResult = try await sendRPC(server: server, method: "tools/list", params: .object([:]))
        guard let toolsArray = toolsResult["tools"]?.arrayValue else {
            return []
        }

        return toolsArray.compactMap { item -> MCPDiscoveredTool? in
            guard let name = item["name"]?.stringValue else { return nil }
            let desc = item["description"]?.stringValue ?? "MCP tool from \(server.name)"
            let schema = item["inputSchema"] ?? .object(["type": .string("object"), "properties": .object([:])])
            return MCPDiscoveredTool(
                serverID: server.id,
                serverName: server.name,
                name: name,
                description: desc,
                inputSchema: schema
            )
        }
    }

    public func callTool(server: MCPServerConfig, toolName: String, arguments: JSONValue) async throws -> String {
        let result = try await sendRPC(
            server: server,
            method: "tools/call",
            params: .object([
                "name": .string(toolName),
                "arguments": arguments
            ])
        )

        if let contentArr = result["content"]?.arrayValue {
            let texts = contentArr.compactMap { block -> String? in
                if let text = block["text"]?.stringValue { return text }
                return block.prettyJSONString()
            }
            return texts.joined(separator: "\n")
        }
        return result.prettyJSONString()
    }

    /// Registers all discovered MCP server tools directly into the `ToolRuntime`.
    public func registerDiscoveredTools(
        _ discovered: [MCPDiscoveredTool],
        server: MCPServerConfig,
        into runtime: ToolRuntime
    ) async {
        for tool in discovered {
            let bridge = MCPBridgedTool(descriptor: tool, server: server, client: self)
            await runtime.register(bridge, defaultPermission: .ask, enabled: true)
        }
    }

    private func sendRPC(server: MCPServerConfig, method: String, params: JSONValue) async throws -> JSONValue {
        guard let url = URL(string: server.endpointURL) else {
            throw FostaAPIError.invalidConfiguration(message: "MCP Endpoint URL không hợp lệ: \(server.endpointURL)")
        }
        requestCounter += 1
        let rpcID = requestCounter

        let envelope: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": .integer(Int64(rpcID)),
            "method": .string(method),
            "params": params
        ])

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (k, v) in server.customHeaders {
            request.setValue(v, forHTTPHeaderField: k)
        }
        if let bearer = try await security.toolSecret(forKey: "mcp_\(server.id.uuidString)"), !bearer.isEmpty {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        if let sid = sessionIDs[server.id] {
            request.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id")
        }
        request.httpBody = try JSONEncoder().encode(envelope)

        let resp = try await transport.data(for: request)
        guard (200...299).contains(resp.statusCode) else {
            throw FostaAPIError.classifyHTTP(
                statusCode: resp.statusCode,
                body: resp.data,
                headers: resp.headers,
                requestURL: url,
                requestedModelID: nil
            )
        }

        for (hk, hv) in resp.headers {
            if String(describing: hk).lowercased() == "mcp-session-id" {
                sessionIDs[server.id] = String(describing: hv)
            }
        }

        // Handle JSON or SSE-wrapped JSON-RPC response
        let rawText = String(data: resp.data, encoding: .utf8) ?? ""
        let jsonText: String
        if rawText.contains("data:") {
            var sse = SSEParser()
            let events = sse.feed(resp.data) + sse.finish()
            jsonText = events.last?.data ?? rawText
        } else {
            jsonText = rawText
        }

        let decoded = try JSONValue.parse(from: jsonText)
        if let errObj = decoded["error"] {
            let msg = errObj["message"]?.stringValue ?? errObj.prettyJSONString()
            throw FostaAPIError.badRequest(message: "MCP RPC error (\(method)): \(msg)", rawCode: "mcp_error")
        }
        return decoded["result"] ?? .object([:])
    }
}

public struct MCPBridgedTool: FostaTool {
    public let descriptor: MCPDiscoveredTool
    public let server: MCPServerConfig
    private let client: MCPClient

    public var name: String { "mcp_\(descriptor.name)" }
    public var displayName: String { "\(descriptor.serverName): \(descriptor.name)" }
    public var description: String { descriptor.description }
    public var isDestructiveOrExternalWrite: Bool { true }
    public var parametersSchema: JSONValue { descriptor.inputSchema }

    public init(descriptor: MCPDiscoveredTool, server: MCPServerConfig, client: MCPClient) {
        self.descriptor = descriptor
        self.server = server
        self.client = client
    }

    public func execute(arguments: JSONValue) async throws -> ToolExecutionResult {
        let output = try await client.callTool(server: server, toolName: descriptor.name, arguments: arguments)
        let safe = PromptInjectionGuard.sanitizeExternalContent(output, source: "mcp:\(descriptor.serverName)/\(descriptor.name)")
        return ToolExecutionResult(
            toolName: name,
            isSuccess: true,
            output: safe.wrappedContent,
            isUntrustedExternalData: true
        )
    }
}
