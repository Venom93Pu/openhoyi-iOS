import Foundation
import Testing
@testable import HoyiPresentation
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("Wallpaper Config & 14-Clip Brew Audio Feedback Policies")
struct WallpaperAndAudioPolicyTests {
    // MARK: - Wallpaper policy

    @Test("pageBackgroundConfigParsesValidAndInvalidUuidsAndClampsStrength")
    func pageBackgroundConfigParsesValidAndInvalidUuidsAndClampsStrength() {
        let defaultConfig = PageBackgroundConfig.restore(nil)
        #expect(defaultConfig.choice == .solid)
        #expect(defaultConfig.strength == 20)
        #expect(defaultConfig.maskLevel == 80)
        #expect(defaultConfig.key == "solid|20")

        let invalidChoices = [
            "photo:../user.jpg",
            "photo:file://external",
            "not-a-choice",
            "photo:\\outside",
            "photo:12345678-1234-1234-1234-123456789ABC", // uppercase rejected
            "photo:12345678-1234-1234-1234-123456789ab",
            "photo:12345678-1234-1234-1234-123456789abc\n",
            "photo:",
        ]
        for bad in invalidChoices {
            #expect(PageBackgroundChoice.parse(bad) == .solid)
            #expect(PageBackgroundConfig.restore("\(bad)|24").choice == .solid)
        }

        let validUUID = "12345678-1234-1234-1234-123456789abc"
        let photoConfig = PageBackgroundConfig(choice: .photo(id: validUUID), strength: 24)
        #expect(photoConfig.key == "photo:\(validUUID)|24")
        #expect(photoConfig.maskLevel == 76)
        #expect(PageBackgroundConfig.restore(photoConfig.key) == photoConfig)

        // Strength clamps to 10...32 => maskLevel 68...90.
        let high = PageBackgroundConfig.restore("mist|100")
        #expect(high.choice == .mist)
        #expect(high.strength == 32)
        #expect(high.maskLevel == 68)

        let low = PageBackgroundConfig.restore("slate|-20")
        #expect(low.choice == .slate)
        #expect(low.strength == 10)
        #expect(low.maskLevel == 90)

        let malformedStrength = PageBackgroundConfig.restore("mist|not-a-number")
        #expect(malformedStrength.choice == .mist)
        #expect(malformedStrength.strength == 20)
        #expect(malformedStrength.maskLevel == 80)

        // Direct initializer also clamps strength and sanitizes invalid photo UUID.
        let direct = PageBackgroundConfig(choice: .photo(id: "INVALID"), strength: 99)
        #expect(direct.choice == .solid)
        #expect(direct.strength == 32)
        #expect(direct.maskLevel == 68)

        // Mist & Slate exact upstream gradient pairs and photo scrim alpha.
        let mistLight = PageBackgroundConfig.gradient(for: .mist, dark: false)
        let mistDark = PageBackgroundConfig.gradient(for: .mist, dark: true)
        let slateLight = PageBackgroundConfig.gradient(for: .slate, dark: false)
        let slateDark = PageBackgroundConfig.gradient(for: .slate, dark: true)

        #expect(mistLight?.start.rawValue == "#B5C9CC")
        #expect(mistLight?.end.rawValue == "#F8FCFC")
        #expect(mistDark?.start.rawValue == "#405E65")
        #expect(mistDark?.end.rawValue == "#182829")
        #expect(slateLight?.start.rawValue == "#C2C5D1")
        #expect(slateLight?.end.rawValue == "#F9F8FB")
        #expect(slateDark?.start.rawValue == "#5A5E71")
        #expect(slateDark?.end.rawValue == "#221F2D")
        #expect(PageBackgroundConfig.gradient(for: .solid, dark: false) == nil)
        #expect(PageBackgroundConfig.gradient(for: .photo(id: validUUID), dark: true) == nil)
        #expect(abs(PageBackgroundConfig.photoScrimAlpha - (96.0 / 255.0)) < 0.000_001)
    }

