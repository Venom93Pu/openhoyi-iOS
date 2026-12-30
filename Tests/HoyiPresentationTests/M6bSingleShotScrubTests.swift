import Foundation
import Testing
@testable import HoyiData
@testable import HoyiPresentation

@Suite("M6b Single-Shot Historical Curve Scrubbing Projection")
struct M6bSingleShotScrubTests {
    private func makePoint(
        elapsedMs: Int64,
        pressureTenthsBar: Int = 90,
        machineFlowTenthsMlPerSecond: Int = 20,
        waterTenthsMl: Int = 350,
        temperatureHundredthsC: Int = 9300,
        weightHundredthsGram: Int? = 2400,
        scaleFlowHundredths: Int? = 180,
        brewing: Bool? = true,
        statusBits: Int? = 0x40,
        beverageHundredthsGram: Int? = nil,
        beverageSource: BeverageWeightSource? = nil,
        beverageSegmentId: Int? = nil,
        brewCompensationTenthsC: Int? = nil,
        leverOpeningPercent: Int? = nil
    ) -> ShotPoint {
        ShotPoint(
            elapsedMs: elapsedMs,
            pressureTenthsBar: pressureTenthsBar,
            machineFlowTenthsMlPerSecond: machineFlowTenthsMlPerSecond,
            waterTenthsMl: waterTenthsMl,
            temperatureHundredthsC: temperatureHundredthsC,
            weightHundredthsGram: weightHundredthsGram,
            scaleFlowHundredths: scaleFlowHundredths,
            brewing: brewing,
            statusBits: statusBits,
            beverageHundredthsGram: beverageHundredthsGram,
            beverageSource: beverageSource,
            beverageSegmentId: beverageSegmentId,
            brewCompensationTenthsC: brewCompensationTenthsC,
            leverOpeningPercent: leverOpeningPercent
        )
    }

    // MARK: - Nearest-Point Snapping (Zero Interpolation)

    @Test("snapsToNearestObservedPointWithoutInterpolation")
    func snapsToNearestObservedPointWithoutInterpolation() {
        let points = [
            makePoint(elapsedMs: 0, pressureTenthsBar: 20, waterTenthsMl: 0, temperatureHundredthsC: 9200),
            makePoint(elapsedMs: 1_000, pressureTenthsBar: 85, waterTenthsMl: 80, temperatureHundredthsC: 9310),
            makePoint(elapsedMs: 3_000, pressureTenthsBar: 112, waterTenthsMl: 210, temperatureHundredthsC: 9340),
            makePoint(elapsedMs: 6_000, pressureTenthsBar: 60, waterTenthsMl: 420, temperatureHundredthsC: 9290),
        ]
        let visible: Set<LiveChartMetric> = [.pressure, .water, .temperature]

        // Exact hit
        let exact = SingleShotScrubProjection.snap(
            rawTimeMs: 3_000,
            in: points,
            visibleMetrics: visible,
            leverAvailable: false
        )
        #expect(exact?.pointIndex == 2)
        #expect(exact?.timeMs == 3_000)
        #expect(exact?.pressureBar == 11.2)
        #expect(exact?.waterMl == 21.0)
        #expect(exact?.temperatureC == 93.40)

        // Between 1000ms and 3000ms, closer to 1000ms -> snaps to index 1 (never interpolates 8.5..11.2)
        let closerEarly = SingleShotScrubProjection.snap(
            rawTimeMs: 1_800,
            in: points,
            visibleMetrics: visible,
            leverAvailable: false
        )
        #expect(closerEarly?.pointIndex == 1)
        #expect(closerEarly?.timeMs == 1_000)
        #expect(closerEarly?.pressureBar == 8.5)

        // Exact midpoint tie (2000ms between 1000ms and 3000ms) -> deterministic earlier observation
        let tie = SingleShotScrubProjection.snap(
            rawTimeMs: 2_000,
            in: points,
            visibleMetrics: visible,
            leverAvailable: false
        )
        #expect(tie?.pointIndex == 1)
        #expect(tie?.timeMs == 1_000)

        // Closer to 3000ms -> snaps to index 2
        let closerLate = SingleShotScrubProjection.snap(
            rawTimeMs: 2_100,
            in: points,
            visibleMetrics: visible,
            leverAvailable: false
        )
        #expect(closerLate?.pointIndex == 2)
        #expect(closerLate?.timeMs == 3_000)

        // Out-of-bounds timestamps clamp cleanly to first / last observation
        let beforeStart = SingleShotScrubProjection.snap(
            rawTimeMs: -500,
            in: points,
            visibleMetrics: visible,
            leverAvailable: false
        )
        #expect(beforeStart?.pointIndex == 0)
        #expect(beforeStart?.timeMs == 0)
        #expect(beforeStart?.xFraction == 0.0)

        let afterEnd = SingleShotScrubProjection.snap(
            rawTimeMs: 99_000,
            in: points,
            visibleMetrics: visible,
            leverAvailable: false
        )
        #expect(afterEnd?.pointIndex == 3)
        #expect(afterEnd?.timeMs == 6_000)
        #expect(afterEnd?.xFraction == 1.0)
    }

