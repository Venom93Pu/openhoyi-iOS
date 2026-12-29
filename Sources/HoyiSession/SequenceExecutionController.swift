import Foundation
import HoyiProtocol

public extension CurveSequenceDocument {
    struct PlannedRun: Equatable, Sendable {
        public let index: Int
        public let totalRuns: Int
        public let title: String
        public let parameters: StartParameters
        public let desiredTemperatureC: Int
        public let stepBoilerTemperatureTo: Int?
        public let plannedWaterMl: Int
        public let estimatedPourSeconds: Int
        /// Minimum drawdown rest after the machine reports idle following this pour.
        public let minRestAfterSeconds: Int
        /// Optional start-to-start rhythm period from the start of this pour to the next pour.
        public let cyclePeriodSeconds: Int?
        public let maxPressureTenthsBar: Int

        public init(
            index: Int,
            totalRuns: Int,
            title: String,
            parameters: StartParameters,
            desiredTemperatureC: Int,
            stepBoilerTemperatureTo: Int?,
            plannedWaterMl: Int,
            estimatedPourSeconds: Int,
            minRestAfterSeconds: Int,
            cyclePeriodSeconds: Int?,
            maxPressureTenthsBar: Int
        ) {
            self.index = index
            self.totalRuns = totalRuns
            self.title = title
            self.parameters = parameters
            self.desiredTemperatureC = desiredTemperatureC
            self.stepBoilerTemperatureTo = stepBoilerTemperatureTo
            self.plannedWaterMl = plannedWaterMl
            self.estimatedPourSeconds = estimatedPourSeconds
            self.minRestAfterSeconds = minRestAfterSeconds
            self.cyclePeriodSeconds = cyclePeriodSeconds
            self.maxPressureTenthsBar = maxPressureTenthsBar
        }
    }

    var totalRunsCount: Int {
        buildRuns().count
    }

    var totalPlannedWaterMl: Int {
        buildRuns().reduce(0) { $0 + $1.plannedWaterMl }
    }

    func buildRuns() -> [PlannedRun] {
        switch mode {
        case .autoPour:
            guard customGroup == nil,
                  let c = autoPour,
                  (2...10).contains(c.pours),
                  (10...200).contains(c.waterPerPourMl),
                  (c.firstPourMl.map { (10...200).contains($0) } ?? true),
                  (10...100).contains(c.flowTenthsMlPerSecond),
                  (10...180).contains(c.cycleEverySeconds),
                  (c.firstCycleSeconds.map { (10...180).contains($0) } ?? true),
                  CustomCurveDocument.temperatureRange.contains(c.startTemperatureC),
                  (c.laterTemperatureC.map { CustomCurveDocument.temperatureRange.contains($0) } ?? true),
                  (2...c.pours).contains(c.changeAtPour),
                  (50...500).contains(c.doseTenthsGram),
                  (20...1600).contains(c.totalWaterMl) else {
                return []
            }
            var built: [PlannedRun] = []
            built.reserveCapacity(c.pours)
            for index in 0..<c.pours {
                let waterMl = c.pourWaterMl(indexZeroBased: index)
                let firstMl = max(1, waterMl / 2)
                let secondMl = max(1, waterMl - firstMl)
                let tempC = c.temperatureForPour(indexZeroBased: index)
                let prevTempC = index == 0 ? c.startTemperatureC : c.temperatureForPour(indexZeroBased: index - 1)
                let stepTempTo = (index > 0 && tempC != prevTempC) ? tempC : nil
                let pourSec = c.pourDurationSeconds(indexZeroBased: index)
                let cycleSec: Int? = index < c.pours - 1
                    ? max(pourSec + Self.minSettleSeconds, c.cyclePeriodSeconds(indexZeroBased: index))
                    : nil
                let minRest = index < c.pours - 1
                    ? max(Self.minSettleSeconds, (cycleSec ?? 0) - pourSec)
                    : 0
                let params = StartParameters(
                    pressureLogic: false,
                    variableFlowLogic: true,
                    segmentCount: 2,
                    slot: 7,
                    temperatureC: tempC,
                    maximumWaterMl: waterMl,
                    firstSegmentFlowMode: true,
                    preinfusionSeconds: 0,
                    target1: c.flowTenthsMlPerSecond,
                    target2: c.flowTenthsMlPerSecond,
                    target3: 0,
                    target4: 0,
                    firstFlowTenths: firstMl * 10,
                    firstDurationSeconds: 0,
                    secondFlowTenths: secondMl * 10,
                    thirdFlowTenths: 0,
                    fourthFlowTenths: 0
                )
                guard CustomCurveStartPolicy.permits(params) else { return [] }
                built.append(PlannedRun(
                    index: index,
                    totalRuns: c.pours,
                    title: "\(index + 1)/\(c.pours)",
                    parameters: params,
                    desiredTemperatureC: tempC,
                    stepBoilerTemperatureTo: stepTempTo,
                    plannedWaterMl: waterMl,
                    estimatedPourSeconds: pourSec,
                    minRestAfterSeconds: minRest,
                    cyclePeriodSeconds: cycleSec,
                    maxPressureTenthsBar: 0
                ))
            }
            return built

        case .customGroup:
            guard autoPour == nil,
                  let g = customGroup,
                  (1...Self.maxGroupSteps).contains(g.steps.count),
                  (1...5).contains(g.groupRepeatCount) else {
                return []
            }
            struct RawStep {
                let name: String
                let curve: CustomCurveDocument
                let restAfter: Int
            }
            var expanded: [RawStep] = []
            for _ in 0..<g.groupRepeatCount {
                for step in g.steps {
                    guard (1...10).contains(step.repeatCount),
                          (Self.minSettleSeconds...180).contains(step.restAfterSeconds) else {
                        return []
                    }
                    for _ in 0..<step.repeatCount {
                        guard expanded.count < 20 else { return [] }
                        expanded.append(RawStep(name: step.stepName, curve: step.curve, restAfter: step.restAfterSeconds))
                    }
                }
            }
            guard (2...20).contains(expanded.count) else { return [] }
            var built: [PlannedRun] = []
            built.reserveCapacity(expanded.count)
            for (index, raw) in expanded.enumerated() {
                guard let params = Self.compileSlot7Parameters(for: raw.curve) else { return [] }
                let maxPressure = raw.curve.stages.enumerated()
                    .filter { !raw.curve.isFlowStage(index: $0.offset) }
                    .map(\.element.target)
                    .max() ?? 0
                let waterMl = raw.curve.totalWaterLimitMl ?? max(1, raw.curve.assignedWaterTenthsMl / 10)
                let estimatedSec = Self.estimateCurveDurationSeconds(raw.curve)
                let prevTemp = index == 0 ? raw.curve.temperatureC : expanded[index - 1].curve.temperatureC
                let stepTempTo = (index > 0 && raw.curve.temperatureC != prevTemp) ? raw.curve.temperatureC : nil
                let rest = index < expanded.count - 1 ? raw.restAfter : 0
                built.append(PlannedRun(
                    index: index,
                    totalRuns: expanded.count,
                    title: "\(index + 1)/\(expanded.count) · \(raw.name)",
                    parameters: params,
                    desiredTemperatureC: raw.curve.temperatureC,
                    stepBoilerTemperatureTo: stepTempTo,
                    plannedWaterMl: waterMl,
                    estimatedPourSeconds: estimatedSec,
                    minRestAfterSeconds: rest,
                    cyclePeriodSeconds: nil,
                    maxPressureTenthsBar: maxPressure
                ))
            }
            return built
        }
    }

