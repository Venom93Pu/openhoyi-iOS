import Foundation
import HoyiData

/// Lifecycle phase of the brew boiler preheat, 20-second thermal stabilization,
/// and optional grouphead thermal soak timer.
public enum PreheatPhase: Equatable, Sendable {
    case unavailable
    case cooling(currentC: Double, targetC: Int)
    case estimating(currentC: Double, targetC: Int)
    case heating(etaSeconds: Int, rateCPerMin: Double, currentC: Double, targetC: Int)
    case stabilizing(remainingSeconds: Int, currentC: Double, targetC: Int)
    case soaking(remainingSeconds: Int, totalSeconds: Int, currentC: Double, targetC: Int)
    case ready(currentC: Double, targetC: Int, completedSoak: Bool)
}

/// Output snapshot produced on each `0x40` corrected brew boiler telemetry update.
public struct PreheatEtaSnapshot: Equatable, Sendable {
    public let phase: PreheatPhase
    public let shouldFireReadyAlert: Bool
    public let alertCycleId: UInt64
    public let updatedSlopeProfile: PreheatSlopeProfile?

    public static let unavailable = PreheatEtaSnapshot(
        phase: .unavailable,
        shouldFireReadyAlert: false,
        alertCycleId: 0,
        updatedSlopeProfile: nil
    )

    public init(
        phase: PreheatPhase,
        shouldFireReadyAlert: Bool,
        alertCycleId: UInt64,
        updatedSlopeProfile: PreheatSlopeProfile? = nil
    ) {
        self.phase = phase
        self.shouldFireReadyAlert = shouldFireReadyAlert
        self.alertCycleId = alertCycleId
        self.updatedSlopeProfile = updatedSlopeProfile
    }

    /// Compact single-line status string designed to fit inside the fixed-height (`90pt` / `82pt`)
    /// `PreheatShellStatusCard` navigation rail without adding a second row or altering its `0pt` geometry.
    public func railInlineStatusText(language: AppLanguage) -> String? {
        switch phase {
        case .heating(let etaSeconds, _, let currentC, _):
            let deg = Int(currentC.rounded())
            if etaSeconds < 60 {
                return "\(deg)°·<1m"
            }
            let mins = max(1, Int((Double(etaSeconds) / 60.0).rounded()))
            return "\(deg)°·~\(mins)m"
        case .estimating(let currentC, _):
            let deg = Int(currentC.rounded())
            return language == .chinese ? "\(deg)°·预热" : "\(deg)°·Heat"
        case .stabilizing(let remainingSeconds, _, _):
            let sec = max(0, remainingSeconds)
            return language == .chinese ? "稳温 \(sec)s" : "Hold \(sec)s"
        case .soaking(let remainingSeconds, _, _, _):
            let mins = max(1, (remainingSeconds + 59) / 60)
            return language == .chinese ? "热透 \(mins)m" : "Soak \(mins)m"
        case .cooling, .ready, .unavailable:
            return nil
        }
    }

    /// Natural primary capsule copy for `BoilerStabilityBadgeView` and Bar Standby header.
    public func primaryStatusText(language: AppLanguage) -> String? {
        switch phase {
        case .unavailable:
            return nil
        case .cooling(let currentC, let targetC):
            let tempStr = Self.formatTenthsC(currentC)
            return HoyiV011Strings.format("preheat_phase_cooling", language: language, tempStr, targetC)
        case .estimating:
            return HoyiV011Strings.string("preheat_phase_estimating", language: language)
        case .heating(let etaSeconds, _, _, _):
            let mmss = Self.formatMinuteSecond(etaSeconds)
            return HoyiV011Strings.format("preheat_phase_heating", language: language, mmss)
        case .stabilizing(let remainingSeconds, _, _):
            return HoyiV011Strings.format("preheat_phase_stabilizing", language: language, max(0, remainingSeconds))
        case .soaking(let remainingSeconds, _, _, _):
            let mmss = Self.formatMinuteSecond(remainingSeconds)
            return HoyiV011Strings.format("preheat_phase_soaking", language: language, mmss)
        case .ready(let currentC, _, _):
            let tempStr = Self.formatTenthsC(currentC)
            return HoyiV011Strings.format("preheat_phase_ready", language: language, tempStr)
        }
    }

