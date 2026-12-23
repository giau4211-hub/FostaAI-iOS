import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Tool Protocol & Permissions

public enum ToolPermissionPolicy: String, Codable, CaseIterable, Sendable {
    case allow = "allow"
    case ask = "ask"
    case deny = "deny"

    public var displayName: String {
        switch self {
        case .allow: return "Cho phép tự động"
        case .ask: return "Hỏi xác nhận"
        case .deny: return "Chặn"
        }
    }
}

public struct ToolExecutionResult: Codable, Hashable, Sendable {
    public var toolName: String
    public var isSuccess: Bool
    public var output: String
    public var generatedFilePath: String?
    public var isUntrustedExternalData: Bool

    public init(
        toolName: String,
        isSuccess: Bool,
        output: String,
        generatedFilePath: String? = nil,
        isUntrustedExternalData: Bool = false
    ) {
        self.toolName = toolName
        self.isSuccess = isSuccess
        self.output = output
        self.generatedFilePath = generatedFilePath
        self.isUntrustedExternalData = isUntrustedExternalData
    }
}

public protocol FostaTool: Sendable {
    var name: String { get }
    var displayName: String { get }
    var description: String { get }
    var isDestructiveOrExternalWrite: Bool { get }
    var parametersSchema: JSONValue { get }
    func execute(arguments: JSONValue) async throws -> ToolExecutionResult
}

public extension FostaTool {
    var spec: ToolDefinitionSpec {
        ToolDefinitionSpec(name: name, description: description, parametersSchema: parametersSchema)
    }
}

// MARK: - External Service Configurations

public enum WebSearchProviderType: String, Codable, CaseIterable, Sendable, Identifiable {
    case searxng = "searxng"
    case tavily = "tavily"
    case brave = "brave"
    case serper = "serper"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .searxng: return "SearXNG (Self-hosted)"
        case .tavily: return "Tavily Search API"
        case .brave: return "Brave Search API"
        case .serper: return "Serper.dev (Google)"
        }
    }
}

public struct WebSearchConfig: Codable, Hashable, Sendable {
    public var provider: WebSearchProviderType
    public var endpointURL: String
    public var isEnabled: Bool

    public init(provider: WebSearchProviderType = .tavily, endpointURL: String = "https://api.tavily.com/search", isEnabled: Bool = false) {
        self.provider = provider
        self.endpointURL = endpointURL
        self.isEnabled = isEnabled
    }
}

public struct CustomRESTToolConfig: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var description: String
    public var urlTemplate: String
    public var httpMethod: String
    public var headers: [String: String]
    public var isEnabled: Bool
    public var isWriteAction: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        description: String,
        urlTemplate: String,
        httpMethod: String = "GET",
        headers: [String: String] = [:],
        isEnabled: Bool = true,
        isWriteAction: Bool = false
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.urlTemplate = urlTemplate
        self.httpMethod = httpMethod
        self.headers = headers
        self.isEnabled = isEnabled
        self.isWriteAction = isWriteAction
    }
}

// MARK: - Built-In Safe Calculator (Recursive Descent Parser)

public struct CalculatorTool: FostaTool {
    public let name = "calculator"
    public let displayName = "Máy tính biểu thức"
    public let description = "Evaluate mathematical expressions accurately (+, -, *, /, ^, parentheses, sqrt, sin, cos, tan, log, ln, exp, abs, round, floor, ceil, pi, e)."
    public let isDestructiveOrExternalWrite = false
    public let parametersSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "expression": .object([
                "type": .string("string"),
                "description": .string("Mathematical expression to evaluate, e.g. '(12.5 * 4) + sqrt(144)'")
            ])
        ]),
        "required": .array([.string("expression")])
    ])

    public init() {}

    public func execute(arguments: JSONValue) async throws -> ToolExecutionResult {
        guard let expr = arguments["expression"]?.stringValue, !expr.trimmingCharacters(in: .whitespaces).isEmpty else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "Thiếu tham số 'expression'.")
        }
        do {
            let value = try MathExpressionEvaluator.evaluate(expr)
            let formatted = value.truncatingRemainder(dividingBy: 1) == 0 && abs(value) < 1e15
                ? String(format: "%.0f", value)
                : String(format: "%.10g", value)
            return ToolExecutionResult(toolName: name, isSuccess: true, output: "\(expr) = \(formatted)")
        } catch {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "Lỗi biểu thức toán học: \(error.localizedDescription)")
        }
    }
}

public enum MathExpressionEvaluator {
    enum EvalError: Error, LocalizedError {
        case invalidSyntax(String)
        case divisionByZero
        case domainError(String)

