import Foundation
import HoyiProtocol
import HoyiSession

public enum PresetSlotError: Error, Equatable, Sendable {
    case invalidSlot(Int)
}

public enum CurveLibraryError: Error, Equatable, Sendable {
    case preferencesUnavailable
}

/// Unified entry across factory curves, built-in advanced presets, custom curves,
/// preset sequences, and user sequences.
public struct CurveLibraryItem: Equatable, Sendable {
    public let id: String
    public let name: String
    public let category: String
    public let details: String
    public let controlProfile: CurveProfile?
    public let factoryCurve: FactoryCurve?
    public let customDocument: CustomCurveDocument?
    public let sequenceDocument: CurveSequenceDocument?

    /// `true` when this item represents one of the read-only built-in `adv-preset-*` templates.
    public var isBuiltInAdvancedPreset: Bool {
        guard let customDocument else { return false }
        return customDocument.isBuiltInPreset && customDocument.isAdvancedMode
    }

    /// `true` when this item is an Advanced Mode (Schema 4 / hot-switch) curve, either built-in or user-authored.
    public var isAdvancedCurve: Bool {
        customDocument?.isAdvancedMode == true
    }

    public init(
        id: String,
        name: String,
        category: String,
        details: String,
        controlProfile: CurveProfile?,
        factoryCurve: FactoryCurve? = nil,
        customDocument: CustomCurveDocument? = nil,
        sequenceDocument: CurveSequenceDocument? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.details = details
        self.controlProfile = controlProfile
        self.factoryCurve = factoryCurve
        self.customDocument = customDocument
        self.sequenceDocument = sequenceDocument
    }
}

/// Local quick-start slot binding codec matching Android `PresetSlots`.
/// Mutable `draft-` and user `seq-` IDs receive a `#<uuid>` instance suffix;
/// factory curves, read-only `seq-preset-*`, and read-only `adv-preset-*` IDs stay bare.
public enum PresetSlots {
    public static let empty = "empty"
    public static let userFacingSlots = 1...4
    public static let persistedSlots = 1...5

    private static let factoryIdRegex = try! NSRegularExpression(
        pattern: #"\Afactory-v3-(00[1-9]|0[1-9][0-9]|100)\z"#
    )

    public enum Route: Equatable, Sendable {
        case ready(curveId: String, wireSlot: Int, selectCurve: Bool)
        case missing
        case unavailable
    }

    public static func label(slot: Int) throws -> String {
        guard userFacingSlots.contains(slot) else {
            throw PresetSlotError.invalidSlot(slot)
        }
        let scalar = UnicodeScalar(0x41 + slot - 1)!
        return String(scalar)
    }

    public static func requireSlot(_ slot: Int) throws {
        guard persistedSlots.contains(slot) else {
            throw PresetSlotError.invalidSlot(slot)
        }
    }

    public static func key(slot: Int) throws -> String {
        try requireSlot(slot)
        return "slot_\(slot)"
    }

    public static func bind(id: String) -> String {
        if id.hasPrefix("draft-") || CurveSequenceDocument.isUserId(id) {
            return "\(id)#\(UUID().uuidString.lowercased())"
        }
        return id
    }

    public static func curveId(
        slot: Int,
        raw: String?,
        clearedBindingResolver: ((Int, String?) -> String?)? = nil
    ) throws -> String {
        try requireSlot(slot)
        let binding = clearedBindingResolver?(slot, raw) ?? raw
        let value = binding.map { text -> String in
            if let hash = text.firstIndex(of: "#") {
                return String(text[..<hash])
            }
            return text
        }
        if value == empty {
            return empty
        }
        if let value, isRecognizedCurveReference(value) {
            return value
        }
        return "factory-v3-00\(slot)"
    }

    public static func curveId(
        slot: Int,
        raw: String?,
        library: CurveLibrary
    ) async throws -> String {
        try requireSlot(slot)
        let binding = await library.presetBinding(slot: slot, stored: raw)
        return try curveId(slot: slot, raw: binding)
    }

    public static func route(
        slot: Int,
        stored: String?,
        library: CurveLibrary
    ) async throws -> Route {
        let id = try await curveId(slot: slot, raw: stored, library: library)
        if id == empty {
            return .missing
        }
        if CurveSequenceDocument.isSequenceId(id) {
            guard let item = await library.find(id: id) else {
                return .missing
            }
            guard item.sequenceDocument != nil, await library.canStart(item) else {
                return .unavailable
            }
            return .ready(curveId: id, wireSlot: 7, selectCurve: true)
        }
        if AdvancedCurveProfile.isPresetId(id) {
            guard let item = await library.find(id: id) else {
                return .missing
            }
            guard item.customDocument != nil, await library.canStart(item) else {
                return .unavailable
            }
            return .ready(curveId: id, wireSlot: 7, selectCurve: true)
        }
        if !id.hasPrefix("draft-") {
            return .ready(curveId: id, wireSlot: slot, selectCurve: false)
        }
        guard let item = await library.find(id: id) else {
            return .missing
        }
        guard item.customDocument != nil, await library.canStart(item) else {
            return .unavailable
        }
        return .ready(curveId: id, wireSlot: 7, selectCurve: true)
    }