    private static func compileSlot7Parameters(for doc: CustomCurveDocument) -> StartParameters? {
        guard doc.controlMode != .flowRaw, (1...4).contains(doc.stages.count) else {
            return nil
        }
        if let c = doc.configuration {
            guard c.inactiveStages.count == 4 - doc.stages.count,
                  doc.targetHundredthsGram % 10 == 0,
                  c.compensationHundredthsGram % 10 == 0,
                  doc.stages.allSatisfy({ $0.waterTenthsMl % 10 == 0 }),
                  !(doc.targetHundredthsGram > 0 && c.compensationHundredthsGram >= doc.targetHundredthsGram) else {
                return nil
            }
            let s = doc.allStages
            guard s.count == 4 else { return nil }
            let totalMl = doc.totalWaterLimitMl ?? (doc.assignedWaterTenthsMl / 10)
            let p = StartParameters(
                pressureLogic: c.pressureLogic,
                variableFlowLogic: c.variableFlowLogic,
                segmentCount: doc.stages.count,
                slot: 7,
                temperatureC: doc.temperatureC,
                maximumWaterMl: totalMl,
                firstSegmentFlowMode: c.firstSegmentFlowMode,
                preinfusionSeconds: c.preinfusionSeconds,
                target1: s[0].target, target2: s[1].target, target3: s[2].target, target4: s[3].target,
                firstFlowTenths: s[0].waterTenthsMl,
                firstDurationSeconds: c.firstDurationSeconds,
                secondFlowTenths: s[1].waterTenthsMl,
                thirdFlowTenths: s[2].waterTenthsMl,
                fourthFlowTenths: s[3].waterTenthsMl
            )
            return CustomCurveStartPolicy.permits(p) ? p : nil
        } else {
            guard doc.controlMode == .pressure,
                  doc.targetHundredthsGram % 10 == 0,
                  doc.stages.allSatisfy({ $0.waterTenthsMl % 10 == 0 }) else {
                return nil
            }
            let totalMl = doc.totalWaterLimitMl ?? doc.stages.reduce(0) { $0 + $1.waterTenthsMl / 10 }
            let targets = doc.stages.map(\.target) + Array(repeating: 0, count: 4 - doc.stages.count)
            let water = doc.stages.map(\.waterTenthsMl) + Array(repeating: 0, count: 4 - doc.stages.count)
            guard targets.count == 4, water.count == 4 else { return nil }
            let p = StartParameters(
                pressureLogic: false,
                variableFlowLogic: false,
                segmentCount: doc.stages.count,
                slot: 7,
                temperatureC: doc.temperatureC,
                maximumWaterMl: totalMl,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 0,
                target1: targets[0], target2: targets[1], target3: targets[2], target4: targets[3],
                firstFlowTenths: water[0],
                firstDurationSeconds: 0,
                secondFlowTenths: water[1],
                thirdFlowTenths: water[2],
                fourthFlowTenths: water[3]
            )
            return CustomPressureStartPolicy.permits(p) ? p : nil
        }
    }

    private static func estimateCurveDurationSeconds(_ curve: CustomCurveDocument) -> Int {
        var total = Double(curve.configuration?.preinfusionSeconds ?? 0)
        for (index, stage) in curve.stages.enumerated() {
            if curve.controlMode != .flowRaw && curve.isFlowStage(index: index) {
                total += Double(stage.waterTenthsMl) / Double(max(stage.target, 10))
            } else {
                total += Double(stage.waterTenthsMl) / 25.0
            }
        }
        return max(2, Int(total.rounded(.toNearestOrEven)))
    }
}

