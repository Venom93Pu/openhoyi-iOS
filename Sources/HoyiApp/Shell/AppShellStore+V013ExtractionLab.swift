import Foundation
import HoyiData
import HoyiProtocol
import HoyiSession

// MARK: - AppShellStore v0.13.0 Extraction Lab Orchestration

/// State orchestration for v0.13.0 Extraction Lab:
/// - Sandbox-isolated Blind A/B/C Cupping persistence & safe reveal writebacks (`BlindCuppingStore`,
///   `BeanMetadataStore.brewNotes`, `BrewJournalStore`, and read-only HOYI.AI review handoff).
/// - Single-shot & dual-shot consistency scoring (`ShotConsistencyScorer`).
/// - Deterministic Lever-to-Auto Schema 4 curve fitting (`LeverToAutoCurveFitter`).
/// - Safe blind-cup extraction launch delegating strictly to existing hardware safety gates.
extension AppShellStore {
    private static let consistencyPeerScanLimit = 15
    private static let maxJournalTasteUTF16Units = 16_000

    // MARK: - Sandbox Lifecycle & Backup Restore Hooks

    func resetBlindCuppingForSandboxSwitch() {
        activeBlindCuppingSession = nil
        setBlindCuppingSessionsInternal([])
        setBlindCuppingStoreInternal(nil)
    }

    func bootstrapBlindCuppingForCurrentSandbox() async {
        let targetSandbox = sandbox
        let store = BlindCuppingStore(sandbox: targetSandbox)
        setBlindCuppingStoreInternal(store)
        await loadBlindCuppingSessions()
    }

    func reloadBlindCuppingForCurrentSandbox(clearActiveSession: Bool) async {
        if clearActiveSession {
            activeBlindCuppingSession = nil
        }
        let targetSandbox = sandbox
        let store = BlindCuppingStore(sandbox: targetSandbox)
        setBlindCuppingStoreInternal(store)
        await loadBlindCuppingSessions()
    }

    // MARK: - Blind Cupping Store CRUD

    func loadBlindCuppingSessions() async {
        let targetSandbox = sandbox
        let store = ensureBlindCuppingStore(for: targetSandbox)
        do {
            let loaded = try await store.loadSessions()
            guard sandbox == targetSandbox, blindCuppingStore === store else { return }
            setBlindCuppingSessionsInternal(loaded)
        } catch {
            guard sandbox == targetSandbox, blindCuppingStore === store else { return }
            statusBannerMessage = error.localizedDescription
        }
    }

    func saveBlindCuppingSession(_ session: BlindCuppingSession) async {
        let targetSandbox = sandbox
        let store = ensureBlindCuppingStore(for: targetSandbox)
        do {
            try await store.saveSession(session)
            let loaded = try await store.loadSessions()
            guard sandbox == targetSandbox, blindCuppingStore === store else { return }
            setBlindCuppingSessionsInternal(loaded)
            if activeBlindCuppingSession?.id == session.id {
                activeBlindCuppingSession = session
            }
        } catch {
            guard sandbox == targetSandbox, blindCuppingStore === store else { return }
            statusBannerMessage = error.localizedDescription
        }
    }

    func deleteBlindCuppingSession(id: String) async {
        let targetSandbox = sandbox
        let store = ensureBlindCuppingStore(for: targetSandbox)
        do {
            try await store.deleteSession(id: id)
            let loaded = try await store.loadSessions()
            guard sandbox == targetSandbox, blindCuppingStore === store else { return }
            setBlindCuppingSessionsInternal(loaded)
            if activeBlindCuppingSession?.id == id {
                activeBlindCuppingSession = nil
            }
        } catch {
            guard sandbox == targetSandbox, blindCuppingStore === store else { return }
            statusBannerMessage = error.localizedDescription
        }
    }

    // MARK: - Blind Cupping Shot Snapshot & Atomic Reveal Writebacks

