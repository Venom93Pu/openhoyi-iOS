import Foundation

/// Inline AST node produced by `AiMarkdown`.
public enum AiMarkdownInline: Equatable, Hashable, Sendable {
    case text(String)
    case strong(String)
    case emphasis(String)
    case code(String)
    /// Only produced when `AiWebSearch.safeUrl` accepts the URL as a public HTTP/HTTPS address.
    case link(label: String, url: URL)
}

/// Bounded Markdown table supporting both grid rendering and narrow-screen key-value cards.
public struct AiMarkdownTable: Equatable, Hashable, Sendable {
    public struct KeyValuePair: Equatable, Hashable, Sendable {
        public let key: String
        public let value: String

        public init(key: String, value: String) {
            self.key = key
            self.value = value
        }

        /// Bounded linear inline parse of `key` (bold, italic, inline code, safe public links, plain-text images).
        public func parsedKeyInlines(maxTokens: Int = AiMarkdown.defaultInlineSpanTokens) -> [AiMarkdownInline] {
            AiMarkdown.parseInlineSpans(key, maxTokens: maxTokens)
        }

        /// Bounded linear inline parse of `value` (bold, italic, inline code, safe public links, plain-text images).
        public func parsedValueInlines(maxTokens: Int = AiMarkdown.defaultInlineSpanTokens) -> [AiMarkdownInline] {
            AiMarkdown.parseInlineSpans(value, maxTokens: maxTokens)
        }
    }

    public let headers: [String]
    public let rows: [[String]]

    public init(headers: [String], rows: [[String]]) {
        self.headers = headers
        self.rows = rows
    }

    /// Bounded linear inline spans for every table header cell.
    public func parsedHeaderInlines(maxTokens: Int = AiMarkdown.defaultInlineSpanTokens) -> [[AiMarkdownInline]] {
        headers.map { AiMarkdown.parseInlineSpans($0, maxTokens: maxTokens) }
    }

    /// Bounded linear inline spans for every table data row and cell.
    public func parsedRowInlines(maxTokens: Int = AiMarkdown.defaultInlineSpanTokens) -> [[[AiMarkdownInline]]] {
        rows.map { row in
            row.map { AiMarkdown.parseInlineSpans($0, maxTokens: maxTokens) }
        }
    }

    /// Key-value card projection for compact iPhone / narrow-split layouts.
    public var keyValueCards: [[KeyValuePair]] {
        rows.map { row in
            headers.enumerated().map { idx, header in
                let value = idx < row.count ? row[idx] : ""
                return KeyValuePair(key: header, value: value)
            }
        }
    }
}

/// Block-level AST node produced by `AiMarkdown`.
public enum AiMarkdownBlock: Equatable, Hashable, Sendable {
    case heading(level: Int, inlines: [AiMarkdownInline])
    case paragraph([AiMarkdownInline])
    case bulletList([[AiMarkdownInline]])
    case orderedList([[AiMarkdownInline]])
    case codeBlock(language: String?, code: String)
    case blockquote([AiMarkdownInline])
    case table(AiMarkdownTable)
    case thematicBreak
}

/// Bounded Markdown document returned by `AiMarkdown.parse(_:)`.
public struct AiMarkdownDocument: Equatable, Hashable, Sendable {
    public let blocks: [AiMarkdownBlock]
    public let tokenCount: Int
    public let truncated: Bool

    public init(blocks: [AiMarkdownBlock], tokenCount: Int, truncated: Bool) {
        self.blocks = blocks
        self.tokenCount = tokenCount
        self.truncated = truncated
    }
}

/// Linear-time, ReDoS-proof bounded Markdown parser shared across all HOYI.AI assistant bubbles.
///
/// Hard security & rendering invariants:
/// - Input capped at `64,000` UTF-16 code units.
/// - AST node/token count capped at `2,048`.
/// - Tables capped at `24,000` UTF-16 code units (oversized tables degrade to plain text without expanding).
/// - Image syntax `![alt](url)` is ALWAYS preserved as plain `.text("![alt](url)")` (never fetched or clickable).
/// - Every `[label](url)` link passes `AiWebSearch.safeUrl`; unsafe URLs degrade cleanly to plain text.
public enum AiMarkdown {
    public static let maxInputChars = AiChatPolicy.maxVisibleAnswerChars // 64,000
    public static let maxTokens = 2_048
    public static let maxTableChars = 24_000
    public static let maxTableColumns = 16
    public static let maxTableRows = 200
    public static let maxInlineSpanChars = 4_096
    public static let defaultInlineSpanTokens = 128

