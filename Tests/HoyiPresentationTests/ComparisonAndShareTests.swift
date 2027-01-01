import Foundation
import Testing
@testable import HoyiData
@testable import HoyiPresentation
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("Dual-Shot 5-Metric Comparison, Share Palettes & CSV Export")
struct ComparisonAndShareTests {
    private func makePoint(
        elapsedMs: Int64,
        pressureTenthsBar: Int = 85,
        machineFlowTenthsMlPerSecond: Int = 18,
        waterTenthsMl: Int = 20,
        temperatureHundredthsC: Int = 9300,
        weightHundredthsGram: Int? = 1200,
        scaleFlowHundredths: Int? = 150,
        brewing: Bool? = true,
        statusBits: Int? = 0x40,
        beverageHundredthsGram: Int? = 500,
        beverageSource: BeverageWeightSource? = .confirmed,
        beverageSegmentId: Int? = 0,
        brewCompensationTenthsC: Int? = nil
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
            brewCompensationTenthsC: brewCompensationTenthsC
        )
    }

    // MARK: - Comparison metrics (including waterFlow and on-demand leverOpening; scale FLOW remains live-only)

    @Test("comparisonMetricsIncludeWaterFlowAndOnDemandLeverOpeningWithoutScaleFlow")
    func comparisonMetricsIncludeWaterFlowAndOnDemandLeverOpeningWithoutScaleFlow() {
        #expect(ComparisonMetric.allCases == [
            .pressure,
            .water,
            .waterFlow,
            .temperature,
            .weight,
            .yield,
            .leverOpening,
        ])
        #expect(ComparisonMetric.allCases.count == 7)
        #expect(!ComparisonMetric.allCases.map(\.rawValue).contains("flow"))
    }

    // MARK: - ExtractionReference alignment

    @Test("extractionReferenceAlignsFromObservedBrewingWithoutMutatingRaw")
    func extractionReferenceAlignsFromObservedBrewingWithoutMutatingRaw() throws {
        let raw = [
            makePoint(elapsedMs: 500, brewing: false),
            makePoint(elapsedMs: 2_400, brewing: true),
            makePoint(elapsedMs: 3_200, brewing: true),
            makePoint(elapsedMs: 4_000, brewing: false),
        ]
        let aligned = try ExtractionReference.align(raw)
        #expect(aligned.observedOrigin == true)
        #expect(aligned.points.map(\.elapsedMs) == [0, 800, 1_600])
        #expect(raw.map(\.elapsedMs) == [500, 2_400, 3_200, 4_000])
        #expect(aligned.points.last?.brewing == false)

        let legacy = try ExtractionReference.align([
            makePoint(elapsedMs: 700, brewing: nil),
            makePoint(elapsedMs: 1_500, brewing: nil),
        ])
        #expect(legacy.observedOrigin == false)
        #expect(legacy.points.map(\.elapsedMs) == [0, 800])
        #expect(legacy.points.allSatisfy { $0.brewing == nil })

        let preheatOnly = try ExtractionReference.align([
            makePoint(elapsedMs: 10, brewing: false),
            makePoint(elapsedMs: 500, brewing: false),
        ])
        #expect(preheatOnly.points.isEmpty)
        #expect(try ExtractionReference.align([]).points.isEmpty)

        #expect(throws: ExtractionReference.AlignmentError.invalidTimeline) {
            _ = try ExtractionReference.align([
                makePoint(elapsedMs: 200),
                makePoint(elapsedMs: 100),
            ])
        }
        #expect(throws: ExtractionReference.AlignmentError.invalidTimeline) {
            _ = try ExtractionReference.align([makePoint(elapsedMs: -1)])
        }
        #expect(throws: ExtractionReference.AlignmentError.invalidTimeline) {
            _ = try ExtractionReference.align([
                makePoint(elapsedMs: 100),
                makePoint(elapsedMs: 100),
            ])
        }
    }

    // MARK: - Zero interpolation, >1500ms gaps, water resets, yield segment breaks

    @Test("projectionSplitsGapsWaterResetsAndYieldSegments")
    func projectionSplitsGapsWaterResetsAndYieldSegments() throws {
        let current = [
            makePoint(elapsedMs: 0, pressureTenthsBar: 40, waterTenthsMl: 50, beverageHundredthsGram: 0, beverageSource: .confirmed, beverageSegmentId: 0),
            makePoint(elapsedMs: 1_500, pressureTenthsBar: 90, waterTenthsMl: 120, beverageHundredthsGram: 800, beverageSource: .confirmed, beverageSegmentId: 0),
            // Exact 1501ms gap breaks all series segments.
            makePoint(elapsedMs: 3_001, pressureTenthsBar: 85, waterTenthsMl: 150, beverageHundredthsGram: 1_200, beverageSource: .estimated, beverageSegmentId: 0),
            // Water reset breaks water segment and records reset timestamp.
            makePoint(elapsedMs: 3_500, pressureTenthsBar: 82, waterTenthsMl: 10, beverageHundredthsGram: 1_400, beverageSource: .estimated, beverageSegmentId: 0),
            // Yield segment id change breaks yield segment without breaking pressure.
            makePoint(elapsedMs: 4_000, pressureTenthsBar: 80, waterTenthsMl: 40, beverageHundredthsGram: 100, beverageSource: .confirmed, beverageSegmentId: 1),
        ]
        let reference = [
            makePoint(elapsedMs: 0, pressureTenthsBar: 35, waterTenthsMl: 30, weightHundredthsGram: 500, beverageHundredthsGram: 200, beverageSegmentId: 0),
            makePoint(elapsedMs: 500, pressureTenthsBar: 70, waterTenthsMl: 20, weightHundredthsGram: 700, beverageHundredthsGram: 400, beverageSegmentId: 0),
        ]

        let data = try ComparisonChartProjection.build(points: current, reference: reference)
        // Without lever opening samples, on-demand `.leverOpening` is omitted while `.waterFlow` is always shown.
        #expect(data.series.map(\.metric) == [
            .pressure,
            .water,
            .waterFlow,
            .temperature,
            .weight,
            .yield,
        ])
        #expect(data.waterResetsMs == [3_500])
        #expect(data.referenceWaterResetsMs == [500])
        #expect(data.hasAlignedSamples == true)

        let pressure = try #require(data.series(for: .pressure))
        #expect(pressure.current.count == 2)
        #expect(pressure.current[0].map(\.elapsedMs) == [0, 1_500])
        #expect(pressure.current[1].map(\.elapsedMs) == [3_001, 3_500, 4_000])

        let water = try #require(data.series(for: .water))
        #expect(water.current.count == 3)
        #expect(water.current[0].map(\.elapsedMs) == [0, 1_500])
        #expect(water.current[1].map(\.elapsedMs) == [3_001])
        #expect(water.current[2].map(\.elapsedMs) == [3_500, 4_000])

        let yieldSeries = try #require(data.series(for: .yield))
        #expect(yieldSeries.current.count == 3)
        #expect(yieldSeries.current[0].map(\.estimated) == [false, false])
        #expect(yieldSeries.current[1].map(\.estimated) == [true, true])
        #expect(yieldSeries.current[2].map(\.elapsedMs) == [4_000])
        #expect(yieldSeries.current[2][0].estimated == false)
    }

    @Test("projectionOmitsEmptyWeightAndYieldAndAppliesTempCompensation")
    func projectionOmitsEmptyWeightAndYieldAndAppliesTempCompensation() throws {
        let points = [
            makePoint(
                elapsedMs: 0,
                pressureTenthsBar: 90,
                waterTenthsMl: 20,
                temperatureHundredthsC: 9_500,
                weightHundredthsGram: nil,
                brewing: false,
                statusBits: 0x00,
                beverageHundredthsGram: nil,
                beverageSource: nil,
                beverageSegmentId: nil,
                brewCompensationTenthsC: 20
            ),
            makePoint(
                elapsedMs: 500,
                pressureTenthsBar: 90,
                waterTenthsMl: 40,
                temperatureHundredthsC: 9_500,
                weightHundredthsGram: nil,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: nil,
                beverageSource: nil,
                beverageSegmentId: nil,
                brewCompensationTenthsC: 20
            ),
        ]
        let data = try ComparisonChartProjection.build(points: points, reference: [])
        #expect(data.series.map(\.metric) == [.pressure, .water, .waterFlow, .temperature])
        // Non-brewing without brew-wait bit hides pressure rather than faking zero.
        let pressure = try #require(data.series(for: .pressure))
        #expect(pressure.current.flatMap { $0 }.map(\.elapsedMs) == [500])
        // 95.00°C - 2.0°C compensation = 93.00°C.
        let temp = try #require(data.series(for: .temperature))
        #expect(abs(temp.current[0][0].value - 93.0) < 0.0001)
    }

    // MARK: - ChartScrubMath: 1500ms snap gap, 300ms edge tolerance, zero interpolation

    @Test("chartScrubMathEnforcesZeroInterpolationAndEdgeTolerance")
    func chartScrubMathEnforcesZeroInterpolationAndEdgeTolerance() {
        #expect(ChartScrubMath.maxSnapGapMs == 1_500)
        #expect(ChartScrubMath.maxEdgeToleranceMs == 300)

        let series = MetricChartSeries(
            metric: .pressure,
            current: [
                [ChartValue(elapsedMs: 0, value: 4.0), ChartValue(elapsedMs: 5_000, value: 9.0)],
                [ChartValue(elapsedMs: 7_500, value: 8.5), ChartValue(elapsedMs: 10_000, value: 8.0)],
            ],
            reference: [
                [ChartValue(elapsedMs: 0, value: 3.5), ChartValue(elapsedMs: 5_200, value: 8.6)],
            ],
            range: ChartRange(low: 0, high: 12),
            step: 2
        )

        // Exact edge tolerance boundary: 300ms past shorter cup end snaps, 301ms returns nil ("—").
        let atEdge = ChartScrubMath.buildComparisonSnapshot(series: series, targetMs: 5_300)
        #expect(atEdge.first?.elapsedMs == 5_000)
        #expect(atEdge.second?.elapsedMs == 5_200)
        #expect(abs((atEdge.delta ?? 0) - 0.4) < 0.0001)

        let pastEdge = ChartScrubMath.buildComparisonSnapshot(series: series, targetMs: 5_301)
        #expect(pastEdge.first == nil)
        #expect(pastEdge.second?.elapsedMs == 5_200)
        #expect(pastEdge.delta == nil)
        #expect(ChartScrubMath.formatMetricValue(.pressure, value: pastEdge.first?.value) == "—")

        // Inside >1500ms gap between 5000ms and 7500ms: zero interpolation.
        let insideGap = ChartScrubMath.buildComparisonSnapshot(series: series, targetMs: 6_250)
        #expect(insideGap.first == nil)
        #expect(insideGap.second == nil)
        #expect(insideGap.delta == nil)

        // Delta formatting suppresses -0.0 / -0.00.
        #expect(ChartScrubMath.formatDelta(.pressure, delta: -0.02) == "0.0 bar")
        #expect(ChartScrubMath.formatDelta(.temperature, delta: -0.002) == "0.00 °C")
        #expect(ChartScrubMath.formatDelta(.pressure, delta: 0.4) == "+0.4 bar")
        #expect(ChartScrubMath.formatDelta(.temperature, delta: -0.15) == "-0.15 °C")
        #expect(ChartScrubMath.formatMetricValue(.yield, value: 12.3, estimated: true) == "≈ 12.3 g")
        #expect(ChartScrubMath.formatSeconds(12_340) == "12.3 s")
    }

    // MARK: - ComparisonDifferences: 4 delta tiles & netSegments gate

    @Test("comparisonDifferencesSummarizesAndFlagsNetSegmentsAndWaterReset")
    func comparisonDifferencesSummarizesAndFlagsNetSegmentsAndWaterReset() {
        let valid = [
            makePoint(elapsedMs: 0, pressureTenthsBar: 990, waterTenthsMl: 900, temperatureHundredthsC: 12_000, brewing: false, beverageHundredthsGram: 0, beverageSegmentId: 0),
            makePoint(elapsedMs: 300, pressureTenthsBar: 80, waterTenthsMl: 10, temperatureHundredthsC: 9_200, brewing: true, beverageHundredthsGram: 0, beverageSegmentId: 0),
            makePoint(elapsedMs: 600, pressureTenthsBar: 92, waterTenthsMl: 30, temperatureHundredthsC: 9_600, brewing: true, beverageHundredthsGram: 1_500, beverageSegmentId: 0),
            makePoint(elapsedMs: 900, pressureTenthsBar: 700, waterTenthsMl: 40, temperatureHundredthsC: 6_500, brewing: false, beverageHundredthsGram: 3_225, beverageSegmentId: 0),
        ]
        let summary = ComparisonDifferences.summarize(status: .ended, points: valid)
        #expect(summary[.pressure] == .value(92))
        #expect(summary[.temperature] == .value(940))
        #expect(summary[.water] == .value(40))
        #expect(summary[.netWeight] == .value(3_225))

        // Non-ended / empty / no brewing gates.
        for status: ShotStatus in [.unknown, .notStarted, .running, .starting, .stopRequested] {
            let values = Set(ComparisonDifferences.summarize(status: status, points: valid).values)
            #expect(values == [.missing(.notEnded)])
        }
        #expect(Set(ComparisonDifferences.summarize(status: .ended, points: []).values) == [.missing(.noSamples)])
        let legacyOnly = valid.map {
            makePoint(elapsedMs: $0.elapsedMs, brewing: nil)
        }
        #expect(Set(ComparisonDifferences.summarize(status: .ended, points: legacyOnly).values) == [.missing(.noBrewing)])

        // Water reset and missing net weight remain independent of pressure/temp.
        let waterResetPoints = [
            makePoint(elapsedMs: 0, waterTenthsMl: 50, beverageHundredthsGram: 500, beverageSegmentId: 0),
            makePoint(elapsedMs: 100, waterTenthsMl: 80, beverageHundredthsGram: 800, beverageSegmentId: 0),
            makePoint(elapsedMs: 200, waterTenthsMl: 0, brewing: false, beverageHundredthsGram: nil, beverageSource: nil, beverageSegmentId: nil),
        ]
        let resetSummary = ComparisonDifferences.summarize(status: .ended, points: waterResetPoints)
        #expect(resetSummary[.water] == .missing(.waterReset))
        #expect(resetSummary[.netWeight] == .missing(.noNetWeight))
        #expect(resetSummary[.pressure] == .value(85))
        #expect(ComparisonDifferences.difference(resetSummary[.netWeight]!, .value(0)) == nil)

        // ANY sample with (beverageSegmentId ?? 0) > 0 returns Unavailable.netSegments even with missing weight.
        let segmentedLater = [
            makePoint(elapsedMs: 0, beverageHundredthsGram: nil, beverageSource: nil, beverageSegmentId: nil),
            makePoint(elapsedMs: 100, beverageHundredthsGram: 500, beverageSource: .confirmed, beverageSegmentId: 1),
        ]
        #expect(ComparisonDifferences.summarize(status: .ended, points: segmentedLater)[.netWeight] == .missing(.netSegments))

        let segmentedWithZeroEnd = [
            makePoint(elapsedMs: 0, beverageHundredthsGram: 500, beverageSource: .confirmed, beverageSegmentId: 1),
            makePoint(elapsedMs: 100, beverageHundredthsGram: 900, beverageSource: .confirmed, beverageSegmentId: 0),
        ]
        #expect(ComparisonDifferences.summarize(status: .ended, points: segmentedWithZeroEnd)[.netWeight] == .missing(.netSegments))

        // Estimated endpoint returns Unavailable.estimated.
        let estimated = [
            makePoint(elapsedMs: 0, beverageSource: .estimated, beverageSegmentId: 0),
            makePoint(elapsedMs: 100, beverageSource: .estimated, beverageSegmentId: 0),
        ]
        #expect(ComparisonDifferences.summarize(status: .ended, points: estimated)[.netWeight] == .missing(.estimated))

        // Difference compares at displayed precision and flips direction with A/B swap.
        let tempA = ComparisonDifferences.summarize(status: .ended, points: [
            makePoint(elapsedMs: 0, temperatureHundredthsC: 9_301),
            makePoint(elapsedMs: 100, temperatureHundredthsC: 9_301),
        ])[.temperature]!
        let tempB = ComparisonDifferences.summarize(status: .ended, points: [
            makePoint(elapsedMs: 0, temperatureHundredthsC: 9_304),
            makePoint(elapsedMs: 100, temperatureHundredthsC: 9_304),
        ])[.temperature]!
        let tempC = ComparisonDifferences.summarize(status: .ended, points: [
            makePoint(elapsedMs: 0, temperatureHundredthsC: 9_312),
            makePoint(elapsedMs: 100, temperatureHundredthsC: 9_312),
        ])[.temperature]!
        #expect(ComparisonDifferences.difference(tempA, tempB)?.displayUnits == 0)
        #expect(ComparisonDifferences.difference(tempA, tempC) == ComparisonDifferences.Difference(firstHigher: false, displayUnits: 1))
        #expect(ComparisonDifferences.difference(tempC, tempA) == ComparisonDifferences.Difference(firstHigher: true, displayUnits: 1))
    }

    // MARK: - Porcelain & Obsidian ShareCardPalette exact hexes

    @Test("shareCardPalettesMatchUpstreamHexesAndDoNotMutateThemeTokens")
    func shareCardPalettesMatchUpstreamHexesAndDoNotMutateThemeTokens() {
        #expect(ShareCardTheme.fromKey("porcelain") == .porcelain)
        #expect(ShareCardTheme.fromKey("obsidian") == .obsidian)
        #expect(ShareCardTheme.fromKey("unknown") == .porcelain)
        #expect(ShareCardTheme.fromKey(nil) == .porcelain)

        let porcelain = ShareCardPalette.of(.porcelain)
        #expect(porcelain.dark == false)
        #expect(porcelain.bgTop.rawValue == "#FCFBF8")
        #expect(porcelain.bgBottom.rawValue == "#F3F5F2")
        #expect(porcelain.cardFill.rawValue == "#FFFFFF")
        #expect(porcelain.cardBorder.rawValue == "#E4E9E6")
        #expect(porcelain.noteFill.rawValue == "#F7F9F6")
        #expect(porcelain.footerFill.rawValue == "#EEF1ED")
        #expect(porcelain.perfDash.rawValue == "#CFD7D2")
        #expect(porcelain.rule.rawValue == "#E8EDE9")
        #expect(porcelain.ink.rawValue == "#13181C")
        #expect(porcelain.subInk.rawValue == "#354047")
        #expect(porcelain.muted.rawValue == "#65727B")
        #expect(porcelain.pillFill.rawValue == "#E7F3F0")
        #expect(porcelain.pillBorder.rawValue == "#C7E1DC")
        #expect(porcelain.pillInk.rawValue == "#0B6A61")
        #expect(porcelain.pressure.rawValue == "#1F6FD6")
        #expect(porcelain.waterFlow.rawValue == "#6D5BD0")
        #expect(porcelain.coffeeFlow.rawValue == "#0D9468")
        #expect(porcelain.yieldMetric.rawValue == "#B83B6E")
        #expect(porcelain.temperature.rawValue == "#D97706")
        #expect(porcelain.gridLine.rawValue == "#E8EEF2")
        #expect(porcelain.axisInk.rawValue == "#77848F")
        #expect(porcelain.qrBorder.rawValue == "#D7DFE4")

        let obsidian = ShareCardPalette.of(.obsidian)
        #expect(obsidian.dark == true)
        #expect(obsidian.bgTop.rawValue == "#13191D")
        #expect(obsidian.bgBottom.rawValue == "#0B0F12")
        #expect(obsidian.cardFill.rawValue == "#182026")
        #expect(obsidian.cardBorder.rawValue == "#26323B")
        #expect(obsidian.noteFill.rawValue == "#161E24")
        #expect(obsidian.footerFill.rawValue == "#0E1418")
        #expect(obsidian.perfDash.rawValue == "#2C3943")
        #expect(obsidian.rule.rawValue == "#222D35")
        #expect(obsidian.ink.rawValue == "#F2F6F8")
        #expect(obsidian.subInk.rawValue == "#CBD6DD")
        #expect(obsidian.muted.rawValue == "#8A9AA6")
        #expect(obsidian.pillFill.rawValue == "#16302B")
        #expect(obsidian.pillBorder.rawValue == "#26594E")
        #expect(obsidian.pillInk.rawValue == "#6EE7BE")
        #expect(obsidian.pressure.rawValue == "#6EA8FF")
        #expect(obsidian.waterFlow.rawValue == "#A89BFF")
        #expect(obsidian.coffeeFlow.rawValue == "#4CD8A7")
        #expect(obsidian.yieldMetric.rawValue == "#F485B1")
        #expect(obsidian.temperature.rawValue == "#F6B655")
        #expect(obsidian.gridLine.rawValue == "#23303A")
        #expect(obsidian.axisInk.rawValue == "#7D8E9B")
        #expect(obsidian.qrBorder.rawValue == "#32414D")

        // M1 fixed theme semantic colors remain untouched across all brand palettes.
        for palette in AppThemePalette.allCases {
            let light = HoyiThemeTokens.resolve(AppAppearance(dark: false, palette: palette, interfaceStyle: .studio))
            #expect(light.pressure.rawValue == "#176BD1")
            #expect(light.flow.rawValue == "#087A78")
            #expect(light.temperature.rawValue == "#B4414C")
            #expect(light.weight.rawValue == "#CC7027")
            #expect(light.alarm.rawValue == "#D9413C")
            #expect(light.stop.rawValue == "#D9413C")
        }
    }

    // MARK: - Share options & plain-text formatter

    @Test("shotShareTextFormatterRespectsVisibilityFlags")
    func shotShareTextFormatterRespectsVisibilityFlags() {
        let model = ShotNoteShareModel(
            curveTitle: "SOE 9bar",
            beanName: "Ethiopia Guji",
            temperatureSummary: "93°C",
            shopSignature: "Home Bar",
            doseGrams: "18.0 g",
            yieldGrams: "36.0 g",
            ratioText: "1:2.0",
            durationSeconds: "28.0 s",
            grindSetting: "2.4",
            beanFlavor: "Jasmine, Peach",
            tastingNote: "Sweet finish"
        )
        let full = ShotShareTextFormatter.formatShotNoteText(model: model, options: ShotShareOptions())
        #expect(full == """
            ☕ Ethiopia Guji
            SOE 9bar · 93°C · Home Bar
            18.0g → 36.0g (1:2.0) · 28.0s · 研磨 2.4
            风味描述：Jasmine, Peach
            Sweet finish
            """)

        let minimal = ShotShareTextFormatter.formatShotNoteText(
            model: model,
            options: ShotShareOptions(showBeanFlavor: false, showNotes: false, showSignature: false)
        )
        #expect(minimal == """
            ☕ Ethiopia Guji
            SOE 9bar · 93°C
            18.0g → 36.0g (1:2.0) · 28.0s · 研磨 2.4
            """)

        let curveOptions = CurveShareOptions(theme: .obsidian, includeQr: false, brewNote: "Dialed in")
        #expect(curveOptions.theme == .obsidian)
        #expect(curveOptions.includeQr == false)
        #expect(curveOptions.brewNote == "Dialed in")
    }

    // MARK: - ShotCsvExporter: 6 columns, no BOM, POSIX, blank missing/out-of-range

    @Test("shotCsvExporterFormatsSixColumnsWithoutBomAndFiltersInvalidValues")
    func shotCsvExporterFormatsSixColumnsWithoutBomAndFiltersInvalidValues() {
        let points = [
            makePoint(elapsedMs: -500, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, temperatureHundredthsC: 9_300),
            makePoint(
                elapsedMs: 0,
                pressureTenthsBar: 45,
                machineFlowTenthsMlPerSecond: 15,
                temperatureHundredthsC: 3_999, // < 40.0°C -> empty
                weightHundredthsGram: nil,
                scaleFlowHundredths: nil,
                brewing: false,
                statusBits: 0x00,
                beverageHundredthsGram: nil,
                beverageSource: nil,
                beverageSegmentId: nil
            ),
            makePoint(
                elapsedMs: 1_250,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 22,
                temperatureHundredthsC: 9_320,
                weightHundredthsGram: 1_835,
                scaleFlowHundredths: 145,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: nil,
                beverageSource: nil,
                beverageSegmentId: nil
            ),
            makePoint(
                elapsedMs: 2_000,
                pressureTenthsBar: 85,
                machineFlowTenthsMlPerSecond: 18,
                temperatureHundredthsC: 12_001, // > 120.0°C -> empty
                weightHundredthsGram: 2_000,
                scaleFlowHundredths: 165,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: nil,
                beverageSource: nil,
                beverageSegmentId: nil
            ),
            makePoint(
                elapsedMs: 3_000,
                pressureTenthsBar: 80,
                machineFlowTenthsMlPerSecond: 10,
                temperatureHundredthsC: 4_000, // inclusive lower bound
                weightHundredthsGram: 2_100,
                scaleFlowHundredths: nil,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: nil,
                beverageSource: nil,
                beverageSegmentId: nil
            ),
            makePoint(
                elapsedMs: 4_000,
                pressureTenthsBar: 75,
                machineFlowTenthsMlPerSecond: 8,
                temperatureHundredthsC: 12_000, // inclusive upper bound
                weightHundredthsGram: nil,
                scaleFlowHundredths: 50,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: nil,
                beverageSource: nil,
                beverageSegmentId: nil
            ),
        ]

        let csv = ShotCsvExporter.formatCSV(points)
        #expect(!csv.hasPrefix("\u{FEFF}"))
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines == [
            "elapsed_s,pressure_bar,water_flow_ml_s,weight_g,scale_flow_g_s,temperature_c",
            "0.00,,,,,",
            "1.25,9.00,2.20,18.35,1.45,93.2",
            "2.00,8.50,1.80,20.00,1.65,",
            "3.00,8.00,1.00,21.00,,40.0",
            "4.00,7.50,0.80,,0.50,120.0",
            "",
        ])
    }

    @Test("chartAxisScaleGuardsNonFiniteInputsWithoutTrapping")
    func chartAxisScaleGuardsNonFiniteInputsWithoutTrapping() {
        #expect(ChartAxisScale.niceStep(.nan) == 1.0)
        #expect(ChartAxisScale.niceStep(.infinity) == 1.0)
        #expect(ChartAxisScale.niceStep(-.infinity) == 1.0)

        let nanAxis = ChartAxisScale.yAxis(low: .nan, high: 10.0, targetDivisions: 5)
        #expect(nanAxis == ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 5), step: 1.0))

        let infAxis = ChartAxisScale.yAxis(low: 0, high: .infinity, targetDivisions: 4)
        #expect(infAxis == ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 4), step: 1.0))

        let overflowSpanAxis = ChartAxisScale.yAxis(low: -.greatestFiniteMagnitude, high: .greatestFiniteMagnitude, targetDivisions: 5)
        #expect(overflowSpanAxis == ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 5), step: 1.0))
    }
}