    public static func canAssign(_ item: CurveLibraryItem, library: CurveLibrary) async -> Bool {
        guard item.factoryCurve != nil || item.customDocument != nil || item.sequenceDocument != nil else {
            return false
        }
        return await library.canStart(item)
    }

    public static func isRecognizedCurveReference(_ value: String) -> Bool {
        if value.hasPrefix("draft-")
            || CurveSequenceDocument.isSequenceId(value)
            || AdvancedCurveProfile.isPresetId(value) {
            return true
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return factoryIdRegex.firstMatch(in: value, options: [], range: range) != nil
    }
}

/// Unified read/resolve facade across the 100 factory curves, 4 built-in advanced presets,
/// user custom curves (Schema 1–4), 10 built-in pour-over preset sequences, and user sequences.
public actor CurveLibrary {
    private let verifiedFactoryItems: [CurveLibraryItem]
    private let builtInAdvancedItems: [CurveLibraryItem]
    private let proof: FactoryWireProof?
    private let customCurveStore: CustomCurveStore?
    private let sequenceStore: CurveSequenceStore?
    private let presetSequenceItems: [CurveLibraryItem]
    private let preferencesStore: PreferencesStore?
    private let enableCustomPressureExecution: Bool

    public init(
        factoryCatalog: BundledFactoryCurveCatalog,
        customCurveStore: CustomCurveStore? = nil,
        sequenceStore: CurveSequenceStore? = nil,
        presetSequences: [CurveSequenceDocument] = CurveSequenceCatalog.allPresets,
        advancedPresets: [CustomCurveDocument] = AdvancedCurveCatalog.builtInDocuments(),
        preferencesStore: PreferencesStore? = nil,
        enableCustomPressureExecution: Bool = false
    ) {
        self.init(
            factory: factoryCatalog.curves,
            proof: factoryCatalog.wireProof,
            customCurveStore: customCurveStore,
            sequenceStore: sequenceStore,
            presetSequences: presetSequences,
            advancedPresets: advancedPresets,
            preferencesStore: preferencesStore,
            enableCustomPressureExecution: enableCustomPressureExecution
        )
    }

    public init(
        factory: [FactoryCurve],
        proof: FactoryWireProof? = nil,
        customCurveStore: CustomCurveStore? = nil,
        sequenceStore: CurveSequenceStore? = nil,
        presetSequences: [CurveSequenceDocument] = CurveSequenceCatalog.allPresets,
        advancedPresets: [CustomCurveDocument] = AdvancedCurveCatalog.builtInDocuments(),
        preferencesStore: PreferencesStore? = nil,
        enableCustomPressureExecution: Bool = false
    ) {
        self.proof = proof
        self.customCurveStore = customCurveStore
        self.sequenceStore = sequenceStore
        self.preferencesStore = preferencesStore
        self.enableCustomPressureExecution = enableCustomPressureExecution

        let proofAvailable = proof != nil
        self.verifiedFactoryItems = factory.map { curve in
            let weightText = curve.weightTenthsGram == 0
                ? "不使用"
                : String(format: "%.1f g", locale: Locale(identifier: "en_US_POSIX"), Double(curve.weightTenthsGram) / 10.0)
            let targetsText = curve.targets.prefix(curve.segmentCount).map(String.init).joined(separator: " / ")
            let flowsText = curve.segmentFlowMl.prefix(curve.segmentCount).map(String.init).joined(separator: " / ")
            let statusLine = proofAvailable ? "启动报文对照通过，待实机验收" : "报文校验不可用，仅供浏览"
            let details = """
            旧版工厂曲线 v3 · \(statusLine)
            温度 \(curve.temperatureC) °C · 水量 \(curve.flowMl) ml · \(curve.segmentCount) 段
            目标重量 \(weightText)
            分段目标 \(targetsText)
            分段水量 \(flowsText) ml

            \(curve.tips)
            """
            return CurveLibraryItem(
                id: curve.id,
                name: curve.name,
                category: Self.categoryName(for: curve.category),
                details: details,
                controlProfile: nil,
                factoryCurve: curve
            )
        }

        self.builtInAdvancedItems = advancedPresets.compactMap { doc in
            guard doc.isBuiltInPreset, doc.isAdvancedMode, (try? doc.validate()) != nil else {
                return nil
            }
            return CurveLibraryItem(
                id: doc.id,
                name: doc.name,
                category: doc.category ?? "中烘",
                details: "",
                controlProfile: nil,
                customDocument: doc
            )
        }

        self.presetSequenceItems = presetSequences.map { doc in
            CurveLibraryItem(
                id: doc.id,
                name: doc.name,
                category: CurveSequenceStore.categoryKey,
                details: "",
                controlProfile: nil,
                sequenceDocument: doc
            )
        }
    }

    public func legacyVerifiedStartFrames() -> Set<String> {
        proof?.allowedFrames() ?? []
    }

    public func builtInAdvancedPresetItems() -> [CurveLibraryItem] {
        builtInAdvancedItems
    }

    public func items() async -> [CurveLibraryItem] {
        let customItems = (await customCurveStore?.items() ?? []).filter { item in
            guard let doc = item.customDocument else { return false }
            return item.id == doc.id
                && item.controlProfile == nil
                && item.factoryCurve == nil
                && item.sequenceDocument == nil
                && !doc.isBuiltInPreset
                && item.id.hasPrefix("draft-")
        }
        let userSequenceItems = (await sequenceStore?.items() ?? []).filter { item in
            guard let doc = item.sequenceDocument else { return false }
            return item.id == doc.id
                && item.controlProfile == nil
                && item.factoryCurve == nil
                && item.customDocument == nil
                && CurveSequenceDocument.isSequenceId(item.id)
        }
        return verifiedFactoryItems + builtInAdvancedItems + customItems + presetSequenceItems + userSequenceItems
    }

    public func find(id: String) async -> CurveLibraryItem? {
        await items().first { $0.id == id }
    }

    public func presetBinding(slot: Int, stored: String?) async -> String? {
        guard let stored else { return nil }
        if let customCurveStore,
           await customCurveStore.presetBinding(slot: slot, stored: stored) == PresetSlots.empty {
            return PresetSlots.empty
        }
        if let sequenceStore,
           await sequenceStore.presetBinding(slot: slot, stored: stored) == PresetSlots.empty {
            return PresetSlots.empty
        }
        return stored
    }

    /// Reads `curves.selected` with one-way migration from legacy `presets.active_curve_id`
    /// delegated to `PreferencesStore.migrateLegacyActiveCurveIfNeeded()`.
    public func selectedCurveId() async throws -> String? {
        guard let preferencesStore else {
            return nil
        }
        return try await preferencesStore.migrateLegacyActiveCurveIfNeeded()
    }

    public func selectCurve(id: String) async throws {
        guard let preferencesStore else {
            throw CurveLibraryError.preferencesUnavailable
        }
        var entries = try await preferencesStore.readEntries(group: .curves)
        entries["selected"] = .string(id)
        try await preferencesStore.writeEntries(entries, group: .curves)
    }

    public func canStart(_ item: CurveLibraryItem) async -> Bool {
        if let sequence = item.sequenceDocument {
            guard enableCustomPressureExecution,
                  await find(id: item.id) == item else {
                return false
            }
            return Self.firstStepProfile(for: sequence, scaleConnected: false) != nil
        }
        if let custom = item.customDocument {
            guard enableCustomPressureExecution,
                  await find(id: item.id) == item else {
                return false
            }
            return CustomCurveAdapter.profile(custom, scaleConnected: false) != nil
        }
        return !item.id.hasPrefix("draft-")
            && !CurveSequenceDocument.isSequenceId(item.id)
            && !AdvancedCurveProfile.isPresetId(item.id)
            && item.factoryCurve != nil
            && proof != nil
    }

    public func resolve(
        id: String,
        scaleConnected: Bool,
        slot: Int = 7,
        targetOverrideHundredthsGram: Int? = nil
    ) async -> CurveProfile? {
        guard let item = await find(id: id) else { return nil }
        if let sequence = item.sequenceDocument {
            guard enableCustomPressureExecution, slot == 7 else { return nil }
            return Self.firstStepProfile(for: sequence, scaleConnected: scaleConnected)
        }
        if let custom = item.customDocument {
            guard enableCustomPressureExecution, slot == 7 else { return nil }
            return CustomCurveAdapter.profile(
                custom,
                scaleConnected: scaleConnected,
                slot: slot,
                targetOverrideHundredthsGram: targetOverrideHundredthsGram
            )
        }
        if item.id.hasPrefix("draft-")
            || CurveSequenceDocument.isSequenceId(item.id)
            || AdvancedCurveProfile.isPresetId(item.id) {
            return nil
        }
        guard let curve = item.factoryCurve,
              (1...5).contains(slot) || slot == 7,
              let profile = try? FactoryCurveAdapter.profile(curve, scaleConnected: scaleConnected, slot: slot),
              proof?.validated(profile) == true else {
            return nil
        }
        return profile
    }

    public func validated(_ profile: CurveProfile) async -> Bool {
        if profile.id.hasPrefix("draft-")
            || CurveSequenceDocument.isSequenceId(profile.id)
            || AdvancedCurveProfile.isPresetId(profile.id) {
            guard let scaleMode = profile.scaleMode else { return false }
            return await resolve(id: profile.id, scaleConnected: scaleMode, slot: profile.parameters.slot) == profile
        }
        return proof?.validated(profile) == true
    }

    public func permitsSequenceParameters(
        _ sequence: CurveSequenceDocument,
        parameters: StartParameters
    ) -> Bool {
        guard parameters.slot == 7 else { return false }
        let runs = sequence.buildRuns()
        guard let initialTemp = runs.first?.desiredTemperatureC else { return false }
        return runs.contains { run in
            if run.parameters == parameters {
                return true
            }
            guard run.desiredTemperatureC < initialTemp,
                  (run.desiredTemperatureC...(initialTemp + 2)).contains(parameters.temperatureC) else {
                return false
            }
            var adjusted = run.parameters
            adjusted.temperatureC = parameters.temperatureC
            return adjusted == parameters
        }
    }

    public func permitsCustomPressureStart(
        selectedId: String?,
        parameters: StartParameters
    ) async -> Bool {
        guard let selectedId else { return false }
        if CurveSequenceDocument.isSequenceId(selectedId) {
            guard CustomPressureStartPolicy.permits(parameters),
                  let sequence = await find(id: selectedId)?.sequenceDocument else {
                return false
            }
            return permitsSequenceParameters(sequence, parameters: parameters)
        }
        guard selectedId.hasPrefix("draft-"),
              parameters.slot == 7,
              CustomPressureStartPolicy.permits(parameters),
              enableCustomPressureExecution,
              let document = await find(id: selectedId)?.customDocument,
              document.configuration == nil,
              !document.isAdvancedMode else {
            return false
        }
        return [false, true].contains { scaleConnected in
            CustomCurveAdapter.profile(document, scaleConnected: scaleConnected, slot: 7)?.parameters == parameters
        }
    }

    public func permitsCustomStart(
        selectedId: String?,
        parameters: StartParameters
    ) async -> Bool {
        guard let selectedId else { return false }
        if CurveSequenceDocument.isSequenceId(selectedId) {
            guard let sequence = await find(id: selectedId)?.sequenceDocument else {
                return false
            }
            guard CustomCurveStartPolicy.permits(parameters)
                || CustomPressureStartPolicy.permits(parameters) else {
                return false
            }
            return permitsSequenceParameters(sequence, parameters: parameters)
        }
        guard (selectedId.hasPrefix("draft-") || AdvancedCurveProfile.isPresetId(selectedId)),
              parameters.slot == 7,
              enableCustomPressureExecution,
              let document = await find(id: selectedId)?.customDocument else {
            return false
        }
        if let advanced = document.advancedProfile {
            return advanced.permitsHotSwitchParameters(
                temperatureC: document.temperatureC,
                parameters: parameters
            )
        }
        if document.configuration == nil {
            guard CustomPressureStartPolicy.permits(parameters) else { return false }
        } else {
            guard CustomCurveStartPolicy.permits(parameters) else { return false }
        }
        return [false, true].contains { scaleConnected in
            CustomCurveAdapter.profile(document, scaleConnected: scaleConnected, slot: 7)?.parameters == parameters
        }
    }

    public static func categoryName(for raw: String) -> String {
        switch raw {
        case "dark": return "深烘"
        case "medium": return "中烘"
        case "light": return "浅烘"
        case "super": return "超萃"
        default: return "其它"
        }
    }

    private static func firstStepProfile(
        for sequence: CurveSequenceDocument,
        scaleConnected: Bool
    ) -> CurveProfile? {
        guard (try? sequence.validate()) != nil,
              let first = sequence.buildRuns().first else {
            return nil
        }
        let effectiveTarget = scaleConnected ? sequence.targetHundredthsGram : 0
        return CurveProfile(
            id: sequence.id,
            name: sequence.name,
            endMode: effectiveTarget > 0 ? "达到总目标液重或完成全部编排段后结束" : "按各段设定水量依次自动完成",
            targetHundredthsGram: effectiveTarget,
            parameters: first.parameters,
            compensationHundredthsGram: 0,
            scaleMode: scaleConnected
        )
    }
}
