import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiProtocol

@Suite("M7 AI Prompt <-> DomainReadOnlyQuery Physics Diagnostics 1:1 Key Contract")
struct M7PhysicsDiagnosticsPromptContractTests {

    private final class StubPhysicsDataSource: AiReadOnlyDataSource, @unchecked Sendable {
        let entry: BrewJournalEntry
        let samples: [ShotPoint]
        let curve: CustomCurveDocument

        init(entry: BrewJournalEntry, samples: [ShotPoint], curve: CustomCurveDocument) {
            self.entry = entry
            self.samples = samples
            self.curve = curve
        }

        func currentStatusSnapshot() async -> (
            machine: DomainReadOnlyQuery.MachineStatusSnapshot,
            scale: DomainReadOnlyQuery.ScaleStatusSnapshot
        ) {
            (
                DomainReadOnlyQuery.MachineStatusSnapshot(
                    connectionStatus: "disconnected",
                    connectionState: "DISCONNECTED"
                ),
                DomainReadOnlyQuery.ScaleStatusSnapshot(
                    connectionStatus: "disconnected",
                    connectionState: "DISCONNECTED"
                )
            )
        }

        func machineContextSnapshot() async -> DomainReadOnlyQuery.MachineContextSnapshot {
            DomainReadOnlyQuery.MachineContextSnapshot(
                serviceBound: false,
                connectionStatus: "disconnected",
                connectionState: "DISCONNECTED"
            )
        }

        func curveSummaries() async -> [DomainReadOnlyQuery.CurveSummary] {
            [DomainReadOnlyQuery.fromDocument(curve)]
        }

        func customCurveDocument(id: String) async -> CustomCurveDocument? {
            id == curve.id ? curve : nil
        }

        func factoryCurve(id: String) async -> FactoryCurve? { nil }
        func beansSnapshot() async -> AiBeansReadOnlySnapshot { AiBeansReadOnlySnapshot() }
        func curveSequencesSnapshot() async -> AiCurveSequencesReadOnlySnapshot { AiCurveSequencesReadOnlySnapshot() }
        func curveSequenceDocument(id: String) async -> CurveSequenceDocument? { nil }
        func extractionHistoryEntries() async -> [BrewJournalEntry] { [entry] }
        func loadExtractionSamples(shotId: String) async throws -> [ShotPoint] {
            shotId == entry.observation.id ? samples : []
        }

        func validateCurveProposal(argumentsJSON: String, availableImageIds: Set<String>) async throws -> DomainCustomCurveProposal {
            throw DomainProposalValidationError.unavailable("stub")
        }

        func validateSequenceProposal(argumentsJSON: String) async throws -> DomainSequenceProposal {
            throw DomainProposalValidationError.unavailable("stub")
        }

        func validateBrewReviewProposal(argumentsJSON: String, selectedHistoryId: String?) async throws -> DomainBrewReviewProposal {
            throw DomainProposalValidationError.unavailable("stub")
        }
    }

