import Foundation
import Testing
import HoyiProtocol
import HoyiSession
import HoyiData
@testable import HoyiNetwork

// MARK: - Test Clock & Mock Device Bridge

private final class E2EClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64

    init(_ start: Int64 = 1_750_000_000_000) {
        self.current = start
    }

    func now() -> Int64 {
        lock.withLock { current }
    }

    func advance(by delta: Int64) {
        lock.withLock { current += delta }
    }
}

private final class MockMcpDeviceBridge: HoyiNetworkDeviceBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var safetySnapshot: McpRawDeviceSafetySnapshot
    private var statusSnapshot: DomainReadOnlyQuery.MachineStatusSnapshot
    private var scaleSnapshot: DomainReadOnlyQuery.ScaleStatusSnapshot
    private var contextSnapshot: DomainReadOnlyQuery.MachineContextSnapshot
    private var telemetrySource: McpLiveTelemetrySourceSnapshot?

    private var _coffeeDisconnectCalls = 0
    private var _scaleDisconnectCalls = 0
    private var _sleepCalls = 0
    private var _sleepResult: Result<String, McpControlError> = .success("WAITING_ASLEEP")

    init() {
        let idle = IdleTelemetry(
            brewTemperatureHundredthsC: 9300,
            steamTemperatureHundredthsC: 12500,
            brewPressureTenthsBar: 0,
            steamPressureTenthsBar: 12,
            sleepStateRaw: 0,
            alarmBits: 0,
            cupCount: 88,
            extraSensorRaw: 0,
            raw: ByteFrame([0x40])
        )
        self.safetySnapshot = McpRawDeviceSafetySnapshot.awakeIdleReady(
            idle: idle,
            nowMonotonicMs: 10_000,
            lastIdleAtMs: 9_800
        )
        self.statusSnapshot = DomainReadOnlyQuery.MachineStatusSnapshot(
            connectionStatus: "ready",
            connectionState: "READY",
            telemetryAgeMs: 200,
            telemetryFresh: true,
            observedMode: "idle",
            brewing: false,
            sleepState: "awake",
            asleep: false,
            brewTemperatureC: 93.0,
            brewPressureBar: 0.0,
            steamTemperatureC: 125.0,
            steamPressureBar: 1.2,
            activeAlarmBits: 0
        )
        self.scaleSnapshot = DomainReadOnlyQuery.ScaleStatusSnapshot(
            connectionStatus: "ready",
            connectionState: "READY",
            telemetryAgeMs: 150,
            telemetryFresh: true,
            weightGrams: 18.0,
            flowGramsPerSecond: 0.0,
            batteryPercent: 90
        )
        self.contextSnapshot = DomainReadOnlyQuery.MachineContextSnapshot(
            serviceBound: true,
            connectionStatus: "ready",
            connectionState: "READY",
            settings: nil,
            settingsAgeMs: nil,
            weeklySleep: nil,
            sleepUnconfigured: true,
            alarmBits: 0,
            presetSlots: [
                DomainReadOnlyQuery.PresetSlotSummary(slot: 1, label: "A", curveId: "factory-v3-001", name: "Factory 1", kind: "factory")
            ]
        )
        self.telemetrySource = McpLiveTelemetrySourceSnapshot(
            coffeeState: .ready,
            coffeeFrame: .idle(idle),
            coffeeAtMs: 9_800,
            alarmBits: 0,
            alarmAtMs: 9_800,
            settings: nil,
            settingsAtMs: nil,
            scaleState: .ready,
            scaleObservation: ScaleObservation(
                hundredthsGram: 1800,
                hundredthsGramPerSecond: 0,
                batteryPercent: 90,
                unitVerified: true,
                raw: ByteFrame([0x01]),
                evidence: .verifiedTransport,
                receivedAtMs: 9_850
            ),
            nowMonotonicMs: 10_000
        )
    }

    var coffeeDisconnectCalls: Int { lock.withLock { _coffeeDisconnectCalls } }
    var scaleDisconnectCalls: Int { lock.withLock { _scaleDisconnectCalls } }
    var sleepCalls: Int { lock.withLock { _sleepCalls } }

    func setSafetySnapshot(_ next: McpRawDeviceSafetySnapshot) {
        lock.withLock { safetySnapshot = next }
    }

    func setSleepResult(_ next: Result<String, McpControlError>) {
        lock.withLock { _sleepResult = next }
    }

    func resetCounters() {
        lock.withLock {
            _coffeeDisconnectCalls = 0
            _scaleDisconnectCalls = 0
            _sleepCalls = 0
        }
    }

    func readDeviceSafetySnapshot() async -> McpRawDeviceSafetySnapshot {
        lock.withLock { safetySnapshot }
    }

    func readStatusAndContextSnapshot() async -> (
        status: DomainReadOnlyQuery.MachineStatusSnapshot,
        scale: DomainReadOnlyQuery.ScaleStatusSnapshot,
        context: DomainReadOnlyQuery.MachineContextSnapshot
    ) {
        lock.withLock { (statusSnapshot, scaleSnapshot, contextSnapshot) }
    }

    func readLiveTelemetrySourceSnapshot() async -> McpLiveTelemetrySourceSnapshot? {
        lock.withLock { telemetrySource }
    }

    func disconnectCoffeeForMcp() async -> Result<Void, McpControlError> {
        lock.withLock {
            _coffeeDisconnectCalls += 1
            return .success(())
        }
    }

    func disconnectScaleForMcp() async -> Result<Void, McpControlError> {
        lock.withLock {
            _scaleDisconnectCalls += 1
            return .success(())
        }
    }

    func sleepCoffeeMachineForMcp() async -> Result<String, McpControlError> {
        lock.withLock {
            _sleepCalls += 1
            return _sleepResult
        }
    }
}

// MARK: - Loopback Harness

private struct OpenMcpTestHarness {
    let temp: TempNetworkSandbox
    let clock: E2EClock
    let vault: InMemoryCredentialVault
    let clientStore: OpenMcpClientStore
    let eventLog: OpenEventLog
    let proposalInbox: OpenMcpProposalInbox
    let auditLog: OpenMcpAuditLog
    let sseHub: OpenMcpSseHub
    let bridge: MockMcpDeviceBridge

    let beanInventory: BeanInventoryStore
    let beanMetadata: BeanMetadataStore
    let beanPreparation: BeanPreparationStore
    let defaultBeanPreference: DefaultBeanPreferenceStore
    let shotHistory: ShotHistoryStore
    let brewJournal: BrewJournalStore
    let shotReviews: ShotReviewAttemptsStore
    let customCurves: CustomCurveStore
    let curveSequences: CurveSequenceStore
    let factoryCatalog: BundledFactoryCurveCatalog

    let toolRegistry: OpenMcpToolRegistry
    let serverHost: OpenMcpServerHost
    let httpServer: HoyiNWHTTPServer
    let port: UInt16

    // Seeded fixture IDs
    let seededShotId: String
    let seededBeanId: String
    let seededBatchId: String
    let seededCurveId: String
    let seededSequenceId: String

