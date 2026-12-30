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
}