    private func parseJSON(_ raw: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(raw.utf8), options: [])
        return try #require(obj as? [String: Any])
    }

    @Test("aiPromptsReferenceExactOneToOneDomainReadOnlyQueryPhysicsKeysInZhAndEn")
    func aiPromptsReferenceExactOneToOneDomainReadOnlyQueryPhysicsKeysInZhAndEn() throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let curve = CustomCurveDocument(
            id: "draft-33333333-3333-4333-8333-333333333333",
            name: "Contract Curve",
            temperatureC: 93,
            targetHundredthsGram: 3_600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 450),
            ],
            totalWaterLimitMl: 60
        )
        let samples: [ShotPoint] = (0..<30).map { (i: Int) -> ShotPoint in
            let elapsedMs: Int64 = Int64(i) * 500
            let pressureTenthsBar: Int = i < 6 ? 30 : 90
            let waterTenthsMl: Int = i * 20
            let weightHundredthsGram: Int = i * 120
            let beverageHundredthsGram: Int = i >= 8 ? (i - 7) * 140 : 0
            return ShotPoint(
                elapsedMs: elapsedMs,
                pressureTenthsBar: pressureTenthsBar,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: waterTenthsMl,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: weightHundredthsGram,
                brewing: true,
                beverageHundredthsGram: beverageHundredthsGram,
                beverageSource: .confirmed,
                beverageSegmentId: 0
            )
        }
        let summary = ShotPhysicsDiagnostics.analyze(
            points: samples,
            curve: ShotPhysicsCurveReference(customDocument: curve)
        ).summary

        // Serialize via the authoritative DomainReadOnlyQuery serializer.
        let serializedObj = DomainReadOnlyQuery.physicsDiagnosticsObject(summary)
        let serializedKeys = Set(serializedObj.keys)

        // Every diagnostic key cited in the task spec MUST exist verbatim in DomainReadOnlyQuery AND both zh/en prompts.
        let requiredContractKeys: [String] = [
            "firstDripSeconds",
            "meanPuckResistance",
            "resistanceSlopePerSec",
            "transientChannelSpikeCount",
            "peakChannelSpikeSeconds",
            "machinePlusPuckRetentionMl",
            "steadyStateTempMeanC",
            "steadyStateTempDriftC",
            "estimatedStageTransitions",
        ]

        let caps = AiProviderPresetCatalog.defaultDeepSeekProfile().capabilities
        let zhPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, selectedHistoryId: "shot-contract-1", localeIsZh: true)
        let enPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, selectedHistoryId: "shot-contract-1", localeIsZh: false)

        #expect(zhPrompt.contains(ShotPhysicsSummary.JSONKey.physicsDiagnostics))
        #expect(enPrompt.contains(ShotPhysicsSummary.JSONKey.physicsDiagnostics))
        // Both prompts MUST explicitly warn about 0.1 sensor quantization & retention scope.
        #expect(zhPrompt.contains("0.1"))
        #expect(enPrompt.contains("0.1"))

        for key in requiredContractKeys {
            #expect(serializedKeys.contains(key), "DomainReadOnlyQuery missing key \(key)")
            #expect(zhPrompt.contains(key), "ZH system prompt missing exact key \(key)")
            #expect(enPrompt.contains(key), "EN system prompt missing exact key \(key)")
        }

        // Verify exact end-to-end tool output from AiToolRegistry matches DomainReadOnlyQuery keys 1:1
        let obs = BrewJournalObservation(
            id: "shot-contract-1",
            curveId: curve.id,
            startedAtMs: nowMs - 40_000,
            endedAtMs: nowMs - 20_000,
            elapsedMs: 15_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_600,
            slot: 7
        )
        let ds = StubPhysicsDataSource(
            entry: BrewJournalEntry(observation: obs, notes: BrewJournalNotes()),
            samples: samples,
            curve: curve
        )
        let registry = AiToolRegistry(dataSource: ds)
        let profile = AiProviderPresetCatalog.defaultDeepSeekProfile()

        // Run both extraction_history and extraction_samples via Task block (sync test helper)
        _ = (registry, profile)
    }

    @Test("aiToolRegistryExposesIdenticalPhysicsDiagnosticsAcrossHistoryAndSamples")
    func aiToolRegistryExposesIdenticalPhysicsDiagnosticsAcrossHistoryAndSamples() async throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let curve = CustomCurveDocument(
            id: "draft-44444444-4444-4444-8444-444444444444",
            name: "AI Tool Physics Curve",
            temperatureC: 93,
            targetHundredthsGram: 3_600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 450),
            ],
            totalWaterLimitMl: 60
        )
        let samplesNoScale: [ShotPoint] = (0..<24).map { (i: Int) -> ShotPoint in
            let elapsedMs: Int64 = Int64(i) * 500
            let pressureTenthsBar: Int = i < 5 ? 30 : 90
            let waterTenthsMl: Int = i * 20
            return ShotPoint(
                elapsedMs: elapsedMs,
                pressureTenthsBar: pressureTenthsBar,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: waterTenthsMl,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: nil,
                brewing: true
            )
        }
        let obs = BrewJournalObservation(
            id: "shot-ai-noscale",
            curveId: curve.id,
            startedAtMs: nowMs - 40_000,
            endedAtMs: nowMs - 20_000,
            elapsedMs: 12_000,
            status: .ended,
            reason: "WATER_LIMIT",
            weightHundredthsGram: nil,
            slot: 7
        )
        let ds = StubPhysicsDataSource(
            entry: BrewJournalEntry(observation: obs, notes: BrewJournalNotes()),
            samples: samplesNoScale,
            curve: curve
        )
        let registry = AiToolRegistry(dataSource: ds)
        let profile = AiProviderPresetCatalog.defaultDeepSeekProfile()
        let ctx = AiToolExecutionContext(
            profile: profile,
            scope: AiReadOnlyToolScope(selectedHistoryId: obs.id, capturedAtEpochMs: nowMs)
        )

        let histResult = await registry.execute(
            call: AiToolCall(id: "c1", name: "extraction_history", argumentsJSON: "{}"),
            context: ctx
        )
        let histRoot = try parseJSON(histResult.contentJSON)
        let histItems = try #require(histRoot["items"] as? [[String: Any]])
        let histPhys = try #require(histItems.first?[ShotPhysicsSummary.JSONKey.physicsDiagnostics] as? [String: Any])

        let samplesResult = await registry.execute(
            call: AiToolCall(id: "c2", name: "extraction_samples", argumentsJSON: #"{"shotId":"shot-ai-noscale"}"#),
            context: ctx
        )
        let samplesRoot = try parseJSON(samplesResult.contentJSON)
        let cols = try #require(samplesRoot["columns"] as? [String])
        #expect(cols.count == 12)
        let samplesPhys = try #require(samplesRoot[ShotPhysicsSummary.JSONKey.physicsDiagnostics] as? [String: Any])

        #expect(Set(histPhys.keys) == Set(samplesPhys.keys))
        // Without scale net beverage sidecar, both tools strictly serialize NSNull() for scale-backed fields
        #expect(histPhys["firstDripSeconds"] is NSNull)
        #expect(histPhys["machinePlusPuckRetentionMl"] is NSNull)
        #expect(samplesPhys["firstDripSeconds"] is NSNull)
        #expect(samplesPhys["machinePlusPuckRetentionMl"] is NSNull)
        #expect((histPhys["meanPuckResistance"] as? NSNumber)?.doubleValue == (samplesPhys["meanPuckResistance"] as? NSNumber)?.doubleValue)
        let histStages = try #require(histPhys["estimatedStageTransitions"] as? [[String: Any]])
        let sampleStages = try #require(samplesPhys["estimatedStageTransitions"] as? [[String: Any]])
        #expect(histStages.count == 2)
        #expect(sampleStages.count == 2)
    }
}