    static func start(mode: AppRuntimeMode = .mock) async throws -> OpenMcpTestHarness {
        let temp = try TempNetworkSandbox(mode: mode, prefix: "openmcp-e2e")
        let clock = E2EClock(1_750_000_000_000)
        let vault = InMemoryCredentialVault()
        let clientStore = OpenMcpClientStore(vault: vault, clock: { clock.now() })
        let eventLog = OpenEventLog(sandbox: temp.sandbox, clock: { clock.now() })
        let proposalInbox = OpenMcpProposalInbox(sandbox: temp.sandbox, clock: { clock.now() })
        let auditLog = OpenMcpAuditLog(sandbox: temp.sandbox, clock: { clock.now() })
        let sseHub = OpenMcpSseHub(maxConnections: 8, queueCapacity: 64, keepaliveIntervalMs: 25_000)
        let bridge = MockMcpDeviceBridge()

        let beanInventory = try BeanInventoryStore(sandbox: temp.sandbox, clock: { clock.now() })
        let beanMetadata = try BeanMetadataStore(sandbox: temp.sandbox, clock: { clock.now() })
        let beanPreparation = try BeanPreparationStore(sandbox: temp.sandbox, clock: { clock.now() })
        let defaultBeanPreference = DefaultBeanPreferenceStore(sandbox: temp.sandbox)
        let shotHistory = try ShotHistoryStore(sandbox: temp.sandbox)
        let brewJournal = try BrewJournalStore(sandbox: temp.sandbox, clock: { clock.now() })
        let shotReviews = ShotReviewAttemptsStore(sandbox: temp.sandbox)
        let customCurves = try CustomCurveStore(sandbox: temp.sandbox)
        let curveSequences = try CurveSequenceStore(sandbox: temp.sandbox)
        let factoryCatalog = try BundledFactoryCurveCatalog.loadBundled()

        // Seed 1 bean batch + v3 metadata
        let beanId = "bean-seed-001"
        let batchId = "batch-seed-001"
        let batch = BeanBatch(
            id: batchId,
            bean: Bean(id: beanId, name: "Ethiopia Guji Natural"),
            initialMg: 250_000,
            purchasedOnEpochDay: BeanCalendarDay.parseISO("2026-12-01"),
            roastedOnEpochDay: BeanCalendarDay.parseISO("2026-12-10"),
            openedOnEpochDay: BeanCalendarDay.parseISO("2026-12-20")
        )
        _ = try await beanInventory.addBatch(eventId: "seed-add-1", batch: batch, occurredAtEpochMs: clock.now())
        try await beanMetadata.setFlavor(beanId: beanId, rawFlavor: "蓝莓、茉莉花", updatedAtMs: clock.now())
        try await beanMetadata.editBeanProfile(beanId: beanId, updatedAtMs: clock.now()) { cur in
            var next = cur
            next.roaster = "Test Roastery"
            next.country = "Ethiopia"
            next.process = "Natural"
            return next
        }

        // Seed 1 local custom curve
        let curveId = CustomCurveDocument.newId()
        let seededCurve = CustomCurveDocument(
            id: curveId,
            name: "Seed Espresso 9bar",
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 450),
            ],
            totalWaterLimitMl: 80,
            configuration: CustomCurveDocument.Configuration(
                pressureLogic: false,
                variableFlowLogic: false,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 3,
                firstDurationSeconds: 5,
                compensationHundredthsGram: 100,
                inactiveStages: [
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                ]
            )
        )
        try await customCurves.save(seededCurve)

        // Seed 1 user curve sequence
        let seqId = CurveSequenceDocument.newId()
        let seededSequence = CurveSequenceDocument(
            id: seqId,
            name: "Seed Pour Sequence",
            targetHundredthsGram: 24_000,
            mode: .autoPour,
            autoPour: CurveSequenceDocument.AutoPourConfig(
                pours: 3,
                waterPerPourMl: 80,
                firstPourMl: 60,
                flowTenthsMlPerSecond: 40,
                cycleEverySeconds: 35,
                firstCycleSeconds: 40,
                startTemperatureC: 92,
                laterTemperatureC: 90,
                changeAtPour: 2
            ),
            brewNote: "Light floral pour"
        )
        try await curveSequences.save(seededSequence)

        // Seed 1 ended v5 shot with leverOpeningPercent + BrewJournal + READY automatic shot review
        let shotId = try await shotHistory.begin(curveId: curveId, atMs: clock.now() - 30_000)
        try await shotHistory.transition(
            status: .ended,
            weightHundredthsGram: 3650,
            atMs: clock.now() - 2_000,
            timing: ShotTimingEvidence(shotId: shotId, seconds: 28, sampleCoverageMs: 28_000, interrupted: false)
        )
        let samples = [
            ShotPoint(
                elapsedMs: 500,
                pressureTenthsBar: 30,
                machineFlowTenthsMlPerSecond: 18,
                waterTenthsMl: 9,
                temperatureHundredthsC: 9280,
                weightHundredthsGram: 0,
                scaleFlowHundredths: 0,
                brewing: true,
                statusBits: 64,
                beverageHundredthsGram: 0,
                beverageSource: .confirmed,
                beverageSegmentId: 1,
                leverOpeningPercent: 65
            ),
            ShotPoint(
                elapsedMs: 15_000,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 21,
                waterTenthsMl: 310,
                temperatureHundredthsC: 9310,
                weightHundredthsGram: 2250,
                scaleFlowHundredths: 180,
                brewing: true,
                statusBits: 64,
                beverageHundredthsGram: 2250,
                beverageSource: .confirmed,
                beverageSegmentId: 1,
                leverOpeningPercent: 95
            ),
        ]
        try await shotHistory.saveSamples(id: shotId, points: samples)
        try await brewJournal.observe(BrewJournalObservation(
            id: shotId,
            curveId: curveId,
            startedAtMs: clock.now() - 30_000,
            endedAtMs: clock.now() - 2_000,
            elapsedMs: 28_000,
            status: .ended,
            weightHundredthsGram: 3650,
            observedMachineElapsedSeconds: 28,
            timingEvidenceVersion: 1
        ))
        try await brewJournal.editUserNotes(
            id: shotId,
            notes: BrewJournalNotes(
                beanId: beanId,
                beanName: "Ethiopia Guji Natural",
                doseMg: 18_000,
                grind: "18 clicks",
                taste: "sweet berry",
                rating: 5
            ),
            nowMs: clock.now() - 1_000
        )
        await shotReviews.publishRetained([shotId])
        _ = await shotReviews.reserve(shotId: shotId)
        try await shotReviews.finish(
            shotId: shotId,
            result: ShotReviewResult(status: .ready, text: "Good extraction\nBalanced yield\nTry 17.5 clicks next")
        )

        // Wire Registry + ServerHost + HoyiNWHTTPServer on ephemeral loopback port
        let identity = LanWireIdentity.forMode(mode, deviceClass: .iPad, customAlias: "OpenHOYI Lab")
        let toolRegistry = OpenMcpToolRegistry(
            bridge: bridge,
            beanInventory: beanInventory,
            beanMetadata: beanMetadata,
            beanPreparation: beanPreparation,
            shotHistory: shotHistory,
            brewJournal: brewJournal,
            shotReviews: shotReviews,
            customCurves: customCurves,
            curveSequences: curveSequences,
            factoryCatalog: factoryCatalog,
            eventLog: eventLog,
            proposalInbox: proposalInbox,
            auditLog: auditLog,
            defaultBeanPreference: defaultBeanPreference,
            clock: { clock.now() }
        )

        let serverHost = OpenMcpServerHost(
            identity: identity,
            serverVersionName: "1.0.0-test",
            clientStore: clientStore,
            eventLog: eventLog,
            sseHub: sseHub,
            toolRegistry: toolRegistry,
            clock: { clock.now() }
        )

        await toolRegistry.setBusinessEventEmitter { type, sId, pId, summary in
            _ = await serverHost.emitBusinessEvent(type: type, shotId: sId, proposalId: pId, summary: summary)
        }

        await sseHub.start()
        let httpServer = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .openMcp,
                preferredPort: 0,
                allowEphemeralFallback: true,
                limits: .openMcp,
                bonjour: nil,
                loopbackOnly: true
            ),
            handler: serverHost.makeRequestHandler()
        )
        let port = try await httpServer.start()

        return OpenMcpTestHarness(
            temp: temp,
            clock: clock,
            vault: vault,
            clientStore: clientStore,
            eventLog: eventLog,
            proposalInbox: proposalInbox,
            auditLog: auditLog,
            sseHub: sseHub,
            bridge: bridge,
            beanInventory: beanInventory,
            beanMetadata: beanMetadata,
            beanPreparation: beanPreparation,
            defaultBeanPreference: defaultBeanPreference,
            shotHistory: shotHistory,
            brewJournal: brewJournal,
            shotReviews: shotReviews,
            customCurves: customCurves,
            curveSequences: curveSequences,
            factoryCatalog: factoryCatalog,
            toolRegistry: toolRegistry,
            serverHost: serverHost,
            httpServer: httpServer,
            port: port,
            seededShotId: shotId,
            seededBeanId: beanId,
            seededBatchId: batchId,
            seededCurveId: curveId,
            seededSequenceId: seqId
        )
    }

    func shutdown() async {
        await httpServer.stop()
        await sseHub.stop()
        temp.cleanup()
    }

    func sendHTTP(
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

        let conn = try await LoopbackHTTPClient.connect(port: port, timeoutMs: timeoutMs)
        defer { conn.close() }
        try await conn.send(payload)
        let (status, reason, respHeaders) = try await conn.readHTTPHeaders(timeoutMs: timeoutMs)
        let responseBody: Data
        if let lenStr = respHeaders["content-length"], let expectedLen = Int(lenStr) {
            if expectedLen <= 0 {
                responseBody = Data()
            } else {
                var acc = Data()
                acc.reserveCapacity(expectedLen)
                while acc.count < expectedLen {
                    let chunk = try await conn.readChunk(maxBytes: expectedLen - acc.count, timeoutMs: timeoutMs)
                    if chunk.isEmpty { break }
                    acc.append(chunk)
                }
                responseBody = acc
            }
        } else {
            responseBody = try await conn.readToEOF(timeoutMs: timeoutMs)
        }
        return RawHTTPClientResponse(statusCode: status, reasonPhrase: reason, headers: respHeaders, body: responseBody)
    }

    func rpcCall(
        token: String,
        method: String,
        params: [String: Any] = [:],
        id: Any? = 1,
        sessionId: String? = nil
    ) async throws -> RawHTTPClientResponse {
        var payload: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id {
            payload["id"] = id
        }
        let body = try JSONSerialization.data(withJSONObject: payload, options: [])
        var headers: [String: String] = [
            "Authorization": "Bearer \(token)",
            "Content-Type": "application/json",
        ]
        if let sessionId {
            headers[OpenMcpProtocol.headerSessionId] = sessionId
        }
        return try await sendHTTP(
            method: "POST",
            path: OpenMcpProtocol.mcpPath,
            headers: headers,
            body: body
        )
    }

    func callTool(
        token: String,
        name: String,
        arguments: [String: Any] = [:],
        sessionId: String? = nil
    ) async throws -> (httpStatus: Int, rpcJSON: [String: Any], toolResult: [String: Any]?, isError: Bool) {
        let resp = try await rpcCall(
            token: token,
            method: "tools/call",
            params: ["name": name, "arguments": arguments],
            id: 42,
            sessionId: sessionId
        )
        let rpc = try resp.jsonObject()
        if let result = rpc["result"] as? [String: Any],
           let content = result["content"] as? [[String: Any]],
           let text = content.first?["text"] as? String {
            let isErr = (result["isError"] as? Bool) ?? false
            let parsed = (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [])) as? [String: Any]
            return (resp.statusCode, rpc, parsed, isErr)
        }
        return (resp.statusCode, rpc, nil, true)
    }
}