    func buildBlindCupShotSnapshot(shotId: String) async -> BlindCupShotSnapshot? {
        let trimmedId = shotId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { return nil }

        let targetSandbox = sandbox
        var entry = historyEntries.first(where: { $0.id == trimmedId })
        if entry == nil, let history = shotHistoryStore {
            entry = await history.entries().first(where: { $0.id == trimmedId })
            guard sandbox == targetSandbox else { return nil }
        }

        let journalEntry: BrewJournalEntry?
        if let cached = brewJournalEntries[trimmedId] {
            journalEntry = cached
        } else {
            journalEntry = await brewJournalStore?.find(id: trimmedId)
            guard sandbox == targetSandbox else { return nil }
        }

        guard entry != nil || journalEntry != nil else { return nil }

        let samples: [ShotPoint]
        if entry != nil {
            samples = await loadHistorySamples(id: trimmedId)
            guard sandbox == targetSandbox else { return nil }
        } else {
            samples = []
        }

        let curveRef = entry.flatMap { physicsCurveReference(for: $0.curveId) }
        let analysis = samples.isEmpty ? nil : ShotPhysicsDiagnostics.analyze(points: samples, curve: curveRef)

        let elapsedMs: Int64? = {
            if let value = entry?.elapsedMs, value > 0 {
                return value
            }
            if let value = journalEntry?.observation.elapsedMs, value > 0 {
                return value
            }
            let active = samples.filter { $0.brewing != false }
            if let first = active.first, let last = active.last, last.elapsedMs >= first.elapsedMs {
                let baseStart = first.elapsedMs > 1_000 ? first.elapsedMs : 0
                return max(0, last.elapsedMs - baseStart)
            }
            return nil
        }()

        let finalWeightHundredthsGram: Int? = {
            if let weight = entry?.weightHundredthsGram {
                return weight
            }
            if let weight = journalEntry?.observation.weightHundredthsGram {
                return weight
            }
            if analysis?.summary.hasScaleNetBeverageEvidence == true,
               let lastNet = samples.last(where: { $0.beverageHundredthsGram != nil && $0.beverageSource != nil }) {
                return lastNet.beverageHundredthsGram
            }
            return nil
        }()

        let meanResistance = analysis?.summary.meanPuckResistance

        let peakPressureBar: Double? = {
            guard let analysis else { return nil }
            let effectiveSeries = analysis.series.filter(\.inEffectiveZone)
            if let peak = effectiveSeries.max(by: { $0.smoothedPressureBar < $1.smoothedPressureBar }),
               peak.smoothedPressureBar.isFinite {
                return peak.smoothedPressureBar
            }
            let active = samples.filter { $0.brewing != false }
            if let rawPeak = active.max(by: { $0.pressureTenthsBar < $1.pressureTenthsBar }) {
                return max(0.0, Double(rawPeak.pressureTenthsBar) / 10.0)
            }
            return nil
        }()

        let consistencyScore: Int?
        if let entry, !samples.isEmpty {
            let report = await computeSingleShotConsistency(for: entry, samples: samples)
            guard sandbox == targetSandbox else { return nil }
            consistencyScore = report.score
        } else {
            consistencyScore = nil
        }

        let recordedAtMs: Int64 = {
            if let ended = entry?.endedAtMs, ended > 0 { return ended }
            if let started = entry?.startedAtMs, started > 0 { return started }
            if let ended = journalEntry?.observation.endedAtMs, ended > 0 { return ended }
            if let started = journalEntry?.observation.startedAtMs, started > 0 { return started }
            return wallNowMsInternal()
        }()

        return BlindCupShotSnapshot(
            shotId: trimmedId,
            elapsedMs: elapsedMs,
            finalWeightHundredthsGram: finalWeightHundredthsGram,
            meanResistance: meanResistance,
            peakPressureBar: peakPressureBar,
            consistencyScore: consistencyScore,
            recordedAtMs: recordedAtMs
        )
    }

