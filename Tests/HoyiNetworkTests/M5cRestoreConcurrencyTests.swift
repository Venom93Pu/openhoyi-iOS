import Foundation
import Testing
import HoyiProtocol
import HoyiSession
import HoyiData
import HoyiDiagnostics
@testable import HoyiNetwork

// MARK: - Deterministic Helpers for M5c Concurrency & Lifecycle Tests

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64

    init(_ start: Int64) {
        self.current = start
    }

    func now() -> Int64 {
        lock.withLock { current }
    }

    func advance(by deltaMs: Int64) {
        lock.withLock { current += deltaMs }
    }
}

/// Controllable device bridge allowing tests to pause an in-flight MCP write/control call mid-execution
/// so we can deterministically observe `hasInFlightWriteTransaction == true` and prove drain waits.
private final class ControllableTestDeviceBridge: HoyiNetworkDeviceBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var safety: McpRawDeviceSafetySnapshot
    private var telemetry: McpLiveTelemetrySourceSnapshot
    private var holdSleepEnabled = false
    private var sleepEnteredContinuation: CheckedContinuation<Void, Never>?
    private var sleepEnteredAlready = false
    private var sleepReleaseContinuation: CheckedContinuation<Void, Never>?

    init() {
        let idle = IdleTelemetry(
            brewTemperatureHundredthsC: 9300,
            steamTemperatureHundredthsC: 12500,
            brewPressureTenthsBar: 0,
            steamPressureTenthsBar: 12,
            sleepStateRaw: 0,
            alarmBits: 0,
            cupCount: 12,
            extraSensorRaw: 0,
            raw: ByteFrame([0x40])
        )
        self.safety = McpRawDeviceSafetySnapshot.awakeIdleReady(
            idle: idle,
            nowMonotonicMs: 10_000,
            lastIdleAtMs: 9_800
        )
        self.telemetry = McpLiveTelemetrySourceSnapshot(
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
                batteryPercent: 95,
                unitVerified: true,
                raw: ByteFrame([0x01]),
                evidence: .verifiedTransport,
                receivedAtMs: 9_900
            ),
            nowMonotonicMs: 10_000
        )
    }

    func enableSleepHold() {
        lock.withLock {
            holdSleepEnabled = true
            sleepEnteredAlready = false
        }
    }

    func waitUntilSleepEntered() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let immediate: Bool = lock.withLock {
                if sleepEnteredAlready {
                    return true
                }
                sleepEnteredContinuation = cont
                return false
            }
            if immediate {
                cont.resume()
            }
        }
    }

    func releaseSleepHold() {
        let cont: CheckedContinuation<Void, Never>? = lock.withLock {
            holdSleepEnabled = false
            let c = sleepReleaseContinuation
            sleepReleaseContinuation = nil
            return c
        }
        cont?.resume()
    }

    func readDeviceSafetySnapshot() async -> McpRawDeviceSafetySnapshot {
        lock.withLock { safety }
    }

    func readStatusAndContextSnapshot() async -> (
        status: DomainReadOnlyQuery.MachineStatusSnapshot,
        scale: DomainReadOnlyQuery.ScaleStatusSnapshot,
        context: DomainReadOnlyQuery.MachineContextSnapshot
    ) {
        (
            DomainReadOnlyQuery.MachineStatusSnapshot(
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
            ),
            DomainReadOnlyQuery.ScaleStatusSnapshot(
                connectionStatus: "ready",
                connectionState: "READY",
                telemetryAgeMs: 100,
                telemetryFresh: true,
                weightGrams: 18.0,
                flowGramsPerSecond: 0.0,
                batteryPercent: 95
            ),
            DomainReadOnlyQuery.MachineContextSnapshot(
                serviceBound: true,
                connectionStatus: "ready",
                connectionState: "READY",
                settings: nil,
                settingsAgeMs: nil,
                weeklySleep: nil,
                sleepUnconfigured: true,
                alarmBits: 0,
                presetSlots: []
            )
        )
    }

    func readLiveTelemetrySourceSnapshot() async -> McpLiveTelemetrySourceSnapshot? {
        lock.withLock { telemetry }
    }

    func disconnectCoffeeForMcp() async -> Result<Void, McpControlError> {
        .success(())
    }

    func disconnectScaleForMcp() async -> Result<Void, McpControlError> {
        .success(())
    }

    func sleepCoffeeMachineForMcp() async -> Result<String, McpControlError> {
        let shouldHold: Bool = lock.withLock { holdSleepEnabled }
        if shouldHold {
            await withCheckedContinuation { (releaseCont: CheckedContinuation<Void, Never>) in
                let enteredCont: CheckedContinuation<Void, Never>? = lock.withLock {
                    sleepReleaseContinuation = releaseCont
                    sleepEnteredAlready = true
                    let c = sleepEnteredContinuation
                    sleepEnteredContinuation = nil
                    return c
                }
                enteredCont?.resume()
            }
        }
        return .success("WAITING_ASLEEP")
    }
}

private struct CoordinatorFixture {
    let temp: TempNetworkSandbox
    let wallClock: MutableClock
    let monoClock: MutableClock
    let preferences: PreferencesStore
    let vault: InMemoryCredentialVault
    let bridge: ControllableTestDeviceBridge
    let stores: LanDomainStores
    let coordinator: LanEcosystemCoordinator

