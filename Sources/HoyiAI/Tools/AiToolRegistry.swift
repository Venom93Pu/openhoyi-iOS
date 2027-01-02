import Foundation
import HoyiData
import HoyiProtocol
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// Exhaustive closed-set tool names exposed by `HoyiAI`.
/// - 24 strictly local zero-write / zero-control tools shared across ALL four native protocols.
/// - 1 conditional `web_search` tool declared and callable ONLY on `.deepseekOfficial`.
public enum AiToolName: String, CaseIterable, Equatable, Hashable, Sendable {
    // 12 local read-only query tools
    case currentStatus = "current_status"
    case machineContext = "machine_context"
    case curves = "curves"
    case customCurveDocument = "custom_curve_document"
    case beanInventory = "bean_inventory"
    case beanDetail = "bean_detail"
    case beanLedger = "bean_ledger"
    case curveSequences = "curve_sequences"
    case curveSequenceDocument = "curve_sequence_document"
    case extractionHistory = "extraction_history"
    case extractionSamples = "extraction_samples"
    case shotReviewDossier = "shot_review_dossier"

    // 1 local display-only recommendation card selector (writes: false)
    case presentCurveCards = "present_curve_cards"

    // 11 local confirmed-action / draft proposal tools (all return awaiting_editor / saved: false)
    case proposeCustomCurve = "propose_custom_curve"
    case proposeBeanEntry = "propose_bean_entry"
    case proposeBeanStockAdjust = "propose_bean_stock_adjust"
    case proposeBeanLifecycle = "propose_bean_lifecycle"
    case proposeBeanPreparation = "propose_bean_preparation"
    case proposeCurveSequence = "propose_curve_sequence"
    case proposeBrewReview = "propose_brew_review"
    case proposeShotCleanup = "propose_shot_cleanup"
    case proposeCurveMeta = "propose_curve_meta"
    case proposeDeleteCurveOrSequence = "propose_delete_curve_or_sequence"
    case proposePresetSlot = "propose_preset_slot"

    // 1 DeepSeek Official-only web search tool
    case webSearch = "web_search"

    /// Exact 24 local tools shared across all four native wire protocols.
    public static let localToolNames: [AiToolName] = [
        .currentStatus,
        .machineContext,
        .curves,
        .customCurveDocument,
        .presentCurveCards,
        .beanInventory,
        .beanDetail,
        .beanLedger,
        .curveSequences,
        .curveSequenceDocument,
        .extractionHistory,
        .extractionSamples,
        .shotReviewDossier,
        .proposeCustomCurve,
        .proposeBeanEntry,
        .proposeBeanStockAdjust,
        .proposeBeanLifecycle,
        .proposeBeanPreparation,
        .proposeCurveSequence,
        .proposeBrewReview,
        .proposeShotCleanup,
        .proposeCurveMeta,
        .proposeDeleteCurveOrSequence,
        .proposePresetSlot,
    ]

    /// Exact 25 tools available on `deepseekOfficial` (24 local + `web_search`).
    public static let deepSeekOfficialToolNames: [AiToolName] = localToolNames + [.webSearch]
}

/// Abstraction for DeepSeek Official web search execution, allowing deterministic offline stubs.
public protocol AiWebSearchPerforming: Sendable {
    func search(
        query: String,
        maxResults: Int,
        profileId: String,
        expectedRevision: UInt64,
        timeoutSeconds: TimeInterval,
        sendPermit: @escaping @Sendable () -> Bool
    ) async throws -> [AiWebSearchResult]
}

extension AiWebSearchClient: AiWebSearchPerforming {}

/// Per-call runtime context handed from `AiChatEngine` to `AiToolExecutor`.
public struct AiToolExecutionContext: Sendable {
    public let profile: AiProviderProfile
    public let capabilities: AiProviderCapabilities
    public let expectedRevision: UInt64
    public let scope: AiReadOnlyToolScope
    public let sendPermit: @Sendable () -> Bool
    public let tryConsumeWebSearch: (@Sendable () async -> Bool)?

    public init(
        profile: AiProviderProfile,
        capabilities: AiProviderCapabilities? = nil,
        expectedRevision: UInt64 = 1,
        scope: AiReadOnlyToolScope = AiReadOnlyToolScope(),
        sendPermit: @escaping @Sendable () -> Bool = { true },
        tryConsumeWebSearch: (@Sendable () async -> Bool)? = nil
    ) {
        self.profile = profile
        self.capabilities = capabilities ?? profile.capabilities
        self.expectedRevision = expectedRevision
        self.scope = scope
        self.sendPermit = sendPermit
        self.tryConsumeWebSearch = tryConsumeWebSearch
    }
}

/// Tool execution contract consumed by `AiChatEngine`.
public protocol AiToolExecutor: Sendable {
    func toolDeclarations(for capabilities: AiProviderCapabilities) -> [AiCanonicalToolDeclaration]
    func beginTurn() async
    func execute(call: AiToolCall, context: AiToolExecutionContext) async -> AiToolResult
    func presentedCurveCardIds() async -> [String]
}

public extension AiToolExecutor {
    func presentedCurveCardIds() async -> [String] { [] }
}

/// Capability-gated registry and zero-write dispatcher for the 24 local tools and DeepSeek-only
/// `web_search` tool (25 total).
///
/// Hard guarantees:
/// - `deepseekOfficial` declares exact **25** tools (`supportsWebSearch == true`).
/// - `openAICompatible`, `anthropicNative`, and `geminiNative` declare exact **24** local tools
///   (omitting `web_search`), and direct invocation of `web_search` returns `unavailable`.
/// - Zero BLE control tools, zero direct disk-write tools.
/// - Same-turn Read-Before-Mutate anti-hallucination allowlist enforces that every target ID
///   referenced by a mutating proposal was returned by a read tool (or explicit session scope) in
///   the same turn.
/// - All 11 proposal tools validate via `HoyiData/DomainBridge/` and return `{"status":"awaiting_editor","saved":false}`.
public struct AiToolRegistry: AiToolExecutor, Sendable {
    private actor TurnSearchCounter {
        private var count = 0

        func reset() {
            count = 0
        }

        func tryConsume(limit: Int) -> Bool {
            guard count < limit else { return false }
            count += 1
            return true
        }
    }

    private actor TurnExtractionCache {
        private var samplesByShotId: [String: [ShotPoint]] = [:]
        private var analysisByKey: [String: ShotPhysicsAnalysis] = [:]
        private var curveRefById: [String: ShotPhysicsCurveReference?] = [:]

        func reset() {
            samplesByShotId.removeAll()
            analysisByKey.removeAll()
            curveRefById.removeAll()
        }

        func samples(for shotId: String, loader: () async throws -> [ShotPoint]) async throws -> [ShotPoint] {
            if let existing = samplesByShotId[shotId] {
                return existing
            }
            let loaded = try await loader()
            samplesByShotId[shotId] = loaded
            return loaded
        }

        func curveRef(for curveId: String, loader: () async -> ShotPhysicsCurveReference?) async -> ShotPhysicsCurveReference? {
            if let existing = curveRefById[curveId] {
                return existing
            }
            let resolved = await loader()
            curveRefById[curveId] = resolved
            return resolved
        }

        func analysis(for shotId: String, curveId: String, points: [ShotPoint], curveRef: ShotPhysicsCurveReference?) -> ShotPhysicsAnalysis {
            let key = "\(shotId)|\(curveId)|\(points.count)"
            if let existing = analysisByKey[key] {
                return existing
            }
            let computed = ShotPhysicsDiagnostics.analyze(points: points, curve: curveRef)
            analysisByKey[key] = computed
            return computed
        }
    }

    public let dataSource: any AiReadOnlyDataSource
    public let proposals: AiProposalSessionCoordinators
    public let curveCardCollector: AiCurveCardCollector
    public let enforceSeenAllowlist: Bool
    private let webSearchClient: (any AiWebSearchPerforming)?
    private let localSearchCounter = TurnSearchCounter()
    private let turnExtractionCache = TurnExtractionCache()

    public init(
        dataSource: any AiReadOnlyDataSource,
        proposals: AiProposalSessionCoordinators = AiProposalSessionCoordinators(),
        curveCardCollector: AiCurveCardCollector = AiCurveCardCollector(),
        webSearchClient: (any AiWebSearchPerforming)? = nil,
        enforceSeenAllowlist: Bool = true
    ) {
        self.dataSource = dataSource
        self.proposals = proposals
        self.curveCardCollector = curveCardCollector
        self.webSearchClient = webSearchClient
        self.enforceSeenAllowlist = enforceSeenAllowlist
    }

    // MARK: - Capability-Gated Tool Declarations (15 Local vs 16 DeepSeek Official)

    public static func toolDeclarations(for profile: AiProviderProfile) -> [AiCanonicalToolDeclaration] {
        toolDeclarations(for: profile.capabilities)
    }

    public static func toolDeclarations(for capabilities: AiProviderCapabilities) -> [AiCanonicalToolDeclaration] {
        let names = capabilities.supportsWebSearch
            ? AiToolName.deepSeekOfficialToolNames
            : AiToolName.localToolNames
        return names.map(Self.declaration(for:))
    }

    public func toolDeclarations(for capabilities: AiProviderCapabilities) -> [AiCanonicalToolDeclaration] {
        Self.toolDeclarations(for: capabilities)
    }

    /// Normalizes a JSON schema object string into canonical sorted-key UTF-8 JSON.
    public static func normalizeParametersJSONSchema(_ raw: String) -> String {
        guard let parsed = AiWireJSON.parseJSONObjectString(raw),
              let canonical = AiWireJSON.encodeCanonicalArgumentsObject(parsed) else {
            return #"{"properties":{},"type":"object"}"#
        }
        return canonical
    }

    // MARK: - Turn Lifecycle & Dispatch

    public func beginTurn() async {
        await localSearchCounter.reset()
        await turnExtractionCache.reset()
        await curveCardCollector.reset()
        await proposals.beginTurn()
    }

    public func presentedCurveCardIds() async -> [String] {
        await curveCardCollector.currentPresentedCards().map(\.id)
    }

