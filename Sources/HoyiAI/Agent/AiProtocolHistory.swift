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

/// Category of a human-viewable attachment preview persisted on `AiTranscriptMessage`.
public enum AiTranscriptAttachmentKind: String, Codable, Equatable, Hashable, Sendable {
    case shotContactSheet = "shot_contact_sheet"
    case shotDetailFrame = "shot_detail_frame"
    case userPhoto = "user_photo"
}

/// Lightweight metadata reference for a human-viewable image or video keyframe preview attached
/// to a user transcript turn. During cross-device `PortableAiSessionSync`, source-device `vaultKey`
/// is cleared and EXIF-stripped bounded JPEG previews are materialized under `ai/synced_previews/<id>.jpg`.
public struct AiTranscriptAttachmentRef: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let kind: AiTranscriptAttachmentKind
    public let title: String
    public let shotId: String?
    public let vaultKey: String?
    public let relativeMediaPath: String?
    public let timelineCalibrated: Bool?
    public let shotElapsedMs: Int64?

    public init(
        id: String = UUID().uuidString.lowercased(),
        kind: AiTranscriptAttachmentKind,
        title: String,
        shotId: String? = nil,
        vaultKey: String? = nil,
        relativeMediaPath: String? = nil,
        timelineCalibrated: Bool? = nil,
        shotElapsedMs: Int64? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.shotId = shotId
        self.vaultKey = vaultKey
        self.relativeMediaPath = relativeMediaPath
        self.timelineCalibrated = timelineCalibrated
        self.shotElapsedMs = shotElapsedMs
    }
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
    public let attachmentPreviews: [AiTranscriptAttachmentRef]

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case text
        case reasoningSummary
        case isPartial
        case createdAtMs
        case attachmentCount
        case toolCallCount
        case curveCardIds
        case actionCardPayloads
        case attachmentPreviews
    }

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
        actionCardPayloads: [String] = [],
        attachmentPreviews: [AiTranscriptAttachmentRef] = []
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
        self.attachmentPreviews = attachmentPreviews
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.role = try container.decode(AiTranscriptRole.self, forKey: .role)
        self.text = try container.decode(String.self, forKey: .text)
        self.reasoningSummary = try container.decodeIfPresent(String.self, forKey: .reasoningSummary)
        self.isPartial = try container.decode(Bool.self, forKey: .isPartial)
        self.createdAtMs = max(0, try container.decode(Int64.self, forKey: .createdAtMs))
        self.attachmentCount = max(0, try container.decode(Int.self, forKey: .attachmentCount))
        self.toolCallCount = max(0, try container.decode(Int.self, forKey: .toolCallCount))
        self.curveCardIds = try container.decodeIfPresent([String].self, forKey: .curveCardIds) ?? []
        self.actionCardPayloads = try container.decodeIfPresent([String].self, forKey: .actionCardPayloads) ?? []
        self.attachmentPreviews = try container.decodeIfPresent([AiTranscriptAttachmentRef].self, forKey: .attachmentPreviews) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(role, forKey: .role)
        try container.encode(text, forKey: .text)
        try container.encodeIfPresent(reasoningSummary, forKey: .reasoningSummary)
        try container.encode(isPartial, forKey: .isPartial)
        try container.encode(createdAtMs, forKey: .createdAtMs)
        try container.encode(attachmentCount, forKey: .attachmentCount)
        try container.encode(toolCallCount, forKey: .toolCallCount)
        try container.encode(curveCardIds, forKey: .curveCardIds)
        try container.encode(actionCardPayloads, forKey: .actionCardPayloads)
        if !attachmentPreviews.isEmpty {
            try container.encode(attachmentPreviews, forKey: .attachmentPreviews)
        }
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
