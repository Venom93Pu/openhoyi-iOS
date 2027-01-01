import Foundation
import HoyiProtocol
import HoyiSession
#if canImport(CoreFoundation)
import CoreFoundation
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public extension CustomCurveDocument {
    /// Generates a new mutable local draft identifier (`draft-<lowercase-uuid>`).
    static func newId() -> String {
        "draft-\(UUID().uuidString.lowercased())"
    }
}

public enum CustomCurveStoreError: Error, Equatable, Sendable {
    case corruptedStore(String)
    case persistenceFailed(String)
    case invalidDocument(String)
    case curveDeleted(String)
    case curveChanged(String)
    case curveUnavailable(String)
    case curveInUse(String)
    case staleRevision(String)
    case duplicateId(String)
}

/// Monotonic 6-second timed undo holder shared across custom curve and sequence deletions.
/// Reference-typed and lock-protected so `CustomCurveStore`, `CurveSequenceStore`, and UI layers
/// share a single mutually exclusive pending-undo slot without actor reentrancy gaps.
/// Mirrors Android `PendingCurveDeletionState`.
public final class PendingCurveDeletionState: @unchecked Sendable {
    public static let defaultTimeoutMs: Int64 = 6_000

    private let lock = NSLock()
    private let timeoutMs: Int64
    private let clock: @Sendable () -> Int64
    private var curveDeletion: CustomCurveStore.Deletion?
    private var sequenceDeletion: CurveSequenceStore.Deletion?
    private var expiresAtMs: Int64 = 0

    public var curve: CustomCurveStore.Deletion? {
        lock.lock()
        defer { lock.unlock() }
        return curveDeletion
    }

    public var sequence: CurveSequenceStore.Deletion? {
        lock.lock()
        defer { lock.unlock() }
        return sequenceDeletion
    }

    public init(
        timeoutMs: Int64 = defaultTimeoutMs,
        clock: @escaping @Sendable () -> Int64 = defaultMonotonicMs
    ) {
        self.timeoutMs = max(0, timeoutMs)
        self.clock = clock
    }

    public func recordCurve(_ deletion: CustomCurveStore.Deletion) {
        lock.lock()
        sequenceDeletion = nil
        curveDeletion = deletion
        expiresAtMs = clock() + timeoutMs
        lock.unlock()
    }

    public func recordSequence(_ deletion: CurveSequenceStore.Deletion) {
        lock.lock()
        curveDeletion = nil
        sequenceDeletion = deletion
        expiresAtMs = clock() + timeoutMs
        lock.unlock()
    }

    public func clear() {
        lock.lock()
        clearLocked()
        lock.unlock()
    }

    public func clearIfCurve(token: String) {
        lock.lock()
        if curveDeletion?.token == token {
            clearLocked()
        }
        lock.unlock()
    }

    public func clearIfCurve(id: String) {
        lock.lock()
        if curveDeletion?.document.id == id {
            clearLocked()
        }
        lock.unlock()
    }

    public func clearIfSequence(token: String) {
        lock.lock()
        if sequenceDeletion?.token == token {
            clearLocked()
        }
        lock.unlock()
    }

    public func clearIfSequence(id: String) {
        lock.lock()
        if sequenceDeletion?.document.id == id {
            clearLocked()
        }
        lock.unlock()
    }

    /// Atomically checks expiration and returns the pending curve deletion, if still active.
    public func activeCurve() -> CustomCurveStore.Deletion? {
        lock.lock()
        defer { lock.unlock() }
        guard remainingMsLocked() != nil else { return nil }
        return curveDeletion
    }

    /// Atomically checks expiration and returns the pending sequence deletion, if still active.
    public func activeSequence() -> CurveSequenceStore.Deletion? {
        lock.lock()
        defer { lock.unlock() }
        guard remainingMsLocked() != nil else { return nil }
        return sequenceDeletion
    }

