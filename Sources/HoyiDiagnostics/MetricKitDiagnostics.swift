import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Diagnostic categories mirrored from Apple MetricKit `MXDiagnosticPayload`.
public enum MetricKitDiagnosticKind: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case crash
    case hang
    case cpuException
    case diskWriteException
    case appLaunch

    /// Stable exception/diagnostic type identifier stored in `CrashReportStore`.
    public var errorType: String {
        switch self {
        case .crash: return "MetricKit.Crash"
        case .hang: return "MetricKit.Hang"
        case .cpuException: return "MetricKit.CPUException"
        case .diskWriteException: return "MetricKit.DiskWriteException"
        case .appLaunch: return "MetricKit.AppLaunch"
        }
    }
}

/// Platform-agnostic, `Sendable` DTO mirroring an entry extracted from `MXDiagnosticPayload`.
public struct MetricKitDiagnosticEntry: Codable, Equatable, Sendable {
    public let kind: MetricKitDiagnosticKind
    public let timestampMs: Int64
    public let appVersion: String
    public let osVersion: String
    public let platform: String
    public let model: String
    public let signal: Int?
    public let exceptionType: Int?
    public let exceptionCode: Int?
    public let terminationReason: String?
    public let hangDurationMs: Int64?
    public let callStackSummary: String
    public let rawDetail: String?

    public init(
        kind: MetricKitDiagnosticKind,
        timestampMs: Int64,
        appVersion: String,
        osVersion: String,
        platform: String,
        model: String,
        signal: Int? = nil,
        exceptionType: Int? = nil,
        exceptionCode: Int? = nil,
        terminationReason: String? = nil,
        hangDurationMs: Int64? = nil,
        callStackSummary: String,
        rawDetail: String? = nil
    ) {
        self.kind = kind
        self.timestampMs = timestampMs
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.platform = platform
        self.model = model
        self.signal = signal
        self.exceptionType = exceptionType
        self.exceptionCode = exceptionCode
        self.terminationReason = terminationReason
        self.hangDurationMs = hangDurationMs
        self.callStackSummary = callStackSummary
        self.rawDetail = rawDetail
    }
}

/// Platform-agnostic, `Sendable` DTO mirroring `MXMetricPayload.applicationExitMetrics`.
public struct MetricKitExitCounts: Codable, Equatable, Sendable {
    public let windowStartMs: Int64
    public let windowEndMs: Int64
    public let foregroundAbnormalExitCount: Int
    public let foregroundWatchdogExitCount: Int
    public let foregroundMemoryResourceLimitExitCount: Int
    public let foregroundBadAccessExitCount: Int
    public let foregroundIllegalInstructionExitCount: Int
    public let backgroundAbnormalExitCount: Int
    public let backgroundWatchdogExitCount: Int
    public let backgroundMemoryResourceLimitExitCount: Int
    public let backgroundMemoryPressureExitCount: Int
    public let backgroundSuspendedWithLockedFileExitCount: Int

    public init(
        windowStartMs: Int64,
        windowEndMs: Int64,
        foregroundAbnormalExitCount: Int = 0,
        foregroundWatchdogExitCount: Int = 0,
        foregroundMemoryResourceLimitExitCount: Int = 0,
        foregroundBadAccessExitCount: Int = 0,
        foregroundIllegalInstructionExitCount: Int = 0,
        backgroundAbnormalExitCount: Int = 0,
        backgroundWatchdogExitCount: Int = 0,
        backgroundMemoryResourceLimitExitCount: Int = 0,
        backgroundMemoryPressureExitCount: Int = 0,
        backgroundSuspendedWithLockedFileExitCount: Int = 0
    ) {
        self.windowStartMs = windowStartMs
        self.windowEndMs = windowEndMs
        self.foregroundAbnormalExitCount = foregroundAbnormalExitCount
        self.foregroundWatchdogExitCount = foregroundWatchdogExitCount
        self.foregroundMemoryResourceLimitExitCount = foregroundMemoryResourceLimitExitCount
        self.foregroundBadAccessExitCount = foregroundBadAccessExitCount
        self.foregroundIllegalInstructionExitCount = foregroundIllegalInstructionExitCount
        self.backgroundAbnormalExitCount = backgroundAbnormalExitCount
        self.backgroundWatchdogExitCount = backgroundWatchdogExitCount
        self.backgroundMemoryResourceLimitExitCount = backgroundMemoryResourceLimitExitCount
        self.backgroundMemoryPressureExitCount = backgroundMemoryPressureExitCount
        self.backgroundSuspendedWithLockedFileExitCount = backgroundSuspendedWithLockedFileExitCount
    }

