import Foundation
import HoyiSession

// MARK: - Maintenance Item Models

public enum MaintenanceItemKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
    case dailyWaterBackflush = "daily_water_backflush"
    case detergentBackflush = "detergent_backflush"
    case descaling = "descaling"
    case filterReplacement = "filter_replacement"

    public var id: String { rawValue }

    public var defaultIntervalDays: Int {
        switch self {
        case .dailyWaterBackflush: return 1
        case .detergentBackflush: return 14
        case .descaling: return 90
        case .filterReplacement: return 60
        }
    }

    public var defaultIntervalCups: Int? {
        switch self {
        case .dailyWaterBackflush: return 5
        case .detergentBackflush: return 50
        case .descaling: return 200
        case .filterReplacement: return 150
        }
    }

    public var defaultIntervalWaterMl: Int? {
        switch self {
        case .dailyWaterBackflush: return nil
        case .detergentBackflush: return 5_000
        case .descaling: return 30_000
        case .filterReplacement: return 50_000
        }
    }

    public var titleZh: String {
        switch self {
        case .dailyWaterBackflush: return "日常清水反冲"
        case .detergentBackflush: return "药粉深度反冲"
        case .descaling: return "整机水路除垢"
        case .filterReplacement: return "水箱滤芯更换"
        }
    }

    public var titleEn: String {
        switch self {
        case .dailyWaterBackflush: return "Daily Water Backflush"
        case .detergentBackflush: return "Detergent Backflush"
        case .descaling: return "Descaling"
        case .filterReplacement: return "Water Filter Replacement"
        }
    }

    public var requiresDescalingThermalInterlock: Bool {
        self == .descaling
    }
}

public enum MaintenanceDueDimension: String, Codable, Equatable, Hashable, Sendable {
    case days
    case cups
    case water
}

public enum MaintenanceStatus: String, Codable, Equatable, Sendable {
    case neverRecorded
    case ok
    case dueSoon
    case overdue
}

public struct MaintenanceItemRecord: Codable, Equatable, Sendable {
    public let kind: MaintenanceItemKind
    public var lastCompletedAtMs: Int64?
    public var baselineCupCount: Int?
    public var baselineWaterMl: Int
    public var intervalDays: Int
    public var intervalCups: Int?
    public var intervalWaterMl: Int?
    public var completionCount: Int

    public init(
        kind: MaintenanceItemKind,
        lastCompletedAtMs: Int64? = nil,
        baselineCupCount: Int? = nil,
        baselineWaterMl: Int = 0,
        intervalDays: Int? = nil,
        intervalCups: Int? = nil,
        intervalWaterMl: Int? = nil,
        completionCount: Int = 0
    ) {
        self.kind = kind
        self.lastCompletedAtMs = lastCompletedAtMs
        self.baselineCupCount = baselineCupCount
        self.baselineWaterMl = max(0, baselineWaterMl)
        self.intervalDays = min(max(intervalDays ?? kind.defaultIntervalDays, 1), 365)
        self.intervalCups = intervalCups ?? kind.defaultIntervalCups
        self.intervalWaterMl = intervalWaterMl ?? kind.defaultIntervalWaterMl
        self.completionCount = max(0, completionCount)
    }

    /// Explicit initializer allowing `nil` thresholds to intentionally disable cup or water dimension.
    public init(
        kind: MaintenanceItemKind,
        lastCompletedAtMs: Int64?,
        baselineCupCount: Int?,
        baselineWaterMl: Int,
        explicitIntervalDays: Int,
        explicitIntervalCups: Int?,
        explicitIntervalWaterMl: Int?,
        completionCount: Int
    ) {
        self.kind = kind
        self.lastCompletedAtMs = lastCompletedAtMs
        self.baselineCupCount = baselineCupCount
        self.baselineWaterMl = max(0, baselineWaterMl)
        self.intervalDays = min(max(explicitIntervalDays, 1), 365)
        self.intervalCups = explicitIntervalCups.map { min(max($0, 1), 10_000) }
        self.intervalWaterMl = explicitIntervalWaterMl.map { min(max($0, 100), 1_000_000) }
        self.completionCount = max(0, completionCount)
    }
}