/// Orchestrates a `CurveSequenceDocument` across multiple sequential sub-curves and drawdown rests
/// as one unified cup timeline.
///
/// Safety invariants:
/// - Never fabricates BLE acknowledgements or retries an `OUTCOME_UNKNOWN` sub-curve.
/// - Any transport disconnect, failed dispatch, or `OUTCOME_UNKNOWN` immediately halts remaining steps.
/// - Scale tare runs at most once before Step 1; subsequent pours preserve cumulative beverage weight.
public actor SequenceExecutionController {
    public enum Phase: String, Equatable, Hashable, Sendable {
        case pouring = "POURING"
        case resting = "RESTING"
        case stopping = "STOPPING"
        case abortedIdle = "ABORTED_IDLE"
        case endedObserved = "ENDED_OBSERVED"
        case outcomeUnknown = "OUTCOME_UNKNOWN"
    }

    /// Tracks at-most-once temporary Studio Mode `0x11 brewWait` preheat during `.resting`.
    public enum InterPourPreheatState: String, Equatable, Hashable, Sendable {
        case none = "NONE"
        case requesting = "REQUESTING"
        case active = "ACTIVE"
        case failed = "FAILED"
        case unknown = "UNKNOWN"
    }

    public struct LiveStatus: Equatable, Sendable {
        public let sequenceId: String
        public let sequenceName: String
        public let phase: Phase
        public let currentRunIndex: Int
        public let totalRuns: Int
        public let currentRunWaterMl: Int
        public let currentFlowTenths: Int
        public let remainingRestSeconds: Int?
        public let waitingTemperatureC: Int?
        public let steppedBoilerTargetC: Int?
        public let plannedTotalWaterMl: Int
        public let cumulativeWaterTenthsMl: Int
        public let stageStartElapsedMs: [Int64]

        public init(
            sequenceId: String,
            sequenceName: String,
            phase: Phase,
            currentRunIndex: Int,
            totalRuns: Int,
            currentRunWaterMl: Int,
            currentFlowTenths: Int,
            remainingRestSeconds: Int?,
            waitingTemperatureC: Int?,
            steppedBoilerTargetC: Int?,
            plannedTotalWaterMl: Int,
            cumulativeWaterTenthsMl: Int = 0,
            stageStartElapsedMs: [Int64] = []
        ) {
            self.sequenceId = sequenceId
            self.sequenceName = sequenceName
            self.phase = phase
            self.currentRunIndex = currentRunIndex
            self.totalRuns = totalRuns
            self.currentRunWaterMl = currentRunWaterMl
            self.currentFlowTenths = currentFlowTenths
            self.remainingRestSeconds = remainingRestSeconds
            self.waitingTemperatureC = waitingTemperatureC
            self.steppedBoilerTargetC = steppedBoilerTargetC
            self.plannedTotalWaterMl = plannedTotalWaterMl
            self.cumulativeWaterTenthsMl = cumulativeWaterTenthsMl
            self.stageStartElapsedMs = stageStartElapsedMs
        }
    }

    public enum RestTickAction: Equatable, Sendable {
        case keepWaiting
        case dispatchNextRun(
            run: CurveSequenceDocument.PlannedRun,
            effectiveParameters: StartParameters,
            allowThermalLeadStart: Bool
        )
        case abortFailed(reason: String)
    }

    private struct RestRollbackSnapshot {
        let previousRunIndex: Int
        let previousPourStartedAtMs: Int64
        let previousPourStartElapsedMsCount: Int
        let previousNextRunAtMs: Int64
        let previousActiveBrewWaitTargetC: Int?
        let previousInterPourPreheatState: InterPourPreheatState
        let previousInterPourPreheatTargetC: Int?
        let previousInterPourPreheatRunIndex: Int
        let previousLastInterPourWriteSentAtMs: Int64
        let previousPrePourRestoreComplete: Bool
        let previousInterPourFailureCount: Int
        let previousInterPourRetryNotBeforeMs: Int64
    }

    /// Direct steady-ish start margin below target (1.5 °C) during rhythmic auto-pour.
    public static let leadStartDirectFloorHundredths: Int = 150
    /// Lead-compensated floor below target (2.0 °C) when Kalman zero-heat peak forecast reaches target - 0.5 °C.
    public static let leadStartFloorDeltaHundredths: Int = 200
    /// Modest overshoot headroom (+1.5 °C) so +20% heater variance never triggers a 30 s cooling stall.
    public static let leadStartOvershootCeilHundredths: Int = 150
    /// Minimum predicted zero-heat coast-up peak relative to target (-0.5 °C) for lead-compensated dispatch.
    public static let leadPeakMarginHundredths: Int = 50
    /// Cooldown before retrying a definite unsent transient 0x11 brewWait failure.
    public static let interPourRetryCooldownMs: Int64 = 2_000
    /// Maximum number of retries after an initial definite unsent 0x11 failure.
    public static let maxInterPourRetries: Int = 2
    /// Hard ceiling for inter-pour temperature/dispatch waiting past `nextRunAtMs`.
    public static let restWaitTimeoutMs: Int64 = 90_000

    public static let reasonCompleted = "编排完成"
    public static let reasonNextRunNotStarted = "后续段未启动"
    public static let reasonNextRunConditionsNotMet = "后续段未达到启动条件"
    public static let reasonNextRunUnknown = "后续段启动结果未知"
    public static let reasonSubRunUnknown = "子段状态未知"
    public static let reasonInterPourDisconnected = "段间连接中断"
    public static let reasonConnectionUnavailable = "连接不可用"
    public static let reasonDeviceStateChanged = "段间设备状态变化"
    public static let reasonInterPourPreheatUnknown = "段间预热结果未知"
    public static let reasonInterPourPreheatNotSent = "段间预热未发送"
    public static let reasonInterPourTempTimeout = "段间等待温度超时"
    public static let reasonInterPourHeatingOff = "段间锅炉未开启加热"
    public static let reasonInterPourFw114Cap = "当前固件段间预热上限 96°C"

    public let document: CurveSequenceDocument
    public let runs: [CurveSequenceDocument.PlannedRun]
    public let shotId: String
    public let scaleMode: Bool
    public let totalTargetHundredthsGram: Int

    public private(set) var phase: Phase = .pouring
    public private(set) var sequenceStartedAtMs: Int64
    public private(set) var currentRunIndex: Int = 0
    public private(set) var currentPourStartedAtMs: Int64
    public private(set) var terminalReason: String?

    private var pourStartElapsedMs: [Int64] = [0]
    private var completedWaterTenthsMl: Int = 0
    private var currentSubCurveWaterTenthsMl: Int = 0
    private var nextRunAtMs: Int64 = 0
    private var lastExtractionFrameAtMs: Int64 = 0
    private var lastRestPointAtMs: Int64 = 0
    private var hasObservedBrewingFrame: Bool = false
    private var currentRunObservedBrewingFrame: Bool = false
    private var waitingTemperatureC: Int?
    private var interPourPreheatState: InterPourPreheatState = .none
    private var interPourPreheatTargetC: Int?
    private var activeBrewWaitTargetC: Int?
    private var interPourPreheatRunIndex: Int = -1
    private var lastInterPourWriteSentAtMs: Int64 = .min
    private var prePourRestoreComplete: Bool = false
    private var interPourFailureCount: Int = 0
    private var interPourRetryNotBeforeMs: Int64 = .min
    private var pendingRestRollback: RestRollbackSnapshot?
    private let thermalObserver = GreyBoxThermalObserver()

    public init(
        document: CurveSequenceDocument,
        runs: [CurveSequenceDocument.PlannedRun]? = nil,
        shotId: String,
        scaleMode: Bool,
        totalTargetHundredthsGram: Int,
        startedAtMs: Int64
    ) throws {
        try document.validate()
        let resolvedRuns = runs ?? document.buildRuns()
        guard (2...20).contains(resolvedRuns.count) else {
            throw SessionError.invalidArgument("Sequence requires 2...20 planned runs")
        }
        for run in resolvedRuns {
            guard CustomCurveStartPolicy.permits(run.parameters) || CustomPressureStartPolicy.permits(run.parameters),
                  (try? CoffeeCommands.start(run.parameters)) != nil,
                  CustomCurveDocument.temperatureRange.contains(run.desiredTemperatureC) else {
                throw SessionError.invalidArgument("Run \(run.index) violates start policy")
            }
        }
        self.document = document
        self.runs = resolvedRuns
        self.shotId = shotId
        self.scaleMode = scaleMode
        self.totalTargetHundredthsGram = totalTargetHundredthsGram
        self.sequenceStartedAtMs = startedAtMs
        self.currentPourStartedAtMs = startedAtMs
    }

    public var currentInterPourPreheatState: InterPourPreheatState { interPourPreheatState }
    public var currentInterPourPreheatTargetC: Int? { interPourPreheatTargetC }
    public var estimatedCoreC: Double? { thermalObserver.isInitialized ? thermalObserver.estimatedCoreC : nil }
    public var hasActiveInterPourPreheat: Bool {
        interPourPreheatState == .requesting || activeBrewWaitTargetC != nil
    }

    public var active: Bool {
        phase == .pouring || phase == .resting || phase == .stopping
    }

    public var effectiveExtractionState: ExtractionState {
        switch phase {
        case .pouring, .resting: return .running
        case .stopping: return .stopRequested
        case .abortedIdle: return .idle
        case .endedObserved: return .endedObserved
        case .outcomeUnknown: return .outcomeUnknown
        }
    }

    /// Pre-tare runs at most once before the first pour (index 0).
    public func shouldPreTareBeforeRun(_ runIndex: Int) -> Bool {
        scaleMode && runIndex == 0
    }

    /// Subsequent pours (index > 0) always suppress automatic tare to preserve cumulative weight.
    public func suppressAutomaticTareForRun(_ runIndex: Int) -> Bool {
        runIndex > 0
    }

    public func referencedCurveIds() -> Set<String> {
        var ids: Set<String> = [document.id]
        if let steps = document.customGroup?.steps {
            for step in steps {
                if let sourceId = step.sourceCurveId {
                    ids.insert(sourceId)
                }
            }
        }
        return ids
    }

    public func liveStatus(nowMs: Int64) -> LiveStatus {
        let clampedIndex = min(max(currentRunIndex, 0), runs.count - 1)
        let run = runs[clampedIndex]
        let remainingSec: Int? = phase == .resting
            ? max(0, Int((nextRunAtMs - nowMs + 999) / 1000))
            : nil
        let cumulativeWater = min(max(completedWaterTenthsMl + currentSubCurveWaterTenthsMl, 0), 65_535)
        return LiveStatus(
            sequenceId: document.id,
            sequenceName: document.name,
            phase: phase,
            currentRunIndex: currentRunIndex,
            totalRuns: runs.count,
            currentRunWaterMl: run.plannedWaterMl,
            currentFlowTenths: run.parameters.target1,
            remainingRestSeconds: remainingSec,
            waitingTemperatureC: waitingTemperatureC,
            steppedBoilerTargetC: nil,
            plannedTotalWaterMl: document.totalPlannedWaterMl,
            cumulativeWaterTenthsMl: cumulativeWater,
            stageStartElapsedMs: pourStartElapsedMs
        )
    }

    /// Projects a sub-curve `ExtractionTelemetry` onto the unified cumulative timeline.
    public func projectExtractionFrame(_ frame: ExtractionTelemetry, nowMs: Int64) -> ExtractionTelemetry {
        lastExtractionFrameAtMs = nowMs
        let activePourPhase = (phase == .pouring || phase == .stopping)
        if activePourPhase && frame.totalWaterTenthsMl > currentSubCurveWaterTenthsMl {
            currentSubCurveWaterTenthsMl = frame.totalWaterTenthsMl
        }
        let activePourFrame = activePourPhase && frame.valveOpen && !frame.brewWait
        if activePourFrame {
            hasObservedBrewingFrame = true
            if phase == .pouring {
                currentRunObservedBrewingFrame = true
            }
        }
        let cumulativeWater = min(max(completedWaterTenthsMl + currentSubCurveWaterTenthsMl, 0), 65_535)
        let cumulativeElapsed = Int(min(max((nowMs - sequenceStartedAtMs) / 1000, 0), 65_535))
        if phase == .resting {
            lastRestPointAtMs = nowMs
            return ExtractionTelemetry(
                slotOrPhase: 8,
                elapsedSeconds: cumulativeElapsed,
                pressureTenthsBar: 0,
                totalWaterTenthsMl: cumulativeWater,
                brewTemperatureHundredthsC: frame.brewTemperatureHundredthsC,
                flowTenthsMlPerSecond: 0,
                statusBits: 64,
                manualStageRaw: 0,
                raw: frame.raw
            )
        }
        if activePourPhase && hasObservedBrewingFrame && (!frame.valveOpen || frame.brewWait) {
            return ExtractionTelemetry(
                slotOrPhase: frame.slotOrPhase,
                elapsedSeconds: cumulativeElapsed,
                pressureTenthsBar: 0,
                totalWaterTenthsMl: cumulativeWater,
                brewTemperatureHundredthsC: frame.brewTemperatureHundredthsC,
                flowTenthsMlPerSecond: 0,
                statusBits: 64,
                manualStageRaw: 0,
                raw: frame.raw
            )
        }
        return ExtractionTelemetry(
            slotOrPhase: frame.slotOrPhase,
            elapsedSeconds: cumulativeElapsed,
            pressureTenthsBar: frame.pressureTenthsBar,
            totalWaterTenthsMl: cumulativeWater,
            brewTemperatureHundredthsC: frame.brewTemperatureHundredthsC,
            flowTenthsMlPerSecond: frame.flowTenthsMlPerSecond,
            statusBits: frame.statusBits,
            manualStageRaw: frame.manualStageRaw,
            raw: frame.raw
        )
    }

    /// Bridges live `IdleTelemetry` across pour-end confirmation windows and `.resting` drawdowns
    /// with `statusBits = 64` so all curves stay continuous without artificial gaps.
    public func projectRestFrame(_ idle: IdleTelemetry, nowMs: Int64) -> ExtractionTelemetry? {
        guard active, lastExtractionFrameAtMs != 0 else { return nil }
        guard nowMs - lastExtractionFrameAtMs >= 350 else { return nil }
        guard lastRestPointAtMs == 0 || nowMs - lastRestPointAtMs >= 350 else { return nil }
        lastRestPointAtMs = nowMs
        let cumulativeWater = min(max(completedWaterTenthsMl + currentSubCurveWaterTenthsMl, 0), 65_535)
        let cumulativeElapsed = Int(min(max((nowMs - sequenceStartedAtMs) / 1000, 0), 65_535))
        return ExtractionTelemetry(
            slotOrPhase: 8,
            elapsedSeconds: cumulativeElapsed,
            pressureTenthsBar: 0,
            totalWaterTenthsMl: cumulativeWater,
            brewTemperatureHundredthsC: idle.brewTemperatureHundredthsC,
            flowTenthsMlPerSecond: 0,
            statusBits: 64,
            manualStageRaw: 0,
            raw: idle.raw
        )
    }

    public func checkTotalWeightReached(currentBeverageOrWeightHundredths: Int?) -> Bool {
        guard scaleMode, totalTargetHundredthsGram > 0, let currentBeverageOrWeightHundredths else {
            return false
        }
        return currentBeverageOrWeightHundredths >= totalTargetHundredthsGram
    }

    /// Feeds a live corrected boiler temperature and flow sample into the continuous 2-node grey-box
    /// Kalman thermal observer across both `.pouring` and `.resting`.
    public func observeTelemetry(
        correctedHundredthsC: Int?,
        flowMlPerSec: Double,
        isBrewing: Bool,
        boilerSetpointC: Int?,
        nowMs: Int64
    ) {
        guard active, let correctedHundredthsC else { return }
        let currentRunTempC = runs.indices.contains(currentRunIndex) ? runs[currentRunIndex].desiredTemperatureC : nil
        let activeSetpoint: Int? = isBrewing
            ? (activeBrewWaitTargetC ?? currentRunTempC ?? boilerSetpointC)
            : (activeBrewWaitTargetC ?? boilerSetpointC ?? currentRunTempC)
        guard let activeSetpoint else { return }
        thermalObserver.observe(
            tempC: Double(correctedHundredthsC) / 100.0,
            activeSetpointC: Double(activeSetpoint),
            isBrewing: isBrewing,
            flowMlPerSec: flowMlPerSec,
            nowMs: nowMs
        )
    }

    public func observeRestTemperature(
        correctedHundredthsC: Int?,
        nowMs: Int64,
        boilerSetpointC: Int? = nil
    ) {
        guard phase == .resting else { return }
        observeTelemetry(
            correctedHundredthsC: correctedHundredthsC,
            flowMlPerSec: 0.0,
            isBrewing: false,
            boilerSetpointC: boilerSetpointC,
            nowMs: nowMs
        )
    }

    public func predictedZeroHeatPeakHundredthsC(correctedHundredthsC: Int) -> Int {
        let peakC = ThermalCommandGovernor.predictedZeroHeatPeakC(
            observer: thermalObserver,
            measuredTempC: Double(correctedHundredthsC) / 100.0
        )
        return Int((peakC * 100.0).rounded(.toNearestOrEven))
    }

    private func isObserverAligned(correctedHundredthsC: Int) -> Bool {
        thermalObserver.isInitialized
            && abs(thermalObserver.estimatedNtcC * 100.0 - Double(correctedHundredthsC)) <= 80.0
    }

    private func isWithinLeadStartWindow(correctedHundredthsC: Int, targetC: Int) -> Bool {
        let targetHundredths = targetC * 100
        let predPeakHundredths = predictedZeroHeatPeakHundredthsC(correctedHundredthsC: correctedHundredthsC)
        let directRange = (targetHundredths - Self.leadStartDirectFloorHundredths)...(targetHundredths + Self.leadStartOvershootCeilHundredths)
        let leadRange = (targetHundredths - Self.leadStartFloorDeltaHundredths)...(targetHundredths + Self.leadStartOvershootCeilHundredths)
        return directRange.contains(correctedHundredthsC)
            || (leadRange.contains(correctedHundredthsC) && predPeakHundredths >= targetHundredths - Self.leadPeakMarginHundredths)
    }

    private func canDispatchNonCoolingAtTemperature(correctedHundredthsC: Int, targetC: Int) -> Bool {
        if BrewPreparation.isAtTarget(correctedHundredthsC: correctedHundredthsC, targetC: targetC) {
            return true
        }
        if interPourPreheatState == .failed || !isObserverAligned(correctedHundredthsC: correctedHundredthsC) {
            return false
        }
        return isWithinLeadStartWindow(correctedHundredthsC: correctedHundredthsC, targetC: targetC)
    }

    /// Returns the desired temporary `0x11 brewWait` command (`75..105`, or `0` to cancel back to global setpoint).
    public func pendingInterPourPreheatTarget(
        studioMode: Bool,
        boilerSetpointC: Int?,
        correctedHundredthsC: Int?,
        boilerHeatingEnabled: Bool?,
        firmwareInteger: Int?,
        nowMs: Int64 = 0
    ) -> Int? {
        guard phase == .resting, studioMode else { return nil }
        let nextIndex = currentRunIndex + 1
        guard nextIndex < runs.count else { return nil }
        let nextRun = runs[nextIndex]
        let targetC = nextRun.desiredTemperatureC
        guard (75...105).contains(targetC) else { return nil }
        if boilerHeatingEnabled == false { return nil }
        if firmwareInteger == CoffeeFirmwareProfiles.fw114 && targetC > 96 { return nil }

        if interPourPreheatRunIndex == nextIndex
            && (interPourPreheatState == .requesting || interPourPreheatState == .failed || interPourPreheatState == .unknown) {
            return nil
        }

        if interPourPreheatRunIndex == nextIndex
            && interPourRetryNotBeforeMs != .min
            && nowMs < interPourRetryNotBeforeMs {
            return nil
        }

        let prevTempC = runs[currentRunIndex].desiredTemperatureC
        let initialTempC = runs[0].desiredTemperatureC
        let isStepDown = targetC < prevTempC || targetC < initialTempC
        if isStepDown {
            if interPourPreheatRunIndex == nextIndex && interPourPreheatState != .none {
                return nil
            }
            let belowBand = correctedHundredthsC.map { $0 < targetC * 100 - 100 } ?? false
            let belowTarget = correctedHundredthsC.map { $0 < targetC * 100 } ?? false
            let boilerLowerThanTarget = boilerSetpointC.map { $0 < targetC } ?? false
            return (belowBand || (boilerLowerThanTarget && belowTarget)) ? targetC : nil
        }

        let effectiveMachineTargetC = activeBrewWaitTargetC ?? boilerSetpointC
        let remainingToDueMs = nextRunAtMs - nowMs
        let targetHundredths = targetC * 100
        let overdueBelowStartFloor: Bool = {
            guard nowMs > nextRunAtMs, let correctedHundredthsC else { return false }
            return correctedHundredthsC < targetHundredths - 100
                && !canDispatchNonCoolingAtTemperature(correctedHundredthsC: correctedHundredthsC, targetC: targetC)
        }()
        let inPrePourRestoreWindow = remainingToDueMs <= ThermalCommandGovernor.prePourRestoreWindowMs
            && !overdueBelowStartFloor

        if inPrePourRestoreWindow {
            if let activeBrewWaitTargetC, activeBrewWaitTargetC != targetC {
                return (boilerSetpointC == targetC) ? 0 : targetC
            }
            if activeBrewWaitTargetC == nil, let boilerSetpointC, boilerSetpointC != targetC {
                return targetC
            }
            if prePourRestoreComplete || activeBrewWaitTargetC == targetC {
                return nil
            }
            if let correctedHundredthsC,
               !BrewPreparation.isAtTarget(correctedHundredthsC: correctedHundredthsC, targetC: targetC) {
                return targetC
            }
            return nil
        }

        let isFirstCommandThisRest = (interPourPreheatRunIndex != nextIndex || interPourPreheatState == .none)
        if !isFirstCommandThisRest
            && lastInterPourWriteSentAtMs != .min
            && nowMs - lastInterPourWriteSentAtMs < ThermalCommandGovernor.minCommandDwellMs {
            return nil
        }

        guard let correctedHundredthsC else {
            let setpointMismatch = boilerSetpointC != nil && boilerSetpointC != targetC
            return (isFirstCommandThisRest && setpointMismatch) ? targetC : nil
        }
        if !thermalObserver.isInitialized {
            observeRestTemperature(correctedHundredthsC: correctedHundredthsC, nowMs: nowMs, boilerSetpointC: boilerSetpointC)
        }

        let maxCmdC = (firmwareInteger == CoffeeFirmwareProfiles.fw114)
            ? ThermalCommandGovernor.maxPreheatC
            : min(max(targetC, ThermalCommandGovernor.maxPreheatC), 105)
        let rawDesiredC = ThermalCommandGovernor.chooseRestSetpoint(
            observer: thermalObserver,
            measuredTempC: Double(correctedHundredthsC) / 100.0,
            targetC: targetC,
            remainingToDueMs: remainingToDueMs,
            maxCommandC: maxCmdC
        )
        let desiredC = overdueBelowStartFloor ? max(rawDesiredC, targetC) : rawDesiredC

        let currentC = effectiveMachineTargetC ?? targetC
        if isFirstCommandThisRest {
            let tempOutOfBand = !BrewPreparation.isAtTarget(correctedHundredthsC: correctedHundredthsC, targetC: targetC)
            if desiredC == currentC && !tempOutOfBand { return nil }
            if desiredC == targetC && boilerSetpointC == targetC {
                return tempOutOfBand ? targetC : nil
            }
            return desiredC
        }

        let crossedMode = ((desiredC < targetC) != (currentC < targetC))
            || ((desiredC > targetC) != (currentC > targetC))
        if !crossedMode && abs(desiredC - currentC) < 2 {
            return nil
        }
        return (desiredC == targetC && boilerSetpointC == targetC) ? 0 : desiredC
    }

    @discardableResult
    public func markInterPourPreheatRequesting(runIndex: Int, targetC: Int, nowMs: Int64 = 0) -> Bool {
        guard phase == .resting, runIndex == currentRunIndex + 1 else { return false }
        if interPourPreheatRunIndex == runIndex
            && (interPourPreheatState == .requesting || interPourPreheatState == .failed || interPourPreheatState == .unknown) {
            return false
        }
        if interPourPreheatRunIndex == runIndex
            && interPourRetryNotBeforeMs != .min
            && nowMs < interPourRetryNotBeforeMs {
            return false
        }
        interPourPreheatRunIndex = runIndex
        interPourPreheatTargetC = targetC
        interPourPreheatState = .requesting
        let nextTargetC = runs.indices.contains(runIndex) ? runs[runIndex].desiredTemperatureC : nil
        if targetC != 0 && targetC != nextTargetC {
            prePourRestoreComplete = false
        }
        if nowMs > 0 {
            lastInterPourWriteSentAtMs = nowMs
        }
        return true
    }

    public func markInterPourPreheatResult(
        runIndex: Int,
        targetC: Int,
        succeeded: Bool,
        unknown: Bool,
        nowMs: Int64 = 0
    ) {
        guard interPourPreheatRunIndex == runIndex,
              interPourPreheatTargetC == targetC,
              interPourPreheatState == .requesting else {
            return
        }
        if succeeded {
            interPourPreheatState = .active
            interPourFailureCount = 0
            interPourRetryNotBeforeMs = .min
            activeBrewWaitTargetC = (targetC == 0) ? nil : targetC
            let nextTargetC = runs.indices.contains(runIndex) ? runs[runIndex].desiredTemperatureC : nil
            if targetC == 0 || targetC == nextTargetC {
                if lastInterPourWriteSentAtMs >= nextRunAtMs - ThermalCommandGovernor.prePourRestoreWindowMs {
                    prePourRestoreComplete = true
                }
            } else {
                prePourRestoreComplete = false
            }
        } else if unknown {
            interPourPreheatState = .unknown
            interPourRetryNotBeforeMs = .min
            if phase == .resting {
                waitingTemperatureC = nil
                phase = .outcomeUnknown
                terminalReason = Self.reasonInterPourPreheatUnknown
            }
        } else {
            interPourFailureCount += 1
            if interPourFailureCount > Self.maxInterPourRetries {
                interPourPreheatState = .failed
                interPourRetryNotBeforeMs = .min
            } else {
                let failedAtMs: Int64
                if nowMs > 0 {
                    failedAtMs = nowMs
                } else if lastInterPourWriteSentAtMs != .min {
                    failedAtMs = lastInterPourWriteSentAtMs
                } else {
                    failedAtMs = 0
                }
                interPourRetryNotBeforeMs = failedAtMs + Self.interPourRetryCooldownMs
                interPourPreheatState = (activeBrewWaitTargetC != nil) ? .active : .none
            }
        }
    }

    public func consumeInterPourPreheatForCancel() -> Bool {
        let needsCancel = hasActiveInterPourPreheat
        clearInterPourPreheat()
        return needsCancel
    }

    private func clearInterPourPreheat() {
        interPourPreheatState = .none
        interPourPreheatTargetC = nil
        activeBrewWaitTargetC = nil
        interPourPreheatRunIndex = -1
        lastInterPourWriteSentAtMs = .min
        prePourRestoreComplete = false
        interPourFailureCount = 0
        interPourRetryNotBeforeMs = .min
    }

    public func onUnderlyingState(
        _ underlying: ExtractionState,
        nowMs: Int64,
        startRejectedBeforeTransport: Bool = false,
        canRetryInRest: Bool = false
    ) {
        switch phase {
        case .pouring:
            switch underlying {
            case .running:
                pendingRestRollback = nil
            case .outcomeUnknown:
                pendingRestRollback = nil
                waitingTemperatureC = nil
                phase = .outcomeUnknown
                terminalReason = Self.reasonSubRunUnknown
            case .idle:
                let rollback = pendingRestRollback
                pendingRestRollback = nil
                waitingTemperatureC = nil
                if currentRunIndex == 0 && lastExtractionFrameAtMs == 0 {
                    phase = .abortedIdle
                    terminalReason = nil
                } else if startRejectedBeforeTransport,
                          canRetryInRest,
                          let rollback,
                          !currentRunObservedBrewingFrame {
                    if nowMs - rollback.previousNextRunAtMs > Self.restWaitTimeoutMs {
                        activeBrewWaitTargetC = rollback.previousActiveBrewWaitTargetC
                        completedWaterTenthsMl = min(completedWaterTenthsMl + currentSubCurveWaterTenthsMl, 65_535)
                        currentSubCurveWaterTenthsMl = 0
                        phase = .endedObserved
                        terminalReason = Self.reasonInterPourTempTimeout
                    } else {
                        restoreFromRollback(rollback)
                        waitingTemperatureC = runs.indices.contains(currentRunIndex + 1)
                            ? runs[currentRunIndex + 1].desiredTemperatureC
                            : nil
                        phase = .resting
                    }
                } else {
                    if let rollback, let prevTarget = rollback.previousActiveBrewWaitTargetC {
                        activeBrewWaitTargetC = prevTarget
                    }
                    completedWaterTenthsMl = min(completedWaterTenthsMl + currentSubCurveWaterTenthsMl, 65_535)
                    currentSubCurveWaterTenthsMl = 0
                    phase = .endedObserved
                    terminalReason = Self.reasonNextRunNotStarted
                }
            case .endedObserved:
                pendingRestRollback = nil
                completedWaterTenthsMl = min(completedWaterTenthsMl + currentSubCurveWaterTenthsMl, 65_535)
                currentSubCurveWaterTenthsMl = 0
                if currentRunIndex >= runs.count - 1 {
                    phase = .endedObserved
                    terminalReason = Self.reasonCompleted
                    return
                }
                let finishedRun = runs[currentRunIndex]
                if let cyclePeriod = finishedRun.cyclePeriodSeconds {
                    let settleFloor = nowMs + Int64(CurveSequenceDocument.minSettleSeconds) * 1_000
                    let cycleTarget = currentPourStartedAtMs + Int64(cyclePeriod) * 1_000
                    nextRunAtMs = max(settleFloor, cycleTarget)
                } else {
                    nextRunAtMs = nowMs + Int64(finishedRun.minRestAfterSeconds) * 1_000
                }
                phase = .resting
                waitingTemperatureC = nil
                clearInterPourPreheat()
            default:
                break
            }

        case .stopping:
            switch underlying {
            case .endedObserved, .idle:
                pendingRestRollback = nil
                completedWaterTenthsMl = min(completedWaterTenthsMl + currentSubCurveWaterTenthsMl, 65_535)
                currentSubCurveWaterTenthsMl = 0
                phase = .endedObserved
                if terminalReason == nil {
                    terminalReason = StopReason.manual.rawValue
                }
            case .outcomeUnknown:
                pendingRestRollback = nil
                phase = .outcomeUnknown
            default:
                break
            }

        default:
            break
        }
    }

    private func restoreFromRollback(_ rollback: RestRollbackSnapshot) {
        currentRunIndex = rollback.previousRunIndex
        currentPourStartedAtMs = rollback.previousPourStartedAtMs
        while pourStartElapsedMs.count > rollback.previousPourStartElapsedMsCount {
            pourStartElapsedMs.removeLast()
        }
        nextRunAtMs = rollback.previousNextRunAtMs
        activeBrewWaitTargetC = rollback.previousActiveBrewWaitTargetC
        interPourPreheatState = rollback.previousInterPourPreheatState
        interPourPreheatTargetC = rollback.previousInterPourPreheatTargetC
        interPourPreheatRunIndex = rollback.previousInterPourPreheatRunIndex
        lastInterPourWriteSentAtMs = rollback.previousLastInterPourWriteSentAtMs
        prePourRestoreComplete = rollback.previousPrePourRestoreComplete
        interPourFailureCount = rollback.previousInterPourFailureCount
        interPourRetryNotBeforeMs = rollback.previousInterPourRetryNotBeforeMs
        currentSubCurveWaterTenthsMl = 0
        currentRunObservedBrewingFrame = false
    }

    public func onSyncDispatchRejected(nowMs: Int64, canRetryInRest: Bool) -> Bool {
        guard phase == .resting, currentRunIndex + 1 < runs.count else { return false }
        if canRetryInRest && nowMs - nextRunAtMs <= Self.restWaitTimeoutMs {
            waitingTemperatureC = runs[currentRunIndex + 1].desiredTemperatureC
            return true
        }
        waitingTemperatureC = nil
        phase = .endedObserved
        terminalReason = canRetryInRest ? Self.reasonInterPourTempTimeout : Self.reasonNextRunConditionsNotMet
        return false
    }

    public func evaluateRestTick(
        nowMs: Int64,
        coffeeReady: Bool,
        studioMode: Bool,
        correctedHundredthsC: Int?,
        boilerHeatingEnabled: Bool? = nil,
        firmwareInteger: Int? = nil
    ) -> RestTickAction {
        guard phase == .resting else { return .keepWaiting }
        if !coffeeReady {
            waitingTemperatureC = nil
            phase = .outcomeUnknown
            terminalReason = Self.reasonInterPourDisconnected
            return .abortFailed(reason: Self.reasonInterPourDisconnected)
        }
        if interPourPreheatState == .unknown {
            waitingTemperatureC = nil
            phase = .outcomeUnknown
            terminalReason = Self.reasonInterPourPreheatUnknown
            return .abortFailed(reason: Self.reasonInterPourPreheatUnknown)
        }
        if nowMs < nextRunAtMs {
            return .keepWaiting
        }

        let nextIndex = currentRunIndex + 1
        guard nextIndex < runs.count else { return .keepWaiting }
        let nextRun = runs[nextIndex]
        let prevTempC = runs[currentRunIndex].desiredTemperatureC
        let initialTempC = runs[0].desiredTemperatureC
        let peakPriorTempC = runs.prefix(nextIndex).map(\.desiredTemperatureC).max() ?? prevTempC
        let isIntentionalCooling = nextRun.desiredTemperatureC < prevTempC || nextRun.desiredTemperatureC < initialTempC

        if studioMode {
            if interPourPreheatState == .requesting {
                if nowMs - nextRunAtMs > Self.restWaitTimeoutMs {
                    waitingTemperatureC = nil
                    phase = .endedObserved
                    terminalReason = Self.reasonInterPourTempTimeout
                    return .abortFailed(reason: Self.reasonInterPourTempTimeout)
                }
                waitingTemperatureC = nextRun.desiredTemperatureC
                return .keepWaiting
            }
            if !isIntentionalCooling,
               let activeBrewWaitTargetC,
               activeBrewWaitTargetC != nextRun.desiredTemperatureC {
                if interPourPreheatState == .failed {
                    waitingTemperatureC = nil
                    phase = .endedObserved
                    terminalReason = Self.reasonInterPourPreheatNotSent
                    return .abortFailed(reason: Self.reasonInterPourPreheatNotSent)
                }
                if nowMs - nextRunAtMs > Self.restWaitTimeoutMs {
                    waitingTemperatureC = nil
                    phase = .endedObserved
                    terminalReason = Self.reasonInterPourTempTimeout
                    return .abortFailed(reason: Self.reasonInterPourTempTimeout)
                }
                waitingTemperatureC = nextRun.desiredTemperatureC
                return .keepWaiting
            }
            guard let correctedHundredthsC else {
                if nowMs - nextRunAtMs > Self.restWaitTimeoutMs {
                    waitingTemperatureC = nil
                    phase = .endedObserved
                    terminalReason = Self.reasonInterPourTempTimeout
                    return .abortFailed(reason: Self.reasonInterPourTempTimeout)
                }
                waitingTemperatureC = nextRun.desiredTemperatureC
                return .keepWaiting
            }
            let atSteadyTarget = BrewPreparation.isAtTarget(
                correctedHundredthsC: correctedHundredthsC,
                targetC: nextRun.desiredTemperatureC
            )
            let allowLead = !isIntentionalCooling
                && interPourPreheatState != .failed
                && isObserverAligned(correctedHundredthsC: correctedHundredthsC)
            let atLeadTarget = allowLead && isWithinLeadStartWindow(
                correctedHundredthsC: correctedHundredthsC,
                targetC: nextRun.desiredTemperatureC
            )
            if !atSteadyTarget && !atLeadTarget {
                let actualWholeC = (correctedHundredthsC + 50) / 100
                if isIntentionalCooling && (nextRun.desiredTemperatureC...(peakPriorTempC + 2)).contains(actualWholeC) {
                    waitingTemperatureC = nil
                    var aligned = nextRun.parameters
                    aligned.temperatureC = min(max(actualWholeC, 75), 105)
                    return .dispatchNextRun(run: nextRun, effectiveParameters: aligned, allowThermalLeadStart: false)
                }
                if boilerHeatingEnabled == false {
                    waitingTemperatureC = nil
                    phase = .endedObserved
                    terminalReason = Self.reasonInterPourHeatingOff
                    return .abortFailed(reason: Self.reasonInterPourHeatingOff)
                }
                if firmwareInteger == CoffeeFirmwareProfiles.fw114 && nextRun.desiredTemperatureC > 96 {
                    waitingTemperatureC = nil
                    phase = .endedObserved
                    terminalReason = Self.reasonInterPourFw114Cap
                    return .abortFailed(reason: Self.reasonInterPourFw114Cap)
                }
                if interPourPreheatState == .failed {
                    waitingTemperatureC = nil
                    phase = .endedObserved
                    terminalReason = Self.reasonInterPourPreheatNotSent
                    return .abortFailed(reason: Self.reasonInterPourPreheatNotSent)
                }
                if nowMs - nextRunAtMs > Self.restWaitTimeoutMs {
                    waitingTemperatureC = nil
                    phase = .endedObserved
                    terminalReason = Self.reasonInterPourTempTimeout
                    return .abortFailed(reason: Self.reasonInterPourTempTimeout)
                }
                waitingTemperatureC = nextRun.desiredTemperatureC
                return .keepWaiting
            }
            waitingTemperatureC = nil
            return .dispatchNextRun(run: nextRun, effectiveParameters: nextRun.parameters, allowThermalLeadStart: allowLead)
        }

        waitingTemperatureC = nil
        return .dispatchNextRun(run: nextRun, effectiveParameters: nextRun.parameters, allowThermalLeadStart: false)
    }

    @discardableResult
    public func markNextRunDispatched(runIndex: Int, nowMs: Int64) -> Bool {
        guard phase == .resting, runIndex == currentRunIndex + 1, runIndex < runs.count else {
            return false
        }
        pendingRestRollback = RestRollbackSnapshot(
            previousRunIndex: currentRunIndex,
            previousPourStartedAtMs: currentPourStartedAtMs,
            previousPourStartElapsedMsCount: pourStartElapsedMs.count,
            previousNextRunAtMs: nextRunAtMs,
            previousActiveBrewWaitTargetC: activeBrewWaitTargetC,
            previousInterPourPreheatState: interPourPreheatState,
            previousInterPourPreheatTargetC: interPourPreheatTargetC,
            previousInterPourPreheatRunIndex: interPourPreheatRunIndex,
            previousLastInterPourWriteSentAtMs: lastInterPourWriteSentAtMs,
            previousPrePourRestoreComplete: prePourRestoreComplete,
            previousInterPourFailureCount: interPourFailureCount,
            previousInterPourRetryNotBeforeMs: interPourRetryNotBeforeMs
        )
        currentRunIndex = runIndex
        currentPourStartedAtMs = nowMs
        currentSubCurveWaterTenthsMl = 0
        currentRunObservedBrewingFrame = false
        waitingTemperatureC = nil
        clearInterPourPreheat()
        let elapsedMs = max(nowMs - sequenceStartedAtMs, 0)
        if pourStartElapsedMs.count <= runIndex {
            pourStartElapsedMs.append(elapsedMs)
        } else {
            pourStartElapsedMs[runIndex] = elapsedMs
        }
        phase = .pouring
        return true
    }

    public func markDispatchFailed(reason: String, unknown: Bool = false) {
        pendingRestRollback = nil
        waitingTemperatureC = nil
        terminalReason = reason
        phase = unknown ? .outcomeUnknown : .endedObserved
    }

    /// Requests stopping the entire sequence.
    /// Returns `true` if the machine is currently pouring and must receive a `stop` command;
    /// returns `false` if already idle in `.resting` (stopped immediately).
    @discardableResult
    public func requestStop(reason: String = StopReason.manual.rawValue) -> Bool {
        pendingRestRollback = nil
        switch phase {
        case .resting:
            if terminalReason == nil {
                terminalReason = reason
            }
            waitingTemperatureC = nil
            phase = .endedObserved
            return false
        case .pouring:
            if terminalReason == nil {
                terminalReason = reason
            }
            phase = .stopping
            return true
        default:
            return false
        }
    }
}
