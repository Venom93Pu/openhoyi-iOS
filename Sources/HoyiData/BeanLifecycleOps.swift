import Foundation

public enum BeanLifecycleError: Error, Equatable, Sendable {
    case invalidArgument(String)
    case notFound(String)
    case alreadyDeleted(String)
    case inActiveExtraction(String)
    case balanceChangedConcurrently(String)
    case insufficientStock(String)
    case invalidState(String)
}

/// Shared pure-Swift transactional operations and lossless undo tokens for bean stock calibration,
/// batch lifecycle (`mark_done` / `restore` / `delete`), default bean, prepared dose, and shot cleanup.
///
/// Guarantees:
/// - Never mutates or removes historical events in the immutable `BeanInventoryStore` ledger
///   (all stock calibrations, zeroings, refunds, and reversals append `ADJUST` events).
/// - Refuses destructive/zeroing changes on any batch or shot currently claimed by an active extraction.
/// - Keeps `DefaultBeanPreferenceStore` and deferred `BeanPreparationStore` consistent after
///   archive, delete, or zeroing mutations.
public enum BeanLifecycleOps {
    // MARK: - Specs & Lossless Undo Tokens

    public struct StockAdjustSpec: Equatable, Sendable {
        public let batchId: String
        public let targetMg: Int64
        public let reason: String
        public let markDone: Bool
        public let expectedBalanceMg: Int64?

        public init(
            batchId: String,
            targetMg: Int64,
            reason: String,
            markDone: Bool = false,
            expectedBalanceMg: Int64? = nil
        ) {
            self.batchId = batchId
            self.targetMg = targetMg
            self.reason = reason
            self.markDone = markDone
            self.expectedBalanceMg = expectedBalanceMg
        }
    }

    public struct StockAdjustAppliedItem: Equatable, Sendable {
        public let batchId: String
        public let deltaMg: Int64
        public let previousBatchMeta: BatchMetadata
        public let metaChanged: Bool

        public init(
            batchId: String,
            deltaMg: Int64,
            previousBatchMeta: BatchMetadata,
            metaChanged: Bool
        ) {
            self.batchId = batchId
            self.deltaMg = deltaMg
            self.previousBatchMeta = previousBatchMeta
            self.metaChanged = metaChanged
        }
    }

    public struct StockAdjustUndo: Equatable, Sendable {
        public let items: [StockAdjustAppliedItem]
        public let previousDefaultBean: DefaultBeanConfig?
        public let defaultBeanChanged: Bool
        public let cancelledPreparation: BeanPreparationDose?

        public init(
            items: [StockAdjustAppliedItem],
            previousDefaultBean: DefaultBeanConfig?,
            defaultBeanChanged: Bool,
            cancelledPreparation: BeanPreparationDose?
        ) {
            self.items = items
            self.previousDefaultBean = previousDefaultBean
            self.defaultBeanChanged = defaultBeanChanged
            self.cancelledPreparation = cancelledPreparation
        }
    }

    public struct LifecycleAppliedItem: Equatable, Sendable {
        public let batchId: String
        public let zeroedDeltaMg: Int64
        public let previousBatchMeta: BatchMetadata

        public init(batchId: String, zeroedDeltaMg: Int64, previousBatchMeta: BatchMetadata) {
            self.batchId = batchId
            self.zeroedDeltaMg = zeroedDeltaMg
            self.previousBatchMeta = previousBatchMeta
        }
    }

    public struct LifecycleUndo: Equatable, Sendable {
        public let action: String
        public let items: [LifecycleAppliedItem]
        public let previousDefaultBean: DefaultBeanConfig?
        public let defaultBeanChanged: Bool
        public let cancelledPreparation: BeanPreparationDose?

        public init(
            action: String,
            items: [LifecycleAppliedItem],
            previousDefaultBean: DefaultBeanConfig?,
            defaultBeanChanged: Bool,
            cancelledPreparation: BeanPreparationDose?
        ) {
            self.action = action
            self.items = items
            self.previousDefaultBean = previousDefaultBean
            self.defaultBeanChanged = defaultBeanChanged
            self.cancelledPreparation = cancelledPreparation
        }
    }

    public struct DefaultBeanUndo: Equatable, Sendable {
        public let previousConfig: DefaultBeanConfig?
        public let targetBeanId: String?
        public let previousDefaultDoseMg: Int64?
        public let doseUpdated: Bool

