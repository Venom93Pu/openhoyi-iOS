import Foundation

/// HTTP error classification enforcing zero-byte reads for HTTP `!= 400` and bounded
/// (`<= 4,096 B`, JSON depth `<= 16`, `<= 2s`) closed-set classification for HTTP `400`.
/// Never exposes raw provider error text in `AiFailure`.
public enum AiHttpErrorPolicy {
    /// Maps any non-200, non-400 HTTP status WITHOUT reading a single byte of response body.
    public static func mapNon400Status(_ statusCode: Int) -> AiFailure {
        switch statusCode {
        case 300...399:
            return AiFailure(kind: .redirectBlocked, httpStatus: statusCode, isRetryablePreWrite: false)
        case 401, 403:
            return AiFailure(kind: .auth, httpStatus: statusCode, isRetryablePreWrite: false)
        case 402, 429:
            return AiFailure(kind: .rateLimit, httpStatus: statusCode, isRetryablePreWrite: false)
        default:
            return AiFailure(kind: .network, httpStatus: statusCode, isRetryablePreWrite: false)
        }
    }

    /// Classifies an HTTP 400 body (`<= 4,096 B`, nesting depth `<= 16`) across DeepSeek,
    /// OpenAI-compatible, Anthropic, and Gemini error JSON envelopes into closed-set enums.
    public static func classifyBadRequestBody(
        _ data: Data
    ) -> (reason: AiProviderReason, parameter: AiProviderParameter?) {
        guard !data.isEmpty,
              data.count <= AiChatPolicy.maxError400BodyBytes,
              withinMaxJsonDepth(data, maxDepth: AiChatPolicy.maxError400JsonDepth),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = parsed as? [String: Any] else {
            return (.unknown, nil)
        }

        // Extract candidate closed-set hint tokens from DeepSeek/OpenAI, Anthropic, or Gemini error objects.
        let errorObj = (root["error"] as? [String: Any]) ?? root
        let typeStr = (errorObj["type"] as? String)?.lowercased() ?? ""
        let codeStr = (errorObj["code"] as? String)?.lowercased() ?? ""
        let statusStr = (errorObj["status"] as? String)?.lowercased() ?? ""
        let paramStr = (errorObj["param"] as? String)?.lowercased() ?? ""
        let messageLower = (errorObj["message"] as? String)?.lowercased() ?? ""
        let combined = "\(typeStr) \(codeStr) \(statusStr) \(messageLower)"

        let parameter = classifyParameter(paramStr: paramStr, combined: combined)
        let reason = classifyReason(
            typeStr: typeStr,
            codeStr: codeStr,
            statusStr: statusStr,
            combined: combined
        )
        return (reason, parameter)
    }

    public static func makeBadRequestFailure(body: Data) -> AiFailure {
        let classified = classifyBadRequestBody(body)
        return AiFailure(
            kind: .badRequest,
            httpStatus: 400,
            providerReason: classified.reason,
            providerParameter: classified.parameter,
            isRetryablePreWrite: false
        )
    }

