import Foundation
import HoyiData
import HoyiProtocol
import HoyiSession

// MARK: - MCP Tool Descriptors, Annotations & Call Results

public struct McpToolAnnotations: Equatable, Sendable {
    public let readOnlyHint: Bool
    public let destructiveHint: Bool
    public let idempotentHint: Bool
    public let openWorldHint: Bool

    public init(
        readOnlyHint: Bool,
        destructiveHint: Bool = false,
        idempotentHint: Bool? = nil,
        openWorldHint: Bool = false
    ) {
        self.readOnlyHint = readOnlyHint
        self.destructiveHint = destructiveHint
        self.idempotentHint = idempotentHint ?? readOnlyHint
        self.openWorldHint = openWorldHint
    }

    public func toJSONValue() -> OpenMcpJSONValue {
        .object([
            "readOnlyHint": .bool(readOnlyHint),
            "destructiveHint": .bool(destructiveHint),
            "idempotentHint": .bool(idempotentHint),
            "openWorldHint": .bool(openWorldHint),
        ])
    }
}

public struct McpCallContext: Equatable, Sendable {
    public let clientId: String
    public let clientName: String
    public let grantedScopes: Set<OpenMcpScope>

    public init(clientId: String, clientName: String, grantedScopes: Set<OpenMcpScope>) {
        self.clientId = clientId
        self.clientName = clientName
        self.grantedScopes = grantedScopes
    }
}

public struct McpToolResult: Equatable, Sendable {
    public let contentText: String
    public let isError: Bool

    public init(contentText: String, isError: Bool = false) {
        self.contentText = contentText
        self.isError = isError
    }
}

public struct McpToolDescriptor: Equatable, Sendable {
    public let name: String
    public let title: String
    public let description: String
    public let requiredScope: OpenMcpScope
    public let isMutating: Bool
    public let inputSchema: OpenMcpJSONValue
    public let annotations: McpToolAnnotations

    public func toJSONValue() -> OpenMcpJSONValue {
        .object([
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": annotations.toJSONValue(),
        ])
    }
}

public enum OpenMcpToolRegistryError: Error, Equatable, Sendable {
    case unknownTool(String)
    case forbidden(tool: String, requiredScope: OpenMcpScope)
    case writesPaused
    case invalidArguments(String)
}

// MARK: - Concise JSON Schema Builder

private enum McpSchema {
    static func object(
        required: [String] = [],
        additionalProperties: Bool = false,
        properties: [String: OpenMcpJSONValue] = [:]
    ) -> OpenMcpJSONValue {
        var obj: [String: OpenMcpJSONValue] = [
            "type": .string("object"),
            "properties": .object(properties),
            "additionalProperties": .bool(additionalProperties),
        ]
        if !required.isEmpty {
            obj["required"] = .array(required.map(OpenMcpJSONValue.string))
        }
        return .object(obj)
    }

    static func string(_ description: String, enumValues: [String]? = nil, maxLength: Int? = nil) -> OpenMcpJSONValue {
        var obj: [String: OpenMcpJSONValue] = [
            "type": .string("string"),
            "description": .string(description),
        ]
        if let enumValues, !enumValues.isEmpty {
            obj["enum"] = .array(enumValues.map(OpenMcpJSONValue.string))
        }
        if let maxLength {
            obj["maxLength"] = .int(Int64(maxLength))
        }
        return .object(obj)
    }

    static func nullableString(_ description: String, enumValues: [String]? = nil, maxLength: Int? = nil) -> OpenMcpJSONValue {
        var obj: [String: OpenMcpJSONValue] = [
            "type": .array([.string("string"), .string("null")]),
            "description": .string(description),
        ]
        if let enumValues, !enumValues.isEmpty {
            obj["enum"] = .array(enumValues.map(OpenMcpJSONValue.string))
        }
        if let maxLength {
            obj["maxLength"] = .int(Int64(maxLength))
        }
        return .object(obj)
    }

    static func integer(_ description: String, minimum: Int64? = nil, maximum: Int64? = nil) -> OpenMcpJSONValue {
        var obj: [String: OpenMcpJSONValue] = [
            "type": .string("integer"),
            "description": .string(description),
        ]
        if let minimum { obj["minimum"] = .int(minimum) }
        if let maximum { obj["maximum"] = .int(maximum) }
        return .object(obj)
    }

    static func nullableInteger(_ description: String, enumValues: [Int64]? = nil) -> OpenMcpJSONValue {
        var obj: [String: OpenMcpJSONValue] = [
            "type": .array([.string("integer"), .string("null")]),
            "description": .string(description),
        ]
        if let enumValues, !enumValues.isEmpty {
            obj["enum"] = .array(enumValues.map(OpenMcpJSONValue.int))
        }
        return .object(obj)
    }

    static func number(_ description: String, minimum: Double? = nil, maximum: Double? = nil) -> OpenMcpJSONValue {
        var obj: [String: OpenMcpJSONValue] = [
            "type": .string("number"),
            "description": .string(description),
        ]
        if let minimum { obj["minimum"] = .double(minimum) }
        if let maximum { obj["maximum"] = .double(maximum) }
        return .object(obj)
    }

    static func nullableNumber(_ description: String, minimum: Double? = nil, maximum: Double? = nil) -> OpenMcpJSONValue {
        var obj: [String: OpenMcpJSONValue] = [
            "type": .array([.string("number"), .string("null")]),
            "description": .string(description),
        ]
        if let minimum { obj["minimum"] = .double(minimum) }
        if let maximum { obj["maximum"] = .double(maximum) }
        return .object(obj)
    }

    static func boolean(_ description: String) -> OpenMcpJSONValue {
        .object([
            "type": .string("boolean"),
            "description": .string(description),
        ])
    }

    static func rawObject(_ description: String) -> OpenMcpJSONValue {
        .object([
            "type": .string("object"),
            "description": .string(description),
        ])
    }
}

// MARK: - OpenMcpToolRegistry Actor (All 28 Tools)

