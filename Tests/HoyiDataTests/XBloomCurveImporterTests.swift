import Foundation
import Testing
@testable import HoyiData
@testable import HoyiProtocol

private final class StubXBloomURLProtocol: URLProtocol, @unchecked Sendable {
    struct Behavior: Sendable {
        let handler: @Sendable (URLRequest, StubXBloomURLProtocol) -> Void
    }

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var behaviors: [String: Behavior] = [:]
        private var recordedURLsById: [String: [URL]] = [:]

        func register(id: String, handler: @escaping @Sendable (URLRequest, StubXBloomURLProtocol) -> Void) {
            lock.lock()
            behaviors[id] = Behavior(handler: handler)
            recordedURLsById[id] = []
            lock.unlock()
        }

        func unregister(id: String) {
            lock.lock()
            behaviors.removeValue(forKey: id)
            recordedURLsById.removeValue(forKey: id)
            lock.unlock()
        }

        func record(id: String, url: URL) {
            lock.lock()
            recordedURLsById[id, default: []].append(url)
            lock.unlock()
        }

        func urls(id: String) -> [URL] {
            lock.lock()
            defer { lock.unlock() }
            return recordedURLsById[id] ?? []
        }

        func behavior(for id: String) -> Behavior? {
            lock.lock()
            defer { lock.unlock() }
            return behaviors[id]
        }
    }

    private static let registry = Registry()
    private let cancelLock = NSLock()
    private var cancelled = false

    static func register(id: String, handler: @escaping @Sendable (URLRequest, StubXBloomURLProtocol) -> Void) {
        registry.register(id: id, handler: handler)
    }

    static func unregister(id: String) {
        registry.unregister(id: id)
    }

    static func urlsRecorded(id: String) -> [URL] {
        registry.urls(id: id)
    }

    var isStopped: Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return cancelled
    }

    private static func protocolId(for request: URLRequest) -> String? {
        request.value(forHTTPHeaderField: "X-Hoyi-Test-Protocol-Id")
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let id = protocolId(for: request) else { return false }
        return registry.behavior(for: id) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let id = Self.protocolId(for: request),
              let behavior = Self.registry.behavior(for: id) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if let url = request.url {
            Self.registry.record(id: id, url: url)
        }
        behavior.handler(request, self)
    }

    override func stopLoading() {
        cancelLock.lock()
        cancelled = true
        cancelLock.unlock()
    }
}

@Suite("Zero-SSRF xBloom Importer")
struct XBloomCurveImporterTests {
    private static let allowedURLs: Set<URL> = [
        URL(string: "https://collective-api.xbloom.com/communityRecipe/recipe/detail")!,
        URL(string: "https://client-api.xbloom.com/RecipeDetail.html")!,
        URL(string: "https://clientcn-api.xbloomcoffee.cn/RecipeDetail.html")!,
    ]

    private let sampleDetailJSON = """
    {
      "info": "Operation Successful",
      "result": "success",
      "recipeVo": {
        "tableId": 39703,
        "theName": "Light Roast",
        "cupType": 1,
        "cupTypeName": "XPOD",
        "dose": 15.0,
        "grinderSize": 63.0,
        "isSetGrinderSize": 1,
        "rpm": 120,
        "pourCount": 2,
        "pourList": [
          {"theName": "Bloom", "volume": 50.0, "temperature": 93.0, "flowRate": 3.0, "pausing": 11, "pattern": 2},
          {"theName": "Pour1", "volume": 150.0, "temperature": 94.0, "flowRate": 3.5, "pausing": 5, "pattern": 2}
        ]
      }
    }
    """

