import Foundation
import HoyiData
import HoyiProtocol
import HoyiSession

/// Curve display & brewing-mode metadata resolved by the host app for BeanShelf brew export.
public struct BeanShelfCurveMeta: Equatable, Hashable, Sendable {
    public let curveName: String
    public let mode: String
    public let targetTempC: Int?
    public let recipeShareUrl: String

    public init(
        curveName: String,
        mode: String = SyncProtocol.brewModeEspresso,
        targetTempC: Int? = nil,
        recipeShareUrl: String = ""
    ) {
        self.curveName = curveName
        self.mode = mode
        self.targetTempC = targetTempC
        self.recipeShareUrl = recipeShareUrl
    }

    public static func defaultResolve(curveId: String) -> BeanShelfCurveMeta {
        if curveId == ShotHistoryStore.manualCurveId {
            return BeanShelfCurveMeta(curveName: "手动拨杆", mode: SyncProtocol.brewModeManualLever)
        }
        if curveId == ShotHistoryStore.leverAutoCurveId {
            return BeanShelfCurveMeta(curveName: "右拨杆自动", mode: SyncProtocol.brewModeRightLever)
        }
        if CurveSequenceDocument.isSequenceId(curveId) {
            return BeanShelfCurveMeta(curveName: curveId, mode: SyncProtocol.brewModeAutoPour)
        }
        return BeanShelfCurveMeta(curveName: curveId, mode: SyncProtocol.brewModeEspresso)
    }
}

/// Result returned from `BeanShelfSyncBackend.commitSession`, including the human-readable summary.
public struct BeanShelfCommitOutcome: Equatable, Sendable {
    public let response: SessionCommitResponse
    public let summary: String
    public let deviceLabel: String

    public init(response: SessionCommitResponse, summary: String, deviceLabel: String) {
        self.response = response
        self.summary = summary
        self.deviceLabel = deviceLabel
    }
}

