import Foundation
import HoyiBluetooth
import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession

/// Wave 5A v0.10.0 Advanced Curves (`0x02` hot-switch), 9-tier Dynamic Island scale guards,
/// Today Bean Menu grind toggle & recommendation facade, and curve-mode conversion helpers.
///
/// Designed so Wave 5B (`Curves/` & `AI/`) and Wave 5C (`Home/` & `Beans/`) bind directly
/// without modifying `AppShellStore.swift`.
extension AppShellStore {
    // MARK: - Active Advanced Curve & Scale Readiness Projections

    /// Active Schema 4 / `adv-preset-*` custom document, or `nil` when a factory, traditional,
    /// or sequence curve is selected.
    var activeAdvancedCurveDocument: CustomCurveDocument? {
        guard let doc = activeCurveItem?.customDocument, doc.isAdvancedMode else {
            return nil
        }
        return doc
    }

    /// Active `AdvancedCurveProfile`, if the currently selected curve is in Advanced Mode.
    var activeAdvancedProfile: AdvancedCurveProfile? {
        activeAdvancedCurveDocument?.advancedProfile
    }

    var isActiveCurveAdvanced: Bool {
        activeAdvancedProfile != nil
    }

    /// `true` when the currently selected advanced curve contains at least one `.weight` stage exit.
    var activeAdvancedRequiresScale: Bool {
        activeAdvancedProfile?.requiresScale == true
    }

    /// `true` when a scale capable of weight control + tare is connected and ready.
    var isScaleWeightControlReady: Bool {
        if runtimeMode == .mock {
            return scaleState == .ready
                && !mockReadOnlyScaleMode
                && (latestScaleCapabilities?.eligibleForTargetWeight ?? true)
        }
        return scaleState == .ready
            && latestScaleCapabilities?.eligibleForTargetWeight == true
            && latestScaleCapabilities?.supportsAnyTare == true
    }

    /// Unscaled start guard for advanced curves containing `.weight` stage exits.
    var isAdvancedScaleRequiredBlocked: Bool {
        activeAdvancedRequiresScale && !isScaleWeightControlReady
    }

    /// Sticky critical alert surfaced in the 9-tier Dynamic Island (`rank 3`) when an active
    /// scale-dependent advanced shot aborts due to scale disconnect.
    var isAdvancedScaleDisconnectedAlertVisible: Bool {
        activeHotSwitchStatus?.abortedByScaleDisconnect == true || advancedScaleDisconnectAlertActive
    }

    /// Read-only list of the 4 localized built-in `adv-preset-*` documents.
    var builtInAdvancedPresetDocuments: [CustomCurveDocument] {
        AdvancedCurveCatalog.builtInDocuments(localeIsZh: language == .chinese)
    }

    /// Live cross-stage hot-switch markers projected from `activeHotSwitchStatus` for chart overlays.
    var liveHotSwitchStageMarkers: [ShotStageMarker] {
        guard let status = activeHotSwitchStatus, status.transitions.count > 1 else {
            return []
        }
        return status.transitions.map { transition in
            ShotStageMarker(
                stageNumber: transition.stageNumber,
                elapsedMs: transition.elapsedMs,
                summary: HotSwitchExecutionController.formatStageSummary(
                    action: transition.action,
                    targetTenths: transition.targetTenths
                )
            )
        }
    }

    /// Next-stage cumulative liquid weight target (grams) rendered as a dashed horizontal guide
    /// on `LiveExtractionCanvasChart` during advanced curve execution.
    var liveNextStageTargetWeightGrams: Double? {
        if let status = activeHotSwitchStatus, status.active {
            guard status.currentStageExitType == .weight, status.currentStageExitValue > 0 else {
                return nil
            }
            return Double(status.currentStageExitValue) / 100.0
        }
        if let profile = activeAdvancedProfile,
           let first = profile.stages.first,
           first.exitType == .weight,
           first.exitValue > 0 {
            let valueHg = profile.stages.count == 1
                ? effectiveActiveCurveTargetHundredthsGram
                : first.exitValue
            return valueHg > 0 ? Double(valueHg) / 100.0 : nil
        }
        return nil
    }