    @discardableResult
    func commitBlindCuppingReveal(
        _ session: BlindCuppingSession,
        writeArchive: Bool,
        writeBeanNotes: Bool,
        writeJournalNotes: Bool
    ) async throws -> BlindCuppingSession {
        let targetSandbox = sandbox
        let store = ensureBlindCuppingStore(for: targetSandbox)

        var updated = session
        updated.phase = .revealed
        if updated.revealedAtMs == nil || (updated.revealedAtMs ?? 0) <= 0 {
            updated.revealedAtMs = wallNowMsInternal()
        }

        // Freeze missing shot snapshots before persisting so 30-day ShotHistoryStore pruning
        // never hollows out saved blind cupping archives.
        for idx in updated.cups.indices {
            guard updated.cups[idx].snapshot == nil,
                  let rawShotId = updated.cups[idx].shotId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawShotId.isEmpty else {
                continue
            }
            updated.cups[idx].snapshot = await buildBlindCupShotSnapshot(shotId: rawShotId)
            guard sandbox == targetSandbox else {
                throw BlindCuppingStoreError.persistenceFailed("Sandbox changed while committing blind cupping reveal")
            }
        }

        var needsFinalArchiveSave = writeArchive
        if writeArchive && (writeBeanNotes || writeJournalNotes) {
            try await store.saveSession(updated)
            let loaded = try await store.loadSessions()
            guard sandbox == targetSandbox, blindCuppingStore === store else {
                throw BlindCuppingStoreError.persistenceFailed("Sandbox changed while saving blind cupping archive")
            }
            setBlindCuppingSessionsInternal(loaded)
            needsFinalArchiveSave = false
        }

        let localeIsZh = (language == .chinese)
        var didMutateBeanOrJournal = false
        var beanNotesConfirmed = false
        var journalNotesConfirmed = false

        // Optional bean metadata writeback: touches ONLY `brewNotes` idempotently while preserving
        // every other bean profile field and existing user text.
        if writeBeanNotes,
           let rawBeanId = updated.beanId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawBeanId.isEmpty,
           let metaStore = beanMetadataStore {
            let line = BlindCuppingPresentationModel.buildBeanNoteLine(session: updated, localeIsZh: localeIsZh)
            let sessionId = updated.id
            let currentMeta = await metaStore.metadataOf(rawBeanId)
            guard sandbox == targetSandbox, beanMetadataStore === metaStore else {
                throw BlindCuppingStoreError.persistenceFailed("Sandbox changed while writing bean notes")
            }

            let candidateNotes = Self.boundedIdempotentAppend(
                line: line,
                sessionId: sessionId,
                to: currentMeta.brewNotes,
                maxUTF16Units: BeanMetadataStore.maxBrewNotesChars,
                localeIsZh: localeIsZh
            )
            if let mergedBrewNotes = candidateNotes {
                if mergedBrewNotes != currentMeta.brewNotes {
                    let applyBrewNotes: @Sendable (BeanMetadata) -> BeanMetadata = { cur in
                        var next = cur
                        let freshMerged = Self.boundedIdempotentAppend(
                            line: line,
                            sessionId: sessionId,
                            to: cur.brewNotes,
                            maxUTF16Units: BeanMetadataStore.maxBrewNotesChars,
                            localeIsZh: localeIsZh
                        )
                        if let freshMerged {
                            next.brewNotes = freshMerged
                        }
                        return next
                    }
                    try await metaStore.editBeanProfile(beanId: rawBeanId, applyBrewNotes)
                    didMutateBeanOrJournal = true
                }
                beanNotesConfirmed = true
            }
        }

        // Optional BrewJournal writeback: merges each cup's rating/flavorTags/tastingNote into its
        // linked shot while preserving existing non-empty user fields and preventing duplicate lines.
        if writeJournalNotes, let journal = brewJournalStore {
            var updatedShotIds: [String] = []
            for cup in updated.cups {
                guard let shotId = cup.shotId?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !shotId.isEmpty else {
                    continue
                }
                let cupRating = cup.rating.flatMap { (1...5).contains($0) ? $0 : nil }
                let cleanTags = cup.flavorTags
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let cleanNote = Self.singleLineTrimmed(cup.tastingNote)

                guard cupRating != nil || !cleanTags.isEmpty || !cleanNote.isEmpty else {
                    continue
                }

                var existingEntry = await journal.find(id: shotId)
                guard sandbox == targetSandbox, brewJournalStore === journal else {
                    throw BlindCuppingStoreError.persistenceFailed("Sandbox changed while writing journal notes")
                }

                if existingEntry == nil {
                    var hist = historyEntries.first(where: { $0.id == shotId })
                    if hist == nil, let history = shotHistoryStore {
                        hist = await history.entries().first(where: { $0.id == shotId })
                        guard sandbox == targetSandbox, brewJournalStore === journal else {
                            throw BlindCuppingStoreError.persistenceFailed("Sandbox changed while reconciling journal entry")
                        }
                    }
                    if let hist, hist.status != .notStarted {
                        _ = try? await journal.reconcileRecent([BrewJournalObservation(shotHistoryEntry: hist)])
                        existingEntry = await journal.find(id: shotId)
                        guard sandbox == targetSandbox, brewJournalStore === journal else {
                            throw BlindCuppingStoreError.persistenceFailed("Sandbox changed while reloading journal entry")
                        }
                    }
                }

                guard let resolvedEntry = existingEntry else { continue }
                var mergedNotes = resolvedEntry.notes
                var cupConfirmed = false

                if mergedNotes.rating == nil, let cupRating {
                    mergedNotes.rating = cupRating
                    cupConfirmed = true
                } else if mergedNotes.rating != nil, cupRating != nil {
                    // Existing user rating is preserved intact.
                    cupConfirmed = true
                }

                if !cleanTags.isEmpty || !cleanNote.isEmpty {
                    let cupTasteLine = Self.buildJournalCupTasteLine(
                        cupCode: cup.blindCode,
                        flavorTags: cleanTags,
                        tastingNote: cleanNote,
                        sessionId: updated.id,
                        localeIsZh: localeIsZh
                    )
                    if let nextTaste = Self.boundedIdempotentAppend(
                        line: cupTasteLine,
                        sessionId: updated.id,
                        to: mergedNotes.taste,
                        maxUTF16Units: Self.maxJournalTasteUTF16Units,
                        localeIsZh: localeIsZh
                    ) {
                        mergedNotes.taste = nextTaste
                        cupConfirmed = true
                    }
                }

                if mergedNotes != resolvedEntry.notes {
                    try await journal.editUserNotes(id: shotId, notes: mergedNotes)
                    updatedShotIds.append(shotId)
                    didMutateBeanOrJournal = true
                    journalNotesConfirmed = true
                } else if cupConfirmed {
                    journalNotesConfirmed = true
                }
            }

            for shotId in updatedShotIds {
                scheduleLanShotUpdatedEvent(shotId: shotId)
            }
        }

        if didMutateBeanOrJournal {
            await refreshBeanAndJournalSnapshots()
            notifyCloudDriveLocalChange(reason: "blind_cupping_reveal")
        }

        let previousWroteBean = updated.wroteBeanNotes
        let previousWroteJournal = updated.wroteJournalNotes
        if beanNotesConfirmed {
            updated.wroteBeanNotes = true
        }
        if journalNotesConfirmed {
            updated.wroteJournalNotes = true
        }

        if writeArchive && (
            needsFinalArchiveSave
                || updated.wroteBeanNotes != previousWroteBean
                || updated.wroteJournalNotes != previousWroteJournal
        ) {
            try await store.saveSession(updated)
            let loaded = try await store.loadSessions()
            guard sandbox == targetSandbox, blindCuppingStore === store else {
                throw BlindCuppingStoreError.persistenceFailed("Sandbox changed while finalizing blind cupping archive")
            }
            setBlindCuppingSessionsInternal(loaded)
        }

        if activeBlindCuppingSession?.id == updated.id {
            activeBlindCuppingSession = updated
        }
        return updated
    }

