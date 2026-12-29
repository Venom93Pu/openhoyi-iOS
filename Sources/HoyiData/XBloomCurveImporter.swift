import Foundation
import HoyiProtocol

// MARK: - Transport Types

public struct XBloomHTTPRequest: Equatable, Sendable {
    public let url: URL
    public let method: String
    public let headers: [String: String]
    public let body: Data
    public let timeout: TimeInterval

    public init(
        url: URL,
        method: String = "POST",
        headers: [String: String],
        body: Data,
        timeout: TimeInterval
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct XBloomHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

public typealias XBloomHTTPTransport = @Sendable (XBloomHTTPRequest) async throws -> XBloomHTTPResponse

// MARK: - Zero-Redirect Streaming URLSession Delegate

/// Blocks all HTTP redirects (`completionHandler(nil)`) and enforces the 1 MiB response cap incrementally
/// during streaming so chunked responses without `Content-Length` cannot exhaust memory.
final class XBloomNoRedirectDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxResponseBytes: Int
    private let lock = NSLock()
    private var continuation: CheckedContinuation<XBloomHTTPResponse, any Error>?
    private var statusCode: Int?
    private var responseHeaders: [String: String] = [:]
    private var buffer = Data()
    private var finished = false
    private weak var activeSession: URLSession?
    private weak var activeTask: URLSessionDataTask?

    init(
        maxResponseBytes: Int,
        continuation: CheckedContinuation<XBloomHTTPResponse, any Error>
    ) {
        self.maxResponseBytes = maxResponseBytes
        self.continuation = continuation
    }

    func attach(session: URLSession, task: URLSessionDataTask) {
        lock.lock()
        let alreadyFinished = finished
        activeSession = session
        activeTask = task
        lock.unlock()
        if alreadyFinished {
            task.cancel()
            session.invalidateAndCancel()
        }
    }

    func cancel() {
        let taskToCancel: URLSessionDataTask?
        let sessionToInvalidate: URLSession?
        let cont: CheckedContinuation<XBloomHTTPResponse, any Error>?
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        taskToCancel = activeTask
        sessionToInvalidate = activeSession
        cont = continuation
        continuation = nil
        buffer.removeAll(keepingCapacity: false)
        lock.unlock()

        taskToCancel?.cancel()
        sessionToInvalidate?.invalidateAndCancel()
        cont?.resume(throwing: XBloomImportError.networkFailure("Cancelled"))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Never follow redirects from any upstream endpoint.
        completionHandler(nil)
        task.cancel()
        finish(.failure(XBloomImportError.redirectBlocked), cancelSession: true)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(.failure(XBloomImportError.networkFailure("Non-HTTP response")), cancelSession: true)
            return
        }
        let code = http.statusCode
        if (300...399).contains(code) {
            completionHandler(.cancel)
            finish(.failure(XBloomImportError.redirectBlocked), cancelSession: true)
            return
        }
        guard (200...299).contains(code) else {
            completionHandler(.cancel)
            finish(.failure(XBloomImportError.httpStatus(code)), cancelSession: true)
            return
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key)] = String(describing: value)
        }
        if http.expectedContentLength > Int64(maxResponseBytes)
            || XBloomCurveImporter.contentLengthHeaderExceedsLimit(headers: headers, limit: maxResponseBytes) {
            completionHandler(.cancel)
            finish(.failure(XBloomImportError.responseTooLarge), cancelSession: true)
            return
        }

        lock.lock()
        let alreadyFinished = finished
        if !alreadyFinished {
            statusCode = code
            responseHeaders = headers
        }
        lock.unlock()

        completionHandler(alreadyFinished ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if !finished {
            if buffer.count + data.count > maxResponseBytes {
                finished = true
                let cont = continuation
                continuation = nil
                let sessionToInvalidate = activeSession
                buffer.removeAll(keepingCapacity: false)
                lock.unlock()
                dataTask.cancel()
                sessionToInvalidate?.invalidateAndCancel()
                cont?.resume(throwing: XBloomImportError.responseTooLarge)
                return
            }
            buffer.append(data)
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            finish(.failure(XBloomImportError.networkFailure(error.localizedDescription)), cancelSession: false)
            return
        }
        let result: Result<XBloomHTTPResponse, any Error>
        lock.lock()
        if let statusCode {
            result = .success(XBloomHTTPResponse(statusCode: statusCode, headers: responseHeaders, body: buffer))
        } else {
            result = .failure(XBloomImportError.networkFailure("Missing HTTP response"))
        }
        lock.unlock()
        finish(result, cancelSession: false)
    }

    private func finish(_ result: Result<XBloomHTTPResponse, any Error>, cancelSession: Bool) {
        let cont: CheckedContinuation<XBloomHTTPResponse, any Error>?
        let sessionToFinish: URLSession?
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        cont = continuation
        continuation = nil
        sessionToFinish = activeSession
        buffer.removeAll(keepingCapacity: false)
        lock.unlock()

        if cancelSession {
            sessionToFinish?.invalidateAndCancel()
        } else {
            sessionToFinish?.finishTasksAndInvalidate()
        }
        switch result {
        case .success(let response):
            cont?.resume(returning: response)
        case .failure(let error):
            cont?.resume(throwing: error)
        }
    }
}