    /// Clears expired state and returns remaining milliseconds, or `nil` when nothing is pending.
    public func remainingMs() -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        return remainingMsLocked()
    }

    private func remainingMsLocked() -> Int64? {
        guard curveDeletion != nil || sequenceDeletion != nil else { return nil }
        let remaining = expiresAtMs - clock()
        guard remaining > 0 else {
            clearLocked()
            return nil
        }
        return remaining
    }

    private func clearLocked() {
        curveDeletion = nil
        sequenceDeletion = nil
        expiresAtMs = 0
    }

    public static func defaultMonotonicMs() -> Int64 {
        #if canImport(Darwin)
        let ns = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        return Int64(ns / 1_000_000)
        #else
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return Int64(ts.tv_sec) * 1_000 + Int64(ts.tv_nsec / 1_000_000)
        #endif
    }
}

/// Atomic single-writer persistence for user custom curves (`custom_curves_v1.json`).
/// Dynamically writes `storeVersion = 1` when `archived` and `clearedBindings` are empty,
/// upgrading to `storeVersion = 2` on soft delete and downgrading back to `1` once empty.
/// Corruption throws without overwriting or deleting the original disk file.
public actor CustomCurveStore {
    public static let fileName = "custom_curves_v1.json"

    public enum ImportStatus: String, Equatable, Sendable {
        case saved
        case alreadyExists
        case conflict
    }

    public struct ImportResult: Equatable, Sendable {
        public let status: ImportStatus
        public let document: CustomCurveDocument

        public init(status: ImportStatus, document: CustomCurveDocument) {
            self.status = status
            self.document = document
        }
    }

    public struct Deletion: Equatable, Sendable {
        public let document: CustomCurveDocument
        public let token: String
        public let bindings: [Int: String]

        internal init(document: CustomCurveDocument, token: String, bindings: [Int: String]) {
            self.document = document
            self.token = token
            self.bindings = bindings
        }
    }

    public struct ManualEdit: Equatable, Sendable {
        public let document: CustomCurveDocument
        public let epoch: String
        public let revision: Int64

        public init(document: CustomCurveDocument, epoch: String, revision: Int64) {
            self.document = document
            self.epoch = epoch
            self.revision = revision
        }
    }

    public enum ManualSaveResult: Equatable, Sendable {
        case saved
        case stale
        case inUse
    }

    private struct State: Sendable {
        var documentOrder: [String] = []
        var documents: [String: CustomCurveDocument] = [:]
        var archived: [String: String] = [:]
        var clearedBindings: [Int: String] = [:]
    }

    public let fileURL: URL
    public let manualEditEpoch: String = UUID().uuidString.lowercased()
    public let pendingDeletionState: PendingCurveDeletionState
    public private(set) var revision: Int64 = 0

    private var state: State
    private var manualRevisions: [String: Int64] = [:]

    public init(
        sandbox: StorageSandbox,
        clock: @escaping @Sendable () -> Int64 = PendingCurveDeletionState.defaultMonotonicMs,
        pendingDeletionState: PendingCurveDeletionState? = nil
    ) throws {
        try self.init(
            fileURL: sandbox.filesDirectory.appendingPathComponent(Self.fileName),
            clock: clock,
            pendingDeletionState: pendingDeletionState
        )
    }

    public init(
        fileURL: URL,
        clock: @escaping @Sendable () -> Int64 = PendingCurveDeletionState.defaultMonotonicMs,
        pendingDeletionState: PendingCurveDeletionState? = nil
    ) throws {
        self.fileURL = fileURL.standardizedFileURL
        self.pendingDeletionState = pendingDeletionState ?? PendingCurveDeletionState(clock: clock)
        if let rawData = try DurableFileStore.readData(at: self.fileURL) {
            self.state = try Self.decode(rawData)
        } else {
            self.state = State()
        }
    }

    public func list() -> [CustomCurveDocument] {
        state.documentOrder.compactMap { id in
            guard state.archived[id] == nil else { return nil }
            return state.documents[id]
        }
    }

    public func find(id: String) -> CustomCurveDocument? {
        guard state.archived[id] == nil else { return nil }
        return state.documents[id]
    }

    /// History can still resolve the retained name without making archived parameters executable.
    public func historicalName(id: String) -> String? {
        state.documents[id]?.name
    }

    public func items() -> [CurveLibraryItem] {
        list().map { doc in
            CurveLibraryItem(
                id: doc.id,
                name: doc.name,
                category: doc.category ?? "local-draft",
                details: "",
                controlProfile: nil,
                customDocument: doc
            )
        }
    }

    public func presetBinding(slot: Int, stored: String?) -> String? {
        guard let stored, state.clearedBindings[slot] == stored else {
            return stored
        }
        return PresetSlots.empty
    }

    public func clearedBindingsSnapshot() -> [Int: String] {
        state.clearedBindings
    }

    public func save(_ document: CustomCurveDocument, expected: CustomCurveDocument? = nil) throws {
        try Self.validate(document)
        guard state.archived[document.id] == nil else {
            throw CustomCurveStoreError.curveDeleted(document.id)
        }
        if let expected, state.documents[document.id] != expected {
            throw CustomCurveStoreError.curveChanged(document.id)
        }
        if state.documents[document.id] == document {
            return
        }
        var next = state
        if next.documents[document.id] == nil {
            next.documentOrder.append(document.id)
        }
        next.documents[document.id] = document
        try commit(next)
    }

    public func saveCopy(_ document: CustomCurveDocument) throws -> CustomCurveDocument {
        var newId: String
        repeat {
            newId = CustomCurveDocument.newId()
        } while state.documents[newId] != nil
        let copy = Self.copying(document, id: newId)
        try save(copy)
        guard let saved = find(id: newId) else {
            throw CustomCurveStoreError.curveUnavailable(newId)
        }
        return saved
    }

    public func manualEditSnapshot(id: String) -> ManualEdit? {
        guard let doc = find(id: id), doc.isEditable else { return nil }
        return ManualEdit(
            document: doc,
            epoch: manualEditEpoch,
            revision: manualRevisions[id] ?? 0
        )
    }

    public func saveManualEdit(
        _ document: CustomCurveDocument,
        expected: ManualEdit,
        permitted: @Sendable () -> Bool = { true }
    ) throws -> ManualSaveResult {
        try Self.validate(document)
        guard document.isEditable,
              document.id == expected.document.id,
              expected.document.isEditable else {
            throw CustomCurveStoreError.invalidDocument("Manual edit requires editable matching document")
        }
        guard expected.epoch == manualEditEpoch,
              expected.revision == (manualRevisions[document.id] ?? 0),
              find(id: document.id) == expected.document else {
            return .stale
        }
        if document == expected.document {
            return .saved
        }
        guard permitted() else {
            return .inUse
        }
        try save(document, expected: expected.document)
        return .saved
    }

    /// Native-confirmed AI proposals use a store-wide revision to reject changed-and-restored (ABA) targets.
    public func aiWriteSnapshot(id: String?) -> (revision: Int64, document: CustomCurveDocument?) {
        (revision, id.flatMap(find(id:)))
    }

    public func saveAiConfirmed(
        _ document: CustomCurveDocument,
        expected: CustomCurveDocument?,
        expectedRevision: Int64,
        permitted: @Sendable () -> Bool = { true }
    ) throws {
        try Self.validate(document)
        guard revision == expectedRevision else {
            throw CustomCurveStoreError.staleRevision("Curve library changed; propose again")
        }
        guard document.isEditable else {
            throw CustomCurveStoreError.invalidDocument("AI confirmed save requires editable curve")
        }
        guard state.archived[document.id] == nil else {
            throw CustomCurveStoreError.curveDeleted(document.id)
        }
        if let expected {
            guard expected.id == document.id, expected.isEditable else {
                throw CustomCurveStoreError.invalidDocument("Expected curve mismatch")
            }
            guard state.documents[document.id] == expected else {
                throw CustomCurveStoreError.staleRevision("Curve changed; propose again")
            }
        } else if state.documents[document.id] != nil {
            throw CustomCurveStoreError.duplicateId(document.id)
        }
        guard permitted() else {
            throw CustomCurveStoreError.curveInUse(document.id)
        }
        try save(document, expected: expected)
    }

    public func delete(
        id: String,
        bindings: [Int: String],
        expected: CustomCurveDocument? = nil,
        permitted: @Sendable () -> Bool = { true }
    ) throws -> Deletion {
        guard let document = find(id: id) else {
            throw CustomCurveStoreError.curveUnavailable(id)
        }
        if let expected, expected != document {
            throw CustomCurveStoreError.curveChanged(id)
        }
        guard permitted() else {
            throw CustomCurveStoreError.curveInUse(id)
        }

        var affected: [Int: String] = [:]
        for (slot, raw) in bindings {
            let resolved = try PresetSlots.curveId(slot: slot, raw: raw)
            if resolved == id && presetBinding(slot: slot, stored: raw) != PresetSlots.empty {
                affected[slot] = raw
            }
        }

        let deletion = Deletion(
            document: document,
            token: UUID().uuidString.lowercased(),
            bindings: affected
        )
        var next = state
        next.archived[id] = deletion.token
        for (slot, raw) in affected {
            next.clearedBindings[slot] = raw
        }
        try commit(next)
        pendingDeletionState.recordCurve(deletion)
        return deletion
    }

    @discardableResult
    public func undo(_ deletion: Deletion) throws -> Bool {
        let id = deletion.document.id
        guard state.archived[id] == deletion.token,
              state.documents[id] == deletion.document else {
            return false
        }
        var next = state
        next.archived.removeValue(forKey: id)
        for (slot, raw) in deletion.bindings {
            if next.clearedBindings[slot] == raw {
                next.clearedBindings.removeValue(forKey: slot)
            }
        }
        try commit(next)
        pendingDeletionState.clearIfCurve(token: deletion.token)
        return true
    }

    @discardableResult
    public func undoPending() throws -> Bool {
        guard let deletion = pendingDeletionState.activeCurve() else {
            return false
        }
        return try undo(deletion)
    }

    public func pendingDeletionRemainingMs() -> Int64? {
        pendingDeletionState.remainingMs()
    }

    public func clearPendingDeletion() {
        pendingDeletionState.clear()
    }

    public func importDocument(_ document: CustomCurveDocument) throws -> ImportResult {
        try Self.validate(document)
        if let existing = state.documents[document.id] {
            if existing != document {
                return ImportResult(status: .conflict, document: existing)
            }
            if state.archived[document.id] == nil {
                return ImportResult(status: .alreadyExists, document: existing)
            }
            // Explicit same-content reimport unarchives the document while keeping cleared slots empty.
            var next = state
            next.archived.removeValue(forKey: document.id)
            try commit(next)
            pendingDeletionState.clearIfCurve(id: document.id)
            return ImportResult(status: .saved, document: existing)
        }
        try save(document)
        guard let saved = find(id: document.id) else {
            throw CustomCurveStoreError.curveUnavailable(document.id)
        }
        return ImportResult(status: .saved, document: saved)
    }

    private func commit(_ next: State) throws {
        var documentsArray: [Any] = []
        documentsArray.reserveCapacity(next.documentOrder.count)
        for id in next.documentOrder {
            guard let doc = next.documents[id] else { continue }
            documentsArray.append(try CurveStoreJSON.jsonObject(fromEncoded: try doc.encode()))
        }

        let archivedObject: [String: Any] = next.archived
        var clearedObject: [String: Any] = [:]
        clearedObject.reserveCapacity(next.clearedBindings.count)
        for (slot, raw) in next.clearedBindings {
            clearedObject[String(slot)] = raw
        }

        let version = (next.archived.isEmpty && next.clearedBindings.isEmpty) ? 1 : 2
        let payload: Any = version == 1
            ? documentsArray
            : [documentsArray, archivedObject, clearedObject]
        let checksum: String
        do {
            checksum = try CanonicalJSONChecksum.sha256Hex(payload)
        } catch {
            throw CustomCurveStoreError.persistenceFailed("checksum failed: \(error)")
        }

        var root: [String: Any] = [
            "storeVersion": version,
            "documents": documentsArray,
            "checksum": checksum,
        ]
        if version == 2 {
            root["archived"] = archivedObject
            root["clearedBindings"] = clearedObject
        }

        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: root, options: [])
        } catch {
            throw CustomCurveStoreError.persistenceFailed("serialization failed: \(error)")
        }

        guard DurableFileStore.writeAtomicDurable(data: data, to: fileURL) else {
            throw CustomCurveStoreError.persistenceFailed("failed to write \(fileURL.lastPathComponent)")
        }

        let allIds = Set(state.documents.keys).union(next.documents.keys)
        for id in allIds {
            if state.documents[id] != next.documents[id] || state.archived[id] != next.archived[id] {
                manualRevisions[id] = (manualRevisions[id] ?? 0) + 1
            }
        }
        state = next
        revision += 1
    }

    private static func decode(_ rawData: Data) throws -> State {
        do {
            let root = try CurveStoreJSON.parseRootObject(rawData)
            let version = try CurveStoreJSON.exactInt(root, key: "storeVersion")
            guard version == 1 || version == 2 else {
                throw CustomCurveStoreError.corruptedStore("Unsupported storeVersion \(version)")
            }
            let expectedKeys: Set<String> = version == 1
                ? ["storeVersion", "documents", "checksum"]
                : ["storeVersion", "documents", "archived", "clearedBindings", "checksum"]
            guard Set(root.keys) == expectedKeys else {
                throw CustomCurveStoreError.corruptedStore("Unexpected root keys")
            }

            guard let array = root["documents"] as? [Any] else {
                throw CustomCurveStoreError.corruptedStore("documents must be a JSON array")
            }
            let archivedObj: [String: Any]
            let clearedObj: [String: Any]
            if version == 2 {
                guard let a = root["archived"] as? [String: Any],
                      let c = root["clearedBindings"] as? [String: Any] else {
                    throw CustomCurveStoreError.corruptedStore("archived/clearedBindings must be JSON objects")
                }
                archivedObj = a
                clearedObj = c
            } else {
                archivedObj = [:]
                clearedObj = [:]
            }

            let payload: Any = version == 1
                ? array
                : [array, archivedObj, clearedObj]
            let storedChecksum = try CurveStoreJSON.string(root, key: "checksum")
            let actualChecksum = try CanonicalJSONChecksum.sha256Hex(payload)
            guard storedChecksum == actualChecksum else {
                throw CustomCurveStoreError.corruptedStore("checksum mismatch")
            }

            var state = State()
            state.documentOrder.reserveCapacity(array.count)
            for element in array {
                guard let docObject = element as? [String: Any] else {
                    throw CustomCurveStoreError.corruptedStore("document entry must be a JSON object")
                }
                let encoded = try CurveStoreJSON.stringifyObject(docObject)
                let doc = try CustomCurveDocument.decode(encoded)
                guard !doc.isBuiltInPreset, !AdvancedCurveProfile.isPresetId(doc.id), doc.id.hasPrefix("draft-") else {
                    throw CustomCurveStoreError.corruptedStore("built-in preset forbidden in store: \(doc.id)")
                }
                guard state.documents[doc.id] == nil else {
                    throw CustomCurveStoreError.corruptedStore("duplicate stored draft \(doc.id)")
                }
                state.documentOrder.append(doc.id)
                state.documents[doc.id] = doc
            }

            for (id, rawToken) in archivedObj {
                guard state.documents[id] != nil else {
                    throw CustomCurveStoreError.corruptedStore("archived id missing from documents: \(id)")
                }
                guard let token = rawToken as? String,
                      !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CustomCurveStoreError.corruptedStore("invalid archive token for \(id)")
                }
                state.archived[id] = token
            }

            for (key, rawBinding) in clearedObj {
                guard let slot = Int(key), String(slot) == key else {
                    throw CustomCurveStoreError.corruptedStore("invalid cleared slot key: \(key)")
                }
                try PresetSlots.requireSlot(slot)
                guard let binding = rawBinding as? String,
                      try PresetSlots.curveId(slot: slot, raw: binding).hasPrefix("draft-") else {
                    throw CustomCurveStoreError.corruptedStore("invalid cleared binding for slot \(slot)")
                }
                state.clearedBindings[slot] = binding
            }

            return state
        } catch let error as CustomCurveStoreError {
            switch error {
            case .corruptedStore(let detail):
                throw CustomCurveStoreError.corruptedStore(
                    "Custom curve data unavailable; original file retained (\(detail))"
                )
            default:
                throw CustomCurveStoreError.corruptedStore(
                    "Custom curve data unavailable; original file retained (\(error))"
                )
            }
        } catch {
            throw CustomCurveStoreError.corruptedStore(
                "Custom curve data unavailable; original file retained (\(error))"
            )
        }
    }

    private static func validate(_ document: CustomCurveDocument) throws {
        guard !document.isBuiltInPreset, !AdvancedCurveProfile.isPresetId(document.id) else {
            throw CustomCurveStoreError.invalidDocument(
                "Built-in advanced preset curves cannot be persisted in CustomCurveStore: \(document.id)"
            )
        }
        guard document.id.hasPrefix("draft-") else {
            throw CustomCurveStoreError.invalidDocument(
                "Only draft-* curves may be persisted in CustomCurveStore: \(document.id)"
            )
        }
        do {
            try document.validate()
        } catch {
            throw CustomCurveStoreError.invalidDocument("\(error)")
        }
    }

    private static func copying(_ document: CustomCurveDocument, id: String) -> CustomCurveDocument {
        CustomCurveDocument(
            id: id,
            name: document.name,
            temperatureC: document.temperatureC,
            targetHundredthsGram: document.targetHundredthsGram,
            controlMode: document.controlMode,
            stages: document.stages,
            totalWaterLimitMl: document.totalWaterLimitMl,
            configuration: document.configuration,
            category: document.category,
            advancedProfile: document.advancedProfile
        )
    }
}

