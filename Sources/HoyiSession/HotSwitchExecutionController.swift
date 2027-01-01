import Foundation
import HoyiProtocol

/// Persisted stage transition marker written alongside shot samples (`stage-markers-<id>.tsv`).
public struct HotSwitchStageMarker: Equatable, Hashable, Sendable {
    public let stageNumber: Int
    public let elapsedMs: Int64
    public let summary: String

    public init(stageNumber: Int, elapsedMs: Int64, summary: String) {
        self.stageNumber = stageNumber
        self.elapsedMs = elapsedMs
        self.summary = summary
    }
}

/// Pure, synchronous 1–20 stage `0x02` hot-switch execution scheduler for Schema 4 / `adv-preset-*`
/// advanced curves.
///
/// Key invariants:
/// - Anchors shot/stage timers and the 4000 ms scale initial grace window to actual `.running` entry
///   (`onRunningStarted(nowMs:)`) so slow preflight tares never eat Stage 0 duration or grace.
/// - Independently stitches `0x80` elapsed seconds and water volume across firmware resets
///   (1500 ms reset window) so zero-water Bloom frames never prematurely clear elapsed-second offset.
/// - Clears `0x20` (`brewWait`) and keeps `0x40` (`valveOpen`) in projected telemetry frames so Bloom
///   does not zero out display timers.
/// - Filters bump spikes (`dtMs <= 400 && abs(delta) > 150`), computes `0.6 / 0.4` EMA flow
///   (`0...6.0 g/s`), applies 250 ms lookahead (`0...150` cg) on intermediate weight cuts and
///   compensation on the final weight cut, and debounces weight cuts with 2 consecutive hits.
/// - Immediately aborts with `.stop(reason: .scaleUnavailable, trigger: .scaleDisconnected)` if a
///   scale-requiring profile loses scale readiness or heartbeat goes stale (`>1500ms` past `4000ms` grace).
/// - Never retries `.unknown`, `.failed`, or `.cancelled` hot-switch results (hardware remaining water
///   ceiling protects the active stage).
public final class HotSwitchExecutionController {
    public static let minRemainingSafetyWaterMl: Int = 15
    public static let spikeWindowMs: Int64 = 400
    public static let spikeDeltaHundredthsGram: Int = 150
    public static let hotSwitchLeadSeconds: Double = 0.25
    public static let maxLeadHundredthsGram: Int = 150
    public static let requiredConsecutiveWeightHits: Int = 2
    public static let intermediateWeightMinShotMs: Int64 = 800
    public static let finalWeightMinShotMs: Int64 = 2_000
    public static let scaleStaleAbortMs: Int64 = 1_500
    public static let scaleInitialGraceMs: Int64 = 4_000
    public static let resetWindowMs: Int64 = 1_500
    public static let minFlowDeltaMs: Int64 = 50
    public static let maxSmoothedFlowGramsPerSecond: Double = 6.0

    public enum TriggerReason: String, Equatable, Hashable, Sendable {
        case weight = "WEIGHT"
        case time = "TIME"
        case water = "WATER"
        case safetyTimeout = "SAFETY_TIMEOUT"
        case safetyWater = "SAFETY_WATER"
        case scaleDisconnected = "SCALE_DISCONNECTED"
        case manual = "MANUAL"
    }

    public struct StageTransition: Equatable, Hashable, Sendable {
        public let stageIndex: Int
        public let stageNumber: Int
        public let stageName: String
        public let action: AdvancedCurveProfile.StageAction
        public let targetTenths: Int
        public let elapsedMs: Int64
        public let trigger: TriggerReason?

        public init(
            stageIndex: Int,
            stageNumber: Int,
            stageName: String,
            action: AdvancedCurveProfile.StageAction,
            targetTenths: Int,
            elapsedMs: Int64,
            trigger: TriggerReason?
        ) {
            self.stageIndex = stageIndex
            self.stageNumber = stageNumber
            self.stageName = stageName
            self.action = action
            self.targetTenths = targetTenths
            self.elapsedMs = elapsedMs
            self.trigger = trigger
        }
    }

    public enum Action: Equatable, Sendable {
        case none
        case hotSwitch(nextStageIndex: Int, parameters: StartParameters, trigger: TriggerReason)
        case stop(reason: StopReason, trigger: TriggerReason)
    }

