import Foundation
import HoyiData

/// Pure deterministic matching, flavor-delimiter bridging, field-level LWW merge,
/// and positive-first `>= 0mg` balance floor convergence planner matching Android `SyncMatcher`.
public enum SyncMatcher {
    public static let initialWeightToleranceMg: Int64 = 5_000

    public struct MatchPair: Equatable, Sendable {
        public let cellarBean: UnlinkedCellarBean
        public let serverBean: ServerBeanSummary
        public let roastDayDiff: Int64

        public init(
            cellarBean: UnlinkedCellarBean,
            serverBean: ServerBeanSummary,
            roastDayDiff: Int64
        ) {
            self.cellarBean = cellarBean
            self.serverBean = serverBean
            self.roastDayDiff = roastDayDiff
        }
    }

    public struct BeanMergeResult: Equatable, Sendable {
        public let merged: BeanSnapshotDto
        public let localChanged: Bool
        public let remoteChanged: Bool

        public init(merged: BeanSnapshotDto, localChanged: Bool, remoteChanged: Bool) {
            self.merged = merged
            self.localChanged = localChanged
            self.remoteChanged = remoteChanged
        }
    }

    public struct ConvergenceStep: Equatable, Sendable {
        public let eventId: String
        public let linkId: String
        public let deltaMg: Int64
        public let occurredAtMs: Int64
        public let reason: String
        public let isFloorClamp: Bool
        public let sourceEventId: String

        public init(
            eventId: String,
            linkId: String,
            deltaMg: Int64,
            occurredAtMs: Int64,
            reason: String,
            isFloorClamp: Bool,
            sourceEventId: String
        ) {
            self.eventId = eventId
            self.linkId = linkId
            self.deltaMg = deltaMg
            self.occurredAtMs = occurredAtMs
            self.reason = reason
            self.isFloorClamp = isFloorClamp
            self.sourceEventId = sourceEventId
        }
    }

    public struct ConvergencePlan: Equatable, Sendable {
        public let steps: [ConvergenceStep]
        public let finalBalanceMg: Int64
        public let warnings: [SyncWarningDto]

        public init(steps: [ConvergenceStep], finalBalanceMg: Int64, warnings: [SyncWarningDto]) {
            self.steps = steps
            self.finalBalanceMg = finalBalanceMg
            self.warnings = warnings
        }
    }

    // MARK: - Name & Date Normalization