public struct MaintenanceItemEvaluation: Equatable, Sendable, Identifiable {
    public var id: MaintenanceItemKind { record.kind }
    public let record: MaintenanceItemRecord
    public let daysElapsed: Int?
    public let cupsElapsed: Int?
    public let waterElapsedMl: Int?
    public let status: MaintenanceStatus
    public let dueDimensions: [MaintenanceDueDimension]

    public init(
        record: MaintenanceItemRecord,
        daysElapsed: Int?,
        cupsElapsed: Int?,
        waterElapsedMl: Int?,
        status: MaintenanceStatus,
        dueDimensions: [MaintenanceDueDimension]
    ) {
        self.record = record
        self.daysElapsed = daysElapsed
        self.cupsElapsed = cupsElapsed
        self.waterElapsedMl = waterElapsedMl
        self.status = status
        self.dueDimensions = dueDimensions
    }

    public static func evaluate(
        record: MaintenanceItemRecord,
        nowMs: Int64,
        currentCupCount: Int?,
        currentTrackedWaterMl: Int
    ) -> MaintenanceItemEvaluation {
        let dayMs: Int64 = 86_400_000
        let daysElapsed: Int?
        if let lastMs = record.lastCompletedAtMs {
            daysElapsed = max(0, Int((nowMs - lastMs) / dayMs))
        } else {
            daysElapsed = nil
        }

        let cupsElapsed: Int?
        if let currentCupCount, let baselineCup = record.baselineCupCount {
            // If machine cup counter was manually reset below baseline, track safely from 0.
            cupsElapsed = currentCupCount >= baselineCup ? (currentCupCount - baselineCup) : max(0, currentCupCount)
        } else {
            cupsElapsed = nil
        }

        let waterElapsedMl: Int?
        if record.lastCompletedAtMs != nil {
            waterElapsedMl = max(0, currentTrackedWaterMl - record.baselineWaterMl)
        } else {
            waterElapsedMl = nil
        }

        guard record.lastCompletedAtMs != nil else {
            return MaintenanceItemEvaluation(
                record: record,
                daysElapsed: nil,
                cupsElapsed: nil,
                waterElapsedMl: nil,
                status: .neverRecorded,
                dueDimensions: []
            )
        }

        var overdueDims: [MaintenanceDueDimension] = []
        var dueSoonDims: [MaintenanceDueDimension] = []

        if let days = daysElapsed, record.intervalDays > 0 {
            let ratio = Double(days) / Double(record.intervalDays)
            if days >= record.intervalDays {
                overdueDims.append(.days)
            } else if ratio >= 0.8 {
                dueSoonDims.append(.days)
            }
        }
        if let cups = cupsElapsed, let limit = record.intervalCups, limit > 0 {
            let ratio = Double(cups) / Double(limit)
            if cups >= limit {
                overdueDims.append(.cups)
            } else if ratio >= 0.8 {
                dueSoonDims.append(.cups)
            }
        }
        if let water = waterElapsedMl, let limit = record.intervalWaterMl, limit > 0 {
            let ratio = Double(water) / Double(limit)
            if water >= limit {
                overdueDims.append(.water)
            } else if ratio >= 0.8 {
                dueSoonDims.append(.water)
            }
        }

        let status: MaintenanceStatus
        let dueDimensions: [MaintenanceDueDimension]
        if !overdueDims.isEmpty {
            status = .overdue
            dueDimensions = overdueDims
        } else if !dueSoonDims.isEmpty {
            status = .dueSoon
            dueDimensions = dueSoonDims
        } else {
            status = .ok
            dueDimensions = []
        }

        return MaintenanceItemEvaluation(
            record: record,
            daysElapsed: daysElapsed,
            cupsElapsed: cupsElapsed,
            waterElapsedMl: waterElapsedMl,
            status: status,
            dueDimensions: dueDimensions
        )
    }
}