    @Test("extractionIslandColorsPreservesPhotoWallpaperAlphaBoost")
    func extractionIslandColorsPreservesPhotoWallpaperAlphaBoost() {
        let darkStudioPlain = ExtractionIslandColors.resolve(tone: .warn, studio: true, dark: true, photoWallpaper: false)
        let darkStudioPhoto = ExtractionIslandColors.resolve(tone: .warn, studio: true, dark: true, photoWallpaper: true)
        #expect(darkStudioPlain.fill.alpha == 0.90)
        #expect(darkStudioPhoto.fill.alpha == 0.93)
        #expect(darkStudioPhoto.popoverFill.hex.rawValue == "#1E1A18")
        #expect(darkStudioPhoto.popoverFill.alpha == 0.96)

        let lightStudioPlain = ExtractionIslandColors.resolve(tone: .cool, studio: true, dark: false, photoWallpaper: false)
        let lightStudioPhoto = ExtractionIslandColors.resolve(tone: .cool, studio: true, dark: false, photoWallpaper: true)
        #expect(lightStudioPlain.fill.alpha == 0.92)
        #expect(lightStudioPhoto.fill.alpha == 0.95)
    }

    // MARK: - 14-clip Brew Feedback Audio Policy

    private func makeTelemetry(
        slot: Int = 1,
        seconds: Int,
        water: Int,
        pressure: Int = 70,
        flow: Int = 20,
        statusBits: Int = 64
    ) -> ExtractionTelemetry {
        ExtractionTelemetry(
            slotOrPhase: slot,
            elapsedSeconds: seconds,
            pressureTenthsBar: pressure,
            totalWaterTenthsMl: water,
            brewTemperatureHundredthsC: 9_300,
            flowTenthsMlPerSecond: flow,
            statusBits: statusBits,
            manualStageRaw: 0,
            raw: ByteFrame([])
        )
    }

    @Test("brewFeedbackClipsMapDeterministicallyToAllFourteenBundledFiles")
    func brewFeedbackClipsMapDeterministicallyToAllFourteenBundledFiles() throws {
        var collectedPaths = Set<String>()
        var collectedNames = Set<String>()
        for variant in 0...3 {
            let low = BrewFeedbackClips.sequence(level: .lowFlow, variant: variant)
            #expect(low == ["brew-feedback/2.mp3", "brew-feedback/en_wow_\(variant + 1).m4a"])

            let bravo = BrewFeedbackClips.sequence(level: .bravo, variant: variant)
            #expect(bravo == ["brew-feedback/1.mp3", "brew-feedback/en_bravo_\(variant + 1).m4a"])

            let high = BrewFeedbackClips.sequence(level: .highFlow, variant: variant)
            #expect(high == ["brew-feedback/2.mp3", "brew-feedback/en_perfect_\(variant + 1).m4a"])

            collectedPaths.formUnion(low + bravo + high)
            collectedNames.formUnion(
                BrewFeedbackClips.fileNames(level: .lowFlow, variant: variant)
                    + BrewFeedbackClips.fileNames(level: .bravo, variant: variant)
                    + BrewFeedbackClips.fileNames(level: .highFlow, variant: variant)
            )
        }
        #expect(collectedPaths.count == 14)
        #expect(collectedNames.count == 14)

        let audioDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HoyiPresentationTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Sources/HoyiApp/Resources/brew-feedback", isDirectory: true)
        let bundled = Set(
            try FileManager.default.contentsOfDirectory(atPath: audioDir.path)
                .filter { $0.hasSuffix(".mp3") || $0.hasSuffix(".m4a") }
        )
        #expect(bundled == collectedNames)
    }

