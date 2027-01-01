import Foundation
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Blind Cupping Domain Models

public enum BlindControlVariable: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case grind
    case temperature
    case curve
    case ratio

    public func displayTitle(localeIsZh: Bool) -> String {
        switch self {
        case .grind:
            return localeIsZh ? "研磨度" : "Grind"
        case .temperature:
            return localeIsZh ? "冲煮水温" : "Brew Temperature"
        case .curve:
            return localeIsZh ? "曲线配方" : "Curve"
        case .ratio:
            return localeIsZh ? "粉水比" : "Brew Ratio"
        }
    }
}

public enum BlindSessionSourceMode: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case liveBrew
    case historyPick
}

public enum BlindSessionPhase: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case setup
    case brewing
    case tasting
    case revealed
}

/// Frozen summary of a linked extraction captured on reveal so blind cupping archives remain
/// readable and AI-reviewable even after `ShotHistoryStore` trims shots beyond 30 days.
public struct BlindCupShotSnapshot: Codable, Equatable, Sendable {
    public var shotId: String
    public var elapsedMs: Int64?
    public var finalWeightHundredthsGram: Int?
    public var meanResistance: Double?
    public var peakPressureBar: Double?
    public var consistencyScore: Int?
    public var recordedAtMs: Int64

    public init(
        shotId: String,
        elapsedMs: Int64? = nil,
        finalWeightHundredthsGram: Int? = nil,
        meanResistance: Double? = nil,
        peakPressureBar: Double? = nil,
        consistencyScore: Int? = nil,
        recordedAtMs: Int64
    ) {
        self.shotId = shotId
        self.elapsedMs = elapsedMs.map { max(0, $0) }
        self.finalWeightHundredthsGram = finalWeightHundredthsGram
        self.meanResistance = meanResistance.flatMap { $0.isFinite ? $0 : nil }
        self.peakPressureBar = peakPressureBar.flatMap { $0.isFinite ? $0 : nil }
        self.consistencyScore = consistencyScore
        self.recordedAtMs = max(0, recordedAtMs)
    }
}

public struct BlindCupEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var blindCode: String
    public var actualVariableLabel: String
    public var actualCurveId: String?
    public var actualTemperatureC: Int?
    public var shotId: String?
    public var snapshot: BlindCupShotSnapshot?
    public var rating: Int?
    public var flavorTags: [String]
    public var tastingNote: String

    public init(
        id: String = UUID().uuidString.lowercased(),
        blindCode: String,
        actualVariableLabel: String,
        actualCurveId: String? = nil,
        actualTemperatureC: Int? = nil,
        shotId: String? = nil,
        snapshot: BlindCupShotSnapshot? = nil,
        rating: Int? = nil,
        flavorTags: [String] = [],
        tastingNote: String = ""
    ) {
        self.id = id
        self.blindCode = blindCode
        self.actualVariableLabel = actualVariableLabel
        self.actualCurveId = actualCurveId
        self.actualTemperatureC = actualTemperatureC
        self.shotId = shotId
        self.snapshot = snapshot
        self.rating = rating
        self.flavorTags = flavorTags
        self.tastingNote = tastingNote
    }
}

public struct BlindCuppingSession: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var createdAtMs: Int64
    public var revealedAtMs: Int64?
    public var sourceMode: BlindSessionSourceMode
    public var phase: BlindSessionPhase
    public var controlVariable: BlindControlVariable
    public var beanId: String?
    public var beanName: String?
    public var baselineSummary: String
    public var shuffled: Bool
    public var cups: [BlindCupEntry]
    public var preferredCupCode: String?
    public var wroteBeanNotes: Bool
    public var wroteJournalNotes: Bool
    public var conclusionSummary: String

    public static func newId() -> String {
        "blind-\(UUID().uuidString.lowercased())"
    }

    public var shortId: String {
        BlindCuppingPresentationModel.shortSessionId(from: id)
    }

    public init(
        id: String = BlindCuppingSession.newId(),
        createdAtMs: Int64,
        revealedAtMs: Int64? = nil,
        sourceMode: BlindSessionSourceMode,
        phase: BlindSessionPhase = .setup,
        controlVariable: BlindControlVariable,
        beanId: String? = nil,
        beanName: String? = nil,
        baselineSummary: String = "",
        shuffled: Bool = true,
        cups: [BlindCupEntry] = [],
        preferredCupCode: String? = nil,
        wroteBeanNotes: Bool = false,
        wroteJournalNotes: Bool = false,
        conclusionSummary: String = ""
    ) {
        self.id = id
        self.createdAtMs = max(0, createdAtMs)
        self.revealedAtMs = revealedAtMs.map { max(0, $0) }
        self.sourceMode = sourceMode
        self.phase = phase
        self.controlVariable = controlVariable
        self.beanId = beanId
        self.beanName = beanName
        self.baselineSummary = baselineSummary
        self.shuffled = shuffled
        self.cups = cups
        self.preferredCupCode = preferredCupCode
        self.wroteBeanNotes = wroteBeanNotes
        self.wroteJournalNotes = wroteJournalNotes
        self.conclusionSummary = conclusionSummary
    }
}

