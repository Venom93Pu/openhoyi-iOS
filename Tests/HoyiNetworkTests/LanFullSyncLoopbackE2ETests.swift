import Foundation
import HoyiData
import HoyiProtocol
import HoyiSession
import Testing
@testable import HoyiNetwork

private final class FullSyncAtomicClock: @unchecked Sendable {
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

private final class FullSyncAtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ initial: Bool = false) {
        self.value = initial
    }

    func get() -> Bool {
        lock.withLock { value }
    }

    func set(_ next: Bool) {
        lock.withLock { value = next }
    }
}

private final class FullSyncAtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int = 0

    func increment() {
        lock.withLock { value += 1 }
    }

    func current() -> Int {
        lock.withLock { value }
    }
}

@Suite("LAN Full Cross-Device Incremental Sync Loopback E2E")
struct LanFullSyncLoopbackE2ETests {

    // MARK: - Test Harness

    private struct TwoDeviceHarness {
        let envHost: TempNetworkSandbox
        let envClient: TempNetworkSandbox
        let clock: FullSyncAtomicClock
        let hostExtractionActive: FullSyncAtomicFlag
        let hostAllowsAppearance: FullSyncAtomicFlag
        let hostMutatedCount: FullSyncAtomicCounter
        let hostDeviceId: String
        let clientDeviceId: String
        let hostSecrets: BeanSyncSecretsStore
        let hostServer: BeanShelfSyncServerHost
        let httpServer: HoyiNWHTTPServer
        let port: UInt16
        let client: LanFullSyncClient

        func stopAndCleanup() async {
            await httpServer.stop()
            envHost.cleanup()
            envClient.cleanup()
        }
    }

    private func makeHarness(
        initialClockMs: Int64 = 1_766_300_000_000
    ) async throws -> TwoDeviceHarness {
        let envHost = try TempNetworkSandbox(mode: .live, prefix: "lan-fullsync-host")
        let envClient = try TempNetworkSandbox(mode: .live, prefix: "lan-fullsync-client")
        let clock = FullSyncAtomicClock(initialClockMs)
        let extractionFlag = FullSyncAtomicFlag(false)
        let hostAllowsAppearance = FullSyncAtomicFlag(true)
        let hostMutatedCount = FullSyncAtomicCounter()
        let hostDeviceId = "dev-ipad-host-001"
        let clientDeviceId = "dev-iphone-client-002"

        let inventory = try BeanInventoryStore(sandbox: envHost.sandbox, clock: { clock.nowMs() })
        let metadata = try BeanMetadataStore(sandbox: envHost.sandbox, clock: { clock.nowMs() })
        let journal = try BrewJournalStore(sandbox: envHost.sandbox, clock: { clock.nowMs() })
        let linkStore = try BeanSyncLinkStore(sandbox: envHost.sandbox)
        let vault = InMemoryCredentialVault()
        let secretsStore = try BeanSyncSecretsStore(vault: vault) { "hoyi-srv-fullsync-e2e" }
        let identity = LanWireIdentity.forMode(.live, deviceClass: .iPad, customAlias: "OpenHOYI iPad 主机")

        let backend = BeanShelfSyncBackend(
            identityProvider: { identity },
            serverVersionName: "0.8.0-test",
            inventoryStore: inventory,
            metadataStore: metadata,
            journalStore: journal,
            linkStore: linkStore,
            secretsStore: secretsStore,
            samplesProvider: { _ in [] },
            curveMetaProvider: { BeanShelfCurveMeta.defaultResolve(curveId: $0) },
            clock: { clock.nowMs() }
        )

        let fullSyncBridge = LanFullSyncHostBridge(
            sandbox: envHost.sandbox,
            deviceId: hostDeviceId,
            deviceNameProvider: { identity.displayName },
            hostAllowsAppearanceSync: { hostAllowsAppearance.get() },
            isExtractionActive: { extractionFlag.get() },
            onHostStoresMutated: { summary in
                if summary.localChangesApplied {
                    hostMutatedCount.increment()
                }
            },
            nowMs: { clock.nowMs() }
        )

        let hostServer = BeanShelfSyncServerHost(
            backend: backend,
            secretsStore: secretsStore,
            linkStore: linkStore,
            identityProvider: { identity },
            serverVersionName: "0.8.0-test",
            clock: { clock.nowMs() },
            fullSyncDelegate: fullSyncBridge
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
            handler: await hostServer.makeRequestHandler()
        )
        let boundPort = try await server.start()
        let client = LanFullSyncClient(nowMs: { clock.nowMs() })

        return TwoDeviceHarness(
            envHost: envHost,
            envClient: envClient,
            clock: clock,
            hostExtractionActive: extractionFlag,
            hostAllowsAppearance: hostAllowsAppearance,
            hostMutatedCount: hostMutatedCount,
            hostDeviceId: hostDeviceId,
            clientDeviceId: clientDeviceId,
            hostSecrets: secretsStore,
            hostServer: hostServer,
            httpServer: server,
            port: boundPort,
            client: client
        )
    }

