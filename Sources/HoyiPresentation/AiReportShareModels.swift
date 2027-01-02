import Foundation
import HoyiData

// MARK: - AI Report Share Options & Cross-Branch Associated Report Bridge

/// Toggleable visual and content options for exporting an AI coffee analysis report as an HD long poster or plain text.
public struct AiReportShareOptions: Equatable, Hashable, Sendable {
    public var theme: ShareCardTheme
    public var includeShotCurve: Bool
    public var includeBeanAndTasting: Bool
    public var includePhysicsSummary: Bool
    public var includeSignature: Bool
    public var includeShotVideoKeyframes: Bool

    public init(
        theme: ShareCardTheme = .porcelain,
        includeShotCurve: Bool = true,
        includeBeanAndTasting: Bool = true,
        includePhysicsSummary: Bool = true,
        includeSignature: Bool = true,
        includeShotVideoKeyframes: Bool = true
    ) {
        self.theme = theme
        self.includeShotCurve = includeShotCurve
        self.includeBeanAndTasting = includeBeanAndTasting
        self.includePhysicsSummary = includePhysicsSummary
        self.includeSignature = includeSignature
        self.includeShotVideoKeyframes = includeShotVideoKeyframes
    }
}

/// Lightweight pure-Swift descriptor of a calibrated bottomless video keyframe selected for
/// embedding into the 1080px AI report long poster.
public struct AiReportPosterKeyframeSpec: Equatable, Hashable, Sendable {
    public let shotElapsedMs: Int64
    public let videoTimeMs: Int64
    /// Compact badge caption rendered over the thumbnail, e.g. `"7.4s · 首滴落杯"`.
    public let badgeText: String
    /// `true` when the moment marks a deviation/anomaly (highlighted in warning accent).
    public let isAnomaly: Bool

    public init(
        shotElapsedMs: Int64,
        videoTimeMs: Int64,
        badgeText: String,
        isAnomaly: Bool
    ) {
        self.shotElapsedMs = max(0, shotElapsedMs)
        self.videoTimeMs = max(0, videoTimeMs)
        self.badgeText = badgeText
        self.isAnomaly = isAnomaly
    }

    /// Selects up to `maxCount` (default 4) calibrated moments for the report poster, prioritizing
    /// `.deviation` anomalies first, then `.highlight` milestones, then `.neutral` phases while
    /// maximizing chronological spread across the extraction timeline.
    public static func selectPosterKeyframes(
        from moments: [ShotReviewVideoMoment],
        maxCount: Int = 4
    ) -> [AiReportPosterKeyframeSpec] {
        guard maxCount > 0, !moments.isEmpty else { return [] }

        let chronological = moments.sorted { lhs, rhs in
            if lhs.shotElapsedMs != rhs.shotElapsedMs {
                return lhs.shotElapsedMs < rhs.shotElapsedMs
            }
            return tonePriority(lhs.tone) > tonePriority(rhs.tone)
        }

        let picked: [ShotReviewVideoMoment]
        if chronological.count <= maxCount {
            picked = chronological
        } else {
            var chosen: [ShotReviewVideoMoment] = []
            chosen.reserveCapacity(maxCount)

            let tiers: [[ShotReviewVideoMoment]] = [
                chronological.filter { $0.tone == .deviation },
                chronological.filter { $0.tone == .highlight },
                chronological.filter { $0.tone == .neutral },
            ]

            for tier in tiers {
                let remainingSlots = maxCount - chosen.count
                guard remainingSlots > 0 else { break }
                if tier.count <= remainingSlots {
                    chosen.append(contentsOf: tier)
                } else {
                    chosen.append(contentsOf: selectChronologicallySpread(from: tier, existing: chosen, count: remainingSlots))
                }
            }

            picked = chosen.sorted { $0.shotElapsedMs < $1.shotElapsedMs }
        }

        return picked.map { moment in
            let timeLabel = formatElapsedSeconds(moment.shotElapsedMs)
            let cleanedTitle = moment.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let badge: String
            if cleanedTitle.isEmpty || cleanedTitle == timeLabel {
                badge = timeLabel
            } else {
                badge = "\(timeLabel) · \(cleanedTitle)"
            }
            return AiReportPosterKeyframeSpec(
                shotElapsedMs: moment.shotElapsedMs,
                videoTimeMs: moment.videoTimeMs,
                badgeText: badge,
                isAnomaly: moment.tone == .deviation
            )
        }
    }

    private static func tonePriority(_ tone: ShotReviewMomentTone) -> Int {
        switch tone {
        case .deviation: return 3
        case .highlight: return 2
        case .neutral: return 1
        }
    }

    private static func selectChronologicallySpread(
        from pool: [ShotReviewVideoMoment],
        existing: [ShotReviewVideoMoment],
        count: Int
    ) -> [ShotReviewVideoMoment] {
        guard count > 0, !pool.isEmpty else { return [] }
        guard pool.count > count else { return pool }

        var remaining = pool.sorted { $0.shotElapsedMs < $1.shotElapsedMs }
        var anchors = existing
        var selected: [ShotReviewVideoMoment] = []
        selected.reserveCapacity(count)

        // When no anchors exist yet, seed with the earliest and (if count >= 2) latest endpoints
        // so the selected keyframes naturally span the full shot timeline.
        if anchors.isEmpty {
            let first = remaining.removeFirst()
            selected.append(first)
            anchors.append(first)
            if selected.count < count, !remaining.isEmpty {
                let last = remaining.removeLast()
                selected.append(last)
                anchors.append(last)
            }
        }

        while selected.count < count, !remaining.isEmpty {
            var bestIdx = 0
            var bestMinDist: Int64 = -1
            for (idx, cand) in remaining.enumerated() {
                let minDist = anchors.map { abs($0.shotElapsedMs - cand.shotElapsedMs) }.min() ?? Int64.max
                if minDist > bestMinDist {
                    bestMinDist = minDist
                    bestIdx = idx
                } else if minDist == bestMinDist {
                    if cand.isFromAiText && !remaining[bestIdx].isFromAiText {
                        bestIdx = idx
                    }
                }
            }
            let next = remaining.remove(at: bestIdx)
            selected.append(next)
            anchors.append(next)
        }

        return selected
    }