    /// Natural secondary detail copy shown on wide layouts; never misrepresents boiler stability as measured grouphead temperature.
    public func secondaryStatusText(language: AppLanguage) -> String? {
        switch phase {
        case .unavailable, .cooling, .estimating:
            return nil
        case .heating(_, let rateCPerMin, _, _):
            let rateStr = Self.formatTenthsC(rateCPerMin)
            return HoyiV011Strings.format("preheat_secondary_rate", language: language, rateStr)
        case .stabilizing:
            return HoyiV011Strings.string("preheat_secondary_stabilizing", language: language)
        case .soaking:
            return HoyiV011Strings.string("preheat_secondary_soaking", language: language)
        case .ready(_, _, let completedSoak):
            return completedSoak
                ? HoyiV011Strings.string("preheat_secondary_ready_soaked", language: language)
                : HoyiV011Strings.string("preheat_secondary_ready_boiler_only", language: language)
        }
    }

    public static func formatMinuteSecond(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%02d:%02d", locale: Locale(identifier: "en_US_POSIX"), mins, secs)
    }

    private static func formatTenthsC(_ value: Double) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

/// Pure-Swift self-learning boiler preheat ETA estimator, optional grouphead soak timer,
/// and single-shot cold-cycle ready alert gate.
///
/// Strictly read-only: consumes only `0x40` corrected brew boiler temperature samples when
/// `heatingEnabled && coffeeReady && !isAsleep && !isShotActive`.
public struct PreheatEtaEstimator: Equatable, Sendable {
    public static let lowZoneUpperBoundC: Double = 55.0
    public static let midZoneUpperBoundC: Double = 80.0
    public static let emaAlpha: Double = 0.25
    public static let minHeatingDurationMs: Int64 = 15_000
    public static let minHeatingRiseHundredthsC: Int = 80 // +0.80°C
    public static let emaSegmentMinDurationMs: Int64 = 20_000
    public static let liveWindowMs: Int64 = 20_000
    public static let minLiveSlopeSpanMs: Int64 = 5_000
    public static let liveBlendWeight: Double = 0.6
    public static let zoneBlendWeight: Double = 0.4
    public static let dampingMaxUpwardJumpSeconds: Int = 15
    public static let dampingWindowMs: Int64 = 5_000
    public static let coolingThresholdHundredthsC: Int = 50 // 0.50°C
    public static let coldArmThresholdHundredthsC: Int = 500 // 5.0°C
    public static let soakOutOfBandGraceMs: Int64 = 10_000
    public static let maxTelemetryGapMs: Int64 = 10_000

    private enum ThermalZone: Equatable, Sendable {
        case low
        case mid
        case high
    }

    private struct TempSample: Equatable, Sendable {
        let timestampMs: Int64
        let tempHundredthsC: Int
    }

    private struct SoakState: Equatable, Sendable {
        var totalSeconds: Int
        var elapsedMs: Int64
        var lastTickMs: Int64
        var outOfBandSinceMs: Int64?
        var isPaused: Bool
    }

    public private(set) var slopeProfile: PreheatSlopeProfile
    public private(set) var alertCycleId: UInt64 = 0

    private var lastTargetTempC: Int?
    private var lastSampleMs: Int64?

    private var heatingRunStartMs: Int64?
    private var heatingRunStartTempHundredthsC: Int?
    private var liveSamples: [TempSample] = []

    private var emaSegmentZone: ThermalZone?
    private var emaSegmentStartMs: Int64?
    private var emaSegmentStartTempHundredthsC: Int?
    private var emaSegmentLastTempHundredthsC: Int?

    private var dampedEtaSecondsFloat: Double?
    private var lastDampedAtMs: Int64?

    private var coldArmed: Bool = false
    private var alertFiredForCycle: Bool = false

    private var soakState: SoakState?
    private var soakCompletedForCycle: Bool = false
    private var soakSkippedForCycle: Bool = false

