import CryptoKit
import Foundation
import HoyiProtocol
import HoyiSession

// MARK: - Real Extraction Classifier

/// Pure classifier distinguishing real coffee extractions from head flushes, blind-basket
/// backflushes, ultra-short accidental starts, or interrupted/unknown outcomes.
/// Matches Android `RealExtractionClassifier` (#377) thresholds and predicates exactly.
public enum RealExtractionClassifier {
    public static let appMinBrewingSeconds: Int = 8
    public static let passiveMinBrewingSeconds: Int = 15
    public static let passiveLowPressureProfileMinSeconds: Int = 20
    public static let passiveManualPourOverMinSeconds: Int = 25
    public static let minBeverageHundredthsGram: Int = 500
    public static let rightLeverTargetStopMinBeverageHundredthsGram: Int = 800
    public static let lowPressurePourMinBeverageHundredthsGram: Int = 1_500
    public static let lowPressureProfileMinWaterTenthsMl: Int = 400
    public static let passivePeakPressureTenthsBar: Int = 25
    public static let passiveSustainedPressureTenthsBar: Int = 20
    public static let passiveSustainedPressureMinMs: Int64 = 3_000
    public static let rightLeverFastSustainedPressureMinMs: Int64 = 2_000
    public static let passiveSustainedPressureMinRatio: Double = 0.25
    public static let passiveSustainedPressureMinSamples: Int = 3
    public static let highFlowRinseMaxPeakPressureTenthsBar: Int = 30
    public static let highFlowRinseAvgFlowTenthsMlPerSec: Double = 45.0
    public static let highFlowRinseWaterTenthsMl: Int = 450
    public static let highFlowRinseMedianPressureTenthsBar: Int = 15
    public static let backflushPeakPressureTenthsBar: Int = 50
    public static let backflushHighPressureTenthsBar: Int = 40
    public static let backflushMaxNetWaterTenthsMl: Int = 200
    public static let backflushMinPostPressureWaterTenthsMl: Int = 120

    public enum Source: String, Equatable, Sendable {
        case appCurve = "APP_CURVE"
        case rightLeverAuto = "RIGHT_LEVER_AUTO"
        case leftLeverManual = "LEFT_LEVER_MANUAL"
    }

    public enum Reason: String, Equatable, Sendable {
        case notEnded = "NOT_ENDED"
        case noBrewingObservation = "NO_BREWING_OBSERVATION"
        case outsidePassiveWindow = "OUTSIDE_PASSIVE_WINDOW"
        case shortManualRinse = "SHORT_MANUAL_RINSE"
        case tooShort = "TOO_SHORT"
        case lowBeverageWeight = "LOW_BEVERAGE_WEIGHT"
        case lowPressureRinse = "LOW_PRESSURE_RINSE"
        case suspectedBackflush = "SUSPECTED_BACKFLUSH"
        case qualified = "QUALIFIED"
    }

    public enum CompletionWeightSource: String, Equatable, Sendable {
        case rawScale = "RAW_SCALE"
        case beverage = "BEVERAGE"
    }

    public struct CompletionWeight: Equatable, Sendable {
        public let hundredthsGram: Int
        public let source: CompletionWeightSource

        public init(hundredthsGram: Int, source: CompletionWeightSource) {
            self.hundredthsGram = hundredthsGram
            self.source = source
        }
    }

    public struct Input: Equatable, Sendable {
        public let status: ShotStatus
        public let source: Source
        public let curveId: String
        public let observedRunning: Bool
        public let observedMachineElapsedSeconds: Int?
        public let observedSampleCoverageMs: Int64?
        public let machineTimingInterrupted: Bool?
        public let stopReason: String?
        public let isSequenceOrLowFlow: Bool
        public let isLowPressureProfile: Bool
        public let withinPassiveWindow: Bool
        public let points: [ShotPoint]
        public let completionWeight: CompletionWeight?

        public init(
            status: ShotStatus,
            source: Source,
            curveId: String,
            observedRunning: Bool = false,
            observedMachineElapsedSeconds: Int? = nil,
            observedSampleCoverageMs: Int64? = nil,
            machineTimingInterrupted: Bool? = nil,
            stopReason: String? = nil,
            isSequenceOrLowFlow: Bool? = nil,
            isLowPressureProfile: Bool? = nil,
            withinPassiveWindow: Bool = true,
            points: [ShotPoint] = [],
            completionWeight: CompletionWeight? = nil
        ) {
            let seqOrLow = isSequenceOrLowFlow ?? CurveSequenceDocument.isSequenceId(curveId)
            self.status = status
            self.source = source
            self.curveId = curveId
            self.observedRunning = observedRunning
            self.observedMachineElapsedSeconds = observedMachineElapsedSeconds
            self.observedSampleCoverageMs = observedSampleCoverageMs
            self.machineTimingInterrupted = machineTimingInterrupted
            self.stopReason = stopReason
            self.isSequenceOrLowFlow = seqOrLow
            self.isLowPressureProfile = isLowPressureProfile ?? seqOrLow
            self.withinPassiveWindow = withinPassiveWindow
            self.points = points
            self.completionWeight = completionWeight
        }
    }

    private struct ScaleEvidence: Equatable, Sendable {
        let netHundredthsGram: Int?
        let confirmedHundredthsGram: Int?

        var hasAny: Bool { netHundredthsGram != nil }
        var hasConfirmed: Bool { confirmedHundredthsGram != nil }
    }

    public struct Result: Equatable, Sendable {
        public let isRealExtraction: Bool
        public let reason: Reason
        public let activeBrewingSeconds: Int
        public let peakPressureTenthsBar: Int?
        public let netBeverageHundredthsGram: Int?
        public let hasScaleEvidence: Bool

        public init(
            isRealExtraction: Bool,
            reason: Reason,
            activeBrewingSeconds: Int,
            peakPressureTenthsBar: Int?,
            netBeverageHundredthsGram: Int?,
            hasScaleEvidence: Bool
        ) {
            self.isRealExtraction = isRealExtraction
            self.reason = reason
            self.activeBrewingSeconds = activeBrewingSeconds
            self.peakPressureTenthsBar = peakPressureTenthsBar
            self.netBeverageHundredthsGram = netBeverageHundredthsGram
            self.hasScaleEvidence = hasScaleEvidence
        }
    }

    /// Missing, zero (possibly frozen), and interrupted timers do not establish a short rinse.
    public static func isShortManualRinse(
        curveId: String,
        ended: Bool,
        seconds: Int?,
        interrupted: Bool?
    ) -> Bool {
        guard curveId == ShotHistoryStore.manualCurveId,
              ended,
              interrupted != true,
              let seconds else {
            return false
        }
        return seconds >= 1 && seconds < PassiveShotDetector.minManualCupSeconds
    }

    /// An old timer may reset late in a real cup; only clear short coverage proves a rinse.
    public static func hasShortRinseCoverage(coverageMs: Int64?) -> Bool {
        guard let coverageMs else { return false }
        return coverageMs >= 1 && coverageMs < Int64(PassiveShotDetector.minManualCupSeconds) * 1_000
    }

    public static func inferSource(curveId: String, slot: Int?, passiveClaimed: Bool) -> Source {
        if curveId == ShotHistoryStore.manualCurveId || slot == 6 {
            return .leftLeverManual
        }
        if curveId == ShotHistoryStore.leverAutoCurveId || slot == ShotHistoryStore.rightLeverSlot {
            return .rightLeverAuto
        }
        if passiveClaimed {
            return .rightLeverAuto
        }
        return .appCurve
    }

    /// True when the curve item represents a multi-stage sequence or a profile whose stages are all
    /// flow-controlled (`mL/s`) or low-pressure (`<= 2.0 bar`).
    public static func isLowPressureProfile(item: CurveLibraryItem) -> Bool {
        if CurveSequenceDocument.isSequenceId(item.id) || item.sequenceDocument != nil {
            return true
        }
        if item.id == ShotHistoryStore.manualCurveId || item.id == ShotHistoryStore.leverAutoCurveId {
            return false
        }
        if let doc = item.customDocument {
            guard doc.controlMode != .flowRaw, !doc.stages.isEmpty else { return false }
            return doc.stages.enumerated().allSatisfy { index, stage in
                doc.isFlowStage(index: index) || stage.target <= 20
            }
        }
        if let factory = item.factoryCurve {
            let count = min(max(factory.segmentCount, 0), 4)
            guard count > 0 else { return false }
            return (0..<count).allSatisfy { index in
                let isFlow = factory.variableFlowLogic && index > 0
                return isFlow || factory.targets[index] <= 20
            }
        }
        return false
    }

