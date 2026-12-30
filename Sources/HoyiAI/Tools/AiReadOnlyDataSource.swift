import Foundation
import HoyiData
import HoyiProtocol

/// Read-only snapshot of bean inventory, v3 specialty metadata, batch metadata, and current preparation dose.
public struct AiBeansReadOnlySnapshot: Sendable {
    public let batches: [BatchBalance]
    public let beanMetadata: [String: BeanMetadata]
    public let batchMetadata: [String: BatchMetadata]
    public let preparation: BeanPreparationDose?
    public let todayEpochDay: Int64
    public let metadataAvailable: Bool
    public let preparationAvailable: Bool
    public let curveNames: [String: String]

    public init(
        batches: [BatchBalance] = [],
        beanMetadata: [String: BeanMetadata] = [:],
        batchMetadata: [String: BatchMetadata] = [:],
        preparation: BeanPreparationDose? = nil,
        todayEpochDay: Int64 = BeanCalendarDay.todayEpochDay(),
        metadataAvailable: Bool = true,
        preparationAvailable: Bool = true,
        curveNames: [String: String] = [:]
    ) {
        self.batches = batches
        self.beanMetadata = beanMetadata
        self.batchMetadata = batchMetadata
        self.preparation = preparation
        self.todayEpochDay = todayEpochDay
        self.metadataAvailable = metadataAvailable
        self.preparationAvailable = preparationAvailable
        self.curveNames = curveNames
    }
}

/// Read-only snapshot of preset and user curve sequences.
public struct AiCurveSequencesReadOnlySnapshot: Sendable {
    public let sequences: [CurveSequenceDocument]
    public let localSequencesAvailable: Bool

    public init(
        sequences: [CurveSequenceDocument] = [],
        localSequencesAvailable: Bool = true
    ) {
        self.sequences = sequences
        self.localSequencesAvailable = localSequencesAvailable
    }
}

/// Per-turn scope restricting shot inspection and trusted screenshot attachment IDs.
public struct AiReadOnlyToolScope: Equatable, Sendable {
    public let selectedHistoryId: String?
    public let authorizedShotId: String?
    public let availableImageIds: Set<String>
    public let capturedAtEpochMs: Int64?

    public init(
        selectedHistoryId: String? = nil,
        authorizedShotId: String? = nil,
        availableImageIds: Set<String> = [],
        capturedAtEpochMs: Int64? = nil
    ) {
        self.selectedHistoryId = selectedHistoryId
        self.authorizedShotId = authorizedShotId
        self.availableImageIds = availableImageIds
        self.capturedAtEpochMs = capturedAtEpochMs
    }
}

/// Strictly read-only data source and draft-proposal validation facade consumed by `HoyiAI`.
///
/// Hard security boundary:
/// - Contains ZERO BLE / hardware control handles (`LiveRuntimeBridge`, `CentralManagerCoordinator`,
///   `GattQueue`, `ExtractionController`).
/// - Contains ZERO writable Store handles (`CustomCurveStore`, `BeanInventoryStore`,
///   `CurveSequenceStore`, `BrewJournalStore`, `ShotHistoryStore`).
/// - Proposal hooks validate and optionally stage one-shot `DomainEditorDraftTokens` for a native
///   SwiftUI editor; they NEVER mutate persistent domain stores directly.
public protocol AiReadOnlyDataSource: Sendable {
    func currentStatusSnapshot() async -> (
        machine: DomainReadOnlyQuery.MachineStatusSnapshot,
        scale: DomainReadOnlyQuery.ScaleStatusSnapshot
    )
    func machineContextSnapshot() async -> DomainReadOnlyQuery.MachineContextSnapshot
    func curveSummaries() async -> [DomainReadOnlyQuery.CurveSummary]
    func customCurveDocument(id: String) async -> CustomCurveDocument?
    func factoryCurve(id: String) async -> FactoryCurve?
    func beansSnapshot() async -> AiBeansReadOnlySnapshot
    func curveSequencesSnapshot() async -> AiCurveSequencesReadOnlySnapshot
    func curveSequenceDocument(id: String) async -> CurveSequenceDocument?
    func extractionHistoryEntries() async -> [BrewJournalEntry]
    func beanDisplayNames() async -> [String: String]
    func curveDisplayNames() async -> [String: String]
    func loadExtractionSamples(shotId: String) async throws -> [ShotPoint]

