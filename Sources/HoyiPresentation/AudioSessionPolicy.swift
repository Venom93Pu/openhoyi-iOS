import Foundation

/// Playback roles for OpenHOYI's shared `AVAudioSession` coordinator.
///
/// Both roles strictly use `.playback` with `.mixWithOthers` so audio previews and live barista cues
/// remain audible even when Silent Mode is enabled while never terminating background music.
public enum HoyiAudioPlaybackRole: String, CaseIterable, Equatable, Hashable, Sendable {
    /// Short synthesized acoustic cues and preheat chimes that gently mix over background audio.
    case acousticCueMix
    /// Post-shot encouragement voice clips that temporarily duck background audio while mixing.
    case encouragementDuck
}

/// Pure-Swift representation of OpenHOYI's `AVAudioSession` category and option contract.
public struct HoyiAudioSessionConfig: Equatable, Sendable {
    public let category: String
    public let mixWithOthers: Bool
    public let duckOthers: Bool

    public init(
        category: String = "playback",
        mixWithOthers: Bool = true,
        duckOthers: Bool
    ) {
        self.category = category
        self.mixWithOthers = mixWithOthers
        self.duckOthers = duckOthers
    }

    /// Validates both Apple `AVAudioSession` legality and OpenHOYI's Silent-Mode / music-safe invariant:
    /// - Enforces `"playback"` for every role (never `"ambient"`, which fails silently under Silent Mode
    ///   and throws `OSStatus -50` when combined with `.duckOthers`).
    /// - Requires `mixWithOthers == true` so background music is never interrupted.
    /// - Allows `duckOthers` strictly under `"playback"`.
    public var isValidAppleCombo: Bool {
        category == "playback" && mixWithOthers
    }
}

/// Pure-Swift audio session policy constants and helpers shared by `HoyiApp/Media` and unit tests.
public enum HoyiAudioSessionPolicy {
    /// Hardware `AVAudioSession.outputVolume` below 3% is treated as effectively muted for preview hints.
    public static let zeroVolumeThreshold: Float = 0.03

    /// Silent lead-in prepended to synthesized WAV cues so speaker / Bluetooth DAC wake-up never clips attack.
    public static let dacLeadInMilliseconds: Double = 35.0

    public static func config(for role: HoyiAudioPlaybackRole) -> HoyiAudioSessionConfig {
        switch role {
        case .acousticCueMix:
            return HoyiAudioSessionConfig(
                category: "playback",
                mixWithOthers: true,
                duckOthers: false
            )
        case .encouragementDuck:
            return HoyiAudioSessionConfig(
                category: "playback",
                mixWithOthers: true,
                duckOthers: true
            )
        }
    }

    public static func isHardwareVolumeEffectivelyMuted(_ volume: Float) -> Bool {
        guard volume.isFinite else { return false }
        return volume < zeroVolumeThreshold
    }
}

/// Pure reference-counting lease tracker across multiple audio players sharing `AVAudioSession.sharedInstance()`.
///
/// Tracks leases by stable `ownerId` so duplicate releases are idempotent and one player finishing
/// NEVER deactivates `AVAudioSession` while a sibling player still holds an active lease.
public struct HoyiAudioSessionLeaseCounter: Equatable, Sendable {
    public struct AcquireResult: Equatable, Sendable {
        public let wasIdle: Bool
        public let effectiveRole: HoyiAudioPlaybackRole
        public let activeOwnerCount: Int
        public let roleChanged: Bool

        public init(
            wasIdle: Bool,
            effectiveRole: HoyiAudioPlaybackRole,
            activeOwnerCount: Int,
            roleChanged: Bool
        ) {
            self.wasIdle = wasIdle
            self.effectiveRole = effectiveRole
            self.activeOwnerCount = activeOwnerCount
            self.roleChanged = roleChanged
        }
    }

    public struct ReleaseResult: Equatable, Sendable {
        public let didReleaseOwner: Bool
        public let shouldDeactivateSession: Bool
        public let remainingEffectiveRole: HoyiAudioPlaybackRole?
        public let activeOwnerCount: Int

        public init(
            didReleaseOwner: Bool,
            shouldDeactivateSession: Bool,
            remainingEffectiveRole: HoyiAudioPlaybackRole?,
            activeOwnerCount: Int
        ) {
            self.didReleaseOwner = didReleaseOwner
            self.shouldDeactivateSession = shouldDeactivateSession
            self.remainingEffectiveRole = remainingEffectiveRole
            self.activeOwnerCount = activeOwnerCount
        }
    }

    private var activeLeases: [String: HoyiAudioPlaybackRole] = [:]

    public init() {}

    public var activeCount: Int {
        activeLeases.count
    }

    public var isActive: Bool {
        !activeLeases.isEmpty
    }

    public var activeOwnerIds: Set<String> {
        Set(activeLeases.keys)
    }

    /// Resolves the highest-priority active role across all current lease holders.
    /// `.encouragementDuck` subsumes `.acousticCueMix` because both use `.playback` + `.mixWithOthers`.
    public var effectiveRole: HoyiAudioPlaybackRole? {
        guard !activeLeases.isEmpty else { return nil }
        if activeLeases.values.contains(.encouragementDuck) {
            return .encouragementDuck
        }
        return .acousticCueMix
    }

    public func hasLease(for ownerId: String) -> Bool {
        activeLeases[Self.normalizedKey(ownerId)] != nil
    }

    @discardableResult
    public mutating func acquire(ownerId: String, role: HoyiAudioPlaybackRole) -> AcquireResult {
        let key = Self.normalizedKey(ownerId)
        let wasIdle = activeLeases.isEmpty
        let previousEffective = effectiveRole
        activeLeases[key] = role
        let nextEffective = effectiveRole ?? role
        return AcquireResult(
            wasIdle: wasIdle,
            effectiveRole: nextEffective,
            activeOwnerCount: activeLeases.count,
            roleChanged: previousEffective != nextEffective
        )
    }

    @discardableResult
    public mutating func release(ownerId: String) -> ReleaseResult {
        let key = Self.normalizedKey(ownerId)
        let removed = activeLeases.removeValue(forKey: key) != nil
        let remainingRole = effectiveRole
        return ReleaseResult(
            didReleaseOwner: removed,
            shouldDeactivateSession: removed && activeLeases.isEmpty,
            remainingEffectiveRole: remainingRole,
            activeOwnerCount: activeLeases.count
        )
    }

    private static func normalizedKey(_ ownerId: String) -> String {
        let trimmed = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "anonymous" : trimmed
    }
}