    public static func classify(_ input: Input) -> Result {
        let brewingPoints = extractBrewingPoints(input.points)
        let hasBrewingObservation: Bool
        if !input.points.isEmpty {
            hasBrewingObservation = !brewingPoints.isEmpty
        } else {
            hasBrewingObservation = input.observedRunning
                || (input.observedSampleCoverageMs ?? 0) > 0
                || (input.observedMachineElapsedSeconds ?? 0) > 0
        }

        let pointBrewingSeconds = Int(brewingDurationMs(input.points) / 1_000)
        let coverageSeconds = Int((input.observedSampleCoverageMs ?? 0) / 1_000)
        let machineSeconds = input.machineTimingInterrupted == true ? 0 : (input.observedMachineElapsedSeconds ?? 0)
        let activeBrewingSeconds = max(pointBrewingSeconds, max(machineSeconds, coverageSeconds))
        let peakPressureTenthsBar = brewingPoints.map(\.pressureTenthsBar).max()
        let scale = resolveScaleEvidence(
            source: input.source,
            completionWeight: input.completionWeight,
            points: input.points
        )
        let netBeverageHundredthsGram = scale.netHundredthsGram
        let hasScaleEvidence = scale.hasAny

        func reject(_ reason: Reason) -> Result {
            Result(
                isRealExtraction: false,
                reason: reason,
                activeBrewingSeconds: activeBrewingSeconds,
                peakPressureTenthsBar: peakPressureTenthsBar,
                netBeverageHundredthsGram: netBeverageHundredthsGram,
                hasScaleEvidence: hasScaleEvidence
            )
        }

        func qualify() -> Result {
            Result(
                isRealExtraction: true,
                reason: .qualified,
                activeBrewingSeconds: activeBrewingSeconds,
                peakPressureTenthsBar: peakPressureTenthsBar,
                netBeverageHundredthsGram: netBeverageHundredthsGram,
                hasScaleEvidence: hasScaleEvidence
            )
        }

        guard input.status == .ended else {
            return reject(.notEnded)
        }
        guard hasBrewingObservation else {
            return reject(.noBrewingObservation)
        }

        switch input.source {
        case .appCurve:
            return classifyAppCurve(
                input: input,
                brewingPoints: brewingPoints,
                activeBrewingSeconds: activeBrewingSeconds,
                scale: scale,
                reject: reject,
                qualify: qualify
            )

        case .rightLeverAuto:
            return classifyRightLeverAuto(
                input: input,
                brewingPoints: brewingPoints,
                activeBrewingSeconds: activeBrewingSeconds,
                peakPressureTenthsBar: peakPressureTenthsBar,
                scale: scale,
                reject: reject,
                qualify: qualify
            )

        case .leftLeverManual:
            return classifyLeftLeverManual(
                input: input,
                brewingPoints: brewingPoints,
                activeBrewingSeconds: activeBrewingSeconds,
                peakPressureTenthsBar: peakPressureTenthsBar,
                scale: scale,
                reject: reject,
                qualify: qualify
            )
        }
    }

    private static func classifyAppCurve(
        input: Input,
        brewingPoints: [ShotPoint],
        activeBrewingSeconds: Int,
        scale: ScaleEvidence,
        reject: (Reason) -> Result,
        qualify: () -> Result
    ) -> Result {
        if scale.hasAny {
            let beverage = scale.netHundredthsGram ?? 0
            if beverage < minBeverageHundredthsGram {
                return reject(.lowBeverageWeight)
            }
            return qualify()
        }
        if activeBrewingSeconds < appMinBrewingSeconds {
            return reject(.tooShort)
        }
        if !input.isSequenceOrLowFlow && isSuspectedBackflush(brewingPoints, strictManual: false) {
            return reject(.suspectedBackflush)
        }
        return qualify()
    }

    private static func classifyRightLeverAuto(
        input: Input,
        brewingPoints: [ShotPoint],
        activeBrewingSeconds: Int,
        peakPressureTenthsBar: Int?,
        scale: ScaleEvidence,
        reject: (Reason) -> Result,
        qualify: () -> Result
    ) -> Result {
        guard input.withinPassiveWindow else {
            return reject(.outsidePassiveWindow)
        }
        let targetWeightStop = isTargetWeightStopReason(input.stopReason)
        let isLowPressureRecipe = input.isLowPressureProfile || input.isSequenceOrLowFlow

        if activeBrewingSeconds < passiveMinBrewingSeconds {
            if !targetWeightStop || !scale.hasAny {
                return reject(.tooShort)
            }
            let beverage = scale.netHundredthsGram ?? 0
            if beverage < minBeverageHundredthsGram {
                return reject(.lowBeverageWeight)
            }
            if isLowPressureRecipe {
                let confirmed = scale.confirmedHundredthsGram ?? 0
                return confirmed >= lowPressurePourMinBeverageHundredthsGram ? qualify() : reject(.tooShort)
            }
            if beverage < rightLeverTargetStopMinBeverageHundredthsGram {
                return reject(.tooShort)
            }
            if brewingPoints.isEmpty {
                return reject(.lowPressureRinse)
            }
            if !hasRealPassivePressure(
                brewingPoints: brewingPoints,
                peakPressureTenthsBar: peakPressureTenthsBar,
                minSustainedMs: rightLeverFastSustainedPressureMinMs
            ) {
                return reject(.lowPressureRinse)
            }
            if isSuspectedBackflush(brewingPoints, strictManual: false)
                && !hasConfirmedBeverageAtLeast(scale, thresholdHundredths: minBeverageHundredthsGram) {
                return reject(.suspectedBackflush)
            }
            return qualify()
        }

        if scale.hasAny && (scale.netHundredthsGram ?? 0) < minBeverageHundredthsGram {
            return reject(.lowBeverageWeight)
        }

        if brewingPoints.isEmpty {
            return hasConfirmedBeverageAtLeast(scale, thresholdHundredths: minBeverageHundredthsGram)
                ? qualify()
                : reject(.lowPressureRinse)
        }

        if isLowPressureRecipe {
            if activeBrewingSeconds < passiveLowPressureProfileMinSeconds {
                return reject(.tooShort)
            }
            let confirmed = scale.confirmedHundredthsGram ?? 0
            let netWater = netWaterTenthsMl(brewingPoints)
            return (confirmed >= lowPressurePourMinBeverageHundredthsGram
                || netWater >= lowPressureProfileMinWaterTenthsMl)
                ? qualify()
                : reject(.lowPressureRinse)
        }

        if !hasRealPassivePressure(
            brewingPoints: brewingPoints,
            peakPressureTenthsBar: peakPressureTenthsBar,
            minSustainedMs: passiveSustainedPressureMinMs
        ) {
            return reject(.lowPressureRinse)
        }
        if isSuspectedBackflush(brewingPoints, strictManual: false)
            && !hasConfirmedBeverageAtLeast(scale, thresholdHundredths: minBeverageHundredthsGram) {
            return reject(.suspectedBackflush)
        }
        return qualify()
    }

    private static func classifyLeftLeverManual(
        input: Input,
        brewingPoints: [ShotPoint],
        activeBrewingSeconds: Int,
        peakPressureTenthsBar: Int?,
        scale: ScaleEvidence,
        reject: (Reason) -> Result,
        qualify: () -> Result
    ) -> Result {
        guard input.withinPassiveWindow else {
            return reject(.outsidePassiveWindow)
        }
        if isShortManualRinse(
            curveId: input.curveId,
            ended: true,
            seconds: input.observedMachineElapsedSeconds,
            interrupted: input.machineTimingInterrupted
        ) {
            return reject(.shortManualRinse)
        }
        if activeBrewingSeconds < passiveMinBrewingSeconds {
            return reject(.tooShort)
        }
        if scale.hasAny && (scale.netHundredthsGram ?? 0) < minBeverageHundredthsGram {
            return reject(.lowBeverageWeight)
        }
        if brewingPoints.isEmpty {
            return hasConfirmedBeverageAtLeast(scale, thresholdHundredths: minBeverageHundredthsGram)
                ? qualify()
                : reject(.lowPressureRinse)
        }

        let pressureQualified = hasRealPassivePressure(
            brewingPoints: brewingPoints,
            peakPressureTenthsBar: peakPressureTenthsBar,
            minSustainedMs: passiveSustainedPressureMinMs
        )
        if !pressureQualified {
            let confirmed = scale.confirmedHundredthsGram ?? 0
            let avgFlow = averageFlowTenthsMlPerSec(brewingPoints)
            let isManualPourOver = activeBrewingSeconds >= passiveManualPourOverMinSeconds
                && confirmed >= lowPressurePourMinBeverageHundredthsGram
                && avgFlow <= highFlowRinseAvgFlowTenthsMlPerSec
            return isManualPourOver ? qualify() : reject(.lowPressureRinse)
        }

        if isSuspectedBackflush(brewingPoints, strictManual: true)
            && !hasConfirmedBeverageAtLeast(scale, thresholdHundredths: minBeverageHundredthsGram) {
            return reject(.suspectedBackflush)
        }
        return qualify()
    }

    private static func hasConfirmedBeverageAtLeast(_ scale: ScaleEvidence, thresholdHundredths: Int) -> Bool {
        (scale.confirmedHundredthsGram ?? 0) >= thresholdHundredths
    }

    private static func hasRealPassivePressure(
        brewingPoints: [ShotPoint],
        peakPressureTenthsBar: Int?,
        minSustainedMs: Int64
    ) -> Bool {
        guard let peak = peakPressureTenthsBar, peak >= passivePeakPressureTenthsBar else {
            return false
        }

        let sustainedMs = sustainedPressureMs(brewingPoints, thresholdTenthsBar: passiveSustainedPressureTenthsBar)
        let highPressureCount = brewingPoints.filter { $0.pressureTenthsBar >= passiveSustainedPressureTenthsBar }.count
        let highPressureRatio = Double(highPressureCount) / Double(max(1, brewingPoints.count))
        let hasSustained = sustainedMs >= minSustainedMs
            || (highPressureCount >= passiveSustainedPressureMinSamples
                && highPressureRatio >= passiveSustainedPressureMinRatio)
        guard hasSustained else { return false }

        let avgFlow = averageFlowTenthsMlPerSec(brewingPoints)
        let netWater = netWaterTenthsMl(brewingPoints)
        let medianPressure = medianPressureTenthsBar(brewingPoints)
        if peak < highFlowRinseMaxPeakPressureTenthsBar
            && sustainedMs < passiveSustainedPressureMinMs
            && avgFlow >= highFlowRinseAvgFlowTenthsMlPerSec {
            return false
        }
        if netWater >= highFlowRinseWaterTenthsMl
            && medianPressure < highFlowRinseMedianPressureTenthsBar {
            return false
        }
        return true
    }

