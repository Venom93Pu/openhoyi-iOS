import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiProtocol

@Suite("M7c Unlimited AI Turn Budget & Extraction History Pagination")
struct M7cUnlimitedBudgetAndHistoryPaginationTests {

    private final class AtomicBox<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value

        init(_ initial: Value) {
            self.value = initial
        }

        func get() -> Value {
            lock.withLock { value }
        }

        func set(_ newValue: Value) {
            lock.withLock { value = newValue }
        }

        @discardableResult
        func modify<R>(_ body: (inout Value) -> R) -> R {
            lock.withLock { body(&value) }
        }
    }

    private struct FakeWireAdapter: AiProviderWireAdapter {
        let protocolKind: AiProviderProtocol
        let handler: @Sendable (
            AiCanonicalTurnRequest,
            UInt64,
            @escaping @Sendable () -> Bool,
            @escaping @Sendable (AiStreamEvent) -> Void
        ) async throws -> AiCanonicalCompletion

        func buildURLRequest(for request: AiCanonicalTurnRequest) throws -> URLRequest {
            URLRequest(url: URL(string: "https://stub.invalid/fake")!)
        }

        func streamTurn(
            _ request: AiCanonicalTurnRequest,
            expectedRevision: UInt64,
            sendPermit: @escaping @Sendable () -> Bool,
            onEvent: @escaping @Sendable (AiStreamEvent) -> Void
        ) async throws -> AiCanonicalCompletion {
            try await handler(request, expectedRevision, sendPermit, onEvent)
        }
    }

    private struct StubWebSearchClient: AiWebSearchPerforming {
        let counter: AtomicBox<Int>

        func search(
            query: String,
            maxResults: Int,
            profileId: String,
            expectedRevision: UInt64,
            timeoutSeconds: TimeInterval,
            sendPermit: @escaping @Sendable () -> Bool
        ) async throws -> [AiWebSearchResult] {
            let idx = counter.modify { v -> Int in v += 1; return v }
            return [
                AiWebSearchResult(
                    title: "Coffee Result #\(idx)",
                    url: "https://example.com/result-\(idx)",
                    snippet: "Reference snippet for \(query)"
                )
            ]
        }
    }

    private final class StubHistoryDataSource: AiReadOnlyDataSource, @unchecked Sendable {
        let entries: [BrewJournalEntry]
        let samplesByShotId: [String: [ShotPoint]]
        let payloadPadding: String

        init(
            entries: [BrewJournalEntry],
            samplesByShotId: [String: [ShotPoint]] = [:],
            payloadPadding: String = ""
        ) {
            self.entries = entries
            self.samplesByShotId = samplesByShotId
            self.payloadPadding = payloadPadding
        }

        func currentStatusSnapshot() async -> (
            machine: DomainReadOnlyQuery.MachineStatusSnapshot,
            scale: DomainReadOnlyQuery.ScaleStatusSnapshot
        ) {
            (
                DomainReadOnlyQuery.MachineStatusSnapshot(
                    connectionStatus: payloadPadding.isEmpty ? "connected" : "connected-\(payloadPadding)",
                    connectionState: "CONNECTED"
                ),
                DomainReadOnlyQuery.ScaleStatusSnapshot(
                    connectionStatus: "connected",
                    connectionState: "CONNECTED"
                )
            )
        }

        func machineContextSnapshot() async -> DomainReadOnlyQuery.MachineContextSnapshot {
            DomainReadOnlyQuery.MachineContextSnapshot(
                serviceBound: true,
                connectionStatus: "connected",
                connectionState: "CONNECTED"
            )
        }

        func curveSummaries() async -> [DomainReadOnlyQuery.CurveSummary] { [] }
        func customCurveDocument(id: String) async -> CustomCurveDocument? { nil }
        func factoryCurve(id: String) async -> FactoryCurve? { nil }
        func beansSnapshot() async -> AiBeansReadOnlySnapshot { AiBeansReadOnlySnapshot() }
        func curveSequencesSnapshot() async -> AiCurveSequencesReadOnlySnapshot { AiCurveSequencesReadOnlySnapshot() }
        func curveSequenceDocument(id: String) async -> CurveSequenceDocument? { nil }
        func extractionHistoryEntries() async -> [BrewJournalEntry] { entries }
        func loadExtractionSamples(shotId: String) async throws -> [ShotPoint] {
            samplesByShotId[shotId] ?? []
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

    private final class BlockingToolExecutor: AiToolExecutor {
        let entered = AtomicBox<Bool>(false)

        func toolDeclarations(for capabilities: AiProviderCapabilities) -> [AiCanonicalToolDeclaration] {
            AiToolRegistry.toolDeclarations(for: capabilities)
        }

        func beginTurn() async {}

        func execute(call: AiToolCall, context: AiToolExecutionContext) async -> AiToolResult {
            entered.set(true)
            for _ in 0..<400 {
                if Task.isCancelled || !context.sendPermit() {
                    break
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return AiToolResult(toolCallId: call.id, name: call.name, contentJSON: #"{"status":"available","dataOnly":true}"#)
        }
    }

    private struct EngineFixture {
        let base: URL
        let keyStore: AiKeyStore
        let profileStore: AiProviderProfileStore
        let sessionStore: AiSessionStore
        let usageStore: AiUsageStore
        let transport: AiSafeTransport
    }

    private func makeFixture(prefix: String) throws -> EngineFixture {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let keyStore = AiKeyStore(
            vault: InMemoryCredentialVault(),
            preferencesDirectory: sandbox.preferencesDirectory
        )
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let sessionStore = AiSessionStore(sandbox: sandbox, keyStore: keyStore)
        let usageStore = AiUsageStore(sandbox: sandbox)
        let transport = AiSafeTransport(keyStore: keyStore)
        return EngineFixture(
            base: base,
            keyStore: keyStore,
            profileStore: profileStore,
            sessionStore: sessionStore,
            usageStore: usageStore,
            transport: transport
        )
    }

    private func parseJSONObject(_ raw: String) throws -> [String: Any] {
        let parsed = try JSONSerialization.jsonObject(with: Data(raw.utf8), options: [])
        return try #require(parsed as? [String: Any])
    }

    // MARK: - 1. AiRequestBudget Unlimited Defaults & Selective Bounded Mode

    @Test("defaultBudgetConfigurationIsUnlimitedAcrossAllSixDimensionsAndSupportsOver100CallsAnd600sClock")
    func defaultBudgetConfigurationIsUnlimitedAcrossAllSixDimensionsAndSupportsOver100CallsAnd600sClock() async throws {
        let cfg = AiRequestBudgetConfiguration()
        #expect(cfg == .unlimited)
        #expect(cfg.maxToolCalls == nil)
        #expect(cfg.maxWebSearches == nil)
        #expect(cfg.maxModelRequests == nil)
        #expect(cfg.maxLoopSteps == nil)
        #expect(cfg.maxCumulativeToolBytes == nil)
        #expect(cfg.wallTimeoutSeconds == nil)
        #expect(AiChatPolicy.readTimeoutSeconds == 180)

        let clock = AtomicBox<TimeInterval>(1_000.0)
        let budget = AiRequestBudget(nowSeconds: { clock.get() })

        #expect(try await budget.remainingWallTimeoutSeconds() == nil)
        #expect(await budget.remainingToolCalls() == nil)

        for step in 1...120 {
            clock.set(1_000.0 + Double(step) * 6.0) // advances to +720s (> 600s)
            try await budget.consumeModelRequest()
            let allowed = try await budget.tryConsumeToolCall()
            #expect(allowed == true)
            try await budget.recordToolOutputBytes(512 * 1024) // 120 * 512 KiB = 60 MiB (> 16 MiB)
        }
        for _ in 1...15 {
            #expect(await budget.tryConsumeWebSearch() == true)
        }

        #expect(try await budget.remainingWallTimeoutSeconds() == nil)
        #expect(await budget.remainingToolCalls() == nil)
        let snap = await budget.snapshot()
        #expect(snap.modelRequestsUsed == 120)
        #expect(snap.toolCallsUsed == 120)
        #expect(snap.webSearchesUsed == 15)
        #expect(snap.loopStepsUsed == 240)
        #expect(snap.cumulativeToolBytes == 120 * 512 * 1024)
        #expect(snap.remainingWallSeconds == nil)

        // Explicit bounded mode remains strictly enforced per specified dimension.
        let boundedClock = AtomicBox<TimeInterval>(500.0)
        let bounded = AiRequestBudget(
            configuration: AiRequestBudgetConfiguration(
                maxToolCalls: 2,
                maxWebSearches: 1,
                maxModelRequests: 5,
                maxLoopSteps: 10,
                maxCumulativeToolBytes: 4_096,
                wallTimeoutSeconds: 30
            ),
            nowSeconds: { boundedClock.get() }
        )
        #expect(await bounded.remainingToolCalls() == 2)
        #expect(try await bounded.tryConsumeToolCall() == true)
        #expect(try await bounded.tryConsumeToolCall() == true)
        #expect(try await bounded.tryConsumeToolCall() == false)
        #expect(await bounded.remainingToolCalls() == 0)
        #expect(await bounded.tryConsumeWebSearch() == true)
        #expect(await bounded.tryConsumeWebSearch() == false)
        try await bounded.recordToolOutputBytes(2_048)
        await #expect(throws: AiFailure(kind: .requestLimit)) {
            try await bounded.recordToolOutputBytes(2_049)
        }
        boundedClock.set(531.0)
        await #expect(throws: AiFailure(kind: .timeout)) {
            _ = try await bounded.remainingWallTimeoutSeconds()
        }
    }

    // MARK: - 2. AiChatEngine End-to-End Unlimited Turn (>100 Tools, Web Searches, Large Payloads, >600s Clock)

    @Test("chatEngineUnlimitedDefaultRunsOver100ToolsWebSearchesLargePayloadsAnd600sClockWithoutTruncation")
    func chatEngineUnlimitedDefaultRunsOver100ToolsWebSearchesLargePayloadsAnd600sClockWithoutTruncation() async throws {
        let fx = try makeFixture(prefix: "m7c-unlimited-e2e")
        defer { try? FileManager.default.removeItem(at: fx.base) }

        let targetToolCalls = 105
        let webSearchCount = 10
        let clock = AtomicBox<TimeInterval>(2_000.0)
        let webSearchHits = AtomicBox<Int>(0)
        let observedTimeouts = AtomicBox<[TimeInterval]>([])
        let observedToolCounts = AtomicBox<[Int]>([])
        let sawToolBudgetReached = AtomicBox<Bool>(false)
        let sawSearchBudgetExhausted = AtomicBox<Bool>(false)
        let lastPreview = AtomicBox<AiStreamPreview?>(nil)

        // ~16 KiB tool payload per current_status call so 95 calls carry > 1.5 MiB cumulative tool bytes
        // while staying cleanly under the 3 MiB encrypted protocol-history persistence limit.
        let largeStatusPadding = String(repeating: "x", count: 16_000)
        let ds = StubHistoryDataSource(entries: [], payloadPadding: largeStatusPadding)
        let registry = AiToolRegistry(
            dataSource: ds,
            webSearchClient: StubWebSearchClient(counter: webSearchHits)
        )

        let requestIndex = AtomicBox<Int>(0)
        let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { req, _, _, _ in
            observedTimeouts.modify { $0.append(req.timeoutSeconds) }
            observedToolCounts.modify { $0.append(req.tools.count) }

            for msg in req.messages where msg.role == .tool {
                for res in msg.toolResults {
                    if res.contentJSON.contains("tool_budget_reached") {
                        sawToolBudgetReached.set(true)
                    }
                    if res.contentJSON.contains("search_budget_exhausted") {
                        sawSearchBudgetExhausted.set(true)
                    }
                }
            }

            let step = requestIndex.modify { v -> Int in v += 1; return v }
            // Advance deterministic clock by 6 seconds per model step -> 106 steps = 636s (> 600s).
            clock.modify { $0 += 6.0 }

            if step <= targetToolCalls {
                let toolCall: AiToolCall
                if step <= webSearchCount {
                    toolCall = AiToolCall(
                        id: "ws-\(step)",
                        name: AiToolName.webSearch.rawValue,
                        argumentsJSON: #"{"query":"espresso extraction \#(step)"}"#
                    )
                } else {
                    toolCall = AiToolCall(
                        id: "st-\(step)",
                        name: AiToolName.currentStatus.rawValue,
                        argumentsJSON: "{}"
                    )
                }
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [toolCall]
                )
            }

            return AiCanonicalCompletion(
                finishReason: .stop,
                text: "已完成全部 105 次深度工具查阅与 10 次联网参考分析。"
            )
        }

        // Explicitly use default budgetConfiguration (no overrides -> .unlimited).
        let engine = AiChatEngine(
            profileStore: fx.profileStore,
            keyStore: fx.keyStore,
            sessionStore: fx.sessionStore,
            usageStore: fx.usageStore,
            transport: fx.transport,
            toolExecutor: registry,
            adapterProvider: { _ in adapter },
            nowSeconds: { clock.get() }
        )

        let outcome = try await engine.sendTurn(
            AiTurnInput(text: "请不限次数完整分析我的全部萃取历史与参数", localeIsZh: true)
        ) { preview in
            lastPreview.set(preview)
        }

        #expect(outcome.isPartial == false)
        #expect(outcome.assistantMessage.text.contains("105 次"))
        #expect(outcome.assistantMessage.toolCallCount == targetToolCalls)
        #expect(webSearchHits.get() == webSearchCount)
        #expect(sawToolBudgetReached.get() == false)
        #expect(sawSearchBudgetExhausted.get() == false)
        #expect(clock.get() - 2_000.0 > 600.0)

        let timeouts = observedTimeouts.get()
        #expect(timeouts.count == targetToolCalls + 1)
        #expect(timeouts.allSatisfy { $0 == AiChatPolicy.readTimeoutSeconds })

        let toolCounts = observedToolCounts.get()
        #expect(toolCounts.count == targetToolCalls + 1)
        #expect(toolCounts.allSatisfy { $0 == AiToolName.deepSeekOfficialToolNames.count })

        let finalPreview = try #require(lastPreview.get())
        #expect(finalPreview.maxToolCalls == nil)
        #expect(finalPreview.maxWebSearches == nil)
        #expect(finalPreview.toolCallsUsed == targetToolCalls)
        #expect(finalPreview.webSearchesUsed == webSearchCount)
    }

    // MARK: - 3. User Cancellation Remains Immediate in Unlimited Mode

    @Test("chatEngineUnlimitedModeStillAbortsImmediatelyOnUserCancelAndTaskCancellation")
    func chatEngineUnlimitedModeStillAbortsImmediatelyOnUserCancelAndTaskCancellation() async throws {
        // Case A: cancelActiveTurn() mid-loop after exceeding old 32-tool threshold.
        do {
            let fx = try makeFixture(prefix: "m7c-cancel-loop")
            defer { try? FileManager.default.removeItem(at: fx.base) }

            let stepsSeen = AtomicBox<Int>(0)
            let reachedStep35 = AtomicBox<Bool>(false)
            let ds = StubHistoryDataSource(entries: [])
            let registry = AiToolRegistry(dataSource: ds)

            let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { _, _, sendPermit, _ in
                let step = stepsSeen.modify { v -> Int in v += 1; return v }
                if step >= 35 {
                    reachedStep35.set(true)
                    for _ in 0..<200 {
                        if Task.isCancelled || !sendPermit() {
                            throw AiFailure(kind: .cancelled)
                        }
                        try await Task.sleep(nanoseconds: 10_000_000)
                    }
                }
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [AiToolCall(id: "c-\(step)", name: AiToolName.currentStatus.rawValue, argumentsJSON: "{}")]
                )
            }

            let engine = AiChatEngine(
                profileStore: fx.profileStore,
                keyStore: fx.keyStore,
                sessionStore: fx.sessionStore,
                usageStore: fx.usageStore,
                transport: fx.transport,
                toolExecutor: registry,
                adapterProvider: { _ in adapter }
            )

            let task = Task {
                try await engine.sendTurn(AiTurnInput(text: "持续分析直到我取消"))
            }
            for _ in 0..<400 where !reachedStep35.get() {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            #expect(reachedStep35.get() == true)
            await engine.cancelActiveTurn()

            await #expect(throws: AiFailure(kind: .cancelled)) {
                _ = try await task.value
            }
            #expect(try await engine.loadActiveSession() == .empty)
        }

        // Case B: Swift Task cancellation aborts even while inside a slow tool call.
        do {
            let fx = try makeFixture(prefix: "m7c-cancel-tool")
            defer { try? FileManager.default.removeItem(at: fx.base) }

            let blockingExec = BlockingToolExecutor()
            let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { _, _, _, _ in
                AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [AiToolCall(id: "slow-1", name: AiToolName.currentStatus.rawValue, argumentsJSON: "{}")]
                )
            }
            let engine = AiChatEngine(
                profileStore: fx.profileStore,
                keyStore: fx.keyStore,
                sessionStore: fx.sessionStore,
                usageStore: fx.usageStore,
                transport: fx.transport,
                toolExecutor: blockingExec,
                adapterProvider: { _ in adapter }
            )

            let task = Task {
                try await engine.sendTurn(AiTurnInput(text: "慢工具取消"))
            }
            for _ in 0..<200 where !blockingExec.entered.get() {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            #expect(blockingExec.entered.get() == true)
            task.cancel()

            await #expect(throws: AiFailure(kind: .cancelled)) {
                _ = try await task.value
            }
        }
    }

    // MARK: - 4. extraction_history Pagination: Default 50, Max 200, Schema <-> Query <-> Prompt Alignment

    @Test("extractionHistorySchemaDefault50AndMax200AlignWithDomainReadOnlyQueryAndPrompts")
    func extractionHistorySchemaDefault50AndMax200AlignWithDomainReadOnlyQueryAndPrompts() async throws {
        let deepSeekCaps = AiProviderPresetCatalog.defaultDeepSeekProfile().capabilities
        let histDecl = try #require(
            AiToolRegistry.toolDeclarations(for: deepSeekCaps)
                .first(where: { $0.name == AiToolName.extractionHistory.rawValue })
        )
        #expect(histDecl.description.contains("50"))
        #expect(histDecl.description.contains("200"))

        let schema = try parseJSONObject(histDecl.parametersJSONSchema)
        let props = try #require(schema["properties"] as? [String: Any])
        let limitProp = try #require(props["limit"] as? [String: Any])
        let limitDesc = try #require(limitProp["description"] as? String)
        #expect(limitDesc.contains("50"))
        #expect(limitDesc.contains("200"))

        let zhPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: deepSeekCaps, localeIsZh: true)
        let enPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: deepSeekCaps, localeIsZh: false)
        #expect(zhPrompt.contains("limit=50"))
        #expect(zhPrompt.contains("200"))
        #expect(!zhPrompt.contains("每轮最多 4 次"))
        #expect(enPrompt.contains("limit=50"))
        #expect(enPrompt.contains("200"))
        #expect(!enPrompt.contains("up to 4 calls per turn"))

        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let samplePoints: [ShotPoint] = (0..<12).map { idx in
            ShotPoint(
                elapsedMs: Int64(idx) * 500,
                pressureTenthsBar: idx < 3 ? 30 : 90,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: idx * 25,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: idx * 300,
                brewing: true,
                beverageHundredthsGram: idx >= 4 ? (idx - 3) * 400 : 0,
                beverageSource: .confirmed,
                beverageSegmentId: 0
            )
        }

        let totalEntries = 240
        var entries: [BrewJournalEntry] = []
        var samplesById: [String: [ShotPoint]] = [:]
        entries.reserveCapacity(totalEntries)

        for idx in 0..<totalEntries {
            let shotId = String(format: "shot-%03d", idx + 1)
            let start = nowMs - Int64(idx + 1) * 60_000
            let obs = BrewJournalObservation(
                id: shotId,
                curveId: "factory-v3-001",
                startedAtMs: start,
                endedAtMs: start + 28_000,
                elapsedMs: 28_000,
                status: .ended,
                reason: "TARGET_WEIGHT",
                weightHundredthsGram: 3_600,
                observedMachineElapsedSeconds: 28,
                timingEvidenceVersion: 1,
                machineTimingInterrupted: false,
                slot: 1
            )
            entries.append(BrewJournalEntry(observation: obs, notes: BrewJournalNotes()))
            // Populate samples on key boundary indices including #50 and #200 to verify physics diagnostics reach 200.
            if idx == 0 || idx == 49 || idx == 199 {
                samplesById[shotId] = samplePoints
            }
        }

        // A. Direct DomainReadOnlyQuery defaults to 50 and caps at 200.
        #expect(DomainReadOnlyQuery.extractionHistoryDefaultLimit == 50)
        #expect(DomainReadOnlyQuery.extractionHistoryMaxLimit == 200)

        let directDefault = try parseJSONObject(DomainReadOnlyQuery.extractionHistory(entries: entries))
        let directDefaultItems = try #require(directDefault["items"] as? [[String: Any]])
        #expect(directDefaultItems.count == 50)
        #expect((directDefault["total"] as? NSNumber)?.intValue == totalEntries)
        #expect((directDefault["truncated"] as? Bool) == true)
        #expect((directDefault["nextOffset"] as? NSNumber)?.intValue == 50)

        let directMax = try parseJSONObject(DomainReadOnlyQuery.extractionHistory(entries: entries, limit: 200))
        let directMaxItems = try #require(directMax["items"] as? [[String: Any]])
        #expect(directMaxItems.count == 200)
        #expect((directMax["truncated"] as? Bool) == true)
        #expect((directMax["nextOffset"] as? NSNumber)?.intValue == 200)

        let directOverCap = try parseJSONObject(DomainReadOnlyQuery.extractionHistory(entries: entries, limit: 500))
        let directOverCapItems = try #require(directOverCap["items"] as? [[String: Any]])
        #expect(directOverCapItems.count == 200)

        // B. AiToolRegistry.extraction_history matches DomainReadOnlyQuery 1:1 (default 50, max 200, physics up to 200).
        let ds = StubHistoryDataSource(entries: entries, samplesByShotId: samplesById)
        let registry = AiToolRegistry(dataSource: ds)
        let ctx = AiToolExecutionContext(
            profile: AiProviderPresetCatalog.defaultDeepSeekProfile(),
            scope: AiReadOnlyToolScope(capturedAtEpochMs: nowMs)
        )

        let toolDefaultRes = await registry.execute(
            call: AiToolCall(id: "h-def", name: AiToolName.extractionHistory.rawValue, argumentsJSON: "{}"),
            context: ctx
        )
        #expect(toolDefaultRes.isError == false)
        let toolDefaultObj = try parseJSONObject(toolDefaultRes.contentJSON)
        let toolDefaultItems = try #require(toolDefaultObj["items"] as? [[String: Any]])
        #expect(toolDefaultItems.count == 50)
        #expect((toolDefaultObj["nextOffset"] as? NSNumber)?.intValue == 50)
        #expect(toolDefaultItems[49][ShotPhysicsSummary.JSONKey.physicsDiagnostics] is [String: Any])

        let toolMaxRes = await registry.execute(
            call: AiToolCall(id: "h-200", name: AiToolName.extractionHistory.rawValue, argumentsJSON: #"{"limit":200}"#),
            context: ctx
        )
        #expect(toolMaxRes.isError == false)
        let toolMaxObj = try parseJSONObject(toolMaxRes.contentJSON)
        let toolMaxItems = try #require(toolMaxObj["items"] as? [[String: Any]])
        #expect(toolMaxItems.count == 200)
        #expect((toolMaxObj["nextOffset"] as? NSNumber)?.intValue == 200)
        #expect(toolMaxItems[199]["shotId"] as? String == "shot-200")
        #expect(toolMaxItems[199][ShotPhysicsSummary.JSONKey.physicsDiagnostics] is [String: Any])

        let toolOverCapRes = await registry.execute(
            call: AiToolCall(id: "h-999", name: AiToolName.extractionHistory.rawValue, argumentsJSON: #"{"limit":999}"#),
            context: ctx
        )
        let toolOverCapObj = try parseJSONObject(toolOverCapRes.contentJSON)
        let toolOverCapItems = try #require(toolOverCapObj["items"] as? [[String: Any]])
        #expect(toolOverCapItems.count == 200)

        let toolTailRes = await registry.execute(
            call: AiToolCall(id: "h-tail", name: AiToolName.extractionHistory.rawValue, argumentsJSON: #"{"offset":200,"limit":200}"#),
            context: ctx
        )
        let toolTailObj = try parseJSONObject(toolTailRes.contentJSON)
        let toolTailItems = try #require(toolTailObj["items"] as? [[String: Any]])
        #expect(toolTailItems.count == 40)
        #expect((toolTailObj["truncated"] as? Bool) == false)
        #expect(toolTailObj["nextOffset"] is NSNull)
    }
}