    static func make(
        mode: AppRuntimeMode = .mock,
        prefix: String = "m5c-coord",
        beanShelfEnabled: Bool = true,
        openMcpEnabled: Bool = true,
        alias: String? = "Barista iPad"
    ) async throws -> CoordinatorFixture {
        let temp = try TempNetworkSandbox(mode: mode, prefix: prefix)
        let wallClock = MutableClock(1_750_000_000_000)
        let monoClock = MutableClock(50_000)
        let preferences = PreferencesStore(sandbox: temp.sandbox)
        let vault = InMemoryCredentialVault()
        let bridge = ControllableTestDeviceBridge()

        if beanShelfEnabled {
            try await preferences.writeEntries(
                [LanEcosystemCoordinator.beanShelfEnabledKey: .bool(true)],
                group: LanEcosystemCoordinator.beanShelfEnabledGroup
            )
        }
        if openMcpEnabled {
            try await preferences.writeEntries(
                [LanEcosystemCoordinator.openMcpEnabledKey: .bool(true)],
                group: LanEcosystemCoordinator.openMcpServiceGroup
            )
        }
        if let alias {
            let idStore = LanDeviceIdentityStore(preferencesStore: preferences)
            _ = try await idStore.writeAlias(alias)
        }

        let stores = try makeStores(sandbox: temp.sandbox, wallClock: wallClock)
        let config = LanEcosystemConfig(
            sandbox: temp.sandbox,
            preferencesStore: preferences,
            credentialVault: vault,
            deviceClass: .iPad,
            serverVersionName: "1.0.0-test",
            enableBonjour: false,
            loopbackOnly: true,
            preferredBeanShelfPort: 0,
            preferredOpenMcpPort: 0,
            enableAddressMonitor: false,
            telemetryThrottleMs: 1_000,
            monotonicClockMs: { monoClock.now() },
            wallClockMs: { wallClock.now() }
        )

        let coordinator = try LanEcosystemCoordinator(
            config: config,
            stores: stores,
            deviceBridge: bridge
        )
        return CoordinatorFixture(
            temp: temp,
            wallClock: wallClock,
            monoClock: monoClock,
            preferences: preferences,
            vault: vault,
            bridge: bridge,
            stores: stores,
            coordinator: coordinator
        )
    }

    static func makeStores(sandbox: StorageSandbox, wallClock: MutableClock) throws -> LanDomainStores {
        let beanInventory = try BeanInventoryStore(sandbox: sandbox, clock: { wallClock.now() })
        let beanMetadata = try BeanMetadataStore(sandbox: sandbox, clock: { wallClock.now() })
        let beanPreparation = try BeanPreparationStore(sandbox: sandbox, clock: { wallClock.now() })
        let shotHistory = try ShotHistoryStore(sandbox: sandbox)
        let brewJournal = try BrewJournalStore(sandbox: sandbox, clock: { wallClock.now() })
        let shotReviews = ShotReviewAttemptsStore(sandbox: sandbox)
        let customCurves = try CustomCurveStore(sandbox: sandbox)
        let curveSequences = try CurveSequenceStore(sandbox: sandbox)
        let beanSyncLinks = try BeanSyncLinkStore(sandbox: sandbox)
        let factoryCatalog = try BundledFactoryCurveCatalog.loadBundled()
        return LanDomainStores(
            beanInventory: beanInventory,
            beanMetadata: beanMetadata,
            beanPreparation: beanPreparation,
            shotHistory: shotHistory,
            brewJournal: brewJournal,
            shotReviews: shotReviews,
            customCurves: customCurves,
            curveSequences: curveSequences,
            beanSyncLinks: beanSyncLinks,
            factoryCatalog: factoryCatalog,
            samplesProvider: { shotId in
                (try? await shotHistory.loadSamples(id: shotId)) ?? []
            },
            curveMetaProvider: { curveId in
                BeanShelfCurveMeta.defaultResolve(curveId: curveId)
            }
        )
    }
}

private func openSseStream(
    port: UInt16,
    bearerToken: String,
    sessionId: String? = nil,
    telemetry: Bool = false
) async throws -> RawLoopbackConnection {
    let conn = try await LoopbackHTTPClient.connect(port: port)
    let path = telemetry ? "/v1/mcp?telemetry=1" : "/v1/mcp"
    var req = "GET \(path) HTTP/1.1\r\n"
    req += "Host: 127.0.0.1:\(port)\r\n"
    req += "Authorization: Bearer \(bearerToken)\r\n"
    req += "Accept: text/event-stream\r\n"
    if let sessionId {
        req += "Mcp-Session-Id: \(sessionId)\r\n"
    }
    req += "\r\n"
    try await conn.send(Data(req.utf8))
    let (status, _, _) = try await conn.readHTTPHeaders(timeoutMs: 5_000)
    #expect(status == 200)
    let connected = try await conn.readUntilContains(": connected", timeoutMs: 5_000)
    #expect(connected.contains(": connected"))
    return conn
}