    private final class RequestRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [XBloomHTTPRequest] = []
        func append(_ request: XBloomHTTPRequest) {
            lock.lock()
            items.append(request)
            lock.unlock()
        }
        func snapshot() -> [XBloomHTTPRequest] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }
    }

    @Test("importerUsesOnlyThreeHardcodedEndpointsForGlobalChinaAndCollective")
    func importerUsesOnlyThreeHardcodedEndpointsForGlobalChinaAndCollective() async throws {
        let recorder = RequestRecorder()
        let detailData = Data(sampleDetailJSON.utf8)

        let importer = XBloomCurveImporter { request in
            recorder.append(request)
            #expect(Self.allowedURLs.contains(request.url))
            #expect(request.method == "POST")
            #expect(request.timeout == 8)
            if request.url.host == "collective-api.xbloom.com" {
                let body = """
                {"code":200,"msg":"ok","data":{"shareRecipeLink":"https://share-h5.xbloomcoffee.cn/?id=cnToken%3D%3D"}}
                """
                return XBloomHTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"], body: Data(body.utf8))
            }
            return XBloomHTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"], body: detailData)
        }

        _ = try await importer.importFromLink("https://share-h5.xbloom.com/?id=globalTok%3D%3D")
        _ = try await importer.importFromLink("https://collective.xbloom.com/recipe/999")

        let requests = recorder.snapshot()
        #expect(requests.count == 3)
        #expect(requests.map(\.url) == [
            URL(string: "https://client-api.xbloom.com/RecipeDetail.html")!,
            URL(string: "https://collective-api.xbloom.com/communityRecipe/recipe/detail")!,
            URL(string: "https://clientcn-api.xbloomcoffee.cn/RecipeDetail.html")!,
        ])
        #expect(requests[0].headers["Referer"] == "https://share-h5.xbloom.com/")
        #expect(requests[2].headers["Referer"] == "https://share-h5.xbloomcoffee.cn/")
        let globalBody = try #require(try JSONSerialization.jsonObject(with: requests[0].body) as? [String: Any])
        #expect(globalBody["tableIdOfRSA"] as? String == "globalTok==")
        #expect(globalBody["interfaceVersion"] as? Int == 19700101)
        #expect(globalBody["skey"] as? String == "testskey")
        let collectiveBody = try #require(try JSONSerialization.jsonObject(with: requests[1].body) as? [String: Any])
        #expect(collectiveBody["id"] as? Int == 999)
        #expect(collectiveBody["type"] as? Int == 1)
    }

    @Test("importerRejectsRedirectOversizedBodyHttpErrorAndInvalidUTF8")
    func importerRejectsRedirectOversizedBodyHttpErrorAndInvalidUTF8() async {
        let redirectImporter = XBloomCurveImporter { _ in
            XBloomHTTPResponse(statusCode: 302, headers: ["Location": "http://127.0.0.1/secret"], body: Data())
        }
        await #expect(throws: XBloomImportError.redirectBlocked) {
            _ = try await redirectImporter.importFromLink("https://share-h5.xbloom.com/?id=abc")
        }

        let oversizedImporter = XBloomCurveImporter { _ in
            XBloomHTTPResponse(statusCode: 200, headers: [:], body: Data(repeating: 0x61, count: 1024 * 1024 + 1))
        }
        await #expect(throws: XBloomImportError.responseTooLarge) {
            _ = try await oversizedImporter.importFromLink("https://share-h5.xbloom.com/?id=abc")
        }

        let oversizedHeaderImporter = XBloomCurveImporter { _ in
            XBloomHTTPResponse(statusCode: 200, headers: ["content-length": "2097152"], body: Data("{}".utf8))
        }
        await #expect(throws: XBloomImportError.responseTooLarge) {
            _ = try await oversizedHeaderImporter.importFromLink("https://share-h5.xbloom.com/?id=abc")
        }

        let statusImporter = XBloomCurveImporter { _ in
            XBloomHTTPResponse(statusCode: 503, headers: [:], body: Data())
        }
        await #expect(throws: XBloomImportError.httpStatus(503)) {
            _ = try await statusImporter.importFromLink("https://share-h5.xbloom.com/?id=abc")
        }

        let invalidUTF8Importer = XBloomCurveImporter { _ in
            XBloomHTTPResponse(statusCode: 200, headers: [:], body: Data([0x7B, 0xFF, 0x7D]))
        }
        await #expect(throws: XBloomImportError.self) {
            _ = try await invalidUTF8Importer.importFromLink("https://share-h5.xbloom.com/?id=abc")
        }

        let ssrfCollectiveImporter = XBloomCurveImporter { _ in
            let body = #"{"code":200,"msg":"ok","data":{"shareRecipeLink":"http://127.0.0.1/admin"}}"#
            return XBloomHTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8))
        }
        await #expect(throws: XBloomImportError.self) {
            _ = try await ssrfCollectiveImporter.importFromLink("https://collective.xbloom.com/recipe/42")
        }
    }

    @Test("realURLSessionDelegateBlocksRedirectsAndEnforcesStreamingOneMiBCap")
    func realURLSessionDelegateBlocksRedirectsAndEnforcesStreamingOneMiBCap() async {
        // 1) Direct redirect test through real URLSession + XBloomNoRedirectDelegate + URLProtocol
        let redirectId = UUID().uuidString
        defer { StubXBloomURLProtocol.unregister(id: redirectId) }
        StubXBloomURLProtocol.register(id: redirectId) { request, proto in
            let target = URL(string: "http://127.0.0.1/should-never-be-fetched")!
            let redirectResp = HTTPURLResponse(
                url: request.url!,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": target.absoluteString]
            )!
            proto.client?.urlProtocol(proto, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirectResp)
            proto.client?.urlProtocolDidFinishLoading(proto)
        }

        let redirectConfig = URLSessionConfiguration.ephemeral
        redirectConfig.protocolClasses = [StubXBloomURLProtocol.self]
        redirectConfig.httpAdditionalHeaders = ["X-Hoyi-Test-Protocol-Id": redirectId]
        let redirectImporter = XBloomCurveImporter(sessionConfiguration: redirectConfig)

        await #expect(throws: XBloomImportError.redirectBlocked) {
            _ = try await redirectImporter.importFromLink("https://share-h5.xbloom.com/?id=abc")
        }
        #expect(StubXBloomURLProtocol.urlsRecorded(id: redirectId) == [
            URL(string: "https://client-api.xbloom.com/RecipeDetail.html")!,
        ])

        // 2) Streaming chunked >1 MiB test (no Content-Length) through real URLSession
        let streamId = UUID().uuidString
        defer { StubXBloomURLProtocol.unregister(id: streamId) }
        StubXBloomURLProtocol.register(id: streamId) { request, proto in
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            proto.client?.urlProtocol(proto, didReceive: resp, cacheStoragePolicy: .notAllowed)
            let chunk = Data(repeating: 0x41, count: 64 * 1024)
            for _ in 0..<20 { // 1.25 MiB streamed in 64 KiB chunks without Content-Length
                if proto.isStopped { return }
                proto.client?.urlProtocol(proto, didLoad: chunk)
            }
            if !proto.isStopped {
                proto.client?.urlProtocolDidFinishLoading(proto)
            }
        }

        let streamConfig = URLSessionConfiguration.ephemeral
        streamConfig.protocolClasses = [StubXBloomURLProtocol.self]
        streamConfig.httpAdditionalHeaders = ["X-Hoyi-Test-Protocol-Id": streamId]
        let streamImporter = XBloomCurveImporter(sessionConfiguration: streamConfig)

        await #expect(throws: XBloomImportError.responseTooLarge) {
            _ = try await streamImporter.importFromLink("https://share-h5.xbloom.com/?id=abc")
        }
    }

    @Test("noRedirectDelegateAlwaysPassesNilToCompletionHandler")
    func noRedirectDelegateAlwaysPassesNilToCompletionHandler() async throws {
        final class ResultBox: @unchecked Sendable {
            private let lock = NSLock()
            private var receivedNil = false
            private var cancelledDisposition = false

            func markRedirectNil() {
                lock.withLock { receivedNil = true }
            }

            func markCancelledDisposition() {
                lock.withLock { cancelledDisposition = true }
            }

            func snapshot() -> (receivedNil: Bool, cancelledDisposition: Bool) {
                lock.withLock { (receivedNil, cancelledDisposition) }
            }
        }
        let box = ResultBox()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let origin = URL(string: "https://client-api.xbloom.com/RecipeDetail.html")!
        let target = URL(string: "http://127.0.0.1/evil")!
        let task = session.dataTask(with: origin)
        let response = HTTPURLResponse(url: origin, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!

        await #expect(throws: XBloomImportError.redirectBlocked) {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<XBloomHTTPResponse, any Error>) in
                let delegate = XBloomNoRedirectDelegate(maxResponseBytes: XBloomCurveImporter.maxResponseBytes, continuation: continuation)
                delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: target)) { redirected in
                    if redirected == nil {
                        box.markRedirectNil()
                    }
                }
                delegate.urlSession(session, dataTask: task, didReceive: response) { disposition in
                    if disposition == .cancel {
                        box.markCancelledDisposition()
                    }
                }
            }
        }
        let result = box.snapshot()
        #expect(result.receivedNil)
        #expect(result.cancelledDisposition)
    }
}