// MARK: - Anti-Spoiler Projection & Idempotent Bean Note Formatter

/// Masked view projection consumed by UI views.
/// Hard anti-spoiler invariant: `revealedVariableLabel`, `revealedCurveId`,
/// `revealedTemperatureC`, and `snapshot` are strictly `nil` whenever `isRevealed == false`.
public struct MaskedBlindCupView: Equatable, Identifiable, Sendable {
    public let id: String
    public let blindCode: String
    public let isRevealed: Bool
    public let revealedVariableLabel: String?
    public let revealedCurveId: String?
    public let revealedTemperatureC: Int?
    public let shotId: String?
    public let snapshot: BlindCupShotSnapshot?
    public let rating: Int?
    public let flavorTags: [String]
    public let tastingNote: String
    public let isPreferred: Bool

    public var hasLinkedShot: Bool {
        shotId != nil
    }

    public init(
        id: String,
        blindCode: String,
        isRevealed: Bool,
        revealedVariableLabel: String?,
        revealedCurveId: String?,
        revealedTemperatureC: Int?,
        shotId: String?,
        snapshot: BlindCupShotSnapshot?,
        rating: Int?,
        flavorTags: [String],
        tastingNote: String,
        isPreferred: Bool
    ) {
        self.id = id
        self.blindCode = blindCode
        self.isRevealed = isRevealed
        self.revealedVariableLabel = revealedVariableLabel
        self.revealedCurveId = revealedCurveId
        self.revealedTemperatureC = revealedTemperatureC
        self.shotId = shotId
        self.snapshot = snapshot
        self.rating = rating
        self.flavorTags = flavorTags
        self.tastingNote = tastingNote
        self.isPreferred = isPreferred
    }
}

public enum BlindCuppingPresentationModel {
    private static let allCupCodes = ["A", "B", "C"]
    private static let uuidRegex = try! NSRegularExpression(
        pattern: #"\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z"#
    )

    private struct DeterministicSeededGenerator: RandomNumberGenerator, Sendable {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Projects cups in blind-code tasting order (`A`, `B`, `C`) and unconditionally masks
    /// `revealedVariableLabel`, `revealedCurveId`, `revealedTemperatureC`, and `snapshot`
    /// while `session.phase != .revealed`.
    public static func visibleCups(for session: BlindCuppingSession) -> [MaskedBlindCupView] {
        let isRevealed = (session.phase == .revealed)
        let preferredCode = session.preferredCupCode?.trimmingCharacters(in: .whitespacesAndNewlines)

        let indexedCups = Array(session.cups.enumerated()).sorted { lhs, rhs in
            if lhs.element.blindCode != rhs.element.blindCode {
                return lhs.element.blindCode.localizedStandardCompare(rhs.element.blindCode) == .orderedAscending
            }
            return lhs.offset < rhs.offset
        }

        return indexedCups.map { _, cup in
            MaskedBlindCupView(
                id: cup.id,
                blindCode: cup.blindCode,
                isRevealed: isRevealed,
                revealedVariableLabel: isRevealed ? cup.actualVariableLabel : nil,
                revealedCurveId: isRevealed ? cup.actualCurveId : nil,
                revealedTemperatureC: isRevealed ? cup.actualTemperatureC : nil,
                shotId: cup.shotId,
                snapshot: isRevealed ? cup.snapshot : nil,
                rating: cup.rating,
                flavorTags: cup.flavorTags,
                tastingNote: cup.tastingNote,
                isPreferred: preferredCode != nil && !preferredCode!.isEmpty && cup.blindCode == preferredCode
            )
        }
    }