    public var hasAbnormalExits: Bool {
        foregroundAbnormalExitCount > 0 ||
            foregroundWatchdogExitCount > 0 ||
            foregroundMemoryResourceLimitExitCount > 0 ||
            foregroundBadAccessExitCount > 0 ||
            foregroundIllegalInstructionExitCount > 0 ||
            backgroundAbnormalExitCount > 0 ||
            backgroundWatchdogExitCount > 0 ||
            backgroundMemoryResourceLimitExitCount > 0 ||
            backgroundMemoryPressureExitCount > 0 ||
            backgroundSuspendedWithLockedFileExitCount > 0
    }
}

/// Maps MetricKit diagnostic and exit-count DTOs into sanitized, bounded local diagnostics records
/// with deterministic SHA-256 deduplication fingerprints.
public enum MetricKitDiagnosticMapper {
    public static let fingerprintTimestampBucketMs: Int64 = 60_000
    public static let fingerprintCallStackPrefixChars = 512
    public static let maxCallStackChars = CrashReportStore.defaultMaxStackTraceChars
    public static let maxMessageChars = CrashReportStore.defaultMaxMessageChars
    public static let maxShortFieldChars = 128
    public static let maxAppVersionChars = 256
    public static let maxExitDetailChars = 256

    private final class CompiledPattern: @unchecked Sendable {
        let regex: NSRegularExpression

        init(_ pattern: String) {
            do {
                self.regex = try NSRegularExpression(pattern: pattern, options: [])
            } catch {
                fatalError("Invalid MetricKitDiagnosticMapper regex pattern: \(pattern) — \(error)")
            }
        }

        func replace(in text: String, template: String) -> String {
            let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
            return regex.stringByReplacingMatches(in: text, options: [], range: nsRange, withTemplate: template)
        }
    }

    // Redact local user home paths, container UUIDs, and email addresses in addition to CrashSanitizer.
    private static let unixHomePathPattern = CompiledPattern(
        #"(?i)(/(?:Users|home)/)([^/\s:,;"'<>()\[\]{}]+)"#
    )
    private static let windowsHomePathPattern = CompiledPattern(
        #"(?i)([A-Za-z]:\\(?:Users)\\)([^\\\s:,;"'<>()\[\]{}]+)"#
    )
    private static let iosContainerUUIDPattern = CompiledPattern(
        #"(?i)((?:/private)?/var/mobile/Containers/(?:Data|Bundle|Shared)/[^/\s]+/)[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#
    )
    private static let simulatorDeviceUUIDPattern = CompiledPattern(
        #"(?i)(CoreSimulator/Devices/)[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#
    )
    private static let emailPIIPattern = CompiledPattern(
        #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#
    )