    // MARK: - HOYI.AI Read-Only Blind Cupping Review Handoff

    func openAiBlindCuppingReview(for session: BlindCuppingSession) {
        guard session.phase == .revealed,
              let fullPrompt = DomainReadOnlyQuery.blindCuppingSummaryPromptContext(
                  session: session,
                  localeIsZh: language == .chinese
              ),
              !fullPrompt.isEmpty else {
            return
        }

        let visibleCups = BlindCuppingPresentationModel.visibleCups(for: session)
        let preferredShotId: String? = {
            if let preferred = visibleCups.first(where: \.isPreferred),
               let rawId = preferred.shotId ?? preferred.snapshot?.shotId,
               ExtractionSamplesProjection.isValidShotId(rawId) {
                return rawId
            }
            for cup in visibleCups {
                if let rawId = cup.shotId ?? cup.snapshot?.shotId,
                   ExtractionSamplesProjection.isValidShotId(rawId) {
                    return rawId
                }
            }
            return nil
        }()

        openAiWorkbench(
            contextShotId: preferredShotId,
            completionShotId: nil,
            initialSection: .chat,
            initialPrompt: fullPrompt
        )
    }

    // MARK: - Single-Shot & Dual-Shot Consistency Scoring

    func computeSingleShotConsistency(
        for entry: ShotHistoryEntry,
        samples: [ShotPoint]
    ) async -> ShotConsistencyReport {
        let targetId = entry.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetCurveId = entry.curveId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetId.isEmpty,
              !targetCurveId.isEmpty,
              Self.hasMinimumValidConsistencySamples(samples) else {
            return .insufficientBaseline()
        }

        let targetSandbox = sandbox
        let targetCurveRef = physicsCurveReference(for: entry.curveId)
        let targetAnalysis = ShotPhysicsDiagnostics.analyze(points: samples, curve: targetCurveRef)
        let targetNotes = brewJournalEntries[entry.id]?.notes
        let targetInput = ConsistencyShotInput(
            entry: entry,
            points: samples,
            notes: targetNotes,
            analysis: targetAnalysis
        )

        let sourceEntries: [ShotHistoryEntry]
        if !historyEntries.isEmpty {
            sourceEntries = historyEntries
        } else {
            sourceEntries = await shotHistoryStore?.entries() ?? []
            guard sandbox == targetSandbox else { return .insufficientBaseline() }
        }

        let sameCurveEndedPeers = sourceEntries
            .filter { candidate in
                candidate.status == .ended
                    && Self.normalizedNonEmpty(candidate.id) != targetId
                    && Self.normalizedNonEmpty(candidate.curveId) == targetCurveId
                    && !emptySampleHistoryIds.contains(candidate.id)
            }
            .sorted { lhs, rhs in
                if lhs.startedAtMs != rhs.startedAtMs {
                    return lhs.startedAtMs > rhs.startedAtMs
                }
                return lhs.id > rhs.id
            }

        guard !sameCurveEndedPeers.isEmpty else {
            return .insufficientBaseline()
        }

        let trimmedPinnedId = pinnedGhostShotId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validPinnedId: String? = (trimmedPinnedId?.isEmpty == false && trimmedPinnedId != entry.id)
            ? trimmedPinnedId
            : nil

        // Tier 1: Same-curve pinned Ghost benchmark (never self, never another curve).
        if let validPinnedId,
           let ghostEntry = sameCurveEndedPeers.first(where: { $0.id == validPinnedId }) {
            let ghostSamples = await loadHistorySamples(id: ghostEntry.id)
            guard sandbox == targetSandbox else { return .insufficientBaseline() }
            if Self.hasMinimumValidConsistencySamples(ghostSamples) {
                let ghostAnalysis = ShotPhysicsDiagnostics.analyze(points: ghostSamples, curve: targetCurveRef)
                let ghostInput = ConsistencyShotInput(
                    entry: ghostEntry,
                    points: ghostSamples,
                    notes: brewJournalEntries[ghostEntry.id]?.notes,
                    analysis: ghostAnalysis
                )
                let report = ShotConsistencyScorer.scoreSingle(
                    target: targetInput,
                    historyCandidates: [ghostInput],
                    pinnedGhostShotId: validPinnedId
                )
                if report.baselineKind == .pinnedGhost {
                    return report
                }
            }
        }

        // Tier 2: Up to 5 recent ended peers on the same curve (same bean preferred, cross-bean fallback).
        let targetBeanId = Self.normalizedNonEmpty(targetNotes?.beanId)
        let nonGhostPeers = sameCurveEndedPeers.filter { $0.id != validPinnedId }

        var candidates: [ConsistencyShotInput] = []
        candidates.reserveCapacity(ShotConsistencyScorer.maxRecentBaselineCount)

        if let targetBeanId {
            let sameBeanPeers = nonGhostPeers.filter {
                Self.normalizedNonEmpty(brewJournalEntries[$0.id]?.notes.beanId) == targetBeanId
            }
            candidates = await loadValidConsistencyCandidates(
                from: sameBeanPeers,
                curveRef: targetCurveRef,
                maxCount: ShotConsistencyScorer.maxRecentBaselineCount,
                expectedSandbox: targetSandbox
            )
            guard sandbox == targetSandbox else { return .insufficientBaseline() }
        }

        if candidates.isEmpty {
            candidates = await loadValidConsistencyCandidates(
                from: nonGhostPeers,
                curveRef: targetCurveRef,
                maxCount: ShotConsistencyScorer.maxRecentBaselineCount,
                expectedSandbox: targetSandbox
            )
            guard sandbox == targetSandbox else { return .insufficientBaseline() }
        }

        return ShotConsistencyScorer.scoreSingle(
            target: targetInput,
            historyCandidates: candidates,
            pinnedGhostShotId: validPinnedId
        )
    }