    // Read-only proposal validation & optional one-shot draft token staging (zero direct writes).
    func validateCurveProposal(
        argumentsJSON: String,
        availableImageIds: Set<String>
    ) async throws -> DomainCustomCurveProposal
    func stageCurveDraftToken(
        proposal: DomainCustomCurveProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String?

    func validateBeanProposal(argumentsJSON: String) async throws -> DomainBeanProposal
    func stageBeanDraftToken(
        proposal: DomainBeanProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String?

    func validateSequenceProposal(argumentsJSON: String) async throws -> DomainSequenceProposal
    func stageSequenceDraftToken(
        proposal: DomainSequenceProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String?

    func validateBrewReviewProposal(
        argumentsJSON: String,
        selectedHistoryId: String?
    ) async throws -> DomainBrewReviewProposal
    func stageBrewReviewDraftToken(
        proposal: DomainBrewReviewProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String?
}

public extension AiReadOnlyDataSource {
    func beanDisplayNames() async -> [String: String] {
        let snapshot = await beansSnapshot()
        var names: [String: String] = [:]
        for item in snapshot.batches {
            let beanId = item.batch.bean.id
            let display = snapshot.beanMetadata[beanId]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            names[beanId] = (display?.isEmpty == false) ? display! : item.batch.bean.name
        }
        return names
    }

    func curveDisplayNames() async -> [String: String] {
        var names: [String: String] = [:]
        for row in await curveSummaries() {
            names[row.id] = row.name
        }
        for seq in await curveSequencesSnapshot().sequences where names[seq.id] == nil {
            names[seq.id] = seq.name
        }
        return names
    }

    /// Pure read-only bean proposal validation using the snapshot overload of `DomainActionProposalValidator`.
    func validateBeanProposal(argumentsJSON: String) async throws -> DomainBeanProposal {
        let snapshot = await beansSnapshot()
        let curves = await curveSummaries()
        let sequences = await curveSequencesSnapshot().sequences

        var bindableCurves = snapshot.curveNames
        for curve in curves where !curve.name.isEmpty {
            bindableCurves[curve.id] = curve.name
        }
        for seq in sequences where !seq.name.isEmpty {
            bindableCurves[seq.id] = seq.name
        }

        return try DomainActionProposalValidator.validateBean(
            argumentsJSON: argumentsJSON,
            findBean: { beanId in
                snapshot.batches.first(where: { $0.batch.bean.id == beanId })?.batch.bean
            },
            beanFlavor: { beanId in
                let raw = snapshot.beanMetadata[beanId]?.flavorNotes
                return (raw?.isEmpty == false) ? raw : nil
            },
            findBatch: { batchId in
                snapshot.batches.first(where: { $0.batch.id == batchId })?.batch
            },
            beanMetadata: { beanId in
                snapshot.beanMetadata[beanId] ?? BeanMetadata()
            },
            batchMetadata: { batchId in
                snapshot.batchMetadata[batchId] ?? BatchMetadata()
            },
            resolveBindableCurve: { curveId in
                bindableCurves[curveId]
            }
        )
    }

    func stageCurveDraftToken(
        proposal: DomainCustomCurveProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        nil
    }

    func stageBeanDraftToken(
        proposal: DomainBeanProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        nil
    }

    func stageSequenceDraftToken(
        proposal: DomainSequenceProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        nil
    }

    func stageBrewReviewDraftToken(
        proposal: DomainBrewReviewProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        nil
    }
}
