import Foundation
import Testing
@testable import HoyiPresentation

@Suite("Audio Session Policy & Lease Reference Counter")
struct AudioSessionPolicyTests {
    @Test("playbackRolesEnforcePlaybackCategoryAndMixWithOthersWithoutAmbient")
    func playbackRolesEnforcePlaybackCategoryAndMixWithOthersWithoutAmbient() {
        for role in HoyiAudioPlaybackRole.allCases {
            let config = HoyiAudioSessionPolicy.config(for: role)
            #expect(config.category == "playback")
            #expect(config.category != "ambient")
            #expect(config.mixWithOthers == true)
            #expect(config.isValidAppleCombo == true)
        }

        let acoustic = HoyiAudioSessionPolicy.config(for: .acousticCueMix)
        #expect(acoustic.category == "playback")
        #expect(acoustic.mixWithOthers == true)
        #expect(acoustic.duckOthers == false)
        #expect(acoustic.isValidAppleCombo == true)

        let encouragement = HoyiAudioSessionPolicy.config(for: .encouragementDuck)
        #expect(encouragement.category == "playback")
        #expect(encouragement.mixWithOthers == true)
        #expect(encouragement.duckOthers == true)
        #expect(encouragement.isValidAppleCombo == true)
    }

    @Test("sessionConfigRejectsAmbientAndIllegalDuckOthersCombinations")
    func sessionConfigRejectsAmbientAndIllegalDuckOthersCombinations() {
        // Historical v0.11 root cause: `.ambient` + `.duckOthers` throws OSStatus -50 on iOS.
        let legacyBrokenEncouragement = HoyiAudioSessionConfig(
            category: "ambient",
            mixWithOthers: false,
            duckOthers: true
        )
        #expect(legacyBrokenEncouragement.isValidAppleCombo == false)

        let ambientMixAndDuck = HoyiAudioSessionConfig(
            category: "ambient",
            mixWithOthers: true,
            duckOthers: true
        )
        #expect(ambientMixAndDuck.isValidAppleCombo == false)

        // `.ambient` is also disallowed for acoustic cues because Silent Mode silences previews.
        let legacyAmbientMix = HoyiAudioSessionConfig(
            category: "ambient",
            mixWithOthers: true,
            duckOthers: false
        )
        #expect(legacyAmbientMix.isValidAppleCombo == false)

        // Interrupting background music (`.playback` without `.mixWithOthers`) is disallowed.
        let interruptingPlayback = HoyiAudioSessionConfig(
            category: "playback",
            mixWithOthers: false,
            duckOthers: false
        )
        #expect(interruptingPlayback.isValidAppleCombo == false)

        let soloAmbient = HoyiAudioSessionConfig(
            category: "soloAmbient",
            mixWithOthers: true,
            duckOthers: false
        )
        #expect(soloAmbient.isValidAppleCombo == false)

        // Only legal `.playback` + `.mixWithOthers` combinations pass.
        let validMix = HoyiAudioSessionConfig(
            category: "playback",
            mixWithOthers: true,
            duckOthers: false
        )
        #expect(validMix.isValidAppleCombo == true)

        let validDuck = HoyiAudioSessionConfig(
            category: "playback",
            mixWithOthers: true,
            duckOthers: true
        )
        #expect(validDuck.isValidAppleCombo == true)
    }

