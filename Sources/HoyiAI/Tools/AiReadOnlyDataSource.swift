import Foundation
import HoyiData
import HoyiProtocol

/// Read-only snapshot of bean inventory, v3/v4 specialty metadata, batch metadata,
/// default bean, inventory ledger events, and current preparation dose.
public struct AiBeansReadOnlySnapshot: Sendable {
    public let batches: [BatchBalance]
    public let beanMetadata: [String: BeanMetadata]
    public let batchMetadata: [String: BatchMetadata]
    public let preparation: BeanPreparationDose?
    public let todayEpochDay: Int64
    public let metadataAvailable: Bool
    public let preparationAvailable: Bool
    public let curveNames: [String: String]
    public let defaultBean: DefaultBeanConfig?
    public let events: [InventoryEvent]
    public let coffeeHubCache: CoffeeHubLabRoastCacheSnapshot?

    public init(
        batches: [BatchBalance] = [],
        beanMetadata: [String: BeanMetadata] = [:],
        batchMetadata: [String: BatchMetadata] = [:],
        preparation: BeanPreparationDose? = nil,
        todayEpochDay: Int64 = BeanCalendarDay.todayEpochDay(),
        metadataAvailable: Bool = true,
        preparationAvailable: Bool = true,
        curveNames: [String: String] = [:],
        defaultBean: DefaultBeanConfig? = nil,
        events: [InventoryEvent] = [],
        coffeeHubCache: CoffeeHubLabRoastCacheSnapshot? = nil
    ) {
        self.batches = batches
        self.beanMetadata = beanMetadata
        self.batchMetadata = batchMetadata
        self.preparation = preparation
        self.todayEpochDay = todayEpochDay
        self.metadataAvailable = metadataAvailable
        self.preparationAvailable = preparationAvailable
        self.curveNames = curveNames
        self.defaultBean = defaultBean
        self.events = events
        self.coffeeHubCache = coffeeHubCache
    }
}

/// Read-only snapshot of preset and user curve sequences.
public struct AiCurveSequencesReadOnlySnapshot: Sendable {
    public let sequences: [CurveSequenceDocument]
    public let localSequencesAvailable: Bool

    public init(
        sequences: [CurveSequenceDocument] = [],
        localSequencesAvailable: Bool = true
    ) {
        self.sequences = sequences
        self.localSequencesAvailable = localSequencesAvailable
    }
}

/// Read-only bottomless video alignment & keyframe metadata exposed to `shot_review_dossier`.
public struct AiShotVideoReviewMetadata: Codable, Equatable, Sendable {
    public let hasVideo: Bool
    public let timelineCalibrated: Bool
    public let clipDurationSeconds: Double?
    public let effectiveOffsetSeconds: Double?
    /// Sorted calibrated shot-elapsed seconds for `#1..#9` keyframes when calibrated; empty otherwise.
    public let keyframeTimestampsSeconds: [Double]

    public init(
        hasVideo: Bool,
        timelineCalibrated: Bool,
        clipDurationSeconds: Double? = nil,
        effectiveOffsetSeconds: Double? = nil,
        keyframeTimestampsSeconds: [Double] = []
    ) {
        self.hasVideo = hasVideo
        let calibrated = hasVideo && timelineCalibrated
        self.timelineCalibrated = calibrated
        self.clipDurationSeconds = clipDurationSeconds.flatMap { $0.isFinite ? $0 : nil }
        self.effectiveOffsetSeconds = effectiveOffsetSeconds.flatMap { $0.isFinite ? $0 : nil }
        self.keyframeTimestampsSeconds = calibrated
            ? keyframeTimestampsSeconds.filter { $0.isFinite && $0 >= 0 }.sorted()
            : []
    }
}

/// Per-turn scope restricting shot inspection and trusted screenshot attachment IDs.
public struct AiReadOnlyToolScope: Equatable, Sendable {
    public let selectedHistoryId: String?
    public let authorizedShotId: String?
    public let availableImageIds: Set<String>
    public let capturedAtEpochMs: Int64?

    public init(
        selectedHistoryId: String? = nil,
        authorizedShotId: String? = nil,
        availableImageIds: Set<String> = [],
        capturedAtEpochMs: Int64? = nil
    ) {
        self.selectedHistoryId = selectedHistoryId
        self.authorizedShotId = authorizedShotId
        self.availableImageIds = availableImageIds
        self.capturedAtEpochMs = capturedAtEpochMs
    }
}

