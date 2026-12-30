import Foundation
import HoyiData

/// Rating filter facet aligned with BrewJournal's 3-tier quick ratings (`1` / `3` / `5`),
/// plus `.unrated` (`nil`) and `.all` (which also preserves legacy synced `2` / `4` ratings).
public enum ShotRatingFilter: String, CaseIterable, Equatable, Hashable, Sendable {
    case all
    case liked
    case neutral
    case disliked
    case unrated

    public func matches(_ rating: Int?) -> Bool {
        switch self {
        case .all:
            return true
        case .liked:
            return rating == 5
        case .neutral:
            return rating == 3
        case .disliked:
            return rating == 1
        case .unrated:
            return rating == nil
        }
    }
}

/// Multi-dimensional filter criteria for History search and facet filtering.
/// Designed to compose orthogonally after M5d empty-record filtering.
public struct ShotHistoryFilterCriteria: Equatable, Sendable {
    public var query: String
    public var beanId: String?
    public var curveId: String?
    public var rating: ShotRatingFilter
    public var onlyWithNotesOrAiReview: Bool

    public init(
        query: String = "",
        beanId: String? = nil,
        curveId: String? = nil,
        rating: ShotRatingFilter = .all,
        onlyWithNotesOrAiReview: Bool = false
    ) {
        self.query = query
        self.beanId = beanId
        self.curveId = curveId
        self.rating = rating
        self.onlyWithNotesOrAiReview = onlyWithNotesOrAiReview
    }

    public var isActive: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(beanId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || !(curveId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || rating != .all
            || onlyWithNotesOrAiReview
    }
}

/// Lightweight adapter joining a persisted `ShotHistoryEntry` with journal notes,
/// bean metadata, and AI shot-review state for deterministic filtering and Studio metrics.
public struct ShotHistoryFilterItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let curveId: String
    public let curveName: String
    public let beanId: String?
    public let beanName: String?
    public let roaster: String?
    public let notesText: String
    public let rating: Int?
    public let hasAiReview: Bool
    public let status: ShotStatus
    public let elapsedMs: Int64?
    /// Confirmed or estimated net beverage weight in grams when available; `nil` if unavailable.
    public let yieldGrams: Double?
    /// Raw end-of-shot scale reading in grams (may include cup mass).
    public let rawScaleGrams: Double?

    public init(
        id: String,
        curveId: String,
        curveName: String,
        beanId: String? = nil,
        beanName: String? = nil,
        roaster: String? = nil,
        notesText: String = "",
        rating: Int? = nil,
        hasAiReview: Bool = false,
        status: ShotStatus = .ended,
        elapsedMs: Int64? = nil,
        yieldGrams: Double? = nil,
        rawScaleGrams: Double? = nil
    ) {
        self.id = id
        self.curveId = curveId
        self.curveName = curveName
        self.beanId = beanId
        self.beanName = beanName
        self.roaster = roaster
        self.notesText = notesText
        self.rating = rating
        self.hasAiReview = hasAiReview
        self.status = status
        self.elapsedMs = elapsedMs
        self.yieldGrams = yieldGrams
        self.rawScaleGrams = rawScaleGrams
    }

    public var hasNotesOrAiReview: Bool {
        !notesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasAiReview
    }
}

/// Compact Studio summary metrics aggregated over a matched slice of history items.
public struct ShotHistorySummaryMetrics: Equatable, Sendable {
    public let totalMatched: Int
    public let averageDurationSeconds: Double?
    public let averageYieldGrams: Double?
    public let usesRawScaleFallback: Bool
    public let likedCount: Int
    public let neutralCount: Int
    public let dislikedCount: Int

    public init(
        totalMatched: Int,
        averageDurationSeconds: Double?,
        averageYieldGrams: Double?,
        usesRawScaleFallback: Bool,
        likedCount: Int,
        neutralCount: Int,
        dislikedCount: Int
    ) {
        self.totalMatched = totalMatched
        self.averageDurationSeconds = averageDurationSeconds
        self.averageYieldGrams = averageYieldGrams
        self.usesRawScaleFallback = usesRawScaleFallback
        self.likedCount = likedCount
        self.neutralCount = neutralCount
        self.dislikedCount = dislikedCount
    }
}