    @Test("brewFeedbackTrackerEnforcesExactFlowBoundaries")
    func brewFeedbackTrackerEnforcesExactFlowBoundaries() {
        // <= 1.5 -> lowFlow (15.0 / 10 = 1.5 exact)
        var low = BrewFeedbackTracker()
        low.begin(shotId: "low", slot: 1, preinfusionSeconds: 0)
        low.observe(shotId: "low", frame: makeTelemetry(seconds: 5, water: 100), atElapsedMs: 1_000)
        low.observe(shotId: "low", frame: makeTelemetry(seconds: 20, water: 250), atElapsedMs: 2_000)
        let lowResult = low.finish(shotId: "low", observedEnd: true)
        #expect(lowResult?.level == .lowFlow)
        #expect(lowResult?.flowHeuristic == 1.5)

        // 1.5 < r <= 2.2 -> bravo (15.1 / 10 = 1.51, and 22.0 / 10 = 2.2 exact)
        var bravoMid = BrewFeedbackTracker()
        bravoMid.begin(shotId: "mid", slot: 1, preinfusionSeconds: 0)
        bravoMid.observe(shotId: "mid", frame: makeTelemetry(seconds: 5, water: 100), atElapsedMs: 1_000)
        bravoMid.observe(shotId: "mid", frame: makeTelemetry(seconds: 20, water: 251), atElapsedMs: 2_000)
        #expect(bravoMid.finish(shotId: "mid", observedEnd: true)?.level == .bravo)

        var bravoTop = BrewFeedbackTracker()
        bravoTop.begin(shotId: "top", slot: 1, preinfusionSeconds: 0)
        bravoTop.observe(shotId: "top", frame: makeTelemetry(seconds: 5, water: 100), atElapsedMs: 1_000)
        bravoTop.observe(shotId: "top", frame: makeTelemetry(seconds: 20, water: 320), atElapsedMs: 2_000)
        let topResult = bravoTop.finish(shotId: "top", observedEnd: true)
        #expect(topResult?.level == .bravo)
        #expect(topResult?.flowHeuristic == 2.2)

        // > 2.2 -> highFlow (22.1 / 10 = 2.21)
        var high = BrewFeedbackTracker()
        high.begin(shotId: "high", slot: 1, preinfusionSeconds: 0)
        high.observe(shotId: "high", frame: makeTelemetry(seconds: 5, water: 100), atElapsedMs: 1_000)
        high.observe(shotId: "high", frame: makeTelemetry(seconds: 20, water: 321), atElapsedMs: 2_000)
        #expect(high.finish(shotId: "high", observedEnd: true)?.level == .highFlow)

        // Non-finite heuristics never fall through to .bravo or .highFlow.
        #expect(BrewFeedbackTracker.classify(flowHeuristic: .nan) == .lowFlow)
        #expect(BrewFeedbackTracker.classify(flowHeuristic: .infinity) == .lowFlow)
        #expect(BrewFeedbackTracker.classify(flowHeuristic: -.infinity) == .lowFlow)
    }

