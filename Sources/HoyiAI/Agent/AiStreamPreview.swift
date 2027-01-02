import Foundation

/// Live execution phase displayed inside `AiStreamProgressView`.
public enum AiStreamPhase: String, Equatable, Hashable, Sendable {
    case idle
    case compacting
    case thinking
    case answering
    case runningTool
    case retrying
    case completed
    case failed
}

/// Read-only progress entry for a single tool invocation during an active turn.
public struct AiToolStepPreview: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let toolName: String
    public let stepIndex: Int
    public var isFinished: Bool
    public var isError: Bool
    public var isGuarded: Bool

    public init(
        id: String,
        toolName: String,
        stepIndex: Int,
        isFinished: Bool = false,
        isError: Bool = false,
        isGuarded: Bool = false
    ) {
        self.id = id
        self.toolName = toolName
        self.stepIndex = stepIndex
        self.isFinished = isFinished
        self.isError = isError
        self.isGuarded = isGuarded
    }
}

/// In-memory redacted streaming snapshot updated incrementally during an active `AiChatEngine` turn.
///
/// `CustomStringConvertible` NEVER prints raw reasoning or answer text.
public struct AiStreamPreview: Equatable, Sendable, CustomStringConvertible {
    public var phase: AiStreamPhase
    public var reasoningText: String
    public var answerText: String
    public var toolSteps: [AiToolStepPreview]
    public var toolCallsUsed: Int
    public var maxToolCalls: Int?
    public var webSearchesUsed: Int
    public var maxWebSearches: Int?
    public var modelRequestsUsed: Int
    public var retryAttempt: Int?
    public var estimatedContextTokens: Int
    public var contextBudgetTokens: Int
    public var isCompacting: Bool
    public var startedAtMs: Int64

    public init(
        phase: AiStreamPhase = .idle,
        reasoningText: String = "",
        answerText: String = "",
        toolSteps: [AiToolStepPreview] = [],
        toolCallsUsed: Int = 0,
        maxToolCalls: Int? = nil,
        webSearchesUsed: Int = 0,
        maxWebSearches: Int? = nil,
        modelRequestsUsed: Int = 0,
        retryAttempt: Int? = nil,
        estimatedContextTokens: Int = 0,
        contextBudgetTokens: Int = AiContextPolicy.maxInputBudgetTokens,
        isCompacting: Bool = false,
        startedAtMs: Int64 = 0
    ) {
        self.phase = phase
        self.reasoningText = reasoningText
        self.answerText = answerText
        self.toolSteps = toolSteps
        self.toolCallsUsed = toolCallsUsed
        self.maxToolCalls = maxToolCalls
        self.webSearchesUsed = webSearchesUsed
        self.maxWebSearches = maxWebSearches
        self.modelRequestsUsed = modelRequestsUsed
        self.retryAttempt = retryAttempt
        self.estimatedContextTokens = estimatedContextTokens
        self.contextBudgetTokens = contextBudgetTokens
        self.isCompacting = isCompacting
        self.startedAtMs = startedAtMs
    }

    public mutating func appendReasoning(_ delta: String) {
        guard !delta.isEmpty else { return }
        if reasoningText.utf16.count < AiChatPolicy.maxVisibleAnswerChars {
            let remaining = AiChatPolicy.maxVisibleAnswerChars - reasoningText.utf16.count
            reasoningText.append(Self.prefixUTF16(delta, maxUnits: remaining))
        }
        if phase == .idle || phase == .compacting || phase == .runningTool {
            phase = .thinking
        }
    }

    public mutating func appendAnswer(_ delta: String) {
        guard !delta.isEmpty else { return }
        if answerText.utf16.count < AiChatPolicy.maxVisibleAnswerChars {
            let remaining = AiChatPolicy.maxVisibleAnswerChars - answerText.utf16.count
            answerText.append(Self.prefixUTF16(delta, maxUnits: remaining))
        }
        phase = .answering
    }

    public var description: String {
        let toolsDesc = maxToolCalls.map { "\(toolCallsUsed)/\($0)" } ?? "\(toolCallsUsed)"
        return "AiStreamPreview(phase=\(phase.rawValue), reasoningChars=\(reasoningText.count), answerChars=\(answerText.count), tools=\(toolsDesc), requests=\(modelRequestsUsed))"
    }

    private static func prefixUTF16(_ value: String, maxUnits: Int) -> String {
        guard maxUnits > 0 else { return "" }
        guard value.utf16.count > maxUnits else { return value }
        var out = ""
        var used = 0
        for scalar in value.unicodeScalars {
            let cost = scalar.utf16.count
            if used + cost > maxUnits { break }
            out.unicodeScalars.append(scalar)
            used += cost
        }
        return out
    }
}