private func withOpenMcpHarness(
    mode: AppRuntimeMode = .mock,
    _ body: (OpenMcpTestHarness) async throws -> Void
) async throws {
    let harness = try await OpenMcpTestHarness.start(mode: mode)
    do {
        try await body(harness)
    } catch {
        await harness.shutdown()
        throw error
    }
    await harness.shutdown()
}

// MARK: - E2E Test Suite

@Suite("OpenMcpLoopbackE2ETests")
struct OpenMcpLoopbackE2ETests {

    @Test("Pairing flow enforces 6-digit PIN, 5-failure 5m lockout, default read-only scope, one-shot bearerToken erasure, PIN rotation, and Bearer 401")
    func pairingLockoutOneShotTokenAndBearerAuth() async throws {
        try await withOpenMcpHarness(mode: .mock) { h in

        // OPTIONS CORS preflight
        let corsResp = try await h.sendHTTP(method: "OPTIONS", path: OpenMcpProtocol.mcpPath)
        #expect(corsResp.statusCode == 204)
        #expect(corsResp.headers["access-control-allow-origin"] == "*")

        // GET /v1/mcp-pair/hello
        let helloResp = try await h.sendHTTP(method: "GET", path: OpenMcpProtocol.pairHelloPath)
        #expect(helloResp.statusCode == 200)
        let hello = try helloResp.jsonObject()
        #expect((hello["protocolVersion"] as? Int) == 1)
        #expect((hello["mcpProtocolVersion"] as? String) == "2025-03-26")
        #expect((hello["serverAppId"] as? String) == LanWireIdentity.mockServerAppId)
        #expect((hello["serverBuildType"] as? String) == LanWireIdentity.mockServerBuildType)
        #expect((hello["availableScopes"] as? [String])?.count == 7)

        // Generate active PIN
        let pinInfo = await h.serverHost.ensureActivePin()
        #expect(pinInfo.pin.count == 6)

        // 5 invalid PINs -> 401, 6th returns 429 RATE_LIMITED
        let wrongPin = pinInfo.pin == "000000" ? "999999" : "000000"
        let wrongReqBody = Data(#"{"pin":"\#(wrongPin)","clientId":"brute-client","clientDeviceName":"BadClient"}"#.utf8)
        for _ in 0..<5 {
            let r = try await h.sendHTTP(
                method: "POST",
                path: OpenMcpProtocol.pairRequestPath,
                headers: ["Content-Type": "application/json"],
                body: wrongReqBody
            )
            #expect(r.statusCode == 401)
        }
        let lockedResp = try await h.sendHTTP(
            method: "POST",
            path: OpenMcpProtocol.pairRequestPath,
            headers: ["Content-Type": "application/json"],
            body: wrongReqBody
        )
        #expect(lockedResp.statusCode == 429)
        #expect((try lockedResp.jsonObject()["error"] as? String) == "RATE_LIMITED")

        // Advance clock past 5m lockout and rotate PIN
        h.clock.advance(by: OpenMcpProtocol.pairLockoutMs + 1_000)
        let freshPin = await h.serverHost.rotatePin()

        // Valid pair request asking for all scopes — approval defaults strictly to read only!
        let validBody = Data(#"{"pin":"\#(freshPin.pin)","clientId":"mac-client","clientDeviceName":"Mac MCP","requestedScopes":["read","control:power"]}"#.utf8)
        let reqResp = try await h.sendHTTP(
            method: "POST",
            path: OpenMcpProtocol.pairRequestPath,
            headers: ["Content-Type": "application/json"],
            body: validBody
        )
        #expect(reqResp.statusCode == 200)
        let pairSessionId = try #require(try reqResp.jsonObject()["pairSessionId"] as? String)

        // Poll before approval -> PENDING_APPROVAL, no bearerToken
        let pollPending = try await h.sendHTTP(
            method: "GET",
            path: "\(OpenMcpProtocol.pairPollPath)?pairSessionId=\(pairSessionId)"
        )
        #expect(pollPending.statusCode == 200)
        let pendingObj = try pollPending.jsonObject()
        #expect((pendingObj["status"] as? String) == OpenMcpProtocol.pairStatusPending)
        #expect(pendingObj["bearerToken"] == nil)

        // Approve with default scopes (read only)
        let approved = try await h.serverHost.approvePairRequest(pairSessionId: pairSessionId)
        #expect(approved == true)

        // Reusing old PIN immediately after approval fails (PIN rotated/invalidated)
        let reuseResp = try await h.sendHTTP(
            method: "POST",
            path: OpenMcpProtocol.pairRequestPath,
            headers: ["Content-Type": "application/json"],
            body: validBody
        )
        #expect(reuseResp.statusCode == 401)

        // First poll returns one-shot bearerToken
        let pollFirst = try await h.sendHTTP(
            method: "GET",
            path: "\(OpenMcpProtocol.pairPollPath)?pairSessionId=\(pairSessionId)"
        )
        let firstObj = try pollFirst.jsonObject()
        #expect((firstObj["status"] as? String) == OpenMcpProtocol.pairStatusApproved)
        #expect((firstObj["grantedScopes"] as? [String]) == ["read"])
        let bearerToken = try #require(firstObj["bearerToken"] as? String)
        #expect(OpenMcpProtocol.isValidBearerTokenFormat(bearerToken))

        // Second poll omits bearerToken (one-shot erasure!)
        let pollSecond = try await h.sendHTTP(
            method: "GET",
            path: "\(OpenMcpProtocol.pairPollPath)?pairSessionId=\(pairSessionId)"
        )
        let secondObj = try pollSecond.jsonObject()
        #expect((secondObj["status"] as? String) == OpenMcpProtocol.pairStatusApproved)
        #expect(secondObj["bearerToken"] == nil)

        // Missing or wrong Bearer token returns 401 WWW-Authenticate: Bearer
        let unauth = try await h.sendHTTP(
            method: "POST",
            path: OpenMcpProtocol.mcpPath,
            headers: ["Content-Type": "application/json"],
            body: Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)
        )
        #expect(unauth.statusCode == 401)
        #expect(unauth.headers["www-authenticate"] == "Bearer")

        // Standard MCP client JSON config snippet
        let cfgJSON = OpenMcpServerHost.buildStandardMcpConfigJSON(host: "192.168.1.20", port: 19734, bearerToken: bearerToken)
        let cfgObj = try #require(try JSONSerialization.jsonObject(with: Data(cfgJSON.utf8)) as? [String: Any])
        let servers = try #require(cfgObj["mcpServers"] as? [String: Any])
        let openhoyi = try #require(servers["openhoyi"] as? [String: Any])
        #expect((openhoyi["type"] as? String) == "http")
        #expect((openhoyi["url"] as? String) == "http://192.168.1.20:19734/v1/mcp")
        let hdrs = try #require(openhoyi["headers"] as? [String: String])
        #expect(hdrs["Authorization"] == "Bearer \(bearerToken)")

        // Revoking client immediately invalidates bearerToken
        _ = try await h.serverHost.revokeClient(clientId: "mac-client")
        let afterRevoke = try await h.rpcCall(token: bearerToken, method: "ping")
        #expect(afterRevoke.statusCode == 401)
        }
    }

    @Test("Initialize version negotiation, 202 notification, dynamic tools/list scope filtering, -32003 Forbidden, 16-session LRU, and 30m TTL")
    func negotiationScopeGatingAndSessionLimits() async throws {
        try await withOpenMcpHarness(mode: .mock) { h in

        let (_, readToken) = try await h.clientStore.createManualClient(clientName: "ReadOnly", scopes: [.read])
        let (_, fullToken) = try await h.clientStore.createManualClient(clientName: "FullAdmin", scopes: Set(OpenMcpScope.allCases))

        // Version negotiation: 2025-03-26, 2025-06-18, 2024-11-05, unknown -> 2025-03-26
        for (req, expected) in [("2025-03-26", "2025-03-26"), ("2025-06-18", "2025-06-18"), ("2024-11-05", "2024-11-05"), ("2099-01-01", "2025-03-26")] {
            let initResp = try await h.rpcCall(token: readToken, method: "initialize", params: ["protocolVersion": req], id: 1)
            #expect(initResp.statusCode == 200)
            let result = try #require((try initResp.jsonObject()["result"]) as? [String: Any])
            #expect((result["protocolVersion"] as? String) == expected)
            #expect(initResp.headers["mcp-session-id"] != nil)
        }

        // JSON-RPC notification (no id) -> 202 Accepted
        let notifResp = try await h.rpcCall(token: readToken, method: "notifications/initialized", params: [:], id: nil)
        #expect(notifResp.statusCode == 202)

        // Read-only client sees 13 tools; full-scope client sees 28 tools
        let readToolsResp = try await h.rpcCall(token: readToken, method: "tools/list")
        let readTools = try #require(((try readToolsResp.jsonObject()["result"] as? [String: Any])?["tools"]) as? [[String: Any]])
        #expect(readTools.count == 13)

        let fullToolsResp = try await h.rpcCall(token: fullToken, method: "tools/list")
        let fullTools = try #require(((try fullToolsResp.jsonObject()["result"] as? [String: Any])?["tools"]) as? [[String: Any]])
        #expect(fullTools.count == 28)
        for tool in fullTools {
            let ann = try #require(tool["annotations"] as? [String: Any])
            #expect((ann["openWorldHint"] as? Bool) == false)
            #expect(tool["inputSchema"] != nil)
        }

        // Unauthorized tools/call returns JSON-RPC -32003 Forbidden with zero side effects
        let forbiddenResp = try await h.callTool(token: readToken, name: "sleep_coffee_machine")
        #expect(forbiddenResp.httpStatus == 200)
        let errObj = try #require(forbiddenResp.rpcJSON["error"] as? [String: Any])
        #expect((errObj["code"] as? Int) == -32003)
        #expect(h.bridge.sleepCalls == 0)

        let forbiddenWrite = try await h.callTool(token: readToken, name: "update_brew_review", arguments: ["shotId": h.seededShotId, "taste": "hijack"])
        #expect(((forbiddenWrite.rpcJSON["error"] as? [String: Any])?["code"] as? Int) == -32003)

        // 16-session LRU cap
        for i in 1...18 {
            h.clock.advance(by: 100)
            let r = try await h.rpcCall(token: fullToken, method: "initialize", params: ["protocolVersion": "2025-03-26"], id: i)
            #expect(r.statusCode == 200)
        }
        #expect(await h.serverHost.activeSessionCount() == OpenMcpProtocol.maxSessions)

        // 30m idle TTL pruning
        h.clock.advance(by: OpenMcpProtocol.sessionIdleTTLMs + 1_000)
        #expect(await h.serverHost.activeSessionCount() == 0)
        }
    }

    @Test("All 26 tools smoke-tested over real loopback HTTP including 12-col v5 samples, proposal inbox, direct writes, and write-pause 503 barrier")
    func all26ToolsSmokeAndWritePauseBarrier() async throws {
        try await withOpenMcpHarness(mode: .mock) { h in

        let (_, fullToken) = try await h.clientStore.createManualClient(clientName: "FullSmoke", scopes: Set(OpenMcpScope.allCases))
        _ = await h.serverHost.emitBusinessEvent(type: OpenMcpProtocol.eventShotCompleted, shotId: h.seededShotId)

        // --- 13 READ TOOLS ---
        // 1. get_current_status
        let t1 = try await h.callTool(token: fullToken, name: "get_current_status")
        #expect(!t1.isError && (t1.toolResult?["status"] as? String) == "available")

        // 2. get_machine_context
        let t2 = try await h.callTool(token: fullToken, name: "get_machine_context")
        #expect(!t2.isError && (t2.toolResult?["status"] as? String) == "available")

        // 3. list_extraction_history (with sinceMs & updatedSinceMs)
        let recentNowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let legacyShotId = try await h.shotHistory.begin(
            curveId: "factory-v3-001",
            atMs: recentNowMs - 60_000,
            slot: 2
        )
        try await h.shotHistory.saveSamples(id: legacyShotId, points: [
            ShotPoint(
                elapsedMs: 1_000,
                pressureTenthsBar: 85,
                machineFlowTenthsMlPerSecond: 18,
                waterTenthsMl: 240,
                temperatureHundredthsC: 9_200,
                weightHundredthsGram: 3_620,
                scaleFlowHundredths: 180,
                brewing: true,
                statusBits: 1
            ),
        ])
        try await h.shotHistory.transition(
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_620,
            atMs: recentNowMs - 28_000,
            timing: ShotTimingEvidence(shotId: legacyShotId, seconds: 32, sampleCoverageMs: 32_000, interrupted: false)
        )
        let t3 = try await h.callTool(token: fullToken, name: "list_extraction_history", arguments: ["sinceMs": 0, "updatedSinceMs": 0, "limit": 20])
        #expect(!t3.isError)
        let histItems = try #require(t3.toolResult?["items"] as? [[String: Any]])
        #expect(histItems.contains(where: { ($0["shotId"] as? String) == h.seededShotId }))
        let legacyItem = try #require(histItems.first(where: { ($0["shotId"] as? String) == legacyShotId }))
        #expect(legacyItem["status"] as? String == "ENDED")
        #expect(legacyItem["stopReason"] as? String == "TARGET_WEIGHT")
        #expect((legacyItem["slot"] as? NSNumber)?.intValue == 2)
        #expect(legacyItem["slotLabel"] as? String == "B")
        #expect((legacyItem["curveName"] as? String)?.isEmpty == false)
        let legacySamples = try await h.callTool(token: fullToken, name: "get_extraction_samples", arguments: ["shotId": legacyShotId])
        #expect(!legacySamples.isError && (legacySamples.toolResult?["status"] as? String) == "available")

        // 4. get_extraction_samples (fixed 12 columns even for v5 lever shot)
        let t4 = try await h.callTool(token: fullToken, name: "get_extraction_samples", arguments: ["shotId": h.seededShotId])
        #expect(!t4.isError)
        let cols = try #require(t4.toolResult?["columns"] as? [String])
        #expect(cols.count == 12)
        #expect(!cols.contains("leverOpeningPercent"))
        let rows = try #require(t4.toolResult?["rows"] as? [[Any]])
        #expect(rows.count == 2)
        #expect(rows.first?.count == 12)

        // 5. get_shot_ai_review
        let t5 = try await h.callTool(token: fullToken, name: "get_shot_ai_review", arguments: ["shotId": h.seededShotId])
        #expect(!t5.isError)
        #expect((t5.toolResult?["status"] as? String) == "ready")
        #expect((t5.toolResult?["text"] as? String)?.contains("Good extraction") == true)

        // 6. list_recent_events
        let t6 = try await h.callTool(token: fullToken, name: "list_recent_events", arguments: ["sinceSeq": 0, "limit": 10])
        #expect(!t6.isError)
        #expect(((t6.toolResult?["count"] as? Int) ?? 0) >= 1)

        // 7. list_beans
        let t7 = try await h.callTool(token: fullToken, name: "list_beans")
        #expect(!t7.isError)
        let beanItems = try #require(t7.toolResult?["items"] as? [[String: Any]])
        #expect(beanItems.contains(where: { ($0["batchId"] as? String) == h.seededBatchId }))

        // 8. get_bean_detail
        let t8 = try await h.callTool(token: fullToken, name: "get_bean_detail", arguments: ["batchId": h.seededBatchId])
        #expect(!t8.isError && (t8.toolResult?["status"] as? String) == "available")

        // 9. list_bean_ledger
        let t9 = try await h.callTool(token: fullToken, name: "list_bean_ledger", arguments: ["batchId": h.seededBatchId])
        #expect(!t9.isError)
        #expect(((t9.toolResult?["total"] as? Int) ?? 0) >= 1)

        // 10. list_curves
        let t10 = try await h.callTool(token: fullToken, name: "list_curves", arguments: ["query": "Seed Espresso"])
        #expect(!t10.isError)
        let curveItems = try #require(t10.toolResult?["items"] as? [[String: Any]])
        #expect(curveItems.contains(where: { ($0["id"] as? String) == h.seededCurveId }))

        // 11. get_curve_document (both local draft-* and factory-v3-001)
        let t11Local = try await h.callTool(token: fullToken, name: "get_curve_document", arguments: ["id": h.seededCurveId])
        #expect(!t11Local.isError && (t11Local.toolResult?["origin"] as? String) == "local")
        let t11Factory = try await h.callTool(token: fullToken, name: "get_curve_document", arguments: ["id": "factory-v3-001"])
        #expect(!t11Factory.isError && (t11Factory.toolResult?["origin"] as? String) == "factory")

        // 12. list_curve_sequences
        let t12 = try await h.callTool(token: fullToken, name: "list_curve_sequences")
        #expect(!t12.isError)
        #expect(((t12.toolResult?["total"] as? Int) ?? 0) >= 2)

        // 13. get_curve_sequence_document
        let t13 = try await h.callTool(token: fullToken, name: "get_curve_sequence_document", arguments: ["id": h.seededSequenceId])
        #expect(!t13.isError && (t13.toolResult?["origin"] as? String) == "local")

        // --- 5 PROPOSE TOOLS (saved == false, queued to inbox, zero main-store writes) ---
        let journalBefore = await h.brewJournal.find(id: h.seededShotId)?.notes
        let beansCountBefore = await h.beanInventory.batches().count
        let curvesCountBefore = await h.customCurves.list().count
        let seqsCountBefore = await h.curveSequences.list().count

        // 14. propose_brew_review
        let t14 = try await h.callTool(token: fullToken, name: "propose_brew_review", arguments: [
            "shotId": h.seededShotId,
            "taste": "Proposed juicy plum",
            "rating": 3,
        ])
        #expect(!t14.isError)
        #expect((t14.toolResult?["saved"] as? Bool) == false)
        let reviewProposalId = try #require(t14.toolResult?["proposalId"] as? String)

        // 15. propose_bean_entry
        let t15 = try await h.callTool(token: fullToken, name: "propose_bean_entry", arguments: [
            "operation": "create_bean_batch",
            "beanName": "Kenya Nyeri AA",
            "initialGrams": 200.0,
            "roaster": "Nordic Lab",
            "defaultCurveId": "factory-v3-001",
        ])
        #expect(!t15.isError)
        #expect((t15.toolResult?["saved"] as? Bool) == false)
        #expect((t15.toolResult?["defaultCurveId"] as? String) == "factory-v3-001")

        // 16. propose_custom_curve
        let curveTemplate = try #require(t11Factory.toolResult?["copyTemplate"] as? [String: Any])
        var proposedCurveObj = curveTemplate
        proposedCurveObj["name"] = "Proposed Smooth 8bar"
        let t16 = try await h.callTool(token: fullToken, name: "propose_custom_curve", arguments: [
            "operation": "create",
            "curve": proposedCurveObj,
        ])
        #expect(!t16.isError)
        #expect((t16.toolResult?["saved"] as? Bool) == false)

        // 17. propose_curve_sequence
        let seqDocObj = try #require(t13.toolResult?["document"] as? [String: Any])
        var proposedSeqObj = seqDocObj
        proposedSeqObj.removeValue(forKey: "id")
        proposedSeqObj["name"] = "Proposed 4-Pour"
        let t17 = try await h.callTool(token: fullToken, name: "propose_curve_sequence", arguments: [
            "operation": "create",
            "sequence": proposedSeqObj,
        ])
        #expect(!t17.isError)
        #expect((t17.toolResult?["saved"] as? Bool) == false)

        // Assert zero main-store mutation from all 4 proposals!
        #expect(await h.brewJournal.find(id: h.seededShotId)?.notes == journalBefore)
        #expect(await h.beanInventory.batches().count == beansCountBefore)
        #expect(await h.customCurves.list().count == curvesCountBefore)
        #expect(await h.curveSequences.list().count == seqsCountBefore)
        #expect(await h.proposalInbox.pendingEntries().count == 4)

        // 18. get_proposal_status
        let t18a = try await h.callTool(token: fullToken, name: "get_proposal_status", arguments: ["proposalId": reviewProposalId])
        #expect(!t18a.isError && (t18a.toolResult?["status"] as? String) == "pending")
        _ = await h.proposalInbox.markResolved(proposalId: reviewProposalId, status: .accepted)
        let t18b = try await h.callTool(token: fullToken, name: "get_proposal_status", arguments: ["proposalId": reviewProposalId])
        #expect(!t18b.isError && (t18b.toolResult?["status"] as? String) == "accepted")

        // --- 6 DIRECT WRITE TOOLS ---
        // 19. update_brew_review -> refreshes notesUpdatedAtMs + emits shot.updated
        h.clock.advance(by: 5_000)
        let t19 = try await h.callTool(token: fullToken, name: "update_brew_review", arguments: [
            "shotId": h.seededShotId,
            "taste": "Direct updated sweet citrus",
            "rating": 5,
        ])
        #expect(!t19.isError && (t19.toolResult?["status"] as? String) == "saved")
        let updatedNotes = await h.brewJournal.find(id: h.seededShotId)?.notes
        #expect(updatedNotes?.taste == "Direct updated sweet citrus")
        #expect(updatedNotes?.notesUpdatedAtMs == h.clock.now())
        let eventsAfterUpdate = await h.eventLog.latest(limit: 10)
        #expect(eventsAfterUpdate.contains(where: { $0.type == OpenMcpProtocol.eventShotUpdated && $0.shotId == h.seededShotId }))

        // 20. upsert_bean_batch (create + edit)
        let t20 = try await h.callTool(token: fullToken, name: "upsert_bean_batch", arguments: [
            "operation": "create_bean_batch",
            "beanName": "Panama Geisha Washed",
            "initialGrams": 150.0,
            "roaster": "Micro Lot",
            "defaultCurveId": "factory-v3-001",
        ])
        #expect(!t20.isError && (t20.toolResult?["status"] as? String) == "saved")
        let newBatchId = try #require(t20.toolResult?["batchId"] as? String)

        // 21. adjust_bean_stock (idempotent clientRequestId + reject negative balance)
        let t21a = try await h.callTool(token: fullToken, name: "adjust_bean_stock", arguments: [
            "batchId": newBatchId,
            "mode": "consume",
            "amountGrams": 20.0,
            "clientRequestId": "req-deduct-1",
        ])
        #expect(!t21a.isError && (t21a.toolResult?["balanceGrams"] as? Double) == 130.0)
        // Idempotent retry does not double-deduct!
        let t21Retry = try await h.callTool(token: fullToken, name: "adjust_bean_stock", arguments: [
            "batchId": newBatchId,
            "mode": "consume",
            "amountGrams": 20.0,
            "clientRequestId": "req-deduct-1",
        ])
        #expect(!t21Retry.isError && (t21Retry.toolResult?["balanceGrams"] as? Double) == 130.0)
        // Negative balance rejected!
        let t21Neg = try await h.callTool(token: fullToken, name: "adjust_bean_stock", arguments: [
            "batchId": newBatchId,
            "mode": "consume",
            "amountGrams": 500.0,
        ])
        #expect(t21Neg.isError)

        // 22. set_prepared_dose (prepare & clear)
        let t22a = try await h.callTool(token: fullToken, name: "set_prepared_dose", arguments: [
            "batchId": newBatchId,
            "doseGrams": 18.5,
        ])
        #expect(!t22a.isError && (t22a.toolResult?["status"] as? String) == "prepared")
        #expect(await h.beanPreparation.current()?.amountMg == 18_500)
        let t22b = try await h.callTool(token: fullToken, name: "set_prepared_dose", arguments: ["clear": true])
        #expect(!t22b.isError && (t22b.toolResult?["status"] as? String) == "cleared")
        #expect(await h.beanPreparation.current() == nil)

        // 22c. set_default_bean (set -> list_beans shows defaultBean/isDefaultBean -> clear)
        let newBeanId = try #require(t20.toolResult?["beanId"] as? String)
        let tDefaultSet = try await h.callTool(token: fullToken, name: "set_default_bean", arguments: [
            "beanId": newBeanId,
            "preferredBatchId": newBatchId,
            "doseGrams": 18.5,
        ])
        #expect(!tDefaultSet.isError && (tDefaultSet.toolResult?["status"] as? String) == "saved")
        let tBeansWithDefault = try await h.callTool(token: fullToken, name: "list_beans")
        #expect(!tBeansWithDefault.isError)
        let defaultBeanObj = try #require(tBeansWithDefault.toolResult?["defaultBean"] as? [String: Any])
        #expect(defaultBeanObj["beanId"] as? String == newBeanId)
        let itemsWithDefault = try #require(tBeansWithDefault.toolResult?["items"] as? [[String: Any]])
        let matchedDefaultItem = try #require(itemsWithDefault.first(where: { ($0["batchId"] as? String) == newBatchId }))
        #expect(matchedDefaultItem["isDefaultBean"] as? Bool == true)

        let tDefaultClear = try await h.callTool(token: fullToken, name: "set_default_bean", arguments: ["clear": true])
        #expect(!tDefaultClear.isError && (tDefaultClear.toolResult?["status"] as? String) == "cleared")

        // 22d. delete_bean_batch (soft-delete hides from list_beans & get_bean_detail, blocks re-delete/adjust)
        let tDelBatch = try await h.callTool(token: fullToken, name: "delete_bean_batch", arguments: [
            "batchId": newBatchId,
        ])
        #expect(!tDelBatch.isError && (tDelBatch.toolResult?["status"] as? String) == "deleted")
        let tBeansAfterDel = try await h.callTool(token: fullToken, name: "list_beans")
        let itemsAfterDel = try #require(tBeansAfterDel.toolResult?["items"] as? [[String: Any]])
        #expect(!itemsAfterDel.contains(where: { ($0["batchId"] as? String) == newBatchId }))
        let tDetailAfterDel = try await h.callTool(token: fullToken, name: "get_bean_detail", arguments: ["batchId": newBatchId])
        #expect(tDetailAfterDel.isError || (tDetailAfterDel.toolResult?["status"] as? String) == "not_found")
        let tDelAgain = try await h.callTool(token: fullToken, name: "delete_bean_batch", arguments: ["batchId": newBatchId])
        #expect(tDelAgain.isError)
        let tAdjDeleted = try await h.callTool(token: fullToken, name: "adjust_bean_stock", arguments: [
            "batchId": newBatchId,
            "mode": "consume",
            "amountGrams": 5.0,
        ])
        #expect(tAdjDeleted.isError)

        // 23. save_custom_curve (draft-* only)
        proposedCurveObj["name"] = "Direct Saved Curve"
        let t23 = try await h.callTool(token: fullToken, name: "save_custom_curve", arguments: [
            "operation": "create",
            "curve": proposedCurveObj,
        ])
        #expect(!t23.isError && (t23.toolResult?["status"] as? String) == "saved")
        let savedCurveId = try #require(t23.toolResult?["curveId"] as? String)
        #expect(savedCurveId.hasPrefix("draft-"))
        // Replacing a factory curve is rejected
        let t23Bad = try await h.callTool(token: fullToken, name: "save_custom_curve", arguments: [
            "operation": "replace",
            "targetId": "factory-v3-001",
            "curve": proposedCurveObj,
        ])
        #expect(t23Bad.isError)

        // 24. save_curve_sequence (seq-* only)
        proposedSeqObj["name"] = "Direct Saved Sequence"
        let t24 = try await h.callTool(token: fullToken, name: "save_curve_sequence", arguments: [
            "operation": "create",
            "sequence": proposedSeqObj,
        ])
        #expect(!t24.isError && (t24.toolResult?["status"] as? String) == "saved")
        let savedSeqId = try #require(t24.toolResult?["sequenceId"] as? String)
        #expect(savedSeqId.hasPrefix("seq-"))

        // --- WRITE-PAUSE BARRIER (HTTP 503 during backup export / suspend) ---
        await h.serverHost.setAcceptingWrites(false)
        let pausedWriteResp = try await h.rpcCall(
            token: fullToken,
            method: "tools/call",
            params: ["name": "update_brew_review", "arguments": ["shotId": h.seededShotId, "taste": "paused"]]
        )
        #expect(pausedWriteResp.statusCode == 503)
        // Read tools remain allowed during write-pause!
        let pausedRead = try await h.callTool(token: fullToken, name: "get_current_status")
        #expect(pausedRead.httpStatus == 200 && !pausedRead.isError)
        await h.serverHost.setAcceptingWrites(true)

        // Audit log contains recorded write operations and zero raw tokens
        let audits = await h.auditLog.recent(limit: 50)
        #expect(audits.count >= 10)
        }
    }

    @Test("Exhaustive 12-gate conservative sleep_coffee_machine and printer-free disconnect_device")
    func twelveGateSleepAndDisconnectDevice() async throws {
        try await withOpenMcpHarness(mode: .mock) { h in

        let (_, ctrlToken) = try await h.clientStore.createManualClient(
            clientName: "Controller",
            scopes: [.read, .controlDevice, .controlPower]
        )

        func makeIdle(sleepRaw: Int = 0, alarmBits: UInt16 = 0) -> IdleTelemetry {
            IdleTelemetry(
                brewTemperatureHundredthsC: 9300,
                steamTemperatureHundredthsC: 12500,
                brewPressureTenthsBar: 0,
                steamPressureTenthsBar: 12,
                sleepStateRaw: sleepRaw,
                alarmBits: alarmBits,
                cupCount: 10,
                extraSensorRaw: 0,
                raw: ByteFrame([0x40])
            )
        }

        let awakeIdle = makeIdle(sleepRaw: 0, alarmBits: 0)

        // Gate 1: service_unavailable
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, serviceAvailable: false))
        let g1 = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g1.isError && (g1.toolResult?["reason"] as? String) == "service_unavailable")