    /// Bounded linear-time inline parser for single Markdown fragments (such as table headers and cells).
    ///
    /// Preserves all `AiMarkdown` safety invariants:
    /// - Input capped at `maxInlineSpanChars` (`4,096` UTF-16 code units).
    /// - Token budget clamped to `1...maxTokens`.
    /// - Image syntax `![alt](url)` stays verbatim plain `.text(...)` (never fetched or clickable).
    /// - Every `[label](url)` link passes `AiWebSearch.safeUrl`; unsafe URLs degrade cleanly to plain text.
    public static func parseInlineSpans(
        _ rawInput: String,
        maxTokens: Int = defaultInlineSpanTokens
    ) -> [AiMarkdownInline] {
        let budget = min(max(maxTokens, 1), Self.maxTokens)
        let normalized = rawInput
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let bounded = normalized.utf16.count > maxInlineSpanChars
            ? prefixUTF16(normalized, maxUnits: maxInlineSpanChars)
            : normalized
        let (inlines, _, _) = parseInlines(bounded, maxBudget: budget)
        return inlines
    }

    public static func parse(_ rawInput: String) -> AiMarkdownDocument {
        let normalized = rawInput
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var truncated = false
        let input: String
        if normalized.utf16.count > maxInputChars {
            input = prefixUTF16(normalized, maxUnits: maxInputChars)
            truncated = true
        } else {
            input = normalized
        }

        let lines = input.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [AiMarkdownBlock] = []
        var usedTokens = 0
        var lineIndex = 0

        func consumeToken(_ count: Int = 1) -> Bool {
            guard usedTokens + count <= maxTokens else {
                truncated = true
                return false
            }
            usedTokens += count
            return true
        }

        func parseBoundedInlines(_ text: String) -> [AiMarkdownInline] {
            let remaining = max(0, maxTokens - usedTokens)
            guard remaining > 0 else {
                truncated = true
                return []
            }
            let (inlines, consumed, didTruncate) = parseInlines(text, maxBudget: remaining)
            usedTokens += consumed
            if didTruncate { truncated = true }
            return inlines
        }

        while lineIndex < lines.count {
            guard usedTokens < maxTokens else {
                truncated = true
                break
            }

            let line = lines[lineIndex]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                lineIndex += 1
                continue
            }

            // 1. Fenced code block (```lang ... ```)
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                lineIndex += 1
                var codeLines: [String] = []
                while lineIndex < lines.count {
                    let cur = lines[lineIndex]
                    if cur.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        lineIndex += 1
                        break
                    }
                    codeLines.append(cur)
                    lineIndex += 1
                }
                guard consumeToken(1) else { break }
                blocks.append(.codeBlock(language: lang.isEmpty ? nil : lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // 2. Thematic break (---, ***, ___)
            if isThematicBreak(trimmed) {
                guard consumeToken(1) else { break }
                blocks.append(.thematicBreak)
                lineIndex += 1
                continue
            }

            // 3. ATX Heading (# .. ######)
            if let (level, body) = parseHeading(trimmed) {
                guard consumeToken(1) else { break }
                let inlines = parseBoundedInlines(body)
                blocks.append(.heading(level: level, inlines: inlines))
                lineIndex += 1
                continue
            }

            // 4. GFM Pipe Table (header + separator row) bounded at <= 24,000 chars
            if lineIndex + 1 < lines.count,
               let headerCells = parseTableRow(line),
               isTableSeparatorRow(lines[lineIndex + 1], expectedColumns: headerCells.count) {
                let startIdx = lineIndex
                lineIndex += 2
                var dataRows: [[String]] = []
                var tableCharCount = line.utf16.count + lines[startIdx + 1].utf16.count + 2
                var tableOversized = headerCells.count > maxTableColumns || tableCharCount > maxTableChars

                while lineIndex < lines.count {
                    let rowLine = lines[lineIndex]
                    let rowTrimmed = rowLine.trimmingCharacters(in: .whitespaces)
                    if rowTrimmed.isEmpty || !rowTrimmed.contains("|") {
                        break
                    }
                    guard let cells = parseTableRow(rowLine) else {
                        break
                    }
                    tableCharCount += rowLine.utf16.count + 1
                    if tableCharCount > maxTableChars || dataRows.count >= maxTableRows {
                        tableOversized = true
                    } else if !tableOversized {
                        var padded = Array(cells.prefix(headerCells.count))
                        while padded.count < headerCells.count {
                            padded.append("")
                        }
                        dataRows.append(padded)
                    }
                    lineIndex += 1
                }

                if tableOversized {
                    // Degrade oversized tables cleanly to plain bounded text without unbounded expansion.
                    let rawSlice = lines[startIdx..<lineIndex].joined(separator: "\n")
                    let boundedRaw = prefixUTF16(rawSlice, maxUnits: maxTableChars)
                    if rawSlice.utf16.count > maxTableChars { truncated = true }
                    guard consumeToken(1) else { break }
                    blocks.append(.paragraph([.text(boundedRaw)]))
                } else {
                    let cost = 1 + headerCells.count + dataRows.count * headerCells.count
                    if usedTokens + cost > maxTokens {
                        // Trim rows to fit token budget instead of overflowing maxTokens.
                        let available = max(0, maxTokens - usedTokens - 1 - headerCells.count)
                        let maxFittingRows = headerCells.isEmpty ? 0 : (available / max(1, headerCells.count))
                        let trimmedRows = Array(dataRows.prefix(maxFittingRows))
                        truncated = true
                        if usedTokens + 1 + headerCells.count + trimmedRows.count * headerCells.count <= maxTokens {
                            usedTokens += 1 + headerCells.count + trimmedRows.count * headerCells.count
                            blocks.append(.table(AiMarkdownTable(headers: headerCells, rows: trimmedRows)))
                        }
                        break
                    } else {
                        usedTokens += cost
                        blocks.append(.table(AiMarkdownTable(headers: headerCells, rows: dataRows)))
                    }
                }
                continue
            }

            // 5. Blockquote (> ...)
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while lineIndex < lines.count {
                    let t = lines[lineIndex].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    var content = String(t.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoteLines.append(content)
                    lineIndex += 1
                }
                guard consumeToken(1) else { break }
                let inlines = parseBoundedInlines(quoteLines.joined(separator: "\n"))
                blocks.append(.blockquote(inlines))
                continue
            }

            // 6. Unordered bullet list (- / * / + )
            if parseBulletItem(trimmed) != nil {
                var items: [[AiMarkdownInline]] = []
                guard consumeToken(1) else { break }
                while lineIndex < lines.count {
                    let t = lines[lineIndex].trimmingCharacters(in: .whitespaces)
                    guard let itemText = parseBulletItem(t) else { break }
                    guard consumeToken(1) else { break }
                    items.append(parseBoundedInlines(itemText))
                    lineIndex += 1
                }
                if !items.isEmpty {
                    blocks.append(.bulletList(items))
                }
                continue
            }

            // 7. Ordered list (1. ...)
            if parseOrderedItem(trimmed) != nil {
                var items: [[AiMarkdownInline]] = []
                guard consumeToken(1) else { break }
                while lineIndex < lines.count {
                    let t = lines[lineIndex].trimmingCharacters(in: .whitespaces)
                    guard let itemText = parseOrderedItem(t) else { break }
                    guard consumeToken(1) else { break }
                    items.append(parseBoundedInlines(itemText))
                    lineIndex += 1
                }
                if !items.isEmpty {
                    blocks.append(.orderedList(items))
                }
                continue
            }

            // 8. Paragraph (collect contiguous plain lines)
            var paraLines: [String] = []
            while lineIndex < lines.count {
                let cur = lines[lineIndex]
                let t = cur.trimmingCharacters(in: .whitespaces)
                if t.isEmpty
                    || t.hasPrefix("```")
                    || t.hasPrefix(">")
                    || isThematicBreak(t)
                    || parseHeading(t) != nil
                    || parseBulletItem(t) != nil
                    || parseOrderedItem(t) != nil {
                    break
                }
                if lineIndex + 1 < lines.count,
                   let headerCells = parseTableRow(cur),
                   isTableSeparatorRow(lines[lineIndex + 1], expectedColumns: headerCells.count) {
                    break
                }
                paraLines.append(cur)
                lineIndex += 1
            }
            guard consumeToken(1) else { break }
            let inlines = parseBoundedInlines(paraLines.joined(separator: "\n"))
            blocks.append(.paragraph(inlines))
        }

        return AiMarkdownDocument(blocks: blocks, tokenCount: usedTokens, truncated: truncated)
    }