        var errorDescription: String? {
            switch self {
            case .invalidSyntax(let s): return "Cú pháp không hợp lệ tại '\(s)'"
            case .divisionByZero: return "Không thể chia cho 0"
            case .domainError(let s): return "Lỗi miền xác định: \(s)"
            }
        }
    }

    private enum Token {
        case number(Double)
        case identifier(String)
        case op(Character)
        case lparen
        case rparen
        case comma
    }

    public static func evaluate(_ input: String) throws -> Double {
        let tokens = try tokenize(input)
        var parser = Parser(tokens: tokens)
        let result = try parser.parseExpression()
        guard parser.isAtEnd else {
            throw EvalError.invalidSyntax("dư ký tự cuối biểu thức")
        }
        guard result.isFinite else {
            throw EvalError.domainError("Kết quả không hữu hạn (NaN/Infinity)")
        }
        return result
    }

    private static func tokenize(_ input: String) throws -> [Token] {
        var tokens: [Token] = []
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
                continue
            }
            if c.isNumber || c == "." {
                var numStr = ""
                while i < chars.count && (chars[i].isNumber || chars[i] == "." || chars[i] == "e" || chars[i] == "E") {
                    numStr.append(chars[i])
                    if (chars[i] == "e" || chars[i] == "E") && i + 1 < chars.count && (chars[i + 1] == "+" || chars[i + 1] == "-") {
                        i += 1
                        numStr.append(chars[i])
                    }
                    i += 1
                }
                guard let val = Double(numStr) else {
                    throw EvalError.invalidSyntax(numStr)
                }
                tokens.append(.number(val))
            } else if c.isLetter || c == "_" {
                var ident = ""
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    ident.append(chars[i])
                    i += 1
                }
                tokens.append(.identifier(ident.lowercased()))
            } else if "+-*/^%".contains(c) {
                tokens.append(.op(c))
                i += 1
            } else if c == "(" {
                tokens.append(.lparen)
                i += 1
            } else if c == ")" {
                tokens.append(.rparen)
                i += 1
            } else if c == "," {
                tokens.append(.comma)
                i += 1
            } else {
                throw EvalError.invalidSyntax(String(c))
            }
        }
        return tokens
    }

    private struct Parser {
        let tokens: [Token]
        var index: Int = 0

        var isAtEnd: Bool { index >= tokens.count }
        var current: Token? { isAtEnd ? nil : tokens[index] }

        mutating func parseExpression() throws -> Double {
            var left = try parseTerm()
            while let tok = current, case .op(let op) = tok, op == "+" || op == "-" {
                index += 1
                let right = try parseTerm()
                left = (op == "+") ? (left + right) : (left - right)
            }
            return left
        }

        mutating func parseTerm() throws -> Double {
            var left = try parsePower()
            while let tok = current, case .op(let op) = tok, op == "*" || op == "/" || op == "%" {
                index += 1
                let right = try parsePower()
                if op == "*" {
                    left *= right
                } else if op == "/" {
                    guard right != 0 else { throw EvalError.divisionByZero }
                    left /= right
                } else {
                    guard right != 0 else { throw EvalError.divisionByZero }
                    left = left.truncatingRemainder(dividingBy: right)
                }
            }
            return left
        }

        mutating func parsePower() throws -> Double {
            let base = try parseUnary()
            if let tok = current, case .op("^") = tok {
                index += 1
                let exp = try parsePower()
                return pow(base, exp)
            }
            return base
        }

        mutating func parseUnary() throws -> Double {
            if let tok = current, case .op(let op) = tok, op == "+" || op == "-" {
                index += 1
                let val = try parseUnary()
                return op == "-" ? -val : val
            }
            return try parsePrimary()
        }

        mutating func parsePrimary() throws -> Double {
            guard let tok = current else {
                throw EvalError.invalidSyntax("thiếu toán hạng")
            }
            switch tok {
            case .number(let val):
                index += 1
                return val
            case .lparen:
                index += 1
                let val = try parseExpression()
                guard case .rparen = current else {
                    throw EvalError.invalidSyntax("thiếu dấu ')'")
                }
                index += 1
                return val
            case .identifier(let ident):
                index += 1
                if ident == "pi" { return Double.pi }
                if ident == "e" { return M_E }
                guard case .lparen = current else {
                    throw EvalError.invalidSyntax(ident)
                }
                index += 1
                var args: [Double] = []
                if case .rparen = current {
                    index += 1
                } else {
                    while true {
                        args.append(try parseExpression())
                        if case .comma = current {
                            index += 1
                        } else if case .rparen = current {
                            index += 1
                            break
                        } else {
                            throw EvalError.invalidSyntax("tham số hàm \(ident)")
                        }
                    }
                }
                return try applyFunction(ident, args: args)
            default:
                throw EvalError.invalidSyntax("token không hợp lệ")
            }
        }

        private func applyFunction(_ name: String, args: [Double]) throws -> Double {
            switch (name, args.count) {
            case ("sqrt", 1):
                guard args[0] >= 0 else { throw EvalError.domainError("sqrt(\(args[0]))") }
                return sqrt(args[0])
            case ("abs", 1): return abs(args[0])
            case ("sin", 1): return sin(args[0])
            case ("cos", 1): return cos(args[0])
            case ("tan", 1): return tan(args[0])
            case ("ln", 1):
                guard args[0] > 0 else { throw EvalError.domainError("ln(\(args[0]))") }
                return log(args[0])
            case ("log", 1), ("log10", 1):
                guard args[0] > 0 else { throw EvalError.domainError("log(\(args[0]))") }
                return log10(args[0])
            case ("exp", 1): return exp(args[0])
            case ("round", 1): return round(args[0])
            case ("floor", 1): return floor(args[0])
            case ("ceil", 1): return ceil(args[0])
            case ("pow", 2): return pow(args[0], args[1])
            case ("min", 2): return min(args[0], args[1])
            case ("max", 2): return max(args[0], args[1])
            default:
                throw EvalError.invalidSyntax("hàm không hỗ trợ: \(name)(\(args.count) tham số)")
            }
        }
    }
}