/// Complete 28-tool Open MCP registry reusing `HoyiData/DomainBridge/` with zero duplication:
/// - 13 `read` tools
/// - 5 `propose` tools (4 queued into `OpenMcpProposalInbox` with `saved: false`, + `get_proposal_status`)
/// - 8 direct `write:*` tools (`write:notes`, `write:beans` including `set_default_bean` & `delete_bean_batch`, `write:curves`)
/// - 2 gated `control:*` tools (`disconnect_device`, `sleep_coffee_machine`)
///
/// Tracks `inFlightWriteCount` and enforces `acceptingWrites` for backup export/restore and background drain.
public actor OpenMcpToolRegistry {
    public typealias BusinessEventEmitter = @Sendable (String, String?, String?, OpenMcpJSONValue) async -> Void
    public typealias ChangeCallback = @Sendable () async -> Void
    public typealias DataMutatedCallback = @Sendable (String) async -> Void

    private var bridge: any HoyiNetworkDeviceBridge
    private var beanInventory: BeanInventoryStore
    private var beanMetadata: BeanMetadataStore
    private var beanPreparation: BeanPreparationStore
    private var defaultBeanPreference: DefaultBeanPreferenceStore?
    private var coffeeHubLabRoastCache: CoffeeHubLabRoastCacheStore?
    private var shotHistory: ShotHistoryStore
    private var brewJournal: BrewJournalStore
    private var shotReviews: ShotReviewAttemptsStore
    private var customCurves: CustomCurveStore
    private var curveSequences: CurveSequenceStore
    private let factoryCatalog: BundledFactoryCurveCatalog
    private let eventLog: OpenEventLog
    private let proposalInbox: OpenMcpProposalInbox
    private let auditLog: OpenMcpAuditLog
    private let clock: @Sendable () -> Int64

    private var businessEventEmitter: BusinessEventEmitter?
    private var onInboxOrAuditChanged: ChangeCallback?
    private var onLocalDataMutated: DataMutatedCallback?

    public private(set) var acceptingWrites: Bool = true
    public private(set) var inFlightWriteCount: Int = 0
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []

    public let allToolDescriptors: [McpToolDescriptor]
    private let descriptorsByName: [String: McpToolDescriptor]

    public init(
        bridge: any HoyiNetworkDeviceBridge,
        beanInventory: BeanInventoryStore,
        beanMetadata: BeanMetadataStore,
        beanPreparation: BeanPreparationStore,
        shotHistory: ShotHistoryStore,
        brewJournal: BrewJournalStore,
        shotReviews: ShotReviewAttemptsStore,
        customCurves: CustomCurveStore,
        curveSequences: CurveSequenceStore,
        factoryCatalog: BundledFactoryCurveCatalog,
        eventLog: OpenEventLog,
        proposalInbox: OpenMcpProposalInbox,
        auditLog: OpenMcpAuditLog,
        defaultBeanPreference: DefaultBeanPreferenceStore? = nil,
        coffeeHubLabRoastCache: CoffeeHubLabRoastCacheStore? = nil,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs,
        onBusinessEvent: BusinessEventEmitter? = nil,
        onInboxOrAuditChanged: ChangeCallback? = nil,
        onLocalDataMutated: DataMutatedCallback? = nil
    ) {
        self.bridge = bridge
        self.beanInventory = beanInventory
        self.beanMetadata = beanMetadata
        self.beanPreparation = beanPreparation
        self.defaultBeanPreference = defaultBeanPreference
        self.coffeeHubLabRoastCache = coffeeHubLabRoastCache
        self.shotHistory = shotHistory
        self.brewJournal = brewJournal
        self.shotReviews = shotReviews
        self.customCurves = customCurves
        self.curveSequences = curveSequences
        self.factoryCatalog = factoryCatalog
        self.eventLog = eventLog
        self.proposalInbox = proposalInbox
        self.auditLog = auditLog
        self.clock = clock
        self.businessEventEmitter = onBusinessEvent
        self.onInboxOrAuditChanged = onInboxOrAuditChanged
        self.onLocalDataMutated = onLocalDataMutated

        let built = Self.buildAllToolDescriptors()
        self.allToolDescriptors = built
        self.descriptorsByName = Dictionary(uniqueKeysWithValues: built.map { ($0.name, $0) })
    }

    // MARK: - Wiring & Store Reload Hooks (Wave 3 Support)

    public func setBusinessEventEmitter(_ emitter: BusinessEventEmitter?) {
        self.businessEventEmitter = emitter
    }

    public func setOnInboxOrAuditChanged(_ callback: ChangeCallback?) {
        self.onInboxOrAuditChanged = callback
    }

    public func setOnLocalDataMutated(_ callback: DataMutatedCallback?) {
        self.onLocalDataMutated = callback
    }

    public func updateDeviceBridge(_ bridge: any HoyiNetworkDeviceBridge) {
        self.bridge = bridge
    }

    public func setCoffeeHubLabRoastCache(_ store: CoffeeHubLabRoastCacheStore?) {
        self.coffeeHubLabRoastCache = store
    }

    /// Rebinds domain store actors cleanly after a backup restore or sandbox reload.
    public func rebindStores(
        beanInventory: BeanInventoryStore,
        beanMetadata: BeanMetadataStore,
        beanPreparation: BeanPreparationStore,
        shotHistory: ShotHistoryStore,
        brewJournal: BrewJournalStore,
        shotReviews: ShotReviewAttemptsStore,
        customCurves: CustomCurveStore,
        curveSequences: CurveSequenceStore,
        defaultBeanPreference: DefaultBeanPreferenceStore? = nil,
        coffeeHubLabRoastCache: CoffeeHubLabRoastCacheStore? = nil
    ) {
        self.beanInventory = beanInventory
        self.beanMetadata = beanMetadata
        self.beanPreparation = beanPreparation
        self.shotHistory = shotHistory
        self.brewJournal = brewJournal
        self.shotReviews = shotReviews
        self.customCurves = customCurves
        self.curveSequences = curveSequences
        if let defaultBeanPreference {
            self.defaultBeanPreference = defaultBeanPreference
        }
        if let coffeeHubLabRoastCache {
            self.coffeeHubLabRoastCache = coffeeHubLabRoastCache
        }
    }

    // MARK: - Write-Pause Barrier & Drain

    public func setAcceptingWrites(_ accepting: Bool) {
        acceptingWrites = accepting
    }

    public func waitForInFlightWritesToDrain(timeoutMs: Int64 = 15_000) async -> Bool {
        if inFlightWriteCount == 0 {
            return true
        }
        let deadline = ContinuousClock.now + .milliseconds(max(1, timeoutMs))
        while inFlightWriteCount > 0 {
            let remaining = deadline - ContinuousClock.now
            if remaining <= .zero {
                return inFlightWriteCount == 0
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    // MARK: - Scope-Filtered Listing & Dispatch

    public func listTools(for scopes: Set<OpenMcpScope>) -> [McpToolDescriptor] {
        allToolDescriptors.filter { scopes.contains($0.requiredScope) }
    }

    public func descriptor(named name: String) -> McpToolDescriptor? {
        descriptorsByName[name]
    }

    /// Executes a tool call with secondary scope enforcement (`-32003 Forbidden` via `.forbidden`)
    /// and write-pause concurrency gating (`.writesPaused` -> HTTP `503`).
    public func callTool(
        name: String,
        arguments: OpenMcpJSONValue,
        context: McpCallContext
    ) async throws -> McpToolResult {
        guard let descriptor = descriptorsByName[name] else {
            throw OpenMcpToolRegistryError.unknownTool(name)
        }
        guard context.grantedScopes.contains(descriptor.requiredScope) else {
            throw OpenMcpToolRegistryError.forbidden(tool: name, requiredScope: descriptor.requiredScope)
        }

        if descriptor.isMutating {
            guard acceptingWrites else {
                throw OpenMcpToolRegistryError.writesPaused
            }
            inFlightWriteCount += 1
        }
        defer {
            if descriptor.isMutating {
                inFlightWriteCount = max(0, inFlightWriteCount - 1)
                if inFlightWriteCount == 0 && !drainWaiters.isEmpty {
                    let waiters = drainWaiters
                    drainWaiters.removeAll()
                    for w in waiters { w.resume() }
                }
            }
        }

        let argsDict = arguments.objectValue ?? [:]
        do {
            return try await dispatch(name: name, args: argsDict, context: context)
        } catch let err as OpenMcpToolRegistryError {
            throw err
        } catch let err as DomainProposalValidationError {
            return errorToolResult(status: "invalid_arguments", message: String(describing: err))
        } catch {
            return errorToolResult(status: "error", message: String(describing: error))
        }
    }

    // MARK: - Live Telemetry JSON Builder (openhoyi://telemetry/live)

    public func buildLiveTelemetryJSON(
        nowMonotonicMs: Int64? = nil,
        nowEpochMs: Int64? = nil,
        normalizedView: OpenMcpDeviceStateNormalizer.NormalizedView? = nil
    ) async -> String {
        let epoch = nowEpochMs ?? clock()
        guard let source = await bridge.readLiveTelemetrySourceSnapshot() else {
            return OpenMcpJSONValue.object([
                "status": .string("unavailable"),
                "timestampMs": .int(epoch),
            ]).encodeString()
        }
        return Self.buildLiveTelemetryJSON(
            source: source,
            nowMonotonicMs: nowMonotonicMs ?? source.nowMonotonicMs,
            nowEpochMs: epoch,
            normalizedView: normalizedView
        )
    }

    public static func buildLiveTelemetryJSON(
        source: McpLiveTelemetrySourceSnapshot,
        nowMonotonicMs: Int64,
        nowEpochMs: Int64,
        normalizedView: OpenMcpDeviceStateNormalizer.NormalizedView? = nil
    ) -> String {
        let view = normalizedView ?? OpenMcpDeviceStateNormalizer.normalizeStateless(
            source.asNormalizerInput(),
            nowMonotonicMs: nowMonotonicMs
        )
        let freshCoffee: HoyiMessage? = (source.coffeeState == .ready
            && TelemetryFreshness.isFresh(atMs: source.coffeeAtMs, nowMs: nowMonotonicMs))
            ? source.coffeeFrame
            : nil
        let freshScale: ScaleObservation? = (source.scaleState == .ready
            && TelemetryFreshness.isFresh(atMs: source.scaleObservation?.receivedAtMs, nowMs: nowMonotonicMs))
            ? source.scaleObservation
            : nil

        let settingsAvailable = BrewSettingsEvidence.isAvailable(
            ready: source.coffeeState == .ready,
            hasSettings: source.settings != nil,
            receivedAtMs: source.settingsAtMs,
            nowMs: nowMonotonicMs
        )
        let compTenths = settingsAvailable ? source.settings?.brewCompensationTenthsC : nil

        let extraction: ExtractionTelemetry?
        let idle: IdleTelemetry?
        switch freshCoffee {
        case .extraction(let e):
            extraction = e
            idle = nil
        case .idle(let i):
            extraction = nil
            idle = i
        default:
            extraction = nil
            idle = nil
        }

        let rawTempHundredths: Int? = extraction?.brewTemperatureHundredthsC ?? idle?.brewTemperatureHundredthsC
        let correctedTempC: Double? = rawTempHundredths.map { raw in
            Double(BrewTemperaturePolicy.correctedTemperatureOrRaw(rawHundredthsC: raw, compensationTenthsC: compTenths)) / 100.0
        }
        let observedMode: String = extraction != nil ? "extraction" : (idle != nil ? "idle" : "unknown")
        let pressureBar: Double? = extraction.map { Double($0.pressureTenthsBar) / 10.0 }
            ?? idle.map { Double($0.brewPressureTenthsBar) / 10.0 }

        var fields: [String: OpenMcpJSONValue] = [
            "status": .string("available"),
            "timestampMs": .int(nowEpochMs),
            "coffeeStatus": .string(view.coffee.status.wire),
            "coffeeState": .string(view.coffee.connectionState),
            "scaleStatus": .string(view.scale.status.wire),
            "scaleState": .string(view.scale.connectionState),
            "telemetryFresh": .bool(view.coffee.telemetryFresh),
            "telemetryAgeMs": view.coffee.telemetryAgeMs.map(OpenMcpJSONValue.int) ?? .null,
            "scaleFresh": .bool(view.scale.telemetryFresh),
            "scaleAgeMs": view.scale.telemetryAgeMs.map(OpenMcpJSONValue.int) ?? .null,
            "observedMode": .string(observedMode),
            "sleepState": .string(view.coffee.sleepState),
            "asleep": view.coffee.asleep.map(OpenMcpJSONValue.bool) ?? .null,
            "brewing": .bool(extraction != nil),
            "pressureBar": pressureBar.map(OpenMcpJSONValue.double) ?? .null,
            "machineFlowMlPerSecond": extraction.map { .double(Double($0.flowTenthsMlPerSecond) / 10.0) } ?? .null,
            "waterMl": extraction.map { .double(Double($0.totalWaterTenthsMl) / 10.0) } ?? .null,
            "temperatureC": correctedTempC.map(OpenMcpJSONValue.double) ?? .null,
            "temperatureCompensated": .bool(compTenths != nil),
            "steamTemperatureC": idle.map { .double(Double($0.steamTemperatureHundredthsC) / 100.0) } ?? .null,
            "machineElapsedSeconds": extraction.map { .int(Int64($0.elapsedSeconds)) } ?? .null,
            "scaleWeightGrams": freshScale.map { .double(Double($0.hundredthsGram) / 100.0) } ?? .null,
            "scaleFlowGramsPerSecond": freshScale?.hundredthsGramPerSecond.map { .double(Double($0) / 100.0) } ?? .null,
        ]
        for (k, v) in view.coffee.alarms.jsonFields() {
            fields[k] = v
        }
        return OpenMcpJSONValue.object(fields).encodeString()
    }

    // MARK: - Tool Dispatch (All 28 Tools)

    private func dispatch(
        name: String,
        args: [String: OpenMcpJSONValue],
        context: McpCallContext
    ) async throws -> McpToolResult {
        switch name {
        // ---- A. Device Status & Context ----
        case "get_current_status":
            let snap = await bridge.readStatusAndContextSnapshot()
            let base = DomainReadOnlyQuery.currentStatus(
                machine: snap.status,
                scale: snap.scale,
                capturedAtEpochMs: clock()
            )
            return McpToolResult(contentText: await enrichStatusWithAlarmsIfAvailable(base))

        case "get_machine_context":
            let snap = await bridge.readStatusAndContextSnapshot()
            let curveNames = await allCurveNameMap()
            let normalizedSlots: [DomainReadOnlyQuery.PresetSlotSummary] = snap.context.presetSlots.map { slot in
                guard let curveId = slot.curveId, !curveId.isEmpty else {
                    return slot
                }
                let effectiveKind = DomainProposalTextPolicy.isValidAdvancedPresetCurveId(curveId)
                    ? DomainReadOnlyQuery.presetSlotKind(for: curveId)
                    : slot.kind
                let trimmedName = slot.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedName: String?
                if let trimmedName, !trimmedName.isEmpty, trimmedName != curveId {
                    resolvedName = slot.name
                } else {
                    resolvedName = curveNames[curveId] ?? slot.name
                }
                return DomainReadOnlyQuery.PresetSlotSummary(
                    slot: slot.slot,
                    label: slot.label,
                    curveId: curveId,
                    name: resolvedName,
                    kind: effectiveKind
                )
            }
            let normalizedContext = DomainReadOnlyQuery.MachineContextSnapshot(
                serviceBound: snap.context.serviceBound,
                connectionStatus: snap.context.connectionStatus,
                connectionState: snap.context.connectionState,
                settings: snap.context.settings,
                settingsAgeMs: snap.context.settingsAgeMs,
                weeklySleep: snap.context.weeklySleep,
                sleepUnconfigured: snap.context.sleepUnconfigured,
                alarmBits: snap.context.alarmBits,
                presetSlots: normalizedSlots
            )
            let base = DomainReadOnlyQuery.machineContext(normalizedContext, capturedAtEpochMs: clock())
            return McpToolResult(contentText: await enrichContextWithAlarmsIfAvailable(base))

        // ---- B. Extraction History, Samples, Events & Reviews ----
        case "list_extraction_history":
            let curveId = try optString(args, "curveId")
            let beanId = try optString(args, "beanId")
            let beanQuery = try optString(args, "beanQuery")
            let sinceMs = try optInt64(args, "sinceMs")
            let updatedSinceMs = try optInt64(args, "updatedSinceMs")
            let offset = try optInt(args, "offset", default: 0)
            let limit = max(
                1,
                min(
                    try optInt(args, "limit", default: DomainReadOnlyQuery.extractionHistoryDefaultLimit),
                    DomainReadOnlyQuery.extractionHistoryMaxLimit
                )
            )
            let journalEntries = await brewJournal.entries()
            let historyEntries = await shotHistory.entries()
            let entries = BrewJournalStore.mergedWithShotHistory(
                journalEntries: journalEntries,
                historyEntries: historyEntries
            )
            let metaAll = await beanMetadata.all()
            let displayNames = metaAll.compactMapValues { $0.displayName.isEmpty ? nil : $0.displayName }
            var curveNames: [String: String] = [:]
            for curve in factoryCatalog.curves {
                curveNames[curve.id] = curve.name
            }
            for preset in AdvancedCurveCatalog.builtInDocuments() {
                curveNames[preset.id] = preset.name
            }
            let allCustomDocs = await customCurves.list()
            var customById: [String: CustomCurveDocument] = [:]
            for custom in allCustomDocs {
                curveNames[custom.id] = custom.name
                customById[custom.id] = custom
            }
            for seq in await curveSequences.list() + CurveSequenceCatalog.allPresets where curveNames[seq.id] == nil {
                curveNames[seq.id] = seq.name
            }
            let physicsByShotId = await computePhysicsDiagnosticsMap(
                entries: entries,
                curveId: curveId,
                beanId: beanId,
                beanQuery: beanQuery,
                beanDisplayNames: displayNames,
                sinceMs: sinceMs,
                updatedSinceMs: updatedSinceMs,
                offset: offset,
                limit: limit,
                customById: customById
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
                capturedAtEpochMs: clock()
            )
            return McpToolResult(contentText: json)

        case "get_extraction_samples":
            let shotId = try reqString(args, "shotId", hint: "Call list_extraction_history first to obtain a valid shotId.")
            let offset = try optInt(args, "offset", default: 0)
            let limit = try optInt(args, "limit", default: ExtractionSamplesProjection.maxLimit)
            let journal = self.brewJournal
            let history = self.shotHistory
            let mergedObservations = BrewJournalStore.mergedWithShotHistory(
                journalEntries: await journal.entries(),
                historyEntries: await history.entries()
            ).map(\.observation)
            let matchedCurveId = mergedObservations.first(where: { $0.id == shotId })?.curveId
            let curveRef = await resolvePhysicsCurveReference(curveId: matchedCurveId)
            let json = await ExtractionSamplesProjection.readAsync(
                shotId: shotId,
                offset: offset,
                limit: limit,
                observations: { mergedObservations },
                loadSamples: { id in try await history.loadSamples(id: id) },
                curve: curveRef
            )
            return McpToolResult(contentText: json)

        case "get_shot_ai_review":
            let shotId = try reqString(args, "shotId", hint: "Call list_extraction_history first to obtain a valid shotId.")
            guard ExtractionSamplesProjection.isValidShotId(shotId) else {
                return errorToolResult(status: "invalid_arguments", message: "Invalid shotId '\(shotId)'. Call list_extraction_history first.")
            }
            if let review = await shotReviews.read(shotId: shotId) {
                return McpToolResult(contentText: OpenMcpJSONValue.object([
                    "status": .string(review.status.rawValue.lowercased()),
                    "shotId": .string(shotId),
                    "text": review.text.map(OpenMcpJSONValue.string) ?? .null,
                ]).encodeString())
            } else {
                return McpToolResult(contentText: OpenMcpJSONValue.object([
                    "status": .string("not_found"),
                    "shotId": .string(shotId),
                ]).encodeString())
            }

        case "list_recent_events":
            let sinceSeq = max(0, try optInt64(args, "sinceSeq") ?? 0)
            let limit = max(1, min(try optInt(args, "limit", default: 30), 100))
            let events = await eventLog.since(afterSeq: sinceSeq, limit: limit)
            let latestSeq = await eventLog.latestSeq()
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "latestSeq": .int(latestSeq),
                "count": .int(Int64(events.count)),
                "events": .array(events.map { $0.toJSONValue() }),
            ]).encodeString())

        case "propose_brew_review":
            let rawArgs = unwrapProposalJSON(args)
            let inv = self.beanInventory
            let proposal = try await DomainActionProposalValidator.validateReview(
                argumentsJSON: rawArgs,
                journal: brewJournal,
                findBean: { id in await inv.batches().first(where: { $0.batch.bean.id == id })?.batch.bean }
            )
            let card = try DomainActionCard.brewReview(proposal)
            let summary = Self.buildReviewSummary(proposal.after)
            let entry = await proposalInbox.enqueue(
                domain: .brewReview,
                operation: "update_review",
                title: "Brew review: \(String(proposal.shotId.prefix(12)))",
                summary: summary,
                clientId: context.clientId,
                clientName: context.clientName,
                cardJSON: try card.encode()
            )
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .propose,
                toolName: "propose_brew_review",
                targetId: proposal.shotId,
                summary: entry.summary,
                outcome: "queued"
            )
            await onInboxOrAuditChanged?()
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("queued_for_review"),
                "saved": .bool(false),
                "proposalId": .string(entry.proposalId),
                "shotId": .string(proposal.shotId),
            ]).encodeString())

        case "update_brew_review":
            let rawArgs = unwrapProposalJSON(args)
            let inv = self.beanInventory
            let proposal = try await DomainActionProposalValidator.validateReview(
                argumentsJSON: rawArgs,
                journal: brewJournal,
                findBean: { id in await inv.batches().first(where: { $0.batch.bean.id == id })?.batch.bean }
            )
            let now = clock()
            try await brewJournal.editUserNotes(id: proposal.shotId, notes: proposal.after, nowMs: now)
            let summaryText = Self.buildReviewSummary(proposal.after)
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .writeNotes,
                toolName: "update_brew_review",
                targetId: proposal.shotId,
                summary: summaryText,
                outcome: "saved"
            )
            let evSummary: OpenMcpJSONValue = .object([
                "source": .string("mcp:\(context.clientName)"),
                "rating": proposal.after.rating.map { .int(Int64($0)) } ?? .null,
                "grind": .string(proposal.after.grind),
                "notesUpdatedAtMs": .int(now),
            ])
            await emitEvent(type: OpenMcpProtocol.eventShotUpdated, shotId: proposal.shotId, proposalId: nil, summary: evSummary)
            await onLocalDataMutated?("brew_journal")
            await onInboxOrAuditChanged?()
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("saved"),
                "shotId": .string(proposal.shotId),
                "notesUpdatedAtMs": .int(now),
            ]).encodeString())

        // ---- C. Bean Inventory & Batches ----
        case "list_beans":
            let query = try optString(args, "query") ?? ""
            let includeEmpty = try optBool(args, "includeEmpty", default: false)
            let storageStatus = try optString(args, "storageStatus")
            let offset = try optInt(args, "offset", default: 0)
            let limit = try optInt(args, "limit", default: 10)
            let batches = await beanInventory.batches()
            let beanMeta = await beanMetadata.all()
            let batchMeta = await beanMetadata.allBatches()
            let prep = await beanPreparation.current()
            let defaultBean = try? await defaultBeanPreference?.current()
            let curveNames = await allCurveNameMap()
            let coffeeHubCache = await coffeeHubLabRoastCache?.snapshot()
            let json = DomainReadOnlyQuery.beans(
                batches: batches,
                beanMetadata: beanMeta,
                batchMetadata: batchMeta,
                preparation: prep,
                query: query,
                includeEmpty: includeEmpty,
                storageStatus: storageStatus,
                offset: offset,
                limit: limit,
                curveNames: curveNames,
                defaultBean: defaultBean,
                capturedAtEpochMs: clock(),
                coffeeHubCache: coffeeHubCache
            )
            return McpToolResult(contentText: json)

        case "get_bean_detail":
            let batchId = try optString(args, "batchId") ?? optString(args, "id")
            guard let batchId else {
                return errorToolResult(status: "invalid_arguments", message: "Missing batchId. Call list_beans first to get an exact batchId.")
            }
            let batches = await beanInventory.batches()
            let beanMeta = await beanMetadata.all()
            let batchMeta = await beanMetadata.allBatches()
            let prep = await beanPreparation.current()
            let defaultBean = try? await defaultBeanPreference?.current()
            let curveNames = await allCurveNameMap()
            let coffeeHubCache = await coffeeHubLabRoastCache?.snapshot()
            let json = DomainReadOnlyQuery.beanDetail(
                batchId: batchId,
                batches: batches,
                beanMetadata: beanMeta,
                batchMetadata: batchMeta,
                preparation: prep,
                curveNames: curveNames,
                defaultBean: defaultBean,
                capturedAtEpochMs: clock(),
                coffeeHubCache: coffeeHubCache
            )
            return McpToolResult(contentText: json)

        case "list_bean_ledger":
            let batchId = try optString(args, "batchId")
            let offset = max(0, try optInt(args, "offset", default: 0))
            let limit = max(1, min(try optInt(args, "limit", default: 25), 100))
            let all = Array((await beanInventory.events()).reversed())
            let filtered = batchId == nil ? all : all.filter { $0.batchId == batchId }
            let slice = Array(filtered.dropFirst(offset).prefix(limit))
            let items: [OpenMcpJSONValue] = slice.map { ev in
                let kindName: String
                switch ev.kind {
                case .add: kindName = "ADD"
                case .consume: kindName = "CONSUME"
                case .adjust: kindName = "ADJUST"
                }
                return .object([
                    "eventId": .string(ev.eventId),
                    "batchId": .string(ev.batchId),
                    "kind": .string(kindName),
                    "deltaGrams": .double(Double(ev.deltaMg) / 1_000.0),
                    "balanceGrams": .double(Double(ev.balanceMg) / 1_000.0),
                    "reason": ev.reason.map(OpenMcpJSONValue.string) ?? .null,
                    "occurredAtEpochMs": ev.occurredAtEpochMs.map(OpenMcpJSONValue.int) ?? .null,
                ])
            }
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("available"),
                "total": .int(Int64(filtered.count)),
                "offset": .int(Int64(offset)),
                "truncated": .bool(offset + slice.count < filtered.count),
                "items": .array(items),
            ]).encodeString())

        case "propose_bean_entry":
            let proposal = try await validateBeanProposal(args)
            let card = try DomainActionCard.bean(proposal)
            let curveNames = await allCurveNameMap()
            let summary = Self.buildBeanSummary(proposal, curveNames: curveNames)
            let entry = await proposalInbox.enqueue(
                domain: .bean,
                operation: proposal.operation,
                title: "\(proposal.operation): \(proposal.beanName)",
                summary: summary,
                clientId: context.clientId,
                clientName: context.clientName,
                cardJSON: try card.encode()
            )
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .propose,
                toolName: "propose_bean_entry",
                targetId: proposal.batchId ?? proposal.beanId ?? proposal.beanName,
                summary: entry.summary,
                outcome: "queued"
            )
            await onInboxOrAuditChanged?()
            var resultObj: [String: OpenMcpJSONValue] = [
                "status": .string("queued_for_review"),
                "saved": .bool(false),
                "proposalId": .string(entry.proposalId),
                "operation": .string(proposal.operation),
            ]
            if proposal.operation != "update_bean_flavor" {
                let effectiveCurveId: String?
                if let explicit = proposal.defaultCurveId {
                    effectiveCurveId = explicit.isEmpty ? nil : explicit
                } else if proposal.operation == "add_batch_to_bean" {
                    let existing = await beanMetadata.defaultCurveIdOf(proposal.beanId)
                    effectiveCurveId = (existing?.isEmpty == false) ? existing : nil
                } else {
                    effectiveCurveId = nil
                }
                resultObj["defaultCurveId"] = effectiveCurveId.map(OpenMcpJSONValue.string) ?? .null
                resultObj["defaultCurveName"] = effectiveCurveId.flatMap { curveNames[$0] }.map(OpenMcpJSONValue.string) ?? .null
            }
            return McpToolResult(contentText: OpenMcpJSONValue.object(resultObj).encodeString())

        case "upsert_bean_batch":
            return try await handleUpsertBeanBatch(args: args, context: context)

        case "adjust_bean_stock":
            return try await handleAdjustBeanStock(args: args, context: context)

        case "set_prepared_dose":
            return try await handleSetPreparedDose(args: args, context: context)

        case "set_default_bean":
            return try await handleSetDefaultBean(args: args, context: context)

        case "delete_bean_batch":
            return try await handleDeleteBeanBatch(args: args, context: context)

        // ---- D. Curves & Sequences ----
        case "list_curves":
            let query = try optString(args, "query") ?? ""
            let offset = try optInt(args, "offset", default: 0)
            let limit = try optInt(args, "limit", default: 10)
            let rows = DomainReadOnlyQuery.curveSummaries(
                custom: await customCurves.list(),
                advancedPresets: AdvancedCurveCatalog.builtInDocuments(),
                factory: factoryCatalog.curves
            )
            let json = DomainReadOnlyQuery.curves(
                rows: rows,
                query: query,
                offset: offset,
                limit: limit,
                capturedAtEpochMs: clock()
            )
            return McpToolResult(contentText: json)

        case "get_curve_document":
            let id = try reqString(args, "id", hint: "Call list_curves first to get an exact curve ID.")
            if DomainProposalTextPolicy.isValidDraftCurveId(id) {
                let doc = await customCurves.find(id: id)
                return McpToolResult(contentText: DomainReadOnlyQuery.customCurveDocument(id: id, document: doc))
            } else if DomainProposalTextPolicy.isValidAdvancedPresetCurveId(id) {
                let presetDoc = Self.resolveAdvancedPresetDocument(id: id)
                return McpToolResult(contentText: DomainReadOnlyQuery.advancedPresetCurveDocument(id: id, document: presetDoc))
            } else if DomainProposalTextPolicy.isValidFactoryCurveId(id) {
                let fc = factoryCatalog.curve(id: id)
                return McpToolResult(contentText: DomainReadOnlyQuery.factoryCurveDocument(id: id, factoryCurve: fc))
            } else {
                return errorToolResult(
                    status: "invalid_arguments",
                    message: "Invalid curve id '\(id)'. Expected draft-<UUID>, adv-preset-*, or factory-v3-001..100."
                )
            }

        case "list_curve_sequences":
            let query = try optString(args, "query") ?? ""
            let mode = try optString(args, "mode")
            let offset = try optInt(args, "offset", default: 0)
            let limit = try optInt(args, "limit", default: 10)
            let userSeqs = await curveSequences.list()
            let allSeqs = userSeqs + CurveSequenceCatalog.allPresets
            let json = DomainReadOnlyQuery.sequences(
                rows: allSeqs,
                query: query,
                mode: mode,
                offset: offset,
                limit: limit,
                capturedAtEpochMs: clock()
            )
            return McpToolResult(contentText: json)

        case "get_curve_sequence_document":
            let id = try reqString(args, "id", hint: "Call list_curve_sequences first to get an exact sequence ID.")
            let doc: CurveSequenceDocument?
            if CurveSequenceDocument.isUserId(id) {
                doc = await curveSequences.find(id: id)
            } else if CurveSequenceDocument.isPresetId(id) {
                doc = CurveSequenceCatalog.find(id: id)
            } else {
                doc = nil
            }
            return McpToolResult(contentText: DomainReadOnlyQuery.sequenceDocument(id: id, document: doc))

        case "propose_custom_curve":
            let proposal = try await validateCurveProposal(args)
            let cardJSON = try OpenMcpCurveProposalCard.encode(proposal)
            let doc = proposal.after
            let entry = await proposalInbox.enqueue(
                domain: .curve,
                operation: proposal.operation.rawValue,
                title: "\(proposal.operation.rawValue): \(doc.name)",
                summary: proposal.inboxSummary(),
                clientId: context.clientId,
                clientName: context.clientName,
                cardJSON: cardJSON
            )
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .propose,
                toolName: "propose_custom_curve",
                targetId: doc.id,
                summary: "\(doc.name) (\(proposal.operation.rawValue))",
                outcome: "queued"
            )
            await onInboxOrAuditChanged?()
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("queued_for_review"),
                "saved": .bool(false),
                "proposalId": .string(entry.proposalId),
                "draftCurveId": .string(doc.id),
            ]).encodeString())

        case "propose_curve_sequence":
            let rawArgs = unwrapProposalJSON(args)
            let proposal = try await DomainActionProposalValidator.validateSequence(
                argumentsJSON: rawArgs,
                store: curveSequences
            )
            let card = try DomainActionCard.sequence(proposal)
            let entry = await proposalInbox.enqueue(
                domain: .sequence,
                operation: proposal.operation,
                title: "\(proposal.operation): \(proposal.after.name)",
                summary: "\(proposal.after.mode.rawValue) · \(proposal.after.totalRunsCount) runs · \(proposal.after.totalPlannedWaterMl)mL",
                clientId: context.clientId,
                clientName: context.clientName,
                cardJSON: try card.encode()
            )
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .propose,
                toolName: "propose_curve_sequence",
                targetId: proposal.after.id,
                summary: "\(proposal.after.name) (\(proposal.operation))",
                outcome: "queued"
            )
            await onInboxOrAuditChanged?()
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("queued_for_review"),
                "saved": .bool(false),
                "proposalId": .string(entry.proposalId),
                "sequenceId": .string(proposal.after.id),
            ]).encodeString())

        case "save_custom_curve":
            let proposal = try await validateCurveProposal(args)
            let doc = proposal.after
            guard doc.isEditable && !doc.isBuiltInPreset && DomainProposalTextPolicy.isValidDraftCurveId(doc.id) else {
                return errorToolResult(status: "invalid_arguments", message: "Only editable draft-* custom curves may be saved.")
            }
            if proposal.operation == .replace,
               proposal.before?.isAdvancedMode == true,
               !doc.isAdvancedMode {
                return errorToolResult(
                    status: "invalid_arguments",
                    message: "Cannot replace an existing schema 4 advanced curve with a legacy schema 1-3 curve; keep schema 4 with advancedProfile."
                )
            }
            let expected = proposal.operation == .replace ? proposal.before : nil
            try await customCurves.save(doc, expected: expected)
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .writeCurves,
                toolName: "save_custom_curve",
                targetId: doc.id,
                summary: "\(doc.name) (\(proposal.operation.rawValue))",
                outcome: "saved"
            )
            await onLocalDataMutated?("custom_curves")
            await onInboxOrAuditChanged?()
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("saved"),
                "operation": .string(proposal.operation.rawValue),
                "curveId": .string(doc.id),
                "name": .string(doc.name),
            ]).encodeString())

        case "save_curve_sequence":
            let rawArgs = unwrapProposalJSON(args)
            let proposal = try await DomainActionProposalValidator.validateSequence(
                argumentsJSON: rawArgs,
                store: curveSequences
            )
            guard proposal.after.isUserEditable && CurveSequenceDocument.isUserId(proposal.after.id) else {
                return errorToolResult(status: "invalid_arguments", message: "Only user-editable seq-* sequences may be saved.")
            }
            let expected = proposal.operation == "replace" ? proposal.before : nil
            try await curveSequences.save(proposal.after, expected: expected)
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .writeCurves,
                toolName: "save_curve_sequence",
                targetId: proposal.after.id,
                summary: "\(proposal.after.name) (\(proposal.operation))",
                outcome: "saved"
            )
            await onLocalDataMutated?("curve_sequences")
            await onInboxOrAuditChanged?()
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("saved"),
                "operation": .string(proposal.operation),
                "sequenceId": .string(proposal.after.id),
                "name": .string(proposal.after.name),
            ]).encodeString())

        case "get_proposal_status":
            let proposalId = try reqString(args, "proposalId", hint: "Provide the proposalId returned by a propose_* tool.")
            guard let entry = await proposalInbox.find(proposalId: proposalId) else {
                return errorToolResult(status: "not_found", message: "Proposal '\(proposalId)' not found.")
            }
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "proposalId": .string(entry.proposalId),
                "domain": .string(entry.domain.wireLowercase),
                "operation": .string(entry.operation),
                "title": .string(entry.title),
                "status": .string(entry.status.wire),
                "createdAtMs": .int(entry.createdAtMs),
                "resolvedAtMs": entry.resolvedAtMs.map(OpenMcpJSONValue.int) ?? .null,
            ]).encodeString())

        // ---- E. Gated Device Disconnect & Coffee Sleep Control ----
        case "disconnect_device":
            return try await handleDisconnectDevice(args: args, context: context)

        case "sleep_coffee_machine":
            return await handleSleepCoffeeMachine(context: context)

        default:
            throw OpenMcpToolRegistryError.unknownTool(name)
        }
    }

    // MARK: - Direct Write & Control Handlers

    private func handleUpsertBeanBatch(
        args: [String: OpenMcpJSONValue],
        context: McpCallContext
    ) async throws -> McpToolResult {
        let proposal = try await validateBeanProposal(args)
        let now = clock()
        let curveNames = await allCurveNameMap()
        var resultObj: [String: OpenMcpJSONValue] = [
            "status": .string("saved"),
            "operation": .string(proposal.operation),
        ]
        let targetId: String

        switch proposal.operation {
        case "create_bean_batch":
            guard let initialMg = proposal.initialMg else {
                return errorToolResult(status: "invalid_arguments", message: "initialGrams required")
            }
            let beanId = "bean-\(UUID().uuidString.lowercased())"
            let batchId = "batch-\(UUID().uuidString.lowercased())"
            let eventId = "mcp-add-\(UUID().uuidString.lowercased())"
            let batch = BeanBatch(
                id: batchId,
                bean: Bean(id: beanId, name: proposal.beanName),
                initialMg: initialMg,
                purchasedOnEpochDay: proposal.purchasedOn.flatMap(BeanCalendarDay.parseISO),
                roastedOnEpochDay: proposal.roastedOn.flatMap(BeanCalendarDay.parseISO),
                openedOnEpochDay: proposal.openedOn.flatMap(BeanCalendarDay.parseISO)
            )
            _ = try await beanInventory.addBatch(eventId: eventId, batch: batch, occurredAtEpochMs: now)
            try await applyBeanProposalMetadata(beanId: beanId, batchId: batchId, proposal: proposal, now: now)
            let savedCurveId = await beanMetadata.defaultCurveIdOf(beanId)
            let effectiveCurveId = (savedCurveId?.isEmpty == false) ? savedCurveId : nil
            resultObj["beanId"] = .string(beanId)
            resultObj["batchId"] = .string(batchId)
            resultObj["balanceGrams"] = .double(Double(initialMg) / 1_000.0)
            resultObj["defaultCurveId"] = effectiveCurveId.map(OpenMcpJSONValue.string) ?? .null
            resultObj["defaultCurveName"] = effectiveCurveId.flatMap { curveNames[$0] }.map(OpenMcpJSONValue.string) ?? .null
            targetId = batchId

        case "add_batch_to_bean":
            guard let beanId = proposal.beanId, let initialMg = proposal.initialMg else {
                return errorToolResult(status: "invalid_arguments", message: "beanId and initialGrams required")
            }
            let batches = await beanInventory.batches()
            guard let existingBean = batches.first(where: { $0.batch.bean.id == beanId })?.batch.bean else {
                return errorToolResult(status: "invalid_arguments", message: "Unknown beanId '\(beanId)'. Call list_beans first.")
            }
            let batchId = "batch-\(UUID().uuidString.lowercased())"
            let eventId = "mcp-add-\(UUID().uuidString.lowercased())"
            let batch = BeanBatch(
                id: batchId,
                bean: existingBean,
                initialMg: initialMg,
                purchasedOnEpochDay: proposal.purchasedOn.flatMap(BeanCalendarDay.parseISO),
                roastedOnEpochDay: proposal.roastedOn.flatMap(BeanCalendarDay.parseISO),
                openedOnEpochDay: proposal.openedOn.flatMap(BeanCalendarDay.parseISO)
            )
            _ = try await beanInventory.addBatch(eventId: eventId, batch: batch, occurredAtEpochMs: now)
            try await applyBeanProposalMetadata(beanId: beanId, batchId: batchId, proposal: proposal, now: now)
            let savedCurveId = await beanMetadata.defaultCurveIdOf(beanId)
            let effectiveCurveId = (savedCurveId?.isEmpty == false) ? savedCurveId : nil
            resultObj["beanId"] = .string(beanId)
            resultObj["batchId"] = .string(batchId)
            resultObj["balanceGrams"] = .double(Double(initialMg) / 1_000.0)
            resultObj["defaultCurveId"] = effectiveCurveId.map(OpenMcpJSONValue.string) ?? .null
            resultObj["defaultCurveName"] = effectiveCurveId.flatMap { curveNames[$0] }.map(OpenMcpJSONValue.string) ?? .null
            targetId = batchId

        case "update_bean_flavor":
            guard let beanId = proposal.beanId else {
                return errorToolResult(status: "invalid_arguments", message: "beanId required")
            }
            try await beanMetadata.setFlavor(beanId: beanId, rawFlavor: proposal.flavorNotes ?? "", updatedAtMs: now)
            resultObj["beanId"] = .string(beanId)
            targetId = beanId

        case "edit_bean_batch":
            guard let beanId = proposal.beanId, let batchId = proposal.batchId else {
                return errorToolResult(status: "invalid_arguments", message: "beanId and batchId required")
            }
            guard !(await beanMetadata.isDeleted(batchId)) else {
                return errorToolResult(status: "invalid_arguments", message: "Batch '\(batchId)' has been deleted.")
            }
            try await beanMetadata.setDisplayName(beanId: beanId, rawName: proposal.beanName, updatedAtMs: now)
            try await applyBeanEditProposalMetadata(beanId: beanId, batchId: batchId, proposal: proposal, now: now)
            let savedCurveId = await beanMetadata.defaultCurveIdOf(beanId)
            let effectiveCurveId = (savedCurveId?.isEmpty == false) ? savedCurveId : nil
            resultObj["beanId"] = .string(beanId)
            resultObj["batchId"] = .string(batchId)
            resultObj["defaultCurveId"] = effectiveCurveId.map(OpenMcpJSONValue.string) ?? .null
            resultObj["defaultCurveName"] = effectiveCurveId.flatMap { curveNames[$0] }.map(OpenMcpJSONValue.string) ?? .null
            targetId = batchId

        default:
            return errorToolResult(status: "invalid_arguments", message: "Unsupported bean operation: \(proposal.operation)")
        }

        _ = await auditLog.record(
            clientId: context.clientId,
            clientName: context.clientName,
            scope: .writeBeans,
            toolName: "upsert_bean_batch",
            targetId: targetId,
            summary: Self.buildBeanSummary(proposal, curveNames: curveNames),
            outcome: "saved"
        )
        await onLocalDataMutated?("beans")
        await onInboxOrAuditChanged?()
        return McpToolResult(contentText: OpenMcpJSONValue.object(resultObj).encodeString())
    }

    private func handleAdjustBeanStock(
        args: [String: OpenMcpJSONValue],
        context: McpCallContext
    ) async throws -> McpToolResult {
        let batchId = try reqString(args, "batchId", hint: "Call list_beans first to get an exact batchId.")
        guard !(await beanMetadata.isDeleted(batchId)) else {
            return errorToolResult(status: "invalid_arguments", message: "Batch '\(batchId)' has been deleted.")
        }
        let mode = try reqString(args, "mode", hint: "mode must be 'adjust' or 'consume'.")
        let rawReqId = try optString(args, "clientRequestId")
        let cleanReqId: String? = rawReqId.flatMap { raw in
            let filtered = String(raw.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ":" }.prefix(80))
            return filtered.isEmpty ? nil : filtered
        }
        let eventId = cleanReqId.map { "mcp-\(mode):\($0)" } ?? "mcp-\(mode):\(UUID().uuidString.lowercased())"
        let now = clock()
        let event: InventoryEvent

        switch mode {
        case "consume":
            guard let rawAmt = args["amountGrams"], !rawAmt.isNull else {
                return errorToolResult(status: "invalid_arguments", message: "amountGrams is required when mode='consume'")
            }
            let mg = try parseSignedGramsToMg(rawAmt, maxAbsGrams: 100_000.0)
            guard mg > 0 else {
                return errorToolResult(status: "invalid_arguments", message: "amountGrams must be > 0")
            }
            event = try await beanInventory.consume(eventId: eventId, batchId: batchId, amountMg: mg, occurredAtEpochMs: now)

        case "adjust":
            guard let rawDelta = args["deltaGrams"], !rawDelta.isNull else {
                return errorToolResult(status: "invalid_arguments", message: "deltaGrams is required when mode='adjust'")
            }
            let mg = try parseSignedGramsToMg(rawDelta, maxAbsGrams: 100_000.0)
            guard mg != 0 else {
                return errorToolResult(status: "invalid_arguments", message: "deltaGrams must be non-zero")
            }
            let reason = (try optString(args, "reason")) ?? "MCP adjust (\(context.clientName))"
            event = try await beanInventory.adjust(eventId: eventId, batchId: batchId, deltaMg: mg, reason: reason, occurredAtEpochMs: now)

        default:
            return errorToolResult(status: "invalid_arguments", message: "mode must be 'adjust' or 'consume'")
        }

        let summary = "\(mode) \(Double(event.deltaMg) / 1_000.0)g -> balance \(Double(event.balanceMg) / 1_000.0)g"
        _ = await auditLog.record(
            clientId: context.clientId,
            clientName: context.clientName,
            scope: .writeBeans,
            toolName: "adjust_bean_stock",
            targetId: batchId,
            summary: summary,
            outcome: "saved"
        )
        await onLocalDataMutated?("beans")
        await onInboxOrAuditChanged?()
        return McpToolResult(contentText: OpenMcpJSONValue.object([
            "status": .string("saved"),
            "eventId": .string(event.eventId),
            "batchId": .string(event.batchId),
            "deltaGrams": .double(Double(event.deltaMg) / 1_000.0),
            "balanceGrams": .double(Double(event.balanceMg) / 1_000.0),
        ]).encodeString())
    }

    private func handleSetPreparedDose(
        args: [String: OpenMcpJSONValue],
        context: McpCallContext
    ) async throws -> McpToolResult {
        let clear = try optBool(args, "clear", default: false)
        if clear {
            try await beanPreparation.cancel()
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .writeBeans,
                toolName: "set_prepared_dose",
                targetId: "prepared",
                summary: "cleared prepared dose",
                outcome: "saved"
            )
            await onLocalDataMutated?("bean_preparation")
            await onInboxOrAuditChanged?()
            return McpToolResult(contentText: OpenMcpJSONValue.object(["status": .string("cleared")]).encodeString())
        }

        let batchId = try reqString(args, "batchId", hint: "Call list_beans first to get an exact batchId.")
        guard !(await beanMetadata.isDeleted(batchId)) else {
            return errorToolResult(status: "invalid_arguments", message: "Batch '\(batchId)' has been deleted.")
        }
        guard let rawDose = args["doseGrams"], !rawDose.isNull else {
            return errorToolResult(status: "invalid_arguments", message: "doseGrams is required unless clear=true")
        }
        let mg = try parseSignedGramsToMg(rawDose, maxAbsGrams: 500.0)
        guard mg > 0 else {
            return errorToolResult(status: "invalid_arguments", message: "doseGrams must be > 0")
        }
        let batches = await beanInventory.batches()
        guard let batchBalance = batches.first(where: { $0.batch.id == batchId }) else {
            return errorToolResult(status: "invalid_arguments", message: "Unknown batchId '\(batchId)'. Call list_beans first.")
        }
        let bean = batchBalance.batch.bean
        let metaName = await beanMetadata.displayNameOf(bean.id)
        let displayName = (metaName?.isEmpty == false) ? metaName! : bean.name
        let dose = try await beanPreparation.prepare(
            eventId: "mcp-prep-\(UUID().uuidString.lowercased())",
            batchId: batchId,
            beanId: bean.id,
            beanName: displayName,
            amountMg: mg,
            inventory: beanInventory
        )
        _ = await auditLog.record(
            clientId: context.clientId,
            clientName: context.clientName,
            scope: .writeBeans,
            toolName: "set_prepared_dose",
            targetId: batchId,
            summary: "\(displayName) \(Double(mg) / 1_000.0)g",
            outcome: "saved"
        )
        await onLocalDataMutated?("bean_preparation")
        await onInboxOrAuditChanged?()
        return McpToolResult(contentText: OpenMcpJSONValue.object([
            "status": .string("prepared"),
            "batchId": .string(dose.batchId),
            "beanId": .string(dose.beanId),
            "beanName": .string(dose.beanName),
            "doseGrams": .double(Double(dose.amountMg) / 1_000.0),
        ]).encodeString())
    }

    private func handleSetDefaultBean(
        args: [String: OpenMcpJSONValue],
        context: McpCallContext
    ) async throws -> McpToolResult {
        guard let defaultPref = defaultBeanPreference else {
            return errorToolResult(status: "unavailable", message: "Default bean preference store is unavailable.")
        }
        let clear = try optBool(args, "clear", default: false)
        if clear {
            _ = try await BeanLifecycleOps.clearDefaultBean(defaultBean: defaultPref)
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .writeBeans,
                toolName: "set_default_bean",
                targetId: "default_bean",
                summary: "cleared default bean",
                outcome: "saved"
            )
            await onLocalDataMutated?("beans")
            await onInboxOrAuditChanged?()
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("cleared"),
                "defaultBean": .null,
            ]).encodeString())
        }

        let beanId = try reqString(args, "beanId", hint: "Call list_beans first to get an exact beanId.")
        let preferredBatchId = try optString(args, "preferredBatchId") ?? optString(args, "batchId")
        let doseMg: Int64?
        if let rawDose = args["doseGrams"], !rawDose.isNull {
            let mg = try parseSignedGramsToMg(rawDose, maxAbsGrams: Double(BeanMetadataStore.maxDoseMg) / 1_000.0)
            guard mg > 0 else {
                return errorToolResult(status: "invalid_arguments", message: "doseGrams must be > 0")
            }
            doseMg = mg
        } else {
            doseMg = nil
        }

        _ = try await BeanLifecycleOps.setDefaultBean(
            beanId: beanId,
            preferredBatchId: preferredBatchId,
            explicitDoseMg: doseMg,
            inventory: beanInventory,
            metadata: beanMetadata,
            defaultBean: defaultPref,
            preparation: beanPreparation,
            clock: clock
        )
        let saved = try? await defaultPref.current()
        let metaName = await beanMetadata.displayNameOf(beanId)
        let fallbackName = (await beanInventory.batches()).first(where: { $0.batch.bean.id == beanId })?.batch.bean.name ?? beanId
        let displayName = (metaName?.isEmpty == false) ? metaName! : fallbackName
        let resolvedDoseMg = saved?.doseMg ?? DefaultBeanResolver.fallbackDoseMg

        _ = await auditLog.record(
            clientId: context.clientId,
            clientName: context.clientName,
            scope: .writeBeans,
            toolName: "set_default_bean",
            targetId: beanId,
            summary: "\(displayName) · \(Double(resolvedDoseMg) / 1_000.0)g",
            outcome: "saved"
        )
        await onLocalDataMutated?("beans")
        await onInboxOrAuditChanged?()
        let prefBatchVal: OpenMcpJSONValue = saved?.preferredBatchId.map(OpenMcpJSONValue.string) ?? .null
        let doseVal: OpenMcpJSONValue = saved?.doseMg.map { .double(Double($0) / 1_000.0) } ?? .null
        return McpToolResult(contentText: OpenMcpJSONValue.object([
            "status": .string("saved"),
            "beanId": .string(beanId),
            "beanName": .string(displayName),
            "preferredBatchId": prefBatchVal,
            "doseGrams": doseVal,
        ]).encodeString())
    }

    private func handleDeleteBeanBatch(
        args: [String: OpenMcpJSONValue],
        context: McpCallContext
    ) async throws -> McpToolResult {
        let batchId = try reqString(args, "batchId", hint: "Call list_beans first to get an exact batchId.")
        let batches = await beanInventory.batches()
        guard let target = batches.first(where: { $0.batch.id == batchId }) else {
            return errorToolResult(status: "invalid_arguments", message: "Unknown batchId '\(batchId)'. Call list_beans first.")
        }
        guard !(await beanMetadata.isDeleted(batchId)) else {
            return errorToolResult(status: "invalid_arguments", message: "Batch '\(batchId)' is already deleted.")
        }
        let prep = await beanPreparation.current()
        if let prep, prep.batchId == batchId, prep.shotId != nil && !prep.associated {
            return errorToolResult(status: "rejected", message: "Batch '\(batchId)' is currently in an active extraction.")
        }
        let undo = try await BeanLifecycleOps.softDeleteBatches(
            batchIds: [batchId],
            inventory: beanInventory,
            metadata: beanMetadata,
            preparation: beanPreparation,
            defaultBean: defaultBeanPreference,
            clock: clock
        )
        let metaName = await beanMetadata.displayNameOf(target.batch.bean.id)
        let displayName = (metaName?.isEmpty == false) ? metaName! : target.batch.bean.name
        _ = await auditLog.record(
            clientId: context.clientId,
            clientName: context.clientName,
            scope: .writeBeans,
            toolName: "delete_bean_batch",
            targetId: batchId,
            summary: "soft-deleted \(displayName)",
            outcome: "saved"
        )
        await onLocalDataMutated?("beans")
        await onInboxOrAuditChanged?()
        return McpToolResult(contentText: OpenMcpJSONValue.object([
            "status": .string("deleted"),
            "batchId": .string(batchId),
            "beanId": .string(target.batch.bean.id),
            "beanName": .string(displayName),
            "affectedCount": .int(Int64(undo.items.count)),
            "defaultBeanUpdated": .bool(undo.defaultBeanChanged),
        ]).encodeString())
    }

    private func handleDisconnectDevice(
        args: [String: OpenMcpJSONValue],
        context: McpCallContext
    ) async throws -> McpToolResult {
        let rawDevice = try reqString(args, "device", hint: "Valid values: \(McpDeviceKind.allWires.joined(separator: ", ")).")
        guard let device = McpDeviceKind.fromWire(rawDevice) else {
            return errorToolResult(
                status: "invalid_arguments",
                message: "Unsupported device '\(rawDevice)'. Valid values: \(McpDeviceKind.allWires.joined(separator: ", "))."
            )
        }

        switch await OpenMcpDeviceControl.disconnectDevice(device, bridge: bridge) {
        case .disconnected(let dev, let prev, let curr, let paused, let pauseMs, let msg):
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .controlDevice,
                toolName: "disconnect_device",
                targetId: dev.wire,
                summary: "disconnected from \(prev) (autoReconnectPaused=\(paused))",
                outcome: "disconnected"
            )
            await onInboxOrAuditChanged?()
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("disconnected"),
                "device": .string(dev.wire),
                "disconnected": .bool(true),
                "alreadyDisconnected": .bool(false),
                "previousState": .string(prev),
                "currentState": .string(curr),
                "autoReconnectPaused": .bool(paused),
                "autoReconnectPauseMs": pauseMs.map(OpenMcpJSONValue.int) ?? .null,
                "message": .string(msg),
            ]).encodeString())

        case .alreadyDisconnected(let dev, let paused, let msg):
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("already_disconnected"),
                "device": .string(dev.wire),
                "disconnected": .bool(false),
                "alreadyDisconnected": .bool(true),
                "currentState": .string("DISCONNECTED"),
                "autoReconnectPaused": .bool(paused),
                "message": .string(msg),
            ]).encodeString())

        case .noPersistentConnection(let dev, let msg):
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("no_persistent_connection"),
                "device": .string(dev.wire),
                "disconnected": .bool(false),
                "alreadyDisconnected": .bool(true),
                "persistentConnection": .bool(false),
                "message": .string(msg),
            ]).encodeString())

        case .rejected(let dev, let reason, let msg, let extState, let devState):
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .controlDevice,
                toolName: "disconnect_device",
                targetId: dev.wire,
                summary: "rejected: \(reason)",
                outcome: "rejected"
            )
            await onInboxOrAuditChanged?()
            var obj: [String: OpenMcpJSONValue] = [
                "status": .string("rejected"),
                "device": .string(dev.wire),
                "disconnected": .bool(false),
                "reason": .string(reason),
                "message": .string(msg),
            ]
            if let extState { obj["extractionState"] = .string(extState) }
            if let devState { obj["deviceState"] = .string(devState) }
            return McpToolResult(contentText: OpenMcpJSONValue.object(obj).encodeString(), isError: true)
        }
    }

    private func handleSleepCoffeeMachine(context: McpCallContext) async -> McpToolResult {
        switch await OpenMcpDeviceControl.sleepCoffeeMachine(bridge: bridge) {
        case .sleepRequested(let sleepNowState, let coffeeState, let bleRemainsConnected, let msg):
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .controlPower,
                toolName: "sleep_coffee_machine",
                targetId: "coffee",
                summary: "sleep requested (\(sleepNowState))",
                outcome: "sent"
            )
            await onInboxOrAuditChanged?()
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("sleep_requested"),
                "sleepSent": .bool(true),
                "alreadyAsleep": .bool(false),
                "coffeeState": .string(coffeeState),
                "sleepNowState": .string(sleepNowState),
                "bleRemainsConnected": .bool(bleRemainsConnected),
                "message": .string(msg),
            ]).encodeString())

        case .alreadyAsleep(let coffeeState, let bleRemainsConnected, let msg):
            return McpToolResult(contentText: OpenMcpJSONValue.object([
                "status": .string("already_asleep"),
                "sleepSent": .bool(false),
                "alreadyAsleep": .bool(true),
                "coffeeState": .string(coffeeState),
                "bleRemainsConnected": .bool(bleRemainsConnected),
                "message": .string(msg),
            ]).encodeString())

        case .rejected(let reason, let msg, let coffeeState, let extState, let alarmBits, let firstBit, let sleepNowState):
            _ = await auditLog.record(
                clientId: context.clientId,
                clientName: context.clientName,
                scope: .controlPower,
                toolName: "sleep_coffee_machine",
                targetId: "coffee",
                summary: "rejected: \(reason)",
                outcome: "rejected"
            )
            await onInboxOrAuditChanged?()
            var obj: [String: OpenMcpJSONValue] = [
                "status": .string("rejected"),
                "sleepSent": .bool(false),
                "reason": .string(reason),
                "message": .string(msg),
            ]
            if let coffeeState { obj["coffeeState"] = .string(coffeeState) }
            if let extState { obj["extractionState"] = .string(extState) }
            if let alarmBits { obj["alarmBits"] = .int(Int64(alarmBits)) }
            if let firstBit { obj["firstBlockingAlarmBit"] = .int(Int64(firstBit)) }
            if let sleepNowState { obj["sleepNowState"] = .string(sleepNowState) }
            return McpToolResult(contentText: OpenMcpJSONValue.object(obj).encodeString(), isError: true)
        }
    }

    // MARK: - DomainBridge Validation & Helpers

    private func validateCurveProposal(_ args: [String: OpenMcpJSONValue]) async throws -> DomainCustomCurveProposal {
        let rawJSON = unwrapProposalJSON(args)
        if let parsed = try? OpenMcpJSONValue.parse(string: rawJSON),
           parsed["operation"]?.stringValue == "transcribe_screenshot" {
            throw DomainProposalValidationError.invalidArguments("transcribe_screenshot is not supported over Open MCP")
        }
        let catalog = self.factoryCatalog
        return try await DomainCurveProposalValidator.validate(
            argumentsJSON: rawJSON,
            store: customCurves,
            resolveFactory: { id in catalog.curve(id: id) },
            resolveAdvancedPreset: { id in Self.resolveAdvancedPresetDocument(id: id) }
        )
    }

    private nonisolated static func resolveAdvancedPresetDocument(id: String) -> CustomCurveDocument? {
        guard DomainProposalTextPolicy.isValidAdvancedPresetCurveId(id),
              let spec = AdvancedCurveCatalog.template(for: id) else {
            return nil
        }
        return try? AdvancedCurveCatalog.toDocument(spec)
    }

    private func validateBeanProposal(_ args: [String: OpenMcpJSONValue]) async throws -> DomainBeanProposal {
        let rawJSON = unwrapProposalJSON(args)
        let batches = await beanInventory.batches()
        let allBeanMeta = await beanMetadata.all()
        let allBatchMeta = await beanMetadata.allBatches()
        let curveNames = await allCurveNameMap()
        return try DomainActionProposalValidator.validateBean(
            argumentsJSON: rawJSON,
            findBean: { id in batches.first(where: { $0.batch.bean.id == id })?.batch.bean },
            beanFlavor: { id in
                let raw = allBeanMeta[id]?.flavorNotes
                return (raw?.isEmpty == false) ? raw : nil
            },
            findBatch: { id in batches.first(where: { $0.batch.id == id })?.batch },
            beanMetadata: { id in allBeanMeta[id] ?? BeanMetadata() },
            batchMetadata: { id in allBatchMeta[id] ?? BatchMetadata() },
            resolveBindableCurve: { curveId in curveNames[curveId] }
        )
    }

    private func applyBeanProposalMetadata(
        beanId: String,
        batchId: String,
        proposal p: DomainBeanProposal,
        now: Int64
    ) async throws {
        try await beanMetadata.editBeanProfile(beanId: beanId, updatedAtMs: now) { cur in
            var next = cur
            if let v = p.flavorNotes { next.flavorNotes = v }
            if let v = p.defaultCurveId { next.defaultCurveId = v }
            if let v = p.roaster { next.roaster = v }
            if let v = p.country { next.country = v }
            if let v = p.region { next.region = v }
            if let v = p.farm { next.farm = v }
            if let v = p.process { next.process = v }
            if let v = p.variety { next.variety = v }
            if let v = p.altitude { next.altitude = v }
            if let v = p.roastLevel { next.roastLevel = v }
            if let v = p.agtron { next.agtron = v }
            if let v = p.restDays { next.restDays = v }
            if let v = p.peakDays { next.peakDays = v }
            if let v = p.brewStyle { next.brewStyle = v }
            if let v = p.defaultDoseMg { next.defaultDoseMg = v }
            if let v = p.lastGrind { next.lastGrind = v }
            if let v = p.rating { next.rating = v }
            if let v = p.brewNotes { next.brewNotes = v }
            return next
        }
        if let lotCode = p.lotCode {
            try await beanMetadata.setLotCode(batchId: batchId, rawLotCode: lotCode, updatedAtMs: now)
        }
        if let priceCents = p.priceCents {
            try await beanMetadata.setPrice(
                batchId: batchId,
                priceCents: priceCents,
                currency: p.currency ?? BeanMetadataStore.defaultCurrency,
                updatedAtMs: now
            )
        }
        if let storageStatus = p.storageStatus {
            try await beanMetadata.setStorageStatus(batchId: batchId, rawStatus: storageStatus, updatedAtMs: now)
        }
        if let remark = p.remark {
            try await beanMetadata.setRemark(batchId: batchId, rawRemark: remark, updatedAtMs: now)
        }
    }

    private func applyBeanEditProposalMetadata(
        beanId: String,
        batchId: String,
        proposal p: DomainBeanProposal,
        now: Int64
    ) async throws {
        try await beanMetadata.editBeanProfile(beanId: beanId, updatedAtMs: now) { cur in
            var next = cur
            next.flavorNotes = p.flavorNotes ?? ""
            if let curve = p.defaultCurveId {
                next.defaultCurveId = curve
            }
            next.roaster = p.roaster ?? ""
            next.country = p.country ?? ""
            next.region = p.region ?? ""
            next.farm = p.farm ?? ""
            next.process = p.process ?? ""
            next.variety = p.variety ?? ""
            next.altitude = p.altitude ?? ""
            next.roastLevel = p.roastLevel ?? ""
            next.agtron = p.agtron
            next.restDays = p.restDays
            next.peakDays = p.peakDays
            next.brewStyle = p.brewStyle ?? ""
            next.defaultDoseMg = p.defaultDoseMg
            next.lastGrind = p.lastGrind ?? ""
            next.rating = p.rating
            next.brewNotes = p.brewNotes ?? ""
            return next
        }
        try await beanMetadata.setLotCode(batchId: batchId, rawLotCode: p.lotCode ?? "", updatedAtMs: now)
        try await beanMetadata.setPrice(
            batchId: batchId,
            priceCents: p.priceCents,
            currency: p.priceCents == nil ? "" : (p.currency ?? BeanMetadataStore.defaultCurrency),
            updatedAtMs: now
        )
        if let storageStatus = p.storageStatus {
            try await beanMetadata.setStorageStatus(batchId: batchId, rawStatus: storageStatus, updatedAtMs: now)
        }
        try await beanMetadata.setRemark(batchId: batchId, rawRemark: p.remark ?? "", updatedAtMs: now)
        let roastedDay = p.roastedOn.flatMap(BeanCalendarDay.parseISO)
        if await beanInventory.batch(id: batchId) != nil {
            try await beanMetadata.setRoastedOnOverride(batchId: batchId, epochDay: roastedDay, updatedAtMs: now)
        }
        try await beanMetadata.setOpenedOn(batchId: batchId, epochDay: p.openedOn.flatMap(BeanCalendarDay.parseISO))
    }

    private func allCurveNameMap() async -> [String: String] {
        var map: [String: String] = [:]
        for fc in factoryCatalog.curves {
            map[fc.id] = fc.name
        }
        for preset in AdvancedCurveCatalog.builtInDocuments() {
            map[preset.id] = preset.name
        }
        for cc in await customCurves.list() {
            map[cc.id] = cc.name
        }
        for preset in CurveSequenceCatalog.allPresets {
            map[preset.id] = preset.name
        }
        for seq in await curveSequences.list() {
            map[seq.id] = seq.name
        }
        return map
    }

    private func enrichStatusWithAlarmsIfAvailable(_ baseJSON: String) async -> String {
        guard let source = await bridge.readLiveTelemetrySourceSnapshot(),
              var root = (try? OpenMcpJSONValue.parse(string: baseJSON))?.objectValue,
              var machineObj = root["machine"]?.objectValue else {
            return baseJSON
        }
        let view = OpenMcpDeviceStateNormalizer.normalizeStateless(
            source.asNormalizerInput(),
            nowMonotonicMs: source.nowMonotonicMs
        )
        for (k, v) in view.coffee.alarms.jsonFields() {
            machineObj[k] = v
        }
        root["machine"] = .object(machineObj)
        return OpenMcpJSONValue.object(root).encodeString()
    }

    private func enrichContextWithAlarmsIfAvailable(_ baseJSON: String) async -> String {
        guard let source = await bridge.readLiveTelemetrySourceSnapshot(),
              var root = (try? OpenMcpJSONValue.parse(string: baseJSON))?.objectValue else {
            return baseJSON
        }
        let view = OpenMcpDeviceStateNormalizer.normalizeStateless(
            source.asNormalizerInput(),
            nowMonotonicMs: source.nowMonotonicMs
        )
        for (k, v) in view.coffee.alarms.jsonFields() {
            root[k] = v
        }
        return OpenMcpJSONValue.object(root).encodeString()
    }

    private func emitEvent(
        type: String,
        shotId: String?,
        proposalId: String?,
        summary: OpenMcpJSONValue
    ) async {
        if let emitter = businessEventEmitter {
            await emitter(type, shotId, proposalId, summary)
        } else {
            _ = await eventLog.append(type: type, shotId: shotId, proposalId: proposalId, summary: summary)
        }
    }

    private func unwrapProposalJSON(_ args: [String: OpenMcpJSONValue]) -> String {
        if args.count == 1, let wrapped = args["proposal"]?.stringValue {
            return wrapped
        }
        return OpenMcpJSONValue.object(args).encodeString()
    }

    // MARK: - Argument Extractors & Summaries

    private func reqString(_ args: [String: OpenMcpJSONValue], _ key: String, hint: String) throws -> String {
        guard let val = try optString(args, key), !val.isEmpty else {
            throw DomainProposalValidationError.invalidArguments("Missing required argument '\(key)'. \(hint)")
        }
        return val
    }

    private func optString(_ args: [String: OpenMcpJSONValue], _ key: String) throws -> String? {
        guard let raw = args[key], !raw.isNull else { return nil }
        guard let str = raw.stringValue else {
            throw DomainProposalValidationError.invalidArguments("Argument '\(key)' must be a string")
        }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func optInt(_ args: [String: OpenMcpJSONValue], _ key: String, default fallback: Int) throws -> Int {
        guard let raw = args[key], !raw.isNull else { return fallback }
        if let i = raw.int64Value, let exact = Int(exactly: i) {
            return exact
        }
        if let d = raw.doubleValue, d.isFinite, d.rounded(.towardZero) == d, let exact = Int(exactly: d) {
            return exact
        }
        throw DomainProposalValidationError.invalidArguments("Argument '\(key)' must be an integer")
    }

    private func optInt64(_ args: [String: OpenMcpJSONValue], _ key: String) throws -> Int64? {
        guard let raw = args[key], !raw.isNull else { return nil }
        if let i = raw.int64Value {
            return i
        }
        if let d = raw.doubleValue, d.isFinite, d.rounded(.towardZero) == d, let exact = Int64(exactly: d) {
            return exact
        }
        throw DomainProposalValidationError.invalidArguments("Argument '\(key)' must be an integer")
    }

    private func optBool(_ args: [String: OpenMcpJSONValue], _ key: String, default fallback: Bool) throws -> Bool {
        guard let raw = args[key], !raw.isNull else { return fallback }
        guard let b = raw.boolValue else {
            throw DomainProposalValidationError.invalidArguments("Argument '\(key)' must be a boolean")
        }
        return b
    }

    private func parseSignedGramsToMg(_ raw: OpenMcpJSONValue, maxAbsGrams: Double) throws -> Int64 {
        let decimal: Decimal
        switch raw {
        case .int(let n):
            decimal = Decimal(n)
        case .double(let d):
            guard d.isFinite else {
                throw DomainProposalValidationError.invalidArguments("grams must be finite")
            }
            guard let parsed = Decimal(string: String(d), locale: Locale(identifier: "en_US_POSIX")) else {
                throw DomainProposalValidationError.invalidArguments("Invalid grams value")
            }
            decimal = parsed
        case .string(let s):
            guard let parsed = Decimal(string: s.trimmingCharacters(in: .whitespacesAndNewlines), locale: Locale(identifier: "en_US_POSIX")) else {
                throw DomainProposalValidationError.invalidArguments("Invalid grams value")
            }
            decimal = parsed
        default:
            throw DomainProposalValidationError.invalidArguments("Invalid grams value")
        }
        let absVal = decimal < 0 ? -decimal : decimal
        guard absVal <= Decimal(maxAbsGrams) else {
            throw DomainProposalValidationError.invalidArguments("grams exceeds limit")
        }
        var scaled = decimal * 1_000
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        let mg = NSDecimalNumber(decimal: rounded).int64Value
        guard Decimal(mg) == rounded else {
            throw DomainProposalValidationError.invalidArguments("grams integer overflow")
        }
        return mg
    }

    private func errorToolResult(status: String, message: String) -> McpToolResult {
        McpToolResult(
            contentText: OpenMcpJSONValue.object([
                "status": .string(status),
                "message": .string(message),
            ]).encodeString(),
            isError: true
        )
    }

    private static func buildReviewSummary(_ notes: BrewJournalNotes) -> String {
        var parts: [String] = []
        if let rating = notes.rating { parts.append("rating=\(rating)") }
        if !notes.grind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("grind=\(String(notes.grind.prefix(24)))")
        }
        if !notes.taste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(String(notes.taste.prefix(60)))
        }
        if !notes.nextAdjustment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("next=\(String(notes.nextAdjustment.prefix(40)))")
        }
        return parts.isEmpty ? "updated brew review" : parts.joined(separator: " · ")
    }

    private static func buildBeanSummary(_ p: DomainBeanProposal, curveNames: [String: String]) -> String {
        var parts: [String] = [p.beanName]
        if let mg = p.initialMg { parts.append("\(Double(mg) / 1_000.0)g") }
        if let r = p.roaster { parts.append(r) }
        if let s = p.storageStatus { parts.append(s) }
        let prevCurve = p.editBaseline?.defaultCurveId ?? ""
        if let nextCurve = p.defaultCurveId, (p.operation != "edit_bean_batch" || nextCurve != prevCurve) {
            if nextCurve.isEmpty {
                parts.append("curve=unbind")
            } else {
                parts.append("curve=\(curveNames[nextCurve] ?? nextCurve)")
            }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Complete 28-Tool Static Declarations

    private static func buildAllToolDescriptors() -> [McpToolDescriptor] {
        let readAnn = McpToolAnnotations(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)
        let proposeAnn = McpToolAnnotations(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
        let writeAnn = McpToolAnnotations(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
        let destructiveWriteAnn = McpToolAnnotations(readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false)
        let disconnectAnn = McpToolAnnotations(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
        let powerAnn = McpToolAnnotations(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false)

        let reviewSchema = McpSchema.object(required: ["shotId"], properties: [
            "shotId": McpSchema.string("Exact shotId obtained from list_extraction_history", maxLength: 64),
            "beanId": McpSchema.nullableString("Optional exact beanId from list_beans (or null to unlink)", maxLength: 80),
            "doseGrams": McpSchema.nullableNumber("Optional dose weight in grams (or null to clear)", minimum: 0.1, maximum: 500.0),
            "grind": McpSchema.string("Optional grind setting text", maxLength: 4_000),
            "rating": McpSchema.nullableInteger("Optional 3-tier rating: 1 (unsatisfied), 3 (okay), 5 (satisfied), or null", enumValues: [1, 3, 5]),
            "curveExpectation": McpSchema.string("Optional curve expectation notes", maxLength: 4_000),
            "taste": McpSchema.string("Optional tasting / flavor notes", maxLength: 4_000),
            "nextAdjustment": McpSchema.string("Optional next-cup adjustment plan", maxLength: 4_000),
        ])

        let beanSchema = McpSchema.object(required: ["operation"], additionalProperties: true, properties: [
            "operation": McpSchema.string("Bean operation", enumValues: ["create_bean_batch", "add_batch_to_bean", "edit_bean_batch", "update_bean_flavor"]),
            "beanId": McpSchema.string("Required for add_batch_to_bean / update_bean_flavor", maxLength: 80),
            "batchId": McpSchema.string("Required for edit_bean_batch", maxLength: 80),
            "beanName": McpSchema.string("Bean display name", maxLength: 200),
            "initialGrams": McpSchema.number("Initial stock in grams", minimum: 0.1, maximum: 100_000.0),
            "flavorNotes": McpSchema.string("Flavor notes", maxLength: BeanMetadataStore.maxFlavorChars),
            "purchasedOn": McpSchema.string("YYYY-MM-DD purchase date"),
            "roastedOn": McpSchema.string("YYYY-MM-DD roast date"),
            "openedOn": McpSchema.string("YYYY-MM-DD open date"),
            "roaster": McpSchema.string("Roaster name", maxLength: BeanMetadataStore.maxRoasterChars),
            "country": McpSchema.string("Origin country", maxLength: BeanMetadataStore.maxCountryChars),
            "region": McpSchema.string("Origin region", maxLength: BeanMetadataStore.maxRegionChars),
            "farm": McpSchema.string("Origin farm or washing station", maxLength: BeanMetadataStore.maxFarmChars),
            "process": McpSchema.string("Processing method", maxLength: BeanMetadataStore.maxProcessChars),
            "variety": McpSchema.string("Coffee variety", maxLength: BeanMetadataStore.maxVarietyChars),
            "altitude": McpSchema.string("Growing altitude", maxLength: BeanMetadataStore.maxAltitudeChars),
            "roastLevel": McpSchema.string("Roast level", maxLength: BeanMetadataStore.maxRoastLevelChars),
            "agtron": McpSchema.integer("Agtron score (1..150)", minimum: 1, maximum: Int64(BeanMetadataStore.maxAgtron)),
            "restDays": McpSchema.integer("Resting days from roast date", minimum: 0, maximum: Int64(BeanMetadataStore.maxRestDays)),
            "peakDays": McpSchema.integer("Peak window end in total days from roast date", minimum: 0, maximum: Int64(BeanMetadataStore.maxPeakDays)),
            "brewStyle": McpSchema.string("Preferred brew style", enumValues: ["ESP", "HAND", "OMNI"]),
            "defaultCurveId": McpSchema.nullableString("Default curve or sequence ID to bind (draft-UUID, adv-preset-*, factory-v3-*, seq-UUID, seq-preset-*, or null to unbind)", maxLength: BeanMetadataStore.maxCurveIdChars),
            "defaultDoseGrams": McpSchema.nullableNumber("Default dose in grams (null to clear in edit_bean_batch)", minimum: 0.1, maximum: Double(BeanMetadataStore.maxDoseMg) / 1_000.0),
            "lastGrind": McpSchema.nullableString("Last grind setting note (null to clear in edit_bean_batch)", maxLength: BeanMetadataStore.maxGrindChars),
            "rating": McpSchema.nullableInteger("Bean rating (1..5, or null to clear in edit_bean_batch)"),
            "brewNotes": McpSchema.string("Brewing notes", maxLength: BeanMetadataStore.maxBrewNotesChars),
            "lotCode": McpSchema.string("Batch lot code", maxLength: BeanMetadataStore.maxLotCodeChars),
            "priceYuan": McpSchema.number("Batch price in major currency units", minimum: 0.01, maximum: Double(BeanMetadataStore.maxPriceCents) / 100.0),
            "priceCents": McpSchema.integer("Batch price in minor currency units", minimum: 1, maximum: BeanMetadataStore.maxPriceCents),
            "currency": McpSchema.string("ISO currency code (default CNY)", maxLength: BeanMetadataStore.maxCurrencyChars),
            "storageStatus": McpSchema.string("Storage status", enumValues: ["STOCK", "CHILLED", "FROZEN", "TRANSIT", "DONE"]),
            "remark": McpSchema.string("Batch remark", maxLength: BeanMetadataStore.maxRemarkChars),
        ])

        let curveSchema = McpSchema.object(required: ["operation", "curve"], additionalProperties: false, properties: [
            "operation": McpSchema.string("Curve operation", enumValues: ["create", "replace", "copy_from_factory"]),
            "targetId": McpSchema.string("Required for replace: exact draft-UUID from list_curves (anti-degradation: cannot replace schema 4 with schema 1-3)", maxLength: 80),
            "sourceId": McpSchema.string("Required for copy_from_factory: exact factory-v3-001..100 or adv-preset-*", maxLength: 80),
            "curve": McpSchema.rawObject("Complete openhoyi.local-curve JSON object without id (legacy schema 1/2/3 or advanced schema 4 with advancedProfile and 1..20 stages, omitting configuration)"),
        ])

        let sequenceSchema = McpSchema.object(required: ["operation", "sequence"], additionalProperties: false, properties: [
            "operation": McpSchema.string("Sequence operation", enumValues: ["create", "replace", "copy_from_preset"]),
            "targetId": McpSchema.string("Required for replace: exact seq-UUID", maxLength: 80),
            "sourceId": McpSchema.string("Required for copy_from_preset: exact seq-preset-*", maxLength: 80),
            "sequence": McpSchema.rawObject("Complete openhoyi.curve-sequence JSON object without id (advanced schema 4 and adv-preset-* curves are not allowed in sequences)"),
        ])

        return [
            // A. Device Status & Context (2 read)
            McpToolDescriptor(
                name: "get_current_status",
                title: "Get Current Machine & Scale Status",
                description: "Read denoised connection status, sleepState, telemetryFresh/age, observedMode, pressure/temperature/flow/water, structured machine alarms, and Bluetooth scale readings.",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(),
                annotations: readAnn
            ),
            McpToolDescriptor(
                name: "get_machine_context",
                title: "Get Machine Target Settings & Preset Slots",
                description: "Read denoised machine connection status, target boiler settings, weekly sleep schedule, structured alarms, and Home preset slots A-D (kind: factory, local, advanced_preset, sequence, or empty).",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(),
                annotations: readAnn
            ),
            // B. Extraction History, Samples, Events & Reviews (4 read + 1 propose + 1 write:notes)
            McpToolDescriptor(
                name: "list_extraction_history",
                title: "List Extraction History",
                description: "Read bounded recent extraction summaries (authoritative status, stopReason, curveId, curveName, slot, slotLabel, duration, finalWeightGrams, review notes, rating, linked bean, smoothed physicsDiagnostics summary, and exact shotId selectors) with optional curveId/beanId/beanQuery/sinceMs/updatedSinceMs filters.",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(properties: [
                    "curveId": McpSchema.string("Optional exact curve ID filter", maxLength: 80),
                    "beanId": McpSchema.string("Optional exact bean ID filter from list_beans", maxLength: 80),
                    "beanQuery": McpSchema.string("Optional case-insensitive bean name substring filter", maxLength: 100),
                    "sinceMs": McpSchema.integer("Optional lower bound Unix epoch ms for shot start time", minimum: 0),
                    "updatedSinceMs": McpSchema.integer("Optional lower bound Unix epoch ms for shot completion or review note update", minimum: 0),
                    "offset": McpSchema.integer("Page offset (0..500)", minimum: 0, maximum: 500),
                    "limit": McpSchema.integer(
                        "Items per page (1..200, default 50)",
                        minimum: 1,
                        maximum: Int64(DomainReadOnlyQuery.extractionHistoryMaxLimit)
                    ),
                ]),
                annotations: readAnn
            ),
            McpToolDescriptor(
                name: "get_extraction_samples",
                title: "Get Saved Extraction Samples",
                description: "Read saved historical in-shot (0x80) time-series samples for one exact shotId as fixed 12-column columns+rows arrays plus smoothed physicsDiagnostics summary. Check list_extraction_history for authoritative completion status, stopReason, curveId, and slotLabel.",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(required: ["shotId"], properties: [
                    "shotId": McpSchema.string("Exact shotId obtained from list_extraction_history", maxLength: 64),
                    "offset": McpSchema.integer("Sample row offset (0..2000)", minimum: 0, maximum: Int64(ExtractionSamplesProjection.maxPoints)),
                    "limit": McpSchema.integer("Sample rows per page (1..500)", minimum: 1, maximum: Int64(ExtractionSamplesProjection.maxLimit)),
                ]),
                annotations: readAnn
            ),
            McpToolDescriptor(
                name: "get_shot_ai_review",
                title: "Get Built-in Automatic Shot AI Review",
                description: "Read the 3-line automatic AI extraction review stored locally for an exact shotId, if one was generated.",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(required: ["shotId"], properties: [
                    "shotId": McpSchema.string("Exact shotId from list_extraction_history", maxLength: 64),
                ]),
                annotations: readAnn
            ),
            McpToolDescriptor(
                name: "list_recent_events",
                title: "List Recent OpenHOYI Events",
                description: "Read sequenced business events after an optional sequence cursor sinceSeq.",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(properties: [
                    "sinceSeq": McpSchema.integer("Return events with seq > sinceSeq (default 0)", minimum: 0),
                    "limit": McpSchema.integer("Maximum events to return (1..100, default 30)", minimum: 1, maximum: 100),
                ]),
                annotations: readAnn
            ),
            McpToolDescriptor(
                name: "propose_brew_review",
                title: "Propose Brew Review Draft (Requires App Confirmation)",
                description: "Queue a brew review/tasting note proposal in the OpenHOYI Pending Proposals inbox. Never saves silently.",
                requiredScope: .propose,
                isMutating: true,
                inputSchema: reviewSchema,
                annotations: proposeAnn
            ),
            McpToolDescriptor(
                name: "update_brew_review",
                title: "Update Brew Review Notes & Rating",
                description: "Directly update an existing shot's notes and rating in BrewJournal, refreshing notesUpdatedAtMs and emitting shot.updated.",
                requiredScope: .writeNotes,
                isMutating: true,
                inputSchema: reviewSchema,
                annotations: writeAnn
            ),
            // C. Bean Inventory & Batches (3 read + 1 propose + 3 write:beans)
            McpToolDescriptor(
                name: "list_beans",
                title: "List Bean Inventory",
                description: "Read bounded coffee bean batches (pinned first), remaining weight (g), storageStatus, specialty v3 attributes, and active prepared dose.",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(properties: [
                    "query": McpSchema.string("Optional search query", maxLength: 100),
                    "includeEmpty": McpSchema.boolean("Include empty/archived batches when true"),
                    "storageStatus": McpSchema.string("Optional exact status filter", enumValues: ["STOCK", "CHILLED", "FROZEN", "TRANSIT", "DONE"]),
                    "offset": McpSchema.integer("Page offset (0..500)", minimum: 0, maximum: 500),
                    "limit": McpSchema.integer("Items per page (1..10, default 10)", minimum: 1, maximum: 10),
                ]),
                annotations: readAnn
            ),
            McpToolDescriptor(
                name: "get_bean_detail",
                title: "Get Complete Bean Batch Archive Detail",
                description: "Read complete untruncated specialty coffee archive details for one exact batchId.",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(required: ["batchId"], properties: [
                    "batchId": McpSchema.string("Exact batchId obtained from list_beans", maxLength: 80),
                ]),
                annotations: readAnn
            ),
            McpToolDescriptor(
                name: "list_bean_ledger",
                title: "List Bean Inventory Stock Ledger",
                description: "Read bounded coffee bean stock ledger events (ADD, CONSUME, ADJUST) in reverse chronological order.",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(properties: [
                    "batchId": McpSchema.string("Optional exact batchId filter", maxLength: 80),
                    "offset": McpSchema.integer("Page offset (0..500)", minimum: 0, maximum: 500),
                    "limit": McpSchema.integer("Items per page (1..100, default 25)", minimum: 1, maximum: 100),
                ]),
                annotations: readAnn
            ),
            McpToolDescriptor(
                name: "propose_bean_entry",
                title: "Propose Bean / Batch Entry Draft (Requires App Confirmation)",
                description: "Queue a bean creation, batch addition, edit, or flavor update proposal in the Pending Proposals inbox. defaultCurveId accepts draft-*, adv-preset-*, factory-v3-*, seq-*, seq-preset-*, or null to unbind. Never saves silently.",
                requiredScope: .propose,
                isMutating: true,
                inputSchema: beanSchema,
                annotations: proposeAnn
            ),
            McpToolDescriptor(
                name: "upsert_bean_batch",
                title: "Create or Update Coffee Bean Batch",
                description: "Directly create/add/edit a coffee bean batch or update flavor notes via BeanInventoryStore and BeanMetadataStore. defaultCurveId accepts draft-*, adv-preset-*, factory-v3-*, seq-*, seq-preset-*, or null to unbind.",
                requiredScope: .writeBeans,
                isMutating: true,
                inputSchema: beanSchema,
                annotations: writeAnn
            ),
            McpToolDescriptor(
                name: "adjust_bean_stock",
                title: "Adjust or Consume Bean Batch Stock",
                description: "Directly adjust or consume stock on an exact batchId via BeanInventoryStore's idempotent ledger. Rejects negative balance.",
                requiredScope: .writeBeans,
                isMutating: true,
                inputSchema: McpSchema.object(required: ["batchId", "mode"], properties: [
                    "batchId": McpSchema.string("Exact batchId from list_beans", maxLength: 80),
                    "mode": McpSchema.string("Ledger operation kind", enumValues: ["adjust", "consume"]),
                    "deltaGrams": McpSchema.number("For mode='adjust': non-zero grams change", minimum: -100_000.0, maximum: 100_000.0),
                    "amountGrams": McpSchema.number("For mode='consume': positive grams consumed", minimum: 0.01, maximum: 100_000.0),
                    "reason": McpSchema.string("Reason for adjustment", maxLength: 300),
                    "clientRequestId": McpSchema.string("Optional idempotency key", maxLength: 80),
                ]),
                annotations: destructiveWriteAnn
            ),
            McpToolDescriptor(
                name: "set_prepared_dose",
                title: "Set or Clear Active Prepared Bean Dose",
                description: "Prepare a coffee bean batch and dose (grams) for the next extraction, or clear when clear=true.",
                requiredScope: .writeBeans,
                isMutating: true,
                inputSchema: McpSchema.object(properties: [
                    "clear": McpSchema.boolean("Set true to cancel/clear the active prepared dose"),
                    "batchId": McpSchema.string("Exact batchId from list_beans", maxLength: 80),
                    "doseGrams": McpSchema.number("Dose weight in grams", minimum: 0.1, maximum: 500.0),
                ]),
                annotations: writeAnn
            ),
            McpToolDescriptor(
                name: "set_default_bean",
                title: "Set or Clear Default Auto-Deduct Coffee Bean",
                description: "Configure the default coffee bean (with optional preferredBatchId and doseGrams) used for automatic brew deduction, or clear when clear=true.",
                requiredScope: .writeBeans,
                isMutating: true,
                inputSchema: McpSchema.object(properties: [
                    "clear": McpSchema.boolean("Set true to clear the default bean configuration"),
                    "beanId": McpSchema.string("Exact beanId from list_beans", maxLength: 80),
                    "preferredBatchId": McpSchema.nullableString("Optional preferred active batchId belonging to beanId", maxLength: 80),
                    "batchId": McpSchema.nullableString("Alias for preferredBatchId", maxLength: 80),
                    "doseGrams": McpSchema.number("Optional default dose weight in grams", minimum: 0.1, maximum: Double(BeanMetadataStore.maxDoseMg) / 1_000.0),
                ]),
                annotations: writeAnn
            ),
            McpToolDescriptor(
                name: "delete_bean_batch",
                title: "Soft-Delete Coffee Bean Batch",
                description: "Soft-delete an inactive coffee bean batch by exact batchId, preserving immutable ledger history and rolling over or clearing default bean if affected.",
                requiredScope: .writeBeans,
                isMutating: true,
                inputSchema: McpSchema.object(required: ["batchId"], properties: [
                    "batchId": McpSchema.string("Exact batchId from list_beans", maxLength: 80),
                ]),
                annotations: destructiveWriteAnn
            ),
            // D. Curves & Sequences (4 read + 2 propose + 2 write:curves)
            McpToolDescriptor(
                name: "list_curves",
                title: "List Espresso & Pour-Over Curves",
                description: "Read bounded curves ordered as local custom curves (draft-UUID, legacy schema 1-3 and advanced schema 4 with 1..20 stages), built-in advanced presets (adv-preset-*, origin=advanced_preset), and bundled factory curves (factory-v3-001..100). Schema 4 bloom stages omit targetBar and targetMlPerSecond.",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(properties: [
                    "query": McpSchema.string("Optional search by curve name or ID", maxLength: 100),
                    "offset": McpSchema.integer("Page offset (0..500)", minimum: 0, maximum: 500),
                    "limit": McpSchema.integer("Items per page (1..10, default 10)", minimum: 1, maximum: 10),
                ]),
                annotations: readAnn
            ),
            McpToolDescriptor(
                name: "get_curve_document",
                title: "Get Complete Curve Document or Preset/Factory Copy Template",
                description: "Primary read-only tool to inspect target brew temperature, target beverage weight/yield, and full 1..20 stage recipe for editable local custom curves (draft-UUID, with isAdvanced=true for schema 4), built-in advanced presets (adv-preset-*, origin=advanced_preset, read-only schema 4 copyTemplate), and bundled factory curves (factory-v3-001..100, read-only copyTemplate).",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(required: ["id"], properties: [
                    "id": McpSchema.string("Exact draft-UUID, adv-preset-*, or factory-v3-001..100 curve ID", maxLength: 80),
                ]),
                annotations: readAnn
            ),
            McpToolDescriptor(
                name: "list_curve_sequences",
                title: "List Multi-Pour / Curve Sequences",
                description: "Read bounded multi-pour / multi-curve choreography sequences (built-in presets and user sequences).",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(properties: [
                    "query": McpSchema.string("Optional search by sequence name, note or ID", maxLength: 100),
                    "mode": McpSchema.string("Optional exact mode filter", enumValues: ["auto-pour", "custom-group"]),
                    "offset": McpSchema.integer("Page offset (0..500)", minimum: 0, maximum: 500),
                    "limit": McpSchema.integer("Items per page (1..10, default 10)", minimum: 1, maximum: 10),
                ]),
                annotations: readAnn
            ),
            McpToolDescriptor(
                name: "get_curve_sequence_document",
                title: "Get Complete Curve Sequence Document",
                description: "Read one exact multi-pour / multi-curve sequence document or preset copy template by ID.",
                requiredScope: .read,
                isMutating: false,
                inputSchema: McpSchema.object(required: ["id"], properties: [
                    "id": McpSchema.string("Exact sequence ID from list_curve_sequences", maxLength: 80),
                ]),
                annotations: readAnn
            ),
            McpToolDescriptor(
                name: "propose_custom_curve",
                title: "Propose Custom Curve Draft (Requires App Confirmation)",
                description: "Validate and queue a local custom curve proposal (legacy schema 1-3 or advanced schema 4 with 1..20 stages; copy_from_factory accepts factory-v3-* and adv-preset-*) in the Pending Proposals inbox. Anti-degradation: rejects replacing an existing schema 4 curve with schema 1-3. Never saves silently.",
                requiredScope: .propose,
                isMutating: true,
                inputSchema: curveSchema,
                annotations: proposeAnn
            ),
            McpToolDescriptor(
                name: "propose_curve_sequence",
                title: "Propose Curve Sequence Draft (Requires App Confirmation)",
                description: "Validate and queue a multi-pour / multi-curve sequence proposal in the Pending Proposals inbox. Advanced curves (schema 4 / adv-preset-*) cannot be used in curve sequences. Never saves silently.",
                requiredScope: .propose,
                isMutating: true,
                inputSchema: sequenceSchema,
                annotations: proposeAnn
            ),
            McpToolDescriptor(
                name: "save_custom_curve",
                title: "Save Custom Curve Directly to Local Draft Library",
                description: "Validate against strict pressure/flow/hot-switch safety policy (legacy schema 1-3 and advanced schema 4 with 1..20 stages; copy_from_factory accepts factory-v3-* and adv-preset-*; anti-degradation rejects replacing schema 4 with schema 1-3) and save a local custom curve (draft-UUID) directly to CustomCurveStore.",
                requiredScope: .writeCurves,
                isMutating: true,
                inputSchema: curveSchema,
                annotations: destructiveWriteAnn
            ),
            McpToolDescriptor(
                name: "save_curve_sequence",
                title: "Save Curve Sequence Directly to Local Library",
                description: "Validate and save a local multi-pour/curve sequence (seq-UUID) directly to CurveSequenceStore. Advanced curves (schema 4 / adv-preset-*) cannot be used in curve sequences.",
                requiredScope: .writeCurves,
                isMutating: true,
                inputSchema: sequenceSchema,
                annotations: destructiveWriteAnn
            ),
            // Proposal Status (1 propose read-only)
            McpToolDescriptor(
                name: "get_proposal_status",
                title: "Get External Proposal Confirmation Status",
                description: "Check whether a queued proposal is still pending, accepted, dismissed, or expired.",
                requiredScope: .propose,
                isMutating: false,
                inputSchema: McpSchema.object(required: ["proposalId"], properties: [
                    "proposalId": McpSchema.string("Exact proposalId returned by a propose_* tool", maxLength: 64),
                ]),
                annotations: readAnn
            ),
            // E. Gated Device Control (2 control)
            McpToolDescriptor(
                name: "disconnect_device",
                title: "Disconnect Bluetooth Device",
                description: "Safely disconnect a Bluetooth device link (coffee/scale with 5m auto-reconnect pause; safe idempotent no-op for label_printer/receipt_printer). Never sends hardware power/stop commands.",
                requiredScope: .controlDevice,
                isMutating: true,
                inputSchema: McpSchema.object(required: ["device"], properties: [
                    "device": McpSchema.string("Target Bluetooth device type to disconnect", enumValues: McpDeviceKind.allWires),
                ]),
                annotations: disconnectAnn
            ),
            McpToolDescriptor(
                name: "sleep_coffee_machine",
                title: "Put Coffee Machine to Sleep (Idle Only)",
                description: "Send gated immediate-sleep command to the connected HOYI coffee machine ONLY when READY, fresh awake IDLE, zero blocking alarms (0xBFFF), and zero active extraction/preheat/writes/recovery. BLE link remains connected.",
                requiredScope: .controlPower,
                isMutating: true,
                inputSchema: McpSchema.object(),
                annotations: powerAnn
            ),
        ]
    }

    // MARK: - Shared Physics Diagnostics Resolution (Read-Only)

    private func resolvePhysicsCurveReference(
        curveId: String?,
        customById: [String: CustomCurveDocument]? = nil
    ) async -> ShotPhysicsCurveReference? {
        guard let curveId, !curveId.isEmpty else { return nil }
        if let factory = factoryCatalog.curve(id: curveId) {
            return ShotPhysicsCurveReference(factoryCurve: factory)
        }
        if let presetDoc = Self.resolveAdvancedPresetDocument(id: curveId) {
            return ShotPhysicsCurveReference(customDocument: presetDoc)
        }
        if let cachedCustom = customById?[curveId] {
            return ShotPhysicsCurveReference(customDocument: cachedCustom)
        }
        if let custom = await customCurves.find(id: curveId) {
            return ShotPhysicsCurveReference(customDocument: custom)
        }
        return nil
    }

    private func computePhysicsDiagnosticsMap(
        entries: [BrewJournalEntry],
        curveId: String?,
        beanId: String?,
        beanQuery: String?,
        beanDisplayNames: [String: String],
        sinceMs: Int64?,
        updatedSinceMs: Int64?,
        offset: Int,
        limit: Int,
        customById: [String: CustomCurveDocument]
    ) async -> [String: ShotPhysicsSummary] {
        let query = beanQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let matching = entries.filter { entry in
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
            guard let samples = try? await shotHistory.loadSamples(id: shotId),
                  !samples.isEmpty else {
                continue
            }
            let cId = entry.observation.curveId
            let curveRef: ShotPhysicsCurveReference?
            if let cached = curveCache[cId] {
                curveRef = cached
            } else {
                let resolved = await resolvePhysicsCurveReference(curveId: cId, customById: customById)
                curveCache[cId] = resolved
                curveRef = resolved
            }
            result[shotId] = ShotPhysicsDiagnostics.analyze(points: samples, curve: curveRef).summary
        }
        return result
    }
}