    private static func sustainedPressureMs(_ points: [ShotPoint], thresholdTenthsBar: Int) -> Int64 {
        guard points.count >= 2 else { return 0 }
        var totalMs: Int64 = 0
        for idx in 1..<points.count {
            let prev = points[idx - 1]
            let curr = points[idx]
            if prev.pressureTenthsBar >= thresholdTenthsBar
                && curr.pressureTenthsBar >= thresholdTenthsBar
                && curr.elapsedMs > prev.elapsedMs {
                totalMs += curr.elapsedMs - prev.elapsedMs
            }
        }
        return totalMs
    }

    private static func averageFlowTenthsMlPerSec(_ points: [ShotPoint]) -> Double {
        guard !points.isEmpty else { return 0.0 }
        let sum = points.reduce(0.0) { $0 + Double(max(0, $1.machineFlowTenthsMlPerSecond)) }
        return sum / Double(points.count)
    }

    private static func netWaterTenthsMl(_ points: [ShotPoint]) -> Int {
        guard points.count >= 2 else {
            return max(0, points.first?.waterTenthsMl ?? 0)
        }
        return max(0, points.last!.waterTenthsMl - points.first!.waterTenthsMl)
    }

    private static func medianPressureTenthsBar(_ points: [ShotPoint]) -> Int {
        guard !points.isEmpty else { return 0 }
        let sorted = points.map(\.pressureTenthsBar).sorted()
        return sorted[sorted.count / 2]
    }

    private static func isTargetWeightStopReason(_ reason: String?) -> Bool {
        guard let reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return reason == StopReason.targetWeight.rawValue || reason == "目标液重停机"
    }

    private static func extractBrewingPoints(_ points: [ShotPoint]) -> [ShotPoint] {
        guard !points.isEmpty else { return [] }
        let hasExplicitFlag = points.contains { $0.brewing != nil }
        if hasExplicitFlag {
            return points.filter { $0.brewing == true }
        }
        return points.filter {
            $0.pressureTenthsBar > 0 || $0.machineFlowTenthsMlPerSecond > 0 || $0.waterTenthsMl > 0
        }
    }

    private static func brewingDurationMs(_ points: [ShotPoint]) -> Int64 {
        guard points.count >= 2 else { return 0 }
        let hasExplicitFlag = points.contains { $0.brewing != nil }
        var totalMs: Int64 = 0
        for idx in 1..<points.count {
            let prev = points[idx - 1]
            let curr = points[idx]
            let prevBrewing = hasExplicitFlag
                ? (prev.brewing == true)
                : (prev.pressureTenthsBar > 0 || prev.machineFlowTenthsMlPerSecond > 0 || prev.waterTenthsMl > 0)
            let currBrewing = hasExplicitFlag
                ? (curr.brewing == true)
                : (curr.pressureTenthsBar > 0 || curr.machineFlowTenthsMlPerSecond > 0 || curr.waterTenthsMl > 0)
            if prevBrewing && currBrewing && curr.elapsedMs > prev.elapsedMs {
                totalMs += curr.elapsedMs - prev.elapsedMs
            }
        }
        return totalMs
    }

    private static func resolveScaleEvidence(
        source: Source,
        completionWeight: CompletionWeight?,
        points: [ShotPoint]
    ) -> ScaleEvidence {
        let confirmedPoints: [Int] = points.compactMap { point in
            guard point.beverageSource == .confirmed, let value = point.beverageHundredthsGram else { return nil }
            return max(0, value)
        }
        let estimatedPoints: [Int] = points.compactMap { point in
            guard point.beverageSource == .estimated, let value = point.beverageHundredthsGram else { return nil }
            return max(0, value)
        }

        let completionBeverage: Int? = (completionWeight?.source == .beverage)
            ? completionWeight.map { max(0, $0.hundredthsGram) }
            : nil

        if source == .appCurve {
            let net = completionBeverage
                ?? confirmedPoints.max()
                ?? estimatedPoints.max()
            let confirmed: Int?
            if !confirmedPoints.isEmpty {
                confirmed = completionBeverage ?? confirmedPoints.max()
            } else if estimatedPoints.isEmpty {
                confirmed = completionBeverage
            } else {
                confirmed = nil
            }
            return ScaleEvidence(netHundredthsGram: net, confirmedHundredthsGram: confirmed)
        }

        let confirmed: Int?
        if !confirmedPoints.isEmpty {
            confirmed = completionBeverage ?? tailMedian(confirmedPoints)
        } else if estimatedPoints.isEmpty {
            confirmed = completionBeverage
        } else {
            confirmed = nil
        }
        let estimatedStable: Int? = estimatedPoints.isEmpty ? nil : tailMedian(estimatedPoints)
        let net: Int? = confirmed ?? estimatedStable
        return ScaleEvidence(netHundredthsGram: net, confirmedHundredthsGram: confirmed)
    }

    private static func tailMedian(_ values: [Int]) -> Int {
        let tail = values.suffix(3).sorted()
        return tail[tail.count / 2]
    }

    private static func isSuspectedBackflush(_ brewingPoints: [ShotPoint], strictManual: Bool) -> Bool {
        guard brewingPoints.count >= 2,
              let peakPressure = brewingPoints.map(\.pressureTenthsBar).max(),
              peakPressure >= backflushPeakPressureTenthsBar else {
            return false
        }

        let netWaterTenthsMl = max(0, brewingPoints.last!.waterTenthsMl - brewingPoints.first!.waterTenthsMl)
        let tailSlice = brewingPoints[(brewingPoints.count / 2)...]
        let tailNonZeroFlowRatio = Double(tailSlice.filter { $0.machineFlowTenthsMlPerSecond > 0 }.count)
            / Double(tailSlice.count)

        let firstHighIdx = brewingPoints.firstIndex { $0.pressureTenthsBar >= backflushHighPressureTenthsBar }
        let postHighSlice = firstHighIdx.map { brewingPoints[$0...] } ?? tailSlice
        let postHighWaterTenthsMl = firstHighIdx.map {
            max(0, brewingPoints.last!.waterTenthsMl - brewingPoints[$0].waterTenthsMl)
        } ?? netWaterTenthsMl
        let postHighNonZeroFlowRatio = Double(postHighSlice.filter { $0.machineFlowTenthsMlPerSecond > 0 }.count)
            / Double(postHighSlice.count)

        if strictManual {
            return (netWaterTenthsMl < backflushMaxNetWaterTenthsMl && tailNonZeroFlowRatio <= 0.15)
                || (postHighWaterTenthsMl < backflushMinPostPressureWaterTenthsMl && tailNonZeroFlowRatio < 0.25)
        }
        return netWaterTenthsMl < backflushMaxNetWaterTenthsMl
            && (tailNonZeroFlowRatio <= 0.10
                || (postHighWaterTenthsMl < backflushMinPostPressureWaterTenthsMl
                    && postHighNonZeroFlowRatio <= 0.10))
    }
}

// MARK: - Bean Preparation Models

public struct BeanPreparationDose: Equatable, Sendable {
    public let eventId: String
    public let batchId: String
    public let beanId: String
    public let beanName: String
    public let amountMg: Int64
    public var attempted: Bool
    public var confirmed: Bool
    public var shotId: String?
    public var associated: Bool
    public var deductOnBrew: Bool
    public var stockDeducted: Bool

    public init(
        eventId: String,
        batchId: String,
        beanId: String,
        beanName: String,
        amountMg: Int64,
        attempted: Bool = false,
        confirmed: Bool = false,
        shotId: String? = nil,
        associated: Bool = false,
        deductOnBrew: Bool = false,
        stockDeducted: Bool? = nil
    ) {
        self.eventId = eventId
        self.batchId = batchId
        self.beanId = beanId
        self.beanName = beanName
        self.amountMg = amountMg
        self.attempted = attempted
        self.confirmed = confirmed
        self.shotId = shotId
        self.associated = associated
        self.deductOnBrew = deductOnBrew
        self.stockDeducted = stockDeducted ?? confirmed
    }

    public var isReadyForBrew: Bool {
        shotId == nil && (deductOnBrew || confirmed)
    }

    public var isLegacyPreDeducted: Bool {
        confirmed && !deductOnBrew
    }
}

public struct BeanPreparationShotEvidence: Equatable, Sendable {
    public let status: ShotStatus
    public let curveId: String
    public let slot: Int?
    public let observedRunning: Bool
    public let observedMachineElapsedSeconds: Int?
    public let observedSampleCoverageMs: Int64?
    public let machineTimingInterrupted: Bool?
    public let stopReason: String?
    public let endedAtMs: Int64?
    public let isLowPressureProfile: Bool
    public let points: [ShotPoint]
    public let completionWeight: RealExtractionClassifier.CompletionWeight?

    public init(
        status: ShotStatus,
        curveId: String,
        slot: Int? = nil,
        observedRunning: Bool = false,
        observedMachineElapsedSeconds: Int? = nil,
        observedSampleCoverageMs: Int64? = nil,
        machineTimingInterrupted: Bool? = nil,
        stopReason: String? = nil,
        endedAtMs: Int64? = nil,
        isLowPressureProfile: Bool? = nil,
        points: [ShotPoint] = [],
        completionWeight: RealExtractionClassifier.CompletionWeight? = nil
    ) {
        self.status = status
        self.curveId = curveId
        self.slot = slot
        self.observedRunning = observedRunning
        self.observedMachineElapsedSeconds = observedMachineElapsedSeconds
        self.observedSampleCoverageMs = observedSampleCoverageMs
        self.machineTimingInterrupted = machineTimingInterrupted
        self.stopReason = stopReason
        self.endedAtMs = endedAtMs
        self.isLowPressureProfile = isLowPressureProfile ?? CurveSequenceDocument.isSequenceId(curveId)
        self.points = points
        self.completionWeight = completionWeight
    }
}