    // MARK: - Linear Single-Pass Inline Parser

    private static func parseInlines(
        _ input: String,
        maxBudget: Int
    ) -> (inlines: [AiMarkdownInline], consumed: Int, truncated: Bool) {
        let chars = Array(input)
        let count = chars.count
        var idx = 0
        var result: [AiMarkdownInline] = []
        var plainBuffer = ""
        var consumed = 0
        var didTruncate = false

        func flushPlain() -> Bool {
            guard !plainBuffer.isEmpty else { return true }
            if consumed >= maxBudget {
                didTruncate = true
                plainBuffer = ""
                return false
            }
            if case .text(let prev) = result.last {
                result[result.count - 1] = .text(prev + plainBuffer)
            } else {
                result.append(.text(plainBuffer))
                consumed += 1
            }
            plainBuffer = ""
            return true
        }

        func appendNode(_ node: AiMarkdownInline) -> Bool {
            guard flushPlain() else { return false }
            guard consumed < maxBudget else {
                didTruncate = true
                return false
            }
            result.append(node)
            consumed += 1
            return true
        }

        while idx < count {
            if consumed >= maxBudget {
                didTruncate = true
                break
            }

            let ch = chars[idx]

            // 1. Image syntax `![alt](url)` -> ALWAYS keep verbatim plain text (never remote fetch, never clickable link!).
            if ch == "!", idx + 1 < count, chars[idx + 1] == "[" {
                if let (endIdx, rawSlice) = scanBracketParen(chars: chars, from: idx + 1) {
                    plainBuffer.append("!")
                    plainBuffer.append(rawSlice)
                    idx = endIdx
                    continue
                }
            }

            // 2. Link syntax `[label](url)` -> verify with `AiWebSearch.safeUrl`.
            if ch == "[" {
                if let (label, rawURL, endIdx) = scanLink(chars: chars, from: idx) {
                    if let safeURL = AiWebSearch.safeUrl(rawURL) {
                        let visibleLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? safeURL.absoluteString
                            : label
                        if !appendNode(.link(label: visibleLabel, url: safeURL)) { break }
                    } else {
                        // Unsafe URL degrades safely to plain text label (never clickable).
                        plainBuffer.append(label)
                    }
                    idx = endIdx
                    continue
                }
            }

            // 3. Inline code `` `code` ``
            if ch == "`" {
                if let closeIdx = findChar("`", in: chars, from: idx + 1), closeIdx > idx + 1 {
                    let code = String(chars[(idx + 1)..<closeIdx])
                    if !appendNode(.code(code)) { break }
                    idx = closeIdx + 1
                    continue
                }
            }

            // 4. Bold `**text**`
            if ch == "*", idx + 1 < count, chars[idx + 1] == "*" {
                if let closeIdx = findDouble("*", in: chars, from: idx + 2), closeIdx > idx + 2 {
                    let inner = String(chars[(idx + 2)..<closeIdx])
                    if !appendNode(.strong(inner)) { break }
                    idx = closeIdx + 2
                    continue
                }
            }

            // 5. Emphasis `*text*`
            if ch == "*" {
                if let closeIdx = findChar("*", in: chars, from: idx + 1),
                   closeIdx > idx + 1,
                   chars[idx + 1] != " ",
                   chars[closeIdx - 1] != " " {
                    let inner = String(chars[(idx + 1)..<closeIdx])
                    if !appendNode(.emphasis(inner)) { break }
                    idx = closeIdx + 1
                    continue
                }
            }

            plainBuffer.append(ch)
            idx += 1
        }

        _ = flushPlain()
        return (result, consumed, didTruncate)
    }

