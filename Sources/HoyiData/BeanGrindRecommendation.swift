import Foundation
import HoyiProtocol

/// Coarse brewing direction used to isolate espresso and pour-over grind histories.
public enum BrewDirection: String, Equatable, Hashable, Sendable {
    case espresso = "ESPRESSO"
    case filter = "FILTER"
}

/// Weighted grind recommendation computed on-the-fly from `BrewJournalStore` + `BeanMetadataStore`
/// with zero storage schema changes (ports upstream PR #385 with v0.10.0 advanced-curve alignment).
public struct BeanGrindRecommendation: Equatable, Hashable, Sendable {
    public enum Source: Equatable, Hashable, Sendable {
        case frequent(Int)
        case satisfied
        case recent
        case initialReference
    }

    public let displayText: String
    public let source: Source

    public init(displayText: String, source: Source) {
        self.displayText = displayText
        self.source = source
    }

    // MARK: - Algorithm Constants (PR #385 Parity)

    public static let recentWindowDays: Int = 14
    public static let recentWindowMs: Int64 = Int64(recentWindowDays) * 24 * 60 * 60 * 1_000
    public static let maxRecentWindowCups: Int = 8
    public static let minRecentWindowCups: Int = 3
    public static let fallbackWindowCups: Int = 6
    public static let recencyDecayBase: Double = 0.82
    public static let ratingFactorSatisfied: Double = 1.35
    public static let ratingFactorNeutral: Double = 1.0
    public static let ratingFactorUnsatisfied: Double = 0.25
    public static let scoreTieEpsilon: Double = 1e-9

    public struct EvaluationResult: Equatable, Hashable, Sendable {
        public let recommendation: BeanGrindRecommendation?
        public let latestNextAdjustment: String?

        public init(
            recommendation: BeanGrindRecommendation?,
            latestNextAdjustment: String?
        ) {
            self.recommendation = recommendation
            self.latestNextAdjustment = latestNextAdjustment
        }
    }

    // MARK: - Public Computation Entry Points

    /// Evaluates both the recommended grind and `latestNextAdjustment` for a single bean.
    public static func evaluate(
        beanId: String,
        brewStyleCode: String?,
        defaultCurveId: String?,
        metadataLastGrind: String?,
        journalEntries: [BrewJournalEntry],
        nowMs: Int64,
        sequenceCurveIds: Set<String> = [],
        customDocumentsById: [String: CustomCurveDocument] = [:],
        curveDirectionResolver: ((String?) -> BrewDirection?)? = nil
    ) -> EvaluationResult {
        let resolver: (String?) -> BrewDirection? = curveDirectionResolver ?? { curveId in
            defaultCurveDirection(
                curveId: curveId,
                sequenceCurveIds: sequenceCurveIds,
                customDocumentsById: customDocumentsById
            )
        }
        let targetDir = targetDirection(
            brewStyleCode: brewStyleCode,
            defaultCurveId: defaultCurveId,
            curveDirectionResolver: resolver
        )
        let beanEntries = validEntriesForBean(beanId: beanId, journalEntries: journalEntries)

        let recommendation = computeRecommendation(
            beanEntries: beanEntries,
            targetDir: targetDir,
            metadataLastGrind: metadataLastGrind,
            nowMs: nowMs,
            curveDirectionResolver: resolver
        )
        let nextAdjustment = computeLatestNextAdjustment(
            beanEntries: beanEntries,
            targetDir: targetDir,
            curveDirectionResolver: resolver
        )
        return EvaluationResult(
            recommendation: recommendation,
            latestNextAdjustment: nextAdjustment
        )
    }

    /// Computes only the recommended grind for a bean.
    public static func recommend(
        beanId: String,
        brewStyleCode: String?,
        defaultCurveId: String?,
        metadataLastGrind: String?,
        journalEntries: [BrewJournalEntry],
        nowMs: Int64,
        sequenceCurveIds: Set<String> = [],
        customDocumentsById: [String: CustomCurveDocument] = [:],
        curveDirectionResolver: ((String?) -> BrewDirection?)? = nil
    ) -> BeanGrindRecommendation? {
        evaluate(
            beanId: beanId,
            brewStyleCode: brewStyleCode,
            defaultCurveId: defaultCurveId,
            metadataLastGrind: metadataLastGrind,
            journalEntries: journalEntries,
            nowMs: nowMs,
            sequenceCurveIds: sequenceCurveIds,
            customDocumentsById: customDocumentsById,
            curveDirectionResolver: curveDirectionResolver
        ).recommendation
    }

