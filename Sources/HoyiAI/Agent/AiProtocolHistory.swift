import Foundation

/// Three-state representation of assistant `reasoning_content` for multi-turn protocol fidelity:
/// - `.absent` (`nil`): reasoning omitted / non-thinking turn
/// - `.empty` (`""`): thinking active with empty reasoning text
/// - `.present(String)`: non-empty reasoning content preserved across tool/multi-turn exchanges
public enum AiReasoningContentState: Equatable, Hashable, Sendable {
    case absent
    case empty
    case present(String)

    public init(_ raw: String?) {
        guard let raw else {
            self = .absent
            return
        }
        self = raw.isEmpty ? .empty : .present(raw)
    }

    public var rawValue: String? {
        switch self {
        case .absent: return nil
        case .empty: return ""
        case .present(let text): return text
        }
    }
}

public extension AiCanonicalMessage {
    var reasoningContentState: AiReasoningContentState {
        AiReasoningContentState(reasoningContent)
    }
}

/// Bounded canonical protocol message history (`<= 3 MiB` UTF-8, `<= 32,768` messages) preserving:
/// - DeepSeek 3-state `reasoningContent` (`nil` / `""` / non-empty)
/// - Anthropic thinking `reasoningSignature`
/// - Google Gemini `thoughtSignature` (both message-level and `AiToolCall.thoughtSignature`)
///
/// Always prints redacted counts/bytes via `CustomStringConvertible` — never logs prompt or reply text.
public struct AiProtocolHistory: Codable, Equatable, Sendable, CustomStringConvertible {
    public static let maxEncodedBytes = AiChatPolicy.maxProtocolHistoryBytes
    public static let maxMessages = AiChatPolicy.maxProtocolHistoryMessages

    public private(set) var messages: [AiCanonicalMessage]
    public private(set) var summaryCheckpoint: String?
    public private(set) var lastReportedInputTokens: Int
    public private(set) var lastReportedOutputTokens: Int
    public private(set) var compactedCount: Int

    public init(
        messages: [AiCanonicalMessage] = [],
        summaryCheckpoint: String? = nil,
        lastReportedInputTokens: Int = 0,
        lastReportedOutputTokens: Int = 0,
        compactedCount: Int = 0
    ) throws {
        self.messages = messages
        self.summaryCheckpoint = summaryCheckpoint
        self.lastReportedInputTokens = max(0, lastReportedInputTokens)
        self.lastReportedOutputTokens = max(0, lastReportedOutputTokens)
        self.compactedCount = max(0, compactedCount)
        try validateBounds()
    }

    public static func empty() -> AiProtocolHistory {
        // Empty history is guaranteed within 3 MiB / 32,768 limits.
        try! AiProtocolHistory()
    }

    public var messageCount: Int {
        messages.count
    }

    public var inlineImageBytes: Int {
        messages.reduce(0) { partial, msg in
            partial + msg.images.reduce(0) { $0 + $1.estimatedDecodedBytes }
        }
    }

    public func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            return try encoder.encode(self)
        } catch {
            throw AiFailure(kind: .storage)
        }
    }

    public func encodedByteCount() -> Int {
        (try? encodedData().count) ?? Int.max
    }

    public var isWithinBounds: Bool {
        messages.count <= Self.maxMessages && encodedByteCount() <= Self.maxEncodedBytes
    }

    public func validateBounds() throws {
        guard messages.count <= Self.maxMessages else {
            throw AiFailure(kind: .requestLimit)
        }
        let encoded = try encodedData()
        guard encoded.count <= Self.maxEncodedBytes else {
            throw AiFailure(kind: .requestLimit)
        }
    }

    public mutating func append(_ message: AiCanonicalMessage) throws {
        var next = self
        next.messages.append(message)
        try next.validateBounds()
        self = next
    }

    public mutating func append(contentsOf newMessages: [AiCanonicalMessage]) throws {
        guard !newMessages.isEmpty else { return }
        var next = self
        next.messages.append(contentsOf: newMessages)
        try next.validateBounds()
        self = next
    }

    public mutating func recordReportedUsage(_ usage: AiTokenUsage) {
        lastReportedInputTokens = max(0, usage.inputTokens)
        lastReportedOutputTokens = max(0, usage.outputTokens)
    }

    /// Returns a copy with ephemeral same-turn OpenAI Responses encrypted reasoning blobs stripped
    /// before durable persistence or cross-device portable sync.
    public func strippingEphemeralResponsesReasoning() throws -> AiProtocolHistory {
        let cleaned = messages.map { $0.strippingEphemeralResponsesReasoning() }
        return try AiProtocolHistory(
            messages: cleaned,
            summaryCheckpoint: summaryCheckpoint,
            lastReportedInputTokens: lastReportedInputTokens,
            lastReportedOutputTokens: lastReportedOutputTokens,
            compactedCount: compactedCount
        )
    }

    /// Produces a new bounded `AiProtocolHistory` anchored by a compacted summary checkpoint
    /// and the optional retained latest turn, resetting stale pre-compaction reported token counters.
    public func replacingWithCompaction(
        summary: String,
        retainedTail: [AiCanonicalMessage]
    ) throws -> AiProtocolHistory {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf16.count <= AiChatPolicy.maxCompactionSummaryChars else {
            throw AiFailure(kind: .compactFailed)
        }
        let anchorUser = AiCanonicalMessage(
            role: .user,
            text: AiPromptTemplates.wrapCompactionSummary(trimmed)
        )
        let anchorAssistant = AiCanonicalMessage(
            role: .assistant,
            text: "已了解以上历史对话摘要，将继续为您协助。"
        )
        let compactedMessages = [anchorUser, anchorAssistant] + retainedTail
        return try AiProtocolHistory(
            messages: compactedMessages,
            summaryCheckpoint: trimmed,
            lastReportedInputTokens: 0,
            lastReportedOutputTokens: 0,
            compactedCount: compactedCount + 1
        )
    }

    public var description: String {
        "AiProtocolHistory(messages=\(messages.count), bytes=\(encodedByteCount()), hasSummary=\(summaryCheckpoint != nil), compacted=\(compactedCount))"
    }
}

