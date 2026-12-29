import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Non-identifying OS/hardware metadata attached to local crash reports.
public struct CrashDeviceInfo: Equatable, Sendable {
    public let osVersion: String
    public let platform: String
    public let model: String

    public init(osVersion: String, platform: String, model: String) {
        self.osVersion = osVersion
        self.platform = platform
        self.model = model
    }
}

public struct CrashContext: Sendable {
    public let appInfo: TraceAppInfo?
    public let sessionId: String?
    public let processName: String?
    public let deviceInfo: CrashDeviceInfo?

    public init(
        appInfo: TraceAppInfo? = nil,
        sessionId: String? = nil,
        processName: String? = nil,
        deviceInfo: CrashDeviceInfo? = nil
    ) {
        self.appInfo = appInfo
        self.sessionId = sessionId
        self.processName = processName
        self.deviceInfo = deviceInfo
    }
}

public struct CrashCauseSummary: Equatable, Sendable {
    public let type: String
    public let message: String?

    public init(type: String, message: String? = nil) {
        self.type = type
        self.message = message
    }
}

public struct CrashReportInput: Sendable {
    public let timestampMs: Int64?
    public let threadName: String
    public let threadId: UInt64
    public let isMainThread: Bool
    public let errorType: String
    public let message: String?
    public let causes: [CrashCauseSummary]
    public let stackTrace: String
    public let context: CrashContext

    public init(
        timestampMs: Int64? = nil,
        threadName: String,
        threadId: UInt64,
        isMainThread: Bool,
        errorType: String,
        message: String? = nil,
        causes: [CrashCauseSummary] = [],
        stackTrace: String,
        context: CrashContext = CrashContext()
    ) {
        self.timestampMs = timestampMs
        self.threadName = threadName
        self.threadId = threadId
        self.isMainThread = isMainThread
        self.errorType = errorType
        self.message = message
        self.causes = causes
        self.stackTrace = stackTrace
        self.context = context
    }
}