    func computeDualShotConsistency(
        primaryEntry: ShotHistoryEntry,
        primarySamples: [ShotPoint],
        referenceEntry: ShotHistoryEntry,
        referenceSamples: [ShotPoint]
    ) -> ShotConsistencyReport {
        let primaryCurveRef = physicsCurveReference(for: primaryEntry.curveId)
        let referenceCurveRef = physicsCurveReference(for: referenceEntry.curveId)
        let primaryAnalysis = primarySamples.isEmpty
            ? nil
            : ShotPhysicsDiagnostics.analyze(points: primarySamples, curve: primaryCurveRef)
        let referenceAnalysis = referenceSamples.isEmpty
            ? nil
            : ShotPhysicsDiagnostics.analyze(points: referenceSamples, curve: referenceCurveRef)

        let primaryInput = ConsistencyShotInput(
            entry: primaryEntry,
            points: primarySamples,
            notes: brewJournalEntries[primaryEntry.id]?.notes,
            analysis: primaryAnalysis
        )
        let referenceInput = ConsistencyShotInput(
            entry: referenceEntry,
            points: referenceSamples,
            notes: brewJournalEntries[referenceEntry.id]?.notes,
            analysis: referenceAnalysis
        )
        return ShotConsistencyScorer.scorePair(primary: primaryInput, reference: referenceInput)
    }

