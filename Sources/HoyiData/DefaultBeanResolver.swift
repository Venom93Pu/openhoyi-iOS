import Foundation

/// Pure value-domain resolver for the persistent default extraction coffee bean (#373).
///
/// Strict 3-tier precedence:
/// 1. Explicit single-cup preparation (`BeanPreparationStore.current()` with `shotId == nil`)
/// 2. In-memory single-shot skip (`skipNextShot == true`, when default bean is otherwise ready)
/// 3. Persistent default bean (`DefaultBeanPreferenceStore`), auto-rolling over to another active
///    batch of the same bean ordered by `openedOn -> roastedOn -> purchasedOn` when preferred batch
///    is depleted or archived.
public enum DefaultBeanResolver {
    public static let fallbackDoseMg: Int64 = DefaultBeanPreferenceStore.fallbackDoseMg
    public static let defaultBeanEventPrefix: String = "default-bean:"

    public struct BatchSnapshot: Equatable, Sendable {
        public let batchId: String
        public let beanId: String
        public let beanName: String
        public let balanceMg: Int64
        public let archived: Bool
        public let storageStatus: String
        public let openedOnEpochDay: Int64?
        public let roastedOnEpochDay: Int64?
        public let purchasedOnEpochDay: Int64?

        public init(
            batchId: String,
            beanId: String,
            beanName: String,
            balanceMg: Int64,
            archived: Bool,
            storageStatus: String = "",
            openedOnEpochDay: Int64? = nil,
            roastedOnEpochDay: Int64? = nil,
            purchasedOnEpochDay: Int64? = nil
        ) {
            self.batchId = batchId
            self.beanId = beanId
            self.beanName = beanName
            self.balanceMg = balanceMg
            self.archived = archived
            self.storageStatus = storageStatus
            self.openedOnEpochDay = openedOnEpochDay
            self.roastedOnEpochDay = roastedOnEpochDay
            self.purchasedOnEpochDay = purchasedOnEpochDay
        }

        public var isDisabled: Bool {
            archived
                || storageStatus.caseInsensitiveCompare(BeanMetadataStore.statusDone) == .orderedSame
                || storageStatus.caseInsensitiveCompare(BeanMetadataStore.statusFrozen) == .orderedSame
        }
    }

    public enum EffectiveBeanState: Equatable, Sendable {
        case explicitOverride(
            dose: BeanPreparationDose,
            defaultBeanId: String? = nil,
            defaultBeanName: String? = nil
        )
        case skippedForNextShot(
            defaultBeanId: String,
            defaultBeanName: String,
            defaultDoseMg: Int64,
            readyBatchId: String
        )
        case defaultReady(
            batchId: String,
            beanId: String,
            beanName: String,
            doseMg: Int64
        )
        case defaultInsufficient(
            batchId: String,
            beanId: String,
            beanName: String,
            remainingMg: Int64,
            requestedDoseMg: Int64
        )
        case defaultDepleted(
            beanId: String,
            beanName: String
        )
        case defaultArchived(
            beanId: String,
            beanName: String
        )
        case defaultMissing(
            beanId: String,
            beanName: String? = nil
        )
        case none