/// Bounded local crash-report persistence (20 files / 512 KiB total / 64 KiB single report).
/// Uses a dedicated directory separate from `TraceStore` and redacts all text via `CrashSanitizer`.
public actor CrashReportStore {
    public static let schemaVersion = 1
    public static let defaultZipPrefix = "crashes/"
    public static let defaultMaxFiles = 20
    public static let defaultMaxTotalBytes: Int64 = 512 * 1024
    public static let defaultMaxReportBytes = 64 * 1024
    public static let defaultMaxMessageChars = 1_024
    public static let defaultMaxStackTraceChars = 24 * 1_024
    public static let defaultMaxCauseDepth = 8

    private static let minReportBytes = 512
    private static let maxShortFieldChars = 128
    private static let maxTypeChars = 256

    private static let ownedReportRegex = try! NSRegularExpression(
        pattern: #"\Acrash-[0-9]{20}-[0-9]{4}\.json\z"#
    )
    private static let ownedTempRegex = try! NSRegularExpression(
        pattern: #"\A(?:\.crash-[0-9]{20}-[0-9]{4}\.json\.[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\.tmp|crash-[0-9]{20}-[0-9]{4}\.json\.tmp)\z"#
    )

    public let directory: URL
    private let maxFiles: Int
    private let maxTotalBytes: Int64
    private let maxReportBytes: Int
    private let maxMessageChars: Int
    private let maxStackTraceChars: Int
    private let maxCauseDepth: Int
    private let nowMs: @Sendable () -> Int64
    private var sequence: Int = 0

    public init(
        directory: URL,
        maxFiles: Int = defaultMaxFiles,
        maxTotalBytes: Int64 = defaultMaxTotalBytes,
        maxReportBytes: Int = defaultMaxReportBytes,
        maxMessageChars: Int = defaultMaxMessageChars,
        maxStackTraceChars: Int = defaultMaxStackTraceChars,
        maxCauseDepth: Int = defaultMaxCauseDepth,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        precondition(maxFiles > 0)
        precondition(maxTotalBytes > 0)
        precondition(maxReportBytes >= Self.minReportBytes)
        precondition(maxMessageChars > 0)
        precondition(maxStackTraceChars > 0)
        precondition(maxCauseDepth > 0)
        self.directory = directory.standardizedFileURL
        self.maxFiles = maxFiles
        self.maxTotalBytes = maxTotalBytes
        self.maxReportBytes = maxReportBytes
        self.maxMessageChars = maxMessageChars
        self.maxStackTraceChars = maxStackTraceChars
        self.maxCauseDepth = maxCauseDepth
        self.nowMs = nowMs
    }

    public func formatReport(_ input: CrashReportInput) -> Data {
        let timestampMs = max(0, input.timestampMs ?? nowMs())
        let threadName = CrashSanitizer.sanitizeText(input.threadName, maxChars: Self.maxShortFieldChars).text
        let rootType = CrashSanitizer.sanitizeText(input.errorType, maxChars: Self.maxTypeChars).text
        let (rootMessage, messageTruncated) = sanitizeNullableMessage(input.message)

        var truncated = messageTruncated
        var causes: [CrashCauseSummary] = []
        let limitedCauses = input.causes.prefix(maxCauseDepth)
        if input.causes.count > maxCauseDepth {
            truncated = true
        }
        for cause in limitedCauses {
            let (msg, cut) = sanitizeNullableMessage(cause.message)
            if cut { truncated = true }
            let type = CrashSanitizer.sanitizeText(cause.type, maxChars: Self.maxTypeChars).text
            causes.append(CrashCauseSummary(type: type, message: msg))
        }

        let (sanitizedStack, stackCut) = CrashSanitizer.sanitizeText(input.stackTrace, maxChars: maxStackTraceChars)
        if stackCut { truncated = true }

        var stackTrace = sanitizedStack
        var encoded = encodeJSON(
            timestampMs: timestampMs,
            context: input.context,
            threadName: threadName,
            threadId: input.threadId,
            isMain: input.isMainThread,
            rootType: rootType,
            rootMessage: rootMessage,
            causes: causes,
            stackTrace: stackTrace,
            truncated: truncated
        )

        if encoded.count <= maxReportBytes {
            return encoded
        }

        // Progressively shrink stack trace until UTF-8 JSON fits within maxReportBytes.
        truncated = true
        var limit = stackTrace.count
        while encoded.count > maxReportBytes && limit > 0 {
            let overshoot = encoded.count - maxReportBytes
            let step = max(overshoot, max(limit / 4, 64))
            limit = max(0, limit - step)
            stackTrace = CrashSanitizer.truncate(sanitizedStack, maxChars: limit).text
            encoded = encodeJSON(
                timestampMs: timestampMs,
                context: input.context,
                threadName: threadName,
                threadId: input.threadId,
                isMain: input.isMainThread,
                rootType: rootType,
                rootMessage: rootMessage,
                causes: causes,
                stackTrace: stackTrace,
                truncated: true
            )
        }

        if encoded.count <= maxReportBytes {
            return encoded
        }

        return encodeJSON(
            timestampMs: timestampMs,
            context: input.context,
            threadName: threadName,
            threadId: input.threadId,
            isMain: input.isMainThread,
            rootType: rootType,
            rootMessage: rootMessage.map { CrashSanitizer.truncate($0, maxChars: 128).text },
            causes: [],
            stackTrace: "",
            truncated: true
        )
    }

    /// Synchronously persists a single bounded crash report; never throws back into a failing path.
    @discardableResult
    public func recordCrash(_ input: CrashReportInput) -> URL? {
        do {
            let timestampMs = max(0, input.timestampMs ?? nowMs())
            let payload = formatReport(
                CrashReportInput(
                    timestampMs: timestampMs,
                    threadName: input.threadName,
                    threadId: input.threadId,
                    isMainThread: input.isMainThread,
                    errorType: input.errorType,
                    message: input.message,
                    causes: input.causes,
                    stackTrace: input.stackTrace,
                    context: input.context
                )
            )
            guard Int64(payload.count) <= maxTotalBytes else {
                return nil
            }
            try DiagnosticsFS.ensurePrivateDirectory(at: directory)
            sequence = (sequence + 1) % 10_000
            let fileName = String(format: "crash-%020lld-%04d.json", timestampMs, sequence)
            let targetURL = directory.appendingPathComponent(fileName)
            try DiagnosticsFS.writeAtomicDurable(data: payload, to: targetURL)
            prune(protectedName: fileName)
            return targetURL
        } catch {
            return nil
        }
    }

    public func listCrashFiles() -> [URL] {
        guard !DiagnosticsFS.isSymbolicLink(at: directory),
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: nil,
                  options: []
              ) else {
            return []
        }
        return entries
            .filter { isOwnedReportFile($0) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public func exportEntries(zipPrefix: String = defaultZipPrefix) -> [TraceExportEntry] {
        let prefix = (zipPrefix.isEmpty || zipPrefix.hasSuffix("/")) ? zipPrefix : "\(zipPrefix)/"
        var entries: [TraceExportEntry] = []
        for url in listCrashFiles() {
            if let data = try? DiagnosticsFS.readBounded(at: url, maxBytes: maxReportBytes), !data.isEmpty {
                entries.append(TraceExportEntry(name: "\(prefix)\(url.lastPathComponent)", content: data))
            }
        }
        return entries
    }

    public func storageBytes() -> Int64 {
        guard !DiagnosticsFS.isSymbolicLink(at: directory),
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: nil,
                  options: []
              ) else {
            return 0
        }
        return entries
            .filter { isOwnedAnyFile($0) }
            .reduce(Int64(0)) { $0 + DiagnosticsFS.fileSize(at: $1) }
    }

    public func clear() -> Bool {
        guard !DiagnosticsFS.isSymbolicLink(at: directory) else { return true }
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return true
        }
        var ok = true
        for url in entries where isOwnedAnyFile(url) {
            if unlink(url.path) != 0 && errno != ENOENT {
                ok = false
            }
        }
        return ok
    }

    // MARK: - Private Helpers

    private func prune(protectedName: String?) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return
        }
        for url in entries where isOwnedTempFile(url) {
            _ = unlink(url.path)
        }
        var reports = entries
            .filter { isOwnedReportFile($0) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        while reports.count > maxFiles {
            guard let index = reports.firstIndex(where: { $0.lastPathComponent != protectedName }) else { break }
            _ = unlink(reports[index].path)
            reports.remove(at: index)
        }

        var total = reports.reduce(Int64(0)) { $0 + DiagnosticsFS.fileSize(at: $1) }
        while total > maxTotalBytes && !reports.isEmpty {
            guard let index = reports.firstIndex(where: { $0.lastPathComponent != protectedName }) else { break }
            let size = DiagnosticsFS.fileSize(at: reports[index])
            _ = unlink(reports[index].path)
            reports.remove(at: index)
            total = max(0, total - size)
        }
    }

    private func sanitizeNullableMessage(_ message: String?) -> (String?, Bool) {
        guard let message else { return (nil, false) }
        let sanitized = CrashSanitizer.sanitizeText(message, maxChars: maxMessageChars)
        return (sanitized.text, sanitized.truncated)
    }

    private func matches(_ regex: NSRegularExpression, name: String) -> Bool {
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        return regex.firstMatch(in: name, options: [], range: range) != nil
    }

    private func isOwnedReportFile(_ url: URL) -> Bool {
        DiagnosticsFS.isRegularFile(at: url) && matches(Self.ownedReportRegex, name: url.lastPathComponent)
    }

    private func isOwnedTempFile(_ url: URL) -> Bool {
        DiagnosticsFS.isRegularFile(at: url) && matches(Self.ownedTempRegex, name: url.lastPathComponent)
    }

    private func isOwnedAnyFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return DiagnosticsFS.isRegularFile(at: url) &&
            (matches(Self.ownedReportRegex, name: name) || matches(Self.ownedTempRegex, name: name))
    }

    private func encodeJSON(
        timestampMs: Int64,
        context: CrashContext,
        threadName: String,
        threadId: UInt64,
        isMain: Bool,
        rootType: String,
        rootMessage: String?,
        causes: [CrashCauseSummary],
        stackTrace: String,
        truncated: Bool
    ) -> Data {
        let appJSON: String
        if let app = context.appInfo {
            appJSON = "{\"versionName\":\(TraceJson.quote(app.versionName))," +
                "\"versionCode\":\(app.versionCode)," +
                "\"buildType\":\(TraceJson.quote(app.buildType))}"
        } else {
            appJSON = "null"
        }

        let deviceJSON: String
        if let device = context.deviceInfo {
            let os = CrashSanitizer.sanitizeText(device.osVersion, maxChars: Self.maxShortFieldChars).text
            let platform = CrashSanitizer.sanitizeText(device.platform, maxChars: Self.maxShortFieldChars).text
            let model = CrashSanitizer.sanitizeText(device.model, maxChars: Self.maxShortFieldChars).text
            deviceJSON = "{\"osVersion\":\(TraceJson.quote(os))," +
                "\"platform\":\(TraceJson.quote(platform))," +
                "\"model\":\(TraceJson.quote(model))}"
        } else {
            deviceJSON = "null"
        }

        let causesJSON = "[" + causes.map { cause in
            "{\"type\":\(TraceJson.quote(cause.type)),\"message\":\(TraceJson.nullableQuote(cause.message))}"
        }.joined(separator: ",") + "]"

        let sessionJSON = TraceJson.nullableQuote(
            context.sessionId.map { CrashSanitizer.sanitizeText($0, maxChars: Self.maxShortFieldChars).text }
        )
        let processJSON = TraceJson.nullableQuote(
            context.processName.map { CrashSanitizer.sanitizeText($0, maxChars: Self.maxShortFieldChars).text }
        )

        let json =
            "{\"schema\":\(Self.schemaVersion)," +
            "\"timestampMs\":\(timestampMs)," +
            "\"sessionId\":\(sessionJSON)," +
            "\"processName\":\(processJSON)," +
            "\"app\":\(appJSON)," +
            "\"thread\":{\"name\":\(TraceJson.quote(threadName)),\"id\":\(threadId),\"isMain\":\(isMain)}," +
            "\"device\":\(deviceJSON)," +
            "\"exception\":{" +
            "\"type\":\(TraceJson.quote(rootType))," +
            "\"message\":\(TraceJson.nullableQuote(rootMessage))," +
            "\"causes\":\(causesJSON)," +
            "\"stackTrace\":\(TraceJson.quote(stackTrace))," +
            "\"truncated\":\(truncated)}}\n"
        return Data(json.utf8)
    }
}