    // MARK: - Block & Inline Scanners

    private static func scanBracketParen(chars: [Character], from openBracket: Int) -> (endIdx: Int, slice: String)? {
        guard let (_, _, endIdx) = scanLink(chars: chars, from: openBracket) else { return nil }
        return (endIdx, String(chars[openBracket..<endIdx]))
    }

    private static func scanLink(chars: [Character], from openBracket: Int) -> (label: String, url: String, endIdx: Int)? {
        guard openBracket < chars.count, chars[openBracket] == "[" else { return nil }
        var pos = openBracket + 1
        while pos < chars.count && chars[pos] != "]" && chars[pos] != "\n" {
            pos += 1
        }
        guard pos < chars.count, chars[pos] == "]",
              pos + 1 < chars.count, chars[pos + 1] == "(" else {
            return nil
        }
        let closeBracket = pos
        var urlPos = closeBracket + 2
        var parenDepth = 0
        while urlPos < chars.count && chars[urlPos] != "\n" {
            let c = chars[urlPos]
            if c == "(" {
                parenDepth += 1
            } else if c == ")" {
                if parenDepth == 0 {
                    let label = String(chars[(openBracket + 1)..<closeBracket])
                    let url = String(chars[(closeBracket + 2)..<urlPos]).trimmingCharacters(in: .whitespaces)
                    return (label, url, urlPos + 1)
                }
                parenDepth -= 1
            }
            urlPos += 1
        }
        return nil
    }