        public var overridesDifferentDefault: Bool {
            guard case .explicitOverride(let dose, let defaultBeanId, _) = self,
                  let defaultBeanId,
                  !defaultBeanId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return false
            }
            return defaultBeanId != dose.beanId
        }
    }

    public static func isAutoDefaultEventId(_ eventId: String?) -> Bool {
        guard let eventId else { return false }
        return eventId.hasPrefix(defaultBeanEventPrefix)
    }

    public static func resolveDoseMg(
        configuredDoseMg: Int64?,
        lastDoseMg: Int64?
    ) -> Int64 {
        if let configuredDoseMg, configuredDoseMg > 0 { return configuredDoseMg }
        if let lastDoseMg, lastDoseMg > 0 { return lastDoseMg }
        return fallbackDoseMg
    }

    public static func resolve(
        defaultConfig: DefaultBeanConfig?,
        skipNextShot: Bool,
        explicitPendingDose: BeanPreparationDose?,
        batches: [BatchSnapshot],
        lastDoseMgForBean: (String) -> Int64? = { _ in nil },
        beanDisplayNameFor: (_ beanId: String, _ fallback: String?) -> String? = { _, fallback in fallback }
    ) -> EffectiveBeanState {
        let defaultDisplayName: String? = defaultConfig.flatMap { cfg in
            let fallbackName = batches.first(where: { $0.beanId == cfg.beanId })?.beanName
            let candidate = beanDisplayNameFor(cfg.beanId, fallbackName)
            if let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return candidate
            }
            return fallbackName
        }

        if let explicitPendingDose, explicitPendingDose.shotId == nil {
            return .explicitOverride(
                dose: explicitPendingDose,
                defaultBeanId: defaultConfig?.beanId,
                defaultBeanName: defaultDisplayName
            )
        }

        guard let defaultConfig else {
            return .none
        }

        let defaultState = evaluateDefaultBean(
            config: defaultConfig,
            batches: batches,
            lastDoseMg: lastDoseMgForBean(defaultConfig.beanId),
            displayName: defaultDisplayName
        )

        if skipNextShot, case .defaultReady(let batchId, let beanId, let beanName, let doseMg) = defaultState {
            return .skippedForNextShot(
                defaultBeanId: beanId,
                defaultBeanName: beanName,
                defaultDoseMg: doseMg,
                readyBatchId: batchId
            )
        }

        return defaultState
    }

    public static func shouldShowListDefaultBadge(
        batchId: String,
        beanId: String,
        isDisabled: Bool,
        defaultBeanId: String?,
        resolvedTargetBatchId: String?
    ) -> Bool {
        guard !isDisabled,
              let defaultBeanId,
              !defaultBeanId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              beanId == defaultBeanId else {
            return false
        }
        return resolvedTargetBatchId == nil || batchId == resolvedTargetBatchId
    }

    public static func resolvedDefaultBadgeBatchId(
        defaultConfig: DefaultBeanConfig?,
        batches: [BatchSnapshot],
        lastDoseMgForBean: (String) -> Int64? = { _ in nil }
    ) -> String? {
        guard let defaultConfig else { return nil }
        switch evaluateDefaultBean(
            config: defaultConfig,
            batches: batches,
            lastDoseMg: lastDoseMgForBean(defaultConfig.beanId),
            displayName: nil
        ) {
        case .defaultReady(let batchId, _, _, _):
            return batchId
        case .defaultInsufficient(let batchId, _, _, _, _):
            return batchId
        default:
            return nil
        }
    }

    public static func snapshots(
        from inventory: BeanInventoryStore,
        metadata: BeanMetadataStore?
    ) async -> [BatchSnapshot] {
        let batches = await inventory.batches()
        let allBeans = await metadata?.all() ?? [:]
        let allBatches = await metadata?.allBatches() ?? [:]

        return batches.compactMap { item in
            let batchMeta = allBatches[item.batch.id]
            if batchMeta?.deleted == true { return nil }
            let beanId = item.batch.bean.id
            let beanMeta = allBeans[beanId]
            let displayName = beanMeta?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveName = (displayName?.isEmpty == false ? displayName! : item.batch.bean.name)
            return BatchSnapshot(
                batchId: item.batch.id,
                beanId: beanId,
                beanName: effectiveName,
                balanceMg: item.balanceMg,
                archived: batchMeta?.archived == true,
                storageStatus: BeanMetadataStore.effectiveStorageStatus(batchMeta),
                openedOnEpochDay: BeanMetadataStore.effectiveOpenedOn(batch: item.batch, batchMeta: batchMeta)
                    ?? item.batch.openedOnEpochDay,
                roastedOnEpochDay: BeanMetadataStore.effectiveRoastedOn(batch: item.batch, batchMeta: batchMeta)
                    ?? item.batch.roastedOnEpochDay,
                purchasedOnEpochDay: item.batch.purchasedOnEpochDay
            )
        }
    }

    private static func evaluateDefaultBean(
        config: DefaultBeanConfig,
        batches: [BatchSnapshot],
        lastDoseMg: Int64?,
        displayName: String?
    ) -> EffectiveBeanState {
        let beanId = config.beanId
        let doseMg = resolveDoseMg(configuredDoseMg: config.doseMg, lastDoseMg: lastDoseMg)
        let beanBatches = batches.filter { $0.beanId == beanId }
        guard !beanBatches.isEmpty else {
            let cleanDisplay = displayName.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            return .defaultMissing(beanId: beanId, beanName: cleanDisplay)
        }
        let resolvedName: String
        if let displayName, !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedName = displayName
        } else {
            resolvedName = beanBatches[0].beanName
        }

        let activeBatches = beanBatches.filter { !$0.isDisabled }
        guard !activeBatches.isEmpty else {
            return .defaultArchived(beanId: beanId, beanName: resolvedName)
        }

        if let preferredId = config.preferredBatchId,
           let preferred = activeBatches.first(where: { $0.batchId == preferredId }),
           preferred.balanceMg >= doseMg {
            return .defaultReady(
                batchId: preferred.batchId,
                beanId: beanId,
                beanName: resolvedName,
                doseMg: doseMg
            )
        }

        let eligible = activeBatches.filter { $0.balanceMg >= doseMg }
        if let earliest = eligible.min(by: comesBeforeForRollover) {
            return .defaultReady(
                batchId: earliest.batchId,
                beanId: beanId,
                beanName: resolvedName,
                doseMg: doseMg
            )
        }

        if let highestRemaining = activeBatches.max(by: { $0.balanceMg < $1.balanceMg }),
           highestRemaining.balanceMg > 0 {
            return .defaultInsufficient(
                batchId: highestRemaining.batchId,
                beanId: beanId,
                beanName: resolvedName,
                remainingMg: highestRemaining.balanceMg,
                requestedDoseMg: doseMg
            )
        }

        return .defaultDepleted(beanId: beanId, beanName: resolvedName)
    }

    private static func comesBeforeForRollover(_ a: BatchSnapshot, _ b: BatchSnapshot) -> Bool {
        let openCmp = compareNullableEpochDay(a.openedOnEpochDay, b.openedOnEpochDay)
        if openCmp != 0 { return openCmp < 0 }
        let roastCmp = compareNullableEpochDay(a.roastedOnEpochDay, b.roastedOnEpochDay)
        if roastCmp != 0 { return roastCmp < 0 }
        return compareNullableEpochDay(a.purchasedOnEpochDay, b.purchasedOnEpochDay) < 0
    }

    private static func compareNullableEpochDay(_ a: Int64?, _ b: Int64?) -> Int {
        switch (a, b) {
        case (let lhs?, let rhs?):
            if lhs < rhs { return -1 }
            if lhs > rhs { return 1 }
            return 0
        case (_?, nil):
            return -1
        case (nil, _?):
            return 1
        case (nil, nil):
            return 0
        }
    }
}

