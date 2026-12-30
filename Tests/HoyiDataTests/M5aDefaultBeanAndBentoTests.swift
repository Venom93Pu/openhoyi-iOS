import Foundation
import Testing
@testable import HoyiData
import HoyiProtocol
import HoyiSession

@Suite("M5a Task 3 & 4: ShotHistory v5, 23-Group Backup, Default Bean, Rinse Guard, Journal v6 & Cup Estimate")
struct M5aDefaultBeanAndBentoTests {
    private func makeTempDir(prefix: String = "hoyi-m5a-data") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSandbox(base: URL, mode: AppRuntimeMode = .mock) throws -> StorageSandbox {
        let sandbox = StorageSandbox(mode: mode, baseDirectory: base)
        try sandbox.prepareDirectories()
        return sandbox
    }

    // MARK: - Task 3: ShotHistoryStore v5 (10-column conditional writer + v1..v5 reader + sidecar passthrough)

    @Test("shotHistoryStoreWritesV5ConditionallyAndPreservesLeverThroughSidecars")
    func shotHistoryStoreWritesV5ConditionallyAndPreservesLeverThroughSidecars() async throws {
        let dir = try makeTempDir(prefix: "m5a-v5")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sandbox = try makeSandbox(base: dir)
        let store = try ShotHistoryStore(sandbox: sandbox, nowMs: { 1_740_000_000_000 })

        // 1. Auto shot without statusBits or leverOpening writes v3 (8 columns)
        let autoV3Points = [
            ShotPoint(
                elapsedMs: 0,
                pressureTenthsBar: 20,
                machineFlowTenthsMlPerSecond: 35,
                waterTenthsMl: 10,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: 0,
                scaleFlowHundredths: 0,
                brewing: true
            ),
            ShotPoint(
                elapsedMs: 1_000,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: 40,
                temperatureHundredthsC: 9310,
                weightHundredthsGram: 120,
                scaleFlowHundredths: 120,
                brewing: true
            ),
        ]
        try await store.saveSamples(id: "auto-v3", points: autoV3Points)
        let rawV3 = try String(contentsOf: sandbox.samplesDirectory.appendingPathComponent("samples-auto-v3.tsv"), encoding: .utf8)
        #expect(rawV3.hasPrefix("# openhoyi-shot-points-v3\n"))
        let loadedV3 = try await store.loadSamples(id: "auto-v3")
        #expect(loadedV3 == autoV3Points)
        #expect(loadedV3.allSatisfy { $0.leverOpeningPercent == nil })

        // 2. Auto shot with statusBits only writes v4 (9 columns)
        let autoV4Points = [
            ShotPoint(
                elapsedMs: 0,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: 15,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: 100,
                scaleFlowHundredths: 50,
                brewing: true,
                statusBits: 0x40
            ),
        ]
        try await store.saveSamples(id: "auto-v4", points: autoV4Points)
        let rawV4 = try String(contentsOf: sandbox.samplesDirectory.appendingPathComponent("samples-auto-v4.tsv"), encoding: .utf8)
        #expect(rawV4.hasPrefix("# openhoyi-shot-points-v4\n"))
        let loadedV4 = try await store.loadSamples(id: "auto-v4")
        #expect(loadedV4 == autoV4Points)
        #expect(loadedV4.allSatisfy { $0.leverOpeningPercent == nil })

        // 3. Left-lever shot with leverOpeningPercent writes v5 (10 columns) and preserves lever across beverage & compensation sidecars
        let leverV5Points = [
            ShotPoint(
                elapsedMs: 0,
                pressureTenthsBar: 10,
                machineFlowTenthsMlPerSecond: 30,
                waterTenthsMl: 5,
                temperatureHundredthsC: 9400,
                weightHundredthsGram: 100,
                scaleFlowHundredths: 0,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: 0,
                beverageSource: .confirmed,
                beverageSegmentId: 0,
                brewCompensationTenthsC: 10,
                leverOpeningPercent: 0
            ),
            ShotPoint(
                elapsedMs: 1_000,
                pressureTenthsBar: 85,
                machineFlowTenthsMlPerSecond: 22,
                waterTenthsMl: 35,
                temperatureHundredthsC: 9420,
                weightHundredthsGram: 450,
                scaleFlowHundredths: 180,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: 350,
                beverageSource: .confirmed,
                beverageSegmentId: 0,
                brewCompensationTenthsC: 10,
                leverOpeningPercent: 85
            ),
            ShotPoint(
                elapsedMs: 2_000,
                pressureTenthsBar: 0,
                machineFlowTenthsMlPerSecond: 0,
                waterTenthsMl: 35,
                temperatureHundredthsC: 9400,
                weightHundredthsGram: 460,
                scaleFlowHundredths: 10,
                brewing: false,
                statusBits: 0x00,
                beverageHundredthsGram: 360,
                beverageSource: .confirmed,
                beverageSegmentId: 0,
                brewCompensationTenthsC: 10,
                leverOpeningPercent: nil
            ),
        ]
        try await store.saveSamples(id: "lever-v5", points: leverV5Points)
        let rawV5 = try String(contentsOf: sandbox.samplesDirectory.appendingPathComponent("samples-lever-v5.tsv"), encoding: .utf8)
        let v5Lines = rawV5.split(separator: "\n")
        #expect(v5Lines.first == "# openhoyi-shot-points-v5")
        #expect(v5Lines.count == 4)
        #expect(v5Lines[1].split(separator: "\t", omittingEmptySubsequences: false).count == 10)
        #expect(v5Lines[2].split(separator: "\t", omittingEmptySubsequences: false).last == "85")
        #expect(v5Lines[3].split(separator: "\t", omittingEmptySubsequences: false).last == "")

        let loadedV5 = try await store.loadSamples(id: "lever-v5")
        #expect(loadedV5 == leverV5Points)
        #expect(loadedV5[0].leverOpeningPercent == 0)
        #expect(loadedV5[1].leverOpeningPercent == 85)
        #expect(loadedV5[2].leverOpeningPercent == nil)
        #expect(loadedV5[1].beverageHundredthsGram == 350)
        #expect(loadedV5[1].brewCompensationTenthsC == 10)
        #expect(loadedV5[1].displayTemperatureHundredthsC == 9320)

        // 4. Rejects out-of-range leverOpeningPercent on save (<0 or >100) and on load
        let negativeLever = [
            ShotPoint(elapsedMs: 0, pressureTenthsBar: 10, machineFlowTenthsMlPerSecond: 10, waterTenthsMl: 5, temperatureHundredthsC: 9300, weightHundredthsGram: nil, leverOpeningPercent: -1),
        ]
        await #expect(throws: ShotHistoryError.self) {
            try await store.saveSamples(id: "bad-neg", points: negativeLever)
        }
        let overLever = [
            ShotPoint(elapsedMs: 0, pressureTenthsBar: 10, machineFlowTenthsMlPerSecond: 10, waterTenthsMl: 5, temperatureHundredthsC: 9300, weightHundredthsGram: nil, leverOpeningPercent: 101),
        ]
        await #expect(throws: ShotHistoryError.self) {
            try await store.saveSamples(id: "bad-over", points: overLever)
        }
        try Data("# openhoyi-shot-points-v5\n0\t10\t10\t5\t9300\t\t\ttrue\t64\t101\n".utf8)
            .write(to: sandbox.samplesDirectory.appendingPathComponent("samples-corrupt-v5.tsv"))
        await #expect(throws: ShotHistoryError.self) {
            _ = try await store.loadSamples(id: "corrupt-v5")
        }

        // 5. Legacy v1 & v2 files load untouched with leverOpeningPercent == nil
        try Data("# openhoyi-shot-points-v1\n0\t50\t20\t15\t9200\t100\n".utf8)
            .write(to: sandbox.samplesDirectory.appendingPathComponent("samples-legacy-v1.tsv"))
        let loadedV1 = try await store.loadSamples(id: "legacy-v1")
        #expect(loadedV1.count == 1)
        #expect(loadedV1[0].leverOpeningPercent == nil)
        #expect(loadedV1[0].weightHundredthsGram == 100)

        try Data("# openhoyi-shot-points-v2\n0\t50\t20\t15\t9200\t100\t80\n".utf8)
            .write(to: sandbox.samplesDirectory.appendingPathComponent("samples-legacy-v2.tsv"))
        let loadedV2 = try await store.loadSamples(id: "legacy-v2")
        #expect(loadedV2.count == 1)
        #expect(loadedV2[0].scaleFlowHundredths == 80)
        #expect(loadedV2[0].leverOpeningPercent == nil)
    }

    // MARK: - Task 3: 23-Group Backup, default_bean omission when empty, devices excluded, chart_display adaptive_smoothing

    @Test("backup23GroupsDefaultBeanRoundtripOmissionWhenEmptyAndChartSmoothing")
    func backup23GroupsDefaultBeanRoundtripOmissionWhenEmptyAndChartSmoothing() async throws {
        #expect(PreferenceGroup.allCases.count == 23)
        #expect(PreferenceGroup.defaultBean.rawValue == "default_bean")
        #expect(AppBackupSpec.corePreferences.count == 4)
        #expect(AppBackupSpec.appPreferences.count == 19)
        #expect(AppBackupSpec.allPreferences.count == 23)
        #expect(AppBackupSpec.allPreferences.contains("default_bean"))
        #expect(!AppBackupSpec.allPreferences.contains(PreferencesStore.localDevicesGroup))
        #expect(!AppBackupSpec.allPreferences.contains("devices"))
        #expect(AppBackupSpec.isAllowedArchivePath("prefs/default_bean.json"))
        #expect(!AppBackupSpec.isAllowedArchivePath("prefs/devices.json"))

        let dir = try makeTempDir(prefix: "m5a-backup23")
        defer { try? FileManager.default.removeItem(at: dir) }
        let srcSandbox = try makeSandbox(base: dir.appendingPathComponent("src"))
        let srcPrefs = PreferencesStore(sandbox: srcSandbox)
        let srcShots = try ShotHistoryStore(sandbox: srcSandbox, nowMs: { 1_740_000_000_000 })

        // chart_display adaptive_smoothing defaults to true and preserves sibling keys on write
        #expect(try await srcPrefs.readChartAdaptiveSmoothing() == true)
        try await srcPrefs.writeEntries([
            "fixed_axes": .bool(true),
            "initial_time_seconds": .int(50),
        ], group: .chartDisplay)
        #expect(try await srcPrefs.readChartAdaptiveSmoothing() == true)
        try await srcPrefs.writeChartAdaptiveSmoothing(false)
        #expect(try await srcPrefs.readChartAdaptiveSmoothing() == false)
        let chartEntries = try await srcPrefs.readEntries(group: .chartDisplay)
        #expect(chartEntries["fixed_axes"] == .bool(true))
        #expect(chartEntries["initial_time_seconds"] == .int(50))
        #expect(chartEntries["adaptive_smoothing"] == .bool(false))

        // Seed local devices (MUST NEVER enter backup)
        try await srcPrefs.writeRememberedDevices(
            RememberedDevicePreferences(
                coffeeAddress: "00000000-0000-4000-8000-000000000099",
                coffeeName: "HOYI-Local"
            )
        )

        let engine = AppBackupEngine(
            sandbox: srcSandbox,
            preferencesStore: srcPrefs,
            shotHistoryStore: srcShots,
            nowMs: { 1_740_000_000_000 }
        )
        let appInfo = AppBackupAppInfo(versionName: "0.3.0-m5a", versionCode: 300, buildType: "mock")

        // Export WITHOUT default_bean configured -> omits prefs/default_bean.json for 22-group compatibility
        let zip22 = dir.appendingPathComponent("backup-22compat.zip")
        let manifest22 = try await engine.exportBackup(kind: .manual, appInfo: appInfo, to: zip22)
        let paths22 = Set(manifest22.entries.map(\.path))
        #expect(!paths22.contains("prefs/default_bean.json"))
        #expect(paths22.contains("prefs/chart_display.json"))
        #expect(!paths22.contains("prefs/devices.json"))

        // Configure default_bean and export again -> includes prefs/default_bean.json (23-group)
        try await srcPrefs.writeEntries([
            "bean_id": .string("bean-default-1"),
            "preferred_batch_id": .string("batch-default-1"),
            "dose_mg": .long(18_500),
        ], group: .defaultBean)
        let zip23 = dir.appendingPathComponent("backup-23group.zip")
        let manifest23 = try await engine.exportBackup(kind: .manual, appInfo: appInfo, to: zip23)
        let paths23 = Set(manifest23.entries.map(\.path))
        #expect(paths23.contains("prefs/default_bean.json"))
        #expect(paths23.contains("prefs/chart_display.json"))
        #expect(!paths23.contains("prefs/devices.json"))

        // Restore 23-group ZIP into target sandbox and verify both default_bean & chart_display roundtrip while target devices survive untouched
        let dstSandbox = try makeSandbox(base: dir.appendingPathComponent("dst"))
        let dstPrefs = PreferencesStore(sandbox: dstSandbox)
        let dstShots = try ShotHistoryStore(sandbox: dstSandbox, nowMs: { 1_740_000_001_000 })
        try await dstPrefs.writeRememberedDevices(
            RememberedDevicePreferences(coffeeAddress: "00000000-0000-4000-8000-0000000000aa", coffeeName: "Target-Machine")
        )
        let dstEngine = AppBackupEngine(
            sandbox: dstSandbox,
            preferencesStore: dstPrefs,
            shotHistoryStore: dstShots,
            nowMs: { 1_740_000_001_000 }
        )
        _ = try await dstEngine.restoreBackup(from: zip23, isDeviceOperationActive: false)

        let restoredDefaultBean = try await dstPrefs.readEntries(group: .defaultBean)
        #expect(restoredDefaultBean["bean_id"] == .string("bean-default-1"))
        #expect(restoredDefaultBean["preferred_batch_id"] == .string("batch-default-1"))
        #expect(restoredDefaultBean["dose_mg"] == .long(18_500))
        #expect(try await dstPrefs.readChartAdaptiveSmoothing() == false)
        let restoredChart = try await dstPrefs.readEntries(group: .chartDisplay)
        #expect(restoredChart["fixed_axes"] == .bool(true))
        #expect(restoredChart["initial_time_seconds"] == .int(50))
        let dstDevices = try await dstPrefs.readRememberedDevices()
        #expect(dstDevices.coffeeName == "Target-Machine")

        // Restore 22-group compat ZIP (omits default_bean) -> clears default_bean cleanly
        _ = try await dstEngine.restoreBackup(from: zip22, isDeviceOperationActive: false)
        #expect((try await dstPrefs.readEntries(group: .defaultBean)).isEmpty)
        #expect(try await dstPrefs.readChartAdaptiveSmoothing() == false)
    }

    // MARK: - Task 4: DefaultBeanPreferenceStore, DefaultBeanResolver & DefaultBeanShotBinder

    @Test("defaultBeanPreferenceStorePersistenceSkipInMemoryAndRevision")
    func defaultBeanPreferenceStorePersistenceSkipInMemoryAndRevision() async throws {
        let dir = try makeTempDir(prefix: "m5a-default-pref")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sandbox = try makeSandbox(base: dir)
        let prefs = PreferencesStore(sandbox: sandbox)
        let store = DefaultBeanPreferenceStore(preferences: prefs)

        #expect(try await store.current() == nil)
        #expect(try await store.isSkippingNextShot() == false)
        #expect(try await store.skipNextShot() == false)
        #expect(await store.revision == 0)

        try await store.set(beanId: "bean-1", preferredBatchId: "batch-1", doseMg: 18_500)
        #expect(await store.revision == 1)
        let cfg = try #require(try await store.current())
        #expect(cfg == DefaultBeanConfig(beanId: "bean-1", preferredBatchId: "batch-1", doseMg: 18_500))
        #expect(try await store.isDefaultBean("bean-1") == true)
        #expect(try await store.isDefaultBean("bean-2") == false)

        // skipNextShot is in-memory only and does not persist across fresh store instances
        #expect(try await store.skipNextShot() == true)
        #expect(try await store.isSkippingNextShot() == true)
        #expect(await store.revision == 2)
        let reloaded = DefaultBeanPreferenceStore(preferences: prefs)
        #expect(try await reloaded.current() == cfg)
        #expect(try await reloaded.isSkippingNextShot() == false)

        // updateDoseIfMatches & updatePreferredBatchIfMatches
        #expect(try await store.updateDoseIfMatches(beanId: "wrong", doseMg: 19_000) == false)
        #expect(try await store.updateDoseIfMatches(beanId: "bean-1", doseMg: 19_000) == true)
        #expect(try await store.updatePreferredBatchIfMatches(beanId: "bean-1", batchId: "batch-2") == true)
        #expect(try await store.current() == DefaultBeanConfig(beanId: "bean-1", preferredBatchId: "batch-2", doseMg: 19_000))

        // Invalid arguments throw
        await #expect(throws: DefaultBeanPreferenceError.self) {
            try await store.set(beanId: "   ")
        }
        await #expect(throws: DefaultBeanPreferenceError.self) {
            try await store.set(beanId: "bean-1", doseMg: 0)
        }

        // clear wipes storage cleanly so backup omits default_bean
        try await store.clear()
        #expect(try await store.current() == nil)
        #expect(try await store.isSkippingNextShot() == false)
        #expect((try await prefs.readEntries(group: .defaultBean)).isEmpty)
    }

    @Test("defaultBeanResolver3TierPrecedenceRolloverAndListBadge")
    func defaultBeanResolver3TierPrecedenceRolloverAndListBadge() {
        let b1OldOpened = DefaultBeanResolver.BatchSnapshot(
            batchId: "b1", beanId: "bean-A", beanName: "Gesha",
            balanceMg: 100_000, archived: false, storageStatus: BeanMetadataStore.statusStock,
            openedOnEpochDay: 20_010, roastedOnEpochDay: 20_005, purchasedOnEpochDay: 20_001
        )
        let b2NewOpened = DefaultBeanResolver.BatchSnapshot(
            batchId: "b2", beanId: "bean-A", beanName: "Gesha",
            balanceMg: 200_000, archived: false, storageStatus: BeanMetadataStore.statusStock,
            openedOnEpochDay: 20_020, roastedOnEpochDay: 20_002, purchasedOnEpochDay: 20_000
        )
        let b3PreferredLow = DefaultBeanResolver.BatchSnapshot(
            batchId: "b3", beanId: "bean-A", beanName: "Gesha",
            balanceMg: 10_000, archived: false, storageStatus: BeanMetadataStore.statusStock,
            openedOnEpochDay: 20_001, roastedOnEpochDay: 20_000, purchasedOnEpochDay: 20_000
        )
        let b4Frozen = DefaultBeanResolver.BatchSnapshot(
            batchId: "b4", beanId: "bean-A", beanName: "Gesha",
            balanceMg: 250_000, archived: false, storageStatus: BeanMetadataStore.statusFrozen,
            openedOnEpochDay: 19_999
        )
        let config = DefaultBeanConfig(beanId: "bean-A", preferredBatchId: "b3", doseMg: 18_000)

        // 1. Explicit override wins over skip & default
        let explicit = BeanPreparationDose(
            eventId: "prep-exp", batchId: "b-other", beanId: "bean-B", beanName: "Kenya",
            amountMg: 15_000, deductOnBrew: true
        )
        let r1 = DefaultBeanResolver.resolve(
            defaultConfig: config,
            skipNextShot: true,
            explicitPendingDose: explicit,
            batches: [b1OldOpened, b2NewOpened, b3PreferredLow, b4Frozen]
        )
        #expect(r1 == .explicitOverride(dose: explicit, defaultBeanId: "bean-A", defaultBeanName: "Gesha"))
        if case .explicitOverride(_, _, _) = r1 {
            #expect(r1.overridesDifferentDefault == true)
        }

        // 2. Rollover when preferred batch b3 is insufficient -> picks earliest openedOn (b1) while ignoring FROZEN b4
        let r2 = DefaultBeanResolver.resolve(
            defaultConfig: config,
            skipNextShot: false,
            explicitPendingDose: nil,
            batches: [b2NewOpened, b1OldOpened, b3PreferredLow, b4Frozen]
        )
        #expect(r2 == .defaultReady(batchId: "b1", beanId: "bean-A", beanName: "Gesha", doseMg: 18_000))

        // 3. skipNextShot wraps DefaultReady into SkippedForNextShot
        let r3 = DefaultBeanResolver.resolve(
            defaultConfig: config,
            skipNextShot: true,
            explicitPendingDose: nil,
            batches: [b2NewOpened, b1OldOpened, b3PreferredLow, b4Frozen]
        )
        #expect(r3 == .skippedForNextShot(defaultBeanId: "bean-A", defaultBeanName: "Gesha", defaultDoseMg: 18_000, readyBatchId: "b1"))

        // 4. Insufficient / Depleted / Archived / Missing / None
        let rInsufficient = DefaultBeanResolver.resolve(
            defaultConfig: config,
            skipNextShot: true,
            explicitPendingDose: nil,
            batches: [b3PreferredLow, b4Frozen]
        )
        #expect(rInsufficient == .defaultInsufficient(batchId: "b3", beanId: "bean-A", beanName: "Gesha", remainingMg: 10_000, requestedDoseMg: 18_000))

        let depleted = DefaultBeanResolver.BatchSnapshot(batchId: "b-empty", beanId: "bean-A", beanName: "Gesha", balanceMg: 0, archived: false)
        #expect(DefaultBeanResolver.resolve(defaultConfig: config, skipNextShot: false, explicitPendingDose: nil, batches: [depleted]) == .defaultDepleted(beanId: "bean-A", beanName: "Gesha"))
        #expect(DefaultBeanResolver.resolve(defaultConfig: config, skipNextShot: false, explicitPendingDose: nil, batches: [b4Frozen]) == .defaultArchived(beanId: "bean-A", beanName: "Gesha"))
        #expect(DefaultBeanResolver.resolve(defaultConfig: config, skipNextShot: false, explicitPendingDose: nil, batches: []) == .defaultMissing(beanId: "bean-A", beanName: nil))
        #expect(DefaultBeanResolver.resolve(defaultConfig: nil, skipNextShot: false, explicitPendingDose: nil, batches: [b1OldOpened]) == .none)

        // 5. Badge resolution: only resolved active target batch shows badge
        let badgeTarget = DefaultBeanResolver.resolvedDefaultBadgeBatchId(
            defaultConfig: config,
            batches: [b2NewOpened, b1OldOpened, b3PreferredLow, b4Frozen]
        )
        #expect(badgeTarget == "b1")
        #expect(DefaultBeanResolver.shouldShowListDefaultBadge(batchId: "b1", beanId: "bean-A", isDisabled: false, defaultBeanId: "bean-A", resolvedTargetBatchId: badgeTarget) == true)
        #expect(DefaultBeanResolver.shouldShowListDefaultBadge(batchId: "b2", beanId: "bean-A", isDisabled: false, defaultBeanId: "bean-A", resolvedTargetBatchId: badgeTarget) == false)
        #expect(DefaultBeanResolver.shouldShowListDefaultBadge(batchId: "b4", beanId: "bean-A", isDisabled: true, defaultBeanId: "bean-A", resolvedTargetBatchId: badgeTarget) == false)
    }

    @Test("defaultBeanShotBinderClaimsPassiveExemptFrom2hTailClearanceSkipResetAndRevert")
    func defaultBeanShotBinderClaimsPassiveExemptFrom2hTailClearanceSkipResetAndRevert() async throws {
        let dir = try makeTempDir(prefix: "m5a-binder")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sandbox = try makeSandbox(base: dir)
        let nowMs: Int64 = 1_740_000_000_000
        let inventory = try BeanInventoryStore(sandbox: sandbox, clock: { nowMs })
        let metadata = try BeanMetadataStore(sandbox: sandbox, clock: { nowMs })
        let journal = try BrewJournalStore(sandbox: sandbox, clock: { nowMs })
        let prep = try BeanPreparationStore(sandbox: sandbox, clock: { nowMs })
        let prefs = PreferencesStore(sandbox: sandbox)
        let defaultPref = DefaultBeanPreferenceStore(preferences: prefs)

        _ = try await inventory.addBatch(
            eventId: "add-1",
            batch: BeanBatch(id: "batch-1", bean: Bean(id: "bean-1", name: "Ethiopia"), initialMg: 50_000)
        )
        try await defaultPref.set(beanId: "bean-1", preferredBatchId: "batch-1", doseMg: 18_000)

        // 1. Passive claim materializes default-bean:passive:<shotId> cleanly
        let passiveDose = await DefaultBeanShotBinder.claimForPassiveShot(
            shotId: "shot-p1",
            preparation: prep,
            inventory: inventory,
            metadata: metadata,
            preference: defaultPref,
            nowMs: nowMs + 10 * 60 * 60 * 1_000
        )
        #expect(passiveDose?.eventId == "default-bean:passive:shot-p1")
        #expect(passiveDose?.shotId == "shot-p1")
        #expect(await prep.isPassiveClaimed(shotId: "shot-p1") == true)

        // 2. Rinse release cleans up auto-materialized dose so it does not linger as explicit override
        try await journal.observe(
            BrewJournalObservation(
                id: "shot-p1",
                curveId: ShotHistoryStore.manualCurveId,
                startedAtMs: nowMs + 1_000,
                endedAtMs: nowMs + 17_000,
                elapsedMs: 16_000,
                status: .ended,
                slot: 6
            )
        )
        let rinsePoints = makeClassifierPoints(durationSeconds: 16, pressure: 10, flow: 55, waterEnd: 880)
        let rinseEvidence = BeanPreparationShotEvidence(
            status: .ended,
            curveId: ShotHistoryStore.manualCurveId,
            slot: 6,
            observedRunning: true,
            endedAtMs: nowMs + 17_000,
            points: rinsePoints
        )
        let rinseSettlement = try await prep.settlePending(
            journal: journal,
            inventory: inventory,
            evidenceProvider: { _ in rinseEvidence }
        )
        #expect(rinseSettlement.outcome == .releasedNonExtraction)
        #expect(rinseSettlement.classifierReason == .lowPressureRinse)
        await DefaultBeanShotBinder.onShotFinished(
            completedCup: true,
            evidence: rinseEvidence,
            passiveConfirmed: true,
            settlement: rinseSettlement,
            preparation: prep,
            inventory: inventory,
            metadata: metadata,
            preference: defaultPref,
            clock: { nowMs + 17_000 }
        )
        #expect(await prep.current() == nil)
        #expect(await inventory.batch(id: "batch-1")?.balanceMg == 50_000)

        // 3. skipNextShot is NOT consumed by a rinse, IS consumed by a real extraction
        #expect(try await defaultPref.skipNextShot() == true)
        await DefaultBeanShotBinder.onShotFinished(
            completedCup: true,
            evidence: rinseEvidence,
            passiveConfirmed: true,
            settlement: nil,
            preparation: prep,
            inventory: inventory,
            metadata: metadata,
            preference: defaultPref
        )
        #expect(try await defaultPref.isSkippingNextShot() == true)

        let realPoints = makeClassifierPoints(durationSeconds: 26, pressure: 90, flow: 20, waterEnd: 500, beverageEnd: 3_600, source: .confirmed)
        let realEvidence = BeanPreparationShotEvidence(
            status: .ended,
            curveId: "factory-v3-001",
            slot: 7,
            observedRunning: true,
            endedAtMs: nowMs + 50_000,
            points: realPoints
        )
        await DefaultBeanShotBinder.onShotFinished(
            completedCup: true,
            evidence: realEvidence,
            passiveConfirmed: false,
            settlement: nil,
            preparation: prep,
            inventory: inventory,
            metadata: metadata,
            preference: defaultPref
        )
        #expect(try await defaultPref.isSkippingNextShot() == false)

        // 4. App shot claim + settle + revertSettledShot does NOT restore auto-default pending dose
        let appDose = await DefaultBeanShotBinder.claimForAppShot(
            shotId: "shot-a1",
            preparation: prep,
            inventory: inventory,
            metadata: metadata,
            preference: defaultPref
        )
        #expect(appDose?.eventId == "default-bean:app:shot-a1")
        try await journal.observe(
            BrewJournalObservation(
                id: "shot-a1",
                curveId: "factory-v3-001",
                startedAtMs: nowMs + 60_000,
                endedAtMs: nowMs + 86_000,
                elapsedMs: 26_000,
                status: .ended,
                slot: 7
            )
        )
        let settleApp = try await prep.settlePending(
            journal: journal,
            inventory: inventory,
            evidenceProvider: { _ in realEvidence }
        )
        #expect(settleApp.outcome == .settledDeducted)
        #expect(await inventory.batch(id: "batch-1")?.balanceMg == 32_000)

        let revertOutcome = try await DefaultBeanShotBinder.revertSettledShot(
            shotId: "shot-a1",
            preparation: prep,
            inventory: inventory,
            journal: journal,
            preference: defaultPref,
            reason: "误扣退豆"
        )
        #expect(revertOutcome == .reverted)
        #expect(await inventory.batch(id: "batch-1")?.balanceMg == 50_000)
        #expect(await prep.current() == nil)

        // 5. Tail-clearance guard: finishing the last 14g of a bag does NOT overwrite remembered 18g default dose
        _ = try await inventory.consume(eventId: "drain-to-14g", batchId: "batch-1", amountMg: 36_000)
        _ = try await prep.prepare(
            eventId: "prep-tail-14g",
            batchId: "batch-1",
            beanId: "bean-1",
            beanName: "Ethiopia",
            amountMg: 14_000,
            inventory: inventory
        )
        _ = try await prep.claim(shotId: "shot-tail")
        try await journal.observe(
            BrewJournalObservation(
                id: "shot-tail",
                curveId: "factory-v3-001",
                startedAtMs: nowMs + 100_000,
                endedAtMs: nowMs + 126_000,
                elapsedMs: 26_000,
                status: .ended,
                slot: 7
            )
        )
        let tailSettle = try await prep.settlePending(
            journal: journal,
            inventory: inventory,
            evidenceProvider: { _ in realEvidence }
        )
        #expect(tailSettle.outcome == .settledDeducted)
        #expect(await inventory.batch(id: "batch-1")?.balanceMg == 0)
        await DefaultBeanShotBinder.onShotFinished(
            completedCup: true,
            evidence: realEvidence,
            passiveConfirmed: false,
            settlement: tailSettle,
            preparation: prep,
            inventory: inventory,
            metadata: metadata,
            preference: defaultPref,
            clock: { nowMs + 126_000 }
        )
        #expect(try await defaultPref.current()?.doseMg == 18_000)
    }

    // MARK: - Task 4: Tightened RealExtractionClassifier (#377) Matrix

    @Test("realExtractionClassifierTightenedLeverRinseGuardAndWhitelists")
    func realExtractionClassifierTightenedLeverRinseGuardAndWhitelists() {
        #expect(RealExtractionClassifier.passiveMinBrewingSeconds == 15)
        #expect(RealExtractionClassifier.passivePeakPressureTenthsBar == 25)
        #expect(RealExtractionClassifier.passiveSustainedPressureTenthsBar == 20)

        // 1. 14s passive shot -> TOO_SHORT
        let short14 = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .rightLeverAuto,
                curveId: ShotHistoryStore.leverAutoCurveId,
                points: makeClassifierPoints(durationSeconds: 14, pressure: 90, flow: 20, waterEnd: 280, beverageEnd: 2_500, source: .confirmed)
            )
        )
        #expect(!short14.isRealExtraction)
        #expect(short14.reason == .tooShort)

        // 2. 16s low-pressure rinse EVEN WITH scale confirmed beverage -> LOW_PRESSURE_RINSE
        let rinseWithScale = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .leftLeverManual,
                curveId: ShotHistoryStore.manualCurveId,
                points: makeClassifierPoints(durationSeconds: 16, pressure: 12, flow: 50, waterEnd: 800, beverageEnd: 4_500, source: .confirmed)
            )
        )
        #expect(!rinseWithScale.isRealExtraction)
        #expect(rinseWithScale.reason == .lowPressureRinse)

        // 3. Water-hammer 1-frame 4.0 bar spike on 18s rinse -> LOW_PRESSURE_RINSE
        var hammerPoints = makeClassifierPoints(durationSeconds: 18, pressure: 8, flow: 50, waterEnd: 900)
        hammerPoints[3] = ShotPoint(
            elapsedMs: hammerPoints[3].elapsedMs,
            pressureTenthsBar: 40,
            machineFlowTenthsMlPerSecond: 50,
            waterTenthsMl: hammerPoints[3].waterTenthsMl,
            temperatureHundredthsC: 9300,
            weightHundredthsGram: nil,
            brewing: true
        )
        let waterHammer = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .rightLeverAuto,
                curveId: ShotHistoryStore.leverAutoCurveId,
                points: hammerPoints
            )
        )
        #expect(!waterHammer.isRealExtraction)
        #expect(waterHammer.reason == .lowPressureRinse)

        // 4. Open-group >=45 mL & median pressure < 1.5 bar -> LOW_PRESSURE_RINSE (even with 3s pressure burst)
        var openGroupPoints: [ShotPoint] = []
        for idx in 0...18 {
            let p = (idx >= 1 && idx <= 5) ? 28 : 10
            openGroupPoints.append(ShotPoint(
                elapsedMs: Int64(idx) * 1_000,
                pressureTenthsBar: p,
                machineFlowTenthsMlPerSecond: 40,
                waterTenthsMl: idx * 35, // 63.0 mL >= 45 mL
                temperatureHundredthsC: 9300,
                weightHundredthsGram: nil,
                brewing: true
            ))
        }
        let openGroup = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .rightLeverAuto,
                curveId: ShotHistoryStore.leverAutoCurveId,
                points: openGroupPoints
            )
        )
        #expect(!openGroup.isRealExtraction)
        #expect(openGroup.reason == .lowPressureRinse)

        // 5. Estimated-weight transient bump rejected by 3-sample tailMedian (never takes maxOrNull or trusts raw completionWeight)
        var bumpPoints = makeClassifierPoints(durationSeconds: 20, pressure: 90, flow: 20, waterEnd: 400, beverageEnd: 100, source: .estimated)
        bumpPoints[10] = ShotPoint(
            elapsedMs: bumpPoints[10].elapsedMs,
            pressureTenthsBar: 90,
            machineFlowTenthsMlPerSecond: 20,
            waterTenthsMl: bumpPoints[10].waterTenthsMl,
            temperatureHundredthsC: 9300,
            weightHundredthsGram: 3_500,
            brewing: true,
            beverageHundredthsGram: 3_500,
            beverageSource: .estimated,
            beverageSegmentId: 0
        )
        let bump = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .leftLeverManual,
                curveId: ShotHistoryStore.manualCurveId,
                points: bumpPoints,
                completionWeight: .init(hundredthsGram: 3_500, source: .beverage)
            )
        )
        #expect(!bump.isRealExtraction)
        #expect(bump.reason == .lowBeverageWeight)

        // 6. Missing sample points on passive lever rejects unless explicit CONFIRMED >= 5g
        let missingSamplesNoScale = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .rightLeverAuto,
                curveId: ShotHistoryStore.leverAutoCurveId,
                observedRunning: true,
                observedMachineElapsedSeconds: 25,
                points: []
            )
        )
        #expect(!missingSamplesNoScale.isRealExtraction)
        #expect(missingSamplesNoScale.reason == .lowPressureRinse)

        // 7. Right-lever low-pressure recipe >= 20s + netWater >= 40 mL -> QUALIFIED
        let rightLowPressure = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .rightLeverAuto,
                curveId: "draft-11111111-1111-4111-8111-111111111111",
                isLowPressureProfile: true,
                points: makeClassifierPoints(durationSeconds: 21, pressure: 10, flow: 30, waterEnd: 450)
            )
        )
        #expect(rightLowPressure.isRealExtraction)
        #expect(rightLowPressure.reason == .qualified)

        // 8. Left-lever manual slow pour-over >= 25s + CONFIRMED >= 15g + avgFlow <= 4.5 mL/s -> QUALIFIED
        let manualPourOver = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .leftLeverManual,
                curveId: ShotHistoryStore.manualCurveId,
                points: makeClassifierPoints(durationSeconds: 26, pressure: 5, flow: 35, waterEnd: 1200, beverageEnd: 1_800, source: .confirmed)
            )
        )
        #expect(manualPourOver.isRealExtraction)
        #expect(manualPourOver.reason == .qualified)

        // Fast high-flow (> 4.5 mL/s) manual flush even >= 25s & confirmed >= 15g -> LOW_PRESSURE_RINSE
        let fastManualFlush = RealExtractionClassifier.classify(
            RealExtractionClassifier.Input(
                status: .ended,
                source: .leftLeverManual,
                curveId: ShotHistoryStore.manualCurveId,
                points: makeClassifierPoints(durationSeconds: 26, pressure: 5, flow: 55, waterEnd: 1500, beverageEnd: 2_000, source: .confirmed)
            )
        )
        #expect(!fastManualFlush.isRealExtraction)
        #expect(fastManualFlush.reason == .lowPressureRinse)
    }

    // MARK: - Task 4: BrewJournal v6 (conditional slot) & BeanLedgerReasonFormatter

    @Test("brewJournalV6ConditionalSlotAndLedgerReasonFormatterAttribution")
    func brewJournalV6ConditionalSlotAndLedgerReasonFormatterAttribution() async throws {
        let dir = try makeTempDir(prefix: "m5a-journal-v6")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sandbox = try makeSandbox(base: dir)
        let journal = try BrewJournalStore(sandbox: sandbox, clock: { 1_740_000_000_000 })
        let fileURL = sandbox.filesDirectory.appendingPathComponent(BrewJournalStore.fileName)

        // Without slot -> stays schema 3
        try await journal.observe(
            BrewJournalObservation(
                id: "shot-app",
                curveId: "factory-v3-001",
                startedAtMs: 1_740_000_001_000,
                endedAtMs: 1_740_000_030_000,
                elapsedMs: 29_000,
                status: .ended
            )
        )
        var root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        #expect(root["schema"] as? Int == 3)

        // With slot = 9 -> conditionally upgrades to schema 6 and roundtrips slot cleanly
        try await journal.observe(
            BrewJournalObservation(
                id: "shot-rlever",
                curveId: "factory-v3-002",
                startedAtMs: 1_740_000_010_000,
                endedAtMs: 1_740_000_040_000,
                elapsedMs: 30_000,
                status: .ended,
                reason: "右拨杆自动萃取",
                slot: 9
            )
        )
        root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        #expect(root["schema"] as? Int == 6)

        // Invalid slot rejected
        await #expect(throws: BrewJournalError.self) {
            try await journal.observe(
                BrewJournalObservation(
                    id: "shot-bad-slot",
                    curveId: "factory-v3-001",
                    startedAtMs: 1_740_000_020_000,
                    status: .ended,
                    slot: 10
                )
            )
        }

        let reloaded = try BrewJournalStore(sandbox: sandbox)
        #expect(await reloaded.find(id: "shot-rlever")?.observation.slot == 9)
        #expect(await reloaded.find(id: "shot-app")?.observation.slot == nil)

        // BeanLedgerReasonFormatter 4 source attribution kinds + legacy heuristic + ADJUST preservation
        let labels = BeanLedgerReasonFormatter.Labels(
            physicalLever: "物理拨杆",
            leverSuffix: " · 拨杆",
            genericConsume: "萃取消耗"
        )
        let lookup: (String) -> BeanLedgerReasonFormatter.ShotOrigin? = { id in
            switch id {
            case "s-app": return .init(curveId: "factory-v3-001", slot: 7, reason: nil)
            case "s-rlever": return .init(curveId: "factory-v3-002", slot: 9, reason: nil)
            case "s-rlever-legacy": return .init(curveId: "factory-v3-002", slot: nil, reason: "目标液重停机")
            case "s-llever": return .init(curveId: ShotHistoryStore.manualCurveId, slot: 6, reason: nil)
            case "s-rlever-unknown": return .init(curveId: ShotHistoryStore.leverAutoCurveId, slot: 9, reason: nil)
            default: return nil
            }
        }
        let curveNames: (String) -> String? = { id in
            switch id {
            case "factory-v3-001": return "经典意式 9bar"
            case "factory-v3-002": return "浅烘花香超长曲线名"
            default: return nil
            }
        }

        let appFmt = BeanLedgerReasonFormatter.format(
            event: InventoryEvent(eventId: "shot-dose:s-app", batchId: "b1", deltaMg: -18_000, balanceMg: 82_000, kind: .consume),
            lookupShot: lookup,
            resolveCurveName: curveNames,
            labels: labels
        )
        #expect(appFmt == .init(primary: "经典意式 9bar", suffix: nil))

        let rightLeverFmt = BeanLedgerReasonFormatter.format(
            event: InventoryEvent(eventId: "shot-dose:s-rlever", batchId: "b1", deltaMg: -18_000, balanceMg: 64_000, kind: .consume),
            lookupShot: lookup,
            resolveCurveName: curveNames,
            labels: labels
        )
        #expect(rightLeverFmt == .init(primary: "浅烘花香超长曲线名", suffix: " · 拨杆"))
        #expect(rightLeverFmt.fullText == "浅烘花香超长曲线名 · 拨杆")

        let legacyRightFmt = BeanLedgerReasonFormatter.format(
            event: InventoryEvent(eventId: "shot-dose:s-rlever-legacy", batchId: "b1", deltaMg: -18_000, balanceMg: 46_000, kind: .consume),
            lookupShot: lookup,
            resolveCurveName: curveNames,
            labels: labels
        )
        #expect(legacyRightFmt == .init(primary: "浅烘花香超长曲线名", suffix: " · 拨杆"))

        let leftLeverFmt = BeanLedgerReasonFormatter.format(
            event: InventoryEvent(eventId: "shot-dose:s-llever", batchId: "b1", deltaMg: -18_000, balanceMg: 28_000, kind: .consume),
            lookupShot: lookup,
            resolveCurveName: curveNames,
            labels: labels
        )
        #expect(leftLeverFmt == .init(primary: "物理拨杆", suffix: nil))

        let unknownLeverFmt = BeanLedgerReasonFormatter.format(
            event: InventoryEvent(eventId: "shot-dose:s-rlever-unknown", batchId: "b1", deltaMg: -18_000, balanceMg: 10_000, kind: .consume),
            lookupShot: lookup,
            resolveCurveName: curveNames,
            labels: labels
        )
        #expect(unknownLeverFmt == .init(primary: "物理拨杆", suffix: nil))

        let prunedFmt = BeanLedgerReasonFormatter.format(
            event: InventoryEvent(eventId: "shot-dose:s-pruned", batchId: "b1", deltaMg: -18_000, balanceMg: 0, kind: .consume),
            lookupShot: lookup,
            resolveCurveName: curveNames,
            labels: labels
        )
        #expect(prunedFmt == .init(primary: "萃取消耗", suffix: nil))

        let adjustFmt = BeanLedgerReasonFormatter.format(
            event: InventoryEvent(eventId: "adj-1", batchId: "b1", deltaMg: 5_000, balanceMg: 5_000, kind: .adjust, reason: "盘点校准"),
            lookupShot: lookup,
            resolveCurveName: curveNames,
            labels: labels
        )
        #expect(adjustFmt == .init(primary: "盘点校准", suffix: nil))
    }

    // MARK: - Task 4: BeanCupEstimate (4-Tier Dose Priority, Anti-Inversion, <1 Cup, Inventory Summary)

    @Test("beanCupEstimate4TierDoseAntiInversionLessThanOneAndInventorySummary")
    func beanCupEstimate4TierDoseAntiInversionLessThanOneAndInventorySummary() {
        // 4-tier priority
        #expect(BeanCupEstimate.resolveDose(defaultDoseMg: 19_000, latestJournalDoseMg: 17_000, latestLedgerConsumeMg: 16_000, brewStyle: "HAND") == .init(doseMg: 19_000, source: .defaultDose))
        #expect(BeanCupEstimate.resolveDose(defaultDoseMg: nil, latestJournalDoseMg: 17_000, latestLedgerConsumeMg: 16_000, brewStyle: "HAND") == .init(doseMg: 17_000, source: .journalLast))
        #expect(BeanCupEstimate.resolveDose(defaultDoseMg: nil, latestJournalDoseMg: nil, latestLedgerConsumeMg: 16_000, brewStyle: "HAND") == .init(doseMg: 16_000, source: .ledgerLast))
        #expect(BeanCupEstimate.resolveDose(defaultDoseMg: nil, latestJournalDoseMg: nil, latestLedgerConsumeMg: nil, brewStyle: "HAND") == .init(doseMg: 15_000, source: .brewStyleFallback))
        #expect(BeanCupEstimate.resolveDose(defaultDoseMg: nil, latestJournalDoseMg: nil, latestLedgerConsumeMg: nil, brewStyle: "ESP") == .init(doseMg: 18_000, source: .brewStyleFallback))
        #expect(BeanCupEstimate.resolveDose(defaultDoseMg: nil, latestJournalDoseMg: nil, latestLedgerConsumeMg: nil, brewStyle: nil) == .init(doseMg: 18_000, source: .brewStyleFallback))

        // Anti-inversion on positive inventory adjustment (balance > initial)
        let inverted = BeanCupEstimate.estimate(initialMg: 200_000, balanceMg: 260_000, dose: .init(doseMg: 20_000, source: .defaultDose))
        #expect(inverted?.effectiveTotalMg == 260_000)
        #expect(inverted?.consumedMg == 0)
        #expect(inverted?.totalCups == 13)
        #expect(inverted?.remainingCups == 13)
        #expect(inverted?.isLessThanOneCup == false)

        // <1 cup flag and display
        let tail = BeanCupEstimate.estimate(initialMg: 250_000, balanceMg: 12_000, dose: .init(doseMg: 18_000, source: .defaultDose))
        #expect(tail?.totalCups == 13)
        #expect(tail?.remainingCups == 0)
        #expect(tail?.isLessThanOneCup == true)
        #expect(tail?.remainingCupsDisplay == "<1")
        #expect(tail?.useSingularUnit == true)

        // Inventory header summary
        let batchA = BatchBalance(batch: BeanBatch(id: "ba", bean: Bean(id: "bean-a", name: "A"), initialMg: 250_000), balanceMg: 10_000)
        let batchB = BatchBalance(batch: BeanBatch(id: "bb", bean: Bean(id: "bean-b", name: "B"), initialMg: 250_000), balanceMg: 0)
        let lookup = BeanCupEstimate.DoseLookup(journalEntries: [], inventoryBatches: [batchA, batchB], inventoryEvents: [])

        // All <= 0 -> nil (omit suffix)
        #expect(BeanCupEstimate.summarizeInventoryCups(batches: [batchB], metadataForBean: { _ in nil }, lookup: lookup) == nil)
        // > 0 balance but all < 1 cup -> isLessThanOneCup = true
        let subOneSummary = BeanCupEstimate.summarizeInventoryCups(batches: [batchA, batchB], metadataForBean: { _ in nil }, lookup: lookup)
        #expect(subOneSummary == .init(totalRemainingCups: 0, isLessThanOneCup: true))

        // Add/edit preview
        let entryPreview = BeanCupEstimate.estimateForEntry(initialMg: 250_000, defaultDoseMg: nil, brewStyle: "HAND")
        #expect(entryPreview?.totalCups == 16)
        #expect(entryPreview?.doseMg == 15_000)
    }

    // MARK: - Helpers

    private func makeClassifierPoints(
        durationSeconds: Int,
        pressure: Int,
        flow: Int,
        waterEnd: Int,
        beverageEnd: Int? = nil,
        source: BeverageWeightSource? = nil
    ) -> [ShotPoint] {
        (0...durationSeconds).map { idx in
            let water = durationSeconds == 0 ? 0 : (waterEnd * idx) / durationSeconds
            let bev = beverageEnd.map { durationSeconds == 0 ? 0 : ($0 * idx) / durationSeconds }
            return ShotPoint(
                elapsedMs: Int64(idx) * 1_000,
                pressureTenthsBar: pressure,
                machineFlowTenthsMlPerSecond: flow,
                waterTenthsMl: water,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: bev,
                brewing: true,
                beverageHundredthsGram: bev,
                beverageSource: bev == nil ? nil : (source ?? .confirmed),
                beverageSegmentId: bev == nil ? nil : 0
            )
        }
    }
}