    /// Immutable read-only status snapshot projected into `LiveRuntimeSnapshot`.
    /// Never sets `machineWritePendingBusy` or grants BLE control authority.
    public struct LiveStatus: Equatable, Hashable, Sendable {
        public let curveId: String
        public let curveName: String
        public let active: Bool
        public let runningStarted: Bool
        public let currentStageIndex: Int
        public let currentStageNumber: Int
        public let totalStages: Int
        public let currentStageName: String
        public let currentStageAction: AdvancedCurveProfile.StageAction
        public let currentStageTargetTenths: Int
        public let currentStageExitType: AdvancedCurveProfile.ExitConditionType
        public let currentStageExitValue: Int
        public let effectiveFinalTargetWeightHundredthsGram: Int
        public let hotSwitchCount: Int
        public let hotSwitchInFlight: Bool
        public let completedNormally: Bool
        public let stoppedEarly: Bool
        public let abortedByScaleDisconnect: Bool
        public let outcomeUnknown: Bool
        public let hotSwitchFailedOrHalted: Bool
        public let smoothedFlowGramsPerSecond: Double
        public let lastAcceptedWeightHundredthsGram: Int?
        public let stitchedElapsedSeconds: Int
        public let stitchedWaterTenthsMl: Int
        public let stageElapsedMs: Int64
        public let stageWaterTenthsMl: Int
        public let transitions: [StageTransition]
        public let terminalTrigger: TriggerReason?

        public init(
            curveId: String,
            curveName: String,
            active: Bool,
            runningStarted: Bool,
            currentStageIndex: Int,
            currentStageNumber: Int,
            totalStages: Int,
            currentStageName: String,
            currentStageAction: AdvancedCurveProfile.StageAction,
            currentStageTargetTenths: Int,
            currentStageExitType: AdvancedCurveProfile.ExitConditionType,
            currentStageExitValue: Int,
            effectiveFinalTargetWeightHundredthsGram: Int,
            hotSwitchCount: Int,
            hotSwitchInFlight: Bool,
            completedNormally: Bool,
            stoppedEarly: Bool,
            abortedByScaleDisconnect: Bool,
            outcomeUnknown: Bool,
            hotSwitchFailedOrHalted: Bool,
            smoothedFlowGramsPerSecond: Double,
            lastAcceptedWeightHundredthsGram: Int?,
            stitchedElapsedSeconds: Int,
            stitchedWaterTenthsMl: Int,
            stageElapsedMs: Int64,
            stageWaterTenthsMl: Int,
            transitions: [StageTransition],
            terminalTrigger: TriggerReason?
        ) {
            self.curveId = curveId
            self.curveName = curveName
            self.active = active
            self.runningStarted = runningStarted
            self.currentStageIndex = currentStageIndex
            self.currentStageNumber = currentStageNumber
            self.totalStages = totalStages
            self.currentStageName = currentStageName
            self.currentStageAction = currentStageAction
            self.currentStageTargetTenths = currentStageTargetTenths
            self.currentStageExitType = currentStageExitType
            self.currentStageExitValue = currentStageExitValue
            self.effectiveFinalTargetWeightHundredthsGram = effectiveFinalTargetWeightHundredthsGram
            self.hotSwitchCount = hotSwitchCount
            self.hotSwitchInFlight = hotSwitchInFlight
            self.completedNormally = completedNormally
            self.stoppedEarly = stoppedEarly
            self.abortedByScaleDisconnect = abortedByScaleDisconnect
            self.outcomeUnknown = outcomeUnknown
            self.hotSwitchFailedOrHalted = hotSwitchFailedOrHalted
            self.smoothedFlowGramsPerSecond = smoothedFlowGramsPerSecond
            self.lastAcceptedWeightHundredthsGram = lastAcceptedWeightHundredthsGram
            self.stitchedElapsedSeconds = stitchedElapsedSeconds
            self.stitchedWaterTenthsMl = stitchedWaterTenthsMl
            self.stageElapsedMs = stageElapsedMs
            self.stageWaterTenthsMl = stageWaterTenthsMl
            self.transitions = transitions
            self.terminalTrigger = terminalTrigger
        }
    }

    public let curveId: String
    public let curveName: String
    public let profile: AdvancedCurveProfile
    public let temperatureC: Int
    public let effectiveFinalTargetWeightHundredthsGram: Int
    private let effectiveFinalCompensationHundredthsGram: Int