    @Test("leaseCounterNeverPrematurelyDeactivatesAcrossOverlappingPlayers")
    func leaseCounterNeverPrematurelyDeactivatesAcrossOverlappingPlayers() {
        var counter = HoyiAudioSessionLeaseCounter()
        #expect(counter.activeCount == 0)
        #expect(counter.isActive == false)
        #expect(counter.effectiveRole == nil)

        // Releasing while idle is a safe no-op.
        let idleRelease = counter.release(ownerId: "brew-feedback")
        #expect(idleRelease.didReleaseOwner == false)
        #expect(idleRelease.shouldDeactivateSession == false)
        #expect(idleRelease.activeOwnerCount == 0)

        // Player 1 (acoustic synth) acquires first lease.
        let acq1 = counter.acquire(ownerId: "brew-acoustic-synth", role: .acousticCueMix)
        #expect(acq1.wasIdle == true)
        #expect(acq1.effectiveRole == .acousticCueMix)
        #expect(acq1.activeOwnerCount == 1)
        #expect(acq1.roleChanged == true)
        #expect(counter.isActive == true)
        #expect(counter.hasLease(for: "brew-acoustic-synth") == true)

        // Player 2 (encouragement) acquires overlapping ducking lease while Player 1 is active.
        let acq2 = counter.acquire(ownerId: "brew-feedback", role: .encouragementDuck)
        #expect(acq2.wasIdle == false)
        #expect(acq2.effectiveRole == .encouragementDuck)
        #expect(acq2.activeOwnerCount == 2)
        #expect(acq2.roleChanged == true)

        // Player 1 finishes first: session MUST stay active for Player 2.
        let rel1 = counter.release(ownerId: "brew-acoustic-synth")
        #expect(rel1.didReleaseOwner == true)
        #expect(rel1.shouldDeactivateSession == false)
        #expect(rel1.remainingEffectiveRole == .encouragementDuck)
        #expect(rel1.activeOwnerCount == 1)
        #expect(counter.isActive == true)

        // Duplicate release from Player 1 is idempotent and MUST NOT drop Player 2's lease.
        let duplicateRel1 = counter.release(ownerId: "brew-acoustic-synth")
        #expect(duplicateRel1.didReleaseOwner == false)
        #expect(duplicateRel1.shouldDeactivateSession == false)
        #expect(duplicateRel1.remainingEffectiveRole == .encouragementDuck)
        #expect(duplicateRel1.activeOwnerCount == 1)

        // Player 2 finishes last: session now deactivates cleanly.
        let rel2 = counter.release(ownerId: "brew-feedback")
        #expect(rel2.didReleaseOwner == true)
        #expect(rel2.shouldDeactivateSession == true)
        #expect(rel2.remainingEffectiveRole == nil)
        #expect(rel2.activeOwnerCount == 0)
        #expect(counter.isActive == false)
    }

    @Test("leaseCounterStepsDownRoleWhenDuckingOwnerReleasesBeforeSibling")
    func leaseCounterStepsDownRoleWhenDuckingOwnerReleasesBeforeSibling() {
        var counter = HoyiAudioSessionLeaseCounter()
        _ = counter.acquire(ownerId: "brew-feedback", role: .encouragementDuck)
        _ = counter.acquire(ownerId: "brew-acoustic-synth", role: .acousticCueMix)
        #expect(counter.effectiveRole == .encouragementDuck)

        // Re-acquiring by the same owner updates role without inflating lease count.
        let reacquire = counter.acquire(ownerId: "brew-acoustic-synth", role: .acousticCueMix)
        #expect(reacquire.activeOwnerCount == 2)
        #expect(reacquire.wasIdle == false)

        // When ducking owner releases, session stays active and steps down to acoustic mix.
        let duckRelease = counter.release(ownerId: "brew-feedback")
        #expect(duckRelease.didReleaseOwner == true)
        #expect(duckRelease.shouldDeactivateSession == false)
        #expect(duckRelease.remainingEffectiveRole == .acousticCueMix)
        #expect(duckRelease.activeOwnerCount == 1)

        // Final release deactivates session.
        let finalRelease = counter.release(ownerId: "brew-acoustic-synth")
        #expect(finalRelease.didReleaseOwner == true)
        #expect(finalRelease.shouldDeactivateSession == true)
        #expect(finalRelease.remainingEffectiveRole == nil)
        #expect(finalRelease.activeOwnerCount == 0)
    }

    @Test("hardwareZeroVolumeThresholdAndDacLeadInConstants")
    func hardwareZeroVolumeThresholdAndDacLeadInConstants() {
        #expect(HoyiAudioSessionPolicy.zeroVolumeThreshold == 0.03)
        #expect(HoyiAudioSessionPolicy.dacLeadInMilliseconds == 35.0)

        #expect(HoyiAudioSessionPolicy.isHardwareVolumeEffectivelyMuted(0.0) == true)
        #expect(HoyiAudioSessionPolicy.isHardwareVolumeEffectivelyMuted(0.01) == true)
        #expect(HoyiAudioSessionPolicy.isHardwareVolumeEffectivelyMuted(0.0299) == true)
        #expect(HoyiAudioSessionPolicy.isHardwareVolumeEffectivelyMuted(-0.01) == true)

        #expect(HoyiAudioSessionPolicy.isHardwareVolumeEffectivelyMuted(0.03) == false)
        #expect(HoyiAudioSessionPolicy.isHardwareVolumeEffectivelyMuted(0.031) == false)
        #expect(HoyiAudioSessionPolicy.isHardwareVolumeEffectivelyMuted(0.5) == false)
        #expect(HoyiAudioSessionPolicy.isHardwareVolumeEffectivelyMuted(1.0) == false)
        #expect(HoyiAudioSessionPolicy.isHardwareVolumeEffectivelyMuted(.nan) == false)
    }
}
