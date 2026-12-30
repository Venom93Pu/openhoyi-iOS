import Foundation

/// Pure-derived cup count estimator for bean inventory batches (#374).
/// Never mutates persisted inventory, metadata, sync payloads, or backups.
///
/// Single-cup reference dose 4-tier priority:
/// 1. `BeanMetadata.defaultDoseMg` (`> 0`)
/// 2. Latest `BrewJournalEntry` for the same `beanId` with `doseMg > 0`
/// 3. Latest `BeanInventoryStore` `CONSUME` event for any batch of the same `beanId` (`-deltaMg > 0`)
/// 4. `brewStyle` fallback: `HAND -> 15g`; `ESP / OMNI / unset -> 18g`
public enum BeanCupEstimate {
    public static let defaultDoseHandMg: Int64 = 15_000
    public static let defaultDoseEspMg: Int64 = 18_000
    public static let defaultDoseOmniMg: Int64 = 18_000

    public enum DoseSource: String, Equatable, Sendable {
        case defaultDose = "DEFAULT_DOSE"
        case journalLast = "JOURNAL_LAST"
        case ledgerLast = "LEDGER_LAST"
        case brewStyleFallback = "BREW_STYLE_FALLBACK"
    }

    public struct ResolvedDose: Equatable, Sendable {
        public let doseMg: Int64
        public let source: DoseSource

        public init(doseMg: Int64, source: DoseSource) {
            self.doseMg = doseMg
            self.source = source
        }
    }

    public struct Estimate: Equatable, Sendable {
        public let effectiveTotalMg: Int64
        public let balanceMg: Int64
        public let consumedMg: Int64
        public let doseMg: Int64
        public let doseSource: DoseSource
        public let totalCups: Int
        public let remainingCups: Int
        public let isLessThanOneCup: Bool

        public init(
            effectiveTotalMg: Int64,
            balanceMg: Int64,
            consumedMg: Int64,
            doseMg: Int64,
            doseSource: DoseSource,
            totalCups: Int,
            remainingCups: Int,
            isLessThanOneCup: Bool
        ) {
            self.effectiveTotalMg = effectiveTotalMg
            self.balanceMg = balanceMg
            self.consumedMg = consumedMg
            self.doseMg = doseMg
            self.doseSource = doseSource
            self.totalCups = totalCups
            self.remainingCups = remainingCups
            self.isLessThanOneCup = isLessThanOneCup
        }

        public var remainingRatio: Double {
            effectiveTotalMg > 0 ? Double(balanceMg) / Double(effectiveTotalMg) : 0.0
        }

        public var remainingCupsDisplay: String {
            isLessThanOneCup ? "<1" : String(remainingCups)
        }

        public var useSingularUnit: Bool {
            isLessThanOneCup || remainingCups == 1
        }
    }

    public struct InventoryCupSummary: Equatable, Sendable {
        public let totalRemainingCups: Int
        public let isLessThanOneCup: Bool

        public init(totalRemainingCups: Int, isLessThanOneCup: Bool) {
            self.totalRemainingCups = totalRemainingCups
            self.isLessThanOneCup = isLessThanOneCup
        }
    }

    /// Pre-indexed latest-dose lookup keeping multi-batch list & header calculations O(N).
    public struct DoseLookup: Sendable {
        private let latestJournalDoseByBeanId: [String: Int64]
        private let latestLedgerDoseByBeanId: [String: Int64]

        public init(
            journalEntries: [BrewJournalEntry],
            inventoryBatches: [BatchBalance],
            inventoryEvents: [InventoryEvent]
        ) {
            var journalMap: [String: Int64] = [:]
            let sortedJournal = journalEntries.sorted { lhs, rhs in
                if lhs.observation.startedAtMs != rhs.observation.startedAtMs {
                    return lhs.observation.startedAtMs > rhs.observation.startedAtMs
                }
                return lhs.observation.id.utf16.lexicographicallyPrecedes(rhs.observation.id.utf16)
            }
            for entry in sortedJournal {
                guard let rawBeanId = entry.notes.beanId?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawBeanId.isEmpty,
                      let dose = entry.notes.doseMg,
                      dose > 0 else {
                    continue
                }
                if journalMap[rawBeanId] == nil {
                    journalMap[rawBeanId] = dose
                }
            }
            self.latestJournalDoseByBeanId = journalMap

            var beanIdByBatchId: [String: String] = [:]
            beanIdByBatchId.reserveCapacity(inventoryBatches.count)
            for item in inventoryBatches {
                beanIdByBatchId[item.batch.id] = item.batch.bean.id
            }

            var ledgerMap: [String: Int64] = [:]
            for event in inventoryEvents.reversed() {
                guard event.kind == .consume,
                      event.deltaMg < 0,
                      event.deltaMg != Int64.min,
                      let beanId = beanIdByBatchId[event.batchId] else {
                    continue
                }
                let dose = -event.deltaMg
                if dose > 0, ledgerMap[beanId] == nil {
                    ledgerMap[beanId] = dose
                }
            }
            self.latestLedgerDoseByBeanId = ledgerMap
        }

        public func resolveDose(beanId: String, beanMeta: BeanMetadata?) -> ResolvedDose {
            BeanCupEstimate.resolveDose(
                defaultDoseMg: beanMeta?.defaultDoseMg,
                latestJournalDoseMg: latestJournalDoseByBeanId[beanId],
                latestLedgerConsumeMg: latestLedgerDoseByBeanId[beanId],
                brewStyle: beanMeta?.brewStyle
            )
        }
    }