    public private(set) var active: Bool = true
    public private(set) var runningStarted: Bool
    public private(set) var currentStageIndex: Int = 0
    public private(set) var hotSwitchCount: Int = 0
    public private(set) var hotSwitchInFlight: Bool = false
    public private(set) var completedNormally: Bool = false
    public private(set) var stoppedEarly: Bool = false
    public private(set) var abortedByScaleDisconnect: Bool = false
    public private(set) var outcomeUnknown: Bool = false
    public private(set) var hotSwitchFailedOrHalted: Bool = false
    public private(set) var terminalTrigger: TriggerReason?
    public private(set) var transitions: [StageTransition]

    public private(set) var shotStartedAtMs: Int64
    public private(set) var stageStartedAtMs: Int64
    public private(set) var lastScaleHeartbeatMs: Int64
    public private(set) var lastValidWeightTimestampMs: Int64
    public private(set) var lastAcceptedWeightHundredthsGram: Int?
    public private(set) var lastAcceptedWeightAtMs: Int64?
    public private(set) var smoothedFlowGramsPerSecond: Double = 0.0

    // Independent monotonic 0x80 stitching state (seconds & water tracked separately)
    private var activeSecOffset: Int = 0
    private var pendingSecOffset: Int = 0
    private var awaitingSecReset: Bool = false
    private var lastRawSec: Int = -1
    public private(set) var lastStitchedSec: Int = 0

    private var activeWaterOffset: Int = 0
    private var pendingWaterOffset: Int = 0
    private var awaitingWaterReset: Bool = false
    private var lastRawWater: Int = -1
    public private(set) var lastStitchedWaterTenths: Int = 0
    private var stageStartWaterTenths: Int = 0

    private var consecutiveWeightHits: Int = 0
    private var lastWeightHitSampleAtMs: Int64?
    private var pendingNextStageIndex: Int?
    private var pendingTransitionTrigger: TriggerReason?

    public static func effectiveFinalTargetWeightHundredthsGram(
        profile: AdvancedCurveProfile,
        overrideHundredthsGram: Int?
    ) -> Int {
        guard let last = profile.stages.last, last.exitType == .weight else { return 0 }
        guard let override = overrideHundredthsGram else { return last.exitValue }
        let floor = max(profile.previousWeightExitBefore(profile.stages.count - 1) + 50, 50)
        return min(max(override, floor), AdvancedCurveProfile.maxWeightExitHundredthsGram)
    }

    public init(
        curveId: String = "",
        curveName: String = "",
        profile: AdvancedCurveProfile,
        temperatureC: Int,
        startedAtMs: Int64,
        initiallyRunning: Bool = false,
        finalTargetWeightOverrideHundredthsGram: Int? = nil
    ) throws {
        try profile.validate()
        guard CustomCurveDocument.temperatureRange.contains(temperatureC) else {
            throw SessionError.invalidArgument("temperatureC \(temperatureC) outside supported range")
        }
        self.curveId = curveId
        self.curveName = curveName
        self.profile = profile
        self.temperatureC = temperatureC
        let resolvedFinalTarget = Self.effectiveFinalTargetWeightHundredthsGram(
            profile: profile,
            overrideHundredthsGram: finalTargetWeightOverrideHundredthsGram
        )
        self.effectiveFinalTargetWeightHundredthsGram = resolvedFinalTarget
        if resolvedFinalTarget > 0 {
            self.effectiveFinalCompensationHundredthsGram = min(
                profile.compensationHundredthsGram,
                resolvedFinalTarget - 1
            )
        } else {
            self.effectiveFinalCompensationHundredthsGram = 0
        }
        self.runningStarted = initiallyRunning
        self.shotStartedAtMs = startedAtMs
        self.stageStartedAtMs = startedAtMs
        self.lastScaleHeartbeatMs = startedAtMs
        self.lastValidWeightTimestampMs = startedAtMs
        let first = profile.stages[0]
        self.transitions = [
            StageTransition(
                stageIndex: 0,
                stageNumber: 1,
                stageName: first.name,
                action: first.action,
                targetTenths: first.targetTenths,
                elapsedMs: 0,
                trigger: nil
            )
        ]
    }

