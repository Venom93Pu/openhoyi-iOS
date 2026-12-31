import Foundation
import HoyiProtocol
import HoyiSession

// MARK: - 20s Sliding-Window Brew Boiler Thermal Stability Tracker

/// Single `0x40` idle-telemetry brew boiler temperature sample (`0.01°C` precision).
public struct BoilerStabilitySample: Equatable, Sendable {
    public let timestampMs: Int64
    public let temperatureHundredthsC: Int

    public init(timestampMs: Int64, temperatureHundredthsC: Int) {
        self.timestampMs = timestampMs
        self.temperatureHundredthsC = temperatureHundredthsC
    }
}

/// Evaluation state of the brew boiler's 20-second sliding stability window.
/// UI MUST label `.boilerStable` strictly as "锅炉温稳" / "Boiler Temp Stable",
/// NEVER misrepresenting it as full grouphead thermal saturation.
public enum BoilerStabilityStatus: Equatable, Sendable {
    case unavailable
    case outOfBand(deltaHundredthsC: Int)
    case stabilizing(stableDurationMs: Int64, requiredDurationMs: Int64)
    case boilerStable(stableDurationMs: Int64)
}

public struct BoilerStabilityAssessment: Equatable, Sendable {
    public let status: BoilerStabilityStatus
    public let currentTemperatureHundredthsC: Int?
    public let targetTemperatureHundredthsC: Int?
    public let deltaHundredthsC: Int?
    public let sampleCountInWindow: Int

    public var isBoilerStable: Bool {
        if case .boilerStable = status { return true }
        return false
    }

    public var remainingStableSeconds: Int? {
        if case .stabilizing(let elapsed, let required) = status {
            let remMs = max(0, required - elapsed)
            return Int((remMs + 999) / 1_000)
        }
        return nil
    }

    public static let unavailable = BoilerStabilityAssessment(
        status: .unavailable,
        currentTemperatureHundredthsC: nil,
        targetTemperatureHundredthsC: nil,
        deltaHundredthsC: nil,
        sampleCountInWindow: 0
    )

    public init(
        status: BoilerStabilityStatus,
        currentTemperatureHundredthsC: Int?,
        targetTemperatureHundredthsC: Int?,
        deltaHundredthsC: Int?,
        sampleCountInWindow: Int
    ) {
        self.status = status
        self.currentTemperatureHundredthsC = currentTemperatureHundredthsC
        self.targetTemperatureHundredthsC = targetTemperatureHundredthsC
        self.deltaHundredthsC = deltaHundredthsC
        self.sampleCountInWindow = sampleCountInWindow
    }
}

/// Pure sliding-window evaluator determining whether `0x40` brew boiler temperature (`0.01°C`)
/// has remained continuously within `±0.50°C` (`±50` hundredths) of target for 20 seconds
/// without telemetry gaps exceeding `maxSampleGapMs`.
public struct BoilerStabilityTracker: Equatable, Sendable {
    public static let defaultWindowMs: Int64 = 20_000
    public static let defaultToleranceHundredthsC: Int = 50 // ±0.50°C
    public static let defaultMaxSampleGapMs: Int64 = 3_000
    private static let retentionBufferMs: Int64 = 5_000

    public let windowMs: Int64
    public let toleranceHundredthsC: Int
    public let maxSampleGapMs: Int64

    public private(set) var samples: [BoilerStabilitySample] = []

    public init(
        windowMs: Int64 = defaultWindowMs,
        toleranceHundredthsC: Int = defaultToleranceHundredthsC,
        maxSampleGapMs: Int64 = defaultMaxSampleGapMs
    ) {
        self.windowMs = max(1_000, windowMs)
        self.toleranceHundredthsC = max(1, toleranceHundredthsC)
        self.maxSampleGapMs = max(500, maxSampleGapMs)
    }

    public mutating func reset() {
        samples.removeAll(keepingCapacity: false)
    }

    /// Records a `0x40` `IdleTelemetry` brew boiler temperature sample (adjusted by 0x83 compensation).
    public mutating func recordIdleFrame(
        _ frame: IdleTelemetry,
        compensationTenthsC: Int,
        atMs: Int64
    ) {
        let corrected = BrewTemperaturePolicy.correctedTemperatureOrRaw(
            rawHundredthsC: frame.brewTemperatureHundredthsC,
            compensationTenthsC: compensationTenthsC
        )
        recordSample(BoilerStabilitySample(timestampMs: atMs, temperatureHundredthsC: corrected))
    }

    /// Records a raw `0.01°C` sample in monotonic timestamp order and prunes expired tail samples.
    public mutating func recordSample(_ sample: BoilerStabilitySample) {
        if let last = samples.last {
            if sample.timestampMs < last.timestampMs {
                // Non-monotonic jump resets the buffer cleanly.
                samples.removeAll(keepingCapacity: true)
            } else if sample.timestampMs == last.timestampMs {
                samples[samples.count - 1] = sample
                return
            }
        }
        samples.append(sample)
        let cutoff = sample.timestampMs - (windowMs + Self.retentionBufferMs)
        if let firstKept = samples.firstIndex(where: { $0.timestampMs >= cutoff }), firstKept > 0 {
            // Keep one anchor sample immediately before cutoff so continuous duration spans >= windowMs.
            let dropCount = max(0, firstKept - 1)
            if dropCount > 0 {
                samples.removeFirst(dropCount)
            }
        }
    }

