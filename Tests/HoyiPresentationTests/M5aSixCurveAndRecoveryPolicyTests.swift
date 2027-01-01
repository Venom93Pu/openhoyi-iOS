import Foundation
import Testing
@testable import HoyiData
@testable import HoyiPresentation
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("M5a Task 6b: Comparison WaterFlow/LeverOpening & Recovery Presentation Policies")
struct M5aSixCurveAndRecoveryPolicyTests {
    private func makePoint(
        elapsedMs: Int64,
        pressureTenthsBar: Int = 85,
        machineFlowTenthsMlPerSecond: Int = 22,
        waterTenthsMl: Int = 20,
        temperatureHundredthsC: Int = 9_300,
        weightHundredthsGram: Int? = 1_200,
        brewing: Bool? = true,
        statusBits: Int? = 0x40,
        beverageHundredthsGram: Int? = 800,
        beverageSource: BeverageWeightSource? = .confirmed,
        beverageSegmentId: Int? = 0,
        leverOpeningPercent: Int? = nil
    ) -> ShotPoint {
        ShotPoint(
            elapsedMs: elapsedMs,
            pressureTenthsBar: pressureTenthsBar,
            machineFlowTenthsMlPerSecond: machineFlowTenthsMlPerSecond,
            waterTenthsMl: waterTenthsMl,
            temperatureHundredthsC: temperatureHundredthsC,
            weightHundredthsGram: weightHundredthsGram,
            scaleFlowHundredths: nil,
            brewing: brewing,
            statusBits: statusBits,
            beverageHundredthsGram: beverageHundredthsGram,
            beverageSource: beverageSource,
            beverageSegmentId: beverageSegmentId,
            brewCompensationTenthsC: nil,
            leverOpeningPercent: leverOpeningPercent
        )
    }

    // MARK: - ComparisonProjection: waterFlow, on-demand leverOpening, zero interpolation & NET_SEGMENTS

    @Test("shotPoint chartWaterFlowMlPerSecond and chartLeverOpeningPercent gate non-brewing and out-of-range values")
    func shotPointChartProjectionsGatePauseAndBounds() {
        let active = makePoint(
            elapsedMs: 1_000,
            machineFlowTenthsMlPerSecond: 24,
            brewing: true,
            leverOpeningPercent: 68
        )
        #expect(active.chartWaterFlowMlPerSecond == 2.4)
        #expect(active.chartLeverOpeningPercent == 68.0)

        let negativeFlow = makePoint(
            elapsedMs: 1_500,
            machineFlowTenthsMlPerSecond: -5,
            brewing: true,
            leverOpeningPercent: 0
        )
        #expect(negativeFlow.chartWaterFlowMlPerSecond == 0.0)
        #expect(negativeFlow.chartLeverOpeningPercent == 0.0)

        let paused = makePoint(
            elapsedMs: 2_000,
            machineFlowTenthsMlPerSecond: 18,
            brewing: false,
            leverOpeningPercent: 55
        )
        #expect(paused.chartWaterFlowMlPerSecond == nil)
        #expect(paused.chartLeverOpeningPercent == nil)

        let outOfRange = makePoint(
            elapsedMs: 2_500,
            brewing: true,
            leverOpeningPercent: 101
        )
        #expect(outOfRange.chartLeverOpeningPercent == nil)

        let legacyNilBrewing = makePoint(
            elapsedMs: 3_000,
            machineFlowTenthsMlPerSecond: 15,
            brewing: nil,
            leverOpeningPercent: 100
        )
        #expect(legacyNilBrewing.chartWaterFlowMlPerSecond == 1.5)
        #expect(legacyNilBrewing.chartLeverOpeningPercent == 100.0)
    }

