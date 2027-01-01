import Foundation
import Testing
@testable import HoyiData

@Suite("ShotCaptureSessionTracker")
struct ShotCaptureSessionTrackerTests {
    @Test("Review Focus #1: Back-to-back shot started during post-stop drip tail truncates previous clip and starts new shot cleanly")
    func testBackToBackShotDuringPostStopTailTruncatesPreviousAndStartsNext() {
        var tracker = ShotCaptureSessionTracker(defaultTailMs: 2_500, maxTailMs: 8_000)

        #expect(tracker.onShotStarted(shotId: "shot_1", startedAtMs: 1_000) == .startCapture(shotId: "shot_1", startedAtMs: 1_000))
        #expect(tracker.activeShotId == "shot_1")
        #expect(tracker.isCapturing == true)
        #expect(tracker.isInPostStopTail == false)

        #expect(tracker.onShotEnded(shotId: "shot_1", endedAtMs: 31_000, waitForDrip: true) == .enterTail(shotId: "shot_1", deadlineMs: 39_000))
        #expect(tracker.isInPostStopTail == true)
        #expect(tracker.tailDeadlineMs == 39_000)

        // User starts shot_2 just 1.2s later while shot_1 is still in post-stop drip tail!
        let actions = tracker.onShotStartedDuringTail(shotId: "shot_2", startedAtMs: 32_200)
        #expect(actions == [
            .stopCaptureImmediately(shotId: "shot_1"),
            .startCapture(shotId: "shot_2", startedAtMs: 32_200),
        ])
        #expect(tracker.activeShotId == "shot_2")
        #expect(tracker.isCapturing == true)
        #expect(tracker.isInPostStopTail == false)

        // A late drip-settled notification from shot_1 must NOT disturb shot_2.
        #expect(tracker.onPostStopDripSettled(shotId: "shot_1", settledAtMs: 33_500) == .ignore)
        #expect(tracker.activeShotId == "shot_2")
    }

    @Test("Non-scale extraction uses default 2500ms tail and stops on deadline expiry")
    func testDefaultTailDeadlineExpiry() {
        var tracker = ShotCaptureSessionTracker(defaultTailMs: 2_500, maxTailMs: 8_000)

        #expect(tracker.handleShotStarted(shotId: "shot_no_scale", startedAtMs: 10_000) == [
            .startCapture(shotId: "shot_no_scale", startedAtMs: 10_000),
        ])
        #expect(tracker.onShotEnded(shotId: "shot_no_scale", endedAtMs: 40_000, waitForDrip: false) == .enterTail(shotId: "shot_no_scale", deadlineMs: 42_500))

        // Before deadline: stay in tail; stray drip-settled callback is ignored when waitForDrip == false.
        #expect(tracker.onPostStopDripSettled(shotId: "shot_no_scale", settledAtMs: 41_000) == .ignore)
        #expect(tracker.onTailDeadlineReached(nowMs: 42_499) == .ignore)
        #expect(tracker.isInPostStopTail == true)

        // At deadline: finalize and return to idle.
        #expect(tracker.onTailDeadlineReached(nowMs: 42_500) == .stopCaptureAfterTail(shotId: "shot_no_scale", tailDurationMs: 2_500))
        #expect(tracker.phase == .idle)
        #expect(tracker.activeShotId == nil)

        // Repeated deadline tick is idempotent.
        #expect(tracker.onTailDeadlineReached(nowMs: 45_000) == .ignore)
    }

    @Test("Scale post-stop drip settled ends tail early before 8000ms cap")
    func testDripSettledEarlyStop() {
        var tracker = ShotCaptureSessionTracker(defaultTailMs: 2_500, maxTailMs: 8_000)

        _ = tracker.onShotStarted(shotId: "shot_scale", startedAtMs: 5_000)
        #expect(tracker.onShotEnded(shotId: "shot_scale", endedAtMs: 35_000, waitForDrip: true) == .enterTail(shotId: "shot_scale", deadlineMs: 43_000))

        // PostStopDripObserver settles 1.8s after pump stop.
        #expect(tracker.onPostStopDripSettled(shotId: "shot_scale", settledAtMs: 36_800) == .stopCaptureAfterTail(shotId: "shot_scale", tailDurationMs: 1_800))
        #expect(tracker.phase == .idle)
        #expect(tracker.activeShotId == nil)

        // Subsequent deadline expiry or duplicate drip callback is ignored.
        #expect(tracker.onTailDeadlineReached(nowMs: 43_000) == .ignore)
        #expect(tracker.onPostStopDripSettled(shotId: "shot_scale", settledAtMs: 37_000) == .ignore)
    }

    @Test("Scale post-stop drip timeout caps cleanly at 8000ms")
    func testDripTailCapsAtMaxTailMs() {
        var tracker = ShotCaptureSessionTracker(defaultTailMs: 2_500, maxTailMs: 8_000)

        _ = tracker.onShotStarted(shotId: "shot_cap", startedAtMs: 0)
        #expect(tracker.onShotEnded(shotId: "shot_cap", endedAtMs: 28_000, waitForDrip: true) == .enterTail(shotId: "shot_cap", deadlineMs: 36_000))
        #expect(tracker.onTailDeadlineReached(nowMs: 36_500) == .stopCaptureAfterTail(shotId: "shot_cap", tailDurationMs: 8_000))
        #expect(tracker.phase == .idle)
        #expect(tracker.onPostStopDripSettled(shotId: "shot_cap", settledAtMs: 37_000) == .ignore)
    }

    @Test("Cancel for backup restore clears active capturing and tail phases cleanly")
    func testCancelForBackupRestore() {
        var tracker = ShotCaptureSessionTracker()

        // Idle -> ignore
        #expect(tracker.cancelAllForBackupRestore() == .ignore)

        // Capturing -> cancelCapture
        _ = tracker.onShotStarted(shotId: "shot_live", startedAtMs: 1_000)
        #expect(tracker.cancelAllForBackupRestore() == .cancelCapture(shotId: "shot_live"))
        #expect(tracker.phase == .idle)
        #expect(tracker.activeShotId == nil)

        // Post-stop tail -> cancelCapture
        _ = tracker.onShotStarted(shotId: "shot_tail", startedAtMs: 2_000)
        _ = tracker.onShotEnded(shotId: "shot_tail", endedAtMs: 22_000, waitForDrip: true)
        #expect(tracker.cancelAllForBackupRestore() == .cancelCapture(shotId: "shot_tail"))
        #expect(tracker.phase == .idle)
        #expect(tracker.activeShotId == nil)
    }

    @Test("Duplicate, stale, missed-end, zero-tail, and invalid shotId edge cases are handled deterministically")
    func testEdgeCases() {
        var tracker = ShotCaptureSessionTracker(defaultTailMs: 2_500, maxTailMs: 8_000)

        // Invalid shot IDs are rejected safely.
        #expect(tracker.onShotStarted(shotId: "", startedAtMs: 100) == .ignore)
        #expect(tracker.handleShotStarted(shotId: "../bad", startedAtMs: 100).isEmpty)
        #expect(tracker.phase == .idle)

        // Duplicate start for same shotId is ignored.
        #expect(tracker.onShotStarted(shotId: "shot_a", startedAtMs: 1_000) == .startCapture(shotId: "shot_a", startedAtMs: 1_000))
        #expect(tracker.onShotStarted(shotId: "shot_a", startedAtMs: 1_500) == .ignore)
        #expect(tracker.handleShotStarted(shotId: "shot_a", startedAtMs: 1_600).isEmpty)

        // End / drip events for wrong shotId are ignored.
        #expect(tracker.onShotEnded(shotId: "shot_other", endedAtMs: 5_000, waitForDrip: false) == .ignore)
        #expect(tracker.onPostStopDripSettled(shotId: "shot_a", settledAtMs: 5_000) == .ignore)

        // New shot started while previous shot is still capturing (missed end event) stops previous immediately and starts next.
        #expect(tracker.handleShotStarted(shotId: "shot_b", startedAtMs: 8_000) == [
            .stopCaptureImmediately(shotId: "shot_a"),
            .startCapture(shotId: "shot_b", startedAtMs: 8_000),
        ])
        #expect(tracker.activeShotId == "shot_b")

        // Zero-tail tracker stops immediately upon onShotEnded.
        var zeroTail = ShotCaptureSessionTracker(defaultTailMs: 0, maxTailMs: 0)
        _ = zeroTail.onShotStarted(shotId: "shot_zero", startedAtMs: 100)
        #expect(zeroTail.onShotEnded(shotId: "shot_zero", endedAtMs: 5_000, waitForDrip: false) == .stopCaptureImmediately(shotId: "shot_zero"))
        #expect(zeroTail.phase == .idle)
    }
}
