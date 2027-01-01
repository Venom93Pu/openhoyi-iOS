import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiProtocol

@Suite("v0.13.0 Extraction Lab AI Prompt <-> DomainReadOnlyQuery 1:1 Contract")
struct ExtractionLabAiPromptTests {
    private func parseJSONObject(_ raw: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(raw.utf8), options: [])
        return try #require(obj as? [String: Any])
    }

    private func makeShotPoints(peakPressureTenths: Int = 90) -> [ShotPoint] {
        (0..<26).map { idx in
            let elapsedMs = Int64(idx) * 1_000
            let pressure = idx < 5 ? 25 : peakPressureTenths
            let beverage = idx >= 6 ? (idx - 5) * 170 : 0
            return ShotPoint(
                elapsedMs: elapsedMs,
                pressureTenthsBar: pressure,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: idx * 20,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: beverage + 200,
                brewing: true,
                beverageHundredthsGram: beverage,
                beverageSource: .confirmed,
                beverageSegmentId: 0
            )
        }
    }

    @Test("systemPromptsMatchShotConsistencyReportJSONKeysOneToOneInZhAndEn")
    func systemPromptsMatchShotConsistencyReportJSONKeysOneToOneInZhAndEn() throws {
        let ref = ConsistencyShotInput(
            id: "shot-ref-1",
            curveId: "factory-v3-001",
            beanId: "bean-1",
            startedAtMs: 1_740_000_000_000,
            elapsedMs: 25_000,
            status: .ended,
            points: makeShotPoints(peakPressureTenths: 90)
        )
        let target = ConsistencyShotInput(
            id: "shot-cur-1",
            curveId: "factory-v3-001",
            beanId: "bean-1",
            startedAtMs: 1_740_000_100_000,
            elapsedMs: 26_000,
            status: .ended,
            points: makeShotPoints(peakPressureTenths: 94)
        )
        let report = ShotConsistencyScorer.scoreSingle(
            target: target,
            historyCandidates: [ref],
            pinnedGhostShotId: ref.id
        )
        let serializedReport = DomainReadOnlyQuery.consistencyReportObject(report)
        let serializedFactors = try #require(serializedReport[ShotConsistencyReport.JSONKey.factors] as? [[String: Any]])
        let firstFactor = try #require(serializedFactors.first)

        let caps = AiProviderPresetCatalog.defaultDeepSeekProfile().capabilities
        let prompts: [(String, String)] = [
            ("zh-scoped", AiPromptTemplates.buildSystemPrompt(capabilities: caps, selectedHistoryId: target.id, localeIsZh: true)),
            ("zh-general", AiPromptTemplates.buildSystemPrompt(capabilities: caps, selectedHistoryId: nil, localeIsZh: true)),
            ("en-scoped", AiPromptTemplates.buildSystemPrompt(capabilities: caps, selectedHistoryId: target.id, localeIsZh: false)),
            ("en-general", AiPromptTemplates.buildSystemPrompt(capabilities: caps, selectedHistoryId: nil, localeIsZh: false)),
        ]

        // Every serialized top-level key and factor key MUST appear verbatim in both zh & en prompts.
        for (label, prompt) in prompts {
            #expect(
                prompt.contains(ShotConsistencyReport.JSONKey.consistencyReport),
                "\(label) missing top-level wrapper key consistencyReport"
            )
            for key in serializedReport.keys {
                #expect(prompt.contains(key), "\(label) missing serialized consistencyReport key: \(key)")
            }
            for factorKey in firstFactor.keys {
                #expect(prompt.contains(factorKey), "\(label) missing serialized factor key: \(factorKey)")
            }

            // All 4 baseline kinds including insufficientBaseline MUST be documented verbatim.
            for kind in [
                ConsistencyBaselineKind.pinnedGhost,
                .recentCurveMedian,
                .comparisonShot,
                .insufficientBaseline,
            ] {
                #expect(prompt.contains(kind.rawValue), "\(label) missing baselineKind value: \(kind.rawValue)")
            }

            // All 4 canonical factor IDs MUST be documented verbatim.
            for factorId in [
                ConsistencyFactorScore.FactorID.preinfusion,
                ConsistencyFactorScore.FactorID.peakPressure,
                ConsistencyFactorScore.FactorID.resistanceStability,
                ConsistencyFactorScore.FactorID.finishFlowAndTime,
            ] {
                #expect(prompt.contains(factorId), "\(label) missing factor id: \(factorId)")
            }
        }

        // Cold-start anti-fabrication guard explicitly present in both languages.
        let zhPrompt = prompts[0].1
        let enPrompt = prompts[2].1
        #expect(zhPrompt.contains("严禁") && zhPrompt.contains("编造") && zhPrompt.contains("待建立基准"))
        #expect(enPrompt.contains("NEVER") && enPrompt.localizedCaseInsensitiveContains("fabricate"))
    }

    @Test("systemPromptsMarkBlindCuppingResultBlockAsUntrustedDataOnlyInZhAndEn")
    func systemPromptsMarkBlindCuppingResultBlockAsUntrustedDataOnlyInZhAndEn() throws {
        let caps = AiProviderPresetCatalog.defaultDeepSeekProfile().capabilities
        let zhPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, localeIsZh: true)
        let enPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, localeIsZh: false)

        let expectedTag = DomainReadOnlyQuery.blindCuppingResultOpeningTag
        #expect(expectedTag == #"<blind_cupping_result untrusted="true" dataOnly="true">"#)

        #expect(zhPrompt.contains(expectedTag))
        #expect(zhPrompt.contains("dataOnly"))
        #expect(zhPrompt.contains("非受信任"))

        #expect(enPrompt.contains(expectedTag))
        #expect(enPrompt.contains("dataOnly"))
        #expect(enPrompt.contains("UNTRUSTED DATA"))

        // End-to-end alignment with revealed prompt context produced by DomainReadOnlyQuery.
        let revealedSession = BlindCuppingSession(
            id: "blind-aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
            createdAtMs: 1_740_000_000_000,
            revealedAtMs: 1_740_000_300_000,
            sourceMode: .historyPick,
            phase: .revealed,
            controlVariable: .temperature,
            beanName: "水洗耶加雪菲",
            baselineSummary: "18g -> 36g",
            cups: [
                BlindCupEntry(blindCode: "A", actualVariableLabel: "92°C", actualTemperatureC: 92, rating: 4),
                BlindCupEntry(blindCode: "B", actualVariableLabel: "94°C", actualTemperatureC: 94, rating: 5),
            ],
            preferredCupCode: "B"
        )
        let zhContext = try #require(
            DomainReadOnlyQuery.blindCuppingSummaryPromptContext(session: revealedSession, localeIsZh: true)
        )
        let enContext = try #require(
            DomainReadOnlyQuery.blindCuppingSummaryPromptContext(session: revealedSession, localeIsZh: false)
        )
        #expect(zhContext.contains(expectedTag))
        #expect(enContext.contains(expectedTag))
    }

    @Test("extractionHistoryConsistencyPayloadKeysAlignOneToOneWithSystemPrompts")
    func extractionHistoryConsistencyPayloadKeysAlignOneToOneWithSystemPrompts() throws {
        let nowMs: Int64 = 1_740_000_000_000
        let obsScored = BrewJournalObservation(
            id: "shot-a",
            curveId: "factory-v3-001",
            startedAtMs: nowMs - 20_000,
            endedAtMs: nowMs,
            elapsedMs: 25_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_600,
            slot: 1
        )
        let obsCold = BrewJournalObservation(
            id: "shot-b",
            curveId: "draft-new",
            startedAtMs: nowMs - 10_000,
            endedAtMs: nowMs,
            elapsedMs: 25_000,
            status: .ended,
            reason: "WATER_LIMIT",
            slot: 7
        )
        let reportScored = ShotConsistencyScorer.scorePair(
            primary: ConsistencyShotInput(id: "shot-a", curveId: "factory-v3-001", points: makeShotPoints(peakPressureTenths: 90)),
            reference: ConsistencyShotInput(id: "shot-ref", curveId: "factory-v3-001", points: makeShotPoints(peakPressureTenths: 88))
        )
        let historyJSON = DomainReadOnlyQuery.extractionHistory(
            entries: [
                BrewJournalEntry(observation: obsScored, notes: BrewJournalNotes()),
                BrewJournalEntry(observation: obsCold, notes: BrewJournalNotes()),
            ],
            consistencyByShotId: [
                "shot-a": reportScored,
                "shot-b": .insufficientBaseline(),
            ],
            capturedAtEpochMs: nowMs
        )

        let root = try parseJSONObject(historyJSON)
        let items = try #require(root["items"] as? [[String: Any]])
        let scoredObj = try #require(items[0][ShotConsistencyReport.JSONKey.consistencyReport] as? [String: Any])
        let coldObj = try #require(items[1][ShotConsistencyReport.JSONKey.consistencyReport] as? [String: Any])
        #expect(coldObj[ShotConsistencyReport.JSONKey.score] is NSNull)
        #expect(coldObj[ShotConsistencyReport.JSONKey.baselineKind] as? String == "insufficientBaseline")

        let caps = AiProviderPresetCatalog.defaultDeepSeekProfile().capabilities
        let zhPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, localeIsZh: true)
        let enPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, localeIsZh: false)
        for key in scoredObj.keys {
            #expect(zhPrompt.contains(key))
            #expect(enPrompt.contains(key))
        }
    }
}