    @Test("brewFeedbackTrackerHandlesShortBeanSettledFallbackAndEndCount")
    func brewFeedbackTrackerHandlesShortBeanSettledFallbackAndEndCount() {
        // Without allowShortBeanSettled, <= 14s is suppressed.
        var rejected = BrewFeedbackTracker()
        rejected.begin(shotId: "short", slot: 6, preinfusionSeconds: 0)
        rejected.observe(shotId: "short", frame: makeTelemetry(slot: 6, seconds: 5, water: 60, pressure: 85, flow: 18), atElapsedMs: 1_000)
        rejected.observe(shotId: "short", frame: makeTelemetry(slot: 6, seconds: 14, water: 240, pressure: 85, flow: 18), atElapsedMs: 2_000)
        #expect(rejected.finish(shotId: "short", observedEnd: true, allowShortBeanSettled: false) == nil)

        // With allowShortBeanSettled, 12..14s yields completion feedback.
        for seconds in [12, 13, 14] {
            var tracker = BrewFeedbackTracker()
            tracker.begin(shotId: "short", slot: 6, preinfusionSeconds: 0)
            tracker.observe(shotId: "short", frame: makeTelemetry(slot: 6, seconds: 5, water: 60, pressure: 85, flow: 18), atElapsedMs: 1_000)
            tracker.observe(shotId: "short", frame: makeTelemetry(slot: 6, seconds: seconds, water: 240, pressure: 85, flow: 18), atElapsedMs: 2_000)
            let result = tracker.finish(shotId: "short", observedEnd: true, allowShortBeanSettled: true)
            #expect(result?.machineSeconds == seconds)
        }

        // Missing early snapshot (<10s) still falls back when allowShortBeanSettled == true.
        var fallbackNoEarly = BrewFeedbackTracker()
        fallbackNoEarly.begin(shotId: "late", slot: 1, preinfusionSeconds: 0)
        fallbackNoEarly.observe(shotId: "late", frame: makeTelemetry(seconds: 12, water: 300), atElapsedMs: 1_000)
        let fb = fallbackNoEarly.finish(shotId: "late", observedEnd: true, allowShortBeanSettled: true)
        #expect(fb?.earlyWaterTenthsMl == 0)
        #expect(fb?.flowHeuristic == 2.5)
        #expect(fb?.level == .highFlow)

        // End cup count preserves known zero and rejects stale readings (>1500ms).
        var counted = BrewFeedbackTracker()
        counted.begin(shotId: "cup", slot: 1, preinfusionSeconds: 0)
        counted.observe(shotId: "cup", frame: makeTelemetry(seconds: 5, water: 50), atElapsedMs: 1_000)
        counted.observe(shotId: "cup", frame: makeTelemetry(seconds: 30, water: 400), atElapsedMs: 2_000)
        counted.observeEndCupCount(shotId: "cup", cupCount: 128, atMs: 2_000, nowMs: 3_501)
        counted.observeEndCupCount(shotId: "cup", cupCount: 0, atMs: 2_000, nowMs: 3_500)
        counted.observeEndCupCount(shotId: "cup", cupCount: 129, atMs: 3_500, nowMs: 3_500)
        let zero = CompletionWeight(hundredthsGram: 0, source: .beverage)
        let result = counted.finish(shotId: "cup", observedEnd: true, completionWeight: zero)
        #expect(result?.endCupCount == 0)
        #expect(result?.completionWeight == zero)
        #expect(counted.finish(shotId: "cup", observedEnd: true) == nil)
    }

    @Test("brewFeedbackTrackerInvalidatesOnSlotChangeRegressionAndOutOfRange")
    func brewFeedbackTrackerInvalidatesOnSlotChangeRegressionAndOutOfRange() {
        // Slot change, elapsedSeconds regression, and totalWaterTenthsMl regression each invalidate the whole cup.
        let invalidMidFrames: [ExtractionTelemetry] = [
            makeTelemetry(slot: 2, seconds: 6, water: 60),
            makeTelemetry(slot: 1, seconds: 4, water: 60),
            makeTelemetry(slot: 1, seconds: 6, water: 49),
        ]
        for badFrame in invalidMidFrames {
            var tracker = BrewFeedbackTracker()
            tracker.begin(shotId: "cup", slot: 1, preinfusionSeconds: 0)
            tracker.observe(shotId: "cup", frame: makeTelemetry(seconds: 5, water: 50), atElapsedMs: 1_000)
            tracker.observe(shotId: "cup", frame: badFrame, atElapsedMs: 1_500)
            tracker.observe(shotId: "cup", frame: makeTelemetry(seconds: 30, water: 400), atElapsedMs: 2_000)
            #expect(tracker.finish(shotId: "cup", observedEnd: true) == nil)
        }

        // Out-of-range decoded telemetry fields invalidate the cup.
        let outOfRangeFrames: [ExtractionTelemetry] = [
            makeTelemetry(seconds: -1, water: 0),
            makeTelemetry(seconds: 65_536, water: 0),
            makeTelemetry(seconds: 5, water: -1),
            makeTelemetry(seconds: 5, water: 65_536),
            makeTelemetry(seconds: 5, water: 0, pressure: -1),
            makeTelemetry(seconds: 5, water: 0, pressure: 256),
            makeTelemetry(seconds: 5, water: 0, flow: -1),
            makeTelemetry(seconds: 5, water: 0, flow: 256),
            makeTelemetry(seconds: 5, water: 0, statusBits: -1),
            makeTelemetry(seconds: 5, water: 0, statusBits: 256),
        ]
        for badFrame in outOfRangeFrames {
            var tracker = BrewFeedbackTracker()
            tracker.begin(shotId: "cup", slot: 1, preinfusionSeconds: 0)
            tracker.observe(shotId: "cup", frame: badFrame, atElapsedMs: 1_000)
            tracker.observe(shotId: "cup", frame: makeTelemetry(seconds: 5, water: 0), atElapsedMs: 1_500)
            tracker.observe(shotId: "cup", frame: makeTelemetry(seconds: 30, water: 400), atElapsedMs: 2_000)
            #expect(tracker.finish(shotId: "cup", observedEnd: true) == nil)
        }

        // Stale shotId, negative/late/duplicate timestamps do not invalidate or overwrite fresh evidence.
        var healthy = BrewFeedbackTracker()
        healthy.begin(shotId: "cup", slot: 1, preinfusionSeconds: 0)
        healthy.observe(shotId: "cup", frame: makeTelemetry(seconds: 5, water: 50), atElapsedMs: 1_000)
        healthy.observe(shotId: "cup", frame: makeTelemetry(seconds: 10, water: 100), atElapsedMs: 2_000)
        healthy.observe(shotId: "other", frame: makeTelemetry(slot: 2, seconds: 0, water: 0), atElapsedMs: 5_000)
        healthy.observe(shotId: "cup", frame: makeTelemetry(seconds: 0, water: 0), atElapsedMs: -1)
        healthy.observe(shotId: "cup", frame: makeTelemetry(seconds: 0, water: 0), atElapsedMs: 1_500)
        healthy.observe(shotId: "cup", frame: makeTelemetry(seconds: 0, water: 0), atElapsedMs: 2_000)
        healthy.observe(shotId: "cup", frame: makeTelemetry(seconds: 30, water: 400), atElapsedMs: 3_000)
        #expect(healthy.finish(shotId: "cup", observedEnd: true)?.earlyWaterTenthsMl == 100)
    }