/// Strictly read-only data source and draft-proposal validation facade consumed by `HoyiAI`.
///
/// Hard security boundary:
/// - Contains ZERO BLE / hardware control handles (`LiveRuntimeBridge`, `CentralManagerCoordinator`,
///   `GattQueue`, `ExtractionController`).
/// - Contains ZERO writable Store handles (`CustomCurveStore`, `BeanInventoryStore`,
///   `CurveSequenceStore`, `BrewJournalStore`, `ShotHistoryStore`).
/// - Proposal hooks validate and optionally stage one-shot `DomainEditorDraftTokens` for a native
///   SwiftUI editor; they NEVER mutate persistent domain stores directly.
public protocol AiReadOnlyDataSource: Sendable {
    func currentStatusSnapshot() async -> (
        machine: DomainReadOnlyQuery.MachineStatusSnapshot,
        scale: DomainReadOnlyQuery.ScaleStatusSnapshot
    )
    func machineContextSnapshot() async -> DomainReadOnlyQuery.MachineContextSnapshot
    func curveSummaries() async -> [DomainReadOnlyQuery.CurveSummary]
    func customCurveDocument(id: String) async -> CustomCurveDocument?
    func factoryCurve(id: String) async -> FactoryCurve?
    func advancedPresetCurves() async -> [CustomCurveDocument]
    func advancedPresetCurve(id: String) async -> CustomCurveDocument?
    func beansSnapshot() async -> AiBeansReadOnlySnapshot
    func curveSequencesSnapshot() async -> AiCurveSequencesReadOnlySnapshot
    func curveSequenceDocument(id: String) async -> CurveSequenceDocument?
    func extractionHistoryEntries() async -> [BrewJournalEntry]
    func beanDisplayNames() async -> [String: String]
    func curveDisplayNames() async -> [String: String]
    func loadExtractionSamples(shotId: String) async throws -> [ShotPoint]