    /// Generates exact `["A", "B"]` or `["A", "B", "C"]` cup codes, optionally shuffled.
    public static func makeCupCodes(count: Int, shuffled: Bool) -> [String] {
        var rng = SystemRandomNumberGenerator()
        return makeCupCodes(count: count, shuffled: shuffled, using: &rng)
    }

    /// Deterministic overload with explicit seed for reproducible tests.
    public static func makeCupCodes(count: Int, shuffled: Bool, seed: UInt64) -> [String] {
        var rng = DeterministicSeededGenerator(seed: seed)
        return makeCupCodes(count: count, shuffled: shuffled, using: &rng)
    }

    /// Deterministic overload accepting any custom `RandomNumberGenerator`.
    public static func makeCupCodes<RNG: RandomNumberGenerator>(
        count: Int,
        shuffled: Bool,
        using generator: inout RNG
    ) -> [String] {
        let clampedCount = min(max(count, 2), 3)
        var codes = Array(allCupCodes.prefix(clampedCount))
        if shuffled {
            codes.shuffle(using: &generator)
        }
        return codes
    }

    /// Stable, concise session identifier token used inside idempotent `[盲测 <shortId>]` / `[Blind <shortId>]` tags.
    public static func shortSessionId(from sessionId: String) -> String {
        var candidate = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.hasPrefix("blind-") {
            candidate = String(candidate.dropFirst("blind-".count))
        } else if candidate.hasPrefix("blind_") {
            candidate = String(candidate.dropFirst("blind_".count))
        }

        let sanitizedScalars = candidate.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && scalar != "]" && scalar != "["
        }
        let cleaned = String(String.UnicodeScalarView(sanitizedScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "unknown" }

        let nsRange = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
        if uuidRegex.firstMatch(in: cleaned, options: [], range: nsRange) != nil {
            return String(cleaned.prefix(8)).lowercased()
        }
        if cleaned.count <= 16 {
            return cleaned
        }
        let head = cleaned.prefix(8)
        let tail = cleaned.suffix(6)
        return "\(head)-\(tail)"
    }

    public static func noteTag(sessionId: String, localeIsZh: Bool) -> String {
        let short = shortSessionId(from: sessionId)
        return localeIsZh ? "[盲测 \(short)]" : "[Blind \(short)]"
    }

    /// Formats a concise single-line barista summary tagged with `[盲测 <shortId>]` / `[Blind <shortId>]`.
    /// Never leaks hidden variable labels if invoked on an unrevealed session.
    public static func buildBeanNoteLine(session: BlindCuppingSession, localeIsZh: Bool) -> String {
        let tag = noteTag(sessionId: session.id, localeIsZh: localeIsZh)
        let variableTitle = session.controlVariable.displayTitle(localeIsZh: localeIsZh)
        let summary = sanitizeSingleLine(session.conclusionSummary)

        guard session.phase == .revealed else {
            return localeIsZh
                ? "\(tag) \(variableTitle)盲测（未揭晓）"
                : "\(tag) \(variableTitle) blind cupping (unrevealed)"
        }

        let preferredCup: BlindCupEntry? = {
            guard let code = session.preferredCupCode?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !code.isEmpty else {
                return nil
            }
            return session.cups.first(where: { $0.blindCode == code })
        }()

        var body: String
        if let cup = preferredCup {
            let label = sanitizeSingleLine(cup.actualVariableLabel)
            if localeIsZh {
                if label.isEmpty {
                    body = "\(variableTitle)盲测：偏好杯 \(cup.blindCode)"
                } else {
                    body = "\(variableTitle)盲测：偏好杯 \(cup.blindCode)（\(label)）"
                }
            } else {
                if label.isEmpty {
                    body = "\(variableTitle) blind cupping: preferred Cup \(cup.blindCode)"
                } else {
                    body = "\(variableTitle) blind cupping: preferred Cup \(cup.blindCode) (\(label))"
                }
            }
        } else {
            let count = session.cups.count
            body = localeIsZh
                ? "\(variableTitle)盲测（\(count) 杯）"
                : "\(variableTitle) blind cupping (\(count) cups)"
        }

        if !summary.isEmpty {
            body += " · \(summary)"
        }
        return "\(tag) \(body)"
    }

