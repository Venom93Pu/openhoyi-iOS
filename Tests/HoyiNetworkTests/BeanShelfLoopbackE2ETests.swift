import Foundation
import HoyiData
import HoyiProtocol
import HoyiSession
import Testing
@testable import HoyiNetwork

private final class AtomicClock: @unchecked Sendable {
    private let lock = NSLock()
    private var currentMs: Int64

    init(_ initialMs: Int64) {
        self.currentMs = initialMs
    }

    func nowMs() -> Int64 {
        lock.withLock { currentMs }
    }

    func advance(by deltaMs: Int64) {
        lock.withLock { currentMs += deltaMs }
    }
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int = 0

    func increment() {
        lock.withLock { value += 1 }
    }

    func current() -> Int {
        lock.withLock { value }
    }
}

@Suite("BeanShelf 9-Endpoint Real NWListener Loopback E2E")
struct BeanShelfLoopbackE2ETests {

    // MARK: - Helpers

    private struct LoopbackHarness {
        let env: TempNetworkSandbox
        let clock: AtomicClock
        let mutationCounter: AtomicCounter
        let inventory: BeanInventoryStore
        let metadata: BeanMetadataStore
        let journal: BrewJournalStore
        let preparation: BeanPreparationStore
        let linkStore: BeanSyncLinkStore
        let secretsStore: BeanSyncSecretsStore
        let backend: BeanShelfSyncBackend
        let host: BeanShelfSyncServerHost
        let server: HoyiNWHTTPServer
        let port: UInt16

        func stopAndCleanup() async {
            await server.stop()
            env.cleanup()
        }
    }

