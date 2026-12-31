import HoyiPresentation
import HoyiProtocol
import Testing

@Suite("CurveStageSplinePlanner Tests")
struct CurveStageSplinePlannerTests {
    @Test("Pure pressure curve produces 1 run, 0 bridges, and strictly monotone segments without overshoot")
    func purePressureCurveIsMonotoneAndSingleRun() {
        let stages = [
            CurveStageSegment(startX: 0.0, endX: 0.25, normalizedY: 0.25, isFlow: false),
            CurveStageSegment(startX: 0.25, endX: 0.70, normalizedY: 0.75, isFlow: false),
            CurveStageSegment(startX: 0.70, endX: 1.0, normalizedY: 0.45, isFlow: false),
        ]

        let plan = CurveStageSplinePlanner.plan(
            stages: stages,
            plotMinX: 42,
            plotWidth: 260,
            plotMinY: 8,
            plotHeight: 120
        )

        #expect(plan.runs.count == 1)
        #expect(plan.bridges.isEmpty)
        #expect(plan.hasPressure)
        #expect(!plan.hasFlow)
        #expect(!plan.isHybrid)

        let run = plan.runs[0]
        #expect(!run.isFlow)
        #expect(run.cubics.count == 5)

        for seg in run.cubics {
            let minY = min(seg.start.y, seg.end.y) - 1e-9
            let maxY = max(seg.start.y, seg.end.y) + 1e-9
            let ascending = seg.end.y >= seg.start.y
            var prevY = seg.start.y
            for step in 0...25 {
                let sample = seg.evaluate(at: Double(step) / 25.0)
                #expect(sample.x.isFinite && sample.y.isFinite)
                #expect(sample.y >= minY && sample.y <= maxY)
                if ascending {
                    #expect(sample.y >= prevY - 1e-9)
                } else {
                    #expect(sample.y <= prevY + 1e-9)
                }
                prevY = sample.y
            }
        }
    }

    @Test("Pure flow curve produces 1 flow run and 0 bridges")
    func pureFlowCurveIsSingleFlowRun() {
        let stages = [
            CurveStageSegment(startX: 0.0, endX: 0.4, normalizedY: 0.35, isFlow: true),
            CurveStageSegment(startX: 0.4, endX: 1.0, normalizedY: 0.55, isFlow: true),
        ]

        let plan = CurveStageSplinePlanner.plan(
            stages: stages,
            plotMinX: 10,
            plotWidth: 200,
            plotMinY: 4,
            plotHeight: 80
        )

        #expect(plan.runs.count == 1)
        #expect(plan.bridges.isEmpty)
        #expect(plan.hasFlow)
        #expect(!plan.hasPressure)
        #expect(!plan.isHybrid)
        #expect(plan.runs[0].isFlow)
        #expect(!plan.runs[0].cubics.isEmpty)
    }