// MARK: - Web Page Reader Tool

public struct WebPageReaderTool: FostaTool {
    public let name = "web_page_reader"
    public let displayName = "Đọc trang web"
    public let description = "Fetch a public HTTP/HTTPS web page and extract readable text content."
    public let isDestructiveOrExternalWrite = false
    public let parametersSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "url": .object(["type": .string("string"), "description": .string("HTTP or HTTPS URL to fetch")]),
            "max_chars": .object(["type": .string("integer"), "description": .string("Max characters to return (default 8000)")])
        ]),
        "required": .array([.string("url")])
    ])

    private let transport: HTTPTransporting

    public init(transport: HTTPTransporting = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    public func execute(arguments: JSONValue) async throws -> ToolExecutionResult {
        guard let urlStr = arguments["url"]?.stringValue,
              let url = URL(string: urlStr),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "URL không hợp lệ (chỉ hỗ trợ http/https).")
        }
        let maxChars = min(20_000, max(500, arguments["max_chars"]?.intValue ?? 8_000))
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("FostaAI-iOS/1.0 (WebReader)", forHTTPHeaderField: "User-Agent")

        let resp = try await transport.data(for: request)
        guard (200...299).contains(resp.statusCode) else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "Không thể tải trang web (HTTP \(resp.statusCode)).")
        }
        let raw = String(data: resp.data, encoding: .utf8) ?? String(data: resp.data, encoding: .isoLatin1) ?? ""
        let text = Self.extractReadableText(from: raw)
        let clipped = String(text.prefix(maxChars))
        let safe = PromptInjectionGuard.sanitizeExternalContent(clipped, source: "web:\(url.host ?? urlStr)")
        return ToolExecutionResult(
            toolName: name,
            isSuccess: true,
            output: "URL: \(urlStr)\n\(safe.wrappedContent)",
            isUntrustedExternalData: true
        )
    }

    private static func extractReadableText(from html: String) -> String {
        var cleaned = html
        for tag in ["script", "style", "noscript", "svg"] {
            if let regex = try? NSRegularExpression(pattern: "<\(tag)[^>]*>.*?</\(tag)>", options: [.caseInsensitive, .dotMatchesLineSeparators]) {
                let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: " ")
            }
        }
        cleaned = cleaned
            .replacingOccurrences(of: "</(p|div|li|h[1-6]|br|tr)>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        let lines = cleaned.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Web Search Tool (Configurable Provider)

public struct WebSearchTool: FostaTool {
    public let name = "web_search"
    public let displayName = "Tìm kiếm Web"
    public let description = "Search the web using the user's configured search provider (Tavily, Brave, Serper, or SearXNG)."
    public let isDestructiveOrExternalWrite = false
    public let parametersSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "query": .object(["type": .string("string"), "description": .string("Search query")]),
            "max_results": .object(["type": .string("integer"), "description": .string("Maximum results (1-10)")])
        ]),
        "required": .array([.string("query")])
    ])

    private let configProvider: @Sendable () async -> WebSearchConfig
    private let security: SecurityManager
    private let transport: HTTPTransporting

    public init(
        configProvider: @escaping @Sendable () async -> WebSearchConfig,
        security: SecurityManager,
        transport: HTTPTransporting = URLSessionHTTPTransport()
    ) {
        self.configProvider = configProvider
        self.security = security
        self.transport = transport
    }

    public func execute(arguments: JSONValue) async throws -> ToolExecutionResult {
        guard let query = arguments["query"]?.stringValue, !query.isEmpty else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "Thiếu từ khóa 'query'.")
        }
        let maxResults = min(10, max(1, arguments["max_results"]?.intValue ?? 5))
        let config = await configProvider()

        guard config.isEnabled, !config.endpointURL.isEmpty else {
            return ToolExecutionResult(
                toolName: name,
                isSuccess: false,
                output: "Web Search chưa được cấu hình. Vào mục Tools & Skills → Web Search để cấu hình Tavily, Brave, Serper hoặc SearXNG."
            )
        }

        let apiKey = try await security.toolSecret(forKey: "web_search_api_key") ?? ""
        var request: URLRequest

        switch config.provider {
        case .searxng:
            guard var comps = URLComponents(string: config.endpointURL) else {
                return ToolExecutionResult(toolName: name, isSuccess: false, output: "URL SearXNG không hợp lệ.")
            }
            var items = comps.queryItems ?? []
            items.append(URLQueryItem(name: "q", value: query))
            items.append(URLQueryItem(name: "format", value: "json"))
            comps.queryItems = items
            guard let url = comps.url else {
                return ToolExecutionResult(toolName: name, isSuccess: false, output: "Không tạo được URL SearXNG.")
            }
            request = URLRequest(url: url)
            request.httpMethod = "GET"

        case .tavily:
            guard !apiKey.isEmpty, let url = URL(string: config.endpointURL) else {
                return ToolExecutionResult(toolName: name, isSuccess: false, output: "Thiếu Tavily API Key.")
            }
            request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "api_key": apiKey,
                "query": query,
                "max_results": maxResults
            ])

        case .brave:
            guard !apiKey.isEmpty, var comps = URLComponents(string: config.endpointURL) else {
                return ToolExecutionResult(toolName: name, isSuccess: false, output: "Thiếu Brave Search API Key.")
            }
            comps.queryItems = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "count", value: "\(maxResults)")
            ]
            guard let url = comps.url else {
                return ToolExecutionResult(toolName: name, isSuccess: false, output: "URL Brave Search không hợp lệ.")
            }
            request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue(apiKey, forHTTPHeaderField: "X-Subscription-Token")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

        case .serper:
            guard !apiKey.isEmpty, let url = URL(string: config.endpointURL) else {
                return ToolExecutionResult(toolName: name, isSuccess: false, output: "Thiếu Serper API Key.")
            }
            request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue(apiKey, forHTTPHeaderField: "X-API-KEY")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["q": query, "num": maxResults])
        }

        request.timeoutInterval = 20
        let resp = try await transport.data(for: request)
        guard (200...299).contains(resp.statusCode) else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "Tìm kiếm thất bại (HTTP \(resp.statusCode)).")
        }

        let formatted = formatSearchResults(data: resp.data, maxResults: maxResults)
        let safe = PromptInjectionGuard.sanitizeExternalContent(formatted, source: "web_search:\(config.provider.rawValue)")
        return ToolExecutionResult(toolName: name, isSuccess: true, output: safe.wrappedContent, isUntrustedExternalData: true)
    }

    private func formatSearchResults(data: Data, maxResults: Int) -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return String(data: data, encoding: .utf8) ?? "Không có kết quả."
        }
        var items: [[String: Any]] = []
        if let arr = root["results"] as? [[String: Any]] {
            items = arr
        } else if let arr = root["organic"] as? [[String: Any]] {
            items = arr
        } else if let web = root["web"] as? [String: Any], let arr = web["results"] as? [[String: Any]] {
            items = arr
        }
        guard !items.isEmpty else { return "Không tìm thấy kết quả phù hợp." }
        return items.prefix(maxResults).enumerated().map { idx, item in
            let title = (item["title"] as? String) ?? "(No title)"
            let url = (item["url"] as? String) ?? (item["link"] as? String) ?? ""
            let snippet = (item["content"] as? String) ?? (item["snippet"] as? String) ?? (item["description"] as? String) ?? ""
            return "\(idx + 1). \(title)\n   URL: \(url)\n   \(snippet)"
        }.joined(separator: "\n\n")
    }
}

