import Foundation

/// Closed-set provider error reasons extracted from HTTP 400 responses without exposing raw provider text.
public enum AiProviderReason: String, Codable, Equatable, Hashable, Sendable {
    case invalidRequest = "invalid_request"
    case invalidModel = "invalid_model"
    case contextLengthExceeded = "context_length_exceeded"
    case contentPolicy = "content_policy"
    case unsupportedMedia = "unsupported_media"
    case invalidToolSchema = "invalid_tool_schema"
    case quotaOrBilling = "quota_or_billing"
    case authentication = "authentication"
    case rateLimited = "rate_limited"
    case unknown = "unknown"
}

/// Closed-set request parameters associated with HTTP 400 validation errors.
public enum AiProviderParameter: String, Codable, Equatable, Hashable, Sendable {
    case model = "model"
    case messages = "messages"
    case tools = "tools"
    case maxTokens = "max_tokens"
    case thinking = "thinking"
    case image = "image"
    case file = "file"
    case temperature = "temperature"
    case other = "other"

    public var displayLabelZh: String {
        switch self {
        case .model: return "模型名称"
        case .messages: return "对话消息"
        case .tools: return "工具定义"
        case .maxTokens: return "输出上限"
        case .thinking: return "深度思考/推理强度"
        case .image: return "图片附件"
        case .file: return "文件附件"
        case .temperature: return "采样温度"
        case .other: return "请求选项"
        }
    }

    public var displayLabelEn: String {
        switch self {
        case .model: return "model"
        case .messages: return "messages"
        case .tools: return "tools"
        case .maxTokens: return "max tokens"
        case .thinking: return "reasoning/thinking"
        case .image: return "image attachment"
        case .file: return "file attachment"
        case .temperature: return "temperature"
        case .other: return "request option"
        }
    }
}

/// Closed-set failure taxonomy across all four native providers, transport, storage, and agent layers.
public enum AiFailureKind: String, Codable, Equatable, Hashable, Sendable {
    case key = "key"
    case auth = "auth"
    case rateLimit = "rate_limit"
    case network = "network"
    case timeout = "timeout"
    case cancelled = "cancelled"
    case `protocol` = "protocol"
    case refused = "refused"
    case toolLimit = "tool_limit"
    case requestLimit = "request_limit"
    case inputTooLarge = "input_too_large"
    case visionUnsupported = "vision_unsupported"
    case endpointBlocked = "endpoint_blocked"
    case redirectBlocked = "redirect_blocked"
    case badRequest = "bad_request"
    case compactFailed = "compact_failed"
    case storage = "storage"
    case sessionLocked = "session_locked"
    case attachmentInvalid = "attachment_invalid"
    case ocrIncomplete = "ocr_incomplete"
    case ocrUnknown = "ocr_unknown"
    case unsupported = "unsupported"
}