    @Test("Hybrid pressure->flow->pressure curve produces 3 runs and 2 C1-continuous bridges with exact midpoint handoffs")
    func hybridPressureFlowPressureCurveProducesBridges() {
        let stages = [
            CurveStageSegment(startX: 0.0, endX: 0.3, normalizedY: 0.25, isFlow: false),
            CurveStageSegment(startX: 0.3, endX: 0.7, normalizedY: 0.65, isFlow: true),
            CurveStageSegment(startX: 0.7, endX: 1.0, normalizedY: 0.40, isFlow: false),
        ]

        let plan = CurveStageSplinePlanner.plan(
            stages: stages,
            plotMinX: 42,
            plotWidth: 240,
            plotMinY: 18,
            plotHeight: 110
        )

        #expect(plan.runs.count == 3)
        #expect(plan.bridges.count == 2)
        #expect(plan.hasPressure)
        #expect(plan.hasFlow)
        #expect(plan.isHybrid)

        #expect(!plan.runs[0].isFlow)
        #expect(plan.runs[1].isFlow)
        #expect(!plan.runs[2].isFlow)

        for (index, bridge) in plan.bridges.enumerated() {
            let prevRun = plan.runs[index]
            let nextRun = plan.runs[index + 1]
            #expect(bridge.fromIsFlow == prevRun.isFlow)
            #expect(bridge.toIsFlow == nextRun.isFlow)
            #expect(bridge.fromIsFlow != bridge.toIsFlow)

            let prevEnd = prevRun.cubics.last!.end
            let nextStart = nextRun.cubics.first!.start
            #expect(bridge.segment.start == prevEnd)
            #expect(bridge.segment.end == nextStart)
            #expect(nextStart.x > prevEnd.x)

            // Horizontal tangents at both ends preserve C1 continuity with adjacent flat plateaus.
            #expect(bridge.segment.control1.y == prevEnd.y)
            #expect(bridge.segment.control2.y == nextStart.y)

            // Exact midpoint at t = 0.5 matches handoffPoint.
            let evaluatedMid = bridge.segment.evaluate(at: 0.5)
            #expect(abs(evaluatedMid.x - bridge.handoffPoint.x) < 1e-12)
            #expect(abs(evaluatedMid.y - bridge.handoffPoint.y) < 1e-12)
            #expect(abs(bridge.handoffPoint.x - (prevEnd.x + nextStart.x) * 0.5) < 1e-12)
            #expect(abs(bridge.handoffPoint.y - (prevEnd.y + nextStart.y) * 0.5) < 1e-12)

            // All evaluated points stay finite and monotone in Y.
            let minY = min(prevEnd.y, nextStart.y) - 1e-9
            let maxY = max(prevEnd.y, nextStart.y) + 1e-9
            for step in 0...20 {
                let sample = bridge.segment.evaluate(at: Double(step) / 20.0)
                #expect(sample.x.isFinite && sample.y.isFinite)
                #expect(sample.y >= minY && sample.y <= maxY)
            }
        }
    }

    @Test("Empty, single-stage, zero-width, and non-finite inputs never emit NaN or Inf")
    func handlesEmptySingleAndDegenerateStagesSafely() {
        let emptyPlan = CurveStageSplinePlanner.plan(
            stages: [],
            plotMinX: 0,
            plotWidth: 100,
            plotMinY: 0,
            plotHeight: 50
        )
        #expect(emptyPlan.runs.isEmpty)
        #expect(emptyPlan.bridges.isEmpty)
        #expect(!emptyPlan.hasPressure && !emptyPlan.hasFlow && !emptyPlan.isHybrid)

        let singleStage = [
            CurveStageSegment(startX: 0.0, endX: 1.0, normalizedY: 0.75, isFlow: false)
        ]
        let singlePlan = CurveStageSplinePlanner.plan(
            stages: singleStage,
            plotMinX: 5,
            plotWidth: 100,
            plotMinY: 10,
            plotHeight: 80
        )
        #expect(singlePlan.runs.count == 1)
        #expect(singlePlan.bridges.isEmpty)
        #expect(singlePlan.hasPressure && !singlePlan.hasFlow)
        #expect(singlePlan.runs[0].cubics.count == 1)
        let seg = singlePlan.runs[0].cubics[0]
        #expect(seg.start.x == 5 && seg.end.x == 105)
        #expect(abs(seg.start.y - 30) < 1e-9 && abs(seg.end.y - 30) < 1e-9)

        let degenerate = [
            CurveStageSegment(startX: 0.5, endX: 0.5, normalizedY: 0.5, isFlow: false),
            CurveStageSegment(startX: Double.nan, endX: 1.0, normalizedY: 0.5, isFlow: true),
            CurveStageSegment(startX: 0.0, endX: 1.0, normalizedY: Double.infinity, isFlow: false),
        ]
        let degeneratePlan = CurveStageSplinePlanner.plan(
            stages: degenerate,
            plotMinX: 0,
            plotWidth: 100,
            plotMinY: 0,
            plotHeight: 50
        )
        #expect(degeneratePlan.runs.isEmpty)
        #expect(degeneratePlan.bridges.isEmpty)

        let invalidPlot = CurveStageSplinePlanner.plan(
            stages: singleStage,
            plotMinX: 0,
            plotWidth: 0,
            plotMinY: 0,
            plotHeight: 50
        )
        #expect(invalidPlot.runs.isEmpty)
    }