/// Coordinates automatic claiming, cleanup, dose memory, and single-shot skip reset between
/// `DefaultBeanPreferenceStore`, `BeanPreparationStore`, `BeanInventoryStore`, and `BeanMetadataStore`.
public enum DefaultBeanShotBinder {
    /// Claims either an explicit ready preparation or materializes and claims the persistent default bean
    /// for an App-initiated shot. Never throws on default-bean shortage/errors so extraction is never blocked.
    public static func claimForAppShot(
        shotId: String,
        preparation: BeanPreparationStore,
        inventory: BeanInventoryStore?,
        metadata: BeanMetadataStore?,
        preference: DefaultBeanPreferenceStore?,
        lastDoseMgForBean: (@Sendable (String) -> Int64?)? = nil
    ) async -> BeanPreparationDose? {
        switch await preparation.claimExplicitOrInspectForApp(shotId: shotId) {
        case .claimed(let dose):
            return dose
        case .blockedByInFlight:
            return nil
        case .needsDefault:
            break
        }

        guard let inventory, let preference,
              let ready = await resolveReadyDefault(
                inventory: inventory,
                metadata: metadata,
                preference: preference,
                lastDoseMgForBean: lastDoseMgForBean
              ) else {
            return nil
        }

        return await preparation.materializeAndClaimDefaultForApp(
            shotId: shotId,
            batchId: ready.batchId,
            beanId: ready.beanId,
            beanName: ready.beanName,
            doseMg: ready.doseMg,
            inventory: inventory
        )
    }

