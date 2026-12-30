import HoyiData
import Testing
@testable import HoyiPresentation

@Suite("M6b Slice 2: ShotHistoryFilterEngine")
struct M6bShotHistoryFilterTests {
    private static func makeFixtureItems() -> [ShotHistoryFilterItem] {
        [
            ShotHistoryFilterItem(
                id: "shot-01",
                curveId: "factory-v3-classic",
                curveName: "经典 9 Bar 浓缩",
                beanId: "bean-yirga",
                beanName: "耶加雪菲·科契尔",
                roaster: "April Roasters",
                notesText: "EK43 2.8 柑橘茉莉花香，尾韵甜感干净",
                rating: 5,
                hasAiReview: true,
                status: .ended,
                elapsedMs: 28_000,
                yieldGrams: 36.0,
                rawScaleGrams: 186.0
            ),
            ShotHistoryFilterItem(
                id: "shot-02",
                curveId: "draft-blooming",
                curveName: "Blooming Espresso",
                beanId: "bean-yirga",
                beanName: "耶加雪菲·科契尔",
                roaster: "April Roasters",
                notesText: "研磨略粗，酸度明亮",
                rating: 3,
                hasAiReview: false,
                status: .ended,
                elapsedMs: 32_000,
                yieldGrams: 40.0,
                rawScaleGrams: 190.0
            ),
            ShotHistoryFilterItem(
                id: "shot-03",
                curveId: "factory-v3-classic",
                curveName: "经典 9 Bar 浓缩",
                beanId: "bean-gesha",
                beanName: "Panama Gesha Washed",
                roaster: "La Cabra",
                notesText: "",
                rating: 1,
                hasAiReview: true,
                status: .ended,
                elapsedMs: 20_000,
                yieldGrams: nil,
                rawScaleGrams: 175.5
            ),
            ShotHistoryFilterItem(
                id: "shot-04",
                curveId: "draft-lever-soft",
                curveName: "柔和拉杆衰减",
                beanId: "bean-blend",
                beanName: "黑巧拼配 House Blend",
                roaster: "深烘工坊",
                notesText: "   ",
                rating: nil,
                hasAiReview: false,
                status: .unknown,
                elapsedMs: 15_000,
                yieldGrams: 22.0,
                rawScaleGrams: 162.0
            ),
            ShotHistoryFilterItem(
                id: "shot-05",
                curveId: "factory-v3-turbo",
                curveName: "Turbo 15s High Flow",
                beanId: nil,
                beanName: nil,
                roaster: nil,
                notesText: "Synced 4-star baseline",
                rating: 4,
                hasAiReview: false,
                status: .ended,
                elapsedMs: 0,
                yieldGrams: nil,
                rawScaleGrams: 0.0
            ),
        ]
    }

    @Test("criteriaIsActiveReflectsNonEmptyDimensionsAndIgnoresWhitespace")
    func criteriaIsActiveReflectsNonEmptyDimensionsAndIgnoresWhitespace() {
        #expect(ShotHistoryFilterCriteria().isActive == false)
        #expect(ShotHistoryFilterCriteria(query: "   \n\t  ").isActive == false)
        #expect(ShotHistoryFilterCriteria(beanId: "", curveId: "   ").isActive == false)

        #expect(ShotHistoryFilterCriteria(query: "gesha").isActive == true)
        #expect(ShotHistoryFilterCriteria(beanId: "bean-yirga").isActive == true)
        #expect(ShotHistoryFilterCriteria(curveId: "factory-v3-classic").isActive == true)
        #expect(ShotHistoryFilterCriteria(rating: .liked).isActive == true)
        #expect(ShotHistoryFilterCriteria(rating: .unrated).isActive == true)
        #expect(ShotHistoryFilterCriteria(onlyWithNotesOrAiReview: true).isActive == true)
    }