    public func execute(
        call: AiToolCall,
        context: AiToolExecutionContext
    ) async -> AiToolResult {
        guard let toolName = AiToolName(rawValue: call.name) else {
            return makeResult(call: call, json: DomainReadOnlyQuery.unavailableJSON(), isError: true)
        }

        let capturedAtMs = context.scope.capturedAtEpochMs ?? Int64(Date().timeIntervalSince1970 * 1_000)
        if let selected = context.scope.selectedHistoryId, !selected.isEmpty {
            await proposals.recordSeenShotIds([selected])
        }
        if let authorized = context.scope.authorizedShotId, !authorized.isEmpty {
            await proposals.recordSeenShotIds([authorized])
        }

        switch toolName {
        case .currentStatus:
            guard let args = parseObject(call.argumentsJSON), args.isEmpty else {
                return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
            }
            let snap = await dataSource.currentStatusSnapshot()
            return makeResult(
                call: call,
                json: DomainReadOnlyQuery.currentStatus(
                    machine: snap.machine,
                    scale: snap.scale,
                    capturedAtEpochMs: capturedAtMs
                )
            )

        case .machineContext:
            guard let args = parseObject(call.argumentsJSON), args.isEmpty else {
                return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
            }
            let snap = await dataSource.machineContextSnapshot()
            let json = DomainReadOnlyQuery.machineContext(snap, capturedAtEpochMs: capturedAtMs)
            await recordSeenFromMachineContext(snap)
            return makeResult(call: call, json: json)

        case .curves:
            return await executeCurves(call: call, capturedAtMs: capturedAtMs)

        case .customCurveDocument:
            guard let args = parseObject(call.argumentsJSON),
                  Set(args.keys) == Set(["id"]),
                  let id = args["id"] as? String else {
                return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
            }
            let json = await AiCurveDetail.read(id: id, dataSource: dataSource)
            if let parsed = parseObject(json), (parsed["status"] as? String) == "available" {
                await proposals.recordSeenCurveIds([id])
            }
            return makeResult(call: call, json: json)

        case .presentCurveCards:
            let json = await curveCardCollector.present(argumentsJSON: call.argumentsJSON) { curveId in
                let liveRows = await dataSource.resolvedCurveSummaries()
                return liveRows.first(where: { $0.id == curveId })
            }
            return makeResult(call: call, json: json)

        case .beanInventory:
            return await executeBeanInventory(call: call, capturedAtMs: capturedAtMs)

        case .beanDetail:
            guard let args = parseObject(call.argumentsJSON),
                  Set(args.keys) == Set(["batchId"]),
                  let batchId = args["batchId"] as? String else {
                return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
            }
            let snap = await dataSource.beansSnapshot()
            let json = DomainReadOnlyQuery.beanDetail(
                batchId: batchId,
                batches: snap.batches,
                beanMetadata: snap.beanMetadata,
                batchMetadata: snap.batchMetadata,
                preparation: snap.preparation,
                todayEpochDay: snap.todayEpochDay,
                metadataAvailable: snap.metadataAvailable,
                preparationAvailable: snap.preparationAvailable,
                curveNames: snap.curveNames,
                defaultBean: snap.defaultBean,
                capturedAtEpochMs: capturedAtMs,
                coffeeHubCache: snap.coffeeHubCache
            )
            await recordSeenFromBeanDetail(json)
            return makeResult(call: call, json: json)

        case .beanLedger:
            return await executeBeanLedger(call: call, capturedAtMs: capturedAtMs)

        case .curveSequences:
            return await executeCurveSequences(call: call, capturedAtMs: capturedAtMs)

        case .curveSequenceDocument:
            guard let args = parseObject(call.argumentsJSON),
                  Set(args.keys) == Set(["id"]),
                  let id = args["id"] as? String else {
                return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
            }
            let doc = await dataSource.curveSequenceDocument(id: id)
            let json = DomainReadOnlyQuery.sequenceDocument(id: id, document: doc)
            if doc != nil {
                await proposals.recordSeenSequenceIds([id])
            }
            return makeResult(call: call, json: json)

        case .extractionHistory:
            return await executeExtractionHistory(call: call, scope: context.scope, capturedAtMs: capturedAtMs)

        case .extractionSamples:
            return await executeExtractionSamples(call: call, scope: context.scope)

        case .shotReviewDossier:
            return await executeShotReviewDossier(call: call, scope: context.scope, capturedAtMs: capturedAtMs)

        case .proposeCustomCurve:
            return await executeProposeCustomCurve(call: call, context: context)

        case .proposeBeanEntry:
            return await executeProposeBeanEntry(call: call, context: context)

        case .proposeBeanStockAdjust:
            return await executeProposeStockAdjust(call: call)

        case .proposeBeanLifecycle:
            return await executeProposeBeanLifecycle(call: call)

        case .proposeBeanPreparation:
            return await executeProposeBeanPreparation(call: call)

        case .proposeCurveSequence:
            return await executeProposeCurveSequence(call: call, context: context)

        case .proposeBrewReview:
            return await executeProposeBrewReview(call: call, context: context)

        case .proposeShotCleanup:
            return await executeProposeShotCleanup(call: call, scope: context.scope)

        case .proposeCurveMeta:
            return await executeProposeCurveMeta(call: call)

        case .proposeDeleteCurveOrSequence:
            return await executeProposeCurveDelete(call: call)

        case .proposePresetSlot:
            return await executeProposePresetSlot(call: call)

        case .webSearch:
            return await executeWebSearch(call: call, context: context)
        }
    }

    // MARK: - Local Read-Only Executors

    private func executeCurves(call: AiToolCall, capturedAtMs: Int64) async -> AiToolResult {
        guard let args = parseObject(call.argumentsJSON),
              Set(args.keys).isSubset(of: ["query", "offset", "limit"]),
              let query = parseOptionalString(args["query"], default: ""),
              let offset = parseOptionalInt(args["offset"], default: 0),
              let limit = parseOptionalInt(args["limit"], default: 10),
              DomainReadOnlyQuery.validQuery(query) else {
            return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
        }

        let rows = await dataSource.resolvedCurveSummaries()
        let matching = rows.filter { row in
            query.isEmpty
                || row.name.localizedCaseInsensitiveContains(query)
                || row.id.localizedCaseInsensitiveContains(query)
        }
        let clampedOffset = min(max(offset, 0), 500)
        let clampedLimit = min(max(limit, 1), 10)
        let pagedCandidates = Array(matching.dropFirst(clampedOffset).prefix(clampedLimit))
        let json = DomainReadOnlyQuery.curves(
            rows: rows,
            query: query,
            offset: offset,
            limit: limit,
            capturedAtEpochMs: capturedAtMs
        )
        if let parsed = parseObject(json),
           let items = parsed["items"] as? [[String: Any]] {
            let returnedIds = Set(items.compactMap { $0["id"] as? String })
            let returnedCandidates = pagedCandidates.filter { returnedIds.contains($0.id) }
            await curveCardCollector.recordCandidates(returnedCandidates)
            await proposals.recordSeenCurveIds(returnedIds)
        }
        return makeResult(call: call, json: json)
    }

    private func executeBeanInventory(call: AiToolCall, capturedAtMs: Int64) async -> AiToolResult {
        guard let args = parseObject(call.argumentsJSON),
              Set(args.keys).isSubset(of: ["query", "includeEmpty", "storageStatus", "offset", "limit"]),
              let query = parseOptionalString(args["query"], default: ""),
              let includeEmpty = parseOptionalBool(args["includeEmpty"], default: false),
              let storageStatusResult = parseNullableString(args["storageStatus"]),
              let offset = parseOptionalInt(args["offset"], default: 0),
              let limit = parseOptionalInt(args["limit"], default: 10) else {
            return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
        }

        let snap = await dataSource.beansSnapshot()
        let json = DomainReadOnlyQuery.beans(
            batches: snap.batches,
            beanMetadata: snap.beanMetadata,
            batchMetadata: snap.batchMetadata,
            preparation: snap.preparation,
            query: query,
            includeEmpty: includeEmpty,
            storageStatus: storageStatusResult,
            offset: offset,
            limit: limit,
            todayEpochDay: snap.todayEpochDay,
            metadataAvailable: snap.metadataAvailable,
            preparationAvailable: snap.preparationAvailable,
            curveNames: snap.curveNames,
            defaultBean: snap.defaultBean,
            capturedAtEpochMs: capturedAtMs,
            coffeeHubCache: snap.coffeeHubCache
        )
        await recordSeenFromBeanInventory(json)
        return makeResult(call: call, json: json)
    }

    private func executeBeanLedger(call: AiToolCall, capturedAtMs: Int64) async -> AiToolResult {
        guard let args = parseObject(call.argumentsJSON),
              Set(args.keys).isSubset(of: ["batchId", "beanId", "shotId", "offset", "limit"]),
              let batchId = parseNullableString(args["batchId"]),
              let beanId = parseNullableString(args["beanId"]),
              let shotId = parseNullableString(args["shotId"]),
              let offset = parseOptionalInt(args["offset"], default: 0),
              let limit = parseOptionalInt(args["limit"], default: 20) else {
            return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
        }
        let snap = await dataSource.beansSnapshot()
        let json = DomainReadOnlyQuery.beanLedger(
            batches: snap.batches,
            events: snap.events,
            beanMetadata: snap.beanMetadata,
            batchMetadata: snap.batchMetadata,
            batchId: batchId,
            beanId: beanId,
            shotId: shotId,
            offset: offset,
            limit: limit,
            capturedAtEpochMs: capturedAtMs
        )
        await recordSeenFromBeanLedger(json)
        return makeResult(call: call, json: json)
    }

    private func executeCurveSequences(call: AiToolCall, capturedAtMs: Int64) async -> AiToolResult {
        guard let args = parseObject(call.argumentsJSON),
              Set(args.keys).isSubset(of: ["query", "mode", "offset", "limit"]),
              let query = parseOptionalString(args["query"], default: ""),
              let mode = parseNullableString(args["mode"]),
              let offset = parseOptionalInt(args["offset"], default: 0),
              let limit = parseOptionalInt(args["limit"], default: 10) else {
            return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
        }

        let snap = await dataSource.curveSequencesSnapshot()
        let json = DomainReadOnlyQuery.sequences(
            rows: snap.sequences,
            query: query,
            mode: mode,
            offset: offset,
            limit: limit,
            localSequencesAvailable: snap.localSequencesAvailable,
            capturedAtEpochMs: capturedAtMs
        )
        if let parsed = parseObject(json),
           let items = parsed["items"] as? [[String: Any]] {
            await proposals.recordSeenSequenceIds(items.compactMap { $0["id"] as? String })
        }
        return makeResult(call: call, json: json)
    }

