import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiProtocol

/// Non-blocking async-gated `URLProtocol` for concurrency tests.
/// Unlike blocking inside `startLoading()` (which stalls CFNetwork's shared serial CustomProtocols queue),
/// this protocol dispatches the gate wait onto a concurrent global queue so multiple in-flight requests
/// (automatic shot review, chat/compaction, paid OCR) truly execute concurrently and respond to
/// `stopLoading()` cancellation immediately.
private final class AsyncGatedURLProtocol: URLProtocol, @unchecked Sendable {
    enum ResponseAction: Sendable {
        case sse(chunks: [Data])
        case data(statusCode: Int, headers: [String: String], body: Data)
    }

    struct RouteConfig: Sendable {
        let onEnter: @Sendable () -> Void
        let waitForRelease: @Sendable () -> Void
        let buildResponse: @Sendable () -> ResponseAction
    }

    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var routes: [String: RouteConfig] = [:]
        var requestCounts: [String: Int] = [:]
    }

    private final class StopFlag: @unchecked Sendable {
        let lock = NSLock()
        var stopped = false
        var isStopped: Bool { lock.withLock { stopped } }
        func markStopped() { lock.withLock { stopped = true } }
    }

    private static let registry = Registry()
    private static let gateQueue = DispatchQueue(
        label: "io.openhoyi.tests.async-gated-url",
        qos: .utility,
        attributes: .concurrent
    )
    static let routeHeader = "X-Hoyi-Async-Gate-Route"

    private let stopFlag = StopFlag()

    static func register(routeId: String, config: RouteConfig) {
        registry.lock.withLock {
            registry.routes[routeId] = config
            registry.requestCounts[routeId] = 0
        }
    }

    static func unregister(routeId: String) {
        registry.lock.withLock {
            registry.routes.removeValue(forKey: routeId)
            registry.requestCounts.removeValue(forKey: routeId)
        }
    }

    static func requestCount(for routeId: String) -> Int {
        registry.lock.withLock {
            registry.requestCounts[routeId] ?? 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let routeId = request.value(forHTTPHeaderField: Self.routeHeader) ?? ""
        let config: RouteConfig? = Self.registry.lock.withLock {
            Self.registry.requestCounts[routeId, default: 0] += 1
            return Self.registry.routes[routeId]
        }
        guard let config else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        let url = request.url ?? URL(string: "https://stub.invalid")!
        let flag = stopFlag
        Self.gateQueue.async { [weak self] in
            config.onEnter()
            config.waitForRelease()
            guard let self, !flag.isStopped else { return }
            let action = config.buildResponse()
            guard !flag.isStopped else { return }

            switch action {
            case .sse(let chunks):
                guard let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream; charset=utf-8"]
                ) else {
                    self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                    return
                }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                for chunk in chunks {
                    guard !flag.isStopped else { return }
                    self.client?.urlProtocol(self, didLoad: chunk)
                }
                guard !flag.isStopped else { return }
                self.client?.urlProtocolDidFinishLoading(self)

            case .data(let statusCode, let headers, let body):
                guard let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                ) else {
                    self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                    return
                }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !body.isEmpty {
                    guard !flag.isStopped else { return }
                    self.client?.urlProtocol(self, didLoad: body)
                }
                guard !flag.isStopped else { return }
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    override func stopLoading() {
        stopFlag.markStopped()
    }
}

@Suite("M5b Task 8: Backup-Restore Concurrency Barrier & Stale-Callback Isolation")
struct M5bRestoreConcurrencyTests {
    // MARK: - Helpers

    private struct EmptyReadOnlySource: AiReadOnlyDataSource {
        func currentStatusSnapshot() async -> (
            machine: DomainReadOnlyQuery.MachineStatusSnapshot,
            scale: DomainReadOnlyQuery.ScaleStatusSnapshot
        ) {
            (
                DomainReadOnlyQuery.MachineStatusSnapshot(connectionStatus: "disconnected", connectionState: "disconnected"),
                DomainReadOnlyQuery.ScaleStatusSnapshot(connectionStatus: "disconnected", connectionState: "disconnected")
            )
        }

        func machineContextSnapshot() async -> DomainReadOnlyQuery.MachineContextSnapshot {
            DomainReadOnlyQuery.MachineContextSnapshot(connectionStatus: "disconnected", connectionState: "disconnected")
        }

        func curveSummaries() async -> [DomainReadOnlyQuery.CurveSummary] { [] }
        func customCurveDocument(id: String) async -> CustomCurveDocument? { nil }
        func factoryCurve(id: String) async -> FactoryCurve? { nil }
        func beansSnapshot() async -> AiBeansReadOnlySnapshot { AiBeansReadOnlySnapshot() }
        func curveSequencesSnapshot() async -> AiCurveSequencesReadOnlySnapshot { AiCurveSequencesReadOnlySnapshot() }
        func curveSequenceDocument(id: String) async -> CurveSequenceDocument? { nil }
        func extractionHistoryEntries() async -> [BrewJournalEntry] { [] }
        func loadExtractionSamples(shotId: String) async throws -> [ShotPoint] { [] }

        func validateCurveProposal(argumentsJSON: String, availableImageIds: Set<String>) async throws -> DomainCustomCurveProposal {
            throw DomainProposalValidationError.unavailable("unused")
        }

        func validateSequenceProposal(argumentsJSON: String) async throws -> DomainSequenceProposal {
            throw DomainProposalValidationError.unavailable("unused")
        }

        func validateBrewReviewProposal(argumentsJSON: String, selectedHistoryId: String?) async throws -> DomainBrewReviewProposal {
            throw DomainProposalValidationError.unavailable("unused")
        }
    }

    private func makeSandbox(mode: AppRuntimeMode = .live, tag: String) throws -> (base: URL, sandbox: StorageSandbox) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("m5b-restore-\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let sandbox = StorageSandbox(mode: mode, baseDirectory: base)
        try sandbox.prepareDirectories()
        return (base, sandbox)
    }

    private func makeAsyncGatedTransport(keyStore: AiKeyStore, routeId: String) -> AiSafeTransport {
        AiSafeTransport(
            keyStore: keyStore,
            protocolClasses: [AsyncGatedURLProtocol.self],
            extraStaticHeaders: [AsyncGatedURLProtocol.routeHeader: routeId],
            retryPolicy: AiRetryPolicy(sleepNanoseconds: { _ in })
        )
    }

    private func makeSamplePoints(count: Int = 40) -> [ShotPoint] {
        (0..<count).map { (idx: Int) -> ShotPoint in
            let elapsedMs = Int64(idx) * 250
            let pressure = min(90, 25 + idx)
            let water = idx * 4
            let weight = idx * 25
            let beverage = idx * 20
            return ShotPoint(
                elapsedMs: elapsedMs,
                pressureTenthsBar: pressure,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: water,
                temperatureHundredthsC: 9350,
                weightHundredthsGram: weight,
                scaleFlowHundredths: 160,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: beverage,
                beverageSource: .confirmed,
                beverageSegmentId: 0,
                brewCompensationTenthsC: 5
            )
        }
    }

    private func makeDeepSeekSSE(text: String) -> [Data] {
        let encoded = try! JSONSerialization.data(withJSONObject: [text], options: [])
        let escaped = String(String(decoding: encoded, as: UTF8.self).dropFirst().dropLast())
        let c1 = "data: {\"choices\":[{\"delta\":{\"content\":\(escaped)},\"finish_reason\":null}]}\n\n"
        let c2 = "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"
        let done = "data: [DONE]\n\n"
        return [Data(c1.utf8), Data(c2.utf8), Data(done.utf8)]
    }

    private func makeMinimalValidPDF() -> Data {
        let content = """
        %PDF-1.4
        1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj
        3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >> endobj
        xref
        0 4
        0000000000 65535 f 
        0000000009 00000 n 
        0000000058 00000 n 
        0000000115 00000 n 
        trailer << /Size 4 /Root 1 0 R >>
        startxref
        190
        %%EOF
        """
        return Data(content.utf8)
    }

    private func makeValidCurveDocument(name: String) -> CustomCurveDocument {
        CustomCurveDocument(
            id: CustomCurveDocument.newId(),
            name: name,
            temperatureC: 93,
            targetHundredthsGram: 3_600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: 85, waterTenthsMl: 250),
            ],
            totalWaterLimitMl: 45,
            configuration: CustomCurveDocument.Configuration(
                pressureLogic: false,
                variableFlowLogic: false,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 4,
                firstDurationSeconds: 0,
                compensationHundredthsGram: 200,
                inactiveStages: [
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                ]
            )
        )
    }

    // MARK: - 1. Full Restore Concurrency Barrier (Review + Chat + Paid OCR + Tokens + Proposals + Ticket)

    @Test("restoreBarrierCancelsInFlightReviewChatAndOcrInvalidatesTokensAndReloadsCleanly")
    func restoreBarrierCancelsInFlightReviewChatAndOcrInvalidatesTokensAndReloadsCleanly() async throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)

        // 1. Build backup archive from an independent source sandbox with a different ledger & ai_reasoning = "max".
        let (srcBase, srcSandbox) = try makeSandbox(mode: .live, tag: "src")
        defer { try? FileManager.default.removeItem(at: srcBase) }

        let srcPrefs = PreferencesStore(sandbox: srcSandbox)
        try await AiReasoningEffort.max.save(to: srcPrefs)

        let srcHistory = try ShotHistoryStore(sandbox: srcSandbox)
        let restoredShotId = try await srcHistory.begin(curveId: "factory-v3-001", atMs: nowMs - 120_000, slot: 7)
        _ = try await srcHistory.observeRunning()
        try await srcHistory.saveSamples(id: restoredShotId, points: makeSamplePoints(count: 24))
        try await srcHistory.transition(status: .ended, reason: "manual", weightHundredthsGram: 3_600, atMs: nowMs - 92_000)

        let srcAttempts = ShotReviewAttemptsStore(sandbox: srcSandbox)
        await srcAttempts.publishRetained([restoredShotId])
        #expect(await srcAttempts.reserve(shotId: restoredShotId) == true)
        try await srcAttempts.finish(
            shotId: restoredShotId,
            result: ShotReviewResult(status: .ready, text: "恢复亮点\n恢复偏差\n恢复建议")
        )

        let backupZipURL = srcBase.appendingPathComponent("m5b-restore-fixture.zip")
        let srcBackupEngine = AppBackupEngine(
            sandbox: srcSandbox,
            preferencesStore: srcPrefs,
            shotHistoryStore: srcHistory
        )
        _ = try await srcBackupEngine.exportBackup(
            kind: .manual,
            appInfo: AppBackupAppInfo(versionName: "1.0.0", versionCode: 1, buildType: "live"),
            to: backupZipURL
        )

        // 2. Prepare live target sandbox with custom AI profiles (in ai/), ai_reasoning = "low", and an active shot.
        let (targetBase, targetSandbox) = try makeSandbox(mode: .live, tag: "target")
        defer { try? FileManager.default.removeItem(at: targetBase) }

        let targetPrefs = PreferencesStore(sandbox: targetSandbox)
        try await AiReasoningEffort.low.save(to: targetPrefs)

        let targetHistory = try ShotHistoryStore(sandbox: targetSandbox)
        let inFlightShotId = try await targetHistory.begin(curveId: "factory-v3-002", atMs: nowMs - 60_000, slot: 7)
        _ = try await targetHistory.observeRunning()
        try await targetHistory.saveSamples(id: inFlightShotId, points: makeSamplePoints(count: 30))
        try await targetHistory.transition(status: .ended, reason: "manual", weightHundredthsGram: 3_400, atMs: nowMs - 33_000)

        let targetCurveStore = try CustomCurveStore(sandbox: targetSandbox)
        let targetAttempts = ShotReviewAttemptsStore(sandbox: targetSandbox)
        await targetAttempts.publishRetained([inFlightShotId])

        let vault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(sandbox: targetSandbox, vault: vault)
        let profileStore = try AiProviderProfileStore(sandbox: targetSandbox, keyStore: keyStore)
        let deepSeekId = AiProviderPresetCatalog.builtInDeepSeekProfileId
        let customClaude = AiProviderProfile(
            id: "claude-custom-keep",
            name: "Claude Custom Keep",
            protocolKind: .anthropicNative,
            baseURL: "https://api.anthropic.com",
            modelId: "claude-sonnet-4-20250514",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        _ = try await profileStore.upsertProfile(customClaude)
        _ = try keyStore.save(apiKey: "sk-live-restore-barrier-key-1234", forProfileId: deepSeekId)

        let reviewPrefs = ShotReviewPreferences(preferencesStore: targetPrefs, vault: vault, keyStore: keyStore)
        _ = try await reviewPrefs.enable(forProfileId: deepSeekId)

        let sessionStore = AiSessionStore(sandbox: targetSandbox, keyStore: keyStore)
        let attachmentVault = AiAttachmentVault(sandbox: targetSandbox, keyStore: keyStore)
        let imageVault = AiPrivateImageVault(sandbox: targetSandbox, keyStore: keyStore)
        let usageStore = AiUsageStore(sandbox: targetSandbox)

        // Stage a shared DomainEditorDraftTokens curve token, a pending proposal, and a one-shot completion ticket.
        let draftTokens = DomainEditorDraftTokens.shared
        let proposalCoordinators = AiProposalSessionCoordinators(draftTokens: draftTokens)
        let completionTicket = CompletionShotReview()

        let demoCurve = makeValidCurveDocument(name: "恢复前待保存草稿")
        let curveProposal = DomainCustomCurveProposal(
            operation: .create,
            before: nil,
            after: demoCurve,
            expectedRevision: await targetCurveStore.aiWriteSnapshot(id: nil).revision
        )
        let curveToken = try await draftTokens.putCurve(
            proposal: curveProposal,
            store: targetCurveStore,
            originCurrent: { true }
        )
        let stagedProposal = await proposalCoordinators.stageCurve(curveProposal, draftToken: curveToken)
        #expect(stagedProposal != nil)
        let issuedTicket = await completionTicket.issue(
            completionShotId: inFlightShotId,
            keyRevision: keyStore.revision
        )
        #expect(issuedTicket != nil)

        // Set up 3 truly concurrent non-blocking async URLProtocol gates (shot review, chat, paid OCR).
        let reviewRoute = "barrier-review-\(UUID().uuidString)"
        let chatRoute = "barrier-chat-\(UUID().uuidString)"
        let ocrRoute = "barrier-ocr-\(UUID().uuidString)"
        defer {
            AsyncGatedURLProtocol.unregister(routeId: reviewRoute)
            AsyncGatedURLProtocol.unregister(routeId: chatRoute)
            AsyncGatedURLProtocol.unregister(routeId: ocrRoute)
        }

        let (reviewEnteredStream, reviewEnteredCont) = AsyncStream<Void>.makeStream()
        let (chatEnteredStream, chatEnteredCont) = AsyncStream<Void>.makeStream()
        let (ocrEnteredStream, ocrEnteredCont) = AsyncStream<Void>.makeStream()

        let releaseReview = DispatchSemaphore(value: 0)
        let releaseChat = DispatchSemaphore(value: 0)
        let releaseOcr = DispatchSemaphore(value: 0)

        let allowPostRestoreReview = AtomicBox(false)
        let reviewAttemptsFileURL = await targetAttempts.fileURL
        let sawPendingBeforeBarrier = AtomicBox(false)

        AsyncGatedURLProtocol.register(
            routeId: reviewRoute,
            config: AsyncGatedURLProtocol.RouteConfig(
                onEnter: {
                    if allowPostRestoreReview.get() { return }
                    if let data = try? Data(contentsOf: reviewAttemptsFileURL),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let row = obj[inFlightShotId] as? [String: Any],
                       (row["status"] as? String) == "PENDING" {
                        sawPendingBeforeBarrier.set(true)
                    }
                    reviewEnteredCont.yield()
                    reviewEnteredCont.finish()
                },
                waitForRelease: {
                    if allowPostRestoreReview.get() { return }
                    _ = releaseReview.wait(timeout: .now() + 5.0)
                },
                buildResponse: {
                    if allowPostRestoreReview.get() {
                        return .sse(chunks: self.makeDeepSeekSSE(
                            text: #"{"good":"恢复后亮点","deviation":"恢复后偏差","nextCup":"恢复后建议"}"#
                        ))
                    }
                    return .sse(chunks: self.makeDeepSeekSSE(
                        text: #"{"good":"旧回调绝不可写入","deviation":"旧回调","nextCup":"旧回调"}"#
                    ))
                }
            )
        )

        AsyncGatedURLProtocol.register(
            routeId: chatRoute,
            config: AsyncGatedURLProtocol.RouteConfig(
                onEnter: {
                    chatEnteredCont.yield()
                    chatEnteredCont.finish()
                },
                waitForRelease: {
                    _ = releaseChat.wait(timeout: .now() + 5.0)
                },
                buildResponse: {
                    .sse(chunks: self.makeDeepSeekSSE(text: "旧对话响应绝不应落盘"))
                }
            )
        )

        AsyncGatedURLProtocol.register(
            routeId: ocrRoute,
            config: AsyncGatedURLProtocol.RouteConfig(
                onEnter: {
                    ocrEnteredCont.yield()
                    ocrEnteredCont.finish()
                },
                waitForRelease: {
                    _ = releaseOcr.wait(timeout: .now() + 5.0)
                },
                buildResponse: {
                    .data(
                        statusCode: 200,
                        headers: ["Content-Type": "application/json"],
                        body: Data(#"{"text":"stale ocr text","pages":1,"incomplete":false}"#.utf8)
                    )
                }
            )
        )

        let reviewController = AutomaticShotReviewController(
            attemptsStore: targetAttempts,
            preferences: reviewPrefs,
            profileStore: profileStore,
            keyStore: keyStore,
            transport: makeAsyncGatedTransport(keyStore: keyStore, routeId: reviewRoute)
        )
        let chatTransport = makeAsyncGatedTransport(keyStore: keyStore, routeId: chatRoute)
        let toolRegistry = AiToolRegistry(
            dataSource: EmptyReadOnlySource(),
            proposals: proposalCoordinators
        )
        let chatEngine = AiChatEngine(
            profileStore: profileStore,
            keyStore: keyStore,
            sessionStore: sessionStore,
            usageStore: usageStore,
            transport: chatTransport,
            toolExecutor: toolRegistry,
            proposalCoordinators: proposalCoordinators
        )
        let ocrClient = AiDocumentOcrClient(transport: makeAsyncGatedTransport(keyStore: keyStore, routeId: ocrRoute))
        let attachmentConversation = AiAttachmentConversation(
            sandbox: targetSandbox,
            attachmentVault: attachmentVault,
            imageVault: imageVault,
            keyStore: keyStore,
            ocrClient: ocrClient
        )

        let activeProfile = await profileStore.activeProfile()
        let stagedDoc = try await attachmentConversation.stageDocument(
            data: makeMinimalValidPDF(),
            displayName: "brew-notes.pdf",
            fileExtension: "pdf",
            profile: activeProfile,
            autoExtractOffline: false
        )
        #expect(stagedDoc.ocrRecord?.status == .staged)

        // 3. Launch all 3 in-flight operations genuinely in parallel!
        let inFlightReviewTask = Task {
            await reviewController.reviewShotIfEligible(
                shotId: inFlightShotId,
                status: .ended,
                observedRunning: true,
                machineTimingInterrupted: false,
                points: makeSamplePoints(count: 30)
            )
        }
        let inFlightChatTask = Task<Result<AiTurnOutcome, Error>, Never> {
            do {
                return .success(try await chatEngine.sendTurn(AiTurnInput(text: "分析当前压力曲线")))
            } catch {
                return .failure(error)
            }
        }
        let inFlightOcrTask = Task<Result<AiPreparedAttachment, Error>, Never> {
            do {
                return .success(try await attachmentConversation.confirmDeepSeekCloudOcr(
                    attachmentId: stagedDoc.id,
                    profile: activeProfile
                ))
            } catch {
                return .failure(error)
            }
        }

        // Wait until all 3 concurrent requests are actively blocked inside the transport layer.
        for await _ in reviewEnteredStream { break }
        for await _ in chatEnteredStream { break }
        for await _ in ocrEnteredStream { break }
        #expect(sawPendingBeforeBarrier.get() == true)

        // 4. Execute the exact pre-restore concurrency barrier (`prepareForBackupRestore`).
        await chatEngine.cancelActiveTurn()
        await attachmentConversation.cancelAllActiveExtractions()
        let cancelReviewTask = Task {
            await reviewController.cancelAllForBackupRestore()
        }
        await draftTokens.invalidateAll()
        await proposalCoordinators.cancelAll()
        await completionTicket.invalidate()

        // Release blocked network stubs right after cancellation latches so late callbacks try to land!
        releaseReview.signal()
        releaseChat.signal()
        releaseOcr.signal()

        await cancelReviewTask.value
        let reviewOutcome = await inFlightReviewTask.value
        let chatResult = await inFlightChatTask.value
        let ocrResult = await inFlightOcrTask.value

        #expect(reviewOutcome == .cancelledForBackupRestore)
        if case .failure(let err) = chatResult {
            #expect((err as? AiFailure)?.kind == .cancelled)
        } else {
            Issue.record("Expected in-flight chat turn to cancel cleanly on backup restore barrier")
        }
        if case .failure(let err) = ocrResult {
            #expect((err as? AiFailure)?.kind == .ocrUnknown)
        } else {
            Issue.record("Expected in-flight DeepSeek OCR to converge to .ocrUnknown on backup restore barrier")
        }
        #expect(await attachmentConversation.ocrRecord(for: stagedDoc.id)?.status == .unknown)
        #expect(AsyncGatedURLProtocol.requestCount(for: ocrRoute) == 1)

        // 5. Execute real `AppBackupEngine.restoreBackup` swapping ledger, history, and `ai_reasoning = "max"`.
        let targetBackupEngine = AppBackupEngine(
            sandbox: targetSandbox,
            preferencesStore: targetPrefs,
            shotHistoryStore: targetHistory
        )
        _ = try await targetBackupEngine.restoreBackup(
            from: backupZipURL,
            isDeviceOperationActive: false
        )

        // 6. Execute post-restore reload (`reloadAfterBackupRestore`).
        let reloadedHistory = try ShotHistoryStore(sandbox: targetSandbox)
        let retainedIds = Set((await reloadedHistory.entries()).map(\.id))
        await targetAttempts.reloadFromDisk()
        await targetAttempts.publishRetained(retainedIds)
        await reviewController.resumeAfterBackupRestore()
        let reloadedEffort = try await AiReasoningEffort.load(from: targetPrefs)

        // 7. Verify ALL post-restore invariants:
        // (a) Restored ledger is intact & stale in-flight shot review NEVER overwrote it!
        #expect(await targetAttempts.read(shotId: restoredShotId) == ShotReviewResult(
            status: .ready,
            text: "恢复亮点\n恢复偏差\n恢复建议"
        ))
        #expect(await targetAttempts.read(shotId: inFlightShotId) == nil)

        // (b) Pre-restore draft token fails with `.draftExpired`, proposals cleared, completion ticket cleared!
        await #expect(throws: DomainProposalValidationError.draftExpired("Curve editor draft expired; reopen the card")) {
            _ = try await draftTokens.saveCurve(
                token: curveToken,
                edited: demoCurve,
                store: targetCurveStore
            )
        }
        #expect(await proposalCoordinators.snapshot().totalPendingCount == 0)
        #expect(await completionTicket.peek() == nil)

        // (c) `<root>/ai/provider_profiles_v1.json` stays untouched by backup restore!
        let reloadedProfiles = try AiProviderProfileStore(sandbox: targetSandbox, keyStore: keyStore)
        let allProfilesAfterRestore = await reloadedProfiles.allProfiles()
        #expect(allProfilesAfterRestore.contains(where: { $0.id == "claude-custom-keep" }))

        // (d) Restored `PreferenceGroup.aiReasoning` == `.max`!
        #expect(reloadedEffort == .max)

        // (e) Cancelled chat turn never persisted a bogus row to `AiSessionStore`!
        #expect(try await chatEngine.loadActiveSession() == .empty)

        // (f) After `resumeAfterBackupRestore()`, a fresh post-restore shot can be reviewed cleanly!
        allowPostRestoreReview.set(true)
        let postRestoreShotId = try await reloadedHistory.begin(curveId: "factory-v3-003", atMs: nowMs - 10_000, slot: 7)
        _ = try await reloadedHistory.observeRunning()
        try await reloadedHistory.saveSamples(id: postRestoreShotId, points: makeSamplePoints(count: 24))
        try await reloadedHistory.transition(status: .ended, reason: "manual", weightHundredthsGram: 3_500, atMs: nowMs)

        let postRetained = Set((await reloadedHistory.entries()).map(\.id))
        await targetAttempts.publishRetained(postRetained)
        let postOutcome = await reviewController.reviewShotIfEligible(
            shotId: postRestoreShotId,
            status: .ended,
            observedRunning: true,
            machineTimingInterrupted: false,
            points: makeSamplePoints(count: 24)
        )
        #expect(postOutcome == .finalized(ShotReviewResult(
            status: .ready,
            text: "恢复后亮点\n恢复后偏差\n恢复后建议"
        )))
    }

    // MARK: - 2. In-Flight 200k Compaction Cancelled by Restore Barrier Preserves History Losslessly

    @Test("restoreBarrierCancelsInFlightCompactionWithoutLosingPersistedHistory")
    func restoreBarrierCancelsInFlightCompactionWithoutLosingPersistedHistory() async throws {
        let (base, sandbox) = try makeSandbox(mode: .live, tag: "compact")
        defer { try? FileManager.default.removeItem(at: base) }

        let vault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(sandbox: sandbox, vault: vault)
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        // 16,384 window -> workingBudget 15,564, compactionThreshold 12,451, maxCompactionInput ~12,800.
        let compactProfile = AiProviderProfile(
            id: "compact-window-test",
            name: "Compact Window Profile",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-4.1",
            supportsVision: false,
            supportsReasoningEffort: false,
            contextWindowTokens: 16_384
        )
        _ = try await profileStore.upsertProfile(compactProfile)
        _ = try await profileStore.setActiveProfile(id: compactProfile.id)
        _ = try keyStore.save(apiKey: "sk-compact-restore-test-key-1234", forProfileId: compactProfile.id)

        let sessionStore = AiSessionStore(sandbox: sandbox, keyStore: keyStore)
        let usageStore = AiUsageStore(sandbox: sandbox)

        // Two turns: turn 1 (~7,000 non-ASCII tokens -> compacted) + turn 2 (~5,600 non-ASCII tokens -> retained tail)
        // Combined > 12,451 trigger while turn 1 stays safely under maxCompactionInputTokens!
        var history = AiProtocolHistory.empty()
        let turn1Text = String(repeating: "萃取压力流速记录", count: 900) // ~7,200 non-ASCII tokens
        let turn2Text = String(repeating: "烘焙豆风味参数", count: 800)   // ~5,600 non-ASCII tokens
        try history.append(AiCanonicalMessage(role: .user, text: turn1Text))
        try history.append(AiCanonicalMessage(role: .assistant, text: "已记录第一轮数据"))
        try history.append(AiCanonicalMessage(role: .user, text: turn2Text))
        try history.append(AiCanonicalMessage(role: .assistant, text: "已记录第二轮数据"))

        let seededSnapshot = AiChatSessionSnapshot(
            profileId: compactProfile.id,
            modelId: compactProfile.modelId,
            protocolHistory: history,
            transcript: [
                AiTranscriptMessage(role: .user, text: "第一轮问题"),
                AiTranscriptMessage(role: .assistant, text: "第一轮回答"),
                AiTranscriptMessage(role: .user, text: "第二轮问题"),
                AiTranscriptMessage(role: .assistant, text: "第二轮回答"),
            ],
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1_000)
        )
        try await sessionStore.save(
            payload: try seededSnapshot.encodedData(),
            forProfileId: compactProfile.id,
            modelId: compactProfile.modelId
        )

        let routeId = "barrier-compact-\(UUID().uuidString)"
        defer { AsyncGatedURLProtocol.unregister(routeId: routeId) }

        let (enteredStream, enteredCont) = AsyncStream<Void>.makeStream()
        let releaseCompaction = DispatchSemaphore(value: 0)
        AsyncGatedURLProtocol.register(
            routeId: routeId,
            config: AsyncGatedURLProtocol.RouteConfig(
                onEnter: {
                    enteredCont.yield()
                    enteredCont.finish()
                },
                waitForRelease: {
                    _ = releaseCompaction.wait(timeout: .now() + 5.0)
                },
                buildResponse: {
                    .sse(chunks: self.makeDeepSeekSSE(text: "stale compacted summary"))
                }
            )
        )

        let engine = AiChatEngine(
            profileStore: profileStore,
            keyStore: keyStore,
            sessionStore: sessionStore,
            usageStore: usageStore,
            transport: makeAsyncGatedTransport(keyStore: keyStore, routeId: routeId),
            toolExecutor: AiToolRegistry(dataSource: EmptyReadOnlySource())
        )

        let compactTurnTask = Task<Result<AiTurnOutcome, Error>, Never> {
            do {
                return .success(try await engine.sendTurn(AiTurnInput(text: "继续分析下一杯")))
            } catch {
                return .failure(error)
            }
        }

        for await _ in enteredStream { break }
        await engine.cancelActiveTurn()
        releaseCompaction.signal()

        let result = await compactTurnTask.value
        if case .failure(let err) = result {
            #expect((err as? AiFailure)?.kind == .cancelled)
        } else {
            Issue.record("Expected in-flight compaction turn to cancel cleanly")
        }

        // Persisted encrypted session MUST remain 100% identical to the pre-compaction snapshot!
        let reloaded = try await engine.loadActiveSession()
        #expect(reloaded == .ready(seededSnapshot))
    }

    // MARK: - 3. Mock Sandbox Backup Restore Invalidates All 4 Demo Tokens & Never Touches Live Sandbox

    @Test("mockSandboxRestoreInvalidatesAllFourDemoTokensAndIsolatesLiveDirectory")
    func mockSandboxRestoreInvalidatesAllFourDemoTokensAndIsolatesLiveDirectory() async throws {
        let sharedBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("m5b-mock-restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sharedBase) }

        let liveSandbox = StorageSandbox(mode: .live, baseDirectory: sharedBase)
        let mockSandbox = StorageSandbox(mode: .mock, baseDirectory: sharedBase)
        try liveSandbox.prepareDirectories()
        try mockSandbox.prepareDirectories()

        // Drop a sentinel in live/ to guarantee Mock backup/restore never touches live/.
        let liveSentinelURL = liveSandbox.filesDirectory.appendingPathComponent("live_sentinel.txt")
        let sentinelData = Data("live-untouched".utf8)
        try sentinelData.write(to: liveSentinelURL)

        // Create a backup archive from an isolated Mock source sandbox.
        let (backupSrcBase, backupSrcSandbox) = try makeSandbox(mode: .mock, tag: "mock-src")
        defer { try? FileManager.default.removeItem(at: backupSrcBase) }

        let srcPrefs = PreferencesStore(sandbox: backupSrcSandbox)
        try await AiReasoningEffort.max.save(to: srcPrefs)
        let srcAttempts = ShotReviewAttemptsStore(sandbox: backupSrcSandbox)
        await srcAttempts.publishRetained(["mock-restored-99"])
        #expect(await srcAttempts.reserve(shotId: "mock-restored-99") == true)
        try await srcAttempts.finish(
            shotId: "mock-restored-99",
            result: ShotReviewResult(status: .ready, text: "Mock恢复亮点\nMock恢复偏差\nMock恢复建议")
        )
        let mockBackupZip = backupSrcBase.appendingPathComponent("mock-backup.zip")
        _ = try await AppBackupEngine(sandbox: backupSrcSandbox, preferencesStore: srcPrefs)
            .exportBackup(
                kind: .manual,
                appInfo: AppBackupAppInfo(versionName: "1.0.0", versionCode: 1, buildType: "mock"),
                to: mockBackupZip
            )

        // Stage all 4 real DomainBridge draft tokens inside mock-sandbox/ via AiMockDemoEngine.
        let localTokens = DomainEditorDraftTokens()
        let mockStores = try AiMockSandboxStores(sandbox: mockSandbox, draftTokens: localTokens)
        let mockEngine = AiMockDemoEngine(stores: mockStores)

        let curve = try await mockEngine.makeDemoCurveProposal()
        let bean = try await mockEngine.makeDemoBeanProposal()
        let sequence = try await mockEngine.makeDemoSequenceProposal()
        let review = try await mockEngine.makeDemoBrewReviewProposal()

        let countsBefore = await localTokens.activeCounts()
        #expect(countsBefore == (1, 1, 1, 1))

        // Execute pre-restore barrier & restore inside mock-sandbox/.
        await localTokens.invalidateAll()
        let mockPrefs = PreferencesStore(sandbox: mockSandbox)
        let mockBackupEngine = AppBackupEngine(sandbox: mockSandbox, preferencesStore: mockPrefs)
        _ = try await mockBackupEngine.restoreBackup(from: mockBackupZip, isDeviceOperationActive: false)

        // All 4 pre-restore tokens MUST be expired!
        let countsAfter = await localTokens.activeCounts()
        #expect(countsAfter == (0, 0, 0, 0))
        #expect(await localTokens.isCurveAvailable(token: curve.draftToken) == false)
        #expect(await localTokens.isBeanAvailable(token: bean.draftToken) == false)
        #expect(await localTokens.isSequenceAvailable(token: sequence.draftToken) == false)
        #expect(await localTokens.isReviewAvailable(token: review.draftToken) == false)

        // Reload restored Mock ledger & reasoning effort cleanly.
        await mockStores.shotReviewAttempts.reloadFromDisk()
        #expect(await mockStores.shotReviewAttempts.read(shotId: "mock-restored-99")?.status == .ready)
        #expect(try await AiReasoningEffort.load(from: mockPrefs) == .max)

        // Live sentinel stays 100% intact!
        #expect(try Data(contentsOf: liveSentinelURL) == sentinelData)
    }
}