    // MARK: - Lever-to-Auto Curve Fitting

    func fitCurveFromShot(
        entry: ShotHistoryEntry,
        samples: [ShotPoint],
        granularity: CurveFitGranularity
    ) throws -> CurveFitResult {
        let localeIsZh = (language == .chinese)
        let sourceName: String = {
            if entry.curveId == ShotHistoryStore.manualCurveId {
                return localeIsZh ? "左拨杆手拉" : "Manual Lever"
            }
            if entry.curveId == ShotHistoryStore.leverAutoCurveId {
                return localeIsZh ? "右拨杆自动" : "Right Lever Auto"
            }
            if let resolved = resolveCurveDisplayName(for: entry.curveId)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !resolved.isEmpty {
                return resolved
            }
            return entry.curveId
        }()

        return try LeverToAutoCurveFitter.fit(
            points: samples,
            sourceName: sourceName,
            granularity: granularity,
            localeIsZh: localeIsZh
        )
    }

    // MARK: - Safe Blind-Cup Live Brew Launch (Zero Safety-Gate Bypasses)

    @discardableResult
    func launchBlindCupBrew(
        for cup: BlindCupEntry,
        in session: BlindCuppingSession
    ) async -> Bool {
        // 1. Pre-flight hardware & navigation lock checks BEFORE mutating curve or override state.
        guard !isNavigationLocked && !isStartingOrStopping && !isShotActiveOrUnsettled && !manualShotActive else {
            statusBannerMessage = strings("extraction_nav_locked_toast")
            return false
        }
        if isUnknownOutcomeActive {
            statusBannerMessage = startBlockReason ?? strings("island_unknown_pop_title")
            return false
        }
        if let alarm = primaryBlockingAlarm {
            let desc = language == .chinese ? alarm.localizedMessage : alarm.message
            statusBannerMessage = strings.format("alarm_start_block", alarm.code, desc)
            return false
        }
        guard coffeeState == .ready else {
            statusBannerMessage = strings("task_shell_machine_unavailable")
            return false
        }
        guard sleepRaw != 1 else {
            statusBannerMessage = strings("task_shell_machine_asleep")
            return false
        }
        guard !controlUnresponsive else {
            statusBannerMessage = strings("extraction_start_blocked_downlink_unresponsive")
            return false
        }
        if runtimeMode == .live && machineWriteBusy {
            statusBannerMessage = strings.bi(
                "上一条机器指令正在等待回读，请稍候片刻。",
                "Previous machine command is awaiting readback; please wait."
            )
            return false
        }
        if runtimeMode == .live && !machineHomeReadings.isFresh && !isWithinReadbackTelemetryGrace {
            statusBannerMessage = strings.bi(
                "设备数据超过 1.5s 未更新，请等待读数恢复后再启动。",
                "Machine data paused (>1.5s). Wait for a fresh reading before starting."
            )
            return false
        }

        let targetSandbox = sandbox
        let previousCurveId = activeCurveId
        let previousOverride = oneShotBrewOverride
        var didChangeCurve = false
        var didApplyTempOverride = false

        func rollbackSelectionIfNeeded() async {
            guard sandbox == targetSandbox else { return }
            if didChangeCurve, let previousCurveId, activeCurveId != previousCurveId {
                await selectCurve(id: previousCurveId)
            }
            if didApplyTempOverride {
                if let previousOverride, previousOverride.curveId == activeCurveId {
                    applyOneShotOverride(previousOverride)
                } else {
                    clearOneShotOverride()
                }
            }
        }

        // 2. Select cup-specific curve if configured (validated without leaking curve name on error).
        if let targetCurveId = Self.normalizedNonEmpty(cup.actualCurveId) {
            let curveExists = factoryCurveCatalog?.curve(id: targetCurveId) != nil
                || allCurveLibraryItems.contains(where: { $0.id == targetCurveId })
                || AdvancedCurveCatalog.template(for: targetCurveId) != nil
            guard curveExists else {
                statusBannerMessage = strings.bi(
                    "杯 \(cup.blindCode) 关联的配方已不可用，请检查盲测设置。",
                    "The recipe assigned to Cup \(cup.blindCode) is unavailable. Check the cupping setup."
                )
                return false
            }
            if activeCurveId != targetCurveId {
                await selectCurve(id: targetCurveId)
                guard sandbox == targetSandbox else { return false }
                didChangeCurve = (activeCurveId == targetCurveId)
            }
        }

        // 3. Apply ephemeral one-shot temperature override strictly for `.temperature` blind cupping.
        if session.controlVariable == .temperature,
           let tempC = cup.actualTemperatureC {
            guard OneShotBrewOverride.temperatureRange.contains(tempC) else {
                await rollbackSelectionIfNeeded()
                statusBannerMessage = strings.bi(
                    "杯 \(cup.blindCode) 设定的目标水温超出安全范围（75–105°C）。",
                    "Cup \(cup.blindCode) target temperature is outside the safe range (75–105°C)."
                )
                return false
            }
            guard let resolvedCurveId = activeCurveId, canUseOneShotOverrideOnActiveCurve else {
                await rollbackSelectionIfNeeded()
                statusBannerMessage = strings.bi(
                    "当前配方不支持单杯水温覆盖，请改选单条曲线作为盲测基准。",
                    "The current recipe does not support per-cup temperature override. Choose a single curve as the cupping baseline."
                )
                return false
            }
            var override = activeOneShotOverrideForCurrentCurve ?? OneShotBrewOverride(curveId: resolvedCurveId)
            override.temperatureC = tempC
            applyOneShotOverride(override)
            didApplyTempOverride = true
        }

        // 4. Re-check full safety gate (including `requiresScale`, scale freshness, and Studio preheat)
        //    without spoiling hidden blind-cup target values.
        if let block = startBlockReason {
            await rollbackSelectionIfNeeded()
            statusBannerMessage = block
            return false
        }
        if runtimeMode == .live && studioNeedsPreheatBeforeStart {
            await rollbackSelectionIfNeeded()
            if session.phase == .revealed {
                statusBannerMessage = studioTemperatureMismatchReason
                    ?? strings.bi("Studio 模式需先预热至目标水温。", "Studio mode requires preheating to the target temperature first.")
            } else {
                statusBannerMessage = strings.bi(
                    "Studio 模式下当前锅炉水温与本杯盲测目标不一致，请先调整预热或关闭 Studio 模式。",
                    "Current boiler temperature does not match this blind cup's target in Studio mode. Preheat first or disable Studio mode."
                )
            }
            return false
        }

        // 5. Delegate strictly to the existing safe extraction start pipeline.
        await startExtraction()
        guard sandbox == targetSandbox else { return false }

        let started = shotState == .starting
            || shotState == .running
            || mockSequenceTask != nil
            || mockHotSwitchTask != nil

        if !started {
            await rollbackSelectionIfNeeded()
            return false
        }
        return true
    }