    private func executeExtractionHistory(
        call: AiToolCall,
        scope: AiReadOnlyToolScope,
        capturedAtMs: Int64
    ) async -> AiToolResult {
        let allowed: Set<String> = ["shotId", "curveId", "beanId", "beanQuery", "offset", "limit", "sinceMs", "untilMs", "updatedSinceMs"]
        guard let args = parseObject(call.argumentsJSON) else {
            return makeResult(
                call: call,
                json: DomainReadOnlyQuery.invalidArgumentsJSON(detail: "Arguments must be a valid JSON object."),
                isError: true
            )
        }
        let unknownKeys = Set(args.keys).subtracting(allowed).sorted()
        guard unknownKeys.isEmpty else {
            return makeResult(
                call: call,
                json: DomainReadOnlyQuery.invalidArgumentsJSON(
                    detail: "Unsupported argument(s): \(unknownKeys.joined(separator: ", ")). Allowed: shotId, curveId, beanId, beanQuery, offset, limit, sinceMs, untilMs, updatedSinceMs."
                ),
                isError: true
            )
        }
        guard let rawShotId = parseNullableString(args["shotId"]),
              let rawCurveId = parseNullableString(args["curveId"]),
              let rawBeanId = parseNullableString(args["beanId"]),
              let rawBeanQuery = parseNullableString(args["beanQuery"]),
              let offset = parseOptionalInt(args["offset"], default: 0),
              let limit = parseOptionalInt(args["limit"], default: DomainReadOnlyQuery.extractionHistoryDefaultLimit),
              let rawSinceMs = parseNullableInt64(args["sinceMs"]),
              let rawUntilMs = parseNullableInt64(args["untilMs"]),
              let rawUpdatedSinceMs = parseNullableInt64(args["updatedSinceMs"]) else {
            return makeResult(
                call: call,
                json: DomainReadOnlyQuery.invalidArgumentsJSON(
                    detail: "Invalid parameter type. Expected strings for shotId/curveId/beanId/beanQuery and integers for offset/limit/sinceMs/untilMs/updatedSinceMs."
                ),
                isError: true
            )
        }
        // P0-1: OpenAI Responses strict schemas can fill omitted optional integers with 0 (or <= 0);
        // normalize any non-positive timestamp bound to nil so unfiltered lookups never return 0 shots.
        let sinceMs = rawSinceMs.flatMap { $0 > 0 ? $0 : nil }
        let untilMs = rawUntilMs.flatMap { $0 > 0 ? $0 : nil }
        let updatedSinceMs = rawUpdatedSinceMs.flatMap { $0 > 0 ? $0 : nil }
        let shotId = rawShotId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let curveId = rawCurveId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let beanId = rawBeanId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let beanQuery = rawBeanQuery?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if let shotId, !ExtractionSamplesProjection.isValidShotId(shotId) {
            return makeResult(
                call: call,
                json: DomainReadOnlyQuery.invalidArgumentsJSON(detail: "Invalid shotId format."),
                isError: true
            )
        }

        let entries = await dataSource.extractionHistoryEntries()
        let displayNames = await dataSource.beanDisplayNames()
        let curveNames = await dataSource.curveDisplayNames()
        let pinnedGhostId = await dataSource.pinnedGhostShotId()
        let cache = turnExtractionCache
        let ds = dataSource

        // Single-shot deep review allows read-only cross-shot comparison (e.g. same bean/curve trends)
        // while tagging `focusedShotId`; write proposals remain strictly locked to `scope.selectedHistoryId`.
        let enrichment = await DomainReadOnlyQuery.enrichExtractionHistoryPage(
            entries: entries,
            shotId: shotId,
            curveId: curveId,
            beanId: beanId,
            beanQuery: beanQuery,
            beanDisplayNames: displayNames,
            sinceMs: sinceMs,
            untilMs: untilMs,
            updatedSinceMs: updatedSinceMs,
            selectedHistoryId: nil,
            offset: offset,
            limit: limit,
            pinnedGhostShotId: pinnedGhostId,
            loadSamples: { id in
                (try? await cache.samples(for: id) { try await ds.loadExtractionSamples(shotId: id) }) ?? []
            },
            resolveCurveRef: { cId in
                await cache.curveRef(for: cId) { await self.resolvePhysicsCurveReference(curveId: cId) }
            },
            analyzePhysics: { points, curveRef, id in
                let cId = entries.first(where: { $0.observation.id == id })?.observation.curveId ?? ""
                return await cache.analysis(for: id, curveId: cId, points: points, curveRef: curveRef)
            }
        )
        let json = DomainReadOnlyQuery.extractionHistory(
            entries: entries,
            shotId: shotId,
            curveId: curveId,
            beanId: beanId,
            beanQuery: beanQuery,
            offset: offset,
            limit: limit,
            maxLimit: DomainReadOnlyQuery.extractionHistoryMaxLimit,
            beanDisplayNames: displayNames,
            curveDisplayNames: curveNames,
            physicsDiagnosticsByShotId: enrichment.physicsDiagnosticsByShotId,
            consistencyByShotId: enrichment.consistencyByShotId,
            sinceMs: sinceMs,
            untilMs: untilMs,
            updatedSinceMs: updatedSinceMs,
            selectedHistoryId: nil,
            focusedShotId: scope.selectedHistoryId,
            capturedAtEpochMs: capturedAtMs
        )
        await recordSeenFromExtractionHistory(json)
        let isErrorPayload = (parseObject(json)?["status"] as? String) == "invalid_arguments"
        return makeResult(call: call, json: json, isError: isErrorPayload)
    }

    private func executeExtractionSamples(
        call: AiToolCall,
        scope: AiReadOnlyToolScope
    ) async -> AiToolResult {
        guard let args = parseObject(call.argumentsJSON),
              Set(args.keys).isSubset(of: ["shotId", "offset", "limit"]),
              let shotId = args["shotId"] as? String,
              let offset = parseOptionalInt(args["offset"], default: 0),
              let limit = parseOptionalInt(args["limit"], default: ExtractionSamplesProjection.maxLimit) else {
            return makeResult(
                call: call,
                json: DomainReadOnlyQuery.invalidArgumentsJSON(
                    detail: "Expected required string shotId and optional integer offset/limit."
                ),
                isError: true
            )
        }

        let allObservations = await dataSource.extractionHistoryEntries().map(\.observation)
        let matchedCurveId = allObservations.first(where: { $0.id == shotId })?.curveId
        let cache = turnExtractionCache
        let ds = dataSource
        let curveRef: ShotPhysicsCurveReference?
        if let matchedCurveId, !matchedCurveId.isEmpty {
            curveRef = await cache.curveRef(for: matchedCurveId) {
                await self.resolvePhysicsCurveReference(curveId: matchedCurveId)
            }
        } else {
            curveRef = nil
        }

        var json = await ExtractionSamplesProjection.readAsync(
            shotId: shotId,
            offset: offset,
            limit: limit,
            observations: { allObservations },
            loadSamples: { id in
                try await cache.samples(for: id) { try await ds.loadExtractionSamples(shotId: id) }
            },
            selectedHistoryId: scope.selectedHistoryId,
            authorizedShotId: scope.authorizedShotId,
            curve: curveRef
        )
        if let scopedId = scope.selectedHistoryId,
           scopedId != shotId,
           var parsed = parseObject(json),
           (parsed["status"] as? String) == "not_found" {
            parsed["focusedShotId"] = scopedId
            parsed["message"] = "Detailed 12-column telemetry samples are scoped to focused shot '\(scopedId)'. Use extraction_history summaries and physicsDiagnostics/consistencyReport to compare other shots."
            json = Self.serializeObject(parsed)
        }
        let isErrorPayload = (parseObject(json)?["status"] as? String) == "invalid_arguments"
        return makeResult(call: call, json: json, isError: isErrorPayload)
    }