    /// Redacts credentials/secrets via `CrashSanitizer.redact`, plus local home/container paths and email PII.
    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let escapedRedacted = NSRegularExpression.escapedTemplate(for: CrashSanitizer.redacted)
        var result = CrashSanitizer.redact(text)
        result = unixHomePathPattern.replace(in: result, template: "$1\(escapedRedacted)")
        result = windowsHomePathPattern.replace(in: result, template: "$1\(escapedRedacted)")
        result = iosContainerUUIDPattern.replace(in: result, template: "$1\(escapedRedacted)")
        result = simulatorDeviceUUIDPattern.replace(in: result, template: "$1\(escapedRedacted)")
        result = emailPIIPattern.replace(in: result, template: escapedRedacted)
        return result
    }

    /// Redacts and bounds text to `maxChars` using `CrashSanitizer.truncate`.
    public static func sanitize(_ text: String, maxChars: Int) -> String {
        CrashSanitizer.truncate(redact(text), maxChars: maxChars).text
    }

    /// Deterministic SHA-256 hex fingerprint over kind, 1-minute timestamp bucket, sanitized terminationReason,
    /// and sanitized top call-stack prefix so redelivered MetricKit payloads do not duplicate reports.
    public static func fingerprint(for entry: MetricKitDiagnosticEntry) -> String {
        let bucket = max(0, entry.timestampMs) / fingerprintTimestampBucketMs
        let reason = sanitize(entry.terminationReason ?? "", maxChars: 256)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stackPrefix = sanitize(entry.callStackSummary, maxChars: fingerprintCallStackPrefixChars)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let material = "\(entry.kind.rawValue)\n\(bucket)\n\(reason)\n\(stackPrefix)"
        return sha256Hex(Data(material.utf8))
    }

    /// Deterministic SHA-256 hex fingerprint for an exit-count reporting window.
    public static func windowFingerprint(for counts: MetricKitExitCounts) -> String {
        let start = max(0, counts.windowStartMs)
        let end = max(0, counts.windowEndMs)
        let values = [
            max(0, counts.foregroundAbnormalExitCount),
            max(0, counts.foregroundWatchdogExitCount),
            max(0, counts.foregroundMemoryResourceLimitExitCount),
            max(0, counts.foregroundBadAccessExitCount),
            max(0, counts.foregroundIllegalInstructionExitCount),
            max(0, counts.backgroundAbnormalExitCount),
            max(0, counts.backgroundWatchdogExitCount),
            max(0, counts.backgroundMemoryResourceLimitExitCount),
            max(0, counts.backgroundMemoryPressureExitCount),
            max(0, counts.backgroundSuspendedWithLockedFileExitCount),
        ]
        let countsJoined = values.map(String.init).joined(separator: ",")
        let material = "metrickit-exit-window-v1\n\(start)\n\(end)\n\(countsJoined)"
        return sha256Hex(Data(material.utf8))
    }

    /// Maps a single `MetricKitDiagnosticEntry` into a sanitized, bounded `CrashReportInput`.
    public static func map(_ entry: MetricKitDiagnosticEntry) -> CrashReportInput {
        let fp = fingerprint(for: entry)
        let timestampMs = max(0, entry.timestampMs)
        let sanitizedAppVersion = {
            let trimmed = sanitize(entry.appVersion, maxChars: maxAppVersionChars)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "unknown" : trimmed
        }()
        let sanitizedOS = sanitize(entry.osVersion, maxChars: maxShortFieldChars)
        let sanitizedPlatform = sanitize(entry.platform, maxChars: maxShortFieldChars)
        let sanitizedModel = sanitize(entry.model, maxChars: maxShortFieldChars)

        var messageParts: [String] = []
        if let reason = entry.terminationReason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            messageParts.append(sanitize(reason, maxChars: maxMessageChars))
        }
        if let signal = entry.signal {
            messageParts.append("signal=\(signal)")
        }
        if let exceptionType = entry.exceptionType {
            messageParts.append("exceptionType=\(exceptionType)")
        }
        if let exceptionCode = entry.exceptionCode {
            messageParts.append("exceptionCode=\(exceptionCode)")
        }
        if let hangMs = entry.hangDurationMs {
            let label = entry.kind == .appLaunch ? "launchDurationMs" : "hangDurationMs"
            messageParts.append("\(label)=\(max(0, hangMs))")
        }
        let composedMessage: String? = messageParts.isEmpty
            ? entry.kind.errorType
            : sanitize(messageParts.joined(separator: " | "), maxChars: maxMessageChars)

        var causes: [CrashCauseSummary] = []
        if let rawDetail = entry.rawDetail?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDetail.isEmpty {
            causes.append(
                CrashCauseSummary(
                    type: "MetricKit.Detail",
                    message: sanitize(rawDetail, maxChars: maxMessageChars)
                )
            )
        }

        let sanitizedStack = sanitize(entry.callStackSummary, maxChars: maxCallStackChars)
        let context = CrashContext(
            appInfo: TraceAppInfo(
                versionName: sanitizedAppVersion,
                versionCode: 0,
                buildType: "metrickit"
            ),
            sessionId: "metrickit-\(fp.prefix(16))",
            processName: "OpenHOYI",
            deviceInfo: CrashDeviceInfo(
                osVersion: sanitizedOS,
                platform: sanitizedPlatform,
                model: sanitizedModel
            )
        )

        return CrashReportInput(
            timestampMs: timestampMs,
            threadName: "metrickit-\(entry.kind.rawValue)",
            threadId: 0,
            isMainThread: entry.kind == .hang || entry.kind == .appLaunch,
            errorType: entry.kind.errorType,
            message: composedMessage,
            causes: causes,
            stackTrace: sanitizedStack,
            context: context
        )
    }

    /// Maps an array of `MetricKitDiagnosticEntry` into sanitized `CrashReportInput` values.
    public static func map(_ entries: [MetricKitDiagnosticEntry]) -> [CrashReportInput] {
        entries.map(map(_:))
    }

    /// Maps entries alongside their deterministic deduplication fingerprints.
    public static func mapWithFingerprints(
        _ entries: [MetricKitDiagnosticEntry]
    ) -> [(input: CrashReportInput, fingerprint: String)] {
        entries.map { entry in
            (input: map(entry), fingerprint: fingerprint(for: entry))
        }
    }

    /// Maps non-zero abnormal/watchdog/OOM/crash counters from `MetricKitExitCounts` into sanitized `ExitReasonRecord`s
    /// with a deterministic window timestamp.
    public static func mapExitCounts(
        _ counts: MetricKitExitCounts,
        processName: String = "OpenHOYI"
    ) -> [ExitReasonRecord] {
        let startMs = max(0, counts.windowStartMs)
        let endMs = max(0, counts.windowEndMs)
        let timestampMs = endMs > 0 ? endMs : startMs
        let sanitizedProcess = sanitize(processName, maxChars: maxShortFieldChars)

        let counters: [(reason: String, count: Int)] = [
            ("metrickit_fg_abnormal_exit", counts.foregroundAbnormalExitCount),
            ("metrickit_fg_watchdog_exit", counts.foregroundWatchdogExitCount),
            ("metrickit_fg_memory_limit_exit", counts.foregroundMemoryResourceLimitExitCount),
            ("metrickit_fg_bad_access_exit", counts.foregroundBadAccessExitCount),
            ("metrickit_fg_illegal_instruction_exit", counts.foregroundIllegalInstructionExitCount),
            ("metrickit_bg_abnormal_exit", counts.backgroundAbnormalExitCount),
            ("metrickit_bg_watchdog_exit", counts.backgroundWatchdogExitCount),
            ("metrickit_bg_memory_limit_exit", counts.backgroundMemoryResourceLimitExitCount),
            ("metrickit_bg_memory_pressure_exit", counts.backgroundMemoryPressureExitCount),
            ("metrickit_bg_suspended_locked_file_exit", counts.backgroundSuspendedWithLockedFileExitCount),
        ]

        var records: [ExitReasonRecord] = []
        records.reserveCapacity(counters.count)
        for item in counters where item.count > 0 {
            let detail = sanitize(
                "count=\(item.count) window=\(startMs)..\(endMs)",
                maxChars: maxExitDetailChars
            )
            records.append(
                ExitReasonRecord(
                    timestampMs: timestampMs,
                    reason: item.reason,
                    detail: detail,
                    processName: sanitizedProcess.isEmpty ? nil : sanitizedProcess
                )
            )
        }
        return records
    }

    internal static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Bounded local persistence for MetricKit process-exit reasons and diagnostic deduplication fingerprints.