    /// Anchors shot start, Stage 0 start, and scale grace timestamps to the exact instant
    /// `ExtractionController` enters `.running` (after any preflight scale tare finishes).
    public func onRunningStarted(nowMs: Int64) {
        guard !runningStarted else { return }
        runningStarted = true
        shotStartedAtMs = nowMs
        stageStartedAtMs = nowMs
        lastValidWeightTimestampMs = nowMs
        lastScaleHeartbeatMs = max(lastScaleHeartbeatMs, nowMs)
        consecutiveWeightHits = 0
        lastWeightHitSampleAtMs = nil
    }

    /// Records a fresh live scale packet heartbeat independently of weight delta acceptance,
    /// preventing false scale-timeout aborts while weight is momentarily flat.
    public func observeScaleHeartbeat(atMs: Int64) {
        if atMs > lastScaleHeartbeatMs {
            lastScaleHeartbeatMs = atMs
        }
    }

    /// Filters cup-bump spikes (`dtMs <= 400 && abs(delta) > 150`) and updates `0.6 / 0.4` EMA flow
    /// (`0...6.0 g/s`) from confirmed net beverage weight in hundredths of a gram.
    public func observeBeverageWeight(_ hundredthsGram: Int, atMs: Int64) {
        observeScaleHeartbeat(atMs: atMs)
        guard let prevAt = lastAcceptedWeightAtMs,
              let prevWeight = lastAcceptedWeightHundredthsGram else {
            lastAcceptedWeightHundredthsGram = hundredthsGram
            lastAcceptedWeightAtMs = atMs
            lastValidWeightTimestampMs = atMs
            return
        }
        let dtMs = atMs - prevAt
        guard dtMs > 0 else { return }

        let delta = hundredthsGram - prevWeight
        if dtMs <= Self.spikeWindowMs && abs(delta) > Self.spikeDeltaHundredthsGram {
            return
        }

        if dtMs >= Self.minFlowDeltaMs {
            let instantFlow = (Double(max(delta, 0)) / 100.0) / (Double(dtMs) / 1_000.0)
            let clamped = min(max(instantFlow, 0.0), Self.maxSmoothedFlowGramsPerSecond)
            if smoothedFlowGramsPerSecond <= 0.0 {
                smoothedFlowGramsPerSecond = clamped
            } else {
                smoothedFlowGramsPerSecond = smoothedFlowGramsPerSecond * 0.6 + clamped * 0.4
            }
        }

        lastAcceptedWeightHundredthsGram = hundredthsGram
        lastAcceptedWeightAtMs = atMs
        lastValidWeightTimestampMs = atMs
    }

    /// Independently stitches `0x80` elapsed seconds and cumulative water across firmware stage resets
    /// and clears `brewWait` (`0x20`) while preserving `valveOpen` (`0x40`).
    public func projectExtractionFrame(_ frame: ExtractionTelemetry, nowMs: Int64) -> ExtractionTelemetry {
        let rawSec = max(0, frame.elapsedSeconds)
        let rawWater = max(0, frame.totalWaterTenthsMl)
        let pastResetWindow = (nowMs - stageStartedAtMs) >= Self.resetWindowMs

        let stitchedSec: Int
        if awaitingSecReset {
            let secResetDetected = (rawSec == 0 && lastRawSec > 0)
                || (lastRawSec >= 0 && rawSec < lastRawSec)
                || (lastRawSec <= 0 && rawSec <= 1)
                || pastResetWindow
            if secResetDetected {
                activeSecOffset = pendingSecOffset
                awaitingSecReset = false
                stitchedSec = max(lastStitchedSec, activeSecOffset + rawSec)
            } else {
                stitchedSec = max(lastStitchedSec, activeSecOffset + rawSec)
                pendingSecOffset = max(pendingSecOffset, stitchedSec)
            }
        } else {
            if lastRawSec >= 2 && rawSec + 1 < lastRawSec {
                activeSecOffset = max(activeSecOffset, lastStitchedSec)
            }
            stitchedSec = max(lastStitchedSec, activeSecOffset + rawSec)
        }
        lastRawSec = rawSec
        lastStitchedSec = stitchedSec

        let stitchedWater: Int
        if awaitingWaterReset {
            let waterResetDetected = (rawWater <= 5 && lastRawWater > 5)
                || (lastRawWater >= 0 && rawWater + 5 < lastRawWater)
                || lastRawWater <= 5
                || pastResetWindow
            if waterResetDetected {
                activeWaterOffset = pendingWaterOffset
                awaitingWaterReset = false
                stitchedWater = max(lastStitchedWaterTenths, activeWaterOffset + rawWater)
            } else {
                stitchedWater = max(lastStitchedWaterTenths, activeWaterOffset + rawWater)
                pendingWaterOffset = max(pendingWaterOffset, stitchedWater)
                stageStartWaterTenths = max(stageStartWaterTenths, stitchedWater)
            }
        } else {
            if lastRawWater >= 10 && rawWater + 10 < lastRawWater {
                activeWaterOffset = max(activeWaterOffset, lastStitchedWaterTenths)
            }
            stitchedWater = max(lastStitchedWaterTenths, activeWaterOffset + rawWater)
        }
        lastRawWater = rawWater
        lastStitchedWaterTenths = stitchedWater

        let projectedStatusBits = (frame.statusBits & ~0x20) | 0x40
        return ExtractionTelemetry(
            slotOrPhase: frame.slotOrPhase,
            elapsedSeconds: stitchedSec,
            pressureTenthsBar: frame.pressureTenthsBar,
            totalWaterTenthsMl: stitchedWater,
            brewTemperatureHundredthsC: frame.brewTemperatureHundredthsC,
            flowTenthsMlPerSecond: frame.flowTenthsMlPerSecond,
            statusBits: projectedStatusBits,
            manualStageRaw: frame.manualStageRaw,
            raw: frame.raw
        )
    }