    // MARK: - 100% Raw Unsmoothed Preservation (Independent of 1€ Filter)

    @Test("preservesRawSpikeValuesIndependentlyOfOneEuroDisplaySmoothing")
    func preservesRawSpikeValuesIndependentlyOfOneEuroDisplaySmoothing() {
        // Construct a series with a sharp single-point pressure & scale-flow spike that static 1€/Hampel smoothing suppresses.
        let points = [
            makePoint(elapsedMs: 0, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, temperatureHundredthsC: 9300, weightHundredthsGram: 100, scaleFlowHundredths: 150, brewCompensationTenthsC: -10),
            makePoint(elapsedMs: 200, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, temperatureHundredthsC: 9300, weightHundredthsGram: 130, scaleFlowHundredths: 150, brewCompensationTenthsC: -10),
            makePoint(elapsedMs: 400, pressureTenthsBar: 138, machineFlowTenthsMlPerSecond: 46, temperatureHundredthsC: 9415, weightHundredthsGram: 160, scaleFlowHundredths: 425, brewCompensationTenthsC: -10),
            makePoint(elapsedMs: 600, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, temperatureHundredthsC: 9300, weightHundredthsGram: 190, scaleFlowHundredths: 150, brewCompensationTenthsC: -10),
            makePoint(elapsedMs: 800, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, temperatureHundredthsC: 9300, weightHundredthsGram: 220, scaleFlowHundredths: 150, brewCompensationTenthsC: -10),
        ]

        // Confirm OneEuroChartDisplaySmoother actually modifies the static display segment at the spike
        let smoother = OneEuroChartDisplaySmoother()
        let rawPressureSegment: [ChartValue] = points.map { point in
            ChartValue(elapsedMs: point.elapsedMs, value: Double(point.pressureTenthsBar) / 10.0)
        }
        let smoothedSegment = smoother.smoothStaticSegment(rawPressureSegment, metric: .pressure, decimate: false)
        let smoothedSpike = smoothedSegment.first { $0.elapsedMs == 400 }?.value
        #expect(smoothedSpike != nil)
        #expect(abs((smoothedSpike ?? 0) - 13.8) > 0.5)

        // SingleShotScrubProjection MUST return exact 100% raw unsmoothed observations
        let visible: Set<LiveChartMetric> = [.pressure, .waterFlow, .flow, .temperature, .water]
        let snap = SingleShotScrubProjection.snap(
            rawTimeMs: 410,
            in: points,
            visibleMetrics: visible,
            leverAvailable: false
        )
        #expect(snap?.pointIndex == 2)
        #expect(snap?.timeMs == 400)
        #expect(snap?.pressureBar == 13.8)
        #expect(snap?.waterFlowMlPerSec == 4.6)
        #expect(snap?.cupFlowGramsPerSec == 4.25)
        // Raw compensated temperature: 94.15 - (-1.0) = 95.15°C (matches BrewTemperaturePolicy, zero smoothing)
        #expect(snap?.temperatureC == 95.15)
        #expect(snap?.waterMl == 35.0)
    }

    @Test("cupFlowFallbackUsesRawDerivativeWithoutCrossingBeverageSegmentBoundary")
    func cupFlowFallbackUsesRawDerivativeWithoutCrossingBeverageSegmentBoundary() {
        // When scaleFlowHundredths is nil, raw CupFlowProjection fallback works within a segment
        // and strictly refuses to derive flow across a beverageSegmentId break.
        let points = [
            makePoint(elapsedMs: 0, weightHundredthsGram: 0, scaleFlowHundredths: nil, beverageHundredthsGram: 0, beverageSource: .confirmed, beverageSegmentId: 0),
            makePoint(elapsedMs: 1_000, weightHundredthsGram: 200, scaleFlowHundredths: nil, beverageHundredthsGram: 200, beverageSource: .confirmed, beverageSegmentId: 0),
            // New segment starts at 1_500ms with only 1 sample so far
            makePoint(elapsedMs: 1_500, weightHundredthsGram: 250, scaleFlowHundredths: nil, beverageHundredthsGram: 50, beverageSource: .estimated, beverageSegmentId: 1),
        ]

        let inSeg0 = SingleShotScrubProjection.snap(
            rawTimeMs: 1_000,
            in: points,
            visibleMetrics: [.flow],
            leverAvailable: false
        )
        #expect(inSeg0?.cupFlowGramsPerSec == 2.0)

        let seg1Start = SingleShotScrubProjection.snap(
            rawTimeMs: 1_500,
            in: points,
            visibleMetrics: [.flow],
            leverAvailable: false
        )
        #expect(seg1Start?.cupFlowGramsPerSec == nil)
    }