    private static func formatElapsedSeconds(_ elapsedMs: Int64) -> String {
        let secs = Double(max(0, elapsedMs)) / 1_000.0
        return String(format: "%.1fs", locale: Locale(identifier: "en_US_POSIX"), secs)
    }
}

/// Origin kind of an AI analysis artifact attached to a coffee extraction record.
public enum AiAssociatedReportSource: String, Codable, Equatable, Hashable, Sendable {
    /// Three-line automatic shot review persisted by `ShotReviewAttemptsStore`.
    case autoShotReview
    /// In-depth AI analysis report from `AiAnalysisReportStore` or an active HOYI.AI conversation turn.
    case analysisReport
}

/// Lightweight cross-module/cross-branch bridge item representing any AI review or analysis report
/// associated with a shot (consumable by both `ShotShareWorkbenchView` and `AiReportShareWorkbenchView`,
/// and directly adaptable from `AiAnalysisReportStore` in one line during integration).
public struct AiAssociatedReportItem: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let shotId: String?
    public let title: String
    public let markdownBody: String
    public let modelLabel: String?
    public let createdAtMs: Int64
    public let source: AiAssociatedReportSource

    public init(
        id: String,
        shotId: String? = nil,
        title: String,
        markdownBody: String,
        modelLabel: String? = nil,
        createdAtMs: Int64,
        source: AiAssociatedReportSource = .analysisReport
    ) {
        self.id = id
        self.shotId = shotId
        self.title = title
        self.markdownBody = markdownBody
        self.modelLabel = modelLabel
        self.createdAtMs = max(0, createdAtMs)
        self.source = source
    }
}

/// Lightweight protocol allowing external stores (such as `AiAnalysisReportStore`) to supply
/// persisted AI analysis reports to share workbenches without tight coupling.
public protocol AiAssociatedReportProviding: Sendable {
    @MainActor func associatedReports(forShotId shotId: String) -> [AiAssociatedReportItem]
}

// MARK: - Canvas Dimension & Safe Height Clamping Policy

/// Safety dimension constants and vertical layout budget planner preventing extreme bitmap OOM.
public enum AiReportPosterLayoutLimits {
    public static let canvasWidthPx: Int = 1_080
    public static let minCanvasHeightPx: Int = 1_080
    public static let maxCanvasHeightPx: Int = 16_000

    /// Clamps any computed canvas height into the safe `[minCanvasHeightPx, maxCanvasHeightPx]` pixel range.
    public static func clampCanvasHeight(_ rawHeight: Double) -> Int {
        guard rawHeight.isFinite else { return minCanvasHeightPx }
        let rounded = Int(ceil(rawHeight))
        return min(maxCanvasHeightPx, max(minCanvasHeightPx, rounded))
    }

    public struct VerticalBudgetPlan: Equatable, Sendable {
        public let visibleBlockCount: Int
        public let omittedBlockCount: Int
        public let truncated: Bool
        public let bodyContentHeight: Double
        public let totalCanvasHeight: Int

        public init(
            visibleBlockCount: Int,
            omittedBlockCount: Int,
            truncated: Bool,
            bodyContentHeight: Double,
            totalCanvasHeight: Int
        ) {
            self.visibleBlockCount = visibleBlockCount
            self.omittedBlockCount = omittedBlockCount
            self.truncated = truncated
            self.bodyContentHeight = bodyContentHeight
            self.totalCanvasHeight = totalCanvasHeight
        }
    }

    /// Deterministically fits measured Markdown block heights inside the safe `maxHeight` ceiling,
    /// reserving space for the footer and an optional truncation notice when overflowing.
    public static func planVerticalBudget(
        prefixHeight: Double,
        blockHeights: [Double],
        blockSpacing: Double,
        bodyChromeHeight: Double,
        footerHeight: Double,
        overflowNoticeHeight: Double,
        maxHeight: Double = Double(maxCanvasHeightPx)
    ) -> VerticalBudgetPlan {
        let safePrefix = max(0, prefixHeight.isFinite ? prefixHeight : 0)
        let safeChrome = max(0, bodyChromeHeight.isFinite ? bodyChromeHeight : 0)
        let safeFooter = max(0, footerHeight.isFinite ? footerHeight : 0)
        let safeSpacing = max(0, blockSpacing.isFinite ? blockSpacing : 0)
        let safeNotice = max(0, overflowNoticeHeight.isFinite ? overflowNoticeHeight : 0)
        let safeCeiling = min(Double(maxCanvasHeightPx), max(Double(minCanvasHeightPx), maxHeight.isFinite ? maxHeight : Double(maxCanvasHeightPx)))

        let fullBudgetForBlocks = max(0, safeCeiling - safePrefix - safeChrome - safeFooter)
        let sanitizedHeights = blockHeights.map { max(0, $0.isFinite ? $0 : 0) }

        // Fast path: check whether all blocks fit cleanly without any truncation notice.
        var totalAllBlocks = 0.0
        for (idx, h) in sanitizedHeights.enumerated() {
            totalAllBlocks += (idx > 0 ? safeSpacing : 0) + h
        }

        if totalAllBlocks <= fullBudgetForBlocks {
            let rawTotal = safePrefix + safeChrome + totalAllBlocks + safeFooter
            return VerticalBudgetPlan(
                visibleBlockCount: sanitizedHeights.count,
                omittedBlockCount: 0,
                truncated: false,
                bodyContentHeight: totalAllBlocks,
                totalCanvasHeight: clampCanvasHeight(rawTotal)
            )
        }

        // Overflow path: reserve room for the clean truncation notice so total height never exceeds safeCeiling.
        let truncatedBudget = max(0, fullBudgetForBlocks - safeNotice - safeSpacing)
        var used = 0.0
        var visibleCount = 0
        for (idx, h) in sanitizedHeights.enumerated() {
            let step = (idx > 0 ? safeSpacing : 0) + h
            if used + step <= truncatedBudget {
                used += step
                visibleCount += 1
            } else {
                break
            }
        }

        let omitted = max(0, sanitizedHeights.count - visibleCount)
        let finalBodyHeight = used + (visibleCount > 0 ? safeSpacing : 0) + safeNotice
        let rawTotal = safePrefix + safeChrome + finalBodyHeight + safeFooter
        return VerticalBudgetPlan(
            visibleBlockCount: visibleCount,
            omittedBlockCount: omitted,
            truncated: omitted > 0,
            bodyContentHeight: finalBodyHeight,
            totalCanvasHeight: min(Int(floor(safeCeiling)), clampCanvasHeight(rawTotal))
        )
    }
}

