import Foundation

public enum CoffeeDownlinkPhase: String, Equatable, Hashable, Sendable {
    case healthy = "HEALTHY"
    case startUnresponsive = "START_UNRESPONSIVE"
    case probing = "PROBING"
    case autoReconnecting = "AUTO_RECONNECTING"
    case controlUnresponsive = "CONTROL_UNRESPONSIVE"
}

public enum CoffeeDownlinkTrigger: String, Equatable, Hashable, Sendable {
    case none = "NONE"
    case truncatedPacketSentinel = "TRUNCATED_PACKET_SENTINEL"
    case startUnresponsive = "START_UNRESPONSIVE"
    case earlyManualStop = "EARLY_MANUAL_STOP"
    case manualReconnect = "MANUAL_RECONNECT"
}

public enum CoffeeDownlinkProbeOutcome: String, Equatable, Hashable, Sendable {
    case repliedOk = "REPLIED_OK"
    case timedOut = "TIMED_OUT"
    case abortedActive = "ABORTED_ACTIVE"
    case cancelledOrOther = "CANCELLED_OR_OTHER"
}

public enum CoffeeDownlinkAction: Equatable, Hashable, Sendable {
    case startReadOnlyProbe
    case cancelReadOnlyProbe
    case executeBoundedAutoReconnect
    case executeManualReconnectNow
    case beginStopCleanupThenManualReconnect
}

public struct CoffeeDownlinkSnapshot: Equatable, Hashable, Sendable {
    public let phase: CoffeeDownlinkPhase
    public let trigger: CoffeeDownlinkTrigger
    public let showReconnectedNotice: Bool
    public let pendingSentinelProbe: Bool
    public let pendingEarlyStopProbe: Bool
    public let pendingReconnectAfterCleanup: Bool
    public let autoProbesUsedInCycle: Int
    public let autoReconnectsUsedInCycle: Int

    public init(
        phase: CoffeeDownlinkPhase = .healthy,
        trigger: CoffeeDownlinkTrigger = .none,
        showReconnectedNotice: Bool = false,
        pendingSentinelProbe: Bool = false,
        pendingEarlyStopProbe: Bool = false,
        pendingReconnectAfterCleanup: Bool = false,
        autoProbesUsedInCycle: Int = 0,
        autoReconnectsUsedInCycle: Int = 0
    ) {
        self.phase = phase
        self.trigger = trigger
        self.showReconnectedNotice = showReconnectedNotice
        self.pendingSentinelProbe = pendingSentinelProbe
        self.pendingEarlyStopProbe = pendingEarlyStopProbe
        self.pendingReconnectAfterCleanup = pendingReconnectAfterCleanup
        self.autoProbesUsedInCycle = autoProbesUsedInCycle
        self.autoReconnectsUsedInCycle = autoReconnectsUsedInCycle
    }

    public var isStartUnresponsive: Bool { phase == .startUnresponsive }
    public var isControlUnresponsive: Bool { phase == .controlUnresponsive }
    public var isProbing: Bool { phase == .probing }
    public var isAutoReconnecting: Bool { phase == .autoReconnecting }
}

/// Deterministic 5-state machine for detecting one-way BLE downlink stalls
/// (healthy `0x40`/`0x80` uplink while `0x02`/`0x01` writes fail to reach STM32)
/// and executing bounded 3-step self-recovery:
/// 1. Exactly 1 read-only `0x01` probe (3s timeout) when awake idle.
/// 2. At most 1 coffee-only BLE reconnect (5s sync timeout, scale untouched, `0x02` never resent).
/// 3. Persistent `CONTROL_UNRESPONSIVE` preserving uplink telemetry for passive manual-lever recording
///    and auto-clearing on reboot handshake.
public final class CoffeeDownlinkRecovery {
    public static let startUnresponsiveThresholdMs: Int64 = CoffeeDownlinkRecoveryConstants.startUnresponsiveThresholdMs
    public static let earlyManualStopProbeThresholdMs: Int64 = CoffeeDownlinkRecoveryConstants.earlyManualStopProbeThresholdMs
    public static let probeTimeoutMs: Int64 = CoffeeDownlinkRecoveryConstants.probeTimeoutMs
    public static let tarePreflightIdleMaxAgeMs: Int64 = CoffeeDownlinkRecoveryConstants.tarePreflightIdleMaxAgeMs
    public static let recoverySyncTimeoutMs: Int64 = CoffeeDownlinkRecoveryConstants.recoverySyncTimeoutMs
    public static let maxAutoProbesPerCycle: Int = 1
    public static let maxAutoReconnectsPerCycle: Int = 1

