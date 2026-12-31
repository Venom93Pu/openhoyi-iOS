import Foundation
import HoyiData

/// Pending custom-curve draft awaiting explicit user confirmation inside the native curve editor.
public struct AiPendingCurveProposal: Equatable, Identifiable, Sendable, CustomStringConvertible {
    public let id: String
    public let proposal: DomainCustomCurveProposal
    public let draftToken: String?
    public let createdAtMs: Int64

    public init(
        id: String = UUID().uuidString.lowercased(),
        proposal: DomainCustomCurveProposal,
        draftToken: String?,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) {
        self.id = id
        self.proposal = proposal
        self.draftToken = draftToken
        self.createdAtMs = createdAtMs
    }

    public var description: String {
        "AiPendingCurveProposal(id=\(id), op=\(proposal.operation.rawValue), hasToken=\(draftToken != nil))"
    }
}

/// Typed action proposal payload covering Bean v3/v4, Curve Sequence, Brew Review,
/// Curve metadata/deletion, and Home A-D preset slot domains.
public enum AiTypedActionProposal: Equatable, Sendable {
    case bean(DomainBeanProposal)
    case sequence(DomainSequenceProposal)
    case brewReview(DomainBrewReviewProposal)
    case stockAdjust(DomainStockAdjustProposal)
    case beanLifecycle(DomainBeanLifecycleProposal)
    case defaultBean(DomainDefaultBeanProposal)
    case beanPreparation(DomainBeanPreparationProposal)
    case shotCleanup(DomainShotCleanupProposal)
    case curveMeta(DomainCurveMetaProposal)
    case curveDelete(DomainCurveDeleteProposal)
    case presetSlot(DomainPresetSlotProposal)

    public var domain: DomainActionCard.Domain {
        switch self {
        case .bean, .stockAdjust, .beanLifecycle, .defaultBean, .beanPreparation:
            return .bean
        case .sequence:
            return .sequence
        case .brewReview, .shotCleanup:
            return .brewReview
        case .curveMeta, .curveDelete:
            return .curve
        case .presetSlot:
            return .presetSlot
        }
    }
}

/// Pending action draft awaiting explicit user confirmation inside its native editor.
public struct AiPendingActionProposal: Equatable, Identifiable, Sendable, CustomStringConvertible {
    public let id: String
    public let domain: DomainActionCard.Domain
    public let card: DomainActionCard
    public let typedProposal: AiTypedActionProposal
    public let draftToken: String?
    public let createdAtMs: Int64

    public init(
        id: String = UUID().uuidString.lowercased(),
        card: DomainActionCard,
        typedProposal: AiTypedActionProposal,
        draftToken: String?,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) {
        self.id = id
        self.domain = card.domain
        self.card = card
        self.typedProposal = typedProposal
        self.draftToken = draftToken
        self.createdAtMs = createdAtMs
    }

    public var description: String {
        "AiPendingActionProposal(id=\(id), domain=\(domain.rawValue), kind=\(card.kind.rawValue), hasToken=\(draftToken != nil))"
    }
}

/// Immutable UI snapshot of all currently pending proposals.
public struct AiProposalsSnapshot: Equatable, Sendable {
    public let pendingCurve: AiPendingCurveProposal?
    public let pendingActions: [AiPendingActionProposal]
    public let generation: UInt64

    public init(
        pendingCurve: AiPendingCurveProposal? = nil,
        pendingActions: [AiPendingActionProposal] = [],
        generation: UInt64 = 1
    ) {
        self.pendingCurve = pendingCurve
        self.pendingActions = pendingActions
        self.generation = generation
    }

    public var totalPendingCount: Int {
        (pendingCurve == nil ? 0 : 1) + pendingActions.count
    }
}

