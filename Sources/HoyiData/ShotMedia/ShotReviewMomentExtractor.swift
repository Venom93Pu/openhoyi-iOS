import Foundation

// MARK: - Review Video Moment Models (Feature #1 & #2 Pure-Swift Core)

/// Diagnostic tone assigned to a timeline-anchored shot video moment.
public enum ShotReviewMomentTone: String, Codable, Equatable, Hashable, Sendable {
    /// Positive milestone (e.g., first drip, stream confluence, tiger striping, sweet spot).
    case highlight
    /// Warning or anomaly (e.g., channeling, spraying, blonding, pressure drop, uneven flow).
    case deviation
    /// Neutral phase observation or structural transition.
    case neutral

    fileprivate var priorityRank: Int {
        switch self {
        case .deviation: return 3
        case .highlight: return 2
        case .neutral: return 1
        }
    }
}

/// Calibrated moment linking a shot telemetry timestamp (`shotElapsedMs`) to an exact
/// frame inside the local bottomless video clip (`videoTimeMs`).
public struct ShotReviewVideoMoment: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let shotElapsedMs: Int64
    public let videoTimeMs: Int64
    /// Concise 2–8 character label, e.g. `"首滴落杯"`, `"通道刺穿"`, `"14.2s"`.
    public let title: String
    /// Short single-sentence clause (`<= 72` characters) for video captions and evidence sheets.
    public let excerpt: String
    public let tone: ShotReviewMomentTone
    /// `true` when parsed from AI review/report/chat text; `false` when backfilled from physics/stages.
    public let isFromAiText: Bool

    public init(
        id: String,
        shotElapsedMs: Int64,
        videoTimeMs: Int64,
        title: String,
        excerpt: String,
        tone: ShotReviewMomentTone,
        isFromAiText: Bool
    ) {
        self.id = id
        self.shotElapsedMs = max(0, shotElapsedMs)
        self.videoTimeMs = max(0, videoTimeMs)
        self.title = title
        self.excerpt = excerpt
        self.tone = tone
        self.isFromAiText = isFromAiText
    }
}

// MARK: - Pure-Swift Shot Review Moment Extractor

/// Extracts timeline-calibrated bottomless video moments from bilingual (ZH/EN) AI review text
/// with strict unit filtering, non-clamping overlap checks, deduplication, and physics fallback.
public enum ShotReviewMomentExtractor {
    /// Minimum separation between distinct returned moments (`1.2 s`).
    public static let deduplicationWindowMs: Int64 = 1_200
    /// Maximum length (in Unicode characters) of each moment's single-sentence excerpt.
    public static let maxExcerptLength: Int = 72
    /// Maximum total moments populated when physics fallback backfills sparse AI text.
    public static let physicsFallbackMaxCount: Int = 4

    // MARK: - Compiled ICU Patterns