    private var phase: CoffeeDownlinkPhase = .healthy
    private var trigger: CoffeeDownlinkTrigger = .none
    private var showReconnectedNotice: Bool = false
    private var userPerceivedFault: Bool = false

    private var trackedIdentity: DeviceIdentity?
    private var trackedAddressRaw: String?
    private var activeStartGeneration: UInt64?
    private var activeStartSentAtMs: Int64?
    private var sawExtractionSinceStart: Bool = false

    private var pendingSentinelProbe: Bool = false
    private var pendingSentinelGeneration: UInt64?
    private var pendingEarlyStopProbe: Bool = false
    private var pendingEarlyStopGeneration: UInt64?
    private var pendingReconnectAfterCleanup: Bool = false

    private var probeSilent: Bool = false
    private var probeGeneration: UInt64?
    private var autoReconnectSilent: Bool = false
    private var autoReconnectFromGeneration: UInt64?
    private var manualReconnectInFlight: Bool = false
    private var sawExternalDisconnect: Bool = false

    private var autoProbesUsedInCycle: Int = 0
    private var autoReconnectsUsedInCycle: Int = 0

    public init() {}

    public var snapshot: CoffeeDownlinkSnapshot {
        CoffeeDownlinkSnapshot(
            phase: phase,
            trigger: trigger,
            showReconnectedNotice: showReconnectedNotice,
            pendingSentinelProbe: pendingSentinelProbe,
            pendingEarlyStopProbe: pendingEarlyStopProbe,
            pendingReconnectAfterCleanup: pendingReconnectAfterCleanup,
            autoProbesUsedInCycle: autoProbesUsedInCycle,
            autoReconnectsUsedInCycle: autoReconnectsUsedInCycle
        )
    }

    public func reset() {
        phase = .healthy
        trigger = .none
        showReconnectedNotice = false
        userPerceivedFault = false
        trackedIdentity = nil
        trackedAddressRaw = nil
        activeStartGeneration = nil
        activeStartSentAtMs = nil
        sawExtractionSinceStart = false
        pendingSentinelProbe = false
        pendingSentinelGeneration = nil
        pendingEarlyStopProbe = false
        pendingEarlyStopGeneration = nil
        pendingReconnectAfterCleanup = false
        probeSilent = false
        probeGeneration = nil
        autoReconnectSilent = false
        autoReconnectFromGeneration = nil
        manualReconnectInFlight = false
        sawExternalDisconnect = false
        autoProbesUsedInCycle = 0
        autoReconnectsUsedInCycle = 0
    }

    public func onTargetDevice(_ address: String?) {
        guard let address else { return }
        let parsed = DeviceIdentity(parsing: address)
        let sameDevice: Bool
        if let trackedIdentity, let parsed {
            sameDevice = (trackedIdentity == parsed)
        } else if let trackedAddressRaw {
            sameDevice = (trackedAddressRaw.caseInsensitiveCompare(address) == .orderedSame)
        } else {
            sameDevice = true
        }
        if !sameDevice {
            reset()
        }
        trackedIdentity = parsed
        trackedAddressRaw = parsed?.canonical ?? address
    }

    /// Entry A: record unrecognizable/truncated coffee packet; probe waits until safe idle.
    public func onMalformedCoffeeFrame(generation: UInt64, atMs: Int64) {
        _ = atMs
        guard phase == .healthy, autoProbesUsedInCycle < Self.maxAutoProbesPerCycle else { return }
        pendingSentinelProbe = true
        pendingSentinelGeneration = generation
    }