// MARK: - Clean Bounded Markdown AST & Parser for Report Rendering and Plain-Text Export

public enum AiReportInlineSpan: Equatable, Hashable, Sendable {
    case text(String)
    case strong(String)
    case emphasis(String)
    case code(String)
    case strikethrough(String)
    case link(label: String, url: String)

    public var plainString: String {
        switch self {
        case .text(let s), .strong(let s), .emphasis(let s), .code(let s), .strikethrough(let s):
            return s
        case .link(let label, _):
            return label
        }
    }
}

public struct AiReportListItem: Equatable, Hashable, Sendable {
    public let indentLevel: Int
    public let ordinal: Int?
    public let spans: [AiReportInlineSpan]

    public init(indentLevel: Int = 0, ordinal: Int? = nil, spans: [AiReportInlineSpan]) {
        self.indentLevel = max(0, min(3, indentLevel))
        self.ordinal = ordinal
        self.spans = spans
    }
}

public struct AiReportTableKeyValuePair: Equatable, Hashable, Sendable {
    public let keySpans: [AiReportInlineSpan]
    public let valueSpans: [AiReportInlineSpan]

    public init(keySpans: [AiReportInlineSpan], valueSpans: [AiReportInlineSpan]) {
        self.keySpans = keySpans
        self.valueSpans = valueSpans
    }
}

public struct AiReportMarkdownTable: Equatable, Hashable, Sendable {
    public let headerSpans: [[AiReportInlineSpan]]
    public let rowSpans: [[[AiReportInlineSpan]]]

    public init(headerSpans: [[AiReportInlineSpan]], rowSpans: [[[AiReportInlineSpan]]]) {
        self.headerSpans = headerSpans
        self.rowSpans = rowSpans
    }

    public var columnCount: Int { headerSpans.count }

    public var keyValueCards: [[AiReportTableKeyValuePair]] {
        rowSpans.map { row in
            headerSpans.enumerated().map { idx, header in
                let value = idx < row.count ? row[idx] : []
                return AiReportTableKeyValuePair(keySpans: header, valueSpans: value)
            }
        }
    }
}

public enum AiReportMarkdownBlock: Equatable, Hashable, Sendable {
    case heading(level: Int, spans: [AiReportInlineSpan])
    case paragraph([AiReportInlineSpan])
    case bulletList([AiReportListItem])
    case orderedList([AiReportListItem])
    case blockquote([AiReportInlineSpan])
    case table(AiReportMarkdownTable)
    case codeBlock(language: String?, code: String)
    case thematicBreak
}

public struct AiReportMarkdownDocument: Equatable, Hashable, Sendable {
    public let blocks: [AiReportMarkdownBlock]
    public let truncated: Bool

    public init(blocks: [AiReportMarkdownBlock], truncated: Bool) {
        self.blocks = blocks
        self.truncated = truncated
    }
}

/// Linear-time, ReDoS-proof Markdown parser dedicated to exporting clean HD report posters and plain text.
/// Guarantees zero raw `**`, `###`, `__`, `~~`, or raw Markdown link/image bracket syntax leaks into output.
public enum AiReportMarkdownParser {
    public static let maxInputChars = 64_000
    public static let maxBlocks = 600
    public static let maxTableColumns = 12
    public static let maxTableRows = 120