    /// Appends a blind-cupping summary line to existing bean `brewNotes` idempotently.
    /// Recognizes both Chinese `[盲测 <shortId>]` and English `[Blind <shortId>]` tags so
    /// repeated saves (including after switching app language) never duplicate or overwrite existing text.
    public static func appendIdempotentNoteLine(
        _ line: String,
        sessionId: String,
        to existing: String
    ) -> String {
        let short = shortSessionId(from: sessionId)
        let trimmedRawId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        let zhTag = "[盲测 \(short)]"
        let enTag = "[Blind \(short)]"

        var candidateTags = [zhTag, enTag]
        if !trimmedRawId.isEmpty && trimmedRawId != short {
            candidateTags.append("[盲测 \(trimmedRawId)]")
            candidateTags.append("[Blind \(trimmedRawId)]")
        }

        if candidateTags.contains(where: { existing.contains($0) }) {
            return existing
        }

        let cleanedLine = sanitizeSingleLine(line)
        guard !cleanedLine.isEmpty else {
            return existing
        }

        let taggedLine: String
        if candidateTags.contains(where: { cleanedLine.contains($0) }) {
            taggedLine = cleanedLine
        } else {
            let containsNonASCII = cleanedLine.unicodeScalars.contains { $0.value > 0x7F }
            let prefixTag = containsNonASCII ? zhTag : enTag
            taggedLine = "\(prefixTag) \(cleanedLine)"
        }

        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return taggedLine
        }
        if existing.hasSuffix("\n") {
            return existing + taggedLine
        }
        return existing + "\n" + taggedLine
    }

    private static func sanitizeSingleLine(_ text: String) -> String {
        let flattened = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return flattened
    }
}

// MARK: - Sandbox-Isolated Durable Blind Cupping Store

public enum BlindCuppingStoreError: Error, Equatable, Sendable {
    case invalidSessionId(String)
    case symlinkDetected(String)
    case pathTraversalDetected(String)
    case unsupportedSchemaVersion(Int)
    case corruptedStore(String)
    case persistenceFailed(String)
}

private struct BlindCuppingStoreDocument: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let sessions: [BlindCuppingSession]
}