/// Pure Swift 6 actor implementing the 5-step bidirectional BeanShelf LAN sync engine:
/// 1) `beginSession` (session tracking, initial-link flag, unlinked summaries)
/// 2) `reconcileLinks` (1:1 auto-claiming + `>= 0mg` balance reconciliation + baseline freeze)
/// 3) `syncBeans` (`STOCK`/`CHILLED` unlinked filter, field-level LWW, flavor delimiter bridge, post-link `DONE` export)
/// 4) `syncLedger` (symmetric P0 anti-double-deduction, positive-first `>= 0mg` floor clamp, strictly ZERO `BeanPreparationStore` export)
/// 5) `syncBrews` (client note LWW on existing shots only, PR #327 compensated temp, historical backfill `deductedDoseMg = 0`, deferred ACK staging)
/// 6) `commitSession` (persists ONLY ACKed shots/reverts + cursors into `BeanSyncLinkStore` and triggers `onLocalDataMutated`).
public actor BeanShelfSyncBackend {
    private struct ActiveSessionStats: Sendable {
        var createdAtMs: Int64 = 0
        var reconciledCount: Int = 0
        var beansMergedCount: Int = 0
        var newServerBeansCount: Int = 0
        var clientLedgerCount: Int = 0
        var brewsPushedCount: Int = 0
        var revertsPushedCount: Int = 0
        var notesUpdatedCount: Int = 0
        var newlyLinkedInSession: Set<String> = []
        var pendingNewBrews: [String: PeerShotState] = [:]
        var pendingNoteUpdates: [String: PeerShotState] = [:]
        var pendingRevertedShots: [String] = []
    }

    private let identityProvider: @Sendable () async -> LanWireIdentity
    private let serverVersionName: String
    private let inventoryStore: BeanInventoryStore
    private let metadataStore: BeanMetadataStore
    private let journalStore: BrewJournalStore
    private let linkStore: BeanSyncLinkStore
    private let secretsStore: BeanSyncSecretsStore
    private let samplesProvider: @Sendable (String) async -> [ShotPoint]
    private let curveMetaProvider: @Sendable (String) async -> BeanShelfCurveMeta
    private let clock: @Sendable () -> Int64
    private let onLocalDataMutated: (@Sendable () async -> Void)?
    private let onLog: (@Sendable (String, String) async -> Void)?

    private var sessionStats: [String: ActiveSessionStats] = [:]

    /// Strictly accepts ONLY committed stores (`BeanInventoryStore`, `BeanMetadataStore`,
    /// `BrewJournalStore`, `BeanSyncLinkStore`, `BeanSyncSecretsStore`) — NEVER `BeanPreparationStore`.
    public init(
        identityProvider: @escaping @Sendable () async -> LanWireIdentity,
        serverVersionName: String,
        inventoryStore: BeanInventoryStore,
        metadataStore: BeanMetadataStore,
        journalStore: BrewJournalStore,
        linkStore: BeanSyncLinkStore,
        secretsStore: BeanSyncSecretsStore,
        samplesProvider: @escaping @Sendable (String) async -> [ShotPoint] = { _ in [] },
        curveMetaProvider: @escaping @Sendable (String) async -> BeanShelfCurveMeta = { BeanShelfCurveMeta.defaultResolve(curveId: $0) },
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs,
        onLocalDataMutated: (@Sendable () async -> Void)? = nil,
        onLog: (@Sendable (String, String) async -> Void)? = nil
    ) {
        self.identityProvider = identityProvider
        self.serverVersionName = serverVersionName
        self.inventoryStore = inventoryStore
        self.metadataStore = metadataStore
        self.journalStore = journalStore
        self.linkStore = linkStore
        self.secretsStore = secretsStore
        self.samplesProvider = samplesProvider
        self.curveMetaProvider = curveMetaProvider
        self.clock = clock
        self.onLocalDataMutated = onLocalDataMutated
        self.onLog = onLog
    }

    public func resetActiveSessions() {
        sessionStats.removeAll()
    }

    // MARK: - Step 1: Begin Session

    public func beginSession(
        clientId: String,
        request: SessionBeginRequest
    ) async throws -> SessionBeginResponse {
        _ = request
        let now = clock()
        try? await secretsStore.touchLastConnected(clientId: clientId, nowMs: now)

        sessionStats = sessionStats.filter { now - $0.value.createdAtMs <= SyncProtocol.sessionRetentionMs }
        let sessionId = "sess-\(UUID().uuidString.lowercased())"
        sessionStats[sessionId] = ActiveSessionStats(createdAtMs: now)

        let cursor = await linkStore.peerCursor(peerId: clientId)
        let eventCount = await inventoryStore.events().count
        let serverEventSeq = try await linkStore.nextEventSeq(minValue: Int64(eventCount))
        let serverBrewSeq = await linkStore.currentBrewSeq()
        let linkedCount = await linkStore.allLinks().count
        let unlinked = await collectUnlinkedServerSummaries()

        return SessionBeginResponse(
            sessionId: sessionId,
            serverTimeMs: now,
            isInitialLink: cursor.lastSyncMs == 0,
            serverEventSeq: serverEventSeq,
            serverBrewSeq: serverBrewSeq,
            linkedCount: linkedCount,
            activeUnlinkedBeans: unlinked
        )
    }

    // MARK: - Step 2: Reconcile Links

    public func reconcileLinks(
        clientId: String,
        request: ReconcileLinksRequest
    ) async throws -> ReconcileLinksResponse {
        let now = clock()
        let serverSummaries = await collectUnlinkedServerSummaries()
        let pairs = SyncMatcher.matchExistingBeans(
            cellarBeans: request.unlinkedCellarBeans,
            serverBeans: serverSummaries
        )

        var matchedIds = Set<String>()
        var matchedLinks: [MatchedLink] = []
        let batchesById = Dictionary(
            uniqueKeysWithValues: (await inventoryStore.batches()).map { ($0.batch.id, $0) }
        )

        for pair in pairs {
            let cb = pair.cellarBean
            let sb = pair.serverBean
            let linkId = SyncProtocol.beanShelfLinkId(cb.externalBeanId)
            matchedIds.insert(cb.externalBeanId)

            let link = BeanSyncLink(
                linkId: linkId,
                localBeanId: sb.localBeanId,
                localBatchId: sb.localBatchId,
                externalBeanId: cb.externalBeanId,
                peerId: clientId,
                linkedAtMs: now
            )
            try await linkStore.upsertLink(link)

            let currentBalance = batchesById[sb.localBatchId]?.balanceMg ?? sb.balanceMg
            let desiredBalance = max(0, cb.balanceMg)
            let rawDelta = desiredBalance - currentBalance
            var reconcileEventId: String?
            var appliedDelta: Int64 = 0
            var alignedBalance = currentBalance

            if abs(rawDelta) > SyncProtocol.balanceEpsilonMg {
                let safeDelta = (currentBalance + rawDelta < 0) ? -currentBalance : rawDelta
                if safeDelta != 0 {
                    let evId = SyncProtocol.reconcileEventId(linkId)
                    let ev = try await inventoryStore.adjust(
                        eventId: evId,
                        batchId: sb.localBatchId,
                        deltaMg: safeDelta,
                        reason: "与豆仓首次关联对齐余量",
                        occurredAtEpochMs: now
                    )
                    reconcileEventId = ev.eventId
                    appliedDelta = ev.deltaMg
                    alignedBalance = ev.balanceMg
                }
            }

            // Record baseline AFTER reconcile alignment so pre-link history is never replayed.
            try await ensurePeerLinkBaseline(
                clientId: clientId,
                sessionId: request.sessionId,
                link: link
            )

            matchedLinks.append(MatchedLink(
                linkId: linkId,
                externalBeanId: cb.externalBeanId,
                localBeanId: sb.localBeanId,
                localBatchId: sb.localBatchId,
                reconcileEventId: reconcileEventId,
                reconcileDeltaMg: appliedDelta,
                alignedBalanceMg: alignedBalance
            ))
        }

        let unmatched = request.unlinkedCellarBeans
            .map(\.externalBeanId)
            .filter { !$0.isEmpty && !matchedIds.contains($0) }

        if var stats = sessionStats[request.sessionId] {
            stats.reconciledCount = matchedLinks.count
            sessionStats[request.sessionId] = stats
        }

        return ReconcileLinksResponse(
            matchedLinks: matchedLinks,
            unmatchedCellarBeanIds: unmatched
        )
    }

    // MARK: - Step 3: Sync Beans

    public func syncBeans(
        clientId: String,
        request: SyncBeansRequest
    ) async throws -> SyncBeansResponse {
        let now = clock()
        var mergedBeans: [BeanSnapshotDto] = []
        var newFromServer: [BeanSnapshotDto] = []
        var incomingLinkIds = Set<String>()

        for incoming in request.beans {
            let resolvedLinkId: String
            if !incoming.linkId.isEmpty {
                resolvedLinkId = incoming.linkId
            } else if !incoming.externalBeanId.isEmpty {
                resolvedLinkId = SyncProtocol.beanShelfLinkId(incoming.externalBeanId)
            } else {
                continue
            }
            incomingLinkIds.insert(resolvedLinkId)

            var existingLink = await linkStore.findLink(linkId: resolvedLinkId)
            if existingLink == nil, !incoming.externalBeanId.isEmpty {
                existingLink = await linkStore.findLink(byExternalBeanId: incoming.externalBeanId)
            }

            if let existingLink {
                try await ensurePeerLinkBaseline(
                    clientId: clientId,
                    sessionId: request.sessionId,
                    link: existingLink
                )
                guard let localSnap = await buildLocalBeanSnapshot(link: existingLink) else { continue }
                if await metadataStore.isDeleted(existingLink.localBatchId) {
                    // Locally soft-deleted batch is authoritative: never resurrect from remote LWW,
                    // and push canonical 0g / DONE / archived snapshot back if remote still thinks it's active.
                    if !incoming.archived
                        || incoming.storageStatus != SyncProtocol.statusDone
                        || incoming.balanceMg != 0 {
                        mergedBeans.append(localSnap)
                        mutateSessionStats(request.sessionId) { $0.beansMergedCount += 1 }
                    }
                    continue
                }
                let mergedResult = SyncMatcher.mergeBeanFieldsLww(local: localSnap, remote: incoming)
                if mergedResult.localChanged {
                    try await persistMergedBeanToLocal(link: existingLink, merged: mergedResult.merged)
                }
                if mergedResult.remoteChanged {
                    mergedBeans.append(mergedResult.merged)
                }
                if mergedResult.localChanged || mergedResult.remoteChanged {
                    mutateSessionStats(request.sessionId) { $0.beansMergedCount += 1 }
                }
            } else {
                // Unlinked inbound filter: strictly STOCK / CHILLED may create a new local bean.
                guard SyncProtocol.isSyncEligibleNewCellarStatus(incoming.storageStatus) else {
                    continue
                }
                let created = try await createLocalBeanFromCellar(
                    clientId: clientId,
                    linkId: resolvedLinkId,
                    dto: incoming,
                    nowMs: now
                )
                try await ensurePeerLinkBaseline(
                    clientId: clientId,
                    sessionId: request.sessionId,
                    link: created
                )
                if let canonical = await buildLocalBeanSnapshot(link: created) {
                    mergedBeans.append(canonical)
                }
                mutateSessionStats(request.sessionId) { $0.beansMergedCount += 1 }
            }
        }

        // Export unlinked active OpenHOYI batches (balanceMg > 0 && !archived) plus post-link
        // newly emptied/archived batches as DONE while keeping pre-link archived/empty batches frozen.
        let peerCursor = await linkStore.peerCursor(peerId: clientId)
        let peerBaselines = peerCursor.linkBaselines
        let peerLinkCutoffMs = await resolvePeerLinkCutoffMs(clientId: clientId, peerCursor: peerCursor)

        let allEvents = await inventoryStore.events()
        let allBatches = await inventoryStore.batches()
        var batchAddTimeMs: [String: Int64] = [:]
        var revertedShotIds = Set<String>()
        for ev in allEvents {
            if ev.kind == .add && batchAddTimeMs[ev.batchId] == nil {
                batchAddTimeMs[ev.batchId] = ev.occurredAtEpochMs ?? 0
            } else if ev.eventId.hasPrefix(SyncProtocol.eventPrefixShotRevert) {
                let sid = String(ev.eventId.dropFirst(SyncProtocol.eventPrefixShotRevert.count))
                revertedShotIds.insert(sid)
            }
        }

        var postLinkShotBatchIds = Set<String>()
        if peerLinkCutoffMs > 0 {
            for ev in allEvents {
                if ev.eventId.hasPrefix(SyncProtocol.eventPrefixShotDose),
                   ev.kind == .consume,
                   ev.deltaMg < 0 {
                    let sid = String(ev.eventId.dropFirst(SyncProtocol.eventPrefixShotDose.count))
                    if !revertedShotIds.contains(sid), (ev.occurredAtEpochMs ?? 0) >= peerLinkCutoffMs {
                        postLinkShotBatchIds.insert(ev.batchId)
                    }
                }
            }

            var latestBatchByBean: [String: String] = [:]
            for bb in allBatches {
                let prevId = latestBatchByBean[bb.batch.bean.id]
                let prevTs = prevId.flatMap { batchAddTimeMs[$0] } ?? Int64.min
                let curTs = batchAddTimeMs[bb.batch.id] ?? Int64.min
                if prevId == nil || curTs >= prevTs {
                    latestBatchByBean[bb.batch.bean.id] = bb.batch.id
                }
            }

            for entry in await journalStore.entries() {
                let obs = entry.observation
                guard let beanId = entry.notes.beanId,
                      obs.status == .ended,
                      !revertedShotIds.contains(obs.id),
                      obs.startedAtMs >= peerLinkCutoffMs,
                      isQualifiedFallbackShot(entry),
                      let latestBatch = latestBatchByBean[beanId] else {
                    continue
                }
                postLinkShotBatchIds.insert(latestBatch)
            }
        }

        for bb in allBatches {
            let batch = bb.batch
            let isDeleted = await metadataStore.isDeleted(batch.id)
            let isArchivedOrEmpty = (await metadataStore.isArchived(batch.id)) || bb.balanceMg <= 0
            let createdAfterLink = peerLinkCutoffMs > 0 && (batchAddTimeMs[batch.id] ?? 0) >= peerLinkCutoffMs
            let hasPostLinkBrew = postLinkShotBatchIds.contains(batch.id)
            let allowExport = !isDeleted && (!isArchivedOrEmpty || createdAfterLink || hasPostLinkBrew)

            if let existing = await linkStore.findLink(byBatchId: batch.id) {
                if incomingLinkIds.contains(existing.linkId) || peerBaselines[existing.linkId] != nil {
                    continue
                }
                guard allowExport else { continue }
                try await ensurePeerLinkBaseline(
                    clientId: clientId,
                    sessionId: request.sessionId,
                    link: existing
                )
                if var snap = await buildLocalBeanSnapshot(link: existing) {
                    if isArchivedOrEmpty {
                        snap.storageStatus = SyncProtocol.statusDone
                        snap.archived = true
                    }
                    newFromServer.append(snap)
                    mutateSessionStats(request.sessionId) { $0.newServerBeansCount += 1 }
                }
                continue
            }

            guard allowExport else { continue }
            let linkId = SyncProtocol.openHoyiLinkId(batch.id)
            let link = BeanSyncLink(
                linkId: linkId,
                localBeanId: batch.bean.id,
                localBatchId: batch.id,
                externalBeanId: "",
                peerId: clientId,
                linkedAtMs: now
            )
            try await linkStore.upsertLink(link)
            try await ensurePeerLinkBaseline(
                clientId: clientId,
                sessionId: request.sessionId,
                link: link
            )
            if var snap = await buildLocalBeanSnapshot(link: link) {
                if isArchivedOrEmpty {
                    snap.storageStatus = SyncProtocol.statusDone
                    snap.archived = true
                }
                newFromServer.append(snap)
                mutateSessionStats(request.sessionId) { $0.newServerBeansCount += 1 }
            }
        }

        return SyncBeansResponse(mergedBeans: mergedBeans, newFromServer: newFromServer)
    }

    // MARK: - Step 4: Sync Ledger

    public func syncLedger(
        clientId: String,
        request: SyncLedgerRequest
    ) async throws -> SyncLedgerResponse {
        let initialEvents = await inventoryStore.events()
        var existingEventIds = Set(initialEvents.map(\.eventId))
        let newlyLinkedInSession = sessionStats[request.sessionId]?.newlyLinkedInSession ?? []
        let peerCursorForInbound = await linkStore.peerCursor(peerId: clientId)

        var appliedClientEventIds: [String] = []
        var warnings: [SyncWarningDto] = []
        var groupedOrder: [String] = []
        var groupedByLink: [String: [LedgerEventDto]] = [:]

        for ev in request.clientEvents {
            let trimmedId = ev.eventId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedId.isEmpty,
                  ev.eventId.utf16.count <= (BeanInventoryStore.maxIdLengthUTF16 - SyncProtocol.eventPrefixSyncFloorClamp.utf16.count),
                  !ev.linkId.isEmpty,
                  ev.deltaMg != 0 else {
                continue
            }
            if existingEventIds.contains(ev.eventId) {
                appliedClientEventIds.append(ev.eventId)
                continue
            }
            guard await linkStore.findLink(linkId: ev.linkId) != nil else { continue }

            // Symmetric P0 Defense 1: never apply inbound ledger events in the same session where
            // this linkId was just created/reconciled from snapshot balanceMg.
            if newlyLinkedInSession.contains(ev.linkId) {
                appliedClientEventIds.append(ev.eventId)
                continue
            }
            // Symmetric P0 Defense 2: across subsequent sessions, ignore pre-link historical events
            // whose timestamp predates linkedAtMs beyond the ±5m max clock skew window.
            if let inboundBaseline = peerCursorForInbound.linkBaselines[ev.linkId],
               inboundBaseline.linkedAtMs > 0,
               ev.occurredAtMs > 0,
               ev.occurredAtMs < inboundBaseline.linkedAtMs - SyncProtocol.clockSkewMaxMs {
                appliedClientEventIds.append(ev.eventId)
                continue
            }

            if groupedByLink[ev.linkId] == nil {
                groupedOrder.append(ev.linkId)
                groupedByLink[ev.linkId] = []
            }
            groupedByLink[ev.linkId]?.append(ev)
        }

        for linkId in groupedOrder {
            guard let eventsForLink = groupedByLink[linkId],
                  let link = await linkStore.findLink(linkId: linkId),
                  let batchBalance = await inventoryStore.batch(id: link.localBatchId) else {
                continue
            }
            let plan = SyncMatcher.planBalanceConvergence(
                initialBalanceMg: batchBalance.balanceMg,
                incomingEvents: eventsForLink
            )
            for step in plan.steps {
                let occurredAt = step.occurredAtMs >= 0 ? step.occurredAtMs : clock()
                let cleanedReason = Self.safeTrim(step.reason, maxChars: BeanInventoryStore.maxTextLengthUTF16)
                let finalReason = cleanedReason.isEmpty ? "来自豆仓同步流水" : cleanedReason
                _ = try await inventoryStore.adjust(
                    eventId: step.eventId,
                    batchId: link.localBatchId,
                    deltaMg: step.deltaMg,
                    reason: finalReason,
                    occurredAtEpochMs: occurredAt
                )
                existingEventIds.insert(step.eventId)
                if !step.isFloorClamp {
                    appliedClientEventIds.append(step.eventId)
                }
            }
            warnings.append(contentsOf: plan.warnings)
            for warning in plan.warnings {
                await onLog?("WARN", "库存并发保底对齐(\(linkId)): \(warning.message)")
            }
        }

        // Export ONLY committed BeanInventoryStore events (strictly NEVER BeanPreparationStore!).
        let allEvents = await inventoryStore.events()
        let peerCursor = await linkStore.peerCursor(peerId: clientId)
        let revertedShotIds = Set(
            allEvents
                .filter { $0.eventId.hasPrefix(SyncProtocol.eventPrefixShotRevert) }
                .map { String($0.eventId.dropFirst(SyncProtocol.eventPrefixShotRevert.count)) }
        )

        var serverEvents: [LedgerEventDto] = []
        for (index, ev) in allEvents.enumerated() {
            let seq = Int64(index + 1)
            if seq <= request.sinceServerEventSeq { continue }
            if ev.kind == .add { continue }
            if SyncProtocol.isInternalSyncEventId(ev.eventId) { continue }
            guard let link = await linkStore.findLink(byBatchId: ev.batchId) else { continue }

            // Freeze pre-link baseline events so syncLedger never replays historical deductions.
            let baseline = peerCursor.linkBaselines[link.linkId]
            if let baseline,
               index < baseline.baselineEventIndex || baseline.baselineEventIds.contains(ev.eventId) {
                continue
            }

            let shotId = SyncProtocol.extractShotId(from: ev.eventId)
            let wasBaselineShot = baseline != nil && shotId != nil && baseline!.baselineShotIds.contains(shotId!)
            if let shotId,
               revertedShotIds.contains(shotId),
               peerCursor.syncedShots[shotId] == nil,
               !wasBaselineShot {
                continue
            }

            serverEvents.append(LedgerEventDto(
                eventId: ev.eventId,
                linkId: link.linkId,
                kind: ev.kind == .consume ? SyncProtocol.ledgerKindConsume : SyncProtocol.ledgerKindAdjust,
                deltaMg: ev.deltaMg,
                occurredAtMs: ev.occurredAtEpochMs ?? 0,
                shotId: shotId,
                reason: ev.reason
            ))
        }

        let serverEventSeq = try await linkStore.nextEventSeq(minValue: Int64(allEvents.count))
        mutateSessionStats(request.sessionId) { $0.clientLedgerCount = appliedClientEventIds.count }

        return SyncLedgerResponse(
            serverEventSeq: serverEventSeq,
            appliedClientEventIds: appliedClientEventIds,
            warnings: warnings,
            serverEvents: serverEvents
        )
    }

    // MARK: - Step 5: Sync Brews

    public func syncBrews(
        clientId: String,
        request: SyncBrewsRequest
    ) async throws -> SyncBrewsResponse {
        let now = clock()
        if !request.sessionId.isEmpty && sessionStats[request.sessionId] == nil {
            sessionStats[request.sessionId] = ActiveSessionStats(createdAtMs: now)
        }

        var updatedFromClientShots = Set<String>()

        // 1. Apply client note/rating LWW updates strictly on existing OpenHOYI shots.
        for update in request.clientNoteUpdates {
            guard !update.shotId.isEmpty, update.notesUpdatedAtMs > 0 else { continue }
            guard let existing = await journalStore.find(id: update.shotId) else { continue }
            let localTs = existing.notes.notesUpdatedAtMs ?? 0
            if update.notesUpdatedAtMs > localTs {
                let validRating = update.rating.flatMap { (1...5).contains($0) ? $0 : nil }
                var nextNotes = existing.notes
                nextNotes.taste = Self.truncateUTF16(update.taste, maxUnits: 16_000)
                nextNotes.rating = validRating
                if !update.grind.isEmpty {
                    nextNotes.grind = Self.truncateUTF16(update.grind, maxUnits: 16_000)
                }
                nextNotes.notesUpdatedAtMs = update.notesUpdatedAtMs
                try await journalStore.edit(id: update.shotId, notes: nextNotes)
                updatedFromClientShots.insert(update.shotId)
                mutateSessionStats(request.sessionId) { $0.notesUpdatedCount += 1 }
            }
        }

        // 2. Project eligible real ENDED shots (incl. historical backfill with deductedDoseMg=0),
        //    reverts, and newer OpenHOYI note updates — staging pending state until /commit ACK!
        let allEvents = await inventoryStore.events()
        var consumeByShot: [String: InventoryEvent] = [:]
        var revertByShot: [String: InventoryEvent] = [:]
        for ev in allEvents {
            if ev.eventId.hasPrefix(SyncProtocol.eventPrefixShotDose),
               ev.kind == .consume,
               ev.deltaMg < 0 {
                let sid = String(ev.eventId.dropFirst(SyncProtocol.eventPrefixShotDose.count))
                consumeByShot[sid] = ev
            } else if ev.eventId.hasPrefix(SyncProtocol.eventPrefixShotRevert) {
                let sid = String(ev.eventId.dropFirst(SyncProtocol.eventPrefixShotRevert.count))
                revertByShot[sid] = ev
            }
        }

        let peerCursor = await linkStore.peerCursor(peerId: clientId)
        mutateSessionStats(request.sessionId) {
            $0.pendingNewBrews.removeAll()
            $0.pendingNoteUpdates.removeAll()
            $0.pendingRevertedShots.removeAll()
        }

        var brews: [BrewRecordDto] = []
        var revertedShots: [RevertedShotDto] = []
        var noteUpdatesFromServer: [BrewNoteUpdateDto] = []
        var hasPendingBrewChanges = false

        for entry in await journalStore.entries() {
            let obs = entry.observation
            let shotId = obs.id
            let prior = peerCursor.syncedShots[shotId]

            if let revertEvent = revertByShot[shotId] {
                if let prior, !prior.revertedPushed {
                    revertedShots.append(RevertedShotDto(
                        shotId: shotId,
                        revertEventId: revertEvent.eventId,
                        revertedAtMs: revertEvent.occurredAtEpochMs ?? now
                    ))
                    mutateSessionStats(request.sessionId) {
                        if !$0.pendingRevertedShots.contains(shotId) {
                            $0.pendingRevertedShots.append(shotId)
                        }
                    }
                    hasPendingBrewChanges = true
                }
                continue
            }

            guard obs.status == .ended else { continue }

            let consumeEv = consumeByShot[shotId]
            let resolvedLink: BeanSyncLink?
            if let consumeEv {
                resolvedLink = await linkStore.findLink(byBatchId: consumeEv.batchId)
            } else {
                resolvedLink = await resolveFallbackShotLink(entry: entry)
            }
            guard let link = resolvedLink else { continue }

            let baseline = peerCursor.linkBaselines[link.linkId]
            let isHistoricalBackfill = baseline != nil && (
                baseline!.baselineShotIds.contains(shotId)
                    || (consumeEv != nil && baseline!.baselineEventIds.contains(consumeEv!.eventId))
            )

            let isRealExtraction = consumeEv != nil || isQualifiedFallbackShot(entry)
            guard isRealExtraction else { continue }

            if let prior {
                let localNoteTs = entry.notes.notesUpdatedAtMs ?? 0
                if updatedFromClientShots.contains(shotId) {
                    let updatedState = PeerShotState(
                        shotId: prior.shotId,
                        linkId: prior.linkId,
                        syncedAtMs: prior.syncedAtMs,
                        revertedPushed: prior.revertedPushed,
                        lastNotesUpdatedAtMs: localNoteTs
                    )
                    mutateSessionStats(request.sessionId) { $0.pendingNoteUpdates[shotId] = updatedState }
                    hasPendingBrewChanges = true
                } else if localNoteTs > prior.lastNotesUpdatedAtMs {
                    noteUpdatesFromServer.append(BrewNoteUpdateDto(
                        shotId: shotId,
                        rating: entry.notes.rating,
                        taste: entry.notes.taste,
                        grind: entry.notes.grind,
                        curveExpectation: entry.notes.curveExpectation,
                        nextAdjustment: entry.notes.nextAdjustment,
                        notesUpdatedAtMs: localNoteTs
                    ))
                    let updatedState = PeerShotState(
                        shotId: prior.shotId,
                        linkId: prior.linkId,
                        syncedAtMs: prior.syncedAtMs,
                        revertedPushed: prior.revertedPushed,
                        lastNotesUpdatedAtMs: localNoteTs
                    )
                    mutateSessionStats(request.sessionId) {
                        $0.pendingNoteUpdates[shotId] = updatedState
                        $0.notesUpdatedCount += 1
                    }
                    hasPendingBrewChanges = true
                }
            } else {
                let dto = await buildBrewRecordDto(
                    entry: entry,
                    linkId: link.linkId,
                    consumeEvent: consumeEv,
                    historicalBackfill: isHistoricalBackfill
                )
                brews.append(dto)
                let staged = PeerShotState(
                    shotId: shotId,
                    linkId: link.linkId,
                    syncedAtMs: now,
                    revertedPushed: false,
                    lastNotesUpdatedAtMs: entry.notes.notesUpdatedAtMs ?? 0
                )
                mutateSessionStats(request.sessionId) { $0.pendingNewBrews[shotId] = staged }
                hasPendingBrewChanges = true
            }
        }

        let currentBrewSeq = await linkStore.currentBrewSeq()
        let nextBrewSeq = hasPendingBrewChanges ? (currentBrewSeq + 1) : currentBrewSeq

        return SyncBrewsResponse(
            brewSeq: nextBrewSeq,
            brews: brews,
            revertedShots: revertedShots,
            noteUpdatesFromServer: noteUpdatesFromServer
        )
    }

    // MARK: - Step 6: Commit Session

    public func commitSession(
        clientId: String,
        request: SessionCommitRequest
    ) async throws -> BeanShelfCommitOutcome {
        let now = clock()
        var stats = sessionStats.removeValue(forKey: request.sessionId)

        let ackedShotIds = Set(request.ackedShotIds)
        let ackedRevertIds = Set(request.ackedRevertShotIds)

        let committedNewBrews: [PeerShotState] = stats?.pendingNewBrews.values
            .filter { ackedShotIds.contains($0.shotId) } ?? []
        let committedNoteUpdates: [PeerShotState] = stats.map { Array($0.pendingNoteUpdates.values) } ?? []
        let committedReverts: [String] = stats?.pendingRevertedShots
            .filter { ackedRevertIds.contains($0) } ?? []

        let allShotsToPersist = committedNewBrews + committedNoteUpdates
        stats?.brewsPushedCount = committedNewBrews.count
        stats?.revertsPushedCount = committedReverts.count

        let currentBrewSeq = await linkStore.currentBrewSeq()
        let committedBrewSeq: Int64
        if !allShotsToPersist.isEmpty || !committedReverts.isEmpty {
            committedBrewSeq = max(currentBrewSeq, request.ackedServerBrewSeq)
        } else {
            committedBrewSeq = currentBrewSeq
        }

        let summary = Self.buildSummaryText(stats)
        try await linkStore.commitPeerSync(
            peerId: clientId,
            eventSeq: request.ackedServerEventSeq,
            brewSeq: committedBrewSeq,
            syncedAtMs: now,
            summary: summary,
            syncedShots: allShotsToPersist,
            revertedShotIds: committedReverts
        )
        try? await secretsStore.touchLastConnected(clientId: clientId, nowMs: now)

        let devName = await secretsStore.findDevice(clientId: clientId)?.clientDeviceName ?? ""
        let deviceLabel = devName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? clientId : devName
        await onLog?("INFO", "与 \(deviceLabel) 同步完成：\(summary)")
        await onLocalDataMutated?()

        let response = SessionCommitResponse(
            committed: true,
            serverTimeMs: now,
            committedEventSeq: request.ackedServerEventSeq,
            committedBrewSeq: committedBrewSeq
        )
        return BeanShelfCommitOutcome(response: response, summary: summary, deviceLabel: deviceLabel)
    }

    // MARK: - Private Helpers

    private func mutateSessionStats(_ sessionId: String, _ body: (inout ActiveSessionStats) -> Void) {
        guard !sessionId.isEmpty, var current = sessionStats[sessionId] else { return }
        body(&current)
        sessionStats[sessionId] = current
    }

    private func resolvePeerLinkCutoffMs(clientId: String, peerCursor: PeerSyncCursor) async -> Int64 {
        var candidates: [Int64] = []
        if let pairedAt = await secretsStore.findDevice(clientId: clientId)?.pairedAtMs, pairedAt > 0 {
            candidates.append(pairedAt)
        }
        if let minBaseline = peerCursor.linkBaselines.values.map(\.linkedAtMs).filter({ $0 > 0 }).min() {
            candidates.append(minBaseline)
        }
        if peerCursor.lastSyncMs > 0 {
            candidates.append(peerCursor.lastSyncMs)
        }
        return candidates.min() ?? 0
    }

    private func ensurePeerLinkBaseline(
        clientId: String,
        sessionId: String,
        link: BeanSyncLink
    ) async throws {
        let cursor = await linkStore.peerCursor(peerId: clientId)
        guard cursor.linkBaselines[link.linkId] == nil else { return }

        let linkedAt = clock()
        let allEvents = await inventoryStore.events()
        var batchEventIds = Set<String>()
        var batchShotIds = Set<String>()
        for ev in allEvents where ev.batchId == link.localBatchId {
            batchEventIds.insert(ev.eventId)
            if let sid = SyncProtocol.extractShotId(from: ev.eventId) {
                batchShotIds.insert(sid)
            }
        }
        for entry in await journalStore.entries() where entry.notes.beanId == link.localBeanId {
            batchShotIds.insert(entry.observation.id)
        }

        try await linkStore.recordBaseline(
            peerId: clientId,
            baseline: PeerLinkBaseline(
                linkId: link.linkId,
                baselineEventIndex: allEvents.count,
                baselineEventIds: batchEventIds,
                baselineShotIds: batchShotIds,
                linkedAtMs: linkedAt
            )
        )
        mutateSessionStats(sessionId) { $0.newlyLinkedInSession.insert(link.linkId) }
    }

    private func collectUnlinkedServerSummaries() async -> [ServerBeanSummary] {
        var out: [ServerBeanSummary] = []
        for bb in await inventoryStore.batches() {
            let batch = bb.batch
            if await metadataStore.isDeleted(batch.id) { continue }
            if await linkStore.findLink(byBatchId: batch.id) != nil { continue }
            let displayName = await metadataStore.displayNameOf(batch.bean.id) ?? batch.bean.name
            let roastIso = (await metadataStore.effectiveRoastedOn(batch: batch))
                .map { BeanCalendarDay.formatISO(epochDay: $0) } ?? ""
            let archived = await metadataStore.isArchived(batch.id)
            let storageStatus = await metadataStore.effectiveStorageStatus(batch.id)
            out.append(ServerBeanSummary(
                linkId: "",
                localBeanId: batch.bean.id,
                localBatchId: batch.id,
                name: displayName,
                roastDateIso: roastIso,
                initialMg: batch.initialMg,
                balanceMg: bb.balanceMg,
                archived: archived,
                storageStatus: storageStatus
            ))
        }
        return out
    }

    private func createLocalBeanFromCellar(
        clientId: String,
        linkId: String,
        dto: BeanSnapshotDto,
        nowMs: Int64
    ) async throws -> BeanSyncLink {
        let localBeanId = UUID().uuidString.lowercased()
        let localBatchId = UUID().uuidString.lowercased()
        let trimmedName = Self.safeTrim(dto.name, maxChars: BeanMetadataStore.maxDisplayNameChars)
        let safeName = trimmedName.isEmpty ? "未命名咖啡豆" : trimmedName
        let initialMg = max(dto.initialMg, dto.balanceMg, 1_000)
        let purchasedOn = BeanCalendarDay.parseISO(dto.purchasedDateIso)
        let roastedOn = dto.roastDateCleared ? nil : BeanCalendarDay.parseISO(dto.roastDateIso)

        let addEventId = SyncProtocol.syncAddEventId(
            peerId: clientId,
            externalBeanId: dto.externalBeanId.isEmpty ? linkId : dto.externalBeanId
        )
        _ = try await inventoryStore.addBatch(
            eventId: addEventId,
            batch: BeanBatch(
                id: localBatchId,
                bean: Bean(id: localBeanId, name: safeName),
                initialMg: initialMg,
                purchasedOnEpochDay: purchasedOn,
                roastedOnEpochDay: roastedOn,
                openedOnEpochDay: nil
            ),
            occurredAtEpochMs: nowMs
        )

        let desiredBalance = min(max(0, dto.balanceMg), initialMg)
        if initialMg - desiredBalance > SyncProtocol.balanceEpsilonMg {
            _ = try await inventoryStore.adjust(
                eventId: SyncProtocol.reconcileEventId(linkId),
                batchId: localBatchId,
                deltaMg: desiredBalance - initialMg,
                reason: "与豆仓首次关联对齐余量",
                occurredAtEpochMs: nowMs
            )
        }

        let link = BeanSyncLink(
            linkId: linkId,
            localBeanId: localBeanId,
            localBatchId: localBatchId,
            externalBeanId: dto.externalBeanId,
            peerId: clientId,
            linkedAtMs: nowMs
        )
        try await linkStore.upsertLink(link)
        try await persistMergedBeanToLocal(link: link, merged: dto)
        return link
    }

    private func buildLocalBeanSnapshot(link: BeanSyncLink) async -> BeanSnapshotDto? {
        guard let bb = await inventoryStore.batch(id: link.localBatchId) else { return nil }
        let batch = bb.batch
        let beanMeta = await metadataStore.metadataOf(batch.bean.id)
        let batchMeta = await metadataStore.batchMetadataOf(batch.id)

        let roastIso = (await metadataStore.effectiveRoastedOn(batch: batch))
            .map { BeanCalendarDay.formatISO(epochDay: $0) } ?? ""
        let purchasedIso = batch.purchasedOnEpochDay.map { BeanCalendarDay.formatISO(epochDay: $0) } ?? ""
        let openedIso = (await metadataStore.effectiveOpenedOn(batch: batch))
            .map { BeanCalendarDay.formatISO(epochDay: $0) } ?? ""
        let storageStatus = batchMeta.deleted
            ? SyncProtocol.statusDone
            : await metadataStore.effectiveStorageStatus(batch.id)
        let isBatchArchived = await metadataStore.isArchived(batch.id)
        let archived = batchMeta.deleted || isBatchArchived
        let exportedBalanceMg: Int64 = batchMeta.deleted ? 0 : bb.balanceMg

        let defaultCurveName: String
        let inferredStyle: String
        if !beanMeta.defaultCurveId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let curveMeta = await curveMetaProvider(beanMeta.defaultCurveId)
            defaultCurveName = curveMeta.curveName
            inferredStyle = curveMeta.mode == SyncProtocol.brewModeAutoPour
                ? BeanMetadataStore.styleHand
                : BeanMetadataStore.styleEsp
        } else {
            defaultCurveName = ""
            inferredStyle = ""
        }

        var combinedTs = beanMeta.updatedAt
        for (k, v) in batchMeta.updatedAt {
            combinedTs[k] = v
        }

        return BeanSnapshotDto(
            linkId: link.linkId,
            externalBeanId: link.externalBeanId,
            localBeanId: batch.bean.id,
            localBatchId: batch.id,
            name: beanMeta.displayName.isEmpty ? batch.bean.name : beanMeta.displayName,
            roaster: beanMeta.roaster,
            country: beanMeta.country,
            region: beanMeta.region,
            farm: beanMeta.farm,
            process: beanMeta.process,
            variety: beanMeta.variety,
            altitude: beanMeta.altitude,
            lotCode: batchMeta.lotCode,
            roastLevel: beanMeta.roastLevel,
            agtron: beanMeta.agtron,
            roastDateIso: roastIso,
            roastDateCleared: batchMeta.roastedOnCleared,
            purchasedDateIso: purchasedIso,
            openedOnIso: openedIso,
            restDays: beanMeta.restDays,
            peakDays: beanMeta.peakDays,
            initialMg: batch.initialMg,
            balanceMg: exportedBalanceMg,
            defaultDoseMg: beanMeta.defaultDoseMg,
            priceCents: batchMeta.priceCents,
            currency: batchMeta.currency.isEmpty ? BeanMetadataStore.defaultCurrency : batchMeta.currency,
            storageStatus: storageStatus,
            archived: archived,
            brewStyle: beanMeta.brewStyle.isEmpty ? inferredStyle : beanMeta.brewStyle,
            rating: beanMeta.rating,
            pinned: beanMeta.pinned,
            flavorNotes: SyncMatcher.splitFlavorNotes(beanMeta.flavorNotes),
            brewNotes: beanMeta.brewNotes,
            remark: batchMeta.remark,
            defaultCurveName: defaultCurveName,
            lastGrind: beanMeta.lastGrind,
            fieldUpdatedAtMs: combinedTs
        )
    }

    private func persistMergedBeanToLocal(
        link: BeanSyncLink,
        merged: BeanSnapshotDto
    ) async throws {
        guard let batch = await inventoryStore.batch(id: link.localBatchId)?.batch else { return }
        let curBean = await metadataStore.metadataOf(link.localBeanId)
        let curBatch = await metadataStore.batchMetadataOf(link.localBatchId)

        let beanFieldKeys: Set<String> = [
            "name", "roaster", "country", "region", "farm", "process", "variety", "altitude",
            "roastLevel", "agtron", "restDays", "peakDays", "defaultDoseMg", "brewStyle",
            "rating", "pinned", "flavorNotes", "brewNotes",
        ]
        let batchFieldKeys: Set<String> = [
            "lotCode", "roastDateIso", "priceCents", "currency", "storageStatus", "remark",
        ]

        var beanUpdatedAt = curBean.updatedAt
        var batchUpdatedAt = curBatch.updatedAt
        for (k, v) in merged.fieldUpdatedAtMs where v >= 0 {
            if beanFieldKeys.contains(k) { beanUpdatedAt[k] = v }
            if batchFieldKeys.contains(k) { batchUpdatedAt[k] = v }
        }

        let normalizedName = Self.safeTrim(merged.name, maxChars: BeanMetadataStore.maxDisplayNameChars)
        let displayName: String
        if !normalizedName.isEmpty && normalizedName != batch.bean.name {
            displayName = normalizedName
        } else if !curBean.displayName.isEmpty && normalizedName == batch.bean.name {
            displayName = ""
        } else {
            displayName = curBean.displayName
        }

        let joinedFlavor = SyncMatcher.joinFlavorForOpenHoyi(
            merged.flavorNotes,
            maxChars: BeanMetadataStore.maxFlavorChars
        )
        let normalizedBrewStyle = (try? BeanMetadataStore.normalizeBrewStyle(merged.brewStyle)) ?? ""

        var nextBeanMeta = curBean
        nextBeanMeta.flavorNotes = joinedFlavor
        nextBeanMeta.displayName = displayName
        nextBeanMeta.defaultDoseMg = merged.defaultDoseMg.flatMap { (1...BeanMetadataStore.maxDoseMg).contains($0) ? $0 : nil }
        nextBeanMeta.roaster = Self.safeTrim(merged.roaster, maxChars: BeanMetadataStore.maxRoasterChars)
        nextBeanMeta.country = Self.safeTrim(merged.country, maxChars: BeanMetadataStore.maxCountryChars)
        nextBeanMeta.region = Self.safeTrim(merged.region, maxChars: BeanMetadataStore.maxRegionChars)
        nextBeanMeta.farm = Self.safeTrim(merged.farm, maxChars: BeanMetadataStore.maxFarmChars)
        nextBeanMeta.process = Self.safeTrim(merged.process, maxChars: BeanMetadataStore.maxProcessChars)
        nextBeanMeta.variety = Self.safeTrim(merged.variety, maxChars: BeanMetadataStore.maxVarietyChars)
        nextBeanMeta.altitude = Self.safeTrim(merged.altitude, maxChars: BeanMetadataStore.maxAltitudeChars)
        nextBeanMeta.roastLevel = Self.safeTrim(merged.roastLevel, maxChars: BeanMetadataStore.maxRoastLevelChars)
        nextBeanMeta.agtron = merged.agtron.flatMap { (1...BeanMetadataStore.maxAgtron).contains($0) ? $0 : nil }
        nextBeanMeta.restDays = merged.restDays.flatMap { (0...BeanMetadataStore.maxRestDays).contains($0) ? $0 : nil }
        nextBeanMeta.peakDays = merged.peakDays.flatMap { (0...BeanMetadataStore.maxPeakDays).contains($0) ? $0 : nil }
        nextBeanMeta.brewStyle = normalizedBrewStyle
        nextBeanMeta.rating = merged.rating.flatMap { (1...5).contains($0) ? $0 : nil }
        nextBeanMeta.brewNotes = Self.safeMultiLine(merged.brewNotes, maxChars: BeanMetadataStore.maxBrewNotesChars)
        nextBeanMeta.pinned = merged.pinned
        nextBeanMeta.updatedAt = beanUpdatedAt
        try await metadataStore.putBeanMetadata(beanId: link.localBeanId, metadata: nextBeanMeta)

        let parsedRoast = BeanCalendarDay.parseISO(merged.roastDateIso)
        let roastOverride: String
        let roastCleared: Bool
        if let parsedRoast, parsedRoast != batch.roastedOnEpochDay {
            roastOverride = BeanCalendarDay.formatISO(epochDay: parsedRoast)
            roastCleared = false
        } else if parsedRoast == nil && (merged.roastDateCleared || batch.roastedOnEpochDay != nil) && merged.roastDateIso.isEmpty {
            roastOverride = ""
            roastCleared = batch.roastedOnEpochDay != nil
        } else {
            roastOverride = ""
            roastCleared = false
        }

        let rawNormStatus = (try? BeanMetadataStore.normalizeStorageStatus(merged.storageStatus)) ?? BeanMetadataStore.statusStock
        let normalizedStatus = rawNormStatus.isEmpty ? BeanMetadataStore.statusStock : rawNormStatus
        let archived = SyncProtocol.isArchivedStorageStatus(normalizedStatus)
        let priceCents = merged.priceCents.flatMap { (1...BeanMetadataStore.maxPriceCents).contains($0) ? $0 : nil }
        let currency: String
        if priceCents != nil {
            let fallbackCur = merged.currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? BeanMetadataStore.defaultCurrency
                : merged.currency
            currency = Self.safeTrim(fallbackCur, maxChars: BeanMetadataStore.maxCurrencyChars)
        } else {
            currency = ""
        }

        var nextBatchMeta = curBatch
        nextBatchMeta.archived = curBatch.deleted || archived
        nextBatchMeta.lotCode = Self.safeTrim(merged.lotCode, maxChars: BeanMetadataStore.maxLotCodeChars)
        nextBatchMeta.roastedOnOverride = roastOverride
        nextBatchMeta.roastedOnCleared = roastCleared
        nextBatchMeta.priceCents = priceCents
        nextBatchMeta.currency = currency
        nextBatchMeta.storageStatus = curBatch.deleted ? BeanMetadataStore.statusDone : normalizedStatus
        nextBatchMeta.remark = Self.safeMultiLine(merged.remark, maxChars: BeanMetadataStore.maxRemarkChars)
        nextBatchMeta.updatedAt = batchUpdatedAt
        try await metadataStore.putBatchMetadata(batchId: link.localBatchId, metadata: nextBatchMeta)
    }

    private func buildBrewRecordDto(
        entry: BrewJournalEntry,
        linkId: String,
        consumeEvent: InventoryEvent?,
        historicalBackfill: Bool
    ) async -> BrewRecordDto {
        let obs = entry.observation
        let notes = entry.notes
        let curveMeta = await curveMetaProvider(obs.curveId)
        let points = await samplesProvider(obs.id)

        let defaultDoseMg: Int64?
        if let beanId = notes.beanId {
            defaultDoseMg = await metadataStore.defaultDoseMgOf(beanId)
        } else {
            defaultDoseMg = nil
        }

        let displayDoseMg: Int64
        if let noteDose = notes.doseMg, noteDose > 0 {
            displayDoseMg = noteDose
        } else if let consumeEvent, -consumeEvent.deltaMg > 0 {
            displayDoseMg = -consumeEvent.deltaMg
        } else if let defaultDoseMg, defaultDoseMg > 0 {
            displayDoseMg = defaultDoseMg
        } else {
            displayDoseMg = 0
        }

        let actualDeductedMg: Int64
        if historicalBackfill || consumeEvent == nil {
            actualDeductedMg = 0
        } else {
            actualDeductedMg = max(0, -(consumeEvent?.deltaMg ?? 0))
        }

        let durationSeconds: Int
        let durationSource: String
        if let machineSec = obs.observedMachineElapsedSeconds, machineSec > 0 {
            durationSeconds = machineSec
            durationSource = SyncProtocol.durationSourceMachine
        } else if let covMs = obs.observedSampleCoverageMs, covMs > 0 {
            durationSeconds = max(1, Int((covMs + 500) / 1_000))
            durationSource = SyncProtocol.durationSourceSampleCoverage
        } else {
            durationSeconds = max(0, Int(((obs.elapsedMs ?? 0) + 500) / 1_000))
            durationSource = SyncProtocol.durationSourceSampleCoverage
        }

        let yieldHundredths = obs.weightHundredthsGram
            ?? points.last(where: { $0.beverageHundredthsGram != nil })?.beverageHundredthsGram

        var measuredTempAvg: Int?
        var measuredTempEnd: Int?
        var tempCompensated = false
        var peakPressure: Int?
        var avgPressure: Int?
        var avgMachineFlow: Int?
        var totalWater: Int?
        var avgCupFlow: Int?
        var firstDropMs: Int64?

        if !points.isEmpty {
            let brewingPoints = points.filter { $0.brewing != false }
            let effectivePoints = brewingPoints.isEmpty ? points : brewingPoints

            // PR #327 unified compensated temperature via ShotPoint.displayTemperatureHundredthsC (40°C..120°C)
            let tempPoints = effectivePoints.filter { p in
                let c = p.displayTemperatureHundredthsC
                return c >= 4_000 && c <= 12_000
            }
            if !tempPoints.isEmpty {
                let sumTemp = tempPoints.reduce(0) { $0 + $1.displayTemperatureHundredthsC }
                measuredTempAvg = Int((Double(sumTemp) / Double(tempPoints.count)).rounded())
                measuredTempEnd = tempPoints.last?.displayTemperatureHundredthsC
                tempCompensated = tempPoints.contains { $0.brewCompensationTenthsC != nil }
            }

            peakPressure = effectivePoints.map(\.pressureTenthsBar).max()
            let sumPress = effectivePoints.reduce(0) { $0 + $1.pressureTenthsBar }
            avgPressure = Int((Double(sumPress) / Double(effectivePoints.count)).rounded())
            let sumFlow = effectivePoints.reduce(0) { $0 + $1.machineFlowTenthsMlPerSecond }
            avgMachineFlow = Int((Double(sumFlow) / Double(effectivePoints.count)).rounded())
            totalWater = points.map(\.waterTenthsMl).max()

            let cupFlows = effectivePoints.compactMap(\.scaleFlowHundredths).filter { $0 >= 0 }
            if !cupFlows.isEmpty {
                let sumCupFlow = cupFlows.reduce(0, +)
                avgCupFlow = Int((Double(sumCupFlow) / Double(cupFlows.count)).rounded())
            }

            firstDropMs = points.first(where: { p in
                let w = p.beverageHundredthsGram ?? p.weightHundredthsGram ?? 0
                return w >= 10
            })?.elapsedMs
        }

        return BrewRecordDto(
            shotId: obs.id,
            linkId: linkId,
            reverted: false,
            deductEventId: consumeEvent?.eventId,
            startedAtMs: obs.startedAtMs,
            endedAtMs: obs.endedAtMs ?? obs.startedAtMs,
            mode: curveMeta.mode,
            curveId: obs.curveId,
            curveName: curveMeta.curveName,
            recipeShareUrl: curveMeta.recipeShareUrl,
            doseMg: displayDoseMg,
            deductedDoseMg: actualDeductedMg,
            stockAlreadySettled: historicalBackfill || consumeEvent == nil || actualDeductedMg == 0,
            historicalBackfill: historicalBackfill,
            yieldHundredthsGram: yieldHundredths,
            totalWaterTenthsMl: totalWater,
            durationSeconds: durationSeconds,
            durationSource: durationSource,
            targetTempC: curveMeta.targetTempC,
            measuredTempAvgHundredthsC: measuredTempAvg,
            measuredTempEndHundredthsC: measuredTempEnd,
            tempCompensated: tempCompensated,
            peakPressureTenthsBar: peakPressure,
            avgPressureTenthsBar: avgPressure,
            avgMachineFlowTenthsMlPerSec: avgMachineFlow,
            avgCupFlowHundredthsGps: avgCupFlow,
            firstDropMs: firstDropMs,
            grind: notes.grind,
            taste: notes.taste,
            curveExpectation: notes.curveExpectation,
            nextAdjustment: notes.nextAdjustment,
            rating: notes.rating,
            notesUpdatedAtMs: notes.notesUpdatedAtMs
        )
    }

    private func resolveFallbackShotLink(entry: BrewJournalEntry) async -> BeanSyncLink? {
        guard let beanId = entry.notes.beanId else { return nil }
        for bb in await inventoryStore.batches() where bb.batch.bean.id == beanId {
            if let link = await linkStore.findLink(byBatchId: bb.batch.id) {
                return link
            }
        }
        return nil
    }

    private func isQualifiedFallbackShot(_ entry: BrewJournalEntry) -> Bool {
        let obs = entry.observation
        guard entry.notes.beanId != nil else { return false }
        if RealExtractionClassifier.isShortManualRinse(
            curveId: obs.curveId,
            ended: true,
            seconds: obs.observedMachineElapsedSeconds,
            interrupted: obs.machineTimingInterrupted
        ) {
            return false
        }
        let weight = obs.weightHundredthsGram ?? 0
        let dur = obs.observedMachineElapsedSeconds ?? Int((obs.observedSampleCoverageMs ?? 0) / 1_000)
        return weight >= 500 || dur >= 8
    }

    private static func safeTrim(_ raw: String, maxChars: Int) -> String {
        let stripped = BeanMetadataStore.stripControlChars(raw, allowNewline: false)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return truncateUTF16(stripped, maxUnits: maxChars)
    }

    private static func safeMultiLine(_ raw: String, maxChars: Int) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let stripped = BeanMetadataStore.stripControlChars(normalized, allowNewline: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return truncateUTF16(stripped, maxUnits: maxChars)
    }

    private static func truncateUTF16(_ value: String, maxUnits: Int) -> String {
        guard maxUnits > 0 else { return "" }
        if value.utf16.count <= maxUnits { return value }
        var out = ""
        var used = 0
        for character in value {
            let units = character.utf16.count
            if used + units > maxUnits { break }
            out.append(character)
            used += units
        }
        return out
    }

    private static func buildSummaryText(_ stats: ActiveSessionStats?) -> String {
        guard let stats else { return "同步完成" }
        var parts: [String] = []
        let beans = stats.reconciledCount + stats.beansMergedCount + stats.newServerBeansCount
        if beans > 0 { parts.append("\(beans) 款豆") }
        if stats.clientLedgerCount > 0 { parts.append("\(stats.clientLedgerCount) 条流水") }
        if stats.brewsPushedCount > 0 { parts.append("\(stats.brewsPushedCount) 条出杯") }
        if stats.revertsPushedCount > 0 { parts.append("\(stats.revertsPushedCount) 条退豆") }
        if stats.notesUpdatedCount > 0 { parts.append("\(stats.notesUpdatedCount) 条笔记") }
        return parts.isEmpty ? "已是最新，无需更新" : "已同步 \(parts.joined(separator: " · "))"
    }
}