    // MARK: - Private Helpers

    private func ensureBlindCuppingStore(for targetSandbox: StorageSandbox) -> BlindCuppingStore {
        if let existing = blindCuppingStore, existing.storageDirectory == targetSandbox.blindCuppingDirectory {
            return existing
        }
        let created = BlindCuppingStore(sandbox: targetSandbox)
        setBlindCuppingStoreInternal(created)
        return created
    }

    private func loadValidConsistencyCandidates(
        from peers: [ShotHistoryEntry],
        curveRef: ShotPhysicsCurveReference?,
        maxCount: Int,
        expectedSandbox: StorageSandbox
    ) async -> [ConsistencyShotInput] {
        var loaded: [ConsistencyShotInput] = []
        loaded.reserveCapacity(maxCount)
        var scanned = 0

        for peer in peers {
            if loaded.count >= maxCount || scanned >= Self.consistencyPeerScanLimit {
                break
            }
            scanned += 1
            let peerSamples = await loadHistorySamples(id: peer.id)
            guard sandbox == expectedSandbox else { return [] }
            guard Self.hasMinimumValidConsistencySamples(peerSamples) else { continue }
            let peerAnalysis = ShotPhysicsDiagnostics.analyze(points: peerSamples, curve: curveRef)
            loaded.append(
                ConsistencyShotInput(
                    entry: peer,
                    points: peerSamples,
                    notes: brewJournalEntries[peer.id]?.notes,
                    analysis: peerAnalysis
                )
            )
        }
        return loaded
    }