    private static func findChar(_ target: Character, in chars: [Character], from start: Int) -> Int? {
        var i = start
        while i < chars.count {
            if chars[i] == "\n" { return nil }
            if chars[i] == target { return i }
            i += 1
        }
        return nil
    }

    private static func findDouble(_ target: Character, in chars: [Character], from start: Int) -> Int? {
        var i = start
        while i + 1 < chars.count {
            if chars[i] == "\n" { return nil }
            if chars[i] == target && chars[i + 1] == target { return i }
            i += 1
        }
        return nil
    }

    private static func parseHeading(_ trimmed: String) -> (Int, String)? {
        var level = 0
        for ch in trimmed {
            if ch == "#" && level < 6 {
                level += 1
            } else {
                break
            }
        }
        guard level > 0 else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.first == " " else { return nil }
        return (level, String(rest.dropFirst()).trimmingCharacters(in: .whitespaces))
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3 else { return false }
        return stripped.allSatisfy { $0 == "-" }
            || stripped.allSatisfy { $0 == "*" }
            || stripped.allSatisfy { $0 == "_" }
    }

    private static func parseBulletItem(_ trimmed: String) -> String? {
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            return String(trimmed.dropFirst(2))
        }
        return nil
    }

    private static func parseOrderedItem(_ trimmed: String) -> String? {
        var idx = trimmed.startIndex
        var digits = 0
        while idx < trimmed.endIndex, trimmed[idx].isASCII, trimmed[idx].isNumber, digits < 6 {
            digits += 1
            idx = trimmed.index(after: idx)
        }
        guard digits > 0, idx < trimmed.endIndex, trimmed[idx] == "." else { return nil }
        let afterDot = trimmed.index(after: idx)
        guard afterDot < trimmed.endIndex, trimmed[afterDot] == " " else { return nil }
        return String(trimmed[trimmed.index(after: afterDot)...])
    }

    private static func parseTableRow(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return nil }
        var inner = trimmed
        if inner.hasPrefix("|") { inner.removeFirst() }
        if inner.hasSuffix("|") { inner.removeLast() }
        let cells = inner.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard cells.count >= 2 else { return nil }
        return cells
    }

    private static func isTableSeparatorRow(_ line: String, expectedColumns: Int) -> Bool {
        guard let cells = parseTableRow(line), cells.count == expectedColumns else { return false }
        return cells.allSatisfy { cell in
            let stripped = cell.replacingOccurrences(of: ":", with: "")
            return stripped.count >= 3 && stripped.allSatisfy { $0 == "-" }
        }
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