    /// Matches seconds ranges such as `12.5–15.0s`, `12.5-15.0秒`, `12.5s ~ 15.0s`, `12.5 to 15.0 seconds`.
    private static let secondsRangeRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z.:/°℃%±+\-])(\d{1,3}(?:\.\d{1,2})?)[ \t]*(?:s|sec|secs|seconds|Sec|Secs|Seconds|秒)?[ \t]*(?:[-–—~～]|(?<![A-Za-z])to(?![A-Za-z])|至|到)[ \t]*(\d{1,3}(?:\.\d{1,2})?)[ \t]*(?:s|sec|secs|seconds|Sec|Secs|Seconds|秒)(?![A-Za-z/])"#
    )

    /// Matches `mm:ss` ranges such as `0:12-0:15`, `0:12.5–0:15.0`, `0:12 to 0:15`.
    private static let clockRangeRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z.:/°℃%±+\-])(\d{1,2}):(\d{2})(?:\.(\d{1,2}))?(?:[ \t]*(?:s|sec|secs|seconds|Sec|Secs|Seconds|秒)(?![A-Za-z/]))?[ \t]*(?:[-–—~～]|(?<![A-Za-z])to(?![A-Za-z])|至|到)[ \t]*(\d{1,2}):(\d{2})(?:\.(\d{1,2}))?(?:[ \t]*(?:s|sec|secs|seconds|Sec|Secs|Seconds|秒)(?![A-Za-z/]))?(?![0-9A-Za-z:/])"#
    )

    /// Matches single `mm:ss` timestamps such as `0:14`, `00:07.4`, `1:05`.
    private static let clockSingleRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z.:/°℃%±+\-])(\d{1,2}):(\d{2})(?:\.(\d{1,2}))?(?:[ \t]*(?:s|sec|secs|seconds|Sec|Secs|Seconds|秒)(?![A-Za-z/]))?(?![0-9A-Za-z:/])"#
    )

    /// Matches single second timestamps such as `7.4s`, `14.2秒`, `24.5 sec`, while rejecting `/s`, `g/s`, `mL/s`, `bar/s`, `ms`.
    private static let secondsSingleRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z.:/°℃%±+\-])(\d{1,3}(?:\.\d{1,2})?)[ \t]*(?:s|sec|secs|seconds|Sec|Secs|Seconds|秒)(?![A-Za-z/])"#
    )

    /// Markdown cleanup regexes.
    private static let markdownImageRegex = try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\([^)]*\)"#)
    private static let markdownLinkRegex = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]*\)"#)
    private static let markdownHeadingOrQuotePrefixRegex = try! NSRegularExpression(pattern: #"^(?:[ \t]*#{1,6}[ \t]+|[ \t]*>[ \t]*)+"#)
    private static let markdownListPrefixRegex = try! NSRegularExpression(pattern: #"^[ \t]*(?:[-*+•][ \t]+|\d{1,2}[.)][ \t]+)"#)
    private static let markdownWrapRegex = try! NSRegularExpression(pattern: #"\*\*|__|~~|`"#)
    private static let markdownItalicStarRegex = try! NSRegularExpression(pattern: #"(?<!\*)\*(?!\*)([^*\n]+?)(?<!\*)\*(?!\*)"#)
    private static let horizontalWhitespaceRegex = try! NSRegularExpression(pattern: #"[ \t]+"#)
    private static let isoDatePrefixRegex = try! NSRegularExpression(pattern: #"\d{4}[-/]\d{1,2}[-/]\d{1,2}[ T]$"#)
    private static let forbiddenTrailingUnitRegex = try! NSRegularExpression(
        pattern: #"^(?:[ \t]*/[ \t]*(?:s|sec|g|m[lL]|bar|min|秒)(?![A-Za-z])|[ \t]*(?:°[CF]?|℃|%)|[ \t]+(?:bar(?:/s)?|g/s|m[lL]/s|m[lL]|g|ms|RPM|rpm|格)(?![A-Za-z]))"#
    )

    // MARK: - Public Entry Point

    /// Extracts calibrated review video moments from AI text arrays with optional physics & stage backfill.
    ///
    /// Honesty contract:
    /// - When `!isTimelineCalibrated` or `clipDurationMs <= 0`, returns `[]` without fabricating frame mappings.
    /// - Never clamps out-of-range shot or video timestamps; strictly discards non-overlapping moments.
    public static func extractMoments(
        fromTexts texts: [String],
        shotDurationMs: Int64,
        clipDurationMs: Int64,
        effectiveVideoStartOffsetMs: Int64,
        isTimelineCalibrated: Bool,
        physicsSummary: ShotPhysicsSummary?,
        stageMarkers: [ShotStageMarker] = [],
        maxCount: Int = 6,
        isChinese: Bool = true
    ) -> [ShotReviewVideoMoment] {
        guard isTimelineCalibrated, clipDurationMs > 0, maxCount > 0 else {
            return []
        }

        let effectiveShotDurationMs: Int64 = shotDurationMs > 0
            ? shotDurationMs
            : max(0, effectiveVideoStartOffsetMs + clipDurationMs)
        guard effectiveShotDurationMs > 0 else {
            return []
        }

        // 1. Parse calibrated candidates from AI texts in source order.
        var rawCandidates: [Candidate] = []
        var sourceOrder = 0

        for text in texts where !text.isEmpty {
            let extracted = parseCandidates(
                from: text,
                effectiveShotDurationMs: effectiveShotDurationMs,
                clipDurationMs: clipDurationMs,
                effectiveVideoStartOffsetMs: effectiveVideoStartOffsetMs,
                isChinese: isChinese,
                startingOrder: &sourceOrder
            )
            rawCandidates.append(contentsOf: extracted)
        }

        // 2. Deduplicate AI candidates within 1.2 s (priority: .deviation > .highlight > .neutral, then earlier text).
        var selected = deduplicate(candidates: rawCandidates, limit: maxCount)

        // 3. Physics fallback when AI text yields < 2 calibrated moments and physics/stage context is available.
        if selected.count < 2, (physicsSummary != nil || !stageMarkers.isEmpty) {
            let fallbackLimit = min(maxCount, physicsFallbackMaxCount)
            if selected.count < fallbackLimit {
                let fallbackCandidates = buildPhysicsFallbackCandidates(
                    physicsSummary: physicsSummary,
                    stageMarkers: stageMarkers,
                    effectiveShotDurationMs: effectiveShotDurationMs,
                    clipDurationMs: clipDurationMs,
                    effectiveVideoStartOffsetMs: effectiveVideoStartOffsetMs,
                    isChinese: isChinese,
                    startingOrder: &sourceOrder
                )
                for candidate in fallbackCandidates {
                    guard selected.count < fallbackLimit else { break }
                    let overlapsExisting = selected.contains {
                        abs($0.shotElapsedMs - candidate.shotElapsedMs) <= deduplicationWindowMs
                    }
                    if !overlapsExisting {
                        selected.append(candidate)
                    }
                }
            }
        }

        // 4. Sort chronologically by `shotElapsedMs` and build deterministic public models.
        selected.sort { lhs, rhs in
            if lhs.shotElapsedMs != rhs.shotElapsedMs {
                return lhs.shotElapsedMs < rhs.shotElapsedMs
            }
            if lhs.tone.priorityRank != rhs.tone.priorityRank {
                return lhs.tone.priorityRank > rhs.tone.priorityRank
            }
            return lhs.sourceOrder < rhs.sourceOrder
        }

        return selected.enumerated().map { idx, item in
            let prefix = item.isFromAiText ? "ai" : "phy"
            let id = "\(prefix)-\(item.shotElapsedMs)-\(item.tone.rawValue)-\(idx)"
            return ShotReviewVideoMoment(
                id: id,
                shotElapsedMs: item.shotElapsedMs,
                videoTimeMs: item.videoTimeMs,
                title: item.title,
                excerpt: item.excerpt,
                tone: item.tone,
                isFromAiText: item.isFromAiText
            )
        }
    }

    // MARK: - Internal Candidate & Overlap Math

    private struct Candidate {
        let shotElapsedMs: Int64
        let videoTimeMs: Int64
        let title: String
        let excerpt: String
        let tone: ShotReviewMomentTone
        let isFromAiText: Bool
        let sourceOrder: Int
    }

    private struct RawTimestampMatch {
        let range: NSRange
        let shotElapsedMs: Int64
    }

    private static func mappedVideoTimeMs(
        shotElapsedMs: Int64,
        effectiveShotDurationMs: Int64,
        clipDurationMs: Int64,
        effectiveVideoStartOffsetMs: Int64
    ) -> Int64? {
        guard shotElapsedMs >= 0, shotElapsedMs <= effectiveShotDurationMs else {
            return nil
        }
        let videoTimeMs = shotElapsedMs - effectiveVideoStartOffsetMs
        guard videoTimeMs >= 0, videoTimeMs <= clipDurationMs else {
            return nil
        }
        return videoTimeMs
    }

    private static func deduplicate(candidates: [Candidate], limit: Int) -> [Candidate] {
        guard !candidates.isEmpty, limit > 0 else { return [] }
        let prioritized = candidates.sorted { lhs, rhs in
            if lhs.tone.priorityRank != rhs.tone.priorityRank {
                return lhs.tone.priorityRank > rhs.tone.priorityRank
            }
            if lhs.isFromAiText != rhs.isFromAiText {
                return lhs.isFromAiText && !rhs.isFromAiText
            }
            if lhs.sourceOrder != rhs.sourceOrder {
                return lhs.sourceOrder < rhs.sourceOrder
            }
            return lhs.shotElapsedMs < rhs.shotElapsedMs
        }

        var accepted: [Candidate] = []
        accepted.reserveCapacity(min(limit, prioritized.count))
        for item in prioritized {
            guard accepted.count < limit else { break }
            let nearExisting = accepted.contains {
                abs($0.shotElapsedMs - item.shotElapsedMs) <= deduplicationWindowMs
            }
            if !nearExisting {
                accepted.append(item)
            }
        }
        return accepted
    }

    // MARK: - Text Parsing & Clause Attribution

    private static func parseCandidates(
        from text: String,
        effectiveShotDurationMs: Int64,
        clipDurationMs: Int64,
        effectiveVideoStartOffsetMs: Int64,
        isChinese: Bool,
        startingOrder: inout Int
    ) -> [Candidate] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var candidates: [Candidate] = []

        for line in lines {
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }
            // Skip Markdown table separator rows (`| --- | --- |`) and horizontal rules (`---`).
            if isStructuralRuleLine(trimmedLine) { continue }

            let sentences = splitIntoSentences(trimmedLine)
            for sentence in sentences {
                let matches = findTimestampMatches(in: sentence)
                guard !matches.isEmpty else { continue }

                for (matchIdx, match) in matches.enumerated() {
                    guard let videoTimeMs = mappedVideoTimeMs(
                        shotElapsedMs: match.shotElapsedMs,
                        effectiveShotDurationMs: effectiveShotDurationMs,
                        clipDurationMs: clipDurationMs,
                        effectiveVideoStartOffsetMs: effectiveVideoStartOffsetMs
                    ) else {
                        continue
                    }

                    let rawClause = extractLocalClause(
                        in: sentence,
                        matches: matches,
                        matchIndex: matchIdx
                    )
                    let cleanedClause = cleanMarkdownClause(rawClause)
                    let fallbackExcerpt = formatElapsedSeconds(match.shotElapsedMs)
                    let excerpt = truncateExcerpt(cleanedClause.isEmpty ? fallbackExcerpt : cleanedClause)
                    let (tone, title) = inferToneAndTitle(
                        from: cleanedClause,
                        shotElapsedMs: match.shotElapsedMs,
                        isChinese: isChinese
                    )

                    candidates.append(
                        Candidate(
                            shotElapsedMs: match.shotElapsedMs,
                            videoTimeMs: videoTimeMs,
                            title: title,
                            excerpt: excerpt,
                            tone: tone,
                            isFromAiText: true,
                            sourceOrder: startingOrder
                        )
                    )
                    startingOrder += 1
                }
            }
        }

        return candidates
    }

    private static func findTimestampMatches(in sentence: String) -> [RawTimestampMatch] {
        let ns = sentence as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        var consumedRanges: [NSRange] = []
        var found: [RawTimestampMatch] = []

        func overlapsConsumed(_ range: NSRange) -> Bool {
            consumedRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        // Pass 1: Seconds ranges (`12.5–15.0s`, `12.5-15.0秒`)
        for match in secondsRangeRegex.matches(in: sentence, options: [], range: fullRange) {
            guard !overlapsConsumed(match.range) else { continue }
            guard !hasForbiddenTrailingUnit(in: ns, after: match.range.location + match.range.length) else { continue }
            guard let startSec = parseSecondsNumber(ns.substring(with: match.range(at: 1))),
                  let endSec = parseSecondsNumber(ns.substring(with: match.range(at: 2))),
                  endSec >= startSec else {
                continue
            }
            let startMs = Int64((startSec * 1_000.0).rounded())
            let endMs = Int64((endSec * 1_000.0).rounded())
            let midpointMs = (startMs + endMs) / 2
            consumedRanges.append(match.range)
            found.append(RawTimestampMatch(range: match.range, shotElapsedMs: midpointMs))
        }

        // Pass 2: Clock ranges (`0:12-0:15`, `0:12.5–0:15.0`)
        for match in clockRangeRegex.matches(in: sentence, options: [], range: fullRange) {
            guard !overlapsConsumed(match.range) else { continue }
            guard !hasForbiddenTrailingUnit(in: ns, after: match.range.location + match.range.length) else { continue }
            guard !hasDatePrefix(in: ns, before: match.range.location) else { continue }
            let startMinStr = ns.substring(with: match.range(at: 1))
            let startSecStr = ns.substring(with: match.range(at: 2))
            let startFracStr = match.range(at: 3).location != NSNotFound ? ns.substring(with: match.range(at: 3)) : nil
            let endMinStr = ns.substring(with: match.range(at: 4))
            let endSecStr = ns.substring(with: match.range(at: 5))
            let endFracStr = match.range(at: 6).location != NSNotFound ? ns.substring(with: match.range(at: 6)) : nil
            guard let startMs = parseClockMilliseconds(minStr: startMinStr, secStr: startSecStr, fracStr: startFracStr),
                  let endMs = parseClockMilliseconds(minStr: endMinStr, secStr: endSecStr, fracStr: endFracStr),
                  endMs >= startMs else {
                continue
            }
            let midpointMs = (startMs + endMs) / 2
            consumedRanges.append(match.range)
            found.append(RawTimestampMatch(range: match.range, shotElapsedMs: midpointMs))
        }

        // Pass 3: Single `mm:ss` (`0:14`, `00:07.4`, `1:05`)
        for match in clockSingleRegex.matches(in: sentence, options: [], range: fullRange) {
            guard !overlapsConsumed(match.range) else { continue }
            guard !hasForbiddenTrailingUnit(in: ns, after: match.range.location + match.range.length) else { continue }
            guard !hasDatePrefix(in: ns, before: match.range.location) else { continue }
            let minStr = ns.substring(with: match.range(at: 1))
            let secStr = ns.substring(with: match.range(at: 2))
            let fracStr = match.range(at: 3).location != NSNotFound ? ns.substring(with: match.range(at: 3)) : nil
            // Guard against filter/pour-over ratios like `ratio 1:15` or `粉水比 1:16` when not zero-padded (`01:15`).
            if minStr == "1" && hasRatioPrefix(in: ns, before: match.range.location) {
                continue
            }
            guard let ms = parseClockMilliseconds(minStr: minStr, secStr: secStr, fracStr: fracStr) else {
                continue
            }
            consumedRanges.append(match.range)
            found.append(RawTimestampMatch(range: match.range, shotElapsedMs: ms))
        }

        // Pass 4: Single seconds (`7.4s`, `14.2秒`, `24.5 sec`)
        for match in secondsSingleRegex.matches(in: sentence, options: [], range: fullRange) {
            guard !overlapsConsumed(match.range) else { continue }
            guard !hasForbiddenTrailingUnit(in: ns, after: match.range.location + match.range.length) else { continue }
            guard let secVal = parseSecondsNumber(ns.substring(with: match.range(at: 1))) else {
                continue
            }
            let ms = Int64((secVal * 1_000.0).rounded())
            consumedRanges.append(match.range)
            found.append(RawTimestampMatch(range: match.range, shotElapsedMs: ms))
        }

        found.sort { $0.range.location < $1.range.location }
        return found
    }

    private static func parseSecondsNumber(_ raw: String) -> Double? {
        guard let value = Double(raw), value.isFinite, value >= 0, value <= 600 else {
            return nil
        }
        return value
    }

    private static func parseClockMilliseconds(minStr: String, secStr: String, fracStr: String?) -> Int64? {
        guard let mins = Int64(minStr), let secs = Int64(secStr),
              (0...59).contains(mins), (0...59).contains(secs) else {
            return nil
        }
        var fracMs: Int64 = 0
        if let fracStr, !fracStr.isEmpty {
            guard let fracVal = Int64(fracStr) else { return nil }
            fracMs = (fracStr.count == 1) ? (fracVal * 100) : (fracVal * 10)
        }
        return (mins * 60 + secs) * 1_000 + fracMs
    }

    private static func hasForbiddenTrailingUnit(in text: NSString, after endLocation: Int) -> Bool {
        guard endLocation < text.length else { return false }
        let tailLen = min(16, text.length - endLocation)
        let tail = text.substring(with: NSRange(location: endLocation, length: tailLen))
        let tailRange = NSRange(location: 0, length: (tail as NSString).length)
        return forbiddenTrailingUnitRegex.firstMatch(in: tail, options: [], range: tailRange) != nil
    }

    private static func hasDatePrefix(in text: NSString, before startLocation: Int) -> Bool {
        guard startLocation >= 9 else { return false }
        let prefixStart = max(0, startLocation - 16)
        let prefix = text.substring(with: NSRange(location: prefixStart, length: startLocation - prefixStart))
        let prefixRange = NSRange(location: 0, length: (prefix as NSString).length)
        return isoDatePrefixRegex.firstMatch(in: prefix, options: [], range: prefixRange) != nil
    }

    private static func hasRatioPrefix(in text: NSString, before startLocation: Int) -> Bool {
        guard startLocation > 0 else { return false }
        let prefixStart = max(0, startLocation - 16)
        let prefix = text.substring(with: NSRange(location: prefixStart, length: startLocation - prefixStart)).lowercased()
        let ratioMarkers = ["粉液比", "粉水比", "萃取比", "比例", "ratio"]
        return ratioMarkers.contains { prefix.contains($0) }
    }

    private static func isStructuralRuleLine(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
        guard !stripped.isEmpty else { return true }
        return stripped.allSatisfy { $0 == "-" || $0 == "|" || $0 == ":" || $0 == "=" || $0 == "*" || $0 == "_" }
    }

    private static func splitIntoSentences(_ line: String) -> [String] {
        // Keep Markdown table rows intact so all columns stay contextualized before cleaning.
        if line.contains("|") && line.filter({ $0 == "|" }).count >= 2 {
            return [line]
        }

        let chars = Array(line)
        var result: [String] = []
        var start = 0

        for i in chars.indices {
            let ch = chars[i]
            var isBoundary = false
            if ch == "。" || ch == "！" || ch == "？" || ch == "；" || ch == ";" || ch == "!" || ch == "?" {
                isBoundary = true
            } else if ch == "." {
                let prevIsDigit = i > 0 && chars[i - 1].isASCII && chars[i - 1].isNumber
                let nextIsDigit = (i + 1 < chars.count) && chars[i + 1].isASCII && chars[i + 1].isNumber
                let nextIsSpaceOrEnd = (i + 1 == chars.count) || chars[i + 1] == " " || chars[i + 1] == "\t"
                // Avoid splitting on ordered list prefix like `1. 7.4s ...` or decimal points like `7.4s`.
                let isListOrdinal = prevIsDigit && (i - start <= 2) && chars[start..<i].allSatisfy { $0.isNumber || $0 == " " }
                if !nextIsDigit && nextIsSpaceOrEnd && !isListOrdinal {
                    isBoundary = true
                }
            }

            if isBoundary {
                let piece = String(chars[start...i]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty {
                    result.append(piece)
                }
                start = i + 1
            }
        }

        if start < chars.count {
            let tail = String(chars[start..<chars.count]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty {
                result.append(tail)
            }
        }

        return result.isEmpty ? [line] : result
    }

    private static func extractLocalClause(
        in sentence: String,
        matches: [RawTimestampMatch],
        matchIndex: Int
    ) -> String {
        let target = matches[matchIndex]
        guard matches.count > 1 else {
            return sentence
        }

        let ns = sentence as NSString
        // Split sentence on soft clause dividers (`，`, `,`, `、`) into UTF-16 ranges.
        var segmentRanges: [NSRange] = []
        var segStart = 0
        for idx in 0..<ns.length {
            let unit = ns.character(at: idx)
            // ',' (0x2C), '，' (0xFF0C), '、' (0x3001)
            if unit == 0x2C || unit == 0xFF0C || unit == 0x3001 {
                let len = idx - segStart
                if len > 0 {
                    segmentRanges.append(NSRange(location: segStart, length: len))
                }
                segStart = idx + 1
            }
        }
        if segStart < ns.length {
            segmentRanges.append(NSRange(location: segStart, length: ns.length - segStart))
        }

        if let segIdx = segmentRanges.firstIndex(where: { NSIntersectionRange($0, target.range).length > 0 }) {
            let seg = segmentRanges[segIdx]
            let matchesInSeg = matches.filter { NSIntersectionRange(seg, $0.range).length > 0 }
            if matchesInSeg.count == 1 {
                var chosenRange = seg
                // If this segment is just a bare timestamp lead-in (e.g. "在 7.4s 时") and the
                // immediately following segment has no timestamp of its own, combine them for clarity.
                let segText = ns.substring(with: seg).trimmingCharacters(in: .whitespacesAndNewlines)
                let nonTimestampUnits = max(0, (segText as NSString).length - target.range.length)
                if nonTimestampUnits < 5, segIdx + 1 < segmentRanges.count {
                    let nextSeg = segmentRanges[segIdx + 1]
                    let nextHasMatch = matches.contains { NSIntersectionRange(nextSeg, $0.range).length > 0 }
                    if !nextHasMatch {
                        chosenRange = NSUnionRange(seg, nextSeg)
                    }
                }
                return ns.substring(with: chosenRange)
            }
        }

        // Fallback when multiple timestamps sit inside the same comma-free clause:
        // isolate window between previous match end and next match start.
        let sliceStart: Int = (matchIndex > 0)
            ? (matches[matchIndex - 1].range.location + matches[matchIndex - 1].range.length)
            : 0
        let sliceEnd: Int = (matchIndex + 1 < matches.count)
            ? matches[matchIndex + 1].range.location
            : ns.length
        let clampedStart = min(target.range.location, max(0, sliceStart))
        let clampedEnd = max(target.range.location + target.range.length, min(ns.length, sliceEnd))
        guard clampedEnd > clampedStart else { return sentence }
        return ns.substring(with: NSRange(location: clampedStart, length: clampedEnd - clampedStart))
    }

    private static func cleanMarkdownClause(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // Convert Markdown table pipes into compact dot separators.
        if text.contains("|") {
            let cells = text
                .split(separator: "|", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !cells.isEmpty {
                text = cells.joined(separator: " · ")
            }
        }

        let rangeAll: (String) -> NSRange = { NSRange(location: 0, length: ($0 as NSString).length) }
        text = markdownImageRegex.stringByReplacingMatches(in: text, options: [], range: rangeAll(text), withTemplate: "$1")
        text = markdownLinkRegex.stringByReplacingMatches(in: text, options: [], range: rangeAll(text), withTemplate: "$1")
        text = markdownHeadingOrQuotePrefixRegex.stringByReplacingMatches(in: text, options: [], range: rangeAll(text), withTemplate: "")
        text = markdownListPrefixRegex.stringByReplacingMatches(in: text, options: [], range: rangeAll(text), withTemplate: "")
        text = markdownWrapRegex.stringByReplacingMatches(in: text, options: [], range: rangeAll(text), withTemplate: "")
        text = markdownItalicStarRegex.stringByReplacingMatches(in: text, options: [], range: rangeAll(text), withTemplate: "$1")
        text = horizontalWhitespaceRegex.stringByReplacingMatches(in: text, options: [], range: rangeAll(text), withTemplate: " ")
        text = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—:|：，,、")))
        return text
    }

    private static func truncateExcerpt(_ text: String) -> String {
        guard text.count > maxExcerptLength else { return text }
        let prefix = String(text.prefix(maxExcerptLength - 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix + "…"
    }

    // MARK: - Tone & Concise Title Inference

    private struct KeywordRule {
        let keywords: [String]
        let zhTitle: String
        let enTitle: String
        let requireWordBoundaryForAscii: Bool
    }

    private static let deviationRules: [KeywordRule] = [
        KeywordRule(keywords: ["通道刺穿", "刺穿", "穿孔"], zhTitle: "通道刺穿", enTitle: "Channeling", requireWordBoundaryForAscii: false),
        KeywordRule(keywords: ["通道喷射", "喷射", "飞溅", "呲水", "乱喷", "spray", "spurt", "spritz"], zhTitle: "通道喷射", enTitle: "Spraying", requireWordBoundaryForAscii: true),
        KeywordRule(keywords: ["通道", "沟流", "channel"], zhTitle: "通道异常", enTitle: "Channeling", requireWordBoundaryForAscii: false),
        KeywordRule(keywords: ["偏流", "偏心", "跑偏", "歪斜", "uneven", "off-center", "asymmetric"], zhTitle: "偏流不均", enTitle: "Uneven", requireWordBoundaryForAscii: true),
        KeywordRule(keywords: ["断流", "停滞", "stutter", "stall"], zhTitle: "断流波动", enTitle: "Stutter", requireWordBoundaryForAscii: true),
        KeywordRule(keywords: ["泛白", "发白", "变淡", "稀释", "blond", "pale", "watery"], zhTitle: "尾段泛白", enTitle: "Blonding", requireWordBoundaryForAscii: false),
        KeywordRule(keywords: ["失压", "掉压", "泄压", "pressure drop", "resistance drop", "flow drop", "drop"], zhTitle: "失压波动", enTitle: "Drop", requireWordBoundaryForAscii: true),
        KeywordRule(keywords: ["偏快", "过快", "流速飙升", "暴走", "fast", "gush", "rush"], zhTitle: "流速偏快", enTitle: "Fast Flow", requireWordBoundaryForAscii: true),
        KeywordRule(keywords: ["过萃", "苦涩", "杂味", "焦苦", "over-extract", "overextract", "bitter", "astringent"], zhTitle: "过萃风险", enTitle: "Over-Ext", requireWordBoundaryForAscii: false),
        KeywordRule(keywords: ["偏慢", "堵粉", "欠萃", "chok", "under-extract", "underextract"], zhTitle: "萃取偏慢", enTitle: "Slow", requireWordBoundaryForAscii: false),
    ]

    private static let highlightRules: [KeywordRule] = [
        KeywordRule(keywords: ["首滴", "初滴", "first drip", "first drop"], zhTitle: "首滴落杯", enTitle: "First Drip", requireWordBoundaryForAscii: false),
        KeywordRule(keywords: ["汇合", "聚拢", "收束", "居中", "confluence", "coalesce", "converge"], zhTitle: "中心汇合", enTitle: "Confluence", requireWordBoundaryForAscii: false),
        KeywordRule(keywords: ["老鼠尾", "鼠尾", "虎斑", "虎纹", "tiger", "mouse tail", "mousetail"], zhTitle: "虎斑鼠尾", enTitle: "Tiger Tail", requireWordBoundaryForAscii: false),
        KeywordRule(keywords: ["甜感", "糖浆", "醇厚", "绵密", "sweet spot", "sweet", "syrup"], zhTitle: "甜感高光", enTitle: "Sweet Spot", requireWordBoundaryForAscii: true),
        KeywordRule(keywords: ["顺滑", "稳定", "均匀", "平衡", "smooth", "balanced", "steady", "stable"], zhTitle: "稳定顺滑", enTitle: "Smooth", requireWordBoundaryForAscii: true),
    ]

    private static let neutralRules: [KeywordRule] = [
        KeywordRule(keywords: ["预浸泡", "预浸", "pre-infusion", "preinfusion", "bloom"], zhTitle: "预浸泡", enTitle: "Pre-Infuse", requireWordBoundaryForAscii: true),
        KeywordRule(keywords: ["建压", "升压", "ramp"], zhTitle: "建压段", enTitle: "Ramp", requireWordBoundaryForAscii: true),
        KeywordRule(keywords: ["尾段", "收尾", "停机", "tail", "stop"], zhTitle: "收尾段", enTitle: "Stop Tail", requireWordBoundaryForAscii: true),
        KeywordRule(keywords: ["阶段", "切段", "stage", "phase"], zhTitle: "阶段切换", enTitle: "Stage", requireWordBoundaryForAscii: true),
    ]

    private static let zhNegationPrefixes = [
        "未出现", "无明显", "未见", "没有", "并无", "并非", "不易", "避免", "消除", "改善", "无", "未",
    ]
    private static let enNegationPrefixes = [
        "no sign of ", "no obvious ", "no visible ", "free of ", "without ", "avoid ", "zero ", "not ", "no ",
    ]

    private static func inferToneAndTitle(
        from clause: String,
        shotElapsedMs: Int64,
        isChinese: Bool
    ) -> (ShotReviewMomentTone, String) {
        let lower = clause.lowercased()

        // 1. Check deviation keywords (guarding against explicit negations like "无通道" / "no channeling"
        //    and excluding benign "first drop" from matching generic "drop").
        for rule in deviationRules {
            if matchesAnyKeyword(in: lower, rule: rule, guardNegation: true, guardFirstDrop: true) {
                return (.deviation, isChinese ? rule.zhTitle : rule.enTitle)
            }
        }

        // 2. Check highlight keywords.
        for rule in highlightRules {
            if matchesAnyKeyword(in: lower, rule: rule, guardNegation: false, guardFirstDrop: false) {
                return (.highlight, isChinese ? rule.zhTitle : rule.enTitle)
            }
        }

        // 3. Neutral semantic tags or concise timestamp fallback (`14.2s`).
        for rule in neutralRules {
            if matchesAnyKeyword(in: lower, rule: rule, guardNegation: false, guardFirstDrop: false) {
                return (.neutral, isChinese ? rule.zhTitle : rule.enTitle)
            }
        }

        return (.neutral, formatElapsedSeconds(shotElapsedMs))
    }

    private static func matchesAnyKeyword(
        in lowerText: String,
        rule: KeywordRule,
        guardNegation: Bool,
        guardFirstDrop: Bool
    ) -> Bool {
        for keyword in rule.keywords {
            var searchStart = lowerText.startIndex
            while let range = lowerText.range(of: keyword, options: [], range: searchStart..<lowerText.endIndex) {
                searchStart = range.upperBound

                if rule.requireWordBoundaryForAscii && keyword.unicodeScalars.allSatisfy(\.isASCII) {
                    if !hasAsciiWordBoundary(in: lowerText, range: range) {
                        continue
                    }
                }

                if guardFirstDrop && keyword == "drop" {
                    let prefix = lowerText[..<range.lowerBound]
                    if prefix.hasSuffix("first ") || prefix.hasSuffix("initial ")
                        || prefix.hasSuffix("coffee ") || prefix.hasSuffix("espresso ") {
                        continue
                    }
                }

                if guardNegation && isNegated(in: lowerText, before: range.lowerBound) {
                    continue
                }

                return true
            }
        }
        return false
    }

    private static func hasAsciiWordBoundary(in text: String, range: Range<String.Index>) -> Bool {
        if range.lowerBound > text.startIndex {
            let prev = text[text.index(before: range.lowerBound)]
            if prev.isASCII && (prev.isLetter || prev.isNumber) {
                return false
            }
        }
        if range.upperBound < text.endIndex {
            let next = text[range.upperBound]
            if next.isASCII && (next.isLetter || next.isNumber) {
                return false
            }
        }
        return true
    }

    private static func isNegated(in lowerText: String, before index: String.Index) -> Bool {
        let prefix = lowerText[..<index]
        // Restrict negation scope to the local clause (stop at punctuation or contrast conjunctions).
        let clauseBreaks = CharacterSet(charactersIn: "，,。；;！!？?()（）[]【】")
        var windowStart = prefix.startIndex
        var cursor = prefix.endIndex
        while cursor > prefix.startIndex {
            let prev = prefix.index(before: cursor)
            if prefix[prev].unicodeScalars.allSatisfy({ clauseBreaks.contains($0) }) {
                windowStart = cursor
                break
            }
            cursor = prev
        }

        let localClause = String(prefix[windowStart...])
        // Contrastive words break negation scope (e.g. "无通道但喷射").
        let contrastSplits = ["但是", "但", "不过", "却", "而", "however ", "but "]
        var effectiveClause = localClause
        for marker in contrastSplits {
            if let r = effectiveClause.range(of: marker, options: .backwards) {
                effectiveClause = String(effectiveClause[r.upperBound...])
            }
        }
        let effectiveZhTail = String(effectiveClause.suffix(8)).trimmingCharacters(in: .whitespaces)
        if !effectiveZhTail.isEmpty {
            for zhNeg in zhNegationPrefixes where effectiveZhTail.contains(zhNeg) {
                return true
            }
        }

        let effectiveEnTail = String(effectiveClause.suffix(28))
        for enNeg in enNegationPrefixes {
            if effectiveEnTail.contains(enNeg) {
                return true
            }
        }
        return false
    }

    // MARK: - Physics & Stage Fallback

    private static func buildPhysicsFallbackCandidates(
        physicsSummary: ShotPhysicsSummary?,
        stageMarkers: [ShotStageMarker],
        effectiveShotDurationMs: Int64,
        clipDurationMs: Int64,
        effectiveVideoStartOffsetMs: Int64,
        isChinese: Bool,
        startingOrder: inout Int
    ) -> [Candidate] {
        var out: [Candidate] = []

        func appendIfValid(
            shotElapsedMs: Int64,
            tone: ShotReviewMomentTone,
            title: String,
            excerpt: String
        ) {
            guard let videoTimeMs = mappedVideoTimeMs(
                shotElapsedMs: shotElapsedMs,
                effectiveShotDurationMs: effectiveShotDurationMs,
                clipDurationMs: clipDurationMs,
                effectiveVideoStartOffsetMs: effectiveVideoStartOffsetMs
            ) else {
                return
            }
            out.append(
                Candidate(
                    shotElapsedMs: shotElapsedMs,
                    videoTimeMs: videoTimeMs,
                    title: title,
                    excerpt: truncateExcerpt(excerpt),
                    tone: tone,
                    isFromAiText: false,
                    sourceOrder: startingOrder
                )
            )
            startingOrder += 1
        }

        // 1. Transient channeling spike (highest diagnostic priority).
        if let summary = physicsSummary,
           summary.transientChannelSpikeCount > 0,
           let spikeSec = summary.peakChannelSpikeSeconds,
           spikeSec.isFinite, spikeSec >= 0 {
            let ms = Int64((spikeSec * 1_000.0).rounded())
            let tStr = formatElapsedSeconds(ms)
            appendIfValid(
                shotElapsedMs: ms,
                tone: .deviation,
                title: isChinese ? "通道脉冲" : "Spike",
                excerpt: isChinese
                    ? "物理诊断在 \(tStr) 检测到瞬态通道波动（共 \(summary.transientChannelSpikeCount) 次）"
                    : "Physics detected channeling spike at \(tStr) (\(summary.transientChannelSpikeCount)×)"
            )
        }

        // 2. First drip & +3.0s confluence window.
        if let summary = physicsSummary,
           let firstDripSec = summary.firstDripSeconds,
           firstDripSec.isFinite, firstDripSec >= 0 {
            let firstDripMs = Int64((firstDripSec * 1_000.0).rounded())
            let fdStr = formatElapsedSeconds(firstDripMs)
            appendIfValid(
                shotElapsedMs: firstDripMs,
                tone: .highlight,
                title: isChinese ? "首滴落杯" : "First Drip",
                excerpt: isChinese
                    ? "电子秤在 \(fdStr) 捕捉到首滴出液"
                    : "Scale detected first drip at \(fdStr)"
            )

            let confluenceMs = Int64(((firstDripSec + 3.0) * 1_000.0).rounded())
            let confStr = formatElapsedSeconds(confluenceMs)
            appendIfValid(
                shotElapsedMs: confluenceMs,
                tone: .highlight,
                title: isChinese ? "中心汇合" : "Confluence",
                excerpt: isChinese
                    ? "首滴后约 3s（\(confStr)）观察液柱汇合与鼠尾形态"
                    : "~3s after first drip (\(confStr)): check stream confluence"
            )
        }

        // 3. Stop-tail frame near 90% of shot duration.
        if effectiveShotDurationMs >= 5_000 {
            let tailMs = Int64((Double(effectiveShotDurationMs) * 0.90).rounded())
            let tailStr = formatElapsedSeconds(tailMs)
            appendIfValid(
                shotElapsedMs: tailMs,
                tone: .neutral,
                title: isChinese ? "收尾液色" : "Stop Tail",
                excerpt: isChinese
                    ? "尾段 \(tailStr) 观察液柱变淡与停机前稳定性"
                    : "Late tail at \(tailStr): inspect blonding before stop"
            )
        }

        // 4. Persisted stage markers (prefer transitions after start, then earliest).
        let orderedMarkers = stageMarkers.sorted { lhs, rhs in
            let lhsLater = lhs.elapsedMs > 500
            let rhsLater = rhs.elapsedMs > 500
            if lhsLater != rhsLater { return lhsLater && !rhsLater }
            return lhs.elapsedMs < rhs.elapsedMs
        }
        for marker in orderedMarkers {
            let tStr = formatElapsedSeconds(marker.elapsedMs)
            let cleanedSummary = cleanMarkdownClause(marker.summary)
            let excerpt: String
            if !cleanedSummary.isEmpty {
                excerpt = "\(tStr) · \(cleanedSummary)"
            } else {
                excerpt = isChinese
                    ? "\(tStr) 切入第 \(marker.stageNumber) 阶段"
                    : "Entered stage \(marker.stageNumber) at \(tStr)"
            }
            appendIfValid(
                shotElapsedMs: marker.elapsedMs,
                tone: .neutral,
                title: isChinese ? "第\(marker.stageNumber)段" : "Stage \(marker.stageNumber)",
                excerpt: excerpt
            )
        }

        return out
    }

    // MARK: - Formatting

    internal static func formatElapsedSeconds(_ elapsedMs: Int64) -> String {
        let secs = Double(max(0, elapsedMs)) / 1_000.0
        return String(format: "%.1fs", locale: Locale(identifier: "en_US_POSIX"), secs)
    }
}