/// Pure, deterministic search, multi-dimensional filter, facet, and summary engine for History.
public enum ShotHistoryFilterEngine {
    /// Filters `items` in-order using case-insensitive trimmed substring search across
    /// `curveName`, `beanName`, `roaster`, and `notesText`, exact `beanId`/`curveId` matching,
    /// rating matching, and notes-or-AI-review filtering.
    public static func filter(
        _ items: [ShotHistoryFilterItem],
        criteria: ShotHistoryFilterCriteria
    ) -> [ShotHistoryFilterItem] {
        guard criteria.isActive else { return items }

        let trimmedQuery = criteria.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetBeanId: String? = criteria.beanId.flatMap { raw in
            raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : raw
        }
        let targetCurveId: String? = criteria.curveId.flatMap { raw in
            raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : raw
        }

        return items.filter { item in
            if let targetBeanId, item.beanId != targetBeanId {
                return false
            }
            if let targetCurveId, item.curveId != targetCurveId {
                return false
            }
            if !criteria.rating.matches(item.rating) {
                return false
            }
            if criteria.onlyWithNotesOrAiReview && !item.hasNotesOrAiReview {
                return false
            }
            if !trimmedQuery.isEmpty {
                let matched = item.curveName.localizedCaseInsensitiveContains(trimmedQuery)
                    || (item.beanName?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
                    || (item.roaster?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
                    || item.notesText.localizedCaseInsensitiveContains(trimmedQuery)
                if !matched {
                    return false
                }
            }
            return true
        }
    }

    /// Computes Studio summary metrics over `items`:
    /// - `averageDurationSeconds` averages matched `.ended` shots with `elapsedMs > 0`.
    /// - `averageYieldGrams` averages matched `.ended` shots with positive finite net beverage `yieldGrams`
    ///   when present (`usesRawScaleFallback == false`), otherwise falls back to positive finite
    ///   `rawScaleGrams` (`usesRawScaleFallback == true`) so net liquid mass is never mixed with raw cup+liquid scale readings.
    public static func summarize(_ items: [ShotHistoryFilterItem]) -> ShotHistorySummaryMetrics {
        guard !items.isEmpty else {
            return ShotHistorySummaryMetrics(
                totalMatched: 0,
                averageDurationSeconds: nil,
                averageYieldGrams: nil,
                usesRawScaleFallback: false,
                likedCount: 0,
                neutralCount: 0,
                dislikedCount: 0
            )
        }

        var durationSumMs = 0.0
        var durationCount = 0

        var netYieldSum = 0.0
        var netYieldCount = 0
        var rawScaleSum = 0.0
        var rawScaleCount = 0

        var likedCount = 0
        var neutralCount = 0
        var dislikedCount = 0

        for item in items {
            switch item.rating {
            case 5?:
                likedCount += 1
            case 3?:
                neutralCount += 1
            case 1?:
                dislikedCount += 1
            default:
                break
            }

            guard item.status == .ended else { continue }

            if let ms = item.elapsedMs, ms > 0 {
                durationSumMs += Double(ms)
                durationCount += 1
            }

            if let net = item.yieldGrams, net.isFinite, net > 0 {
                netYieldSum += net
                netYieldCount += 1
            }
            if let raw = item.rawScaleGrams, raw.isFinite, raw > 0 {
                rawScaleSum += raw
                rawScaleCount += 1
            }
        }

        let averageDurationSeconds: Double? = durationCount > 0
            ? durationSumMs / (Double(durationCount) * 1_000.0)
            : nil

        let averageYieldGrams: Double?
        let usesRawScaleFallback: Bool
        if netYieldCount > 0 {
            averageYieldGrams = netYieldSum / Double(netYieldCount)
            usesRawScaleFallback = false
        } else if rawScaleCount > 0 {
            averageYieldGrams = rawScaleSum / Double(rawScaleCount)
            usesRawScaleFallback = true
        } else {
            averageYieldGrams = nil
            usesRawScaleFallback = false
        }

        return ShotHistorySummaryMetrics(
            totalMatched: items.count,
            averageDurationSeconds: averageDurationSeconds,
            averageYieldGrams: averageYieldGrams,
            usesRawScaleFallback: usesRawScaleFallback,
            likedCount: likedCount,
            neutralCount: neutralCount,
            dislikedCount: dislikedCount
        )
    }

    /// Returns distinct linked beans sorted by descending shot count, then ascending name, then ascending id.
    public static func distinctBeans(
        _ items: [ShotHistoryFilterItem]
    ) -> [(id: String, name: String, count: Int)] {
        var counts: [String: Int] = [:]
        var names: [String: String] = [:]

        for item in items {
            guard let id = item.beanId,
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            counts[id, default: 0] += 1
            if names[id] == nil,
               let candidate = item.beanName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !candidate.isEmpty {
                names[id] = candidate
            }
        }

        return counts.map { (id: $0.key, name: names[$0.key] ?? $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                return lhs.id < rhs.id
            }
    }

    /// Returns distinct curves sorted by descending shot count, then ascending name, then ascending id.
    public static func distinctCurves(
        _ items: [ShotHistoryFilterItem]
    ) -> [(id: String, name: String, count: Int)] {
        var counts: [String: Int] = [:]
        var names: [String: String] = [:]

        for item in items {
            guard !item.curveId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            counts[item.curveId, default: 0] += 1
            if names[item.curveId] == nil {
                let candidate = item.curveName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty {
                    names[item.curveId] = candidate
                }
            }
        }

        return counts.map { (id: $0.key, name: names[$0.key] ?? $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                return lhs.id < rhs.id
            }
    }
}
