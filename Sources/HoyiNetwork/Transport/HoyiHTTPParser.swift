import Foundation

/// Outcome of feeding bytes into `HoyiHTTPIncrementalParser` or `HoyiHTTPParser.parse`.
public enum HoyiHTTPParseResult: Equatable, Sendable {
    case needMoreData
    case complete(HTTPRequest)
    case rejected(HTTPParseFailure)
}

/// Incremental fail-closed HTTP/1.1 request parser with strict anti-Slowloris and smuggling guards:
/// - Header block `<= limits.maxHeaderBytes` (default `16 KiB`), checked BEFORE `\r\n\r\n` arrives
/// - Header field count `<= limits.maxHeaderCount` (default `64`)
/// - Request body `<= limits.maxBodyBytes` (`4 MiB` BeanShelf / `2 MiB` Open MCP), checked immediately on header parse
/// - Rejects `Transfer-Encoding`, duplicate/invalid `Content-Length`, bare LF/CR smuggling, obs-fold,
///   disallowed HTTP methods (`405`), and path traversal (`..`, `\`, `\0`, percent-encoded variants, missing `/`)
public struct HoyiHTTPIncrementalParser: Sendable {
    private static let headerDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])

    private struct ParsedHead: Sendable {
        let method: String
        let path: String
        let query: String
        let httpVersion: String
        let headers: [String: String]
        let contentLength: Int
        let bodyOffset: Int
    }

    public let limits: HoyiHTTPLimits
    public let remoteAddress: String

    private var buffer = Data()
    private var parsedHead: ParsedHead?
    private var terminalResult: HoyiHTTPParseResult?

    public init(limits: HoyiHTTPLimits = .openMcp, remoteAddress: String = "") {
        self.limits = limits
        self.remoteAddress = remoteAddress
    }

    public var hasReceivedAnyBytes: Bool {
        !buffer.isEmpty
    }

    public mutating func feed(_ chunk: Data) -> HoyiHTTPParseResult {
        if let terminalResult {
            return terminalResult
        }
        if !chunk.isEmpty {
            buffer.append(chunk)
        }

        if parsedHead == nil {
            if let delimiterRange = buffer.range(of: Self.headerDelimiter) {
                let headerByteCount = delimiterRange.lowerBound
                if headerByteCount > limits.maxHeaderBytes {
                    return finish(.rejected(HTTPParseFailure(
                        statusCode: 431,
                        code: "HEADERS_TOO_LARGE",
                        detail: "Header block exceeds \(limits.maxHeaderBytes) bytes"
                    )))
                }
                let headerData = Data(buffer[..<delimiterRange.lowerBound])
                switch Self.parseHeaderBlock(
                    headerData,
                    bodyOffset: delimiterRange.upperBound,
                    limits: limits
                ) {
                case .success(let head):
                    parsedHead = head
                case .failure(let failure):
                    return finish(.rejected(failure))
                }
            } else {
                // Reject oversized headers BEFORE delimiter arrives to prevent unbounded buffering.
                if buffer.count > limits.maxHeaderBytes {
                    return finish(.rejected(HTTPParseFailure(
                        statusCode: 431,
                        code: "HEADERS_TOO_LARGE",
                        detail: "Unterminated header block exceeds \(limits.maxHeaderBytes) bytes"
                    )))
                }
                return .needMoreData
            }
        }

        guard let head = parsedHead else {
            return .needMoreData
        }

        let requiredBytes = head.bodyOffset + head.contentLength
        if buffer.count < requiredBytes {
            return .needMoreData
        }

        let body: Data
        if head.contentLength == 0 {
            body = Data()
        } else {
            body = Data(buffer[head.bodyOffset..<requiredBytes])
        }
        let request = HTTPRequest(
            method: head.method,
            path: head.path,
            query: head.query,
            httpVersion: head.httpVersion,
            remoteAddress: remoteAddress,
            headers: head.headers,
            body: body
        )
        return finish(.complete(request))
    }

    private mutating func finish(_ result: HoyiHTTPParseResult) -> HoyiHTTPParseResult {
        terminalResult = result
        return result
    }

    private static func parseHeaderBlock(
        _ headerData: Data,
        bodyOffset: Int,
        limits: HoyiHTTPLimits
    ) -> Result<ParsedHead, HTTPParseFailure> {
        if headerData.isEmpty {
            return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Empty header block"))
        }
        if headerData.contains(0x00) {
            return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Null byte in headers"))
        }
        guard let headerString = String(data: headerData, encoding: .isoLatin1) else {
            return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Invalid header encoding"))
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Missing request line"))
        }
        if requestLine.utf8.count > limits.maxRequestLineBytes {
            return .failure(HTTPParseFailure(statusCode: 414, code: "URI_TOO_LONG", detail: "Request line exceeds limit"))
        }
        if requestLine.contains("\r") || requestLine.contains("\n") {
            return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Bare CR/LF in request line"))
        }

        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Malformed request line"))
        }
        let method = String(parts[0])
        let rawTarget = String(parts[1])
        let version = String(parts[2])

        guard !method.isEmpty, method.unicodeScalars.allSatisfy(Self.isTokenScalar) else {
            return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Invalid HTTP method"))
        }
        let upperMethod = method.uppercased()
        guard limits.allowedMethods.contains(upperMethod) else {
            return .failure(HTTPParseFailure(statusCode: 405, code: "METHOD_NOT_ALLOWED", detail: "Method \(upperMethod) not allowed"))
        }
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
            return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Unsupported HTTP version"))
        }

        let path: String
        let query: String
        if let qIdx = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIdx])
            query = String(rawTarget[rawTarget.index(after: qIdx)...])
        } else {
            path = rawTarget
            query = ""
        }

        guard Self.isSafeRequestPath(path), Self.isSafeQuery(query) else {
            return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Unsafe request path or query"))
        }

        var headers: [String: String] = [:]
        var headerCount = 0
        var seenContentLength = false

        for line in lines.dropFirst() {
            if line.isEmpty {
                return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Empty line inside header block"))
            }
            if line.contains("\r") || line.contains("\n") {
                return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Bare CR/LF in header"))
            }
            if line.first == " " || line.first == "\t" {
                return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Obsolete header folding rejected"))
            }
            headerCount += 1
            if headerCount > limits.maxHeaderCount {
                return .failure(HTTPParseFailure(statusCode: 431, code: "HEADERS_TOO_LARGE", detail: "Too many header fields"))
            }
            guard let colon = line.firstIndex(of: ":") else {
                return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Missing header colon"))
            }
            let rawName = String(line[..<colon])
            guard !rawName.isEmpty, rawName.unicodeScalars.allSatisfy(Self.isTokenScalar) else {
                return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_REQUEST", detail: "Invalid header name"))
            }
            let lowerName = rawName.lowercased()
            let rawValue = String(line[line.index(after: colon)...])
            let trimmedValue = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))

            if lowerName == "transfer-encoding" {
                return .failure(HTTPParseFailure(statusCode: 400, code: "TRANSFER_ENCODING_NOT_SUPPORTED", detail: "Transfer-Encoding is rejected"))
            }
            if lowerName == "content-length" {
                if seenContentLength {
                    return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_CONTENT_LENGTH", detail: "Duplicate Content-Length"))
                }
                seenContentLength = true
                headers[lowerName] = trimmedValue
            } else if let existing = headers[lowerName] {
                headers[lowerName] = "\(existing), \(trimmedValue)"
            } else {
                headers[lowerName] = trimmedValue
            }
        }

        var contentLength = 0
        if let rawCL = headers["content-length"] {
            guard !rawCL.isEmpty,
                  rawCL.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
                  let parsedCL = Int(rawCL),
                  parsedCL >= 0 else {
                return .failure(HTTPParseFailure(statusCode: 400, code: "BAD_CONTENT_LENGTH", detail: "Invalid Content-Length"))
            }
            if parsedCL > limits.maxBodyBytes {
                return .failure(HTTPParseFailure(statusCode: 413, code: "PAYLOAD_TOO_LARGE", detail: "Body exceeds \(limits.maxBodyBytes) bytes"))
            }
            contentLength = parsedCL
        }

        return .success(ParsedHead(
            method: upperMethod,
            path: path,
            query: query,
            httpVersion: version,
            headers: headers,
            contentLength: contentLength,
            bodyOffset: bodyOffset
        ))
    }

    private static func isSafeRequestPath(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        if path.contains("..") || path.contains("\\") || path.contains("\0") {
            return false
        }
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return false
        }
        let lower = path.lowercased()
        if lower.contains("%2e%2e") || lower.contains("%5c") || lower.contains("%00") {
            return false
        }
        if let decoded = path.removingPercentEncoding {
            if decoded.contains("..") || decoded.contains("\\") || decoded.contains("\0") {
                return false
            }
            if decoded.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
                return false
            }
        }
        return true
    }

    private static func isSafeQuery(_ query: String) -> Bool {
        if query.contains("\0") { return false }
        if query.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return false
        }
        return true
    }

    private static func isTokenScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A:
            return true
        case 0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2A, 0x2B, 0x2D, 0x2E, 0x5E, 0x5F, 0x60, 0x7C, 0x7E:
            return true
        default:
            return false
        }
    }
}

/// Stateless convenience facade over `HoyiHTTPIncrementalParser`.
public enum HoyiHTTPParser {
    public static func parse(
        _ data: Data,
        remoteAddress: String = "",
        limits: HoyiHTTPLimits = .openMcp
    ) -> HoyiHTTPParseResult {
        var parser = HoyiHTTPIncrementalParser(limits: limits, remoteAddress: remoteAddress)
        return parser.feed(data)
    }
}
