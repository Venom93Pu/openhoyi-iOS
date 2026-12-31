import Foundation
import HoyiData
import HoyiProtocol
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// Exhaustive closed-set tool names exposed by `HoyiAI`.
/// - 15 strictly local zero-write / zero-control tools shared across ALL four native protocols.
/// - 1 conditional `web_search` tool declared and callable ONLY on `.deepseekOfficial`.
public enum AiToolName: String, CaseIterable, Equatable, Hashable, Sendable {
    // 10 local read-only query tools
    case currentStatus = "current_status"
    case machineContext = "machine_context"
    case curves = "curves"
    case customCurveDocument = "custom_curve_document"
    case beanInventory = "bean_inventory"
    case beanDetail = "bean_detail"
    case curveSequences = "curve_sequences"
    case curveSequenceDocument = "curve_sequence_document"
    case extractionHistory = "extraction_history"
    case extractionSamples = "extraction_samples"

    // 1 local display-only recommendation card selector (writes: false)
    case presentCurveCards = "present_curve_cards"

    // 4 local anti-ABA draft proposal tools (all return awaiting_editor / saved: false)
    case proposeCustomCurve = "propose_custom_curve"
    case proposeBeanEntry = "propose_bean_entry"
    case proposeCurveSequence = "propose_curve_sequence"
    case proposeBrewReview = "propose_brew_review"

    // 1 DeepSeek Official-only web search tool
    case webSearch = "web_search"

    /// Exact 15 local tools shared across all four native wire protocols.
    public static let localToolNames: [AiToolName] = [
        .currentStatus,
        .machineContext,
        .curves,
        .customCurveDocument,
        .presentCurveCards,
        .beanInventory,
        .beanDetail,
        .curveSequences,
        .curveSequenceDocument,
        .extractionHistory,
        .extractionSamples,
        .proposeCustomCurve,
        .proposeBeanEntry,
        .proposeCurveSequence,
        .proposeBrewReview,
    ]

    /// Exact 16 tools available on `deepseekOfficial` (15 local + `web_search`).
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

/// Capability-gated registry and zero-write dispatcher for the 15 local tools and DeepSeek-only
/// `web_search` tool (16 total).
///
/// Hard guarantees:
/// - `deepseekOfficial` declares exact **16** tools (`supportsWebSearch == true`).
/// - `openAICompatible`, `anthropicNative`, and `geminiNative` declare exact **15** local tools
///   (omitting `web_search`), and direct invocation of `web_search` returns `unavailable`.
/// - Zero BLE control tools, zero direct disk-write tools.
/// - All 4 proposal tools validate via `HoyiData/DomainBridge/` and return `{"status":"awaiting_editor","saved":false}`.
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

    public let dataSource: any AiReadOnlyDataSource
    public let proposals: AiProposalSessionCoordinators
    public let curveCardCollector: AiCurveCardCollector
    private let webSearchClient: (any AiWebSearchPerforming)?
    private let localSearchCounter = TurnSearchCounter()