    /// Extracts `latestNextAdjustment` strictly from the single newest style-scoped entry that
    /// carries any brew-note field (`grind`, `nextAdjustment`, `taste`, or `rating`).
    /// Returns `nil` when cleared on that newest entry — never revives older suggestions.
    public static func latestNextAdjustment(
        beanId: String,
        brewStyleCode: String?,
        defaultCurveId: String?,
        journalEntries: [BrewJournalEntry],
        sequenceCurveIds: Set<String> = [],
        customDocumentsById: [String: CustomCurveDocument] = [:],
        curveDirectionResolver: ((String?) -> BrewDirection?)? = nil
    ) -> String? {
        let resolver: (String?) -> BrewDirection? = curveDirectionResolver ?? { curveId in
            defaultCurveDirection(
                curveId: curveId,
                sequenceCurveIds: sequenceCurveIds,
                customDocumentsById: customDocumentsById
            )
        }
        let targetDir = targetDirection(
            brewStyleCode: brewStyleCode,
            defaultCurveId: defaultCurveId,
            curveDirectionResolver: resolver
        )
        let beanEntries = validEntriesForBean(beanId: beanId, journalEntries: journalEntries)
        return computeLatestNextAdjustment(
            beanEntries: beanEntries,
            targetDir: targetDir,
            curveDirectionResolver: resolver
        )
    }

    // MARK: - Direction Classification & Normalization Helpers

    /// Resolves target brew direction from `brewStyleCode` (`"ESP"` -> `.espresso`,
    /// `"HAND"` -> `.filter`), falling back to `curveDirectionResolver(defaultCurveId)` for
    /// `"OMNI"`, empty, or unknown codes.
    public static func targetDirection(
        brewStyleCode: String?,
        defaultCurveId: String?,
        curveDirectionResolver: (String?) -> BrewDirection?
    ) -> BrewDirection? {
        let cleaned = brewStyleCode?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased() ?? ""
        switch cleaned {
        case BeanMetadataStore.styleEsp:
            return .espresso
        case BeanMetadataStore.styleHand:
            return .filter
        default:
            return curveDirectionResolver(defaultCurveId)
        }
    }

    /// Default curve-ID to brew-direction mapping:
    /// - `adv-preset-*` and Schema 4 custom advanced curves -> `.espresso`
    /// - `seq-*` or IDs in `sequenceCurveIds` -> `.filter`
    /// - `factory-*`, `draft-*`, `manual`, `lever-auto` -> `.espresso`
    /// - anything else -> `nil`
    public static func defaultCurveDirection(
        curveId: String?,
        sequenceCurveIds: Set<String> = [],
        customDocumentsById: [String: CustomCurveDocument] = [:]
    ) -> BrewDirection? {
        guard let raw = curveId else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }

