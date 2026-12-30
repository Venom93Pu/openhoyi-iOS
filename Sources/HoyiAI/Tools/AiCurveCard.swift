import CryptoKit
import Foundation
import HoyiData

/// Display-only stage entry carried on `AiCurveRecommendationCard` for unified sparkline rendering.
public struct AiCurveCardStage: Codable, Equatable, Hashable, Sendable {
    public let controlMode: String
    public let target: Double?
    public let waterMl: Double

    public init(controlMode: String, target: Double?, waterMl: Double) {
        self.controlMode = controlMode
        self.target = target
        self.waterMl = waterMl
    }
}

/// Verified display-only curve recommendation card produced by `present_curve_cards`.
///
/// Strictly `writes: false` — tapping the card navigates to the extraction view without
/// starting extraction or writing to any device/store.
public struct AiCurveRecommendationCard: Codable, Equatable, Hashable, Identifiable, Sendable, CustomStringConvertible {
    public let id: String
    public let name: String
    public let origin: String
    public let temperatureC: Int
    public let targetWeightGrams: Double?
    public let stageCount: Int
    public let totalWaterLimitMl: Double?
    public let stages: [AiCurveCardStage]
    public let reason: String?
    public let fingerprint: String

    public init(
        id: String,
        name: String,
        origin: String,
        temperatureC: Int,
        targetWeightGrams: Double?,
        stageCount: Int,
        totalWaterLimitMl: Double?,
        stages: [AiCurveCardStage],
        reason: String?,
        fingerprint: String
    ) {
        self.id = id
        self.name = name
        self.origin = origin
        self.temperatureC = temperatureC
        self.targetWeightGrams = targetWeightGrams
        self.stageCount = stageCount
        self.totalWaterLimitMl = totalWaterLimitMl
        self.stages = stages
        self.reason = reason
        self.fingerprint = fingerprint
    }

    public var description: String {
        "AiCurveRecommendationCard(id=\(id), origin=\(origin), stages=\(stageCount))"
    }
}

