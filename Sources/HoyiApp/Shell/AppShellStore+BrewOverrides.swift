import Foundation
import HoyiBluetooth
import HoyiData
import HoyiProtocol
import HoyiSession

/// Resolved single-curve extraction plan combining base curve profile, optional one-shot override,
/// and adaptive predictive-stop configuration.
struct EffectiveExtractionPlan: Equatable, Sendable {
    let profile: CurveProfile
    let overrideResult: OneShotBrewOverrideResult?
    let predictiveStop: PredictiveStopConfiguration
}

extension AppShellStore {
    static let predictiveStopPreferenceGroup = "brew_predictive_stop"
    private static let predictiveStopEnabledKey = "enabled"

    // MARK: - Sandbox Lifecycle

    func resetBrewOverrideStateForSandboxSwitch() {
        oneShotBrewOverride = nil
        predictiveStopEnabled = false
        adaptiveStopLagStore = nil
        adaptiveStopLagEntries = [:]
        lastAppliedPostStopDripSeq = 0
    }

    func instantiateBrewOverrideStores(sandbox targetSandbox: StorageSandbox) async {
        let lagStore = AdaptiveStopLagStore(sandbox: targetSandbox)
        adaptiveStopLagStore = lagStore
        adaptiveStopLagEntries = await lagStore.allEntries()
    }

    func reloadBrewOverridePreferences() async {
        if let entries = try? await preferencesStore.readEntries(group: Self.predictiveStopPreferenceGroup),
           case .bool(let enabled) = entries[Self.predictiveStopEnabledKey] {
            predictiveStopEnabled = enabled
        } else {
            predictiveStopEnabled = false
        }
        if let lagStore = adaptiveStopLagStore {
            adaptiveStopLagEntries = await lagStore.allEntries()
        }
    }

    // MARK: - Current Default Bean Dose & Active Curve Effective Properties

    /// True when the active selection is a single curve (factory or custom) eligible for one-shot override.
    var canUseOneShotOverrideOnActiveCurve: Bool {
        guard activeSequenceDocument == nil else { return false }
        return activeCurveItem?.factoryCurve != nil
            || activeCurveItem?.customDocument != nil
            || activeCurve != nil
    }

    /// Active ephemeral one-shot override matching the currently selected single curve.
    var activeOneShotOverrideForCurrentCurve: OneShotBrewOverride? {
        guard canUseOneShotOverrideOnActiveCurve,
              let curveId = activeCurveId,
              let override = oneShotBrewOverride,
              override.curveId == curveId,
              !override.isEmpty else {
            return nil
        }
        return override
    }

    /// Effective temperature target (one-shot override takes precedence over base curve).
    var effectiveActiveCurveTemperatureC: Int? {
        activeOneShotOverrideForCurrentCurve?.temperatureC ?? activeCurveTemperatureC
    }

    /// Base target weight (hundredths of a gram) of the currently selected curve before one-shot overrides.
    var baseActiveCurveTargetHundredthsGram: Int {
        if let factory = activeCurveItem?.factoryCurve ?? activeCurve {
            return factory.weightTenthsGram * 10
        }
        if let custom = activeCurveItem?.customDocument {
            return custom.targetHundredthsGram
        }
        if let seq = activeCurveItem?.sequenceDocument {
            return seq.targetHundredthsGram
        }
        return 0
    }

    /// Effective target weight (hundredths of a gram) after applying any active one-shot override.
    var effectiveActiveCurveTargetHundredthsGram: Int {
        let base = baseActiveCurveTargetHundredthsGram
        guard let override = activeOneShotOverrideForCurrentCurve else {
            return base
        }
        return override.resolvedTargetHundredthsGram(baseTargetHundredthsGram: base)
    }

    /// Current dose in grams resolved from the active single-cup preparation or persistent default bean.
    var currentDefaultDoseGrams: Double {
        switch effectiveBeanState {
        case .explicitOverride(let dose, _, _):
            return max(1.0, Double(dose.amountMg) / 1_000.0)
        case .defaultReady(_, _, _, let doseMg):
            return max(1.0, Double(doseMg) / 1_000.0)
        case .skippedForNextShot(_, _, let doseMg, _):
            return max(1.0, Double(doseMg) / 1_000.0)
        case .defaultInsufficient(_, _, _, _, let requestedDoseMg):
            return max(1.0, Double(requestedDoseMg) / 1_000.0)
        case .defaultDepleted, .defaultArchived, .defaultMissing, .none:
            return OneShotBrewOverride.defaultEstimatedDoseGrams
        }
    }

