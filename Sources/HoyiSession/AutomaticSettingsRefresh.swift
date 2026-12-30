import Foundation

/// Bounded automatic settings readback gate for stale or soon-to-expire `0x83` baselines.
/// Never replays a control command; only gates scheduling a single authenticated `0x01` readback.
public final class AutomaticSettingsRefresh {
    public static let passiveGraceMs: Int64 = 350
    public static let autoRetryCooldownMs: Int64 = 30_000
    public static let explicitRetryCooldownMs: Int64 = 2_000
    public static let proactiveRefreshLeadMs: Int64 = 20_000
    public static let proactiveRefreshThresholdMs: Int64 = SettingsFreshness.maxAgeMs - proactiveRefreshLeadMs

    private var trackedGeneration: UInt64?
    private var trackedObservation: UInt64?
    private var firstSafePollMs: Int64?
    private var spent: Bool = false
    private var cooldownGeneration: UInt64?
    private var lastAnyReadAtMs: Int64?

    public init() {}

    /// Returns `true` when settings are missing, clock-skewed, expired, or within `proactiveRefreshLeadMs`
    /// (`20s`) of `SettingsFreshness.maxAgeMs` (`180s`, i.e. age >= `160_000ms`).
    public func shouldProactivelyRefresh(settingsObservedAtMs: Int64?, nowMs: Int64) -> Bool {
        guard let settingsObservedAtMs,
              settingsObservedAtMs >= 0,
              nowMs >= settingsObservedAtMs else {
            return true
        }
        return (nowMs - settingsObservedAtMs) >= Self.proactiveRefreshThresholdMs
    }

    public func hasSpent(generation: UInt64, observationSerial: UInt64) -> Bool {
        trackedGeneration == generation && trackedObservation == observationSerial && spent
    }

    public func claim(
        generation: UInt64,
        observationSerial: UInt64?,
        nowMs: Int64,
        safe: Bool,
        explicit: Bool = false
    ) -> Bool {
        if cooldownGeneration != generation {
            cooldownGeneration = generation
            lastAnyReadAtMs = nil
        }
        if trackedGeneration != generation || trackedObservation != observationSerial {
            trackedGeneration = generation
            trackedObservation = observationSerial
            firstSafePollMs = nil
            spent = false
        }
        guard safe else {
            firstSafePollMs = nil
            return false
        }
        if explicit {
            if withinCooldown(generation: generation, nowMs: nowMs, cooldownMs: Self.explicitRetryCooldownMs) {
                return false
            }
        } else {
            if withinCooldown(generation: generation, nowMs: nowMs, cooldownMs: Self.autoRetryCooldownMs) {
                firstSafePollMs = nil
                return false
            }
            if !spent {
                guard let first = firstSafePollMs else {
                    firstSafePollMs = nowMs
                    return false
                }
                if nowMs - first < Self.passiveGraceMs {
                    return false
                }
            }
        }
        lastAnyReadAtMs = nowMs
        spent = true
        return true
    }

    public func reset() {
        trackedGeneration = nil
        trackedObservation = nil
        firstSafePollMs = nil
        spent = false
        cooldownGeneration = nil
        lastAnyReadAtMs = nil
    }

    private func withinCooldown(generation: UInt64, nowMs: Int64, cooldownMs: Int64) -> Bool {
        guard cooldownGeneration == generation, let lastAnyReadAtMs else {
            return false
        }
        return nowMs - lastAnyReadAtMs < cooldownMs
    }
}
