import Foundation
import HoyiData

/// One-shot handoff ticket binding a post-shot "AI 深入分析本杯" entry strictly to one exact `completionShotId`.
public struct CompletionShotReviewTicket: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let ticketId: String
    public let completionShotId: String
    public let issuedKeyRevision: UInt64
    public let issuedAtMs: Int64

    public init(
        ticketId: String = UUID().uuidString.lowercased(),
        completionShotId: String,
        issuedKeyRevision: UInt64,
        issuedAtMs: Int64
    ) {
        self.ticketId = ticketId
        self.completionShotId = completionShotId
        self.issuedKeyRevision = issuedKeyRevision
        self.issuedAtMs = issuedAtMs
    }

    public var description: String {
        "CompletionShotReviewTicket(ticket=\(ticketId.prefix(8)), hasShot=true)"
    }
}

/// Process-local one-shot ticket store for post-extraction deep-analysis handoff.
///
/// Guarantees:
/// - Strictly bound to an exact validated `completionShotId`.
/// - Consumed at most once (`consume(...)` atomically clears the ticket).
/// - Mismatched `shotId` or stale `keyRevision` NEVER consumes or substitutes another shot.
/// - `invalidate()` immediately clears any outstanding ticket on profile/key mutation or backup restore.
public actor CompletionShotReview {
    private let nowMs: @Sendable () -> Int64
    private var activeTicket: CompletionShotReviewTicket?

    public init(nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }) {
        self.nowMs = nowMs
    }

    /// Issues a fresh one-shot ticket replacing any previous unconsumed ticket.
    @discardableResult
    public func issue(
        completionShotId: String,
        keyRevision: UInt64 = 0
    ) -> CompletionShotReviewTicket? {
        guard ExtractionSamplesProjection.isValidShotId(completionShotId) else {
            return nil
        }
        let ticket = CompletionShotReviewTicket(
            completionShotId: completionShotId,
            issuedKeyRevision: keyRevision,
            issuedAtMs: max(0, nowMs())
        )
        activeTicket = ticket
        return ticket
    }

    public func peek() -> CompletionShotReviewTicket? {
        activeTicket
    }

    /// Atomically consumes the ticket ONLY when `completionShotId` matches verbatim
    /// (plus optional `ticketId` and `currentKeyRevision` match).
    @discardableResult
    public func consume(
        completionShotId: String,
        ticketId: String? = nil,
        currentKeyRevision: UInt64? = nil
    ) -> CompletionShotReviewTicket? {
        guard let current = activeTicket,
              current.completionShotId == completionShotId else {
            return nil
        }
        if let ticketId, current.ticketId != ticketId {
            return nil
        }
        if let currentKeyRevision, current.issuedKeyRevision != currentKeyRevision {
            activeTicket = nil
            return nil
        }
        activeTicket = nil
        return current
    }

    /// Immediately invalidates any pending one-shot ticket (called on key/profile change & backup restore).
    public func invalidate() {
        activeTicket = nil
    }
}