    /// Display label identifying the bean supplying `currentDefaultDoseGrams`, if any.
    var currentDefaultDoseBeanName: String? {
        switch effectiveBeanState {
        case .explicitOverride(let dose, _, _):
            return dose.beanName
        case .defaultReady(_, _, let beanName, _):
            return beanName
        case .skippedForNextShot(_, let beanName, _, _):
            return beanName
        case .defaultInsufficient(_, _, let beanName, _, _):
            return beanName
        case .defaultDepleted, .defaultArchived, .defaultMissing, .none:
            return nil
        }
    }

    /// Effective predictive-stop flag for the active curve (per-shot override or persistent preference).
    var effectivePredictiveStopEnabled: Bool {
        activeOneShotOverrideForCurrentCurve?.predictiveStopEnabled ?? predictiveStopEnabled
    }

    /// Learned stop-lag bucket for a curve, if any observations have been recorded.
    func learnedLagEntry(for curveId: String?) -> AdaptiveStopLagEntry? {
        guard let curveId else { return nil }
        return adaptiveStopLagEntries[curveId]
    }

    /// Effective stop lag in milliseconds for the given curve (`[150, 2500] ms`, defaulting to `750 ms`).
    func effectiveStopLagMs(for curveId: String?) -> Int64 {
        guard let curveId, let entry = adaptiveStopLagEntries[curveId], entry.sampleCount > 0 else {
            return PredictiveStopConfiguration.defaultLagMs
        }
        return entry.learnedLagMs
    }