    /// Target pump water flow (`mL/s`) for the currently executing or selected curve stage.
    var liveTargetWaterFlowMlPerSecond: Double? {
        if let status = activeHotSwitchStatus, status.active {
            guard status.currentStageAction.isFlow else { return nil }
            return Double(status.currentStageTargetTenths) / 10.0
        }
        if let profile = activeAdvancedProfile {
            if let first = profile.stages.first, first.action.isFlow {
                return Double(first.targetTenths) / 10.0
            }
            if let flowStage = profile.stages.first(where: { $0.action.isFlow }) {
                return Double(flowStage.targetTenths) / 10.0
            }
            return nil
        }
        if let custom = activeCurveItem?.customDocument {
            for (idx, stage) in custom.stages.enumerated() where custom.isFlowStage(index: idx) {
                return Double(stage.target) / 10.0
            }
        }
        return nil
    }

    // MARK: - 0x08 Machine Lever Recipe Write Hard Block

    /// Hard guard mirroring `MachineLeverRecipeResolver` and `LiveRuntimeBridge.permitsLeverRecipeWrite`:
    /// advanced curves (`adv-preset-*` and Schema 4 `draft-*`) are App-only and NEVER written to `0x08`.
    func isAdvancedCurveBlockedForLever(
        curveId: String,
        document: CustomCurveDocument? = nil
    ) -> Bool {
        let resolvedDoc = document
            ?? allCurveLibraryItems.first(where: { $0.id == curveId })?.customDocument
            ?? customCurves.first(where: { $0.id == curveId })
        return !LiveRuntimeBridge.permitsLeverRecipeWrite(curveId: curveId, document: resolvedDoc)
    }

    /// Resolves a traditional curve into a validated `0x08` lever EEPROM recipe, returning `nil`
    /// for all advanced curves (`adv-preset-*`, Schema 4 `draft-*`), sequences, and passive shots.
    func resolveMachineLeverRecipe(
        curveId: String,
        scaleConnected: Bool = false
    ) async -> ResolvedMachineLeverRecipe? {
        guard !isAdvancedCurveBlockedForLever(curveId: curveId),
              let library = curveLibrary else {
            return nil
        }
        return await MachineLeverRecipeResolver.resolve(
            curveId: curveId,
            library: library,
            scaleConnected: scaleConnected,
            firmware: latestSettings?.firmware
        )
    }

    /// Returns `true` when `item` is an advanced curve ineligible for multi-curve sequence steps.
    func isAdvancedCurveBlockedForSequence(_ item: CurveLibraryItem) -> Bool {
        item.isAdvancedCurve
            || item.isBuiltInAdvancedPreset
            || AdvancedCurveProfile.isPresetId(item.id)
    }

    // MARK: - Per-Shot Final Target Weight Override for Advanced Curves

    /// Allowed per-shot final target weight range (hundredths of gram) for advanced curves whose
    /// final stage exits by `.weight`: `max(previousWeightExitBefore(lastIndex) + 50, 50)...20000`.
    /// Returns `nil` for non-advanced curves or advanced curves ending by `.time`/`.water`.
    func advancedFinalWeightOverrideBounds(for document: CustomCurveDocument) -> ClosedRange<Int>? {
        guard let profile = document.advancedProfile,
              let last = profile.stages.last,
              last.exitType == .weight else {
            return nil
        }
        let lower = max(profile.previousWeightExitBefore(profile.stages.count - 1) + 50, 50)
        guard lower <= AdvancedCurveProfile.maxWeightExitHundredthsGram else {
            return nil
        }
        return lower...AdvancedCurveProfile.maxWeightExitHundredthsGram
    }

    /// Allowed per-shot final target weight override range for the currently selected advanced curve.
    var activeAdvancedFinalWeightOverrideBounds: ClosedRange<Int>? {
        activeAdvancedCurveDocument.flatMap(advancedFinalWeightOverrideBounds(for:))
    }

    /// Clamped per-shot final target weight override (in hundredths of gram) for `document`, or `nil`
    /// when no weight override is active for `document`.
    func effectiveAdvancedFinalWeightOverrideHundredthsGram(for document: CustomCurveDocument) -> Int? {
        guard let bounds = advancedFinalWeightOverrideBounds(for: document),
              let override = activeOneShotOverrideForCurrentCurve,
              override.curveId == document.id,
              let yieldMode = override.yieldMode else {
            return nil
        }
        let rawTarget = yieldMode.targetHundredthsGram
        guard rawTarget > 0 else { return nil }
        let clamped = min(max(rawTarget, bounds.lowerBound), bounds.upperBound)
        let rounded = ((clamped + 5) / 10) * 10
        return min(max(rounded, bounds.lowerBound), bounds.upperBound)
    }