public enum BeanSettlementOutcome: String, Equatable, Sendable {
    case none = "NONE"
    case waiting = "WAITING"
    case releasedNonExtraction = "RELEASED_NON_EXTRACTION"
    case settledDeducted = "SETTLED_DEDUCTED"
    case settledLegacyPreDeducted = "SETTLED_LEGACY_PRE_DEDUCTED"
    case settledInsufficientStock = "SETTLED_INSUFFICIENT_STOCK"
}

public struct BeanSettlementReport: Equatable, Sendable {
    public let outcome: BeanSettlementOutcome
    public let shotId: String?
    public let beanName: String?
    public let amountMg: Int64?
    public let classifierReason: RealExtractionClassifier.Reason?

    public var settled: Bool {
        outcome == .settledDeducted
            || outcome == .settledLegacyPreDeducted
            || outcome == .settledInsufficientStock
    }

    public init(
        outcome: BeanSettlementOutcome,
        shotId: String? = nil,
        beanName: String? = nil,
        amountMg: Int64? = nil,
        classifierReason: RealExtractionClassifier.Reason? = nil
    ) {
        self.outcome = outcome
        self.shotId = shotId
        self.beanName = beanName
        self.amountMg = amountMg
        self.classifierReason = classifierReason
    }
}

public enum BeanRevertOutcome: String, Equatable, Sendable {
    case reverted = "REVERTED"
    case alreadyReverted = "ALREADY_REVERTED"
    case notEligible = "NOT_ELIGIBLE"
}

public enum BeanPreparationError: Error, Equatable, Sendable {
    case corruptedStore(String)
    case invalidArgument(String)
    case invalidState(String)
    case persistenceFailed(String)
}

// MARK: - BeanPreparationStore Actor

