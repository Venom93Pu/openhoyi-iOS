import Foundation
import HoyiData

/// Outcome returned by `AutomaticShotReviewController.reviewShotIfEligible(...)`.
public enum AutomaticShotReviewOutcome: Equatable, Sendable {
    /// Shot was ineligible, unauthorized, mock-gated, or missing credentials (ledger untouched).
    case skipped
    /// Shot already had a persisted ledger entry (`PENDING`/`READY`/`FAILED`/`UNKNOWN`) or was not retained (never replayed).
    case alreadyAttemptedOrUnretained
    /// In-flight review was aborted for backup restore; ledger was NOT written back.
    case cancelledForBackupRestore
    /// Completed and persisted terminal ledger result (`READY`, `FAILED`, or `UNKNOWN`).
    case finalized(ShotReviewResult)
}

/// App-lifecycle actor executing multi-provider automatic 3-line shot reviews over
/// `ShotReviewAttemptsStore` (`files/ai_automatic_shot_review_attempts_v1.json`).
///
/// Safety & concurrency invariants:
/// - Resolves the active or designated `AiProviderProfile` (using `deepseek-flash` when
///   `protocolKind == .deepseekOfficial`) and invokes its native `AiProviderWireAdapter`.
/// - Strictly single toolless request: `thinkingEnabled = false`, `maxTokens = 350`,
///   `timeoutSeconds = 45`, `maxResponseBytes = 32 KiB`, `allowPreWriteRetry = false` (0 retries).
/// - Synchronously persists `PENDING` via `ShotReviewAttemptsStore.reserve(shotId)` BEFORE
///   any network call and NEVER replays an existing `PENDING` entry.
/// - Re-verifies `keyRevision`, `consentRevision`, and `!cancelledForRestore` BEFORE calling
///   `ShotReviewAttemptsStore.finish(shotId:result:)`.
/// - `cancelAllForBackupRestore()` immediately cancels every active task and guarantees zero
///   post-restore write-back to the swapped ledger.
public actor AutomaticShotReviewController {
    private let attemptsStore: ShotReviewAttemptsStore
    private let preferences: ShotReviewPreferences
    private let profileStore: AiProviderProfileStore
    private let keyStore: AiKeyStore
    private let transport: AiSafeTransport
    private let diagnostics: AiDiagnosticRecorder
    private let isMockMode: Bool

    private var activeTasks: [String: Task<AutomaticShotReviewOutcome, Never>] = [:]
    private var cancelledForRestore: Bool = false
    private var restoreGeneration: UInt64 = 1

    public init(
        attemptsStore: ShotReviewAttemptsStore,
        preferences: ShotReviewPreferences,
        profileStore: AiProviderProfileStore,
        keyStore: AiKeyStore,
        transport: AiSafeTransport,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        isMockMode: Bool = false
    ) {
        self.attemptsStore = attemptsStore
        self.preferences = preferences
        self.profileStore = profileStore
        self.keyStore = keyStore
        self.transport = transport
        self.diagnostics = diagnostics
        self.isMockMode = isMockMode
    }

    public func activeShotIds() -> Set<String> {
        Set(activeTasks.keys)
    }

    /// Cancels every in-flight automatic shot review BEFORE `AppBackupEngine.restoreBackup`
    /// swaps files on disk, latching a generation barrier that prevents stale completions
    /// from ever writing back to the restored ledger.
    public func cancelAllForBackupRestore() async {
        cancelledForRestore = true
        restoreGeneration &+= 1
        let running = activeTasks
        activeTasks.removeAll()
        for task in running.values {
            task.cancel()
        }
        for task in running.values {
            _ = await task.value
        }
    }

    /// Re-enables automatic shot reviews after `AppBackupEngine.restoreBackup` and
    /// `ShotReviewAttemptsStore.reloadFromDisk()` complete.
    public func resumeAfterBackupRestore() {
        cancelledForRestore = false
    }

    /// Cancels all in-flight automatic shot reviews during sandbox/mode teardown.
    public func cancelAllInFlight() async {
        restoreGeneration &+= 1
        let running = activeTasks
        activeTasks.removeAll()
        for task in running.values {
            task.cancel()
        }
        for task in running.values {
            _ = await task.value
        }
    }

    /// Evaluates eligibility & dual authorization, reserves `PENDING` synchronously on disk BEFORE
    /// network, runs a single toolless request through the target profile's native wire adapter,
    /// and commits the validated terminal result (`READY` / `FAILED` / `UNKNOWN`).
    @discardableResult
    public func reviewShotIfEligible(
        shotId: String,
        status: ShotStatus,
        observedRunning: Bool,
        machineTimingInterrupted: Bool?,
        points: [ShotPoint],
        beverageWeightAvailable: Bool? = nil,
        estimatedScaleFlowAvailable: Bool? = nil,
        localeIsZh: Bool = false,
        finalSettledWeightHundredthsGram: Int? = nil,
        visualContactSheet: AiInlineImagePayload? = nil,
        visualTimelineCalibrated: Bool = true
    ) async -> AutomaticShotReviewOutcome {
        guard !isMockMode, !cancelledForRestore else {
            return .skipped
        }
        guard ShotReviewWire.eligible(
            shotId: shotId,
            status: status,
            observedRunning: observedRunning,
            machineTimingInterrupted: machineTimingInterrupted,
            pointsCount: points.count,
            isMockMode: isMockMode
        ) else {
            return .skipped
        }
        guard activeTasks[shotId] == nil else {
            return .alreadyAttemptedOrUnretained
        }

        let capturedRestoreGen = restoreGeneration
        let capturedKeyRevision = keyStore.revision
        let targetProfile = await profileStore.effectiveShotReviewProfile()

        guard await preferences.isAuthorized(forProfileId: targetProfile.id) else {
            return .skipped
        }
        guard keyStore.isCurrent(revision: capturedKeyRevision) else {
            return .skipped
        }
        if !targetProfile.allowsEmptyApiKey && !keyStore.hasApiKey(forProfileId: targetProfile.id) {
            return .skipped
        }

        let effectiveModelId = AiModelPolicy.effectiveShotReviewModelId(for: targetProfile)
        let attachedVisualImage: AiInlineImagePayload?
        if let visualContactSheet {
            let visualAuthorized = await preferences.isVisualAuthorized(forProfile: targetProfile)
            let visionSupported = AiModelPolicy.supportsVision(for: targetProfile, modelId: effectiveModelId)
            attachedVisualImage = (visualAuthorized && visionSupported) ? visualContactSheet : nil
        } else {
            attachedVisualImage = nil
        }

        // Capture consentRevision AFTER evaluating visual authorization (which may auto-reset stale visual binding).
        let capturedConsentRevision = await preferences.currentConsentRevision()

        let wirePayload: ShotReviewWirePayload
        do {
            wirePayload = try ShotReviewWire.buildPayload(
                points: points,
                beverageWeightAvailable: beverageWeightAvailable,
                estimatedScaleFlowAvailable: estimatedScaleFlowAvailable,
                localeIsZh: localeIsZh,
                finalSettledWeightHundredthsGram: finalSettledWeightHundredthsGram,
                includesVisualContactSheet: attachedVisualImage != nil,
                visualTimelineCalibrated: visualTimelineCalibrated
            )
        } catch {
            return .skipped
        }

        // Re-check restore barrier right before reserving on disk.
        guard !cancelledForRestore, restoreGeneration == capturedRestoreGen else {
            return .cancelledForBackupRestore
        }

        // HARD BARRIER: Persist `PENDING` via `ShotReviewAttemptsStore.reserve(shotId)` BEFORE network.
        // Never replays an existing `PENDING`, `READY`, `FAILED`, or `UNKNOWN` entry.
        let reserved = await attemptsStore.reserve(shotId: shotId)
        guard reserved else {
            return .alreadyAttemptedOrUnretained
        }
        diagnostics.record(.shotReviewReserved, protocolKind: targetProfile.protocolKind)

        let userImages: [AiInlineImagePayload] = attachedVisualImage.map { [$0] } ?? []
        let request = AiCanonicalTurnRequest(
            profile: targetProfile,
            modelId: effectiveModelId,
            systemPrompt: wirePayload.systemPrompt,
            messages: [AiCanonicalMessage(role: .user, text: wirePayload.userPrompt, images: userImages)],
            tools: [],
            thinkingEnabled: false,
            reasoningEffort: .low,
            maxTokens: AiChatPolicy.shotReviewMaxTokens,
            timeoutSeconds: AiChatPolicy.shotReviewTimeoutSeconds,
            maxResponseBytes: AiChatPolicy.maxShotReviewResponseBytes,
            allowPreWriteRetry: false,
            expectJSONObject: true
        )

        let adapter = AiWireAdapterFactory.makeAdapter(
            for: targetProfile.protocolKind,
            transport: transport
        )

        let task = Task<AutomaticShotReviewOutcome, Never> {
            await self.executeReservedReview(
                shotId: shotId,
                targetProfile: targetProfile,
                request: request,
                adapter: adapter,
                includedVisualAttachment: attachedVisualImage != nil,
                capturedKeyRevision: capturedKeyRevision,
                capturedConsentRevision: capturedConsentRevision,
                capturedRestoreGen: capturedRestoreGen
            )
        }
        activeTasks[shotId] = task
        let outcome = await task.value
        if activeTasks[shotId] == task {
            activeTasks.removeValue(forKey: shotId)
        }
        return outcome
    }

    /// Convenience overload taking a persisted `ShotHistoryEntry` and its loaded `ShotPoint`s.
    @discardableResult
    public func reviewShotIfEligible(
        entry: ShotHistoryEntry,
        points: [ShotPoint],
        beverageWeightAvailable: Bool? = nil,
        estimatedScaleFlowAvailable: Bool? = nil,
        localeIsZh: Bool = false,
        finalSettledWeightHundredthsGram: Int? = nil,
        visualContactSheet: AiInlineImagePayload? = nil,
        visualTimelineCalibrated: Bool = true
    ) async -> AutomaticShotReviewOutcome {
        await reviewShotIfEligible(
            shotId: entry.id,
            status: entry.status,
            observedRunning: entry.observedRunning,
            machineTimingInterrupted: entry.machineTimingInterrupted,
            points: points,
            beverageWeightAvailable: beverageWeightAvailable,
            estimatedScaleFlowAvailable: estimatedScaleFlowAvailable,
            localeIsZh: localeIsZh,
            finalSettledWeightHundredthsGram: finalSettledWeightHundredthsGram ?? entry.weightHundredthsGram,
            visualContactSheet: visualContactSheet,
            visualTimelineCalibrated: visualTimelineCalibrated
        )
    }

    // MARK: - Reserved Network Execution & Pre-Commit Concurrency Barriers

    private func executeReservedReview(
        shotId: String,
        targetProfile: AiProviderProfile,
        request: AiCanonicalTurnRequest,
        adapter: any AiProviderWireAdapter,
        includedVisualAttachment: Bool,
        capturedKeyRevision: UInt64,
        capturedConsentRevision: UInt64,
        capturedRestoreGen: UInt64
    ) async -> AutomaticShotReviewOutcome {
        let stateGate = ReviewSendPermitGate(
            keyStore: keyStore,
            expectedKeyRevision: capturedKeyRevision
        )

        // Check cancellation/mutation before touching network.
        if cancelledForRestore || restoreGeneration != capturedRestoreGen {
            return .cancelledForBackupRestore
        }
        let currentConsentBeforeSend = await preferences.currentConsentRevision()
        if !keyStore.isCurrent(revision: capturedKeyRevision) || currentConsentBeforeSend != capturedConsentRevision {
            return await commitIfNotRestoring(
                shotId: shotId,
                result: ShotReviewResult(status: .unknown),
                protocolKind: targetProfile.protocolKind,
                capturedRestoreGen: capturedRestoreGen
            )
        }

        do {
            let completion = try await adapter.streamTurn(
                request,
                expectedRevision: capturedKeyRevision,
                sendPermit: { stateGate.isPermitted() },
                onEvent: { _ in }
            )

            // BARRIER 1: Backup restore takes absolute precedence — NEVER write back!
            guard !cancelledForRestore, restoreGeneration == capturedRestoreGen else {
                return .cancelledForBackupRestore
            }

            // BARRIER 2: Re-verify keyRevision & consentRevision & active authorization BEFORE committing.
            let consentStillCurrent = (await preferences.currentConsentRevision() == capturedConsentRevision)
            let stillAuthorized = await preferences.isAuthorized(forProfileId: targetProfile.id)
            let stillVisualAuthorized = includedVisualAttachment
                ? await preferences.isVisualAuthorized(forProfile: targetProfile)
                : true
            guard keyStore.isCurrent(revision: capturedKeyRevision),
                  consentStillCurrent,
                  stillAuthorized,
                  stillVisualAuthorized else {
                return await commitIfNotRestoring(
                    shotId: shotId,
                    result: ShotReviewResult(status: .unknown),
                    protocolKind: targetProfile.protocolKind,
                    capturedRestoreGen: capturedRestoreGen
                )
            }

            // Length truncation or non-stop completion MUST mark FAILED without truncation.
            guard completion.finishReason == .stop,
                  let parsed = ShotReviewWire.parseThreeSlotJSON(completion.text) else {
                return await commitIfNotRestoring(
                    shotId: shotId,
                    result: ShotReviewResult(status: .failed),
                    protocolKind: targetProfile.protocolKind,
                    capturedRestoreGen: capturedRestoreGen
                )
            }

            return await commitIfNotRestoring(
                shotId: shotId,
                result: ShotReviewResult(status: .ready, text: parsed.joinedText),
                protocolKind: targetProfile.protocolKind,
                capturedRestoreGen: capturedRestoreGen
            )
        } catch let failure as AiFailure {
            guard !cancelledForRestore, restoreGeneration == capturedRestoreGen else {
                return .cancelledForBackupRestore
            }
            let consentChanged = await preferences.currentConsentRevision() != capturedConsentRevision
            let keyMutated = !keyStore.isCurrent(revision: capturedKeyRevision)

            let terminalStatus: ShotReviewStatus
            if keyMutated || consentChanged || failure.kind == .cancelled || failure.kind == .timeout {
                terminalStatus = .unknown
            } else {
                terminalStatus = .failed
            }

            return await commitIfNotRestoring(
                shotId: shotId,
                result: ShotReviewResult(status: terminalStatus),
                protocolKind: targetProfile.protocolKind,
                capturedRestoreGen: capturedRestoreGen
            )
        } catch {
            guard !cancelledForRestore, restoreGeneration == capturedRestoreGen else {
                return .cancelledForBackupRestore
            }
            return await commitIfNotRestoring(
                shotId: shotId,
                result: ShotReviewResult(status: .unknown),
                protocolKind: targetProfile.protocolKind,
                capturedRestoreGen: capturedRestoreGen
            )
        }
    }

    private func commitIfNotRestoring(
        shotId: String,
        result: ShotReviewResult,
        protocolKind: AiProviderProtocol,
        capturedRestoreGen: UInt64
    ) async -> AutomaticShotReviewOutcome {
        guard !cancelledForRestore, restoreGeneration == capturedRestoreGen else {
            return .cancelledForBackupRestore
        }
        try? await attemptsStore.finish(shotId: shotId, result: result)
        switch result.status {
        case .ready:
            diagnostics.record(.shotReviewCompleted, protocolKind: protocolKind)
        case .failed, .unknown, .pending:
            diagnostics.record(.shotReviewFailed, protocolKind: protocolKind)
        }
        return .finalized(result)
    }
}

private final class ReviewSendPermitGate: Sendable {
    private let keyStore: AiKeyStore
    private let expectedKeyRevision: UInt64

    init(keyStore: AiKeyStore, expectedKeyRevision: UInt64) {
        self.keyStore = keyStore
        self.expectedKeyRevision = expectedKeyRevision
    }

    func isPermitted() -> Bool {
        keyStore.isCurrent(revision: expectedKeyRevision)
    }
}