    private func makeHarness(
        initialClockMs: Int64 = 1_766_218_000_000,
        mode: AppRuntimeMode = .mock,
        samplesByShot: [String: [ShotPoint]] = [:]
    ) async throws -> LoopbackHarness {
        let env = try TempNetworkSandbox(mode: mode, prefix: "beanshelf-e2e")
        let clock = AtomicClock(initialClockMs)
        let mutationCounter = AtomicCounter()
        let inventory = try BeanInventoryStore(sandbox: env.sandbox, clock: { clock.nowMs() })
        let metadata = try BeanMetadataStore(sandbox: env.sandbox, clock: { clock.nowMs() })
        let journal = try BrewJournalStore(sandbox: env.sandbox, clock: { clock.nowMs() })
        let preparation = try BeanPreparationStore(sandbox: env.sandbox, clock: { clock.nowMs() })
        let linkStore = try BeanSyncLinkStore(sandbox: env.sandbox)
        let vault = InMemoryCredentialVault()
        let secretsStore = try BeanSyncSecretsStore(vault: vault) { "hoyi-srv-e2e-test" }
        let identity = LanWireIdentity.forMode(mode, deviceClass: .iPad, customAlias: "OpenHOYI iPad 测试")

        let capturedSamples = samplesByShot
        let backend = BeanShelfSyncBackend(
            identityProvider: { identity },
            serverVersionName: "0.2.0-test",
            inventoryStore: inventory,
            metadataStore: metadata,
            journalStore: journal,
            linkStore: linkStore,
            secretsStore: secretsStore,
            samplesProvider: { shotId in capturedSamples[shotId] ?? [] },
            curveMetaProvider: { curveId in
                if curveId == "seq-preset-pour" {
                    return BeanShelfCurveMeta(
                        curveName: "V60 三段自动手冲",
                        mode: SyncProtocol.brewModeAutoPour,
                        targetTempC: 92,
                        recipeShareUrl: ""
                    )
                }
                return BeanShelfCurveMeta(
                    curveName: "经典 9 bar 变压",
                    mode: SyncProtocol.brewModeEspresso,
                    targetTempC: 93,
                    recipeShareUrl: "https://openhoyi/curve/1"
                )
            },
            clock: { clock.nowMs() },
            onLocalDataMutated: { mutationCounter.increment() }
        )

        let host = BeanShelfSyncServerHost(
            backend: backend,
            secretsStore: secretsStore,
            linkStore: linkStore,
            identityProvider: { identity },
            serverVersionName: "0.2.0-test",
            clock: { clock.nowMs() }
        )

        let server = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .beanShelf,
                preferredPort: 0,
                allowEphemeralFallback: true,
                limits: .beanShelf,
                bonjour: nil,
                loopbackOnly: true
            ),
            handler: await host.makeRequestHandler()
        )
        let port = try await server.start()
        return LoopbackHarness(
            env: env,
            clock: clock,
            mutationCounter: mutationCounter,
            inventory: inventory,
            metadata: metadata,
            journal: journal,
            preparation: preparation,
            linkStore: linkStore,
            secretsStore: secretsStore,
            backend: backend,
            host: host,
            server: server,
            port: port
        )
    }

    private func signedPost<Req: Encodable>(
        port: UInt16,
        path: String,
        clientId: String,
        authToken: String,
        timestampMs: Int64,
        nonce: String = SyncSigner.generateNonceHex(),
        payload: Req
    ) async throws -> RawHTTPClientResponse {
        let body = try SyncDTOCodec.encode(payload)
        let sig = SyncSigner.signRequest(
            authToken: authToken,
            method: "POST",
            path: path,
            timestampMs: timestampMs,
            nonce: nonce,
            body: body
        )
        return try await LoopbackHTTPClient.send(
            port: port,
            method: "POST",
            path: path,
            headers: [
                "Content-Type": "application/json; charset=utf-8",
                SyncProtocol.headerProtocol: "\(SyncProtocol.protocolVersion)",
                SyncProtocol.headerClientId: clientId,
                SyncProtocol.headerTimestampMs: "\(timestampMs)",
                SyncProtocol.headerNonce: nonce,
                SyncProtocol.headerSignature: sig,
            ],
            body: body
        )
    }

    // MARK: - Test 1: Hello, Interactive Pairing, One-Shot Poll & Revoke

    @Test("GET /v1/hello, PIN-less interactive pairing, one-shot /pair/poll wipe, and revokePeer")
    func helloInteractivePairingOneShotPollAndRevoke() async throws {
        let h = try await makeHarness()
        defer { Task { await h.stopAndCleanup() } }

        // 1. /v1/hello (unpaired)
        let helloResp = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "GET",
            path: SyncProtocol.pathHello,
            headers: [SyncProtocol.headerClientId: "bs-cli-1"]
        )
        #expect(helloResp.statusCode == 200)
        let hello = try SyncDTOCodec.decode(HelloResponse.self, from: helloResp.body)
        #expect(hello.protocolVersion == 1)
        #expect(hello.minCompatibleVersion == 1)
        #expect(hello.serverId == "hoyi-srv-e2e-test")
        #expect(hello.serverAppId == LanWireIdentity.mockServerAppId)
        #expect(hello.serverBuildType == LanWireIdentity.mockServerBuildType)
        #expect(hello.capabilities == SyncProtocol.defaultCapabilities)
        #expect(hello.requiresPairing)
        #expect(!hello.pairedWithClient)

        // 2. /v1/pair/request without PIN -> PENDING_APPROVAL
        let reqBody = try SyncDTOCodec.encode(PairRequest(
            clientId: "bs-cli-1",
            clientAppId: SyncProtocol.appIdBeanShelf,
            clientVersionName: "5.64.27",
            clientDeviceName: "iPhone 18 Pro Max",
            pin: nil
        ))
        let pairRespRaw = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "POST",
            path: SyncProtocol.pathPairRequest,
            headers: ["Content-Type": "application/json"],
            body: reqBody
        )
        #expect(pairRespRaw.statusCode == 200)
        let pairResp = try SyncDTOCodec.decode(PairResponse.self, from: pairRespRaw.body)
        #expect(pairResp.status == SyncProtocol.pairStatusPending)
        #expect(pairResp.authToken == nil)
        #expect(await h.host.pendingPairRequests().count == 1)

        // 3. Poll while still pending (GET query)
        let pollPendingRaw = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "GET",
            path: "\(SyncProtocol.pathPairPoll)?clientId=bs-cli-1&pairSessionId=\(pairResp.pairSessionId)"
        )
        #expect(pollPendingRaw.statusCode == 200)
        let pollPending = try SyncDTOCodec.decode(PairResponse.self, from: pollPendingRaw.body)
        #expect(pollPending.status == SyncProtocol.pairStatusPending)
        #expect(pollPending.authToken == nil)

        // 4. Approve on host -> first poll (POST) gets token once
        let approved = try #require(try await h.host.approvePairing(pairSessionId: pairResp.pairSessionId))
        #expect(await h.host.pendingPairRequests().isEmpty)

        let pollBody = try SyncDTOCodec.encode(PairPollRequest(clientId: "bs-cli-1", pairSessionId: pairResp.pairSessionId))
        let pollFirstRaw = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "POST",
            path: SyncProtocol.pathPairPoll,
            headers: ["Content-Type": "application/json"],
            body: pollBody
        )
        #expect(pollFirstRaw.statusCode == 200)
        let pollFirst = try SyncDTOCodec.decode(PairResponse.self, from: pollFirstRaw.body)
        #expect(pollFirst.status == SyncProtocol.pairStatusApproved)
        #expect(pollFirst.authToken == approved.authToken)

        // 5. Second poll MUST wipe authToken (explicit null)
        let pollSecondRaw = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "GET",
            path: "\(SyncProtocol.pathPairPoll)?clientId=bs-cli-1&pairSessionId=\(pairResp.pairSessionId)"
        )
        #expect(pollSecondRaw.statusCode == 200)
        let pollSecondJSON = try pollSecondRaw.jsonObject()
        #expect(pollSecondJSON["authToken"] is NSNull)
        let pollSecond = try SyncDTOCodec.decode(PairResponse.self, from: pollSecondRaw.body)
        #expect(pollSecond.status == SyncProtocol.pairStatusApproved)
        #expect(pollSecond.authToken == nil)

        // 6. /v1/hello now reports pairedWithClient == true
        let helloAfterRaw = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "GET",
            path: SyncProtocol.pathHello,
            headers: [SyncProtocol.headerClientId: "bs-cli-1"]
        )
        let helloAfter = try SyncDTOCodec.decode(HelloResponse.self, from: helloAfterRaw.body)
        #expect(helloAfter.pairedWithClient)

        // 7. Revoke peer -> /v1/hello false and /v1/sync/session/begin returns 401
        #expect(try await h.host.revokePeer(peerId: "bs-cli-1"))
        let helloRevoked = try SyncDTOCodec.decode(
            HelloResponse.self,
            from: (try await LoopbackHTTPClient.send(
                port: h.port,
                method: "GET",
                path: SyncProtocol.pathHello,
                headers: [SyncProtocol.headerClientId: "bs-cli-1"]
            )).body
        )
        #expect(!helloRevoked.pairedWithClient)

        let postRevokeSync = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSessionBegin,
            clientId: "bs-cli-1",
            authToken: approved.authToken,
            timestampMs: h.clock.nowMs(),
            payload: SessionBeginRequest(peerId: "bs-cli-1")
        )
        #expect(postRevokeSync.statusCode == 401)
    }

    // MARK: - Test 2: Security Attacks (401/429) & Write-Pause Gate (503)

    @Test("PIN expiry, 5-fail 429 lockout, 401 skew/replay/tamper, and 503 acceptingWrites barrier")
    func pinLockoutAuthAttacksAndWritePauseGate() async throws {
        let h = try await makeHarness()
        defer { Task { await h.stopAndCleanup() } }

        // 1. Expired PIN -> 403 REJECTED (failure #1)
        let firstPin = await h.host.rotatePin()
        h.clock.advance(by: 61_000)
        let expiredResp = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "POST",
            path: SyncProtocol.pathPairRequest,
            headers: ["Content-Type": "application/json"],
            body: try SyncDTOCodec.encode(PairRequest(clientId: "bs-pin", pin: firstPin.pin))
        )
        #expect(expiredResp.statusCode == 403)
        #expect(try SyncDTOCodec.decode(PairResponse.self, from: expiredResp.body).status == SyncProtocol.pairStatusRejected)

        // 2. 4 more wrong PINs -> 5th triggers 429 RATE_LIMITED
        let freshPin = await h.host.rotatePin()
        let wrongPin = freshPin.pin == "000000" ? "111111" : "000000"
        for _ in 0..<3 {
            let r = try await LoopbackHTTPClient.send(
                port: h.port,
                method: "POST",
                path: SyncProtocol.pathPairRequest,
                headers: ["Content-Type": "application/json"],
                body: try SyncDTOCodec.encode(PairRequest(clientId: "bs-pin", pin: wrongPin))
            )
            #expect(r.statusCode == 403)
        }
        let fifthResp = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "POST",
            path: SyncProtocol.pathPairRequest,
            headers: ["Content-Type": "application/json"],
            body: try SyncDTOCodec.encode(PairRequest(clientId: "bs-pin", pin: wrongPin))
        )
        #expect(fifthResp.statusCode == 429)
        let fifthDecoded = try SyncDTOCodec.decode(PairResponse.self, from: fifthResp.body)
        #expect(fifthDecoded.status == SyncProtocol.pairStatusRateLimited)
        #expect(fifthDecoded.retryAfterSeconds > 0)

        // Same IP with a different clientId is also locked out (dual-dimension)
        let ipLockedResp = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "POST",
            path: SyncProtocol.pathPairRequest,
            headers: ["Content-Type": "application/json"],
            body: try SyncDTOCodec.encode(PairRequest(clientId: "other-cli-same-ip", pin: freshPin.pin))
        )
        #expect(ipLockedResp.statusCode == 429)

        // 3. Advance 5m -> lockout expires, valid PIN pairs immediately & consumes PIN
        h.clock.advance(by: SyncProtocol.pairLockoutMs + 1_000)
        let unlockedPin = await h.host.rotatePin()
        let okPairRaw = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "POST",
            path: SyncProtocol.pathPairRequest,
            headers: ["Content-Type": "application/json"],
            body: try SyncDTOCodec.encode(PairRequest(clientId: "bs-pin", pin: unlockedPin.pin))
        )
        #expect(okPairRaw.statusCode == 200)
        let token = try #require(try SyncDTOCodec.decode(PairResponse.self, from: okPairRaw.body).authToken)

        // Reusing the already-consumed PIN must fail
        let reusedPinRaw = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "POST",
            path: SyncProtocol.pathPairRequest,
            headers: ["Content-Type": "application/json"],
            body: try SyncDTOCodec.encode(PairRequest(clientId: "bs-pin-2", pin: unlockedPin.pin))
        )
        #expect(reusedPinRaw.statusCode == 403)

        // 4. Clock skew (+301s) -> 401 CLOCK_SKEW
        let skewRaw = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSessionBegin,
            clientId: "bs-pin",
            authToken: token,
            timestampMs: h.clock.nowMs() + 301_000,
            payload: SessionBeginRequest(peerId: "bs-pin")
        )
        #expect(skewRaw.statusCode == 401)
        #expect(try SyncDTOCodec.decode(SyncErrorResponse.self, from: skewRaw.body).errorCode == SyncProtocol.errClockSkew)

        // 5. Tampered body after signing -> 401 UNAUTHORIZED
        let origBody = try SyncDTOCodec.encode(SessionBeginRequest(peerId: "bs-pin"))
        let tamperedBody = try SyncDTOCodec.encode(SessionBeginRequest(peerId: "bs-pin-tampered"))
        let tamperNonce = SyncSigner.generateNonceHex()
        let tamperSig = SyncSigner.signRequest(
            authToken: token,
            method: "POST",
            path: SyncProtocol.pathSessionBegin,
            timestampMs: h.clock.nowMs(),
            nonce: tamperNonce,
            body: origBody
        )
        let tamperRaw = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "POST",
            path: SyncProtocol.pathSessionBegin,
            headers: [
                "Content-Type": "application/json",
                SyncProtocol.headerClientId: "bs-pin",
                SyncProtocol.headerTimestampMs: "\(h.clock.nowMs())",
                SyncProtocol.headerNonce: tamperNonce,
                SyncProtocol.headerSignature: tamperSig,
            ],
            body: tamperedBody
        )
        #expect(tamperRaw.statusCode == 401)
        #expect(try SyncDTOCodec.decode(SyncErrorResponse.self, from: tamperRaw.body).errorCode == SyncProtocol.errUnauthorized)

        // 6. Write-pause gate (backup/background drain): 503 SERVICE_UNAVAILABLE without poisoning nonce
        await h.host.setAcceptingWrites(false)
        let pausedNonce = SyncSigner.generateNonceHex()
        let pausedRaw = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSessionBegin,
            clientId: "bs-pin",
            authToken: token,
            timestampMs: h.clock.nowMs(),
            nonce: pausedNonce,
            payload: SessionBeginRequest(peerId: "bs-pin")
        )
        #expect(pausedRaw.statusCode == 503)
        #expect(try SyncDTOCodec.decode(SyncErrorResponse.self, from: pausedRaw.body).errorCode == SyncProtocol.errServiceUnavailable)

        // GET /v1/hello remains 200 while writes are paused
        let helloPaused = try await LoopbackHTTPClient.send(port: h.port, method: "GET", path: SyncProtocol.pathHello)
        #expect(helloPaused.statusCode == 200)

        // Resume writes -> same nonce succeeds once, then replay returns 401 REPLAY_NONCE
        await h.host.setAcceptingWrites(true)
        let resumedRaw = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSessionBegin,
            clientId: "bs-pin",
            authToken: token,
            timestampMs: h.clock.nowMs(),
            nonce: pausedNonce,
            payload: SessionBeginRequest(peerId: "bs-pin")
        )
        #expect(resumedRaw.statusCode == 200)

        let replayRaw = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSessionBegin,
            clientId: "bs-pin",
            authToken: token,
            timestampMs: h.clock.nowMs(),
            nonce: pausedNonce,
            payload: SessionBeginRequest(peerId: "bs-pin")
        )
        #expect(replayRaw.statusCode == 401)
        #expect(try SyncDTOCodec.decode(SyncErrorResponse.self, from: replayRaw.body).errorCode == SyncProtocol.errReplayNonce)
    }

    // MARK: - Test 3: Complete 9-Endpoint Sync E2E

    @Test("Full 9-endpoint TCP loopback sync enforces P0 anti-double-deduction, floor clamp, zero prepared-dose export, PR #327 temp, backfill & commit ACK")
    func fullNineEndpointLoopbackSyncE2E() async throws {
        // PR #327: display = raw - comp * 10 => raw 9400 with comp=+15 (1.5C) => 9250 (92.50C)
        let shot1Samples: [ShotPoint] = [
            ShotPoint(elapsedMs: 5_000, pressureTenthsBar: 85, machineFlowTenthsMlPerSecond: 22, waterTenthsMl: 200, temperatureHundredthsC: 9400, weightHundredthsGram: 100, scaleFlowHundredths: 120, brewing: true, beverageHundredthsGram: 100, beverageSource: .confirmed, beverageSegmentId: 0, brewCompensationTenthsC: 15),
            ShotPoint(elapsedMs: 15_000, pressureTenthsBar: 91, machineFlowTenthsMlPerSecond: 18, waterTenthsMl: 420, temperatureHundredthsC: 9420, weightHundredthsGram: 2100, scaleFlowHundredths: 160, brewing: true, beverageHundredthsGram: 2100, beverageSource: .confirmed, beverageSegmentId: 0, brewCompensationTenthsC: 15),
            ShotPoint(elapsedMs: 29_000, pressureTenthsBar: 65, machineFlowTenthsMlPerSecond: 16, waterTenthsMl: 560, temperatureHundredthsC: 9380, weightHundredthsGram: 3820, scaleFlowHundredths: 150, brewing: true, beverageHundredthsGram: 3820, beverageSource: .confirmed, beverageSegmentId: 0, brewCompensationTenthsC: 15),
        ]

        let h = try await makeHarness(samplesByShot: ["shot-1": shot1Samples])
        defer { Task { await h.stopAndCleanup() } }

        let roastDay = try #require(BeanCalendarDay.parseISO("2026-12-01"))
        let purchaseDay = try #require(BeanCalendarDay.parseISO("2026-12-02"))

        // 1) Local bean matching BeanShelf "1001" (250g - 70g adj - 18g hist shot = 162g; cellar has 150g -> -12g reconcile)
        _ = try await h.inventory.addBatch(
            eventId: "local-add-1",
            batch: BeanBatch(id: "batch-local-1", bean: Bean(id: "bean-local-1", name: "埃塞 班莎 日晒"), initialMg: 250_000, purchasedOnEpochDay: purchaseDay, roastedOnEpochDay: roastDay),
            occurredAtEpochMs: 1_766_200_000_000
        )
        _ = try await h.inventory.adjust(eventId: "local-adj-1", batchId: "batch-local-1", deltaMg: -70_000, reason: "本地初始消耗", occurredAtEpochMs: 1_766_201_000_000)
        try await h.metadata.setDefaultDoseMg(beanId: "bean-local-1", doseMg: 19_000, updatedAtMs: 5_000)
        try await h.metadata.setDefaultCurveId(beanId: "bean-local-1", rawCurveId: "factory-v3-002")
        try await h.metadata.setLastGrind(beanId: "bean-local-1", rawGrind: "DF64 12.5")

        // Pre-link historical shot-0 (162g remaining)
        _ = try await h.inventory.consume(eventId: "shot-dose:shot-0", batchId: "batch-local-1", amountMg: 18_000, occurredAtEpochMs: 1_766_209_000_000)
        try await h.journal.observe(BrewJournalObservation(
            id: "shot-0",
            curveId: "factory-v3-002",
            startedAtMs: 1_766_209_000_000,
            endedAtMs: 1_766_209_027_000,
            elapsedMs: 27_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3600,
            observedMachineElapsedSeconds: 27,
            timingEvidenceVersion: 1
        ))
        try await h.journal.edit(id: "shot-0", notes: BrewJournalNotes(beanId: "bean-local-1", beanName: "埃塞 班莎 日晒", doseMg: 18_000, grind: "DF64 12.5", taste: "建联前历史出杯"))

        // 2) OpenHOYI-only active bean -> exports as newFromServer (hy:batch-hoyi-only)
        let geishaRoast = try #require(BeanCalendarDay.parseISO("2026-12-10"))
        _ = try await h.inventory.addBatch(
            eventId: "local-add-2",
            batch: BeanBatch(id: "batch-hoyi-only", bean: Bean(id: "bean-hoyi-only", name: "巴拿马 瑰夏"), initialMg: 100_000, roastedOnEpochDay: geishaRoast),
            occurredAtEpochMs: 1_766_202_000_000
        )
        try await h.metadata.setDefaultCurveId(beanId: "bean-hoyi-only", rawCurveId: "seq-preset-pour")

        // 3) Pre-link archived empty bean -> MUST stay frozen (never exported)
        _ = try await h.inventory.addBatch(
            eventId: "local-add-old",
            batch: BeanBatch(id: "batch-old-done", bean: Bean(id: "bean-old-done", name: "建联前空袋"), initialMg: 36_000),
            occurredAtEpochMs: 1_766_100_000_000
        )
        _ = try await h.inventory.consume(eventId: "shot-dose:old-shot", batchId: "batch-old-done", amountMg: 36_000, occurredAtEpochMs: 1_766_105_000_000)
        try await h.metadata.setArchived(batchId: "batch-old-done", archived: true)

        // 4) Staged deferred dose in BeanPreparationStore -> MUST NEVER leak into sync ledger!
        _ = try await h.preparation.prepare(
            eventId: "prep-deferred-1",
            batchId: "batch-local-1",
            beanId: "bean-local-1",
            beanName: "埃塞 班莎 日晒",
            amountMg: 18_000,
            inventory: h.inventory
        )

        // Pair via PIN
        let pin = await h.host.rotatePin().pin
        let pairRaw = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "POST",
            path: SyncProtocol.pathPairRequest,
            headers: ["Content-Type": "application/json"],
            body: try SyncDTOCodec.encode(PairRequest(
                clientId: "bs-cli-phone",
                clientAppId: SyncProtocol.appIdBeanShelf,
                clientVersionName: "5.64.27",
                clientDeviceName: "iPhone 18 Pro Max",
                pin: pin
            ))
        )
        #expect(pairRaw.statusCode == 200)
        let token = try #require(try SyncDTOCodec.decode(PairResponse.self, from: pairRaw.body).authToken)
        let linkTimeMs = h.clock.nowMs()

        // ---- ROUND 1: begin -> reconcile -> beans -> ledger (P0 defense 1) -> brews (backfill) -> commit ----
        let begin1Raw = try await signedPost(port: h.port, path: SyncProtocol.pathSessionBegin, clientId: "bs-cli-phone", authToken: token, timestampMs: h.clock.nowMs(), payload: SessionBeginRequest(peerId: "bs-cli-phone"))
        #expect(begin1Raw.statusCode == 200)
        let begin1 = try SyncDTOCodec.decode(SessionBeginResponse.self, from: begin1Raw.body)
        #expect(begin1.isInitialLink)
        #expect(begin1.sessionId.hasPrefix("sess-"))

        let reconcile1Raw = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathReconcileLinks,
            clientId: "bs-cli-phone",
            authToken: token,
            timestampMs: h.clock.nowMs(),
            payload: ReconcileLinksRequest(
                peerId: "bs-cli-phone",
                sessionId: begin1.sessionId,
                unlinkedCellarBeans: [
                    UnlinkedCellarBean(externalBeanId: "1001", name: "埃塞-班莎 日晒", roastDateIso: "2026-12-01", initialMg: 250_000, balanceMg: 150_000, status: SyncProtocol.statusStock),
                ]
            )
        )
        #expect(reconcile1Raw.statusCode == 200)
        let reconcile1 = try SyncDTOCodec.decode(ReconcileLinksResponse.self, from: reconcile1Raw.body)
        #expect(reconcile1.matchedLinks.count == 1)
        #expect(reconcile1.matchedLinks[0].linkId == "bs:1001")
        #expect(reconcile1.matchedLinks[0].reconcileDeltaMg == -12_000)
        #expect(reconcile1.matchedLinks[0].alignedBalanceMg == 150_000)

        var bean1001 = BeanSnapshotDto(
            linkId: "bs:1001",
            externalBeanId: "1001",
            name: "埃塞 班莎 日晒",
            roaster: "治光师",
            roastLevel: "",
            defaultDoseMg: 18_000,
            storageStatus: SyncProtocol.statusStock,
            flavorNotes: ["草莓", "柑橘", "红茶"]
        )
        bean1001.fieldUpdatedAtMs = ["roaster": 6_000, "flavorNotes": 6_000, "defaultDoseMg": 1_000]

        let beans1Raw = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSyncBeans,
            clientId: "bs-cli-phone",
            authToken: token,
            timestampMs: h.clock.nowMs(),
            payload: SyncBeansRequest(
                peerId: "bs-cli-phone",
                sessionId: begin1.sessionId,
                sinceMs: 0,
                beans: [
                    bean1001,
                    BeanSnapshotDto(linkId: "bs:2002", externalBeanId: "2002", name: "哥伦比亚 粉红波旁", initialMg: 200_000, balanceMg: 10_000, storageStatus: SyncProtocol.statusChilled),
                    BeanSnapshotDto(linkId: "bs:3003", externalBeanId: "3003", name: "在途蓝山", initialMg: 250_000, balanceMg: 250_000, storageStatus: SyncProtocol.statusTransit),
                    BeanSnapshotDto(linkId: "bs:4004", externalBeanId: "4004", name: "去年空袋", initialMg: 250_000, balanceMg: 0, storageStatus: SyncProtocol.statusDone, archived: true),
                ]
            )
        )
        #expect(beans1Raw.statusCode == 200)
        let beans1 = try SyncDTOCodec.decode(SyncBeansResponse.self, from: beans1Raw.body)
        // New local bean bs:2002 created; bs:3003 & bs:4004 ignored; hy:batch-hoyi-only exported; batch-old-done frozen
        #expect(await h.linkStore.findLink(linkId: "bs:2002") != nil)
        #expect(await h.linkStore.findLink(linkId: "bs:3003") == nil)
        #expect(await h.linkStore.findLink(linkId: "bs:4004") == nil)
        #expect(await h.linkStore.findLink(byBatchId: "batch-old-done") == nil)
        #expect(beans1.newFromServer.map(\.linkId) == ["hy:batch-hoyi-only"])
        #expect(await h.metadata.flavorOf("bean-local-1") == "草莓 · 柑橘 · 红茶")
        #expect(await h.metadata.defaultDoseMgOf("bean-local-1") == 19_000)
        #expect(await h.metadata.metadataOf("bean-local-1").roastLevel == "")

        // Ledger Round 1: send erroneous same-session historical event -> P0 Defense 1 MUST ignore & ACK without mutating balance!
        let ledger1Raw = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSyncLedger,
            clientId: "bs-cli-phone",
            authToken: token,
            timestampMs: h.clock.nowMs(),
            payload: SyncLedgerRequest(
                peerId: "bs-cli-phone",
                sessionId: begin1.sessionId,
                sinceServerEventSeq: 0,
                clientEvents: [
                    LedgerEventDto(eventId: "cellar-log:same-session-hist", linkId: "bs:1001", kind: SyncProtocol.ledgerKindBrewManual, deltaMg: -50_000, occurredAtMs: linkTimeMs - 5_000, reason: "建联前历史"),
                ]
            )
        )
        #expect(ledger1Raw.statusCode == 200)
        let ledger1 = try SyncDTOCodec.decode(SyncLedgerResponse.self, from: ledger1Raw.body)
        #expect(ledger1.appliedClientEventIds == ["cellar-log:same-session-hist"])
        // Balance stays exact 150g (NOT 100g!)
        #expect(await h.inventory.batch(id: "batch-local-1")?.balanceMg == 150_000)
        // ZERO pre-link / internal / staged-preparation events exported
        #expect(ledger1.serverEvents.isEmpty)
        #expect(!ledger1.serverEvents.contains(where: { $0.eventId == "prep-deferred-1" }))

        // Brews Round 1: historical shot-0 backfills with historicalBackfill=true, stockAlreadySettled=true, deductedDoseMg=0
        let brews1Raw = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSyncBrews,
            clientId: "bs-cli-phone",
            authToken: token,
            timestampMs: h.clock.nowMs(),
            payload: SyncBrewsRequest(peerId: "bs-cli-phone", sessionId: begin1.sessionId, sinceBrewSeq: 0)
        )
        #expect(brews1Raw.statusCode == 200)
        let brews1 = try SyncDTOCodec.decode(SyncBrewsResponse.self, from: brews1Raw.body)
        #expect(brews1.brews.count == 1)
        #expect(brews1.brews[0].shotId == "shot-0")
        #expect(brews1.brews[0].historicalBackfill)
        #expect(brews1.brews[0].stockAlreadySettled)
        #expect(brews1.brews[0].deductedDoseMg == 0)
        #expect(brews1.brews[0].doseMg == 18_000)

        // CRITICAL: syncedShots MUST NOT persist before /commit ACK, and onLocalDataMutated has NOT fired yet
        #expect(await h.linkStore.allSyncedShots(peerId: "bs-cli-phone").isEmpty)
        #expect(h.mutationCounter.current() == 0)

        // Commit Round 1
        let commit1Raw = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSessionCommit,
            clientId: "bs-cli-phone",
            authToken: token,
            timestampMs: h.clock.nowMs(),
            payload: SessionCommitRequest(
                peerId: "bs-cli-phone",
                sessionId: begin1.sessionId,
                ackedServerEventSeq: ledger1.serverEventSeq,
                ackedServerBrewSeq: brews1.brewSeq,
                clientSyncMs: h.clock.nowMs(),
                ackedShotIds: ["shot-0"]
            )
        )
        #expect(commit1Raw.statusCode == 200)
        let commit1 = try SyncDTOCodec.decode(SessionCommitResponse.self, from: commit1Raw.body)
        #expect(commit1.committed)
        #expect(await h.linkStore.allSyncedShots(peerId: "bs-cli-phone").keys.contains("shot-0"))
        #expect(h.mutationCounter.current() == 1)

        // Validate persisted files/bean_sync_links_v1.json passes CanonicalJSONChecksum + PassthroughDocumentValidator
        let linksBytes1 = try Data(contentsOf: h.linkStore.fileURL)
        try PassthroughDocumentValidator.validateBeanSyncLinks(linksBytes1)

        // ---- ROUND 2: post-link shot-1 (PR #327 temp), unsynced revert shot-2, P0 defense 2, floor clamp, note LWW ----
        h.clock.advance(by: 5_000)
        _ = try await h.inventory.consume(eventId: "shot-dose:shot-1", batchId: "batch-local-1", amountMg: 18_000, occurredAtEpochMs: h.clock.nowMs())
        try await h.journal.observe(BrewJournalObservation(
            id: "shot-1",
            curveId: "factory-v3-002",
            startedAtMs: h.clock.nowMs(),
            endedAtMs: h.clock.nowMs() + 29_000,
            elapsedMs: 29_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3820,
            observedMachineElapsedSeconds: 29,
            timingEvidenceVersion: 1
        ))
        try await h.journal.edit(id: "shot-1", notes: BrewJournalNotes(beanId: "bean-local-1", beanName: "埃塞 班莎 日晒", doseMg: 18_000, grind: "DF64 12.5", taste: "前段焦糖香", rating: 3, notesUpdatedAtMs: h.clock.nowMs() + 100))

        // shot-2 reverted BEFORE ever syncing -> MUST NOT be exported in ledger or brews
        _ = try await h.inventory.consume(eventId: "shot-dose:shot-2", batchId: "batch-local-1", amountMg: 18_000, occurredAtEpochMs: h.clock.nowMs() + 1_000)
        _ = try await h.inventory.adjust(eventId: "shot-revert:shot-2", batchId: "batch-local-1", deltaMg: 18_000, reason: "误按冲洗", occurredAtEpochMs: h.clock.nowMs() + 1_010)
        try await h.journal.observe(BrewJournalObservation(
            id: "shot-2",
            curveId: "factory-v3-002",
            startedAtMs: h.clock.nowMs() + 1_000,
            endedAtMs: h.clock.nowMs() + 21_000,
            elapsedMs: 20_000,
            status: .ended,
            weightHundredthsGram: 3000,
            observedMachineElapsedSeconds: 20,
            timingEvidenceVersion: 1
        ))

        h.clock.advance(by: 10_000)
        let begin2 = try SyncDTOCodec.decode(
            SessionBeginResponse.self,
            from: (try await signedPost(port: h.port, path: SyncProtocol.pathSessionBegin, clientId: "bs-cli-phone", authToken: token, timestampMs: h.clock.nowMs(), payload: SessionBeginRequest(peerId: "bs-cli-phone", lastServerEventSeq: commit1.committedEventSeq, lastServerBrewSeq: commit1.committedBrewSeq, lastSyncMs: linkTimeMs))).body
        )

        let batch2002Id = try #require(await h.linkStore.findLink(linkId: "bs:2002")?.localBatchId)
        let ledger2 = try SyncDTOCodec.decode(
            SyncLedgerResponse.self,
            from: (try await signedPost(
                port: h.port,
                path: SyncProtocol.pathSyncLedger,
                clientId: "bs-cli-phone",
                authToken: token,
                timestampMs: h.clock.nowMs(),
                payload: SyncLedgerRequest(
                    peerId: "bs-cli-phone",
                    sessionId: begin2.sessionId,
                    sinceServerEventSeq: commit1.committedEventSeq,
                    clientEvents: [
                        // P0 Defense 2: stale event > 5m before linkTimeMs -> ignored & ACKed without mutating 132g
                        LedgerEventDto(eventId: "cellar-log:stale-prelink", linkId: "bs:1001", kind: SyncProtocol.ledgerKindBrewManual, deltaMg: -40_000, occurredAtMs: linkTimeMs - 600_000, reason: "跨会话陈旧历史"),
                        // Post-link over-deduction on bs:2002 (10g left, -15g -> +5g floor clamp -> 0g!)
                        LedgerEventDto(eventId: "cellar-log:overdraw-2002", linkId: "bs:2002", kind: SyncProtocol.ledgerKindBrewManual, deltaMg: -15_000, occurredAtMs: h.clock.nowMs() - 1_000, reason: "手冲 V60 · 扣粉 15g"),
                    ]
                )
            )).body
        )
        #expect(Set(ledger2.appliedClientEventIds) == ["cellar-log:stale-prelink", "cellar-log:overdraw-2002"])
        #expect(ledger2.warnings.count == 1)
        #expect(ledger2.warnings[0].code == SyncProtocol.warnBalanceFloorClamped)
        #expect(await h.inventory.batch(id: "batch-local-1")?.balanceMg == 132_000)
        #expect(await h.inventory.batch(id: batch2002Id)?.balanceMg == 0)
        // shot-2 consume & revert suppressed; only shot-1 consume exported
        #expect(ledger2.serverEvents.map(\.eventId) == ["shot-dose:shot-1"])

        let brews2 = try SyncDTOCodec.decode(
            SyncBrewsResponse.self,
            from: (try await signedPost(
                port: h.port,
                path: SyncProtocol.pathSyncBrews,
                clientId: "bs-cli-phone",
                authToken: token,
                timestampMs: h.clock.nowMs(),
                payload: SyncBrewsRequest(
                    peerId: "bs-cli-phone",
                    sessionId: begin2.sessionId,
                    sinceBrewSeq: commit1.committedBrewSeq,
                    clientNoteUpdates: [
                        BrewNoteUpdateDto(shotId: "shot-1", rating: 5, taste: "冷却后莓果酸质更亮", grind: "DF64 12.5", notesUpdatedAtMs: h.clock.nowMs() + 500),
                        BrewNoteUpdateDto(shotId: "manual-v60-999", rating: 5, taste: "豆仓手冲", notesUpdatedAtMs: h.clock.nowMs() + 500),
                    ]
                )
            )).body
        )
        #expect(brews2.brews.count == 1)
        let pushed = brews2.brews[0]
        #expect(pushed.shotId == "shot-1")
        #expect(pushed.linkId == "bs:1001")
        #expect(pushed.measuredTempAvgHundredthsC == 9250)
        #expect(pushed.measuredTempEndHundredthsC == 9230)
        #expect(pushed.tempCompensated)
        #expect(pushed.peakPressureTenthsBar == 91)
        #expect(pushed.firstDropMs == 5_000)
        #expect(pushed.doseMg == 18_000)
        #expect(pushed.deductedDoseMg == 18_000)
        #expect(!pushed.historicalBackfill)
        #expect(!pushed.stockAlreadySettled)
        #expect(brews2.revertedShots.isEmpty)

        // Client note update applied to shot-1; unknown non-HOYI shot ignored
        #expect(await h.journal.find(id: "shot-1")?.notes.rating == 5)
        #expect(await h.journal.find(id: "shot-1")?.notes.taste == "冷却后莓果酸质更亮")
        #expect(await h.journal.find(id: "manual-v60-999") == nil)

        let commit2 = try SyncDTOCodec.decode(
            SessionCommitResponse.self,
            from: (try await signedPost(
                port: h.port,
                path: SyncProtocol.pathSessionCommit,
                clientId: "bs-cli-phone",
                authToken: token,
                timestampMs: h.clock.nowMs(),
                payload: SessionCommitRequest(
                    peerId: "bs-cli-phone",
                    sessionId: begin2.sessionId,
                    ackedServerEventSeq: ledger2.serverEventSeq,
                    ackedServerBrewSeq: brews2.brewSeq,
                    clientSyncMs: h.clock.nowMs(),
                    ackedShotIds: ["shot-1"]
                )
            )).body
        )
        #expect(commit2.committed)
        #expect(h.mutationCounter.current() == 2)

        // ---- ROUND 3: post-sync revert of shot-1 & linked DONE -> archived ----
        h.clock.advance(by: 10_000)
        _ = try await h.inventory.adjust(eventId: "shot-revert:shot-1", batchId: "batch-local-1", deltaMg: 18_000, reason: "撤销误关联萃取", occurredAtEpochMs: h.clock.nowMs())

        let begin3 = try SyncDTOCodec.decode(
            SessionBeginResponse.self,
            from: (try await signedPost(port: h.port, path: SyncProtocol.pathSessionBegin, clientId: "bs-cli-phone", authToken: token, timestampMs: h.clock.nowMs(), payload: SessionBeginRequest(peerId: "bs-cli-phone", lastServerEventSeq: commit2.committedEventSeq, lastServerBrewSeq: commit2.committedBrewSeq))).body
        )
        var doneBean = BeanSnapshotDto(linkId: "bs:1001", externalBeanId: "1001", name: "埃塞 班莎 日晒", storageStatus: SyncProtocol.statusDone, archived: true)
        doneBean.fieldUpdatedAtMs["storageStatus"] = h.clock.nowMs()
        _ = try await signedPost(port: h.port, path: SyncProtocol.pathSyncBeans, clientId: "bs-cli-phone", authToken: token, timestampMs: h.clock.nowMs(), payload: SyncBeansRequest(peerId: "bs-cli-phone", sessionId: begin3.sessionId, beans: [doneBean]))
        #expect(await h.metadata.isArchived("batch-local-1"))
        #expect(await h.metadata.effectiveStorageStatus("batch-local-1") == SyncProtocol.statusDone)

        let brews3 = try SyncDTOCodec.decode(
            SyncBrewsResponse.self,
            from: (try await signedPost(port: h.port, path: SyncProtocol.pathSyncBrews, clientId: "bs-cli-phone", authToken: token, timestampMs: h.clock.nowMs(), payload: SyncBrewsRequest(peerId: "bs-cli-phone", sessionId: begin3.sessionId, sinceBrewSeq: commit2.committedBrewSeq))).body
        )
        #expect(brews3.brews.isEmpty)
        #expect(brews3.revertedShots.count == 1)
        #expect(brews3.revertedShots[0].shotId == "shot-1")
        #expect(brews3.revertedShots[0].revertEventId == "shot-revert:shot-1")

        _ = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSessionCommit,
            clientId: "bs-cli-phone",
            authToken: token,
            timestampMs: h.clock.nowMs(),
            payload: SessionCommitRequest(
                peerId: "bs-cli-phone",
                sessionId: begin3.sessionId,
                ackedServerEventSeq: commit2.committedEventSeq,
                ackedServerBrewSeq: brews3.brewSeq,
                clientSyncMs: h.clock.nowMs(),
                ackedRevertShotIds: ["shot-1"]
            )
        )
        #expect(await h.linkStore.allSyncedShots(peerId: "bs-cli-phone")["shot-1"]?.revertedPushed == true)

        // Final files/bean_sync_links_v1.json passes strict checksum & validator
        let finalLinksBytes = try Data(contentsOf: h.linkStore.fileURL)
        try PassthroughDocumentValidator.validateBeanSyncLinks(finalLinksBytes)
    }

    // MARK: - Test 4: Serial syncTxLock under concurrent TCP sync mutations

    @Test("Concurrent signed /v1/sync/ledger requests serialize cleanly through syncTxLock and drain to zero")
    func serialSyncTxLockSerializesConcurrentMutations() async throws {
        let h = try await makeHarness()
        defer { Task { await h.stopAndCleanup() } }

        _ = try await h.inventory.addBatch(
            eventId: "add-conc",
            batch: BeanBatch(id: "batch-conc", bean: Bean(id: "bean-conc", name: "并发测试豆"), initialMg: 200_000),
            occurredAtEpochMs: h.clock.nowMs() - 600_000
        )
        try await h.linkStore.upsertLink(BeanSyncLink(linkId: "bs:conc", localBeanId: "bean-conc", localBatchId: "batch-conc", externalBeanId: "conc", peerId: "cli-conc", linkedAtMs: h.clock.nowMs() - 600_000))
        try await h.linkStore.recordBaseline(
            peerId: "cli-conc",
            baseline: PeerLinkBaseline(linkId: "bs:conc", baselineEventIndex: 1, baselineEventIds: ["add-conc"], linkedAtMs: h.clock.nowMs() - 600_000)
        )

        let pin = await h.host.rotatePin().pin
        let pairRaw = try await LoopbackHTTPClient.send(
            port: h.port,
            method: "POST",
            path: SyncProtocol.pathPairRequest,
            headers: ["Content-Type": "application/json"],
            body: try SyncDTOCodec.encode(PairRequest(clientId: "cli-conc", pin: pin))
        )
        let token = try #require(try SyncDTOCodec.decode(PairResponse.self, from: pairRaw.body).authToken)
        let now = h.clock.nowMs()
        let port = h.port

        try await withThrowingTaskGroup(of: Int.self) { group in
            for idx in 1...6 {
                group.addTask {
                    let req = SyncLedgerRequest(
                        peerId: "cli-conc",
                        sinceServerEventSeq: 0,
                        clientEvents: [
                            LedgerEventDto(
                                eventId: "cellar-log:conc-\(idx)",
                                linkId: "bs:conc",
                                kind: SyncProtocol.ledgerKindBrewManual,
                                deltaMg: -10_000,
                                occurredAtMs: now - Int64(idx * 1_000),
                                reason: "并发扣豆 #\(idx)"
                            ),
                        ]
                    )
                    let resp = try await self.signedPost(
                        port: port,
                        path: SyncProtocol.pathSyncLedger,
                        clientId: "cli-conc",
                        authToken: token,
                        timestampMs: now,
                        payload: req
                    )
                    return resp.statusCode
                }
            }
            for try await status in group {
                #expect(status == 200)
            }
        }

        let drained = await h.host.waitForInFlightWritesToDrain(timeoutMs: 2_000)
        #expect(drained)
        #expect(await h.host.inFlightWriteCount == 0)
        // 200g - 6 * 10g = 140g exact with zero lost updates
        #expect(await h.inventory.batch(id: "batch-conc")?.balanceMg == 140_000)
    }

    // MARK: - Test 5: Deferred Partial ACK, Unpair/Re-pair Re-baseline, Post-link DONE & Note Push

    @Test("Deferred /commit partial ACK retries unacked shots, unpair/re-pair re-baselines cleanly, and post-link emptied batch exports DONE")
    func deferredPartialAckRepairRebaselinePostLinkDoneAndServerNotes() async throws {
        let h = try await makeHarness()
        defer { Task { await h.stopAndCleanup() } }

        // Pair client first at T0
        let pin1 = await h.host.rotatePin().pin
        let pair1 = try SyncDTOCodec.decode(
            PairResponse.self,
            from: (try await LoopbackHTTPClient.send(
                port: h.port,
                method: "POST",
                path: SyncProtocol.pathPairRequest,
                headers: ["Content-Type": "application/json"],
                body: try SyncDTOCodec.encode(PairRequest(clientId: "cli-ack", pin: pin1))
            )).body
        )
        let token1 = try #require(pair1.authToken)

        // Post-link: add a 36g sample bag, pull 2x18g emptying & archiving BEFORE next sync
        h.clock.advance(by: 60_000)
        let addTs = h.clock.nowMs()
        _ = try await h.inventory.addBatch(
            eventId: "add-sample",
            batch: BeanBatch(id: "batch-sample", bean: Bean(id: "bean-sample", name: "建联后小样豆"), initialMg: 36_000),
            occurredAtEpochMs: addTs
        )
        try await h.metadata.setDefaultDoseMg(beanId: "bean-sample", doseMg: 19_000, updatedAtMs: addTs)

        for (idx, sid) in ["shot-a", "shot-b"].enumerated() {
            let t = addTs + Int64((idx + 1) * 10_000)
            _ = try await h.inventory.consume(eventId: "shot-dose:\(sid)", batchId: "batch-sample", amountMg: 18_000, occurredAtEpochMs: t)
            try await h.journal.observe(BrewJournalObservation(
                id: sid,
                curveId: "factory-v3-002",
                startedAtMs: t,
                endedAtMs: t + 28_000,
                elapsedMs: 28_000,
                status: .ended,
                reason: "TARGET_WEIGHT",
                weightHundredthsGram: 3600,
                observedMachineElapsedSeconds: 28,
                timingEvidenceVersion: 1
            ))
            try await h.journal.edit(id: sid, notes: BrewJournalNotes(beanId: "bean-sample", beanName: "建联后小样豆", doseMg: 18_000))
        }
        // Review-page post-hoc rebind shot with nil doseMg -> falls back to defaultDoseMg=19000, deductedDoseMg=0, stockAlreadySettled=true
        try await h.journal.observe(BrewJournalObservation(
            id: "shot-rebind",
            curveId: "factory-v3-002",
            startedAtMs: addTs + 30_000,
            endedAtMs: addTs + 59_000,
            elapsedMs: 29_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3800,
            observedMachineElapsedSeconds: 29,
            timingEvidenceVersion: 1
        ))
        try await h.journal.edit(id: "shot-rebind", notes: BrewJournalNotes(beanId: "bean-sample", beanName: "建联后小样豆", doseMg: nil, taste: "复盘补绑"))
        try await h.metadata.setArchived(batchId: "batch-sample", archived: true)

        h.clock.advance(by: 40_000)

        // Session 1: beans exports post-link emptied batch as DONE; brews returns 3 shots; client DROPS without /commit!
        let s1 = try SyncDTOCodec.decode(
            SessionBeginResponse.self,
            from: (try await signedPost(port: h.port, path: SyncProtocol.pathSessionBegin, clientId: "cli-ack", authToken: token1, timestampMs: h.clock.nowMs(), payload: SessionBeginRequest(peerId: "cli-ack"))).body
        )
        let beans1 = try SyncDTOCodec.decode(
            SyncBeansResponse.self,
            from: (try await signedPost(port: h.port, path: SyncProtocol.pathSyncBeans, clientId: "cli-ack", authToken: token1, timestampMs: h.clock.nowMs(), payload: SyncBeansRequest(peerId: "cli-ack", sessionId: s1.sessionId))).body
        )
        #expect(beans1.newFromServer.count == 1)
        #expect(beans1.newFromServer[0].storageStatus == SyncProtocol.statusDone)
        #expect(beans1.newFromServer[0].archived)
        #expect(beans1.newFromServer[0].balanceMg == 0)

        let brews1 = try SyncDTOCodec.decode(
            SyncBrewsResponse.self,
            from: (try await signedPost(port: h.port, path: SyncProtocol.pathSyncBrews, clientId: "cli-ack", authToken: token1, timestampMs: h.clock.nowMs(), payload: SyncBrewsRequest(peerId: "cli-ack", sessionId: s1.sessionId))).body
        )
        #expect(Set(brews1.brews.map(\.shotId)) == ["shot-a", "shot-b", "shot-rebind"])
        let rebindDto = try #require(brews1.brews.first(where: { $0.shotId == "shot-rebind" }))
        #expect(rebindDto.doseMg == 19_000)
        #expect(rebindDto.deductedDoseMg == 0)
        #expect(rebindDto.stockAlreadySettled)
        // Dropped before commit -> syncedShots still empty
        #expect(await h.linkStore.allSyncedShots(peerId: "cli-ack").isEmpty)

        // Session 2: all 3 re-sent; client ACKs ONLY shot-a
        let s2 = try SyncDTOCodec.decode(
            SessionBeginResponse.self,
            from: (try await signedPost(port: h.port, path: SyncProtocol.pathSessionBegin, clientId: "cli-ack", authToken: token1, timestampMs: h.clock.nowMs(), payload: SessionBeginRequest(peerId: "cli-ack"))).body
        )
        let brews2 = try SyncDTOCodec.decode(
            SyncBrewsResponse.self,
            from: (try await signedPost(port: h.port, path: SyncProtocol.pathSyncBrews, clientId: "cli-ack", authToken: token1, timestampMs: h.clock.nowMs(), payload: SyncBrewsRequest(peerId: "cli-ack", sessionId: s2.sessionId))).body
        )
        #expect(Set(brews2.brews.map(\.shotId)) == ["shot-a", "shot-b", "shot-rebind"])
        _ = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSessionCommit,
            clientId: "cli-ack",
            authToken: token1,
            timestampMs: h.clock.nowMs(),
            payload: SessionCommitRequest(peerId: "cli-ack", sessionId: s2.sessionId, ackedServerBrewSeq: brews2.brewSeq, ackedShotIds: ["shot-a"])
        )
        #expect(Set(await h.linkStore.allSyncedShots(peerId: "cli-ack").keys) == ["shot-a"])

        // Edit shot-a notes locally -> Session 3 pushes ONLY unacked shot-b & shot-rebind + noteUpdatesFromServer for shot-a!
        h.clock.advance(by: 5_000)
        try await h.journal.editUserNotes(
            id: "shot-a",
            notes: BrewJournalNotes(beanId: "bean-sample", beanName: "建联后小样豆", doseMg: 18_000, taste: "回甘持久", rating: 4),
            nowMs: h.clock.nowMs()
        )
        let s3 = try SyncDTOCodec.decode(
            SessionBeginResponse.self,
            from: (try await signedPost(port: h.port, path: SyncProtocol.pathSessionBegin, clientId: "cli-ack", authToken: token1, timestampMs: h.clock.nowMs(), payload: SessionBeginRequest(peerId: "cli-ack"))).body
        )
        let brews3 = try SyncDTOCodec.decode(
            SyncBrewsResponse.self,
            from: (try await signedPost(port: h.port, path: SyncProtocol.pathSyncBrews, clientId: "cli-ack", authToken: token1, timestampMs: h.clock.nowMs(), payload: SyncBrewsRequest(peerId: "cli-ack", sessionId: s3.sessionId))).body
        )
        #expect(Set(brews3.brews.map(\.shotId)) == ["shot-b", "shot-rebind"])
        #expect(brews3.noteUpdatesFromServer.count == 1)
        #expect(brews3.noteUpdatesFromServer[0].shotId == "shot-a")
        #expect(brews3.noteUpdatesFromServer[0].taste == "回甘持久")
        #expect(brews3.noteUpdatesFromServer[0].rating == 4)

        _ = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSessionCommit,
            clientId: "cli-ack",
            authToken: token1,
            timestampMs: h.clock.nowMs(),
            payload: SessionCommitRequest(peerId: "cli-ack", sessionId: s3.sessionId, ackedServerBrewSeq: brews3.brewSeq, ackedShotIds: ["shot-b", "shot-rebind"])
        )

        // Session 4: 0 changes -> summary reports "已是最新，无需更新"
        let s4 = try SyncDTOCodec.decode(
            SessionBeginResponse.self,
            from: (try await signedPost(port: h.port, path: SyncProtocol.pathSessionBegin, clientId: "cli-ack", authToken: token1, timestampMs: h.clock.nowMs(), payload: SessionBeginRequest(peerId: "cli-ack"))).body
        )
        _ = try await signedPost(
            port: h.port,
            path: SyncProtocol.pathSessionCommit,
            clientId: "cli-ack",
            authToken: token1,
            timestampMs: h.clock.nowMs(),
            payload: SessionCommitRequest(peerId: "cli-ack", sessionId: s4.sessionId)
        )
        #expect(await h.linkStore.peerCursor(peerId: "cli-ack").lastSyncSummary == "已是最新，无需更新")

        // Revoke + re-pair -> re-baselines cleanly with 0 ledger replay and all 3 historical shots backfilled with deductedDoseMg=0
        #expect(try await h.host.revokePeer(peerId: "cli-ack"))
        let pin2 = await h.host.rotatePin().pin
        let pair2 = try SyncDTOCodec.decode(
            PairResponse.self,
            from: (try await LoopbackHTTPClient.send(
                port: h.port,
                method: "POST",
                path: SyncProtocol.pathPairRequest,
                headers: ["Content-Type": "application/json"],
                body: try SyncDTOCodec.encode(PairRequest(clientId: "cli-ack", pin: pin2))
            )).body
        )
        let token2 = try #require(pair2.authToken)
        let s5 = try SyncDTOCodec.decode(
            SessionBeginResponse.self,
            from: (try await signedPost(port: h.port, path: SyncProtocol.pathSessionBegin, clientId: "cli-ack", authToken: token2, timestampMs: h.clock.nowMs(), payload: SessionBeginRequest(peerId: "cli-ack"))).body
        )
        #expect(s5.isInitialLink)
        // Re-verify QR encoding helper & host snapshot APIs
        let qr = try await h.host.pairingQRURI(host: "192.168.1.20", port: h.port, ensurePin: true)
        let qrPayload = try #require(SyncPairingQRCodec.decode(qr))
        #expect(qrPayload.port == Int(h.port))
        #expect(qrPayload.pin.count == 6)
        let hostSnap = await h.host.snapshot()
        #expect(hostSnap.pairedPeers.count == 1)
        #expect(hostSnap.acceptingWrites)
        #expect(hostSnap.inFlightWriteCount == 0)
    }

    @Test("BeanShelf soft-delete isolation: unlinked deleted omitted, linked deleted exports 0g DONE archived and is never resurrected")
    func beanShelfSoftDeleteIsolationAndTombstonePreservation() async throws {
        let h = try await makeHarness()
        defer { Task { await h.stopAndCleanup() } }

        // Seed 2 batches: one unlinked soft-deleted, one linked soft-deleted.
        let unlinkedBatch = BeanBatch(id: "batch-del-unlinked", bean: Bean(id: "bean-del-1", name: "Unlinked Deleted"), initialMg: 250_000)
        let linkedBatch = BeanBatch(id: "batch-del-linked", bean: Bean(id: "bean-del-2", name: "Linked Deleted"), initialMg: 200_000)
        _ = try await h.inventory.addBatch(eventId: "ev-u1", batch: unlinkedBatch, occurredAtEpochMs: h.clock.nowMs())
        _ = try await h.inventory.addBatch(eventId: "ev-l1", batch: linkedBatch, occurredAtEpochMs: h.clock.nowMs())

        // Pair a BeanShelf client with PIN.
        let pin = await h.host.rotatePin().pin
        let pairResp = try SyncDTOCodec.decode(
            PairResponse.self,
            from: (try await LoopbackHTTPClient.send(
                port: h.port,
                method: "POST",
                path: SyncProtocol.pathPairRequest,
                headers: ["Content-Type": "application/json"],
                body: try SyncDTOCodec.encode(PairRequest(clientId: "cli-softdel", pin: pin))
            )).body
        )
        let token = try #require(pairResp.authToken)

        // Link ONLY linkedBatch to external BeanShelf ID "del-99".
        try await h.linkStore.upsertLink(
            BeanSyncLink(
                linkId: "bs:del-99",
                localBeanId: linkedBatch.bean.id,
                localBatchId: linkedBatch.id,
                externalBeanId: "del-99",
                peerId: "cli-softdel",
                linkedAtMs: h.clock.nowMs()
            )
        )

        // Soft-delete both batches locally.
        try await h.metadata.setDeleted(batchId: unlinkedBatch.id, deleted: true, deletedAtMs: h.clock.nowMs(), updatedAtMs: h.clock.nowMs())
        try await h.metadata.setDeleted(batchId: linkedBatch.id, deleted: true, deletedAtMs: h.clock.nowMs(), updatedAtMs: h.clock.nowMs())

        let s1 = try SyncDTOCodec.decode(
            SessionBeginResponse.self,
            from: (try await signedPost(
                port: h.port,
                path: SyncProtocol.pathSessionBegin,
                clientId: "cli-softdel",
                authToken: token,
                timestampMs: h.clock.nowMs(),
                payload: SessionBeginRequest(peerId: "cli-softdel")
            )).body
        )

        // Client tries to send an active update for bs:del-99 -> must NOT resurrect local soft-deleted tombstone!
        var inboundActive = BeanSnapshotDto(
            linkId: "bs:del-99",
            externalBeanId: "del-99",
            name: "Linked Deleted",
            initialMg: 200_000,
            balanceMg: 150_000,
            storageStatus: SyncProtocol.statusStock,
            archived: false
        )
        inboundActive.fieldUpdatedAtMs = ["storageStatus": h.clock.nowMs() + 10_000]
        let beansResp = try SyncDTOCodec.decode(
            SyncBeansResponse.self,
            from: (try await signedPost(
                port: h.port,
                path: SyncProtocol.pathSyncBeans,
                clientId: "cli-softdel",
                authToken: token,
                timestampMs: h.clock.nowMs(),
                payload: SyncBeansRequest(
                    peerId: "cli-softdel",
                    sessionId: s1.sessionId,
                    sinceMs: 0,
                    beans: [inboundActive]
                )
            )).body
        )

        // Unlinked soft-deleted batch MUST NOT appear in server export!
        let allExported = beansResp.mergedBeans + beansResp.newFromServer
        #expect(!allExported.contains(where: { $0.linkId == "hy:\(unlinkedBatch.id)" }))
        // Linked soft-deleted batch MUST export as 0g / DONE / archived=true!
        let exportedLinked = try #require(allExported.first(where: { $0.linkId == "bs:del-99" }))
        #expect(exportedLinked.balanceMg == 0)
        #expect(exportedLinked.storageStatus == SyncProtocol.statusDone)
        #expect(exportedLinked.archived == true)
        // Local tombstone MUST remain intact!
        #expect(await h.metadata.isDeleted(linkedBatch.id) == true)
    }
}