/// Collects candidate curve summaries discovered via the `curves` read-only tool (`<= 100`)
/// and handles `present_curve_cards` (`<= 10`, `<= 12 KiB`, `writes: false`) with atomic
/// SHA-256 live fingerprint re-verification.
public actor AiCurveCardCollector {
    public static let maxCandidates = 100
    public static let maxPresentedCards = 10
    public static let maxArgumentBytes = 12 * 1_024
    public static let maxReasonChars = 200

    private struct CandidateEntry: Sendable {
        let summary: DomainReadOnlyQuery.CurveSummary
        let fingerprint: String
    }

    private var candidateOrder: [String] = []
    private var candidates: [String: CandidateEntry] = [:]
    private var presented: [AiCurveRecommendationCard] = []

    public init() {}

    /// Deterministic SHA-256 fingerprint over all visible & recipe attributes of a curve summary.
    public static func fingerprint(of summary: DomainReadOnlyQuery.CurveSummary) -> String {
        var payload: [String: Any] = [
            "id": summary.id,
            "name": summary.name,
            "origin": summary.origin,
            "temperatureC": summary.temperatureC,
            "targetWeightGrams": summary.targetWeightGrams ?? NSNull(),
            "stageCount": summary.stageCount,
        ]
        if let recipe = summary.recipe {
            payload["recipe"] = [
                "totalWaterLimitMl": recipe.totalWaterLimitMl,
                "waterLimitSource": recipe.waterLimitSource,
                "pressureLogic": recipe.pressureLogic ?? NSNull(),
                "variableFlowLogic": recipe.variableFlowLogic ?? NSNull(),
                "firstSegmentFlowMode": recipe.firstSegmentFlowMode ?? NSNull(),
                "preinfusionSeconds": recipe.preinfusionSeconds ?? NSNull(),
                "firstDurationSeconds": recipe.firstDurationSeconds ?? NSNull(),
                "weightCompensationGrams": recipe.weightCompensationGrams ?? NSNull(),
                "stages": recipe.stages.map { stage -> [String: Any] in
                    [
                        "controlMode": stage.controlMode,
                        "target": stage.target ?? NSNull(),
                        "waterMl": stage.waterMl,
                    ]
                },
            ] as [String: Any]
        }
        let data = (try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public func reset() {
        candidateOrder.removeAll()
        candidates.removeAll()
        presented.removeAll()
    }

    public func candidateCount() -> Int {
        candidates.count
    }

    public func currentPresentedCards() -> [AiCurveRecommendationCard] {
        presented
    }

    /// Registers curve summaries returned by the `curves` tool into the bounded (`<= 100`) candidate pool.
    public func recordCandidates(_ summaries: [DomainReadOnlyQuery.CurveSummary]) {
        for summary in summaries {
            let entry = CandidateEntry(
                summary: summary,
                fingerprint: Self.fingerprint(of: summary)
            )
            if candidates[summary.id] == nil {
                if candidateOrder.count >= Self.maxCandidates {
                    let evicted = candidateOrder.removeFirst()
                    candidates.removeValue(forKey: evicted)
                }
                candidateOrder.append(summary.id)
            }
            candidates[summary.id] = entry
        }
    }

    /// Validates `present_curve_cards` arguments and atomically replaces the presented card list
    /// ONLY if every requested curve exists in the candidate pool and matches its live fingerprint.
    /// Passing `{"cards": []}` atomically clears the displayed cards.
    public func present(
        argumentsJSON: String,
        verifyLiveSummary: @Sendable (String) async -> DomainReadOnlyQuery.CurveSummary?
    ) async -> String {
        guard argumentsJSON.utf8.count <= Self.maxArgumentBytes,
              let data = argumentsJSON.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = parsed as? [String: Any],
              Set(root.keys) == Set(["cards"]),
              let rawCards = root["cards"] as? [Any] else {
            return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
        }

        if rawCards.isEmpty {
            presented = []
            return Self.responseJSON(status: "presented", count: 0, curveIds: [])
        }

        guard rawCards.count <= Self.maxPresentedCards else {
            return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
        }

        struct RequestedCard {
            let curveId: String
            let reason: String?
            let candidate: CandidateEntry
        }

        var requested: [RequestedCard] = []
        requested.reserveCapacity(rawCards.count)
        var seenIds: Set<String> = []

        for item in rawCards {
            guard let obj = item as? [String: Any] else {
                return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
            }
            let allowedKeys: Set<String> = ["curveId", "reason"]
            guard Set(obj.keys).isSubset(of: allowedKeys),
                  let curveId = obj["curveId"] as? String,
                  !curveId.isEmpty,
                  seenIds.insert(curveId).inserted else {
                return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
            }

            let reason: String?
            if let rawReason = obj["reason"], !(rawReason is NSNull) {
                guard let str = rawReason as? String else {
                    return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
                }
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    reason = nil
                } else {
                    guard DomainProposalTextPolicy.isSafeSingleLine(trimmed, maxChars: Self.maxReasonChars) else {
                        return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
                    }
                    reason = trimmed
                }
            } else {
                reason = nil
            }

            // Must have been observed from `curves` in this turn (prevents hallucinated IDs).
            guard let candidate = candidates[curveId] else {
                return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
            }
            requested.append(RequestedCard(curveId: curveId, reason: reason, candidate: candidate))
        }

        // Re-verify EVERY candidate's live fingerprint before atomically replacing `presented`.
        var verifiedCards: [AiCurveRecommendationCard] = []
        verifiedCards.reserveCapacity(requested.count)
        for req in requested {
            guard let live = await verifyLiveSummary(req.curveId) else {
                return Self.responseJSON(status: "stale_candidate", count: presented.count, curveIds: presented.map(\.id))
            }
            let liveFingerprint = Self.fingerprint(of: live)
            guard liveFingerprint == req.candidate.fingerprint else {
                return Self.responseJSON(status: "stale_candidate", count: presented.count, curveIds: presented.map(\.id))
            }
            let stages = (live.recipe?.stages ?? []).map {
                AiCurveCardStage(controlMode: $0.controlMode, target: $0.target, waterMl: $0.waterMl)
            }
            verifiedCards.append(
                AiCurveRecommendationCard(
                    id: live.id,
                    name: live.name,
                    origin: live.origin,
                    temperatureC: live.temperatureC,
                    targetWeightGrams: live.targetWeightGrams,
                    stageCount: live.stageCount,
                    totalWaterLimitMl: live.recipe?.totalWaterLimitMl,
                    stages: stages,
                    reason: req.reason,
                    fingerprint: liveFingerprint
                )
            )
        }

        // Atomic replace only after 100% of cards verified.
        presented = verifiedCards
        return Self.responseJSON(status: "presented", count: verifiedCards.count, curveIds: verifiedCards.map(\.id))
    }

    private static func responseJSON(status: String, count: Int, curveIds: [String]) -> String {
        let obj: [String: Any] = [
            "status": status,
            "count": count,
            "curveIds": curveIds,
            "writes": false,
            "dataOnly": true,
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: obj,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ),
              let text = String(data: data, encoding: .utf8) else {
            return #"{"count":0,"curveIds":[],"dataOnly":true,"status":"unavailable","writes":false}"#
        }
        return text
    }
}