    /// Called once `0x02` start write is handed off/completed (strictly AFTER scale tare).
    public func onStartCommandSent(generation: UInt64, sentAtMs: Int64) {
        activeStartGeneration = generation
        activeStartSentAtMs = sentAtMs
        sawExtractionSinceStart = false
        showReconnectedNotice = false
        pendingReconnectAfterCleanup = false
        if phase == .startUnresponsive {
            phase = .healthy
            trigger = .none
        }
    }

    /// Any live `0x80` extraction frame (app shot or physical manual lever).
    @discardableResult
    public func onExtractionTelemetryObserved(generation: UInt64, atMs: Int64) -> [CoffeeDownlinkAction] {
        _ = atMs
        var actions: [CoffeeDownlinkAction] = []
        if activeStartGeneration == generation && activeStartSentAtMs != nil {
            sawExtractionSinceStart = true
        }
        if pendingReconnectAfterCleanup {
            pendingReconnectAfterCleanup = false
        }
        if phase == .startUnresponsive {
            phase = .healthy
            trigger = .none
        }
        // Safety rule: physical lever or active extraction during the 3s probe aborts immediately.
        if phase == .probing {
            phase = .healthy
            trigger = .none
            probeGeneration = nil
            actions.append(.cancelReadOnlyProbe)
        }
        return actions
    }

    /// Entry B: manual stop after >=3s with zero `0x80` arms Step 1 probe after stop settles.
    public func onManualStopRequested(generation: UInt64, nowMs: Int64) {
        let waitedEnough: Bool
        if let sentAt = activeStartSentAtMs, !sawExtractionSinceStart, nowMs >= sentAt {
            waitedEnough = (nowMs - sentAt) >= Self.earlyManualStopProbeThresholdMs
        } else {
            waitedEnough = false
        }
        if !pendingReconnectAfterCleanup && (waitedEnough || phase == .startUnresponsive) {
            userPerceivedFault = true
            if autoProbesUsedInCycle < Self.maxAutoProbesPerCycle {
                pendingEarlyStopProbe = true
                pendingEarlyStopGeneration = generation
            }
        }
        activeStartSentAtMs = nil
        activeStartGeneration = nil
        if phase == .startUnresponsive {
            phase = .healthy
            trigger = .none
        }
    }

    /// Entry C: user explicitly taps Reconnect.
    public func onManualReconnectRequested(
        shotState: ExtractionState,
        isManualLeverActive: Bool
    ) -> [CoffeeDownlinkAction] {
        guard !isManualLeverActive else { return [] }
        var actions: [CoffeeDownlinkAction] = []
        if phase == .probing {
            phase = .healthy
            trigger = .none
            probeGeneration = nil
            actions.append(.cancelReadOnlyProbe)
        }
        // Manual reconnect resets the automatic self-recovery budget.
        autoProbesUsedInCycle = 0
        autoReconnectsUsedInCycle = 0
        pendingSentinelProbe = false
        pendingSentinelGeneration = nil
        pendingEarlyStopProbe = false
        pendingEarlyStopGeneration = nil
        showReconnectedNotice = false

        let unsettledAppShot = (shotState == .starting || shotState == .running || shotState == .stopRequested)
        if unsettledAppShot {
            pendingReconnectAfterCleanup = true
            userPerceivedFault = true
            trigger = .manualReconnect
            if phase == .startUnresponsive {
                phase = .healthy
            }
            activeStartSentAtMs = nil
            activeStartGeneration = nil
            actions.append(.beginStopCleanupThenManualReconnect)
        } else {
            manualReconnectInFlight = true
            userPerceivedFault = userPerceivedFault || phase == .controlUnresponsive || phase == .startUnresponsive
            trigger = .manualReconnect
            actions.append(.executeManualReconnectNow)
        }
        return actions
    }