// MARK: - Zero-SSRF xBloom Importer

public actor XBloomCurveImporter {
    public static let collectiveDetailEndpoint = URL(string: "https://collective-api.xbloom.com/communityRecipe/recipe/detail")!
    public static let globalRecipeDetailEndpoint = URL(string: "https://client-api.xbloom.com/RecipeDetail.html")!
    public static let chinaRecipeDetailEndpoint = URL(string: "https://clientcn-api.xbloomcoffee.cn/RecipeDetail.html")!
    public static let allowedEndpoints: Set<URL> = [
        collectiveDetailEndpoint,
        globalRecipeDetailEndpoint,
        chinaRecipeDetailEndpoint,
    ]

    public static let timeoutSeconds: TimeInterval = 8
    public static let maxResponseBytes = 1024 * 1024
    private static let publicInterfaceVersion = 19700101
    private static let publicSkey = "testskey"

    private let transport: XBloomHTTPTransport

    public init() {
        self.transport = Self.makeURLSessionTransport(baseConfiguration: nil)
    }

    public init(transport: @escaping XBloomHTTPTransport) {
        self.transport = transport
    }

    init(sessionConfiguration: URLSessionConfiguration) {
        self.transport = Self.makeURLSessionTransport(baseConfiguration: sessionConfiguration)
    }

    public func importFromLink(_ rawInput: String) async throws -> XBloomMappedImport {
        guard let target = XBloomLinkParser.parse(rawInput) else {
            throw XBloomImportError.invalidLink
        }
        return try await importTarget(target)
    }

    public func importTarget(_ target: XBloomLinkTarget) async throws -> XBloomMappedImport {
        let shareId: String
        let region: XBloomRegion
        switch target {
        case .shareId(let id, let r):
            shareId = id
            region = r
        case .collectiveRecipeId(let communityRecipeId):
            let resolved = try await resolveCollectiveShareTarget(communityRecipeId: communityRecipeId)
            shareId = resolved.id
            region = resolved.region
        }
        let detailData = try await fetchRecipeDetailData(shareId: shareId, region: region)
        return try XBloomLinkParser.mapRecipeDetailJSON(detailData)
    }

    private func resolveCollectiveShareTarget(communityRecipeId: Int64) async throws -> (id: String, region: XBloomRegion) {
        let bodyDict: [String: Any] = [
            "id": communityRecipeId,
            "type": 1,
        ]
        let body = try JSONSerialization.data(withJSONObject: bodyDict, options: [])
        let request = XBloomHTTPRequest(
            url: Self.collectiveDetailEndpoint,
            method: "POST",
            headers: [
                "Content-Type": "application/json",
                "Accept": "application/json",
            ],
            body: body,
            timeout: Self.timeoutSeconds
        )
        let data = try await send(request)
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw XBloomImportError.invalidPayload("Invalid collective JSON")
        }
        guard let root = parsed as? [String: Any] else {
            throw XBloomImportError.invalidPayload("Expected collective JSON object")
        }
        let code = (root["code"] as? NSNumber)?.intValue ?? -1
        guard code == 200 else {
            let msg = (root["msg"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw XBloomImportError.upstreamRefused((msg?.isEmpty == false) ? msg : nil)
        }
        guard let dataObj = root["data"] as? [String: Any] else {
            throw XBloomImportError.invalidPayload("Missing collective recipe data")
        }
        let shareLink = (dataObj["shareRecipeLink"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard case .shareId(let id, let region) = XBloomLinkParser.parse(shareLink) else {
            throw XBloomImportError.invalidPayload("Collective recipe missing share link")
        }
        return (id: id, region: region)
    }

    private func fetchRecipeDetailData(shareId: String, region: XBloomRegion) async throws -> Data {
        let endpoint = region == .china ? Self.chinaRecipeDetailEndpoint : Self.globalRecipeDetailEndpoint
        let bodyDict: [String: Any] = [
            "tableIdOfRSA": shareId,
            "interfaceVersion": Self.publicInterfaceVersion,
            "skey": Self.publicSkey,
        ]
        let body = try JSONSerialization.data(withJSONObject: bodyDict, options: [])
        let request = XBloomHTTPRequest(
            url: endpoint,
            method: "POST",
            headers: [
                "Content-Type": "application/json",
                "Accept": "application/json, text/plain, */*",
                "Referer": region.shareReferer,
            ],
            body: body,
            timeout: Self.timeoutSeconds
        )
        return try await send(request)
    }

    private func send(_ request: XBloomHTTPRequest) async throws -> Data {
        guard Self.allowedEndpoints.contains(request.url) else {
            throw XBloomImportError.invalidPayload("Disallowed xBloom endpoint")
        }
        let response: XBloomHTTPResponse
        do {
            response = try await transport(request)
        } catch let error as XBloomImportError {
            throw error
        } catch {
            throw XBloomImportError.networkFailure(error.localizedDescription)
        }
        if (300...399).contains(response.statusCode) {
            throw XBloomImportError.redirectBlocked
        }
        guard (200...299).contains(response.statusCode) else {
            throw XBloomImportError.httpStatus(response.statusCode)
        }
        if Self.contentLengthHeaderExceedsLimit(headers: response.headers, limit: Self.maxResponseBytes)
            || response.body.count > Self.maxResponseBytes {
            throw XBloomImportError.responseTooLarge
        }
        guard String(bytes: response.body, encoding: .utf8) != nil else {
            throw XBloomImportError.invalidPayload("Invalid UTF-8 response")
        }
        return response.body
    }

    static func contentLengthHeaderExceedsLimit(headers: [String: String], limit: Int) -> Bool {
        for (key, value) in headers where key.caseInsensitiveCompare("Content-Length") == .orderedSame {
            if let length = Int64(value.trimmingCharacters(in: .whitespacesAndNewlines)),
               length > Int64(limit) {
                return true
            }
        }
        return false
    }

    private static func makeURLSessionTransport(baseConfiguration: URLSessionConfiguration?) -> XBloomHTTPTransport {
        // Snapshot the optional configuration into a Sendable plist-free copy by creating a fresh ephemeral config per call.
        let protocolClasses = baseConfiguration?.protocolClasses
        let additionalHeaders = baseConfiguration?.httpAdditionalHeaders as? [String: String]
        return { request in
            var urlRequest = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: request.timeout)
            urlRequest.httpMethod = request.method
            urlRequest.httpBody = request.body
            for (header, value) in request.headers {
                urlRequest.setValue(value, forHTTPHeaderField: header)
            }

            let config = URLSessionConfiguration.ephemeral
            config.httpCookieAcceptPolicy = .never
            config.httpShouldSetCookies = false
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            config.timeoutIntervalForRequest = Self.timeoutSeconds
            config.timeoutIntervalForResource = Self.timeoutSeconds
            if let protocolClasses {
                config.protocolClasses = protocolClasses
            }
            if let additionalHeaders {
                config.httpAdditionalHeaders = additionalHeaders
            }

            let cancelBox = DelegateCancelBox()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let delegate = XBloomNoRedirectDelegate(
                        maxResponseBytes: Self.maxResponseBytes,
                        continuation: continuation
                    )
                    cancelBox.set(delegate)
                    let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                    let task = session.dataTask(with: urlRequest)
                    delegate.attach(session: session, task: task)
                    task.resume()
                }
            } onCancel: {
                cancelBox.cancel()
            }
        }
    }
}

private final class DelegateCancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var delegate: XBloomNoRedirectDelegate?
    private var cancelled = false

    func set(_ delegate: XBloomNoRedirectDelegate) {
        lock.lock()
        let shouldCancel = cancelled
        self.delegate = delegate
        lock.unlock()
        if shouldCancel {
            delegate.cancel()
        }
    }

    func cancel() {
        let target: XBloomNoRedirectDelegate?
        lock.lock()
        cancelled = true
        target = delegate
        lock.unlock()
        target?.cancel()
    }
}