    private func executeShotReviewDossier(
        call: AiToolCall,
        scope: AiReadOnlyToolScope,
        capturedAtMs: Int64
    ) async -> AiToolResult {
        let allowed: Set<String> = ["shotId", "includeTelemetry", "maxTelemetryPoints"]
        guard let args = parseObject(call.argumentsJSON),
              Set(args.keys).isSubset(of: allowed),
              let rawShotId = args["shotId"] as? String,
              let includeTelemetry = parseOptionalBool(args["includeTelemetry"], default: true),
              let rawMaxTelemetry = parseOptionalInt(args["maxTelemetryPoints"], default: 180) else {
            return makeResult(
                call: call,
                json: DomainReadOnlyQuery.invalidArgumentsJSON(
                    detail: "Expected required string shotId and optional boolean includeTelemetry / integer maxTelemetryPoints (30..300)."
                ),
                isError: true
            )
        }

        let shotId = rawShotId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shotId.isEmpty, ExtractionSamplesProjection.isValidShotId(shotId) else {
            return makeResult(
                call: call,
                json: DomainReadOnlyQuery.invalidArgumentsJSON(detail: "Invalid shotId format."),
                isError: true
            )
        }

        if let scopedId = scope.selectedHistoryId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !scopedId.isEmpty,
           scopedId != shotId {
            let scopedOut = Self.serializeObject([
                "status": "not_found",
                "dataOnly": true,
                "shotId": shotId,
                "focusedShotId": scopedId,
                "message": "shot_review_dossier is scoped to focused shot '\(scopedId)'. Use extraction_history summaries to compare other shots.",
            ])
            return makeResult(call: call, json: scopedOut)
        }

        let entries = await dataSource.extractionHistoryEntries()
        guard let entry = entries.first(where: { $0.observation.id == shotId }) else {
            let missing = Self.serializeObject([
                "status": "not_found",
                "dataOnly": true,
                "shotId": shotId,
            ])
            return makeResult(call: call, json: missing)
        }

        // Strict-schema guard: treat <= 0 as omitted default (180), else clamp 30...300.
        let maxTelemetryPoints = rawMaxTelemetry <= 0 ? 180 : min(max(rawMaxTelemetry, 30), 300)

        let displayNames = await dataSource.beanDisplayNames()
        let curveNames = await dataSource.curveDisplayNames()
        let pinnedGhostId = await dataSource.pinnedGhostShotId()
        let cache = turnExtractionCache
        let ds = dataSource

        let enrichment = await DomainReadOnlyQuery.enrichExtractionHistoryPage(
            entries: entries,
            shotId: shotId,
            beanDisplayNames: displayNames,
            selectedHistoryId: nil,
            offset: 0,
            limit: 1,
            pinnedGhostShotId: pinnedGhostId,
            loadSamples: { id in
                (try? await cache.samples(for: id) { try await ds.loadExtractionSamples(shotId: id) }) ?? []
            },
            resolveCurveRef: { cId in
                await cache.curveRef(for: cId) { await self.resolvePhysicsCurveReference(curveId: cId) }
            },
            analyzePhysics: { points, curveRef, id in
                let cId = entries.first(where: { $0.observation.id == id })?.observation.curveId ?? ""
                return await cache.analysis(for: id, curveId: cId, points: points, curveRef: curveRef)
            }
        )

        // 1. Authoritative shot metadata + stageMarkers (reuses extraction_history projection 1:1).
        let singleHistoryJSON = DomainReadOnlyQuery.extractionHistory(
            entries: [entry],
            shotId: shotId,
            offset: 0,
            limit: 1,
            beanDisplayNames: displayNames,
            curveDisplayNames: curveNames,
            physicsDiagnosticsByShotId: [:],
            consistencyByShotId: [:],
            selectedHistoryId: nil,
            focusedShotId: scope.selectedHistoryId,
            capturedAtEpochMs: capturedAtMs
        )
        var shotObj: [String: Any]
        if let parsedHist = parseObject(singleHistoryJSON),
           let items = parsedHist["items"] as? [[String: Any]],
           var firstItem = items.first {
            firstItem.removeValue(forKey: ShotPhysicsSummary.JSONKey.physicsDiagnostics)
            firstItem.removeValue(forKey: ShotConsistencyReport.JSONKey.consistencyReport)
            shotObj = firstItem
        } else {
            shotObj = [
                "shotId": entry.observation.id,
                "curveId": entry.observation.curveId,
                "status": entry.observation.status.rawValue,
            ]
        }
        let stageMarkers = await dataSource.loadStageMarkers(shotId: shotId)
        shotObj["stageMarkers"] = stageMarkers.map { marker -> [String: Any] in
            [
                "stageNumber": marker.stageNumber,
                "elapsedMs": marker.elapsedMs,
                "elapsedSeconds": Self.decimalNumber(Double(marker.elapsedMs) / 1_000.0, decimals: 2),
                "summary": marker.summary,
            ]
        }

        // 2. Smoothed physicsDiagnostics & single-source consistencyReport.
        let physicsObj: Any = enrichment.physicsDiagnosticsByShotId[shotId]
            .map(DomainReadOnlyQuery.physicsDiagnosticsObject) ?? NSNull()
        let consistencyObj: Any = enrichment.consistencyByShotId[shotId]
            .map(DomainReadOnlyQuery.consistencyReportObject) ?? NSNull()

        // 3. Linked curve recipe (custom `draft-*`, built-in `adv-preset-*`, factory `factory-v3-*`, or sequence).
        let trimmedCurveId = entry.observation.curveId.trimmingCharacters(in: .whitespacesAndNewlines)
        var curveRecipeObj: Any = NSNull()
        if !trimmedCurveId.isEmpty {
            if DomainProposalTextPolicy.isValidDraftCurveId(trimmedCurveId)
                || DomainProposalTextPolicy.isValidAdvancedPresetCurveId(trimmedCurveId)
                || DomainProposalTextPolicy.isValidFactoryCurveId(trimmedCurveId) {
                let rawCurveJSON = await AiCurveDetail.read(id: trimmedCurveId, dataSource: dataSource)
                if var parsedCurve = parseObject(rawCurveJSON),
                   (parsedCurve["status"] as? String) == "available" {
                    parsedCurve.removeValue(forKey: "dataOnly")
                    curveRecipeObj = parsedCurve
                }
                await proposals.recordSeenCurveIds([trimmedCurveId])
            } else if CurveSequenceDocument.isSequenceId(trimmedCurveId) {
                let seqDoc = await dataSource.curveSequenceDocument(id: trimmedCurveId)
                let rawSeqJSON = DomainReadOnlyQuery.sequenceDocument(id: trimmedCurveId, document: seqDoc)
                if var parsedSeq = parseObject(rawSeqJSON),
                   (parsedSeq["status"] as? String) == "available" {
                    parsedSeq.removeValue(forKey: "dataOnly")
                    curveRecipeObj = parsedSeq
                }
                await proposals.recordSeenSequenceIds([trimmedCurveId])
            } else {
                await proposals.recordSeenCurveIds([trimmedCurveId])
            }
        }

        // 4. Linked bean detail (resolve exact batch from shot-dose ledger event or active batch for beanId).
        var beanDetailObj: Any = NSNull()
        if let rawBeanId = entry.notes.beanId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawBeanId.isEmpty {
            await proposals.recordSeenBeanIds([rawBeanId])
            let beanSnap = await dataSource.beansSnapshot()
            let nonDeleted = beanSnap.batches.filter { beanSnap.batchMetadata[$0.batch.id]?.deleted != true }
            let consumeEventId = BeanPreparationStore.consumeEventId(shotId: shotId)
            let consumedBatchId = beanSnap.events.first(where: { $0.eventId == consumeEventId })?.batchId

            let matchedBatch: BatchBalance?
            if let consumedBatchId,
               let exact = nonDeleted.first(where: { $0.batch.id == consumedBatchId }) {
                matchedBatch = exact
            } else {
                let beanBatches = nonDeleted.filter { $0.batch.bean.id == rawBeanId }
                if let preferredId = beanSnap.defaultBean?.beanId == rawBeanId ? beanSnap.defaultBean?.preferredBatchId : nil,
                   let preferred = beanBatches.first(where: { $0.batch.id == preferredId }) {
                    matchedBatch = preferred
                } else if let nonEmpty = beanBatches.first(where: { $0.balanceMg > 0 }) {
                    matchedBatch = nonEmpty
                } else if let firstForBean = beanBatches.first {
                    matchedBatch = firstForBean
                } else {
                    matchedBatch = nonDeleted.first(where: { $0.batch.id == rawBeanId })
                }
            }

            if let matchedBatch {
                let detailJSON = DomainReadOnlyQuery.beanDetail(
                    batchId: matchedBatch.batch.id,
                    batches: beanSnap.batches,
                    beanMetadata: beanSnap.beanMetadata,
                    batchMetadata: beanSnap.batchMetadata,
                    preparation: beanSnap.preparation,
                    todayEpochDay: beanSnap.todayEpochDay,
                    metadataAvailable: beanSnap.metadataAvailable,
                    preparationAvailable: beanSnap.preparationAvailable,
                    curveNames: beanSnap.curveNames,
                    defaultBean: beanSnap.defaultBean,
                    capturedAtEpochMs: capturedAtMs,
                    coffeeHubCache: beanSnap.coffeeHubCache
                )
                if let parsedBean = parseObject(detailJSON),
                   (parsedBean["status"] as? String) == "available",
                   let beanPayload = parsedBean["bean"] as? [String: Any] {
                    beanDetailObj = beanPayload
                    if let defaultCurveId = beanPayload["defaultCurveId"] as? String, !defaultCurveId.isEmpty {
                        if CurveSequenceDocument.isSequenceId(defaultCurveId) {
                            await proposals.recordSeenSequenceIds([defaultCurveId])
                        } else {
                            await proposals.recordSeenCurveIds([defaultCurveId])
                        }
                    }
                }
                await proposals.recordSeenBatchIds([matchedBatch.batch.id])
                await proposals.recordSeenBeanIds([matchedBatch.batch.bean.id])
            }
        }

        // 5. Compact milestone-preserving columnar telemetry (reuses cached samples & physics analysis).
        let points = (try? await cache.samples(for: shotId) { try await ds.loadExtractionSamples(shotId: shotId) }) ?? []
        let telemetryObj: [String: Any]
        if !includeTelemetry {
            telemetryObj = [
                "status": "omitted",
                "rawPointCount": points.count,
                "returnedPoints": 0,
                "hint": "Telemetry omitted (includeTelemetry=false). Call extraction_samples(shotId) if raw 10Hz 12-column inspection is needed.",
            ]
        } else if points.isEmpty {
            telemetryObj = [
                "status": "samples_unavailable",
                "rawPointCount": 0,
                "returnedPoints": 0,
                "columns": ExtractionSamplesProjection.compactTelemetryColumns,
                "rows": [] as [[Any]],
            ]
        } else {
            let curveRef = await cache.curveRef(for: entry.observation.curveId) {
                await self.resolvePhysicsCurveReference(curveId: entry.observation.curveId)
            }
            let cachedAnalysis = await cache.analysis(
                for: shotId,
                curveId: entry.observation.curveId,
                points: points,
                curveRef: curveRef
            )
            var compact = ExtractionSamplesProjection.compactColumnarTelemetry(
                points: points,
                maxSamples: maxTelemetryPoints,
                physicsAnalysis: cachedAnalysis
            )
            compact["status"] = "available"
            compact["rawPointCount"] = points.count
            compact["legend"] = "tMs=elapsedMs, p=pressureBar, mf=machineFlowMlPerSec, w=waterMl, temp=temperatureC, sw=rawScaleWeightG, sf=scaleFlowGPerSec, bw=netBeverageWeightG"
            compact["hint"] = "Compact milestone-preserving telemetry. Call extraction_samples(shotId, offset, limit) only if raw 10Hz 12-column inspection of a specific window is needed."
            telemetryObj = compact
        }

        // 6. Machine context (boiler targets, compensation, preset slots).
        let machineSnap = await dataSource.machineContextSnapshot()
        await recordSeenFromMachineContext(machineSnap)
        var machineContextObj: [String: Any] = [:]
        if var parsedMC = parseObject(DomainReadOnlyQuery.machineContext(machineSnap, capturedAtEpochMs: capturedAtMs)) {
            parsedMC.removeValue(forKey: "status")
            parsedMC.removeValue(forKey: "dataOnly")
            parsedMC.removeValue(forKey: "capturedAtEpochMs")
            machineContextObj = parsedMC
        }

        // 7. Bottomless shot video alignment & #1..#9 calibrated keyframe timestamps.
        let videoMeta = await dataSource.shotVideoReviewMetadata(shotId: shotId)
        let shotVideoObj: [String: Any]
        if let videoMeta {
            let isCalibrated = videoMeta.hasVideo && videoMeta.timelineCalibrated
            shotVideoObj = [
                "hasVideo": videoMeta.hasVideo,
                "timelineCalibrated": isCalibrated,
                "clipDurationSeconds": videoMeta.clipDurationSeconds.map { Self.decimalNumber($0, decimals: 2) } ?? NSNull(),
                "effectiveOffsetSeconds": videoMeta.effectiveOffsetSeconds.map { Self.decimalNumber($0, decimals: 2) } ?? NSNull(),
                "keyframeTimestampsSeconds": isCalibrated
                    ? videoMeta.keyframeTimestampsSeconds.map { Self.decimalNumber($0, decimals: 2) }
                    : [NSDecimalNumber](),
            ]
        } else {
            shotVideoObj = [
                "hasVideo": false,
                "timelineCalibrated": false,
                "clipDurationSeconds": NSNull(),
                "effectiveOffsetSeconds": NSNull(),
                "keyframeTimestampsSeconds": [NSDecimalNumber](),
            ]
        }

        await proposals.recordSeenShotIds([shotId])

        let payload = Self.serializeObject([
            "status": "available",
            "dataOnly": true,
            "capturedAtEpochMs": capturedAtMs,
            "shotId": shotId,
            "shot": shotObj,
            ShotPhysicsSummary.JSONKey.physicsDiagnostics: physicsObj,
            ShotConsistencyReport.JSONKey.consistencyReport: consistencyObj,
            "curveRecipe": curveRecipeObj,
            "beanDetail": beanDetailObj,
            "telemetry": telemetryObj,
            "machineContext": machineContextObj,
            "shotVideo": shotVideoObj,
        ])
        return makeResult(call: call, json: payload)
    }

