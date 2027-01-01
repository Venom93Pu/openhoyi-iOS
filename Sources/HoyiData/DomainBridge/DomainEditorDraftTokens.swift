import Foundation
import HoyiProtocol

/// Process-local one-shot prefill draft token registry shared across M5b (`HoyiAI`),
/// M5c (`HoyiNetwork` Open MCP), and `AppShellStore`.
///
/// Opening a draft never writes to disk; only an explicit user Save action inside a native editor
/// consumes the token after re-verifying revision / baseline anti-ABA checks. Calling
/// `invalidateAll()` before `AppBackupEngine.restoreBackup` or API-key rotation immediately
/// invalidates all outstanding tokens across all 4 proposal domains.
public actor DomainEditorDraftTokens {
    public static let shared = DomainEditorDraftTokens()
    public static let maxDraftsPerDomain = 8

    private struct CurveEntry: Sendable {
        let proposal: DomainCustomCurveProposal
        let store: CustomCurveStore
        let resolveFactory: @Sendable (String) async -> FactoryCurve?
        let resolveAdvancedPreset: @Sendable (String) async -> CustomCurveDocument?
        let originCurrent: @Sendable () async -> Bool
        let onCommitted: @Sendable () async -> Void
        var inFlight: Bool = false
        var closed: Bool = false
    }

    private struct BeanEntry: Sendable {
        let proposal: DomainBeanProposal
        let beanExists: @Sendable (String) async -> Bool
        let originCurrent: @Sendable () async -> Bool
        let currentFlavor: @Sendable (String) async -> String?
        let currentEditSnapshot: (@Sendable (String) async -> DomainBeanEditSnapshot?)?
        let onCommitted: @Sendable () async -> Void
        var inFlight: Bool = false
        var closed: Bool = false
    }

    private struct SequenceEntry: Sendable {
        let proposal: DomainSequenceProposal
        let store: CurveSequenceStore
        let originCurrent: @Sendable () async -> Bool
        let onCommitted: @Sendable () async -> Void
        var inFlight: Bool = false
        var closed: Bool = false
    }

    private struct ReviewEntry: Sendable {
        let proposal: DomainBrewReviewProposal
        let journal: BrewJournalStore
        let originCurrent: @Sendable () async -> Bool
        let onCommitted: @Sendable () async -> Void
        var inFlight: Bool = false
        var closed: Bool = false
    }

    private var curveOrder: [String] = []
    private var curveEntries: [String: CurveEntry] = [:]

    private var beanOrder: [String] = []
    private var beanEntries: [String: BeanEntry] = [:]

    private var sequenceOrder: [String] = []
    private var sequenceEntries: [String: SequenceEntry] = [:]

    private var reviewOrder: [String] = []
    private var reviewEntries: [String: ReviewEntry] = [:]

    public init() {}

    // MARK: - Global Invalidation (Backup Restore / Credential Rotation Barrier)

    /// Immediately invalidates and clears every pending editor draft token across all 4 domains.
    public func invalidateAll() {
        for key in curveEntries.keys { curveEntries[key]?.closed = true }
        curveEntries.removeAll()
        curveOrder.removeAll()

        for key in beanEntries.keys { beanEntries[key]?.closed = true }
        beanEntries.removeAll()
        beanOrder.removeAll()

        for key in sequenceEntries.keys { sequenceEntries[key]?.closed = true }
        sequenceEntries.removeAll()
        sequenceOrder.removeAll()

        for key in reviewEntries.keys { reviewEntries[key]?.closed = true }
        reviewEntries.removeAll()
        reviewOrder.removeAll()
    }

    public func activeCounts() -> (curves: Int, beans: Int, sequences: Int, reviews: Int) {
        (curveEntries.count, beanEntries.count, sequenceEntries.count, reviewEntries.count)
    }

    // MARK: - 1. Custom Curve Draft Tokens

    public func putCurve(
        proposal: DomainCustomCurveProposal,
        store: CustomCurveStore,
        resolveFactory: @escaping @Sendable (String) async -> FactoryCurve? = { _ in nil },
        originCurrent: @escaping @Sendable () async -> Bool = { true },
        onCommitted: @escaping @Sendable () async -> Void = {},
        resolveAdvancedPreset: @escaping @Sendable (String) async -> CustomCurveDocument? = { id in
            guard DomainProposalTextPolicy.isValidAdvancedPresetCurveId(id),
                  let spec = AdvancedCurveCatalog.template(for: id) else {
                return nil
            }
            return try? AdvancedCurveCatalog.toDocument(spec)
        }
    ) async throws -> String {
        let entry = CurveEntry(
            proposal: proposal,
            store: store,
            resolveFactory: resolveFactory,
            resolveAdvancedPreset: resolveAdvancedPreset,
            originCurrent: originCurrent,
            onCommitted: onCommitted
        )
        guard await isCurveEntryAvailable(entry) else {
            throw DomainProposalValidationError.staleRevision("Curve draft is already stale")
        }
        if curveOrder.count >= Self.maxDraftsPerDomain {
            let evicted = curveOrder.removeFirst()
            curveEntries.removeValue(forKey: evicted)
        }
        let token = UUID().uuidString.lowercased()
        curveOrder.append(token)
        curveEntries[token] = entry
        return token
    }

    public func curveProposal(for token: String) -> DomainCustomCurveProposal? {
        guard let entry = curveEntries[token], !entry.closed else { return nil }
        return entry.proposal
    }

    public func isCurveAvailable(token: String) async -> Bool {
        guard let entry = curveEntries[token] else { return false }
        return await isCurveEntryAvailable(entry)
    }

    @discardableResult
    public func saveCurve(
        token: String,
        edited: CustomCurveDocument,
        store: CustomCurveStore,
        permitted: @escaping @Sendable () -> Bool = { true }
    ) async throws -> CustomCurveDocument {
        guard let entry = curveEntries[token],
              !entry.closed,
              !entry.inFlight,
              entry.store === store else {
            throw DomainProposalValidationError.draftExpired("Curve editor draft expired; reopen the card")
        }
        curveEntries[token]?.inFlight = true
        let available = await isCurveEntryAvailable(entry)
        guard available, let current = curveEntries[token], !current.closed else {
            curveEntries[token]?.inFlight = false
            throw DomainProposalValidationError.draftExpired("Curve editor draft expired; reopen the card")
        }
        curveEntries[token]?.closed = true
        curveEntries.removeValue(forKey: token)
        curveOrder.removeAll { $0 == token }

        let saved = try await DomainCurveProposalValidator.verifyAndSave(
            proposal: entry.proposal,
            edited: edited,
            store: store,
            permitted: {
                entry.proposal.operation != .replace || permitted()
            }
        )
        await entry.onCommitted()
        return saved
    }

    public func removeCurve(token: String) {
        curveEntries[token]?.closed = true
        curveEntries.removeValue(forKey: token)
        curveOrder.removeAll { $0 == token }
    }

    private func isCurveEntryAvailable(_ entry: CurveEntry) async -> Bool {
        guard !entry.closed, await entry.originCurrent() else { return false }
        let targetId = entry.proposal.operation == .replace ? entry.proposal.after.id : nil
        let (revision, currentDoc) = await entry.store.aiWriteSnapshot(id: targetId)
        guard revision == entry.proposal.expectedRevision else { return false }
        if entry.proposal.operation == .replace {
            guard currentDoc == entry.proposal.before else { return false }
        } else {
            guard await entry.store.find(id: entry.proposal.after.id) == nil else { return false }
        }
        if let sourceId = entry.proposal.factorySourceId,
           let expectedFP = entry.proposal.factorySourceFingerprint {
            if DomainProposalTextPolicy.isValidAdvancedPresetCurveId(sourceId) {
                guard let preset = await entry.resolveAdvancedPreset(sourceId),
                      preset.id == sourceId,
                      preset.isBuiltInPreset,
                      preset.isAdvancedMode,
                      let base = try? CustomCurveDocument.fromAdvancedPreset(preset, id: entry.proposal.after.id),
                      let actualFP = try? CustomCurveFingerprint.of(base),
                      actualFP == expectedFP else {
                    return false
                }
            } else {
                guard let factory = await entry.resolveFactory(sourceId),
                      let base = try? CustomCurveDocument.fromFactory(factory, id: entry.proposal.after.id),
                      let actualFP = try? CustomCurveFingerprint.of(base),
                      actualFP == expectedFP else {
                    return false
                }
            }
        }
        return true
    }

    // MARK: - 2. Bean Draft Tokens

    public func putBean(
        proposal: DomainBeanProposal,
        beanExists: @escaping @Sendable (String) async -> Bool,
        originCurrent: @escaping @Sendable () async -> Bool = { true },
        currentFlavor: @escaping @Sendable (String) async -> String? = { _ in nil },
        currentEditSnapshot: (@Sendable (String) async -> DomainBeanEditSnapshot?)? = nil,
        onCommitted: @escaping @Sendable () async -> Void = {}
    ) async throws -> String {
        let entry = BeanEntry(
            proposal: proposal,
            beanExists: beanExists,
            originCurrent: originCurrent,
            currentFlavor: currentFlavor,
            currentEditSnapshot: currentEditSnapshot,
            onCommitted: onCommitted
        )
        guard await isBeanEntryAvailable(entry) else {
            throw DomainProposalValidationError.baselineMismatch("Bean draft baseline mismatch")
        }
        if beanOrder.count >= Self.maxDraftsPerDomain {
            let evicted = beanOrder.removeFirst()
            beanEntries.removeValue(forKey: evicted)
        }
        let token = UUID().uuidString.lowercased()
        beanOrder.append(token)
        beanEntries[token] = entry
        return token
    }

    public func beanProposal(for token: String) -> DomainBeanProposal? {
        guard let entry = beanEntries[token], !entry.closed else { return nil }
        return entry.proposal
    }

    public func isBeanAvailable(token: String) async -> Bool {
        guard let entry = beanEntries[token] else { return false }
        return await isBeanEntryAvailable(entry)
    }

    @discardableResult
    public func commitBean(
        token: String,
        write: @Sendable () async throws -> Void
    ) async throws -> Bool {
        guard let entry = beanEntries[token],
              !entry.closed,
              !entry.inFlight else {
            return false
        }
        beanEntries[token]?.inFlight = true
        let available = await isBeanEntryAvailable(entry)
        guard available, let current = beanEntries[token], !current.closed else {
            beanEntries[token]?.inFlight = false
            return false
        }
        beanEntries[token]?.closed = true
        beanEntries.removeValue(forKey: token)
        beanOrder.removeAll { $0 == token }
        try await write()
        await entry.onCommitted()
        return true
    }

    public func removeBean(token: String) {
        beanEntries[token]?.closed = true
        beanEntries.removeValue(forKey: token)
        beanOrder.removeAll { $0 == token }
    }

    private func isBeanEntryAvailable(_ entry: BeanEntry) async -> Bool {
        guard !entry.closed, await entry.originCurrent() else { return false }
        if entry.proposal.operation == "edit_bean_batch" {
            guard let batchId = entry.proposal.batchId,
                  let baseline = entry.proposal.editBaseline,
                  let live = await entry.currentEditSnapshot?(batchId) else {
                return false
            }
            return live == baseline
        }
        if let beanId = entry.proposal.beanId {
            guard await entry.beanExists(beanId) else { return false }
            if entry.proposal.flavorNotes != nil {
                let liveFlavor = await entry.currentFlavor(beanId) ?? ""
                guard liveFlavor == (entry.proposal.previousFlavor ?? "") else { return false }
            }
        }
        return true
    }

    // MARK: - 3. Curve Sequence Draft Tokens

    public func putSequence(
        proposal: DomainSequenceProposal,
        store: CurveSequenceStore,
        originCurrent: @escaping @Sendable () async -> Bool = { true },
        onCommitted: @escaping @Sendable () async -> Void = {}
    ) async throws -> String {
        let entry = SequenceEntry(
            proposal: proposal,
            store: store,
            originCurrent: originCurrent,
            onCommitted: onCommitted
        )
        guard await isSequenceEntryAvailable(entry) else {
            throw DomainProposalValidationError.staleRevision("Sequence draft is already stale")
        }
        if sequenceOrder.count >= Self.maxDraftsPerDomain {
            let evicted = sequenceOrder.removeFirst()
            sequenceEntries.removeValue(forKey: evicted)
        }
        let token = UUID().uuidString.lowercased()
        sequenceOrder.append(token)
        sequenceEntries[token] = entry
        return token
    }

    public func sequenceProposal(for token: String) -> DomainSequenceProposal? {
        guard let entry = sequenceEntries[token], !entry.closed else { return nil }
        return entry.proposal
    }

    public func isSequenceAvailable(token: String) async -> Bool {
        guard let entry = sequenceEntries[token] else { return false }
        return await isSequenceEntryAvailable(entry)
    }

    @discardableResult
    public func saveSequence(
        token: String,
        edited: CurveSequenceDocument,
        store: CurveSequenceStore,
        permitted: @Sendable (String) -> Bool = { _ in true }
    ) async throws -> CurveSequenceDocument {
        guard let entry = sequenceEntries[token],
              !entry.closed,
              !entry.inFlight,
              entry.store === store else {
            throw DomainProposalValidationError.draftExpired("Sequence editor draft expired")
        }
        guard edited.id == entry.proposal.after.id else {
            throw DomainProposalValidationError.invalidArguments("Sequence ID mismatch")
        }
        sequenceEntries[token]?.inFlight = true
        let available = await isSequenceEntryAvailable(entry)
        guard available, let current = sequenceEntries[token], !current.closed else {
            sequenceEntries[token]?.inFlight = false
            throw DomainProposalValidationError.draftExpired("Sequence editor draft expired")
        }
        if entry.proposal.operation == "replace" {
            guard permitted(edited.id) else {
                sequenceEntries[token]?.inFlight = false
                throw DomainProposalValidationError.targetInUse(edited.id)
            }
        }
        sequenceEntries[token]?.closed = true
        sequenceEntries.removeValue(forKey: token)
        sequenceOrder.removeAll { $0 == token }

        if entry.proposal.operation == "replace" {
            try await store.save(edited, expected: entry.proposal.before)
        } else {
            try await store.save(edited, expected: nil)
        }
        await entry.onCommitted()
        return edited
    }

    public func removeSequence(token: String) {
        sequenceEntries[token]?.closed = true
        sequenceEntries.removeValue(forKey: token)
        sequenceOrder.removeAll { $0 == token }
    }

    private func isSequenceEntryAvailable(_ entry: SequenceEntry) async -> Bool {
        guard !entry.closed, await entry.originCurrent() else { return false }
        guard await entry.store.revision == entry.proposal.expectedRevision else { return false }
        if entry.proposal.operation == "replace" {
            return await entry.store.find(id: entry.proposal.after.id) == entry.proposal.before
        }
        return await entry.store.find(id: entry.proposal.after.id) == nil
    }

    // MARK: - 4. Brew Review Draft Tokens

    public func putReview(
        proposal: DomainBrewReviewProposal,
        journal: BrewJournalStore,
        originCurrent: @escaping @Sendable () async -> Bool = { true },
        onCommitted: @escaping @Sendable () async -> Void = {}
    ) async throws -> String {
        let entry = ReviewEntry(
            proposal: proposal,
            journal: journal,
            originCurrent: originCurrent,
            onCommitted: onCommitted
        )
        guard await isReviewEntryAvailable(entry) else {
            throw DomainProposalValidationError.baselineMismatch("Review draft baseline mismatch")
        }
        if reviewOrder.count >= Self.maxDraftsPerDomain {
            let evicted = reviewOrder.removeFirst()
            reviewEntries.removeValue(forKey: evicted)
        }
        let token = UUID().uuidString.lowercased()
        reviewOrder.append(token)
        reviewEntries[token] = entry
        return token
    }

    public func reviewProposal(for token: String) -> DomainBrewReviewProposal? {
        guard let entry = reviewEntries[token], !entry.closed else { return nil }
        return entry.proposal
    }

    public func isReviewAvailable(token: String) async -> Bool {
        guard let entry = reviewEntries[token] else { return false }
        return await isReviewEntryAvailable(entry)
    }

    @discardableResult
    public func saveReview(
        token: String,
        edited: BrewJournalNotes,
        journal: BrewJournalStore
    ) async throws -> Bool {
        guard let entry = reviewEntries[token],
              !entry.closed,
              !entry.inFlight,
              entry.journal === journal else {
            return false
        }
        reviewEntries[token]?.inFlight = true
        let available = await isReviewEntryAvailable(entry)
        guard available, let current = reviewEntries[token], !current.closed else {
            reviewEntries[token]?.inFlight = false
            return false
        }
        reviewEntries[token]?.closed = true
        reviewEntries.removeValue(forKey: token)
        reviewOrder.removeAll { $0 == token }
        try await journal.editUserNotes(id: entry.proposal.shotId, notes: edited)
        await entry.onCommitted()
        return true
    }

    public func removeReview(token: String) {
        reviewEntries[token]?.closed = true
        reviewEntries.removeValue(forKey: token)
        reviewOrder.removeAll { $0 == token }
    }

    private func isReviewEntryAvailable(_ entry: ReviewEntry) async -> Bool {
        guard !entry.closed, await entry.originCurrent() else { return false }
        guard let current = await entry.journal.find(id: entry.proposal.shotId) else { return false }
        return current.notes == entry.proposal.before
    }
}