    // MARK: - Beverage Provenance (.confirmed / .estimated / .rawScaleFallback / .none)

    @Test("resolvesHonestBeverageProvenanceAndNeverInterpolatesAcrossSegmentBreaks")
    func resolvesHonestBeverageProvenanceAndNeverInterpolatesAcrossSegmentBreaks() throws {
        let points = [
            makePoint(
                elapsedMs: 1_000,
                weightHundredthsGram: 12_500,
                beverageHundredthsGram: 1_840,
                beverageSource: .confirmed,
                beverageSegmentId: 0
            ),
            makePoint(
                elapsedMs: 2_000,
                weightHundredthsGram: 13_100,
                beverageHundredthsGram: 2_410,
                beverageSource: .estimated,
                beverageSegmentId: 1
            ),
            // Segment break / missing beverage sidecar -> honest raw scale fallback, never interpolated from neighbor
            makePoint(
                elapsedMs: 3_000,
                weightHundredthsGram: 14_250,
                beverageHundredthsGram: nil,
                beverageSource: nil,
                beverageSegmentId: nil
            ),
            // No scale connected at all
            makePoint(
                elapsedMs: 4_000,
                weightHundredthsGram: nil,
                beverageHundredthsGram: nil,
                beverageSource: nil,
                beverageSegmentId: nil
            ),
        ]

        let visible: Set<LiveChartMetric> = [.pressure, .yield]

        let confirmed = SingleShotScrubProjection.snap(rawTimeMs: 1_000, in: points, visibleMetrics: visible, leverAvailable: false)
        #expect(confirmed?.yieldGrams == 18.40)
        #expect(confirmed?.beverageProvenance == .confirmed)

        let estimated = SingleShotScrubProjection.snap(rawTimeMs: 2_000, in: points, visibleMetrics: visible, leverAvailable: false)
        #expect(estimated?.yieldGrams == 24.10)
        #expect(estimated?.beverageProvenance == .estimated)

        let fallback = SingleShotScrubProjection.snap(rawTimeMs: 3_000, in: points, visibleMetrics: visible, leverAvailable: false)
        #expect(fallback?.yieldGrams == 142.50)
        #expect(fallback?.beverageProvenance == .rawScaleFallback)

        let missing = try #require(SingleShotScrubProjection.snap(rawTimeMs: 4_000, in: points, visibleMetrics: visible, leverAvailable: false))
        #expect(missing.yieldGrams == nil)
        #expect(missing.beverageProvenance == SingleShotBeverageProvenance.none)

        // When yield/weight metric is hidden, yieldGrams is nil and provenance is .none
        let hiddenYield = try #require(SingleShotScrubProjection.snap(rawTimeMs: 1_000, in: points, visibleMetrics: [.pressure], leverAvailable: false))
        #expect(hiddenYield.yieldGrams == nil)
        #expect(hiddenYield.beverageProvenance == SingleShotBeverageProvenance.none)
    }

    // MARK: - Left-Lever Opening & Visibility / Non-Brewing Rules

    @Test("includesLeverOpeningOnlyWhenLeverAvailableAndVisible")
    func includesLeverOpeningOnlyWhenLeverAvailableAndVisible() {
        let points = [
            makePoint(elapsedMs: 1_000, brewing: true, leverOpeningPercent: 72),
            makePoint(elapsedMs: 2_000, brewing: false, statusBits: 0x00, leverOpeningPercent: 50),
        ]
        let allVisible: Set<LiveChartMetric> = [.pressure, .waterFlow, .flow, .leverOpening]

        // leverAvailable == false -> always excluded even when metric is in visibleMetrics
        let unavailable = SingleShotScrubProjection.snap(
            rawTimeMs: 1_000,
            in: points,
            visibleMetrics: allVisible,
            leverAvailable: false
        )
        #expect(unavailable?.leverOpeningPercent == nil)

        // leverAvailable == true && visible -> exact raw integer percent
        let available = SingleShotScrubProjection.snap(
            rawTimeMs: 1_000,
            in: points,
            visibleMetrics: allVisible,
            leverAvailable: true
        )
        #expect(available?.leverOpeningPercent == 72)

        // leverAvailable == true but user hid .leverOpening -> nil
        let hidden = SingleShotScrubProjection.snap(
            rawTimeMs: 1_000,
            in: points,
            visibleMetrics: [.pressure],
            leverAvailable: true
        )
        #expect(hidden?.leverOpeningPercent == nil)

        // Non-brewing packet without 0x20 wait bit hides pressure, flow, and lever opening
        let paused = SingleShotScrubProjection.snap(
            rawTimeMs: 2_000,
            in: points,
            visibleMetrics: allVisible,
            leverAvailable: true
        )
        #expect(paused?.pressureBar == nil)
        #expect(paused?.waterFlowMlPerSec == nil)
        #expect(paused?.cupFlowGramsPerSec == nil)
        #expect(paused?.leverOpeningPercent == nil)
    }

