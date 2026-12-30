import Foundation
import HoyiData
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct AiUsageEntry: Codable, Equatable, Sendable {
    public var profileId: String
    public var modelId: String
    public var requestCount: Int64
    public var inputTokens: Int64
    public var outputTokens: Int64
    public var reasoningTokens: Int64
    public var ocrPages: Int64
    public var webSearches: Int64
    public var lastUpdatedAtMs: Int64

    public init(
        profileId: String,
        modelId: String,
        requestCount: Int64 = 0,
        inputTokens: Int64 = 0,
        outputTokens: Int64 = 0,
        reasoningTokens: Int64 = 0,
        ocrPages: Int64 = 0,
        webSearches: Int64 = 0,
        lastUpdatedAtMs: Int64 = 0
    ) {
        self.profileId = profileId
        self.modelId = modelId
        self.requestCount = requestCount
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
        self.ocrPages = ocrPages
        self.webSearches = webSearches
        self.lastUpdatedAtMs = lastUpdatedAtMs
    }
}

public struct AiUsageSnapshot: Codable, Equatable, Sendable, CustomStringConvertible {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public var entries: [String: AiUsageEntry]

    public init(schemaVersion: Int = Self.currentSchemaVersion, entries: [String: AiUsageEntry] = [:]) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }

    public var totalRequests: Int64 {
        entries.values.reduce(0) { $0 + $1.requestCount }
    }

    public var totalInputTokens: Int64 {
        entries.values.reduce(0) { $0 + $1.inputTokens }
    }

    public var totalOutputTokens: Int64 {
        entries.values.reduce(0) { $0 + $1.outputTokens }
    }

    public var totalOcrPages: Int64 {
        entries.values.reduce(0) { $0 + $1.ocrPages }
    }

    public var totalWebSearches: Int64 {
        entries.values.reduce(0) { $0 + $1.webSearches }
    }

    public var description: String {
        "AiUsageSnapshot(slots=\(entries.count), requests=\(totalRequests), in=\(totalInputTokens), out=\(totalOutputTokens))"
    }
}

public enum AiUsageStoreError: Error, Equatable, Sendable {
    case payloadTooLarge
    case symlinkDetected
    case persistenceFailed
}

/// Non-sensitive local usage counter store persisted in `<root>/ai/ai-usage-v1.json` (`<= 64 KiB`).
/// Never backed up, never stores prompts, completions, URLs, or API keys.
public actor AiUsageStore {
    public static let fileName = "ai-usage-v1.json"
    public static let maxEntries = 128

    public let fileURL: URL
    private let maxBytes: Int
    private var state: AiUsageSnapshot

    public init(
        sandbox: StorageSandbox,
        maxBytes: Int = AiChatPolicy.maxUsageFileBytes
    ) {
        self.fileURL = sandbox.aiDirectory.appendingPathComponent(Self.fileName).standardizedFileURL
        self.maxBytes = maxBytes
        self.state = Self.loadBestEffort(at: self.fileURL, maxBytes: maxBytes)
    }

    public static func slotKey(profileId: String, modelId: String) -> String {
        "\(profileId)::\(modelId)"
    }

    public func snapshot() -> AiUsageSnapshot {
        state
    }

    public func record(
        profileId: String,
        modelId: String,
        requests: Int64 = 1,
        inputTokens: Int64 = 0,
        outputTokens: Int64 = 0,
        reasoningTokens: Int64 = 0,
        ocrPages: Int64 = 0,
        webSearches: Int64 = 0,
        atMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) throws {
        let key = Self.slotKey(profileId: profileId, modelId: modelId)
        var next = state
        var entry = next.entries[key] ?? AiUsageEntry(profileId: profileId, modelId: modelId)
        entry.requestCount += max(0, requests)
        entry.inputTokens += max(0, inputTokens)
        entry.outputTokens += max(0, outputTokens)
        entry.reasoningTokens += max(0, reasoningTokens)
        entry.ocrPages += max(0, ocrPages)
        entry.webSearches += max(0, webSearches)
        entry.lastUpdatedAtMs = max(entry.lastUpdatedAtMs, max(0, atMs))
        next.entries[key] = entry

        if next.entries.count > Self.maxEntries {
            let sortedOldest = next.entries.sorted { $0.value.lastUpdatedAtMs < $1.value.lastUpdatedAtMs }
            for victim in sortedOldest.prefix(next.entries.count - Self.maxEntries) {
                next.entries.removeValue(forKey: victim.key)
            }
        }

        try persist(next)
        state = next
    }

    public func reset() throws {
        let empty = AiUsageSnapshot()
        try persist(empty)
        state = empty
    }

    private func persist(_ snapshot: AiUsageSnapshot) throws {
        var st = stat()
        if lstat(fileURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw AiUsageStoreError.symlinkDetected
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(snapshot)
        } catch {
            throw AiUsageStoreError.persistenceFailed
        }
        guard data.count <= maxBytes else {
            throw AiUsageStoreError.payloadTooLarge
        }
        guard DurableFileStore.writeAtomicDurable(data: data, to: fileURL) else {
            throw AiUsageStoreError.persistenceFailed
        }
    }

    private static func loadBestEffort(at url: URL, maxBytes: Int) -> AiUsageSnapshot {
        var st = stat()
        guard lstat(url.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              Int(st.st_size) <= maxBytes,
              let data = try? DurableFileStore.readData(at: url),
              data.count <= maxBytes,
              let decoded = try? JSONDecoder().decode(AiUsageSnapshot.self, from: data) else {
            return AiUsageSnapshot()
        }
        return decoded
    }
}