        public init(
            previousConfig: DefaultBeanConfig?,
            targetBeanId: String?,
            previousDefaultDoseMg: Int64?,
            doseUpdated: Bool
        ) {
            self.previousConfig = previousConfig
            self.targetBeanId = targetBeanId
            self.previousDefaultDoseMg = previousDefaultDoseMg
            self.doseUpdated = doseUpdated
        }
    }

    public struct PreparationUndo: Equatable, Sendable {
        public let previousDose: BeanPreparationDose?

        public init(previousDose: BeanPreparationDose?) {
            self.previousDose = previousDose
        }
    }

    public struct ShotCleanupSpec: Equatable, Sendable {
        public let shotId: String
        public let revertBeans: Bool

        public init(shotId: String, revertBeans: Bool = true) {
            self.shotId = shotId
            self.revertBeans = revertBeans
        }
    }

    public struct ShotCleanupAppliedItem: Equatable, Sendable {
        public let shotId: String
        public let journalEntry: BrewJournalEntry?
        public let historyEntry: ShotHistoryEntry?
        public let samplePoints: [ShotPoint]
        public let refundedBatchId: String?
        public let refundedMg: Int64

        public init(
            shotId: String,
            journalEntry: BrewJournalEntry?,
            historyEntry: ShotHistoryEntry?,
            samplePoints: [ShotPoint],
            refundedBatchId: String?,
            refundedMg: Int64
        ) {
            self.shotId = shotId
            self.journalEntry = journalEntry
            self.historyEntry = historyEntry
            self.samplePoints = samplePoints
            self.refundedBatchId = refundedBatchId
            self.refundedMg = refundedMg
        }
    }

    public struct ShotCleanupUndo: Equatable, Sendable {
        public let items: [ShotCleanupAppliedItem]

        public init(items: [ShotCleanupAppliedItem]) {
            self.items = items
        }
    }

    // MARK: - Active Extraction Guard

    public static func isBatchInActiveExtraction(
        batchId: String,
        preparation: BeanPreparationStore?
    ) async -> Bool {
        guard let preparation, let cur = await preparation.current() else { return false }
        return cur.batchId == batchId && cur.shotId != nil && !cur.associated
    }

    // MARK: - 1. Stock Calibration (Append-Only ADJUST + Optional Mark Done)

    public static func adjustStock(
        specs: [StockAdjustSpec],
        inventory: BeanInventoryStore,
        metadata: BeanMetadataStore,
        preparation: BeanPreparationStore? = nil,
        defaultBean: DefaultBeanPreferenceStore? = nil,
        clock: @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) async throws -> StockAdjustUndo {
        guard !specs.isEmpty else {
            throw BeanLifecycleError.invalidArgument("At least one stock adjustment is required")
        }
        guard Set(specs.map(\.batchId)).count == specs.count else {
            throw BeanLifecycleError.invalidArgument("Duplicate batchId in stock adjustment")
        }
        let now = clock()
        let currentById = Dictionary(uniqueKeysWithValues: (await inventory.batches()).map { ($0.batch.id, $0) })

        var validated: [(spec: StockAdjustSpec, deltaMg: Int64, prevMeta: BatchMetadata)] = []
        validated.reserveCapacity(specs.count)

        for spec in specs {
            guard let batchBalance = currentById[spec.batchId] else {
                throw BeanLifecycleError.notFound("Batch not found: \(spec.batchId)")
            }
            guard !(await metadata.isDeleted(spec.batchId)) else {
                throw BeanLifecycleError.alreadyDeleted("Batch is deleted: \(spec.batchId)")
            }
            guard spec.targetMg >= 0 else {
                throw BeanLifecycleError.invalidArgument("Target stock must be non-negative")
            }
            let trimmedReason = spec.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedReason.isEmpty, trimmedReason.utf16.count <= BeanInventoryStore.maxTextLengthUTF16 else {
                throw BeanLifecycleError.invalidArgument("Adjustment reason required")
            }
            if let expected = spec.expectedBalanceMg, batchBalance.balanceMg != expected {
                throw BeanLifecycleError.balanceChangedConcurrently("Batch balance changed concurrently: \(spec.batchId)")
            }
            if spec.markDone || spec.targetMg == 0 {
                if await isBatchInActiveExtraction(batchId: spec.batchId, preparation: preparation) {
                    throw BeanLifecycleError.inActiveExtraction("Batch is in active extraction: \(spec.batchId)")
                }
            }
            let deltaMg = spec.targetMg - batchBalance.balanceMg
            let prevMeta = await metadata.batchMetadataOf(spec.batchId)
            let statusChanges = spec.markDone && (
                !prevMeta.archived
                    || BeanMetadataStore.effectiveStorageStatus(prevMeta) != BeanMetadataStore.statusDone
            )
            guard deltaMg != 0 || statusChanges else {
                throw BeanLifecycleError.invalidArgument("No stock or status change for \(spec.batchId)")
            }
            validated.append((spec, deltaMg, prevMeta))
        }

        let previousDefault = try? await defaultBean?.current()
        var cancelledPrep: BeanPreparationDose?
        var applied: [StockAdjustAppliedItem] = []
        applied.reserveCapacity(validated.count)

        for entry in validated {
            let spec = entry.spec
            if entry.deltaMg != 0 {
                _ = try await inventory.adjust(
                    eventId: "ai-adj:\(UUID().uuidString.lowercased())",
                    batchId: spec.batchId,
                    deltaMg: entry.deltaMg,
                    reason: spec.reason.trimmingCharacters(in: .whitespacesAndNewlines),
                    occurredAtEpochMs: now
                )
            }
            let metaChanged = spec.markDone && (
                !entry.prevMeta.archived
                    || BeanMetadataStore.effectiveStorageStatus(entry.prevMeta) != BeanMetadataStore.statusDone
            )
            if spec.markDone {
                try await metadata.markDoneAndArchive(batchId: spec.batchId, updatedAtMs: now)
            }
            if let preparation, let prep = await preparation.current(),
               prep.batchId == spec.batchId,
               prep.shotId == nil,
               prep.deductOnBrew,
               (spec.markDone || spec.targetMg == 0 || prep.amountMg > spec.targetMg) {
                if (try? await preparation.cancel()) != nil {
                    cancelledPrep = prep
                }
            }
            applied.append(StockAdjustAppliedItem(
                batchId: spec.batchId,
                deltaMg: entry.deltaMg,
                previousBatchMeta: entry.prevMeta,
                metaChanged: metaChanged
            ))
        }

        let defaultChanged = await reconcileDefaultBeanAfterMutation(
            inventory: inventory,
            metadata: metadata,
            defaultBean: defaultBean,
            preparation: preparation
        )
        return StockAdjustUndo(
            items: applied,
            previousDefaultBean: previousDefault,
            defaultBeanChanged: defaultChanged,
            cancelledPreparation: cancelledPrep
        )
    }