/// Stores `exit_reasons_v1.json` (max 100 records / 64 KiB) and `metrickit_seen_v1.json` (max 256 hashes)
/// in `crashesDirectory` with `0o600` permissions and atomic `F_FULLFSYNC` + `rename` durability.
public actor ExitReasonStore {
    public static let schemaVersion = 1
    public static let exitReasonsFileName = "exit_reasons_v1.json"
    public static let seenFingerprintsFileName = "metrickit_seen_v1.json"
    public static let defaultMaxRecords = 100
    public static let defaultMaxBytes = 64 * 1024
    public static let defaultMaxSeenFingerprints = 256

    private static let maxSeenFileBytes = 32 * 1024

    private struct SeenFingerprintsEnvelope: Codable, Equatable {
        let schema: Int
        let fingerprints: [String]
    }

    public nonisolated let directory: URL
    private let maxRecords: Int
    private let maxBytes: Int
    private let maxSeenFingerprints: Int

    private var loaded: Bool = false
    private var exitReasons: [ExitReasonRecord] = []
    private var seenList: [String] = []
    private var seenSet: Set<String> = []
    private var inFlightDiagnosticKeys: Set<String> = []

    public init(
        directory: URL,
        maxRecords: Int = defaultMaxRecords,
        maxBytes: Int = defaultMaxBytes,
        maxSeenFingerprints: Int = defaultMaxSeenFingerprints
    ) {
        precondition(maxRecords > 0, "maxRecords must be positive")
        precondition(maxBytes >= 128, "maxBytes must be at least 128")
        precondition(maxSeenFingerprints > 0, "maxSeenFingerprints must be positive")
        self.directory = directory.standardizedFileURL
        self.maxRecords = maxRecords
        self.maxBytes = maxBytes
        self.maxSeenFingerprints = maxSeenFingerprints
    }

    public nonisolated var exitReasonsURL: URL {
        directory.appendingPathComponent(Self.exitReasonsFileName)
    }

    public nonisolated var seenFingerprintsURL: URL {
        directory.appendingPathComponent(Self.seenFingerprintsFileName)
    }

    /// Persists `entry` into `crashStore` only if `fingerprint` has not already been recorded.
    /// Returns `true` when newly recorded, `false` when deduplicated or when crash persistence fails.
    public func recordIfNew(
        entry: CrashReportInput,
        fingerprint: String,
        into crashStore: CrashReportStore
    ) async throws -> Bool {
        ensureLoaded()
        let key = diagnosticKey(for: fingerprint, fallback: entry)
        if seenSet.contains(key) || inFlightDiagnosticKeys.contains(key) {
            return false
        }

        try DiagnosticsFS.ensurePrivateDirectory(at: directory)
        inFlightDiagnosticKeys.insert(key)
        defer { inFlightDiagnosticKeys.remove(key) }

        guard await crashStore.recordCrash(entry) != nil else {
            return false
        }

        // Re-check after suspension in case another path cleared or mutated state.
        if seenSet.contains(key) {
            return false
        }

        let nextSeen = appendingSeenKey(key, to: seenList)
        try persistSeenFingerprints(nextSeen)
        applySeen(nextSeen)
        return true
    }

    /// Persists sanitized `ExitReasonRecord` entries for an unseen `windowFingerprint`.
    /// Enforces `maxRecords` (100) and `maxBytes` (64 KiB) by dropping oldest records first.
    /// Returns the number of newly persisted records (0 if deduplicated or empty).
    public func recordExitReasons(
        _ records: [ExitReasonRecord],
        windowFingerprint: String
    ) async throws -> Int {
        ensureLoaded()
        guard !records.isEmpty else {
            return 0
        }

        let normalizedWindow = normalizedFingerprint(windowFingerprint)
        let key = "exit:\(normalizedWindow)"
        if seenSet.contains(key) {
            return 0
        }

        try DiagnosticsFS.ensurePrivateDirectory(at: directory)

        let sanitizedBatch = records.map(sanitizeExitRecord(_:))
        var combined = exitReasons + sanitizedBatch
        let encodedExitData = try encodeBoundedExitReasons(&combined)
        try DiagnosticsFS.writeAtomicDurable(data: encodedExitData, to: exitReasonsURL)

        let nextSeen = appendingSeenKey(key, to: seenList)
        try persistSeenFingerprints(nextSeen)

        exitReasons = combined
        applySeen(nextSeen)
        return min(sanitizedBatch.count, combined.count)
    }

    /// Returns all currently persisted exit reason records in chronological/append order.
    public func allExitReasons() async -> [ExitReasonRecord] {
        ensureLoaded()
        return exitReasons
    }

    /// Reports file count and byte total for files owned by `ExitReasonStore` in `directory`.
    public func storageSummary() async -> (files: Int, bytes: Int64) {
        guard !DiagnosticsFS.isSymbolicLink(at: directory) else {
            return (0, 0)
        }
        var files = 0
        var bytes: Int64 = 0
        for url in [exitReasonsURL, seenFingerprintsURL] {
            if DiagnosticsFS.isRegularFile(at: url) {
                files += 1
                bytes += DiagnosticsFS.fileSize(at: url)
            }
        }
        return (files, bytes)
    }

    /// Deletes persisted exit reasons, seen dedup fingerprints, and any owned temporary files.
    public func clearAll() async throws {
        exitReasons = []
        seenList = []
        seenSet = []
        loaded = true

        guard !DiagnosticsFS.isSymbolicLink(at: directory) else {
            throw TraceStoreError.symlinkDirectory
        }

        for url in [exitReasonsURL, seenFingerprintsURL] {
            if unlink(url.path) != 0 && errno != ENOENT {
                throw TraceStoreError.ioError("unlink failed for \(url.lastPathComponent): \(errno)")
            }
        }

        if let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        ) {
            for url in entries where isOwnedTempFile(url) {
                _ = unlink(url.path)
            }
        }
    }

    // MARK: - Private Helpers

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard !DiagnosticsFS.isSymbolicLink(at: directory) else { return }

        let decoder = JSONDecoder()
        if let exitData = try? DiagnosticsFS.readBounded(at: exitReasonsURL, maxBytes: maxBytes),
           !exitData.isEmpty,
           let decoded = try? decoder.decode([ExitReasonRecord].self, from: exitData) {
            if decoded.count > maxRecords {
                exitReasons = Array(decoded.suffix(maxRecords))
            } else {
                exitReasons = decoded
            }
        }

        if let seenData = try? DiagnosticsFS.readBounded(at: seenFingerprintsURL, maxBytes: Self.maxSeenFileBytes),
           !seenData.isEmpty,
           let envelope = try? decoder.decode(SeenFingerprintsEnvelope.self, from: seenData) {
            let trimmed = deduplicatedTail(envelope.fingerprints, limit: maxSeenFingerprints)
            applySeen(trimmed)
        }
    }

    private func sanitizeExitRecord(_ record: ExitReasonRecord) -> ExitReasonRecord {
        ExitReasonRecord(
            timestampMs: max(0, record.timestampMs),
            reason: MetricKitDiagnosticMapper.sanitize(
                record.reason,
                maxChars: MetricKitDiagnosticMapper.maxShortFieldChars
            ),
            detail: record.detail.map {
                MetricKitDiagnosticMapper.sanitize($0, maxChars: MetricKitDiagnosticMapper.maxExitDetailChars)
            },
            processName: record.processName.map {
                MetricKitDiagnosticMapper.sanitize($0, maxChars: MetricKitDiagnosticMapper.maxShortFieldChars)
            }
        )
    }

    private func encodeBoundedExitReasons(_ records: inout [ExitReasonRecord]) throws -> Data {
        if records.count > maxRecords {
            records = Array(records.suffix(maxRecords))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var encoded = try encoder.encode(records)
        while encoded.count > maxBytes && !records.isEmpty {
            records.removeFirst()
            encoded = try encoder.encode(records)
        }
        return encoded
    }

    private func persistSeenFingerprints(_ list: [String]) throws {
        var bounded = deduplicatedTail(list, limit: maxSeenFingerprints)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var encoded = try encoder.encode(
            SeenFingerprintsEnvelope(schema: Self.schemaVersion, fingerprints: bounded)
        )
        while encoded.count > Self.maxSeenFileBytes && !bounded.isEmpty {
            bounded.removeFirst()
            encoded = try encoder.encode(
                SeenFingerprintsEnvelope(schema: Self.schemaVersion, fingerprints: bounded)
            )
        }
        try DiagnosticsFS.writeAtomicDurable(data: encoded, to: seenFingerprintsURL)
    }

    private func appendingSeenKey(_ key: String, to list: [String]) -> [String] {
        var next = list
        if !next.contains(key) {
            next.append(key)
        }
        if next.count > maxSeenFingerprints {
            next.removeFirst(next.count - maxSeenFingerprints)
        }
        return next
    }

    private func applySeen(_ list: [String]) {
        seenList = list
        seenSet = Set(list)
    }

    private func deduplicatedTail(_ items: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        var unique: [String] = []
        unique.reserveCapacity(min(items.count, limit))
        for item in items where seen.insert(item).inserted {
            unique.append(item)
        }
        if unique.count > limit {
            return Array(unique.suffix(limit))
        }
        return unique
    }

    private func diagnosticKey(for fingerprint: String, fallback entry: CrashReportInput) -> String {
        let trimmed = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return "diag:\(trimmed)"
        }
        let fallbackMaterial = "\(entry.errorType)\n\(entry.timestampMs ?? 0)\n\(entry.stackTrace.prefix(256))"
        return "diag:\(MetricKitDiagnosticMapper.sha256Hex(Data(fallbackMaterial.utf8)))"
    }

    private func normalizedFingerprint(_ fingerprint: String) -> String {
        let trimmed = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return MetricKitDiagnosticMapper.sha256Hex(Data("empty-window".utf8))
    }

    private func isOwnedTempFile(_ url: URL) -> Bool {
        guard DiagnosticsFS.isRegularFile(at: url) else { return false }
        let name = url.lastPathComponent
        return (name.hasPrefix(".\(Self.exitReasonsFileName).") || name.hasPrefix(".\(Self.seenFingerprintsFileName)."))
            && name.hasSuffix(".tmp")
    }
}
