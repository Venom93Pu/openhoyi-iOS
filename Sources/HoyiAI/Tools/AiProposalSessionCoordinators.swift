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

/// Typed action proposal payload covering Bean v3, Curve Sequence, and Brew Review domains.
public enum AiTypedActionProposal: Equatable, Sendable {
    case bean(DomainBeanProposal)
    case sequence(DomainSequenceProposal)
    case brewReview(DomainBrewReviewProposal)

    public var domain: DomainActionCard.Domain {
        switch self {
        case .bean:
            return .bean
        case .sequence:
            return .sequence
        case .brewReview:
            return .brewReview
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

/// Session-scoped coordinator enforcing hard anti-spam and anti-ABA proposal bounds across all
/// four draft domains (Custom Curve + Bean / Sequence / Brew Review):
/// - `<= 1` curve proposal per turn and `<= 1` pending curve proposal at a time
/// - `<= 2` action proposals per turn, `<= 1` per action domain, and `<= 2` total pending action proposals
/// - Over-quota proposals yield `{"status":"requires_cancel","saved":false}`
/// - `cancelAll()` increments generation, clears pending proposals, and removes active `DomainEditorDraftTokens`
///   on profile/model switches, key mutations, new chats, and backup restores.
public actor AiProposalSessionCoordinators {
    public static let maxCurveProposalsPerTurn = 1
    public static let maxPendingCurves = 1
    public static let maxActionProposalsPerTurn = 2
    public static let maxPendingActions = 2
    public static let maxPendingPerActionDomain = 1

    private let draftTokens: DomainEditorDraftTokens
    private var generation: UInt64 = 1
    private var pendingCurve: AiPendingCurveProposal?
    private var pendingActions: [AiPendingActionProposal] = []
    private var turnCurveCount: Int = 0
    private var turnActionCount: Int = 0
    private var turnActionDomains: Set<DomainActionCard.Domain> = []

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

    /// Resets per-turn proposal counters at the start of a new user turn while preserving
    /// any still-unconfirmed pending proposals from earlier turns.
    public func beginTurn() {
        turnCurveCount = 0
        turnActionCount = 0
        turnActionDomains.removeAll()
    }

    public func canAcceptCurveProposal() -> Bool {
        pendingCurve == nil && turnCurveCount < Self.maxCurveProposalsPerTurn
    }

    public func canAcceptActionProposal(domain: DomainActionCard.Domain) -> Bool {
        guard pendingActions.count < Self.maxPendingActions,
              turnActionCount < Self.maxActionProposalsPerTurn,
              !turnActionDomains.contains(domain) else {
            return false
        }
        let existingInDomain = pendingActions.filter { $0.domain == domain }.count
        return existingInDomain < Self.maxPendingPerActionDomain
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
        guard domain == typedProposal.domain, canAcceptActionProposal(domain: domain) else {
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
        turnActionDomains.insert(domain)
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

    /// Cancels ALL pending proposals across all 4 domains, bumps generation so in-flight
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
        turnActionDomains.removeAll()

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
        }
    }
}