    @Test("ExtractionReference.align preserves leverOpeningPercent across origin shift")
    func extractionReferenceAlignPreservesLeverOpening() throws {
        let raw = [
            makePoint(elapsedMs: 400, brewing: false, leverOpeningPercent: nil),
            makePoint(elapsedMs: 1_200, brewing: true, leverOpeningPercent: 35),
            makePoint(elapsedMs: 2_200, brewing: true, leverOpeningPercent: 85),
        ]
        let aligned = try ExtractionReference.align(raw)
        #expect(aligned.observedOrigin == true)
        #expect(aligned.points.map(\.elapsedMs) == [0, 1_000])
        #expect(aligned.points.map(\.leverOpeningPercent) == [35, 85])
    }

    @Test("ComparisonChartProjection always includes waterFlow, includes leverOpening on demand with 0..100 axis, and keeps zero interpolation")
    func comparisonProjectionWaterFlowAndOnDemandLeverOpening() throws {
        let cupA = [
            makePoint(elapsedMs: 0, machineFlowTenthsMlPerSecond: 18, leverOpeningPercent: 35),
            makePoint(elapsedMs: 1_000, machineFlowTenthsMlPerSecond: 26, leverOpeningPercent: 68),
            // 1501ms gap breaks both waterFlow and leverOpening with zero interpolation.
            makePoint(elapsedMs: 2_501, machineFlowTenthsMlPerSecond: 14, leverOpeningPercent: 42),
        ]
        let cupB = [
            makePoint(elapsedMs: 0, machineFlowTenthsMlPerSecond: 15, leverOpeningPercent: 30),
            makePoint(elapsedMs: 1_000, machineFlowTenthsMlPerSecond: 20, leverOpeningPercent: 52),
        ]

        let manualComparison = try ComparisonChartProjection.build(points: cupA, reference: cupB)
        #expect(manualComparison.availableMetrics == ComparisonMetric.allCases)

        let waterFlowSeries = try #require(manualComparison.series(for: .waterFlow))
        #expect(waterFlowSeries.current.count == 2)
        #expect(waterFlowSeries.current[0].map(\.value) == [1.8, 2.6])
        #expect(waterFlowSeries.current[1].map(\.value) == [1.4])
        let wfSnap = ChartScrubMath.buildComparisonSnapshot(series: waterFlowSeries, targetMs: 1_000)
        #expect(wfSnap.first?.value == 2.6)
        #expect(wfSnap.second?.value == 2.0)
        #expect(ChartScrubMath.formatMetricValue(.waterFlow, value: wfSnap.first?.value) == "2.6 mL/s")
        #expect(ChartScrubMath.formatDelta(.waterFlow, delta: wfSnap.delta ?? 0) == "+0.6 mL/s")
        #expect(ChartScrubMath.formatDelta(.waterFlow, delta: -0.02) == "0.0 mL/s")

        // Inside 1501ms gap -> zero interpolation.
        let gapSnap = ChartScrubMath.buildComparisonSnapshot(series: waterFlowSeries, targetMs: 1_750)
        #expect(gapSnap.first == nil)
        #expect(gapSnap.second == nil)

        let leverSeries = try #require(manualComparison.series(for: .leverOpening))
        #expect(leverSeries.range == ChartRange(low: 0, high: 100))
        #expect(leverSeries.step == 20)
        #expect(leverSeries.current.count == 2)
        let leverSnap = ChartScrubMath.buildComparisonSnapshot(series: leverSeries, targetMs: 1_000)
        #expect(leverSnap.first?.value == 68.0)
        #expect(leverSnap.second?.value == 52.0)
        #expect(ChartScrubMath.formatMetricValue(.leverOpening, value: leverSnap.first?.value) == "68%")
        #expect(ChartScrubMath.formatDelta(.leverOpening, delta: leverSnap.delta ?? 0) == "+16%")
        #expect(ChartScrubMath.formatDelta(.leverOpening, delta: -8.0) == "-8%")
        #expect(ChartScrubMath.formatDelta(.leverOpening, delta: 0.2) == "0%")

        // Only reference cup has lever data -> leverOpening still appears on demand.
        let autoA = cupA.map {
            makePoint(elapsedMs: $0.elapsedMs, machineFlowTenthsMlPerSecond: $0.machineFlowTenthsMlPerSecond, leverOpeningPercent: nil)
        }
        let mixed = try ComparisonChartProjection.build(points: autoA, reference: cupB)
        #expect(mixed.series(for: .leverOpening) != nil)

        // Neither cup has lever data -> leverOpening omitted; waterFlow remains present.
        let autoB = cupB.map {
            makePoint(elapsedMs: $0.elapsedMs, machineFlowTenthsMlPerSecond: $0.machineFlowTenthsMlPerSecond, leverOpeningPercent: nil)
        }
        let autoOnly = try ComparisonChartProjection.build(points: autoA, reference: autoB)
        #expect(autoOnly.series(for: .leverOpening) == nil)
        #expect(autoOnly.series(for: .waterFlow) != nil)

        // NET_SEGMENTS guard stays intact alongside v5 leverOpeningPercent samples.
        let segmented = [
            makePoint(elapsedMs: 0, beverageHundredthsGram: 400, beverageSource: .confirmed, beverageSegmentId: 1, leverOpeningPercent: 50),
            makePoint(elapsedMs: 500, beverageHundredthsGram: 900, beverageSource: .confirmed, beverageSegmentId: 0, leverOpeningPercent: 60),
        ]
        #expect(ComparisonDifferences.summarize(status: .ended, points: segmented)[.netWeight] == .missing(.netSegments))
    }