    public init(
        dataSource: any AiReadOnlyDataSource,
        proposals: AiProposalSessionCoordinators = AiProposalSessionCoordinators(),
        curveCardCollector: AiCurveCardCollector = AiCurveCardCollector(),
        webSearchClient: (any AiWebSearchPerforming)? = nil
    ) {
        self.dataSource = dataSource
        self.proposals = proposals
        self.curveCardCollector = curveCardCollector
        self.webSearchClient = webSearchClient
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
            return makeResult(
                call: call,
                json: DomainReadOnlyQuery.machineContext(snap, capturedAtEpochMs: capturedAtMs)
            )

        case .curves:
            return await executeCurves(call: call, capturedAtMs: capturedAtMs)

        case .customCurveDocument:
            guard let args = parseObject(call.argumentsJSON),
                  Set(args.keys) == Set(["id"]),
                  let id = args["id"] as? String else {
                return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
            }
            let json = await AiCurveDetail.read(id: id, dataSource: dataSource)
            return makeResult(call: call, json: json)

        case .presentCurveCards:
            let json = await curveCardCollector.present(argumentsJSON: call.argumentsJSON) { curveId in
                let liveRows = await dataSource.curveSummaries()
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
                capturedAtEpochMs: capturedAtMs
            )
            return makeResult(call: call, json: json)

        case .curveSequences:
            return await executeCurveSequences(call: call, capturedAtMs: capturedAtMs)

        case .curveSequenceDocument:
            guard let args = parseObject(call.argumentsJSON),
                  Set(args.keys) == Set(["id"]),
                  let id = args["id"] as? String else {
                return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
            }
            let doc = await dataSource.curveSequenceDocument(id: id)
            return makeResult(call: call, json: DomainReadOnlyQuery.sequenceDocument(id: id, document: doc))

        case .extractionHistory:
            return await executeExtractionHistory(call: call, scope: context.scope, capturedAtMs: capturedAtMs)

        case .extractionSamples:
            return await executeExtractionSamples(call: call, scope: context.scope)

        case .proposeCustomCurve:
            return await executeProposeCustomCurve(call: call, context: context)

        case .proposeBeanEntry:
            return await executeProposeBeanEntry(call: call, context: context)

        case .proposeCurveSequence:
            return await executeProposeCurveSequence(call: call, context: context)

        case .proposeBrewReview:
            return await executeProposeBrewReview(call: call, context: context)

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

        let rows = await dataSource.curveSummaries()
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
            capturedAtEpochMs: capturedAtMs
        )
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
        return makeResult(call: call, json: json)
    }

    private func executeExtractionHistory(
        call: AiToolCall,
        scope: AiReadOnlyToolScope,
        capturedAtMs: Int64
    ) async -> AiToolResult {
        let allowed: Set<String> = ["curveId", "beanId", "beanQuery", "offset", "limit", "sinceMs", "updatedSinceMs"]
        guard let args = parseObject(call.argumentsJSON),
              Set(args.keys).isSubset(of: allowed),
              let curveId = parseNullableString(args["curveId"]),
              let beanId = parseNullableString(args["beanId"]),
              let beanQuery = parseNullableString(args["beanQuery"]),
              let offset = parseOptionalInt(args["offset"], default: 0),
              let limit = parseOptionalInt(args["limit"], default: DomainReadOnlyQuery.extractionHistoryDefaultLimit),
              let sinceMs = parseNullableInt64(args["sinceMs"]),
              let updatedSinceMs = parseNullableInt64(args["updatedSinceMs"]) else {
            return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
        }

        let entries = await dataSource.extractionHistoryEntries()
        let displayNames = await dataSource.beanDisplayNames()
        let curveNames = await dataSource.curveDisplayNames()
        let physicsByShotId = await buildPhysicsDiagnosticsMap(
            entries: entries,
            curveId: curveId,
            beanId: beanId,
            beanQuery: beanQuery,
            beanDisplayNames: displayNames,
            sinceMs: sinceMs,
            updatedSinceMs: updatedSinceMs,
            selectedHistoryId: scope.selectedHistoryId,
            offset: offset,
            limit: limit
        )
        let json = DomainReadOnlyQuery.extractionHistory(
            entries: entries,
            curveId: curveId,
            beanId: beanId,
            beanQuery: beanQuery,
            offset: offset,
            limit: limit,
            maxLimit: DomainReadOnlyQuery.extractionHistoryMaxLimit,
            beanDisplayNames: displayNames,
            curveDisplayNames: curveNames,
            physicsDiagnosticsByShotId: physicsByShotId,
            sinceMs: sinceMs,
            updatedSinceMs: updatedSinceMs,
            selectedHistoryId: scope.selectedHistoryId,
            capturedAtEpochMs: capturedAtMs
        )
        return makeResult(call: call, json: json)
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
            return makeResult(call: call, json: DomainReadOnlyQuery.invalidArgumentsJSON(), isError: true)
        }

        let allObservations = await dataSource.extractionHistoryEntries().map(\.observation)
        let matchedCurveId = allObservations.first(where: { $0.id == shotId })?.curveId
        let curveRef = await resolvePhysicsCurveReference(curveId: matchedCurveId)

        let json = await ExtractionSamplesProjection.readAsync(
            shotId: shotId,
            offset: offset,
            limit: limit,
            observations: { allObservations },
            loadSamples: { id in try await dataSource.loadExtractionSamples(shotId: id) },
            selectedHistoryId: scope.selectedHistoryId,
            authorizedShotId: scope.authorizedShotId,
            curve: curveRef
        )
        return makeResult(call: call, json: json)
    }

    private func resolvePhysicsCurveReference(curveId: String?) async -> ShotPhysicsCurveReference? {
        guard let curveId, !curveId.isEmpty else { return nil }
        if let factory = await dataSource.factoryCurve(id: curveId) {
            return ShotPhysicsCurveReference(factoryCurve: factory)
        }
        if let custom = await dataSource.customCurveDocument(id: curveId) {
            return ShotPhysicsCurveReference(customDocument: custom)
        }
        return nil
    }

    private func buildPhysicsDiagnosticsMap(
        entries: [BrewJournalEntry],
        curveId: String?,
        beanId: String?,
        beanQuery: String?,
        beanDisplayNames: [String: String],
        sinceMs: Int64?,
        updatedSinceMs: Int64?,
        selectedHistoryId: String?,
        offset: Int,
        limit: Int
    ) async -> [String: ShotPhysicsSummary] {
        let query = beanQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let scoped = selectedHistoryId.map { target in entries.filter { $0.observation.id == target } } ?? entries
        let matching = scoped.filter { entry in
            let obs = entry.observation
            let notes = entry.notes
            let effectiveName = notes.beanId.flatMap { id in
                let d = beanDisplayNames[id]
                return (d?.isEmpty == false) ? d : nil
            } ?? notes.beanName
            let obsTs = obs.endedAtMs ?? obs.startedAtMs
            let effectiveUpdatedTs = max(obsTs, notes.notesUpdatedAtMs ?? 0)
            return (curveId == nil || obs.curveId == curveId)
                && (beanId == nil || notes.beanId == beanId)
                && (sinceMs == nil || obs.startedAtMs >= sinceMs!)
                && (updatedSinceMs == nil || effectiveUpdatedTs >= updatedSinceMs!)
                && (query.isEmpty
                    || effectiveName?.localizedCaseInsensitiveContains(query) == true
                    || notes.beanName?.localizedCaseInsensitiveContains(query) == true)
        }
        let clampedOffset = min(max(offset, 0), 500)
        let clampedLimit = min(max(limit, 1), DomainReadOnlyQuery.extractionHistoryMaxLimit)
        let pageEntries = Array(matching.dropFirst(clampedOffset).prefix(clampedLimit))
        guard !pageEntries.isEmpty else { return [:] }

        var curveCache: [String: ShotPhysicsCurveReference?] = [:]
        var result: [String: ShotPhysicsSummary] = [:]
        for entry in pageEntries {
            let shotId = entry.observation.id
            guard let samples = try? await dataSource.loadExtractionSamples(shotId: shotId),
                  !samples.isEmpty else {
                continue
            }
            let cId = entry.observation.curveId
            let curveRef: ShotPhysicsCurveReference?
            if let cached = curveCache[cId] {
                curveRef = cached
            } else {
                let resolved = await resolvePhysicsCurveReference(curveId: cId)
                curveCache[cId] = resolved
                curveRef = resolved
            }
            result[shotId] = ShotPhysicsDiagnostics.analyze(points: samples, curve: curveRef).summary
        }
        return result
    }

    // MARK: - 4 Anti-ABA Draft Proposal Executors (Zero Direct Writes)

    private func executeProposeCustomCurve(
        call: AiToolCall,
        context: AiToolExecutionContext
    ) async -> AiToolResult {
        guard await proposals.canAcceptCurveProposal() else {
            return makeResult(call: call, json: DomainProposalStatus.requiresCancel.jsonString)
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
            let proposal = try await dataSource.validateCurveProposal(
                argumentsJSON: call.argumentsJSON,
                availableImageIds: context.scope.availableImageIds
            )
            guard await proposals.canAcceptCurveProposal() else {
                return makeResult(call: call, json: DomainProposalStatus.requiresCancel.jsonString)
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
                return makeResult(call: call, json: DomainProposalStatus.requiresCancel.jsonString)
            }
            return makeResult(call: call, json: DomainProposalStatus.awaitingEditor.jsonString)
        } catch let error as DomainProposalValidationError {
            return makeResult(call: call, json: Self.mapProposalError(error), isError: true)
        } catch {
            return makeResult(call: call, json: DomainProposalStatus.unavailable.jsonString, isError: true)
        }
    }

    private func executeProposeBeanEntry(
        call: AiToolCall,
        context: AiToolExecutionContext
    ) async -> AiToolResult {
        guard await proposals.canAcceptActionProposal(domain: .bean) else {
            return makeResult(call: call, json: DomainProposalStatus.requiresCancel.jsonString)
        }
        do {
            let proposal = try await dataSource.validateBeanProposal(argumentsJSON: call.argumentsJSON)
            let card = try DomainActionCard.bean(proposal)
            guard await proposals.canAcceptActionProposal(domain: .bean) else {
                return makeResult(call: call, json: DomainProposalStatus.requiresCancel.jsonString)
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
                return makeResult(call: call, json: DomainProposalStatus.requiresCancel.jsonString)
            }
            return makeResult(call: call, json: DomainProposalStatus.awaitingEditor.jsonString)
        } catch let error as DomainProposalValidationError {
            return makeResult(call: call, json: Self.mapProposalError(error), isError: true)
        } catch {
            return makeResult(call: call, json: DomainProposalStatus.unavailable.jsonString, isError: true)
        }
    }

    private func executeProposeCurveSequence(
        call: AiToolCall,
        context: AiToolExecutionContext
    ) async -> AiToolResult {
        guard await proposals.canAcceptActionProposal(domain: .sequence) else {
            return makeResult(call: call, json: DomainProposalStatus.requiresCancel.jsonString)
        }
        do {
            let proposal = try await dataSource.validateSequenceProposal(argumentsJSON: call.argumentsJSON)
            let card = try DomainActionCard.sequence(proposal)
            guard await proposals.canAcceptActionProposal(domain: .sequence) else {
                return makeResult(call: call, json: DomainProposalStatus.requiresCancel.jsonString)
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
                return makeResult(call: call, json: DomainProposalStatus.requiresCancel.jsonString)
            }
            return makeResult(call: call, json: DomainProposalStatus.awaitingEditor.jsonString)
        } catch let error as DomainProposalValidationError {
            return makeResult(call: call, json: Self.mapProposalError(error), isError: true)
        } catch {
            return makeResult(call: call, json: DomainProposalStatus.unavailable.jsonString, isError: true)
        }
    }

    private func executeProposeBrewReview(
        call: AiToolCall,
        context: AiToolExecutionContext
    ) async -> AiToolResult {
        guard await proposals.canAcceptActionProposal(domain: .brewReview) else {
            return makeResult(call: call, json: DomainProposalStatus.requiresCancel.jsonString)
        }
        do {
            let proposal = try await dataSource.validateBrewReviewProposal(
                argumentsJSON: call.argumentsJSON,
                selectedHistoryId: context.scope.selectedHistoryId
            )
            let card = try DomainActionCard.brewReview(proposal)
            guard await proposals.canAcceptActionProposal(domain: .brewReview) else {
                return makeResult(call: call, json: DomainProposalStatus.requiresCancel.jsonString)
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
                return makeResult(call: call, json: DomainProposalStatus.requiresCancel.jsonString)
            }
            return makeResult(call: call, json: DomainProposalStatus.awaitingEditor.jsonString)
        } catch let error as DomainProposalValidationError {
            return makeResult(call: call, json: Self.mapProposalError(error), isError: true)
        } catch {
            return makeResult(call: call, json: DomainProposalStatus.unavailable.jsonString, isError: true)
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
        case .unavailable:
            return DomainProposalStatus.unavailable.jsonString
        case .payloadTooLarge, .duplicateKey, .invalidArguments, .staleRevision,
             .baselineMismatch, .draftExpired, .targetInUse:
            return DomainProposalStatus.invalidArguments.jsonString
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

    private static func serializeObject(_ obj: [String: Any]) -> String {
        AiWireJSON.encodeCanonicalArgumentsObject(obj) ?? DomainReadOnlyQuery.unavailableJSON()
    }

    // MARK: - Canonical JSON Schemas for All 16 Tools

    private static func declaration(for name: AiToolName) -> AiCanonicalToolDeclaration {
        switch name {
        case .currentStatus:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Read-only snapshot of live coffee machine and Bluetooth scale status, telemetry freshness, and active alarms. Never controls hardware.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"{"type":"object","properties":{}}"#)
            )

        case .machineContext:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Read-only snapshot of coffee machine settings, firmware version, weekly sleep schedule, and preset curve slots.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"{"type":"object","properties":{}}"#)
            )

        case .curves:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Search and list local custom curves and bundled factory curves (read-only, paged up to 10 items).",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "query": {"type": "string", "description": "Optional name or ID search filter (<= 100 chars)."},
                    "offset": {"type": "integer", "description": "Pagination offset (0..500)."},
                    "limit": {"type": "integer", "description": "Page size (1..10)."}
                  }
                }
                """#)
            )

        case .customCurveDocument:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Primary read-only tool to inspect full recipe parameters—including target brew temperature, target beverage weight/yield, and per-stage pressure/flow/water profile—for BOTH bundled factory curves (`factory-v3-001`..`factory-v3-100`, returning read-only `copyTemplate` + `sourceFingerprint`) AND local custom curves (`draft-*`, returning full schema-3 document).",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "id": {"type": "string", "description": "Curve ID (`factory-v3-001`..`factory-v3-100` for factory curves, or `draft-<uuid>` for custom curves)."}
                  },
                  "required": ["id"]
                }
                """#)
            )

        case .presentCurveCards:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Display up to 10 read-only curve recommendation cards from candidates returned by `curves` in this turn (`writes: false`). Pass an empty `cards` array to clear.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "cards": {
                      "type": "array",
                      "description": "Up to 10 curve cards verified from prior `curves` results.",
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
                description: "Search and list coffee bean batches, balances, specialty v3 metadata, freshness phase, cost, and current preparation dose (read-only).",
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
                description: "Read full untruncated specialty v3 archive details for a specific coffee bean batch by `batchId`.",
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

        case .curveSequences:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Search and list preset and user multi-stage curve sequences (auto-pour / custom-group), including channeling risk indicators.",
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
                description: "List saved extraction observations, tasting notes, and smoothed `physicsDiagnostics` summaries (authoritative status, stopReason, curveId, curveName, slot, slotLabel, duration, finalWeightGrams, bean/grind/taste notes, plus `firstDripSeconds`, `meanPuckResistance`, `resistanceSlopePerSec`, `transientChannelSpikeCount`, `machinePlusPuckRetentionMl`, `steadyStateTempDriftC`), optionally filtered by curve, bean, or timestamps. Returns up to 200 items per call (default limit=50, max 200; omit limit or pass 50..200 to avoid small-page loops).",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "curveId": {"type": "string"},
                    "beanId": {"type": "string"},
                    "beanQuery": {"type": "string"},
                    "offset": {"type": "integer", "description": "Pagination offset (default 0)."},
                    "limit": {"type": "integer", "description": "Page size (1..200, default 50; omit or pass 50..200 to fetch broad history in fewer calls)."},
                    "sinceMs": {"type": "integer"},
                    "updatedSinceMs": {"type": "integer"}
                  }
                }
                """#)
            )

        case .extractionSamples:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Read stored 12-column in-shot (0x80) time-series telemetry samples and smoothed `physicsDiagnostics` summary for a saved extraction shot (`shotId`). Returns up to 500 rows per call (default limit=500; omit limit or pass 500 to read a full shot in one call instead of small pages). Check `extraction_history` for authoritative completion `status`, `stopReason`, `curveId`, and `slotLabel`.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "shotId": {"type": "string", "description": "Saved extraction shot ID."},
                    "offset": {"type": "integer", "description": "Row offset into stored telemetry samples (default 0)."},
                    "limit": {"type": "integer", "description": "Rows per page (1..500, default 500; omit or pass 500 to fetch a full shot in 1 call)."}
                  },
                  "required": ["shotId"]
                }
                """#)
            )

        case .proposeCustomCurve:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Stage a validated custom curve draft (`create`, `replace`, `copy_from_factory`, or `transcribe_screenshot`) for user confirmation in the native editor. Never saves directly.",
                parametersJSONSchema: normalizeParametersJSONSchema(#"""
                {
                  "type": "object",
                  "properties": {
                    "operation": {"type": "string", "enum": ["create", "replace", "copy_from_factory", "transcribe_screenshot"]},
                    "targetId": {"type": "string"},
                    "sourceId": {"type": "string"},
                    "curve": {"type": "object"},
                    "transcription": {"type": "object"}
                  },
                  "required": ["operation"]
                }
                """#)
            )

        case .proposeBeanEntry:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Stage a validated bean batch or v3 metadata draft (`create_bean_batch`, `add_batch_to_bean`, `edit_bean_batch`, `update_bean_flavor`) for user confirmation in the native editor. Never saves directly.",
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
                    "rating": {"type": "integer"},
                    "brewNotes": {"type": "string"},
                    "lotCode": {"type": "string"},
                    "priceYuan": {"type": "number"},
                    "priceCents": {"type": "integer"},
                    "currency": {"type": "string"},
                    "storageStatus": {"type": "string"},
                    "remark": {"type": "string"},
                    "defaultCurveId": {"type": "string"}
                  },
                  "required": ["operation"]
                }
                """#)
            )

        case .proposeCurveSequence:
            return AiCanonicalToolDeclaration(
                name: name.rawValue,
                description: "Stage a validated multi-stage curve sequence draft (`create`, `replace`, `copy_from_preset`) for user confirmation in the native editor. Never saves directly.",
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
                description: "Stage a validated tasting review draft for an existing extraction shot (`shotId`, `rating` 1/3/5) for user confirmation in the native editor. Never saves directly.",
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
