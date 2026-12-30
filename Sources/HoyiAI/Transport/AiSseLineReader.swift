import Foundation

/// Parsed Server-Sent Event frame emitted by `AiSseLineReader`.
public struct AiSseEvent: Equatable, Sendable {
    public let event: String?
    public let data: String

    public init(event: String?, data: String) {
        self.event = event
        self.data = data
    }
}

/// Bounded streaming Server-Sent Events (SSE) framer supporting `\r\n`, `\n`, and `\r`
/// across arbitrary TCP chunk boundaries, strict UTF-8 validation, and wire-size caps.
public struct AiSseLineReader: Sendable {
    public let maxWireBytes: Int
    public let maxLineBytes: Int

    private var totalWireBytes: Int = 0
    private var lineBuffer: [UInt8] = []
    private var pendingCR: Bool = false
    private var currentEventName: String?
    private var currentDataLines: [String] = []
    private var hasDataField: Bool = false

    public init(
        maxWireBytes: Int = AiChatPolicy.maxWireStreamBytes,
        maxLineBytes: Int = AiChatPolicy.maxSseLineBytes
    ) {
        self.maxWireBytes = max(1_024, maxWireBytes)
        self.maxLineBytes = max(1_024, maxLineBytes)
    }

    /// Consumes a raw UTF-8 network chunk and returns any complete SSE events framed so far.
    public mutating func feed(_ chunk: Data) throws -> [AiSseEvent] {
        guard !chunk.isEmpty else { return [] }
        totalWireBytes += chunk.count
        if totalWireBytes > maxWireBytes {
            throw AiFailure(kind: .protocol)
        }

        var events: [AiSseEvent] = []
        for byte in chunk {
            if pendingCR {
                pendingCR = false
                if byte == 0x0A { // LF completing CRLF across chunk boundary
                    continue
                }
            }

            if byte == 0x0D { // CR
                pendingCR = true
                if let event = try finishCurrentLine() {
                    events.append(event)
                }
            } else if byte == 0x0A { // LF
                if let event = try finishCurrentLine() {
                    events.append(event)
                }
            } else {
                lineBuffer.append(byte)
                if lineBuffer.count > maxLineBytes {
                    throw AiFailure(kind: .protocol)
                }
            }
        }
        return events
    }

    /// Flushes any trailing line/event upon clean EOF.
    /// Strict UTF-8 errors still fail closed with `AiFailure(kind: .protocol)`.
    public mutating func finish() throws -> [AiSseEvent] {
        var events: [AiSseEvent] = []
        pendingCR = false
        if !lineBuffer.isEmpty {
            if let event = try finishCurrentLine() {
                events.append(event)
            }
        }
        if hasDataField {
            events.append(AiSseEvent(event: currentEventName, data: currentDataLines.joined(separator: "\n")))
            resetEventState()
        }
        return events
    }

    private mutating func finishCurrentLine() throws -> AiSseEvent? {
        if lineBuffer.isEmpty {
            // Blank line dispatches accumulated SSE event if any `data:` field was seen.
            guard hasDataField else {
                currentEventName = nil
                return nil
            }
            let event = AiSseEvent(event: currentEventName, data: currentDataLines.joined(separator: "\n"))
            resetEventState()
            return event
        }

        // Strict UTF-8 decoding (rejects malformed UTF-8 sequences rather than substituting U+FFFD).
        guard let line = String(bytes: lineBuffer, encoding: .utf8) else {
            throw AiFailure(kind: .protocol)
        }
        lineBuffer.removeAll(keepingCapacity: true)

        // Strip UTF-8 BOM only if it appeared on the very first bytes.
        let cleanLine: String
        if line.hasPrefix("\u{FEFF}") {
            cleanLine = String(line.dropFirst())
        } else {
            cleanLine = line
        }

        if cleanLine.isEmpty {
            guard hasDataField else {
                currentEventName = nil
                return nil
            }
            let event = AiSseEvent(event: currentEventName, data: currentDataLines.joined(separator: "\n"))
            resetEventState()
            return event
        }

        // Comment line starts with `:`
        if cleanLine.hasPrefix(":") {
            return nil
        }

        let fieldName: Substring
        let fieldValue: Substring
        if let colon = cleanLine.firstIndex(of: ":") {
            fieldName = cleanLine[..<colon]
            let afterColon = cleanLine.index(after: colon)
            if afterColon < cleanLine.endIndex && cleanLine[afterColon] == " " {
                fieldValue = cleanLine[cleanLine.index(after: afterColon)...]
            } else {
                fieldValue = cleanLine[afterColon...]
            }
        } else {
            fieldName = cleanLine[...]
            fieldValue = ""
        }

        switch fieldName {
        case "data":
            hasDataField = true
            currentDataLines.append(String(fieldValue))
        case "event":
            currentEventName = String(fieldValue)
        default:
            // Ignore `id`, `retry`, and unknown SSE fields safely.
            break
        }
        return nil
    }

    private mutating func resetEventState() {
        currentEventName = nil
        currentDataLines.removeAll(keepingCapacity: true)
        hasDataField = false
    }
}