    private func makeCurve(id: String, name: String, tempC: Int) -> CustomCurveDocument {
        CustomCurveDocument(
            id: id,
            name: name,
            temperatureC: tempC,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 140),
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 280),
            ],
            category: "中烘"
        )
    }

    private func makeSamplePoints() -> [ShotPoint] {
        [
            ShotPoint(
                elapsedMs: 1_000,
                pressureTenthsBar: 25,
                machineFlowTenthsMlPerSecond: 14,
                waterTenthsMl: 20,
                temperatureHundredthsC: 9_300,
                weightHundredthsGram: 80,
                scaleFlowHundredths: 8,
                brewing: true,
                statusBits: 1
            ),
            ShotPoint(
                elapsedMs: 26_000,
                pressureTenthsBar: 88,
                machineFlowTenthsMlPerSecond: 21,
                waterTenthsMl: 520,
                temperatureHundredthsC: 9_310,
                weightHundredthsGram: 3_600,
                scaleFlowHundredths: 135,
                brewing: true,
                statusBits: 1
            ),
        ]
    }

    // MARK: - 1. Path Validator, Host Policy & Backup Exclusion

    @Test("1. Strict relative-path allowlist, host policy, and backup ZIP mirror exclusion")
    func pathAllowlistHostPolicyAndBackupExclusion() async throws {
        // Allowed paths
        #expect(LanFullSyncPathValidator.isAllowed("devices/dev-abc_123/curves.json"))
        #expect(LanFullSyncPathValidator.isAllowed("devices/dev-abc_123/ai_reports.json"))
        #expect(LanFullSyncPathValidator.isAllowed("devices/dev-abc_123/ai_sessions.json"))
        #expect(LanFullSyncPathValidator.isAllowed("shots/shot-123456.json"))
        #expect(LanFullSyncPathValidator.isAllowed("shots/shot-123456.tsv"))
        let validHash = String(repeating: "a", count: 64)
        #expect(LanFullSyncPathValidator.isAllowed("assets/bg-\(validHash).jpg"))

        // Rejected traversal / hidden / secret / unknown paths
        #expect(!LanFullSyncPathValidator.isAllowed("../prefs/coffee_credentials.json"))
        #expect(!LanFullSyncPathValidator.isAllowed("/etc/passwd"))
        #expect(!LanFullSyncPathValidator.isAllowed("devices/dev-abc/coffee_credentials.json"))
        #expect(!LanFullSyncPathValidator.isAllowed("devices/.hidden/curves.json"))
        #expect(!LanFullSyncPathValidator.isAllowed("shots/../evil.json"))
        #expect(!LanFullSyncPathValidator.isAllowed("assets/bg-not-hex.jpg"))
        #expect(!LanFullSyncPathValidator.isAllowed("prefs/devices.json"))

        // Host policy: LAN & loopback allowed; public internet rejected
        #expect(LanFullSyncHostPolicy.isAllowedHost("127.0.0.1"))
        #expect(LanFullSyncHostPolicy.isAllowedHost("localhost"))
        #expect(LanFullSyncHostPolicy.isAllowedHost("192.168.31.108"))
        #expect(LanFullSyncHostPolicy.isAllowedHost("10.0.0.8"))
        #expect(LanFullSyncHostPolicy.isAllowedHost("172.16.4.9"))
        #expect(LanFullSyncHostPolicy.isAllowedHost("169.254.2.5"))
        #expect(LanFullSyncHostPolicy.isAllowedHost("ipad-pro.local"))
        #expect(LanFullSyncHostPolicy.isAllowedHost("::1"))
        #expect(!LanFullSyncHostPolicy.isAllowedHost("8.8.8.8"))
        #expect(!LanFullSyncHostPolicy.isAllowedHost("172.32.0.1"))
        #expect(!LanFullSyncHostPolicy.isAllowedHost("example.com"))
        #expect(!LanFullSyncHostPolicy.isAllowedHost("192.168.1.1@evil.com"))

        // Backup ZIP MUST exclude `<sandbox>/lan-full-sync-mirror/`
        let env = try TempNetworkSandbox(mode: .live, prefix: "lan-mirror-backup-excl")
        defer { env.cleanup() }
        let mirror = LanFullSyncMirrorStore(sandbox: env.sandbox)
        try await mirror.prepareMirrorDirectory()
        try await mirror.writeCompleteFile(
            relativePath: "devices/dev-1/curves.json",
            data: Data(#"{"test":1}"#.utf8)
        )
        let backupEngine = AppBackupEngine(sandbox: env.sandbox)
        let archiveURL = env.sandbox.exportsDirectory.appendingPathComponent("test-excl.zip")
        let appInfo = AppBackupAppInfo(
            versionName: "0.8.0",
            versionCode: 80,
            buildType: "release"
        )
        _ = try await backupEngine.exportBackup(kind: .manual, appInfo: appInfo, to: archiveURL)
        let zipRaw = try Data(contentsOf: archiveURL)
        #expect(zipRaw.range(of: Data("lan-full-sync-mirror".utf8)) == nil)
    }

    // MARK: - 2. Full Bidirectional E2E (PIN Pairing + Shots/Curves/Journal/Beans/AI Reports + Incremental + Tombstone + Zero Secret Leak)

    @Test("2. Full two-device bidirectional LAN sync converges all domains, deletes via tombstones, and leaks zero secrets")
    func fullBidirectionalTwoDeviceLoopbackSync() async throws {
        let h = try await makeHarness()
        defer { Task { await h.stopAndCleanup() } }

        let t0 = h.clock.nowMs()

        // Seed Host (iPad): Shot A + Curve A + Journal A + Bean A + AI Report A + secret credentials (MUST NOT leak)
        let curveIdA = "draft-11111111-2222-4333-8444-555555555555"
        try await CustomCurveStore(sandbox: h.envHost.sandbox).save(makeCurve(id: curveIdA, name: "iPad 变压曲线", tempC: 93))

        let hostHistory = try ShotHistoryStore(sandbox: h.envHost.sandbox, nowMs: { t0 }, idGenerator: { "shot-host-01" })
        let shotIdA = try await hostHistory.begin(curveId: curveIdA, atMs: t0 - 30_000, slot: 7)
        _ = try await hostHistory.observeRunning()
        try await hostHistory.saveSamples(id: shotIdA, points: makeSamplePoints())
        try await hostHistory.transition(
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_600,
            atMs: t0,
            timing: ShotTimingEvidence(shotId: shotIdA, seconds: 26, sampleCoverageMs: 26_000, interrupted: false)
        )
        let persistedShotA = try #require(await hostHistory.entries().first(where: { $0.id == shotIdA }))
        let hostJournal = try BrewJournalStore(sandbox: h.envHost.sandbox, clock: { t0 })
        try await hostJournal.observe(BrewJournalObservation(shotHistoryEntry: persistedShotA))
        try await hostJournal.editUserNotes(
            id: shotIdA,
            notes: BrewJournalNotes(grind: "2.3", taste: "干净柑橘甜感", rating: 5),
            nowMs: t0
        )

        let hostReports = AiAnalysisReportStore(sandbox: h.envHost.sandbox, clock: { t0 })
        let reportA = try await hostReports.upsert(AiAnalysisReport(
            id: "rep-host-01",
            shotId: shotIdA,
            title: "主机 AI 萃取复盘",
            markdownBody: "前段平稳，建议微调研磨度。",
            curveId: curveIdA,
            curveName: "iPad 变压曲线",
            modelId: "gpt-test",
            createdAtMs: t0,
            updatedAtMs: t0,
            isPinned: true
        ))

        let hostPrefs = PreferencesStore(sandbox: h.envHost.sandbox)
        try await hostPrefs.writeEntries(["secret_pw": .string("DO_NOT_SYNC_BLE_PW")], group: "coffee_credentials")
        try await hostPrefs.writeEntries(["coffee_uuid": .string("LOCAL-UUID-ONLY")], group: PreferencesStore.localDevicesGroup)

        // Seed Client (iPhone): Shot B + Curve B + AI Report B
        let curveIdB = "draft-aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        try await CustomCurveStore(sandbox: h.envClient.sandbox).save(makeCurve(id: curveIdB, name: "iPhone 浅烘曲线", tempC: 94))

        let clientHistory = try ShotHistoryStore(sandbox: h.envClient.sandbox, nowMs: { t0 }, idGenerator: { "shot-client-01" })
        let shotIdB = try await clientHistory.begin(curveId: curveIdB, atMs: t0 - 25_000, slot: 7)
        _ = try await clientHistory.observeRunning()
        try await clientHistory.saveSamples(id: shotIdB, points: makeSamplePoints())
        try await clientHistory.transition(
            status: .ended,
            reason: "MANUAL",
            weightHundredthsGram: 3_550,
            atMs: t0,
            timing: ShotTimingEvidence(shotId: shotIdB, seconds: 26, sampleCoverageMs: 26_000, interrupted: false)
        )
        let clientReports = AiAnalysisReportStore(sandbox: h.envClient.sandbox, clock: { t0 })
        _ = try await clientReports.upsert(AiAnalysisReport(
            id: "rep-client-01",
            shotId: shotIdB,
            title: "手机 AI 萃取复盘",
            markdownBody: "尾段流速略快。",
            curveId: curveIdB,
            curveName: "iPhone 浅烘曲线",
            modelId: "gpt-test",
            createdAtMs: t0,
            updatedAtMs: t0,
            isPinned: false
        ))

        // 1. Hello capability probe
        let hello = try await h.client.probeHello(host: "127.0.0.1", port: Int(h.port), clientId: h.clientDeviceId)
        #expect(hello.capabilities.contains(LanFullSyncProtocol.capabilityFullSyncV1))
        #expect(hello.capabilities.contains(SyncProtocol.capBeanV3))
        #expect(!hello.pairedWithClient)

        // 2. PIN pairing (bad PIN rejected, valid PIN approved)
        let pinInfo = await h.hostServer.ensureActivePin()
        let wrongPin = pinInfo.pin == "000000" ? "999999" : "000000"
        await #expect(throws: LanFullSyncClientError.self) {
            _ = try await h.client.pairWithPin(
                host: "127.0.0.1",
                port: Int(h.port),
                clientId: h.clientDeviceId,
                clientAppId: LanWireIdentity.liveServerAppId,
                clientVersionName: "0.8.0-test",
                clientDeviceName: "测试 iPhone",
                pin: wrongPin
            )
        }

        let pairResp = try await h.client.pairWithPin(
            host: "127.0.0.1",
            port: Int(h.port),
            clientId: h.clientDeviceId,
            clientAppId: LanWireIdentity.liveServerAppId,
            clientVersionName: "0.8.0-test",
            clientDeviceName: "测试 iPhone",
            pin: pinInfo.pin
        )
        #expect(pairResp.status == SyncProtocol.pairStatusApproved)
        let authToken = try #require(pairResp.authToken)
        #expect(authToken.count >= 32)

        // 3. First bidirectional full sync
        h.clock.advance(by: 5_000)
        let firstRun = try await h.client.synchronize(
            host: "127.0.0.1",
            port: Int(h.port),
            clientId: h.clientDeviceId,
            authToken: authToken,
            sandbox: h.envClient.sandbox,
            localDeviceId: h.clientDeviceId,
            expectedBuildType: LanWireIdentity.liveServerBuildType,
            syncAppearanceAndWallpaper: true
        )
        #expect(firstRun.filesDownloaded > 0)
        #expect(firstRun.filesUploaded > 0)
        #expect(firstRun.shotsUploaded == 1)
        #expect(firstRun.shotsDownloaded == 1)
        #expect(h.hostMutatedCount.current() == 1)

        // Verify Client received Host's shot + TSV + curve + journal + AI report
        let clientHistoryAfter = try ShotHistoryStore(sandbox: h.envClient.sandbox, nowMs: { h.clock.nowMs() })
        let clientShotIds = Set(await clientHistoryAfter.entries().map(\.id))
        #expect(clientShotIds.contains(shotIdA))
        #expect(clientShotIds.contains(shotIdB))
        let clientSamplesA = try await clientHistoryAfter.loadSamples(id: shotIdA)
        #expect(clientSamplesA.count == 2)

        let clientCurvesAfter = Set(await (try CustomCurveStore(sandbox: h.envClient.sandbox)).list().map(\.id))
        #expect(clientCurvesAfter.contains(curveIdA))
        #expect(clientCurvesAfter.contains(curveIdB))

        let clientJournalA = await (try BrewJournalStore(sandbox: h.envClient.sandbox)).find(id: shotIdA)
        #expect(clientJournalA?.notes.taste == "干净柑橘甜感")

        let clientReportIds = Set(await AiAnalysisReportStore(sandbox: h.envClient.sandbox).allReports().map(\.id))
        #expect(clientReportIds.contains(reportA.id))
        #expect(clientReportIds.contains("rep-client-01"))

        // Verify Host received Client's shot + TSV + curve + AI report
        let hostHistoryAfter = try ShotHistoryStore(sandbox: h.envHost.sandbox, nowMs: { h.clock.nowMs() })
        let hostShotIds = Set(await hostHistoryAfter.entries().map(\.id))
        #expect(hostShotIds.contains(shotIdA))
        #expect(hostShotIds.contains(shotIdB))
        let hostSamplesB = try await hostHistoryAfter.loadSamples(id: shotIdB)
        #expect(hostSamplesB.count == 2)

        let hostCurvesAfter = Set(await (try CustomCurveStore(sandbox: h.envHost.sandbox)).list().map(\.id))
        #expect(hostCurvesAfter.contains(curveIdB))
        let hostReportIds = Set(await AiAnalysisReportStore(sandbox: h.envHost.sandbox).allReports().map(\.id))
        #expect(hostReportIds.contains("rep-client-01"))

        // Verify ZERO secret / local-device leakage to client
        let clientCredEntries = try await PreferencesStore(sandbox: h.envClient.sandbox).readEntries(group: "coffee_credentials")
        let clientLocalDevices = try await PreferencesStore(sandbox: h.envClient.sandbox).readEntries(group: PreferencesStore.localDevicesGroup)
        #expect(clientCredEntries.isEmpty)
        #expect(clientLocalDevices.isEmpty)

        // 4. Immediate second sync is a pure incremental no-op (0 file downloads/uploads when nothing changed)
        // Note: per-device `updatedAtMs` changes on re-publish, so shots/assets must NOT re-transfer!
        h.clock.advance(by: 5_000)
        let secondRun = try await h.client.synchronize(
            host: "127.0.0.1",
            port: Int(h.port),
            clientId: h.clientDeviceId,
            authToken: authToken,
            sandbox: h.envClient.sandbox,
            localDeviceId: h.clientDeviceId,
            expectedBuildType: LanWireIdentity.liveServerBuildType,
            syncAppearanceAndWallpaper: true
        )
        #expect(secondRun.shotsUploaded == 0)
        #expect(secondRun.shotsDownloaded == 0)

        // 5. Soft-delete tombstone propagation: Host deletes AI Report A -> sync -> Client removes Report A
        h.clock.advance(by: 5_000)
        let hostReportsDelete = AiAnalysisReportStore(sandbox: h.envHost.sandbox, clock: { h.clock.nowMs() })
        _ = try await hostReportsDelete.delete(id: reportA.id)

        h.clock.advance(by: 1_000)
        _ = try await h.client.synchronize(
            host: "127.0.0.1",
            port: Int(h.port),
            clientId: h.clientDeviceId,
            authToken: authToken,
            sandbox: h.envClient.sandbox,
            localDeviceId: h.clientDeviceId,
            expectedBuildType: LanWireIdentity.liveServerBuildType,
            syncAppearanceAndWallpaper: true
        )
        let clientReportsAfterDelete = Set(await AiAnalysisReportStore(sandbox: h.envClient.sandbox).allReports().map(\.id))
        #expect(!clientReportsAfterDelete.contains(reportA.id))
        #expect(clientReportsAfterDelete.contains("rep-client-01"))
    }

    // MARK: - 3. Large Wallpaper (> 4.5 MiB) Chunked Upload & SHA-256 Commit

    @Test("3. Chunked upload transfers >4.5 MiB wallpaper cleanly under 4 MiB HTTP cap with SHA-256 verification")
    func chunkedLargeWallpaperTransfer() async throws {
        let h = try await makeHarness()
        defer { Task { await h.stopAndCleanup() } }

        // Pair via manual host-approval flow (`requestManualApproval` -> host `approvePairing` -> `pollPairApproval`)
        let reqResp = try await h.client.requestManualApproval(
            host: "127.0.0.1",
            port: Int(h.port),
            clientId: h.clientDeviceId,
            clientAppId: LanWireIdentity.liveServerAppId,
            clientVersionName: "0.8.0-test",
            clientDeviceName: "审批测试 iPhone"
        )
        #expect(reqResp.status == SyncProtocol.pairStatusPending)
        _ = try await h.hostServer.approvePairing(pairSessionId: reqResp.pairSessionId)
        let pollResp = try await h.client.pollPairApproval(
            host: "127.0.0.1",
            port: Int(h.port),
            clientId: h.clientDeviceId,
            pairSessionId: reqResp.pairSessionId
        )
        #expect(pollResp.status == SyncProtocol.pairStatusApproved)
        let authToken = try #require(pollResp.authToken)
        // One-shot delivery: second poll must NOT re-emit authToken
        let secondPoll = try await h.client.pollPairApproval(
            host: "127.0.0.1",
            port: Int(h.port),
            clientId: h.clientDeviceId,
            pairSessionId: reqResp.pairSessionId
        )
        #expect(secondPoll.authToken == nil)

        // Create a 4.8 MiB deterministic wallpaper on Client (larger than 4 MiB BeanShelf HTTP body limit!)
        let wallpaperId = "abcdef12-3456-4789-8abc-def012345678"
        var largeWallpaper = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let chunkPattern = Data((0..<4096).map { UInt8(($0 * 31) & 0xFF) })
        while largeWallpaper.count < 4_800_000 {
            largeWallpaper.append(chunkPattern)
        }
        largeWallpaper.append(contentsOf: [0xFF, 0xD9])
        #expect(largeWallpaper.count > HoyiHTTPLimits.beanShelfMaxBodyBytes)
        let expectedSha = CloudDriveSyncSpec.sha256Hex(largeWallpaper)

        let clientWallpaperURL = h.envClient.sandbox.backgroundsDirectory
            .appendingPathComponent("image-\(wallpaperId).jpg")
        try largeWallpaper.write(to: clientWallpaperURL, options: .atomic)
        try await PreferencesStore(sandbox: h.envClient.sandbox).writeEntries(
            [AppBackupSpec.backgroundPointerKey: .string("photo:\(wallpaperId)|22")],
            group: .pageBackground
        )

        h.clock.advance(by: 5_000)
        let summary = try await h.client.synchronize(
            host: "127.0.0.1",
            port: Int(h.port),
            clientId: h.clientDeviceId,
            authToken: authToken,
            sandbox: h.envClient.sandbox,
            localDeviceId: h.clientDeviceId,
            expectedBuildType: LanWireIdentity.liveServerBuildType,
            syncAppearanceAndWallpaper: true
        )
        #expect(summary.bytesUploaded >= Int64(largeWallpaper.count))
        #expect(summary.hostSummary.wallpaperSynced)

        // Verify Host received the exact 4.8 MiB wallpaper byte-for-byte
        let hostBgEntries = try await PreferencesStore(sandbox: h.envHost.sandbox).readEntries(group: .pageBackground)
        guard case .string(let pointer)? = hostBgEntries[AppBackupSpec.backgroundPointerKey] else {
            Issue.record("Expected synced page_background pointer on host")
            return
        }
        #expect(pointer.hasPrefix("photo:"))
        let hostPhotoId = String(pointer.dropFirst("photo:".count).split(separator: "|").first ?? "")
        let hostWallpaperURL = h.envHost.sandbox.backgroundsDirectory
            .appendingPathComponent("image-\(hostPhotoId).jpg")
        let hostWallpaperBytes = try Data(contentsOf: hostWallpaperURL)
        #expect(hostWallpaperBytes.count == largeWallpaper.count)
        #expect(CloudDriveSyncSpec.sha256Hex(hostWallpaperBytes) == expectedSha)
    }

    // MARK: - 4. Security, Replay Nonce, Traversal, Extraction & Write-Barrier Gates

    @Test("4. Auth, replay nonce, path traversal, write-barrier, and active extraction barriers fail closed")
    func securityAndBarrierGates() async throws {
        let h = try await makeHarness()
        defer { Task { await h.stopAndCleanup() } }

        let pin = await h.hostServer.ensureActivePin().pin
        let pairResp = try await h.client.pairWithPin(
            host: "127.0.0.1",
            port: Int(h.port),
            clientId: h.clientDeviceId,
            clientAppId: LanWireIdentity.liveServerAppId,
            clientVersionName: "0.8.0-test",
            clientDeviceName: "安全测试 iPhone",
            pin: pin
        )
        let authToken = try #require(pairResp.authToken)

        // A. Missing HMAC headers -> 401
        let unauthResp = await h.hostServer.route(HTTPRequest(
            method: "POST",
            path: LanFullSyncProtocol.pathIndex,
            body: try SyncDTOCodec.encode(LanFullSyncIndexRequest(clientDeviceId: h.clientDeviceId))
        ))
        #expect(unauthResp.statusCode == 401)

        // Helper to craft signed HTTPRequest directly against router
        func signedRequest(path: String, body: Data, nonce: String = SyncSigner.generateNonceHex()) -> HTTPRequest {
            let ts = h.clock.nowMs()
            let sig = SyncSigner.signRequest(
                authToken: authToken,
                method: "POST",
                path: path,
                timestampMs: ts,
                nonce: nonce,
                body: body
            )
            return HTTPRequest(
                method: "POST",
                path: path,
                headers: [
                    SyncProtocol.headerClientId: h.clientDeviceId,
                    SyncProtocol.headerTimestampMs: String(ts),
                    SyncProtocol.headerNonce: nonce,
                    SyncProtocol.headerSignature: sig,
                ],
                body: body
            )
        }

        // B. Replayed nonce -> first 200, second 401 REPLAY_NONCE
        let replayNonce = SyncSigner.generateNonceHex()
        let indexBody = try SyncDTOCodec.encode(LanFullSyncIndexRequest(clientDeviceId: h.clientDeviceId))
        let firstReq = signedRequest(path: LanFullSyncProtocol.pathIndex, body: indexBody, nonce: replayNonce)
        let firstResp = await h.hostServer.route(firstReq)
        #expect(firstResp.statusCode == 200)
        let replayResp = await h.hostServer.route(firstReq)
        #expect(replayResp.statusCode == 401)
        let replayErr = try SyncDTOCodec.decode(SyncErrorResponse.self, from: replayResp.body)
        #expect(replayErr.errorCode == SyncProtocol.errReplayNonce)

        // C. Disallowed traversal path on download -> 400
        let badDownloadBody = try SyncDTOCodec.encode(LanFullSyncDownloadRequest(path: "../prefs/coffee_credentials.json"))
        let badDownloadResp = await h.hostServer.route(signedRequest(path: LanFullSyncProtocol.pathDownload, body: badDownloadBody))
        #expect(badDownloadResp.statusCode == 400)

        // D. Backup write-pause barrier (`acceptingWrites == false`) -> 503 WITHOUT consuming nonce
        await h.hostServer.setAcceptingWrites(false)
        let barrierNonce = SyncSigner.generateNonceHex()
        let barrierReq = signedRequest(path: LanFullSyncProtocol.pathIndex, body: indexBody, nonce: barrierNonce)
        let barrierResp = await h.hostServer.route(barrierReq)
        #expect(barrierResp.statusCode == 503)
        await h.hostServer.setAcceptingWrites(true)
        let retryAfterBarrier = await h.hostServer.route(barrierReq)
        #expect(retryAfterBarrier.statusCode == 200)

        // E. Host active extraction -> 503 EXTRACTION_ACTIVE & client reports `.serverBusy`
        h.hostExtractionActive.set(true)
        do {
            _ = try await h.client.synchronize(
                host: "127.0.0.1",
                port: Int(h.port),
                clientId: h.clientDeviceId,
                authToken: authToken,
                sandbox: h.envClient.sandbox,
                localDeviceId: h.clientDeviceId,
                expectedBuildType: LanWireIdentity.liveServerBuildType,
                syncAppearanceAndWallpaper: true
            )
            Issue.record("Expected serverBusy while host extraction is active")
        } catch LanFullSyncClientError.serverBusy {
            // Expected!
        }
        h.hostExtractionActive.set(false)

        // F. Mock sandbox strictly forbidden on client
        let mockEnv = try TempNetworkSandbox(mode: .mock, prefix: "lan-fullsync-mock-forbid")
        defer { mockEnv.cleanup() }
        await #expect(throws: LanFullSyncClientError.mockSandboxForbidden) {
            _ = try await h.client.synchronize(
                host: "127.0.0.1",
                port: Int(h.port),
                clientId: h.clientDeviceId,
                authToken: authToken,
                sandbox: mockEnv.sandbox,
                localDeviceId: h.clientDeviceId,
                expectedBuildType: LanWireIdentity.liveServerBuildType,
                syncAppearanceAndWallpaper: true
            )
        }
    }
}
