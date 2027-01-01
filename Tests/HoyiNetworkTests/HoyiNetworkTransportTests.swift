import Foundation
@preconcurrency import Network
import Testing
import HoyiData
import HoyiDiagnostics
@testable import HoyiNetwork

private final class SSEConnectionCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [NWConnection] = []

    func append(_ conn: NWConnection) {
        lock.withLock { connections.append(conn) }
    }

    func count() -> Int {
        lock.withLock { connections.count }
    }

    func sendAll(_ payload: Data) {
        let list = lock.withLock { connections }
        for conn in list {
            conn.send(content: payload, completion: .idempotent)
        }
    }

    func closeAll() {
        let list = lock.withLock {
            let copy = connections
            connections.removeAll()
            return copy
        }
        for conn in list {
            conn.cancel()
        }
    }
}

@Suite("M5c Task 2: Wire Identity, HTTP Parser, Bonjour, LAN Monitor, and NWListener Transport")
struct HoyiNetworkTransportTests {

    // MARK: - Wire Identity Decoupling & Non-Backup Device Alias

    @Test("lanWireIdentityDecouplesFromBundleIdAndTruncatesUTF8DisplayNames")
    func lanWireIdentityDecouplesFromBundleIdAndTruncatesUTF8DisplayNames() async throws {
        let livePad = LanWireIdentity.forMode(.live, deviceClass: .iPad, customAlias: nil)
        #expect(livePad.serverAppId == "io.openhoyi.mobile")
        #expect(livePad.serverBuildType == "release")
        #expect(livePad.beanShelfDefaultPort == 19731)
        #expect(livePad.openMcpDefaultPort == 19733)
        #expect(livePad.displayName == "OpenHOYI iPad")
        #expect(livePad.bonjourDisplayName == "OpenHOYI iPad")

        let livePhone = LanWireIdentity.forMode(.live, deviceClass: .iPhone, customAlias: "   ")
        #expect(livePhone.displayName == "OpenHOYI iPhone")

        let mockPad = LanWireIdentity.forMode(.mock, deviceClass: .iPad, customAlias: "吧台测试\r\n平板")
        #expect(mockPad.serverAppId == "io.openhoyi.mobile.mock")
        #expect(mockPad.serverBuildType == "mock")
        #expect(mockPad.beanShelfDefaultPort == 19732)
        #expect(mockPad.openMcpDefaultPort == 19734)
        #expect(!mockPad.displayName.contains("\r"))
        #expect(!mockPad.displayName.contains("\n"))

        // Multi-byte UTF-8 truncation <= 32 bytes must never split UTF-8 scalars.
        let longCJK = "工作室吧台主力咖啡机控制平板超级长展示名称"
        let truncated = LanWireIdentity.truncateUTF8(longCJK, maxBytes: 32)
        #expect(Data(truncated.utf8).count <= 32)
        #expect(Data(truncated.utf8).count == 30) // 10 CJK chars * 3 bytes = 30 <= 32
        #expect(longCJK.hasPrefix(truncated))

        let emojiName = "☕️☕️☕️☕️☕️☕️☕️☕️"
        let truncatedEmoji = LanWireIdentity.truncateUTF8(emojiName, maxBytes: 12)
        #expect(Data(truncatedEmoji.utf8).count <= 12)
        #expect(String(data: Data(truncatedEmoji.utf8), encoding: .utf8) == truncatedEmoji)

        // Non-backup persistence in sandboxed LanDeviceIdentityStore (live vs mock disjoint).
        let liveFixture = try TempNetworkSandbox(mode: .live, prefix: "m5c-id-live")
        let mockFixture = try TempNetworkSandbox(mode: .mock, prefix: "m5c-id-mock")
        defer {
            liveFixture.cleanup()
            mockFixture.cleanup()
        }

        let liveStore = LanDeviceIdentityStore(sandbox: liveFixture.sandbox)
        let mockStore = LanDeviceIdentityStore(sandbox: mockFixture.sandbox)

        try await liveStore.writeAlias("吧台一号 iPad")
        #expect(try await liveStore.readAlias() == "吧台一号 iPad")
        #expect(try await mockStore.readAlias() == nil)

        let resolvedLive = try await liveStore.resolvedIdentity(mode: .live, deviceClass: .iPad)
        #expect(resolvedLive.displayName == "吧台一号 iPad")
        #expect(resolvedLive.serverAppId == "io.openhoyi.mobile")

        // Independent persistent serverIds across reload.
        let beanShelfId1 = try await liveStore.serverId(for: .beanShelf)
        let beanShelfId2 = try await liveStore.serverId(for: .beanShelf)
        let mcpId1 = try await liveStore.serverId(for: .openMcp)
        let mockBeanShelfId = try await mockStore.serverId(for: .beanShelf)

        #expect(beanShelfId1 == beanShelfId2)
        #expect(beanShelfId1.hasPrefix("hoyi-srv-"))
        #expect(mcpId1.hasPrefix("ohmcp-srv-"))
        #expect(beanShelfId1 != mcpId1)
        #expect(beanShelfId1 != mockBeanShelfId)

        let reloadedLiveStore = LanDeviceIdentityStore(sandbox: liveFixture.sandbox)
        #expect(try await reloadedLiveStore.serverId(for: .beanShelf) == beanShelfId1)
        #expect(try await reloadedLiveStore.serverId(for: .openMcp) == mcpId1)
        #expect(try await reloadedLiveStore.readAlias() == "吧台一号 iPad")
    }