// MARK: - Shared Strict JSON Helpers

internal enum CurveStoreJSON {
    static func parseRootObject(_ data: Data) throws -> [String: Any] {
        guard String(data: data, encoding: .utf8) != nil else {
            throw CustomCurveStoreError.corruptedStore("invalid UTF-8")
        }
        let parsed = try JSONSerialization.jsonObject(with: data, options: [])
        guard let object = parsed as? [String: Any] else {
            throw CustomCurveStoreError.corruptedStore("root must be a JSON object")
        }
        return object
    }

    static func string(_ dict: [String: Any], key: String) throws -> String {
        guard let value = dict[key] as? String else {
            throw CustomCurveStoreError.corruptedStore("expected string for \(key)")
        }
        return value
    }

    static func exactInt(_ dict: [String: Any], key: String) throws -> Int {
        guard let raw = dict[key],
              let number = raw as? NSNumber else {
            throw CustomCurveStoreError.corruptedStore("expected integer for \(key)")
        }
        #if canImport(CoreFoundation)
        guard CFGetTypeID(number) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(number) else {
            throw CustomCurveStoreError.corruptedStore("expected exact integer for \(key)")
        }
        #else
        if type(of: raw) == Bool.self || type(of: raw) == Double.self || type(of: raw) == Float.self {
            throw CustomCurveStoreError.corruptedStore("expected exact integer for \(key)")
        }
        #endif
        let value = number.int64Value
        guard let intValue = Int(exactly: value) else {
            throw CustomCurveStoreError.corruptedStore("integer out of range for \(key)")
        }
        return intValue
    }

    static func jsonObject(fromEncoded encoded: String) throws -> [String: Any] {
        guard let data = encoded.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            throw CustomCurveStoreError.persistenceFailed("failed to convert encoded document to JSON object")
        }
        return obj
    }

    static func stringifyObject(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [])
        guard let text = String(data: data, encoding: .utf8) else {
            throw CustomCurveStoreError.corruptedStore("failed to encode JSON object as UTF-8")
        }
        return text
    }
}