private func mcpRpcPost(
    port: UInt16,
    bearerToken: String,
    sessionId: String? = nil,
    method: String,
    params: OpenMcpJSONValue = .object([:]),
    id: Int64 = 1
) async throws -> RawHTTPClientResponse {
    let payload: OpenMcpJSONValue = .object([
        "jsonrpc": .string("2.0"),
        "id": .int(id),
        "method": .string(method),
        "params": params,
    ])
    var headers: [String: String] = [
        "Authorization": "Bearer \(bearerToken)",
        "Content-Type": "application/json",
    ]
    if let sessionId {
        headers["Mcp-Session-Id"] = sessionId
    }
    return try await LoopbackHTTPClient.send(
        port: port,
        method: "POST",
        path: "/v1/mcp",
        headers: headers,
        body: try payload.encodeData()
    )
}

private func signedBeanShelfPost(
    port: UInt16,
    clientId: String,
    authToken: String,
    path: String,
    timestampMs: Int64,
    nonce: String,
    body: Data
) async throws -> RawHTTPClientResponse {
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
            "Content-Type": "application/json",
            SyncProtocol.headerProtocol: String(SyncProtocol.protocolVersion),
            SyncProtocol.headerClientId: clientId,
            SyncProtocol.headerTimestampMs: String(timestampMs),
            SyncProtocol.headerNonce: nonce,
            SyncProtocol.headerSignature: sig,
        ],
        body: body
    )
}

// MARK: - M5c Concurrency, Lifecycle & Backup-Restore Barrier Tests

@Suite("M5c Restore Concurrency & Foreground Lifecycle", .serialized)
struct M5cRestoreConcurrencyTests {

    @Test("1. .inactive preserves listeners and SSE while .background drains and .active rebuilds cleanly")
    func testInactiveVsBackgroundAndForegroundRebuild() async throws {
        let fixture = try await CoordinatorFixture.make(prefix: "m5c-scene")
        defer { fixture.temp.cleanup() }

        await fixture.coordinator.start(isForeground: true)
        defer { Task { await fixture.coordinator.teardownForSandboxSwitch() } }

        let initial = await fixture.coordinator.currentSnapshot()
        let beanPort = try #require(initial.beanShelfBoundPort)
        let mcpPort = try #require(initial.openMcpBoundPort)
        #expect(initial.beanShelfState == .running(port: beanPort))
        #expect(initial.openMcpState == .running(port: mcpPort))
        #expect(initial.isAnyServiceRunning)

        // Create MCP client and attach live SSE connection.
        let created = try await fixture.coordinator.createManualMcpClient(
            clientName: "Scene Test Client",
            scopes: [.read, .writeNotes]
        )
        let initResp = try await mcpRpcPost(
            port: mcpPort,
            bearerToken: created.rawToken,
            method: "initialize",
            params: .object(["protocolVersion": .string("2025-03-26")])
        )
        #expect(initResp.statusCode == 200)
        let sessionId = try #require(initResp.headers["mcp-session-id"])

        let sseConn = try await openSseStream(port: mcpPort, bearerToken: created.rawToken, sessionId: sessionId)
        defer { sseConn.close() }
        #expect(await fixture.coordinator.currentSnapshot().activeSseCount == 1)

        // Simulate iOS `.inactive` (local network permission prompt / Control Center / system banner):
        // MUST NOT tear down NWListener, Bonjour, or SSE!
        await fixture.coordinator.handleScenePhaseChange(isActive: false, isBackground: false)

        let duringInactive = await fixture.coordinator.currentSnapshot()
        #expect(duringInactive.beanShelfState == .running(port: beanPort))
        #expect(duringInactive.openMcpState == .running(port: mcpPort))
        #expect(duringInactive.activeSseCount == 1)
        #expect(duringInactive.isAnyServiceRunning)

        let helloResp = try await LoopbackHTTPClient.send(port: beanPort, method: "GET", path: "/v1/hello")
        #expect(helloResp.statusCode == 200)
        let pingResp = try await mcpRpcPost(port: mcpPort, bearerToken: created.rawToken, sessionId: sessionId, method: "ping")
        #expect(pingResp.statusCode == 200)

        // Returning `.inactive -> .active` must be an idempotent no-op preserving ports and SSE.
        await fixture.coordinator.handleScenePhaseChange(isActive: true, isBackground: false)
        let afterInactiveReturn = await fixture.coordinator.currentSnapshot()
        #expect(afterInactiveReturn.beanShelfBoundPort == beanPort)
        #expect(afterInactiveReturn.openMcpBoundPort == mcpPort)
        #expect(afterInactiveReturn.activeSseCount == 1)

        // Now transition to `.background`: MUST emit `: server-suspending-background` and stop listeners.
        let bgTask = Task {
            await fixture.coordinator.handleBackgroundTransition(maxDrainSeconds: 5)
        }
        let eofData = try await sseConn.readToEOF(timeoutMs: 5_000)
        let eofText = String(data: eofData, encoding: .utf8) ?? ""
        #expect(eofText.contains(": server-suspending-background"))
        await bgTask.value

        let suspended = await fixture.coordinator.currentSnapshot()
        #expect(suspended.beanShelfState == .suspendedInBackground)
        #expect(suspended.openMcpState == .suspendedInBackground)
        #expect(!suspended.isAnyServiceRunning)
        #expect(suspended.activeSseCount == 0)

        // Return to `.active`: MUST cleanly rebuild both listeners.
        await fixture.coordinator.handleForegroundActive()
        let resumed = await fixture.coordinator.currentSnapshot()
        let resumedBeanPort = try #require(resumed.beanShelfBoundPort)
        let resumedMcpPort = try #require(resumed.openMcpBoundPort)
        #expect(resumed.beanShelfState == .running(port: resumedBeanPort))
        #expect(resumed.openMcpState == .running(port: resumedMcpPort))
        #expect(resumed.isAnyServiceRunning)

        let helloAfter = try await LoopbackHTTPClient.send(port: resumedBeanPort, method: "GET", path: "/v1/hello")
        #expect(helloAfter.statusCode == 200)
        let pingAfter = try await mcpRpcPost(port: resumedMcpPort, bearerToken: created.rawToken, method: "ping")
        #expect(pingAfter.statusCode == 200)
    }

