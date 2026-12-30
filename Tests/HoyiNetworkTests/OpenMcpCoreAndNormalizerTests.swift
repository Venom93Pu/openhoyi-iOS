import Foundation
import Testing
import HoyiProtocol
import HoyiSession
import HoyiData
@testable import HoyiNetwork

// MARK: - Test Clock & Mock SSE Transport

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64

    init(_ start: Int64 = 1_700_000_000_000) {
        self.current = start
    }

    func now() -> Int64 {
        lock.withLock { current }
    }

    func set(_ value: Int64) {
        lock.withLock { current = value }
    }

    func advance(by delta: Int64) {
        lock.withLock { current += delta }
    }
}

private final class MockSseTransport: OpenMcpSseTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _sentFrames: [String] = []
    private var _closed = false
    private var _eofHandler: (@Sendable () -> Void)?
    private var blockSends: Bool
    private var blockedContinuations: [CheckedContinuation<Bool, Never>] = []

    init(blockSends: Bool = false) {
        self.blockSends = blockSends
    }

    var sentFrames: [String] {
        lock.withLock { _sentFrames }
    }

    var isClosed: Bool {
        lock.withLock { _closed }
    }

    func send(_ data: Data) async -> Bool {
        let shouldBlock: Bool = lock.withLock {
            if _closed { return false }
            return blockSends
        }
        if shouldBlock {
            let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                let alreadyClosed: Bool = lock.withLock {
                    if _closed { return true }
                    blockedContinuations.append(cont)
                    return false
                }
                if alreadyClosed {
                    cont.resume(returning: false)
                }
            }
            if !ok { return false }
        }
        return lock.withLock {
            if _closed { return false }
            _sentFrames.append(String(data: data, encoding: .utf8) ?? "")
            return true
        }
    }

    func unblockSends() {
        let pending: [CheckedContinuation<Bool, Never>] = lock.withLock {
            blockSends = false
            let copy = blockedContinuations
            blockedContinuations.removeAll()
            return copy
        }
        for cont in pending {
            cont.resume(returning: true)
        }
    }

    func startEOFWatcher(onEOF: @escaping @Sendable () -> Void) {
        lock.withLock {
            _eofHandler = onEOF
        }
    }

    func simulatePeerEOF() {
        let handler = lock.withLock { _eofHandler }
        handler?()
    }

    func close() {
        let pending: [CheckedContinuation<Bool, Never>] = lock.withLock {
            _closed = true
            let copy = blockedContinuations
            blockedContinuations.removeAll()
            return copy
        }
        for cont in pending {
            cont.resume(returning: false)
        }
    }
}

private func makeIdleFrame(
    brewTempHundredthsC: Int = 9300,
    steamTempHundredthsC: Int = 12500,
    brewPressureTenthsBar: Int = 0,
    steamPressureTenthsBar: Int = 12,
    sleepStateRaw: Int = 0,
    alarmBits: UInt16 = 0
) -> IdleTelemetry {
    IdleTelemetry(
        brewTemperatureHundredthsC: brewTempHundredthsC,
        steamTemperatureHundredthsC: steamTempHundredthsC,
        brewPressureTenthsBar: brewPressureTenthsBar,
        steamPressureTenthsBar: steamPressureTenthsBar,
        sleepStateRaw: sleepStateRaw,
        alarmBits: alarmBits,
        cupCount: 42,
        extraSensorRaw: 0,
        raw: ByteFrame([0x40])
    )
}

private func makeExtractionFrame(
    elapsedSeconds: Int = 12,
    pressureTenthsBar: Int = 90,
    waterTenthsMl: Int = 250,
    tempHundredthsC: Int = 9300,
    flowTenthsMlPerSecond: Int = 22
) -> ExtractionTelemetry {
    ExtractionTelemetry(
        slotOrPhase: 1,
        elapsedSeconds: elapsedSeconds,
        pressureTenthsBar: pressureTenthsBar,
        totalWaterTenthsMl: waterTenthsMl,
        brewTemperatureHundredthsC: tempHundredthsC,
        flowTenthsMlPerSecond: flowTenthsMlPerSecond,
        statusBits: 64,
        manualStageRaw: 0,
        raw: ByteFrame([0x80])
    )
}