/// Sandbox-isolated, backup-excluded atomic store (`<sandbox>/blind_cupping_v1/sessions_v1.json`)
/// retaining the newest 100 blind cupping sessions with `F_FULLFSYNC` durability and strict
/// symlink / path-traversal protection.
public actor BlindCuppingStore {
    public static let schemaVersion = 1
    public static let sessionsFileName = "sessions_v1.json"
    public static let maxRetainedSessions = 100
    public static let maxStoreBytes = 8 * 1024 * 1024
    private static let maxSessionIdLength = 128

    public let sandbox: StorageSandbox
    private var sessions: [BlindCuppingSession] = []
    private var isLoaded = false

    public nonisolated var storageDirectory: URL {
        sandbox.blindCuppingDirectory
    }

    public nonisolated var sessionsFileURL: URL {
        sandbox.blindCuppingDirectory
            .appendingPathComponent(Self.sessionsFileName)
            .standardizedFileURL
    }

    public init(sandbox: StorageSandbox) {
        self.sandbox = sandbox
    }

    // MARK: - Public API

    public static func isValidSessionId(_ id: String) -> Bool {
        guard !id.isEmpty,
              id.count <= maxSessionIdLength,
              id.trimmingCharacters(in: .whitespacesAndNewlines) == id,
              !id.contains("/"),
              !id.contains("\\"),
              !id.contains(".."),
              id != ".",
              !id.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return false
        }
        return true
    }

    public func loadSessions() throws -> [BlindCuppingSession] {
        try validateStoragePathsLocked()
        try loadIfNeededLocked()
        return sessions
    }

    public func reload() throws {
        isLoaded = false
        sessions = []
        try validateStoragePathsLocked()
        try loadIfNeededLocked()
    }

    public func session(id: String) throws -> BlindCuppingSession? {
        try validateSessionId(id)
        try validateStoragePathsLocked()
        try loadIfNeededLocked()
        return sessions.first(where: { $0.id == id })
    }

    public func saveSession(_ session: BlindCuppingSession) throws {
        try validateSessionId(session.id)
        try validateStoragePathsLocked()
        try ensureStorageDirectoryLocked()
        try loadIfNeededLocked()

        var next = sessions.filter { $0.id != session.id }
        next.append(session)
        next = Self.sortAndTrim(next)

        try persistLocked(next)
        sessions = next
        isLoaded = true
    }

    public func deleteSession(id: String) throws {
        try validateSessionId(id)
        try validateStoragePathsLocked()
        try loadIfNeededLocked()

        let next = sessions.filter { $0.id != id }
        guard next.count != sessions.count else {
            return
        }

        try ensureStorageDirectoryLocked()
        try persistLocked(next)
        sessions = next
        isLoaded = true
    }

    public func recentRevealedSessions(limit: Int = 20) throws -> [BlindCuppingSession] {
        try validateStoragePathsLocked()
        try loadIfNeededLocked()
        let clampedLimit = max(0, limit)
        guard clampedLimit > 0 else { return [] }

        let revealed = sessions
            .filter { $0.phase == .revealed }
            .sorted { lhs, rhs in
                let lhsTime = lhs.revealedAtMs ?? lhs.createdAtMs
                let rhsTime = rhs.revealedAtMs ?? rhs.createdAtMs
                if lhsTime != rhsTime {
                    return lhsTime > rhsTime
                }
                if lhs.createdAtMs != rhs.createdAtMs {
                    return lhs.createdAtMs > rhs.createdAtMs
                }
                return lhs.id > rhs.id
            }
        return Array(revealed.prefix(clampedLimit))
    }

    // MARK: - Internal Persistence & Validation

    private func validateSessionId(_ id: String) throws {
        if id.contains("/") || id.contains("\\") || id.contains("..") || id == "." {
            throw BlindCuppingStoreError.pathTraversalDetected(id)
        }
        guard Self.isValidSessionId(id) else {
            throw BlindCuppingStoreError.invalidSessionId(id)
        }
    }

    private func validateStoragePathsLocked() throws {
        try Self.ensureNotSymlink(sandbox.rootDirectory)
        guard sandbox.contains(sandbox.blindCuppingDirectory) else {
            throw BlindCuppingStoreError.pathTraversalDetected(sandbox.blindCuppingDirectory.lastPathComponent)
        }
        try Self.ensureNotSymlink(sandbox.blindCuppingDirectory)

        var dirStat = stat()
        if lstat(sandbox.blindCuppingDirectory.path, &dirStat) == 0,
           (dirStat.st_mode & S_IFMT) != S_IFDIR {
            throw BlindCuppingStoreError.corruptedStore("\(sandbox.blindCuppingDirectory.lastPathComponent) is not a directory")
        }

        let fileURL = sessionsFileURL
        guard sandbox.contains(fileURL),
              Self.isStrictlyInside(fileURL, directory: sandbox.blindCuppingDirectory) else {
            throw BlindCuppingStoreError.pathTraversalDetected(fileURL.lastPathComponent)
        }
        try Self.ensureNotSymlink(fileURL)
    }

    private func ensureStorageDirectoryLocked() throws {
        do {
            try sandbox.prepareDirectories()
        } catch let sandboxError as StorageSandboxError {
            switch sandboxError {
            case .symlinkPath(let path):
                throw BlindCuppingStoreError.symlinkDetected(URL(fileURLWithPath: path).lastPathComponent)
            case .directoryUnavailable(let detail):
                throw BlindCuppingStoreError.persistenceFailed(detail)
            }
        } catch {
            throw BlindCuppingStoreError.persistenceFailed(error.localizedDescription)
        }
        try validateStoragePathsLocked()
    }

    private func loadIfNeededLocked() throws {
        guard !isLoaded else { return }

        guard let data = try Self.readRegularFileNoFollow(at: sessionsFileURL, maxBytes: Self.maxStoreBytes) else {
            sessions = []
            isLoaded = true
            return
        }

        let decoded: BlindCuppingStoreDocument
        do {
            decoded = try JSONDecoder().decode(BlindCuppingStoreDocument.self, from: data)
        } catch {
            throw BlindCuppingStoreError.corruptedStore(error.localizedDescription)
        }

        guard decoded.schemaVersion == Self.schemaVersion else {
            throw BlindCuppingStoreError.unsupportedSchemaVersion(decoded.schemaVersion)
        }

        sessions = Self.sortAndTrim(decoded.sessions)
        isLoaded = true
    }

    private func persistLocked(_ nextSessions: [BlindCuppingSession]) throws {
        try validateStoragePathsLocked()

        let document = BlindCuppingStoreDocument(
            schemaVersion: Self.schemaVersion,
            sessions: nextSessions
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        let data: Data
        do {
            data = try encoder.encode(document)
        } catch {
            throw BlindCuppingStoreError.persistenceFailed(error.localizedDescription)
        }

        let rootDir = sandbox.rootDirectory
        let storageDir = sandbox.blindCuppingDirectory
        let targetURL = sessionsFileURL

        let wrote = DurableFileStore.writeAtomicDurable(
            data: data,
            to: targetURL,
            beforeRename: {
                !Self.isSymlink(rootDir)
                    && !Self.isSymlink(storageDir)
                    && !Self.isSymlink(targetURL)
            }
        )
        guard wrote else {
            throw BlindCuppingStoreError.persistenceFailed("failed to atomically write \(Self.sessionsFileName)")
        }
    }

    private static func sortAndTrim(_ input: [BlindCuppingSession]) -> [BlindCuppingSession] {
        let sorted = input.sorted { lhs, rhs in
            if lhs.createdAtMs != rhs.createdAtMs {
                return lhs.createdAtMs > rhs.createdAtMs
            }
            let lhsRevealed = lhs.revealedAtMs ?? 0
            let rhsRevealed = rhs.revealedAtMs ?? 0
            if lhsRevealed != rhsRevealed {
                return lhsRevealed > rhsRevealed
            }
            return lhs.id > rhs.id
        }
        if sorted.count > maxRetainedSessions {
            return Array(sorted.prefix(maxRetainedSessions))
        }
        return sorted
    }

    // MARK: - POSIX Symlink-Safe File Helpers

    private static func isSymlink(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func ensureNotSymlink(_ url: URL) throws {
        if isSymlink(url) {
            throw BlindCuppingStoreError.symlinkDetected(url.lastPathComponent)
        }
    }

    private static func isStrictlyInside(_ url: URL, directory: URL) -> Bool {
        let dirPath = directory.standardizedFileURL.path
        let candidate = url.standardizedFileURL.path
        return candidate.hasPrefix(dirPath + "/")
    }

    private static func readRegularFileNoFollow(at url: URL, maxBytes: Int) throws -> Data? {
        try ensureNotSymlink(url)

        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                return nil
            }
            if err == ELOOP {
                throw BlindCuppingStoreError.symlinkDetected(url.lastPathComponent)
            }
            throw BlindCuppingStoreError.persistenceFailed("unable to open \(url.lastPathComponent) (errno=\(err))")
        }
        defer { _ = close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw BlindCuppingStoreError.persistenceFailed("unable to stat \(url.lastPathComponent)")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw BlindCuppingStoreError.corruptedStore("\(url.lastPathComponent) is not a regular file")
        }
        if st.st_size > Int64(maxBytes) {
            throw BlindCuppingStoreError.corruptedStore("\(url.lastPathComponent) exceeds maximum allowed size")
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                read(fd, rawBuffer.baseAddress, rawBuffer.count)
            }
            if count > 0 {
                if data.count + count > maxBytes {
                    throw BlindCuppingStoreError.corruptedStore("\(url.lastPathComponent) exceeds maximum allowed size")
                }
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                throw BlindCuppingStoreError.persistenceFailed("read failed for \(url.lastPathComponent)")
            }
        }
    }
}