// MARK: - File Reader, File Generator, Knowledge Base & Data Analysis Tools

public struct FileReaderTool: FostaTool {
    public let name = "file_reader"
    public let displayName = "Đọc tài liệu đã nhập"
    public let description = "Search and read indexed user documents with exact file and page/line citations."
    public let isDestructiveOrExternalWrite = false
    public let parametersSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "query": .object(["type": .string("string"), "description": .string("Search query or topic to read from documents")]),
            "document_id": .object(["type": .string("string"), "description": .string("Optional UUID of a specific document")])
        ]),
        "required": .array([.string("query")])
    ])

    private let fileEngine: FileIntelligenceEngine

    public init(fileEngine: FileIntelligenceEngine) {
        self.fileEngine = fileEngine
    }

    public func execute(arguments: JSONValue) async throws -> ToolExecutionResult {
        let query = arguments["query"]?.stringValue ?? ""
        let docFilter: [UUID]? = arguments["document_id"]?.stringValue.flatMap(UUID.init).map { [$0] }
        let hits = try await fileEngine.searchDocuments(query: query, documentIDs: docFilter, limit: 6)
        guard !hits.isEmpty else {
            let docs = try await fileEngine.allDocuments()
            let available = docs.map { "- \($0.filename) (\($0.id.uuidString)): \($0.summary)" }.joined(separator: "\n")
            return ToolExecutionResult(
                toolName: name,
                isSuccess: true,
                output: available.isEmpty ? "Chưa có tài liệu nào được nhập." : "Không tìm thấy đoạn khớp trực tiếp. Tài liệu hiện có:\n\(available)"
            )
        }
        let body = hits.map { "\($0.citation)\n\($0.chunk.content)" }.joined(separator: "\n\n---\n\n")
        let safe = PromptInjectionGuard.sanitizeExternalContent(body, source: "indexed_documents")
        return ToolExecutionResult(toolName: name, isSuccess: true, output: safe.wrappedContent, isUntrustedExternalData: true)
    }
}

