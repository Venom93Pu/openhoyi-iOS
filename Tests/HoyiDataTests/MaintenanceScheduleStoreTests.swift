import Foundation
import Testing
@testable import HoyiData

@Suite("M7 Eco-Care: Maintenance Schedule Store & Descaling Safety Interlock")
struct MaintenanceScheduleStoreTests {
    private static let baseEpochMs: Int64 = 1_750_000_000_000
    private static let dayMs: Int64 = 86_400_000

    private func makeTempStoreURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hoyi-maint-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(MaintenanceScheduleStore.fileName)
    }

    @Test("Fresh store initializes 4 canonical care items and persists check-ins across reloads")
    func persistenceAndCheckInReset() async throws {
        let url = try makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = try MaintenanceScheduleStore(fileURL: url)
        let initial = await store.evaluations(nowMs: Self.baseEpochMs, currentCupCount: 120)
        #expect(initial.count == 4)
        #expect(initial.allSatisfy { $0.status == .neverRecorded })

        try await store.addDispensedWaterMl(1_250)
        try await store.recordCompletion(
            kind: .dailyWaterBackflush,
            atMs: Self.baseEpochMs,
            currentCupCount: 120
        )

        // Reload from disk to verify atomic persistence
        let reloaded = try MaintenanceScheduleStore(fileURL: url)
        let evals = await reloaded.evaluations(nowMs: Self.baseEpochMs, currentCupCount: 120)
        let daily = try #require(evals.first { $0.record.kind == .dailyWaterBackflush })
        #expect(daily.status == .ok)
        #expect(daily.daysElapsed == 0)
        #expect(daily.cupsElapsed == 0)
        #expect(daily.waterElapsedMl == 0)
        #expect(daily.record.completionCount == 1)
        #expect(daily.record.baselineCupCount == 120)
        #expect(daily.record.baselineWaterMl == 1_250)
    }

    @Test("Dual-dimension evaluation triggers dueSoon (>=80%) and overdue (>=100%) on days, cups, and water")
    func dualDimensionDueEvaluation() async throws {
        let url = try makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = try MaintenanceScheduleStore(fileURL: url)
        try await store.updateSchedule(
            kind: .detergentBackflush,
            intervalDays: 10,
            intervalCups: 50,
            intervalWaterMl: 5_000
        )
        try await store.recordCompletion(
            kind: .detergentBackflush,
            atMs: Self.baseEpochMs,
            currentCupCount: 100
        )

        // 8 days elapsed -> 80% dueSoon by days
        let dueSoonDays = await store.evaluations(
            nowMs: Self.baseEpochMs + 8 * Self.dayMs,
            currentCupCount: 110
        ).first { $0.record.kind == .detergentBackflush }
        #expect(dueSoonDays?.status == .dueSoon)
        #expect(dueSoonDays?.dueDimensions == [.days])

        // 0 days elapsed, 50 cups elapsed -> overdue by cups
        let overdueCups = await store.evaluations(
            nowMs: Self.baseEpochMs,
            currentCupCount: 150
        ).first { $0.record.kind == .detergentBackflush }
        #expect(overdueCups?.status == .overdue)
        #expect(overdueCups?.dueDimensions == [.cups])

        // 0 days, 0 cups, 5000 mL dispensed -> overdue by water
        try await store.addDispensedWaterMl(5_000)
        let overdueWater = await store.evaluations(
            nowMs: Self.baseEpochMs,
            currentCupCount: 100
        ).first { $0.record.kind == .detergentBackflush }
        #expect(overdueWater?.status == .overdue)
        #expect(overdueWater?.dueDimensions == [.water])

        // Machine cupCount reset below baseline never yields negative count
        let afterCupReset = await store.evaluations(
            nowMs: Self.baseEpochMs,
            currentCupCount: 12
        ).first { $0.record.kind == .detergentBackflush }
        #expect(afterCupReset?.cupsElapsed == 12)
    }

    @Test("Update schedule validates bounds")
    func updateScheduleValidation() async throws {
        let url = try makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = try MaintenanceScheduleStore(fileURL: url)
        await #expect(throws: MaintenanceScheduleError.self) {
            try await store.updateSchedule(kind: .descaling, intervalDays: 0, intervalCups: 100, intervalWaterMl: 10_000)
        }
        await #expect(throws: MaintenanceScheduleError.self) {
            try await store.updateSchedule(kind: .descaling, intervalDays: 400, intervalCups: 100, intervalWaterMl: 10_000)
        }
    }

    @Test("Descaling safety interlock blocks high steam temp, active steam heating, stale telemetry, and active brew")
    func descalingThermalSafetyGate() {
        // 1. Steam boiler hot (125.0°C) + steam heating ON -> blocked for both reasons
        let hotAndOn = MaintenanceDescalingSafetyGate.evaluate(
            steamHeatingEnabled: true,
            steamTemperatureHundredthsC: 12_500,
            telemetryFresh: true,
            isExtracting: false
        )
        #expect(!hotAndOn.isSafe)
        #expect(hotAndOn.blockReasons.contains(.steamHeatingEnabled))
        #expect(hotAndOn.blockReasons.contains(.steamBoilerTooHot(currentHundredthsC: 12_500, maxSafeHundredthsC: 6_000)))

        // 2. Steam heating OFF, but temp still 60.01°C (above 60.00°C threshold) -> blocked
        let barelyTooHot = MaintenanceDescalingSafetyGate.evaluate(
            steamHeatingEnabled: false,
            steamTemperatureHundredthsC: 6_001,
            telemetryFresh: true,
            isExtracting: false
        )
        #expect(!barelyTooHot.isSafe)
        #expect(barelyTooHot.blockReasons == [.steamBoilerTooHot(currentHundredthsC: 6_001, maxSafeHundredthsC: 6_000)])

        // 3. Steam heating ON even if cool (35°C) -> blocked
        let coolButSwitchOn = MaintenanceDescalingSafetyGate.evaluate(
            steamHeatingEnabled: true,
            steamTemperatureHundredthsC: 3_500,
            telemetryFresh: true,
            isExtracting: false
        )
        #expect(!coolButSwitchOn.isSafe)
        #expect(coolButSwitchOn.blockReasons == [.steamHeatingEnabled])

        // 4. Stale telemetry -> blocked
        let stale = MaintenanceDescalingSafetyGate.evaluate(
            steamHeatingEnabled: false,
            steamTemperatureHundredthsC: 4_000,
            telemetryFresh: false,
            isExtracting: false
        )
        #expect(!stale.isSafe)
        #expect(stale.blockReasons == [.steamTemperatureUnavailable])

        // 5. Extraction active -> blocked
        let extracting = MaintenanceDescalingSafetyGate.evaluate(
            steamHeatingEnabled: false,
            steamTemperatureHundredthsC: 4_000,
            telemetryFresh: true,
            isExtracting: true
        )
        #expect(!extracting.isSafe)
        #expect(extracting.blockReasons == [.extractionActive])

        // 6. Exact safe boundary (60.00°C, steam OFF, fresh, idle) -> safeToProceed
        let safeBoundary = MaintenanceDescalingSafetyGate.evaluate(
            steamHeatingEnabled: false,
            steamTemperatureHundredthsC: 6_000,
            telemetryFresh: true,
            isExtracting: false
        )
        #expect(safeBoundary == .safeToProceed)
    }

    @Test("Visualizer credential key is strictly excluded from AppBackupSpec archives")
    func visualizerSecretExcludedFromBackup() {
        #expect(AppBackupSpec.excludedArtifacts.contains("visualizer_credentials_v1"))
        #expect(!AppBackupSpec.isAllowedArchivePath("files/visualizer_credentials_v1"))
        #expect(!AppBackupSpec.isAllowedArchivePath("prefs/visualizer_credentials_v1.json"))
    }
}