/// Persisted display-level transcript row role (kept intact even when protocol history compacts).
public enum AiTranscriptRole: String, Codable, Equatable, Hashable, Sendable {
    case user
    case assistant
    case compactionNotice
}

/// Persisted UI transcript row stored alongside `AiProtocolHistory` inside `AiSessionStore`.
public struct AiTranscriptMessage: Codable, Equatable, Hashable, Identifiable, Sendable, CustomStringConvertible {
    public let id: String
    public let role: AiTranscriptRole
    public let text: String
    public let reasoningSummary: String?
    public let isPartial: Bool
    public let createdAtMs: Int64
    public let attachmentCount: Int
    public let toolCallCount: Int
    public let curveCardIds: [String]
    public let actionCardPayloads: [String]

    public init(
        id: String = UUID().uuidString.lowercased(),
        role: AiTranscriptRole,
        text: String,
        reasoningSummary: String? = nil,
        isPartial: Bool = false,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000),
        attachmentCount: Int = 0,
        toolCallCount: Int = 0,
        curveCardIds: [String] = [],
        actionCardPayloads: [String] = []
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.reasoningSummary = reasoningSummary
        self.isPartial = isPartial
        self.createdAtMs = max(0, createdAtMs)
        self.attachmentCount = max(0, attachmentCount)
        self.toolCallCount = max(0, toolCallCount)
        self.curveCardIds = curveCardIds
        self.actionCardPayloads = actionCardPayloads
    }

    public var description: String {
        "AiTranscriptMessage(id=\(id), role=\(role.rawValue), chars=\(text.count), partial=\(isPartial), tools=\(toolCallCount))"
    }
}

/// Encrypted per-(profileId, modelId) session envelope serialized to `AiSessionStore`.
public struct AiChatSessionSnapshot: Codable, Equatable, Sendable, CustomStringConvertible {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public var profileId: String
    public var modelId: String
    public var protocolHistory: AiProtocolHistory
    public var transcript: [AiTranscriptMessage]
    public var updatedAtMs: Int64

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        profileId: String,
        modelId: String,
        protocolHistory: AiProtocolHistory = .empty(),
        transcript: [AiTranscriptMessage] = [],
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) {
        self.schemaVersion = schemaVersion
        self.profileId = profileId
        self.modelId = modelId
        self.protocolHistory = protocolHistory
        self.transcript = transcript
        self.updatedAtMs = max(0, updatedAtMs)
    }

    public var totalTranscriptChars: Int {
        transcript.reduce(0) { $0 + $1.text.utf16.count + ($1.reasoningSummary?.utf16.count ?? 0) }
    }

    public func validateTranscriptBounds() throws {
        guard transcript.count <= AiChatPolicy.maxTranscriptRows,
              totalTranscriptChars <= AiChatPolicy.maxTranscriptChars else {
            throw AiFailure(kind: .storage)
        }
        try protocolHistory.validateBounds()
    }

    public func encodedData() throws -> Data {
        try validateTranscriptBounds()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            return try encoder.encode(self)
        } catch {
            throw AiFailure(kind: .storage)
        }
    }

    public static func decode(from data: Data) throws -> AiChatSessionSnapshot {
        do {
            let decoded = try JSONDecoder().decode(AiChatSessionSnapshot.self, from: data)
            try decoded.validateTranscriptBounds()
            return decoded
        } catch let failure as AiFailure {
            throw failure
        } catch {
            throw AiFailure(kind: .storage)
        }
    }

    public var description: String {
        "AiChatSessionSnapshot(profile=\(profileId), model=\(modelId), rows=\(transcript.count), protoMessages=\(protocolHistory.messageCount))"
    }
}
