import Foundation
import Testing
import HoyiData
import HoyiProtocol
import HoyiSession
@testable import HoyiAI

@Suite("AI Deep Review History Query, Consistency Injection & Duplicate-Call Guard")
struct AiDeepReviewHistoryGuardTests {

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: Int] = [:]

        func increment(_ key: String) -> Int {
            lock.withLock {
                let next = (values[key] ?? 0) + 1
                values[key] = next
                return next
            }
        }

        func count(_ key: String) -> Int {
            lock.withLock { values[key] ?? 0 }
        }
    }

    private final class StubDeepReviewDataSource: AiReadOnlyDataSource, @unchecked Sendable {
        let entries: [BrewJournalEntry]
        let samplesByShotId: [String: [ShotPoint]]
        let pinnedGhostId: String?
        let journalStore: BrewJournalStore
        let sampleLoadCounter = AtomicCounter()

        init(
            entries: [BrewJournalEntry],
            samplesByShotId: [String: [ShotPoint]],
            pinnedGhostId: String?,
            journalStore: BrewJournalStore
        ) {
            self.entries = entries
            self.samplesByShotId = samplesByShotId
            self.pinnedGhostId = pinnedGhostId
            self.journalStore = journalStore
        }

        func currentStatusSnapshot() async -> (machine: DomainReadOnlyQuery.MachineStatusSnapshot, scale: DomainReadOnlyQuery.ScaleStatusSnapshot) {
            (
                DomainReadOnlyQuery.MachineStatusSnapshot(connectionStatus: "connected", connectionState: "READY"),
                DomainReadOnlyQuery.ScaleStatusSnapshot(connectionStatus: "disconnected", connectionState: "DISCONNECTED")
            )
        }

        func machineContextSnapshot() async -> DomainReadOnlyQuery.MachineContextSnapshot {
            DomainReadOnlyQuery.MachineContextSnapshot(serviceBound: true, connectionStatus: "connected", connectionState: "READY")
        }

        func curveSummaries() async -> [DomainReadOnlyQuery.CurveSummary] { [] }
        func customCurveDocument(id: String) async -> CustomCurveDocument? { nil }
        func factoryCurve(id: String) async -> FactoryCurve? { nil }
        func beansSnapshot() async -> AiBeansReadOnlySnapshot { AiBeansReadOnlySnapshot() }
        func curveSequencesSnapshot() async -> AiCurveSequencesReadOnlySnapshot { AiCurveSequencesReadOnlySnapshot() }
        func curveSequenceDocument(id: String) async -> CurveSequenceDocument? { nil }
        func extractionHistoryEntries() async -> [BrewJournalEntry] { entries }
        func beanDisplayNames() async -> [String: String] { ["bean-ethiopia": "埃塞水洗花魁"] }
        func curveDisplayNames() async -> [String: String] { ["factory-v3-001": "经典 9 bar 尾段降压"] }
        func pinnedGhostShotId() async -> String? { pinnedGhostId }

        func loadExtractionSamples(shotId: String) async throws -> [ShotPoint] {
            _ = sampleLoadCounter.increment(shotId)
            return samplesByShotId[shotId] ?? []
        }

        func validateCurveProposal(argumentsJSON: String, availableImageIds: Set<String>) async throws -> DomainCustomCurveProposal {
            throw DomainProposalValidationError.unavailable("unused")
        }
        func stageCurveDraftToken(proposal: DomainCustomCurveProposal, originCurrent: @escaping @Sendable () async -> Bool, onCommitted: @escaping @Sendable () async -> Void) async throws -> String? { nil }
        func validateBeanProposal(argumentsJSON: String) async throws -> DomainBeanProposal {
            throw DomainProposalValidationError.unavailable("unused")
        }
        func stageBeanDraftToken(proposal: DomainBeanProposal, originCurrent: @escaping @Sendable () async -> Bool, onCommitted: @escaping @Sendable () async -> Void) async throws -> String? { nil }
        func validateSequenceProposal(argumentsJSON: String) async throws -> DomainSequenceProposal {
            throw DomainProposalValidationError.unavailable("unused")
        }
        func stageSequenceDraftToken(proposal: DomainSequenceProposal, originCurrent: @escaping @Sendable () async -> Bool, onCommitted: @escaping @Sendable () async -> Void) async throws -> String? { nil }
        func validateBrewReviewProposal(argumentsJSON: String, selectedHistoryId: String?) async throws -> DomainBrewReviewProposal {
            try await DomainActionProposalValidator.validateReview(
                argumentsJSON: argumentsJSON,
                journal: journalStore,
                findBean: { _ in nil },
                selectedHistoryId: selectedHistoryId
            )
        }
        func stageBrewReviewDraftToken(proposal: DomainBrewReviewProposal, originCurrent: @escaping @Sendable () async -> Bool, onCommitted: @escaping @Sendable () async -> Void) async throws -> String? { "tok-review" }
    }

    private final class FakeWireAdapter: AiProviderWireAdapter, @unchecked Sendable {
        let protocolKind: AiProviderProtocol
        private let handler: @Sendable (AiCanonicalTurnRequest) async throws -> AiCanonicalCompletion

        init(protocolKind: AiProviderProtocol = .deepseekOfficial, handler: @escaping @Sendable (AiCanonicalTurnRequest) async throws -> AiCanonicalCompletion) {
            self.protocolKind = protocolKind
            self.handler = handler
        }

        func buildURLRequest(for request: AiCanonicalTurnRequest) throws -> URLRequest {
            URLRequest(url: URL(string: "https://api.deepseek.com/chat/completions")!)
        }

        func streamTurn(
            _ request: AiCanonicalTurnRequest,
            expectedRevision: UInt64,
            sendPermit: @escaping @Sendable () -> Bool,
            onEvent: @escaping @Sendable (AiStreamEvent) -> Void
        ) async throws -> AiCanonicalCompletion {
            try await handler(request)
        }
    }

    private func makeShotPoints(peakPressureTenths: Int = 90) -> [ShotPoint] {
        (0..<20).map { i in
            let bev = i >= 5 ? (i - 4) * 200 : 0
            return ShotPoint(
                elapsedMs: Int64(i) * 1_000,
                pressureTenthsBar: i < 4 ? 30 : peakPressureTenths,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: i * 30,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: bev,
                brewing: true,
                beverageHundredthsGram: bev,
                beverageSource: .confirmed,
                beverageSegmentId: 0
            )
        }
    }

    private func parseJSON(_ raw: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(raw.utf8), options: [])
        return try #require(obj as? [String: Any])
    }

    @Test("Approach A deep review supports shotId filter, cross-shot bean history, real consistencyReport, caching, and strict write-proposal lock")
    func testDeepReviewApproachAAndCaching() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai-deep-review-a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)

        let obsA = BrewJournalObservation(
            id: "shot-prev-1",
            curveId: "factory-v3-001",
            startedAtMs: nowMs - 120_000,
            endedAtMs: nowMs - 90_000,
            elapsedMs: 30_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_600,
            slot: 1
        )
        let obsB = BrewJournalObservation(
            id: "shot-focus-2",
            curveId: "factory-v3-001",
            startedAtMs: nowMs - 40_000,
            endedAtMs: nowMs - 12_000,
            elapsedMs: 28_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_800,
            slot: 1
        )
        let entryA = BrewJournalEntry(
            observation: obsA,
            notes: BrewJournalNotes(beanId: "bean-ethiopia", beanName: "埃塞水洗花魁", grind: "14", taste: "偏酸")
        )
        let entryB = BrewJournalEntry(
            observation: obsB,
            notes: BrewJournalNotes(beanId: "bean-ethiopia", beanName: "埃塞水洗花魁", grind: "13", taste: "甜感平衡")
        )

        let journalStore = try BrewJournalStore(sandbox: sandbox, clock: { nowMs })
        try await journalStore.observe(obsA)
        try await journalStore.observe(obsB)

        let ds = StubDeepReviewDataSource(
            entries: [entryB, entryA],
            samplesByShotId: [
                obsA.id: makeShotPoints(peakPressureTenths: 88),
                obsB.id: makeShotPoints(peakPressureTenths: 90),
            ],
            pinnedGhostId: obsA.id,
            journalStore: journalStore
        )
        let registry = AiToolRegistry(dataSource: ds)
        await registry.beginTurn()

        let profile = AiProviderPresetCatalog.defaultDeepSeekProfile()
        let focusedCtx = AiToolExecutionContext(
            profile: profile,
            scope: AiReadOnlyToolScope(selectedHistoryId: obsB.id, authorizedShotId: obsB.id, capturedAtEpochMs: nowMs)
        )

        // 1. Exact `shotId` query works and returns real `consistencyReport` + `focusedShotId`.
        let singleRes = await registry.execute(
            call: AiToolCall(id: "c1", name: "extraction_history", argumentsJSON: #"{"shotId":"shot-focus-2"}"#),
            context: focusedCtx
        )
        #expect(!singleRes.isError)
        let singleRoot = try parseJSON(singleRes.contentJSON)
        #expect(singleRoot["focusedShotId"] as? String == obsB.id)
        let singleItems = try #require(singleRoot["items"] as? [[String: Any]])
        #expect(singleItems.count == 1)
        #expect(singleItems[0]["shotId"] as? String == obsB.id)
        let consistency = try #require(singleItems[0][ShotConsistencyReport.JSONKey.consistencyReport] as? [String: Any])
        #expect(consistency[ShotConsistencyReport.JSONKey.baselineKind] as? String == ConsistencyBaselineKind.pinnedGhost.rawValue)
        #expect((consistency[ShotConsistencyReport.JSONKey.score] as? NSNumber)?.intValue != nil)

        // 2. Approach A: Cross-shot same-bean read-only history comparison succeeds in focused deep review.
        let beanHistRes = await registry.execute(
            call: AiToolCall(id: "c2", name: "extraction_history", argumentsJSON: #"{"beanId":"bean-ethiopia","limit":10}"#),
            context: focusedCtx
        )
        #expect(!beanHistRes.isError)
        let beanRoot = try parseJSON(beanHistRes.contentJSON)
        let beanItems = try #require(beanRoot["items"] as? [[String: Any]])
        #expect(beanItems.count == 2)
        let returnedShotIds = Set(beanItems.compactMap { $0["shotId"] as? String })
        #expect(returnedShotIds == Set<String>([obsA.id, obsB.id]))

        // 3. TurnExtractionCache avoids re-reading TSV samples from disk for the same turn.
        let samplesRes = await registry.execute(
            call: AiToolCall(id: "c3", name: "extraction_samples", argumentsJSON: #"{"shotId":"shot-focus-2"}"#),
            context: focusedCtx
        )
        #expect(!samplesRes.isError)
        #expect(ds.sampleLoadCounter.count(obsA.id) == 1)
        #expect(ds.sampleLoadCounter.count(obsB.id) == 1)

        // 4. Write proposals remain STRICTLY locked to focused shot (`obsB.id`) — editing `obsA.id` is rejected!
        let crossEditRes = await registry.execute(
            call: AiToolCall(
                id: "c4",
                name: "propose_brew_review",
                argumentsJSON: #"{"shotId":"shot-prev-1","taste":"不应允许越界修改"}"#
            ),
            context: focusedCtx
        )
        #expect(crossEditRes.isError)

        // 5. Invalid arguments return actionable error listing unsupported parameter name.
        let badArgRes = await registry.execute(
            call: AiToolCall(id: "c5", name: "extraction_history", argumentsJSON: #"{"bogusParam":123}"#),
            context: focusedCtx
        )
        #expect(badArgRes.isError)
        let badRoot = try parseJSON(badArgRes.contentJSON)
        #expect(badRoot["status"] as? String == "invalid_arguments")
        let errText = try #require(badRoot["error"] as? String)
        #expect(errText.contains("bogusParam"))
        #expect(errText.contains("shotId"))
    }

    @Test("AiChatEngine intercepts repeated identical stored read-only calls and repeated error loops gracefully")
    func testChatEngineDuplicateReadAndErrorLoopGuards() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai-dup-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)

        let vault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(vault: vault, preferencesDirectory: sandbox.preferencesDirectory)
        let profile = AiProviderPresetCatalog.defaultDeepSeekProfile()
        try keyStore.save(apiKey: "sk-test-guard-key", forProfileId: profile.id)
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let sessionStore = AiSessionStore(sandbox: sandbox, keyStore: keyStore)
        let usageStore = AiUsageStore(sandbox: sandbox)
        let transport = AiSafeTransport(keyStore: keyStore)

        let journalStore = try BrewJournalStore(sandbox: sandbox, clock: { nowMs })
        let obs = BrewJournalObservation(
            id: "shot-dup-1",
            curveId: "factory-v3-001",
            startedAtMs: nowMs - 30_000,
            endedAtMs: nowMs - 5_000,
            elapsedMs: 25_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_600
        )
        let ds = StubDeepReviewDataSource(
            entries: [BrewJournalEntry(observation: obs, notes: BrewJournalNotes())],
            samplesByShotId: [obs.id: makeShotPoints()],
            pinnedGhostId: nil,
            journalStore: journalStore
        )
        let registry = AiToolRegistry(dataSource: ds)

        let stepCounter = AtomicCounter()
        let guardFlags = AtomicCounter()

        let adapter = FakeWireAdapter { req in
            for msg in req.messages where msg.role == .tool {
                for res in msg.toolResults {
                    if res.contentJSON.contains("already_fetched") {
                        _ = guardFlags.increment("already_fetched")
                    }
                    if res.contentJSON.contains("repeated_tool_error_guard") {
                        _ = guardFlags.increment("repeated_tool_error_guard")
                    }
                }
            }
            let step = stepCounter.increment("step")
            switch step {
            case 1:
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [AiToolCall(id: "t1", name: "extraction_history", argumentsJSON: #"{"limit":20,"shotId":"shot-dup-1"}"#)]
                )
            case 2:
                // Exact same semantic arguments with swapped key order -> MUST trigger `already_fetched`.
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [AiToolCall(id: "t2", name: "extraction_history", argumentsJSON: #"{"shotId":"shot-dup-1","limit":20}"#)]
                )
            case 3, 4, 5, 6:
                // 4 consecutive invalid-arg calls -> 4th MUST trigger `repeated_tool_error_guard`.
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [AiToolCall(id: "t\(step)", name: "extraction_history", argumentsJSON: #"{"bad_\#(step)":true}"#)]
                )
            default:
                return AiCanonicalCompletion(finishReason: .stop, text: "已收敛并输出完整复盘结论。")
            }
        }

        let guardedEngine = AiChatEngine(
            profileStore: profileStore,
            keyStore: keyStore,
            sessionStore: sessionStore,
            usageStore: usageStore,
            transport: transport,
            toolExecutor: registry,
            adapterProvider: { _ in adapter }
        )

        let outcome = try await guardedEngine.sendTurn(
            AiTurnInput(text: "请深度复盘这杯萃取", selectedHistoryId: obs.id, localeIsZh: true)
        )
        #expect(outcome.assistantMessage.text.contains("完整复盘结论"))
        #expect(guardFlags.count("already_fetched") >= 1)
        #expect(guardFlags.count("repeated_tool_error_guard") >= 1)
        #expect(ds.sampleLoadCounter.count(obs.id) == 1)
    }
}
