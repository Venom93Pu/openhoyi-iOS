import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import HoyiData
import HoyiProtocol
import HoyiSession

@Suite("CoffeeHub v1 Native iCloud Bridge, Freeze-Paused Aging & Authority Split")
struct CoffeeHubBridgeTests {
    // MARK: - Helpers

    private func makeTempDir(prefix: String = "coffeehub-bridge") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    private func goldenFixtureURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("two_device_merge_golden.json")
    }

    private struct GoldenFixture: Codable {
        struct DeviceBundle: Codable {
            let aiProfiles: CoffeeHubAiProfilesDeviceDocument
            let beans: CoffeeHubBeansDeviceDocument
            let brewOverlays: CoffeeHubBrewOverlaysDeviceDocument
            let ledger: CoffeeHubLedgerDeviceDocument
            let measurements: CoffeeHubMeasurementsDeviceDocument
            let roasts: CoffeeHubRoastsDeviceDocument
        }

        struct ExpectedAgingCheck: Codable, Equatable {
            let byLot: [String: CoffeeHubAgingEvaluation]
            let onDayISO: String
        }

        struct ExpectedMerged: Codable {
            let aiProfiles: [CoffeeHubSharedAiProviderProfile]
            let beans: [CoffeeHubBeanLot]
            let brewOverlays: [CoffeeHubBrewOverlay]
            let effectiveAgingCheck: ExpectedAgingCheck
            let ledgerEvents: [CoffeeHubInventoryLedgerEvent]
            let measurements: [CoffeeHubBeanLabMeasurement]
            let openHoyiCompatAgtronByLot: [String: Int]
            let remainingMassMgByLot: [String: Int64]
            let roasts: [CoffeeHubRoastRecord]
            let visibleBrewIds: [String]
        }

        let format: String
        let schemaVersion: Int
        let devices: [String: DeviceBundle]
        let immutableBrews: [CoffeeHubBrewRecord]
        let expectedMerged: ExpectedMerged
    }

    private final class MockEvictedDriver: CloudDriveUbiquitousDriver, @unchecked Sendable {
        private let lock = NSLock()
        private var downloadedNames: Set<String>
        private(set) var downloadAttempts: [String] = []

        init(downloadedNames: Set<String> = []) {
            self.downloadedNames = downloadedNames
        }

        func isDownloaded(at logicalURL: URL) -> Bool {
            lock.lock()
            let allowed = downloadedNames.contains(logicalURL.lastPathComponent)
            lock.unlock()
            if !allowed { return false }
            return FileManager.default.fileExists(atPath: logicalURL.path)
        }

        func startDownloading(at logicalURL: URL) throws {
            lock.lock()
            downloadAttempts.append(logicalURL.lastPathComponent)
            lock.unlock()
        }
    }

    private actor RecordingAiProfileBridge: CoffeeHubAiProfileSyncBridge {
        var exported: [CoffeeHubSharedAiProviderProfile]
        var appliedProfiles: [CoffeeHubSharedAiProviderProfile] = []
        var receivedSignals: [CoffeeHubRemoteAiProfileChangeSignal] = []

        init(exported: [CoffeeHubSharedAiProviderProfile]) {
            self.exported = exported
        }

        func exportLocalSharedProfiles(deviceId: String, nowMs: Int64) async throws -> [CoffeeHubSharedAiProviderProfile] {
            exported
        }

        func applyMergedSharedProfiles(
            _ profiles: [CoffeeHubSharedAiProviderProfile],
            changeSignals: [CoffeeHubRemoteAiProfileChangeSignal],
            nowMs: Int64
        ) async throws -> Bool {
            let changed = appliedProfiles != profiles
            appliedProfiles = profiles
            receivedSignals.append(contentsOf: changeSignals)
            exported = profiles
            return changed
        }

        func takeSignals() -> [CoffeeHubRemoteAiProfileChangeSignal] {
            let copy = receivedSignals
            receivedSignals = []
            return copy
        }
    }

    private actor StubPortableAiBridge: CloudDriveAiSyncBridge {
        var lastImportedPayloads: [Data] = []
        var exportedPayload: Data

        init(exportedPayload: Data) {
            self.exportedPayload = exportedPayload
        }

        func exportLocalPortablePayload(deviceId: String, nowMs: Int64) async throws -> Data? {
            exportedPayload
        }

        func importMergedPortablePayloads(
            _ devicePayloads: [Data],
            localDeviceId: String,
            nowMs: Int64
        ) async throws -> CloudDriveAiSyncImportResult {
            lastImportedPayloads = devicePayloads
            var sessionCount = 0
            var profileCount = 0
            for data in devicePayloads {
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    sessionCount += (obj["sessions"] as? [Any])?.count ?? 0
                    profileCount += (obj["profiles"] as? [Any])?.count ?? 0
                }
            }
            return CloudDriveAiSyncImportResult(
                sessionsMerged: sessionCount,
                profilesMerged: profileCount,
                localChangesApplied: sessionCount > 0 || profileCount > 0
            )
        }
    }

    // MARK: - Task 2.1: Freeze-Paused Aging & Atomic `freezeState`

    @Test("task2_1_freezePausedAgingMultipleCyclesPreRoastClampAndSchemaCompat")
    func task2_1_freezePausedAgingMultipleCyclesPreRoastClampAndSchemaCompat() async throws {
        let dir = try makeTempDir(prefix: "freeze-aging")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("bean_metadata_v1.json")

        let t0: Int64 = 1_798_800_000_000
        let store = try BeanMetadataStore(fileURL: fileURL, clock: { t0 })
        try await store.editBeanProfile(beanId: "bean-1", updatedAtMs: t0) { meta in
            var m = meta
            m.restDays = 5
            m.peakDays = 30
            return m
        }

        let roastDay = try #require(BeanCalendarDay.parseISO("2027-01-01"))
        let batch = BeanBatch(
            id: "batch-1",
            bean: Bean(id: "bean-1", name: "Ethiopia Yirgacheffe"),
            initialMg: 200_000,
            roastedOnEpochDay: roastDay
        )

        // Freeze on Jan 11 (10 days after roast).
        let freeze1Day = try #require(BeanCalendarDay.parseISO("2027-01-11"))
        try await store.freezeBatch(batchId: "batch-1", onEpochDay: freeze1Day, updatedAtMs: t0 + 1_000)
        let metaFrozen1 = await store.batchMetadataOf("batch-1")
        #expect(metaFrozen1.storageStatus == BeanMetadataStore.statusFrozen)
        #expect(metaFrozen1.frozenSinceISO == "2027-01-11")
        #expect(metaFrozen1.accumulatedFrozenDays == 0)
        #expect(metaFrozen1.updatedAt[BeanMetadataStore.freezeStateClockKey] == t0 + 1_000)

        // Persistence roundtrip preserves v4 freeze fields.
        let rawV4 = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(rawV4.contains(#""schema":4"#))
        #expect(rawV4.contains(#""frozenSinceISO":"2027-01-11""#))

        // While frozen on Jan 25, aging stays paused at day 10.
        let jan25 = try #require(BeanCalendarDay.parseISO("2027-01-25"))
        let phaseFrozen = await store.beanPhase(batch: batch, todayEpochDay: jan25)
        #expect(phaseFrozen.phase == .frozen)
        #expect(phaseFrozen.daysSinceRoast == 10)
        #expect(phaseFrozen.isFreezePaused == true)
        #expect(phaseFrozen.frozenSinceISO == "2027-01-11")

        // Unfreeze on Jan 20 -> accumulates 9 frozen days and clears frozenSinceISO.
        let unfreeze1Day = try #require(BeanCalendarDay.parseISO("2027-01-20"))
        try await store.unfreezeBatch(batchId: "batch-1", onEpochDay: unfreeze1Day, updatedAtMs: t0 + 2_000)
        let metaUnfrozen1 = await store.batchMetadataOf("batch-1")
        #expect(metaUnfrozen1.storageStatus == BeanMetadataStore.statusStock)
        #expect(metaUnfrozen1.frozenSinceISO == nil)
        #expect(metaUnfrozen1.accumulatedFrozenDays == 9)
        #expect(metaUnfrozen1.updatedAt[BeanMetadataStore.freezeStateClockKey] == t0 + 2_000)

        // Reload from disk and verify Jan 25 effectiveDays = 24 - 9 = 15 (peak).
        let reloaded = try BeanMetadataStore(fileURL: fileURL, clock: { t0 + 3_000 })
        let phaseJan25 = await reloaded.beanPhase(batch: batch, todayEpochDay: jan25)
        #expect(phaseJan25.phase == .peak)
        #expect(phaseJan25.daysSinceRoast == 15)
        #expect(phaseJan25.accumulatedFrozenDays == 9)
        #expect(phaseJan25.isFreezePaused == false)

        // Second freeze/unfreeze cycle: freeze Jan 26 -> unfreeze Feb 05 (+10 days -> total 19 frozen days).
        let freeze2Day = try #require(BeanCalendarDay.parseISO("2027-01-26"))
        let unfreeze2Day = try #require(BeanCalendarDay.parseISO("2027-02-05"))
        try await reloaded.freezeBatch(batchId: "batch-1", onEpochDay: freeze2Day, updatedAtMs: t0 + 4_000)
        // While frozen on Feb 05, paused at 25 - 9 = 16 effective days.
        let phaseFrozen2 = await reloaded.beanPhase(batch: batch, todayEpochDay: unfreeze2Day)
        #expect(phaseFrozen2.phase == .frozen)
        #expect(phaseFrozen2.daysSinceRoast == 16)
        #expect(phaseFrozen2.isFreezePaused == true)

        try await reloaded.unfreezeBatch(batchId: "batch-1", onEpochDay: unfreeze2Day, updatedAtMs: t0 + 5_000)
        #expect(await reloaded.batchMetadataOf("batch-1").accumulatedFrozenDays == 19)

        // On Feb 10 (40 calendar days since roast): 40 - 19 = 21 effective days (still PEAK, not DECLINE!).
        let feb10 = try #require(BeanCalendarDay.parseISO("2027-02-10"))
        let phaseFeb10 = await reloaded.beanPhase(batch: batch, todayEpochDay: feb10)
        #expect(phaseFeb10.phase == .peak)
        #expect(phaseFeb10.daysSinceRoast == 21)

        // Pre-roast freeze clamping: frozen before roast date clamps effectiveDays to 0 (never negative).
        let futureRoast = try #require(BeanCalendarDay.parseISO("2027-01-10"))
        let preRoastBatch = BeanBatch(
            id: "batch-preroast",
            bean: Bean(id: "bean-1", name: "Ethiopia Yirgacheffe"),
            initialMg: 150_000,
            roastedOnEpochDay: futureRoast
        )
        let jan05 = try #require(BeanCalendarDay.parseISO("2027-01-05"))
        let jan08 = try #require(BeanCalendarDay.parseISO("2027-01-08"))
        let jan11 = try #require(BeanCalendarDay.parseISO("2027-01-11"))
        try await reloaded.freezeBatch(batchId: "batch-preroast", onEpochDay: jan05, updatedAtMs: t0 + 6_000)
        let phasePreRoastFrozen = await reloaded.beanPhase(batch: preRoastBatch, todayEpochDay: jan11)
        #expect(phasePreRoastFrozen.phase == .frozen)
        #expect(phasePreRoastFrozen.daysSinceRoast == 0)

        try await reloaded.unfreezeBatch(batchId: "batch-preroast", onEpochDay: jan08, updatedAtMs: t0 + 7_000)
        // Jan 11 is 1 day after roast, minus 3 accumulated frozen days -> clamped to 0 (RESTING).
        let phasePreRoastUnfrozen = await reloaded.beanPhase(batch: preRoastBatch, todayEpochDay: jan11)
        #expect(phasePreRoastUnfrozen.phase == .resting)
        #expect(phasePreRoastUnfrozen.daysSinceRoast == 0)

        // Clearing freeze fields downgrades back to v3 cleanly.
        try await reloaded.applyFreezeState(
            batchId: "batch-1",
            storageStatus: BeanMetadataStore.statusStock,
            frozenSinceISO: nil,
            accumulatedFrozenDays: 0,
            freezeStateUpdatedAtMs: t0 + 8_000
        )
        try await reloaded.applyFreezeState(
            batchId: "batch-preroast",
            storageStatus: BeanMetadataStore.statusStock,
            frozenSinceISO: nil,
            accumulatedFrozenDays: 0,
            freezeStateUpdatedAtMs: t0 + 8_000
        )
        let downgradedJSON = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(downgradedJSON.contains(#""schema":3"#))
    }

    // MARK: - Task 2.2: Golden Fixture Two-Device Merge in BOTH Iteration Orders

    @Test("task2_2_goldenFixtureConverges100PercentInBothPeerOrders")
    func task2_2_goldenFixtureConverges100PercentInBothPeerOrders() throws {
        let data = try Data(contentsOf: goldenFixtureURL())
        let fixture = try JSONDecoder().decode(GoldenFixture.self, from: data)
        #expect(fixture.format == CoffeeHubSyncSpec.format)
        #expect(fixture.schemaVersion == CoffeeHubSyncSpec.schemaVersion)

        let beanHub = try #require(fixture.devices["beanhub-iphone01"])
        let openHoyi = try #require(fixture.devices["openhoyi-ipad01"])

        let orders: [[GoldenFixture.DeviceBundle]] = [
            [beanHub, openHoyi],
            [openHoyi, beanHub],
        ]

        for order in orders {
            let mergedLots = CoffeeHubSyncMerge.mergeBeanLots(order.map(\.beans))
            let mergedLedger = CoffeeHubSyncMerge.mergeLedger(order.map(\.ledger))
            let mergedMeasurements = CoffeeHubSyncMerge.mergeMeasurements(order.map(\.measurements))
            let mergedRoasts = CoffeeHubSyncMerge.mergeRoasts(order.map(\.roasts))
            let mergedOverlays = CoffeeHubSyncMerge.mergeBrewOverlays(order.map(\.brewOverlays))
            let mergedProfiles = CoffeeHubSyncMerge.mergeAiProfiles(order.map(\.aiProfiles))
            let compatAgtron = CoffeeHubSyncMerge.openHoyiCompatAgtronByLot(from: mergedMeasurements)
            let visibleBrews = CoffeeHubSyncMerge.visibleBrewIds(
                brews: fixture.immutableBrews,
                overlays: mergedOverlays
            )

            #expect(mergedLots == fixture.expectedMerged.beans)
            #expect(mergedLedger.events == fixture.expectedMerged.ledgerEvents)
            #expect(mergedLedger.remainingMassMgByLot == fixture.expectedMerged.remainingMassMgByLot)
            #expect(mergedMeasurements == fixture.expectedMerged.measurements)
            #expect(compatAgtron == fixture.expectedMerged.openHoyiCompatAgtronByLot)
            #expect(mergedRoasts == fixture.expectedMerged.roasts)
            #expect(mergedOverlays == fixture.expectedMerged.brewOverlays)
            #expect(visibleBrews == fixture.expectedMerged.visibleBrewIds)
            #expect(mergedProfiles == fixture.expectedMerged.aiProfiles)

            // Verify derived RoastSee Fusion & Kaffelogic Nano 7 metrics.
            let m0 = try #require(mergedMeasurements.first { $0.id == "meas-roastsee-01" })
            #expect(abs((m0.deltaAgtron ?? 0) - 9.5) < 0.0001)
            #expect(m0.openHoyiCompatAgtron == 78)

            let r0 = try #require(mergedRoasts.first { $0.id == "roast-nano7-01" })
            #expect(abs((r0.weightLossPct ?? 0) - 13.0) < 0.0001)
            #expect(abs((r0.dtrPct ?? 0) - 15.0) < 0.0001)

            // Verify effective aging check on 2027-01-25.
            for (lotId, expectedAging) in fixture.expectedMerged.effectiveAgingCheck.byLot {
                let lot = try #require(mergedLots.first { $0.id == lotId })
                let evaluated = try #require(
                    lot.evaluateAging(onDayISO: fixture.expectedMerged.effectiveAgingCheck.onDayISO)
                )
                #expect(evaluated == expectedAging)
            }
        }
    }

    // MARK: - Task 2.2: StorageSandbox, AppBackupSpec & CoffeeHubLabRoastCacheStore

    @Test("task2_2_coffeeHubCacheDirectoryIsPrivateBackupExcludedAnd23GroupBackupUntouched")
    func task2_2_coffeeHubCacheDirectoryIsPrivateBackupExcludedAnd23GroupBackupUntouched() async throws {
        let base = try makeTempDir(prefix: "coffeehub-sandbox")
        defer { try? FileManager.default.removeItem(at: base) }

        let live = StorageSandbox(mode: .live, baseDirectory: base)
        try live.prepareDirectories()

        #expect(live.coffeeHubCacheDirectory == live.rootDirectory.appendingPathComponent("coffeehub_cache", isDirectory: true))
        #expect(live.allSubdirectories.contains(live.coffeeHubCacheDirectory))

        var st = stat()
        #expect(lstat(live.coffeeHubCacheDirectory.path, &st) == 0)
        #expect((st.st_mode & S_IFMT) == S_IFDIR)
        #expect((st.st_mode & 0o777) == 0o700)
        #expect(try live.coffeeHubCacheDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        #expect(AppBackupSpec.allPreferences.count == 23)
        #expect(AppBackupSpec.excludedArtifacts.contains("coffeehub_cache/"))
        #expect(AppBackupSpec.isAllowedArchivePath("coffeehub_cache/lab_roast_cache_v1.json") == false)

        // Verify cache store roundtrip and beanId/batchId lookup.
        let cacheStore = try CoffeeHubLabRoastCacheStore(sandbox: live)
        let meas = CoffeeHubBeanLabMeasurement(
            id: "meas-1",
            beanLotId: "lot-eth-yirg",
            measuredAtMs: 1_798_805_000_000,
            wholeBeanAgtron: 68.4,
            groundAgtron: 77.9,
            moisturePct: 10.8,
            densityGramsPerLiter: 712.0,
            waterActivity: 0.54,
            updatedAtMs: 1_798_805_000_000
        )
        let deletedMeas = CoffeeHubBeanLabMeasurement(
            id: "meas-del",
            beanLotId: "lot-eth-yirg",
            measuredAtMs: 1_798_809_000_000,
            groundAgtron: 60.0,
            updatedAtMs: 1_798_809_000_000,
            deletedAtMs: 1_798_809_500_000
        )
        let roast = CoffeeHubRoastRecord(
            id: "roast-1",
            beanLotId: "lot-eth-yirg",
            profileName: "Nano7-Light",
            roastedAtMs: 1_798_780_000_000,
            greenWeightMg: 120_000,
            roastedWeightMg: 104_400,
            totalDurationSec: 540,
            developmentTimeSec: 81,
            updatedAtMs: 1_798_785_000_000
        )
        try await cacheStore.replaceSnapshot(CoffeeHubLabRoastCacheSnapshot(
            updatedAtMs: 1_799_000_000_000,
            lotsByBatchId: [
                "lot-eth-yirg": CoffeeHubSyncedLotMetadata(lotId: "lot-eth-yirg", openHoyiBeanId: "bean-eth-yirg"),
            ],
            measurementsById: [meas.id: meas, deletedMeas.id: deletedMeas],
            roastsById: [roast.id: roast]
        ))

        let reloaded = try CoffeeHubLabRoastCacheStore(sandbox: live)
        #expect(await reloaded.latestMeasurement(forBatchId: "lot-eth-yirg")?.id == "meas-1")
        #expect(await reloaded.latestMeasurement(forBeanId: "bean-eth-yirg")?.id == "meas-1")
        #expect(await reloaded.openHoyiCompatAgtron(forBeanId: "bean-eth-yirg") == 78)
        #expect(await reloaded.latestRoast(forBeanId: "bean-eth-yirg")?.id == "roast-1")
    }

    // MARK: - Task 2.2: NativeUbiquityContainerAccess & Generation-Guarded Observer

    @Test("task2_2_nativeUbiquityAccessRejectsPlaceholdersAndDocumentsScopeAndGuardsObserverStop")
    func task2_2_nativeUbiquityAccessRejectsPlaceholdersAndDocumentsScopeAndGuardsObserverStop() throws {
        // Placeholder identifiers always resolve unavailable.
        let placeholderAvail = NativeUbiquityContainerAccess.resolveAvailability(
            explicitIdentifier: "iCloud.com.example.coffeehub",
            ubiquityURLResolver: { _ in URL(fileURLWithPath: "/tmp/should-not-use") }
        )
        #expect(placeholderAvail.isPlaceholderConfiguration == true)
        #expect(placeholderAvail.isAvailable == false)
        #expect(placeholderAvail.containerRootURL == nil)

        let unresolvedVar = NativeUbiquityContainerAccess.resolveAvailability(
            explicitIdentifier: "$(OPENHOYI_SHARED_ICLOUD_CONTAINER)",
            ubiquityURLResolver: { _ in URL(fileURLWithPath: "/tmp/should-not-use") }
        )
        #expect(unresolvedVar.isAvailable == false)

        // Valid identifier resolves private container root (never Documents/).
        let fakeRoot = try makeTempDir(prefix: "fake-ubiquity-root")
        defer { try? FileManager.default.removeItem(at: fakeRoot) }
        let liveAvail = NativeUbiquityContainerAccess.resolveAvailability(
            explicitIdentifier: "iCloud.org.openhoyi.shared",
            ubiquityURLResolver: { _ in fakeRoot }
        )
        #expect(liveAvail.isAvailable == true)
        #expect(liveAvail.containerRootURL == fakeRoot.standardizedFileURL)
        #expect(liveAvail.coffeeHubV1RootURL?.path.hasSuffix("/coffee-hub/v1") == true)
        #expect(liveAvail.coffeeHubV1RootURL?.path.contains("/Documents/") == false)
        #expect(liveAvail.openHoyiV1RootURL?.path.hasSuffix("/openhoyi/v1") == true)

        // NativeUbiquityContainerTransport rejects any Documents/ root.
        let documentsURL = fakeRoot.appendingPathComponent("Documents", isDirectory: true)
        #expect(throws: CoffeeHubBridgeError.self) {
            _ = try NativeUbiquityContainerTransport(
                containerIdentifier: "iCloud.org.openhoyi.shared",
                containerRootURL: documentsURL
            )
        }

        // Metadata observer restricts scope strictly to NSMetadataQueryUbiquitousDataScope and guards stop().
        #expect(NativeUbiquityContainerAccess.requiredMetadataSearchScopes == [NSMetadataQueryUbiquitousDataScope])
        let observer = NativeUbiquityMetadataObserver()
        #expect(observer.searchScopes == [NSMetadataQueryUbiquitousDataScope])

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var value = 0
            func inc() { lock.lock(); value += 1; lock.unlock() }
        }
        let counter = Counter()
        let gen1 = observer.start { counter.inc() }
        #expect(observer.deliverChangeIfCurrent(generation: gen1) == true)
        #expect(counter.value == 1)

        observer.stop()
        #expect(observer.active == false)
        #expect(observer.deliverChangeIfCurrent(generation: gen1) == false)
        #expect(counter.value == 1)
    }

    // MARK: - Task 2.2: End-to-End Bridge Sync, First-Sync Dedupe, Settled Brews, Quarantine & Signals

    @Test("task2_2_bridgeEngineProjectsGoldenPeerDataAndRotatesAiProfileSignalsOnce")
    func task2_2_bridgeEngineProjectsGoldenPeerDataAndRotatesAiProfileSignalsOnce() async throws {
        let workDir = try makeTempDir(prefix: "bridge-e2e")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let containerRoot = workDir.appendingPathComponent("container", isDirectory: true)
        let sandboxBase = workDir.appendingPathComponent("sandbox", isDirectory: true)
        try FileManager.default.createDirectory(at: containerRoot, withIntermediateDirectories: true)
        let sandbox = StorageSandbox(mode: .live, baseDirectory: sandboxBase)
        try sandbox.prepareDirectories()

        // Seed remote beanhub-iphone01 directly from canonical golden fixture.
        let fixtureData = try Data(contentsOf: goldenFixtureURL())
        let fixture = try JSONDecoder().decode(GoldenFixture.self, from: fixtureData)
        let beanHub = try #require(fixture.devices["beanhub-iphone01"])

        let transport = LocalDirectoryCoffeeHubTransport(rootURL: containerRoot)
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(CoffeeHubManifest(updatedAtMs: 1_799_600_000_000, updatedByDeviceId: "beanhub-iphone01"), pretty: true),
            relativePath: "coffee-hub/v1/manifest.json"
        )
        try await transport.writeFileAtomic(try CoffeeHubSyncSpec.canonicalEncodedData(beanHub.beans, pretty: true), relativePath: "coffee-hub/v1/devices/beanhub-iphone01/beans.json")
        try await transport.writeFileAtomic(try CoffeeHubSyncSpec.canonicalEncodedData(beanHub.ledger, pretty: true), relativePath: "coffee-hub/v1/devices/beanhub-iphone01/ledger.json")
        try await transport.writeFileAtomic(try CoffeeHubSyncSpec.canonicalEncodedData(beanHub.measurements, pretty: true), relativePath: "coffee-hub/v1/devices/beanhub-iphone01/measurements.json")
        try await transport.writeFileAtomic(try CoffeeHubSyncSpec.canonicalEncodedData(beanHub.roasts, pretty: true), relativePath: "coffee-hub/v1/devices/beanhub-iphone01/roasts.json")
        try await transport.writeFileAtomic(try CoffeeHubSyncSpec.canonicalEncodedData(beanHub.brewOverlays, pretty: true), relativePath: "coffee-hub/v1/devices/beanhub-iphone01/brew_overlays.json")
        try await transport.writeFileAtomic(try CoffeeHubSyncSpec.canonicalEncodedData(beanHub.aiProfiles, pretty: true), relativePath: "coffee-hub/v1/devices/beanhub-iphone01/ai_profiles.json")
        for brew in fixture.immutableBrews {
            _ = try await transport.writeFileIfMissing(
                try CoffeeHubSyncSpec.canonicalEncodedData(brew, pretty: true),
                relativePath: "coffee-hub/v1/brews/\(brew.brewId).json"
            )
        }

        // Seed OpenHOYI local AI profile with older keyRevision to verify change signal detection.
        let localProfileBridge = RecordingAiProfileBridge(exported: [
            CoffeeHubSharedAiProviderProfile(
                id: "gemini-vision-main",
                name: "Google Gemini Vision",
                protocolKind: "gemini_native",
                baseURL: "https://generativelanguage.googleapis.com",
                modelId: "gemini-2.5-flash",
                supportsVision: true,
                supportsReasoningEffort: true,
                keyRevision: "rev-gem-0000",
                keyUpdatedAtMs: 1_798_000_000_000,
                updatedAtMs: 1_798_000_000_000
            ),
        ])

        let engine = CoffeeHubBridgeEngine(
            sandbox: sandbox,
            deviceId: "openhoyi-ipad01",
            transport: transport,
            aiProfileBridge: localProfileBridge,
            nowMs: { 1_799_601_000_000 }
        )

        let outcome1 = try await engine.synchronize()
        #expect(outcome1.peerDeviceCount == 1)
        #expect(outcome1.lotsMerged == 3)
        #expect(outcome1.measurementsMerged == 2)
        #expect(outcome1.roastsMerged == 1)
        #expect(outcome1.quarantinedPeers.isEmpty)
        #expect(outcome1.localChangesApplied == true)

        // Verify remote AI profile signal emitted for changed keyRevision on gemini-vision-main.
        let gemSignal = try #require(outcome1.remoteAiProfileChanges.first { $0.profileId == "gemini-vision-main" })
        #expect(gemSignal.keyRevisionChanged == true)
        #expect(gemSignal.previousKeyRevision == "rev-gem-0000")
        #expect(gemSignal.newKeyRevision == "rev-gem-0001")
        let bridgeSignals1 = await localProfileBridge.takeSignals()
        #expect(bridgeSignals1.contains(where: { $0.profileId == "gemini-vision-main" && $0.keyRevisionChanged }))

        // Verify local OpenHOYI stores received projected beans, balances, freeze state, soft delete, and RoastSee Agtron!
        // Note: beanhub-iphone01 alone holds +104400 - 110000 (clamped to 0) + 15000 (brew-revert:brew-zero-01) = 15000 mg
        // until openhoyi-ipad01's matching -15000 brew-dose:brew-zero-01 is also present.
        let invStore = try BeanInventoryStore(sandbox: sandbox)
        #expect(await invStore.batch(id: "lot-eth-yirg")?.balanceMg == 164_000)
        #expect(await invStore.batch(id: "lot-home-roast-01")?.balanceMg == 15_000)
        #expect(await invStore.batch(id: "lot-eth-yirg")?.batch.bean.id == "bean-eth-yirg")

        // Adding openhoyi's same-ms -15000 brew-dose:brew-zero-01 converges lot-home-roast-01 to exact 0 mg!
        _ = try await invStore.consume(
            eventId: "brew-dose:brew-zero-01",
            batchId: "lot-home-roast-01",
            amountMg: 15_000,
            occurredAtEpochMs: 1_799_590_000_000
        )
        _ = try await engine.synchronize()
        let invStoreAfter = try BeanInventoryStore(sandbox: sandbox)
        #expect(await invStoreAfter.batch(id: "lot-home-roast-01")?.balanceMg == 0)

        let metaStore = try BeanMetadataStore(sandbox: sandbox)
        #expect(await metaStore.metadataOf("bean-eth-yirg").agtron == 78)
        #expect(await metaStore.batchMetadataOf("lot-eth-yirg").storageStatus == BeanMetadataStore.statusFrozen)
        #expect(await metaStore.batchMetadataOf("lot-eth-yirg").frozenSinceISO == "2027-01-11")
        #expect(await metaStore.batchMetadataOf("lot-eth-yirg").lotCode == "ETH-2027-01A")
        #expect(await metaStore.isDeleted("lot-panama-deleted") == true)

        let cacheStore = try CoffeeHubLabRoastCacheStore(sandbox: sandbox)
        #expect(await cacheStore.latestMeasurement(forBeanId: "bean-eth-yirg")?.id == "meas-roastsee-01")
        #expect(await cacheStore.latestRoast(forBatchId: "lot-home-roast-01")?.id == "roast-nano7-01")

        // Second sync with zero changes must emit ZERO duplicate AI profile change signals!
        let outcome2 = try await engine.synchronize()
        #expect(outcome2.remoteAiProfileChanges.isEmpty)
        #expect(await localProfileBridge.takeSignals().isEmpty)
    }

    @Test("task2_2_firstSyncLegacyBeanShelfLinkDeduplicatesWithoutDoubleInitOrDoubleDeduct")
    func task2_2_firstSyncLegacyBeanShelfLinkDeduplicatesWithoutDoubleInitOrDoubleDeduct() async throws {
        let workDir = try makeTempDir(prefix: "bridge-dedupe")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let containerRoot = workDir.appendingPathComponent("container", isDirectory: true)
        let sandbox = StorageSandbox(mode: .live, baseDirectory: workDir.appendingPathComponent("sandbox", isDirectory: true))
        try sandbox.prepareDirectories()

        let t0: Int64 = 1_799_000_000_000
        // Local OpenHOYI has batch-local-99 linked via BeanSyncLinkStore `bs:legacy-42`, with 200g init - 18g shot-1.
        let inv = try BeanInventoryStore(sandbox: sandbox, clock: { t0 })
        let batch = BeanBatch(id: "batch-local-99", bean: Bean(id: "bean-local-99", name: "Kenya AA"), initialMg: 200_000)
        _ = try await inv.addBatch(eventId: "local-add-99", batch: batch, occurredAtEpochMs: t0)
        _ = try await inv.consume(eventId: "shot-dose:shot-dup-1", batchId: "batch-local-99", amountMg: 18_000, occurredAtEpochMs: t0 + 10_000)

        let links = try BeanSyncLinkStore(sandbox: sandbox)
        try await links.upsertLink(BeanSyncLink(
            linkId: "bs:legacy-42",
            localBeanId: "bean-local-99",
            localBatchId: "batch-local-99",
            externalBeanId: "legacy-42",
            peerId: "beanshelf-1",
            linkedAtMs: t0
        ))

        // Remote BeanHub already migrated legacy-42 into `lot-remote-42` with legacy-bs:legacy-42:init (+200g) & shot-dose:shot-dup-1 (-18g).
        let transport = LocalDirectoryCoffeeHubTransport(rootURL: containerRoot)
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(CoffeeHubManifest(updatedAtMs: t0, updatedByDeviceId: "beanhub-01"), pretty: true),
            relativePath: "coffee-hub/v1/manifest.json"
        )
        let remoteBeans = CoffeeHubBeansDeviceDocument(
            deviceId: "beanhub-01",
            updatedAtMs: t0 + 20_000,
            lots: [
                CoffeeHubBeanLot(
                    id: "lot-remote-42",
                    name: "Kenya AA",
                    initialMassMg: 200_000,
                    legacyBeanShelfId: "legacy-42",
                    fieldUpdatedAtMs: ["name": t0, "legacyBeanShelfId": t0],
                    createdAtMs: t0
                ),
            ]
        )
        let remoteLedger = CoffeeHubLedgerDeviceDocument(
            deviceId: "beanhub-01",
            updatedAtMs: t0 + 20_000,
            events: [
                CoffeeHubInventoryLedgerEvent(eventId: "legacy-bs:legacy-42:init", beanLotId: "lot-remote-42", deltaMg: 200_000, kind: "initial", occurredAtMs: t0, originApp: "beanhub"),
                CoffeeHubInventoryLedgerEvent(eventId: "shot-dose:shot-dup-1", beanLotId: "lot-remote-42", deltaMg: -18_000, kind: "brew_deduction", occurredAtMs: t0 + 10_000, originApp: "openhoyi", relatedBrewId: "shot-dup-1"),
            ]
        )
        try await transport.writeFileAtomic(try CoffeeHubSyncSpec.canonicalEncodedData(remoteBeans, pretty: true), relativePath: "coffee-hub/v1/devices/beanhub-01/beans.json")
        try await transport.writeFileAtomic(try CoffeeHubSyncSpec.canonicalEncodedData(remoteLedger, pretty: true), relativePath: "coffee-hub/v1/devices/beanhub-01/ledger.json")

        let engine = CoffeeHubBridgeEngine(
            sandbox: sandbox,
            deviceId: "openhoyi-01",
            transport: transport,
            nowMs: { t0 + 30_000 }
        )
        let outcome = try await engine.synchronize()
        #expect(outcome.lotsMerged == 1)
        #expect(outcome.ledgerEventsMerged == 2) // NO duplicate init, NO duplicate deduction!

        let reloadedInv = try BeanInventoryStore(sandbox: sandbox)
        let mergedBalance = await reloadedInv.batch(id: "lot-remote-42")?.balanceMg
        #expect(mergedBalance == 182_000) // Exact 200g - 18g, NOT 382g and NOT 164g!
    }

    @Test("task2_2_writeOnceSettledBrewsOnlyAndMutableBrewOverlaysAndDeletion")
    func task2_2_writeOnceSettledBrewsOnlyAndMutableBrewOverlaysAndDeletion() async throws {
        let workDir = try makeTempDir(prefix: "bridge-brews")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let containerRoot = workDir.appendingPathComponent("container", isDirectory: true)
        let sandbox = StorageSandbox(mode: .live, baseDirectory: workDir.appendingPathComponent("sandbox", isDirectory: true))
        try sandbox.prepareDirectories()

        let nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
        let history = try ShotHistoryStore(sandbox: sandbox, nowMs: { nowMs })
        _ = try await history.restore(ShotHistoryEntry(
            id: "shot-settled-1",
            curveId: "factory-v3-001",
            startedAtMs: nowMs - 60_000,
            endedAtMs: nowMs - 29_000,
            elapsedMs: 31_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3820,
            slot: 1,
            observedRunning: true
        ))
        _ = try await history.restore(ShotHistoryEntry(
            id: "shot-dripping-2",
            curveId: "factory-v3-001",
            startedAtMs: nowMs - 20_000,
            endedAtMs: nowMs - 2_000,
            elapsedMs: 18_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3600,
            slot: 2,
            observedRunning: true
        ))

        let journal = try BrewJournalStore(sandbox: sandbox)
        let settledObs = BrewJournalObservation(id: "shot-settled-1", curveId: "factory-v3-001", startedAtMs: nowMs - 60_000, endedAtMs: nowMs - 29_000, elapsedMs: 31_000, status: .ended, reason: "TARGET_WEIGHT", weightHundredthsGram: 3820, slot: 1)
        try await journal.observe(settledObs)
        try await journal.edit(id: "shot-settled-1", notes: BrewJournalNotes(doseMg: 18_000, grind: "14.5", curveExpectation: "9-6 bar lever", taste: "Sweet peach", rating: 5, notesUpdatedAtMs: nowMs - 25_000))

        let reviews = ShotReviewAttemptsStore(sandbox: sandbox)
        await reviews.publishRetained(["shot-settled-1"])
        #expect(await reviews.reserve(shotId: "shot-settled-1") == true)
        let validReview = try ShotReviewAttemptsStore.validateThreeSlotReview(
            good: "前段压力建立均匀。",
            deviation: "尾段略快。",
            nextCup: "研磨细半格。"
        )
        try await reviews.finish(shotId: "shot-settled-1", result: ShotReviewResult(status: .ready, text: validReview))

        let transport = LocalDirectoryCoffeeHubTransport(rootURL: containerRoot)
        let engine = CoffeeHubBridgeEngine(sandbox: sandbox, deviceId: "openhoyi-01", transport: transport, nowMs: { nowMs })

        // shot-dripping-2 is marked unsettled (pending PostStopDripObserver) -> MUST NOT be written to brews/!
        let outcome1 = try await engine.synchronize(unsettledShotIds: ["shot-dripping-2"])
        #expect(outcome1.brewsPublished == 1)
        #expect(try await transport.fileExistsOrPlaceholder(relativePath: "coffee-hub/v1/brews/shot-settled-1.json") == true)
        #expect(try await transport.fileExistsOrPlaceholder(relativePath: "coffee-hub/v1/brews/shot-dripping-2.json") == false)

        // Verify immutable brew record carries settled yield 38.2g = 38200 mg.
        let shardOutcome = try await transport.readFile(relativePath: "coffee-hub/v1/brews/shot-settled-1.json", maxBytes: 1_000_000)
        guard case .data(let shardBytes1) = shardOutcome else {
            Issue.record("Expected shot-settled-1.json bytes")
            return
        }
        let decodedBrew = try JSONDecoder().decode(CoffeeHubBrewRecord.self, from: shardBytes1)
        #expect(decodedBrew.initialYieldMg == 38_200)
        #expect(decodedBrew.openHoyiSummary?.slotLabel == "M1")

        // Mutate local weight afterwards and re-sync: write-once brews/shot-settled-1.json MUST NOT be overwritten!
        try await history.updateFinalWeight(id: "shot-settled-1", weightHundredthsGram: 4000)
        // Now shot-dripping-2 settles with 37.5g!
        try await history.updateFinalWeight(id: "shot-dripping-2", weightHundredthsGram: 3750)
        let outcome2 = try await engine.synchronize(unsettledShotIds: [])
        #expect(outcome2.brewsPublished == 1) // Only shot-dripping-2 newly published!

        let shardOutcomeAfter = try await transport.readFile(relativePath: "coffee-hub/v1/brews/shot-settled-1.json", maxBytes: 1_000_000)
        guard case .data(let shardBytes2) = shardOutcomeAfter else {
            Issue.record("Expected shot-settled-1.json bytes")
            return
        }
        #expect(shardBytes2 == shardBytes1) // Byte-identical write-once immutability!

        // Peer deletes shot-settled-1 via brew_overlays.json -> removed locally and emitted in deletedBrewTombstones!
        let peerDeleteOverlay = CoffeeHubBrewOverlaysDeviceDocument(
            deviceId: "beanhub-01",
            updatedAtMs: nowMs + 5_000,
            overlays: [
                CoffeeHubBrewOverlay(
                    brewId: "shot-settled-1",
                    brewDeletedAtMs: nowMs + 5_000,
                    fieldUpdatedAtMs: ["brewDeletedAtMs": nowMs + 5_000]
                ),
            ]
        )
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(peerDeleteOverlay, pretty: true),
            relativePath: "coffee-hub/v1/devices/beanhub-01/brew_overlays.json"
        )

        let outcome3 = try await engine.synchronize()
        #expect(outcome3.deletedBrewTombstones.contains(where: { $0.id == "shot-settled-1" }))
        let reloadedJournal = try BrewJournalStore(sandbox: sandbox)
        #expect(await reloadedJournal.entries().first(where: { $0.observation.id == "shot-settled-1" }) == nil)
        let reloadedReviews = ShotReviewAttemptsStore(sandbox: sandbox)
        #expect(await reloadedReviews.read(shotId: "shot-settled-1") == nil)
    }

    @Test("task2_2_evictedManifestFailsClosedAndCorruptSymlinkSecretPeersQuarantinedAndPauseGates")
    func task2_2_evictedManifestFailsClosedAndCorruptSymlinkSecretPeersQuarantinedAndPauseGates() async throws {
        let workDir = try makeTempDir(prefix: "bridge-safety")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let containerRoot = workDir.appendingPathComponent("container", isDirectory: true)
        let liveSandbox = StorageSandbox(mode: .live, baseDirectory: workDir.appendingPathComponent("live", isDirectory: true))
        let mockSandbox = StorageSandbox(mode: .mock, baseDirectory: workDir.appendingPathComponent("mock", isDirectory: true))
        try liveSandbox.prepareDirectories()
        try mockSandbox.prepareDirectories()

        let baseTransport = LocalDirectoryCoffeeHubTransport(rootURL: containerRoot)

        // 1. Mock sandbox strictly refused.
        let mockEngine = CoffeeHubBridgeEngine(sandbox: mockSandbox, deviceId: "openhoyi-01", transport: baseTransport)
        await #expect(throws: CoffeeHubBridgeError.mockSandboxForbidden) {
            _ = try await mockEngine.synchronize()
        }

        // 2. Active/unsettled shot strictly refused.
        let liveEngine = CoffeeHubBridgeEngine(sandbox: liveSandbox, deviceId: "openhoyi-01", transport: baseTransport)
        await #expect(throws: CoffeeHubBridgeError.shotActiveOrUnsettled) {
            _ = try await liveEngine.synchronize(isShotActiveOrUnsettled: { true })
        }

        // 3. Evicted `.manifest.json.icloud` fails closed WITHOUT overwriting manifest.json!
        let coffeeHubDir = containerRoot.appendingPathComponent("coffee-hub/v1", isDirectory: true)
        try FileManager.default.createDirectory(at: coffeeHubDir, withIntermediateDirectories: true)
        let manifestPlaceholder = coffeeHubDir.appendingPathComponent(".manifest.json.icloud")
        try Data("evicted".utf8).write(to: manifestPlaceholder)

        let evictedDriver = MockEvictedDriver(downloadedNames: [])
        let evictedTransport = LocalDirectoryCoffeeHubTransport(
            rootURL: containerRoot,
            driver: evictedDriver,
            downloadTimeoutSeconds: 0.05
        )
        let evictedEngine = CoffeeHubBridgeEngine(sandbox: liveSandbox, deviceId: "openhoyi-01", transport: evictedTransport)
        await #expect(throws: CoffeeHubBridgeError.manifestEvictedPendingDownload) {
            _ = try await evictedEngine.synchronize()
        }
        #expect(!FileManager.default.fileExists(atPath: coffeeHubDir.appendingPathComponent("manifest.json").path))
        #expect(evictedDriver.downloadAttempts.contains("manifest.json"))

        // 4. Replace evicted placeholder with valid manifest and test peer quarantine (corrupt JSON, symlink, leaked API key).
        try FileManager.default.removeItem(at: manifestPlaceholder)
        try await baseTransport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(CoffeeHubManifest(updatedAtMs: 1_799_000_000_000, updatedByDeviceId: "good-peer"), pretty: true),
            relativePath: "coffee-hub/v1/manifest.json"
        )

        // Good peer with one valid lot.
        let goodBeans = CoffeeHubBeansDeviceDocument(
            deviceId: "good-peer",
            updatedAtMs: 1_799_000_000_000,
            lots: [CoffeeHubBeanLot(id: "lot-good", name: "Good Lot", initialMassMg: 250_000, createdAtMs: 1_799_000_000_000)]
        )
        try await baseTransport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(goodBeans, pretty: true),
            relativePath: "coffee-hub/v1/devices/good-peer/beans.json"
        )

        // Corrupt JSON peer.
        try await baseTransport.writeFileAtomic(
            Data("{not-valid-json".utf8),
            relativePath: "coffee-hub/v1/devices/corrupt-peer/beans.json"
        )

        // Secret-key-leaking peer in ai_profiles.json.
        let secretPayload = """
        {"format":"coffee-hub-sync","schemaVersion":1,"deviceId":"leaky-peer","updatedAtMs":1799000000000,"profiles":[{"id":"p1","name":"Bad","protocolKind":"openai_compatible","modelId":"gpt-4.1","apiKey":"sk-test-secret1234567890"}]}
        """
        try await baseTransport.writeFileAtomic(
            Data(secretPayload.utf8),
            relativePath: "coffee-hub/v1/devices/leaky-peer/ai_profiles.json"
        )

        // Symlink peer directory.
        let outsideDir = try makeTempDir(prefix: "outside-symlink-target")
        defer { try? FileManager.default.removeItem(at: outsideDir) }
        let devicesDir = coffeeHubDir.appendingPathComponent("devices", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            at: devicesDir.appendingPathComponent("symlink-peer"),
            withDestinationURL: outsideDir
        )

        let outcome = try await liveEngine.synchronize()
        #expect(outcome.lotsMerged == 1) // Good peer still converged!
        let reasons = Set(outcome.quarantinedPeers.map(\.reason))
        #expect(reasons.contains(.corruptJSON))
        #expect(reasons.contains(.forbiddenSecretMaterial))
        #expect(reasons.contains(.symlinkDetected))

        let invStore = try BeanInventoryStore(sandbox: liveSandbox)
        #expect(await invStore.batch(id: "lot-good")?.balanceMg == 250_000)
    }

    // MARK: - Task 2.3: Dual-Transport Authority Split (`CloudDriveSyncEngine`)

    @Test("task2_3_nativePrivateUbiquitySkips4SharedDomainsAndStripsProfilesWhileFolderBookmarkUnchanged")
    func task2_3_nativePrivateUbiquitySkips4SharedDomainsAndStripsProfilesWhileFolderBookmarkUnchanged() async throws {
        let workDir = try makeTempDir(prefix: "dual-transport")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let nativeRoot = workDir.appendingPathComponent("openhoyi-v1", isDirectory: true)
        let folderRoot = workDir.appendingPathComponent("manual-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: nativeRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderRoot, withIntermediateDirectories: true)

        let sandbox = StorageSandbox(mode: .live, baseDirectory: workDir.appendingPathComponent("sandbox", isDirectory: true))
        try sandbox.prepareDirectories()

        let nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)

        // Seed local custom curve (exclusive), bean + journal + review (shared), and AI payload containing both sessions + profiles.
        let curveStore = try CustomCurveStore(sandbox: sandbox)
        let curve = CustomCurveDocument(
            id: "draft-11111111-1111-4111-8111-111111111111",
            name: "Native Exclusive Curve",
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [CustomCurveDocument.Stage(target: 90, waterTenthsMl: 450)],
            totalWaterLimitMl: 45
        )
        try await curveStore.save(curve)

        let beanInv = try BeanInventoryStore(sandbox: sandbox, clock: { nowMs })
        _ = try await beanInv.addBatch(
            eventId: "init:batch-local",
            batch: BeanBatch(id: "batch-local", bean: Bean(id: "bean-local", name: "Local Bean"), initialMg: 200_000),
            occurredAtEpochMs: nowMs
        )

        let journal = try BrewJournalStore(sandbox: sandbox)
        try await journal.observe(BrewJournalObservation(
            id: "shot-a",
            curveId: curve.id,
            startedAtMs: nowMs - 60_000,
            endedAtMs: nowMs - 30_000,
            elapsedMs: 30_000,
            status: .ended
        ))

        let reviews = ShotReviewAttemptsStore(sandbox: sandbox)
        await reviews.publishRetained(["shot-a"])
        #expect(await reviews.reserve(shotId: "shot-a") == true)
        let reviewText = try ShotReviewAttemptsStore.validateThreeSlotReview(good: "好。", deviation: "偏快。", nextCup: "调细。")
        try await reviews.finish(shotId: "shot-a", result: ShotReviewResult(status: .ready, text: reviewText))

        let aiDocJSON = """
        {
          "activeProfileId": "custom-1",
          "activeProfileUpdatedAtMs": 1799000000000,
          "deviceId": "dev-native",
          "profileTombstones": [{"deletedAtMs": 1799000000000, "deletedByDeviceId": "dev-native", "id": "old-prof"}],
          "profiles": [{"profile":{"id":"custom-1"},"updatedAtMs":1799000000000,"updatedByDeviceId":"dev-native"}],
          "schemaVersion": 1,
          "sessionTombstones": [],
          "sessions": [{"slotKey":"custom-1::gpt-5"}],
          "shotReviewProfileId": "custom-1",
          "shotReviewProfileUpdatedAtMs": 1799000000000,
          "updatedAtMs": 1799000000000
        }
        """
        let aiBridge = StubPortableAiBridge(exportedPayload: Data(aiDocJSON.utf8))

        // 1. Sync in `.nativePrivateUbiquity` mode.
        let engine = CloudDriveSyncEngine(
            sandbox: sandbox,
            deviceId: "dev-native",
            aiBridge: aiBridge,
            nowMs: { nowMs }
        )

        // Strict pause during extraction/unsettled shot also applies in `.nativePrivateUbiquity` mode.
        await #expect(throws: CloudDriveSyncError.extractionActive) {
            _ = try await engine.synchronize(
                syncRootURL: nativeRoot,
                syncAppearanceAndWallpaper: false,
                isExtractionActive: { true },
                transportMode: .nativePrivateUbiquity
            )
        }

        // Plant stale peer `beans.json` with a resurrected bean & stale `ai_sessions.json` with profiles to prove they are IGNORED!
        let stalePeerDir = nativeRoot.appendingPathComponent("devices/peer-old", isDirectory: true)
        try FileManager.default.createDirectory(at: stalePeerDir, withIntermediateDirectories: true)
        let staleBeansDoc = SyncedBeansDeviceDocument(
            deviceId: "peer-old",
            updatedAtMs: nowMs + 10_000,
            events: [
                SyncedBeanEventRecord(
                    eventId: "init:stale-resurrected",
                    batchId: "stale-resurrected",
                    kind: .add,
                    deltaMg: 300_000,
                    occurredAtEpochMs: nowMs,
                    batch: SyncedBeanBatchPayload(id: "stale-resurrected", beanId: "stale-bean", beanName: "Stale Ghost Bean", initialMg: 300_000),
                    recordedByDeviceId: "peer-old"
                ),
            ]
        )
        try JSONEncoder().encode(staleBeansDoc).write(to: stalePeerDir.appendingPathComponent(CloudDriveSyncSpec.beansFileName))
        try Data(aiDocJSON.utf8).write(to: stalePeerDir.appendingPathComponent(CloudDriveSyncSpec.aiSessionsFileName))

        let nativeSummary = try await engine.synchronize(
            syncRootURL: nativeRoot,
            syncAppearanceAndWallpaper: false,
            transportMode: .nativePrivateUbiquity
        )
        #expect(nativeSummary.curvesMerged == 1)
        #expect(nativeSummary.beanEventsMerged == 0)
        #expect(nativeSummary.beanMetadataMerged == 0)
        #expect(nativeSummary.journalMerged == 0)
        #expect(nativeSummary.shotReviewsMerged == 0)
        #expect(nativeSummary.aiProfilesMerged == 0)
        #expect(nativeSummary.aiSessionsMerged >= 1)

        // Own device dir under openhoyi/v1 MUST NOT contain beans.json, journal.json, or shot_reviews.json!
        let ownNativeDir = nativeRoot.appendingPathComponent("devices/dev-native", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: ownNativeDir.appendingPathComponent(CloudDriveSyncSpec.curvesFileName).path))
        #expect(FileManager.default.fileExists(atPath: ownNativeDir.appendingPathComponent(CloudDriveSyncSpec.aiSessionsFileName).path))
        #expect(!FileManager.default.fileExists(atPath: ownNativeDir.appendingPathComponent(CloudDriveSyncSpec.beansFileName).path))
        #expect(!FileManager.default.fileExists(atPath: ownNativeDir.appendingPathComponent(CloudDriveSyncSpec.journalFileName).path))
        #expect(!FileManager.default.fileExists(atPath: ownNativeDir.appendingPathComponent(CloudDriveSyncSpec.shotReviewsFileName).path))

        // Exported ai_sessions.json MUST have stripped `profiles` and `profileTombstones` to []!
        let exportedAiBytes = try Data(contentsOf: ownNativeDir.appendingPathComponent(CloudDriveSyncSpec.aiSessionsFileName))
        let exportedAiObj = try #require(try JSONSerialization.jsonObject(with: exportedAiBytes) as? [String: Any])
        #expect((exportedAiObj["profiles"] as? [Any])?.isEmpty == true)
        #expect((exportedAiObj["profileTombstones"] as? [Any])?.isEmpty == true)
        #expect((exportedAiObj["sessions"] as? [Any])?.count == 1)

        // Imported payloads passed to aiBridge MUST ALSO have stripped peer profiles!
        let importedPayloads = await aiBridge.lastImportedPayloads
        #expect(importedPayloads.count == 2)
        for payload in importedPayloads {
            let obj = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
            #expect((obj["profiles"] as? [Any])?.isEmpty == true)
            #expect((obj["profileTombstones"] as? [Any])?.isEmpty == true)
        }

        // Stale peer bean MUST NOT have been imported into local BeanInventoryStore!
        let reloadedInv = try BeanInventoryStore(sandbox: sandbox)
        #expect(await reloadedInv.batch(id: "stale-resurrected") == nil)

        // 2. `.folderBookmark` (default zero-entitlement mode) keeps full-domain behavior 100% unchanged!
        let folderSummary = try await engine.synchronize(
            syncRootURL: folderRoot,
            syncAppearanceAndWallpaper: false,
            transportMode: .folderBookmark
        )
        #expect(folderSummary.beanEventsMerged == 1)
        #expect(folderSummary.journalMerged == 1)
        #expect(folderSummary.shotReviewsMerged == 1)
        #expect(folderSummary.aiProfilesMerged == 1)

        let ownFolderDir = folderRoot.appendingPathComponent("devices/dev-native", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: ownFolderDir.appendingPathComponent(CloudDriveSyncSpec.beansFileName).path))
        #expect(FileManager.default.fileExists(atPath: ownFolderDir.appendingPathComponent(CloudDriveSyncSpec.journalFileName).path))
        #expect(FileManager.default.fileExists(atPath: ownFolderDir.appendingPathComponent(CloudDriveSyncSpec.shotReviewsFileName).path))

        // Settings backward compatibility: old JSON without `transportMode` decodes to `.folderBookmark`.
        let legacySettingsJSON = #"{"enabled":true,"deviceId":"dev-1","syncAppearanceAndWallpaper":true,"lastOutcome":"none"}"#
        let decodedSettings = try JSONDecoder().decode(CloudDriveSyncSettings.self, from: Data(legacySettingsJSON.utf8))
        #expect(decodedSettings.transportMode == .folderBookmark)
    }

    // MARK: - Verifier #65 Regression Tests

    @Test("verifier_finding1_and_2_synthesizesCrossDeviceJournalAndEnforcesBeanNamePairOnOverride")
    func verifier_finding1_and_2_synthesizesCrossDeviceJournalAndEnforcesBeanNamePairOnOverride() async throws {
        let workDir = try makeTempDir(prefix: "verifier-journal-synth")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let containerRoot = workDir.appendingPathComponent("container", isDirectory: true)
        let sandbox = StorageSandbox(mode: .live, baseDirectory: workDir.appendingPathComponent("sandbox", isDirectory: true))
        try sandbox.prepareDirectories()

        let nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
        // Device B has shot-hist-only in ShotHistoryStore (no BrewJournalStore row yet!)
        let history = try ShotHistoryStore(sandbox: sandbox, nowMs: { nowMs })
        _ = try await history.restore(ShotHistoryEntry(
            id: "shot-hist-only",
            curveId: "factory-v3-001",
            startedAtMs: nowMs - 60_000,
            endedAtMs: nowMs - 30_000,
            elapsedMs: 30_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3600,
            slot: 1,
            observedRunning: true
        ))

        let transport = LocalDirectoryCoffeeHubTransport(rootURL: containerRoot)
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(CoffeeHubManifest(updatedAtMs: nowMs, updatedByDeviceId: "openhoyi-a"), pretty: true),
            relativePath: "coffee-hub/v1/manifest.json"
        )
        let peerBeans = CoffeeHubBeansDeviceDocument(
            deviceId: "openhoyi-a",
            updatedAtMs: nowMs,
            lots: [
                CoffeeHubBeanLot(
                    id: "lot-override-1",
                    openHoyiBeanId: "bean-override-1",
                    name: "Panama Geisha Override",
                    initialMassMg: 150_000,
                    fieldUpdatedAtMs: ["name": nowMs, "openHoyiBeanId": nowMs],
                    createdAtMs: nowMs
                ),
            ]
        )
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(peerBeans, pretty: true),
            relativePath: "coffee-hub/v1/devices/openhoyi-a/beans.json"
        )

        // Remote openhoyi brew that Device B doesn't even have in ShotHistoryStore yet + a non-openhoyi BeanHub V60 brew.
        let remoteOpenHoyiBrew = CoffeeHubBrewRecord(
            brewId: "shot-remote-oh",
            originApp: "openhoyi",
            brewMethod: "ESPRESSO",
            initialBeanLotId: "lot-override-1",
            beanNameSnapshot: "Panama Geisha Override",
            startedAtMs: nowMs - 120_000,
            durationMs: 28_500,
            initialDoseMg: 18_000,
            initialYieldMg: 38_000,
            initialGrindSetting: "13.2",
            recipeOrCurveName: "factory-v3-002",
            openHoyiSummary: CoffeeHubOpenHoyiBrewSummary(shotId: "shot-remote-oh", slotLabel: "M2", stopReason: "TARGET_WEIGHT")
        )
        let remoteBeanHubBrew = CoffeeHubBrewRecord(
            brewId: "brew-bh-v60",
            originApp: "beanhub",
            brewMethod: "POUR_OVER",
            initialBeanLotId: "lot-override-1",
            beanNameSnapshot: "Panama Geisha Override",
            startedAtMs: nowMs - 90_000
        )
        _ = try await transport.writeFileIfMissing(try CoffeeHubSyncSpec.canonicalEncodedData(remoteOpenHoyiBrew, pretty: true), relativePath: "coffee-hub/v1/brews/shot-remote-oh.json")
        _ = try await transport.writeFileIfMissing(try CoffeeHubSyncSpec.canonicalEncodedData(remoteBeanHubBrew, pretty: true), relativePath: "coffee-hub/v1/brews/brew-bh-v60.json")

        let peerOverlays = CoffeeHubBrewOverlaysDeviceDocument(
            deviceId: "openhoyi-a",
            updatedAtMs: nowMs,
            overlays: [
                CoffeeHubBrewOverlay(
                    brewId: "shot-hist-only",
                    beanLotIdOverride: "lot-override-1",
                    doseMgOverride: 18_500,
                    grindSettingOverride: "14.0",
                    rating: 5,
                    tasteNotes: "Jasmine & Bergamot",
                    nextAdjustment: "Keep grind",
                    curveExpectation: "9-6 bar lever",
                    fieldUpdatedAtMs: [
                        "beanLotIdOverride": nowMs,
                        "doseMgOverride": nowMs,
                        "grindSettingOverride": nowMs,
                        "rating": nowMs,
                        "tasteNotes": nowMs,
                        "nextAdjustment": nowMs,
                        "curveExpectation": nowMs,
                    ]
                ),
                CoffeeHubBrewOverlay(
                    brewId: "shot-remote-oh",
                    rating: 4,
                    tasteNotes: "Clean stone fruit",
                    fieldUpdatedAtMs: ["rating": nowMs, "tasteNotes": nowMs]
                ),
                CoffeeHubBrewOverlay(
                    brewId: "brew-bh-v60",
                    rating: 5,
                    tasteNotes: "Pour-over note",
                    fieldUpdatedAtMs: ["rating": nowMs, "tasteNotes": nowMs]
                ),
            ]
        )
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(peerOverlays, pretty: true),
            relativePath: "coffee-hub/v1/devices/openhoyi-a/brew_overlays.json"
        )

        let engine = CoffeeHubBridgeEngine(sandbox: sandbox, deviceId: "openhoyi-b", transport: transport, nowMs: { nowMs + 1_000 })
        _ = try await engine.synchronize()

        let journal = try BrewJournalStore(sandbox: sandbox)
        let entriesById = Dictionary(uniqueKeysWithValues: (await journal.entries()).map { ($0.observation.id, $0) })

        // 1. Shot present only in ShotHistoryStore synthesized into BrewJournalStore with full notes & valid beanId/beanName pair!
        let histEntry = try #require(entriesById["shot-hist-only"])
        #expect(histEntry.notes.beanId == "bean-override-1")
        #expect(histEntry.notes.beanName == "Panama Geisha Override")
        #expect(histEntry.notes.doseMg == 18_500)
        #expect(histEntry.notes.grind == "14.0")
        #expect(histEntry.notes.rating == 5)
        #expect(histEntry.notes.taste == "Jasmine & Bergamot")
        #expect(histEntry.notes.nextAdjustment == "Keep grind")
        #expect(histEntry.notes.curveExpectation == "9-6 bar lever")

        // 2. Remote OpenHOYI shot synthesized from immutable BrewRecord + overlay!
        let remoteEntry = try #require(entriesById["shot-remote-oh"])
        #expect(remoteEntry.observation.slot == 2)
        #expect(remoteEntry.notes.beanId == "bean-override-1")
        #expect(remoteEntry.notes.beanName == "Panama Geisha Override")
        #expect(remoteEntry.notes.rating == 4)
        #expect(remoteEntry.notes.taste == "Clean stone fruit")

        // 3. Non-OpenHOYI BeanHub pour-over is NOT spuriously inserted into OpenHOYI espresso BrewJournalStore.
        #expect(entriesById["brew-bh-v60"] == nil)
    }

    @Test("verifier_finding3_folderBookmarkBatchMetadataMergePreventsFreezeStateTearing")
    func verifier_finding3_folderBookmarkBatchMetadataMergePreventsFreezeStateTearing() {
        let t1: Int64 = 1_798_850_000_000
        let t2: Int64 = 1_799_540_000_000
        let t3: Int64 = 1_799_600_000_000

        // Device A unfroze at t2 -> STOCK, frozenSinceISO=nil, accumulatedFrozenDays=9.
        let metaA = BatchMetadata(
            storageStatus: BeanMetadataStore.statusStock,
            remark: "old remark",
            updatedAt: ["freezeState": t2, "storageStatus": t2, "remark": t1],
            frozenSinceISO: nil,
            accumulatedFrozenDays: 9
        )
        // Device B edited remark later at t3 while holding stale FROZEN tuple from t1.
        let metaB = BatchMetadata(
            archived: true,
            storageStatus: BeanMetadataStore.statusFrozen,
            remark: "newer remark from B",
            updatedAt: ["freezeState": t1, "storageStatus": t1, "remark": t3],
            frozenSinceISO: "2027-01-11",
            accumulatedFrozenDays: 0
        )

        let docA = SyncedBeansDeviceDocument(
            deviceId: "dev-a",
            updatedAtMs: t2,
            events: [],
            batchMetadata: [SyncedBatchMetadataRecord(batchId: "batch-1", metadata: SyncedBatchMetadataPayload(from: metaA), updatedAtMs: t2, updatedByDeviceId: "dev-a")]
        )
        let docB = SyncedBeansDeviceDocument(
            deviceId: "dev-b",
            updatedAtMs: t3,
            events: [],
            batchMetadata: [SyncedBatchMetadataRecord(batchId: "batch-1", metadata: SyncedBatchMetadataPayload(from: metaB), updatedAtMs: t3, updatedByDeviceId: "dev-b")]
        )

        for order in [[docA, docB], [docB, docA]] {
            let merged = CloudDriveSyncMerge.mergeBatchMetadata(order)
            let result = merged["batch-1"]
            #expect(result?.storageStatus == BeanMetadataStore.statusStock)
            #expect(result?.frozenSinceISO == nil)
            #expect(result?.accumulatedFrozenDays == 9)
            #expect(result?.remark == "newer remark from B")
            #expect(result?.updatedAt["freezeState"] == t2)
        }
    }

    @Test("verifier_finding4_deletedStubPreservesPeerFieldsOnResyncAndNeverClobbersSharedBeanMeta")
    func verifier_finding4_deletedStubPreservesPeerFieldsOnResyncAndNeverClobbersSharedBeanMeta() async throws {
        let workDir = try makeTempDir(prefix: "verifier-deleted-meta")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let containerRoot = workDir.appendingPathComponent("container", isDirectory: true)
        let sandbox = StorageSandbox(mode: .live, baseDirectory: workDir.appendingPathComponent("sandbox", isDirectory: true))
        try sandbox.prepareDirectories()

        let t0: Int64 = 1_798_700_000_000
        let t1: Int64 = 1_799_200_000_000
        let transport = LocalDirectoryCoffeeHubTransport(rootURL: containerRoot)
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(CoffeeHubManifest(updatedAtMs: t1, updatedByDeviceId: "beanhub-iphone01"), pretty: true),
            relativePath: "coffee-hub/v1/manifest.json"
        )

        // Two lots sharing `openHoyiBeanId = "bean-shared"`:
        // - `lot-a-active`: active, roaster="Active Roaster", rating=5
        // - `lot-z-deleted`: lexically GREATER id, soft-deleted, roaster="Old Deleted Roaster", rating=1
        // Plus `lot-panama-del` with no ledger events so OpenHOYI has no BeanInventory batch for it.
        let peerBeans = CoffeeHubBeansDeviceDocument(
            deviceId: "beanhub-iphone01",
            updatedAtMs: t1,
            lots: [
                CoffeeHubBeanLot(
                    id: "lot-a-active",
                    openHoyiBeanId: "bean-shared",
                    name: "Shared Active Bean",
                    roaster: "Active Roaster",
                    initialMassMg: 200_000,
                    rating: 5,
                    fieldUpdatedAtMs: ["name": t0, "roaster": t0, "rating": t0, "openHoyiBeanId": t0],
                    createdAtMs: t0
                ),
                CoffeeHubBeanLot(
                    id: "lot-z-deleted",
                    openHoyiBeanId: "bean-shared",
                    name: "Deleted Stale Batch",
                    roaster: "Old Deleted Roaster",
                    initialMassMg: 100_000,
                    rating: 1,
                    fieldUpdatedAtMs: ["name": t1, "roaster": t1, "rating": t1, "openHoyiBeanId": t0, "deletedAtMs": t1],
                    createdAtMs: t0,
                    deletedAtMs: t1
                ),
                CoffeeHubBeanLot(
                    id: "lot-panama-del",
                    name: "Panama Esmeralda Deleted",
                    roaster: "April",
                    initialMassMg: 100_000,
                    fieldUpdatedAtMs: ["name": t0, "roaster": t0, "initialMassMg": t0, "deletedAtMs": t1],
                    createdAtMs: t0,
                    deletedAtMs: t1
                ),
            ]
        )
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(peerBeans, pretty: true),
            relativePath: "coffee-hub/v1/devices/beanhub-iphone01/beans.json"
        )

        // Device ID `"openhoyi-ipad01"` > `"beanhub-iphone01"` (wins tie-breaks!).
        let engine = CoffeeHubBridgeEngine(sandbox: sandbox, deviceId: "openhoyi-ipad01", transport: transport, nowMs: { t1 + 10_000 })
        _ = try await engine.synchronize()
        // Sync #2 exercises re-emitting cached deleted lot `lot-panama-del`!
        _ = try await engine.synchronize()

        // Read back OpenHOYI's published `beans.json` and merge with BeanHub's: `lot-panama-del` MUST NOT be blanked out!
        guard case .data(let ohBytes) = try await transport.readFile(relativePath: "coffee-hub/v1/devices/openhoyi-ipad01/beans.json", maxBytes: 1_000_000) else {
            Issue.record("Missing openhoyi beans.json")
            return
        }
        let ohDoc = try JSONDecoder().decode(CoffeeHubBeansDeviceDocument.self, from: ohBytes)
        let merged = CoffeeHubSyncMerge.mergeBeanLots([peerBeans, ohDoc])
        let panama = try #require(merged.first { $0.id == "lot-panama-del" })
        #expect(panama.name == "Panama Esmeralda Deleted")
        #expect(panama.roaster == "April")
        #expect(panama.initialMassMg == 100_000)
        #expect(panama.deletedAtMs == t1)

        // Shared BeanMetadata for `"bean-shared"` MUST come from active `lot-a-active`, NEVER deleted `lot-z-deleted`!
        let metaStore = try BeanMetadataStore(sandbox: sandbox)
        let sharedMeta = await metaStore.metadataOf("bean-shared")
        #expect(sharedMeta.displayName == "Shared Active Bean")
        #expect(sharedMeta.roaster == "Active Roaster")
        #expect(sharedMeta.rating == 5)
    }

    @Test("verifier_finding5_placeholderParityAndOversizedLedgerNoteSanitization")
    func verifier_finding5_placeholderParityAndOversizedLedgerNoteSanitization() async throws {
        // Placeholder check parity with SharedAiKeychainAvailability.
        #expect(NativeUbiquityContainerAccess.isPlaceholderIdentifier("iCloud.com.yourteam.coffeehub") == true)
        #expect(NativeUbiquityContainerAccess.isPlaceholderIdentifier("YOUR_PERSONAL_TEAM_ID.coffeehub") == true)
        #expect(NativeUbiquityContainerAccess.isPlaceholderIdentifier("com.example") == true)
        #expect(NativeUbiquityContainerAccess.isPlaceholderIdentifier("no_dot_at_all") == true)
        #expect(NativeUbiquityContainerAccess.isPlaceholderIdentifier("iCloud.org.valid..double") == true)
        #expect(NativeUbiquityContainerAccess.isPlaceholderIdentifier("iCloud.org.openhoyi.shared") == false)

        // Oversized (> 4096 UTF-16) + control-char ledger adjust note must NOT abort sync.
        let workDir = try makeTempDir(prefix: "verifier-oversized-note")
        defer { try? FileManager.default.removeItem(at: workDir) }
        let containerRoot = workDir.appendingPathComponent("container", isDirectory: true)
        let sandbox = StorageSandbox(mode: .live, baseDirectory: workDir.appendingPathComponent("sandbox", isDirectory: true))
        try sandbox.prepareDirectories()

        let t0: Int64 = 1_799_000_000_000
        let transport = LocalDirectoryCoffeeHubTransport(rootURL: containerRoot)
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(CoffeeHubManifest(updatedAtMs: t0, updatedByDeviceId: "beanhub-01"), pretty: true),
            relativePath: "coffee-hub/v1/manifest.json"
        )
        let peerBeans = CoffeeHubBeansDeviceDocument(
            deviceId: "beanhub-01",
            updatedAtMs: t0,
            lots: [CoffeeHubBeanLot(id: "lot-long-note", name: "Long Note Bean", initialMassMg: 200_000, createdAtMs: t0)]
        )
        let giantNote = "校准\u{0007} " + String(repeating: "豆", count: 5_000)
        let peerLedger = CoffeeHubLedgerDeviceDocument(
            deviceId: "beanhub-01",
            updatedAtMs: t0,
            events: [
                CoffeeHubInventoryLedgerEvent(eventId: "init:lot-long-note", beanLotId: "lot-long-note", deltaMg: 200_000, kind: "initial", occurredAtMs: t0, originApp: "beanhub"),
                CoffeeHubInventoryLedgerEvent(eventId: "manual-adjust:long-1", beanLotId: "lot-long-note", deltaMg: -10_000, kind: "manual_adjust", occurredAtMs: t0 + 1_000, originApp: "beanhub", note: giantNote),
            ]
        )
        try await transport.writeFileAtomic(try CoffeeHubSyncSpec.canonicalEncodedData(peerBeans, pretty: true), relativePath: "coffee-hub/v1/devices/beanhub-01/beans.json")
        try await transport.writeFileAtomic(try CoffeeHubSyncSpec.canonicalEncodedData(peerLedger, pretty: true), relativePath: "coffee-hub/v1/devices/beanhub-01/ledger.json")

        let engine = CoffeeHubBridgeEngine(sandbox: sandbox, deviceId: "openhoyi-01", transport: transport, nowMs: { t0 + 2_000 })
        _ = try await engine.synchronize()

        let inv = try BeanInventoryStore(sandbox: sandbox)
        #expect(await inv.batch(id: "lot-long-note")?.balanceMg == 190_000)
        let adjustEv = try #require((await inv.events()).first { $0.eventId == "manual-adjust:long-1" })
        #expect((adjustEv.reason?.utf16.count ?? 0) <= BeanInventoryStore.maxTextLengthUTF16)
        #expect(adjustEv.reason?.contains("\u{0007}") == false)
    }
}