    public static func parse(_ rawInput: String) -> AiReportMarkdownDocument {
        let normalized = rawInput
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var truncated = false
        let boundedInput: String
        if normalized.utf16.count > maxInputChars {
            boundedInput = prefixUTF16(normalized, maxUnits: maxInputChars)
            truncated = true
        } else {
            boundedInput = normalized
        }

        let lines = boundedInput.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [AiReportMarkdownBlock] = []
        var idx = 0

        while idx < lines.count {
            if blocks.count >= maxBlocks {
                truncated = true
                break
            }

            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                idx += 1
                continue
            }

            // 1. Fenced code block
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                idx += 1
                var codeLines: [String] = []
                while idx < lines.count {
                    if lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        idx += 1
                        break
                    }
                    codeLines.append(lines[idx])
                    idx += 1
                }
                blocks.append(.codeBlock(language: lang.isEmpty ? nil : lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // 2. Horizontal thematic break
            if isThematicBreak(trimmed) {
                blocks.append(.thematicBreak)
                idx += 1
                continue
            }

            // 3. ATX Heading (# .. ######)
            if let (level, headingBody) = parseHeading(trimmed) {
                let spans = parseInlineSpans(headingBody)
                if !spans.isEmpty {
                    blocks.append(.heading(level: level, spans: spans))
                }
                idx += 1
                continue
            }

            // 4. GFM Pipe Table
            if idx + 1 < lines.count,
               let headerCells = parseTableRow(line),
               isTableSeparatorRow(lines[idx + 1], expectedColumns: headerCells.count) {
                idx += 2
                var dataRows: [[String]] = []
                while idx < lines.count {
                    let rowLine = lines[idx]
                    let rowTrimmed = rowLine.trimmingCharacters(in: .whitespaces)
                    if rowTrimmed.isEmpty || !rowTrimmed.contains("|") { break }
                    guard let cells = parseTableRow(rowLine) else { break }
                    if dataRows.count < maxTableRows {
                        var padded = Array(cells.prefix(min(headerCells.count, maxTableColumns)))
                        while padded.count < min(headerCells.count, maxTableColumns) {
                            padded.append("")
                        }
                        dataRows.append(padded)
                    } else {
                        truncated = true
                    }
                    idx += 1
                }
                let cappedHeaders = Array(headerCells.prefix(maxTableColumns))
                let parsedHeaders = cappedHeaders.map { parseInlineSpans($0) }
                let parsedRows = dataRows.map { row in row.map { parseInlineSpans($0) } }
                blocks.append(.table(AiReportMarkdownTable(headerSpans: parsedHeaders, rowSpans: parsedRows)))
                continue
            }

            // 5. Blockquote (> ...)
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while idx < lines.count {
                    let t = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    var content = String(t.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    if !content.trimmingCharacters(in: .whitespaces).isEmpty {
                        quoteLines.append(content)
                    }
                    idx += 1
                }
                let spans = parseInlineSpans(quoteLines.joined(separator: "\n"))
                if !spans.isEmpty {
                    blocks.append(.blockquote(spans))
                }
                continue
            }

            // 6. Unordered bullet list
            if parseBulletItem(line) != nil {
                var items: [AiReportListItem] = []
                while idx < lines.count {
                    guard let (indent, text) = parseBulletItem(lines[idx]) else { break }
                    let spans = parseInlineSpans(text)
                    if !spans.isEmpty {
                        items.append(AiReportListItem(indentLevel: indent, ordinal: nil, spans: spans))
                    }
                    idx += 1
                }
                if !items.isEmpty {
                    blocks.append(.bulletList(items))
                }
                continue
            }

            // 7. Ordered list
            if parseOrderedItem(line) != nil {
                var items: [AiReportListItem] = []
                while idx < lines.count {
                    guard let (indent, ordinal, text) = parseOrderedItem(lines[idx]) else { break }
                    let spans = parseInlineSpans(text)
                    if !spans.isEmpty {
                        items.append(AiReportListItem(indentLevel: indent, ordinal: ordinal, spans: spans))
                    }
                    idx += 1
                }
                if !items.isEmpty {
                    blocks.append(.orderedList(items))
                }
                continue
            }

            // 8. Paragraph
            var paraLines: [String] = []
            while idx < lines.count {
                let cur = lines[idx]
                let t = cur.trimmingCharacters(in: .whitespaces)
                if t.isEmpty
                    || t.hasPrefix("```")
                    || t.hasPrefix(">")
                    || isThematicBreak(t)
                    || parseHeading(t) != nil
                    || parseBulletItem(cur) != nil
                    || parseOrderedItem(cur) != nil {
                    break
                }
                if idx + 1 < lines.count,
                   let headers = parseTableRow(cur),
                   isTableSeparatorRow(lines[idx + 1], expectedColumns: headers.count) {
                    break
                }
                paraLines.append(t)
                idx += 1
            }
            let spans = parseInlineSpans(paraLines.joined(separator: "\n"))
            if !spans.isEmpty {
                blocks.append(.paragraph(spans))
            }
        }

        return AiReportMarkdownDocument(blocks: blocks, truncated: truncated)
    }

    /// Parses inline Markdown spans linearly and strips residual stray `**` / `~~` tokens cleanly.
    public static func parseInlineSpans(_ raw: String) -> [AiReportInlineSpan] {
        let chars = Array(raw)
        let count = chars.count
        var idx = 0
        var spans: [AiReportInlineSpan] = []
        var buffer = ""

        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            let cleaned = stripStrayMarkdownMarkers(buffer)
            buffer = ""
            guard !cleaned.isEmpty else { return }
            if case .text(let prev) = spans.last {
                spans[spans.count - 1] = .text(prev + cleaned)
            } else {
                spans.append(.text(cleaned))
            }
        }

        func appendSpan(_ span: AiReportInlineSpan) {
            flushBuffer()
            spans.append(span)
        }