    public func assessment(
        targetTemperatureC: Int?,
        nowMs: Int64,
        heatingEnabled: Bool
    ) -> BoilerStabilityAssessment {
        guard let targetTemperatureC else { return .unavailable }
        return Self.evaluate(
            samples: samples,
            targetHundredthsC: targetTemperatureC * 100,
            nowMs: nowMs,
            heatingEnabled: heatingEnabled,
            windowMs: windowMs,
            toleranceHundredthsC: toleranceHundredthsC,
            maxSampleGapMs: maxSampleGapMs
        )
    }

    /// Pure, side-effect-free evaluation function for 20s continuous boiler temperature stability.
    public static func evaluate(
        samples: [BoilerStabilitySample],
        targetHundredthsC: Int,
        nowMs: Int64,
        heatingEnabled: Bool,
        windowMs: Int64 = defaultWindowMs,
        toleranceHundredthsC: Int = defaultToleranceHundredthsC,
        maxSampleGapMs: Int64 = defaultMaxSampleGapMs
    ) -> BoilerStabilityAssessment {
        guard heatingEnabled, let latest = samples.last else {
            return .unavailable
        }
        guard nowMs >= latest.timestampMs, (nowMs - latest.timestampMs) <= maxSampleGapMs else {
            return .unavailable
        }

        let currentDelta = latest.temperatureHundredthsC - targetHundredthsC
        guard abs(currentDelta) <= toleranceHundredthsC else {
            return BoilerStabilityAssessment(
                status: .outOfBand(deltaHundredthsC: currentDelta),
                currentTemperatureHundredthsC: latest.temperatureHundredthsC,
                targetTemperatureHundredthsC: targetHundredthsC,
                deltaHundredthsC: currentDelta,
                sampleCountInWindow: 1
            )
        }

        // Walk backward from latest sample while every sample stays within ±tolerance
        // and consecutive timestamps never have a gap > maxSampleGapMs.
        var continuousStartMs = latest.timestampMs
        var count = 1
        var nextTimestampMs = latest.timestampMs

        if samples.count >= 2 {
            for idx in stride(from: samples.count - 2, through: 0, by: -1) {
                let candidate = samples[idx]
                let gap = nextTimestampMs - candidate.timestampMs
                guard gap >= 0, gap <= maxSampleGapMs else {
                    break
                }
                let delta = candidate.temperatureHundredthsC - targetHundredthsC
                guard abs(delta) <= toleranceHundredthsC else {
                    break
                }
                continuousStartMs = candidate.timestampMs
                nextTimestampMs = candidate.timestampMs
                count += 1
            }
        }

        let stableDurationMs = max(0, latest.timestampMs - continuousStartMs)
        let status: BoilerStabilityStatus = (stableDurationMs >= windowMs)
            ? .boilerStable(stableDurationMs: stableDurationMs)
            : .stabilizing(stableDurationMs: stableDurationMs, requiredDurationMs: windowMs)

        return BoilerStabilityAssessment(
            status: status,
            currentTemperatureHundredthsC: latest.temperatureHundredthsC,
            targetTemperatureHundredthsC: targetHundredthsC,
            deltaHundredthsC: currentDelta,
            sampleCountInWindow: count
        )
    }
}

// MARK: - Scale Low-Battery Policy

/// Shared low-battery warning predicate reusing `latestScaleBatteryPercent`.
/// Returns `false` silently whenever a scale does not report battery (`nil`).
public enum ScaleBatteryPolicy {
    public static let lowBatteryThresholdPercent: Int = 20

    public static func isLowBattery(_ batteryPercent: Int?) -> Bool {
        guard let batteryPercent else { return false }
        return batteryPercent >= 0 && batteryPercent <= lowBatteryThresholdPercent
    }

    public static func shouldShowWarning(batteryPercent: Int?, scaleConnected: Bool) -> Bool {
        scaleConnected && isLowBattery(batteryPercent)
    }
}

// MARK: - Post-Shot Quick Grind Adjuster (±0.5)

/// Pure helper adjusting the first numeric grind setting inside a free-form grind string by `±0.5`
/// while preserving surrounding labels/units (e.g. `"18.5"` -> `"19.0"`, `"2.5 圈"` -> `"3.0 圈"`).
public enum QuickGrindAdjuster {
    public static let defaultStep: Double = 0.5

    public static func adjust(_ raw: String, delta: Double) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let next = max(0.0, delta)
            return formatNumber(next)
        }

        let normalized = trimmed
            .replacingOccurrences(of: "，", with: ".")
            .replacingOccurrences(of: "。", with: ".")

        // Locate the last standalone numeric span (not embedded inside model names like "EK43")
        let nsRange = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        guard let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9.])\d+(?:\.\d+)?"#),
              let match = regex.matches(in: normalized, options: [], range: nsRange).last,
              let swiftRange = Range(match.range, in: normalized),
              let baseValue = Double(normalized[swiftRange]) else {
            let next = max(0.0, delta)
            return "\(trimmed) \(formatNumber(next))"
        }

        let adjusted = max(0.0, ((baseValue + delta) * 10.0).rounded() / 10.0)
        var updated = normalized
        updated.replaceSubrange(swiftRange, with: formatNumber(adjusted))
        return updated
    }

    private static func formatNumber(_ value: Double) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