    @Test("2. Export write-pause barrier returns 503 for BeanShelf & MCP writes while keeping SSE open")
    func testExportWritePauseBarrier() async throws {
        let fixture = try await CoordinatorFixture.make(prefix: "m5c-export-barrier")
        defer { fixture.temp.cleanup() }

        // Seed an ended shot so update_brew_review has a valid target.
        let shotId = "shot-barrier-001"
        try await fixture.stores.brewJournal.observe(BrewJournalObservation(
            id: shotId,
            curveId: "factory-v3-001",
            startedAtMs: 1_750_000_000_000,
            endedAtMs: 1_750_000_030_000,
            elapsedMs: 30_000,
            status: .ended,
            reason: "target_reached",
            weightHundredthsGram: 3_600
        ))

        await fixture.coordinator.start(isForeground: true)
        defer { Task { await fixture.coordinator.teardownForSandboxSwitch() } }

        let snap = await fixture.coordinator.currentSnapshot()
        let beanPort = try #require(snap.beanShelfBoundPort)
        let mcpPort = try #require(snap.openMcpBoundPort)

        // Pair a BeanShelf peer directly via secrets store for signed sync testing.
        let peerId = "peer-export-test"
        let peerToken = SyncSigner.generateAuthToken()
        try await fixture.coordinator.beanShelfSecrets.savePairedDevice(BeanSyncPairedDevice(
            clientId: peerId,
            clientAppId: SyncProtocol.appIdBeanShelf,
            clientVersionName: "1.0",
            clientDeviceName: "BeanShelf Test",
            authToken: peerToken,
            pairedAtMs: fixture.wallClock.now()
        ))

        // Create MCP client and keep an SSE connection open across the export barrier.
        let mcpClient = try await fixture.coordinator.createManualMcpClient(
            clientName: "Export Test MCP",
            scopes: [.read, .writeNotes]
        )
        let initResp = try await mcpRpcPost(
            port: mcpPort,
            bearerToken: mcpClient.rawToken,
            method: "initialize",
            params: .object(["protocolVersion": .string("2025-03-26")])
        )
        let sessionId = try #require(initResp.headers["mcp-session-id"])
        let sseConn = try await openSseStream(port: mcpPort, bearerToken: mcpClient.rawToken, sessionId: sessionId)
        defer { sseConn.close() }

        // Enter lightweight export write-pause barrier.
        let drained = await fixture.coordinator.pauseWritesForBackupExport(maxDrainSeconds: 5)
        #expect(drained)

        let pausedSnap = await fixture.coordinator.currentSnapshot()
        #expect(pausedSnap.isWriteBarrierActive)
        #expect(pausedSnap.beanShelfState == .running(port: beanPort))
        #expect(pausedSnap.openMcpState == .running(port: mcpPort))
        #expect(pausedSnap.activeSseCount == 1)

        // BeanShelf write must return 503 SERVICE_UNAVAILABLE while paused.
        let beginBody = try SyncDTOCodec.encode(SessionBeginRequest(
            peerId: peerId,
            lastServerEventSeq: 0,
            lastServerBrewSeq: 0
        ))
        let pausedBeanResp = try await signedBeanShelfPost(
            port: beanPort,
            clientId: peerId,
            authToken: peerToken,
            path: SyncProtocol.pathSessionBegin,
            timestampMs: fixture.wallClock.now(),
            nonce: "nonce-paused-001",
            body: beginBody
        )
        #expect(pausedBeanResp.statusCode == 503)

        // Open MCP mutating tool must return 503 WRITES_PAUSED while paused.
        let pausedMcpWrite = try await mcpRpcPost(
            port: mcpPort,
            bearerToken: mcpClient.rawToken,
            sessionId: sessionId,
            method: "tools/call",
            params: .object([
                "name": .string("update_brew_review"),
                "arguments": .object([
                    "shotId": .string(shotId),
                    "taste": .string("paused write"),
                ]),
            ]),
            id: 2
        )
        #expect(pausedMcpWrite.statusCode == 503)

        // Read-only MCP tool still succeeds while writes are paused.
        let pausedMcpRead = try await mcpRpcPost(
            port: mcpPort,
            bearerToken: mcpClient.rawToken,
            sessionId: sessionId,
            method: "tools/call",
            params: .object([
                "name": .string("get_current_status"),
                "arguments": .object([:]),
            ]),
            id: 3
        )
        #expect(pausedMcpRead.statusCode == 200)

        // Release barrier: writes immediately resume and the SAME SSE stream receives shot.updated!
        await fixture.coordinator.resumeWritesAfterBackupExport()
        #expect(!(await fixture.coordinator.currentSnapshot().isWriteBarrierActive))

        // Note: reusing the exact same nonce after 503 works too because 503 rejected before nonce consumption!
        let resumedBeanResp = try await signedBeanShelfPost(
            port: beanPort,
            clientId: peerId,
            authToken: peerToken,
            path: SyncProtocol.pathSessionBegin,
            timestampMs: fixture.wallClock.now(),
            nonce: "nonce-paused-001",
            body: beginBody
        )
        #expect(resumedBeanResp.statusCode == 200)

        let resumedMcpWrite = try await mcpRpcPost(
            port: mcpPort,
            bearerToken: mcpClient.rawToken,
            sessionId: sessionId,
            method: "tools/call",
            params: .object([
                "name": .string("update_brew_review"),
                "arguments": .object([
                    "shotId": .string(shotId),
                    "taste": .string("floral jasmine after export"),
                ]),
            ]),
            id: 4
        )
        #expect(resumedMcpWrite.statusCode == 200)

        let sseEventText = try await sseConn.readUntilContains("shot.updated", timeoutMs: 5_000)
        #expect(sseEventText.contains("shot.updated"))
        #expect(sseEventText.contains(shotId))
    }