    @Test("ChartSeriesSelection.State preserves at least one standard metric and independent lever toggle")
    func chartSeriesSelectionStateBehavior() {
        var state = ChartSeriesSelection.State.default
        #expect(state.visible == ChartSeriesSelection.defaults)
        #expect(state.leverOpeningVisible == true)
        #expect(state.selectorFraction(leverAvailable: false) == (4, 6))
        #expect(state.selectorFraction(leverAvailable: true) == (5, 7))
        #expect(state.effectiveVisible(leverAvailable: true).contains(.leverOpening))
        #expect(!state.effectiveVisible(leverAvailable: false).contains(.leverOpening))

        state = state.toggling(.waterFlow)
        #expect(state.visible.contains(.waterFlow))
        #expect(state.selectorFraction(leverAvailable: false) == (5, 6))

        state = state.toggling(.leverOpening)
        #expect(state.leverOpeningVisible == false)
        #expect(state.selectorFraction(leverAvailable: true) == (5, 7))
        #expect(!state.effectiveVisible(leverAvailable: true).contains(.leverOpening))

        // Cannot toggle off the last remaining standard metric.
        let single = ChartSeriesSelection.State(visible: [.pressure], leverOpeningVisible: false)
        #expect(single.toggling(.pressure).visible == [.pressure])
    }

    // MARK: - HomeRecoveryNoticePolicy & HomeTopBannerLayout (#367 / #371)