    @Test("brewFeedbackTrackerSlotThresholdsFreshProgressAndPreinfusionClamp")
    func brewFeedbackTrackerSlotThresholdsFreshProgressAndPreinfusionClamp() {
        // Manual slots 6/7 accept low physical pressure (pressure=1, flow=0); auto slot 1 requires >10 or >8.
        for slot in [1, 6, 7] {
            var tracker = BrewFeedbackTracker()
            tracker.begin(shotId: "cup", slot: slot, preinfusionSeconds: 0)
            tracker.observe(shotId: "cup", frame: makeTelemetry(slot: slot, seconds: 5, water: 0, pressure: 1, flow: 0), atElapsedMs: 1_000)
            tracker.observe(shotId: "cup", frame: makeTelemetry(slot: slot, seconds: 30, water: 400), atElapsedMs: 5_000)
            let result = tracker.finish(shotId: "cup", observedEnd: true)
            if slot == 1 {
                #expect(result == nil)
            } else {
                #expect(result != nil)
            }
        }

        // Auto slot exact non-exceeding boundary (pressure=10, flow=8) does not count as physical extraction.
        var autoBoundary = BrewFeedbackTracker()
        autoBoundary.begin(shotId: "cup", slot: 1, preinfusionSeconds: 0)
        autoBoundary.observe(shotId: "cup", frame: makeTelemetry(seconds: 5, water: 0, pressure: 10, flow: 8), atElapsedMs: 1_000)
        autoBoundary.observe(shotId: "cup", frame: makeTelemetry(seconds: 30, water: 400), atElapsedMs: 5_000)
        #expect(autoBoundary.finish(shotId: "cup", observedEnd: true) == nil)

        // Fresh progress fallback boundary: 2999ms gap qualifies, 3000ms gap does not.
        for gap: Int64 in [2_999, 3_000] {
            var tracker = BrewFeedbackTracker()
            tracker.begin(shotId: "cup", slot: 1, preinfusionSeconds: 0)
            tracker.observe(shotId: "cup", frame: makeTelemetry(seconds: 5, water: 0, pressure: 0, flow: 0), atElapsedMs: 1_000)
            tracker.observe(shotId: "cup", frame: makeTelemetry(seconds: 6, water: 1, pressure: 0, flow: 0), atElapsedMs: 1_000 + gap)
            tracker.observe(shotId: "cup", frame: makeTelemetry(seconds: 30, water: 400), atElapsedMs: 5_000)
            let result = tracker.finish(shotId: "cup", observedEnd: true)
            if gap < 3_000 {
                #expect(result != nil)
            } else {
                #expect(result == nil)
            }
        }

        // preinfusionSeconds > 0 subtracts from denominator and clamps floor to 1.
        var clamped = BrewFeedbackTracker()
        clamped.begin(shotId: "cup", slot: 1, preinfusionSeconds: 127)
        clamped.observe(shotId: "cup", frame: makeTelemetry(seconds: 5, water: 0), atElapsedMs: 1_000)
        clamped.observe(shotId: "cup", frame: makeTelemetry(seconds: 15, water: 22), atElapsedMs: 2_000)
        let clampedResult = clamped.finish(shotId: "cup", observedEnd: true)
        #expect(clampedResult?.preinfusionSeconds == 127)
        #expect(clampedResult?.flowHeuristic == 2.2)
        #expect(clampedResult?.level == .bravo)

        var normalPreinfusion = BrewFeedbackTracker()
        normalPreinfusion.begin(shotId: "cup", slot: 1, preinfusionSeconds: 5)
        normalPreinfusion.observe(shotId: "cup", frame: makeTelemetry(seconds: 5, water: 50), atElapsedMs: 1_000)
        normalPreinfusion.observe(shotId: "cup", frame: makeTelemetry(seconds: 10, water: 100), atElapsedMs: 1_500)
        normalPreinfusion.observe(shotId: "cup", frame: makeTelemetry(seconds: 30, water: 400), atElapsedMs: 2_500)
        let preinfusionResult = normalPreinfusion.finish(shotId: "cup", observedEnd: true)
        #expect(preinfusionResult?.preinfusionSeconds == 5)
        #expect(preinfusionResult?.flowHeuristic == 2.0)
        #expect(preinfusionResult?.level == .bravo)
    }