    @discardableResult
    public static func undoStockAdjust(
        _ undo: StockAdjustUndo,
        undoReason: String,
        inventory: BeanInventoryStore,
        metadata: BeanMetadataStore,
        preparation: BeanPreparationStore? = nil,
        defaultBean: DefaultBeanPreferenceStore? = nil,
        clock: @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) async -> Bool {
        let now = clock()
        let currentById = Dictionary(uniqueKeysWithValues: (await inventory.batches()).map { ($0.batch.id, $0) })
        for item in undo.items {
            guard let cur = currentById[item.batchId] else { return false }
            if item.deltaMg != 0 && cur.balanceMg - item.deltaMg < 0 {
                return false
            }
        }
        let cleanReason = undoReason.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveReason = cleanReason.isEmpty ? "Undo stock adjustment" : cleanReason
        do {
            for item in undo.items {
                if item.deltaMg != 0 {
                    _ = try await inventory.adjust(
                        eventId: "ai-adj-undo:\(UUID().uuidString.lowercased())",
                        batchId: item.batchId,
                        deltaMg: -item.deltaMg,
                        reason: effectiveReason,
                        occurredAtEpochMs: now
                    )
                }
                if item.metaChanged {
                    try await metadata.putBatchMetadata(batchId: item.batchId, metadata: item.previousBatchMeta)
                }
            }
            if undo.defaultBeanChanged {
                await restoreDefaultBean(defaultBean: defaultBean, previous: undo.previousDefaultBean)
            }
            await restorePreparationIfVacant(
                preparation: preparation,
                previous: undo.cancelledPreparation,
                inventory: inventory
            )
            return true
        } catch {
            return false
        }
    }

    // MARK: - 2. Batch Lifecycle (Mark Done / Restore / Soft Delete)