    public static func fallbackDoseMg(brewStyle: String?) -> Int64 {
        switch brewStyle?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case BeanMetadataStore.styleHand:
            return defaultDoseHandMg
        case BeanMetadataStore.styleEsp:
            return defaultDoseEspMg
        case BeanMetadataStore.styleOmni:
            return defaultDoseOmniMg
        default:
            return defaultDoseEspMg
        }
    }

    public static func resolveDose(
        defaultDoseMg: Int64?,
        latestJournalDoseMg: Int64?,
        latestLedgerConsumeMg: Int64?,
        brewStyle: String?
    ) -> ResolvedDose {
        if let defaultDoseMg, defaultDoseMg > 0 {
            return ResolvedDose(doseMg: defaultDoseMg, source: .defaultDose)
        }
        if let latestJournalDoseMg, latestJournalDoseMg > 0 {
            return ResolvedDose(doseMg: latestJournalDoseMg, source: .journalLast)
        }
        if let latestLedgerConsumeMg, latestLedgerConsumeMg > 0 {
            return ResolvedDose(doseMg: latestLedgerConsumeMg, source: .ledgerLast)
        }
        return ResolvedDose(doseMg: fallbackDoseMg(brewStyle: brewStyle), source: .brewStyleFallback)
    }

    public static func estimate(
        initialMg: Int64,
        balanceMg: Int64,
        dose: ResolvedDose
    ) -> Estimate? {
        guard dose.doseMg > 0 else { return nil }
        let safeBalance = max(0, balanceMg)
        let effectiveTotalMg = max(max(0, initialMg), safeBalance)
        guard effectiveTotalMg > 0 else { return nil }
        let consumedMg = max(0, effectiveTotalMg - safeBalance)
        let totalCups = Int(min(Int64(Int.max), effectiveTotalMg / dose.doseMg))
        let remainingCups = Int(min(Int64(Int.max), safeBalance / dose.doseMg))
        let isLessThanOneCup = safeBalance > 0 && safeBalance < dose.doseMg
        return Estimate(
            effectiveTotalMg: effectiveTotalMg,
            balanceMg: safeBalance,
            consumedMg: consumedMg,
            doseMg: dose.doseMg,
            doseSource: dose.source,
            totalCups: totalCups,
            remainingCups: remainingCups,
            isLessThanOneCup: isLessThanOneCup
        )
    }

    public static func estimateForBatch(
        _ batch: BatchBalance,
        beanMeta: BeanMetadata?,
        lookup: DoseLookup
    ) -> Estimate? {
        estimate(
            initialMg: batch.batch.initialMg,
            balanceMg: batch.balanceMg,
            dose: lookup.resolveDose(beanId: batch.batch.bean.id, beanMeta: beanMeta)
        )
    }

    public static func estimateForEntry(
        initialMg: Int64?,
        defaultDoseMg: Int64?,
        brewStyle: String?
    ) -> Estimate? {
        guard let total = initialMg, total > 0 else { return nil }
        let dose = resolveDose(
            defaultDoseMg: defaultDoseMg,
            latestJournalDoseMg: nil,
            latestLedgerConsumeMg: nil,
            brewStyle: brewStyle
        )
        return estimate(initialMg: total, balanceMg: total, dose: dose)
    }

    public static func estimateForEditBatch(
        initialMg: Int64?,
        balanceMg: Int64,
        defaultDoseMg: Int64?,
        brewStyle: String?,
        beanId: String,
        lookup: DoseLookup
    ) -> Estimate? {
        guard let baseInitial = initialMg, baseInitial > 0 else { return nil }
        let dose = lookup.resolveDose(
            beanId: beanId,
            beanMeta: BeanMetadata(
                defaultDoseMg: defaultDoseMg.flatMap { $0 > 0 ? $0 : nil },
                brewStyle: brewStyle ?? ""
            )
        )
        return estimate(initialMg: baseInitial, balanceMg: balanceMg, dose: dose)
    }

    public static func totalRemainingCups(
        batches: [BatchBalance],
        metadataForBean: (String) -> BeanMetadata?,
        lookup: DoseLookup
    ) -> Int? {
        var total = 0
        var hasValid = false
        for batch in batches {
            guard let est = estimateForBatch(batch, beanMeta: metadataForBean(batch.batch.bean.id), lookup: lookup) else {
                continue
            }
            hasValid = true
            total += est.remainingCups
        }
        return hasValid ? total : nil
    }

    public static func summarizeInventoryCups(
        batches: [BatchBalance],
        metadataForBean: (String) -> BeanMetadata?,
        lookup: DoseLookup
    ) -> InventoryCupSummary? {
        let totalBalanceMg = batches.reduce(Int64(0)) { $0 + max(0, $1.balanceMg) }
        guard totalBalanceMg > 0 else { return nil }
        guard let totalCups = totalRemainingCups(
            batches: batches,
            metadataForBean: metadataForBean,
            lookup: lookup
        ) else {
            return nil
        }
        return InventoryCupSummary(
            totalRemainingCups: totalCups,
            isLessThanOneCup: totalCups == 0
        )
    }
}
