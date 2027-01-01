import Foundation
import HoyiProtocol
import HoyiSession

/// Resolved `0x08` right-lever stored recipe candidate ready for hardware EEPROM persistence.
/// Advanced curves (`adv-preset-*` and Schema 4 `draft-*`) and sequences are hard-blocked
/// and can never produce a `ResolvedMachineLeverRecipe`.
public struct ResolvedMachineLeverRecipe: Equatable, Sendable {
    public let curveId: String
    public let curveName: String
    public let profile: CurveProfile
    public let parameters: StartParameters
    public let frame: ByteFrame
    public let frameHex: String
    public let targetHundredthsGram: Int
    public let compensationHundredthsGram: Int

    public init(
        curveId: String,
        curveName: String,
        profile: CurveProfile,
        parameters: StartParameters,
        frame: ByteFrame,
        targetHundredthsGram: Int,
        compensationHundredthsGram: Int
    ) {
        self.curveId = curveId
        self.curveName = curveName
        self.profile = profile
        self.parameters = parameters
        self.frame = frame
        self.frameHex = frame.hex
        self.targetHundredthsGram = targetHundredthsGram
        self.compensationHundredthsGram = compensationHundredthsGram
    }
}

/// Resolves stored factory or traditional custom curves into `0x08` right-lever recipe frames.
///
/// Safety invariant:
/// - Immediately returns `nil` for any built-in advanced preset (`adv-preset-*`) or
///   Schema 4 custom advanced curve (`customDocument.isAdvancedMode == true`), hard-blocking
///   EEPROM writes (`0x08`) for App-only hot-switch curves.
/// - Also rejects multi-curve sequences (`seq-*`), passive shots (`manual`, `lever-auto`),
///   and any frame rejected by `StoredLeverRecipeFormat` or `OutboundWritePolicy`.
public enum MachineLeverRecipeResolver {
    /// Resolves a factory or traditional custom curve from `library` for `0x08` lever persistence.
    public static func resolve(
        curveId: String,
        library: CurveLibrary,
        scaleConnected: Bool = false,
        firmware: CoffeeFirmware? = nil
    ) async -> ResolvedMachineLeverRecipe? {
        let cleanId = curveId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return nil }

        // Hard safety gate: never write App-only advanced curves or sequences to machine EEPROM.
        if AdvancedCurveProfile.isPresetId(cleanId)
            || CurveSequenceDocument.isSequenceId(cleanId)
            || cleanId == ShotHistoryStore.manualCurveId
            || cleanId == ShotHistoryStore.leverAutoCurveId {
            return nil
        }

        guard let item = await library.find(id: cleanId) else { return nil }
        if item.isBuiltInAdvancedPreset
            || item.isAdvancedCurve
            || item.customDocument?.isAdvancedMode == true
            || item.sequenceDocument != nil {
            return nil
        }

        guard await library.canStart(item),
              let profile = await library.resolve(id: cleanId, scaleConnected: scaleConnected, slot: 7) else {
            return nil
        }

        let nominalTarget: Int
        let nominalCompensation: Int
        if let factory = item.factoryCurve {
            nominalTarget = factory.weightTenthsGram * 10
            nominalCompensation = factory.weightCompensationTenthsGram * 10
        } else if let custom = item.customDocument {
            nominalTarget = custom.targetHundredthsGram
            nominalCompensation = custom.configuration?.compensationHundredthsGram ?? 0
        } else {
            return nil
        }

        return buildResolved(
            curveId: item.id,
            curveName: item.name,
            profile: profile,
            targetHundredthsGram: scaleConnected ? profile.targetHundredthsGram : nominalTarget,
            compensationHundredthsGram: scaleConnected ? profile.compensationHundredthsGram : nominalCompensation,
            firmware: firmware
        )
    }

    /// Direct document resolver for traditional Schema 1–3 custom curves; rejects Schema 4 and `adv-preset-*`.
    public static func resolve(
        document: CustomCurveDocument,
        scaleConnected: Bool = false,
        firmware: CoffeeFirmware? = nil
    ) -> ResolvedMachineLeverRecipe? {
        guard !document.isBuiltInPreset,
              !AdvancedCurveProfile.isPresetId(document.id),
              !document.isAdvancedMode else {
            return nil
        }
        guard let profile = CustomCurveAdapter.profile(document, scaleConnected: scaleConnected, slot: 7) else {
            return nil
        }
        return buildResolved(
            curveId: document.id,
            curveName: document.name,
            profile: profile,
            targetHundredthsGram: scaleConnected ? profile.targetHundredthsGram : document.targetHundredthsGram,
            compensationHundredthsGram: scaleConnected
                ? profile.compensationHundredthsGram
                : (document.configuration?.compensationHundredthsGram ?? 0),
            firmware: firmware
        )
    }

    private static func buildResolved(
        curveId: String,
        curveName: String,
        profile: CurveProfile,
        targetHundredthsGram: Int,
        compensationHundredthsGram: Int,
        firmware: CoffeeFirmware?
    ) -> ResolvedMachineLeverRecipe? {
        if let firmware,
           !CustomCurveFirmwarePolicy.permitsStoredRecipe(profile.parameters, firmware: firmware) {
            return nil
        }
        guard let frame = try? StoredLeverRecipeFormat.candidate(profile.parameters),
              OutboundWritePolicy.authorizeCoffeeWrite(frame) == .allowed(sensitive: false) else {
            return nil
        }
        return ResolvedMachineLeverRecipe(
            curveId: curveId,
            curveName: curveName,
            profile: profile,
            parameters: profile.parameters,
            frame: frame,
            targetHundredthsGram: targetHundredthsGram,
            compensationHundredthsGram: compensationHundredthsGram
        )
    }
}
