import Foundation
import Testing
@testable import HoyiPresentation
import HoyiData

@Suite("M7 GhostShotProjection & ShotPhysicsSummaryCardModel")
struct GhostShotProjectionTests {

    // MARK: - 1. Recommendation Precedence & Filtering

    @Test("pinnedShotOverridesAutoRecommendationAndSkipsInvalidEntries")
    func pinnedShotOverridesAutoRecommendationAndSkipsInvalidEntries() throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let candidates: [GhostShotCandidate] = [
            GhostShotCandidate(
                shotId: "shot-old-5star",
                curveId: "factory-v3-001",
                curveName: "Classic 9bar",
                beanId: "bean-a",
                beanName: "Ethiopia",
                startedAtMs: nowMs - 120_000,
                elapsedMs: 29_000,
                rating: 5,
                status: .ended,
                hasSamples: true
            ),
            GhostShotCandidate(
                shotId: "shot-new-5star",
                curveId: "factory-v3-001",
                curveName: "Classic 9bar",
                beanId: "bean-a",
                beanName: "Ethiopia",
                startedAtMs: nowMs - 60_000,
                elapsedMs: 31_000,
                rating: 5,
                status: .ended,
                hasSamples: true
            ),
            GhostShotCandidate(
                shotId: "shot-pinned-3star",
                curveId: "factory-v3-002",
                curveName: "Slayer",
                beanId: "bean-b",
                beanName: "Colombia",
                startedAtMs: nowMs - 30_000,
                elapsedMs: 34_000,
                rating: 3,
                status: .ended,
                hasSamples: true
            ),
            GhostShotCandidate(
                shotId: "shot-empty-5star",
                curveId: "factory-v3-001",
                curveName: "Classic 9bar",
                beanId: "bean-a",
                beanName: "Ethiopia",
                startedAtMs: nowMs - 10_000,
                elapsedMs: nil,
                rating: 5,
                status: .ended,
                hasSamples: false
            ),
            GhostShotCandidate(
                shotId: "shot-not-started",
                curveId: "factory-v3-001",
                curveName: "Classic 9bar",
                beanId: "bean-a",
                beanName: "Ethiopia",
                startedAtMs: nowMs - 5_000,
                elapsedMs: nil,
                rating: 5,
                status: .notStarted,
                hasSamples: true
            ),
        ]