    /// Claims either an explicit preparation (preserving the 2-hour passive window) or materializes and
    /// immediately claims the persistent default bean (exempt from the 2-hour passive window).
    public static func claimForPassiveShot(
        shotId: String,
        preparation: BeanPreparationStore,
        inventory: BeanInventoryStore?,
        metadata: BeanMetadataStore?,
        preference: DefaultBeanPreferenceStore?,
        lastDoseMgForBean: (@Sendable (String) -> Int64?)? = nil,
        nowMs: Int64 = BeanClock.defaultEpochMs(),
        maxAgeMs: Int64 = BeanPreparationStore.passiveClaimWindowMs
    ) async -> BeanPreparationDose? {
        switch await preparation.claimExplicitOrInspectForPassive(
            shotId: shotId,
            inventory: inventory,
            nowMs: nowMs,
            maxAgeMs: maxAgeMs
        ) {
        case .claimed(let dose):
            return dose
        case .blockedByInFlight:
            return nil
        case .needsDefault:
            break
        }

        guard let inventory, let preference,
              let ready = await resolveReadyDefault(
                inventory: inventory,
                metadata: metadata,
                preference: preference,
                lastDoseMgForBean: lastDoseMgForBean
              ) else {
            return nil
        }

        return await preparation.materializeAndClaimDefaultForPassive(
            shotId: shotId,
            batchId: ready.batchId,
            beanId: ready.beanId,
            beanName: ready.beanName,
            doseMg: ready.doseMg,
            inventory: inventory,
            nowMs: nowMs,
            maxAgeMs: maxAgeMs
        )
    }

    /// Removes any unclaimed preparation that was auto-materialized from the default bean
    /// so it never lingers as a stale explicit single-cup override.
    @discardableResult
    public static func cleanupReleasedDefaultDose(
        preparation: BeanPreparationStore
    ) async -> Bool {
        await preparation.cancelIfReleasedAutoDefault()
    }

    /// Reverts a settled shot while preventing auto-default shots (or historical shots when a default
    /// bean is active) from writing back a stale `shotId == nil` explicit pending preparation.
    public static func revertSettledShot(
        shotId: String,
        preparation: BeanPreparationStore,
        inventory: BeanInventoryStore,
        journal: BrewJournalStore,
        preference: DefaultBeanPreferenceStore?,
        reason: String
    ) async throws -> BeanRevertOutcome {
        let current = await preparation.current()
        let isMatchingCurrent = current != nil && current?.shotId == shotId
        let isAutoDefaultShot = isMatchingCurrent && DefaultBeanResolver.isAutoDefaultEventId(current?.eventId)
        let hasActiveDefault = (try? await preference?.current()) != nil
        let restorePending: Bool
        if isAutoDefaultShot {
            restorePending = false
        } else if isMatchingCurrent {
            restorePending = true
        } else if hasActiveDefault {
            restorePending = false
        } else {
            restorePending = true
        }

        let outcome = try await preparation.revertSettledShot(
            shotId: shotId,
            inventory: inventory,
            journal: journal,
            reason: reason,
            restorePending: restorePending
        )
        _ = await cleanupReleasedDefaultDose(preparation: preparation)
        return outcome
    }