    // Read-only proposal validation & optional one-shot draft token staging (zero direct writes).
    func validateCurveProposal(
        argumentsJSON: String,
        availableImageIds: Set<String>
    ) async throws -> DomainCustomCurveProposal
    func stageCurveDraftToken(
        proposal: DomainCustomCurveProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String?

    func validateBeanProposal(argumentsJSON: String) async throws -> DomainBeanProposal
    func stageBeanDraftToken(
        proposal: DomainBeanProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String?

    func validateSequenceProposal(argumentsJSON: String) async throws -> DomainSequenceProposal
    func stageSequenceDraftToken(
        proposal: DomainSequenceProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String?

    func validateBrewReviewProposal(
        argumentsJSON: String,
        selectedHistoryId: String?
    ) async throws -> DomainBrewReviewProposal
    func stageBrewReviewDraftToken(
        proposal: DomainBrewReviewProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String?

    // Optional live-extraction, Ghost reference, stage markers & video review read hooks (defaulted in extension).
    func isBatchInActiveExtraction(batchId: String) async -> Bool
    func isShotActive(shotId: String) async -> Bool
    func isCurveInUse(id: String) async -> Bool
    func pinnedGhostShotId() async -> String?
    func loadStageMarkers(shotId: String) async -> [ShotStageMarker]
    func shotVideoReviewMetadata(shotId: String) async -> AiShotVideoReviewMetadata?
}

public extension AiReadOnlyDataSource {
    func advancedPresetCurves() async -> [CustomCurveDocument] {
        AdvancedCurveCatalog.builtInDocuments()
    }

    func advancedPresetCurve(id: String) async -> CustomCurveDocument? {
        guard DomainProposalTextPolicy.isValidAdvancedPresetCurveId(id),
              let spec = AdvancedCurveCatalog.template(for: id) else {
            return nil
        }
        return try? AdvancedCurveCatalog.toDocument(spec)
    }

    /// Returns curve summaries in canonical `custom + advancedPresets + factory` order,
    /// automatically merging built-in `advancedPresetCurves()` if the conformer omitted them.
    func resolvedCurveSummaries() async -> [DomainReadOnlyQuery.CurveSummary] {
        let base = await curveSummaries()
        var customRows: [DomainReadOnlyQuery.CurveSummary] = []
        var presetRows: [DomainReadOnlyQuery.CurveSummary] = []
        var factoryRows: [DomainReadOnlyQuery.CurveSummary] = []
        var seenIds = Set<String>()

        for row in base where seenIds.insert(row.id).inserted {
            if row.origin == "advanced_preset" || DomainProposalTextPolicy.isValidAdvancedPresetCurveId(row.id) {
                presetRows.append(row)
            } else if row.origin == "factory" || DomainProposalTextPolicy.isValidFactoryCurveId(row.id) {
                factoryRows.append(row)
            } else {
                customRows.append(row)
            }
        }

        if presetRows.isEmpty {
            let builtIn = await advancedPresetCurves()
            for doc in builtIn where doc.isBuiltInPreset && doc.isAdvancedMode && seenIds.insert(doc.id).inserted {
                presetRows.append(DomainReadOnlyQuery.fromDocument(doc))
            }
        }

        return customRows + presetRows + factoryRows
    }

    func isBatchInActiveExtraction(batchId _: String) async -> Bool { false }
    func isShotActive(shotId _: String) async -> Bool { false }
    func isCurveInUse(id _: String) async -> Bool { false }
    func pinnedGhostShotId() async -> String? { nil }
    func loadStageMarkers(shotId _: String) async -> [ShotStageMarker] { [] }
    func shotVideoReviewMetadata(shotId _: String) async -> AiShotVideoReviewMetadata? { nil }

    func affectedPresetSlots(forCurveId id: String) async -> [Int] {
        let context = await machineContextSnapshot()
        return context.presetSlots
            .filter { PresetSlots.userFacingSlots.contains($0.slot) && $0.curveId == id }
            .map(\.slot)
            .sorted()
    }

    func currentPresetSlotCurveId(slot: Int) async -> String? {
        let context = await machineContextSnapshot()
        return context.presetSlots.first(where: { $0.slot == slot })?.curveId
    }

    func refundableMgForShot(shotId: String) async -> Int64 {
        let events = await beansSnapshot().events
        let consumeId = BeanPreparationStore.consumeEventId(shotId: shotId)
        let revertId = BeanPreparationStore.revertEventId(shotId: shotId)
        guard !events.contains(where: { $0.eventId == revertId }),
              let consumeEvent = events.first(where: { $0.eventId == consumeId && $0.kind == .consume && $0.deltaMg < 0 }) else {
            return 0
        }
        return -consumeEvent.deltaMg
    }

    func shotCountForBean(beanId: String) async -> Int {
        let entries = await extractionHistoryEntries()
        return entries.reduce(into: 0) { count, entry in
            if entry.notes.beanId == beanId { count += 1 }
        }
    }

    func validateStockAdjustProposal(
        argumentsJSON: String,
        requireSeenBatch: (String) throws -> Void = { _ in }
    ) async throws -> DomainStockAdjustProposal {
        let snapshot = await beansSnapshot()
        var activeBatches = Set<String>()
        for bb in snapshot.batches {
            if await isBatchInActiveExtraction(batchId: bb.batch.id) {
                activeBatches.insert(bb.batch.id)
            }
        }
        return try DomainActionProposalValidator.validateStockAdjust(
            argumentsJSON: argumentsJSON,
            findBatchBalance: { batchId in snapshot.batches.first(where: { $0.batch.id == batchId }) },
            beanMetadata: { beanId in snapshot.beanMetadata[beanId] ?? BeanMetadata() },
            batchMetadata: { batchId in snapshot.batchMetadata[batchId] ?? BatchMetadata() },
            isBatchInActiveExtraction: { batchId in activeBatches.contains(batchId) },
            requireSeenBatch: requireSeenBatch
        )
    }

    func validateBeanLifecycleProposal(
        argumentsJSON: String,
        requireSeenBean: (String) throws -> Void = { _ in },
        requireSeenBatch: (String) throws -> Void = { _ in }
    ) async throws -> DomainActionProposalValidator.DomainBeanLifecycleValidationResult {
        let snapshot = await beansSnapshot()
        let entries = await extractionHistoryEntries()
        var shotCounts: [String: Int] = [:]
        for entry in entries {
            if let beanId = entry.notes.beanId {
                shotCounts[beanId, default: 0] += 1
            }
        }
        var activeBatches = Set<String>()
        for bb in snapshot.batches {
            if await isBatchInActiveExtraction(batchId: bb.batch.id) {
                activeBatches.insert(bb.batch.id)
            }
        }
        return try DomainActionProposalValidator.validateBeanLifecycle(
            argumentsJSON: argumentsJSON,
            findBean: { beanId in snapshot.batches.first(where: { $0.batch.bean.id == beanId })?.batch.bean },
            findBatch: { batchId in snapshot.batches.first(where: { $0.batch.id == batchId })?.batch },
            findBatchBalance: { batchId in snapshot.batches.first(where: { $0.batch.id == batchId }) },
            beanMetadata: { beanId in snapshot.beanMetadata[beanId] ?? BeanMetadata() },
            batchMetadata: { batchId in snapshot.batchMetadata[batchId] ?? BatchMetadata() },
            currentDefaultBean: { snapshot.defaultBean },
            shotCountForBean: { beanId in shotCounts[beanId] ?? 0 },
            isBatchInActiveExtraction: { batchId in activeBatches.contains(batchId) },
            requireSeenBean: requireSeenBean,
            requireSeenBatch: requireSeenBatch
        )
    }

    func validateBeanPreparationProposal(
        argumentsJSON: String,
        requireSeenBatch: (String) throws -> Void = { _ in }
    ) async throws -> DomainBeanPreparationProposal {
        let snapshot = await beansSnapshot()
        return try DomainActionProposalValidator.validateBeanPreparation(
            argumentsJSON: argumentsJSON,
            currentPreparation: { snapshot.preparation },
            findBatchBalance: { batchId in snapshot.batches.first(where: { $0.batch.id == batchId }) },
            beanMetadata: { beanId in snapshot.beanMetadata[beanId] ?? BeanMetadata() },
            batchMetadata: { batchId in snapshot.batchMetadata[batchId] ?? BatchMetadata() },
            requireSeenBatch: requireSeenBatch
        )
    }

    func validateShotCleanupProposal(
        argumentsJSON: String,
        selectedHistoryId: String?,
        requireSeenShot: (String) throws -> Void = { _ in }
    ) async throws -> DomainShotCleanupProposal {
        let entries = await extractionHistoryEntries()
        let snapshot = await beansSnapshot()
        let curveNames = await curveDisplayNames()
        var revertedShots = Set<String>()
        var consumedByShot: [String: Int64] = [:]
        for event in snapshot.events {
            if event.eventId.hasPrefix("shot-revert:") {
                revertedShots.insert(String(event.eventId.dropFirst("shot-revert:".count)))
            } else if event.eventId.hasPrefix("shot-dose:"), event.kind == .consume, event.deltaMg < 0 {
                let sId = String(event.eventId.dropFirst("shot-dose:".count))
                consumedByShot[sId] = -event.deltaMg
            }
        }
        var activeShots = Set<String>()
        for entry in entries {
            if await isShotActive(shotId: entry.observation.id) {
                activeShots.insert(entry.observation.id)
            }
        }
        return try DomainActionProposalValidator.validateShotCleanup(
            argumentsJSON: argumentsJSON,
            findShot: { shotId in entries.first(where: { $0.observation.id == shotId }) },
            resolveCurveName: { curveId in curveNames[curveId] },
            beanMetadata: { beanId in snapshot.beanMetadata[beanId] ?? BeanMetadata() },
            refundableMgForShot: { shotId in
                revertedShots.contains(shotId) ? 0 : (consumedByShot[shotId] ?? 0)
            },
            isShotActive: { shotId in activeShots.contains(shotId) },
            selectedHistoryId: selectedHistoryId,
            requireSeenShot: requireSeenShot
        )
    }

    func validateCurveMetaProposal(
        argumentsJSON: String,
        requireSeenCurve: (String) throws -> Void = { _ in }
    ) async throws -> DomainCurveMetaProposal {
        var preloadedDoc: CustomCurveDocument? = nil
        var inUse = false
        if let obj = AiWireJSON.parseJSONObjectString(argumentsJSON),
           let curveId = obj["curveId"] as? String {
            preloadedDoc = await customCurveDocument(id: curveId)
            inUse = await isCurveInUse(id: curveId)
        }
        return try DomainActionProposalValidator.validateCurveMeta(
            argumentsJSON: argumentsJSON,
            findCustomCurve: { id in preloadedDoc?.id == id ? preloadedDoc : nil },
            isCurveInUse: { _ in inUse },
            requireSeenCurve: requireSeenCurve
        )
    }

    func validateCurveDeleteProposal(
        argumentsJSON: String,
        requireSeenCurve: (String) throws -> Void = { _ in },
        requireSeenSequence: (String) throws -> Void = { _ in }
    ) async throws -> DomainCurveDeleteProposal {
        var preloadedCurve: CustomCurveDocument? = nil
        var preloadedSeq: CurveSequenceDocument? = nil
        var affectedSlots: [Int] = []
        var inUse = false
        if let obj = AiWireJSON.parseJSONObjectString(argumentsJSON),
           let targetId = obj["id"] as? String {
            if DomainProposalTextPolicy.isValidDraftCurveId(targetId) {
                preloadedCurve = await customCurveDocument(id: targetId)
            } else if CurveSequenceDocument.isUserId(targetId) {
                preloadedSeq = await curveSequenceDocument(id: targetId)
            }
            affectedSlots = await affectedPresetSlots(forCurveId: targetId)
            inUse = await isCurveInUse(id: targetId)
        }
        return try DomainActionProposalValidator.validateCurveDelete(
            argumentsJSON: argumentsJSON,
            findCustomCurve: { id in preloadedCurve?.id == id ? preloadedCurve : nil },
            findUserSequence: { id in preloadedSeq?.id == id ? preloadedSeq : nil },
            affectedPresetSlots: { _ in affectedSlots },
            isCurveInUse: { _ in inUse },
            requireSeenCurve: requireSeenCurve,
            requireSeenSequence: requireSeenSequence
        )
    }

    func validatePresetSlotProposal(
        argumentsJSON: String,
        requireSeenCurve: (String) throws -> Void = { _ in },
        requireSeenSequence: (String) throws -> Void = { _ in }
    ) async throws -> DomainPresetSlotProposal {
        let curveNames = await curveDisplayNames()
        let context = await machineContextSnapshot()
        let slotsByIndex = Dictionary(uniqueKeysWithValues: context.presetSlots.map { ($0.slot, $0.curveId) })
        return try DomainActionProposalValidator.validatePresetSlot(
            argumentsJSON: argumentsJSON,
            resolveBindableCurve: { id in curveNames[id] },
            currentPresetSlotCurveId: { slot in slotsByIndex[slot] ?? nil },
            requireSeenCurve: requireSeenCurve,
            requireSeenSequence: requireSeenSequence
        )
    }

    func beanDisplayNames() async -> [String: String] {
        let snapshot = await beansSnapshot()
        var names: [String: String] = [:]
        for item in snapshot.batches {
            let beanId = item.batch.bean.id
            let display = snapshot.beanMetadata[beanId]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            names[beanId] = (display?.isEmpty == false) ? display! : item.batch.bean.name
        }
        return names
    }

    func curveDisplayNames() async -> [String: String] {
        var names: [String: String] = [:]
        for row in await resolvedCurveSummaries() {
            names[row.id] = row.name
        }
        for preset in await advancedPresetCurves() where names[preset.id] == nil {
            names[preset.id] = preset.name
        }
        for seq in await curveSequencesSnapshot().sequences where names[seq.id] == nil {
            names[seq.id] = seq.name
        }
        return names
    }

    /// Pure read-only bean proposal validation using the snapshot overload of `DomainActionProposalValidator`.
    func validateBeanProposal(argumentsJSON: String) async throws -> DomainBeanProposal {
        let snapshot = await beansSnapshot()
        let curves = await resolvedCurveSummaries()
        let presets = await advancedPresetCurves()
        let sequences = await curveSequencesSnapshot().sequences

        var bindableCurves = snapshot.curveNames
        for curve in curves where !curve.name.isEmpty {
            bindableCurves[curve.id] = curve.name
        }
        for preset in presets where !preset.name.isEmpty && bindableCurves[preset.id] == nil {
            bindableCurves[preset.id] = preset.name
        }
        for seq in sequences where !seq.name.isEmpty {
            bindableCurves[seq.id] = seq.name
        }

        return try DomainActionProposalValidator.validateBean(
            argumentsJSON: argumentsJSON,
            findBean: { beanId in
                snapshot.batches.first(where: { $0.batch.bean.id == beanId })?.batch.bean
            },
            beanFlavor: { beanId in
                let raw = snapshot.beanMetadata[beanId]?.flavorNotes
                return (raw?.isEmpty == false) ? raw : nil
            },
            findBatch: { batchId in
                snapshot.batches.first(where: { $0.batch.id == batchId })?.batch
            },
            beanMetadata: { beanId in
                snapshot.beanMetadata[beanId] ?? BeanMetadata()
            },
            batchMetadata: { batchId in
                snapshot.batchMetadata[batchId] ?? BatchMetadata()
            },
            resolveBindableCurve: { curveId in
                bindableCurves[curveId]
            }
        )
    }

    func stageCurveDraftToken(
        proposal: DomainCustomCurveProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        nil
    }

    func stageBeanDraftToken(
        proposal: DomainBeanProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        nil
    }

    func stageSequenceDraftToken(
        proposal: DomainSequenceProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        nil
    }

    func stageBrewReviewDraftToken(
        proposal: DomainBrewReviewProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        nil
    }
}