    /// Convenience setter for Wave 5C `OneShotOverrideSheet` to adjust or clear only the per-shot
    /// final target weight override on an advanced curve ending in `.weight`.
    func setAdvancedFinalTargetWeightOverride(_ hundredthsGram: Int?, for document: CustomCurveDocument? = nil) {
        guard let targetDoc = document ?? activeAdvancedCurveDocument,
              targetDoc.id == activeCurveId else {
            return
        }
        var updated = activeOneShotOverrideForCurrentCurve ?? OneShotBrewOverride(curveId: targetDoc.id)
        if let hundredthsGram, let bounds = advancedFinalWeightOverrideBounds(for: targetDoc) {
            let clamped = min(max(hundredthsGram, bounds.lowerBound), bounds.upperBound)
            let rounded = min(max(((clamped + 5) / 10) * 10, bounds.lowerBound), bounds.upperBound)
            updated.yieldMode = .weightGrams(Double(rounded) / 100.0)
        } else {
            updated.yieldMode = nil
        }
        applyOneShotOverride(updated.isEmpty ? nil : updated)
    }

    // MARK: - Curve Library & Mode Conversion Helpers (Wave 5B)

    /// Persists a user-authored Schema 4 advanced curve (`draft-*`), rejecting built-in presets.
    @discardableResult
    func saveAdvancedCurveDocument(
        _ document: CustomCurveDocument,
        expected: CustomCurveDocument? = nil
    ) async throws -> CustomCurveDocument {
        guard !document.isBuiltInPreset && !AdvancedCurveProfile.isPresetId(document.id) else {
            throw CustomCurveStoreError.invalidDocument("Built-in advanced presets are read-only")
        }
        guard document.isAdvancedMode else {
            throw CustomCurveStoreError.invalidDocument("Document is not a Schema 4 advanced curve")
        }
        try document.validate()
        try await saveCustomCurve(document, expected: expected)
        notifyCloudDriveLocalChange(reason: "advanced_curve_saved")
        return document
    }

    /// Duplicates a read-only built-in `adv-preset-*` template into a personal editable `draft-*` copy.
    @discardableResult
    func duplicateAdvancedPresetToMyCurves(_ presetId: String) async throws -> CustomCurveDocument {
        guard let spec = AdvancedCurveCatalog.template(for: presetId) else {
            throw CustomCurveStoreError.invalidDocument("Unknown advanced preset: \(presetId)")
        }
        let localizedPreset = try AdvancedCurveCatalog.toDocument(spec, localeIsZh: language == .chinese)
        let copy = try CustomCurveDocument.fromAdvancedPreset(localizedPreset)
        try await saveCustomCurve(copy, expected: nil)
        notifyCloudDriveLocalChange(reason: "advanced_preset_duplicated")
        return copy
    }

    /// Losslessly upgrades a traditional Schema 1–3 `CustomCurveDocument` to Schema 4 Advanced Mode.
    @discardableResult
    func convertTraditionalToAdvanced(
        _ document: CustomCurveDocument,
        saveAsCopy: Bool = false
    ) async throws -> CustomCurveDocument {
        let profile = try AdvancedCurveMapper.fromTraditional(document)
        let targetId = (saveAsCopy || document.isBuiltInPreset)
            ? CustomCurveDocument.newId()
            : document.id
        let upgraded = CustomCurveDocument(
            id: targetId,
            name: document.name,
            temperatureC: document.temperatureC,
            targetHundredthsGram: profile.finalTargetWeightHundredthsGram,
            controlMode: (profile.hasFlow && !profile.hasPressure) ? .flow : .pressure,
            stages: profile.legacySummaryStages(),
            totalWaterLimitMl: profile.totalSafetyWaterBudgetMl,
            configuration: nil,
            category: document.category,
            advancedProfile: profile
        )
        try upgraded.validate()
        let expectedDoc = (saveAsCopy || document.isBuiltInPreset) ? nil : document
        try await saveCustomCurve(upgraded, expected: expectedDoc)
        notifyCloudDriveLocalChange(reason: "curve_converted_to_advanced")
        return upgraded
    }

    /// Evaluates whether downgrading an `AdvancedCurveProfile` to Traditional mode is lossless.
    func assessAdvancedDowngrade(_ profile: AdvancedCurveProfile) -> AdvancedCurveMapper.DowngradeCheck {
        AdvancedCurveMapper.assessDowngrade(profile)
    }