    /// Evaluates scale-disconnect safety, primary stage exit condition (`weight`/`time`/`water`),
    /// and fallback guardrails (`safetyTimeout` / non-bloom `safetyWater`) in strict precedence order.
    public func evaluate(nowMs: Int64, scaleReady: Bool) -> Action {
        guard active, runningStarted, !hotSwitchInFlight else {
            return .none
        }
        guard profile.stages.indices.contains(currentStageIndex) else {
            return .none
        }

        if profile.requiresScale {
            let heartbeatStale = (nowMs - lastScaleHeartbeatMs) > Self.scaleStaleAbortMs
                && (nowMs - shotStartedAtMs) > Self.scaleInitialGraceMs
            if !scaleReady || heartbeatStale {
                abortedByScaleDisconnect = true
                stoppedEarly = true
                active = false
                terminalTrigger = .scaleDisconnected
                return .stop(reason: .scaleUnavailable, trigger: .scaleDisconnected)
            }
        }

        guard !hotSwitchFailedOrHalted else {
            return .none
        }

        let stage = profile.stages[currentStageIndex]
        let isLast = (currentStageIndex == profile.stages.count - 1)
        let stageElapsedMs = max(0, nowMs - stageStartedAtMs)
        let stageWaterTenths = max(0, lastStitchedWaterTenths - stageStartWaterTenths)
        let shotElapsedMs = max(0, nowMs - shotStartedAtMs)

        // 1. Primary exit condition
        switch stage.exitType {
        case .weight:
            let targetHg = isLast ? effectiveFinalTargetWeightHundredthsGram : stage.exitValue
            let minShotMs = isLast ? Self.finalWeightMinShotMs : Self.intermediateWeightMinShotMs
            if let weight = lastAcceptedWeightHundredthsGram,
               let weightAt = lastAcceptedWeightAtMs,
               (nowMs - weightAt) <= Self.scaleStaleAbortMs,
               shotElapsedMs >= minShotMs {
                let effective: Int
                if isLast {
                    effective = weight + effectiveFinalCompensationHundredthsGram
                } else {
                    let lead = min(
                        max(Int((smoothedFlowGramsPerSecond * Self.hotSwitchLeadSeconds * 100.0).rounded()), 0),
                        Self.maxLeadHundredthsGram
                    )
                    effective = weight + lead
                }
                if effective >= targetHg {
                    if lastWeightHitSampleAtMs != weightAt {
                        lastWeightHitSampleAtMs = weightAt
                        consecutiveWeightHits += 1
                    }
                    if consecutiveWeightHits >= Self.requiredConsecutiveWeightHits {
                        return advanceOrStop(trigger: .weight, nowMs: nowMs)
                    }
                } else {
                    consecutiveWeightHits = 0
                    lastWeightHitSampleAtMs = nil
                }
            } else {
                consecutiveWeightHits = 0
                lastWeightHitSampleAtMs = nil
            }

        case .time:
            if stageElapsedMs >= Int64(stage.exitValue) * 1_000 {
                return advanceOrStop(trigger: .time, nowMs: nowMs)
            }

        case .water:
            if stageWaterTenths >= stage.exitValue {
                return advanceOrStop(trigger: .water, nowMs: nowMs)
            }
        }

        // 2. Fallback safety guardrails (evaluated after primary condition)
        let timeoutMs = Int64(profile.effectiveSafetyTimeoutSeconds(at: currentStageIndex)) * 1_000
        if stageElapsedMs >= timeoutMs {
            return advanceOrStop(trigger: .safetyTimeout, nowMs: nowMs)
        }
        if !stage.action.isBloom {
            let safetyWaterTenths = profile.effectiveSafetyWaterMl(at: currentStageIndex) * 10
            if stageWaterTenths >= safetyWaterTenths {
                return advanceOrStop(trigger: .safetyWater, nowMs: nowMs)
            }
        }

        return .none
    }