    @Test("HomeRecoveryNoticePolicy silences quiet non-safety kinds while preserving safety alerts")
    func homeRecoveryNoticePolicyFiltering() {
        for quietKind: MachineWriteRecoveryState.Kind in [.setting, .cupReset, .sleepSchedule, .sleepNow] {
            #expect(HomeRecoveryNoticePolicy.shouldShowAcknowledgeButton(
                splitRecovery: false,
                hasManualSafetyMessage: false,
                machineWriteRecoveryKind: quietKind,
                brewPreparationState: .idle,
                brewWaitConsumedByActiveShot: false,
                machineWriteAcknowledgementAvailable: true,
                localWriteProgress: false,
                canDismissWrite: true
            ) == false)
        }

        // Consumed brewWait stays quiet; unconsumed brewWait surfaces when dismissible/acknowledgeable.
        #expect(HomeRecoveryNoticePolicy.shouldShowAcknowledgeButton(
            splitRecovery: false,
            hasManualSafetyMessage: false,
            machineWriteRecoveryKind: .brewWait,
            brewPreparationState: .idle,
            brewWaitConsumedByActiveShot: true,
            machineWriteAcknowledgementAvailable: true,
            localWriteProgress: false,
            canDismissWrite: true
        ) == false)

        #expect(HomeRecoveryNoticePolicy.shouldShowAcknowledgeButton(
            splitRecovery: false,
            hasManualSafetyMessage: false,
            machineWriteRecoveryKind: .brewWait,
            brewPreparationState: .unknown,
            brewWaitConsumedByActiveShot: false,
            machineWriteAcknowledgementAvailable: false,
            localWriteProgress: false,
            canDismissWrite: true
        ) == true)

        // In-memory brewPreparation.unknown with nil write kind still surfaces if dismissible.
        #expect(HomeRecoveryNoticePolicy.shouldShowAcknowledgeButton(
            splitRecovery: false,
            hasManualSafetyMessage: false,
            machineWriteRecoveryKind: nil,
            brewPreparationState: .unknown,
            brewWaitConsumedByActiveShot: false,
            machineWriteAcknowledgementAvailable: false,
            localWriteProgress: false,
            canDismissWrite: true
        ) == true)

        // Corrupt unknown & split / manual safety always surface (unless local write in progress for write kinds).
        #expect(HomeRecoveryNoticePolicy.shouldShowAcknowledgeButton(
            splitRecovery: false,
            hasManualSafetyMessage: false,
            machineWriteRecoveryKind: .unknown,
            brewPreparationState: .idle,
            brewWaitConsumedByActiveShot: false,
            machineWriteAcknowledgementAvailable: true,
            localWriteProgress: false,
            canDismissWrite: false
        ) == true)

        #expect(HomeRecoveryNoticePolicy.shouldShowAcknowledgeButton(
            splitRecovery: true,
            hasManualSafetyMessage: false,
            machineWriteRecoveryKind: nil,
            brewPreparationState: .idle,
            brewWaitConsumedByActiveShot: false,
            machineWriteAcknowledgementAvailable: false,
            localWriteProgress: true,
            canDismissWrite: false
        ) == true)

        #expect(HomeRecoveryNoticePolicy.shouldShowAcknowledgeButton(
            splitRecovery: false,
            hasManualSafetyMessage: true,
            machineWriteRecoveryKind: nil,
            brewPreparationState: .idle,
            brewWaitConsumedByActiveShot: false,
            machineWriteAcknowledgementAvailable: false,
            localWriteProgress: true,
            canDismissWrite: false
        ) == true)

        // Local write in progress suppresses write-kind acknowledge button.
        #expect(HomeRecoveryNoticePolicy.shouldShowAcknowledgeButton(
            splitRecovery: false,
            hasManualSafetyMessage: false,
            machineWriteRecoveryKind: .brewWait,
            brewPreparationState: .unknown,
            brewWaitConsumedByActiveShot: false,
            machineWriteAcknowledgementAvailable: true,
            localWriteProgress: true,
            canDismissWrite: true
        ) == false)
    }

    @Test("HomeTopBannerLayout reserves 124pt trailing clearance on wide tablet landscape only")
    func homeTopBannerLayoutClearance() {
        #expect(HomeTopBannerLayout.todayMenuWidthPt == 96)
        #expect(HomeTopBannerLayout.topOverlayReservedEndPt == 124)
        #expect(HomeTopBannerLayout.topOverlayEndMarginPt(isPhonePortrait: false, isCompactLandscape: false, pageSidePt: 22) == 102)
        #expect(HomeTopBannerLayout.topOverlayEndMarginPt(isPhonePortrait: false, isCompactLandscape: false, pageSidePt: 16) == 108)
        #expect(HomeTopBannerLayout.topOverlayEndMarginPt(isPhonePortrait: false, isCompactLandscape: false, pageSidePt: 12) == 112)
        #expect(HomeTopBannerLayout.topOverlayEndMarginPt(isPhonePortrait: false, isCompactLandscape: false, pageSidePt: 124) == 0)
        #expect(HomeTopBannerLayout.topOverlayEndMarginPt(isPhonePortrait: true, isCompactLandscape: false, pageSidePt: 16) == 0)
        #expect(HomeTopBannerLayout.topOverlayEndMarginPt(isPhonePortrait: false, isCompactLandscape: true, pageSidePt: 12) == 0)
    }

    // MARK: - MachineRecoveryGuide (#367 / #371)

    @Test("MachineRecoveryGuide clears steps when dismissible, uses home_recovery_clear, and hides quiet non-safety writes")
    func machineRecoveryGuidePolicies() {
        // Quiet non-safety writes return nil from visibleKindForWrite.
        for quiet: MachineWriteRecoveryState.Kind in [.setting, .cupReset, .sleepSchedule, .sleepNow] {
            #expect(MachineRecoveryGuide.visibleKindForWrite(kind: quiet) == nil)
        }
        #expect(MachineRecoveryGuide.visibleKindForWrite(kind: .brewWait, preparation: .waitingTemp) == nil)
        #expect(MachineRecoveryGuide.visibleKindForWrite(kind: .brewWait, preparation: .idle, consumedByActiveShot: true) == nil)
        #expect(MachineRecoveryGuide.visibleKindForWrite(kind: .brewWait, preparation: .unknown) == .brewWait)
        #expect(MachineRecoveryGuide.visibleKindForWrite(kind: .unknown) == .unknown)

        // Dismissible brewWait has empty steps and unified dismissActionKey ("home_recovery_clear").
        let dismissiblePreheat = MachineRecoveryGuide.build(
            kind: .brewWait,
            connectedOriginal: false,
            awakeIdle: false,
            freshEvidenceReady: false,
            canAcknowledge: false,
            canRefreshReadback: false,
            refreshBusy: false,
            canDismiss: true
        )
        #expect(dismissiblePreheat.canDismiss == true)
        #expect(dismissiblePreheat.steps.isEmpty)
        #expect(dismissiblePreheat.dismissActionKey == "home_recovery_clear")
        #expect(dismissiblePreheat.titleKey == "recovery_guide_title_preheat")
        #expect(dismissiblePreheat.bodyKey == "recovery_guide_body_preheat")
        #expect(dismissiblePreheat.canConnect == true)

        // SHOT and SPLIT and UNKNOWN can NEVER be dismissed via canDismiss; SHOT keeps steps.
        let shotGuide = MachineRecoveryGuide.build(
            kind: .shot,
            connectedOriginal: true,
            awakeIdle: false,
            freshEvidenceReady: false,
            canAcknowledge: false,
            canRefreshReadback: false,
            refreshBusy: false,
            canDismiss: true
        )
        #expect(shotGuide.canDismiss == false)
        #expect(shotGuide.steps.count == 2)
        #expect(shotGuide.steps[0] == MachineRecoveryGuide.Step(labelKey: "recovery_guide_step_connect", satisfied: true))
        #expect(shotGuide.steps[1] == MachineRecoveryGuide.Step(labelKey: "recovery_guide_step_awake", satisfied: false))

        let splitGuide = MachineRecoveryGuide.build(
            kind: .split,
            connectedOriginal: true,
            awakeIdle: true,
            freshEvidenceReady: false,
            canAcknowledge: false,
            canRefreshReadback: false,
            refreshBusy: false,
            isSplit: true,
            canDismiss: true
        )
        #expect(splitGuide.canDismiss == false)
        #expect(splitGuide.steps.count == 3)
        #expect(splitGuide.needsReconnectForBaseline == true)

        let unknownGuide = MachineRecoveryGuide.build(
            kind: .unknown,
            connectedOriginal: false,
            awakeIdle: false,
            freshEvidenceReady: false,
            canAcknowledge: true,
            canRefreshReadback: true,
            refreshBusy: false,
            canDismiss: true
        )
        #expect(unknownGuide.isUnrecognized == true)
        #expect(unknownGuide.canDismiss == false)
        #expect(unknownGuide.canConnect == false)
        #expect(unknownGuide.canAcknowledge == false)
        #expect(unknownGuide.canRefreshReadback == false)
        #expect(unknownGuide.steps.isEmpty)
    }

    // MARK: - StudioManualHeaderPresentation & ExtractionActionDockPolicy (#379)

    @Test("StudioManualHeaderPresentation and ExtractionActionDockPolicy match upstream #379 contract")
    func studioManualHeaderAndActionDockPolicies() {
        let tabletManual = StudioManualHeaderPresentation.resolve(
            compactPhonePortrait: false,
            pureManualLeverActive: true
        )
        #expect(tabletManual.showStepper == false)
        #expect(tabletManual.primaryTextKey == "studio_manual_lever_mode_value")
        #expect(tabletManual.secondaryTextKey == "studio_manual_lever_mode_label")

        let phoneManual = StudioManualHeaderPresentation.resolve(
            compactPhonePortrait: true,
            pureManualLeverActive: true
        )
        #expect(phoneManual.showStepper == false)
        #expect(phoneManual.primaryTextKey == "studio_manual_lever_phone_title")
        #expect(phoneManual.secondaryTextKey == "studio_manual_lever_phone_hint")

        #expect(StudioManualHeaderPresentation.resolve(compactPhonePortrait: false, pureManualLeverActive: false).showStepper == true)
        #expect(StudioManualHeaderPresentation.resolve(compactPhonePortrait: true, pureManualLeverActive: false).showStepper == true)

        // Phone portrait + Studio (scale readout hidden, stop button hidden) -> collapse footer.
        #expect(ExtractionActionDockPolicy.shouldCollapseFooter(
            isPhone: true,
            portrait: true,
            pureManualLeverActive: true,
            scaleReadoutVisible: false,
            actionButtonsVisible: false
        ) == true)

        // Phone portrait + Classic (scale readout visible) -> keep footer.
        #expect(ExtractionActionDockPolicy.shouldCollapseFooter(
            isPhone: true,
            portrait: true,
            pureManualLeverActive: true,
            scaleReadoutVisible: true,
            actionButtonsVisible: false
        ) == false)

        // Tablet never collapses footer.
        #expect(ExtractionActionDockPolicy.shouldCollapseFooter(
            isPhone: false,
            portrait: true,
            pureManualLeverActive: true,
            scaleReadoutVisible: false,
            actionButtonsVisible: false
        ) == false)
        #expect(ExtractionActionDockPolicy.shouldCollapseFooter(
            isPhone: false,
            portrait: false,
            pureManualLeverActive: true,
            scaleReadoutVisible: false,
            actionButtonsVisible: false
        ) == false)

        // Non-manual never collapses footer.
        #expect(ExtractionActionDockPolicy.shouldCollapseFooter(
            isPhone: true,
            portrait: true,
            pureManualLeverActive: false,
            scaleReadoutVisible: false,
            actionButtonsVisible: false
        ) == false)

        // Hardware safety gate: pure left-lever manual MUST hide red BLE emergency stop;
        // right-lever auto (slot 9) and App-initiated shots keep red BLE emergency stop.
        #expect(ExtractionActionDockPolicy.shouldShowEmergencyStopButton(
            appShotActiveOrUnsettled: false,
            rightLeverAutoActive: false,
            pureLeftLeverObserveOnly: true
        ) == false)
        #expect(ExtractionActionDockPolicy.shouldShowEmergencyStopButton(
            appShotActiveOrUnsettled: true,
            rightLeverAutoActive: false,
            pureLeftLeverObserveOnly: true
        ) == false)
        #expect(ExtractionActionDockPolicy.shouldShowEmergencyStopButton(
            appShotActiveOrUnsettled: false,
            rightLeverAutoActive: true,
            pureLeftLeverObserveOnly: false
        ) == true)
        #expect(ExtractionActionDockPolicy.shouldShowEmergencyStopButton(
            appShotActiveOrUnsettled: true,
            rightLeverAutoActive: false,
            pureLeftLeverObserveOnly: false
        ) == true)
    }
}