    // MARK: - Empty & Single-Point Edge Cases

    @Test("handlesEmptyAndSinglePointTimelinesSafely")
    func handlesEmptyAndSinglePointTimelinesSafely() {
        let empty = SingleShotScrubProjection.snap(
            rawTimeMs: 1_000,
            in: [],
            visibleMetrics: [.pressure],
            leverAvailable: false
        )
        #expect(empty == nil)

        let single = [
            makePoint(elapsedMs: 2_500, pressureTenthsBar: 75, temperatureHundredthsC: 9250),
        ]
        let snap = SingleShotScrubProjection.snap(
            rawTimeMs: 0,
            in: single,
            visibleMetrics: [.pressure, .temperature],
            leverAvailable: false
        )
        #expect(snap?.pointIndex == 0)
        #expect(snap?.timeMs == 2_500)
        #expect(snap?.pressureBar == 7.5)
        #expect(snap?.temperatureC == 92.50)
        #expect(snap?.xFraction == 0.0)
        #expect(snap?.xFraction.isFinite == true)

        // Explicit chart axis bounds align xFraction with padded axis timeEndMs
        let padded = SingleShotScrubProjection.snap(
            rawTimeMs: 2_500,
            in: single,
            visibleMetrics: [.pressure],
            leverAvailable: false,
            timeStartMs: 0,
            timeEndMs: 10_000
        )
        #expect(padded?.xFraction == 0.25)
    }

    // MARK: - Tooltip Left/Right Clamping Math

    @Test("tooltipFrameOriginXFlipsLeftRightAndClampsStrictlyInsidePlotBounds")
    func tooltipFrameOriginXFlipsLeftRightAndClampsStrictlyInsidePlotBounds() {
        let plotLeft = 40.0
        let plotRight = 340.0
        let cardWidth = 140.0
        let gap = 10.0

        // Left half of plot -> places card to the right of crosshair
        let leftSideOrigin = SingleShotScrubProjection.tooltipFrameOriginX(
            crosshairX: 80.0,
            plotLeft: plotLeft,
            plotRight: plotRight,
            cardWidth: cardWidth,
            gap: gap
        )
        #expect(leftSideOrigin == 90.0)
        #expect(leftSideOrigin >= plotLeft)
        #expect(leftSideOrigin + cardWidth <= plotRight)

        // Right half of plot -> flips cleanly to the left of crosshair
        let rightSideOrigin = SingleShotScrubProjection.tooltipFrameOriginX(
            crosshairX: 260.0,
            plotLeft: plotLeft,
            plotRight: plotRight,
            cardWidth: cardWidth,
            gap: gap
        )
        #expect(rightSideOrigin == 110.0)
        #expect(rightSideOrigin >= plotLeft)
        #expect(rightSideOrigin + cardWidth <= plotRight)

        // Extreme left edge -> remains clamped inside [plotLeft, plotRight - cardWidth]
        let extremeLeft = SingleShotScrubProjection.tooltipFrameOriginX(
            crosshairX: 40.0,
            plotLeft: plotLeft,
            plotRight: plotRight,
            cardWidth: cardWidth,
            gap: gap
        )
        #expect(extremeLeft == 50.0)
        #expect(extremeLeft >= plotLeft)
        #expect(extremeLeft + cardWidth <= plotRight)

        // Extreme right edge -> remains clamped inside [plotLeft, plotRight - cardWidth]
        let extremeRight = SingleShotScrubProjection.tooltipFrameOriginX(
            crosshairX: 340.0,
            plotLeft: plotLeft,
            plotRight: plotRight,
            cardWidth: cardWidth,
            gap: gap
        )
        #expect(extremeRight == 190.0)
        #expect(extremeRight >= plotLeft)
        #expect(extremeRight + cardWidth <= plotRight)

        // Tight plot where card fits inside plot but neither side of center crosshair has room
        let tight = SingleShotScrubProjection.tooltipFrameOriginX(
            crosshairX: 135.0,
            plotLeft: 40.0,
            plotRight: 240.0,
            cardWidth: 160.0,
            gap: 10.0
        )
        #expect(tight >= 40.0)
        #expect(tight + 160.0 <= 240.0)

        // Degenerate narrow plot smaller than cardWidth pins safely to plotLeft
        let degenerate = SingleShotScrubProjection.tooltipFrameOriginX(
            crosshairX: 60.0,
            plotLeft: 40.0,
            plotRight: 100.0,
            cardWidth: 140.0,
            gap: 10.0
        )
        #expect(degenerate == 40.0)
    }
}