    /// Completes an in-flight hot-switch dispatch result.
    /// - `.succeeded`: advances stage, snapshots independent sec/water pending offsets, appends transition.
    /// - `.unknown`: halts immediately (`outcomeUnknown = true`, `stoppedEarly = true`, `active = false`); zero retry.
    /// - `.failed`/`.cancelled`/`.rejectedBeforeDispatch`: sets `hotSwitchFailedOrHalted = true`; zero retry loop.
    public func onHotSwitchResult(_ result: GattOperationResult, nowMs: Int64) {
        guard hotSwitchInFlight else { return }
        hotSwitchInFlight = false
        let nextIndex = pendingNextStageIndex
        let trigger = pendingTransitionTrigger
        pendingNextStageIndex = nil
        pendingTransitionTrigger = nil

        switch result {
        case .succeeded:
            guard let nextIndex, profile.stages.indices.contains(nextIndex) else { return }
            hotSwitchCount += 1
            pendingSecOffset = lastStitchedSec
            awaitingSecReset = true
            pendingWaterOffset = lastStitchedWaterTenths
            awaitingWaterReset = true
            stageStartedAtMs = nowMs
            stageStartWaterTenths = lastStitchedWaterTenths
            currentStageIndex = nextIndex
            consecutiveWeightHits = 0
            lastWeightHitSampleAtMs = nil
            let stage = profile.stages[nextIndex]
            transitions.append(StageTransition(
                stageIndex: nextIndex,
                stageNumber: nextIndex + 1,
                stageName: stage.name,
                action: stage.action,
                targetTenths: stage.targetTenths,
                elapsedMs: max(0, nowMs - shotStartedAtMs),
                trigger: trigger
            ))

        case .unknown:
            outcomeUnknown = true
            stoppedEarly = true
            active = false

        case .failed, .cancelled, .rejectedBeforeDispatch:
            hotSwitchFailedOrHalted = true
            stoppedEarly = true
        }
    }

    /// Marks the active run as manually stopped by the user.
    public func markStoppedManually() {
        guard active else { return }
        hotSwitchInFlight = false
        stoppedEarly = true
        active = false
        if terminalTrigger == nil {
            terminalTrigger = .manual
        }
    }

    /// Marks the run ended when the underlying machine returns to idle or preflight aborts.
    public func markEnded(stoppedEarly: Bool) {
        hotSwitchInFlight = false
        if stoppedEarly && !completedNormally {
            self.stoppedEarly = true
        }
        active = false
    }

    /// Produces persisted stage markers aligned to recorded sample timestamps (`stage-markers-<id>.tsv`).
    /// Returns empty when `points` is empty or no stage transition occurred (`transitions.count <= 1`).
    public func buildPersistedStageMarkers(points: [Int64]) -> [HotSwitchStageMarker] {
        guard let firstMs = points.first,
              let lastMs = points.last,
              transitions.count > 1 else {
            return []
        }
        let lower = min(firstMs, lastMs)
        let upper = max(firstMs, lastMs)
        return transitions.enumerated().map { idx, transition in
            let pinnedMs: Int64
            if idx == 0 {
                pinnedMs = firstMs
            } else {
                pinnedMs = min(max(firstMs + transition.elapsedMs, lower), upper)
            }
            return HotSwitchStageMarker(
                stageNumber: transition.stageNumber,
                elapsedMs: pinnedMs,
                summary: Self.formatStageSummary(
                    action: transition.action,
                    targetTenths: transition.targetTenths
                )
            )
        }
    }