    public init(slopeProfile: PreheatSlopeProfile = .defaultPrior) {
        self.slopeProfile = slopeProfile.sanitized()
    }

    public mutating func reset() {
        lastTargetTempC = nil
        lastSampleMs = nil
        clearHeatingTracking()
        coldArmed = false
        alertFiredForCycle = false
        soakState = nil
        soakCompletedForCycle = false
        soakSkippedForCycle = false
    }

    /// Manually skips any active or pending soak timer for the current thermal cycle.
    public mutating func skipSoak(nowMs: Int64) {
        soakState = nil
        soakSkippedForCycle = true
        soakCompletedForCycle = false
        // User explicitly tapped skip while standing by the machine; suppress redundant chime.
        coldArmed = false
        alertFiredForCycle = true
        lastSampleMs = max(lastSampleMs ?? nowMs, nowMs)
    }

    public mutating func update(
        boilerTempHundredthsC: Int?,
        targetTempC: Int?,
        heatingEnabled: Bool,
        coffeeReady: Bool,
        isAsleep: Bool,
        isShotActive: Bool,
        stability: BoilerStabilityAssessment,
        soakMinutes: Int,
        nowMs: Int64
    ) -> PreheatEtaSnapshot {
        let sanitizedSoakMinutes = BaristaPresenceSettings.sanitizePreheatSoakMinutes(soakMinutes)

        guard heatingEnabled,
              coffeeReady,
              !isAsleep,
              !isShotActive,
              let currentHundredths = boilerTempHundredthsC,
              let targetTempC else {
            clearHeatingTracking()
            if isShotActive || !heatingEnabled || isAsleep {
                soakState = nil
                if isShotActive {
                    soakSkippedForCycle = true
                }
            }
            if !heatingEnabled || isAsleep {
                coldArmed = false
                soakCompletedForCycle = false
                soakSkippedForCycle = false
            }
            return PreheatEtaSnapshot(
                phase: .unavailable,
                shouldFireReadyAlert: false,
                alertCycleId: alertCycleId,
                updatedSlopeProfile: nil
            )
        }

        // Break continuous heating & EMA tracking on non-monotonic jump or telemetry gap.
        if let prevMs = lastSampleMs {
            if nowMs < prevMs || (nowMs - prevMs) > Self.maxTelemetryGapMs {
                clearHeatingTracking()
            }
        }
        lastSampleMs = nowMs

        // Target temperature change interrupts monotonic slope segments & resets soak for new target.
        if let prevTarget = lastTargetTempC, prevTarget != targetTempC {
            clearHeatingTracking()
            soakState = nil
            soakCompletedForCycle = false
            soakSkippedForCycle = false
        }
        lastTargetTempC = targetTempC

        let targetHundredths = targetTempC * 100
        let currentC = Double(currentHundredths) / 100.0
        let deltaHundredths = currentHundredths - targetHundredths
        let deficitHundredths = targetHundredths - currentHundredths

        // Arm cold cycle strictly when boiler is >= 5.0°C below target, clearing any active soak.
        if deficitHundredths >= Self.coldArmThresholdHundredthsC {
            soakState = nil
            if !coldArmed {
                coldArmed = true
                alertFiredForCycle = false
                soakCompletedForCycle = false
                soakSkippedForCycle = false
            }
        }

        // 1. Active grouphead thermal soak timer progression.
        if var activeSoak = soakState {
            if sanitizedSoakMinutes <= 0 || soakSkippedForCycle {
                soakState = nil
            } else {
                let desiredTotalSec = sanitizedSoakMinutes * 60
                if activeSoak.totalSeconds != desiredTotalSec {
                    activeSoak.totalSeconds = desiredTotalSec
                }

                let inBand = abs(deltaHundredths) <= BoilerStabilityTracker.defaultToleranceHundredthsC
                let prevTickMs = activeSoak.lastTickMs
                let dtMs = max(0, nowMs - prevTickMs)

                if inBand {
                    if activeSoak.isPaused {
                        // Resume cleanly from this sample onward; paused interval contributes 0 ms.
                        activeSoak.isPaused = false
                        activeSoak.outOfBandSinceMs = nil
                    } else {
                        activeSoak.outOfBandSinceMs = nil
                        activeSoak.elapsedMs += dtMs
                    }
                } else {
                    if dtMs > Self.soakOutOfBandGraceMs {
                        // Telemetry gap arriving out-of-band: immediately pause without crediting the gap.
                        if activeSoak.outOfBandSinceMs == nil {
                            activeSoak.outOfBandSinceMs = prevTickMs
                        }
                        activeSoak.isPaused = true
                    } else {
                        if activeSoak.outOfBandSinceMs == nil {
                            activeSoak.outOfBandSinceMs = nowMs
                        }
                        let oobStart = activeSoak.outOfBandSinceMs ?? nowMs
                        let oobDuration = max(0, nowMs - oobStart)
                        if oobDuration > Self.soakOutOfBandGraceMs {
                            if !activeSoak.isPaused {
                                let pauseAtMs = oobStart + Self.soakOutOfBandGraceMs
                                if pauseAtMs > prevTickMs {
                                    activeSoak.elapsedMs += (pauseAtMs - prevTickMs)
                                }
                                activeSoak.isPaused = true
                            }
                        } else if !activeSoak.isPaused {
                            activeSoak.elapsedMs += dtMs
                        }
                    }
                }

                activeSoak.lastTickMs = max(prevTickMs, nowMs)
                let totalMs = Int64(activeSoak.totalSeconds) * 1_000
                if inBand && activeSoak.elapsedMs >= totalMs {
                    soakState = nil
                    soakCompletedForCycle = true
                    return makeReadySnapshot(currentC: currentC, targetC: targetTempC, completedSoak: true)
                } else {
                    if !inBand {
                        activeSoak.elapsedMs = min(activeSoak.elapsedMs, totalMs)
                    }
                    soakState = activeSoak
                    let remMs = max(0, totalMs - activeSoak.elapsedMs)
                    let rawRemSec = Int((remMs + 999) / 1_000)
                    let remSec = inBand ? rawRemSec : max(1, rawRemSec)
                    return PreheatEtaSnapshot(
                        phase: .soaking(
                            remainingSeconds: remSec,
                            totalSeconds: activeSoak.totalSeconds,
                            currentC: currentC,
                            targetC: targetTempC
                        ),
                        shouldFireReadyAlert: false,
                        alertCycleId: alertCycleId,
                        updatedSlopeProfile: nil
                    )
                }
            }
        }

        // 2. Boiler reached 20s thermal stability -> start optional soak or transition directly to ready.
        if stability.isBoilerStable {
            clearHeatingTracking()
            if sanitizedSoakMinutes > 0 && !soakCompletedForCycle && !soakSkippedForCycle {
                let totalSec = sanitizedSoakMinutes * 60
                soakState = SoakState(
                    totalSeconds: totalSec,
                    elapsedMs: 0,
                    lastTickMs: nowMs,
                    outOfBandSinceMs: nil,
                    isPaused: false
                )
                return PreheatEtaSnapshot(
                    phase: .soaking(
                        remainingSeconds: totalSec,
                        totalSeconds: totalSec,
                        currentC: currentC,
                        targetC: targetTempC
                    ),
                    shouldFireReadyAlert: false,
                    alertCycleId: alertCycleId,
                    updatedSlopeProfile: nil
                )
            }
            return makeReadySnapshot(
                currentC: currentC,
                targetC: targetTempC,
                completedSoak: soakCompletedForCycle
            )
        }

        // 3. Boiler inside ±0.50°C band counting down 20s stabilization window.
        if case .stabilizing(let stableDurationMs, let requiredDurationMs) = stability.status {
            clearHeatingTracking()
            let remSec = stability.remainingStableSeconds
                ?? Int((max(0, requiredDurationMs - stableDurationMs) + 999) / 1_000)
            return PreheatEtaSnapshot(
                phase: .stabilizing(
                    remainingSeconds: max(0, remSec),
                    currentC: currentC,
                    targetC: targetTempC
                ),
                shouldFireReadyAlert: false,
                alertCycleId: alertCycleId,
                updatedSlopeProfile: nil
            )
        }

        // 4. Cooling branch when target < current - 0.50°C.
        if deltaHundredths > Self.coolingThresholdHundredthsC {
            clearHeatingTracking()
            return PreheatEtaSnapshot(
                phase: .cooling(currentC: currentC, targetC: targetTempC),
                shouldFireReadyAlert: false,
                alertCycleId: alertCycleId,
                updatedSlopeProfile: nil
            )
        }

        // 5. Within ±0.50°C band even if stability tracker has not yet populated a sample.
        if abs(deltaHundredths) <= Self.coolingThresholdHundredthsC {
            clearHeatingTracking()
            return PreheatEtaSnapshot(
                phase: .stabilizing(
                    remainingSeconds: Int(BoilerStabilityTracker.defaultWindowMs / 1_000),
                    currentC: currentC,
                    targetC: targetTempC
                ),
                shouldFireReadyAlert: false,
                alertCycleId: alertCycleId,
                updatedSlopeProfile: nil
            )
        }

        // 6. Active heating below target: update startup gate, live 20s window, and 3-zone EMA slopes.
        if let startTemp = heatingRunStartTempHundredthsC {
            if currentHundredths < startTemp - 30 {
                heatingRunStartMs = nowMs
                heatingRunStartTempHundredthsC = currentHundredths
            }
        } else {
            heatingRunStartMs = nowMs
            heatingRunStartTempHundredthsC = currentHundredths
        }

        recordLiveSample(timestampMs: nowMs, tempHundredthsC: currentHundredths)
        let updatedProfile = updateZoneEmaSlope(
            currentHundredthsC: currentHundredths,
            currentC: currentC,
            nowMs: nowMs
        )

        let runElapsedMs = nowMs - (heatingRunStartMs ?? nowMs)
        let runRiseHundredths = currentHundredths - (heatingRunStartTempHundredthsC ?? currentHundredths)
        guard runElapsedMs >= Self.minHeatingDurationMs,
              runRiseHundredths >= Self.minHeatingRiseHundredthsC else {
            return PreheatEtaSnapshot(
                phase: .estimating(currentC: currentC, targetC: targetTempC),
                shouldFireReadyAlert: false,
                alertCycleId: alertCycleId,
                updatedSlopeProfile: updatedProfile
            )
        }

        // Piecewise integration across the 3 thermal zones blended 0.6 live + 0.4 zone rate.
        let remainingC = max(0.01, Double(targetTempC) - currentC)
        let zoneIntegratedRate = effectiveZoneRateCPerMin(from: currentC, to: Double(targetTempC))
        let blendedRate: Double
        if let liveRate = computeLiveRateCPerMin() {
            blendedRate = PreheatSlopeProfile.clampRate(
                Self.liveBlendWeight * liveRate + Self.zoneBlendWeight * zoneIntegratedRate,
                fallback: zoneIntegratedRate
            )
        } else {
            blendedRate = zoneIntegratedRate
        }

        let rawEtaSeconds = max(1.0, (remainingC / blendedRate) * 60.0)
        let dampedEtaSeconds = applyUpwardJumpDamping(rawEtaSeconds: rawEtaSeconds, nowMs: nowMs)

        return PreheatEtaSnapshot(
            phase: .heating(
                etaSeconds: dampedEtaSeconds,
                rateCPerMin: blendedRate,
                currentC: currentC,
                targetC: targetTempC
            ),
            shouldFireReadyAlert: false,
            alertCycleId: alertCycleId,
            updatedSlopeProfile: updatedProfile
        )
    }

