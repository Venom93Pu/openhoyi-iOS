import Foundation
import HoyiProtocol
import HoyiSession

public enum CurveSequenceStoreError: Error, Equatable, Sendable {
    case corruptedStore(String)
    case persistenceFailed(String)
    case invalidSequence(String)
    case sequenceDeleted(String)
    case sequenceChanged(String)
    case sequenceUnavailable(String)
    case sequenceInUse(String)
}

/// Atomic single-writer persistence for user-created multi-curve sequences (`curve_sequences_v1.json`).
/// Always writes `storeVersion = 1` with `archived` and `clearedBindings` objects and SHA-256 checksum
/// over `[documents, archived, clearedBindings]`. Only user `seq-<uuid>` IDs are allowed on disk.
public actor CurveSequenceStore {
    public static let fileName = "curve_sequences_v1.json"
    public static let categoryKey = "手冲编排"

    public enum ImportStatus: String, Equatable, Sendable {
        case saved
        case alreadyExists
        case conflict
    }

    public struct ImportResult: Equatable, Sendable {
        public let status: ImportStatus
        public let document: CurveSequenceDocument

        public init(status: ImportStatus, document: CurveSequenceDocument) {
            self.status = status
            self.document = document
        }
    }

    public struct Deletion: Equatable, Sendable {
        public let document: CurveSequenceDocument
        public let token: String
        public let bindings: [Int: String]

        internal init(document: CurveSequenceDocument, token: String, bindings: [Int: String]) {
            self.document = document
            self.token = token
            self.bindings = bindings
        }
    }

    private struct State: Sendable {
        var documentOrder: [String] = []
        var documents: [String: CurveSequenceDocument] = [:]
        var archived: [String: String] = [:]
        var clearedBindings: [Int: String] = [:]
    }

    public let fileURL: URL
    public let pendingDeletionState: PendingCurveDeletionState
    public private(set) var revision: Int64 = 0

    private var state: State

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

    public func list() -> [CurveSequenceDocument] {
        state.documentOrder.compactMap { id in
            guard state.archived[id] == nil else { return nil }
            return state.documents[id]
        }
    }

    public func find(id: String) -> CurveSequenceDocument? {
        guard state.archived[id] == nil else { return nil }
        return state.documents[id]
    }

    public func historicalName(id: String) -> String? {
        state.documents[id]?.name
    }

    public func items() -> [CurveLibraryItem] {
        list().map { doc in
            CurveLibraryItem(
                id: doc.id,
                name: doc.name,
                category: Self.categoryKey,
                details: "",
                controlProfile: nil,
                sequenceDocument: doc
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

    public func save(_ document: CurveSequenceDocument, expected: CurveSequenceDocument? = nil) throws {
        try Self.validate(document)
        guard document.isUserEditable else {
            throw CurveSequenceStoreError.invalidSequence("Only user sequence IDs may be saved")
        }
        guard state.archived[document.id] == nil else {
            throw CurveSequenceStoreError.sequenceDeleted(document.id)
        }
        if let expected, state.documents[document.id] != expected {
            throw CurveSequenceStoreError.sequenceChanged(document.id)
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

    public func saveCopy(_ document: CurveSequenceDocument) throws -> CurveSequenceDocument {
        var newId: String
        repeat {
            newId = CurveSequenceDocument.newId()
        } while state.documents[newId] != nil
        let copy = Self.copying(document, id: newId)
        try save(copy)
        guard let saved = find(id: newId) else {
            throw CurveSequenceStoreError.sequenceUnavailable(newId)
        }
        return saved
    }

    /// Clones read-only preset sequences to a fresh `seq-<uuid>` before persisting.
    public func importDocument(_ document: CurveSequenceDocument) throws -> ImportResult {
        let candidate = document.isPreset
            ? Self.copying(document, id: nextUnusedUserId())
            : document
        try Self.validate(candidate)
        guard candidate.isUserEditable else {
            throw CurveSequenceStoreError.invalidSequence("Only user sequence IDs may be imported")
        }
        if let existing = state.documents[candidate.id] {
            if existing != candidate {
                return ImportResult(status: .conflict, document: existing)
            }
            if state.archived[candidate.id] == nil {
                return ImportResult(status: .alreadyExists, document: existing)
            }
            // Explicit same-content reimport unarchives without restoring clearedBindings.
            var next = state
            next.archived.removeValue(forKey: candidate.id)
            try commit(next)
            pendingDeletionState.clearIfSequence(id: candidate.id)
            return ImportResult(status: .saved, document: existing)
        }
        try save(candidate)
        guard let saved = find(id: candidate.id) else {
            throw CurveSequenceStoreError.sequenceUnavailable(candidate.id)
        }
        return ImportResult(status: .saved, document: saved)
    }

    public func delete(
        id: String,
        bindings: [Int: String],
        expected: CurveSequenceDocument? = nil,
        permitted: @Sendable () -> Bool = { true }
    ) throws -> Deletion {
        guard let document = find(id: id) else {
            throw CurveSequenceStoreError.sequenceUnavailable(id)
        }
        if let expected, expected != document {
            throw CurveSequenceStoreError.sequenceChanged(id)
        }
        guard permitted() else {
            throw CurveSequenceStoreError.sequenceInUse(id)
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
        pendingDeletionState.recordSequence(deletion)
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
        pendingDeletionState.clearIfSequence(token: deletion.token)
        return true
    }

    @discardableResult
    public func undoPending() throws -> Bool {
        guard let deletion = pendingDeletionState.activeSequence() else {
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

    private func nextUnusedUserId() -> String {
        var newId: String
        repeat {
            newId = CurveSequenceDocument.newId()
        } while state.documents[newId] != nil
        return newId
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

        let payload: [Any] = [documentsArray, archivedObject, clearedObject]
        let checksum: String
        do {
            checksum = try CanonicalJSONChecksum.sha256Hex(payload)
        } catch {
            throw CurveSequenceStoreError.persistenceFailed("checksum failed: \(error)")
        }

        let root: [String: Any] = [
            "storeVersion": 1,
            "documents": documentsArray,
            "archived": archivedObject,
            "clearedBindings": clearedObject,
            "checksum": checksum,
        ]

        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: root, options: [])
        } catch {
            throw CurveSequenceStoreError.persistenceFailed("serialization failed: \(error)")
        }

        guard DurableFileStore.writeAtomicDurable(data: data, to: fileURL) else {
            throw CurveSequenceStoreError.persistenceFailed("failed to write \(fileURL.lastPathComponent)")
        }

        state = next
        revision += 1
    }

    private static func decode(_ rawData: Data) throws -> State {
        do {
            let root = try CurveStoreJSON.parseRootObject(rawData)
            let version = try CurveStoreJSON.exactInt(root, key: "storeVersion")
            guard version == 1 else {
                throw CurveSequenceStoreError.corruptedStore("Unsupported storeVersion \(version)")
            }
            let expectedKeys: Set<String> = ["storeVersion", "documents", "archived", "clearedBindings", "checksum"]
            guard Set(root.keys) == expectedKeys else {
                throw CurveSequenceStoreError.corruptedStore("Unexpected root keys")
            }

            guard let array = root["documents"] as? [Any],
                  let archivedObj = root["archived"] as? [String: Any],
                  let clearedObj = root["clearedBindings"] as? [String: Any] else {
                throw CurveSequenceStoreError.corruptedStore("documents/archived/clearedBindings invalid types")
            }

            let payload: [Any] = [array, archivedObj, clearedObj]
            let storedChecksum = try CurveStoreJSON.string(root, key: "checksum")
            let actualChecksum = try CanonicalJSONChecksum.sha256Hex(payload)
            guard storedChecksum == actualChecksum else {
                throw CurveSequenceStoreError.corruptedStore("checksum mismatch")
            }

            var state = State()
            state.documentOrder.reserveCapacity(array.count)
            for element in array {
                guard let docObject = element as? [String: Any] else {
                    throw CurveSequenceStoreError.corruptedStore("sequence entry must be a JSON object")
                }
                let encoded = try CurveStoreJSON.stringifyObject(docObject)
                let doc = try CurveSequenceDocument.decode(encoded)
                guard doc.isUserEditable else {
                    throw CurveSequenceStoreError.corruptedStore("preset sequence forbidden in store: \(doc.id)")
                }
                guard !containsAdvancedCurve(doc) else {
                    throw CurveSequenceStoreError.corruptedStore("advanced curve forbidden inside sequence: \(doc.id)")
                }
                guard state.documents[doc.id] == nil else {
                    throw CurveSequenceStoreError.corruptedStore("duplicate stored sequence \(doc.id)")
                }
                state.documentOrder.append(doc.id)
                state.documents[doc.id] = doc
            }

            for (id, rawToken) in archivedObj {
                guard state.documents[id] != nil else {
                    throw CurveSequenceStoreError.corruptedStore("archived id missing from documents: \(id)")
                }
                guard let token = rawToken as? String,
                      !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CurveSequenceStoreError.corruptedStore("invalid archive token for \(id)")
                }
                state.archived[id] = token
            }

            for (key, rawBinding) in clearedObj {
                guard let slot = Int(key), String(slot) == key else {
                    throw CurveSequenceStoreError.corruptedStore("invalid cleared slot key: \(key)")
                }
                try PresetSlots.requireSlot(slot)
                guard let binding = rawBinding as? String,
                      CurveSequenceDocument.isUserId(try PresetSlots.curveId(slot: slot, raw: binding)) else {
                    throw CurveSequenceStoreError.corruptedStore("invalid cleared binding for slot \(slot)")
                }
                state.clearedBindings[slot] = binding
            }

            return state
        } catch let error as CurveSequenceStoreError {
            switch error {
            case .corruptedStore(let detail):
                throw CurveSequenceStoreError.corruptedStore(
                    "Curve sequence data unavailable; original file retained (\(detail))"
                )
            default:
                throw CurveSequenceStoreError.corruptedStore(
                    "Curve sequence data unavailable; original file retained (\(error))"
                )
            }
        } catch {
            throw CurveSequenceStoreError.corruptedStore(
                "Curve sequence data unavailable; original file retained (\(error))"
            )
        }
    }

    private static func validate(_ document: CurveSequenceDocument) throws {
        if containsAdvancedCurve(document) {
            throw CurveSequenceStoreError.invalidSequence(
                "Curve sequences cannot include advanced mode curves or built-in advanced presets"
            )
        }
        do {
            try document.validate()
        } catch {
            throw CurveSequenceStoreError.invalidSequence("\(error)")
        }
    }

    private static func containsAdvancedCurve(_ document: CurveSequenceDocument) -> Bool {
        guard let group = document.customGroup else { return false }
        return group.steps.contains { step in
            step.curve.isAdvancedMode
                || step.curve.isBuiltInPreset
                || AdvancedCurveProfile.isPresetId(step.curve.id)
                || (step.sourceCurveId.map(AdvancedCurveProfile.isPresetId) ?? false)
        }
    }

    private static func copying(_ document: CurveSequenceDocument, id: String) -> CurveSequenceDocument {
        CurveSequenceDocument(
            id: id,
            name: document.name,
            targetHundredthsGram: document.targetHundredthsGram,
            mode: document.mode,
            autoPour: document.autoPour,
            customGroup: document.customGroup,
            doseTenthsGram: document.doseTenthsGram,
            brewNote: document.brewNote
        )
    }
}