    @Test("brewFeedbackCompletionBlocksActiveAlarmAndNonObservedEnd")
    func brewFeedbackCompletionBlocksActiveAlarmAndNonObservedEnd() {
        #expect(BrewFeedbackCompletion.allowed(observedEnd: true, coffeeState: .ready, alarmBits: 0, stopReason: nil) == true)
        #expect(BrewFeedbackCompletion.allowed(observedEnd: true, coffeeState: .ready, alarmBits: 0, stopReason: .manual) == true)
        #expect(BrewFeedbackCompletion.allowed(observedEnd: true, coffeeState: .ready, alarmBits: 0, stopReason: .targetWeight) == true)

        // Blocked on non-observed end, non-ready state, nil/nonzero alarm, or safety stop reasons.
        #expect(BrewFeedbackCompletion.allowed(observedEnd: false, coffeeState: .ready, alarmBits: 0, stopReason: nil) == false)
        #expect(BrewFeedbackCompletion.allowed(observedEnd: true, coffeeState: .ready, alarmBits: 1, stopReason: nil) == false)
        #expect(BrewFeedbackCompletion.allowed(observedEnd: true, coffeeState: .ready, alarmBits: 0x4000, stopReason: nil) == false)
        #expect(BrewFeedbackCompletion.allowed(observedEnd: true, coffeeState: .ready, alarmBits: nil, stopReason: nil) == false)
        #expect(BrewFeedbackCompletion.allowed(observedEnd: true, coffeeState: .disconnected, alarmBits: 0, stopReason: nil) == false)
        #expect(BrewFeedbackCompletion.allowed(observedEnd: true, coffeeState: .ready, alarmBits: 0, stopReason: .scaleUnavailable) == false)
        #expect(BrewFeedbackCompletion.allowed(observedEnd: true, coffeeState: .ready, alarmBits: 0, stopReason: .tareUnconfirmed) == false)
        #expect(BrewFeedbackCompletion.allowed(observedEnd: true, coffeeState: .ready, alarmBits: 0, stopReason: .startConditionsChanged) == false)
    }
}