public struct FileGeneratorTool: FostaTool {
    public let name = "file_generator"
    public let displayName = "Tạo tệp đầu ra"
    public let description = "Generate a new text, markdown, CSV, JSON, HTML, or source code file inside the sandboxed Fosta output folder."
    public let isDestructiveOrExternalWrite = true
    public let parametersSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "filename": .object(["type": .string("string"), "description": .string("Relative filename, e.g. report.md or data.csv")]),
            "content": .object(["type": .string("string"), "description": .string("Full file contents")])
        ]),
        "required": .array([.string("filename"), .string("content")])
    ])

    private let outputDirectory: URL

    public init(outputDirectory: URL) {
        self.outputDirectory = outputDirectory
    }

    public func execute(arguments: JSONValue) async throws -> ToolExecutionResult {
        guard let filename = arguments["filename"]?.stringValue,
              let content = arguments["content"]?.stringValue else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "Thiếu 'filename' hoặc 'content'.")
        }
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let targetURL = try PromptInjectionGuard.validateSandboxedPath(relativePath: filename, rootDirectory: outputDirectory)
        try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: targetURL, atomically: true, encoding: .utf8)
        return ToolExecutionResult(
            toolName: name,
            isSuccess: true,
            output: "Đã tạo tệp '\(filename)' (\(content.utf8.count) bytes) tại \(targetURL.lastPathComponent).",
            generatedFilePath: targetURL.path
        )
    }
}

public struct DataAnalysisTool: FostaTool {
    public let name = "data_analysis"
    public let displayName = "Phân tích dữ liệu CSV/JSON"
    public let description = "Compute descriptive statistics (count, min, max, mean, median, stddev) and group-by aggregations on CSV or JSON tabular data."
    public let isDestructiveOrExternalWrite = false
    public let parametersSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "csv_text": .object(["type": .string("string"), "description": .string("Raw CSV text with header row")]),
            "numeric_column": .object(["type": .string("string"), "description": .string("Optional numeric column name to analyze")]),
            "group_by_column": .object(["type": .string("string"), "description": .string("Optional categorical column to group by")])
        ]),
        "required": .array([.string("csv_text")])
    ])

    public init() {}

    public func execute(arguments: JSONValue) async throws -> ToolExecutionResult {
        guard let csvText = arguments["csv_text"]?.stringValue else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "Thiếu tham số 'csv_text'.")
        }
        let lines = csvText.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 2 else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "Dữ liệu CSV cần ít nhất 1 dòng tiêu đề và 1 dòng dữ liệu.")
        }
        let headers = lines[0].split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
        }
        let rows = lines.dropFirst().map { line in
            line.split(separator: ",", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            }
        }

        var report = ["Tổng số dòng: \(rows.count), Số cột: \(headers.count) [\(headers.joined(separator: ", "))]"]

        let targetCols: [Int]
        if let colName = arguments["numeric_column"]?.stringValue,
           let idx = headers.firstIndex(where: { $0.caseInsensitiveCompare(colName) == .orderedSame }) {
            targetCols = [idx]
        } else {
            targetCols = Array(headers.indices)
        }

        for colIdx in targetCols {
            let nums = rows.compactMap { row -> Double? in
                guard colIdx < row.count else { return nil }
                return Double(row[colIdx])
            }
            guard !nums.isEmpty else { continue }
            let sorted = nums.sorted()
            let sum = nums.reduce(0, +)
            let mean = sum / Double(nums.count)
            let median = sorted.count % 2 == 0
                ? (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2.0
                : sorted[sorted.count / 2]
            let variance = nums.reduce(0.0) { $0 + pow($1 - mean, 2) } / Double(nums.count)
            let stddev = sqrt(variance)
            report.append(String(
                format: "Cột '%@': n=%d, sum=%.4g, min=%.4g, max=%.4g, mean=%.4g, median=%.4g, stddev=%.4g",
                headers[colIdx], nums.count, sum, sorted.first ?? 0, sorted.last ?? 0, mean, median, stddev
            ))
        }

        if let groupCol = arguments["group_by_column"]?.stringValue,
           let gIdx = headers.firstIndex(where: { $0.caseInsensitiveCompare(groupCol) == .orderedSame }) {
            var counts: [String: Int] = [:]
            for row in rows where gIdx < row.count {
                counts[row[gIdx], default: 0] += 1
            }
            let summary = counts.sorted { $0.value > $1.value }.prefix(15)
                .map { "\($0.key): \($0.value)" }.joined(separator: ", ")
            report.append("Nhóm theo '\(headers[gIdx])': \(summary)")
        }

        return ToolExecutionResult(toolName: name, isSuccess: true, output: report.joined(separator: "\n"))
    }
}