public struct MaintenanceScheduleSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public var trackedWaterMl: Int
    public var items: [MaintenanceItemRecord]

    public init(
        schemaVersion: Int = currentSchemaVersion,
        trackedWaterMl: Int = 0,
        items: [MaintenanceItemRecord] = MaintenanceItemKind.allCases.map { MaintenanceItemRecord(kind: $0) }
    ) {
        self.schemaVersion = schemaVersion
        self.trackedWaterMl = max(0, trackedWaterMl)
        // Ensure all canonical kinds exist in stable order.
        var byKind: [MaintenanceItemKind: MaintenanceItemRecord] = [:]
        for item in items {
            byKind[item.kind] = item
        }
        self.items = MaintenanceItemKind.allCases.map { kind in
            byKind[kind] ?? MaintenanceItemRecord(kind: kind)
        }
    }
}

public enum MaintenanceScheduleError: Error, Equatable, Sendable {
    case invalidScheduleParameter(String)
    case persistenceFailed(String)
    case corruptedStore(String)
}

// MARK: - Descaling Thermal & Steam-Switch Safety Interlock

public enum MaintenanceDescalingBlockReason: Equatable, Sendable {
    case extractionActive
    case settingsUnavailable
    case steamHeatingEnabled
    case steamTemperatureUnavailable
    case steamBoilerTooHot(currentHundredthsC: Int, maxSafeHundredthsC: Int)
}

public enum MaintenanceDescalingSafetyDecision: Equatable, Sendable {
    case safeToProceed
    case blocked(reasons: [MaintenanceDescalingBlockReason])

    public var isSafe: Bool {
        if case .safeToProceed = self { return true }
        return false
    }

    public var blockReasons: [MaintenanceDescalingBlockReason] {
        if case .blocked(let reasons) = self { return reasons }
        return []
    }
}

/// Pure safety interlock evaluated before permitting the semi-automatic descaling wizard to begin.
/// Never sends BLE writes; strictly blocks descaling while extraction is active, steam heating is ON,
/// telemetry is stale/unavailable, or steam boiler temperature exceeds `maxSafeSteamHundredthsC` (default 60.0°C).
public enum MaintenanceDescalingSafetyGate {
    public static let defaultMaxSafeSteamHundredthsC: Int = 6_000 // 60.00°C

    public static func evaluate(
        steamHeatingEnabled: Bool?,
        steamTemperatureHundredthsC: Int?,
        telemetryFresh: Bool,
        isExtracting: Bool,
        maxSafeSteamHundredthsC: Int = defaultMaxSafeSteamHundredthsC
    ) -> MaintenanceDescalingSafetyDecision {
        var reasons: [MaintenanceDescalingBlockReason] = []
        if isExtracting {
            reasons.append(.extractionActive)
        }
        guard let steamHeatingEnabled else {
            reasons.append(.settingsUnavailable)
            return .blocked(reasons: reasons)
        }
        if steamHeatingEnabled {
            reasons.append(.steamHeatingEnabled)
        }
        guard telemetryFresh, let steamTemp = steamTemperatureHundredthsC else {
            reasons.append(.steamTemperatureUnavailable)
            return .blocked(reasons: reasons)
        }
        if steamTemp > maxSafeSteamHundredthsC {
            reasons.append(.steamBoilerTooHot(
                currentHundredthsC: steamTemp,
                maxSafeHundredthsC: maxSafeSteamHundredthsC
            ))
        }
        return reasons.isEmpty ? .safeToProceed : .blocked(reasons: reasons)
    }
}

// MARK: - Persistent Maintenance Schedule Store Actor