    private func resolvePhysicsCurveReference(curveId: String?) async -> ShotPhysicsCurveReference? {
        guard let curveId, !curveId.isEmpty else { return nil }
        if let factory = await dataSource.factoryCurve(id: curveId) {
            return ShotPhysicsCurveReference(factoryCurve: factory)
        }
        if let preset = await dataSource.advancedPresetCurve(id: curveId) {
            return ShotPhysicsCurveReference(customDocument: preset)
        }
        if let custom = await dataSource.customCurveDocument(id: curveId) {
            return ShotPhysicsCurveReference(customDocument: custom)
        }
        return nil
    }

    // MARK: - Seen-ID Allowlist Capture (Read-Before-Mutate)

    private func recordSeenFromMachineContext(_ snap: DomainReadOnlyQuery.MachineContextSnapshot) async {
        var curveIds: [String] = []
        var sequenceIds: [String] = []
        for slot in snap.presetSlots {
            guard let id = slot.curveId, !id.isEmpty, id != PresetSlots.empty else { continue }
            if CurveSequenceDocument.isSequenceId(id) {
                sequenceIds.append(id)
            } else {
                curveIds.append(id)
            }
        }
        await proposals.recordSeenCurveIds(curveIds)
        await proposals.recordSeenSequenceIds(sequenceIds)
    }

    private func recordSeenFromBeanInventory(_ json: String) async {
        guard let parsed = parseObject(json) else { return }
        var batchIds: [String] = []
        var beanIds: [String] = []
        if let items = parsed["items"] as? [[String: Any]] {
            for item in items {
                if let batchId = item["batchId"] as? String { batchIds.append(batchId) }
                if let beanId = item["beanId"] as? String { beanIds.append(beanId) }
            }
        }
        if let prep = parsed["preparation"] as? [String: Any] {
            if let batchId = prep["batchId"] as? String { batchIds.append(batchId) }
            if let beanId = prep["beanId"] as? String { beanIds.append(beanId) }
        }
        if let def = parsed["defaultBean"] as? [String: Any] {
            if let beanId = def["beanId"] as? String { beanIds.append(beanId) }
            if let batchId = def["preferredBatchId"] as? String { batchIds.append(batchId) }
        }
        await proposals.recordSeenBatchIds(batchIds)
        await proposals.recordSeenBeanIds(beanIds)
    }

    private func recordSeenFromBeanDetail(_ json: String) async {
        guard let parsed = parseObject(json),
              (parsed["status"] as? String) == "available" else { return }
        let source = (parsed["bean"] as? [String: Any]) ?? parsed
        if let batchId = source["batchId"] as? String {
            await proposals.recordSeenBatchIds([batchId])
        }
        if let beanId = source["beanId"] as? String {
            await proposals.recordSeenBeanIds([beanId])
        }
        if let defaultCurveId = source["defaultCurveId"] as? String, !defaultCurveId.isEmpty {
            if CurveSequenceDocument.isSequenceId(defaultCurveId) {
                await proposals.recordSeenSequenceIds([defaultCurveId])
            } else {
                await proposals.recordSeenCurveIds([defaultCurveId])
            }
        }
    }

    private func recordSeenFromBeanLedger(_ json: String) async {
        guard let parsed = parseObject(json),
              let items = parsed["items"] as? [[String: Any]] else { return }
        var batchIds: [String] = []
        var beanIds: [String] = []
        var shotIds: [String] = []
        for item in items {
            if let batchId = item["batchId"] as? String { batchIds.append(batchId) }
            if let beanId = item["beanId"] as? String { beanIds.append(beanId) }
            if let shotId = item["shotId"] as? String { shotIds.append(shotId) }
        }
        await proposals.recordSeenBatchIds(batchIds)
        await proposals.recordSeenBeanIds(beanIds)
        await proposals.recordSeenShotIds(shotIds)
    }

    private func recordSeenFromExtractionHistory(_ json: String) async {
        guard let parsed = parseObject(json),
              let items = parsed["items"] as? [[String: Any]] else { return }
        var shotIds: [String] = []
        var beanIds: [String] = []
        var curveIds: [String] = []
        var seqIds: [String] = []
        for item in items {
            if let shotId = item["shotId"] as? String { shotIds.append(shotId) }
            if let beanId = item["beanId"] as? String { beanIds.append(beanId) }
            if let curveId = item["curveId"] as? String {
                if CurveSequenceDocument.isSequenceId(curveId) {
                    seqIds.append(curveId)
                } else {
                    curveIds.append(curveId)
                }
            }
        }
        await proposals.recordSeenShotIds(shotIds)
        await proposals.recordSeenBeanIds(beanIds)
        await proposals.recordSeenCurveIds(curveIds)
        await proposals.recordSeenSequenceIds(seqIds)
    }

    private func makeSeenValidators() async -> (
        batch: (String) throws -> Void,
        bean: (String) throws -> Void,
        shot: (String) throws -> Void,
        curve: (String) throws -> Void,
        sequence: (String) throws -> Void
    ) {
        guard enforceSeenAllowlist else {
            return ({ _ in }, { _ in }, { _ in }, { _ in }, { _ in })
        }
        let snap = await proposals.seenIDsSnapshot()
        return (
            batch: { id in
                guard snap.batchIds.contains(id) else {
                    throw DomainProposalValidationError.invalidArguments(
                        "batchId '\(id)' has not been read in this turn; call bean_inventory or bean_detail first"
                    )
                }
            },
            bean: { id in
                guard snap.beanIds.contains(id) else {
                    throw DomainProposalValidationError.invalidArguments(
                        "beanId '\(id)' has not been read in this turn; call bean_inventory or bean_detail first"
                    )
                }
            },
            shot: { id in
                guard snap.shotIds.contains(id) else {
                    throw DomainProposalValidationError.invalidArguments(
                        "shotId '\(id)' has not been read in this turn; call extraction_history first"
                    )
                }
            },
            curve: { id in
                guard snap.curveIds.contains(id) else {
                    throw DomainProposalValidationError.invalidArguments(
                        "curveId '\(id)' has not been read in this turn; call curves or custom_curve_document first"
                    )
                }
            },
            sequence: { id in
                guard snap.sequenceIds.contains(id) else {
                    throw DomainProposalValidationError.invalidArguments(
                        "sequenceId '\(id)' has not been read in this turn; call curve_sequences or curve_sequence_document first"
                    )
                }
            }
        )
    }

    // MARK: - 11 Anti-ABA Confirmed-Action & Draft Proposal Executors (Zero Direct Writes)