    /// Converts an advanced `CustomCurveDocument` back to a valid Traditional Schema 3 `draft-*` document.
    @discardableResult
    func convertAdvancedToTraditional(
        _ document: CustomCurveDocument,
        saveAsCopy: Bool = false
    ) async throws -> CustomCurveDocument {
        var downgraded = try AdvancedCurveMapper.toTraditionalDocument(from: document)
        if saveAsCopy || document.isBuiltInPreset {
            downgraded = CustomCurveDocument(
                id: CustomCurveDocument.newId(),
                name: downgraded.name,
                temperatureC: downgraded.temperatureC,
                targetHundredthsGram: downgraded.targetHundredthsGram,
                controlMode: downgraded.controlMode,
                stages: downgraded.stages,
                totalWaterLimitMl: downgraded.totalWaterLimitMl,
                configuration: downgraded.configuration,
                category: downgraded.category,
                advancedProfile: nil
            )
            try downgraded.validate()
        }
        let expectedDoc = (saveAsCopy || document.isBuiltInPreset) ? nil : document
        try await saveCustomCurve(downgraded, expected: expectedDoc)
        notifyCloudDriveLocalChange(reason: "curve_converted_to_traditional")
        return downgraded
    }

    // MARK: - Today Bean Menu & Grind Recommendation Helpers (Wave 5C)

    /// Persisted toggle for showing recommended grind on Today's Bean Menu front cards (defaults to `true`).
    var todayMenuShowCardGrind: Bool {
        todayMenuSnapshot.showCardGrind
    }

    func setTodayMenuShowCardGrind(_ show: Bool) async throws {
        guard let menu = todayBeanMenuStore else { return }
        _ = try await menu.setShowCardGrind(show)
        todayMenuSnapshot = try await menu.snapshot()
        notifyCloudDriveLocalChange(reason: "today_menu_show_card_grind")
    }