/// Atomic durable store (`files/maintenance_schedule_v1.json`) persisting maintenance intervals,
/// last completion timestamps, machine `cupCount` baselines, and cumulative dispensed water volume.
public actor MaintenanceScheduleStore {
    public static let fileName = "maintenance_schedule_v1.json"

    public let fileURL: URL
    private var state: MaintenanceScheduleSnapshot

    public init(sandbox: StorageSandbox) throws {
        try self.init(fileURL: sandbox.filesDirectory.appendingPathComponent(Self.fileName))
    }

    public init(fileURL: URL) throws {
        self.fileURL = fileURL.standardizedFileURL
        if let rawData = try DurableFileStore.readData(at: self.fileURL) {
            do {
                let decoded = try JSONDecoder().decode(MaintenanceScheduleSnapshot.self, from: rawData)
                guard decoded.schemaVersion == MaintenanceScheduleSnapshot.currentSchemaVersion else {
                    throw MaintenanceScheduleError.corruptedStore("Unsupported schema version \(decoded.schemaVersion)")
                }
                self.state = MaintenanceScheduleSnapshot(
                    schemaVersion: decoded.schemaVersion,
                    trackedWaterMl: decoded.trackedWaterMl,
                    items: decoded.items
                )
            } catch let err as MaintenanceScheduleError {
                throw err
            } catch {
                throw MaintenanceScheduleError.corruptedStore(error.localizedDescription)
            }
        } else {
            self.state = MaintenanceScheduleSnapshot()
        }
    }

    public func snapshot() -> MaintenanceScheduleSnapshot {
        state
    }

    public func evaluations(nowMs: Int64, currentCupCount: Int?) -> [MaintenanceItemEvaluation] {
        state.items.map { item in
            MaintenanceItemEvaluation.evaluate(
                record: item,
                nowMs: nowMs,
                currentCupCount: currentCupCount,
                currentTrackedWaterMl: state.trackedWaterMl
            )
        }
    }

    @discardableResult
    public func recordCompletion(
        kind: MaintenanceItemKind,
        atMs: Int64,
        currentCupCount: Int?,
        currentTrackedWaterMl: Int? = nil
    ) throws -> MaintenanceScheduleSnapshot {
        var next = state
        if let explicitWater = currentTrackedWaterMl {
            next.trackedWaterMl = max(next.trackedWaterMl, max(0, explicitWater))
        }
        guard let idx = next.items.firstIndex(where: { $0.kind == kind }) else {
            throw MaintenanceScheduleError.invalidScheduleParameter("Unknown maintenance kind \(kind.rawValue)")
        }
        next.items[idx].lastCompletedAtMs = atMs
        next.items[idx].baselineCupCount = currentCupCount
        next.items[idx].baselineWaterMl = next.trackedWaterMl
        next.items[idx].completionCount += 1
        try persist(next)
        state = next
        return state
    }

    @discardableResult
    public func updateSchedule(
        kind: MaintenanceItemKind,
        intervalDays: Int,
        intervalCups: Int?,
        intervalWaterMl: Int?
    ) throws -> MaintenanceScheduleSnapshot {
        guard (1...365).contains(intervalDays) else {
            throw MaintenanceScheduleError.invalidScheduleParameter("intervalDays must be in 1...365")
        }
        if let cups = intervalCups, !(1...10_000).contains(cups) {
            throw MaintenanceScheduleError.invalidScheduleParameter("intervalCups must be in 1...10000")
        }
        if let water = intervalWaterMl, !(100...1_000_000).contains(water) {
            throw MaintenanceScheduleError.invalidScheduleParameter("intervalWaterMl must be in 100...1000000")
        }
        var next = state
        guard let idx = next.items.firstIndex(where: { $0.kind == kind }) else {
            throw MaintenanceScheduleError.invalidScheduleParameter("Unknown maintenance kind \(kind.rawValue)")
        }
        let existing = next.items[idx]
        next.items[idx] = MaintenanceItemRecord(
            kind: kind,
            lastCompletedAtMs: existing.lastCompletedAtMs,
            baselineCupCount: existing.baselineCupCount,
            baselineWaterMl: existing.baselineWaterMl,
            explicitIntervalDays: intervalDays,
            explicitIntervalCups: intervalCups,
            explicitIntervalWaterMl: intervalWaterMl,
            completionCount: existing.completionCount
        )
        try persist(next)
        state = next
        return state
    }

    @discardableResult
    public func addDispensedWaterMl(_ deltaMl: Int) throws -> MaintenanceScheduleSnapshot {
        guard deltaMl > 0 else { return state }
        var next = state
        next.trackedWaterMl = min(next.trackedWaterMl + deltaMl, 100_000_000)
        try persist(next)
        state = next
        return state
    }

    private func persist(_ snapshot: MaintenanceScheduleSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(snapshot)
        } catch {
            throw MaintenanceScheduleError.persistenceFailed(error.localizedDescription)
        }
        guard DurableFileStore.writeAtomicDurable(data: data, to: fileURL) else {
            throw MaintenanceScheduleError.persistenceFailed("Failed atomic write to \(fileURL.lastPathComponent)")
        }
    }
}