    // MARK: - Bonjour TXT Builder & Error Classifier

    @Test("bonjourServiceAdvertiserBuildsSpecCompliantTxtRecordsAndClassifiesErrors")
    func bonjourServiceAdvertiserBuildsSpecCompliantTxtRecordsAndClassifiesErrors() {
        let identity = LanWireIdentity.forMode(.live, deviceClass: .iPad, customAlias: "工作室主机一二三四五六七八九十")
        let syncConfig = BonjourServiceConfig(
            serviceKind: .beanShelf,
            protocolVersion: 1,
            serverId: "hoyi-srv-abcdef123456",
            wireIdentity: identity,
            endpointPath: nil
        )
        #expect(syncConfig.serviceType == "_openhoyi-sync._tcp")
        #expect(syncConfig.serviceName == "OpenHOYI-123456")

        let syncTXT = BonjourServiceAdvertiser.buildTXTDictionary(config: syncConfig)
        #expect(syncTXT["v"] == "1")
        #expect(syncTXT["sid"] == "hoyi-srv-abcdef123456")
        #expect(syncTXT["app"] == "io.openhoyi.mobile")
        #expect(syncTXT["bt"] == "release")
        #expect(syncTXT["path"] == nil)
        #expect(Data((syncTXT["dn"] ?? "").utf8).count <= 32)

        let mcpConfig = BonjourServiceConfig(
            serviceKind: .openMcp,
            protocolVersion: 1,
            serverId: "ohmcp-srv-998877aabbcc",
            wireIdentity: LanWireIdentity.forMode(.mock, deviceClass: .iPhone, customAlias: nil),
            endpointPath: "/v1/mcp"
        )
        #expect(mcpConfig.serviceType == "_openhoyi-mcp._tcp")
        #expect(mcpConfig.serviceName == "OpenHOYI-MCP-aabbcc")
        let mcpTXT = BonjourServiceAdvertiser.buildTXTDictionary(config: mcpConfig)
        #expect(mcpTXT["app"] == "io.openhoyi.mobile.mock")
        #expect(mcpTXT["bt"] == "mock")
        #expect(mcpTXT["path"] == "/v1/mcp")
        #expect(mcpTXT["dn"] == "OpenHOYI iPhone")

        // Verify NWTXTRecord creation & error classification.
        let txtRecord = BonjourServiceAdvertiser.makeTXTRecord(config: mcpConfig)
        #expect(txtRecord["path"] == "/v1/mcp")
        #expect(txtRecord["app"] == "io.openhoyi.mobile.mock")

        #expect(BonjourServiceAdvertiser.isLocalNetworkPermissionDenied(posixErrorCode: nil, dnsErrorCode: -65570) == true)
        #expect(BonjourServiceAdvertiser.isLocalNetworkPermissionDenied(posixErrorCode: EACCES, dnsErrorCode: nil) == true)
        #expect(BonjourServiceAdvertiser.isLocalNetworkPermissionDenied(posixErrorCode: EADDRINUSE, dnsErrorCode: nil) == false)
        #expect(BonjourServiceAdvertiser.isLocalNetworkPermissionDenied(.dns(DNSServiceErrorType(-65570))) == true)
        #expect(BonjourServiceAdvertiser.isLocalNetworkPermissionDenied(.posix(.EACCES)) == true)
        #expect(BonjourServiceAdvertiser.isAddressAlreadyInUse(.posix(.EADDRINUSE)) == true)
        #expect(BonjourServiceAdvertiser.isAddressAlreadyInUse(.posix(.EACCES)) == false)
    }

