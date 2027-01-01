import AVFoundation
import Foundation
import HoyiPresentation
import os

/// Thread-safe shared coordinator governing `AVAudioSession.sharedInstance()` across all OpenHOYI
/// audio players (`BrewFeedbackAudioPlayer` and `BrewAcousticSynthPlayer`).
///
/// Design invariants:
/// - Always configures `.playback` with `.mixWithOthers` (plus `.duckOthers` for `.encouragementDuck`)
///   so explicit previews and barista alerts play reliably in Silent Mode without cutting off music
///   and without ever throwing Apple's `OSStatus -50` parameter error.
/// - Serializes all category/activation transitions on `sessionQueue` paired with `HoyiAudioSessionLeaseCounter`
///   protected by `OSAllocatedUnfairLock`, ensuring one player finishing NEVER deactivates `AVAudioSession`
///   while a sibling player still holds an active lease.
/// - Zero extra entitlements and never blocks `@MainActor` (only invoked from off-main audio worker queues;
///   `currentOutputVolume()` / `isHardwareOutputVolumeMuted()` are non-blocking reads).
nonisolated final class HoyiAudioSessionCoordinator: Sendable {
    static let shared = HoyiAudioSessionCoordinator()

    private struct State: Sendable {
        var leaseCounter = HoyiAudioSessionLeaseCounter()
        var isSessionActive: Bool = false
        var appliedRole: HoyiAudioPlaybackRole?
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: State())
    private let sessionQueue = DispatchQueue(
        label: "com.openhoyi.audio-session.coordinator",
        qos: .userInitiated
    )

    private init() {}

    /// Acquires or refreshes an audio session lease for `ownerId` under `role`.
    /// Must be called from a background audio worker queue, never from `@MainActor`.
    @discardableResult
    func acquire(ownerId: String, role: HoyiAudioPlaybackRole) -> Bool {
        sessionQueue.sync {
            let snapshot = stateLock.withLock { state -> (counter: HoyiAudioSessionLeaseCounter, isActive: Bool, appliedRole: HoyiAudioPlaybackRole?) in
                (state.leaseCounter, state.isSessionActive, state.appliedRole)
            }
            var previewCounter = snapshot.counter
            let preview = previewCounter.acquire(ownerId: ownerId, role: role)
            let targetRole = preview.effectiveRole
            let config = HoyiAudioSessionPolicy.config(for: targetRole)
            guard config.isValidAppleCombo else {
                return false
            }

            #if os(iOS) || os(tvOS)
            let session = AVAudioSession.sharedInstance()
            let needsCategoryUpdate = !snapshot.isActive || snapshot.appliedRole != targetRole
            let needsActivation = !snapshot.isActive || needsCategoryUpdate
            if needsCategoryUpdate || needsActivation {
                let options: AVAudioSession.CategoryOptions = config.duckOthers
                    ? [.mixWithOthers, .duckOthers]
                    : [.mixWithOthers]
                do {
                    if needsCategoryUpdate {
                        try session.setCategory(.playback, options: options)
                    }
                    if needsActivation {
                        try session.setActive(true, options: [])
                    }
                } catch {
                    return false
                }
            }
            #endif

            stateLock.withLock { state in
                _ = state.leaseCounter.acquire(ownerId: ownerId, role: role)
                state.isSessionActive = true
                state.appliedRole = targetRole
            }
            return true
        }
    }

    /// Releases the audio session lease held by `ownerId`.
    /// Only calls `setActive(false, options: [.notifyOthersOnDeactivation])` when the LAST active lease releases.
    func release(ownerId: String) {
        sessionQueue.sync {
            let transition = stateLock.withLock { state -> (
                result: HoyiAudioSessionLeaseCounter.ReleaseResult,
                wasSessionActive: Bool,
                previousAppliedRole: HoyiAudioPlaybackRole?
            ) in
                let result = state.leaseCounter.release(ownerId: ownerId)
                let wasActive = state.isSessionActive
                let previousRole = state.appliedRole
                if result.shouldDeactivateSession {
                    state.isSessionActive = false
                    state.appliedRole = nil
                } else if let remainingRole = result.remainingEffectiveRole {
                    state.appliedRole = remainingRole
                }
                return (result, wasActive, previousRole)
            }

            #if os(iOS) || os(tvOS)
            guard transition.result.didReleaseOwner, transition.wasSessionActive else {
                return
            }
            let session = AVAudioSession.sharedInstance()
            if transition.result.shouldDeactivateSession {
                try? session.setActive(false, options: [.notifyOthersOnDeactivation])
            } else if let remainingRole = transition.result.remainingEffectiveRole,
                      remainingRole != transition.previousAppliedRole {
                let remainingConfig = HoyiAudioSessionPolicy.config(for: remainingRole)
                let options: AVAudioSession.CategoryOptions = remainingConfig.duckOthers
                    ? [.mixWithOthers, .duckOthers]
                    : [.mixWithOthers]
                try? session.setCategory(.playback, options: options)
            }
            #else
            _ = transition
            #endif
        }
    }

    /// Non-blocking read of the current system hardware output volume (`0.0 ... 1.0` on iOS, `0.5` on non-iOS).
    func currentOutputVolume() -> Float {
        #if os(iOS) || os(tvOS)
        return AVAudioSession.sharedInstance().outputVolume
        #else
        return 0.5
        #endif
    }

    /// Returns `true` when hardware media volume is below `HoyiAudioSessionPolicy.zeroVolumeThreshold` (`0.03`).
    func isHardwareOutputVolumeMuted() -> Bool {
        HoyiAudioSessionPolicy.isHardwareVolumeEffectivelyMuted(currentOutputVolume())
    }
}
