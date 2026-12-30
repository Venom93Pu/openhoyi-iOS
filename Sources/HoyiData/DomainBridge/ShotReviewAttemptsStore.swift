import Foundation
import HoyiSession

public enum ShotReviewStatus: String, Codable, Equatable, Sendable {
    case pending = "PENDING"
    case ready = "READY"
    case failed = "FAILED"
    case unknown = "UNKNOWN"
}

public struct ShotReviewResult: Equatable, Sendable {
    public let status: ShotReviewStatus
    public let text: String?

    public init(status: ShotReviewStatus, text: String? = nil) {
        self.status = status
        self.text = text
    }
}

public enum ShotReviewAttemptsError: Error, Equatable, Sendable {
    case corruptedStore(String)
    case invalidEntry(String)
    case persistenceFailed(String)
}

/// Atomic, fail-closed actor managing `files/ai_automatic_shot_review_attempts_v1.json`
/// for both M5b (`HoyiAI` automatic shot review) and M5c (`HoyiNetwork` Open MCP `get_shot_ai_review`).
///
/// Invariants matching `PassthroughDocumentValidator.validateShotReviewAttempts` & upstream `BoundedShotReviewLedger`:
/// - `<= 2 MiB` file size, `<= 500` entries (`ShotHistoryStore.maxEntries`)
/// - `shotId` matches `[A-Za-z0-9-]{1,64}`
/// - `READY` strictly requires `1...360` UTF-16 chars `text`; non-`READY` strictly forbids `text`
/// - Corrupt disk state fails closed and NEVER overwrites or erases the existing file
/// - Atomic `F_FULLFSYNC` writes via `DurableFileStore.writeAtomicDurable`
public actor ShotReviewAttemptsStore {
    public static let fileName = PassthroughDocumentValidator.shotReviewAttemptsFileName
    public static let maxBytes = PassthroughDocumentValidator.maxShotReviewAttemptsBytes
    public static let maxEntries = PassthroughDocumentValidator.maxShotReviewEntries
    public static let maxResponseChars = PassthroughDocumentValidator.maxShotReviewResponseChars
    public static let maxSlotChars = 115

    public let fileURL: URL

    private var retained: Set<String> = []
    private var loaded: Result<[String: ShotReviewResult], ShotReviewAttemptsError>

    public init(sandbox: StorageSandbox) {
        self.init(fileURL: sandbox.filesDirectory.appendingPathComponent(Self.fileName))
    }

    public init(fileURL: URL) {
        self.fileURL = fileURL.standardizedFileURL
        self.loaded = Self.loadFromDiskSync(at: self.fileURL)
    }

    public var isCorrupted: Bool {
        if case .failure = loaded { return true }
        return false
    }

    public func publishRetained(_ ids: Set<String>) {
        retained = ids.count <= Self.maxEntries ? ids : []
    }

    /// Re-reads the ledger from disk cleanly (e.g. immediately after `AppBackupEngine.restoreBackup`).
    public func reloadFromDisk() {
        loaded = Self.loadFromDiskSync(at: fileURL)
    }

    public func read(shotId: String) -> ShotReviewResult? {
        guard case .success(let rows) = loaded else { return nil }
        return rows[shotId]
    }

    public func allEntries() throws -> [String: ShotReviewResult] {
        try loaded.get()
    }

    /// Atomically prunes non-retained entries and persists a `PENDING` marker before any network call.
    @discardableResult
    public func reserve(shotId: String) -> Bool {
        guard retained.contains(shotId),
              ExtractionSamplesProjection.isValidShotId(shotId),
              case .success(let current) = loaded,
              current[shotId] == nil else {
            return false
        }
        var next = current.filter { retained.contains($0.key) }
        next[shotId] = ShotReviewResult(status: .pending)
        return (try? commit(next)) != nil
    }

    /// Finalizes a previously `PENDING` attempt to `READY`, `FAILED`, or `UNKNOWN`.
    public func finish(shotId: String, result: ShotReviewResult) throws {
        let current = try loaded.get()
        try Self.validateResult(result, shotId: shotId)
        guard current[shotId]?.status == .pending else { return }
        var next = current.filter { retained.contains($0.key) }
        if next[shotId] != nil {
            next[shotId] = result
        }
        try commit(next)
    }

    @discardableResult
    public func prune() -> Bool {
        guard case .success(let current) = loaded else { return false }
        let next = current.filter { retained.contains($0.key) }
        if next.count == current.count { return true }
        return (try? commit(next)) != nil
    }

    /// Validates and joins a 3-slot automatic shot review (`good`, `deviation`, `nextCup`).
    /// Each slot must be non-empty single-line text (`1...115` UTF-16 chars, no control/newline chars)
    /// and the `\n`-joined total must be `<= 360` UTF-16 chars.
    public static func validateThreeSlotReview(
        good: String,
        deviation: String,
        nextCup: String
    ) throws -> String {
        let slots = [good, deviation, nextCup]
        for (index, slot) in slots.enumerated() {
            guard !slot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (1...maxSlotChars).contains(slot.utf16.count),
                  DomainProposalTextPolicy.isSafeSingleLine(slot, maxChars: maxSlotChars) else {
                throw ShotReviewAttemptsError.invalidEntry("Invalid review slot \(index)")
            }
        }
        let joined = slots.joined(separator: "\n")
        guard (1...maxResponseChars).contains(joined.utf16.count) else {
            throw ShotReviewAttemptsError.invalidEntry("Joined review exceeds \(maxResponseChars) chars")
        }
        return joined
    }

    // MARK: - Internal Codec & Atomic Persistence

    private func commit(_ next: [String: ShotReviewResult]) throws {
        guard next.count <= Self.maxEntries else {
            throw ShotReviewAttemptsError.invalidEntry("Entry count exceeds \(Self.maxEntries)")
        }
        var root: [String: Any] = [:]
        root.reserveCapacity(next.count)
        for (id, result) in next {
            try Self.validateResult(result, shotId: id)
            var row: [String: Any] = ["status": result.status.rawValue]
            if let text = result.text {
                row["text"] = text
            }
            root[id] = row
        }
        let data: Data
        do {
            data = try JSONSerialization.data(
                withJSONObject: root,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
        } catch {
            throw ShotReviewAttemptsError.persistenceFailed("JSON encode failed: \(error)")
        }
        guard data.count <= Self.maxBytes else {
            throw ShotReviewAttemptsError.invalidEntry("Encoded attempts exceed \(Self.maxBytes) bytes")
        }
        do {
            try PassthroughDocumentValidator.validateShotReviewAttempts(data)
        } catch {
            throw ShotReviewAttemptsError.invalidEntry("Failed passthrough self-check: \(error)")
        }
        guard DurableFileStore.writeAtomicDurable(data: data, to: fileURL) else {
            throw ShotReviewAttemptsError.persistenceFailed("Failed to write \(fileURL.lastPathComponent)")
        }
        loaded = .success(next)
    }

    private static func validateResult(_ result: ShotReviewResult, shotId: String) throws {
        guard ExtractionSamplesProjection.isValidShotId(shotId) else {
            throw ShotReviewAttemptsError.invalidEntry("Invalid shotId: \(shotId)")
        }
        if result.status == .ready {
            guard let text = result.text, (1...maxResponseChars).contains(text.utf16.count) else {
                throw ShotReviewAttemptsError.invalidEntry("READY review requires 1...\(maxResponseChars) UTF-16 chars text")
            }
        } else {
            guard result.text == nil else {
                throw ShotReviewAttemptsError.invalidEntry("Non-READY review must not contain text")
            }
        }
    }

    private static func loadFromDiskSync(at url: URL) -> Result<[String: ShotReviewResult], ShotReviewAttemptsError> {
        let rawData: Data?
        do {
            rawData = try DurableFileStore.readData(at: url)
        } catch {
            return .failure(.corruptedStore("Unable to read attempts file: \(error)"))
        }
        guard let rawData else {
            return .success([:])
        }
        do {
            try PassthroughDocumentValidator.validateShotReviewAttempts(rawData)
            guard let parsed = try JSONSerialization.jsonObject(with: rawData, options: []) as? [String: Any] else {
                return .failure(.corruptedStore("Root is not a JSON object"))
            }
            var map: [String: ShotReviewResult] = [:]
            map.reserveCapacity(parsed.count)
            for (shotId, rawRow) in parsed {
                guard let row = rawRow as? [String: Any],
                      let statusStr = row["status"] as? String,
                      let status = ShotReviewStatus(rawValue: statusStr) else {
                    return .failure(.corruptedStore("Malformed attempt entry \(shotId)"))
                }
                let text = row["text"] as? String
                map[shotId] = ShotReviewResult(status: status, text: text)
            }
            return .success(map)
        } catch {
            return .failure(.corruptedStore("Corrupted attempts file: \(error)"))
        }
    }
}