    // MARK: - Private Helpers

    private mutating func makeReadySnapshot(
        currentC: Double,
        targetC: Int,
        completedSoak: Bool
    ) -> PreheatEtaSnapshot {
        var shouldFire = false
        if coldArmed && !alertFiredForCycle {
            alertCycleId &+= 1
            shouldFire = true
            alertFiredForCycle = true
            coldArmed = false
        }
        return PreheatEtaSnapshot(
            phase: .ready(currentC: currentC, targetC: targetC, completedSoak: completedSoak),
            shouldFireReadyAlert: shouldFire,
            alertCycleId: alertCycleId,
            updatedSlopeProfile: nil
        )
    }

    private mutating func clearHeatingTracking() {
        heatingRunStartMs = nil
        heatingRunStartTempHundredthsC = nil
        liveSamples.removeAll(keepingCapacity: true)
        emaSegmentZone = nil
        emaSegmentStartMs = nil
        emaSegmentStartTempHundredthsC = nil
        emaSegmentLastTempHundredthsC = nil
        dampedEtaSecondsFloat = nil
        lastDampedAtMs = nil
    }

    private mutating func recordLiveSample(timestampMs: Int64, tempHundredthsC: Int) {
        if let last = liveSamples.last, last.timestampMs == timestampMs {
            liveSamples[liveSamples.count - 1] = TempSample(timestampMs: timestampMs, tempHundredthsC: tempHundredthsC)
        } else {
            liveSamples.append(TempSample(timestampMs: timestampMs, tempHundredthsC: tempHundredthsC))
        }
        let cutoff = timestampMs - Self.liveWindowMs
        if let firstKept = liveSamples.firstIndex(where: { $0.timestampMs >= cutoff }), firstKept > 0 {
            let dropCount = max(0, firstKept - 1)
            if dropCount > 0 {
                liveSamples.removeFirst(dropCount)
            }
        }
    }