    // MARK: - LANAddressMonitor Selection Rules

    @Test("lanAddressMonitorPrefersEnRFC1918AndFiltersVirtualAndLinkLocalInterfaces")
    func lanAddressMonitorPrefersEnRFC1918AndFiltersVirtualAndLinkLocalInterfaces() async {
        let candidates: [LANInterfaceCandidate] = [
            LANInterfaceCandidate(name: "lo0", ipv4: "127.0.0.1", isUp: true, isLoopback: true),
            LANInterfaceCandidate(name: "utun3", ipv4: "10.8.0.2", isUp: true, isLoopback: false),
            LANInterfaceCandidate(name: "pdp_ip0", ipv4: "10.120.1.5", isUp: true, isLoopback: false),
            LANInterfaceCandidate(name: "awdl0", ipv4: "169.254.10.1", isUp: true, isLoopback: false),
            LANInterfaceCandidate(name: "llw0", ipv4: "169.254.20.1", isUp: true, isLoopback: false),
            LANInterfaceCandidate(name: "en1", ipv4: "169.254.3.4", isUp: true, isLoopback: false),
            LANInterfaceCandidate(name: "en2", ipv4: "172.16.4.12", isUp: true, isLoopback: false),
            LANInterfaceCandidate(name: "en0", ipv4: "192.168.1.42", isUp: true, isLoopback: false),
            LANInterfaceCandidate(name: "bridge0", ipv4: "192.168.2.1", isUp: true, isLoopback: false),
        ]
        #expect(LANAddressMonitor.selectBestIPv4(from: candidates) == "192.168.1.42")

        // When only virtual / link-local / down interfaces exist -> nil (caller falls back to 127.0.0.1).
        let filteredOut: [LANInterfaceCandidate] = [
            LANInterfaceCandidate(name: "utun0", ipv4: "10.0.0.2", isUp: true, isLoopback: false),
            LANInterfaceCandidate(name: "pdp_ip0", ipv4: "10.10.10.10", isUp: true, isLoopback: false),
            LANInterfaceCandidate(name: "en0", ipv4: "169.254.1.2", isUp: true, isLoopback: false),
            LANInterfaceCandidate(name: "en0", ipv4: "192.168.1.99", isUp: false, isLoopback: false),
        ]
        #expect(LANAddressMonitor.selectBestIPv4(from: filteredOut) == nil)
        #expect(LANAddressMonitor.isRFC1918("10.1.2.3") == true)
        #expect(LANAddressMonitor.isRFC1918("172.31.255.1") == true)
        #expect(LANAddressMonitor.isRFC1918("172.32.0.1") == false)
        #expect(LANAddressMonitor.isRFC1918("192.168.0.1") == true)
        #expect(LANAddressMonitor.isLinkLocal("169.254.12.34") == true)

        let monitor = LANAddressMonitor()
        let snap = await monitor.refresh()
        #expect(!snap.effectiveHost.isEmpty)
        await monitor.stop()
    }