        while idx < count {
            let ch = chars[idx]

            // 1. Escaped markdown punctuation (\*, \#, \_, \`, \[)
            if ch == "\\", idx + 1 < count, isEscapableMarkdownChar(chars[idx + 1]) {
                buffer.append(chars[idx + 1])
                idx += 2
                continue
            }

            // 2. Image syntax `![alt](url)` -> clean alt text only (never raw syntax or remote image)
            if ch == "!", idx + 1 < count, chars[idx + 1] == "[" {
                if let (alt, _, endIdx) = scanLink(chars: chars, from: idx + 1) {
                    let cleanAlt = alt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanAlt.isEmpty {
                        buffer.append(cleanAlt)
                    }
                    idx = endIdx
                    continue
                }
            }

            // 3. Link syntax `[label](url)` -> `.link` using clean display label
            if ch == "[" {
                if let (label, rawURL, endIdx) = scanLink(chars: chars, from: idx) {
                    let cleanLabel = stripStrayMarkdownMarkers(label).trimmingCharacters(in: .whitespacesAndNewlines)
                    let display = cleanLabel.isEmpty ? rawURL : cleanLabel
                    appendSpan(.link(label: display, url: rawURL))
                    idx = endIdx
                    continue
                }
            }

            // 4. Inline code `` `code` ``
            if ch == "`" {
                if let closeIdx = findChar("`", in: chars, from: idx + 1), closeIdx > idx + 1 {
                    let code = String(chars[(idx + 1)..<closeIdx])
                    appendSpan(.code(code))
                    idx = closeIdx + 1
                    continue
                }
            }

            // 5. Bold `**text**` or `__text__`
            if (ch == "*" || ch == "_"), idx + 1 < count, chars[idx + 1] == ch {
                if let closeIdx = findDouble(ch, in: chars, from: idx + 2), closeIdx > idx + 2 {
                    let inner = stripStrayMarkdownMarkers(String(chars[(idx + 2)..<closeIdx]))
                    if !inner.isEmpty {
                        appendSpan(.strong(inner))
                    }
                    idx = closeIdx + 2
                    continue
                }
            }

            // 6. Strikethrough `~~text~~`
            if ch == "~", idx + 1 < count, chars[idx + 1] == "~" {
                if let closeIdx = findDouble("~", in: chars, from: idx + 2), closeIdx > idx + 2 {
                    let inner = stripStrayMarkdownMarkers(String(chars[(idx + 2)..<closeIdx]))
                    if !inner.isEmpty {
                        appendSpan(.strikethrough(inner))
                    }
                    idx = closeIdx + 2
                    continue
                }
            }

            // 7. Italic `*text*` (requires non-space interior so math like `2 * 3` stays untouched)
            if ch == "*" {
                if let closeIdx = findChar("*", in: chars, from: idx + 1),
                   closeIdx > idx + 1,
                   chars[idx + 1] != " ",
                   chars[closeIdx - 1] != " " {
                    let inner = stripStrayMarkdownMarkers(String(chars[(idx + 1)..<closeIdx]))
                    if !inner.isEmpty {
                        appendSpan(.emphasis(inner))
                    }
                    idx = closeIdx + 1
                    continue
                }
            }

            // 8. Italic `_text_` (only outside alphanumeric identifiers so `shot_id` is preserved)
            if ch == "_" {
                let prevIsWord = idx > 0 && isIdentifierChar(chars[idx - 1])
                if !prevIsWord,
                   let closeIdx = findChar("_", in: chars, from: idx + 1),
                   closeIdx > idx + 1,
                   chars[idx + 1] != " ",
                   chars[closeIdx - 1] != " ",
                   !(closeIdx + 1 < count && isIdentifierChar(chars[closeIdx + 1])) {
                    let inner = stripStrayMarkdownMarkers(String(chars[(idx + 1)..<closeIdx]))
                    if !inner.isEmpty {
                        appendSpan(.emphasis(inner))
                    }
                    idx = closeIdx + 1
                    continue
                }
            }

            buffer.append(ch)
            idx += 1
        }