private func makeScaleObservation(weightHundredthsGram: Int = 1800, receivedAtMs: Int64) -> ScaleObservation {
    ScaleObservation(
        hundredthsGram: weightHundredthsGram,
        hundredthsGramPerSecond: 15,
        batteryPercent: 85,
        unitVerified: true,
        raw: ByteFrame([0x01]),
        evidence: .verifiedTransport,
        receivedAtMs: receivedAtMs
    )
}

private func makeValidCustomCurve(id: String = CustomCurveDocument.newId(), name: String = "Test Curve") -> CustomCurveDocument {
    CustomCurveDocument(
        id: id,
        name: name,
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
}

// MARK: - Protocol, Scopes, Token & QR Tests

@Suite("OpenMcpCoreAndNormalizerTests")
struct OpenMcpCoreAndNormalizerTests {

    @Test("Protocol version negotiation supports 2025-03-26/2025-06-18/2024-11-05 and falls back to 2025-03-26")
    func protocolVersionNegotiation() {
        #expect(OpenMcpProtocol.defaultProtocolVersion == "2025-03-26")
        #expect(OpenMcpProtocol.serviceType == "_openhoyi-mcp._tcp")
        #expect(OpenMcpProtocol.mcpPath == "/v1/mcp")
        #expect(OpenMcpProtocol.negotiateProtocolVersion("2025-03-26") == "2025-03-26")
        #expect(OpenMcpProtocol.negotiateProtocolVersion("2025-06-18") == "2025-06-18")
        #expect(OpenMcpProtocol.negotiateProtocolVersion("2024-11-05") == "2024-11-05")
        #expect(OpenMcpProtocol.negotiateProtocolVersion("2099-01-01") == "2025-03-26")
        #expect(OpenMcpProtocol.negotiateProtocolVersion(nil) == "2025-03-26")
        #expect(OpenMcpProtocol.negotiateProtocolVersion("") == "2025-03-26")
    }

    @Test("Bearer token generation, SHA-256 constant-time verification, and preview redaction")
    func bearerTokenAndSha256Verification() {
        let token1 = OpenMcpProtocol.generateBearerToken()
        let token2 = OpenMcpProtocol.generateBearerToken()
        #expect(token1 != token2)
        #expect(token1.hasPrefix("ohmcp_"))
        #expect(token1.count == 6 + 48)
        #expect(OpenMcpProtocol.isValidBearerTokenFormat(token1))
        #expect(!OpenMcpProtocol.isValidBearerTokenFormat("ohmcp_short"))
        #expect(!OpenMcpProtocol.isValidBearerTokenFormat("wrong_" + String(repeating: "a", count: 48)))

        let hash = OpenMcpProtocol.sha256Hex(token1)
        #expect(hash.count == 64)
        #expect(OpenMcpProtocol.verifyToken(token1, matchesSha256: hash))
        #expect(!OpenMcpProtocol.verifyToken(token2, matchesSha256: hash))
        #expect(!OpenMcpProtocol.verifyToken(token1 + "x", matchesSha256: hash))

        let preview = OpenMcpProtocol.redactTokenPreview(token1)
        #expect(preview.hasPrefix("ohmcp_"))
        #expect(preview.contains("..."))
        #expect(preview != token1)
        #expect(preview.count < token1.count)

        let pin = OpenMcpProtocol.generatePin6()
        #expect(pin.count == 6)
        let pinAllDigits = pin.allSatisfy { $0.isNumber }
        #expect(pinAllDigits)
    }

    @Test("7-level OpenMcpScope parsing never implicitly elevates legacy records")
    func scopeParsingAndNoImplicitElevation() {
        #expect(OpenMcpScope.allCases.count == 7)
        #expect(OpenMcpScope.defaultScopes == [.read])

        // Empty or nil defaults strictly to [.read] only.
        #expect(OpenMcpScope.parseList(nil) == [.read])
        #expect(OpenMcpScope.parseList([]) == [.read])

        // Legacy client with read + write:notes must never implicitly gain propose/control:device/control:power.
        let legacy = OpenMcpScope.parseList(["read", "write:notes", "unknown_future_scope"])
        #expect(legacy == [.read, .writeNotes])
        #expect(!legacy.contains(.propose))
        #expect(!legacy.contains(.writeBeans))
        #expect(!legacy.contains(.writeCurves))
        #expect(!legacy.contains(.controlDevice))
        #expect(!legacy.contains(.controlPower))

        // All 7 wire strings map cleanly.
        let allWires = ["read", "propose", "write:notes", "write:beans", "write:curves", "control:device", "control:power"]
        #expect(OpenMcpScope.parseList(allWires) == Set(OpenMcpScope.allCases))
    }

    @Test("OpenMcpPairingQRCodec encodes and decodes openhoyi://mcp-pair URIs cleanly")
    func pairingQrCodecRoundtrip() throws {
        let payload = OpenMcpPairingQRCodec.Payload(
            protocolVersion: 1,
            host: "192.168.1.42",
            port: 19733,
            pin: "482916",
            serverId: "ohmcp-srv-abcdef0123456789",
            serverAppId: "io.openhoyi.mobile",
            serverBuildType: "release",
            deviceName: "OpenHOYI iPad 吧台",
            mcpPath: "/v1/mcp"
        )
        let uri = try OpenMcpPairingQRCodec.encode(payload)
        #expect(uri.hasPrefix("openhoyi://mcp-pair?v=1&"))
        let decoded = OpenMcpPairingQRCodec.decode(uri)
        #expect(decoded == payload)

        #expect(OpenMcpPairingQRCodec.decode(nil) == nil)
        #expect(OpenMcpPairingQRCodec.decode("openhoyi://sync-pair?v=1&host=1.2.3.4&port=19731&sid=abc") == nil)
        #expect(OpenMcpPairingQRCodec.decode("openhoyi://mcp-pair?v=1&host=1.2.3.4&port=0&sid=abc") == nil)
        #expect(OpenMcpPairingQRCodec.decode("openhoyi://mcp-pair?v=1&host=&port=19733&sid=abc") == nil)
    }

    // MARK: - Stores Tests

    @Test("OpenMcpClientStore persists exclusively in CredentialVault with zero disk files and no legacy scope elevation")
    func clientStoreVaultOnlyAndLegacyReload() async throws {
        let temp = try TempNetworkSandbox(mode: .mock, prefix: "openmcp-client-store")
        defer { temp.cleanup() }
        let vault = InMemoryCredentialVault()
        let clock = MutableClock(1_700_000_000_000)

        let store = OpenMcpClientStore(vault: vault, clock: { clock.now() })
        let sid = await store.serverId()
        #expect(sid.hasPrefix("ohmcp-srv-"))
        #expect(sid.count == "ohmcp-srv-".count + 16)

        let (manualRec, rawToken) = try await store.createManualClient(clientName: "Claude Desktop", scopes: [.read])
        #expect(manualRec.scopes == [.read])
        #expect(manualRec.origin == .manual)
        #expect(manualRec.tokenSha256 == OpenMcpProtocol.sha256Hex(rawToken))
        #expect(!manualRec.tokenPreview.contains(rawToken))

        // Zero files written to filesDirectory or networkDirectory.
        let netContents = try FileManager.default.contentsOfDirectory(atPath: temp.sandbox.networkDirectory.path)
        let filesContents = try FileManager.default.contentsOfDirectory(atPath: temp.sandbox.filesDirectory.path)
        #expect(netContents.isEmpty)
        #expect(filesContents.isEmpty)

        // Vault raw payload must never contain plaintext token.
        let vaultRaw = try vault.readString(key: OpenMcpClientStore.vaultKey)
        #expect(vaultRaw != nil)
        #expect(!(vaultRaw?.contains(rawToken) ?? true))

        // Auth succeeds for raw token and fails for wrong token.
        #expect(await store.authenticate(rawToken: rawToken)?.clientId == manualRec.clientId)
        #expect(await store.authenticate(rawToken: "ohmcp_" + String(repeating: "0", count: 48)) == nil)

        // Reload from same vault in a fresh store instance preserves serverId & exact scopes without elevating control scopes.
        let reloaded = OpenMcpClientStore(vault: vault, clock: { clock.now() })
        #expect(await reloaded.serverId() == sid)
        let reloadedClient = await reloaded.authenticate(rawToken: rawToken)
        #expect(reloadedClient?.scopes == [.read])

        // Update scopes & revoke.
        let updated = try await reloaded.updateScopes(clientId: manualRec.clientId, scopes: [.propose, .writeNotes])
        #expect(updated?.scopes == [.read, .propose, .writeNotes])
        let revoked = try await reloaded.revokeClient(clientId: manualRec.clientId)
        #expect(revoked == true)
        #expect(await reloaded.authenticate(rawToken: rawToken) == nil)
    }

    @Test("OpenEventLog persists atomically under networkDirectory with 200-item cap and monotonic seq across reloads")
    func eventLogBoundedPersistenceAndReplay() async throws {
        let temp = try TempNetworkSandbox(mode: .mock, prefix: "openmcp-event-log")
        defer { temp.cleanup() }
        let clock = MutableClock(1_700_000_000_000)

        let log = OpenEventLog(sandbox: temp.sandbox, clock: { clock.now() })
        let expectedPath = temp.sandbox.networkDirectory.appendingPathComponent(OpenEventLog.fileName)
        #expect(log.fileURL == expectedPath.standardizedFileURL)

        let allKinds = [
            OpenMcpProtocol.eventShotCompleted,
            OpenMcpProtocol.eventShotUpdated,
            OpenMcpProtocol.eventShotReverted,
            OpenMcpProtocol.eventProposalResolved,
            OpenMcpProtocol.eventDeviceOnline,
            OpenMcpProtocol.eventDeviceOffline,
            OpenMcpProtocol.eventAlarmRaised,
            OpenMcpProtocol.eventAlarmCleared,
        ]
        for i in 0..<215 {
            clock.advance(by: 100)
            let kind = allKinds[i % allKinds.count]
            _ = await log.append(
                type: kind,
                shotId: i % 2 == 0 ? "shot-\(i)" : nil,
                proposalId: i % 4 == 3 ? "prop-\(i)" : nil,
                summary: .object(["index": .int(Int64(i))])
            )
        }

        #expect(await log.latestSeq() == 215)
        let allRetained = await log.latest(limit: 250)
        #expect(allRetained.count == 200)
        #expect(allRetained.first?.seq == 16)
        #expect(allRetained.last?.seq == 215)

        let replay = await log.since(afterSeq: 210, limit: 50)
        #expect(replay.map(\.seq) == [211, 212, 213, 214, 215])

        // Reload from disk preserves seq monotonicity and bounded history.
        let reloaded = OpenEventLog(sandbox: temp.sandbox, clock: { clock.now() })
        #expect(await reloaded.latestSeq() == 215)
        let next = await reloaded.append(type: OpenMcpProtocol.eventShotCompleted, shotId: "shot-216")
        #expect(next.seq == 216)
        #expect(FileManager.default.fileExists(atPath: expectedPath.path))
    }

    @Test("OpenMcpProposalInbox enforces 20-item resolved-first eviction, persistence, and stale invalidation")
    func proposalInboxEvictionAndStaleExpiration() async throws {
        let temp = try TempNetworkSandbox(mode: .mock, prefix: "openmcp-proposals")
        defer { temp.cleanup() }
        let clock = MutableClock(1_700_000_000_000)

        let inbox = OpenMcpProposalInbox(sandbox: temp.sandbox, clock: { clock.now() })
        let curveStore = try CustomCurveStore(sandbox: temp.sandbox)
        let seqStore = try CurveSequenceStore(sandbox: temp.sandbox)
        let beanInv = try BeanInventoryStore(sandbox: temp.sandbox, clock: { clock.now() })
        let beanMeta = try BeanMetadataStore(sandbox: temp.sandbox, clock: { clock.now() })
        let journal = try BrewJournalStore(sandbox: temp.sandbox, clock: { clock.now() })

        // Enqueue 22 items, resolving #0 and #1 first so eviction drops resolved before pending.
        var createdIds: [String] = []
        let baseCurve = makeValidCustomCurve(name: "Inbox Curve")
        let card = try OpenMcpCurveProposalCard.encode(
            DomainCustomCurveProposal(operation: .create, before: nil, after: baseCurve, expectedRevision: 0)
        )
        for i in 0..<22 {
            clock.advance(by: 1_000)
            let entry = await inbox.enqueue(
                domain: .curve,
                operation: "create",
                title: "Curve \(i)",
                summary: "93C",
                clientId: "c1",
                clientName: "Agent",
                cardJSON: card
            )
            createdIds.append(entry.proposalId)
            if i == 0 {
                _ = await inbox.markResolved(proposalId: entry.proposalId, status: .accepted)
            } else if i == 1 {
                _ = await inbox.markResolved(proposalId: entry.proposalId, status: .dismissed)
            }
        }

        let all = await inbox.allEntries()
        #expect(all.count == 20)
        #expect(await inbox.find(proposalId: createdIds[0]) == nil)
        #expect(await inbox.find(proposalId: createdIds[1]) == nil)
        #expect(await inbox.pendingEntries().count == 20)

        // Mutate curveStore so revision advances -> pending curve proposals become stale and expire!
        try await curveStore.save(makeValidCustomCurve(name: "External Save"))
        let expired = await inbox.expireStaleProposals(
            customCurveStore: curveStore,
            curveSequenceStore: seqStore,
            beanInventoryStore: beanInv,
            beanMetadataStore: beanMeta,
            brewJournalStore: journal
        )
        #expect(expired.count == 20)
        #expect(await inbox.pendingEntries().isEmpty)

        // Verify disk persistence after reload.
        let reloaded = OpenMcpProposalInbox(sandbox: temp.sandbox, clock: { clock.now() })
        #expect(await reloaded.allEntries().count == 20)
        #expect(await reloaded.pendingEntries().isEmpty)
    }

    @Test("OpenMcpAuditLog persists 200-entry cap under networkDirectory and strips any accidental plaintext token")
    func auditLogCapAndZeroTokenLeakage() async throws {
        let temp = try TempNetworkSandbox(mode: .mock, prefix: "openmcp-audit")
        defer { temp.cleanup() }
        let clock = MutableClock(1_700_000_000_000)

        let audit = OpenMcpAuditLog(sandbox: temp.sandbox, clock: { clock.now() })
        let secretToken = OpenMcpProtocol.generateBearerToken()

        for i in 0..<210 {
            clock.advance(by: 10)
            _ = await audit.record(
                clientId: "client-1",
                clientName: "Agent",
                scope: .writeNotes,
                toolName: "update_brew_review",
                targetId: "shot-\(i)",
                summary: i == 209 ? "leaked token \(secretToken) here" : "note \(i)",
                outcome: "saved"
            )
        }

        let recent = await audit.recent(limit: 250)
        #expect(recent.count == 200)
        #expect(recent.first?.targetId == "shot-209")
        #expect(!(recent.first?.summary.contains(secretToken) ?? true))

        let auditFileURL = try #require(audit.fileURL)
        let rawDisk = try String(contentsOf: auditFileURL, encoding: .utf8)
        #expect(!rawDisk.contains(secretToken))
    }

    // MARK: - 8-Slot SSE Hub Tests

    @Test("OpenMcpSseHub enforces 8-slot cap, telemetry drop-oldest, business event overflow close, EOF cleanup, keepalive, and shutdown comment")
    func sseHubCapBackpressureEofKeepaliveShutdown() async throws {
        let hub = OpenMcpSseHub(maxConnections: 8, queueCapacity: 4, keepaliveIntervalMs: 80)
        await hub.start()

        // 1. Attach 8 connections -> 9th rejected.
        var transports: [MockSseTransport] = []
        var ids: [String] = []
        for i in 0..<8 {
            let t = MockSseTransport()
            let cid = await hub.attach(
                clientId: "c-\(i)",
                sessionId: "s-\(i)",
                transport: t,
                subscribeEvents: true,
                subscribeTelemetry: i < 2
            )
            #expect(cid != nil)
            transports.append(t)
            ids.append(cid!)
        }
        #expect(await hub.activeCount == 8)
        #expect(await hub.telemetrySubscriberCount == 2)

        let ninth = MockSseTransport()
        let rejected = await hub.attach(clientId: "c-9", sessionId: "s-9", transport: ninth)
        #expect(rejected == nil)

        // 2. Passive EOF frees slot immediately.
        transports[7].simulatePeerEOF()
        try await Task.sleep(for: .milliseconds(40))
        #expect(await hub.activeCount == 7)

        // 3. Keepalive arrives automatically.
        try await Task.sleep(for: .milliseconds(130))
        #expect(transports[0].sentFrames.contains(where: { $0.contains(": keepalive") }))

        // 4. Slow connection backpressure: telemetry drops oldest (stays open), business event overflow disconnects.
        let slowTelemetry = MockSseTransport(blockSends: true)
        let slowId = await hub.attach(
            clientId: "slow-tel",
            sessionId: "s-slow-tel",
            transport: slowTelemetry,
            subscribeEvents: true,
            subscribeTelemetry: true
        )
        #expect(slowId != nil)
        #expect(await hub.activeCount == 8)

        // Pump 10 telemetry frames while blocked (capacity = 4) -> connection MUST stay alive and keep freshest frame.
        for i in 0..<10 {
            await hub.broadcastTelemetry(payloadJSON: #"{"seq":\#(i)}"#)
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(!slowTelemetry.isClosed)
        #expect(await hub.activeCount == 8)

        // Now pump 6 business events with brief pacing so fast clients drain while the blocked slow client overflows (capacity = 4)!
        for i in 1...6 {
            let ev = OpenMcpEvent(seq: Int64(i), type: OpenMcpProtocol.eventShotCompleted, occurredAtMs: 1_000, shotId: "s\(i)")
            await hub.broadcastBusinessEvent(ev)
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(slowTelemetry.isClosed)
        #expect(await hub.activeCount == 7)

        // 5. closeSession & closeClient remove targeted connections.
        await hub.closeSession(sessionId: "s-6")
        await hub.closeClient(clientId: "c-5")
        #expect(await hub.activeCount == 5)

        // 6. broadcastShutdownComment delivers comment before closing remaining clients.
        await hub.broadcastShutdownComment(": server-suspending-background\n\n")
        #expect(await hub.activeCount == 0)
        #expect(transports[0].sentFrames.contains(where: { $0.contains(": server-suspending-background") }))
        #expect(transports[0].isClosed)

        await hub.stop()
    }

    // MARK: - Device State Normalizer Tests

    @Test("Normalizer suppresses transient states, debounces unexpected disconnects for 10s, and handles instant manual disconnect")
    func normalizerTransientDebounceAndManualDisconnect() {
        var normalizer = OpenMcpDeviceStateNormalizer(offlineDebounceMs: 10_000, staleTelemetryMs: 15_000)

        // Start disconnected -> connecting/discovering/synchronizing never leak.
        let r0 = normalizer.observe(
            OpenMcpDeviceStateNormalizer.RawInput(coffeeState: .connecting),
            nowMonotonicMs: 1_000,
            nowEpochMs: 100_000
        )
        #expect(r0.view.coffee.status == .disconnected)
        #expect(r0.events.isEmpty)

        // Come online READY with fresh awake 0x40 frame -> single device.online.
        let awakeIdle = makeIdleFrame(sleepStateRaw: 0, alarmBits: 0)
        let r1 = normalizer.observe(
            OpenMcpDeviceStateNormalizer.RawInput(
                coffeeState: .ready,
                coffeeFrame: .idle(awakeIdle),
                coffeeAtMs: 2_000,
                alarmBits: 0,
                alarmAtMs: 2_000
            ),
            nowMonotonicMs: 2_000,
            nowEpochMs: 102_000
        )
        #expect(r1.view.coffee.status == .ready)
        #expect(r1.view.coffee.sleepState == "awake")
        #expect(r1.view.coffee.asleep == false)
        #expect(r1.events.map(\.type) == [OpenMcpProtocol.eventDeviceOnline])

        // Unexpected disconnect -> 5s recovery stays silent (no offline/online churn).
        let r2 = normalizer.observe(
            OpenMcpDeviceStateNormalizer.RawInput(coffeeState: .failed, coffeeFrame: .idle(awakeIdle), coffeeAtMs: 2_000),
            nowMonotonicMs: 3_000,
            nowEpochMs: 103_000
        )
        #expect(r2.view.coffee.status == .ready)
        #expect(r2.view.coffee.telemetryFresh == false)
        #expect(r2.events.isEmpty)
        #expect(r2.nextDeadlineMonotonicMs == 13_000)

        let r3 = normalizer.observe(
            OpenMcpDeviceStateNormalizer.RawInput(
                coffeeState: .ready,
                coffeeFrame: .idle(awakeIdle),
                coffeeAtMs: 8_000,
                alarmBits: 0,
                alarmAtMs: 8_000
            ),
            nowMonotonicMs: 8_000,
            nowEpochMs: 108_000
        )
        #expect(r3.view.coffee.status == .ready)
        #expect(r3.events.isEmpty)

        // Unexpected disconnect lasting > 10s -> emits exactly one device.offline(connection_lost).
        _ = normalizer.observe(
            OpenMcpDeviceStateNormalizer.RawInput(coffeeState: .disconnected, coffeeFrame: .idle(awakeIdle), coffeeAtMs: 8_000),
            nowMonotonicMs: 10_000,
            nowEpochMs: 110_000
        )
        let r4 = normalizer.tick(nowMonotonicMs: 20_000, nowEpochMs: 120_000)
        #expect(r4?.view.coffee.status == .offline)
        #expect(r4?.view.coffee.connectionState == "OFFLINE")
        #expect(r4?.events.count == 1)
        #expect(r4?.events.first?.type == OpenMcpProtocol.eventDeviceOffline)
        #expect(r4?.events.first?.summary["reason"] == .string("connection_lost"))

        // Retry storm (synchronizing -> failed -> disconnected) produces zero duplicate offline events.
        let r5 = normalizer.observe(
            OpenMcpDeviceStateNormalizer.RawInput(coffeeState: .synchronizing),
            nowMonotonicMs: 21_000,
            nowEpochMs: 121_000
        )
        #expect(r5.view.coffee.status == .offline)
        #expect(r5.events.isEmpty)

        // Reconnect, then manual disconnect -> instant disconnected without 10s wait.
        _ = normalizer.observe(
            OpenMcpDeviceStateNormalizer.RawInput(
                coffeeState: .ready,
                coffeeFrame: .idle(awakeIdle),
                coffeeAtMs: 30_000,
                alarmBits: 0,
                alarmAtMs: 30_000
            ),
            nowMonotonicMs: 30_000,
            nowEpochMs: 130_000
        )
        let r6 = normalizer.observe(
            OpenMcpDeviceStateNormalizer.RawInput(
                coffeeState: .disconnected,
                coffeeManualDisconnect: true
            ),
            nowMonotonicMs: 30_500,
            nowEpochMs: 130_500
        )
        #expect(r6.view.coffee.status == .disconnected)
        #expect(r6.view.coffee.connectionState == "DISCONNECTED")
        #expect(r6.events.count == 1)
        #expect(r6.events.first?.type == OpenMcpProtocol.eventDeviceOffline)
        #expect(r6.events.first?.summary["reason"] == .string("disconnected"))
    }

    @Test("Normalizer disambiguates 15s asleep silence (ASLEEP, zero offline) vs awake silence (OFFLINE + telemetry_stale)")
    func normalizerSilenceDisambiguation() {
        var asleepNorm = OpenMcpDeviceStateNormalizer(offlineDebounceMs: 10_000, staleTelemetryMs: 15_000)
        let asleepIdle = makeIdleFrame(sleepStateRaw: 1, alarmBits: 0)
        let r1 = asleepNorm.observe(
            OpenMcpDeviceStateNormalizer.RawInput(
                coffeeState: .ready,
                coffeeFrame: .idle(asleepIdle),
                coffeeAtMs: 1_000,
                alarmBits: 0,
                alarmAtMs: 1_000
            ),
            nowMonotonicMs: 1_000,
            nowEpochMs: 100_000
        )
        #expect(r1.view.coffee.status == .asleep)
        #expect(r1.view.coffee.connectionState == "READY")
        #expect(r1.view.coffee.telemetryFresh == true)
        #expect(r1.nextDeadlineMonotonicMs == 16_001)

        // After 16s silence while asleep: converges to ASLEEP without emitting device.offline.
        let r2 = asleepNorm.tick(nowMonotonicMs: 17_000, nowEpochMs: 116_000)
        #expect(r2?.view.coffee.status == .asleep)
        #expect(r2?.view.coffee.connectionState == "ASLEEP")
        #expect(r2?.view.coffee.sleepState == "asleep")
        #expect(r2?.view.coffee.asleep == true)
        #expect(r2?.view.coffee.telemetryFresh == false)
        #expect(r2?.events.isEmpty == true)

        // Awake machine silent for 16s: converges to OFFLINE + device.offline(reason="telemetry_stale").
        var awakeNorm = OpenMcpDeviceStateNormalizer(offlineDebounceMs: 10_000, staleTelemetryMs: 15_000)
        let awakeIdle = makeIdleFrame(sleepStateRaw: 0, alarmBits: 0)
        _ = awakeNorm.observe(
            OpenMcpDeviceStateNormalizer.RawInput(
                coffeeState: .ready,
                coffeeFrame: .idle(awakeIdle),
                coffeeAtMs: 1_000,
                alarmBits: 0,
                alarmAtMs: 1_000,
                scaleState: .ready,
                scaleObservation: makeScaleObservation(receivedAtMs: 1_000)
            ),
            nowMonotonicMs: 1_000,
            nowEpochMs: 200_000
        )
        let r3 = awakeNorm.tick(nowMonotonicMs: 17_000, nowEpochMs: 216_000)
        #expect(r3?.view.coffee.status == .offline)
        #expect(r3?.view.coffee.connectionState == "OFFLINE")
        #expect(r3?.view.scale.status == .offline)
        let offlineReasons = r3?.events.filter { $0.type == OpenMcpProtocol.eventDeviceOffline }
        #expect(offlineReasons?.count == 2)
        #expect(offlineReasons?.allSatisfy { $0.summary["reason"] == .string("telemetry_stale") } == true)
    }

    @Test("Normalizer never emits spurious alarm.cleared during 0x80 extraction frames")
    func normalizerZeroFalseAlarmClearOnExtractionFrames() {
        var normalizer = OpenMcpDeviceStateNormalizer()
        // 1. Fresh 0x40 raises C11 (bit 10 = 0x0400) + C16 (bit 14 = 0x4000).
        let alarmBits: UInt16 = 0x4400
        let idleAlarm = makeIdleFrame(sleepStateRaw: 0, alarmBits: alarmBits)
        let r1 = normalizer.observe(
            OpenMcpDeviceStateNormalizer.RawInput(
                coffeeState: .ready,
                coffeeFrame: .idle(idleAlarm),
                coffeeAtMs: 1_000,
                alarmBits: alarmBits,
                alarmAtMs: 1_000
            ),
            nowMonotonicMs: 1_000,
            nowEpochMs: 100_000
        )
        let raised = r1.events.filter { $0.type == OpenMcpProtocol.eventAlarmRaised }
        #expect(raised.count == 2)
        #expect(r1.view.coffee.alarms.alarmBlocking == true)
        #expect(r1.view.coffee.alarms.activeBlockingAlarms == ["C11"])

        // 2. Machine enters 0x80 extraction frames (even if alarmBits passed as 0 or stale > 1.5s) -> NEVER emit alarm.cleared!
        let extFrame = makeExtractionFrame()
        let r2 = normalizer.observe(
            OpenMcpDeviceStateNormalizer.RawInput(
                coffeeState: .ready,
                coffeeFrame: .extraction(extFrame),
                coffeeAtMs: 1_500,
                alarmBits: 0, // even if caller omits/zeros alarm bits during 0x80
                alarmAtMs: 1_000
            ),
            nowMonotonicMs: 1_500,
            nowEpochMs: 100_500
        )
        #expect(r2.events.filter { $0.type == OpenMcpProtocol.eventAlarmCleared }.isEmpty)

        let r3 = normalizer.observe(
            OpenMcpDeviceStateNormalizer.RawInput(
                coffeeState: .ready,
                coffeeFrame: .extraction(extFrame),
                coffeeAtMs: 4_000,
                alarmBits: alarmBits,
                alarmAtMs: 1_000
            ),
            nowMonotonicMs: 4_000,
            nowEpochMs: 103_000
        )
        #expect(r3.view.coffee.alarms.alarmFresh == false)
        #expect(r3.view.coffee.alarms.alarmBlocking == false)
        #expect(r3.view.coffee.alarms.activeBlockingAlarms.isEmpty)
        #expect(r3.events.filter { $0.type == OpenMcpProtocol.eventAlarmCleared }.isEmpty)

        // 3. Back to fresh 0x40 with only C16 remaining (C11 cleared) -> emits alarm.cleared for C11 ONLY!
        let idleC16Only = makeIdleFrame(sleepStateRaw: 0, alarmBits: 0x4000)
        let r4 = normalizer.observe(
            OpenMcpDeviceStateNormalizer.RawInput(
                coffeeState: .ready,
                coffeeFrame: .idle(idleC16Only),
                coffeeAtMs: 6_000,
                alarmBits: 0x4000,
                alarmAtMs: 6_000
            ),
            nowMonotonicMs: 6_000,
            nowEpochMs: 105_000
        )
        let cleared = r4.events.filter { $0.type == OpenMcpProtocol.eventAlarmCleared }
        #expect(cleared.count == 1)
        #expect(cleared.first?.summary["code"] == .string("C11"))
        #expect(r4.view.coffee.alarms.alarmFresh == true)
        #expect(r4.view.coffee.alarms.alarmBlocking == false)
        #expect(r4.view.coffee.alarms.activeBlockingAlarms.isEmpty)
    }
}