    public static func markDoneBatches(
        batchIds: [String],
        zeroRemaining: Bool,
        zeroReason: String,
        inventory: BeanInventoryStore,
        metadata: BeanMetadataStore,
        preparation: BeanPreparationStore? = nil,
        defaultBean: DefaultBeanPreferenceStore? = nil,
        expectedBalances: [String: Int64]? = nil,
        clock: @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) async throws -> LifecycleUndo {
        guard !batchIds.isEmpty else {
            throw BeanLifecycleError.invalidArgument("At least one batchId is required")
        }
        let distinctIds = deduplicatedOrder(batchIds)
        let now = clock()
        let currentById = Dictionary(uniqueKeysWithValues: (await inventory.batches()).map { ($0.batch.id, $0) })

        for id in distinctIds {
            guard let bb = currentById[id] else {
                throw BeanLifecycleError.notFound("Batch not found: \(id)")
            }
            guard !(await metadata.isDeleted(id)) else {
                throw BeanLifecycleError.alreadyDeleted("Batch is deleted: \(id)")
            }
            if await isBatchInActiveExtraction(batchId: id, preparation: preparation) {
                throw BeanLifecycleError.inActiveExtraction("Batch is in active extraction: \(id)")
            }
            if let expected = expectedBalances?[id], bb.balanceMg != expected {
                throw BeanLifecycleError.balanceChangedConcurrently("Batch balance changed concurrently: \(id)")
            }
        }

        let previousDefault = try? await defaultBean?.current()
        var cancelledPrep: BeanPreparationDose?
        var applied: [LifecycleAppliedItem] = []
        applied.reserveCapacity(distinctIds.count)

        let trimmedReason = zeroReason.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveReason = trimmedReason.isEmpty ? "Marked finished" : trimmedReason

        for id in distinctIds {
            guard let bb = currentById[id] else { continue }
            let prevMeta = await metadata.batchMetadataOf(id)
            var zeroedDelta: Int64 = 0
            if zeroRemaining && bb.balanceMg > 0 {
                zeroedDelta = -bb.balanceMg
                _ = try await inventory.adjust(
                    eventId: "ai-done:\(UUID().uuidString.lowercased())",
                    batchId: id,
                    deltaMg: zeroedDelta,
                    reason: effectiveReason,
                    occurredAtEpochMs: now
                )
            }
            try await metadata.markDoneAndArchive(batchId: id, updatedAtMs: now)
            if let preparation, let prep = await preparation.current(),
               prep.batchId == id, prep.shotId == nil, prep.deductOnBrew {
                if (try? await preparation.cancel()) != nil {
                    cancelledPrep = prep
                }
            }
            applied.append(LifecycleAppliedItem(
                batchId: id,
                zeroedDeltaMg: zeroedDelta,
                previousBatchMeta: prevMeta
            ))
        }

        let defaultChanged = await reconcileDefaultBeanAfterMutation(
            inventory: inventory,
            metadata: metadata,
            defaultBean: defaultBean,
            preparation: preparation
        )
        return LifecycleUndo(
            action: "mark_done",
            items: applied,
            previousDefaultBean: previousDefault,
            defaultBeanChanged: defaultChanged,
            cancelledPreparation: cancelledPrep
        )
    }

    public static func restoreBatches(
        batchIds: [String],
        inventory: BeanInventoryStore,
        metadata: BeanMetadataStore,
        clock: @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) async throws -> LifecycleUndo {
        guard !batchIds.isEmpty else {
            throw BeanLifecycleError.invalidArgument("At least one batchId is required")
        }
        let distinctIds = deduplicatedOrder(batchIds)
        let now = clock()
        let currentById = Dictionary(uniqueKeysWithValues: (await inventory.batches()).map { ($0.batch.id, $0) })

        for id in distinctIds {
            guard currentById[id] != nil else {
                throw BeanLifecycleError.notFound("Batch not found: \(id)")
            }
        }

        var applied: [LifecycleAppliedItem] = []
        applied.reserveCapacity(distinctIds.count)
        for id in distinctIds {
            let prevMeta = await metadata.batchMetadataOf(id)
            try await metadata.restore(batchId: id, updatedAtMs: now)
            applied.append(LifecycleAppliedItem(
                batchId: id,
                zeroedDeltaMg: 0,
                previousBatchMeta: prevMeta
            ))
        }
        return LifecycleUndo(
            action: "restore",
            items: applied,
            previousDefaultBean: nil,
            defaultBeanChanged: false,
            cancelledPreparation: nil
        )
    }