    @Test("Factory sparkline points and custom hybrid documents convert cleanly into stages")
    func factoryAndCustomDocumentHelpersProduceExpectedStages() {
        let factoryPoints = [
            CurveSparklinePoint(x: 0.0, y: 0.3, stageIndex: 0, isFlow: false),
            CurveSparklinePoint(x: 0.25, y: 0.3, stageIndex: 0, isFlow: false),
            CurveSparklinePoint(x: 0.25, y: 0.45, stageIndex: 1, isFlow: true),
            CurveSparklinePoint(x: 1.0, y: 0.45, stageIndex: 1, isFlow: true),
        ]
        let factoryStages = CurveStageSplinePlanner.stages(from: factoryPoints)
        #expect(factoryStages.count == 2)
        #expect(!factoryStages[0].isFlow)
        #expect(factoryStages[1].isFlow)
        #expect(factoryStages[0].startX == 0.0 && factoryStages[0].endX == 0.25)
        #expect(factoryStages[1].startX == 0.25 && factoryStages[1].endX == 1.0)

        let hybridCustomDoc = CustomCurveDocument(
            id: CustomCurveDocument.newId(),
            name: "Hybrid Test",
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .flow,
            stages: [
                .init(target: 30, waterTenthsMl: 250),
                .init(target: 45, waterTenthsMl: 750),
            ],
            totalWaterLimitMl: 100,
            configuration: .init(
                pressureLogic: false,
                variableFlowLogic: true,
                firstSegmentFlowMode: false
            )
        )
        let customStages = CurveStageSplinePlanner.stages(from: hybridCustomDoc)
        #expect(customStages.count == 2)
        #expect(!customStages[0].isFlow)
        #expect(customStages[1].isFlow)
        #expect(abs(customStages[0].normalizedY - 0.25) < 1e-9)
        #expect(abs(customStages[1].normalizedY - 0.45) < 1e-9)

        let customPlan = CurveStageSplinePlanner.plan(
            stages: customStages,
            plotMinX: 42,
            plotWidth: 220,
            plotMinY: 18,
            plotHeight: 100
        )
        #expect(customPlan.isHybrid)
        #expect(customPlan.runs.count == 2)
        #expect(customPlan.bridges.count == 1)
    }

    @Test("stageIndex(atNormalizedX:in:) maps tap positions cleanly across multi-stage intervals and boundaries")
    func normalizedTapPositionMapsToCorrectStageIndex() {
        let stages = [
            CurveStageSegment(startX: 0.0, endX: 0.20, normalizedY: 0.25, isFlow: false),
            CurveStageSegment(startX: 0.20, endX: 0.55, normalizedY: 0.75, isFlow: false),
            CurveStageSegment(startX: 0.55, endX: 0.80, normalizedY: 0.55, isFlow: false),
            CurveStageSegment(startX: 0.80, endX: 1.00, normalizedY: 0.40, isFlow: false),
        ]

        #expect(CurveStageSplinePlanner.stageIndex(atNormalizedX: -0.2, in: stages) == 0)
        #expect(CurveStageSplinePlanner.stageIndex(atNormalizedX: 0.0, in: stages) == 0)
        #expect(CurveStageSplinePlanner.stageIndex(atNormalizedX: 0.19, in: stages) == 0)
        #expect(CurveStageSplinePlanner.stageIndex(atNormalizedX: 0.20, in: stages) == 1)
        #expect(CurveStageSplinePlanner.stageIndex(atNormalizedX: 0.54, in: stages) == 1)
        #expect(CurveStageSplinePlanner.stageIndex(atNormalizedX: 0.55, in: stages) == 2)
        #expect(CurveStageSplinePlanner.stageIndex(atNormalizedX: 0.80, in: stages) == 3)
        #expect(CurveStageSplinePlanner.stageIndex(atNormalizedX: 1.00, in: stages) == 3)
        #expect(CurveStageSplinePlanner.stageIndex(atNormalizedX: 1.50, in: stages) == 3)
        #expect(CurveStageSplinePlanner.stageIndex(atNormalizedX: Double.nan, in: stages) == nil)
        #expect(CurveStageSplinePlanner.stageIndex(atNormalizedX: 0.5, in: []) == nil)
    }
}