        // Explicitly classify built-in advanced presets and Schema 4 advanced curves as espresso.
        if AdvancedCurveProfile.isPresetId(clean) {
            return .espresso
        }
        if let doc = customDocumentsById[clean], doc.isAdvancedMode {
            return .espresso
        }
        if sequenceCurveIds.contains(clean) || clean.hasPrefix("seq-") {
            return .filter
        }
        if clean.hasPrefix("factory-")
            || clean.hasPrefix("draft-")
            || clean == ShotHistoryStore.manualCurveId
            || clean == ShotHistoryStore.leverAutoCurveId {
            return .espresso
        }
        return nil
    }

    /// Normalizes a raw grind text for bucket aggregation:
    /// 1. Trims leading/trailing whitespace (including fullwidth `\u{3000}`).
    /// 2. Collapses internal whitespace runs and fullwidth spaces into a single ASCII space
    ///    WITHOUT deleting spaces between tokens (`"22 格"` != `"22格"`).
    /// 3. Converts fullwidth ASCII `\u{FF01}...\u{FF5E}` to halfwidth (`scalar - 0xFEE0`).
    /// 4. Lowercases with locale-independent Unicode standard casing (ROOT).
    public static func normalizeKey(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        var hasContent = false

        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v == 0x3000 || scalar.properties.isWhitespace || v == 0x09 || v == 0x0A || v == 0x0D {
                if hasContent {
                    pendingSpace = true
                }
                continue
            }
            if pendingSpace {
                out.append(" ")
                pendingSpace = false
            }
            hasContent = true
            if (0xFF01...0xFF5E).contains(v), let half = UnicodeScalar(v - 0xFEE0) {
                out.append(half)
            } else {
                out.append(scalar)
            }
        }
        return String(out).lowercased()
    }

    public static func ratingFactor(for rating: Int?) -> Double {
        guard let rating else { return ratingFactorNeutral }
        if rating >= 4 { return ratingFactorSatisfied }
        if rating <= 2 { return ratingFactorUnsatisfied }
        return ratingFactorNeutral
    }

    // MARK: - Private Implementation

    private struct Bucket {
        let key: String
        let displayText: String
        let mostRecentIndex: Int
        let latestRating: Int?
        var count: Int
        var totalScore: Double
    }

    private static func validEntriesForBean(
        beanId: String,
        journalEntries: [BrewJournalEntry]
    ) -> [BrewJournalEntry] {
        let cleanBeanId = beanId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanBeanId.isEmpty else { return [] }
        return journalEntries
            .filter { entry in
                entry.observation.status != .notStarted
                    && entry.notes.beanId?.trimmingCharacters(in: .whitespacesAndNewlines) == cleanBeanId
            }
            .sorted { lhs, rhs in
                if lhs.observation.startedAtMs != rhs.observation.startedAtMs {
                    return lhs.observation.startedAtMs > rhs.observation.startedAtMs
                }
                return lhs.observation.id.utf16.lexicographicallyPrecedes(rhs.observation.id.utf16)
            }
    }

    private static func computeRecommendation(
        beanEntries: [BrewJournalEntry],
        targetDir: BrewDirection?,
        metadataLastGrind: String?,
        nowMs: Int64,
        curveDirectionResolver: (String?) -> BrewDirection?
    ) -> BeanGrindRecommendation? {
        let allGrindEntries = beanEntries.filter { !normalizeKey($0.notes.grind).isEmpty }

        let grindCandidates: [BrewJournalEntry]
        if let targetDir {
            let scoped = allGrindEntries.filter { curveDirectionResolver($0.observation.curveId) == targetDir }
            grindCandidates = scoped.isEmpty ? allGrindEntries : scoped
        } else {
            grindCandidates = allGrindEntries
        }

        if !grindCandidates.isEmpty {
            let cutoffMs: Int64 = nowMs >= recentWindowMs ? (nowMs - recentWindowMs) : Int64.min
            let recent14d = Array(
                grindCandidates
                    .filter { $0.observation.startedAtMs >= cutoffMs }
                    .prefix(maxRecentWindowCups)
            )
            let windowEntries = recent14d.count >= minRecentWindowCups
                ? recent14d
                : Array(grindCandidates.prefix(fallbackWindowCups))

            var buckets: [String: Bucket] = [:]
            for (index, entry) in windowEntries.enumerated() {
                let key = normalizeKey(entry.notes.grind)
                guard !key.isEmpty else { continue }
                let display = entry.notes.grind.trimmingCharacters(in: .whitespacesAndNewlines)
                let weight = pow(recencyDecayBase, Double(index)) * ratingFactor(for: entry.notes.rating)
                if var existing = buckets[key] {
                    existing.count += 1
                    existing.totalScore += weight
                    buckets[key] = existing
                } else {
                    buckets[key] = Bucket(
                        key: key,
                        displayText: display,
                        mostRecentIndex: index,
                        latestRating: entry.notes.rating,
                        count: 1,
                        totalScore: weight
                    )
                }
            }

            if let winner = buckets.values.min(by: { lhs, rhs in
                let diff = lhs.totalScore - rhs.totalScore
                if abs(diff) <= scoreTieEpsilon {
                    return lhs.mostRecentIndex < rhs.mostRecentIndex
                }
                return lhs.totalScore > rhs.totalScore
            }) {
                let source: Source
                if winner.count >= 2 {
                    source = .frequent(winner.count)
                } else if let rating = winner.latestRating, rating >= 4 {
                    source = .satisfied
                } else {
                    source = .recent
                }
                return BeanGrindRecommendation(displayText: winner.displayText, source: source)
            }
        }

        if let rawInitial = metadataLastGrind {
            let trimmed = rawInitial.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !normalizeKey(trimmed).isEmpty {
                return BeanGrindRecommendation(displayText: trimmed, source: .initialReference)
            }
        }
        return nil
    }

    private static func computeLatestNextAdjustment(
        beanEntries: [BrewJournalEntry],
        targetDir: BrewDirection?,
        curveDirectionResolver: (String?) -> BrewDirection?
    ) -> String? {
        let annotated = beanEntries.filter { entry in
            !entry.notes.grind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !entry.notes.nextAdjustment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !entry.notes.taste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || entry.notes.rating != nil
        }
        guard !annotated.isEmpty else { return nil }

        let scoped: [BrewJournalEntry]
        if let targetDir {
            let matched = annotated.filter { curveDirectionResolver($0.observation.curveId) == targetDir }
            scoped = matched.isEmpty ? annotated : matched
        } else {
            scoped = annotated
        }

        guard let newest = scoped.first else { return nil }
        let cleaned = newest.notes.nextAdjustment.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
