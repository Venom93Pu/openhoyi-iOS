import Foundation
@preconcurrency import Network
import HoyiData
import HoyiDiagnostics
@testable import HoyiNetwork

/// Isolated temporary `StorageSandbox` wrapper for `HoyiNetworkTests`.
public struct TempNetworkSandbox: Sendable {
    public let baseDirectory: URL
    public let sandbox: StorageSandbox

    public init(mode: AppRuntimeMode = .mock, prefix: String = "hoyi-net-test") throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: base,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let sandbox = StorageSandbox(mode: mode, baseDirectory: base)
        try sandbox.prepareDirectories()
        self.baseDirectory = base
        self.sandbox = sandbox
    }

    public func cleanup() {
        try? FileManager.default.removeItem(at: baseDirectory)
    }
}

public struct RawHTTPClientResponse: Equatable, Sendable {
    public let statusCode: Int
    public let reasonPhrase: String
    public let headers: [String: String]
    public let body: Data

    public var bodyUTF8: String {
        String(data: body, encoding: .utf8) ?? ""
    }

    public func jsonObject() throws -> [String: Any] {
        let parsed = try JSONSerialization.jsonObject(with: body, options: [])
        guard let dict = parsed as? [String: Any] else {
            throw LoopbackClientError.invalidResponse("expected JSON object")
        }
        return dict
    }
}

public enum LoopbackClientError: Error, Equatable, Sendable {
    case invalidPort
    case connectFailed(String)
    case timeout
    case closed
    case invalidResponse(String)
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.withLock {
            if done { return false }
            done = true
            return true
        }
    }
}

