import Foundation
import Testing
@testable import HoyiAI

/// Thread-safe, per-test isolated `URLProtocol` stub for deterministic offline transport tests.
/// Routes requests by a unique `X-Hoyi-Test-Route` header or falls back to a scoped handler key,
/// allowing Swift Testing suites to run completely in parallel without cross-test interference.
final class AiStubURLProtocol: URLProtocol, @unchecked Sendable {
    enum StubAction: Sendable {
        case sse(statusCode: Int = 200, headers: [String: String] = [:], chunks: [Data])
        case data(statusCode: Int = 200, headers: [String: String] = [:], body: Data)
        case redirect(statusCode: Int, location: String, body: Data = Data())
        case error(URLError.Code)
        case bodyReadTrap(
            statusCode: Int,
            headers: [String: String] = [:],
            delayMilliseconds: Int = 150,
            onBodyReadAttempt: @Sendable () -> Void
        )
    }

    struct RecordedRequest: Sendable {
        let url: URL?
        let method: String?
        let headers: [String: String]
        let body: Data
    }

    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var handlers: [String: @Sendable (RecordedRequest) -> StubAction] = [:]
        var recorded: [String: [RecordedRequest]] = [:]
    }

    private static let registry = Registry()
    static let routeHeaderName = "X-Hoyi-Test-Route"

    static func register(
        routeId: String,
        handler: @escaping @Sendable (RecordedRequest) -> StubAction
    ) {
        registry.lock.withLock {
            registry.handlers[routeId] = handler
            registry.recorded[routeId] = []
        }
    }

    static func unregister(routeId: String) {
        registry.lock.withLock {
            registry.handlers.removeValue(forKey: routeId)
            registry.recorded.removeValue(forKey: routeId)
        }
    }

    static func recordedRequests(for routeId: String) -> [RecordedRequest] {
        registry.lock.withLock {
            registry.recorded[routeId] ?? []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let routeId = request.value(forHTTPHeaderField: Self.routeHeaderName) ?? ""
        let body = Self.extractBody(from: request)
        let recorded = RecordedRequest(
            url: request.url,
            method: request.httpMethod,
            headers: request.allHTTPHeaderFields ?? [:],
            body: body
        )

        let handler: (@Sendable (RecordedRequest) -> StubAction)? = Self.registry.lock.withLock {
            Self.registry.recorded[routeId, default: []].append(recorded)
            return Self.registry.handlers[routeId]
        }

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        let action = handler(recorded)
        let url = request.url ?? URL(string: "https://stub.invalid")!

        switch action {
        case .error(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))

        case .redirect(let statusCode, let location, let body):
            var headers = ["Location": location]
            headers["Content-Type"] = "text/plain"
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            ),
            let nextURL = URL(string: location, relativeTo: url)?.absoluteURL else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            var redirectRequest = request
            redirectRequest.url = nextURL
            client?.urlProtocol(self, wasRedirectedTo: redirectRequest, redirectResponse: response)
            if !body.isEmpty {
                client?.urlProtocol(self, didLoad: body)
            }
            client?.urlProtocolDidFinishLoading(self)

        case .data(let statusCode, let headers, let body):
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty {
                client?.urlProtocol(self, didLoad: body)
            }
            client?.urlProtocolDidFinishLoading(self)

        case .sse(let statusCode, let headers, let chunks):
            var mergedHeaders = headers
            if mergedHeaders["Content-Type"] == nil {
                mergedHeaders["Content-Type"] = "text/event-stream; charset=utf-8"
            }
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: mergedHeaders
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)

        case .bodyReadTrap(let statusCode, let headers, let delayMilliseconds, let onBodyReadAttempt):
            var mergedHeaders = headers
            if mergedHeaders["Content-Type"] == nil {
                mergedHeaders["Content-Type"] = "application/json"
            }
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: mergedHeaders
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            // Schedule async body load with enough headroom for parallel test runners; because
            // Content-Type is present, CFNetwork delivers headers immediately without MIME sniffing,
            // and the delegate cancels before body bytes can be delivered.
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(delayMilliseconds)) { [weak self] in
                guard let self, !self.cancelledFlag.isCancelled else { return }
                onBodyReadAttempt()
                self.client?.urlProtocol(self, didLoad: Data("secret-error-body-must-not-be-read".utf8))
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    private final class CancelBox: @unchecked Sendable {
        let lock = NSLock()
        var value = false
        var isCancelled: Bool { lock.withLock { value } }
        func cancel() { lock.withLock { value = true } }
    }

    private let cancelledFlag = CancelBox()

    override func stopLoading() {
        cancelledFlag.cancel()
    }

    private static func extractBody(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 {
                result.append(contentsOf: buffer[0..<count])
            } else {
                break
            }
        }
        return result
    }
}

/// Thread-safe counter / box for test assertions under Swift 6 strict concurrency.
final class AtomicBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func get() -> T {
        lock.withLock { value }
    }

    func set(_ next: T) {
        lock.withLock { value = next }
    }

    @discardableResult
    func modify<R>(_ transform: (inout T) -> R) -> R {
        lock.withLock { transform(&value) }
    }
}
