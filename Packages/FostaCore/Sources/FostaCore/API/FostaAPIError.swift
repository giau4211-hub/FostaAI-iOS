import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum FostaErrorCategory: String, Codable, Sendable {
    case apiKey
    case endpoint
    case model
    case rateLimitOrQuota
    case contextLength
    case network
    case server
    case badRequest
    case streaming
    case cancelled
    case security
    case unknown
}

/// Comprehensive, accurately categorized API & network error taxonomy for Fosta AI.
public enum FostaAPIError: Error, LocalizedError, Equatable, Sendable {
    case badRequest(message: String, rawCode: String?)                  // HTTP 400
    case unauthorized(message: String)                                   // HTTP 401
    case forbidden(message: String)                                      // HTTP 403
    case endpointNotFound(url: String, message: String)                  // HTTP 404
    case rateLimited(message: String, retryAfterSeconds: TimeInterval?)  // HTTP 429
    case serverError(statusCode: Int, message: String)                   // HTTP 500-599
    case networkConnectionLost(underlyingCode: Int, message: String)     // URLError -1005
    case timeout(message: String)                                        // URLError -1001
    case networkUnavailable(message: String)                             // URLError -1009 / DNS
    case invalidModel(modelID: String, message: String)                  // Invalid/unknown model
    case streamingInterrupted(partialText: String, reason: String)       // Mid-stream disconnect
    case contextLengthExceeded(message: String)                          // Prompt/context overflow
    case invalidConfiguration(message: String)
    case decodingFailure(message: String)
    case securityBlocked(message: String)
    case cancelled

    public var category: FostaErrorCategory {
        switch self {
        case .unauthorized, .forbidden:
            return .apiKey
        case .endpointNotFound, .invalidConfiguration:
            return .endpoint
        case .invalidModel:
            return .model
        case .rateLimited:
            return .rateLimitOrQuota
        case .contextLengthExceeded:
            return .contextLength
        case .networkConnectionLost, .timeout, .networkUnavailable:
            return .network
        case .serverError:
            return .server
        case .badRequest, .decodingFailure:
            return .badRequest
        case .streamingInterrupted:
            return .streaming
        case .securityBlocked:
            return .security
        case .cancelled:
            return .cancelled
        }
    }

    public var isRetryable: Bool {
        switch self {
        case .rateLimited, .serverError, .networkConnectionLost, .timeout:
            return true
        default:
            return false
        }
    }

    public var retryAfterSeconds: TimeInterval? {
        if case .rateLimited(_, let retryAfter) = self {
            return retryAfter
        }
        return nil
    }

    public var errorDescription: String? {
        switch self {
        case .badRequest(let msg, let code):
            let suffix = code.map { " [\($0)]" } ?? ""
            return "Yêu cầu không hợp lệ (HTTP 400)\(suffix): \(msg)"
        case .unauthorized(let msg):
            return "Lỗi xác thực API Key (HTTP 401): \(msg). Vui lòng kiểm tra lại API Key của nhà cung cấp."
        case .forbidden(let msg):
            return "Không có quyền truy cập (HTTP 403): \(msg). Kiểm tra quyền của API Key hoặc gói dịch vụ."
        case .endpointNotFound(let url, let msg):
            return "Không tìm thấy Endpoint (HTTP 404) tại \(url): \(msg). Kiểm tra lại Base URL và giao thức API."
        case .rateLimited(let msg, let retryAfter):
            if let retryAfter {
                return "Vượt giới hạn tốc độ hoặc hạn mức (HTTP 429): \(msg). Thử lại sau \(Int(ceil(retryAfter))) giây."
            }
            return "Vượt giới hạn tốc độ hoặc hạn mức (HTTP 429): \(msg)."
        case .serverError(let code, let msg):
            return "Lỗi máy chủ nhà cung cấp (HTTP \(code)): \(msg)."
        case .networkConnectionLost(let code, let msg):
            return "Mất kết nối mạng đột ngột (URLError \(code)): \(msg)."
        case .timeout(let msg):
            return "Hết thời gian chờ phản hồi (Timeout): \(msg)."
        case .networkUnavailable(let msg):
            return "Không có kết nối mạng hoặc không thể phân giải máy chủ: \(msg)."
        case .invalidModel(let modelID, let msg):
            return "Model không hợp lệ hoặc không được hỗ trợ ('\(modelID)'): \(msg)."
        case .streamingInterrupted(_, let reason):
            return "Luồng phản hồi bị gián đoạn giữa chừng: \(reason)."
        case .contextLengthExceeded(let msg):
            return "Vượt quá độ dài ngữ cảnh (Context Length Exceeded): \(msg). Hãy bật tóm tắt/nén ngữ cảnh hoặc tạo cuộc trò chuyện mới."
        case .invalidConfiguration(let msg):
            return "Cấu hình API chưa hợp lệ: \(msg)"
        case .decodingFailure(let msg):
            return "Không thể phân tích dữ liệu phản hồi từ API: \(msg)"
        case .securityBlocked(let msg):
            return "Bị chặn bởi chính sách bảo mật: \(msg)"
        case .cancelled:
            return "Yêu cầu đã được người dùng hủy."
        }
    }