    private func computeLiveRateCPerMin() -> Double? {
        guard let oldest = liveSamples.first, let newest = liveSamples.last else { return nil }
        let dtMs = newest.timestampMs - oldest.timestampMs
        guard dtMs >= Self.minLiveSlopeSpanMs else { return nil }
        let dTempHundredths = newest.tempHundredthsC - oldest.tempHundredthsC
        guard dTempHundredths > 0 else { return nil }
        let rate = (Double(dTempHundredths) / 100.0) / (Double(dtMs) / 60_000.0)
        return PreheatSlopeProfile.clampRate(rate, fallback: PreheatSlopeProfile.defaultMidZoneRateCPerMin)
    }

    private func zoneFor(tempC: Double) -> ThermalZone {
        if tempC < Self.lowZoneUpperBoundC {
            return .low
        }
        if tempC < Self.midZoneUpperBoundC {
            return .mid
        }
        return .high
    }

    private mutating func updateZoneEmaSlope(
        currentHundredthsC: Int,
        currentC: Double,
        nowMs: Int64
    ) -> PreheatSlopeProfile? {
        let zone = zoneFor(tempC: currentC)

        guard let segZone = emaSegmentZone,
              let segStartMs = emaSegmentStartMs,
              let segStartTemp = emaSegmentStartTempHundredthsC,
              let segLastTemp = emaSegmentLastTempHundredthsC else {
            startEmaSegment(zone: zone, nowMs: nowMs, tempHundredthsC: currentHundredthsC)
            return nil
        }

        // Non-monotonic temperature drop (> 0.10°C) interrupts the learning segment.
        if currentHundredthsC < segLastTemp - 10 {
            startEmaSegment(zone: zone, nowMs: nowMs, tempHundredthsC: currentHundredthsC)
            return nil
        }

        let elapsedMs = nowMs - segStartMs
        let riseHundredths = currentHundredthsC - segStartTemp

        if segZone != zone {
            var updated: PreheatSlopeProfile?
            if elapsedMs >= Self.emaSegmentMinDurationMs && riseHundredths > 0 {
                applyEmaUpdate(zone: segZone, riseHundredths: riseHundredths, elapsedMs: elapsedMs)
                updated = slopeProfile
            }
            startEmaSegment(zone: zone, nowMs: nowMs, tempHundredthsC: currentHundredthsC)
            return updated
        }

        emaSegmentLastTempHundredthsC = currentHundredthsC
        if elapsedMs >= Self.emaSegmentMinDurationMs && riseHundredths > 0 {
            applyEmaUpdate(zone: segZone, riseHundredths: riseHundredths, elapsedMs: elapsedMs)
            startEmaSegment(zone: zone, nowMs: nowMs, tempHundredthsC: currentHundredthsC)
            return slopeProfile
        }
        return nil
    }

