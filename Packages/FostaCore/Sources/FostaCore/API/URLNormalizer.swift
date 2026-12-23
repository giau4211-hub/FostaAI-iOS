import Foundation

/// Normalizes custom Base URLs without ever duplicating `/v1` or mangling custom versioned paths.
public enum URLNormalizer {

    /// Resolves an endpoint URL from a user-provided `baseURL` and target API protocol.
    ///
    /// Rules:
    /// 1. Never blindly append `/v1` if `/v1`, `/v1beta`, `/v2`, `/v3`, `/api/v...` already exists in the path.
    /// 2. If the user pasted a full endpoint URL (already ending in `/chat/completions`, `/responses`, `/messages`), preserve it verbatim.
    /// 3. If the user provided a bare host (e.g. `https://api.example.com`), append `/v1/<endpoint>` unless `preserveBarePath` is true.
    public static func resolveEndpointURL(
        baseURL: String,
        protocolType: APIProtocolType,
        appendV1IfBareHost: Bool = true
    ) throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = URL(string: trimmed), parsed.scheme != nil, parsed.host != nil else {
            throw FostaAPIError.invalidConfiguration(message: "Base URL không hợp lệ: '\(baseURL)'")
        }

        let cleanPath = parsed.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let suffix = protocolType.defaultEndpointSuffix

        // Already points directly to the target endpoint
        if cleanPath.hasSuffix(suffix) ||
            cleanPath.hasSuffix("chat/completions") ||
            cleanPath.hasSuffix("responses") ||
            cleanPath.hasSuffix("messages") {
            return parsed
        }

        guard var components = URLComponents(url: parsed, resolvingAgainstBaseURL: false) else {
            throw FostaAPIError.invalidConfiguration(message: "Không thể phân tích URL: '\(baseURL)'")
        }

        if cleanPath.isEmpty {
            components.path = appendV1IfBareHost ? "/v1/\(suffix)" : "/\(suffix)"
        } else {
            // Preserve the user's existing path prefix (whether /v1, /v2, /openai/v1, /custom/proxy, etc.)
            // Never inject an extra /v1!
            components.path = "/\(cleanPath)/\(suffix)"
        }

        guard let finalURL = components.url else {
            throw FostaAPIError.invalidConfiguration(message: "Không thể tạo endpoint URL từ '\(baseURL)'")
        }
        return finalURL
    }

    /// Resolves the `/models` discovery endpoint without duplicating `/v1`.
    public static func resolveModelsURL(baseURL: String) throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = URL(string: trimmed), parsed.scheme != nil, parsed.host != nil else {
            throw FostaAPIError.invalidConfiguration(message: "Base URL không hợp lệ: '\(baseURL)'")
        }

        var cleanPath = parsed.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        // Strip known inference leaf paths if user pasted a full chat/responses/messages endpoint
        for leaf in ["chat/completions", "responses", "messages", "models"] {
            if cleanPath == leaf {
                cleanPath = ""
            } else if cleanPath.hasSuffix("/\(leaf)") {
                cleanPath = String(cleanPath.dropLast(leaf.count + 1))
            }
        }

        guard var components = URLComponents(url: parsed, resolvingAgainstBaseURL: false) else {
            throw FostaAPIError.invalidConfiguration(message: "Không thể phân tích URL: '\(baseURL)'")
        }

        if cleanPath.isEmpty {
            components.path = "/v1/models"
        } else {
            components.path = "/\(cleanPath)/models"
        }

        guard let finalURL = components.url else {
            throw FostaAPIError.invalidConfiguration(message: "Không thể tạo URL danh sách model từ '\(baseURL)'")
        }
        return finalURL
    }

    /// Detects whether a URL already contains an API version segment such as `/v1`, `/v1beta`, `/v2`.
    public static func containsVersionSegment(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString) else { return false }
        let segments = url.path.split(separator: "/").map(String.init)
        return segments.contains { seg in
            guard seg.first == "v" || seg.first == "V" else { return false }
            let rest = seg.dropFirst()
            return rest.first?.isNumber == true
        }
    }
}