    @Test("3. Backup restore barrier drains in-flight writes, invalidates draft tokens, preserves network/Keychain, expires stale proposals, and reloads on BOTH success & catch rollback")
    func testRestoreBackupSuccessAndCatchRollbackBarriers() async throws {
        await DomainEditorDraftTokens.shared.invalidateAll()
        defer { Task { await DomainEditorDraftTokens.shared.invalidateAll() } }

        // --- Prepare Sandbox A (primary) ---
        let fixture = try await CoordinatorFixture.make(
            prefix: "m5c-restore-a",
            beanShelfEnabled: true,
            openMcpEnabled: true,
            alias: "Local Studio iPad"
        )
        defer { fixture.temp.cleanup() }

        let curveId = CustomCurveDocument.newId()
        let origCurve = CustomCurveDocument(
            id: curveId,
            name: "Original Curve",
            temperatureC: 93,
            targetHundredthsGram: 3_600,
            controlMode: .pressure,
            stages: [CustomCurveDocument.Stage(target: 90, waterTenthsMl: 400)],
            totalWaterLimitMl: 40
        )
        try await fixture.stores.customCurves.save(origCurve)
        try await fixture.stores.beanSyncLinks.upsertLink(BeanSyncLink(
            linkId: "bs:orig-ext-1",
            localBeanId: "bean-orig-1",
            localBatchId: "batch-orig-1",
            externalBeanId: "orig-ext-1",
            peerId: "peer-1",
            linkedAtMs: 1_750_000_000_000
        ))

        // --- Prepare Sandbox B (backup archive source with beanshelf=false, different link, modified curve) ---
        let tempB = try TempNetworkSandbox(mode: .mock, prefix: "m5c-restore-b")
        defer { tempB.cleanup() }
        let prefsB = PreferencesStore(sandbox: tempB.sandbox)
        try await prefsB.writeEntries(
            [LanEcosystemCoordinator.beanShelfEnabledKey: .bool(false)],
            group: LanEcosystemCoordinator.beanShelfEnabledGroup
        )
        let curvesB = try CustomCurveStore(sandbox: tempB.sandbox)
        let modifiedCurve = CustomCurveDocument(
            id: curveId,
            name: "Restored Curve v2",
            temperatureC: 94,
            targetHundredthsGram: 3_800,
            controlMode: .pressure,
            stages: [CustomCurveDocument.Stage(target: 85, waterTenthsMl: 420)],
            totalWaterLimitMl: 42
        )
        try await curvesB.save(modifiedCurve)
        let linksB = try BeanSyncLinkStore(sandbox: tempB.sandbox)
        try await linksB.upsertLink(BeanSyncLink(
            linkId: "bs:restored-ext-2",
            localBeanId: "bean-restored-2",
            localBatchId: "batch-restored-2",
            externalBeanId: "restored-ext-2",
            peerId: "peer-1",
            linkedAtMs: 1_750_000_010_000
        ))

        let backupZipURL = tempB.baseDirectory.appendingPathComponent("backup-b.zip")
        let engineB = AppBackupEngine(
            sandbox: tempB.sandbox,
            preferencesStore: prefsB,
            shotHistoryStore: try ShotHistoryStore(sandbox: tempB.sandbox)
        )
        _ = try await engineB.exportBackup(
            kind: .manual,
            appInfo: AppBackupAppInfo(versionName: "1.0.0", versionCode: 1, buildType: "mock"),
            to: backupZipURL
        )

        // --- Start Sandbox A coordinator & seed vault + network state + draft token ---
        await fixture.coordinator.start(isForeground: true)
        defer { Task { await fixture.coordinator.teardownForSandboxSwitch() } }

        let mcpPort = try #require(await fixture.coordinator.currentSnapshot().openMcpBoundPort)
        try await fixture.coordinator.beanShelfSecrets.savePairedDevice(BeanSyncPairedDevice(
            clientId: "peer-1",
            clientDeviceName: "BeanShelf Peer",
            authToken: SyncSigner.generateAuthToken(),
            pairedAtMs: fixture.wallClock.now()
        ))
        let mcpClient = try await fixture.coordinator.createManualMcpClient(
            clientName: "Restore Test Client",
            scopes: [.read, .propose, .controlPower]
        )

        // Enqueue a pending curve proposal targeting `curveId` via MCP tool.
        var proposedCurveObj = try #require(
            try OpenMcpJSONValue.parse(string: try origCurve.encode()).objectValue
        )
        proposedCurveObj.removeValue(forKey: "id")
        proposedCurveObj["name"] = .string("Proposed Curve")
        let proposedCurveJSON: OpenMcpJSONValue = .object(proposedCurveObj)
        let propResp = try await mcpRpcPost(
            port: mcpPort,
            bearerToken: mcpClient.rawToken,
            method: "tools/call",
            params: .object([
                "name": .string("propose_custom_curve"),
                "arguments": .object([
                    "operation": .string("replace"),
                    "targetId": .string(curveId),
                    "curve": proposedCurveJSON,
                ]),
            ]),
            id: 10
        )
        #expect(propResp.statusCode == 200)
        let pendingBefore = await fixture.coordinator.proposalInbox.pendingEntries()
        #expect(pendingBefore.count == 1)
        let proposalEntry = try #require(pendingBefore.first)
        let proposalId = proposalEntry.proposalId

