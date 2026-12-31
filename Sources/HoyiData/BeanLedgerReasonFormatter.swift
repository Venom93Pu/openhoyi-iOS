import Foundation

/// Pure Swift formatter for `BeanInventoryStore` ledger event reasons (#377).
///
/// Keeps `bean_inventory_v1.bin` untouched (zero binary schema change) while attributing `CONSUME`
/// events via `"shot-dose:<shotId>"` back to `ShotHistoryStore` (recent 30 days with `slot`) and
/// `BrewJournalStore` (permanent archive with v6 `slot` + heuristic fallback for legacy trimmed rows).
public enum BeanLedgerReasonFormatter {
    public static let shotDosePrefix: String = "shot-dose:"

    public static let passiveLeverReasons: Set<String> = [
        "目标液重停机",
        "手动停止",
        "机器待机回报",
        "右拨杆自动萃取",
    ]

    public struct ShotOrigin: Equatable, Sendable {
        public let curveId: String
        public let slot: Int?
        public let reason: String?

        public init(curveId: String, slot: Int? = nil, reason: String? = nil) {
            self.curveId = curveId
            self.slot = slot
            self.reason = reason
        }
    }

    public struct Labels: Equatable, Sendable {
        public let physicalLever: String
        public let leverSuffix: String
        public let genericConsume: String
        public let emptyDash: String

        public init(
            physicalLever: String,
            leverSuffix: String,
            genericConsume: String,
            emptyDash: String = "—"
        ) {
            self.physicalLever = physicalLever
            self.leverSuffix = leverSuffix
            self.genericConsume = genericConsume
            self.emptyDash = emptyDash
        }

        public static let defaultChinese = Labels(
            physicalLever: "物理拨杆",
            leverSuffix: " · 拨杆",
            genericConsume: "萃取消耗"
        )

        public static let defaultEnglish = Labels(
            physicalLever: "Physical lever",
            leverSuffix: " · Lever",
            genericConsume: "Brew consumption"
        )
    }

    /// Structured display reason so UI can truncate `primary` with ellipsis while strictly
    /// preserving `suffix` (e.g. `" · 拨杆"`) on a single line.
    public struct Formatted: Equatable, Sendable {
        public let primary: String
        public let suffix: String?

        public init(primary: String, suffix: String? = nil) {
            self.primary = primary
            self.suffix = suffix
        }

        public var fullText: String {
            guard let suffix, !suffix.isEmpty else { return primary }
            return "\(primary)\(suffix)"
        }
    }

    private static func stripLegacyModeTag(_ raw: String) -> String {
        for prefix in ["[ADD] ", "[CONSUME] ", "[ADJUST] "] {
            if raw.hasPrefix(prefix) {
                let rest = String(raw.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty { return rest }
            }
        }
        return raw
    }

    public static func format(
        event: InventoryEvent,
        lookupShot: (String) -> ShotOrigin?,
        resolveCurveName: (String) -> String?,
        labels: Labels
    ) -> Formatted {
        if event.kind != .consume {
            let raw = event.reason?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let raw, !raw.isEmpty {
                return Formatted(primary: stripLegacyModeTag(raw))
            }
            return Formatted(primary: labels.emptyDash)
        }
        if let explicitReason = event.reason?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicitReason.isEmpty {
            return Formatted(primary: stripLegacyModeTag(explicitReason))
        }
        guard event.eventId.hasPrefix(shotDosePrefix) else {
            return Formatted(primary: labels.genericConsume)
        }
        let shotId = String(event.eventId.dropFirst(shotDosePrefix.count))
        guard !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let origin = lookupShot(shotId) else {
            return Formatted(primary: labels.genericConsume)
        }
        return formatShotOrigin(origin, resolveCurveName: resolveCurveName, labels: labels)
    }

    public static func formatShotOrigin(
        _ origin: ShotOrigin,
        resolveCurveName: (String) -> String?,
        labels: Labels
    ) -> Formatted {
        if origin.curveId == ShotHistoryStore.manualCurveId || origin.slot == 6 {
            return Formatted(primary: labels.physicalLever)
        }
        if origin.curveId == ShotHistoryStore.leverAutoCurveId {
            return Formatted(primary: labels.physicalLever)
        }
        let isRightLeverKnownCurve = origin.slot == ShotHistoryStore.rightLeverSlot
            || (origin.slot == nil && origin.reason != nil && passiveLeverReasons.contains(origin.reason!))
        let curveName = resolveCurveName(origin.curveId)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyName = (curveName?.isEmpty == false) ? curveName : nil
        if isRightLeverKnownCurve {
            if let nonEmptyName {
                return Formatted(primary: nonEmptyName, suffix: labels.leverSuffix)
            }
            return Formatted(primary: labels.physicalLever)
        }
        return Formatted(primary: nonEmptyName ?? origin.curveId)
    }

    /// Builds a snapshot lookup map: `ShotHistoryStore` takes priority for recent 30-day slots,
    /// falling back to permanent `BrewJournalStore` records (including v6 `slot`).
    public static func buildLookupMap(
        historyEntries: [ShotHistoryEntry],
        journalEntries: [BrewJournalEntry]
    ) -> [String: ShotOrigin] {
        var byId: [String: ShotOrigin] = [:]
        byId.reserveCapacity(journalEntries.count + historyEntries.count)
        for entry in journalEntries {
            let obs = entry.observation
            byId[obs.id] = ShotOrigin(curveId: obs.curveId, slot: obs.slot, reason: obs.reason)
        }
        for entry in historyEntries {
            let prev = byId[entry.id]
            byId[entry.id] = ShotOrigin(
                curveId: entry.curveId,
                slot: entry.slot ?? prev?.slot,
                reason: entry.reason ?? prev?.reason
            )
        }
        return byId
    }
}
