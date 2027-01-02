import Foundation

/// Native OpenAI Responses API (`/v1/responses`) streaming SSE wire-protocol adapter.
///
/// Enforces:
/// - Strictly stateless requests (`store: false`) with `max_output_tokens`, optional `instructions`,
///   flat `tools` schema (no nested `"function"` wrapper), ordered `input` items (`input_text`,
///   `input_image`, `output_text`, `function_call`, `function_call_output`), and `reasoning.effort`
///   emitted ONLY when deep thinking is enabled (never sending `"effort": "none"`).
/// - Strict fail-closed SSE state machine (`OpenAIResponsesSseCollector`) requiring an explicit
///   `response.completed` or `response.incomplete` terminal event before EOF, zero tool execution on
///   `max_output_tokens` truncation (`AiPartialCompletion`), refusal detection, and bounded payload caps.
/// - Full transport security inheritance from `AiSafeTransport` (ephemeral session, zero redirects,
///   credential scrubbing, zero-byte non-400 error reads, closed-set HTTP 400 classification).
public struct OpenAIResponsesAdapter: AiProviderWireAdapter {
    public let protocolKind: AiProviderProtocol = .openAICompatible
    private let transport: AiSafeTransport

    public init(transport: AiSafeTransport) {
        self.transport = transport
    }