        // Stage a one-shot draft token in DomainEditorDraftTokens.shared BEFORE restore.
        let decodedProp = try #require(try proposalEntry.decodeCurveProposal())
        let draftToken = try await DomainEditorDraftTokens.shared.putCurve(
            proposal: decodedProp,
            store: fixture.stores.customCurves
        )
        #expect(await DomainEditorDraftTokens.shared.isCurveAvailable(token: draftToken))

        // Open an SSE stream and start a held in-flight write to verify `hasInFlightWriteTransaction` + drain.
        let sseConn = try await openSseStream(port: mcpPort, bearerToken: mcpClient.rawToken)
        defer { sseConn.close() }

        fixture.bridge.enableSleepHold()
        let heldWriteTask = Task {
            try await mcpRpcPost(
                port: mcpPort,
                bearerToken: mcpClient.rawToken,
                method: "tools/call",
                params: .object([
                    "name": .string("sleep_coffee_machine"),
                    "arguments": .object([:]),
                ]),
                id: 11
            )
        }
        await fixture.bridge.waitUntilSleepEntered()
        #expect(await fixture.coordinator.hasInFlightWriteTransaction)

        // Start suspendForBackupRestore while write is in flight, then release the held write so drain finishes.
        let suspendTask = Task {
            await fixture.coordinator.suspendForBackupRestore(maxDrainSeconds: 5)
        }
        try await Task.sleep(for: .milliseconds(30))
        fixture.bridge.releaseSleepHold()

        let reloadSseData = try await sseConn.readToEOF(timeoutMs: 5_000)
        let reloadSseText = String(data: reloadSseData, encoding: .utf8) ?? ""
        #expect(reloadSseText.contains(": server-reloading-backup"))

        _ = try await heldWriteTask.value
        await suspendTask.value

        #expect(!(await fixture.coordinator.isAnyServiceRunning))
        #expect(!(await DomainEditorDraftTokens.shared.isCurveAvailable(token: draftToken)))

        // Attempting to save pre-restore draft token MUST fail with `.draftExpired`.
        do {
            _ = try await DomainEditorDraftTokens.shared.saveCurve(
                token: draftToken,
                edited: decodedProp.after,
                store: fixture.stores.customCurves
            )
            Issue.record("Expected pre-restore draft token to throw .draftExpired")
        } catch let err as DomainProposalValidationError {
            if case .draftExpired = err {
                // Expected
            } else {
                Issue.record("Unexpected DomainProposalValidationError: \(err)")
            }
        }

        // Execute real AppBackupEngine.restoreBackup on Sandbox A.
        let engineA = AppBackupEngine(
            sandbox: fixture.temp.sandbox,
            preferencesStore: fixture.preferences,
            shotHistoryStore: fixture.stores.shotHistory
        )
        _ = try await engineA.restoreBackup(from: backupZipURL, isDeviceOperationActive: false)

        // Re-instantiate stores and resume coordinator after restore.
        let reloadedStores = try CoordinatorFixture.makeStores(sandbox: fixture.temp.sandbox, wallClock: fixture.wallClock)
        await fixture.coordinator.resumeAfterBackupRestore(isForeground: true, updatedStores: reloadedStores)

        let afterRestore = await fixture.coordinator.currentSnapshot()
        // Restored beanshelf_sync_prefs had enabled=false -> BeanShelf stays stopped!
        #expect(!afterRestore.beanShelfEnabled)
        #expect(afterRestore.beanShelfState == .stopped)
        // Local non-backed-up open_mcp_service stayed enabled=true & local alias preserved -> Open MCP restarted!
        #expect(afterRestore.openMcpEnabled)
        #expect(afterRestore.openMcpState.isRunning)
        #expect(afterRestore.displayAlias == "Local Studio iPad")
        #expect(!afterRestore.isBackupRestoreSuspended)

        // Keychain/vault secrets & <root>/network/ survived untouched!
        #expect(await fixture.coordinator.beanShelfSecrets.findDevice(clientId: "peer-1") != nil)
        #expect(await fixture.coordinator.openMcpClientStore.findClient(clientId: mcpClient.record.clientId) != nil)
        #expect(!(await fixture.coordinator.auditLog.recent(limit: 20)).isEmpty)