    public static func softDeleteBatches(
        batchIds: [String],
        inventory: BeanInventoryStore,
        metadata: BeanMetadataStore,
        preparation: BeanPreparationStore? = nil,
        defaultBean: DefaultBeanPreferenceStore? = nil,
        clock: @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) async throws -> LifecycleUndo {
        guard !batchIds.isEmpty else {
            throw BeanLifecycleError.invalidArgument("At least one batchId is required")
        }
        let distinctIds = deduplicatedOrder(batchIds)
        let now = clock()
        let currentById = Dictionary(uniqueKeysWithValues: (await inventory.batches()).map { ($0.batch.id, $0) })

        for id in distinctIds {
            guard currentById[id] != nil else {
                throw BeanLifecycleError.notFound("Batch not found: \(id)")
            }
            guard !(await metadata.isDeleted(id)) else {
                throw BeanLifecycleError.alreadyDeleted("Batch already deleted: \(id)")
            }
            if await isBatchInActiveExtraction(batchId: id, preparation: preparation) {
                throw BeanLifecycleError.inActiveExtraction("Batch is in active extraction: \(id)")
            }
        }

        let previousDefault = try? await defaultBean?.current()
        var cancelledPrep: BeanPreparationDose?
        var applied: [LifecycleAppliedItem] = []
        applied.reserveCapacity(distinctIds.count)

        for id in distinctIds {
            let prevMeta = await metadata.batchMetadataOf(id)
            try await metadata.setDeleted(batchId: id, deleted: true, deletedAtMs: now, updatedAtMs: now)
            if let preparation, let prep = await preparation.current(),
               prep.batchId == id, prep.shotId == nil, prep.deductOnBrew {
                if (try? await preparation.cancel()) != nil {
                    cancelledPrep = prep
                }
            }
            applied.append(LifecycleAppliedItem(
                batchId: id,
                zeroedDeltaMg: 0,
                previousBatchMeta: prevMeta
            ))
        }

        let defaultChanged = await reconcileDefaultBeanAfterMutation(
            inventory: inventory,
            metadata: metadata,
            defaultBean: defaultBean,
            preparation: preparation
        )
        return LifecycleUndo(
            action: "delete",
            items: applied,
            previousDefaultBean: previousDefault,
            defaultBeanChanged: defaultChanged,
            cancelledPreparation: cancelledPrep
        )
    }

    @discardableResult
    public static func undoLifecycle(
        _ undo: LifecycleUndo,
        undoReason: String,
        inventory: BeanInventoryStore,
        metadata: BeanMetadataStore,
        preparation: BeanPreparationStore? = nil,
        defaultBean: DefaultBeanPreferenceStore? = nil,
        clock: @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) async -> Bool {
        let now = clock()
        let currentById = Dictionary(uniqueKeysWithValues: (await inventory.batches()).map { ($0.batch.id, $0) })
        for item in undo.items {
            guard let cur = currentById[item.batchId] else { return false }
            if item.zeroedDeltaMg != 0 && cur.balanceMg - item.zeroedDeltaMg < 0 {
                return false
            }
        }
        let cleanReason = undoReason.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveReason = cleanReason.isEmpty ? "Undo bean lifecycle action" : cleanReason
        do {
            for item in undo.items {
                if item.zeroedDeltaMg != 0 {
                    _ = try await inventory.adjust(
                        eventId: "ai-lc-undo:\(UUID().uuidString.lowercased())",
                        batchId: item.batchId,
                        deltaMg: -item.zeroedDeltaMg,
                        reason: effectiveReason,
                        occurredAtEpochMs: now
                    )
                }
                try await metadata.putBatchMetadata(batchId: item.batchId, metadata: item.previousBatchMeta)
            }
            if undo.defaultBeanChanged {
                await restoreDefaultBean(defaultBean: defaultBean, previous: undo.previousDefaultBean)
            }
            await restorePreparationIfVacant(
                preparation: preparation,
                previous: undo.cancelledPreparation,
                inventory: inventory
            )
            return true
        } catch {
            return false
        }
    }

    // MARK: - 3. Default Bean