    private nonisolated static func hasMinimumValidConsistencySamples(_ points: [ShotPoint]) -> Bool {
        let active = points.filter { $0.elapsedMs >= 0 && $0.brewing != false }
        guard active.count >= 2 else { return false }
        var minMs = Int64.max
        var maxMs = Int64.min
        var hasActivity = false
        for pt in active {
            if pt.elapsedMs < minMs { minMs = pt.elapsedMs }
            if pt.elapsedMs > maxMs { maxMs = pt.elapsedMs }
            if pt.pressureTenthsBar > 0 || pt.machineFlowTenthsMlPerSecond > 0 || pt.waterTenthsMl > 0 {
                hasActivity = true
            }
        }
        return hasActivity && maxMs > minMs
    }

    private nonisolated static func normalizedNonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private nonisolated static func singleLineTrimmed(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func buildJournalCupTasteLine(
        cupCode: String,
        flavorTags: [String],
        tastingNote: String,
        sessionId: String,
        localeIsZh: Bool
    ) -> String {
        let tag = BlindCuppingPresentationModel.noteTag(sessionId: sessionId, localeIsZh: localeIsZh)
        let cupLabel = localeIsZh ? "杯 \(cupCode)" : "Cup \(cupCode)"
        var parts: [String] = []
        if !flavorTags.isEmpty {
            parts.append(flavorTags.joined(separator: localeIsZh ? "、" : ", "))
        }
        if !tastingNote.isEmpty {
            parts.append(tastingNote)
        }
        let body = parts.joined(separator: " · ")
        if localeIsZh {
            return "\(tag) \(cupLabel)：\(body)"
        }
        return "\(tag) \(cupLabel): \(body)"
    }

    /// Appends `line` idempotently while respecting `maxUTF16Units` and never truncating existing text.
    /// Returns `existing` when the session tag is already present; returns `nil` only if existing text
    /// already consumes the entire character budget with no room left for the session tag.
    private nonisolated static func boundedIdempotentAppend(
        line: String,
        sessionId: String,
        to existing: String,
        maxUTF16Units: Int,
        localeIsZh: Bool
    ) -> String? {
        let candidate = BlindCuppingPresentationModel.appendIdempotentNoteLine(
            line,
            sessionId: sessionId,
            to: existing
        )
        if candidate == existing {
            // Tag already present (or empty line): idempotent no-op.
            return singleLineTrimmed(line).isEmpty ? nil : existing
        }
        if candidate.utf16.count <= maxUTF16Units {
            return candidate
        }

        // Preserve existing text verbatim and truncate only the newly appended line to fit the budget.
        let separatorCost: Int
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            separatorCost = 0
        } else if existing.hasSuffix("\n") {
            separatorCost = 0
        } else {
            separatorCost = 1
        }
        let remainingBudget = maxUTF16Units - existing.utf16.count - separatorCost
        let tag = BlindCuppingPresentationModel.noteTag(sessionId: sessionId, localeIsZh: localeIsZh)
        guard remainingBudget >= tag.utf16.count else {
            return nil
        }
        let clippedLine = truncateUTF16(line, maxUnits: remainingBudget)
        let bounded = BlindCuppingPresentationModel.appendIdempotentNoteLine(
            clippedLine,
            sessionId: sessionId,
            to: existing
        )
        return bounded.utf16.count <= maxUTF16Units ? bounded : nil
    }

    private nonisolated static func truncateUTF16(_ text: String, maxUnits: Int) -> String {
        guard maxUnits > 0 else { return "" }
        guard text.utf16.count > maxUnits else { return text }
        var out = ""
        var units = 0
        let reserveEllipsis = maxUnits >= 2 ? 1 : 0
        let limit = maxUnits - reserveEllipsis
        for ch in text {
            let len = ch.utf16.count
            if units + len > limit { break }
            out.append(ch)
            units += len
        }
        if reserveEllipsis == 1 {
            out.append("…")
        }
        return out
    }
}
