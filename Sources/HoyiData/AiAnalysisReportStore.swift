import Foundation
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Persistent AI Analysis Report Model

/// Standalone, portable AI analysis report persisted in `<root>/files/ai_analysis_reports_v1.json`
/// and incrementally synced across devices via `devices/<deviceId>/ai_reports.json`.
///
/// Security invariants:
/// - Plaintext Markdown + lightweight coffee metadata only.
/// - Strictly NEVER stores API keys, Keychain tokens, credential epochs, or binary image payloads.
/// - Readable and shareable on every peer device even when that device has no API key configured.
public struct AiAnalysisReport: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var shotId: String?
    public var title: String
    public var markdownBody: String
    public var curveId: String?
    public var curveName: String?
    public var beanName: String?
    public var modelId: String?
    public let createdAtMs: Int64
    public var updatedAtMs: Int64
    public var isPinned: Bool

    public init(
        id: String = AiAnalysisReport.newId(),
        shotId: String? = nil,
        title: String,
        markdownBody: String,
        curveId: String? = nil,
        curveName: String? = nil,
        beanName: String? = nil,
        modelId: String? = nil,
        createdAtMs: Int64,
        updatedAtMs: Int64? = nil,
        isPinned: Bool = false
    ) {
        self.id = id
        self.shotId = shotId
        self.title = title
        self.markdownBody = markdownBody
        self.curveId = curveId
        self.curveName = curveName
        self.beanName = beanName
        self.modelId = modelId
        let safeCreated = max(0, createdAtMs)
        self.createdAtMs = safeCreated
        self.updatedAtMs = max(safeCreated, updatedAtMs ?? safeCreated)
        self.isPinned = isPinned
    }

    public static func newId() -> String {
        "rep-\(UUID().uuidString.lowercased())"
    }

    /// Builds a deterministic report ID derived from an AI transcript message ID for idempotent upsert.
    public static func reportId(forMessageId messageId: String) -> String {
        let filtered = messageId.unicodeScalars.filter { scalar in
            (scalar.value >= 48 && scalar.value <= 57)      // 0-9
                || (scalar.value >= 65 && scalar.value <= 90) // A-Z
                || (scalar.value >= 97 && scalar.value <= 122) // a-z
                || scalar == "-" || scalar == "_"
        }
        let cleaned = String(String.UnicodeScalarView(filtered)).prefix(72)
        if cleaned.isEmpty {
            return newId()
        }
        return "rep-\(cleaned)"
    }

    /// Determines whether an assistant reply represents a meaningful analysis worth persisting
    /// independently for history recall, long-image sharing, and cross-device sync.
    public static func shouldPersistAssistantReply(
        text: String,
        shotId: String?,
        toolCallCount: Int = 0
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // Scoped single-shot deep analysis replies are always persisted unless trivially short.
        if let shotId, !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return trimmed.count >= 24
        }

        // Substantive multi-paragraph or analytical replies without a single bound shot.
        if trimmed.count >= 120 {
            return true
        }
        if toolCallCount > 0 && trimmed.count >= 60 {
            return true
        }
        let hasStructuredMarkdown = trimmed.contains("\n## ")
            || trimmed.contains("\n### ")
            || trimmed.hasPrefix("## ")
            || trimmed.hasPrefix("### ")
            || (trimmed.contains("\n- ") && trimmed.contains("\n"))
        return hasStructuredMarkdown && trimmed.count >= 80
    }

    /// Derives a clean, concise single-line report title from Markdown headings, shot metadata, or user prompt.
    public static func deriveTitle(
        fromMarkdown markdown: String,
        shotCurveName: String? = nil,
        beanName: String? = nil,
        userPrompt: String? = nil,
        localeIsZh: Bool = true
    ) -> String {
        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .prefix(8)

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("#") else { continue }
            let stripped = stripMarkdownFormatting(trimmed)
            if stripped.count >= 3 {
                return clampSingleLine(stripped, maxChars: 64)
            }
        }

        let cleanCurve = shotCurveName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBean = beanName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanCurve, !cleanCurve.isEmpty {
            if let cleanBean, !cleanBean.isEmpty {
                let prefix = localeIsZh ? "单杯分析" : "Shot Analysis"
                return clampSingleLine("\(prefix) · \(cleanBean) · \(cleanCurve)", maxChars: 64)
            }
            let prefix = localeIsZh ? "单杯分析" : "Shot Analysis"
            return clampSingleLine("\(prefix) · \(cleanCurve)", maxChars: 64)
        }

        if let userPrompt {
            let firstPromptLine = userPrompt
                .replacingOccurrences(of: "\r\n", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: true)
                .first
                .map { stripMarkdownFormatting(String($0)) } ?? ""
            if firstPromptLine.count >= 4 {
                return clampSingleLine(firstPromptLine, maxChars: 48)
            }
        }

        return localeIsZh ? "AI 萃取分析报告" : "AI Coffee Analysis Report"
    }

    private static func stripMarkdownFormatting(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("#") {
            text.removeFirst()
        }
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: "__", with: "")
        text = text.replacingOccurrences(of: "`", with: "")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func clampSingleLine(_ text: String, maxChars: Int) -> String {
        let flattened = text
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flattened.count > maxChars else { return flattened }
        return String(flattened.prefix(maxChars - 1)) + "…"
    }
}