public struct KnowledgeBaseTool: FostaTool {
    public let name = "knowledge_base"
    public let displayName = "Truy vấn bộ nhớ & tri thức"
    public let description = "Search Fosta AI long-term memory, user preferences, project notes, and indexed documents."
    public let isDestructiveOrExternalWrite = false
    public let parametersSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "query": .object(["type": .string("string"), "description": .string("Topic or question to retrieve from memory and documents")])
        ]),
        "required": .array([.string("query")])
    ])

    private let memoryEngine: MemoryEngine
    private let fileEngine: FileIntelligenceEngine

    public init(memoryEngine: MemoryEngine, fileEngine: FileIntelligenceEngine) {
        self.memoryEngine = memoryEngine
        self.fileEngine = fileEngine
    }

    public func execute(arguments: JSONValue) async throws -> ToolExecutionResult {
        guard let query = arguments["query"]?.stringValue, !query.isEmpty else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "Thiếu 'query'.")
        }
        let memories = try await memoryEngine.retrieveRelevantMemories(for: query, limit: 5)
        let docs = try await fileEngine.searchDocuments(query: query, limit: 4)

        var lines: [String] = []
        if !memories.isEmpty {
            lines.append("### Bộ nhớ liên quan")
            for m in memories {
                lines.append("- [\(m.item.scope.displayName)] \(m.item.title): \(m.item.content)")
            }
        }
        if !docs.isEmpty {
            lines.append("### Tài liệu liên quan")
            for d in docs {
                lines.append("\(d.citation)\n\(d.chunk.content)")
            }
        }
        if lines.isEmpty {
            return ToolExecutionResult(toolName: name, isSuccess: true, output: "Không tìm thấy mục tri thức liên quan cho '\(query)'.")
        }
        return ToolExecutionResult(toolName: name, isSuccess: true, output: lines.joined(separator: "\n\n"))
    }
}

// MARK: - GitHub REST API Integration Tool