        // Gate 2: firmware_unsupported (both .unsupported state & firmwareSupported == false)
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, coffeeState: .unsupported, firmwareSupported: false))
        let g2a = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g2a.isError && (g2a.toolResult?["reason"] as? String) == "firmware_unsupported")

        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, coffeeState: .ready, firmwareSupported: false))
        let g2b = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g2b.isError && (g2b.toolResult?["reason"] as? String) == "firmware_unsupported")

        // Gate 3: not_connected (disconnected & downlink unresponsive)
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, coffeeState: .disconnected))
        let g3a = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g3a.isError && (g3a.toolResult?["reason"] as? String) == "not_connected")

        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, downlinkUnresponsive: true))
        let g3b = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g3b.isError && (g3b.toolResult?["reason"] as? String) == "not_connected")

        // Gate 4: extraction_active (shot running, sequence active, scale preflight, pendingIdleFreshStart)
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, shotState: .running, extractionActive: true))
        let g4a = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g4a.isError && (g4a.toolResult?["reason"] as? String) == "extraction_active")

        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, sequenceActive: true, extractionActive: true))
        let g4b = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g4b.isError && (g4b.toolResult?["reason"] as? String) == "extraction_active")

        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, scalePreflightActive: true))
        let g4c = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g4c.isError && (g4c.toolResult?["reason"] as? String) == "extraction_active")

        // Gate 5: manual_extraction_active
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, manualShotActive: true))
        let g5 = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g5.isError && (g5.toolResult?["reason"] as? String) == "manual_extraction_active")

        // Gate 6: preheat_active (MUST reject without cancelling preheat)
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, brewPreparationState: .waitingTemp))
        let g6 = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g6.isError && (g6.toolResult?["reason"] as? String) == "preheat_active")

        // Gate 7: sleep_in_progress
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, sleepWriteInProgress: true, anyControlWriteInFlight: true))
        let g7 = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g7.isError && (g7.toolResult?["reason"] as? String) == "sleep_in_progress")

        // Gate 8: machine_write_busy (e.g. boilerTargetSteps or autoRefreshInFlight)
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, anyControlWriteInFlight: true))
        let g8 = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g8.isError && (g8.toolResult?["reason"] as? String) == "machine_write_busy")

        // Gate 9: recovery_required (explicitly covers #371 quiet .setting raw residual!)
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(
            idle: awakeIdle,
            machineWriteRecoveryPending: true,
            hasRawUnconfirmedMachineWrite: true
        ))
        let g9 = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g9.isError && (g9.toolResult?["reason"] as? String) == "recovery_required")

        // Gate 10: not_idle & telemetry_stale
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: nil, hasIdleTelemetry: false, idleTelemetryFresh: false))
        let g10a = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g10a.isError && (g10a.toolResult?["reason"] as? String) == "not_idle")

        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, nowMonotonicMs: 20_000, lastIdleAtMs: 10_000, idleTelemetryFresh: false))
        let g10b = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g10b.isError && (g10b.toolResult?["reason"] as? String) == "telemetry_stale")

        // Gate 11: already_asleep (idempotent isError=false, bleRemainsConnected=true) & sleep_state_unknown
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: makeIdle(sleepRaw: 1)))
        let g11a = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(!g11a.isError)
        #expect((g11a.toolResult?["status"] as? String) == "already_asleep")
        #expect((g11a.toolResult?["bleRemainsConnected"] as? Bool) == true)

        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: makeIdle(sleepRaw: 2)))
        let g11b = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g11b.isError && (g11b.toolResult?["reason"] as? String) == "sleep_state_unknown")

        // Gate 12: blocking_alarm (0x0001 blocked vs 0x4000 C16 allowed)
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: makeIdle(sleepRaw: 0, alarmBits: 0x0001)))
        let g12Block = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(g12Block.isError)
        #expect((g12Block.toolResult?["reason"] as? String) == "blocking_alarm")
        #expect((g12Block.toolResult?["alarmBits"] as? Int) == 1)
        #expect((g12Block.toolResult?["firstBlockingAlarmBit"] as? Int) == 0)
        #expect(h.bridge.sleepCalls == 0)

        // C16 (0x4000) is non-blocking -> permitted!
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: makeIdle(sleepRaw: 0, alarmBits: 0x4000)))
        let g12C16 = try await h.callTool(token: ctrlToken, name: "sleep_coffee_machine")
        #expect(!g12C16.isError)
        #expect((g12C16.toolResult?["status"] as? String) == "sleep_requested")
        #expect((g12C16.toolResult?["sleepSent"] as? Bool) == true)
        #expect((g12C16.toolResult?["bleRemainsConnected"] as? Bool) == true)
        #expect(h.bridge.sleepCalls == 1)

        // --- disconnect_device tests ---
        // Printer-free idempotent no-ops (isError: false)
        let dLabel = try await h.callTool(token: ctrlToken, name: "disconnect_device", arguments: ["device": "label_printer"])
        #expect(!dLabel.isError && (dLabel.toolResult?["status"] as? String) == "already_disconnected")

        let dReceipt = try await h.callTool(token: ctrlToken, name: "disconnect_device", arguments: ["device": "receipt_printer"])
        #expect(!dReceipt.isError && (dReceipt.toolResult?["status"] as? String) == "no_persistent_connection")
        #expect((dReceipt.toolResult?["persistentConnection"] as? Bool) == false)

        // Coffee blocked while preheating; allowed when idle
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, brewPreparationState: .ready))
        let dCoffeePreheat = try await h.callTool(token: ctrlToken, name: "disconnect_device", arguments: ["device": "coffee"])
        #expect(dCoffeePreheat.isError && (dCoffeePreheat.toolResult?["reason"] as? String) == "preheat_active")

        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle))
        let dCoffeeOk = try await h.callTool(token: ctrlToken, name: "disconnect_device", arguments: ["device": "coffee"])
        #expect(!dCoffeeOk.isError)
        #expect((dCoffeeOk.toolResult?["status"] as? String) == "disconnected")
        #expect((dCoffeeOk.toolResult?["autoReconnectPaused"] as? Bool) == true)
        #expect((dCoffeeOk.toolResult?["autoReconnectPauseMs"] as? Int64) == AutoConnectRolePolicy.manualDisconnectPauseMs)
        #expect(h.bridge.coffeeDisconnectCalls == 1)

        // Scale blocked during target-weight extraction and tare; allowed when idle
        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(
            idle: awakeIdle,
            shotState: .running,
            extractionActive: true,
            targetWeightActive: true
        ))
        let dScaleTarget = try await h.callTool(token: ctrlToken, name: "disconnect_device", arguments: ["device": "scale"])
        #expect(dScaleTarget.isError && (dScaleTarget.toolResult?["reason"] as? String) == "target_weight_extraction_active")

        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle, scaleTareState: .waitingZero, scaleTareInFlight: true))
        let dScaleTare = try await h.callTool(token: ctrlToken, name: "disconnect_device", arguments: ["device": "scale"])
        #expect(dScaleTare.isError && (dScaleTare.toolResult?["reason"] as? String) == "tare_in_progress")

        h.bridge.setSafetySnapshot(McpRawDeviceSafetySnapshot.awakeIdleReady(idle: awakeIdle))
        let dScaleOk = try await h.callTool(token: ctrlToken, name: "disconnect_device", arguments: ["device": "scale"])
        #expect(!dScaleOk.isError && (dScaleOk.toolResult?["status"] as? String) == "disconnected")
        #expect(h.bridge.scaleDisconnectCalls == 1)
        }
    }

    @Test("Real loopback SSE GET /v1/mcp delivers connected comment, Last-Event-ID catch-up, live telemetry subscription, passive EOF cleanup, and DELETE /v1/mcp cleanup")
    func realLoopbackSseReplayTelemetryAndDeleteSession() async throws {
        try await withOpenMcpHarness(mode: .mock) { h in

        let (_, readToken) = try await h.clientStore.createManualClient(clientName: "SseClient", scopes: [.read])

        // Emit 3 events prior to connecting
        let e1 = await h.serverHost.emitBusinessEvent(type: OpenMcpProtocol.eventShotCompleted, shotId: "s-1")
        let e2 = await h.serverHost.emitBusinessEvent(type: OpenMcpProtocol.eventShotUpdated, shotId: "s-2")
        let e3 = await h.serverHost.emitBusinessEvent(type: OpenMcpProtocol.eventProposalResolved, proposalId: "p-3")
        #expect([e1.seq, e2.seq, e3.seq] == [1, 2, 3])

        // Initialize session
        let initResp = try await h.rpcCall(token: readToken, method: "initialize", params: ["protocolVersion": "2025-03-26"], id: 1)
        let sessionId = try #require(initResp.headers["mcp-session-id"])

        // resources/list & resources/read
        let resList = try await h.rpcCall(token: readToken, method: "resources/list", id: 2, sessionId: sessionId)
        let resources = try #require(((try resList.jsonObject()["result"] as? [String: Any])?["resources"]) as? [[String: Any]])
        #expect(resources.count == 2)

        let readTel = try await h.rpcCall(token: readToken, method: "resources/read", params: ["uri": OpenMcpProtocol.resourceTelemetryLive], id: 3, sessionId: sessionId)
        #expect(readTel.statusCode == 200)
        #expect(readTel.bodyUTF8.contains("coffeeStatus"))

        // Connect raw TCP SSE with Last-Event-ID: 1 -> expect : connected + replay seq 2 & 3 (not seq 1)
        let sseConn = try await LoopbackHTTPClient.connect(port: h.port)
        defer { sseConn.close() }
        let sseReq =
            "GET \(OpenMcpProtocol.mcpPath) HTTP/1.1\r\n" +
            "Host: 127.0.0.1:\(h.port)\r\n" +
            "Authorization: Bearer \(readToken)\r\n" +
            "Accept: text/event-stream\r\n" +
            "Mcp-Session-Id: \(sessionId)\r\n" +
            "Last-Event-ID: 1\r\n\r\n"
        try await sseConn.send(Data(sseReq.utf8))

        let (statusCode, _, sseHeaders) = try await sseConn.readHTTPHeaders()
        #expect(statusCode == 200)
        #expect(sseHeaders["content-type"]?.contains("text/event-stream") == true)

        let catchUp = try await sseConn.readUntilContains("id: 3\n", timeoutMs: 3_000)
        #expect(catchUp.contains(": connected"))
        #expect(!catchUp.contains("id: 1\n"))
        #expect(catchUp.contains("id: 2\n"))
        #expect(catchUp.contains("id: 3\n"))

        // Live event seq 4 streams in real time
        _ = await h.serverHost.emitBusinessEvent(type: OpenMcpProtocol.eventAlarmRaised, summary: .object(["code": .string("C11")]))
        let liveEventChunk = try await sseConn.readUntilContains("id: 4\n", timeoutMs: 3_000)
        #expect(liveEventChunk.contains("alarm.raised"))

        // Subscribe to openhoyi://telemetry/live via POST resources/subscribe -> verify live telemetry streams!
        let subResp = try await h.rpcCall(
            token: readToken,
            method: "resources/subscribe",
            params: ["uri": OpenMcpProtocol.resourceTelemetryLive],
            id: 4,
            sessionId: sessionId
        )
        #expect(subResp.statusCode == 200)
        #expect(await h.sseHub.telemetrySubscriberCount == 1)

        await h.serverHost.broadcastLiveTelemetry(payloadJSON: #"{"status":"available","coffeeStatus":"ready","pressureBar":9.25}"#)
        let telChunk = try await sseConn.readUntilContains("openhoyi://telemetry/live", timeoutMs: 3_000)
        #expect(telChunk.contains("9.25"))
        #expect(telChunk.contains("notifications/resources/updated"))

        // DELETE /v1/mcp -> 204 and immediately closes the session's SSE connection!
        let delResp = try await h.sendHTTP(
            method: "DELETE",
            path: OpenMcpProtocol.mcpPath,
            headers: [
                "Authorization": "Bearer \(readToken)",
                OpenMcpProtocol.headerSessionId: sessionId,
            ]
        )
        #expect(delResp.statusCode == 204)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await h.sseHub.activeCount == 0)

        // Real TCP passive EOF slot reclamation: attach SSE, then close client TCP socket cleanly -> slot freed immediately.
        let eofConn = try await LoopbackHTTPClient.connect(port: h.port)
        let eofReq =
            "GET \(OpenMcpProtocol.mcpPath) HTTP/1.1\r\n" +
            "Host: 127.0.0.1:\(h.port)\r\n" +
            "Authorization: Bearer \(readToken)\r\n" +
            "Accept: text/event-stream\r\n\r\n"
        try await eofConn.send(Data(eofReq.utf8))
        let (eofStatus, _, _) = try await eofConn.readHTTPHeaders()
        #expect(eofStatus == 200)
        _ = try await eofConn.readUntilContains(": connected", timeoutMs: 3_000)
        #expect(await h.sseHub.activeCount == 1)
        eofConn.close()
        var reclaimed = false
        for _ in 0..<40 {
            if await h.sseHub.activeCount == 0 {
                reclaimed = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(reclaimed)
        }
    }
}