    /// Human-readable short summary of the active one-shot override for the Home Hero pill.
    var activeOneShotOverrideSummaryText: String? {
        guard let override = activeOneShotOverrideForCurrentCurve else { return nil }
        var parts: [String] = []
        if let temp = override.temperatureC {
            parts.append("\(temp)°C")
        }
        if let yieldMode = override.yieldMode {
            switch yieldMode {
            case .disabledManualStop:
                parts.append(strings.bi("关按重停", "BBW Off"))
            case .weightGrams(let grams):
                parts.append(String(format: "%.1fg", locale: Locale(identifier: "en_US_POSIX"), grams))
            case .ratio(let dose, let ratio):
                let targetGrams = Double(yieldMode.targetHundredthsGram) / 100.0
                let ratioText = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), ratio)
                let targetText = String(format: "%.1fg", locale: Locale(identifier: "en_US_POSIX"), targetGrams)
                let doseText = String(format: "%.1fg", locale: Locale(identifier: "en_US_POSIX"), dose)
                parts.append("1:\(ratioText) (\(targetText) / \(doseText))")
            }
        }
        if let pred = override.predictiveStopEnabled {
            parts.append(pred ? strings.bi("预测停机", "Predictive") : strings.bi("静态补偿", "Static"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Override Mutations & Template Writeback

    func applyOneShotOverride(_ override: OneShotBrewOverride?) {
        guard let override, !override.isEmpty, override.curveId == activeCurveId else {
            oneShotBrewOverride = nil
            syncIslandState()
            return
        }
        oneShotBrewOverride = override
        syncIslandState()
    }

    func clearOneShotOverride() {
        guard oneShotBrewOverride != nil else { return }
        oneShotBrewOverride = nil
        syncIslandState()
    }

    func setPredictiveStopEnabled(_ enabled: Bool) async {
        predictiveStopEnabled = enabled
        do {
            try await preferencesStore.writeEntries(
                [Self.predictiveStopEnabledKey: .bool(enabled)],
                group: Self.predictiveStopPreferenceGroup
            )
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    func resetLearnedLag(for curveId: String) async {
        guard let lagStore = adaptiveStopLagStore else { return }
        do {
            try await lagStore.reset(curveId: curveId)
            adaptiveStopLagEntries = await lagStore.allEntries()
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    /// Evaluates a preview of applying a candidate `OneShotBrewOverride` to the active curve without mutating state.
    func previewOneShotOverride(_ candidate: OneShotBrewOverride) -> OneShotBrewOverrideResult? {
        let baseProfile: CurveProfile?
        if let custom = activeCurveItem?.customDocument {
            baseProfile = CustomCurveAdapter.profile(custom, scaleConnected: true, slot: 7)
        } else if let factory = activeCurveItem?.factoryCurve ?? activeCurve {
            baseProfile = try? FactoryCurveAdapter.profile(factory, scaleConnected: true, slot: 7)
        } else {
            baseProfile = nil
        }
        guard let baseProfile else { return nil }
        return candidate.apply(
            to: baseProfile.parameters,
            baseTargetHundredthsGram: baseProfile.targetHundredthsGram,
            baseCompensationHundredthsGram: baseProfile.compensationHundredthsGram,
            scaleConnected: true,
            firmwareInteger: latestSettings?.firmwareInteger,
            studioMode: latestSettings?.studioMode ?? false
        )
    }

    /// Explicitly writes one-shot override values back into the active editable `CustomCurveDocument`.
    /// Never modifies factory curves.
    func writeBackOneShotOverrideToCustomTemplate(_ override: OneShotBrewOverride) async -> String? {
        guard let custom = activeCustomCurve,
              custom.id == override.curveId,
              custom.isEditable else {
            return strings.bi(
                "仅可编辑的自定义曲线支持写回模板；工厂曲线保持只读。",
                "Only editable custom curves can be written back to template; factory curves remain read-only."
            )
        }
        guard let writeback = override.applyingWriteback(
            to: custom,
            fallbackDoseGrams: currentDefaultDoseGrams,
            firmwareInteger: latestSettings?.firmwareInteger,
            studioMode: latestSettings?.studioMode ?? false
        ) else {
            return strings.bi(
                "当前参数超出模板合法范围，无法写回模板。",
                "Parameters are outside valid custom curve template bounds."
            )
        }
        do {
            try await saveCustomCurve(writeback.document, expected: custom)
            clearOneShotOverride()
            if let firstNotice = writeback.result.notices.first {
                statusBannerMessage = firstNotice
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Effective Start Resolution & Live Post-Stop Drip Recording

    /// Resolves the final `CurveProfile` and `PredictiveStopConfiguration` for starting the active single curve.
    func resolveEffectiveExtractionPlan(
        scaleConnected: Bool? = nil,
        slot: Int = 7
    ) async -> EffectiveExtractionPlan? {
        let useScale = scaleConnected ?? (scaleState == .ready && latestScaleCapabilities?.eligibleForTargetWeight == true)
        guard let baseProfile = await resolveActiveCurveProfile(scaleConnected: useScale, slot: slot) else {
            return nil
        }

        let activeOverride = activeOneShotOverrideForCurrentCurve
        let finalProfile: CurveProfile
        let overrideResult: OneShotBrewOverrideResult?

        if var override = activeOverride {
            if override.estimatedDoseGrams == nil {
                override.estimatedDoseGrams = currentDefaultDoseGrams
            }
            guard let applied = override.apply(
                to: baseProfile,
                scaleConnected: useScale,
                firmwareInteger: latestSettings?.firmwareInteger,
                studioMode: latestSettings?.studioMode ?? false
            ) else {
                return nil
            }
            finalProfile = applied.profile
            overrideResult = applied.result
        } else {
            finalProfile = baseProfile
            overrideResult = nil
        }

        let usePredictive = (activeOverride?.predictiveStopEnabled ?? predictiveStopEnabled)
            && useScale
            && finalProfile.targetHundredthsGram > 0
        let lagMs = effectiveStopLagMs(for: finalProfile.id)
        let predictiveConfig = PredictiveStopConfiguration(
            enabled: usePredictive,
            effectiveLagMs: lagMs
        )
        return EffectiveExtractionPlan(
            profile: finalProfile,
            overrideResult: overrideResult,
            predictiveStop: predictiveConfig
        )
    }

    /// Consumes a completed read-only post-stop drip observation emitted by `LiveRuntimeBridge`
    /// without blocking standby or subsequent hardware controls.
    func handleCompletedPostStopDripIfNeeded(
        observation: PostStopDripObservation?,
        seq: UInt64
    ) {
        guard seq > lastAppliedPostStopDripSeq, let observation else { return }
        lastAppliedPostStopDripSeq = seq
        let expectedMode = runtimeMode
        guard let lagStore = adaptiveStopLagStore else { return }
        let nowWallMs = wallNowMsInternal()
        Task { [weak self] in
            let outcome = try? await lagStore.recordObservation(observation, nowMs: nowWallMs)
            let updatedEntries = await lagStore.allEntries()
            await MainActor.run { [weak self] in
                guard let self, self.runtimeMode == expectedMode else { return }
                self.adaptiveStopLagEntries = updatedEntries
                if case .accepted(let entry) = outcome {
                    self.traceStore?.record(kind: "predictive_stop.lag_learned", fields: [
                        "curveId": entry.curveId,
                        "lagMs": String(entry.learnedLagMs),
                        "overshootCg": String(entry.lastOvershootHundredthsGram),
                        "samples": String(entry.sampleCount),
                    ])
                } else if case .rejected(let reason) = outcome {
                    self.traceStore?.record(kind: "predictive_stop.lag_rejected", fields: [
                        "curveId": observation.curveId,
                        "reason": reason.rawValue,
                    ])
                }
            }
        }
    }
}