    // MARK: - Classification Helpers

    public static func classifyHTTP(
        statusCode: Int,
        body: Data,
        headers: [String: String] = [:],
        requestURL: URL?,
        requestedModelID: String?
    ) -> FostaAPIError {
        let parsed = parseProviderErrorPayload(body)
        let message = parsed.message.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: statusCode) : parsed.message
        let combinedLower = "\(parsed.code ?? "") \(parsed.type ?? "") \(message)".lowercased()

        // Detect Context Length Exceeded even when returned as 400 or 413
        if statusCode == 413 ||
            combinedLower.contains("context_length_exceeded") ||
            combinedLower.contains("maximum context length") ||
            combinedLower.contains("prompt is too long") ||
            combinedLower.contains("too many tokens") ||
            combinedLower.contains("exceeds the context window") ||
            combinedLower.contains("input is too long") {
            return .contextLengthExceeded(message: message)
        }

        // Detect Invalid Model even when provider returns 400 or 404
        if combinedLower.contains("model_not_found") ||
            combinedLower.contains("invalid_model") ||
            combinedLower.contains("does not exist") && combinedLower.contains("model") ||
            combinedLower.contains("unknown model") ||
            combinedLower.contains("unsupported model") ||
            (combinedLower.contains("model") && combinedLower.contains("not found")) {
            return .invalidModel(modelID: requestedModelID ?? "unknown", message: message)
        }

        switch statusCode {
        case 400:
            return .badRequest(message: message, rawCode: parsed.code)
        case 401:
            return .unauthorized(message: message)
        case 403:
            return .forbidden(message: message)
        case 404:
            return .endpointNotFound(url: requestURL?.absoluteString ?? "unknown", message: message)
        case 429:
            let retryAfter = extractRetryAfter(from: headers)
            return .rateLimited(message: message, retryAfterSeconds: retryAfter)
        case 500...599:
            return .serverError(statusCode: statusCode, message: message)
        default:
            return .badRequest(message: "HTTP \(statusCode): \(message)", rawCode: parsed.code)
        }
    }

    public static func classifyTransportError(_ error: Error) -> FostaAPIError {
        if let apiError = error as? FostaAPIError {
            return apiError
        }
        if error is CancellationError {
            return .cancelled
        }
        if let secError = error as? SecurityError {
            return .securityBlocked(message: secError.localizedDescription)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorCancelled:
                return .cancelled
            case NSURLErrorNetworkConnectionLost: // -1005
                return .networkConnectionLost(underlyingCode: nsError.code, message: nsError.localizedDescription)
            case NSURLErrorTimedOut: // -1001
                return .timeout(message: nsError.localizedDescription)
            case NSURLErrorNotConnectedToInternet, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed:
                return .networkUnavailable(message: nsError.localizedDescription)
            default:
                return .networkUnavailable(message: "URLError (\(nsError.code)): \(nsError.localizedDescription)")
            }
        }
        return .networkUnavailable(message: error.localizedDescription)
    }

    private struct ParsedProviderError {
        var message: String
        var code: String?
        var type: String?
    }

    private static func parseProviderErrorPayload(_ data: Data) -> ParsedProviderError {
        guard !data.isEmpty else {
            return ParsedProviderError(message: "", code: nil, type: nil)
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errObj = json["error"] as? [String: Any] {
                let message = (errObj["message"] as? String) ?? ""
                let code = (errObj["code"] as? String) ?? (errObj["code"].map { "\($0)" })
                let type = errObj["type"] as? String
                return ParsedProviderError(message: message, code: code, type: type)
            }
            if let errStr = json["error"] as? String {
                return ParsedProviderError(message: errStr, code: nil, type: nil)
            }
            if let message = json["message"] as? String {
                return ParsedProviderError(message: message, code: json["code"] as? String, type: json["type"] as? String)
            }
            if let detail = json["detail"] as? String {
                return ParsedProviderError(message: detail, code: nil, type: nil)
            }
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ParsedProviderError(message: String(raw.prefix(500)), code: nil, type: nil)
    }

    private static func extractRetryAfter(from headers: [String: String]) -> TimeInterval? {
        for (key, value) in headers {
            if key.lowercased() == "retry-after" {
                let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if let seconds = TimeInterval(raw) {
                    return max(0, seconds)
                }
            }
        }
        return nil
    }
}