    public func buildURLRequest(for request: AiCanonicalTurnRequest) throws -> URLRequest {
        guard request.profile.protocolKind == .openAICompatible else {
            throw AiFailure(kind: .endpointBlocked)
        }
        try AiWireJSON.ensureVisionAllowed(for: request)
        let url = try AiEndpointPolicy.resolveResponsesURL(for: request.profile, modelIdOverride: request.modelId)

        var payload: [String: Any] = [
            "model": request.modelId,
            "stream": true,
            "store": false,
            "max_output_tokens": request.maxTokens,
            "input": try encodeInputItems(request.messages),
        ]

        if let systemPrompt = request.systemPrompt, !systemPrompt.isEmpty {
            payload["instructions"] = systemPrompt
        }

        if !request.tools.isEmpty {
            payload["tools"] = try encodeFlatTools(request.tools)
        }

        if request.thinkingEnabled && request.profile.capabilities.supportsReasoningEffort {
            let effort = request.reasoningEffort.openAIWireValue
            if effort != "none" {
                payload["reasoning"] = ["effort": effort]
                payload["include"] = ["reasoning.encrypted_content"]
            }
        }

        if request.expectJSONObject {
            payload["text"] = [
                "format": [
                    "type": "json_object",
                ],
            ]
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        urlRequest.httpBody = try AiWireJSON.encodeJSONObject(payload)
        return urlRequest
    }

    public func streamTurn(
        _ request: AiCanonicalTurnRequest,
        expectedRevision: UInt64,
        sendPermit: @escaping @Sendable () -> Bool,
        onEvent: @escaping @Sendable (AiStreamEvent) -> Void
    ) async throws -> AiCanonicalCompletion {
        let urlRequest = try buildURLRequest(for: request)
        let replayedReasoning = Self.countReplayedReasoningItems(in: request.messages)
        let collector = OpenAIResponsesSseCollector(
            maxResponseBytes: request.maxResponseBytes,
            onEvent: onEvent
        )

        try await transport.executeStream(
            baseRequest: urlRequest,
            profileId: request.profile.id,
            protocolKind: .openAICompatible,
            authStyle: .bearer,
            allowEmptyApiKey: request.profile.allowsEmptyApiKey,
            expectedRevision: expectedRevision,
            timeoutSeconds: request.timeoutSeconds,
            readTimeoutSeconds: request.readTimeoutSeconds,
            allowPreWriteRetry: request.allowPreWriteRetry,
            usedResponsesAPI: true,
            replayedReasoningCount: replayedReasoning,
            sendPermit: sendPermit
        ) { chunk in
            try collector.feed(chunk)
        }

        return try collector.finalize()
    }

    // MARK: - Request Encoding

    private func encodeInputItems(_ messages: [AiCanonicalMessage]) throws -> [[String: Any]] {
        var items: [[String: Any]] = []
        let lastUserIndex = messages.lastIndex(where: { $0.role == .user })

        for (msgIndex, msg) in messages.enumerated() {
            switch msg.role {
            case .user:
                var content: [[String: Any]] = []
                if !msg.text.isEmpty || msg.images.isEmpty {
                    content.append([
                        "type": "input_text",
                        "text": msg.text,
                    ])
                }
                for img in msg.images {
                    content.append([
                        "type": "input_image",
                        "image_url": "data:\(img.mimeType);base64,\(img.base64Data)",
                    ])
                }
                items.append([
                    "type": "message",
                    "role": "user",
                    "content": content,
                ])

            case .assistant:
                // Never serialize `reasoning_content` in OpenAI Responses API stateless history.
                // Within the active turn's tool-calling loop, replay verbatim encrypted `reasoning`
                // items right before their paired assistant output / `function_call` items.
                let hasFollowingItem = !msg.text.isEmpty || !msg.toolCalls.isEmpty
                if let lastUserIndex,
                   msgIndex > lastUserIndex,
                   hasFollowingItem,
                   let rawReasoningJSON = msg.responsesReasoningItemsJSON,
                   let reasoningItems = AiWireJSON.parseJSONArrayString(rawReasoningJSON) {
                    for rItem in reasoningItems {
                        guard (rItem["type"] as? String) == "reasoning",
                              let enc = rItem["encrypted_content"] as? String,
                              !enc.isEmpty else {
                            continue
                        }
                        items.append(rItem)
                    }
                }
                if !msg.text.isEmpty {
                    items.append([
                        "type": "message",
                        "role": "assistant",
                        "content": [
                            [
                                "type": "output_text",
                                "text": msg.text,
                            ],
                        ],
                    ])
                }
                for call in msg.toolCalls {
                    let callId = Self.nonEmpty(call.providerCallId) ?? call.id
                    items.append([
                        "type": "function_call",
                        "call_id": callId,
                        "name": call.name,
                        "arguments": call.argumentsJSON,
                    ])
                }

            case .tool:
                for res in msg.toolResults {
                    let callId = Self.nonEmpty(res.providerCallId) ?? res.toolCallId
                    items.append([
                        "type": "function_call_output",
                        "call_id": callId,
                        "output": res.contentJSON,
                    ])
                }
            }
        }

        return items
    }

    private func encodeFlatTools(_ tools: [AiCanonicalToolDeclaration]) throws -> [[String: Any]] {
        try tools.map { tool in
            guard let schema = AiWireJSON.parseJSONObjectString(tool.parametersJSONSchema) else {
                throw AiFailure(kind: .protocol)
            }
            return [
                "type": "function",
                "name": tool.name,
                "description": tool.description,
                "parameters": schema,
            ]
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func countReplayedReasoningItems(in messages: [AiCanonicalMessage]) -> Int {
        guard let lastUserIndex = messages.lastIndex(where: { $0.role == .user }) else { return 0 }
        var total = 0
        for (idx, msg) in messages.enumerated() where idx > lastUserIndex && msg.role == .assistant {
            guard !msg.text.isEmpty || !msg.toolCalls.isEmpty,
                  let raw = msg.responsesReasoningItemsJSON,
                  let list = AiWireJSON.parseJSONArrayString(raw) else {
                continue
            }
            total += list.filter {
                ($0["type"] as? String) == "reasoning" && nonEmpty($0["encrypted_content"] as? String) != nil
            }.count
        }
        return total
    }
}

/// Strict fail-closed SSE state machine for OpenAI Responses API (`/v1/responses`).
internal final class OpenAIResponsesSseCollector: @unchecked Sendable {
    private enum TerminalState {
        case none
        case completed
        case incomplete(reason: String?)
    }

    private struct ToolCallDraft {
        let order: Int
        var outputIndex: Int?
        var itemId: String?
        var callId: String = ""
        var name: String = ""
        var arguments: String = ""
        var accountedArgBytes: Int = 0
        var emittedDelta: Bool = false
    }

    private struct ReasoningItemDraft {
        let order: Int
        var outputIndex: Int?
        var itemId: String?
        var rawItem: [String: Any]
    }

    /// Cap retained encrypted reasoning replay payload per response so high-effort reasoning blobs
    /// cannot blow `AiProtocolHistory.maxEncodedBytes` (3 MiB) across multi-step tool turns.
    private static let maxEncryptedReasoningJSONBytes = 512 * 1024

    private let lock = NSLock()
    private let maxResponseBytes: Int
    private let onEvent: @Sendable (AiStreamEvent) -> Void

    private var reader: AiSseLineReader
    private var terminalState: TerminalState = .none
    private var sawDoneSentinel = false
    private var sawRefusal = false

    private var text = ""
    private var sawAnyTextDelta = false
    private var textDeltaItemIds: Set<String> = []
    private var textDoneFilledItemIds: Set<String> = []
    private var textDoneFilledPartKeys: Set<String> = []

    private var reasoning: String?
    private var sawAnyReasoningDelta = false

    private var accumulatedBytes = 0
    private var toolDrafts: [ToolCallDraft] = []
    private var reasoningDrafts: [ReasoningItemDraft] = []
    private var usage: AiTokenUsage?

    init(
        maxResponseBytes: Int,
        onEvent: @escaping @Sendable (AiStreamEvent) -> Void
    ) {
        self.maxResponseBytes = maxResponseBytes
        self.onEvent = onEvent
        self.reader = AiSseLineReader(maxWireBytes: AiChatPolicy.maxWireStreamBytes)
    }

    func feed(_ chunk: Data) throws {
        var emitted: [AiStreamEvent] = []
        try lock.withLock {
            let events = try reader.feed(chunk)
            for ev in events {
                try processEventLocked(ev, emitted: &emitted)
            }
        }
        for ev in emitted {
            onEvent(ev)
        }
    }

    func finalize() throws -> AiCanonicalCompletion {
        var emitted: [AiStreamEvent] = []
        let completion: AiCanonicalCompletion = try lock.withLock {
            let trailing = try reader.finish()
            for ev in trailing {
                try processEventLocked(ev, emitted: &emitted)
            }

            switch terminalState {
            case .none:
                // Fail-Closed: EOF without an explicit `response.completed` or `response.incomplete`.
                throw AiFailure(kind: .protocol)

            case .incomplete(let reason):
                if sawRefusal || reason?.lowercased() == "content_filter" {
                    throw AiFailure(kind: .refused)
                }
                if reason?.lowercased() == "max_output_tokens" {
                    // Truncated output MUST execute zero tool calls and return AiPartialCompletion cleanly.
                    return AiCanonicalCompletion(
                        finishReason: .length,
                        text: text,
                        reasoningContent: reasoning,
                        toolCalls: [],
                        usage: usage
                    )
                }
                throw AiFailure(kind: .protocol)

            case .completed:
                if sawRefusal {
                    throw AiFailure(kind: .refused)
                }

                guard toolDrafts.count <= AiChatPolicy.maxToolCallsPerTurn else {
                    throw AiFailure(kind: .toolLimit)
                }

                let orderedDrafts = toolDrafts.sorted { lhs, rhs in
                    let leftIdx = lhs.outputIndex ?? Int.max
                    let rightIdx = rhs.outputIndex ?? Int.max
                    if leftIdx != rightIdx {
                        return leftIdx < rightIdx
                    }
                    return lhs.order < rhs.order
                }

                var finalizedTools: [AiToolCall] = []
                finalizedTools.reserveCapacity(orderedDrafts.count)
                for draft in orderedDrafts {
                    guard !draft.callId.isEmpty,
                          !draft.name.isEmpty,
                          AiWireJSON.parseJSONObjectString(draft.arguments) != nil else {
                        throw AiFailure(kind: .protocol)
                    }
                    finalizedTools.append(
                        AiToolCall(
                            id: draft.callId,
                            providerCallId: draft.callId,
                            name: draft.name,
                            argumentsJSON: draft.arguments
                        )
                    )
                }

                let serializedReasoningItems: String?
                if !reasoningDrafts.isEmpty && (!finalizedTools.isEmpty || !text.isEmpty) {
                    let orderedReasoning = reasoningDrafts.sorted { lhs, rhs in
                        let leftIdx = lhs.outputIndex ?? Int.max
                        let rightIdx = rhs.outputIndex ?? Int.max
                        if leftIdx != rightIdx {
                            return leftIdx < rightIdx
                        }
                        return lhs.order < rhs.order
                    }.map(\.rawItem)
                    if let encoded = AiWireJSON.encodeCanonicalJSONArray(orderedReasoning),
                       encoded.utf8.count <= Self.maxEncryptedReasoningJSONBytes {
                        serializedReasoningItems = encoded
                    } else {
                        serializedReasoningItems = nil
                    }
                } else {
                    serializedReasoningItems = nil
                }

                return AiCanonicalCompletion(
                    finishReason: finalizedTools.isEmpty ? .stop : .toolCalls,
                    text: text,
                    reasoningContent: reasoning,
                    responsesReasoningItemsJSON: serializedReasoningItems,
                    toolCalls: finalizedTools,
                    usage: usage
                )
            }
        }
        for ev in emitted {
            onEvent(ev)
        }
        return completion
    }

    // MARK: - Event Processing

    private func processEventLocked(_ event: AiSseEvent, emitted: inout [AiStreamEvent]) throws {
        let payload = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty else { return }

        if sawDoneSentinel {
            throw AiFailure(kind: .protocol)
        }

        if payload == "[DONE]" {
            sawDoneSentinel = true
            return
        }

        if case .none = terminalState {
            // Normal active stream.
        } else {
            // No non-[DONE] payload permitted after a terminal event.
            throw AiFailure(kind: .protocol)
        }

        guard let data = payload.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = parsed as? [String: Any] else {
            throw AiFailure(kind: .protocol)
        }

        let eventType = nonEmpty(root["type"] as? String) ?? nonEmpty(event.event) ?? ""

        switch eventType {
        case "response.output_text.delta":
            guard let delta = root["delta"] as? String else {
                throw AiFailure(kind: .protocol)
            }
            if !delta.isEmpty {
                try accountBytesLocked(delta.utf8.count)
                text += delta
                sawAnyTextDelta = true
                if let itemId = nonEmpty(root["item_id"] as? String) {
                    textDeltaItemIds.insert(itemId)
                }
                emitted.append(.textDelta(delta))
            }

        case "response.output_text.done":
            if let doneText = root["text"] as? String, !doneText.isEmpty {
                let itemId = nonEmpty(root["item_id"] as? String)
                let contentIndex = (root["content_index"] as? NSNumber)?.intValue ?? 0
                let partKey = "\(itemId ?? "")#\(contentIndex)"
                let alreadyStreamed = itemId.map { textDeltaItemIds.contains($0) } ?? sawAnyTextDelta
                if !alreadyStreamed && !textDoneFilledPartKeys.contains(partKey) {
                    try accountBytesLocked(doneText.utf8.count)
                    text += doneText
                    sawAnyTextDelta = true
                    textDoneFilledPartKeys.insert(partKey)
                    if let itemId {
                        textDoneFilledItemIds.insert(itemId)
                    }
                    emitted.append(.textDelta(doneText))
                }
            }

        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
            guard let delta = root["delta"] as? String else {
                throw AiFailure(kind: .protocol)
            }
            if !delta.isEmpty {
                try accountBytesLocked(delta.utf8.count)
                reasoning = (reasoning ?? "") + delta
                sawAnyReasoningDelta = true
                emitted.append(.reasoningDelta(delta))
            }

        case "response.reasoning_summary_text.done", "response.reasoning_text.done":
            if !sawAnyReasoningDelta,
               let doneReasoning = root["text"] as? String,
               !doneReasoning.isEmpty {
                try accountBytesLocked(doneReasoning.utf8.count)
                reasoning = (reasoning ?? "") + doneReasoning
                sawAnyReasoningDelta = true
                emitted.append(.reasoningDelta(doneReasoning))
            }

        case "response.refusal.delta", "response.refusal.done":
            sawRefusal = true

        case "response.content_part.added", "response.content_part.done":
            if let part = root["part"] as? [String: Any],
               (part["type"] as? String) == "refusal" {
                sawRefusal = true
            }

        case "response.output_item.added":
            guard let item = root["item"] as? [String: Any] else {
                throw AiFailure(kind: .protocol)
            }
            let outputIndex = (root["output_index"] as? NSNumber)?.intValue
            let itemType = item["type"] as? String
            if itemType == "function_call" {
                try mergeFunctionCallItemLocked(item, outputIndex: outputIndex, emitted: &emitted)
            } else if itemType == "message" {
                try inspectMessageRefusalLocked(item)
            }

        case "response.function_call_arguments.delta":
            guard let delta = root["delta"] as? String else {
                throw AiFailure(kind: .protocol)
            }
            let itemId = nonEmpty(root["item_id"] as? String)
            let outputIndex = (root["output_index"] as? NSNumber)?.intValue
            guard itemId != nil || outputIndex != nil else {
                throw AiFailure(kind: .protocol)
            }
            let slotIndex = try upsertToolSlotLocked(itemId: itemId, outputIndex: outputIndex, callId: nil)
            if !delta.isEmpty {
                let addedBytes = delta.utf8.count
                try accountBytesLocked(addedBytes)
                toolDrafts[slotIndex].arguments += delta
                toolDrafts[slotIndex].accountedArgBytes += addedBytes
            }

        case "response.function_call_arguments.done":
            let itemId = nonEmpty(root["item_id"] as? String)
            let outputIndex = (root["output_index"] as? NSNumber)?.intValue
            guard itemId != nil || outputIndex != nil else {
                throw AiFailure(kind: .protocol)
            }
            let slotIndex = try upsertToolSlotLocked(itemId: itemId, outputIndex: outputIndex, callId: nil)
            if let name = nonEmpty(root["name"] as? String) {
                toolDrafts[slotIndex].name = name
            }
            if let doneArgs = root["arguments"] as? String, !doneArgs.isEmpty {
                try applyFinalArgumentsLocked(slotIndex: slotIndex, arguments: doneArgs)
            }

        case "response.output_item.done":
            guard let item = root["item"] as? [String: Any] else {
                throw AiFailure(kind: .protocol)
            }
            let outputIndex = (root["output_index"] as? NSNumber)?.intValue
            let itemType = item["type"] as? String
            if itemType == "function_call" {
                try mergeFunctionCallItemLocked(item, outputIndex: outputIndex, emitted: &emitted)
            } else if itemType == "message" {
                try mergeMessageItemLocked(item, emitted: &emitted)
            } else if itemType == "reasoning" {
                mergeReasoningItemLocked(item, outputIndex: outputIndex)
            }

        case "response.completed":
            let response = root["response"] as? [String: Any]
            if let status = (response?["status"] as? String)?.lowercased(), status == "failed" {
                let errObj = (response?["error"] as? [String: Any]) ?? (root["error"] as? [String: Any])
                throw classifyStreamError(errObj)
            }
            extractUsageLocked(from: response, emitted: &emitted)
            if let outputs = response?["output"] as? [[String: Any]] {
                for (idx, item) in outputs.enumerated() {
                    let itemType = item["type"] as? String
                    if itemType == "function_call" {
                        try mergeFunctionCallItemLocked(item, outputIndex: nil, emitted: &emitted)
                    } else if itemType == "message" {
                        try mergeMessageItemLocked(item, emitted: &emitted)
                    } else if itemType == "reasoning" {
                        mergeReasoningItemLocked(item, outputIndex: idx)
                    }
                }
            }
            if let status = (response?["status"] as? String)?.lowercased(), status == "incomplete" {
                let reason = extractIncompleteReason(response: response, root: root)
                terminalState = .incomplete(reason: reason)
            } else {
                terminalState = .completed
            }

        case "response.incomplete":
            let response = root["response"] as? [String: Any]
            extractUsageLocked(from: response, emitted: &emitted)
            if let outputs = response?["output"] as? [[String: Any]] {
                for item in outputs where (item["type"] as? String) == "message" {
                    try inspectMessageRefusalLocked(item)
                }
            }
            let reason = extractIncompleteReason(response: response, root: root)
            terminalState = .incomplete(reason: reason)

        case "response.failed":
            let response = root["response"] as? [String: Any]
            let errObj = (response?["error"] as? [String: Any]) ?? (root["error"] as? [String: Any])
            throw classifyStreamError(errObj)

        case "error":
            let errObj = (root["error"] as? [String: Any]) ?? root
            throw classifyStreamError(errObj)

        case "response.created",
             "response.in_progress",
             "response.queued",
             "response.output_text.annotation.added",
             "response.reasoning_summary_part.added",
             "response.reasoning_summary_part.done",
             "ping",
             "keepalive":
            return

        default:
            // Ignore forward-compatible informational `response.*` lifecycle events safely.
            if eventType.hasPrefix("response.") {
                return
            }
            throw AiFailure(kind: .protocol)
        }
    }

    // MARK: - Merging & Accounting Helpers

    private func upsertToolSlotLocked(itemId: String?, outputIndex: Int?, callId: String?) throws -> Int {
        if let itemId, let existing = toolDrafts.firstIndex(where: { $0.itemId == itemId }) {
            backfillSlotIdentifiersLocked(index: existing, itemId: itemId, outputIndex: outputIndex, callId: callId)
            return existing
        }
        if let callId, let existing = toolDrafts.firstIndex(where: { $0.callId == callId }) {
            backfillSlotIdentifiersLocked(index: existing, itemId: itemId, outputIndex: outputIndex, callId: callId)
            return existing
        }
        if let outputIndex, let existing = toolDrafts.firstIndex(where: { draft in
            guard draft.outputIndex == outputIndex else { return false }
            if let itemId, let existingItemId = draft.itemId, existingItemId != itemId {
                return false
            }
            if let callId, !draft.callId.isEmpty, draft.callId != callId {
                return false
            }
            return true
        }) {
            backfillSlotIdentifiersLocked(index: existing, itemId: itemId, outputIndex: outputIndex, callId: callId)
            return existing
        }

        guard toolDrafts.count < AiChatPolicy.maxToolCallsPerTurn else {
            throw AiFailure(kind: .toolLimit)
        }
        let slotIndex = toolDrafts.count
        var draft = ToolCallDraft(order: slotIndex, outputIndex: outputIndex, itemId: itemId)
        if let callId {
            draft.callId = callId
        }
        toolDrafts.append(draft)
        return slotIndex
    }

    private func backfillSlotIdentifiersLocked(index: Int, itemId: String?, outputIndex: Int?, callId: String?) {
        if toolDrafts[index].itemId == nil, let itemId {
            toolDrafts[index].itemId = itemId
        }
        if toolDrafts[index].outputIndex == nil, let outputIndex {
            toolDrafts[index].outputIndex = outputIndex
        }
        if toolDrafts[index].callId.isEmpty, let callId {
            toolDrafts[index].callId = callId
        }
    }

    private func mergeFunctionCallItemLocked(
        _ item: [String: Any],
        outputIndex: Int?,
        emitted: inout [AiStreamEvent]
    ) throws {
        let itemId = nonEmpty(item["id"] as? String)
        let callId = nonEmpty(item["call_id"] as? String)
        let name = nonEmpty(item["name"] as? String)
        let arguments = item["arguments"] as? String

        let slotIndex = try upsertToolSlotLocked(itemId: itemId, outputIndex: outputIndex, callId: callId)
        if let callId {
            toolDrafts[slotIndex].callId = callId
        }
        if let name {
            toolDrafts[slotIndex].name = name
        }
        if let arguments, !arguments.isEmpty {
            try applyFinalArgumentsLocked(slotIndex: slotIndex, arguments: arguments)
        }
        if !toolDrafts[slotIndex].emittedDelta,
           (!toolDrafts[slotIndex].callId.isEmpty || !toolDrafts[slotIndex].name.isEmpty) {
            toolDrafts[slotIndex].emittedDelta = true
            emitted.append(
                .toolCallDelta(
                    index: slotIndex,
                    id: nonEmpty(toolDrafts[slotIndex].callId),
                    name: nonEmpty(toolDrafts[slotIndex].name)
                )
            )
        }
    }

    private func applyFinalArgumentsLocked(slotIndex: Int, arguments: String) throws {
        let byteCount = arguments.utf8.count
        if byteCount > toolDrafts[slotIndex].accountedArgBytes {
            try accountBytesLocked(byteCount - toolDrafts[slotIndex].accountedArgBytes)
            toolDrafts[slotIndex].accountedArgBytes = byteCount
        }
        toolDrafts[slotIndex].arguments = arguments
    }

    private func inspectMessageRefusalLocked(_ item: [String: Any]) throws {
        guard let content = item["content"] as? [[String: Any]] else { return }
        for part in content {
            if (part["type"] as? String) == "refusal" {
                sawRefusal = true
            }
        }
    }

    private func mergeReasoningItemLocked(_ item: [String: Any], outputIndex: Int?) {
        guard let encrypted = nonEmpty(item["encrypted_content"] as? String) else { return }
        var preserved = item
        preserved["type"] = "reasoning"
        preserved["encrypted_content"] = encrypted
        if preserved["summary"] == nil {
            preserved["summary"] = []
        }
        let itemId = nonEmpty(preserved["id"] as? String)
        if let itemId, let existing = reasoningDrafts.firstIndex(where: { $0.itemId == itemId }) {
            reasoningDrafts[existing].rawItem = preserved
            if reasoningDrafts[existing].outputIndex == nil, let outputIndex {
                reasoningDrafts[existing].outputIndex = outputIndex
            }
            return
        }
        if let outputIndex, let existing = reasoningDrafts.firstIndex(where: {
            $0.outputIndex == outputIndex && ($0.itemId == nil || itemId == nil || $0.itemId == itemId)
        }) {
            reasoningDrafts[existing].rawItem = preserved
            if reasoningDrafts[existing].itemId == nil, let itemId {
                reasoningDrafts[existing].itemId = itemId
            }
            return
        }
        reasoningDrafts.append(
            ReasoningItemDraft(
                order: reasoningDrafts.count,
                outputIndex: outputIndex,
                itemId: itemId,
                rawItem: preserved
            )
        )
    }

    private func mergeMessageItemLocked(_ item: [String: Any], emitted: inout [AiStreamEvent]) throws {
        try inspectMessageRefusalLocked(item)
        guard let content = item["content"] as? [[String: Any]] else { return }
        let itemId = nonEmpty(item["id"] as? String)
        let alreadyFilled = itemId.map {
            textDeltaItemIds.contains($0) || textDoneFilledItemIds.contains($0)
        } ?? sawAnyTextDelta
        guard !alreadyFilled else { return }

        var fallbackText = ""
        for part in content {
            if (part["type"] as? String) == "output_text",
               let piece = part["text"] as? String,
               !piece.isEmpty {
                fallbackText += piece
            }
        }
        if !fallbackText.isEmpty {
            try accountBytesLocked(fallbackText.utf8.count)
            text += fallbackText
            sawAnyTextDelta = true
            if let itemId {
                textDoneFilledItemIds.insert(itemId)
            }
            emitted.append(.textDelta(fallbackText))
        }
    }

    private func extractUsageLocked(from response: [String: Any]?, emitted: inout [AiStreamEvent]) {
        guard let usageObj = response?["usage"] as? [String: Any] else { return }
        let inputTokens = (usageObj["input_tokens"] as? NSNumber)?.intValue ?? 0
        let outputTokens = (usageObj["output_tokens"] as? NSNumber)?.intValue ?? 0
        let details = usageObj["output_tokens_details"] as? [String: Any]
        let reasoningTokens = (details?["reasoning_tokens"] as? NSNumber)?.intValue ?? 0
        let nextUsage = AiTokenUsage(
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            reasoningTokens: reasoningTokens
        )
        usage = nextUsage
        emitted.append(.usage(nextUsage))
    }

    private func extractIncompleteReason(response: [String: Any]?, root: [String: Any]) -> String? {
        if let details = response?["incomplete_details"] as? [String: Any],
           let reason = nonEmpty(details["reason"] as? String) {
            return reason
        }
        if let details = root["incomplete_details"] as? [String: Any],
           let reason = nonEmpty(details["reason"] as? String) {
            return reason
        }
        return nil
    }

    private func classifyStreamError(_ errObj: [String: Any]?) -> AiFailure {
        let code = (errObj?["code"] as? String)?.lowercased() ?? ""
        let type = (errObj?["type"] as? String)?.lowercased() ?? ""
        let message = (errObj?["message"] as? String)?.lowercased() ?? ""
        let combined = "\(code) \(type) \(message)"
        if combined.contains("rate_limit") {
            return AiFailure(kind: .rateLimit)
        }
        if combined.contains("content_filter") || combined.contains("policy") {
            return AiFailure(kind: .refused)
        }
        return AiFailure(kind: .protocol)
    }

    private func accountBytesLocked(_ added: Int) throws {
        accumulatedBytes += added
        if accumulatedBytes > maxResponseBytes {
            throw AiFailure(kind: .protocol)
        }
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