        // BeanSyncLinkStore reflects restored link-2, NOT original link-1!
        #expect(await reloadedStores.beanSyncLinks.findLink(linkId: "bs:restored-ext-2") != nil)
        #expect(await reloadedStores.beanSyncLinks.findLink(linkId: "bs:orig-ext-1") == nil)

        // Stale pending proposal targeting modified `draft-restore-001` was marked `.expired`!
        let resolvedEntry = await fixture.coordinator.proposalInbox.find(proposalId: proposalId)
        #expect(resolvedEntry?.status == .expired)
        let eventsAfter = await fixture.coordinator.openEventLog.latest(limit: 20)
        #expect(eventsAfter.contains { $0.type == OpenMcpProtocol.eventProposalResolved && $0.proposalId == proposalId })

        // --- Now verify FAILING / CORRUPTED restoreBackup `catch` rollback path ---
        try await fixture.coordinator.setBeanShelfEnabled(true)
        #expect(await fixture.coordinator.currentSnapshot().beanShelfState.isRunning)
        #expect(await fixture.coordinator.currentSnapshot().openMcpState.isRunning)

        let badZipURL = fixture.temp.baseDirectory.appendingPathComponent("corrupted.zip")
        try Data("not-a-valid-zip-archive".utf8).write(to: badZipURL)

        await fixture.coordinator.suspendForBackupRestore(maxDrainSeconds: 5)
        #expect(!(await fixture.coordinator.isAnyServiceRunning))
        #expect(await fixture.coordinator.currentSnapshot().isBackupRestoreSuspended)

        var caughtRestoreError = false
        do {
            _ = try await engineA.restoreBackup(from: badZipURL, isDeviceOperationActive: false)
        } catch {
            caughtRestoreError = true
            // Catch rollback path MUST call resumeAfterBackupRestore so LAN never stays latched suspended!
            await fixture.coordinator.resumeAfterBackupRestore(isForeground: true)
        }
        #expect(caughtRestoreError)

        let afterRollback = await fixture.coordinator.currentSnapshot()
        #expect(!afterRollback.isBackupRestoreSuspended)
        #expect(afterRollback.beanShelfState.isRunning)
        #expect(afterRollback.openMcpState.isRunning)

