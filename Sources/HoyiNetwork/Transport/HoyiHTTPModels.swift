import Foundation
@preconcurrency import Network

/// Bounded protocol and concurrency limits enforced by `HoyiHTTPParser` and `HoyiNWHTTPServer`.
public struct HoyiHTTPLimits: Equatable, Sendable {
    public static let defaultMaxHeaderBytes = 16 * 1024
    public static let defaultMaxHeaderCount = 64
    public static let defaultMaxRequestLineBytes = 4 * 1024
    public static let beanShelfMaxBodyBytes = 4 * 1024 * 1024
    public static let openMcpMaxBodyBytes = 2 * 1024 * 1024
    public static let defaultReadTimeoutMs: Int64 = 15_000
    public static let defaultMaxConcurrentShortConnections = 16
    public static let defaultMaxProcessingSlots = 4
    public static let defaultAllowedMethods: Set<String> = ["GET", "POST", "DELETE", "OPTIONS"]

    public let maxHeaderBytes: Int
    public let maxHeaderCount: Int
    public let maxRequestLineBytes: Int
    public let maxBodyBytes: Int
    public let readTimeoutMs: Int64
    public let maxConcurrentShortConnections: Int
    public let maxProcessingSlots: Int
    public let allowedMethods: Set<String>

    public init(
        maxHeaderBytes: Int = defaultMaxHeaderBytes,
        maxHeaderCount: Int = defaultMaxHeaderCount,
        maxRequestLineBytes: Int = defaultMaxRequestLineBytes,
        maxBodyBytes: Int = openMcpMaxBodyBytes,
        readTimeoutMs: Int64 = defaultReadTimeoutMs,
        maxConcurrentShortConnections: Int = defaultMaxConcurrentShortConnections,
        maxProcessingSlots: Int = defaultMaxProcessingSlots,
        allowedMethods: Set<String> = defaultAllowedMethods
    ) {
        self.maxHeaderBytes = max(256, maxHeaderBytes)
        self.maxHeaderCount = max(1, maxHeaderCount)
        self.maxRequestLineBytes = max(64, maxRequestLineBytes)
        self.maxBodyBytes = max(0, maxBodyBytes)
        self.readTimeoutMs = max(50, readTimeoutMs)
        self.maxConcurrentShortConnections = max(1, maxConcurrentShortConnections)
        self.maxProcessingSlots = max(1, maxProcessingSlots)
        self.allowedMethods = allowedMethods
    }

    public static let beanShelf = HoyiHTTPLimits(maxBodyBytes: beanShelfMaxBodyBytes)
    public static let openMcp = HoyiHTTPLimits(maxBodyBytes: openMcpMaxBodyBytes)
    public static let shotCamera = HoyiHTTPLimits(maxBodyBytes: openMcpMaxBodyBytes)
}

/// Validated inbound HTTP/1.1 request passed to BeanShelf or Open MCP routers.
public struct HTTPRequest: Equatable, Sendable {
    public let method: String
    public let path: String
    public let query: String
    public let httpVersion: String
    public let remoteAddress: String
    public let headers: [String: String]
    public let body: Data

    public init(
        method: String,
        path: String,
        query: String = "",
        httpVersion: String = "HTTP/1.1",
        remoteAddress: String = "",
        headers: [String: String] = [:],
        body: Data = Data()
    ) {
        self.method = method.uppercased()
        self.path = path
        self.query = query
        self.httpVersion = httpVersion
        self.remoteAddress = remoteAddress
        self.headers = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value) })
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    public func bodyUTF8() -> String {
        guard !body.isEmpty else { return "" }
        return String(data: body, encoding: .utf8) ?? ""
    }

    public func queryItems() -> [URLQueryItem] {
        guard !query.isEmpty else { return [] }
        var components = URLComponents()
        components.percentEncodedQuery = query
        return components.queryItems ?? []
    }

    public func queryValue(_ name: String) -> String? {
        queryItems().first(where: { $0.name == name })?.value
    }
}