    @Test("substringSearchMatchesChineseEnglishTrimmedCaseInsensitiveAcrossAllFields")
    func substringSearchMatchesChineseEnglishTrimmedCaseInsensitiveAcrossAllFields() {
        let items = Self.makeFixtureItems()

        // Default & whitespace-only query preserve all items in original order.
        #expect(ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria()).map(\.id) == items.map(\.id))
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(query: "  \t ")).map(\.id)
                == items.map(\.id)
        )

        // Curve name (zh & en case-insensitive + trimmed)
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(query: "  blooming  ")).map(\.id)
                == ["shot-02"]
        )
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(query: "拉杆衰减")).map(\.id)
                == ["shot-04"]
        )

        // Bean name (zh & en)
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(query: "科契尔")).map(\.id)
                == ["shot-01", "shot-02"]
        )
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(query: "GESHA")).map(\.id)
                == ["shot-03"]
        )

        // Roaster (en & zh)
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(query: "la cabra")).map(\.id)
                == ["shot-03"]
        )
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(query: "深烘工坊")).map(\.id)
                == ["shot-04"]
        )

        // Notes text (grind & taste notes)
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(query: "ek43")).map(\.id)
                == ["shot-01"]
        )
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(query: "茉莉花香")).map(\.id)
                == ["shot-01"]
        )
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(query: "nonexistent-keyword")).isEmpty
        )
    }

    @Test("exactFacetFiltersMatchBeanCurveRatingAndNotesOrAiReview")
    func exactFacetFiltersMatchBeanCurveRatingAndNotesOrAiReview() {
        let items = Self.makeFixtureItems()

        // Exact beanId (substring of beanId must NOT match)
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(beanId: "bean-yirga")).map(\.id)
                == ["shot-01", "shot-02"]
        )
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(beanId: "yirga")).isEmpty
        )

        // Exact curveId
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(curveId: "factory-v3-classic")).map(\.id)
                == ["shot-01", "shot-03"]
        )
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(curveId: "classic")).isEmpty
        )

        // Rating facets (preserving synced 4-star only in .all)
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(rating: .liked)).map(\.id)
                == ["shot-01"]
        )
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(rating: .neutral)).map(\.id)
                == ["shot-02"]
        )
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(rating: .disliked)).map(\.id)
                == ["shot-03"]
        )
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(rating: .unrated)).map(\.id)
                == ["shot-04"]
        )
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(rating: .all)).map(\.id)
                == ["shot-01", "shot-02", "shot-03", "shot-04", "shot-05"]
        )

        // Notes or AI review filter (whitespace-only notesText with no AI review must be excluded)
        #expect(
            ShotHistoryFilterEngine.filter(items, criteria: ShotHistoryFilterCriteria(onlyWithNotesOrAiReview: true)).map(\.id)
                == ["shot-01", "shot-02", "shot-03", "shot-05"]
        )
    }

    @Test("combinedOrthogonalFilteringIntersectsAllActiveDimensions")
    func combinedOrthogonalFilteringIntersectsAllActiveDimensions() {
        let items = Self.makeFixtureItems()

        let narrowCriteria = ShotHistoryFilterCriteria(
            query: "april",
            beanId: "bean-yirga",
            curveId: "factory-v3-classic",
            rating: .liked,
            onlyWithNotesOrAiReview: true
        )
        #expect(ShotHistoryFilterEngine.filter(items, criteria: narrowCriteria).map(\.id) == ["shot-01"])

        let conflictingCriteria = ShotHistoryFilterCriteria(
            query: "april",
            beanId: "bean-yirga",
            rating: .disliked
        )
        #expect(ShotHistoryFilterEngine.filter(items, criteria: conflictingCriteria).isEmpty)

        // Orthogonal composition after M5d empty-record filtering: simulate M5d dropping shot-05 first.
        let m5dVisible = items.filter { $0.id != "shot-05" }
        let afterM6b = ShotHistoryFilterEngine.filter(
            m5dVisible,
            criteria: ShotHistoryFilterCriteria(onlyWithNotesOrAiReview: true)
        )
        #expect(afterM6b.map(\.id) == ["shot-01", "shot-02", "shot-03"])
    }

    @Test("summarizeExcludesNonEndedAndZeroDurationAndPrefersNetBeverageWithoutMixingRawScale")
    func summarizeExcludesNonEndedAndZeroDurationAndPrefersNetBeverageWithoutMixingRawScale() throws {
        let items = Self.makeFixtureItems()
        let summary = ShotHistoryFilterEngine.summarize(items)

        // Total matched includes all 5 rows; ratings count 5/3/1 (ignoring synced 4 and nil).
        #expect(summary.totalMatched == 5)
        #expect(summary.likedCount == 1)
        #expect(summary.neutralCount == 1)
        #expect(summary.dislikedCount == 1)

        // Duration averages only .ended shots with elapsedMs > 0: (28 + 32 + 20) / 3 = 26.666...s
        // (excludes shot-04 .unknown 15s and shot-05 .ended 0ms).
        let avgDuration = try #require(summary.averageDurationSeconds)
        #expect(abs(avgDuration - (80.0 / 3.0)) < 1e-9)

        // Yield prefers net beverage weights from .ended shots (36.0 and 40.0 -> 38.0g),
        // excluding shot-04 (.unknown 22.0g) and never mixing shot-03's 175.5g raw scale weight.
        let avgYield = try #require(summary.averageYieldGrams)
        #expect(abs(avgYield - 38.0) < 1e-9)
        #expect(summary.usesRawScaleFallback == false)
    }

    @Test("summarizeFallsBackToRawScaleWhenNoNetBeverageWeightExists")
    func summarizeFallsBackToRawScaleWhenNoNetBeverageWeightExists() {
        let rawOnlyShots = [
            ShotHistoryFilterItem(
                id: "r1",
                curveId: "c1",
                curveName: "Classic",
                rating: 5,
                status: .ended,
                elapsedMs: 25_000,
                yieldGrams: nil,
                rawScaleGrams: 180.0
            ),
            ShotHistoryFilterItem(
                id: "r2",
                curveId: "c1",
                curveName: "Classic",
                rating: 5,
                status: .ended,
                elapsedMs: 35_000,
                yieldGrams: nil,
                rawScaleGrams: 190.0
            ),
            ShotHistoryFilterItem(
                id: "r3",
                curveId: "c1",
                curveName: "Classic",
                rating: 1,
                status: .unknown,
                elapsedMs: 40_000,
                yieldGrams: 35.0,
                rawScaleGrams: 200.0
            ),
            ShotHistoryFilterItem(
                id: "r4",
                curveId: "c1",
                curveName: "Classic",
                status: .ended,
                elapsedMs: 30_000,
                yieldGrams: nil,
                rawScaleGrams: -2.0
            ),
        ]

        let summary = ShotHistoryFilterEngine.summarize(rawOnlyShots)
        #expect(summary.totalMatched == 4)
        #expect(summary.likedCount == 2)
        #expect(summary.neutralCount == 0)
        #expect(summary.dislikedCount == 1)
        #expect(abs((summary.averageDurationSeconds ?? 0) - 30.0) < 1e-9)
        #expect(abs((summary.averageYieldGrams ?? 0) - 185.0) < 1e-9)
        #expect(summary.usesRawScaleFallback == true)
    }

    @Test("summarizeHandlesEmptyInputAndMissingWeightsOrDurations")
    func summarizeHandlesEmptyInputAndMissingWeightsOrDurations() {
        let emptySummary = ShotHistoryFilterEngine.summarize([])
        #expect(emptySummary == ShotHistorySummaryMetrics(
            totalMatched: 0,
            averageDurationSeconds: nil,
            averageYieldGrams: nil,
            usesRawScaleFallback: false,
            likedCount: 0,
            neutralCount: 0,
            dislikedCount: 0
        ))

        let unsettledOnly = [
            ShotHistoryFilterItem(
                id: "u1",
                curveId: "c1",
                curveName: "Manual",
                status: .running,
                elapsedMs: 12_000,
                yieldGrams: 18.0,
                rawScaleGrams: 150.0
            ),
            ShotHistoryFilterItem(
                id: "u2",
                curveId: "c1",
                curveName: "Manual",
                status: .ended,
                elapsedMs: 0,
                yieldGrams: nil,
                rawScaleGrams: nil
            ),
        ]
        let noMetricSummary = ShotHistoryFilterEngine.summarize(unsettledOnly)
        #expect(noMetricSummary.totalMatched == 2)
        #expect(noMetricSummary.averageDurationSeconds == nil)
        #expect(noMetricSummary.averageYieldGrams == nil)
        #expect(noMetricSummary.usesRawScaleFallback == false)
    }

    @Test("distinctBeansAndCurvesOrderByDescendingCountThenNameThenId")
    func distinctBeansAndCurvesOrderByDescendingCountThenNameThenId() {
        let items = [
            ShotHistoryFilterItem(id: "s1", curveId: "c-zeta", curveName: "Zeta", beanId: "b2", beanName: "Beta"),
            ShotHistoryFilterItem(id: "s2", curveId: "c-alpha", curveName: "Alpha", beanId: "b1", beanName: "Alpha"),
            ShotHistoryFilterItem(id: "s3", curveId: "c-beta", curveName: "Beta", beanId: "b3", beanName: "Gamma"),
            ShotHistoryFilterItem(id: "s4", curveId: "c-beta", curveName: "Beta", beanId: "b3", beanName: "Gamma"),
            ShotHistoryFilterItem(id: "s5", curveId: "c-alpha", curveName: "Alpha", beanId: "b1", beanName: "Alpha"),
            ShotHistoryFilterItem(id: "s6", curveId: "c-alpha", curveName: "Alpha", beanId: nil, beanName: "Orphan"),
            ShotHistoryFilterItem(id: "s7", curveId: "c-noname", curveName: "  ", beanId: "b4", beanName: "  "),
        ]

        let beans = ShotHistoryFilterEngine.distinctBeans(items)
        #expect(beans.count == 4)
        // Count 2 tie: Alpha before Gamma
        #expect(beans[0].id == "b1" && beans[0].name == "Alpha" && beans[0].count == 2)
        #expect(beans[1].id == "b3" && beans[1].name == "Gamma" && beans[1].count == 2)
        // Count 1 tie: b4 (fallback name "b4") vs Beta -> "b4" < "Beta" case-insensitively
        #expect(beans[2].id == "b4" && beans[2].name == "b4" && beans[2].count == 1)
        #expect(beans[3].id == "b2" && beans[3].name == "Beta" && beans[3].count == 1)

        let curves = ShotHistoryFilterEngine.distinctCurves(items)
        #expect(curves.count == 4)
        #expect(curves[0].id == "c-alpha" && curves[0].name == "Alpha" && curves[0].count == 3)
        #expect(curves[1].id == "c-beta" && curves[1].name == "Beta" && curves[1].count == 2)
        // Count 1 tie: fallback name "c-noname" before "Zeta"
        #expect(curves[2].id == "c-noname" && curves[2].name == "c-noname" && curves[2].count == 1)
        #expect(curves[3].id == "c-zeta" && curves[3].name == "Zeta" && curves[3].count == 1)

        #expect(ShotHistoryFilterEngine.distinctBeans([]).isEmpty)
        #expect(ShotHistoryFilterEngine.distinctCurves([]).isEmpty)
        #expect(ShotHistoryFilterEngine.filter([], criteria: ShotHistoryFilterCriteria(query: "test")).isEmpty)
    }

    @Test("distinctFacetsBreakSameNameTiesByAscendingIdAndSkipInitialNilNames")
    func distinctFacetsBreakSameNameTiesByAscendingIdAndSkipInitialNilNames() {
        let items = [
            ShotHistoryFilterItem(id: "s1", curveId: "curve-b", curveName: "House", beanId: "bean-b", beanName: nil),
            ShotHistoryFilterItem(id: "s2", curveId: "curve-a", curveName: "House", beanId: "bean-a", beanName: "Shared"),
            ShotHistoryFilterItem(id: "s3", curveId: "curve-b", curveName: "House", beanId: "bean-b", beanName: "Shared"),
            ShotHistoryFilterItem(id: "s4", curveId: "curve-a", curveName: "House", beanId: "bean-a", beanName: "Shared"),
        ]

        let beans = ShotHistoryFilterEngine.distinctBeans(items)
        #expect(beans.map(\.id) == ["bean-a", "bean-b"])
        #expect(beans.map(\.name) == ["Shared", "Shared"])
        #expect(beans.map(\.count) == [2, 2])

        let curves = ShotHistoryFilterEngine.distinctCurves(items)
        #expect(curves.map(\.id) == ["curve-a", "curve-b"])
        #expect(curves.map(\.count) == [2, 2])
    }

    @Test("summarizeIgnoresNonFiniteWeights")
    func summarizeIgnoresNonFiniteWeights() throws {
        let items = [
            ShotHistoryFilterItem(
                id: "n1",
                curveId: "c1",
                curveName: "Classic",
                status: .ended,
                elapsedMs: 25_000,
                yieldGrams: .nan,
                rawScaleGrams: .infinity
            ),
            ShotHistoryFilterItem(
                id: "n2",
                curveId: "c1",
                curveName: "Classic",
                status: .ended,
                elapsedMs: 35_000,
                yieldGrams: nil,
                rawScaleGrams: 164.0
            ),
        ]
        let summary = ShotHistoryFilterEngine.summarize(items)
        let avgYield = try #require(summary.averageYieldGrams)
        #expect(abs(avgYield - 164.0) < 1e-9)
        #expect(summary.usesRawScaleFallback == true)
    }
}