    public static func setDefaultBean(
        beanId: String,
        preferredBatchId: String?,
        explicitDoseMg: Int64?,
        inventory: BeanInventoryStore,
        metadata: BeanMetadataStore,
        defaultBean: DefaultBeanPreferenceStore,
        preparation: BeanPreparationStore? = nil,
        lastDoseMgForBean: (@Sendable (String) async -> Int64?)? = nil,
        clock: @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) async throws -> DefaultBeanUndo {
        let allBatches = await inventory.batches()
        var activeBatches: [BatchBalance] = []
        for bb in allBatches where bb.batch.bean.id == beanId {
            if !(await metadata.isDeleted(bb.batch.id)) {
                activeBatches.append(bb)
            }
        }
        guard !activeBatches.isEmpty else {
            throw BeanLifecycleError.notFound("Bean not found or deleted: \(beanId)")
        }
        var resolvedBatchId: String?
        if let preferredBatchId, activeBatches.contains(where: { $0.batch.id == preferredBatchId }) {
            resolvedBatchId = preferredBatchId
        } else {
            for candidate in activeBatches where candidate.balanceMg > 0 {
                if !(await metadata.isArchived(candidate.batch.id)) {
                    resolvedBatchId = candidate.batch.id
                    break
                }
            }
            resolvedBatchId = resolvedBatchId ?? activeBatches[0].batch.id
        }

        let prevConfig = try? await defaultBean.current()
        let prevDose = await metadata.defaultDoseMgOf(beanId)
        let fallbackLastDose: Int64?
        if let lastDoseMgForBean {
            fallbackLastDose = await lastDoseMgForBean(beanId)
        } else {
            fallbackLastDose = prevDose
        }
        let doseMg = DefaultBeanResolver.resolveDoseMg(
            configuredDoseMg: explicitDoseMg,
            lastDoseMg: fallbackLastDose
        )
        try await defaultBean.set(
            beanId: beanId,
            preferredBatchId: resolvedBatchId,
            doseMg: doseMg
        )
        var doseUpdated = false
        if let explicitDoseMg, explicitDoseMg != prevDose {
            try await metadata.setDefaultDoseMg(beanId: beanId, doseMg: doseMg, updatedAtMs: clock())
            doseUpdated = true
        }
        if let preparation, let cur = await preparation.current(),
           cur.shotId == nil, cur.deductOnBrew,
           (cur.beanId == beanId || DefaultBeanResolver.isAutoDefaultEventId(cur.eventId)) {
            _ = try? await preparation.cancel()
        }
        return DefaultBeanUndo(
            previousConfig: prevConfig,
            targetBeanId: beanId,
            previousDefaultDoseMg: prevDose,
            doseUpdated: doseUpdated
        )
    }

    public static func clearDefaultBean(
        defaultBean: DefaultBeanPreferenceStore,
        preparation: BeanPreparationStore? = nil
    ) async throws -> DefaultBeanUndo {
        let prevConfig = try? await defaultBean.current()
        try await defaultBean.clear()
        if let preparation {
            _ = await DefaultBeanShotBinder.cleanupReleasedDefaultDose(preparation: preparation)
        }
        return DefaultBeanUndo(
            previousConfig: prevConfig,
            targetBeanId: nil,
            previousDefaultDoseMg: nil,
            doseUpdated: false
        )
    }

    @discardableResult
    public static func undoDefaultBean(
        _ undo: DefaultBeanUndo,
        metadata: BeanMetadataStore,
        defaultBean: DefaultBeanPreferenceStore,
        clock: @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) async -> Bool {
        await restoreDefaultBean(defaultBean: defaultBean, previous: undo.previousConfig)
        if undo.doseUpdated, let targetBeanId = undo.targetBeanId {
            _ = try? await metadata.setDefaultDoseMg(
                beanId: targetBeanId,
                doseMg: undo.previousDefaultDoseMg,
                updatedAtMs: clock()
            )
        }
        return true
    }

    // MARK: - 4. Bean Preparation

    public static func prepareDose(
        batchId: String,
        doseMg: Int64,
        inventory: BeanInventoryStore,
        metadata: BeanMetadataStore,
        preparation: BeanPreparationStore
    ) async throws -> PreparationUndo {
        let cur = await preparation.current()
        if let cur, cur.shotId != nil && !cur.associated {
            throw BeanLifecycleError.inActiveExtraction("Active extraction association pending")
        }
        guard let batchBalance = await inventory.batch(id: batchId) else {
            throw BeanLifecycleError.notFound("Batch not found: \(batchId)")
        }
        guard !(await metadata.isDeleted(batchId)) else {
            throw BeanLifecycleError.alreadyDeleted("Batch is deleted: \(batchId)")
        }
        guard doseMg >= 1 && doseMg <= batchBalance.balanceMg else {
            throw BeanLifecycleError.insufficientStock("Insufficient stock for dose")
        }
        let previous = cur.flatMap { ($0.shotId == nil && $0.deductOnBrew) ? $0 : nil }
        let bean = batchBalance.batch.bean
        let displayName = await metadata.displayNameOf(bean.id) ?? bean.name
        _ = try await preparation.prepare(
            eventId: "ai-prep-\(UUID().uuidString.lowercased())",
            batchId: batchId,
            beanId: bean.id,
            beanName: displayName,
            amountMg: doseMg,
            inventory: inventory
        )
        return PreparationUndo(previousDose: previous)
    }