    /// Called when an app shot settles to `.idle`, `.endedObserved`, or `.outcomeUnknown`.
    public func onShotSettled(
        generation: UInt64,
        nowMs: Int64,
        coffeeState: DeviceState,
        isMachineAwakeIdle: Bool,
        isManualLeverActive: Bool,
        canProbeNow: Bool
    ) -> [CoffeeDownlinkAction] {
        _ = nowMs
        activeStartSentAtMs = nil
        activeStartGeneration = nil
        sawExtractionSinceStart = false
        if phase == .startUnresponsive {
            phase = .healthy
            trigger = .none
        }
        if pendingReconnectAfterCleanup {
            pendingReconnectAfterCleanup = false
            if !isManualLeverActive {
                manualReconnectInFlight = true
                trigger = .manualReconnect
                return [.executeManualReconnectNow]
            }
            return []
        }
        return maybeStartPendingProbe(
            generation: generation,
            coffeeState: coffeeState,
            isMachineAwakeIdle: isMachineAwakeIdle,
            isManualLeverActive: isManualLeverActive,
            canProbeNow: canProbeNow
        )
    }

    public func tick(
        nowMs: Int64,
        coffeeState: DeviceState,
        generation: UInt64,
        shotState: ExtractionState,
        isMachineAwakeIdle: Bool,
        isManualLeverActive: Bool,
        canProbeNow: Bool
    ) -> [CoffeeDownlinkAction] {
        if let sentAt = activeStartSentAtMs,
           !sawExtractionSinceStart,
           activeStartGeneration == generation,
           shotState == .running,
           coffeeState == .ready,
           phase == .healthy,
           nowMs >= sentAt,
           (nowMs - sentAt) >= Self.startUnresponsiveThresholdMs {
            phase = .startUnresponsive
            trigger = .startUnresponsive
            userPerceivedFault = true
        }

        let appShotUnsettled = (shotState == .starting || shotState == .running || shotState == .stopRequested)
        if !appShotUnsettled && !isManualLeverActive {
            if pendingReconnectAfterCleanup {
                pendingReconnectAfterCleanup = false
                manualReconnectInFlight = true
                trigger = .manualReconnect
                return [.executeManualReconnectNow]
            }
            return maybeStartPendingProbe(
                generation: generation,
                coffeeState: coffeeState,
                isMachineAwakeIdle: isMachineAwakeIdle,
                isManualLeverActive: isManualLeverActive,
                canProbeNow: canProbeNow
            )
        }
        return []
    }

    public func onProbeResult(
        generation: UInt64,
        outcome: CoffeeDownlinkProbeOutcome
    ) -> [CoffeeDownlinkAction] {
        guard phase == .probing, probeGeneration == generation else { return [] }
        probeGeneration = nil
        switch outcome {
        case .repliedOk, .abortedActive, .cancelledOrOther:
            phase = .healthy
            trigger = .none
            return []
        case .timedOut:
            if autoReconnectsUsedInCycle < Self.maxAutoReconnectsPerCycle {
                autoReconnectsUsedInCycle += 1
                phase = .autoReconnecting
                autoReconnectFromGeneration = generation
                autoReconnectSilent = probeSilent && !userPerceivedFault
                return [.executeBoundedAutoReconnect]
            } else {
                phase = .controlUnresponsive
                userPerceivedFault = true
                showReconnectedNotice = false
                return []
            }
        }
    }

    public func onAutoReconnectStartRejected() {
        guard phase == .autoReconnecting else { return }
        phase = .controlUnresponsive
        userPerceivedFault = true
        showReconnectedNotice = false
        autoReconnectFromGeneration = nil
    }

    public func onManualReconnectStartRejected() {
        guard manualReconnectInFlight else { return }
        manualReconnectInFlight = false
        if userPerceivedFault {
            phase = .controlUnresponsive
            showReconnectedNotice = false
        }
    }