/// Outbound HTTP/1.1 short-lived response (`Connection: close`, `Cache-Control: no-store`).
public struct HTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let reasonPhrase: String
    public let contentType: String
    public let body: Data
    public let extraHeaders: [String: String]

    public init(
        statusCode: Int,
        reasonPhrase: String? = nil,
        contentType: String = "",
        body: Data = Data(),
        extraHeaders: [String: String] = [:]
    ) {
        self.statusCode = statusCode
        self.reasonPhrase = reasonPhrase ?? Self.reasonPhrase(for: statusCode)
        self.contentType = contentType
        self.body = body
        self.extraHeaders = extraHeaders
    }

    public static func json(
        statusCode: Int = 200,
        data: Data,
        extraHeaders: [String: String] = [:]
    ) -> HTTPResponse {
        HTTPResponse(
            statusCode: statusCode,
            contentType: "application/json; charset=utf-8",
            body: data,
            extraHeaders: extraHeaders
        )
    }

    public static func json(
        statusCode: Int = 200,
        string: String,
        extraHeaders: [String: String] = [:]
    ) -> HTTPResponse {
        HTTPResponse(
            statusCode: statusCode,
            contentType: "application/json; charset=utf-8",
            body: Data(string.utf8),
            extraHeaders: extraHeaders
        )
    }

    public static func empty(
        statusCode: Int = 204,
        extraHeaders: [String: String] = [:]
    ) -> HTTPResponse {
        HTTPResponse(
            statusCode: statusCode,
            contentType: "",
            body: Data(),
            extraHeaders: extraHeaders
        )
    }

    public static func text(
        statusCode: Int = 200,
        string: String,
        contentType: String = "text/plain; charset=utf-8",
        extraHeaders: [String: String] = [:]
    ) -> HTTPResponse {
        HTTPResponse(
            statusCode: statusCode,
            contentType: contentType,
            body: Data(string.utf8),
            extraHeaders: extraHeaders
        )
    }

    public static func error(
        statusCode: Int,
        code: String,
        message: String? = nil,
        extraHeaders: [String: String] = [:]
    ) -> HTTPResponse {
        var obj: [String: Any] = ["error": code]
        if let message, !message.isEmpty {
            obj["message"] = message
        }
        let body = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]))
            ?? Data(#"{"error":"INTERNAL_ERROR"}"#.utf8)
        return .json(statusCode: statusCode, data: body, extraHeaders: extraHeaders)
    }

    public static func reasonPhrase(for statusCode: Int) -> String {
        switch statusCode {
        case 200: return "OK"
        case 202: return "Accepted"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 409: return "Conflict"
        case 413: return "Payload Too Large"
        case 414: return "URI Too Long"
        case 416: return "Range Not Satisfiable"
        case 429: return "Too Many Requests"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 501: return "Not Implemented"
        case 503: return "Service Unavailable"
        default: return "Error"
        }
    }

    /// Serializes a complete HTTP/1.1 response enforcing CRLF-safe headers and `Connection: close`.
    public func serializeHTTP11() -> Data {
        var headerText = "HTTP/1.1 \(statusCode) \(Self.stripCRLF(reasonPhrase))\r\n"
        var lowerKeys = Set<String>()
        if !contentType.isEmpty {
            headerText += "Content-Type: \(Self.stripCRLF(contentType))\r\n"
            lowerKeys.insert("content-type")
        }
        headerText += "Content-Length: \(body.count)\r\n"
        lowerKeys.insert("content-length")
        headerText += "Connection: close\r\n"
        lowerKeys.insert("connection")

        let hasCacheControl = extraHeaders.keys.contains(where: { $0.lowercased() == "cache-control" })
        if !hasCacheControl {
            headerText += "Cache-Control: no-store\r\n"
            lowerKeys.insert("cache-control")
        }

        for key in extraHeaders.keys.sorted() {
            let lower = key.lowercased()
            guard !lowerKeys.contains(lower) else { continue }
            guard let rawValue = extraHeaders[key] else { continue }
            let cleanKey = Self.stripCRLF(key)
            guard !cleanKey.isEmpty else { continue }
            headerText += "\(cleanKey): \(Self.stripCRLF(rawValue))\r\n"
        }
        headerText += "\r\n"

        var out = Data(headerText.utf8)
        if !body.isEmpty {
            out.append(body)
        }
        return out
    }

    public static func serializeSSEHeaders(
        statusCode: Int = 200,
        headers: [String: String] = [:]
    ) -> Data {
        let reason = reasonPhrase(for: statusCode)
        var text = "HTTP/1.1 \(statusCode) \(reason)\r\n"
        text += "Content-Type: text/event-stream; charset=utf-8\r\n"
        text += "Cache-Control: no-cache\r\n"
        text += "Connection: keep-alive\r\n"
        text += "X-Accel-Buffering: no\r\n"

        let reserved: Set<String> = ["content-type", "cache-control", "connection", "x-accel-buffering", "content-length"]
        for key in headers.keys.sorted() {
            let lower = key.lowercased()
            guard !reserved.contains(lower), let value = headers[key] else { continue }
            let cleanKey = stripCRLF(key)
            guard !cleanKey.isEmpty else { continue }
            text += "\(cleanKey): \(stripCRLF(value))\r\n"
        }
        text += "\r\n"
        return Data(text.utf8)
    }

    private static func stripCRLF(_ value: String) -> String {
        value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
    }
}

/// Action returned by a `HoyiNWHTTPServer` request handler.
public enum HTTPAction: Sendable {
    /// Writes a standard bounded HTTP/1.1 response and closes the connection.
    case response(HTTPResponse)
    /// Writes SSE response headers (`text/event-stream; charset=utf-8`), immediately releases the
    /// short-request and processing slots, and hands off `NWConnection` ownership to `onUpgraded`.
    /// If `onUpgraded` returns `false`, `HoyiNWHTTPServer` cancels the connection immediately.
    case sseUpgrade(
        statusCode: Int = 200,
        headers: [String: String] = [:],
        onUpgraded: @Sendable (NWConnection) async -> Bool
    )
}

/// Strict HTTP/1.1 parser rejection mapped directly to wire HTTP status codes.
public struct HTTPParseFailure: Error, Equatable, Sendable {
    public let statusCode: Int
    public let code: String
    public let detail: String

    public init(statusCode: Int, code: String, detail: String = "") {
        self.statusCode = statusCode
        self.code = code
        self.detail = detail
    }
}

/// Observable lifecycle state of an individual `HoyiNWHTTPServer` instance.
public enum LanServerState: Equatable, Sendable {
    case stopped
    case starting
    case running(port: UInt16)
    case suspendedInBackground
    case localNetworkPermissionDenied
    case failed(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var runningPort: UInt16? {
        if case .running(let port) = self { return port }
        return nil
    }
}