/// Sanitized error value surfaced by `HoyiAI`.
/// Never carries raw provider bodies, API keys, custom URLs, or internal state-machine names in UI strings.
public struct AiFailure: Error, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let kind: AiFailureKind
    public let httpStatus: Int?
    public let providerReason: AiProviderReason?
    public let providerParameter: AiProviderParameter?
    public let isRetryablePreWrite: Bool

    public init(
        kind: AiFailureKind,
        httpStatus: Int? = nil,
        providerReason: AiProviderReason? = nil,
        providerParameter: AiProviderParameter? = nil,
        isRetryablePreWrite: Bool = false
    ) {
        self.kind = kind
        self.httpStatus = httpStatus
        self.providerReason = providerReason
        self.providerParameter = providerParameter
        self.isRetryablePreWrite = isRetryablePreWrite
    }

    public var description: String {
        "AiFailure(kind=\(kind.rawValue), status=\(httpStatus.map(String.init) ?? "none"), reason=\(providerReason?.rawValue ?? "none"), param=\(providerParameter?.rawValue ?? "none"))"
    }

    public var userFacingMessageZh: String {
        switch kind {
        case .key:
            return "请先配置有效的 API 密钥后再发送请求。"
        case .auth:
            if let httpStatus {
                return "服务鉴权失败（HTTP \(httpStatus)），请检查当前配置的 API 密钥与权限。"
            }
            return "服务鉴权失败，请检查当前配置的 API 密钥与权限。"
        case .rateLimit:
            if let httpStatus {
                return "当前请求频率受限或额度不足（HTTP \(httpStatus)），请稍后重试。"
            }
            return "当前请求频率受限或额度不足，请稍后重试。"
        case .network:
            if httpStatus == 404 {
                return "服务地址或模型路径不存在（HTTP 404），请检查 Base URL 与模型名称。"
            }
            if let httpStatus {
                if (500...599).contains(httpStatus) {
                    return "服务端暂时异常（HTTP \(httpStatus)），请稍后重试。"
                }
                return "网络请求异常（HTTP \(httpStatus)），请检查服务地址与配置后重试。"
            }
            return "网络连接异常，请检查网络或服务地址后重试。"
        case .timeout:
            return "请求等待超时，请稍后重试。"
        case .cancelled:
            return "当前请求已取消。"
        case .protocol:
            return "服务返回的数据不完整或格式不符合约定，已安全中止。"
        case .refused:
            return "当前请求被模型安全策略拒绝，未生成回答。"
        case .toolLimit:
            return "本轮工具调用次数已达上限，已安全结束。"
        case .requestLimit:
            return "本轮推理步数或数据量已达上限，已安全结束。"
        case .inputTooLarge:
            return "输入内容过长，请精简后再试。"
        case .visionUnsupported:
            return "当前所选模型不支持图片识别，请移除图片或切换到支持视觉的模型。"
        case .endpointBlocked:
            return "服务地址不符合安全规则（需使用 HTTPS；局域网 HTTP 仅限显式开启的本地私网服务）。"
        case .redirectBlocked:
            return "出于密钥安全保护，已拦截服务端跳转请求。"
        case .badRequest:
            let statusCode = httpStatus ?? 400
            switch providerReason {
            case .invalidModel:
                return "所选模型名称不被当前服务支持（HTTP \(statusCode)），请检查模型名称及所选接口协议。"
            case .contextLengthExceeded:
                return "对话上下文超出当前模型上限（HTTP \(statusCode)），请压缩或新建对话。"
            case .contentPolicy:
                return "请求内容触发了服务安全策略（HTTP \(statusCode)）。"
            case .unsupportedMedia:
                return "当前服务不支持所附加的媒体格式（HTTP \(statusCode)）。"
            case .invalidToolSchema:
                return "当前服务不兼容本次工具调用格式（HTTP \(statusCode)）。"
            case .quotaOrBilling:
                return "当前服务账户余额或额度不足（HTTP \(statusCode)）。"
            case .authentication:
                return "服务鉴权失败（HTTP \(statusCode)），请检查当前配置的 API 密钥与权限。"
            case .rateLimited:
                return "当前请求频率受限或额度不足（HTTP \(statusCode)），请稍后重试。"
            case .invalidRequest, .unknown, .none:
                break
            }
            switch providerParameter {
            case .maxTokens:
                return "输出上限参数不被当前服务兼容（HTTP \(statusCode)），请检查模型配置或更新版本后重试。"
            case .thinking:
                return "当前模型不支持深度思考/推理强度参数（HTTP \(statusCode)），可在配置中关闭「支持深度思考」后重试。"
            case .model:
                return "所选模型名称不被当前服务支持（HTTP \(statusCode)），请检查模型配置。"
            case .some(let parameter):
                return "请求参数不被当前服务接受（HTTP \(statusCode) · 参数：\(parameter.displayLabelZh)），请检查模型与配置。"
            case .none:
                return "请求参数不被当前服务接受（HTTP \(statusCode)），请检查模型与配置。"
            }
        case .compactFailed:
            return "网络连接失败或服务暂时不可用，原有对话记录已完整保留，请稍后重试。"
        case .storage:
            return "本地加密存储读写失败，已中止操作以保护数据。"
        case .sessionLocked:
            return "检测到无法解密的历史会话文件，请先妥善备份保留后再开启新对话。"
        case .attachmentInvalid:
            return "附件格式不受支持或超出大小限制。"
        case .ocrIncomplete:
            return "文档文字提取不完整，未自动发送，请确认后重试。"
        case .ocrUnknown:
            return "文档文字提取因中断未能确认结果，为避免重复计费未自动重试。"
        case .unsupported:
            return "当前所选服务不支持此项功能。"
        }
    }

    public var userFacingMessageEn: String {
        switch kind {
        case .key:
            return "Configure a valid API key before sending a request."
        case .auth:
            if let httpStatus {
                return "Authentication failed (HTTP \(httpStatus)). Check your API key and account permissions."
            }
            return "Authentication failed. Check your API key and account permissions."
        case .rateLimit:
            if let httpStatus {
                return "Rate limit or billing quota reached (HTTP \(httpStatus)). Please try again later."
            }
            return "Rate limit or billing quota reached. Please try again later."
        case .network:
            if httpStatus == 404 {
                return "Endpoint or model path not found (HTTP 404). Check the Base URL and model ID."
            }
            if let httpStatus {
                if (500...599).contains(httpStatus) {
                    return "The provider returned a server error (HTTP \(httpStatus)). Please try again later."
                }
                return "Service request failed (HTTP \(httpStatus)). Check your endpoint and configuration."
            }
            return "Network connection failed. Check your connection or endpoint."
        case .timeout:
            return "The request timed out. Please try again."
        case .cancelled:
            return "The request was cancelled."
        case .protocol:
            return "The provider stream ended unexpectedly or returned an invalid response."
        case .refused:
            return "The request was declined by the provider safety policy."
        case .toolLimit:
            return "Tool call limit reached for this turn."
        case .requestLimit:
            return "Reasoning step or payload limit reached for this turn."
        case .inputTooLarge:
            return "Input exceeds the maximum allowed size."
        case .visionUnsupported:
            return "The selected model does not support image attachments."
        case .endpointBlocked:
            return "Endpoint URL blocked by security policy."
        case .redirectBlocked:
            return "HTTP redirects are blocked to protect your API credentials."
        case .badRequest:
            let statusCode = httpStatus ?? 400
            switch providerReason {
            case .invalidModel:
                return "The selected model is not supported by this provider (HTTP \(statusCode)). Check the model ID and protocol."
            case .contextLengthExceeded:
                return "Conversation exceeds the model context limit (HTTP \(statusCode))."
            case .contentPolicy:
                return "The request triggered the provider content policy (HTTP \(statusCode))."
            case .unsupportedMedia:
                return "The attached media format is not supported by this provider (HTTP \(statusCode))."
            case .invalidToolSchema:
                return "This provider rejected the tool definition format (HTTP \(statusCode))."
            case .quotaOrBilling:
                return "Provider account quota or billing balance is insufficient (HTTP \(statusCode))."
            case .authentication:
                return "Authentication failed (HTTP \(statusCode)). Check your API key and account permissions."
            case .rateLimited:
                return "Rate limit or billing quota reached (HTTP \(statusCode)). Please try again later."
            case .invalidRequest, .unknown, .none:
                break
            }
            switch providerParameter {
            case .maxTokens:
                return "The output token limit parameter is not accepted by this provider (HTTP \(statusCode)). Check your model configuration."
            case .thinking:
                return "This model does not support reasoning effort / deep thinking parameters (HTTP \(statusCode)). Turn off \"Supports Deep Thinking\" in settings and retry."
            case .model:
                return "The selected model is not supported by this provider (HTTP \(statusCode)). Check the model configuration."
            case .some(let parameter):
                return "The provider rejected the request parameters (HTTP \(statusCode) · parameter: \(parameter.displayLabelEn)). Check your model and settings."
            case .none:
                return "The provider rejected the request parameters (HTTP \(statusCode))."
            }
        case .compactFailed:
            return "Network connection failed or the service is temporarily unavailable. Your conversation history is preserved; please try again."
        case .storage:
            return "Local encrypted storage operation failed."
        case .sessionLocked:
            return "An unreadable encrypted session was detected. Preserve it before starting a new conversation."
        case .attachmentInvalid:
            return "Attachment format is unsupported or exceeds size limits."
        case .ocrIncomplete:
            return "Document text extraction was incomplete and was not sent automatically."
        case .ocrUnknown:
            return "Document text extraction was interrupted with an unconfirmed result and was not retried automatically."
        case .unsupported:
            return "This capability is not available for the selected provider."
        }
    }
}