    public static func clearPreparation(
        preparation: BeanPreparationStore
    ) async throws -> PreparationUndo {
        let cur = await preparation.current()
        if let cur, cur.shotId != nil && !cur.associated {
            throw BeanLifecycleError.inActiveExtraction("Active extraction association pending")
        }
        let previous = cur.flatMap { ($0.shotId == nil && $0.deductOnBrew) ? $0 : nil }
        try await preparation.cancel()
        return PreparationUndo(previousDose: previous)
    }

    @discardableResult
    public static func undoPreparation(
        _ undo: PreparationUndo,
        inventory: BeanInventoryStore,
        preparation: BeanPreparationStore
    ) async -> Bool {
        if let cur = await preparation.current(), cur.shotId != nil && !cur.associated {
            return false
        }
        do {
            if let prev = undo.previousDose {
                _ = try await preparation.prepare(
                    eventId: "ai-prep-undo-\(UUID().uuidString.lowercased())",
                    batchId: prev.batchId,
                    beanId: prev.beanId,
                    beanName: prev.beanName,
                    amountMg: prev.amountMg,
                    inventory: inventory
                )
            } else {
                try await preparation.cancel()
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: - 5. Shot Cleanup (Delete + Optional Bean Refund + Lossless Undo)

    public static func cleanupShots(
        specs: [ShotCleanupSpec],
        journal: BrewJournalStore,
        history: ShotHistoryStore?,
        inventory: BeanInventoryStore?,
        preparation: BeanPreparationStore?,
        defaultBean: DefaultBeanPreferenceStore?,
        revertReason: String,
        onShotRemoved: (@Sendable (String) async -> Void)? = nil
    ) async throws -> ShotCleanupUndo {
        guard !specs.isEmpty else {
            throw BeanLifecycleError.invalidArgument("At least one shotId is required")
        }
        var seen = Set<String>()
        var distinctSpecs: [ShotCleanupSpec] = []
        for spec in specs where seen.insert(spec.shotId).inserted {
            distinctSpecs.append(spec)
        }

        let pendingDose = await preparation?.current()
        for spec in distinctSpecs {
            if let history, await history.isActive(id: spec.shotId) {
                throw BeanLifecycleError.inActiveExtraction("Shot is currently active: \(spec.shotId)")
            }
            if let pendingDose, pendingDose.shotId == spec.shotId && !pendingDose.associated {
                throw BeanLifecycleError.inActiveExtraction("Shot has unsettled bean association: \(spec.shotId)")
            }
            let inJournal = await journal.find(id: spec.shotId) != nil
            let inHistory: Bool
            if let history {
                inHistory = await history.contains(id: spec.shotId)
            } else {
                inHistory = false
            }
            guard inJournal || inHistory else {
                throw BeanLifecycleError.notFound("Shot not found: \(spec.shotId)")
            }
        }

        var applied: [ShotCleanupAppliedItem] = []
        applied.reserveCapacity(distinctSpecs.count)

        for spec in distinctSpecs {
            let journalEntry = await journal.find(id: spec.shotId)
            let historyEntry = await history?.find(id: spec.shotId)
            let samplePoints: [ShotPoint]
            if let history {
                samplePoints = (try? await history.loadSamples(id: spec.shotId)) ?? []
            } else {
                samplePoints = []
            }
            var refundedBatchId: String?
            var refundedMg: Int64 = 0

            if spec.revertBeans,
               let preparation,
               let inventory,
               await preparation.canRevertShot(shotId: spec.shotId, inventory: inventory) {
                let consumeId = BeanPreparationStore.consumeEventId(shotId: spec.shotId)
                let consumeEvent = await inventory.events().first {
                    $0.eventId == consumeId && $0.kind == .consume && $0.deltaMg < 0
                }
                let outcome = try await DefaultBeanShotBinder.revertSettledShot(
                    shotId: spec.shotId,
                    preparation: preparation,
                    inventory: inventory,
                    journal: journal,
                    preference: defaultBean,
                    reason: revertReason
                )
                if outcome == .reverted, let consumeEvent {
                    refundedBatchId = consumeEvent.batchId
                    refundedMg = -consumeEvent.deltaMg
                }
            }

            if let history, await history.contains(id: spec.shotId) {
                _ = try await history.delete(id: spec.shotId)
            }
            if await journal.find(id: spec.shotId) != nil {
                _ = try await journal.delete(id: spec.shotId)
            }
            if let history {
                try? await history.deleteSamples(id: spec.shotId)
            }
            if let onShotRemoved {
                await onShotRemoved(spec.shotId)
            }

            applied.append(ShotCleanupAppliedItem(
                shotId: spec.shotId,
                journalEntry: journalEntry,
                historyEntry: historyEntry,
                samplePoints: samplePoints,
                refundedBatchId: refundedBatchId,
                refundedMg: refundedMg
            ))
        }

        return ShotCleanupUndo(items: applied)
    }

    @discardableResult
    public static func undoShotCleanup(
        _ undo: ShotCleanupUndo,
        undoReason: String,
        journal: BrewJournalStore,
        history: ShotHistoryStore?,
        inventory: BeanInventoryStore?,
        clock: @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) async -> Bool {
        let now = clock()
        if let inventory {
            let byId = Dictionary(uniqueKeysWithValues: (await inventory.batches()).map { ($0.batch.id, $0) })
            for item in undo.items {
                if let batchId = item.refundedBatchId, item.refundedMg > 0 {
                    guard let cur = byId[batchId], cur.balanceMg >= item.refundedMg else {
                        return false
                    }
                }
            }
        }
        let cleanReason = undoReason.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveReason = cleanReason.isEmpty ? "Undo shot cleanup" : cleanReason
        do {
            for item in undo.items {
                if let journalEntry = item.journalEntry {
                    _ = try await journal.restore(journalEntry)
                }
                if let historyEntry = item.historyEntry, let history {
                    _ = try await history.restore(historyEntry)
                }
                if !item.samplePoints.isEmpty, let history {
                    try? await history.saveSamples(id: item.shotId, points: item.samplePoints)
                }
                if let batchId = item.refundedBatchId, item.refundedMg > 0, let inventory {
                    _ = try await inventory.adjust(
                        eventId: "shot-cleanup-undo:\(item.shotId):\(UUID().uuidString.lowercased())",
                        batchId: batchId,
                        deltaMg: -item.refundedMg,
                        reason: effectiveReason,
                        occurredAtEpochMs: now
                    )
                }
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: - Internal Reconciliation Helpers

    private static func deduplicatedOrder(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        out.reserveCapacity(values.count)
        for v in values where seen.insert(v).inserted {
            out.append(v)
        }
        return out
    }

    private static func reconcileDefaultBeanAfterMutation(
        inventory: BeanInventoryStore,
        metadata: BeanMetadataStore,
        defaultBean: DefaultBeanPreferenceStore?,
        preparation: BeanPreparationStore?
    ) async -> Bool {
        guard let defaultBean, let cfg = try? await defaultBean.current() else { return false }
        let batches = await inventory.batches()
        var remainingActive: [BatchBalance] = []
        for bb in batches where bb.batch.bean.id == cfg.beanId {
            if await metadata.isDeleted(bb.batch.id) { continue }
            if await metadata.isArchived(bb.batch.id) { continue }
            let status = BeanMetadataStore.effectiveStorageStatus(await metadata.batchMetadataOf(bb.batch.id))
            if status == BeanMetadataStore.statusDone || status == BeanMetadataStore.statusFrozen {
                continue
            }
            remainingActive.append(bb)
        }
        if remainingActive.isEmpty {
            try? await defaultBean.clear()
            if let preparation {
                _ = await DefaultBeanShotBinder.cleanupReleasedDefaultDose(preparation: preparation)
            }
            return true
        }
        if let preferredId = cfg.preferredBatchId,
           !remainingActive.contains(where: { $0.batch.id == preferredId }) {
            let replacement = remainingActive.first(where: { $0.balanceMg > 0 })?.batch.id
                ?? remainingActive[0].batch.id
            return (try? await defaultBean.updatePreferredBatchIfMatches(
                beanId: cfg.beanId,
                batchId: replacement
            )) ?? false
        }
        return false
    }

    private static func restoreDefaultBean(
        defaultBean: DefaultBeanPreferenceStore?,
        previous: DefaultBeanConfig?
    ) async {
        guard let defaultBean else { return }
        if let previous {
            try? await defaultBean.set(
                beanId: previous.beanId,
                preferredBatchId: previous.preferredBatchId,
                doseMg: previous.doseMg
            )
        } else {
            try? await defaultBean.clear()
        }
    }

    private static func restorePreparationIfVacant(
        preparation: BeanPreparationStore?,
        previous: BeanPreparationDose?,
        inventory: BeanInventoryStore
    ) async {
        guard let preparation, let previous else { return }
        guard await preparation.current() == nil else { return }
        _ = try? await preparation.prepare(
            eventId: "ai-prep-restore-\(UUID().uuidString.lowercased())",
            batchId: previous.batchId,
            beanId: previous.beanId,
            beanName: previous.beanName,
            amountMg: previous.amountMg,
            inventory: inventory
        )
    }
}