public struct AiAnalysisReportsDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public var reports: [AiAnalysisReport]
    public var tombstones: [SyncTombstone]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        reports: [AiAnalysisReport] = [],
        tombstones: [SyncTombstone] = []
    ) {
        self.schemaVersion = schemaVersion
        self.reports = reports
        self.tombstones = tombstones
    }
}

public enum AiAnalysisReportStoreError: Error, Equatable, Sendable {
    case invalidReport(String)
    case symlinkDetected
    case corruptedStore(String)
    case persistenceFailed(String)
}

// MARK: - Standalone Persistent Store (`files/ai_analysis_reports_v1.json`)

/// Atomic, fail-closed actor managing `<root>/files/ai_analysis_reports_v1.json`.
///
/// Guarantees:
/// - Independent of Keychain/API keys so reports remain readable & syncable on every device.
/// - Defense-in-depth scrubbing removes accidental inline base64 binaries and API key tokens.
/// - Retains up to `maxReports` (500), prioritizing `isPinned == true` then newest `updatedAtMs`.
/// - Explicit deletions emit durable `SyncTombstone` entries for multi-device propagation.
/// - Rejects symlinks and writes atomically with `F_FULLFSYNC` via `DurableFileStore`.
public actor AiAnalysisReportStore {
    public static let fileName = "ai_analysis_reports_v1.json"
    public static let maxReports = 500
    public static let maxTombstones = 1_000
    public static let maxBodyUTF8Bytes = 256 * 1024
    public static let maxTitleChars = 120
    public static let maxMetadataChars = 120
    public static let maxFileBytes = 16 * 1024 * 1024

    private static let reportIdRegex = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9_-]{1,96}\z"#)
    private static let inlineBinaryDataURIRegex = try! NSRegularExpression(
        pattern: #"data:(?:image|application/pdf|application/octet-stream)[^;\s"']*;base64,[A-Za-z0-9+/=\r\n]{24,}"#,
        options: [.caseInsensitive]
    )
    private static let apiKeyTokenRegex = try! NSRegularExpression(
        pattern: #"\b(?:sk-ant-[A-Za-z0-9_-]{12,}|sk-[A-Za-z0-9_-]{16,}|AIza[A-Za-z0-9_-]{20,})\b"#
    )

    public let fileURL: URL
    private let clock: @Sendable () -> Int64
    private var loaded: Result<AiAnalysisReportsDocument, AiAnalysisReportStoreError>

    public init(
        sandbox: StorageSandbox,
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.init(
            fileURL: sandbox.filesDirectory.appendingPathComponent(Self.fileName),
            clock: clock
        )
    }

    public init(
        fileURL: URL,
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.fileURL = fileURL.standardizedFileURL
        self.clock = clock
        self.loaded = Self.loadFromDiskSync(at: self.fileURL)
    }

    public var isCorrupted: Bool {
        if case .failure = loaded { return true }
        return false
    }

    public func reloadFromDisk() {
        loaded = Self.loadFromDiskSync(at: fileURL)
    }

    public func allReports() -> [AiAnalysisReport] {
        guard case .success(let doc) = loaded else { return [] }
        return Self.sortedForDisplay(doc.reports)
    }

    public func allTombstones() -> [SyncTombstone] {
        guard case .success(let doc) = loaded else { return [] }
        return doc.tombstones.sorted { $0.id < $1.id }
    }

    public func report(id: String) -> AiAnalysisReport? {
        guard case .success(let doc) = loaded else { return nil }
        return doc.reports.first(where: { $0.id == id })
    }

    public func reports(forShotId shotId: String) -> [AiAnalysisReport] {
        let trimmed = shotId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, case .success(let doc) = loaded else { return [] }
        return Self.sortedForDisplay(doc.reports.filter { $0.shotId == trimmed })
    }

    /// Inserts or updates a report, scrubbing sensitive/binary inline content and enforcing the 500-report cap.
    @discardableResult
    public func upsert(_ rawReport: AiAnalysisReport) throws -> AiAnalysisReport {
        var doc = try loaded.get()
        var sanitized = try Self.sanitize(rawReport)

        if let existingIdx = doc.reports.firstIndex(where: { $0.id == sanitized.id }) {
            let existing = doc.reports[existingIdx]
            sanitized = AiAnalysisReport(
                id: existing.id,
                shotId: sanitized.shotId ?? existing.shotId,
                title: sanitized.title,
                markdownBody: sanitized.markdownBody,
                curveId: sanitized.curveId ?? existing.curveId,
                curveName: sanitized.curveName ?? existing.curveName,
                beanName: sanitized.beanName ?? existing.beanName,
                modelId: sanitized.modelId ?? existing.modelId,
                createdAtMs: min(existing.createdAtMs, sanitized.createdAtMs),
                updatedAtMs: max(sanitized.updatedAtMs, existing.updatedAtMs),
                isPinned: sanitized.isPinned || existing.isPinned
            )
            doc.reports[existingIdx] = sanitized
        } else {
            doc.reports.append(sanitized)
        }

        // Clear any older tombstone if resurrected at a strictly newer timestamp.
        doc.tombstones.removeAll { $0.id == sanitized.id && sanitized.updatedAtMs > $0.deletedAtMs }
        doc.reports = Self.enforceReportCap(doc.reports)
        try persist(doc)
        return sanitized
    }

    @discardableResult
    public func setPinned(
        id: String,
        isPinned: Bool,
        updatedAtMs: Int64? = nil
    ) throws -> AiAnalysisReport? {
        var doc = try loaded.get()
        guard let idx = doc.reports.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let ts = max(doc.reports[idx].updatedAtMs + 1, updatedAtMs ?? clock())
        doc.reports[idx].isPinned = isPinned
        doc.reports[idx].updatedAtMs = ts
        doc.reports = Self.enforceReportCap(doc.reports)
        try persist(doc)
        return doc.reports.first(where: { $0.id == id })
    }

    /// Soft-deletes a report by ID and records a durable `SyncTombstone` for cross-device deletion propagation.
    @discardableResult
    public func delete(
        id: String,
        deletedAtMs: Int64? = nil,
        deletedByDeviceId: String = "local"
    ) throws -> Bool {
        guard Self.isValidReportId(id) else { return false }
        var doc = try loaded.get()
        let existed = doc.reports.contains(where: { $0.id == id })
        doc.reports.removeAll { $0.id == id }

        let ts = max(0, deletedAtMs ?? clock())
        let tombstone = SyncTombstone(id: id, deletedAtMs: ts, deletedByDeviceId: deletedByDeviceId)
        if let existingTombIdx = doc.tombstones.firstIndex(where: { $0.id == id }) {
            if ts >= doc.tombstones[existingTombIdx].deletedAtMs {
                doc.tombstones[existingTombIdx] = tombstone
            }
        } else {
            doc.tombstones.append(tombstone)
        }
        doc.tombstones = Self.enforceTombstoneCap(doc.tombstones)
        try persist(doc)
        return existed
    }

    /// Atomically replaces disk contents with merged cross-device sync output.
    public func replaceFromSync(
        reports: [AiAnalysisReport],
        tombstones: [SyncTombstone]
    ) throws {
        var sanitizedReports: [AiAnalysisReport] = []
        sanitizedReports.reserveCapacity(reports.count)
        for report in reports {
            if let clean = try? Self.sanitize(report) {
                sanitizedReports.append(clean)
            }
        }
        let doc = AiAnalysisReportsDocument(
            schemaVersion: AiAnalysisReportsDocument.currentSchemaVersion,
            reports: Self.enforceReportCap(sanitizedReports),
            tombstones: Self.enforceTombstoneCap(tombstones)
        )
        try persist(doc)
    }

    // MARK: - Validation, Scrubbing & Ordering Helpers

    public static func isValidReportId(_ id: String) -> Bool {
        guard !id.isEmpty, !id.contains("\n"), !id.contains("\r") else { return false }
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        return reportIdRegex.firstMatch(in: id, options: [], range: range) != nil
    }

    public static func sanitize(_ report: AiAnalysisReport) throws -> AiAnalysisReport {
        let trimmedId = report.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidReportId(trimmedId) else {
            throw AiAnalysisReportStoreError.invalidReport("invalid report id")
        }

        let cleanBody = truncateUTF8(
            scrubSensitiveAndBinaryInlineContent(report.markdownBody).trimmingCharacters(in: .whitespacesAndNewlines),
            maxBytes: maxBodyUTF8Bytes
        )
        guard !cleanBody.isEmpty else {
            throw AiAnalysisReportStoreError.invalidReport("markdownBody must not be empty")
        }

        let rawTitle = scrubSensitiveAndBinaryInlineContent(report.title)
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = rawTitle.isEmpty
            ? AiAnalysisReport.deriveTitle(fromMarkdown: cleanBody)
            : String(rawTitle.prefix(maxTitleChars))

        let cleanShotId: String? = report.shotId.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return ShotHistoryStore.isValidShotId(trimmed) ? trimmed : nil
        }

        func cleanOptionalMeta(_ value: String?) -> String? {
            guard let value else { return nil }
            let scrubbed = scrubSensitiveAndBinaryInlineContent(value)
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return scrubbed.isEmpty ? nil : String(scrubbed.prefix(maxMetadataChars))
        }

        let safeCreated = max(0, report.createdAtMs)
        let safeUpdated = max(safeCreated, report.updatedAtMs)

        return AiAnalysisReport(
            id: trimmedId,
            shotId: cleanShotId,
            title: cleanTitle,
            markdownBody: cleanBody,
            curveId: cleanOptionalMeta(report.curveId),
            curveName: cleanOptionalMeta(report.curveName),
            beanName: cleanOptionalMeta(report.beanName),
            modelId: cleanOptionalMeta(report.modelId),
            createdAtMs: safeCreated,
            updatedAtMs: safeUpdated,
            isPinned: report.isPinned
        )
    }

    public static func scrubSensitiveAndBinaryInlineContent(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        var text = raw
        let uriRange = NSRange(text.startIndex..<text.endIndex, in: text)
        text = inlineBinaryDataURIRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: uriRange,
            withTemplate: "[已省略二进制附件]"
        )
        let keyRange = NSRange(text.startIndex..<text.endIndex, in: text)
        text = apiKeyTokenRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: keyRange,
            withTemplate: "[REDACTED_KEY]"
        )
        return text
    }

    public static func sortedForDisplay(_ reports: [AiAnalysisReport]) -> [AiAnalysisReport] {
        reports.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.updatedAtMs != rhs.updatedAtMs { return lhs.updatedAtMs > rhs.updatedAtMs }
            if lhs.createdAtMs != rhs.createdAtMs { return lhs.createdAtMs > rhs.createdAtMs }
            return lhs.id < rhs.id
        }
    }

    public static func enforceReportCap(_ reports: [AiAnalysisReport]) -> [AiAnalysisReport] {
        var deduped: [String: AiAnalysisReport] = [:]
        deduped.reserveCapacity(reports.count)
        for item in reports {
            if let existing = deduped[item.id] {
                if item.updatedAtMs >= existing.updatedAtMs {
                    deduped[item.id] = item
                }
            } else {
                deduped[item.id] = item
            }
        }
        let sorted = sortedForDisplay(Array(deduped.values))
        if sorted.count <= maxReports {
            return sorted
        }
        return Array(sorted.prefix(maxReports))
    }

    public static func enforceTombstoneCap(_ tombstones: [SyncTombstone]) -> [SyncTombstone] {
        var byId: [String: SyncTombstone] = [:]
        for item in tombstones where isValidReportId(item.id) {
            if let existing = byId[item.id] {
                if item.deletedAtMs > existing.deletedAtMs
                    || (item.deletedAtMs == existing.deletedAtMs && existing.deletedByDeviceId < item.deletedByDeviceId) {
                    byId[item.id] = item
                }
            } else {
                byId[item.id] = item
            }
        }
        let sorted = byId.values.sorted { lhs, rhs in
            if lhs.deletedAtMs != rhs.deletedAtMs { return lhs.deletedAtMs > rhs.deletedAtMs }
            return lhs.id < rhs.id
        }
        if sorted.count <= maxTombstones {
            return sorted.sorted { $0.id < $1.id }
        }
        return Array(sorted.prefix(maxTombstones)).sorted { $0.id < $1.id }
    }

    // MARK: - Atomic Disk Persistence

    private func persist(_ doc: AiAnalysisReportsDocument) throws {
        try Self.rejectSymlink(at: fileURL)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data: Data
        do {
            data = try encoder.encode(doc)
        } catch {
            throw AiAnalysisReportStoreError.persistenceFailed("JSON encode failed: \(error)")
        }
        guard data.count <= Self.maxFileBytes else {
            throw AiAnalysisReportStoreError.persistenceFailed("reports store exceeds \(Self.maxFileBytes) bytes")
        }
        guard DurableFileStore.writeAtomicDurable(data: data, to: fileURL) else {
            throw AiAnalysisReportStoreError.persistenceFailed("failed to write \(fileURL.lastPathComponent)")
        }
        loaded = .success(doc)
    }

    private static func loadFromDiskSync(
        at url: URL
    ) -> Result<AiAnalysisReportsDocument, AiAnalysisReportStoreError> {
        do {
            try rejectSymlink(at: url)
        } catch let err as AiAnalysisReportStoreError {
            return .failure(err)
        } catch {
            return .failure(.corruptedStore(String(describing: error)))
        }

        let raw: Data?
        do {
            raw = try DurableFileStore.readData(at: url)
        } catch {
            return .failure(.corruptedStore("Unable to read reports file: \(error)"))
        }
        guard let raw else {
            return .success(AiAnalysisReportsDocument())
        }
        guard raw.count <= maxFileBytes else {
            return .failure(.corruptedStore("Reports file exceeds size limit"))
        }
        do {
            let decoded = try JSONDecoder().decode(AiAnalysisReportsDocument.self, from: raw)
            guard decoded.schemaVersion == AiAnalysisReportsDocument.currentSchemaVersion else {
                return .failure(.corruptedStore("Unsupported schemaVersion \(decoded.schemaVersion)"))
            }
            var validReports: [AiAnalysisReport] = []
            validReports.reserveCapacity(decoded.reports.count)
            for report in decoded.reports {
                if let clean = try? sanitize(report) {
                    validReports.append(clean)
                }
            }
            return .success(AiAnalysisReportsDocument(
                schemaVersion: decoded.schemaVersion,
                reports: enforceReportCap(validReports),
                tombstones: enforceTombstoneCap(decoded.tombstones)
            ))
        } catch {
            return .failure(.corruptedStore("Malformed reports JSON: \(error)"))
        }
    }

    private static func rejectSymlink(at url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw AiAnalysisReportStoreError.symlinkDetected
        }
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        var bytes = 0
        var out = ""
        out.reserveCapacity(maxBytes)
        for scalar in text.unicodeScalars {
            let len = scalar.utf8.count
            if bytes + len > maxBytes { break }
            out.unicodeScalars.append(scalar)
            bytes += len
        }
        return out
    }
}