public struct GitHubIntegrationTool: FostaTool {
    public let name = "github_integration"
    public let displayName = "GitHub Integration"
    public let description = "Interact with GitHub repositories using user's configured Personal Access Token (actions: list_repos, get_file, list_issues, create_issue)."
    public let isDestructiveOrExternalWrite = true
    public let parametersSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "action": .object(["type": .string("string"), "enum": .array([.string("list_repos"), .string("get_file"), .string("list_issues"), .string("create_issue")])]),
            "owner": .object(["type": .string("string")]),
            "repo": .object(["type": .string("string")]),
            "path": .object(["type": .string("string")]),
            "title": .object(["type": .string("string")]),
            "body": .object(["type": .string("string")])
        ]),
        "required": .array([.string("action")])
    ])

    private let security: SecurityManager
    private let transport: HTTPTransporting

    public init(security: SecurityManager, transport: HTTPTransporting = URLSessionHTTPTransport()) {
        self.security = security
        self.transport = transport
    }

    public func execute(arguments: JSONValue) async throws -> ToolExecutionResult {
        guard let token = try await security.toolSecret(forKey: "github_pat"), !token.isEmpty else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "Chưa cấu hình GitHub Personal Access Token trong Tools & Skills → GitHub.")
        }
        let action = arguments["action"]?.stringValue ?? ""
        let owner = arguments["owner"]?.stringValue ?? ""
        let repo = arguments["repo"]?.stringValue ?? ""

        let urlString: String
        var method = "GET"
        var bodyData: Data?

        switch action {
        case "list_repos":
            urlString = "https://api.github.com/user/repos?per_page=20&sort=updated"
        case "get_file":
            guard !owner.isEmpty, !repo.isEmpty, let path = arguments["path"]?.stringValue else {
                return ToolExecutionResult(toolName: name, isSuccess: false, output: "Cần owner, repo và path cho get_file.")
            }
            urlString = "https://api.github.com/repos/\(owner)/\(repo)/contents/\(path)"
        case "list_issues":
            guard !owner.isEmpty, !repo.isEmpty else {
                return ToolExecutionResult(toolName: name, isSuccess: false, output: "Cần owner và repo cho list_issues.")
            }
            urlString = "https://api.github.com/repos/\(owner)/\(repo)/issues?per_page=15"
        case "create_issue":
            guard !owner.isEmpty, !repo.isEmpty, let title = arguments["title"]?.stringValue else {
                return ToolExecutionResult(toolName: name, isSuccess: false, output: "Cần owner, repo và title cho create_issue.")
            }
            urlString = "https://api.github.com/repos/\(owner)/\(repo)/issues"
            method = "POST"
            bodyData = try JSONSerialization.data(withJSONObject: [
                "title": title,
                "body": arguments["body"]?.stringValue ?? ""
            ])
        default:
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "Hành động GitHub không hợp lệ: \(action)")
        }

        guard let url = URL(string: urlString) else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "URL GitHub không hợp lệ.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = bodyData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("FostaAI-iOS/1.0", forHTTPHeaderField: "User-Agent")

        let resp = try await transport.data(for: request)
        guard (200...299).contains(resp.statusCode) else {
            let errText = String(data: resp.data, encoding: .utf8) ?? ""
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "GitHub API lỗi HTTP \(resp.statusCode): \(String(errText.prefix(400)))")
        }

        let rawOut = String(data: resp.data, encoding: .utf8) ?? ""
        let safe = PromptInjectionGuard.sanitizeExternalContent(String(rawOut.prefix(8000)), source: "github:\(owner)/\(repo)")
        return ToolExecutionResult(toolName: name, isSuccess: true, output: safe.wrappedContent, isUntrustedExternalData: true)
    }
}

// MARK: - Custom User-Defined REST API Tool

public struct CustomRESTEndpointTool: FostaTool {
    public let config: CustomRESTToolConfig
    private let transport: HTTPTransporting

    public var name: String { "custom_api_\(config.name.lowercased().replacingOccurrences(of: " ", with: "_"))" }
    public var displayName: String { config.name }
    public var description: String { config.description }
    public var isDestructiveOrExternalWrite: Bool { config.isWriteAction || config.httpMethod.uppercased() != "GET" }
    public var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "query_params": .object(["type": .string("object"), "description": .string("Optional query parameters")]),
                "json_body": .object(["type": .string("object"), "description": .string("Optional JSON request body")])
            ])
        ])
    }

    public init(config: CustomRESTToolConfig, transport: HTTPTransporting = URLSessionHTTPTransport()) {
        self.config = config
        self.transport = transport
    }

    public func execute(arguments: JSONValue) async throws -> ToolExecutionResult {
        guard var comps = URLComponents(string: config.urlTemplate) else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "URL Custom API không hợp lệ.")
        }
        if let qParams = arguments["query_params"]?.objectValue {
            var items = comps.queryItems ?? []
            for (k, v) in qParams {
                items.append(URLQueryItem(name: k, value: v.stringValue ?? v.prettyJSONString()))
            }
            comps.queryItems = items
        }
        guard let url = comps.url else {
            return ToolExecutionResult(toolName: name, isSuccess: false, output: "Không thể tạo URL yêu cầu.")
        }

        var request = URLRequest(url: url)
        request.httpMethod = config.httpMethod.uppercased()
        request.timeoutInterval = 25
        for (hk, hv) in config.headers {
            request.setValue(hv, forHTTPHeaderField: hk)
        }
        if let bodyVal = arguments["json_body"] {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(bodyVal)
        }

        let resp = try await transport.data(for: request)
        let text = String(data: resp.data, encoding: .utf8) ?? ""
        let safe = PromptInjectionGuard.sanitizeExternalContent(String(text.prefix(8000)), source: "custom_rest:\(url.host ?? config.name)")
        return ToolExecutionResult(
            toolName: name,
            isSuccess: (200...299).contains(resp.statusCode),
            output: "HTTP \(resp.statusCode)\n\(safe.wrappedContent)",
            isUntrustedExternalData: true
        )
    }
}