    /// Handles post-shot settlement side effects:
    /// - Cleans up released auto-default doses on non-extractions (rinse/backflush/aborted).
    /// - Remembers updated dose when the default bean completes a normal (non-clearance) extraction.
    /// - Resets single-shot skip (`skipNextShot = false`) only after a real completed extraction.
    public static func onShotFinished(
        completedCup: Bool,
        evidence: BeanPreparationShotEvidence?,
        passiveConfirmed: Bool,
        settlement: BeanSettlementReport?,
        preparation: BeanPreparationStore?,
        inventory: BeanInventoryStore?,
        metadata: BeanMetadataStore?,
        preference: DefaultBeanPreferenceStore?,
        clock: @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) async {
        if settlement?.outcome == .releasedNonExtraction, let preparation {
            _ = await cleanupReleasedDefaultDose(preparation: preparation)
        }

        guard let preference else { return }

        if settlement?.outcome == .settledDeducted,
           let preparation,
           let inventory {
            let current = await preparation.current()
            if let settledDose = current,
               settledDose.shotId == settlement?.shotId,
               settledDose.associated,
               settledDose.amountMg > 0,
               let cfg = try? await preference.current(),
               settledDose.beanId == cfg.beanId {
                let remainingAfter = await inventory.batch(id: settledDose.batchId)?.balanceMg
                let metaDefaultDose = await metadata?.defaultDoseMgOf(cfg.beanId)
                let priorDose = cfg.doseMg ?? metaDefaultDose
                let isTailClearance = remainingAfter == 0
                    && priorDose != nil
                    && settledDose.amountMg < priorDose!
                if !isTailClearance {
                    _ = try? await preference.updateDoseIfMatches(beanId: cfg.beanId, doseMg: settledDose.amountMg)
                    try? await metadata?.setDefaultDoseMg(
                        beanId: cfg.beanId,
                        doseMg: settledDose.amountMg,
                        updatedAtMs: clock()
                    )
                }
                if let remainingAfter, remainingAfter > 0 {
                    _ = try? await preference.updatePreferredBatchIfMatches(
                        beanId: cfg.beanId,
                        batchId: settledDose.batchId
                    )
                }
            }
        }

        if (try? await preference.isSkippingNextShot()) == true,
           completedCup,
           let evidence {
            let source = RealExtractionClassifier.inferSource(
                curveId: evidence.curveId,
                slot: evidence.slot,
                passiveClaimed: passiveConfirmed
            )
            let classification = RealExtractionClassifier.classify(
                RealExtractionClassifier.Input(
                    status: evidence.status,
                    source: source,
                    curveId: evidence.curveId,
                    observedRunning: evidence.observedRunning,
                    observedMachineElapsedSeconds: evidence.observedMachineElapsedSeconds,
                    observedSampleCoverageMs: evidence.observedSampleCoverageMs,
                    machineTimingInterrupted: evidence.machineTimingInterrupted,
                    stopReason: evidence.stopReason,
                    isLowPressureProfile: evidence.isLowPressureProfile,
                    withinPassiveWindow: true,
                    points: evidence.points,
                    completionWeight: evidence.completionWeight
                )
            )
            if classification.isRealExtraction {
                _ = await preference.restoreAfterSkip()
            }
        }
    }

    private struct ReadyDefaultTarget: Sendable {
        let batchId: String
        let beanId: String
        let beanName: String
        let doseMg: Int64
    }

    private static func resolveReadyDefault(
        inventory: BeanInventoryStore,
        metadata: BeanMetadataStore?,
        preference: DefaultBeanPreferenceStore,
        lastDoseMgForBean: (@Sendable (String) -> Int64?)?
    ) async -> ReadyDefaultTarget? {
        guard let config = try? await preference.current() else { return nil }
        let skipping = (try? await preference.isSkippingNextShot()) ?? false
        let snapshots = await DefaultBeanResolver.snapshots(from: inventory, metadata: metadata)
        let allMeta = await metadata?.all() ?? [:]
        let resolved = DefaultBeanResolver.resolve(
            defaultConfig: config,
            skipNextShot: skipping,
            explicitPendingDose: nil,
            batches: snapshots,
            lastDoseMgForBean: { beanId in
                if let lastDoseMgForBean {
                    return lastDoseMgForBean(beanId)
                }
                return allMeta[beanId]?.defaultDoseMg.flatMap { $0 > 0 ? $0 : nil }
            },
            beanDisplayNameFor: { beanId, fallback in
                let display = allMeta[beanId]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                return (display?.isEmpty == false ? display : fallback)
            }
        )
        guard case .defaultReady(let batchId, let beanId, let beanName, let doseMg) = resolved else {
            return nil
        }
        return ReadyDefaultTarget(batchId: batchId, beanId: beanId, beanName: beanName, doseMg: doseMg)
    }
}