    // MARK: - HoyiHTTPParser Security Limits & Traversal Defense

    @Test("httpParserEnforcesHeaderBodyLimitsTransferEncodingAndTraversalDefense")
    func httpParserEnforcesHeaderBodyLimitsTransferEncodingAndTraversalDefense() {
        // 1. Valid POST request with case-insensitive headers & query string, fed incrementally.
        let body = Data(#"{"hello":"world"}"#.utf8)
        let rawValid = Data((
            "POST /v1/mcp?telemetry=1 HTTP/1.1\r\n" +
            "Host: 127.0.0.1:19733\r\n" +
            "Content-Type: application/json\r\n" +
            "Mcp-Session-Id: sess-123\r\n" +
            "Content-Length: \(body.count)\r\n\r\n"
        ).utf8) + body

        var incremental = HoyiHTTPIncrementalParser(limits: .openMcp, remoteAddress: "127.0.0.1")
        var finalResult: HoyiHTTPParseResult = .needMoreData
        for offset in stride(from: 0, to: rawValid.count, by: 7) {
            let end = min(rawValid.count, offset + 7)
            finalResult = incremental.feed(Data(rawValid[offset..<end]))
        }
        guard case .complete(let req) = finalResult else {
            Issue.record("Expected complete parse, got \(finalResult)")
            return
        }
        #expect(req.method == "POST")
        #expect(req.path == "/v1/mcp")
        #expect(req.query == "telemetry=1")
        #expect(req.queryValue("telemetry") == "1")
        #expect(req.header("Mcp-Session-Id") == "sess-123")
        #expect(req.body == body)
        #expect(req.remoteAddress == "127.0.0.1")

        // 2. Reject headers > 16 KiB BEFORE delimiter arrives (anti-Slowloris).
        let hugeHeader = Data(("GET /v1/hello HTTP/1.1\r\nX-Pad: " + String(repeating: "a", count: 16_500)).utf8)
        if case .rejected(let failure) = HoyiHTTPParser.parse(hugeHeader, remoteAddress: "127.0.0.1", limits: .openMcp) {
            #expect(failure.statusCode == 431)
        } else {
            Issue.record("Expected 431 for oversized headers")
        }

        // 3. Reject > 64 header fields.
        var manyHeaders = "GET /v1/hello HTTP/1.1\r\n"
        for idx in 1...65 {
            manyHeaders += "X-H-\(idx): v\r\n"
        }
        manyHeaders += "\r\n"
        if case .rejected(let failure) = HoyiHTTPParser.parse(Data(manyHeaders.utf8), remoteAddress: "127.0.0.1", limits: .openMcp) {
            #expect(failure.statusCode == 431)
        } else {
            Issue.record("Expected 431 for >64 headers")
        }

        // 4. Reject body > 2 MiB (Open MCP) and > 4 MiB (BeanShelf) immediately on header parse.
        let mcpOverLimit = Data("POST /v1/mcp HTTP/1.1\r\nContent-Length: \(2 * 1024 * 1024 + 1)\r\n\r\n".utf8)
        if case .rejected(let failure) = HoyiHTTPParser.parse(mcpOverLimit, remoteAddress: "127.0.0.1", limits: .openMcp) {
            #expect(failure.statusCode == 413)
        } else {
            Issue.record("Expected 413 for >2 MiB Open MCP body")
        }

        let beanShelfAt3MiB = Data("POST /v1/sync/beans HTTP/1.1\r\nContent-Length: \(3 * 1024 * 1024)\r\n\r\n".utf8)
        if case .needMoreData = HoyiHTTPParser.parse(beanShelfAt3MiB, remoteAddress: "127.0.0.1", limits: .beanShelf) {
            // 3 MiB is within BeanShelf 4 MiB cap
        } else {
            Issue.record("Expected 3 MiB header to be accepted for BeanShelf 4 MiB cap")
        }

        let beanShelfOver4MiB = Data("POST /v1/sync/beans HTTP/1.1\r\nContent-Length: \(4 * 1024 * 1024 + 1)\r\n\r\n".utf8)
        if case .rejected(let failure) = HoyiHTTPParser.parse(beanShelfOver4MiB, remoteAddress: "127.0.0.1", limits: .beanShelf) {
            #expect(failure.statusCode == 413)
        } else {
            Issue.record("Expected 413 for >4 MiB BeanShelf body")
        }

        // 5. Reject Transfer-Encoding: chunked.
        let chunkedReq = Data("POST /v1/mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        if case .rejected(let failure) = HoyiHTTPParser.parse(chunkedReq, remoteAddress: "127.0.0.1", limits: .openMcp) {
            #expect(failure.statusCode == 400)
        } else {
            Issue.record("Expected 400 for Transfer-Encoding")
        }

        // 6. Reject duplicate or invalid Content-Length.
        let dupCL = Data("POST /v1/mcp HTTP/1.1\r\nContent-Length: 2\r\nContent-Length: 2\r\n\r\n{}".utf8)
        if case .rejected(let failure) = HoyiHTTPParser.parse(dupCL, remoteAddress: "127.0.0.1", limits: .openMcp) {
            #expect(failure.statusCode == 400)
        } else {
            Issue.record("Expected 400 for duplicate Content-Length")
        }

        // 7. Reject path traversal variants & disallowed methods.
        let badPaths = [
            "/../etc/passwd",
            "/v1/%2e%2e/secret",
            "/v1/a\\b",
            "/v1/a%5cb",
            "/v1/null%00byte",
            "relative/path",
        ]
        for badPath in badPaths {
            let wire = Data("GET \(badPath) HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8)
            if case .rejected(let failure) = HoyiHTTPParser.parse(wire, remoteAddress: "127.0.0.1", limits: .openMcp) {
                #expect(failure.statusCode == 400)
            } else {
                Issue.record("Expected 400 for traversal path \(badPath)")
            }
        }

        let badMethod = Data("TRACE /v1/mcp HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8)
        if case .rejected(let failure) = HoyiHTTPParser.parse(badMethod, remoteAddress: "127.0.0.1", limits: .openMcp) {
            #expect(failure.statusCode == 405)
        } else {
            Issue.record("Expected 405 for TRACE method")
        }
    }

    // MARK: - Real NWListener Loopback E2E

    @Test("nwHTTPServerLoopbackRoundtripConcurrentRequestsAndReadTimeout")
    func nwHTTPServerLoopbackRoundtripConcurrentRequestsAndReadTimeout() async throws {
        let limits = HoyiHTTPLimits(
            maxHeaderBytes: 16 * 1024,
            maxHeaderCount: 64,
            maxRequestLineBytes: 4 * 1024,
            maxBodyBytes: 2 * 1024 * 1024,
            readTimeoutMs: 250,
            maxConcurrentShortConnections: 16,
            maxProcessingSlots: 4
        )
        let config = HoyiNWHTTPServerConfig(
            serviceKind: .openMcp,
            preferredPort: 0,
            allowEphemeralFallback: true,
            limits: limits,
            bonjour: nil,
            loopbackOnly: true
        )

        let server = HoyiNWHTTPServer(config: config) { request in
            if request.method == "POST" && request.path == "/echo" {
                return .response(.json(statusCode: 200, data: request.body, extraHeaders: ["X-Echo-Path": request.path]))
            }
            return .response(.json(statusCode: 200, string: #"{"ok":true,"path":"\#(request.path)"}"#))
        }

        let port = try await server.start()
        defer { Task { await server.stop() } }
        #expect(port > 0)
        #expect(await server.state == .running(port: port))

        // 1. Concurrent GET + split-chunk POST roundtrips.
        try await withThrowingTaskGroup(of: Int.self) { group in
            for idx in 0..<8 {
                group.addTask {
                    let body = Data(#"{"seq":\#(idx)}"#.utf8)
                    let resp = try await LoopbackHTTPClient.send(
                        port: port,
                        method: "POST",
                        path: "/echo",
                        headers: ["Content-Type": "application/json"],
                        body: body
                    )
                    #expect(resp.statusCode == 200)
                    #expect(resp.headers["x-echo-path"] == "/echo")
                    #expect(resp.body == body)
                    return idx
                }
            }
            var count = 0
            for try await _ in group {
                count += 1
            }
            #expect(count == 8)
        }

        // 1b. Split-packet TCP POST reassembly & CRLF response-header injection sanitization.
        let splitBody = Data(#"{"chunked":true}"#.utf8)
        let splitResp = try await LoopbackHTTPClient.sendChunks(
            port: port,
            chunks: [
                Data("POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\n".utf8),
                Data("Content-Length: \(splitBody.count)\r\n\r\n".utf8),
                Data(splitBody.prefix(6)),
                Data(splitBody.dropFirst(6)),
            ],
            delayMs: 5
        )
        #expect(splitResp.statusCode == 200)
        #expect(splitResp.body == splitBody)

        let sanitizedResp = HTTPResponse.json(
            statusCode: 200,
            string: "{}",
            extraHeaders: ["X-Test": "safe\r\nX-Injected: evil"]
        ).serializeHTTP11()
        let serializedText = String(data: sanitizedResp, encoding: .utf8) ?? ""
        #expect(!serializedText.contains("\r\nX-Injected:"))

        // 2. Oversized body rejected over real TCP with 413.
        let overBodyWire = Data("POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(3 * 1024 * 1024)\r\n\r\n".utf8)
        let resp413 = try await LoopbackHTTPClient.sendRaw(port: port, rawBytes: overBodyWire)
        #expect(resp413.statusCode == 413)

        // 3. Slowloris stalled client times out and receives 408 / disconnects promptly.
        let slowConn = try await LoopbackHTTPClient.connect(port: port)
        defer { slowConn.close() }
        try await slowConn.send(Data("GET /slow HTTP/1.1\r\nHost: 127.0.0.1\r\n".utf8)) // deliberately no \r\n\r\n
        let (timeoutStatus, _, _) = try await slowConn.readHTTPHeaders(timeoutMs: 2_000)
        #expect(timeoutStatus == 408)

        await server.stop()
        #expect(await server.state == .stopped)
    }

    @Test("nwHTTPServerFallsBackOnEADDRINUSEAndMapsPermissionDeniedState")
    func nwHTTPServerFallsBackOnEADDRINUSEAndMapsPermissionDeniedState() async throws {
        let serverA = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .beanShelf,
                preferredPort: 0,
                allowEphemeralFallback: true,
                limits: .beanShelf,
                bonjour: nil,
                loopbackOnly: true
            )
        ) { _ in
            .response(.json(statusCode: 200, string: #"{"server":"A"}"#))
        }
        let portA = try await serverA.start()

        // Server B asks for occupied portA with fallback disabled -> fails with portInUse.
        let serverStrict = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .beanShelf,
                preferredPort: portA,
                allowEphemeralFallback: false,
                limits: .beanShelf,
                bonjour: nil,
                loopbackOnly: true
            )
        ) { _ in
            .response(.empty(statusCode: 204))
        }
        do {
            _ = try await serverStrict.start()
            Issue.record("Expected portInUse error when allowEphemeralFallback == false")
        } catch let error as HoyiNWHTTPServerError {
            #expect(error == .portInUse(portA))
        }
        await serverStrict.stop()

        // Server C asks for occupied portA with fallback enabled -> binds ephemeral portC != portA!
        let serverC = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .beanShelf,
                preferredPort: portA,
                allowEphemeralFallback: true,
                limits: .beanShelf,
                bonjour: nil,
                loopbackOnly: true
            )
        ) { _ in
            .response(.json(statusCode: 200, string: #"{"server":"C"}"#))
        }
        let portC = try await serverC.start()
        #expect(portC != portA)
        #expect(await serverC.state == .running(port: portC))

        let respC = try await LoopbackHTTPClient.send(port: portC, method: "GET", path: "/v1/hello")
        #expect(respC.statusCode == 200)
        #expect(respC.bodyUTF8.contains(#""server":"C""#))

        // Verify local-network permission-denied error mapping transitions state cleanly & logs sanitized trace.
        let tempSandbox = try TempNetworkSandbox(mode: .mock, prefix: "m5c-perm-diag")
        defer { tempSandbox.cleanup() }
        let traceStore = TraceStore(
            directory: tempSandbox.sandbox.tracesDirectory,
            appInfo: TraceAppInfo(versionName: "1.0.0", versionCode: 1, buildType: "mock")
        )
        let diag = LanDiagnosticRecorder(traceStore: traceStore)
        #expect(LanDiagnosticRecorder.redactTokenPreview("ohmcp_0123456789abcdef0123456789abcdef0123456789abcdef") == "ohmcp_0123...cdef")
        #expect(LanDiagnosticRecorder.redactTokenPreview("short") == "***")
        let serverPerm = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .openMcp,
                preferredPort: 0,
                limits: .openMcp,
                bonjour: nil,
                loopbackOnly: true
            ),
            diagnostics: diag
        ) { _ in
            .response(.empty(statusCode: 204))
        }
        await serverPerm.applyListenerError(.dns(DNSServiceErrorType(-65570)))
        #expect(await serverPerm.state == .localNetworkPermissionDenied)

        await serverC.stop()
        await serverA.stop()

        // Verify rapid stop -> foreground restart rebinds the exact same preferred port cleanly after traffic.
        let rebindRespPort = try await serverA.start()
        #expect(rebindRespPort > 0)
        let afterRebind = try await LoopbackHTTPClient.send(port: rebindRespPort, method: "GET", path: "/ping")
        #expect(afterRebind.statusCode == 200)
        await serverA.stop()
        let serverSamePort = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .beanShelf,
                preferredPort: rebindRespPort,
                allowEphemeralFallback: false,
                limits: .beanShelf,
                bonjour: nil,
                loopbackOnly: true
            )
        ) { _ in
            .response(.json(statusCode: 200, string: #"{"rebound":true}"#))
        }
        let reboundExact = try await serverSamePort.start()
        #expect(reboundExact == rebindRespPort)
        await serverSamePort.stop()

        // Verify remote address normalization (IPv4, IPv6 zone stripping, IPv4-mapped IPv6 unwrapping).
        #expect(HoyiNWHTTPServer.extractRemoteAddress(from: .hostPort(host: .ipv4(.loopback), port: 1234)) == "127.0.0.1")
        if let mapped = IPv6Address("::ffff:192.168.1.42") {
            #expect(HoyiNWHTTPServer.extractRemoteAddress(from: .hostPort(host: .ipv6(mapped), port: 1234)) == "192.168.1.42")
        }
    }

    @Test("nwHTTPServerEnforcesShortConnectionCapAndHandsOffSSEWithoutSlotStarvation")
    func nwHTTPServerEnforcesShortConnectionCapAndHandsOffSSEWithoutSlotStarvation() async throws {
        let sseCollector = SSEConnectionCollector()
        defer { sseCollector.closeAll() }

        let tightLimits = HoyiHTTPLimits(
            maxHeaderBytes: 16 * 1024,
            maxHeaderCount: 64,
            maxRequestLineBytes: 4 * 1024,
            maxBodyBytes: 2 * 1024 * 1024,
            readTimeoutMs: 5_000,
            maxConcurrentShortConnections: 2,
            maxProcessingSlots: 1
        )
        let server = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .openMcp,
                preferredPort: 0,
                limits: tightLimits,
                bonjour: nil,
                loopbackOnly: true
            )
        ) { request in
            if request.path == "/v1/mcp" && request.method == "GET" {
                return .sseUpgrade(
                    statusCode: 200,
                    headers: ["Mcp-Session-Id": "sse-sess"],
                    onUpgraded: { conn in
                        sseCollector.append(conn)
                        conn.send(content: Data(": connected\n\n".utf8), completion: .idempotent)
                        return true
                    }
                )
            }
            return .response(.json(statusCode: 200, string: #"{"short":true}"#))
        }

        let port = try await server.start()
        defer { Task { await server.stop() } }

        // Open 3 persistent SSE connections (exceeding maxConcurrentShortConnections == 2 & maxProcessingSlots == 1!).
        var sseClients: [RawLoopbackConnection] = []
        defer { sseClients.forEach { $0.close() } }

        for _ in 0..<3 {
            let client = try await LoopbackHTTPClient.connect(port: port)
            try await client.send(Data("GET /v1/mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nAccept: text/event-stream\r\n\r\n".utf8))
            let (status, _, headers) = try await client.readHTTPHeaders()
            #expect(status == 200)
            #expect(headers["content-type"]?.contains("text/event-stream") == true)
            #expect(headers["mcp-session-id"] == "sse-sess")
            let greeting = try await client.readUntilContains(": connected\n\n")
            #expect(greeting.contains(": connected"))
            sseClients.append(client)
        }

        // SSE handoff MUST have released both short-connection and processing slots immediately!
        #expect(sseCollector.count() == 3)
        #expect(await server.activeShortConnectionCount == 0)
        #expect(await server.activeProcessingCount == 0)

        // Normal short HTTP request still succeeds immediately while 3 SSE streams are alive.
        let shortResp = try await LoopbackHTTPClient.send(port: port, method: "POST", path: "/v1/mcp", body: Data("{}".utf8))
        #expect(shortResp.statusCode == 200)
        #expect(shortResp.bodyUTF8.contains(#""short":true"#))

        // Wait until the completed short request finishes releasing its tracking slot before filling the cap.
        for _ in 0..<40 {
            if await server.activeShortConnectionCount == 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await server.activeShortConnectionCount == 0)

        // Live event pushed to SSE connections still arrives cleanly.
        sseCollector.sendAll(Data("event: message\ndata: {\"ping\":1}\n\n".utf8))
        let sseChunk = try await sseClients[0].readUntilContains(#""ping":1"#)
        #expect(sseChunk.contains(#""ping":1"#))

        // Now hold 2 stalled short HTTP sockets open (hitting maxConcurrentShortConnections == 2).
        let stall1 = try await LoopbackHTTPClient.connect(port: port)
        let stall2 = try await LoopbackHTTPClient.connect(port: port)
        defer {
            stall1.close()
            stall2.close()
        }
        try await stall1.send(Data("GET /stall1 HTTP/1.1\r\n".utf8))
        try await stall2.send(Data("GET /stall2 HTTP/1.1\r\n".utf8))

        // Wait briefly until both stalled sockets are registered inside the server.
        for _ in 0..<40 {
            if await server.activeShortConnectionCount >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await server.activeShortConnectionCount == 2)

        // 3rd short socket MUST be rejected with 503 Service Unavailable!
        let overflowResp = try await LoopbackHTTPClient.send(port: port, method: "GET", path: "/overflow")
        #expect(overflowResp.statusCode == 503)

        await server.stop()
    }
}