    public static func formatStageSummary(
        action: AdvancedCurveProfile.StageAction,
        targetTenths: Int
    ) -> String {
        switch action {
        case .bloom:
            return "Bloom"
        case .flow:
            return String(format: "%.1f mL/s", locale: Locale(identifier: "en_US_POSIX"), Double(targetTenths) / 10.0)
        case .pressureConstant, .pressureFollow:
            return String(format: "%.1f bar", locale: Locale(identifier: "en_US_POSIX"), Double(targetTenths) / 10.0)
        }
    }

    public func liveStatus(nowMs: Int64) -> LiveStatus {
        let stage = profile.stages[min(max(currentStageIndex, 0), profile.stages.count - 1)]
        let stageElapsed = runningStarted ? max(0, nowMs - stageStartedAtMs) : 0
        let stageWater = max(0, lastStitchedWaterTenths - stageStartWaterTenths)
        return LiveStatus(
            curveId: curveId,
            curveName: curveName,
            active: active,
            runningStarted: runningStarted,
            currentStageIndex: currentStageIndex,
            currentStageNumber: currentStageIndex + 1,
            totalStages: profile.stages.count,
            currentStageName: stage.name,
            currentStageAction: stage.action,
            currentStageTargetTenths: stage.targetTenths,
            currentStageExitType: stage.exitType,
            currentStageExitValue: (currentStageIndex == profile.stages.count - 1 && stage.exitType == .weight)
                ? effectiveFinalTargetWeightHundredthsGram
                : stage.exitValue,
            effectiveFinalTargetWeightHundredthsGram: effectiveFinalTargetWeightHundredthsGram,
            hotSwitchCount: hotSwitchCount,
            hotSwitchInFlight: hotSwitchInFlight,
            completedNormally: completedNormally,
            stoppedEarly: stoppedEarly,
            abortedByScaleDisconnect: abortedByScaleDisconnect,
            outcomeUnknown: outcomeUnknown,
            hotSwitchFailedOrHalted: hotSwitchFailedOrHalted,
            smoothedFlowGramsPerSecond: smoothedFlowGramsPerSecond,
            lastAcceptedWeightHundredthsGram: lastAcceptedWeightHundredthsGram,
            stitchedElapsedSeconds: lastStitchedSec,
            stitchedWaterTenthsMl: lastStitchedWaterTenths,
            stageElapsedMs: stageElapsed,
            stageWaterTenthsMl: stageWater,
            transitions: transitions,
            terminalTrigger: terminalTrigger
        )
    }

    // MARK: - Private helpers

    private func advanceOrStop(trigger: TriggerReason, nowMs: Int64) -> Action {
        let isLast = (currentStageIndex >= profile.stages.count - 1)
        if isLast {
            completedNormally = true
            active = false
            terminalTrigger = trigger
            let reason: StopReason = (trigger == .weight) ? .targetWeight : .stageComplete
            return .stop(reason: reason, trigger: trigger)
        }
        let nextIndex = currentStageIndex + 1
        let usedWaterMl = lastStitchedWaterTenths / 10
        let remainingMl = min(
            max(profile.totalSafetyWaterBudgetMl - usedWaterMl, Self.minRemainingSafetyWaterMl),
            HotSwitchFrameBuilder.maxSafetyWaterMl
        )
        guard let nextParams = try? profile.buildStageParameters(
            stageIndex: nextIndex,
            temperatureC: temperatureC,
            remainingSafetyWaterMl: remainingMl
        ) else {
            hotSwitchFailedOrHalted = true
            stoppedEarly = true
            active = false
            terminalTrigger = trigger
            return .stop(reason: .stageComplete, trigger: trigger)
        }
        hotSwitchInFlight = true
        pendingNextStageIndex = nextIndex
        pendingTransitionTrigger = trigger
        return .hotSwitch(nextStageIndex: nextIndex, parameters: nextParams, trigger: trigger)
    }
}