// MARK: - Tool Runtime Actor

public typealias ToolConfirmationHandler = @Sendable (_ toolName: String, _ argumentsJSON: String) async -> Bool

public actor ToolRuntime {
    private var tools: [String: any FostaTool] = [:]
    private var permissions: [String: ToolPermissionPolicy] = [:]
    private var enabledFlags: [String: Bool] = [:]
    private let security: SecurityManager

    public init(security: SecurityManager) {
        self.security = security
    }

    public func register(_ tool: any FostaTool, defaultPermission: ToolPermissionPolicy? = nil, enabled: Bool = true) {
        tools[tool.name] = tool
        if permissions[tool.name] == nil {
            permissions[tool.name] = defaultPermission ?? (tool.isDestructiveOrExternalWrite ? .ask : .allow)
        }
        if enabledFlags[tool.name] == nil {
            enabledFlags[tool.name] = enabled
        }
    }

    public func unregister(name: String) {
        tools.removeValue(forKey: name)
    }

    public func setPermission(_ policy: ToolPermissionPolicy, forTool name: String) {
        permissions[name] = policy
    }

    public func permission(forTool name: String) -> ToolPermissionPolicy {
        permissions[name] ?? .ask
    }

    public func setEnabled(_ enabled: Bool, forTool name: String) {
        enabledFlags[name] = enabled
    }

    public func isToolEnabled(_ name: String) -> Bool {
        enabledFlags[name] ?? true
    }

    public func listRegisteredTools() -> [(name: String, displayName: String, description: String, enabled: Bool, permission: ToolPermissionPolicy)] {
        tools.values.sorted { $0.name < $1.name }.map { tool in
            (
                tool.name,
                tool.displayName,
                tool.description,
                enabledFlags[tool.name] ?? true,
                permissions[tool.name] ?? (tool.isDestructiveOrExternalWrite ? .ask : .allow)
            )
        }
    }

    public func activeToolSpecs(allowedFilter: Set<String>? = nil) -> [ToolDefinitionSpec] {
        tools.values
            .filter { tool in
                let enabled = enabledFlags[tool.name] ?? true
                let policy = permissions[tool.name] ?? .allow
                let inFilter = allowedFilter?.contains(tool.name) ?? true
                return enabled && policy != .deny && inFilter
            }
            .sorted { $0.name < $1.name }
            .map { $0.spec }
    }

    public func executeToolCall(
        _ call: ToolCallRecord,
        confirmationHandler: ToolConfirmationHandler? = nil
    ) async -> ToolExecutionResult {
        guard let tool = tools[call.name] else {
            return ToolExecutionResult(toolName: call.name, isSuccess: false, output: "Công cụ '\(call.name)' chưa được đăng ký.")
        }
        guard enabledFlags[call.name] ?? true else {
            return ToolExecutionResult(toolName: call.name, isSuccess: false, output: "Công cụ '\(call.name)' đang bị tắt.")
        }
        let policy = permissions[call.name] ?? (tool.isDestructiveOrExternalWrite ? .ask : .allow)
        switch policy {
        case .deny:
            return ToolExecutionResult(toolName: call.name, isSuccess: false, output: "Quyền thực thi công cụ '\(call.name)' đã bị từ chối bởi người dùng.")
        case .ask:
            if let confirmationHandler {
                let approved = await confirmationHandler(call.name, call.argumentsJSON)
                guard approved else {
                    return ToolExecutionResult(toolName: call.name, isSuccess: false, output: "Người dùng đã từ chối xác nhận chạy công cụ '\(call.name)'.")
                }
            } else {
                return ToolExecutionResult(toolName: call.name, isSuccess: false, output: "Công cụ '\(call.name)' yêu cầu xác nhận người dùng trước khi thực thi.")
            }
        case .allow:
            break
        }

        let parsedArgs: JSONValue
        if call.argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parsedArgs = .object([:])
        } else if let parsed = try? JSONValue.parse(from: call.argumentsJSON) {
            parsedArgs = parsed
        } else {
            return ToolExecutionResult(toolName: call.name, isSuccess: false, output: "Tham số JSON không hợp lệ cho công cụ '\(call.name)'.")
        }

        do {
            let result = try await tool.execute(arguments: parsedArgs)
            await security.log(level: .info, category: "ToolRuntime", message: "Executed tool '\(call.name)' success=\(result.isSuccess)")
            return result
        } catch {
            await security.log(level: .error, category: "ToolRuntime", message: "Tool '\(call.name)' failed: \(error.localizedDescription)")
            return ToolExecutionResult(toolName: call.name, isSuccess: false, output: "Lỗi thực thi công cụ '\(call.name)': \(error.localizedDescription)")
        }
    }
}