/// Raw `NWConnection` TCP loopback connection for streaming SSE or custom wire framing tests.
public final class RawLoopbackConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var buffered = Data()

    fileprivate init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    public func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = OnceFlag()
            connection.send(content: data, completion: .contentProcessed { error in
                guard once.claim() else { return }
                if let error {
                    continuation.resume(throwing: LoopbackClientError.connectFailed(String(describing: error)))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    public func readChunk(maxBytes: Int = 16_384, timeoutMs: Int64 = 5_000) async throws -> Data {
        if let existing = popBuffered() {
            return existing
        }
        return try await receiveRawChunk(maxBytes: maxBytes, timeoutMs: timeoutMs)
    }

    public func readHTTPHeaders(timeoutMs: Int64 = 5_000) async throws -> (statusCode: Int, reasonPhrase: String, headers: [String: String]) {
        let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
        var acc = popBuffered() ?? Data()
        while true {
            if let range = acc.range(of: delimiter) {
                let headerData = acc[..<range.lowerBound]
                let remainder = Data(acc[range.upperBound...])
                if !remainder.isEmpty {
                    pushBuffered(remainder)
                }
                return try Self.parseResponseHeaderBlock(Data(headerData))
            }
            let chunk = try await receiveRawChunk(maxBytes: 16_384, timeoutMs: timeoutMs)
            if chunk.isEmpty {
                throw LoopbackClientError.closed
            }
            acc.append(chunk)
        }
    }

    public func readUntilContains(_ needle: String, timeoutMs: Int64 = 5_000) async throws -> String {
        let needleData = Data(needle.utf8)
        var acc = popBuffered() ?? Data()
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        while true {
            if acc.range(of: needleData) != nil {
                return String(data: acc, encoding: .utf8) ?? ""
            }
            let remaining = deadline - ContinuousClock.now
            let remainingMs = max(1, Int64(remaining.components.seconds * 1_000 + remaining.components.attoseconds / 1_000_000_000_000_000))
            if remaining <= .zero {
                throw LoopbackClientError.timeout
            }
            let chunk = try await receiveRawChunk(maxBytes: 16_384, timeoutMs: remainingMs)
            if chunk.isEmpty {
                return String(data: acc, encoding: .utf8) ?? ""
            }
            acc.append(chunk)
        }
    }

    public func readToEOF(timeoutMs: Int64 = 5_000) async throws -> Data {
        var acc = popBuffered() ?? Data()
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        while true {
            let remaining = deadline - ContinuousClock.now
            if remaining <= .zero {
                throw LoopbackClientError.timeout
            }
            let remainingMs = max(1, Int64(remaining.components.seconds * 1_000 + remaining.components.attoseconds / 1_000_000_000_000_000))
            let chunk = try await receiveRawChunk(maxBytes: 65_536, timeoutMs: remainingMs)
            if chunk.isEmpty {
                return acc
            }
            acc.append(chunk)
        }
    }

    public func close() {
        connection.cancel()
    }

    private func popBuffered() -> Data? {
        lock.withLock {
            guard !buffered.isEmpty else { return nil }
            let copy = buffered
            buffered.removeAll(keepingCapacity: true)
            return copy
        }
    }

    private func pushBuffered(_ data: Data) {
        lock.withLock {
            buffered.append(data)
        }
    }

    private func receiveRawChunk(maxBytes: Int, timeoutMs: Int64) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let once = OnceFlag()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(Int(max(1, timeoutMs))))
            timer.setEventHandler {
                timer.cancel()
                if once.claim() {
                    continuation.resume(throwing: LoopbackClientError.timeout)
                }
            }
            timer.resume()

            connection.receive(minimumIncompleteLength: 1, maximumLength: maxBytes) { content, _, isComplete, error in
                timer.cancel()
                guard once.claim() else { return }
                if let content, !content.isEmpty {
                    continuation.resume(returning: content)
                } else if isComplete {
                    continuation.resume(returning: Data())
                } else if let error {
                    // Peer reset / EOF after close maps cleanly to empty Data if connection ended.
                    if case .posix(let code) = error, code == .ECONNRESET || code == .ENOTCONN || code == .ECANCELED {
                        continuation.resume(returning: Data())
                    } else {
                        continuation.resume(throwing: LoopbackClientError.connectFailed(String(describing: error)))
                    }
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    fileprivate static func parseResponseHeaderBlock(_ data: Data) throws -> (Int, String, [String: String]) {
        guard let text = String(data: data, encoding: .isoLatin1) else {
            throw LoopbackClientError.invalidResponse("non-ISO-8859-1 headers")
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let statusLine = lines.first, !statusLine.isEmpty else {
            throw LoopbackClientError.invalidResponse("empty status line")
        }
        let parts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, let code = Int(parts[1]) else {
            throw LoopbackClientError.invalidResponse("malformed status line: \(statusLine)")
        }
        let reason = parts.count >= 3 ? String(parts[2]) : ""
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }
        return (code, reason, headers)
    }
}

/// Pure `Network.framework` loopback HTTP/1.1 test client (zero `URLSession` interference).
public enum LoopbackHTTPClient {
    public static func connect(port: UInt16, timeoutMs: Int64 = 5_000) async throws -> RawLoopbackConnection {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw LoopbackClientError.invalidPort
        }
        let queue = DispatchQueue(label: "io.openhoyi.test.client.\(UUID().uuidString)")
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        let conn = NWConnection(host: .ipv4(.loopback), port: nwPort, using: params)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = OnceFlag()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(Int(max(1, timeoutMs))))
            timer.setEventHandler {
                timer.cancel()
                if once.claim() {
                    conn.cancel()
                    continuation.resume(throwing: LoopbackClientError.timeout)
                }
            }
            timer.resume()

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    timer.cancel()
                    if once.claim() {
                        continuation.resume()
                    }
                case .failed(let error):
                    timer.cancel()
                    if once.claim() {
                        conn.cancel()
                        continuation.resume(throwing: LoopbackClientError.connectFailed(String(describing: error)))
                    }
                case .cancelled:
                    timer.cancel()
                    if once.claim() {
                        continuation.resume(throwing: LoopbackClientError.closed)
                    }
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
        return RawLoopbackConnection(connection: conn, queue: queue)
    }

    public static func send(
        port: UInt16,
        method: String,
        path: String,
        headers: [String: String] = [:],
        body: Data = Data(),
        timeoutMs: Int64 = 5_000
    ) async throws -> RawHTTPClientResponse {
        var wire = "\(method) \(path) HTTP/1.1\r\n"
        var hasHost = false
        var hasContentLength = false
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            let lower = key.lowercased()
            if lower == "host" { hasHost = true }
            if lower == "content-length" { hasContentLength = true }
            wire += "\(key): \(value)\r\n"
        }
        if !hasHost {
            wire += "Host: 127.0.0.1:\(port)\r\n"
        }
        if !hasContentLength && !body.isEmpty {
            wire += "Content-Length: \(body.count)\r\n"
        }
        wire += "\r\n"
        var payload = Data(wire.utf8)
        payload.append(body)
        return try await sendRaw(port: port, rawBytes: payload, timeoutMs: timeoutMs)
    }

    public static func sendRaw(
        port: UInt16,
        rawBytes: Data,
        timeoutMs: Int64 = 5_000
    ) async throws -> RawHTTPClientResponse {
        let conn = try await connect(port: port, timeoutMs: timeoutMs)
        defer { conn.close() }
        try await conn.send(rawBytes)
        let (status, reason, headers) = try await conn.readHTTPHeaders(timeoutMs: timeoutMs)
        let body = try await conn.readToEOF(timeoutMs: timeoutMs)
        return RawHTTPClientResponse(statusCode: status, reasonPhrase: reason, headers: headers, body: body)
    }

    public static func sendChunks(
        port: UInt16,
        chunks: [Data],
        delayMs: UInt64 = 5,
        timeoutMs: Int64 = 5_000
    ) async throws -> RawHTTPClientResponse {
        let conn = try await connect(port: port, timeoutMs: timeoutMs)
        defer { conn.close() }
        for (idx, chunk) in chunks.enumerated() {
            if idx > 0 && delayMs > 0 {
                try await Task.sleep(for: .milliseconds(delayMs))
            }
            try await conn.send(chunk)
        }
        let (status, reason, headers) = try await conn.readHTTPHeaders(timeoutMs: timeoutMs)
        let body = try await conn.readToEOF(timeoutMs: timeoutMs)
        return RawHTTPClientResponse(statusCode: status, reasonPhrase: reason, headers: headers, body: body)
    }
}