    private mutating func startEmaSegment(zone: ThermalZone, nowMs: Int64, tempHundredthsC: Int) {
        emaSegmentZone = zone
        emaSegmentStartMs = nowMs
        emaSegmentStartTempHundredthsC = tempHundredthsC
        emaSegmentLastTempHundredthsC = tempHundredthsC
    }

    private mutating func applyEmaUpdate(zone: ThermalZone, riseHundredths: Int, elapsedMs: Int64) {
        guard elapsedMs > 0, riseHundredths > 0 else { return }
        let rawRate = (Double(riseHundredths) / 100.0) / (Double(elapsedMs) / 60_000.0)
        let observed = PreheatSlopeProfile.clampRate(rawRate, fallback: PreheatSlopeProfile.defaultMidZoneRateCPerMin)
        let alpha = Self.emaAlpha

        switch zone {
        case .low:
            let next = (1.0 - alpha) * slopeProfile.lowZoneRateCPerMin + alpha * observed
            slopeProfile.lowZoneRateCPerMin = PreheatSlopeProfile.clampRate(next, fallback: PreheatSlopeProfile.defaultLowZoneRateCPerMin)
            slopeProfile.lowSamples += 1
        case .mid:
            let next = (1.0 - alpha) * slopeProfile.midZoneRateCPerMin + alpha * observed
            slopeProfile.midZoneRateCPerMin = PreheatSlopeProfile.clampRate(next, fallback: PreheatSlopeProfile.defaultMidZoneRateCPerMin)
            slopeProfile.midSamples += 1
        case .high:
            let next = (1.0 - alpha) * slopeProfile.highZoneRateCPerMin + alpha * observed
            slopeProfile.highZoneRateCPerMin = PreheatSlopeProfile.clampRate(next, fallback: PreheatSlopeProfile.defaultHighZoneRateCPerMin)
            slopeProfile.highSamples += 1
        }
    }