    /// Scans raw JSON bytes before deserialization to reject nesting deeper than `maxDepth`.
    public static func withinMaxJsonDepth(_ data: Data, maxDepth: Int) -> Bool {
        var depth = 0
        var inString = false
        var escaped = false

        for byte in data {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == 0x5C { // '\'
                    escaped = true
                } else if byte == 0x22 { // '"'
                    inString = false
                }
                continue
            }
            switch byte {
            case 0x22: // '"'
                inString = true
            case 0x7B, 0x5B: // '{' or '['
                depth += 1
                if depth > maxDepth {
                    return false
                }
            case 0x7D, 0x5D: // '}' or ']'
                depth -= 1
                if depth < 0 {
                    return false
                }
            default:
                break
            }
        }
        return !inString && depth == 0
    }

    private static func classifyParameter(paramStr: String, combined: String) -> AiProviderParameter? {
        if paramStr.contains("model") { return .model }
        if paramStr.contains("max_tokens")
            || paramStr.contains("max_completion_tokens")
            || paramStr.contains("max_output_tokens")
            || paramStr.contains("maxoutputtokens") {
            return .maxTokens
        }
        if paramStr.contains("thinking")
            || paramStr.contains("thinkinglevel")
            || paramStr.contains("thinkingbudget")
            || paramStr.contains("thinkingconfig")
            || paramStr.contains("thinking_level")
            || paramStr.contains("thinking_budget")
            || paramStr.contains("thinking_config")
            || paramStr.contains("reasoning_effort")
            || paramStr.contains("reasoning") {
            return .thinking
        }
        if paramStr.contains("image") { return .image }
        if paramStr.contains("tool") || paramStr.contains("function") { return .tools }
        if paramStr.contains("file") { return .file }
        if paramStr.contains("message")
            || paramStr.contains("content")
            || paramStr.contains("instructions")
            || paramStr == "input"
            || paramStr.hasPrefix("input[")
            || paramStr.hasPrefix("input.") {
            return .messages
        }
        if paramStr.contains("temperature") { return .temperature }
        if !paramStr.isEmpty { return .other }

        if combined.contains("max_tokens")
            || combined.contains("max_completion_tokens")
            || combined.contains("max_output_tokens")
            || combined.contains("maxoutputtokens") {
            return .maxTokens
        }
        if combined.contains("thinking")
            || combined.contains("thinkinglevel")
            || combined.contains("thinkingbudget")
            || combined.contains("thinkingconfig")
            || combined.contains("thinking_level")
            || combined.contains("thinking_budget")
            || combined.contains("thinking_config")
            || combined.contains("reasoning_effort") {
            return .thinking
        }
        if combined.contains("tool") || combined.contains("function_declaration") { return .tools }
        if combined.contains("image") || combined.contains("vision") { return .image }
        if combined.contains("temperature") { return .temperature }
        if combined.contains("reasoning") && !combined.contains("reasoning model") { return .thinking }
        if combined.contains("instructions") { return .messages }
        return nil
    }

    private static func classifyReason(
        typeStr: String,
        codeStr: String,
        statusStr: String,
        combined: String
    ) -> AiProviderReason {
        if codeStr.contains("context_length")
            || combined.contains("context length")
            || combined.contains("context_length_exceeded")
            || combined.contains("prompt is too long")
            || combined.contains("token count exceeds")
            || combined.contains("maximum context") {
            return .contextLengthExceeded
        }
        if codeStr.contains("model_not_found")
            || codeStr.contains("invalid_model")
            || codeStr.contains("unsupported_model")
            || combined.contains("invalid model")
            || combined.contains("unknown model")
            || combined.contains("unsupported model")
            || combined.contains("model not found")
            || combined.contains("not a chat model")
            || combined.contains("v1/responses")
            || (combined.contains("responses api") && combined.contains("chat/completions"))
            || (combined.contains("only supported in") && combined.contains("responses"))
            || (combined.contains("not supported") && combined.contains("chat/completions"))
            || (combined.contains("model")
                && (combined.contains("does not exist")
                    || combined.contains("do not have access")
                    || combined.contains("deprecated"))) {
            return .invalidModel
        }
        if codeStr.contains("content_policy")
            || combined.contains("content_filter")
            || combined.contains("safety")
            || combined.contains("policy violation")
            || combined.contains("prohibited") {
            return .contentPolicy
        }
        if combined.contains("unsupported media")
            || combined.contains("image") && (combined.contains("not support") || combined.contains("unsupported") || combined.contains("invalid"))
            || combined.contains("mime") && combined.contains("unsupported") {
            return .unsupportedMedia
        }
        if combined.contains("tool") && (combined.contains("schema") || combined.contains("invalid"))
            || combined.contains("function_declarations") {
            return .invalidToolSchema
        }
        if combined.contains("quota")
            || combined.contains("insufficient")
            || combined.contains("credit")
            || combined.contains("billing") {
            return .quotaOrBilling
        }
        if typeStr.contains("authentication")
            || statusStr == "unauthenticated"
            || combined.contains("api key") && combined.contains("invalid") {
            return .authentication
        }
        if typeStr.contains("rate_limit")
            || statusStr == "resource_exhausted"
            || combined.contains("rate limit") {
            return .rateLimited
        }
        if typeStr.contains("invalid_request")
            || statusStr == "invalid_argument"
            || !typeStr.isEmpty
            || !codeStr.isEmpty
            || !statusStr.isEmpty {
            return .invalidRequest
        }
        return .unknown
    }
}