    private func executeProposeCustomCurve(
        call: AiToolCall,
        context: AiToolExecutionContext
    ) async -> AiToolResult {
        guard await proposals.canAcceptCurveProposal() else {
            return makeResult(
                call: call,
                json: DomainProposalStatus.requiresCancel.jsonString(error: "A pending curve draft already exists or turn card limit reached.")
            )
        }
        do {
            try AiHoyiScreenshotProposal.assertNoDuplicateKeys(
                call.argumentsJSON,
                onlyForScreenshotOperation: true
            )
            if AiHoyiScreenshotProposal.isScreenshotOperation(call.argumentsJSON) {
                _ = try AiHoyiScreenshotProposal.transcribe(
                    rawJSON: call.argumentsJSON,
                    availableImageIds: context.scope.availableImageIds
                )
            }
            let seen = await makeSeenValidators()
            if let args = parseObject(call.argumentsJSON),
               let op = args["operation"] as? String {
                if op == "replace", let targetId = args["targetId"] as? String {
                    try seen.curve(targetId)
                } else if op == "copy_from_factory", let sourceId = args["sourceId"] as? String {
                    try seen.curve(sourceId)
                }
            }
            let proposal = try await dataSource.validateCurveProposal(
                argumentsJSON: call.argumentsJSON,
                availableImageIds: context.scope.availableImageIds
            )
            guard await proposals.canAcceptCurveProposal() else {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "A pending curve draft already exists or turn card limit reached.")
                )
            }
            let gen = await proposals.currentGeneration()
            let pendingId = UUID().uuidString.lowercased()
            let proposalsRef = proposals
            let permit = context.sendPermit
            let token = try await dataSource.stageCurveDraftToken(
                proposal: proposal,
                originCurrent: {
                    guard permit() else { return false }
                    return await proposalsRef.isGenerationCurrent(gen)
                },
                onCommitted: {
                    await proposalsRef.markCurveCommitted(id: pendingId)
                }
            )
            guard await proposals.stageCurve(id: pendingId, proposal, draftToken: token) != nil else {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "A pending curve draft already exists or turn card limit reached.")
                )
            }
            return makeResult(call: call, json: DomainProposalStatus.awaitingEditor.jsonString)
        } catch let error as DomainProposalValidationError {
            return makeResult(call: call, json: Self.mapProposalError(error), isError: true)
        } catch {
            return makeResult(call: call, json: DomainProposalStatus.unavailable.jsonString(error: error.localizedDescription), isError: true)
        }
    }

    private func executeProposeBeanEntry(
        call: AiToolCall,
        context: AiToolExecutionContext
    ) async -> AiToolResult {
        guard await proposals.canAcceptActionProposal(fingerprint: nil) else {
            return makeResult(
                call: call,
                json: DomainProposalStatus.requiresCancel.jsonString(error: "Reached maximum \(DomainActionCard.maxCardsPerTurn) action cards in this turn.")
            )
        }
        do {
            let seen = await makeSeenValidators()
            if let args = parseObject(call.argumentsJSON),
               let op = args["operation"] as? String {
                switch op {
                case "add_batch_to_bean", "update_bean_flavor":
                    if let beanId = args["beanId"] as? String { try seen.bean(beanId) }
                case "edit_bean_batch":
                    if let batchId = args["batchId"] as? String { try seen.batch(batchId) }
                default:
                    break
                }
            }
            let proposal = try await dataSource.validateBeanProposal(argumentsJSON: call.argumentsJSON)
            let card = try DomainActionCard.bean(proposal)
            if await proposals.hasPendingFingerprint(card.fingerprint) {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "Identical proposal already staged in this turn.")
                )
            }
            guard await proposals.canAcceptActionProposal(fingerprint: card.fingerprint) else {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "Reached maximum \(DomainActionCard.maxCardsPerTurn) action cards in this turn.")
                )
            }
            let gen = await proposals.currentGeneration()
            let pendingId = UUID().uuidString.lowercased()
            let proposalsRef = proposals
            let permit = context.sendPermit
            let token = try await dataSource.stageBeanDraftToken(
                proposal: proposal,
                originCurrent: {
                    guard permit() else { return false }
                    return await proposalsRef.isGenerationCurrent(gen)
                },
                onCommitted: {
                    await proposalsRef.markActionCommitted(id: pendingId)
                }
            )
            guard await proposals.stageAction(
                id: pendingId,
                card: card,
                typedProposal: .bean(proposal),
                draftToken: token
            ) != nil else {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "Reached maximum \(DomainActionCard.maxCardsPerTurn) action cards in this turn.")
                )
            }
            return makeResult(call: call, json: DomainProposalStatus.awaitingEditor.jsonString)
        } catch let error as DomainProposalValidationError {
            return makeResult(call: call, json: Self.mapProposalError(error), isError: true)
        } catch {
            return makeResult(call: call, json: DomainProposalStatus.unavailable.jsonString(error: error.localizedDescription), isError: true)
        }
    }

    private func executeProposeCurveSequence(
        call: AiToolCall,
        context: AiToolExecutionContext
    ) async -> AiToolResult {
        guard await proposals.canAcceptActionProposal(fingerprint: nil) else {
            return makeResult(
                call: call,
                json: DomainProposalStatus.requiresCancel.jsonString(error: "Reached maximum \(DomainActionCard.maxCardsPerTurn) action cards in this turn.")
            )
        }
        do {
            let seen = await makeSeenValidators()
            if let args = parseObject(call.argumentsJSON),
               let op = args["operation"] as? String {
                if op == "replace", let targetId = args["targetId"] as? String {
                    try seen.sequence(targetId)
                } else if op == "copy_from_preset", let sourceId = args["sourceId"] as? String {
                    try seen.sequence(sourceId)
                }
            }
            let proposal = try await dataSource.validateSequenceProposal(argumentsJSON: call.argumentsJSON)
            let card = try DomainActionCard.sequence(proposal)
            if await proposals.hasPendingFingerprint(card.fingerprint) {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "Identical proposal already staged in this turn.")
                )
            }
            guard await proposals.canAcceptActionProposal(fingerprint: card.fingerprint) else {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "Reached maximum \(DomainActionCard.maxCardsPerTurn) action cards in this turn.")
                )
            }
            let gen = await proposals.currentGeneration()
            let pendingId = UUID().uuidString.lowercased()
            let proposalsRef = proposals
            let permit = context.sendPermit
            let token = try await dataSource.stageSequenceDraftToken(
                proposal: proposal,
                originCurrent: {
                    guard permit() else { return false }
                    return await proposalsRef.isGenerationCurrent(gen)
                },
                onCommitted: {
                    await proposalsRef.markActionCommitted(id: pendingId)
                }
            )
            guard await proposals.stageAction(
                id: pendingId,
                card: card,
                typedProposal: .sequence(proposal),
                draftToken: token
            ) != nil else {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "Reached maximum \(DomainActionCard.maxCardsPerTurn) action cards in this turn.")
                )
            }
            return makeResult(call: call, json: DomainProposalStatus.awaitingEditor.jsonString)
        } catch let error as DomainProposalValidationError {
            return makeResult(call: call, json: Self.mapProposalError(error), isError: true)
        } catch {
            return makeResult(call: call, json: DomainProposalStatus.unavailable.jsonString(error: error.localizedDescription), isError: true)
        }
    }

    private func executeProposeBrewReview(
        call: AiToolCall,
        context: AiToolExecutionContext
    ) async -> AiToolResult {
        guard await proposals.canAcceptActionProposal(fingerprint: nil) else {
            return makeResult(
                call: call,
                json: DomainProposalStatus.requiresCancel.jsonString(error: "Reached maximum \(DomainActionCard.maxCardsPerTurn) action cards in this turn.")
            )
        }
        do {
            let seen = await makeSeenValidators()
            if let args = parseObject(call.argumentsJSON),
               let shotId = args["shotId"] as? String {
                try seen.shot(shotId)
            }
            let proposal = try await dataSource.validateBrewReviewProposal(
                argumentsJSON: call.argumentsJSON,
                selectedHistoryId: context.scope.selectedHistoryId
            )
            let card = try DomainActionCard.brewReview(proposal)
            if await proposals.hasPendingFingerprint(card.fingerprint) {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "Identical proposal already staged in this turn.")
                )
            }
            guard await proposals.canAcceptActionProposal(fingerprint: card.fingerprint) else {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "Reached maximum \(DomainActionCard.maxCardsPerTurn) action cards in this turn.")
                )
            }
            let gen = await proposals.currentGeneration()
            let pendingId = UUID().uuidString.lowercased()
            let proposalsRef = proposals
            let permit = context.sendPermit
            let token = try await dataSource.stageBrewReviewDraftToken(
                proposal: proposal,
                originCurrent: {
                    guard permit() else { return false }
                    return await proposalsRef.isGenerationCurrent(gen)
                },
                onCommitted: {
                    await proposalsRef.markActionCommitted(id: pendingId)
                }
            )
            guard await proposals.stageAction(
                id: pendingId,
                card: card,
                typedProposal: .brewReview(proposal),
                draftToken: token
            ) != nil else {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "Reached maximum \(DomainActionCard.maxCardsPerTurn) action cards in this turn.")
                )
            }
            return makeResult(call: call, json: DomainProposalStatus.awaitingEditor.jsonString)
        } catch let error as DomainProposalValidationError {
            return makeResult(call: call, json: Self.mapProposalError(error), isError: true)
        } catch {
            return makeResult(call: call, json: DomainProposalStatus.unavailable.jsonString(error: error.localizedDescription), isError: true)
        }
    }

    private func stageDirectCard(
        call: AiToolCall,
        build: () async throws -> (DomainActionCard, AiTypedActionProposal)
    ) async -> AiToolResult {
        guard await proposals.canAcceptActionProposal(fingerprint: nil) else {
            return makeResult(
                call: call,
                json: DomainProposalStatus.requiresCancel.jsonString(error: "Reached maximum \(DomainActionCard.maxCardsPerTurn) action cards in this turn.")
            )
        }
        do {
            let (card, typed) = try await build()
            if await proposals.hasPendingFingerprint(card.fingerprint) {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "Identical proposal already staged in this turn.")
                )
            }
            guard await proposals.stageAction(
                card: card,
                typedProposal: typed,
                draftToken: nil
            ) != nil else {
                return makeResult(
                    call: call,
                    json: DomainProposalStatus.requiresCancel.jsonString(error: "Reached maximum \(DomainActionCard.maxCardsPerTurn) action cards in this turn.")
                )
            }
            return makeResult(call: call, json: DomainProposalStatus.awaitingEditor.jsonString)
        } catch let error as DomainProposalValidationError {
            return makeResult(call: call, json: Self.mapProposalError(error), isError: true)
        } catch {
            return makeResult(call: call, json: DomainProposalStatus.unavailable.jsonString(error: error.localizedDescription), isError: true)
        }
    }

    private func executeProposeStockAdjust(call: AiToolCall) async -> AiToolResult {
        await stageDirectCard(call: call) {
            let seen = await makeSeenValidators()
            let proposal = try await dataSource.validateStockAdjustProposal(
                argumentsJSON: call.argumentsJSON,
                requireSeenBatch: seen.batch
            )
            return (try DomainActionCard.stockAdjust(proposal), .stockAdjust(proposal))
        }
    }

    private func executeProposeBeanLifecycle(call: AiToolCall) async -> AiToolResult {
        await stageDirectCard(call: call) {
            let seen = await makeSeenValidators()
            let result = try await dataSource.validateBeanLifecycleProposal(
                argumentsJSON: call.argumentsJSON,
                requireSeenBean: seen.bean,
                requireSeenBatch: seen.batch
            )
            switch result {
            case .lifecycle(let proposal):
                return (try DomainActionCard.beanLifecycle(proposal), .beanLifecycle(proposal))
            case .defaultBean(let proposal):
                return (try DomainActionCard.defaultBean(proposal), .defaultBean(proposal))
            }
        }
    }

    private func executeProposeBeanPreparation(call: AiToolCall) async -> AiToolResult {
        await stageDirectCard(call: call) {
            let seen = await makeSeenValidators()
            let proposal = try await dataSource.validateBeanPreparationProposal(
                argumentsJSON: call.argumentsJSON,
                requireSeenBatch: seen.batch
            )
            return (try DomainActionCard.beanPreparation(proposal), .beanPreparation(proposal))
        }
    }

    private func executeProposeShotCleanup(call: AiToolCall, scope: AiReadOnlyToolScope) async -> AiToolResult {
        await stageDirectCard(call: call) {
            let seen = await makeSeenValidators()
            let proposal = try await dataSource.validateShotCleanupProposal(
                argumentsJSON: call.argumentsJSON,
                selectedHistoryId: scope.selectedHistoryId,
                requireSeenShot: seen.shot
            )
            return (try DomainActionCard.shotCleanup(proposal), .shotCleanup(proposal))
        }
    }

    private func executeProposeCurveMeta(call: AiToolCall) async -> AiToolResult {
        await stageDirectCard(call: call) {
            let seen = await makeSeenValidators()
            let proposal = try await dataSource.validateCurveMetaProposal(
                argumentsJSON: call.argumentsJSON,
                requireSeenCurve: seen.curve
            )
            return (try DomainActionCard.curveMeta(proposal), .curveMeta(proposal))
        }
    }

    private func executeProposeCurveDelete(call: AiToolCall) async -> AiToolResult {
        await stageDirectCard(call: call) {
            let seen = await makeSeenValidators()
            let proposal = try await dataSource.validateCurveDeleteProposal(
                argumentsJSON: call.argumentsJSON,
                requireSeenCurve: seen.curve,
                requireSeenSequence: seen.sequence
            )
            return (try DomainActionCard.curveDelete(proposal), .curveDelete(proposal))
        }
    }

    private func executeProposePresetSlot(call: AiToolCall) async -> AiToolResult {
        await stageDirectCard(call: call) {
            let seen = await makeSeenValidators()
            let proposal = try await dataSource.validatePresetSlotProposal(
                argumentsJSON: call.argumentsJSON,
                requireSeenCurve: seen.curve,
                requireSeenSequence: seen.sequence
            )
            return (try DomainActionCard.presetSlot(proposal), .presetSlot(proposal))
        }
    }

    // MARK: - DeepSeek Official-Only Web Search

    private func executeWebSearch(
        call: AiToolCall,
        context: AiToolExecutionContext
    ) async -> AiToolResult {
        // Strictly DeepSeek Official only; non-DeepSeek protocols MUST refuse direct calls cleanly.
        guard context.profile.protocolKind == .deepseekOfficial,
              context.capabilities.supportsWebSearch,
              let client = webSearchClient else {
            return makeResult(call: call, json: DomainReadOnlyQuery.unavailableJSON(), isError: true)
        }

        guard let args = parseObject(call.argumentsJSON),
              Set(args.keys).isSubset(of: ["query", "maxResults", "max_results"]),
              let rawQuery = args["query"] as? String else {
            return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
        }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.utf16.count <= AiWebSearch.maxQueryChars else {
            return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
        }

        let maxResultsValue: Int
        if let v = args["maxResults"] {
            guard let parsed = parseOptionalInt(v, default: 5) else {
                return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
            }
            maxResultsValue = parsed
        } else if let v = args["max_results"] {
            guard let parsed = parseOptionalInt(v, default: 5) else {
                return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
            }
            maxResultsValue = parsed
        } else {
            maxResultsValue = 5
        }
        let clampedCount = min(max(1, maxResultsValue), AiWebSearch.maxResults)

        // Enforce <= 4 web searches per turn with recoverable `search_budget_exhausted`.
        let allowed: Bool
        if let externalConsume = context.tryConsumeWebSearch {
            allowed = await externalConsume()
        } else {
            allowed = await localSearchCounter.tryConsume(limit: AiChatPolicy.maxWebSearchesPerTurn)
        }
        guard allowed else {
            let exhausted = Self.serializeObject([
                "status": "search_budget_exhausted",
                "maxSearchesPerTurn": AiChatPolicy.maxWebSearchesPerTurn,
                "dataOnly": true,
            ])
            return makeResult(call: call, json: exhausted, isError: false)
        }

        do {
            let results = try await client.search(
                query: query,
                maxResults: clampedCount,
                profileId: context.profile.id,
                expectedRevision: context.expectedRevision,
                timeoutSeconds: AiChatPolicy.readTimeoutSeconds,
                sendPermit: context.sendPermit
            )
            // Defense-in-depth: re-verify every result URL through AiWebSearch.safeUrl.
            let safeItems: [[String: Any]] = results.compactMap { item in
                guard let safeURL = AiWebSearch.safeUrl(item.url) else { return nil }
                return [
                    "title": item.title,
                    "url": safeURL.absoluteString,
                    "snippet": item.snippet,
                ]
            }
            let payload = Self.serializeObject([
                "status": "available",
                "query": query,
                "results": safeItems,
                "untrustedWebContent": true,
                "dataOnly": true,
            ])
            return makeResult(call: call, json: payload)
        } catch let failure as AiFailure {
            let payload = Self.serializeObject([
                "status": "unavailable",
                "reason": failure.kind.rawValue,
                "dataOnly": true,
            ])
            return makeResult(call: call, json: payload, isError: true)
        } catch {
            return makeResult(call: call, json: DomainReadOnlyQuery.unavailableJSON(), isError: true)
        }
    }

    // MARK: - Helpers & Strict JSON Argument Parsers

    private func makeResult(call: AiToolCall, json: String, isError: Bool = false) -> AiToolResult {
        AiToolResult(
            toolCallId: call.id,
            providerCallId: call.providerCallId,
            name: call.name,
            contentJSON: json,
            isError: isError
        )
    }

    private static func mapProposalError(_ error: DomainProposalValidationError) -> String {
        switch error {
        case .unavailable(let detail):
            return DomainProposalStatus.unavailable.jsonString(error: detail)
        case .payloadTooLarge(let maxBytes):
            return DomainProposalStatus.invalidArguments.jsonString(error: "Payload exceeds \(maxBytes) bytes")
        case .duplicateKey(let detail),
             .invalidArguments(let detail),
             .staleRevision(let detail),
             .baselineMismatch(let detail),
             .draftExpired(let detail),
             .targetInUse(let detail):
            return DomainProposalStatus.invalidArguments.jsonString(error: detail)
        }
    }

    private func parseObject(_ raw: String) -> [String: Any]? {
        AiWireJSON.parseJSONObjectString(raw)
    }

    private func parseOptionalString(_ raw: Any?, default fallback: String) -> String? {
        guard let raw, !(raw is NSNull) else { return fallback }
        return raw as? String
    }

    private func parseNullableString(_ raw: Any?) -> String?? {
        guard let raw, !(raw is NSNull) else { return .some(nil) }
        guard let str = raw as? String else { return nil }
        return .some(str)
    }

    private func parseOptionalBool(_ raw: Any?, default fallback: Bool) -> Bool? {
        guard let raw, !(raw is NSNull) else { return fallback }
        guard let num = raw as? NSNumber else { return nil }
        #if canImport(CoreFoundation)
        guard CFGetTypeID(num) == CFBooleanGetTypeID() else { return nil }
        #endif
        return num.boolValue
    }

    private func parseOptionalInt(_ raw: Any?, default fallback: Int) -> Int? {
        guard let raw, !(raw is NSNull) else { return fallback }
        guard let v = parseExactInt64(raw), let exact = Int(exactly: v) else { return nil }
        return exact
    }

    private func parseNullableInt64(_ raw: Any?) -> Int64?? {
        guard let raw, !(raw is NSNull) else { return .some(nil) }
        guard let v = parseExactInt64(raw) else { return nil }
        return .some(v)
    }

    private func parseExactInt64(_ raw: Any) -> Int64? {
        guard let num = raw as? NSNumber else { return nil }
        #if canImport(CoreFoundation)
        guard CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        if CFNumberIsFloatType(num) {
            let d = num.doubleValue
            guard d.isFinite, d.rounded(.towardZero) == d,
                  d >= Double(Int64.min), d < Double(Int64.max) else {
                return nil
            }
            return Int64(d)
        }
        #endif
        return num.int64Value
    }

    private static func decimalNumber(_ value: Double, decimals: Int) -> NSDecimalNumber {
        guard value.isFinite else { return NSDecimalNumber.zero }
        let scale = pow(10.0, Double(decimals))
        let scaled = Int64((value * scale).rounded())
        return NSDecimalNumber(
            mantissa: UInt64(scaled.magnitude),
            exponent: Int16(-decimals),
            isNegative: scaled < 0
        )
    }

    private static func serializeObject(_ obj: [String: Any]) -> String {
        AiWireJSON.encodeCanonicalArgumentsObject(obj) ?? DomainReadOnlyQuery.unavailableJSON()
    }

    // MARK: - Canonical JSON Schemas for All 25 Tools (24 Local + 1 DeepSeek Web Search)

    private static func declaration(for name: AiToolName) -> AiCanonicalToolDeclaration {
        switch name {
        case .currentStatus:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Read-only live coffee machine & scale status, freshness, and alarms. Never controls hardware.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"{"type":"object","properties":{}}"#)
            )

        case .machineContext:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Read-only machine settings, firmware, weekly sleep schedule, and preset slots (factory / local / advanced_preset / sequence / empty).",
                parametersJSONSchema: normalizeParametersJSONSchema(#"{"type":"object","properties":{}}"#)
            )

        case .curves:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Search/list custom (schema 1-4), built-in advanced preset (`adv-preset-*`, origin=`advanced_preset`), and factory (`factory-v3-*`) curves in `custom + advancedPresets + factory` order (read-only, <=10/page). Schema 4 emits `isAdvanced: true`, `mode: \"advanced\"`, `stageCount`, and `recipe` (1..20 `stages`; bloom omits `targetBar`/`targetMlPerSecond`).",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "query": {"type": "string", "description": "Optional name or ID filter (<= 100 chars)."},
                    "offset": {"type": "integer", "description": "Pagination offset (0..500)."},
                    "limit": {"type": "integer", "description": "Page size (1..10)."}
                  }
                }
                """#)
            )

        case .customCurveDocument:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Read full curve recipe (target brew temperature, target yield/weight, per-stage pressure/flow/bloom/water) for custom (`draft-*`, schema 1-4), built-in advanced presets (`adv-preset-*`, read-only Schema 4 `copyTemplate` + `sourceFingerprint`), and factory curves (`factory-v3-001`..`factory-v3-100`).",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "id": {"type": "string", "description": "Curve ID (`draft-<uuid>`, `adv-preset-*`, or `factory-v3-001`..`factory-v3-100`)."}
                  },
                  "required": ["id"]
                }
                """#)
            )

        case .presentCurveCards:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Display up to 10 read-only curve recommendation cards from prior `curves` results in this turn (`writes: false`). Pass empty `cards` to clear.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "cards": {
                      "type": "array",
                      "description": "Up to 10 curve cards from prior `curves` results.",
                      "items": {
                        "type": "object",
                        "properties": {
                          "curveId": {"type": "string"},
                          "reason": {"type": "string"}
                        },
                        "required": ["curveId"]
                      }
                    }
                  },
                  "required": ["cards"]
                }
                """#)
            )

        case .beanInventory:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Search/list coffee bean batches, balances, v3/v4 metadata, freshness phase, cost, and current preparation dose (read-only).",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "query": {"type": "string", "description": "Optional bean name or roaster filter."},
                    "includeEmpty": {"type": "boolean", "description": "Include depleted batches (default false)."},
                    "storageStatus": {"type": "string", "enum": ["STOCK", "CHILLED", "FROZEN", "TRANSIT", "DONE"]},
                    "offset": {"type": "integer", "description": "Pagination offset (default 0)."},
                    "limit": {"type": "integer", "description": "Page size (1..50, default 10)."}
                  }
                }
                """#)
            )

        case .beanDetail:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Read full untruncated specialty v3/v4 archive details for a bean batch by `batchId`.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "batchId": {"type": "string"}
                  },
                  "required": ["batchId"]
                }
                """#)
            )

        case .beanLedger:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Read append-only bean inventory ledger events (INITIAL, BREW, ADJUST, REVERT) newest first, optionally filtered by batchId/beanId/shotId.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "batchId": {"type": "string"},
                    "beanId": {"type": "string"},
                    "shotId": {"type": "string"},
                    "offset": {"type": "integer", "description": "Pagination offset (default 0)."},
                    "limit": {"type": "integer", "description": "Page size (1..50, default 20)."}
                  }
                }
                """#)
            )

        case .curveSequences:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Search/list preset and user multi-stage curve sequences (auto-pour / custom-group) with channeling risk indicators.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "query": {"type": "string"},
                    "mode": {"type": "string", "enum": ["auto-pour", "custom-group"]},
                    "offset": {"type": "integer"},
                    "limit": {"type": "integer"}
                  }
                }
                """#)
            )

        case .curveSequenceDocument:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Read full JSON document for a user sequence (`seq-*`) or read-only copyTemplate for a preset sequence (`seq-preset-*`).",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "id": {"type": "string"}
                  },
                  "required": ["id"]
                }
                """#)
            )

        case .extractionHistory:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "List saved shots with authoritative status, stopReason, curveId, curveName, slotLabel, duration, finalWeightGrams, bean/tasting notes, `physicsDiagnostics`, and `consistencyReport`. Filter by exact `shotId`, curve, bean, or timestamps (default limit=50, max 200; omit or pass 50..200 and avoid repeating calls).",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "shotId": {"type": "string", "description": "Optional exact shotId filter."},
                    "curveId": {"type": "string"},
                    "beanId": {"type": "string"},
                    "beanQuery": {"type": "string"},
                    "offset": {"type": "integer", "description": "Pagination offset (default 0)."},
                    "limit": {"type": "integer", "description": "Page size (1..200, default 50)."},
                    "sinceMs": {"type": "integer"},
                    "untilMs": {"type": "integer"},
                    "updatedSinceMs": {"type": "integer"}
                  }
                }
                """#)
            )

        case .extractionSamples:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Read raw 12-column in-shot (0x80) telemetry samples and `physicsDiagnostics` for `shotId` (default limit=500, 1..500). Prefer `shot_review_dossier` first for single-shot review; check `extraction_history` for authoritative completion status/stopReason.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "shotId": {"type": "string", "description": "Saved extraction shot ID."},
                    "offset": {"type": "integer", "description": "Row offset (default 0)."},
                    "limit": {"type": "integer", "description": "Rows per page (1..500, default 500)."}
                  },
                  "required": ["shotId"]
                }
                """#)
            )

        case .shotReviewDossier:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Primary single-call bundle for deep single-shot review (`shotId`). Returns authoritative `shot` metadata (status, stopReason, curveId, curveName, slotLabel, duration, finalWeightGrams, notes, stageMarkers), `physicsDiagnostics`, `consistencyReport`, linked `curveRecipe`, linked `beanDetail`, compact milestone-preserving `telemetry` (30..300 points, default 180), `machineContext`, and `shotVideo` (`hasVideo`, `timelineCalibrated`, `#1..#9` `keyframeTimestampsSeconds`). Call FIRST for single-shot review.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "shotId": {"type": "string", "description": "Saved extraction shot ID."},
                    "includeTelemetry": {"type": "boolean", "description": "Include compact milestone-preserving telemetry (default true)."},
                    "maxTelemetryPoints": {"type": "integer", "description": "Compact telemetry sample budget (30..300, default 180)."}
                  },
                  "required": ["shotId"]
                }
                """#)
            )

        case .proposeCustomCurve:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Stage a custom curve draft (`create`, `replace`, `copy_from_factory`, `transcribe_screenshot`; optional category 深烘/中烘/浅烘/超萃) for editor confirmation. Supports schema 1-3 and schema 4 (`advancedProfile`, 1..20 stages). `copy_from_factory` accepts `factory-v3-*` and `adv-preset-*`. Never downgrade an existing schema 4 curve on `replace` (use `propose_curve_meta` to rename/recategorize). Never saves directly.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "operation": {"type": "string", "enum": ["create", "replace", "copy_from_factory", "transcribe_screenshot"]},
                    "targetId": {"type": "string", "description": "Existing `draft-<uuid>` ID for `replace`."},
                    "sourceId": {"type": "string", "description": "Source ID (`factory-v3-001`..`factory-v3-100` or `adv-preset-*`) for `copy_from_factory`."},
                    "curve": {"type": "object", "description": "Curve JSON without `id` (schema 1-3 or schema 4 with `advancedProfile`)."},
                    "transcription": {"type": "object"}
                  },
                  "required": ["operation"]
                }
                """#)
            )

        case .proposeBeanEntry:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Stage a bean batch or metadata draft (`create_bean_batch`, `add_batch_to_bean`, `edit_bean_batch`, `update_bean_flavor`) for editor confirmation. `defaultCurveId` accepts `draft-*`, `adv-preset-*`, `factory-v3-*`, `seq-*`, `seq-preset-*`, or `null`. Pass `null` in `edit_bean_batch` to clear optional fields. Never saves directly.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "operation": {"type": "string", "enum": ["create_bean_batch", "add_batch_to_bean", "edit_bean_batch", "update_bean_flavor"]},
                    "beanId": {"type": "string"},
                    "batchId": {"type": "string"},
                    "beanName": {"type": "string"},
                    "initialGrams": {"type": "number"},
                    "flavorNotes": {"type": "string"},
                    "purchasedOn": {"type": "string"},
                    "roastedOn": {"type": "string"},
                    "openedOn": {"type": "string"},
                    "roaster": {"type": "string"},
                    "country": {"type": "string"},
                    "region": {"type": "string"},
                    "farm": {"type": "string"},
                    "process": {"type": "string"},
                    "variety": {"type": "string"},
                    "altitude": {"type": "string"},
                    "roastLevel": {"type": "string"},
                    "agtron": {"type": "integer"},
                    "restDays": {"type": "integer"},
                    "peakDays": {"type": "integer"},
                    "brewStyle": {"type": "string"},
                    "defaultDoseGrams": {"type": "number"},
                    "lastGrind": {"type": "string"},
                    "rating": {"type": "integer"},
                    "brewNotes": {"type": "string"},
                    "lotCode": {"type": "string"},
                    "priceYuan": {"type": "number"},
                    "priceCents": {"type": "integer"},
                    "currency": {"type": "string"},
                    "storageStatus": {"type": "string"},
                    "remark": {"type": "string"},
                    "defaultCurveId": {"type": "string", "description": "Bindable curve/sequence ID (`draft-*`, `adv-preset-*`, `factory-v3-*`, `seq-*`, `seq-preset-*`), or `null`."}
                  },
                  "required": ["operation"]
                }
                """#)
            )

        case .proposeBeanStockAdjust:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Propose stock correction (`set_remaining` or `delta` grams) for 1..10 bean batches seen in this turn (card confirmation with inline Undo).",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "batchId": {"type": "string"},
                    "mode": {"type": "string", "enum": ["set_remaining", "delta"]},
                    "targetGrams": {"type": "number"},
                    "deltaGrams": {"type": "number"},
                    "reason": {"type": "string"},
                    "markDone": {"type": "boolean"},
                    "items": {
                      "type": "array",
                      "items": {
                        "type": "object",
                        "properties": {
                          "batchId": {"type": "string"},
                          "mode": {"type": "string", "enum": ["set_remaining", "delta"]},
                          "targetGrams": {"type": "number"},
                          "deltaGrams": {"type": "number"},
                          "reason": {"type": "string"},
                          "markDone": {"type": "boolean"}
                        },
                        "required": ["batchId", "mode", "reason"]
                      }
                    }
                  }
                }
                """#)
            )

        case .proposeBeanLifecycle:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Propose bean lifecycle (`mark_done`, `restore`, `delete` for 1..20 `batchIds`) or default bean updates (`set_default_bean`, `clear_default_bean`) with user confirmation and Undo.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "operation": {"type": "string", "enum": ["mark_done", "restore", "delete", "set_default_bean", "clear_default_bean"]},
                    "batchIds": {"type": "array", "items": {"type": "string"}},
                    "zeroRemaining": {"type": "boolean"},
                    "reason": {"type": "string"},
                    "beanId": {"type": "string"},
                    "batchId": {"type": "string"},
                    "doseGrams": {"type": "number"}
                  },
                  "required": ["operation"]
                }
                """#)
            )

        case .proposeBeanPreparation:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Propose setting (`prepare`) or clearing (`clear`) next-cup prepared bean dose (deducts on brew). Card confirmation with Undo.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "operation": {"type": "string", "enum": ["prepare", "clear"]},
                    "batchId": {"type": "string"},
                    "doseGrams": {"type": "number"}
                  },
                  "required": ["operation"]
                }
                """#)
            )

        case .proposeCurveSequence:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Stage a multi-stage curve sequence draft (`create`, `replace`, `copy_from_preset`) for editor confirmation. Schema 4 / `adv-preset-*` curves cannot be used in sequences. Never saves directly.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "operation": {"type": "string", "enum": ["create", "replace", "copy_from_preset"]},
                    "targetId": {"type": "string"},
                    "sourceId": {"type": "string"},
                    "sequence": {"type": "object"}
                  },
                  "required": ["operation", "sequence"]
                }
                """#)
            )

        case .proposeBrewReview:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Stage a tasting review draft for a shot (`shotId`, `rating` 1/3/5, `grind` <= 160 single-line chars; `null` clears a field) for editor confirmation. Never saves directly.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "shotId": {"type": "string"},
                    "beanId": {"type": "string"},
                    "doseGrams": {"type": "number"},
                    "grind": {"type": "string"},
                    "curveExpectation": {"type": "string"},
                    "taste": {"type": "string"},
                    "nextAdjustment": {"type": "string"},
                    "rating": {"type": "integer"}
                  },
                  "required": ["shotId"]
                }
                """#)
            )

        case .proposeShotCleanup:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Propose deleting 1..10 non-active historical shots (`shotIds` or `shotId`) with optional bean refund (`revertBeans`, default true). Destructive confirmation with Undo.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "shotId": {"type": "string"},
                    "shotIds": {"type": "array", "items": {"type": "string"}},
                    "revertBeans": {"type": "boolean"}
                  }
                }
                """#)
            )

        case .proposeCurveMeta:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Propose renaming or changing category (深烘/中烘/浅烘/超萃, or `null`) of a custom `draft-*` curve (schema 1-4; preserves `advancedProfile`). Built-in `adv-preset-*` and `factory-v3-*` cannot be renamed. Card confirmation with Undo.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "curveId": {"type": "string"},
                    "name": {"type": "string"},
                    "category": {"type": "string"}
                  },
                  "required": ["curveId"]
                }
                """#)
            )

        case .proposeDeleteCurveOrSequence:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Propose soft-deleting a user custom curve (`draft-*`) or sequence (`seq-*`). Built-in `factory-v3-*`, `adv-preset-*`, and `seq-preset-*` cannot be deleted. Destructive confirmation with Undo.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "id": {"type": "string"}
                  },
                  "required": ["id"]
                }
                """#)
            )

        case .proposePresetSlot:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Propose binding/clearing Home preset slot (`A`..`D` or `1`..`4`; `curveId: null` clears). Accepts seen `draft-*`, `adv-preset-*`, `factory-v3-*`, `seq-*`, or `seq-preset-*`. Card confirmation with Undo.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "slot": {"type": "string", "description": "Home preset slot A, B, C, or D (or 1..4)."},
                    "curveId": {"type": "string", "description": "Seen curve (`draft-*`, `adv-preset-*`, `factory-v3-*`) or sequence (`seq-*`, `seq-preset-*`) ID, or null to clear."}
                  },
                  "required": ["slot", "curveId"]
                }
                """#)
            )

        case .webSearch:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Search public web information via DeepSeek Official web search (public HTTP/HTTPS links only).",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "query": {"type": "string", "description": "Search query (<= 512 chars)."},
                    "maxResults": {"type": "integer", "description": "Maximum results (1..10)."}
                  },
                  "required": ["query"]
                }
                """#)
            )
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