        flushBuffer()
        return spans
    }

    /// Joins spans into clean plain text with zero Markdown punctuation remnants.
    public static func plainText(of spans: [AiReportInlineSpan]) -> String {
        spans.map(\.plainString).joined()
    }

    /// Converts a full Markdown string into cleanly formatted plain text suitable for clipboard sharing.
    public static func plainText(from markdown: String) -> String {
        let document = parse(markdown)
        var sections: [String] = []

        for block in document.blocks {
            switch block {
            case .heading(let level, let spans):
                let title = plainText(of: spans).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                sections.append(level <= 2 ? "【\(title)】" : title)

            case .paragraph(let spans):
                let text = plainText(of: spans).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                sections.append(text)

            case .bulletList(let items):
                let lines = items.compactMap { item -> String? in
                    let body = plainText(of: item.spans).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !body.isEmpty else { return nil }
                    let indent = String(repeating: "  ", count: item.indentLevel)
                    return "\(indent)• \(body)"
                }
                if !lines.isEmpty { sections.append(lines.joined(separator: "\n")) }

            case .orderedList(let items):
                let lines = items.enumerated().compactMap { offset, item -> String? in
                    let body = plainText(of: item.spans).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !body.isEmpty else { return nil }
                    let indent = String(repeating: "  ", count: item.indentLevel)
                    let num = item.ordinal ?? (offset + 1)
                    return "\(indent)\(num). \(body)"
                }
                if !lines.isEmpty { sections.append(lines.joined(separator: "\n")) }

            case .blockquote(let spans):
                let quote = plainText(of: spans).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !quote.isEmpty else { continue }
                let prefixed = quote
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .map { "｜\($0)" }
                    .joined(separator: "\n")
                sections.append(prefixed)

            case .table(let table):
                let cards = table.keyValueCards
                if !cards.isEmpty {
                    let formattedRows = cards.map { pairs in
                        pairs.compactMap { pair -> String? in
                            let k = plainText(of: pair.keySpans).trimmingCharacters(in: .whitespacesAndNewlines)
                            let v = plainText(of: pair.valueSpans).trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !k.isEmpty || !v.isEmpty else { return nil }
                            return k.isEmpty ? v : "\(k)：\(v)"
                        }.joined(separator: " · ")
                    }.filter { !$0.isEmpty }
                    if !formattedRows.isEmpty {
                        sections.append(formattedRows.joined(separator: "\n"))
                    }
                }

            case .codeBlock(_, let code):
                let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                sections.append(trimmed)

            case .thematicBreak:
                sections.append("────────")
            }
        }

        return sections.joined(separator: "\n\n")
    }

    /// Derives a concise clean title from the first Markdown heading when available, otherwise falls back.
    public static func suggestReportTitle(from markdown: String, fallback: String, maxLength: Int = 36) -> String {
        let document = parse(markdown)
        for block in document.blocks {
            if case .heading(_, let spans) = block {
                let candidate = plainText(of: spans)
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty {
                    if candidate.count > maxLength {
                        return String(candidate.prefix(maxLength - 1)) + "…"
                    }
                    return candidate
                }
            }
        }
        return fallback
    }

    /// Formats a 3-line automatic shot review (`ShotReviewAttemptsStore`) into clean structured Markdown.
    public static func formatAutoShotReviewMarkdown(rawText: String, language: AppLanguage) -> String {
        let lines = rawText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count >= 3 else {
            return rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let isZh = (language == .chinese)
        let labels = isZh ? ["亮点", "偏差", "下一杯建议"] : ["Highlight", "Deviation", "Next Cup"]
        var formatted: [String] = [
            "- **\(labels[0])**：\(lines[0])",
            "- **\(labels[1])**：\(lines[1])",
            "- **\(labels[2])**：\(lines[2])",
        ]
        if lines.count > 3 {
            for extra in lines.dropFirst(3) {
                formatted.append("- \(extra)")
            }
        }
        return formatted.joined(separator: "\n")
    }

    // MARK: - Internal Scanners

    private static func stripStrayMarkdownMarkers(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "~~", with: "")
    }

    private static func isEscapableMarkdownChar(_ ch: Character) -> Bool {
        ch == "*" || ch == "_" || ch == "#" || ch == "`" || ch == "[" || ch == "]" || ch == "~" || ch == "\\"
    }

    private static func isIdentifierChar(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber)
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
        var body = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
        // Strip optional closing ATX hashes (`## Title ##`)
        while body.hasSuffix("#") {
            let withoutHash = body.dropLast()
            if withoutHash.last == " " || withoutHash.last == "#" {
                body = String(withoutHash).trimmingCharacters(in: .whitespaces)
            } else {
                break
            }
        }
        return (level, body)
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3 else { return false }
        return stripped.allSatisfy { $0 == "-" }
            || stripped.allSatisfy { $0 == "*" }
            || stripped.allSatisfy { $0 == "_" }
    }

    private static func leadingIndentLevel(_ line: String) -> Int {
        var spaces = 0
        for ch in line {
            if ch == " " { spaces += 1 }
            else if ch == "\t" { spaces += 2 }
            else { break }
        }
        return min(3, spaces / 2)
    }

    private static func parseBulletItem(_ line: String) -> (indent: Int, text: String)? {
        let indent = leadingIndentLevel(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") || trimmed.hasPrefix("• ") {
            return (indent, String(trimmed.dropFirst(2)))
        }
        return nil
    }

    private static func parseOrderedItem(_ line: String) -> (indent: Int, ordinal: Int, text: String)? {
        let indent = leadingIndentLevel(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var cursor = trimmed.startIndex
        var digits = ""
        while cursor < trimmed.endIndex, trimmed[cursor].isASCII, trimmed[cursor].isNumber, digits.count < 6 {
            digits.append(trimmed[cursor])
            cursor = trimmed.index(after: cursor)
        }
        guard !digits.isEmpty,
              let ordinal = Int(digits),
              cursor < trimmed.endIndex,
              (trimmed[cursor] == "." || trimmed[cursor] == ")") else {
            return nil
        }
        let afterPunct = trimmed.index(after: cursor)
        guard afterPunct < trimmed.endIndex, trimmed[afterPunct] == " " else { return nil }
        return (indent, ordinal, String(trimmed[trimmed.index(after: afterPunct)...]))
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

// MARK: - Human-Friendly Puck Physics Digest for Share Posters & Plain Text

public struct AiReportPhysicsDigestItem: Equatable, Hashable, Sendable {
    public let label: String
    public let value: String
    public let detail: String?
    public let isWarning: Bool

    public init(label: String, value: String, detail: String? = nil, isWarning: Bool = false) {
        self.label = label
        self.value = value
        self.detail = detail
        self.isWarning = isWarning
    }
}

public struct AiReportPhysicsDigest: Equatable, Sendable {
    public let sectionTitle: String
    public let statusHeadline: String
    public let statusIsWarning: Bool
    public let statusIsPositive: Bool
    public let items: [AiReportPhysicsDigestItem]
    public let footnote: String

    public var hasDisplayableMetrics: Bool {
        !items.isEmpty
    }

    public static func build(from summary: ShotPhysicsSummary, language: AppLanguage) -> AiReportPhysicsDigest? {
        let hasAny = summary.effectiveSampleCount > 0
            || summary.firstDripSeconds != nil
            || summary.machinePlusPuckRetentionMl != nil
        guard hasAny else { return nil }

        let isZh = (language == .chinese)
        let posix = Locale(identifier: "en_US_POSIX")
        let dash = "—"

        let statusHeadline: String
        let statusIsWarning: Bool
        let statusIsPositive: Bool
        if summary.effectiveSampleCount == 0 {
            statusHeadline = isZh ? "有效主萃取段样本较少" : "Limited main extraction samples"
            statusIsWarning = false
            statusIsPositive = false
        } else if summary.transientChannelSpikeCount == 0 {
            statusHeadline = isZh ? "粉饼均匀 · 未见明显通道" : "Even puck · No channeling spikes"
            statusIsWarning = false
            statusIsPositive = true
        } else if let peakSec = summary.peakChannelSpikeSeconds {
            let peakStr = String(format: "%.1fs", locale: posix, peakSec)
            statusHeadline = isZh
                ? "疑似通道波动 \(summary.transientChannelSpikeCount) 次（峰值 @ \(peakStr)）"
                : "\(summary.transientChannelSpikeCount) flow spike(s) (peak @ \(peakStr))"
            statusIsWarning = true
            statusIsPositive = false
        } else {
            statusHeadline = isZh
                ? "疑似通道波动 \(summary.transientChannelSpikeCount) 次"
                : "\(summary.transientChannelSpikeCount) flow spike(s)"
            statusIsWarning = true
            statusIsPositive = false
        }

        let firstDripValue = summary.firstDripSeconds.map {
            String(format: "%.1f s", locale: posix, $0)
        } ?? dash
        let firstDripDetail: String? = summary.firstDripSeconds == nil
            ? (isZh ? "需连秤净液重" : "Needs scale weight")
            : nil

        let meanRValue = summary.meanPuckResistance.map {
            String(format: "%.2f", locale: posix, $0)
        } ?? dash
        let meanRDetail: String? = {
            if let slope = summary.resistanceSlopePerSec {
                if slope < -0.08 {
                    return isZh ? "阻力下降较快" : "Fast erosion"
                } else if slope > 0.05 {
                    return isZh ? "后段略显偏细" : "Fines tightening"
                }
                return isZh ? "中后段阻力平稳" : "Steady resistance"
            }
            return summary.meanPuckResistance != nil ? "bar/(mL/s)" : nil
        }()

        let channelValue: String = summary.effectiveSampleCount > 0
            ? (summary.transientChannelSpikeCount == 0
                ? (isZh ? "平稳无尖峰" : "Steady")
                : (isZh ? "\(summary.transientChannelSpikeCount) 次尖峰" : "\(summary.transientChannelSpikeCount) spike(s)"))
            : dash
        let channelDetail: String? = summary.peakChannelSpikeSeconds.map {
            isZh
                ? String(format: "出现在 %.1fs 附近", locale: posix, $0)
                : String(format: "Near %.1fs", locale: posix, $0)
        }

        let retentionValue = summary.machinePlusPuckRetentionMl.map {
            String(format: "%.1f mL", locale: posix, $0)
        } ?? dash
        let retentionDetail: String? = summary.machinePlusPuckRetentionMl != nil
            ? (isZh ? "含机内管路与粉饼吸水" : "Includes plumbing & puck")
            : (isZh ? "需连秤净液重" : "Needs scale weight")

        let items: [AiReportPhysicsDigestItem] = [
            AiReportPhysicsDigestItem(
                label: isZh ? "首滴时间" : "First Drip",
                value: firstDripValue,
                detail: firstDripDetail,
                isWarning: false
            ),
            AiReportPhysicsDigestItem(
                label: isZh ? "阻力均值" : "Mean Resistance",
                value: meanRValue,
                detail: meanRDetail,
                isWarning: (summary.resistanceSlopePerSec ?? 0) < -0.12
            ),
            AiReportPhysicsDigestItem(
                label: isZh ? "通道提示" : "Channeling",
                value: channelValue,
                detail: channelDetail,
                isWarning: summary.transientChannelSpikeCount > 0
            ),
            AiReportPhysicsDigestItem(
                label: isZh ? "滞留参考" : "Retention Ref.",
                value: retentionValue,
                detail: retentionDetail,
                isWarning: false
            ),
        ]

        let footnote = isZh
            ? "以上基于萃取有效区实测推算，滞留量包含管路与粉饼吸水，仅供参考。"
            : "Estimated from main extraction telemetry; retention includes machine plumbing and puck absorption."

        return AiReportPhysicsDigest(
            sectionTitle: isZh ? "粉饼状态摘要" : "Puck State Summary",
            statusHeadline: statusHeadline,
            statusIsWarning: statusIsWarning,
            statusIsPositive: statusIsPositive,
            items: items,
            footnote: footnote
        )
    }
}

// MARK: - Platform-Independent Plain-Text Export Formatter

/// Pure-Swift summary payload for formatting clean plain-text AI report exports (tested directly in `HoyiPresentationTests`).
public struct AiReportTextExportPayload: Equatable, Sendable {
    public let title: String
    public let markdownBody: String
    public let dateText: String
    public let modelName: String?
    public let curveName: String?
    public let shotDateText: String?
    public let doseText: String?
    public let yieldText: String?
    public let ratioText: String?
    public let durationText: String?
    public let peakPressureText: String?
    public let temperatureText: String?
    public let beanName: String?
    public let roaster: String?
    public let grindSetting: String?
    public let rating: Int?
    public let flavorNotes: String?
    public let tastingNote: String?
    public let physicsSummary: ShotPhysicsSummary?
    public let shopSignature: String?
    public let language: AppLanguage

    public init(
        title: String,
        markdownBody: String,
        dateText: String,
        modelName: String? = nil,
        curveName: String? = nil,
        shotDateText: String? = nil,
        doseText: String? = nil,
        yieldText: String? = nil,
        ratioText: String? = nil,
        durationText: String? = nil,
        peakPressureText: String? = nil,
        temperatureText: String? = nil,
        beanName: String? = nil,
        roaster: String? = nil,
        grindSetting: String? = nil,
        rating: Int? = nil,
        flavorNotes: String? = nil,
        tastingNote: String? = nil,
        physicsSummary: ShotPhysicsSummary? = nil,
        shopSignature: String? = nil,
        language: AppLanguage = .chinese
    ) {
        self.title = title
        self.markdownBody = markdownBody
        self.dateText = dateText
        self.modelName = modelName
        self.curveName = curveName
        self.shotDateText = shotDateText
        self.doseText = doseText
        self.yieldText = yieldText
        self.ratioText = ratioText
        self.durationText = durationText
        self.peakPressureText = peakPressureText
        self.temperatureText = temperatureText
        self.beanName = beanName
        self.roaster = roaster
        self.grindSetting = grindSetting
        self.rating = rating
        self.flavorNotes = flavorNotes
        self.tastingNote = tastingNote
        self.physicsSummary = physicsSummary
        self.shopSignature = shopSignature
        self.language = language
    }
}

public enum AiReportShareTextFormatter {
    public static func plainTextExport(
        payload: AiReportTextExportPayload,
        options: AiReportShareOptions = AiReportShareOptions()
    ) -> String {
        func nonBlank(_ s: String?) -> String? {
            guard let s else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }

        let isZh = (payload.language == .chinese)
        var sections: [String] = []

        // 1. Studio Header
        let titleText = nonBlank(payload.title) ?? (isZh ? "AI 咖啡分析报告" : "AI Coffee Analysis Report")
        var headerLines = ["☕ \(titleText)"]
        var metaParts: [String] = []
        if let date = nonBlank(payload.dateText) { metaParts.append(date) }
        if let model = nonBlank(payload.modelName) { metaParts.append(model) }
        if !metaParts.isEmpty {
            headerLines.append(metaParts.joined(separator: " · "))
        }
        sections.append(headerLines.joined(separator: "\n"))

        // 2. Optional Extraction Parameters
        if options.includeShotCurve {
            var shotLines: [String] = []
            if let curve = nonBlank(payload.curveName) {
                let shotHeader = isZh ? "萃取配方：\(curve)" : "Profile: \(curve)"
                if let shotDate = nonBlank(payload.shotDateText), shotDate != payload.dateText {
                    shotLines.append("\(shotHeader)（\(shotDate)）")
                } else {
                    shotLines.append(shotHeader)
                }
            }
            var params: [String] = []
            if let dose = nonBlank(payload.doseText), let yield = nonBlank(payload.yieldText) {
                let ratioPart = nonBlank(payload.ratioText).map { " (\($0))" } ?? ""
                params.append("\(dose.replacingOccurrences(of: " ", with: "")) → \(yield.replacingOccurrences(of: " ", with: ""))\(ratioPart)")
            } else {
                if let dose = nonBlank(payload.doseText) { params.append(isZh ? "粉重 \(dose)" : "Dose \(dose)") }
                if let yield = nonBlank(payload.yieldText) { params.append(isZh ? "液重 \(yield)" : "Yield \(yield)") }
            }
            if let duration = nonBlank(payload.durationText) {
                params.append(isZh ? "时长 \(duration)" : "Time \(duration)")
            }
            if let peak = nonBlank(payload.peakPressureText) {
                params.append(isZh ? "峰值 \(peak)" : "Peak \(peak)")
            }
            if let temp = nonBlank(payload.temperatureText) {
                params.append(isZh ? "水温 \(temp)" : "Temp \(temp)")
            }
            if !params.isEmpty {
                shotLines.append(params.joined(separator: " · "))
            }
            if !shotLines.isEmpty {
                sections.append(shotLines.joined(separator: "\n"))
            }
        }

        // 3. Optional Bean & Tasting Card
        if options.includeBeanAndTasting {
            var beanLines: [String] = []
            var beanHeadline: [String] = []
            if let bean = nonBlank(payload.beanName) { beanHeadline.append(bean) }
            if let roaster = nonBlank(payload.roaster) { beanHeadline.append(roaster) }
            if let rating = payload.rating, (1...5).contains(rating) {
                beanHeadline.append(String(repeating: "★", count: rating) + String(repeating: "☆", count: 5 - rating))
            }
            if !beanHeadline.isEmpty {
                beanLines.append((isZh ? "咖啡豆：" : "Bean: ") + beanHeadline.joined(separator: " · "))
            }
            var details: [String] = []
            if let grind = nonBlank(payload.grindSetting) {
                details.append(isZh ? "研磨 \(grind)" : "Grind \(grind)")
            }
            if let flavor = nonBlank(payload.flavorNotes) {
                details.append(isZh ? "风味 \(flavor)" : "Notes \(flavor)")
            }
            if !details.isEmpty {
                beanLines.append(details.joined(separator: " · "))
            }
            if let taste = nonBlank(payload.tastingNote) {
                beanLines.append((isZh ? "品鉴：" : "Tasting: ") + taste)
            }
            if !beanLines.isEmpty {
                sections.append(beanLines.joined(separator: "\n"))
            }
        }

        // 4. Optional Physics Summary
        if options.includePhysicsSummary,
           let summary = payload.physicsSummary,
           let digest = AiReportPhysicsDigest.build(from: summary, language: payload.language) {
            var physLines: [String] = ["\(digest.sectionTitle)：\(digest.statusHeadline)"]
            let metricParts = digest.items.map { "\($0.label) \($0.value)" }
            physLines.append(metricParts.joined(separator: " · "))
            sections.append(physLines.joined(separator: "\n"))
        }

        // 5. Cleaned Report Body (Zero raw ** / ###)
        let cleanBody = AiReportMarkdownParser.plainText(from: payload.markdownBody)
        if !cleanBody.isEmpty {
            sections.append(cleanBody)
        }

        // 6. Optional Signature Footer
        var footerParts: [String] = []
        if options.includeSignature, let sig = nonBlank(payload.shopSignature) {
            footerParts.append(sig)
        }
        footerParts.append(isZh ? "由 OpenHOYI 本地生成" : "Generated locally by OpenHOYI")
        sections.append("— " + footerParts.joined(separator: " · "))

        return sections.joined(separator: "\n\n")
    }
}