/// Session-scoped coordinator enforcing hard anti-spam, Read-Before-Mutate, and anti-ABA
/// proposal bounds across all draft and direct-apply action domains:
/// - `<= 1` curve draft proposal per turn and `<= 1` pending curve draft at a time
/// - `<= 6` action cards per turn (coexisting across domains, deduplicated by SHA-256 fingerprint)
/// - Same-turn Read-Before-Mutate allowlists (`seenBatchIds`, `seenBeanIds`, `seenShotIds`,
///   `seenCurveIds`, `seenSequenceIds`) reset on `beginTurn()` and `cancelAll()`
/// - Over-quota or duplicate-fingerprint proposals yield `{"status":"requires_cancel","saved":false,"error":...}`
/// - `cancelAll()` increments generation, clears pending proposals, and removes active `DomainEditorDraftTokens`
///   on profile/model switches, key mutations, new chats, and backup restores.
public actor AiProposalSessionCoordinators {
    public static let maxCurveProposalsPerTurn = 1
    public static let maxPendingCurves = 1
    public static let maxActionProposalsPerTurn = DomainActionCard.maxCardsPerTurn
    public static let maxPendingActions = DomainActionCard.maxCardsPerTurn

    public struct SeenIDsSnapshot: Equatable, Sendable {
        public let batchIds: Set<String>
        public let beanIds: Set<String>
        public let shotIds: Set<String>
        public let curveIds: Set<String>
        public let sequenceIds: Set<String>
    }

    private let draftTokens: DomainEditorDraftTokens
    private var generation: UInt64 = 1
    private var pendingCurve: AiPendingCurveProposal?
    private var pendingActions: [AiPendingActionProposal] = []
    private var turnCurveCount: Int = 0
    private var turnActionCount: Int = 0

    // Same-turn Read-Before-Mutate anti-hallucination allowlists.
    private var seenBatchIds: Set<String> = []
    private var seenBeanIds: Set<String> = []
    private var seenShotIds: Set<String> = []
    private var seenCurveIds: Set<String> = []
    private var seenSequenceIds: Set<String> = []

    public init(draftTokens: DomainEditorDraftTokens = .shared) {
        self.draftTokens = draftTokens
    }

    public func currentGeneration() -> UInt64 {
        generation
    }

    public func isGenerationCurrent(_ expected: UInt64) -> Bool {
        generation == expected
    }

    public func snapshot() -> AiProposalsSnapshot {
        AiProposalsSnapshot(
            pendingCurve: pendingCurve,
            pendingActions: pendingActions,
            generation: generation
        )
    }

    public func seenIDsSnapshot() -> SeenIDsSnapshot {
        SeenIDsSnapshot(
            batchIds: seenBatchIds,
            beanIds: seenBeanIds,
            shotIds: seenShotIds,
            curveIds: seenCurveIds,
            sequenceIds: seenSequenceIds
        )
    }

    public func recordSeenBatchIds<S: Sequence>(_ ids: S) where S.Element == String {
        for id in ids where !id.isEmpty { seenBatchIds.insert(id) }
    }

    public func recordSeenBeanIds<S: Sequence>(_ ids: S) where S.Element == String {
        for id in ids where !id.isEmpty { seenBeanIds.insert(id) }
    }

    public func recordSeenShotIds<S: Sequence>(_ ids: S) where S.Element == String {
        for id in ids where !id.isEmpty { seenShotIds.insert(id) }
    }

    public func recordSeenCurveIds<S: Sequence>(_ ids: S) where S.Element == String {
        for id in ids where !id.isEmpty { seenCurveIds.insert(id) }
    }

    public func recordSeenSequenceIds<S: Sequence>(_ ids: S) where S.Element == String {
        for id in ids where !id.isEmpty { seenSequenceIds.insert(id) }
    }

    public func hasSeenBatch(_ id: String) -> Bool { seenBatchIds.contains(id) }
    public func hasSeenBean(_ id: String) -> Bool { seenBeanIds.contains(id) }
    public func hasSeenShot(_ id: String) -> Bool { seenShotIds.contains(id) }
    public func hasSeenCurve(_ id: String) -> Bool { seenCurveIds.contains(id) }
    public func hasSeenSequence(_ id: String) -> Bool { seenSequenceIds.contains(id) }

    /// Resets per-turn proposal counters and Read-Before-Mutate allowlists at the start of a new
    /// user turn while preserving any still-unconfirmed pending proposals from earlier turns.
    public func beginTurn() {
        turnCurveCount = 0
        turnActionCount = 0
        seenBatchIds.removeAll()
        seenBeanIds.removeAll()
        seenShotIds.removeAll()
        seenCurveIds.removeAll()
        seenSequenceIds.removeAll()
    }

    public func canAcceptCurveProposal() -> Bool {
        pendingCurve == nil
            && turnCurveCount < Self.maxCurveProposalsPerTurn
            && pendingActions.count < Self.maxPendingActions
    }

    public func canAcceptActionProposal(domain _: DomainActionCard.Domain) -> Bool {
        canAcceptActionProposal(fingerprint: nil)
    }

    public func canAcceptActionProposal(fingerprint: String? = nil) -> Bool {
        let totalPending = pendingActions.count + (pendingCurve == nil ? 0 : 1)
        guard totalPending < Self.maxPendingActions,
              turnActionCount < Self.maxActionProposalsPerTurn else {
            return false
        }
        if let fingerprint, pendingActions.contains(where: { $0.card.fingerprint == fingerprint }) {
            return false
        }
        return true
    }

    public func hasPendingFingerprint(_ fingerprint: String) -> Bool {
        pendingActions.contains(where: { $0.card.fingerprint == fingerprint })
    }

    @discardableResult
    public func stageCurve(
        id: String = UUID().uuidString.lowercased(),
        _ proposal: DomainCustomCurveProposal,
        draftToken: String?,
        atMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) async -> AiPendingCurveProposal? {
        guard canAcceptCurveProposal() else {
            if let draftToken {
                await draftTokens.removeCurve(token: draftToken)
            }
            return nil
        }
        let item = AiPendingCurveProposal(
            id: id,
            proposal: proposal,
            draftToken: draftToken,
            createdAtMs: atMs
        )
        pendingCurve = item
        turnCurveCount += 1
        return item
    }

    @discardableResult
    public func stageAction(
        id: String = UUID().uuidString.lowercased(),
        card: DomainActionCard,
        typedProposal: AiTypedActionProposal,
        draftToken: String?,
        atMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) async -> AiPendingActionProposal? {
        let domain = card.domain
        guard domain == typedProposal.domain,
              canAcceptActionProposal(fingerprint: card.fingerprint) else {
            if let draftToken {
                await removeToken(draftToken, for: domain)
            }
            return nil
        }
        let item = AiPendingActionProposal(
            id: id,
            card: card,
            typedProposal: typedProposal,
            draftToken: draftToken,
            createdAtMs: atMs
        )
        pendingActions.append(item)
        turnActionCount += 1
        return item
    }

    public func markCurveCommitted(id: String) {
        if pendingCurve?.id == id {
            pendingCurve = nil
        }
    }

    public func markActionCommitted(id: String) {
        pendingActions.removeAll { $0.id == id }
    }

    public func cancelCurve() async {
        if let token = pendingCurve?.draftToken {
            await draftTokens.removeCurve(token: token)
        }
        pendingCurve = nil
    }

    public func cancelAction(domain: DomainActionCard.Domain) async {
        let matching = pendingActions.filter { $0.domain == domain }
        pendingActions.removeAll { $0.domain == domain }
        for item in matching {
            if let token = item.draftToken {
                await removeToken(token, for: item.domain)
            }
        }
    }

    public func cancelAction(id: String) async {
        let matching = pendingActions.filter { $0.id == id }
        pendingActions.removeAll { $0.id == id }
        for item in matching {
            if let token = item.draftToken {
                await removeToken(token, for: item.domain)
            }
        }
    }

    /// Cancels ALL pending proposals across all domains, bumps generation so in-flight
    /// `originCurrent` closures return `false`, and removes associated draft tokens.
    public func cancelAll() async {
        generation &+= 1

        let curveToken = pendingCurve?.draftToken
        let actionTokens = pendingActions.compactMap { item -> (DomainActionCard.Domain, String)? in
            guard let token = item.draftToken else { return nil }
            return (item.domain, token)
        }

        pendingCurve = nil
        pendingActions.removeAll()
        turnCurveCount = 0
        turnActionCount = 0
        seenBatchIds.removeAll()
        seenBeanIds.removeAll()
        seenShotIds.removeAll()
        seenCurveIds.removeAll()
        seenSequenceIds.removeAll()

        if let curveToken {
            await draftTokens.removeCurve(token: curveToken)
        }
        for (domain, token) in actionTokens {
            await removeToken(token, for: domain)
        }
    }

    private func removeToken(_ token: String, for domain: DomainActionCard.Domain) async {
        switch domain {
        case .bean:
            await draftTokens.removeBean(token: token)
        case .sequence:
            await draftTokens.removeSequence(token: token)
        case .brewReview:
            await draftTokens.removeReview(token: token)
        case .curve, .presetSlot:
            break
        }
    }
}