        // 1. Auto-recommend picks most recent 5-star ended shot WITH samples for active default bean + active curve
        let auto = try #require(
            GhostShotProjection.recommend(
                candidates: candidates,
                activeCurveId: "factory-v3-001",
                defaultBeanId: "bean-a",
                pinnedShotId: nil
            )
        )
        #expect(auto.candidate.shotId == "shot-new-5star")
        #expect(auto.isPinned == false)
        #expect(auto.matchTier == .beanAndCurveRating5)

        // 2. Manual pin takes strict precedence even if rating != 5 or different curve
        let pinned = try #require(
            GhostShotProjection.recommend(
                candidates: candidates,
                activeCurveId: "factory-v3-001",
                defaultBeanId: "bean-a",
                pinnedShotId: "shot-pinned-3star"
            )
        )
        #expect(pinned.candidate.shotId == "shot-pinned-3star")
        #expect(pinned.isPinned == true)
        #expect(pinned.matchTier == .pinned)

        // 3. Cross-bean mismatch does NOT silently borrow another bean's 5-star shot
        let noMatch = GhostShotProjection.recommend(
            candidates: candidates,
            activeCurveId: "factory-v3-001",
            defaultBeanId: "bean-c-other",
            pinnedShotId: nil
        )
        #expect(noMatch == nil)

        // 4. Without default bean configured, narrows cleanly to active curve's latest 5-star
        let curveOnly = try #require(
            GhostShotProjection.recommend(
                candidates: candidates,
                activeCurveId: "factory-v3-001",
                defaultBeanId: nil,
                pinnedShotId: nil
            )
        )
        #expect(curveOnly.candidate.shotId == "shot-new-5star")
        #expect(curveOnly.matchTier == .curveRating5)
    }

    // MARK: - 2. Elapsed-Time Track Projection, Zero Cross-Segment Interpolation & No Scale Fabrication

    @Test("ghostTrackNeverInterpolatesAcrossBeverageSegmentsOrFabricatesScaleYield")
    func ghostTrackNeverInterpolatesAcrossBeverageSegmentsOrFabricatesScaleYield() throws {
        // Case A: Scale-less shot -> pressure & waterFlow projected, yield & cup flow strictly empty
        let noScalePoints: [ShotPoint] = (0..<10).map { i in
            ShotPoint(
                elapsedMs: Int64(i) * 500,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: i * 10,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: nil,
                brewing: true
            )
        }
        let noScaleTrack = GhostShotProjection.project(
            shotId: "shot-noscale",
            title: "No Scale",
            isPinned: true,
            points: noScalePoints
        )
        #expect(!noScaleTrack.segments(for: .pressure).isEmpty)
        #expect(!noScaleTrack.segments(for: .waterFlow).isEmpty)
        #expect(noScaleTrack.segments(for: .yield).isEmpty)
        #expect(noScaleTrack.segments(for: .flow).isEmpty)
        #expect(noScaleTrack.durationSeconds == 4.5)

        // Case B: Shot with beverageSegmentId change 0 -> 1 MUST split yield into 2 disjoint segments
        let segmentedPoints: [ShotPoint] = [
            ShotPoint(elapsedMs: 0, pressureTenthsBar: 40, machineFlowTenthsMlPerSecond: 15, waterTenthsMl: 0, temperatureHundredthsC: 9300, weightHundredthsGram: 0, brewing: true, beverageHundredthsGram: 0, beverageSource: .estimated, beverageSegmentId: 0),
            ShotPoint(elapsedMs: 1_000, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, waterTenthsMl: 20, temperatureHundredthsC: 9300, weightHundredthsGram: 300, brewing: true, beverageHundredthsGram: 300, beverageSource: .estimated, beverageSegmentId: 0),
            ShotPoint(elapsedMs: 2_000, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, waterTenthsMl: 40, temperatureHundredthsC: 9300, weightHundredthsGram: 100, brewing: true, beverageHundredthsGram: 100, beverageSource: .confirmed, beverageSegmentId: 1),
            ShotPoint(elapsedMs: 3_000, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, waterTenthsMl: 60, temperatureHundredthsC: 9300, weightHundredthsGram: 500, brewing: true, beverageHundredthsGram: 500, beverageSource: .confirmed, beverageSegmentId: 1),
        ]
        let segmentedTrack = GhostShotProjection.project(
            shotId: "shot-seg",
            title: "Segmented",
            isPinned: false,
            matchTier: .beanAndCurveRating5,
            points: segmentedPoints,
            smoothingPolicy: RawChartDisplaySmoother()
        )
        let yieldSegments = segmentedTrack.segments(for: .yield)
        #expect(yieldSegments.count == 2)
        #expect(yieldSegments[0].map(\.elapsedMs) == [0, 1_000])
        #expect(yieldSegments[1].map(\.elapsedMs) == [2_000, 3_000])
    }

    // MARK: - 3. Physics Summary Card Model (Honest Em-Dash Without Scale + Scrub Readout)

    @Test("physicsSummaryCardDisplaysEmDashWithoutScaleAndSupportsZeroInterpolationScrub")
    func physicsSummaryCardDisplaysEmDashWithoutScaleAndSupportsZeroInterpolationScrub() throws {
        let points: [ShotPoint] = (0..<25).map { i in
            ShotPoint(
                elapsedMs: Int64(i) * 200,
                pressureTenthsBar: i < 5 ? 10 : 90, // First 5 points below effective zone
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: i * 4,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: nil, // No scale
                brewing: true
            )
        }
        let analysis = ShotPhysicsDiagnostics.analyze(points: points)
        let card = ShotPhysicsSummaryCardModel.build(analysis: analysis, localeIsZh: true)

        #expect(card.hasScaleEvidence == false)
        #expect(card.hasEffectiveData == true)
        #expect(card.overlay.hasDiagnosticCurves == true)

        let firstDripTile = try #require(card.tiles.first(where: { $0.id == "first_drip" }))
        let retentionTile = try #require(card.tiles.first(where: { $0.id == "retention_trend" }))
        let resistanceTile = try #require(card.tiles.first(where: { $0.id == "mean_resistance" }))
        #expect(firstDripTile.valueText == ShotPhysicsSummaryCardModel.missingPlaceholder)
        #expect(retentionTile.valueText == ShotPhysicsSummaryCardModel.missingPlaceholder)
        #expect(resistanceTile.valueText != ShotPhysicsSummaryCardModel.missingPlaceholder)

        // Scrub snaps to observed sample without fabricating values outside effective zone
        let earlyScrub = try #require(card.overlay.scrubReadout(near: 190))
        #expect(earlyScrub.elapsedMs == 200)
        #expect(earlyScrub.inEffectiveZone == false)
        #expect(earlyScrub.puckResistanceBarPerMlS == nil)

        let midScrub = try #require(card.overlay.scrubReadout(near: 2_980))
        #expect(midScrub.elapsedMs == 3_000)
        #expect(midScrub.inEffectiveZone == true)
        #expect(midScrub.puckResistanceBarPerMlS != nil)
    }
}