    /// Normalizes a bean name: converts fullwidth ASCII to halfwidth, lowercases,
    /// and strips whitespace and common separators (`- _ · / • ・ – —`).
    public static func normalizeName(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        var out = ""
        out.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            if scalar.value == 0x3000 {
                continue
            }
            var mapped = scalar
            if scalar.value >= 0xFF01 && scalar.value <= 0xFF5E,
               let half = UnicodeScalar(scalar.value - 0xFEE0) {
                mapped = half
            }
            let ch = Character(mapped)
            if ch.isWhitespace {
                continue
            }
            switch mapped.value {
            case 0x002D, // -
                 0x005F, // _
                 0x00B7, // ·
                 0x002F, // /
                 0x2022, // •
                 0x30FB, // ・
                 0x2013, // –
                 0x2014: // —
                continue
            default:
                out.append(String(mapped).lowercased())
            }
        }
        return out
    }

    public static func parseIsoEpochDay(_ iso: String?) -> Int64? {
        guard let iso, !iso.isEmpty else { return nil }
        return BeanCalendarDay.parseISO(iso)
    }

    public static func absDaysBetweenIso(_ isoA: String?, _ isoB: String?) -> Int64? {
        guard let a = parseIsoEpochDay(isoA), let b = parseIsoEpochDay(isoB) else {
            return nil
        }
        return abs(a - b)
    }

    // MARK: - Flavor Delimiter Bridging ("、" <-> " · ")

    /// Splits flavor notes separated by `、`, `，`, `,`, `;`, `；`, `·`, `•`, `・`, or newlines.
    public static func splitFlavorNotes(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        var out: [String] = []
        var current = ""
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x3001, // 、
                 0xFF0C, // ，
                 0x002C, // ,
                 0x003B, // ;
                 0xFF1B, // ；
                 0x000A, // \n
                 0x000D, // \r
                 0x00B7, // ·
                 0x2022, // •
                 0x30FB: // ・
                let token = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !token.isEmpty { out.append(token) }
                current.removeAll(keepingCapacity: true)
            default:
                current.unicodeScalars.append(scalar)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { out.append(tail) }
        return out
    }

    /// Joins flavor notes for OpenHOYI (`" · "`), bounded cleanly within `maxChars` UTF-16 code units.
    public static func joinFlavorForOpenHoyi(
        _ notes: [String],
        maxChars: Int = BeanMetadataStore.maxFlavorChars
    ) -> String {
        guard !notes.isEmpty, maxChars > 0 else { return "" }
        var out = ""
        for item in notes {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if out.isEmpty {
                if trimmed.utf16.count > maxChars {
                    return truncateUTF16(trimmed, maxUnits: maxChars)
                }
                out = trimmed
            } else {
                if out.utf16.count + 3 + trimmed.utf16.count > maxChars {
                    break
                }
                out += " · " + trimmed
            }
        }
        return out
    }

    /// Joins flavor notes for BeanShelf (`"、"`).
    public static func joinFlavorForBeanShelf(_ notes: [String]) -> String {
        notes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "、")
    }

    // MARK: - 1:1 Auto-Claiming Existing Beans

    /// Matches unlinked BeanShelf `STOCK`/`CHILLED` beans to unlinked OpenHOYI batches 1:1.
    public static func matchExistingBeans(
        cellarBeans: [UnlinkedCellarBean],
        serverBeans: [ServerBeanSummary]
    ) -> [MatchPair] {
        guard !cellarBeans.isEmpty, !serverBeans.isEmpty else { return [] }
        var matched: [MatchPair] = []
        var claimedBatchIds = Set<String>()

        for cb in cellarBeans {
            guard !cb.externalBeanId.isEmpty,
                  SyncProtocol.isSyncEligibleNewCellarStatus(cb.status) else {
                continue
            }
            let normCellar = normalizeName(cb.name)
            guard !normCellar.isEmpty else { continue }
            let cellarRoastDay = parseIsoEpochDay(cb.roastDateIso)

            var best: ServerBeanSummary?
            var bestDayDiff = Int64.max
            var bestBalanceDiff = Int64.max

            for sb in serverBeans {
                guard !sb.localBatchId.isEmpty,
                      sb.linkId.isEmpty,
                      !claimedBatchIds.contains(sb.localBatchId),
                      normCellar == normalizeName(sb.name) else {
                    continue
                }

                let serverRoastDay = parseIsoEpochDay(sb.roastDateIso)
                let dayDiff: Int64
                if let cDay = cellarRoastDay, let sDay = serverRoastDay {
                    dayDiff = abs(cDay - sDay)
                    guard dayDiff <= 1 else { continue }
                } else if cellarRoastDay == nil && serverRoastDay == nil {
                    guard abs(cb.initialMg - sb.initialMg) <= initialWeightToleranceMg else { continue }
                    dayDiff = 0
                } else {
                    continue
                }

                let balanceDiff = abs(cb.balanceMg - sb.balanceMg)
                if isBetterCandidate(
                    candidate: sb,
                    candidateDayDiff: dayDiff,
                    candidateBalanceDiff: balanceDiff,
                    currentBest: best,
                    bestDayDiff: bestDayDiff,
                    bestBalanceDiff: bestBalanceDiff
                ) {
                    best = sb
                    bestDayDiff = dayDiff
                    bestBalanceDiff = balanceDiff
                }
            }

            if let best {
                claimedBatchIds.insert(best.localBatchId)
                matched.append(MatchPair(cellarBean: cb, serverBean: best, roastDayDiff: bestDayDiff))
            }
        }
        return matched
    }

    private static func isBetterCandidate(
        candidate: ServerBeanSummary,
        candidateDayDiff: Int64,
        candidateBalanceDiff: Int64,
        currentBest: ServerBeanSummary?,
        bestDayDiff: Int64,
        bestBalanceDiff: Int64
    ) -> Bool {
        guard let currentBest else { return true }
        if candidate.archived != currentBest.archived {
            return !candidate.archived
        }
        if candidateDayDiff != bestDayDiff {
            return candidateDayDiff < bestDayDiff
        }
        if candidateBalanceDiff != bestBalanceDiff {
            return candidateBalanceDiff < bestBalanceDiff
        }
        return candidate.localBatchId.utf16.lexicographicallyPrecedes(currentBest.localBatchId.utf16)
    }

    // MARK: - Field-Level LWW Merge

    /// Field-level Last-Write-Wins merge between OpenHOYI (`local`) and BeanShelf (`remote`).
    /// Ties prefer non-empty values; if both are non-empty, BeanShelf (`remote`) wins as archive primary source.
    public static func mergeBeanFieldsLww(
        local: BeanSnapshotDto,
        remote: BeanSnapshotDto
    ) -> BeanMergeResult {
        var out = local
        out.linkId = !remote.linkId.isEmpty ? remote.linkId : local.linkId
        if !remote.externalBeanId.isEmpty { out.externalBeanId = remote.externalBeanId }
        if !local.localBeanId.isEmpty { out.localBeanId = local.localBeanId }
        if !local.localBatchId.isEmpty { out.localBatchId = local.localBatchId }
        out.defaultCurveName = local.defaultCurveName
        out.lastGrind = local.lastGrind
        out.openedOnIso = local.openedOnIso
        out.initialMg = local.initialMg > 0 ? local.initialMg : remote.initialMg
        out.balanceMg = local.balanceMg

        var merger = FieldLwwMerger(lTs: local.fieldUpdatedAtMs, rTs: remote.fieldUpdatedAtMs)
        out.name = merger.mergeString("name", local.name, remote.name)
        out.roaster = merger.mergeString("roaster", local.roaster, remote.roaster)
        out.country = merger.mergeString("country", local.country, remote.country)
        out.region = merger.mergeString("region", local.region, remote.region)
        out.farm = merger.mergeString("farm", local.farm, remote.farm)
        out.process = merger.mergeString("process", local.process, remote.process)
        out.variety = merger.mergeString("variety", local.variety, remote.variety)
        out.altitude = merger.mergeString("altitude", local.altitude, remote.altitude)
        out.lotCode = merger.mergeString("lotCode", local.lotCode, remote.lotCode)
        out.roastLevel = merger.mergeString("roastLevel", local.roastLevel, remote.roastLevel)
        out.agtron = merger.mergeOptional("agtron", local.agtron, remote.agtron)

        if merger.choose(
            key: "roastDateIso",
            localPresent: !local.roastDateIso.isEmpty,
            remotePresent: !remote.roastDateIso.isEmpty,
            equal: local.roastDateIso == remote.roastDateIso
        ) > 0 {
            out.roastDateIso = remote.roastDateIso
            out.roastDateCleared = remote.roastDateCleared || remote.roastDateIso.isEmpty
        } else {
            out.roastDateIso = local.roastDateIso
            out.roastDateCleared = local.roastDateCleared
        }

        out.restDays = merger.mergeOptional("restDays", local.restDays, remote.restDays)
        out.peakDays = merger.mergeOptional("peakDays", local.peakDays, remote.peakDays)
        out.defaultDoseMg = merger.mergeOptional("defaultDoseMg", local.defaultDoseMg, remote.defaultDoseMg)
        out.priceCents = merger.mergeOptional("priceCents", local.priceCents, remote.priceCents)
        out.currency = merger.mergeString("currency", local.currency, remote.currency)
        if out.currency.isEmpty { out.currency = "CNY" }

        out.storageStatus = merger.mergeString("storageStatus", local.storageStatus, remote.storageStatus)
        if out.storageStatus.isEmpty { out.storageStatus = SyncProtocol.statusStock }
        let derivedArchived = SyncProtocol.isArchivedStorageStatus(out.storageStatus)
        if derivedArchived != local.archived { merger.localChanged = true }
        if derivedArchived != remote.archived { merger.remoteChanged = true }
        out.archived = derivedArchived

        out.brewStyle = merger.mergeString("brewStyle", local.brewStyle, remote.brewStyle)
        out.rating = merger.mergeOptional("rating", local.rating, remote.rating)
        out.pinned = merger.choose(
            key: "pinned",
            localPresent: local.pinned,
            remotePresent: remote.pinned,
            equal: local.pinned == remote.pinned
        ) > 0 ? remote.pinned : local.pinned

        out.flavorNotes = merger.choose(
            key: "flavorNotes",
            localPresent: !local.flavorNotes.isEmpty,
            remotePresent: !remote.flavorNotes.isEmpty,
            equal: local.flavorNotes == remote.flavorNotes
        ) > 0 ? remote.flavorNotes : local.flavorNotes

        out.brewNotes = merger.mergeString("brewNotes", local.brewNotes, remote.brewNotes)
        out.remark = merger.mergeString("remark", local.remark, remote.remark)
        out.fieldUpdatedAtMs = merger.mergedTs

        return BeanMergeResult(
            merged: out,
            localChanged: merger.localChanged,
            remoteChanged: merger.remoteChanged
        )
    }

    private struct FieldLwwMerger {
        let lTs: [String: Int64]
        let rTs: [String: Int64]
        var mergedTs: [String: Int64] = [:]
        var localChanged = false
        var remoteChanged = false

        mutating func mergeString(_ key: String, _ localVal: String, _ remoteVal: String) -> String {
            choose(
                key: key,
                localPresent: !localVal.isEmpty,
                remotePresent: !remoteVal.isEmpty,
                equal: localVal == remoteVal
            ) > 0 ? remoteVal : localVal
        }

        mutating func mergeOptional<T: Equatable>(_ key: String, _ localVal: T?, _ remoteVal: T?) -> T? {
            choose(
                key: key,
                localPresent: localVal != nil,
                remotePresent: remoteVal != nil,
                equal: localVal == remoteVal
            ) > 0 ? remoteVal : localVal
        }

        mutating func choose(key: String, localPresent: Bool, remotePresent: Bool, equal: Bool) -> Int {
            let lt = max(0, lTs[key] ?? 0)
            let rt = max(0, rTs[key] ?? 0)
            if equal {
                let latest = max(lt, rt)
                if latest > 0 { mergedTs[key] = latest }
                return -1
            }
            if rt > lt {
                mergedTs[key] = rt
                localChanged = true
                return 1
            }
            if lt > rt {
                mergedTs[key] = lt
                remoteChanged = true
                return -1
            }
            if remotePresent && !localPresent {
                if rt > 0 { mergedTs[key] = rt }
                localChanged = true
                return 1
            }
            if localPresent && !remotePresent {
                if lt > 0 { mergedTs[key] = lt }
                remoteChanged = true
                return -1
            }
            if rt > 0 { mergedTs[key] = rt }
            localChanged = true
            return 1
        }
    }

    // MARK: - Positive-First >= 0mg Floor Convergence Planner

    /// Plans ledger event application enforcing OpenHOYI's `balance >= 0mg` invariant:
    /// 1) Positive deltas first (`(occurredAtMs, eventId)` asc);
    /// 2) Negative deltas next (`(occurredAtMs, eventId)` asc);
    /// 3) Inserts deterministic `sync-floor-clamp:<eventId>` + `BALANCE_FLOOR_CLAMPED` warning
    ///    whenever a negative event would push balance below `0mg`.
    public static func planBalanceConvergence(
        initialBalanceMg: Int64,
        incomingEvents: [LedgerEventDto]
    ) -> ConvergencePlan {
        let filtered = incomingEvents.filter { $0.deltaMg != 0 && !$0.eventId.isEmpty }
        guard !filtered.isEmpty else {
            return ConvergencePlan(steps: [], finalBalanceMg: max(0, initialBalanceMg), warnings: [])
        }

        let sorted = filtered.sorted { a, b in
            let aPos = a.deltaMg > 0 ? 0 : 1
            let bPos = b.deltaMg > 0 ? 0 : 1
            if aPos != bPos { return aPos < bPos }
            if a.occurredAtMs != b.occurredAtMs { return a.occurredAtMs < b.occurredAtMs }
            return a.eventId.utf16.lexicographicallyPrecedes(b.eventId.utf16)
        }

        var steps: [ConvergenceStep] = []
        var warnings: [SyncWarningDto] = []
        var running = max(0, initialBalanceMg)

        for event in sorted {
            if event.deltaMg < 0 && running + event.deltaMg < 0 {
                let shortfall = -(running + event.deltaMg)
                let clampId = SyncProtocol.floorClampEventId(event.eventId)
                steps.append(ConvergenceStep(
                    eventId: clampId,
                    linkId: event.linkId,
                    deltaMg: shortfall,
                    occurredAtMs: event.occurredAtMs,
                    reason: "离线并发扣减保底对齐(0g)",
                    isFloorClamp: true,
                    sourceEventId: event.eventId
                ))
                running += shortfall
                let gramsStr = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(shortfall) / 1_000.0)
                warnings.append(SyncWarningDto(
                    code: SyncProtocol.warnBalanceFloorClamped,
                    linkId: event.linkId,
                    eventId: event.eventId,
                    message: "并发扣减保底对齐 +\(gramsStr)g -> 0g"
                ))
            }
            let reasonText: String
            if let r = event.reason, !r.isEmpty {
                reasonText = r
            } else {
                reasonText = "来自豆仓同步流水"
            }
            steps.append(ConvergenceStep(
                eventId: event.eventId,
                linkId: event.linkId,
                deltaMg: event.deltaMg,
                occurredAtMs: event.occurredAtMs,
                reason: reasonText,
                isFloorClamp: false,
                sourceEventId: event.eventId
            ))
            running += event.deltaMg
        }

        return ConvergencePlan(steps: steps, finalBalanceMg: running, warnings: warnings)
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
}