    private func effectiveZoneRateCPerMin(from currentC: Double, to targetC: Double) -> Double {
        let totalDelta = max(0.01, targetC - currentC)
        let dLow = max(0.0, min(targetC, Self.lowZoneUpperBoundC) - min(currentC, Self.lowZoneUpperBoundC))
        let dMid = max(0.0, min(targetC, Self.midZoneUpperBoundC) - max(currentC, Self.lowZoneUpperBoundC))
        let dHigh = max(0.0, targetC - max(currentC, Self.midZoneUpperBoundC))

        let timeMinutes = (dLow / slopeProfile.lowZoneRateCPerMin)
            + (dMid / slopeProfile.midZoneRateCPerMin)
            + (dHigh / slopeProfile.highZoneRateCPerMin)
        guard timeMinutes > 0 else {
            return slopeProfile.highZoneRateCPerMin
        }
        return PreheatSlopeProfile.clampRate(totalDelta / timeMinutes, fallback: slopeProfile.midZoneRateCPerMin)
    }

    private mutating func applyUpwardJumpDamping(rawEtaSeconds: Double, nowMs: Int64) -> Int {
        guard let prevEta = dampedEtaSecondsFloat, let prevMs = lastDampedAtMs else {
            dampedEtaSecondsFloat = rawEtaSeconds
            lastDampedAtMs = nowMs
            return max(1, Int(rawEtaSeconds.rounded()))
        }

        let nextEta: Double
        if rawEtaSeconds > prevEta {
            let dtSec = Double(max(0, nowMs - prevMs)) / 1_000.0
            let maxRateSecPerSec = Double(Self.dampingMaxUpwardJumpSeconds) / (Double(Self.dampingWindowMs) / 1_000.0)
            nextEta = min(rawEtaSeconds, prevEta + maxRateSecPerSec * dtSec)
        } else {
            nextEta = rawEtaSeconds
        }

        dampedEtaSecondsFloat = nextEta
        lastDampedAtMs = nowMs
        return max(1, Int(nextEta.rounded()))
    }
}