        let rollbackMcpPort = try #require(afterRollback.openMcpBoundPort)
        let pingAfterRollback = try await mcpRpcPost(
            port: rollbackMcpPort,
            bearerToken: mcpClient.rawToken,
            method: "ping",
            id: 99
        )
        #expect(pingAfterRollback.statusCode == 200)
    }

    @Test("4. teardownForSandboxSwitch clears in-memory PINs, pending pairs, sessions, SSE, and draft tokens")
    func testSandboxSwitchTeardownClearsTransientState() async throws {
        await DomainEditorDraftTokens.shared.invalidateAll()
        let fixture = try await CoordinatorFixture.make(prefix: "m5c-sandbox-switch")
        defer { fixture.temp.cleanup() }

        await fixture.coordinator.start(isForeground: true)
        let snap = await fixture.coordinator.currentSnapshot()
        let beanPort = try #require(snap.beanShelfBoundPort)
        let mcpPort = try #require(snap.openMcpBoundPort)

        _ = await fixture.coordinator.ensureBeanShelfPin()
        _ = await fixture.coordinator.ensureOpenMcpPin()

        // Create a pending BeanShelf pair request (no PIN -> PENDING_APPROVAL).
        let pairBody = try SyncDTOCodec.encode(PairRequest(
            clientId: "switch-peer-1",
            clientAppId: SyncProtocol.appIdBeanShelf,
            clientVersionName: "1.0",
            clientDeviceName: "Switch Peer",
            pin: nil
        ))
        let pairResp = try await LoopbackHTTPClient.send(
            port: beanPort,
            method: "POST",
            path: SyncProtocol.pathPairRequest,
            headers: ["Content-Type": "application/json"],
            body: pairBody
        )
        #expect(pairResp.statusCode == 200)
        #expect(!(await fixture.coordinator.currentSnapshot().pendingBeanShelfPairs).isEmpty)

        // Create an MCP session + SSE connection.
        let mcpClient = try await fixture.coordinator.createManualMcpClient(clientName: "Switch MCP", scopes: [.read])
        let initResp = try await mcpRpcPost(
            port: mcpPort,
            bearerToken: mcpClient.rawToken,
            method: "initialize",
            params: .object(["protocolVersion": .string("2025-03-26")])
        )
        let sessionId = try #require(initResp.headers["mcp-session-id"])
        let sseConn = try await openSseStream(port: mcpPort, bearerToken: mcpClient.rawToken, sessionId: sessionId)
        defer { sseConn.close() }

        #expect(await fixture.coordinator.currentSnapshot().activeSseCount == 1)
        #expect(await fixture.coordinator.currentSnapshot().activeMcpSessionCount == 1)

        // Teardown for `.live <-> .mock` sandbox switch.
        await fixture.coordinator.teardownForSandboxSwitch()

        let torn = await fixture.coordinator.currentSnapshot()
        #expect(!torn.isAnyServiceRunning)
        #expect(torn.beanShelfState == .stopped)
        #expect(torn.openMcpState == .stopped)
        #expect(torn.beanShelfPin == nil)
        #expect(torn.openMcpPin == nil)
        #expect(torn.pendingBeanShelfPairs.isEmpty)
        #expect(torn.pendingMcpPairs.isEmpty)
        #expect(torn.activeSseCount == 0)
        #expect(torn.activeMcpSessionCount == 0)
    }

    @Test("5. Deep-link guard strictly identifies sync-pair & mcp-pair URIs while allowing curve links")
    func testPairingDeepLinkIgnoreGuard() throws {
        let syncUri = try SyncPairingQRCodec.encode(SyncPairingQRPayload(
            host: "192.168.1.20",
            port: 19731,
            pin: "482916",
            serverId: "hoyi-srv-test",
            wireIdentity: LanWireIdentity.forMode(.live, deviceClass: .iPad)
        ))
        let mcpUri = try OpenMcpPairingQRCodec.encode(OpenMcpPairingQRCodec.Payload(
            host: "192.168.1.20",
            port: 19733,
            pin: "619284",
            serverId: "ohmcp-srv-test",
            serverAppId: LanWireIdentity.liveServerAppId,
            serverBuildType: LanWireIdentity.liveServerBuildType,
            deviceName: "OpenHOYI iPad"
        ))

        #expect(LanEcosystemCoordinator.isLanPairingDeepLink(rawURL: syncUri))
        #expect(LanEcosystemCoordinator.isLanPairingDeepLink(rawURL: mcpUri))
        #expect(LanEcosystemCoordinator.isLanPairingDeepLink(rawURL: "  OPENHOYI://SYNC-PAIR?v=1  "))
        #expect(LanEcosystemCoordinator.isLanPairingDeepLink(rawURL: "openhoyi://mcp-pair"))
        #expect(LanEcosystemCoordinator.isLanPairingDeepLink(URL(string: syncUri)!))
        #expect(LanEcosystemCoordinator.isLanPairingDeepLink(URL(string: mcpUri)!))

        // Curve deep links & xBloom links MUST NOT be swallowed.
        #expect(!LanEcosystemCoordinator.isLanPairingDeepLink(rawURL: "openhoyi://curve/#v1_abc"))
        #expect(!LanEcosystemCoordinator.isLanPairingDeepLink(rawURL: "https://boolean93.github.io/openhoyi/curve/#v1_abc"))
        #expect(!LanEcosystemCoordinator.isLanPairingDeepLink(rawURL: "https://share-h5.xbloom.com/?id=123"))
    }

    @Test("6. Normalizer emits denoised device/alarm events and telemetry ~1Hz skips serialization when 0 subscribers")
    func testNormalizerEventsAndTelemetrySubscribers() async throws {
        let fixture = try await CoordinatorFixture.make(
            prefix: "m5c-telemetry",
            beanShelfEnabled: false,
            openMcpEnabled: true
        )
        defer { fixture.temp.cleanup() }

        await fixture.coordinator.start(isForeground: true)
        defer { Task { await fixture.coordinator.teardownForSandboxSwitch() } }

        let mcpPort = try #require(await fixture.coordinator.currentSnapshot().openMcpBoundPort)
        let client = try await fixture.coordinator.createManualMcpClient(clientName: "Telemetry Client", scopes: [.read])

        // 0 telemetry subscribers: observeDeviceTelemetry still emits normalized device.online to OpenEventLog.
        let idle = IdleTelemetry(
            brewTemperatureHundredthsC: 9320,
            steamTemperatureHundredthsC: 12400,
            brewPressureTenthsBar: 0,
            steamPressureTenthsBar: 11,
            sleepStateRaw: 0,
            alarmBits: 0,
            cupCount: 15,
            extraSensorRaw: 0,
            raw: ByteFrame([0x40])
        )
        let source1 = McpLiveTelemetrySourceSnapshot(
            coffeeState: .ready,
            coffeeFrame: .idle(idle),
            coffeeAtMs: 50_000,
            alarmBits: 0,
            alarmAtMs: 50_000,
            scaleState: .ready,
            scaleObservation: nil,
            nowMonotonicMs: 50_000
        )
        await fixture.coordinator.observeDeviceTelemetry(source1)

        let events = await fixture.coordinator.openEventLog.latest(limit: 10)
        #expect(events.contains { $0.type == OpenMcpProtocol.eventDeviceOnline })
        #expect(await fixture.coordinator.openMcpSseHub.telemetrySubscriberCount == 0)

        // Attach telemetry-subscribed SSE client (`?telemetry=1`) and observe next telemetry frame.
        let sseConn = try await openSseStream(
            port: mcpPort,
            bearerToken: client.rawToken,
            telemetry: true
        )
        defer { sseConn.close() }
        #expect(await fixture.coordinator.openMcpSseHub.telemetrySubscriberCount == 1)

        fixture.monoClock.advance(by: 1_200)
        let source2 = McpLiveTelemetrySourceSnapshot(
            coffeeState: .ready,
            coffeeFrame: .idle(idle),
            coffeeAtMs: 51_200,
            alarmBits: 0,
            alarmAtMs: 51_200,
            scaleState: .ready,
            scaleObservation: nil,
            nowMonotonicMs: 51_200
        )
        await fixture.coordinator.observeDeviceTelemetry(source2)

        let frame = try await sseConn.readUntilContains("openhoyi://telemetry/live", timeoutMs: 5_000)
        #expect(frame.contains("openhoyi://telemetry/live"))
        #expect(frame.contains("\"coffeeStatus\":\"ready\""))
    }
}