    public func onCoffeeConnectedReady(
        generation: UInt64,
        freshSettingsHandshake: Bool,
        uplinkOnlyDegraded: Bool
    ) {
        _ = generation
        activeStartSentAtMs = nil
        activeStartGeneration = nil
        sawExtractionSinceStart = false
        pendingSentinelProbe = false
        pendingSentinelGeneration = nil
        pendingEarlyStopProbe = false
        pendingEarlyStopGeneration = nil
        pendingReconnectAfterCleanup = false

        if uplinkOnlyDegraded {
            manualReconnectInFlight = false
            autoReconnectFromGeneration = nil
            phase = .controlUnresponsive
            userPerceivedFault = true
            showReconnectedNotice = false
            return
        }
        guard freshSettingsHandshake else { return }

        let wasAutoReconnect = (phase == .autoReconnecting)
        let wasSilentAutoReconnect = wasAutoReconnect && autoReconnectSilent && !userPerceivedFault
        let wasUserPerceivedRecovery = !wasSilentAutoReconnect && (
            userPerceivedFault
                || manualReconnectInFlight
                || phase == .controlUnresponsive
                || phase == .startUnresponsive
                || phase == .autoReconnecting
        )

        if manualReconnectInFlight || sawExternalDisconnect || !wasAutoReconnect {
            autoProbesUsedInCycle = 0
            autoReconnectsUsedInCycle = 0
        }

        phase = .healthy
        trigger = .none
        manualReconnectInFlight = false
        autoReconnectFromGeneration = nil
        probeGeneration = nil
        sawExternalDisconnect = false
        userPerceivedFault = false
        showReconnectedNotice = wasUserPerceivedRecovery
    }

    public func onCoffeeDisconnectedOrFailed(
        generation: UInt64,
        isExpectedReconnectTransition: Bool
    ) {
        activeStartSentAtMs = nil
        activeStartGeneration = nil
        sawExtractionSinceStart = false
        pendingSentinelProbe = false
        pendingSentinelGeneration = nil
        pendingEarlyStopProbe = false
        pendingEarlyStopGeneration = nil

        if isExpectedReconnectTransition { return }

        if phase == .autoReconnecting {
            if autoReconnectFromGeneration == nil || generation > autoReconnectFromGeneration! {
                phase = .controlUnresponsive
                userPerceivedFault = true
                showReconnectedNotice = false
                autoReconnectFromGeneration = nil
            }
            return
        }

        if manualReconnectInFlight {
            manualReconnectInFlight = false
            phase = .controlUnresponsive
            userPerceivedFault = true
            showReconnectedNotice = false
            return
        }

        sawExternalDisconnect = true
        if phase == .controlUnresponsive {
            showReconnectedNotice = false
            return
        }

        if phase == .probing || phase == .startUnresponsive {
            phase = .healthy
            trigger = .none
            probeGeneration = nil
        }
    }

    public func dismissReconnectedNotice() {
        showReconnectedNotice = false
    }

    private func maybeStartPendingProbe(
        generation: UInt64,
        coffeeState: DeviceState,
        isMachineAwakeIdle: Bool,
        isManualLeverActive: Bool,
        canProbeNow: Bool
    ) -> [CoffeeDownlinkAction] {
        guard phase == .healthy,
              coffeeState == .ready,
              isMachineAwakeIdle,
              !isManualLeverActive,
              canProbeNow else {
            return []
        }
        let earlyMatches = pendingEarlyStopProbe && pendingEarlyStopGeneration == generation
        let sentinelMatches = pendingSentinelProbe && pendingSentinelGeneration == generation
        guard earlyMatches || sentinelMatches else { return [] }

        if autoProbesUsedInCycle >= Self.maxAutoProbesPerCycle {
            pendingEarlyStopProbe = false
            pendingEarlyStopGeneration = nil
            pendingSentinelProbe = false
            pendingSentinelGeneration = nil
            return []
        }

        let chosenTrigger: CoffeeDownlinkTrigger
        if earlyMatches {
            pendingEarlyStopProbe = false
            pendingEarlyStopGeneration = nil
            pendingSentinelProbe = false
            pendingSentinelGeneration = nil
            chosenTrigger = .earlyManualStop
        } else {
            pendingSentinelProbe = false
            pendingSentinelGeneration = nil
            chosenTrigger = .truncatedPacketSentinel
        }

        autoProbesUsedInCycle += 1
        phase = .probing
        trigger = chosenTrigger
        probeGeneration = generation
        probeSilent = (chosenTrigger == .truncatedPacketSentinel && !userPerceivedFault)
        return [.startReadOnlyProbe]
    }
}