    func updateTodayMenuShowCardGrind(_ show: Bool) async {
        do {
            try await setTodayMenuShowCardGrind(show)
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    /// Evaluates PR #385 weighted grind recommendation and latest next-cup adjustment for a bean.
    func evaluateGrindRecommendation(
        for beanId: String,
        brewStyleCode: String?,
        defaultCurveId: String?,
        lastGrind: String?
    ) -> BeanGrindRecommendation.EvaluationResult {
        let sequenceIds = Set((userSequences + presetSequences).map(\.id))
        var customDocsById: [String: CustomCurveDocument] = [:]
        customDocsById.reserveCapacity(customCurves.count + AdvancedCurveCatalog.templates.count)
        for doc in builtInAdvancedPresetDocuments {
            customDocsById[doc.id] = doc
        }
        for doc in customCurves {
            customDocsById[doc.id] = doc
        }
        return BeanGrindRecommendation.evaluate(
            beanId: beanId,
            brewStyleCode: brewStyleCode,
            defaultCurveId: defaultCurveId,
            metadataLastGrind: lastGrind,
            journalEntries: Array(brewJournalEntries.values),
            nowMs: wallNowMsInternal(),
            sequenceCurveIds: sequenceIds,
            customDocumentsById: customDocsById
        )
    }

    // MARK: - Stage Markers Sidecar Loading & Share Poster Helper

    /// Loads SHA-256 verified persisted stage markers (`stage-markers-<shotId>.tsv`) for a shot.
    func loadStageMarkers(forShotId shotId: String) async -> [ShotStageMarker] {
        guard let history = shotHistoryStore else { return [] }
        return await history.loadStageMarkers(id: shotId)
    }

    /// Builds `ShotShareRenderInput` with persisted `stageMarkers` attached (without modifying Wave 5B's `AI/` files).
    func buildShotShareRenderInputWithStageMarkers(
        for entry: ShotHistoryEntry,
        samples: [ShotPoint],
        stageMarkers: [ShotStageMarker],
        shopSignature: String?,
        aiReportTitle: String? = nil,
        aiReportMarkdown: String? = nil,
        aiReportModelLabel: String? = nil
    ) -> ShotShareRenderInput {
        buildShotShareRenderInput(
            for: entry,
            samples: samples,
            shopSignature: shopSignature,
            aiReportTitle: aiReportTitle,
            aiReportMarkdown: aiReportMarkdown,
            aiReportModelLabel: aiReportModelLabel
        )
        .withStageMarkers(stageMarkers)
    }

    // MARK: - Advanced Curve Execution (`Live` + `Mock` Full Hot-Switch Loop)

    func stopMockHotSwitchTask() {
        mockHotSwitchTask?.cancel()
        mockHotSwitchTask = nil
        mockHotSwitchController = nil
        mockHotSwitchStopRequested = false
        mockHotSwitchStopReason = StopReason.manual.rawValue
        activeHotSwitchStatus = nil
    }

    func clearAdvancedScaleDisconnectAlertIfScaleReady() {
        if advancedScaleDisconnectAlertActive && isScaleWeightControlReady {
            advancedScaleDisconnectAlertActive = false
        }
    }

    /// Starts a Schema 4 / `adv-preset-*` multi-stage advanced extraction in either Live BLE mode
    /// (`LiveRuntimeBridge.startAdvancedExtraction`) or Mock sandbox mode (`HotSwitchExecutionController`
    /// + `MockDeviceRuntime.hotSwitch`).
    ///
    /// Note: Physical coffee machine `0x02` real-time hot-switch behavior remains `待真机验收`.
    func startAdvancedExtraction(_ document: CustomCurveDocument) async {
        guard !isStartingOrStopping else { return }
        guard let profile = document.advancedProfile else {
            statusBannerMessage = strings("home_curve_missing")
            return
        }
        if profile.requiresScale && !isScaleWeightControlReady {
            statusBannerMessage = strings("island_advanced_scale_required_desc")
            syncIslandState()
            return
        }

        // Resolve ephemeral per-shot overrides before clearing on start.
        let effectiveTemp = activeOneShotOverrideForCurrentCurve?.temperatureC ?? document.temperatureC
        let finalWeightOverrideHg = effectiveAdvancedFinalWeightOverrideHundredthsGram(for: document)
        let effectiveDoc: CustomCurveDocument
        if effectiveTemp != document.temperatureC {
            effectiveDoc = CustomCurveDocument(
                id: document.id,
                name: document.name,
                temperatureC: effectiveTemp,
                targetHundredthsGram: document.targetHundredthsGram,
                controlMode: document.controlMode,
                stages: document.stages,
                totalWaterLimitMl: document.totalWaterLimitMl,
                configuration: nil,
                category: document.category,
                advancedProfile: profile
            )
        } else {
            effectiveDoc = document
        }

        do {
            try effectiveDoc.validate()
        } catch {
            statusBannerMessage = error.localizedDescription
            return
        }

        let item = activeCurveItem ?? CurveLibraryItem(
            id: effectiveDoc.id,
            name: effectiveDoc.name,
            category: effectiveDoc.category ?? "local-draft",
            details: "",
            controlProfile: nil,
            customDocument: effectiveDoc
        )

        advancedScaleDisconnectAlertActive = false
        pendingAdvancedStageMarkers = nil
        setStartingExtractionInternal(true)
        setEmergencyStopRequestedDuringStartInternal(false)
        bumpLiveSnapshotEpochInternal()
        defer {
            setStartingExtractionInternal(false)
            setEmergencyStopRequestedDuringStartInternal(false)
            syncIslandState()
            syncIdleTimer()
        }

        if runtimeMode == .mock, let mock = mockRuntime {
            await startMockAdvancedExtraction(
                mock: mock,
                document: effectiveDoc,
                profile: profile,
                item: item,
                finalTargetWeightOverrideHundredthsGram: finalWeightOverrideHg
            )
            return
        }

        if runtimeMode == .live, let bridge = liveBridge {
            let startWallMs = wallNowMsInternal()
            let startMonoMs = monotonicNowMsInternal()
            let history = shotHistoryStore
            var createdShotId: String?

            if let history {
                do {
                    createdShotId = try await history.begin(curveId: effectiveDoc.id, atMs: startWallMs, slot: 7)
                } catch {
                    guard ownsLiveBridgeInternal(bridge) else { return }
                    statusBannerMessage = error.localizedDescription
                    return
                }
                guard ownsLiveBridgeInternal(bridge) else {
                    if let createdShotId {
                        try? await history.markNotStarted(id: createdShotId, reason: "mode switched", atMs: wallNowMsInternal())
                    }
                    return
                }
            }

            if isEmergencyStopRequestedDuringStartInternal {
                if let history, let createdShotId {
                    try? await history.markNotStarted(
                        id: createdShotId,
                        reason: StopReason.manual.rawValue,
                        atMs: wallNowMsInternal()
                    )
                    guard ownsLiveBridgeInternal(bridge) else { return }
                    await refreshHistory()
                }
                guard ownsLiveBridgeInternal(bridge) else { return }
                bumpLiveSnapshotEpochInternal()
                await refreshLiveSnapshotFromExtension()
                return
            }

            let err = await bridge.startAdvancedExtraction(
                document: effectiveDoc,
                finalTargetWeightOverrideHundredthsGram: finalWeightOverrideHg
            )
            guard ownsLiveBridgeInternal(bridge) else {
                if let history, let createdShotId {
                    if let err {
                        try? await history.markNotStarted(id: createdShotId, reason: err, atMs: wallNowMsInternal())
                    } else {
                        try? await history.abandon(id: createdShotId, reason: "mode switched", atMs: wallNowMsInternal())
                    }
                }
                return
            }

            if let err {
                if let history, let createdShotId {
                    try? await history.markNotStarted(id: createdShotId, reason: err, atMs: wallNowMsInternal())
                    guard ownsLiveBridgeInternal(bridge) else { return }
                    await refreshHistory()
                }
                guard ownsLiveBridgeInternal(bridge) else { return }
                statusBannerMessage = localizedBridgeError(err)
                bumpLiveSnapshotEpochInternal()
                await refreshLiveSnapshotFromExtension()
                return
            }

            // Clear ephemeral one-shot override on shot start.
            clearOneShotOverride()
            setLiveShotPointsInternal([])
            activeShotCurveId = effectiveDoc.id
            activeShotSlot = 7
            activeShotIsPassive = false
            activeShotPassiveRightLever = false
            activeShotSequenceDoc = nil
            setActiveShotMetadataInternal(
                shotId: createdShotId,
                startWallMs: startWallMs,
                startMonoMs: startMonoMs,
                elapsedMs: 0,
                observedRunning: false
            )
            setLastStopReasonTextInternal(nil)
            pendingQuickReviewShotId = nil
            if let createdShotId {
                await claimAndBeginFeedbackOnShotStart(shotId: createdShotId, curveItem: item, slot: 8)
                guard ownsLiveBridgeInternal(bridge) else { return }
            }
            bumpLiveSnapshotEpochInternal()
            if isEmergencyStopRequestedDuringStartInternal {
                setShotStateInternal(.stopRequested)
                await bridge.stopExtraction()
                guard ownsLiveBridgeInternal(bridge) else { return }
            } else {
                setShotStateInternal(.starting)
            }
            if history != nil {
                await refreshHistory()
                guard ownsLiveBridgeInternal(bridge) else { return }
            }
            await refreshLiveSnapshotFromExtension()
            return
        }

        statusBannerMessage = strings("task_shell_machine_unavailable")
    }

    private func startMockAdvancedExtraction(
        mock: MockDeviceRuntime,
        document: CustomCurveDocument,
        profile: AdvancedCurveProfile,
        item: CurveLibraryItem,
        finalTargetWeightOverrideHundredthsGram: Int?
    ) async {
        stopMockHotSwitchTask()

        let startWallMs = wallNowMsInternal()
        let startMonoMs = monotonicNowMsInternal()
        let controller: HotSwitchExecutionController
        let stage0Params: StartParameters
        do {
            controller = try HotSwitchExecutionController(
                curveId: document.id,
                curveName: document.name,
                profile: profile,
                temperatureC: document.temperatureC,
                startedAtMs: startMonoMs,
                initiallyRunning: true,
                finalTargetWeightOverrideHundredthsGram: finalTargetWeightOverrideHundredthsGram
            )
            stage0Params = try profile.buildStageParameters(
                stageIndex: 0,
                temperatureC: document.temperatureC,
                remainingSafetyWaterMl: profile.totalSafetyWaterBudgetMl
            )
        } catch {
            statusBannerMessage = error.localizedDescription
            return
        }

        let history = shotHistoryStore
        var createdShotId: String?
        if let history {
            do {
                createdShotId = try await history.begin(curveId: document.id, atMs: startWallMs, slot: 7)
            } catch {
                guard ownsMockRuntimeInternal(mock) else { return }
                statusBannerMessage = error.localizedDescription
                return
            }
            guard ownsMockRuntimeInternal(mock) else {
                if let createdShotId {
                    try? await history.markNotStarted(id: createdShotId, reason: "mode switched", atMs: wallNowMsInternal())
                }
                return
            }
        }

        if isEmergencyStopRequestedDuringStartInternal {
            if let history, let createdShotId {
                try? await history.markNotStarted(id: createdShotId, reason: StopReason.manual.rawValue, atMs: wallNowMsInternal())
                guard ownsMockRuntimeInternal(mock) else { return }
                await refreshHistory()
            }
            await refreshMockSnapshotFromExtension()
            return
        }

        do {
            try await mock.start(now: startMonoMs, slot: 7, parameters: stage0Params)
            guard ownsMockRuntimeInternal(mock) else {
                await mock.stop()
                if let history, let createdShotId {
                    try? await history.abandon(id: createdShotId, reason: "mode switched", atMs: wallNowMsInternal())
                }
                return
            }
            if isEmergencyStopRequestedDuringStartInternal {
                await mock.stop()
                if let history, let createdShotId {
                    try? await history.abandon(id: createdShotId, reason: StopReason.manual.rawValue, atMs: wallNowMsInternal())
                    guard ownsMockRuntimeInternal(mock) else { return }
                    await refreshHistory()
                }
                await refreshMockSnapshotFromExtension()
                return
            }
            if let history, createdShotId != nil {
                _ = try await history.observeRunning()
                guard ownsMockRuntimeInternal(mock) else {
                    await mock.stop()
                    if let createdShotId {
                        try? await history.abandon(id: createdShotId, reason: "mode switched", atMs: wallNowMsInternal())
                    }
                    return
                }
            }
        } catch {
            await mock.stop()
            if let history, let createdShotId {
                try? await history.abandon(id: createdShotId, reason: error.localizedDescription, atMs: wallNowMsInternal())
            }
            guard ownsMockRuntimeInternal(mock) else { return }
            if history != nil {
                await refreshHistory()
            }
            statusBannerMessage = error.localizedDescription
            return
        }

        // Clear ephemeral per-shot override on shot start.
        clearOneShotOverride()
        setLiveShotPointsInternal([])
        activeShotCurveId = document.id
        activeShotSlot = 7
        activeShotIsPassive = false
        activeShotPassiveRightLever = false
        activeShotSequenceDoc = nil
        setActiveShotMetadataInternal(
            shotId: createdShotId,
            startWallMs: startWallMs,
            startMonoMs: startMonoMs,
            elapsedMs: 0,
            observedRunning: true
        )
        setLastStopReasonTextInternal(nil)
        pendingQuickReviewShotId = nil
        setReconnectedNoticeInternal(false)
        setShotStateInternal(.running)
        mockHotSwitchController = controller
        mockHotSwitchStopRequested = false
        mockHotSwitchStopReason = StopReason.manual.rawValue
        activeHotSwitchStatus = controller.liveStatus(nowMs: startMonoMs)

        if let createdShotId {
            await claimAndBeginFeedbackOnShotStart(shotId: createdShotId, curveItem: item, slot: 8)
            guard ownsMockRuntimeInternal(mock) else {
                await mock.stop()
                stopMockHotSwitchTask()
                return
            }
        }
        await refreshHistory()
        guard ownsMockRuntimeInternal(mock) else {
            await mock.stop()
            stopMockHotSwitchTask()
            return
        }
        traceStore?.record(kind: "mock.advanced.start", fields: [
            "curveId": document.id,
            "stages": String(profile.stages.count),
        ])

        mockHotSwitchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.ownsMockRuntimeInternal(mock) {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, self.ownsMockRuntimeInternal(mock) else { break }

                let now = self.monotonicNowMsInternal()
                let snap = await mock.sample(now: now)
                let underlying = await mock.shotState
                guard self.ownsMockRuntimeInternal(mock) else { break }

                // Check explicit user emergency stop or simulated blocking alarm.
                let blockingAlarm: Bool = {
                    guard let bits = snap.alarmBits else { return false }
                    return !CoffeeAlarmPolicy.permitsNewControl(bits)
                }()
                if self.mockHotSwitchStopRequested || blockingAlarm {
                    controller.markStoppedManually()
                    await mock.stop()
                    guard self.ownsMockRuntimeInternal(mock) else { break }
                    let stopReasonRaw = blockingAlarm ? "alarm" : self.mockHotSwitchStopReason
                    let displayReason = self.localizedStopReasonText(stopReasonRaw)
                    self.captureMockHotSwitchStageMarkers(from: controller)
                    self.mockHotSwitchController = nil
                    self.mockHotSwitchTask = nil
                    self.mockHotSwitchStopRequested = false
                    self.activeHotSwitchStatus = nil
                    self.setShotStateInternal(.endedObserved)
                    self.setLastStopReasonTextInternal(displayReason)
                    await self.finalizeActiveShotFromExtension(status: .ended, reason: stopReasonRaw)
                    guard self.ownsMockRuntimeInternal(mock) else { break }
                    await self.refreshMockSnapshotFromExtension()
                    self.syncIslandState()
                    self.syncIdleTimer()
                    return
                }

                let scaleReady = snap.scaleState == .ready && !self.mockReadOnlyScaleMode
                if scaleReady, let obs = snap.scaleObservation {
                    controller.observeScaleHeartbeat(atMs: now)
                    let netWeight = snap.confirmedBeverageHundredthsGram ?? obs.hundredthsGram
                    controller.observeBeverageWeight(netWeight, atMs: now)
                }

                let compTenths = snap.settings?.brewCompensationTenthsC ?? 0
                if let frame = snap.coffee {
                    switch frame {
                    case .extraction(let ext):
                        let projected = controller.projectExtractionFrame(ext, nowMs: now)
                        self.setLatestCoffeeFrameInternal(.extraction(projected))
                        let elapsed = max(0, now - startMonoMs)
                        self.appendProjectedSequenceShotPointInternal(
                            rawElapsedMs: elapsed,
                            frame: projected,
                            brewing: projected.valveOpen && !projected.brewWait,
                            observation: snap.scaleObservation,
                            scaleReady: snap.scaleState == .ready,
                            scaleEpoch: snap.scaleEpoch,
                            confirmedBeverageHundredthsGram: snap.confirmedBeverageHundredthsGram,
                            nowMonoMs: now,
                            compensationTenths: compTenths
                        )
                        if let fbId = self.activeFeedbackShotId {
                            self.brewFeedbackTracker.observe(
                                shotId: fbId,
                                frame: projected,
                                atElapsedMs: self.activeShotElapsedMs
                            )
                        }
                    case .idle(let idle):
                        self.setLatestCoffeeFrameInternal(.idle(idle))
                    default:
                        break
                    }
                }

                let action = controller.evaluate(nowMs: now, scaleReady: scaleReady)
                switch action {
                case .none:
                    break
                case .hotSwitch(_, let nextParams, _):
                    let ok = await mock.hotSwitch(now: now, parameters: nextParams)
                    guard self.ownsMockRuntimeInternal(mock) else { break }
                    controller.onHotSwitchResult(
                        ok ? .succeeded() : .failed(reason: "Mock hot-switch rejected"),
                        nowMs: now
                    )
                case .stop(let stopReason, let trigger):
                    if trigger == .scaleDisconnected {
                        self.advancedScaleDisconnectAlertActive = true
                    }
                    await mock.stop()
                    guard self.ownsMockRuntimeInternal(mock) else { break }
                    self.captureMockHotSwitchStageMarkers(from: controller)
                    self.mockHotSwitchController = nil
                    self.mockHotSwitchTask = nil
                    self.activeHotSwitchStatus = nil
                    self.setShotStateInternal(.endedObserved)
                    self.setLastStopReasonTextInternal(self.localizedStopReason(stopReason))
                    await self.finalizeActiveShotFromExtension(status: .ended, reason: stopReason.rawValue)
                    guard self.ownsMockRuntimeInternal(mock) else { break }
                    await self.refreshMockSnapshotFromExtension()
                    self.syncIslandState()
                    self.syncIdleTimer()
                    return
                }

                if underlying == .endedObserved || underlying == .idle {
                    controller.markEnded(stoppedEarly: !controller.completedNormally)
                    let stopReason: StopReason = controller.completedNormally ? .stageComplete : .manual
                    self.captureMockHotSwitchStageMarkers(from: controller)
                    self.mockHotSwitchController = nil
                    self.mockHotSwitchTask = nil
                    self.activeHotSwitchStatus = nil
                    self.setShotStateInternal(.endedObserved)
                    self.setLastStopReasonTextInternal(self.localizedStopReason(stopReason))
                    await self.finalizeActiveShotFromExtension(status: .ended, reason: stopReason.rawValue)
                    guard self.ownsMockRuntimeInternal(mock) else { break }
                    await self.refreshMockSnapshotFromExtension()
                    self.syncIslandState()
                    self.syncIdleTimer()
                    return
                }

                self.activeHotSwitchStatus = controller.liveStatus(nowMs: now)
                self.syncIslandState()
                self.syncIdleTimer()
            }
        }
    }

    private func captureMockHotSwitchStageMarkers(from controller: HotSwitchExecutionController) {
        let built = controller.buildPersistedStageMarkers(points: liveShotPoints.map(\.elapsedMs))
        pendingAdvancedStageMarkers = built.map { marker in
            ShotStageMarker(
                stageNumber: marker.stageNumber,
                elapsedMs: marker.elapsedMs,
                summary: marker.summary
            )
        }
    }
}