/// Durable delayed bean deduction & settlement store (`files/bean_preparation_v1.json`).
///
/// Format: `{"version": 1, "payload": "<rawJson>", "sha256": "<sha256(utf8(payload))>"}`
/// (plain UTF-8 SHA-256 of the raw `payload` string, verified in constant time).
///
/// Serializes multi-actor operations against `BeanInventoryStore` and `BrewJournalStore`
/// with an async FIFO turnstile so actor reentrancy across `await` cannot interleave state transitions.
public actor BeanPreparationStore {
    public static let fileName = "bean_preparation_v1.json"
    public static let passiveClaimWindowMs: Int64 = 2 * 60 * 60 * 1_000

    public static func consumeEventId(shotId: String) -> String { "shot-dose:\(shotId)" }
    public static func revertEventId(shotId: String) -> String { "shot-revert:\(shotId)" }

    typealias Writer = @Sendable (Data, URL) -> Bool

    private struct State: Equatable, Sendable {
        var dose: BeanPreparationDose?
        var usedIds: Set<String>
        var confirmedAtMs: Int64?
        var preparedAtMs: Int64?
        var passiveClaimed: Bool
    }

    public let fileURL: URL
    public private(set) var revision: Int64 = 0

    private let clock: @Sendable () -> Int64
    private let writer: Writer
    private var state: State

    private var operationBusy = false
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        sandbox: StorageSandbox,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) throws {
        try self.init(
            fileURL: sandbox.filesDirectory.appendingPathComponent(Self.fileName),
            clock: clock
        )
    }

    public init(
        fileURL: URL,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) throws {
        try self.init(
            fileURL: fileURL,
            clock: clock,
            writer: { data, url in DurableFileStore.writeAtomicDurable(data: data, to: url) }
        )
    }

    init(
        fileURL: URL,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs,
        writer: @escaping Writer
    ) throws {
        self.fileURL = fileURL.standardizedFileURL
        self.clock = clock
        self.writer = writer

        if let rawData = try DurableFileStore.readData(at: self.fileURL) {
            self.state = try Self.decode(rawData)
        } else {
            self.state = State(dose: nil, usedIds: [], confirmedAtMs: nil, preparedAtMs: nil, passiveClaimed: false)
        }
    }

    // MARK: - Queries

    public func current() -> BeanPreparationDose? {
        state.dose
    }

    public func confirmedAtMs() -> Int64? {
        state.dose?.confirmed == true ? state.confirmedAtMs : nil
    }

    public func readyAtMs() -> Int64? {
        guard let dose = state.dose else { return nil }
        if dose.deductOnBrew { return state.preparedAtMs }
        if dose.confirmed { return state.confirmedAtMs }
        return nil
    }

    public func isPassiveClaimed(shotId: String) -> Bool {
        !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && state.passiveClaimed
            && state.dose?.shotId == shotId
    }

    /// Surfaces only legacy unconfirmed preparations on the Dynamic Island when no extraction is active.
    /// Deferred `deductOnBrew` intents are ready for brew and do not raise an unconfirmed warning.
    public func unconfirmedDoseForIsland(active: Bool) -> BeanPreparationDose? {
        guard !active, let dose = state.dose, dose.shotId == nil, !dose.isReadyForBrew else {
            return nil
        }
        return dose
    }

    public func withinPassiveWindow(
        atMs: Int64? = nil,
        maxAgeMs: Int64 = BeanPreparationStore.passiveClaimWindowMs
    ) -> Bool {
        guard maxAgeMs > 0, let readyAt = readyAtMs() else { return false }
        let now = atMs ?? clock()
        let (ageMs, overflow) = now.subtractingReportingOverflow(readyAt)
        return !overflow && ageMs >= 0 && ageMs <= maxAgeMs
    }

    // MARK: - Preparation & Claiming

    /// Declares a deferred dose preparation intent without mutating inventory.
    public func prepare(
        eventId: String,
        batchId: String,
        beanId: String,
        beanName: String,
        amountMg: Int64,
        inventory: BeanInventoryStore
    ) async throws -> BeanPreparationDose {
        try await withSerialized {
            if let existing = state.dose {
                if existing.shotId != nil && !existing.associated {
                    throw BeanPreparationError.invalidState("Journal association still pending")
                }
                if !existing.deductOnBrew && existing.attempted && !existing.associated {
                    throw BeanPreparationError.invalidState("Resolve existing consumption first")
                }
            }
            guard !state.usedIds.contains(eventId) else {
                throw BeanPreparationError.invalidArgument("Preparation ID already used")
            }
            let batches = await inventory.batches()
            guard let batch = batches.first(where: { $0.batch.id == batchId && $0.batch.bean.id == beanId }) else {
                throw BeanPreparationError.invalidArgument("Selected bean batch unavailable")
            }
            guard amountMg > 0 && amountMg <= batch.balanceMg else {
                throw BeanPreparationError.invalidArgument("Insufficient batch balance")
            }
            let dose = BeanPreparationDose(
                eventId: eventId,
                batchId: batchId,
                beanId: beanId,
                beanName: beanName,
                amountMg: amountMg,
                attempted: false,
                confirmed: false,
                shotId: nil,
                associated: false,
                deductOnBrew: true,
                stockDeducted: false
            )
            try Self.validate(dose)
            try commit(
                State(
                    dose: dose,
                    usedIds: state.usedIds.union([eventId]),
                    confirmedAtMs: nil,
                    preparedAtMs: clock(),
                    passiveClaimed: false
                )
            )
            return dose
        }
    }

    public func selectAndConfirm(
        eventId: String,
        batchId: String,
        beanId: String,
        beanName: String,
        amountMg: Int64,
        inventory: BeanInventoryStore
    ) async throws -> BeanPreparationDose {
        try await prepare(
            eventId: eventId,
            batchId: batchId,
            beanId: beanId,
            beanName: beanName,
            amountMg: amountMg,
            inventory: inventory
        )
    }

    public func select(
        eventId: String,
        batchId: String,
        beanId: String,
        beanName: String,
        amountMg: Int64
    ) async throws {
        try await withSerialized {
            if let existing = state.dose {
                if existing.attempted && !existing.associated {
                    throw BeanPreparationError.invalidState("Resolve existing consumption first")
                }
                if existing.shotId != nil && !existing.associated {
                    throw BeanPreparationError.invalidState("Journal association still pending")
                }
            }
            guard !state.usedIds.contains(eventId) else {
                throw BeanPreparationError.invalidArgument("Preparation ID already used")
            }
            let dose = BeanPreparationDose(
                eventId: eventId,
                batchId: batchId,
                beanId: beanId,
                beanName: beanName,
                amountMg: amountMg
            )
            try Self.validate(dose)
            try commit(
                State(
                    dose: dose,
                    usedIds: state.usedIds.union([eventId]),
                    confirmedAtMs: nil,
                    preparedAtMs: nil,
                    passiveClaimed: false
                )
            )
        }
    }

    public func cancel() async throws {
        try await withSerialized {
            if let dose = state.dose {
                if !dose.deductOnBrew && dose.attempted && !dose.confirmed {
                    throw BeanPreparationError.invalidState("Consumption outcome needs reconciliation")
                }
                if dose.shotId != nil && !dose.associated {
                    throw BeanPreparationError.invalidState("Journal association still pending")
                }
            }
            var next = state
            next.dose = nil
            next.confirmedAtMs = nil
            next.preparedAtMs = nil
            next.passiveClaimed = false
            try commit(next)
        }
    }

    public func claim(shotId: String) async throws -> BeanPreparationDose? {
        try await withSerialized {
            guard !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BeanPreparationError.invalidArgument("shotId must not be blank")
            }
            guard var dose = state.dose, dose.deductOnBrew || dose.confirmed else {
                return nil
            }
            if let existingShotId = dose.shotId {
                return existingShotId == shotId ? dose : nil
            }
            dose.shotId = shotId
            var next = state
            next.dose = dose
            next.passiveClaimed = false
            try commit(next)
            return dose
        }
    }

    /// Claims a ready, unclaimed dose for a passive physical-lever shot only when the dose has
    /// a valid timestamp and `0 <= nowMs - readyAt <= maxAgeMs` (rejects nil, negative drift, and >2h).
    public func claimPassive(
        shotId: String,
        nowMs: Int64? = nil,
        maxAgeMs: Int64 = BeanPreparationStore.passiveClaimWindowMs
    ) async throws -> BeanPreparationDose? {
        try await withSerialized {
            guard !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BeanPreparationError.invalidArgument("shotId must not be blank")
            }
            guard maxAgeMs > 0 else {
                throw BeanPreparationError.invalidArgument("maxAgeMs must be positive")
            }
            guard var dose = state.dose, dose.deductOnBrew || dose.confirmed else {
                return nil
            }
            if let existingShotId = dose.shotId {
                return (existingShotId == shotId && state.passiveClaimed) ? dose : nil
            }
            let readyAt = dose.deductOnBrew ? state.preparedAtMs : state.confirmedAtMs
            guard let readyAt else {
                return nil
            }
            let effectiveNow = nowMs ?? clock()
            let (ageMs, overflow) = effectiveNow.subtractingReportingOverflow(readyAt)
            if overflow || ageMs < 0 || ageMs > maxAgeMs {
                return nil
            }
            dose.shotId = shotId
            var next = state
            next.dose = dose
            next.passiveClaimed = true
            try commit(next)
            return dose
        }
    }

    @discardableResult
    public func releaseClaim(shotId: String) async throws -> Bool {
        try await withSerialized {
            try releaseClaimLocked(shotId: shotId)
        }
    }

    @discardableResult
    public func releasePassiveClaim(shotId: String) async throws -> Bool {
        try await withSerialized {
            guard var dose = state.dose, dose.shotId == shotId, !dose.associated, state.passiveClaimed else {
                return false
            }
            dose.shotId = nil
            var next = state
            next.dose = dose
            next.passiveClaimed = false
            try commit(next)
            return true
        }
    }

    // MARK: - Settlement & Reversal

    /// Settles the currently claimed shot once it reaches a terminal state.
    /// Non-extractions release the claim with zero deduction; qualified `ENDED` shots deduct
    /// idempotently using `shot-dose:<shotId>` and associate `BrewJournalStore`.
    public func settlePending(
        journal: BrewJournalStore,
        inventory: BeanInventoryStore,
        evidenceProvider: @escaping @Sendable (String) -> BeanPreparationShotEvidence? = { _ in nil }
    ) async throws -> BeanSettlementReport {
        try await withSerialized {
            guard let dose = state.dose, let shotId = dose.shotId, !dose.associated else {
                return BeanSettlementReport(outcome: .none)
            }

            if !dose.deductOnBrew {
                return try await settleLegacyPreDeductedLocked(
                    dose: dose,
                    shotId: shotId,
                    journal: journal,
                    inventory: inventory
                )
            }

            let evidence = evidenceProvider(shotId)
            if state.passiveClaimed, await journal.isHiddenRinse(id: shotId) {
                try releaseClaimLocked(shotId: shotId)
                return BeanSettlementReport(
                    outcome: .releasedNonExtraction,
                    shotId: shotId,
                    beanName: dose.beanName,
                    amountMg: dose.amountMg,
                    classifierReason: .shortManualRinse
                )
            }
            let found = await journal.find(id: shotId)
            if found == nil && state.passiveClaimed {
                try releaseClaimLocked(shotId: shotId)
                return BeanSettlementReport(
                    outcome: .releasedNonExtraction,
                    shotId: shotId,
                    beanName: dose.beanName,
                    amountMg: dose.amountMg,
                    classifierReason: .shortManualRinse
                )
            }
            guard let entry = found else {
                throw BeanPreparationError.invalidState("Cannot invent a shot through preparation")
            }

            let status = evidence?.status ?? entry.observation.status
            if status.isUnsettled {
                return BeanSettlementReport(
                    outcome: .waiting,
                    shotId: shotId,
                    beanName: dose.beanName,
                    amountMg: dose.amountMg
                )
            }
            if status == .notStarted || status == .unknown {
                try releaseClaimLocked(shotId: shotId)
                return BeanSettlementReport(
                    outcome: .releasedNonExtraction,
                    shotId: shotId,
                    beanName: dose.beanName,
                    amountMg: dose.amountMg,
                    classifierReason: .notEnded
                )
            }

            let curveId = evidence?.curveId ?? entry.observation.curveId
            let source = RealExtractionClassifier.inferSource(
                curveId: curveId,
                slot: evidence?.slot ?? entry.observation.slot,
                passiveClaimed: state.passiveClaimed
            )
            let withinWindow: Bool
            if source == .appCurve {
                withinWindow = true
            } else {
                withinWindow = withinPassiveWindow(atMs: entry.observation.startedAtMs)
                    || withinPassiveWindow(atMs: entry.observation.endedAtMs ?? clock())
            }
            let classification = RealExtractionClassifier.classify(
                RealExtractionClassifier.Input(
                    status: status,
                    source: source,
                    curveId: curveId,
                    observedRunning: evidence?.observedRunning ?? false,
                    observedMachineElapsedSeconds: evidence?.observedMachineElapsedSeconds
                        ?? entry.observation.observedMachineElapsedSeconds,
                    observedSampleCoverageMs: evidence?.observedSampleCoverageMs
                        ?? entry.observation.observedSampleCoverageMs,
                    machineTimingInterrupted: evidence?.machineTimingInterrupted
                        ?? entry.observation.machineTimingInterrupted,
                    stopReason: evidence?.stopReason ?? entry.observation.reason,
                    isLowPressureProfile: evidence?.isLowPressureProfile
                        ?? CurveSequenceDocument.isSequenceId(curveId),
                    withinPassiveWindow: withinWindow,
                    points: evidence?.points ?? [],
                    completionWeight: evidence?.completionWeight
                )
            )

            guard classification.isRealExtraction else {
                try releaseClaimLocked(shotId: shotId)
                return BeanSettlementReport(
                    outcome: .releasedNonExtraction,
                    shotId: shotId,
                    beanName: dose.beanName,
                    amountMg: dose.amountMg,
                    classifierReason: classification.reason
                )
            }

            let consumeId = Self.consumeEventId(shotId: shotId)
            let occurredAt = evidence?.endedAtMs ?? entry.observation.endedAtMs ?? clock()
            var deducted = false
            var deductedAt: Int64?

            let existingEvents = await inventory.events()
            if let existingEvent = existingEvents.first(where: { $0.eventId == consumeId }) {
                if existingEvent.batchId == dose.batchId
                    && existingEvent.deltaMg == -dose.amountMg
                    && existingEvent.kind == .consume {
                    deducted = true
                    deductedAt = existingEvent.occurredAtEpochMs ?? occurredAt
                }
            } else {
                let batches = await inventory.batches()
                if let batch = batches.first(where: { $0.batch.id == dose.batchId && $0.batch.bean.id == dose.beanId }),
                   batch.balanceMg >= dose.amountMg {
                    do {
                        let event = try await inventory.consume(
                            eventId: consumeId,
                            batchId: dose.batchId,
                            amountMg: dose.amountMg,
                            occurredAtEpochMs: occurredAt
                        )
                        deducted = true
                        deductedAt = event.occurredAtEpochMs ?? occurredAt
                    } catch BeanInventoryError.insufficientStock {
                        deducted = false
                    }
                }
            }

            var updatedNotes = entry.notes
            updatedNotes.beanId = updatedNotes.beanId ?? dose.beanId
            updatedNotes.beanName = updatedNotes.beanName ?? dose.beanName
            updatedNotes.doseMg = updatedNotes.doseMg ?? dose.amountMg
            try await journal.edit(id: shotId, notes: updatedNotes)

            var settledDose = dose
            settledDose.attempted = deducted
            settledDose.confirmed = deducted
            settledDose.associated = true
            settledDose.stockDeducted = deducted
            var next = state
            next.dose = settledDose
            next.confirmedAtMs = deductedAt ?? state.confirmedAtMs
            try commit(next)

            return BeanSettlementReport(
                outcome: deducted ? .settledDeducted : .settledInsufficientStock,
                shotId: shotId,
                beanName: dose.beanName,
                amountMg: dose.amountMg,
                classifierReason: classification.reason
            )
        }
    }

    public func hasDeductedShot(shotId: String, inventory: BeanInventoryStore) async -> Bool {
        guard !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let targetId = Self.consumeEventId(shotId: shotId)
        return await inventory.events().contains {
            $0.eventId == targetId && $0.kind == .consume && $0.deltaMg < 0
        }
    }

    public func isShotReverted(shotId: String, inventory: BeanInventoryStore) async -> Bool {
        guard !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let targetId = Self.revertEventId(shotId: shotId)
        return await inventory.events().contains { $0.eventId == targetId }
    }

    public func canRevertShot(shotId: String, inventory: BeanInventoryStore) async -> Bool {
        guard !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if await isShotReverted(shotId: shotId, inventory: inventory) { return false }
        if await hasDeductedShot(shotId: shotId, inventory: inventory) { return true }
        if let dose = state.dose, dose.shotId == shotId, dose.associated, dose.deductOnBrew {
            return true
        }
        return isPassiveClaimed(shotId: shotId)
    }

    /// Reverts a settled shot idempotently using `shot-revert:<shotId>`, clears only bean/dose
    /// association on `BrewJournalStore` (preserving tasting, grind, and rating notes), and
    /// restores the deferred preparation intent when `restorePending` is true, not an auto-default
    /// dose, and no newer pending or in-flight dose exists.
    public func revertSettledShot(
        shotId: String,
        inventory: BeanInventoryStore,
        journal: BrewJournalStore,
        reason: String,
        restorePending: Bool = true
    ) async throws -> BeanRevertOutcome {
        try await withSerialized {
            guard !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .notEligible
            }
            let revertId = Self.revertEventId(shotId: shotId)
            let consumeId = Self.consumeEventId(shotId: shotId)
            let events = await inventory.events()
            if events.contains(where: { $0.eventId == revertId }) {
                let matchingConsume = events.first(where: {
                    $0.eventId == consumeId && $0.kind == .consume && $0.deltaMg < 0
                })
                let current = state.dose
                let matchesCurrentDose = current?.shotId == shotId && current?.associated == true
                var journalBeanId: String?
                var journalBeanName: String?

                if let entry = await journal.find(id: shotId) {
                    let notes = entry.notes
                    let hasBeanFields = notes.beanId != nil || notes.beanName != nil || notes.doseMg != nil
                    if hasBeanFields {
                        let matchesConsumeEvent: Bool
                        if let matchingConsume {
                            let batchBeanId = await inventory.batch(id: matchingConsume.batchId)?.batch.bean.id
                            matchesConsumeEvent = notes.doseMg == -matchingConsume.deltaMg
                                && (batchBeanId == nil || notes.beanId == batchBeanId)
                        } else {
                            matchesConsumeEvent = false
                        }
                        if matchesCurrentDose || matchesConsumeEvent {
                            (journalBeanId, journalBeanName) = try await clearJournalBeanFields(
                                journal: journal,
                                shotId: shotId
                            )
                        }
                    }
                }

                if matchesCurrentDose, let matchingConsume {
                    let shouldRestore = restorePending && !DefaultBeanResolver.isAutoDefaultEventId(current?.eventId)
                    if shouldRestore {
                        try await restoreDeferredDoseIfEligible(
                            shotId: shotId,
                            consumeEvent: matchingConsume,
                            refundMg: -matchingConsume.deltaMg,
                            journalBeanId: journalBeanId,
                            journalBeanName: journalBeanName,
                            inventory: inventory
                        )
                    } else {
                        var next = state
                        next.dose = nil
                        next.confirmedAtMs = nil
                        next.preparedAtMs = nil
                        next.passiveClaimed = false
                        try commit(next)
                    }
                }
                return .alreadyReverted
            }

            guard let consumeEvent = events.first(where: {
                $0.eventId == consumeId && $0.kind == .consume && $0.deltaMg < 0
            }) else {
                if var current = state.dose, current.shotId == shotId, current.associated, current.deductOnBrew {
                    _ = try await clearJournalBeanFields(journal: journal, shotId: shotId)
                    let shouldRestore = restorePending && !DefaultBeanResolver.isAutoDefaultEventId(current.eventId)
                    var next = state
                    if shouldRestore {
                        current.attempted = false
                        current.confirmed = false
                        current.shotId = nil
                        current.associated = false
                        current.deductOnBrew = true
                        current.stockDeducted = false
                        next.dose = current
                        next.confirmedAtMs = nil
                        next.preparedAtMs = clock()
                        next.passiveClaimed = false
                    } else {
                        next.dose = nil
                        next.confirmedAtMs = nil
                        next.preparedAtMs = nil
                        next.passiveClaimed = false
                    }
                    try commit(next)
                    return .reverted
                }
                if let current = state.dose, current.shotId == shotId, state.passiveClaimed {
                    return try await undoPassiveAssociationLocked(
                        shotId: shotId,
                        journal: journal,
                        inventory: inventory
                    ) ? .reverted : .notEligible
                }
                return .notEligible
            }

            let refundMg = -consumeEvent.deltaMg
            let effectiveReason = reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "撤销误关联萃取"
                : reason
            _ = try await inventory.adjust(
                eventId: revertId,
                batchId: consumeEvent.batchId,
                deltaMg: refundMg,
                reason: effectiveReason,
                occurredAtEpochMs: clock()
            )
            let (journalBeanId, journalBeanName) = try await clearJournalBeanFields(journal: journal, shotId: shotId)

            let matchingCurrent = state.dose?.shotId == shotId ? state.dose : nil
            let shouldRestore = restorePending && !DefaultBeanResolver.isAutoDefaultEventId(matchingCurrent?.eventId)
            if !shouldRestore {
                if matchingCurrent != nil {
                    var next = state
                    next.dose = nil
                    next.confirmedAtMs = nil
                    next.preparedAtMs = nil
                    next.passiveClaimed = false
                    try commit(next)
                }
                return .reverted
            }

            try await restoreDeferredDoseIfEligible(
                shotId: shotId,
                consumeEvent: consumeEvent,
                refundMg: refundMg,
                journalBeanId: journalBeanId,
                journalBeanName: journalBeanName,
                inventory: inventory
            )
            return .reverted
        }
    }

    private func restoreDeferredDoseIfEligible(
        shotId: String,
        consumeEvent: InventoryEvent,
        refundMg: Int64,
        journalBeanId: String?,
        journalBeanName: String?,
        inventory: BeanInventoryStore
    ) async throws {
        let current = state.dose
        let hasNewerPending = current != nil && current?.shotId == nil
        let hasOtherInFlight = current != nil
            && current?.shotId != nil
            && current?.shotId != shotId
            && current?.associated == false
        guard !hasNewerPending && !hasOtherInFlight else { return }

        let restoredBatch = await inventory.batches().first(where: { $0.batch.id == consumeEvent.batchId })
        let matchingCurrent = current?.shotId == shotId ? current : nil
        let beanId = matchingCurrent?.beanId ?? restoredBatch?.batch.bean.id ?? journalBeanId
        let beanName = matchingCurrent?.beanName ?? restoredBatch?.batch.bean.name ?? journalBeanName
        guard let beanId, let beanName, (restoredBatch == nil || restoredBatch!.balanceMg >= refundMg) else {
            return
        }
        let restoredEventId: String
        if let existingId = matchingCurrent?.eventId {
            restoredEventId = existingId
        } else {
            let deterministic = "revert-restore:\(shotId)"
            restoredEventId = state.usedIds.contains(deterministic)
                ? UUID().uuidString.lowercased()
                : deterministic
        }
        let restored = BeanPreparationDose(
            eventId: restoredEventId,
            batchId: consumeEvent.batchId,
            beanId: beanId,
            beanName: beanName,
            amountMg: refundMg,
            attempted: false,
            confirmed: false,
            shotId: nil,
            associated: false,
            deductOnBrew: true,
            stockDeducted: false
        )
        try commit(
            State(
                dose: restored,
                usedIds: state.usedIds.union([restoredEventId]),
                confirmedAtMs: nil,
                preparedAtMs: clock(),
                passiveClaimed: false
            )
        )
    }

    public func verifyConfirmed(inventory: BeanInventoryStore) async throws -> BeanPreparationDose {
        try await verifyConfirmedLocked(inventory: inventory)
    }

    public static func validateDocumentData(_ data: Data) throws {
        _ = try decode(data)
    }

    // MARK: - Internal Atomic Helpers for DefaultBeanShotBinder

    enum DefaultClaimInspection: Sendable {
        case claimed(BeanPreparationDose)
        case blockedByInFlight
        case needsDefault
    }

    func claimExplicitOrInspectForApp(shotId: String) async -> DefaultClaimInspection {
        (try? await withSerialized {
            if let existing = state.dose {
                if existing.shotId == nil && existing.isReadyForBrew {
                    if let claimed = try claimLocked(shotId: shotId) {
                        return .claimed(claimed)
                    }
                }
                if existing.shotId != nil && !existing.associated {
                    return .blockedByInFlight
                }
            }
            return .needsDefault
        }) ?? .blockedByInFlight
    }

    func materializeAndClaimDefaultForApp(
        shotId: String,
        batchId: String,
        beanId: String,
        beanName: String,
        doseMg: Int64,
        inventory: BeanInventoryStore
    ) async -> BeanPreparationDose? {
        try? await withSerialized {
            if let cur = state.dose {
                if cur.shotId != nil && !cur.associated { return nil }
                if cur.shotId == nil && cur.isReadyForBrew {
                    return try claimLocked(shotId: shotId)
                }
            }
            _ = try await prepareLocked(
                eventId: "\(DefaultBeanResolver.defaultBeanEventPrefix)app:\(shotId)",
                batchId: batchId,
                beanId: beanId,
                beanName: beanName,
                amountMg: doseMg,
                inventory: inventory
            )
            return try claimLocked(shotId: shotId)
        }
    }

    func claimExplicitOrInspectForPassive(
        shotId: String,
        inventory: BeanInventoryStore?,
        nowMs: Int64,
        maxAgeMs: Int64
    ) async -> DefaultClaimInspection {
        (try? await withSerialized {
            if let pending = state.dose {
                if pending.shotId == nil && pending.isReadyForBrew {
                    if pending.isLegacyPreDeducted, let inventory {
                        _ = try await verifyConfirmedLocked(inventory: inventory)
                    }
                    if let claimed = try claimPassiveLocked(shotId: shotId, nowMs: nowMs, maxAgeMs: maxAgeMs) {
                        return .claimed(claimed)
                    }
                    return .blockedByInFlight
                }
                if pending.shotId != nil && !pending.associated {
                    return .blockedByInFlight
                }
            }
            return .needsDefault
        }) ?? .blockedByInFlight
    }

    func materializeAndClaimDefaultForPassive(
        shotId: String,
        batchId: String,
        beanId: String,
        beanName: String,
        doseMg: Int64,
        inventory: BeanInventoryStore,
        nowMs: Int64,
        maxAgeMs: Int64
    ) async -> BeanPreparationDose? {
        try? await withSerialized {
            if let cur = state.dose {
                if cur.shotId != nil && !cur.associated { return nil }
                if cur.shotId == nil && cur.isReadyForBrew {
                    return try claimPassiveLocked(shotId: shotId, nowMs: nowMs, maxAgeMs: maxAgeMs)
                }
            }
            _ = try await prepareLocked(
                eventId: "\(DefaultBeanResolver.defaultBeanEventPrefix)passive:\(shotId)",
                batchId: batchId,
                beanId: beanId,
                beanName: beanName,
                amountMg: doseMg,
                inventory: inventory
            )
            let effectiveNow = state.preparedAtMs ?? nowMs
            return try claimPassiveLocked(shotId: shotId, nowMs: effectiveNow, maxAgeMs: maxAgeMs)
        }
    }

    func cancelIfReleasedAutoDefault() async -> Bool {
        (try? await withSerialized {
            guard let current = state.dose,
                  current.shotId == nil,
                  current.deductOnBrew,
                  DefaultBeanResolver.isAutoDefaultEventId(current.eventId) else {
                return false
            }
            var next = state
            next.dose = nil
            next.confirmedAtMs = nil
            next.preparedAtMs = nil
            next.passiveClaimed = false
            try commit(next)
            return true
        }) ?? false
    }

    private func prepareLocked(
        eventId: String,
        batchId: String,
        beanId: String,
        beanName: String,
        amountMg: Int64,
        inventory: BeanInventoryStore
    ) async throws -> BeanPreparationDose {
        if let existing = state.dose {
            if existing.shotId != nil && !existing.associated {
                throw BeanPreparationError.invalidState("Journal association still pending")
            }
            if !existing.deductOnBrew && existing.attempted && !existing.associated {
                throw BeanPreparationError.invalidState("Resolve existing consumption first")
            }
        }
        guard !state.usedIds.contains(eventId) else {
            throw BeanPreparationError.invalidArgument("Preparation ID already used")
        }
        let batches = await inventory.batches()
        guard let batch = batches.first(where: { $0.batch.id == batchId && $0.batch.bean.id == beanId }) else {
            throw BeanPreparationError.invalidArgument("Selected bean batch unavailable")
        }
        guard amountMg > 0 && amountMg <= batch.balanceMg else {
            throw BeanPreparationError.invalidArgument("Insufficient batch balance")
        }
        let dose = BeanPreparationDose(
            eventId: eventId,
            batchId: batchId,
            beanId: beanId,
            beanName: beanName,
            amountMg: amountMg,
            attempted: false,
            confirmed: false,
            shotId: nil,
            associated: false,
            deductOnBrew: true,
            stockDeducted: false
        )
        try Self.validate(dose)
        try commit(
            State(
                dose: dose,
                usedIds: state.usedIds.union([eventId]),
                confirmedAtMs: nil,
                preparedAtMs: clock(),
                passiveClaimed: false
            )
        )
        return dose
    }

    private func claimLocked(shotId: String) throws -> BeanPreparationDose? {
        guard !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BeanPreparationError.invalidArgument("shotId must not be blank")
        }
        guard var dose = state.dose, dose.deductOnBrew || dose.confirmed else {
            return nil
        }
        if let existingShotId = dose.shotId {
            return existingShotId == shotId ? dose : nil
        }
        dose.shotId = shotId
        var next = state
        next.dose = dose
        next.passiveClaimed = false
        try commit(next)
        return dose
    }

    private func claimPassiveLocked(
        shotId: String,
        nowMs: Int64,
        maxAgeMs: Int64
    ) throws -> BeanPreparationDose? {
        guard !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BeanPreparationError.invalidArgument("shotId must not be blank")
        }
        guard maxAgeMs > 0 else {
            throw BeanPreparationError.invalidArgument("maxAgeMs must be positive")
        }
        guard var dose = state.dose, dose.deductOnBrew || dose.confirmed else {
            return nil
        }
        if let existingShotId = dose.shotId {
            return (existingShotId == shotId && state.passiveClaimed) ? dose : nil
        }
        let readyAt = dose.deductOnBrew ? state.preparedAtMs : state.confirmedAtMs
        guard let readyAt else {
            return nil
        }
        let (ageMs, overflow) = nowMs.subtractingReportingOverflow(readyAt)
        if overflow || ageMs < 0 || ageMs > maxAgeMs {
            return nil
        }
        dose.shotId = shotId
        var next = state
        next.dose = dose
        next.passiveClaimed = true
        try commit(next)
        return dose
    }

    // MARK: - Internal Helpers

    var serializedWaiterCount: Int {
        operationWaiters.count
    }

    func withSerialized<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
        if operationBusy {
            await withCheckedContinuation { continuation in
                operationWaiters.append(continuation)
            }
        } else {
            operationBusy = true
        }
        defer {
            if !operationWaiters.isEmpty {
                // Transfer ownership directly while keeping `operationBusy == true` so new
                // callers cannot barge ahead of the awakened FIFO waiter.
                let next = operationWaiters.removeFirst()
                next.resume()
            } else {
                operationBusy = false
            }
        }
        return try await operation()
    }

    @discardableResult
    private func releaseClaimLocked(shotId: String) throws -> Bool {
        guard var dose = state.dose, dose.shotId == shotId, !dose.associated else {
            return false
        }
        dose.shotId = nil
        var next = state
        next.dose = dose
        next.passiveClaimed = false
        try commit(next)
        return true
    }

    private func verifyConfirmedLocked(inventory: BeanInventoryStore) async throws -> BeanPreparationDose {
        guard let dose = state.dose, dose.confirmed else {
            throw BeanPreparationError.invalidState("No confirmed preparation dose")
        }
        let expectedEventId = (dose.deductOnBrew && dose.shotId != nil)
            ? Self.consumeEventId(shotId: dose.shotId!)
            : dose.eventId
        let found = await inventory.events().contains {
            $0.eventId == expectedEventId
                && $0.batchId == dose.batchId
                && $0.deltaMg == -dose.amountMg
                && $0.kind == .consume
        }
        guard found else {
            throw BeanPreparationError.invalidState("Confirmed preparation has no matching consumption")
        }
        return dose
    }

    private func undoPassiveAssociationLocked(
        shotId: String,
        journal: BrewJournalStore,
        inventory: BeanInventoryStore
    ) async throws -> Bool {
        guard var dose = state.dose, dose.shotId == shotId, state.passiveClaimed else {
            return false
        }
        if dose.isLegacyPreDeducted {
            _ = try await verifyConfirmedLocked(inventory: inventory)
        }
        if dose.associated, let entry = await journal.find(id: shotId) {
            var notes = entry.notes
            if notes.beanId == dose.beanId && notes.doseMg == dose.amountMg {
                notes.beanId = nil
                notes.beanName = nil
                notes.doseMg = nil
                try await journal.edit(id: shotId, notes: notes)
            }
        }
        dose.shotId = nil
        dose.associated = false
        var next = state
        next.dose = dose
        next.passiveClaimed = false
        try commit(next)
        return true
    }

    private func settleLegacyPreDeductedLocked(
        dose: BeanPreparationDose,
        shotId: String,
        journal: BrewJournalStore,
        inventory: BeanInventoryStore
    ) async throws -> BeanSettlementReport {
        _ = try await verifyConfirmedLocked(inventory: inventory)
        if state.passiveClaimed, await journal.isHiddenRinse(id: shotId) {
            try releaseClaimLocked(shotId: shotId)
            return BeanSettlementReport(
                outcome: .releasedNonExtraction,
                shotId: shotId,
                beanName: dose.beanName,
                amountMg: dose.amountMg,
                classifierReason: .shortManualRinse
            )
        }
        let found = await journal.find(id: shotId)
        if found == nil && state.passiveClaimed {
            try releaseClaimLocked(shotId: shotId)
            return BeanSettlementReport(
                outcome: .releasedNonExtraction,
                shotId: shotId,
                beanName: dose.beanName,
                amountMg: dose.amountMg,
                classifierReason: .shortManualRinse
            )
        }
        guard let entry = found else {
            throw BeanPreparationError.invalidState("Cannot invent a shot through preparation")
        }
        if entry.observation.status == .starting
            || (state.passiveClaimed && entry.observation.status == .running) {
            return BeanSettlementReport(
                outcome: .waiting,
                shotId: shotId,
                beanName: dose.beanName,
                amountMg: dose.amountMg
            )
        }
        if entry.observation.status == .notStarted {
            try releaseClaimLocked(shotId: shotId)
            return BeanSettlementReport(
                outcome: .releasedNonExtraction,
                shotId: shotId,
                beanName: dose.beanName,
                amountMg: dose.amountMg,
                classifierReason: .notEnded
            )
        }
        if state.passiveClaimed && RealExtractionClassifier.isShortManualRinse(
            curveId: entry.observation.curveId,
            ended: entry.observation.status == .ended,
            seconds: entry.observation.observedMachineElapsedSeconds,
            interrupted: entry.observation.machineTimingInterrupted
        ) {
            try releaseClaimLocked(shotId: shotId)
            return BeanSettlementReport(
                outcome: .releasedNonExtraction,
                shotId: shotId,
                beanName: dose.beanName,
                amountMg: dose.amountMg,
                classifierReason: .shortManualRinse
            )
        }
        var updatedNotes = entry.notes
        updatedNotes.beanId = updatedNotes.beanId ?? dose.beanId
        updatedNotes.beanName = updatedNotes.beanName ?? dose.beanName
        updatedNotes.doseMg = updatedNotes.doseMg ?? dose.amountMg
        try await journal.edit(id: shotId, notes: updatedNotes)

        var associatedDose = dose
        associatedDose.associated = true
        var next = state
        next.dose = associatedDose
        try commit(next)
        return BeanSettlementReport(
            outcome: .settledLegacyPreDeducted,
            shotId: shotId,
            beanName: dose.beanName,
            amountMg: dose.amountMg,
            classifierReason: .qualified
        )
    }

    private func clearJournalBeanFields(
        journal: BrewJournalStore,
        shotId: String
    ) async throws -> (String?, String?) {
        guard let entry = await journal.find(id: shotId) else {
            return (nil, nil)
        }
        var notes = entry.notes
        let beanId = notes.beanId
        let beanName = notes.beanName
        if notes.beanId != nil || notes.beanName != nil || notes.doseMg != nil {
            notes.beanId = nil
            notes.beanName = nil
            notes.doseMg = nil
            try await journal.edit(id: shotId, notes: notes)
        }
        return (beanId, beanName)
    }

    private func commit(_ next: State) throws {
        let encoded = try Self.encode(next)
        guard writer(encoded, fileURL) else {
            throw BeanPreparationError.persistenceFailed("failed to write \(fileURL.lastPathComponent)")
        }
        self.state = next
        self.revision += 1
    }

    private static func validate(_ dose: BeanPreparationDose) throws {
        for id in [dose.eventId, dose.batchId, dose.beanId] {
            guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id.utf16.count <= 1_000 else {
                throw BeanPreparationError.invalidArgument("Invalid preparation identifier")
            }
        }
        guard !dose.beanName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, dose.beanName.utf16.count <= 4_096 else {
            throw BeanPreparationError.invalidArgument("Invalid preparation beanName")
        }
        guard dose.amountMg > 0 else {
            throw BeanPreparationError.invalidArgument("Preparation amountMg must be positive")
        }
        guard !dose.confirmed || dose.attempted else {
            throw BeanPreparationError.invalidArgument("Confirmed dose must be attempted")
        }
        if let shotId = dose.shotId {
            guard (dose.confirmed || dose.deductOnBrew),
                  !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BeanPreparationError.invalidArgument("Invalid shotId assignment")
            }
        }
        guard !dose.associated || dose.shotId != nil else {
            throw BeanPreparationError.invalidArgument("Associated dose must have shotId")
        }
        guard !dose.stockDeducted || dose.confirmed || dose.deductOnBrew else {
            throw BeanPreparationError.invalidArgument("stockDeducted requires confirmed or deductOnBrew")
        }
    }

    private static func encode(_ state: State) throws -> Data {
        let sortedIds = state.usedIds.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
        var dataObj: [String: Any] = ["usedIds": sortedIds]
        if let dose = state.dose {
            var doseObj: [String: Any] = [
                "eventId": dose.eventId,
                "batchId": dose.batchId,
                "beanId": dose.beanId,
                "beanName": dose.beanName,
                "amountMg": dose.amountMg,
                "attempted": dose.attempted,
                "confirmed": dose.confirmed,
                "shotId": dose.shotId ?? NSNull(),
                "associated": dose.associated,
            ]
            if dose.deductOnBrew {
                doseObj["deductOnBrew"] = true
            }
            if dose.stockDeducted != dose.confirmed {
                doseObj["stockDeducted"] = dose.stockDeducted
            }
            dataObj["dose"] = doseObj
        } else {
            dataObj["dose"] = NSNull()
        }
        if let confirmedAtMs = state.confirmedAtMs {
            dataObj["confirmedAtMs"] = confirmedAtMs
        }
        if let preparedAtMs = state.preparedAtMs {
            dataObj["preparedAtMs"] = preparedAtMs
        }
        if state.passiveClaimed {
            dataObj["passiveClaimed"] = true
        }

        let payloadData = try JSONSerialization.data(withJSONObject: dataObj, options: [.withoutEscapingSlashes])
        guard let payload = String(data: payloadData, encoding: .utf8) else {
            throw BeanPreparationError.persistenceFailed("failed to encode preparation payload as UTF-8")
        }
        let envelope: [String: Any] = [
            "version": 1,
            "payload": payload,
            "sha256": sha256HexUTF8(payload),
        ]
        return try JSONSerialization.data(withJSONObject: envelope, options: [.withoutEscapingSlashes])
    }

    private static func decode(_ rawData: Data) throws -> State {
        do {
            guard let text = String(data: rawData, encoding: .utf8),
                  let rawRoot = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: []),
                  let root = rawRoot as? [String: Any] else {
                throw BeanPreparationError.corruptedStore("Invalid preparation JSON or UTF-8")
            }
            guard Set(root.keys) == Set(["version", "payload", "sha256"]) else {
                throw BeanPreparationError.corruptedStore("Unexpected preparation envelope keys")
            }
            let version = try StrictJSON.requireExactInt64(root["version"], label: "version")
            guard version == 1 else {
                throw BeanPreparationError.corruptedStore("Unsupported preparation version \(version)")
            }
            let payload = try StrictJSON.requireString(root["payload"], label: "payload")
            let storedHash = try StrictJSON.requireString(root["sha256"], label: "sha256")
            let expectedHash = sha256HexUTF8(payload)
            guard BeanInventoryStore.constantTimeEqual(Data(storedHash.utf8), Data(expectedHash.utf8)) else {
                throw BeanPreparationError.corruptedStore("Preparation payload checksum mismatch")
            }

            guard let rawDataObj = try? JSONSerialization.jsonObject(with: Data(payload.utf8), options: []),
                  let data = rawDataObj as? [String: Any] else {
                throw BeanPreparationError.corruptedStore("Invalid preparation payload object")
            }
            guard let rawIds = data["usedIds"] as? [Any] else {
                throw BeanPreparationError.corruptedStore("Missing usedIds array")
            }
            var usedSet = Set<String>()
            for rawId in rawIds {
                let id = try StrictJSON.requireString(rawId, label: "usedIds[]")
                guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw BeanPreparationError.corruptedStore("Blank ID in usedIds")
                }
                guard usedSet.insert(id).inserted else {
                    throw BeanPreparationError.corruptedStore("Duplicate ID in usedIds")
                }
            }

            guard let rawDose = data["dose"] else {
                throw BeanPreparationError.corruptedStore("Missing dose field")
            }
            let dose: BeanPreparationDose?
            if rawDose is NSNull {
                dose = nil
            } else {
                guard let obj = rawDose as? [String: Any] else {
                    throw BeanPreparationError.corruptedStore("Invalid dose object")
                }
                let confirmed = try StrictJSON.requireExactBool(obj["confirmed"], label: "confirmed")
                let deductOnBrew = try StrictJSON.optionalExactBool(obj["deductOnBrew"], label: "deductOnBrew") ?? false
                let stockDeducted = try StrictJSON.optionalExactBool(obj["stockDeducted"], label: "stockDeducted") ?? confirmed
                let decodedDose = BeanPreparationDose(
                    eventId: try StrictJSON.requireString(obj["eventId"], label: "eventId"),
                    batchId: try StrictJSON.requireString(obj["batchId"], label: "batchId"),
                    beanId: try StrictJSON.requireString(obj["beanId"], label: "beanId"),
                    beanName: try StrictJSON.requireString(obj["beanName"], label: "beanName"),
                    amountMg: try StrictJSON.requireExactInt64(obj["amountMg"], label: "amountMg"),
                    attempted: try StrictJSON.requireExactBool(obj["attempted"], label: "attempted"),
                    confirmed: confirmed,
                    shotId: try StrictJSON.nullableString(obj["shotId"], label: "shotId"),
                    associated: try StrictJSON.optionalExactBool(obj["associated"], label: "associated") ?? false,
                    deductOnBrew: deductOnBrew,
                    stockDeducted: stockDeducted
                )
                try validate(decodedDose)
                guard usedSet.contains(decodedDose.eventId) else {
                    throw BeanPreparationError.corruptedStore("Dose eventId missing from usedIds")
                }
                dose = decodedDose
            }

            let confirmedAtMs = try StrictJSON.optionalExactInt64(data["confirmedAtMs"], label: "confirmedAtMs")
            let preparedAtMs = try StrictJSON.optionalExactInt64(data["preparedAtMs"], label: "preparedAtMs")
            let passiveClaimed = try StrictJSON.optionalExactBool(data["passiveClaimed"], label: "passiveClaimed") ?? false
            if passiveClaimed {
                guard let dose, dose.shotId != nil, dose.confirmed || dose.deductOnBrew else {
                    throw BeanPreparationError.corruptedStore("passiveClaimed invariant violated")
                }
            }
            return State(
                dose: dose,
                usedIds: usedSet,
                confirmedAtMs: confirmedAtMs,
                preparedAtMs: preparedAtMs,
                passiveClaimed: passiveClaimed
            )
        } catch let error as BeanPreparationError {
            throw error
        } catch {
            throw BeanPreparationError.corruptedStore("Preparation unavailable: \(error)")
        }
    }

    private static func sha256HexUTF8(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
