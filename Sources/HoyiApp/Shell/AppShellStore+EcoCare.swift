import Foundation
import HoyiData
import HoyiNetwork
import HoyiPresentation
import HoyiProtocol
import HoyiSession

// MARK: - AppShellStore M7 Eco-Care Extension (Visualizer, External Curves, Maintenance, Boiler Stability, Quick Review)

extension AppShellStore {
    private static let sharedVisualizerClient = VisualizerUploadClient()

    // MARK: - Lifecycle & Sandbox Isolation

    func resetEcoCareSnapshotsForSandboxSwitch() {
        maintenanceScheduleStore = nil
        maintenanceEvaluations = []
        maintenanceTrackedWaterMl = 0
        boilerStabilityTracker.reset()
        boilerStabilityAssessment = .unavailable
        pendingQuickReviewShotId = nil
        visualizerHasCredentials = false
        visualizerUsernameHint = nil
    }

    func instantiateEcoCareStores(sandbox targetSandbox: StorageSandbox) async {
        maintenanceScheduleStore = try? MaintenanceScheduleStore(sandbox: targetSandbox)
        refreshVisualizerCredentialPresence()
    }

    func refreshEcoCareSnapshots() async {
        await refreshMaintenanceSnapshot()
        refreshVisualizerCredentialPresence()
    }

    // MARK: - Maintenance Schedule & Descaling Safety Interlock

    var currentMachineCupCount: Int? {
        if case .idle(let idle) = latestCoffeeFrame {
            return idle.cupCount
        }
        return latestSettings?.cupCount
    }

    var currentSteamTemperatureHundredthsC: Int? {
        if case .idle(let idle) = latestCoffeeFrame {
            return idle.steamTemperatureHundredthsC
        }
        return nil
    }

    var descalingSafetyDecision: MaintenanceDescalingSafetyDecision {
        MaintenanceDescalingSafetyGate.evaluate(
            steamHeatingEnabled: latestSettings?.steamHeating,
            steamTemperatureHundredthsC: currentSteamTemperatureHundredthsC,
            telemetryFresh: machineHomeReadings.isFresh,
            isExtracting: isShotActiveOrUnsettled || manualShotActive
        )
    }

    var overdueMaintenanceCount: Int {
        maintenanceEvaluations.filter { $0.status == .overdue }.count
    }

    var dueSoonMaintenanceCount: Int {
        maintenanceEvaluations.filter { $0.status == .dueSoon }.count
    }

    func refreshMaintenanceSnapshot() async {
        guard let store = maintenanceScheduleStore else {
            if !maintenanceEvaluations.isEmpty { maintenanceEvaluations = [] }
            if maintenanceTrackedWaterMl != 0 { maintenanceTrackedWaterMl = 0 }
            return
        }
        let snap = await store.snapshot()
        let evals = await store.evaluations(
            nowMs: wallNowMsInternal(),
            currentCupCount: currentMachineCupCount
        )
        if maintenanceTrackedWaterMl != snap.trackedWaterMl {
            maintenanceTrackedWaterMl = snap.trackedWaterMl
        }
        if maintenanceEvaluations != evals {
            maintenanceEvaluations = evals
        }
    }

    func recordMaintenanceCompletion(kind: MaintenanceItemKind) async -> String? {
        guard let store = maintenanceScheduleStore else {
            return strings.bi("保养记录存储不可用", "Maintenance store unavailable")
        }
        do {
            _ = try await store.recordCompletion(
                kind: kind,
                atMs: wallNowMsInternal(),
                currentCupCount: currentMachineCupCount
            )
            await refreshMaintenanceSnapshot()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func updateMaintenanceSchedule(
        kind: MaintenanceItemKind,
        intervalDays: Int,
        intervalCups: Int?,
        intervalWaterMl: Int?
    ) async -> String? {
        guard let store = maintenanceScheduleStore else {
            return strings.bi("保养记录存储不可用", "Maintenance store unavailable")
        }
        do {
            _ = try await store.updateSchedule(
                kind: kind,
                intervalDays: intervalDays,
                intervalCups: intervalCups,
                intervalWaterMl: intervalWaterMl
            )
            await refreshMaintenanceSnapshot()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func recordMaintenanceWaterFromShot(points: [ShotPoint]) async {
        guard let store = maintenanceScheduleStore,
              let maxTenthsMl = points.map(\.waterTenthsMl).max(),
              maxTenthsMl >= 10 else {
            return
        }
        let ml = maxTenthsMl / 10
        _ = try? await store.addDispensedWaterMl(ml)
        await refreshMaintenanceSnapshot()
    }

    // MARK: - 20s Boiler Thermal Stability & Scale Low-Battery Warning

    var isScaleLowBattery: Bool {
        ScaleBatteryPolicy.shouldShowWarning(
            batteryPercent: latestScaleBatteryPercent,
            scaleConnected: scaleState == .ready
        )
    }

    func observeBoilerStability(
        frame: HoyiMessage?,
        settings: CoffeeSettings?,
        frameAtMs: Int64?,
        nowMs: Int64,
        isExtracting: Bool
    ) {
        guard coffeeState == .ready,
              sleepRaw != 1,
              !isExtracting,
              let frame,
              case .idle(let idle) = frame else {
            if !boilerStabilityTracker.samples.isEmpty {
                boilerStabilityTracker.reset()
            }
            if boilerStabilityAssessment != .unavailable {
                boilerStabilityAssessment = .unavailable
            }
            return
        }

        let sampleAtMs = frameAtMs ?? nowMs
        boilerStabilityTracker.recordIdleFrame(
            idle,
            compensationTenthsC: settings?.brewCompensationTenthsC ?? 0,
            atMs: sampleAtMs
        )
        let targetC = effectiveBrewTargetC ?? settings?.brewTemperatureC
        let heating = settings?.brewHeating ?? false
        let next = boilerStabilityTracker.assessment(
            targetTemperatureC: targetC,
            nowMs: nowMs,
            heatingEnabled: heating
        )
        if boilerStabilityAssessment != next {
            boilerStabilityAssessment = next
        }
    }

    func resetBoilerStability() {
        boilerStabilityTracker.reset()
        if boilerStabilityAssessment != .unavailable {
            boilerStabilityAssessment = .unavailable
        }
    }

    // MARK: - Multi-Format Community Curve Import

    func importExternalCurveText(_ raw: String) throws -> ExternalCurveImportResult {
        try ExternalCurveImporter.importCurve(raw)
    }

    // MARK: - Visualizer.coffee Credentials & Shot Upload

    func refreshVisualizerCredentialPresence() {
        let creds = VisualizerCredentialStore.load(from: credentialVault)
        let hasCreds = creds != nil
        let hint = creds?.username
        if visualizerHasCredentials != hasCreds {
            visualizerHasCredentials = hasCreds
        }
        if visualizerUsernameHint != hint {
            visualizerUsernameHint = hint
        }
    }

    func loadVisualizerCredentials() -> VisualizerCredentials? {
        VisualizerCredentialStore.load(from: credentialVault)
    }

    func saveVisualizerCredentials(username: String, password: String) -> String? {
        let creds = VisualizerCredentials(username: username, password: password)
        guard creds.isValid else {
            return strings.bi("请输入 Visualizer 账号与密码", "Enter Visualizer username and password")
        }
        do {
            try VisualizerCredentialStore.save(creds, to: credentialVault)
            refreshVisualizerCredentialPresence()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func clearVisualizerCredentials() -> String? {
        do {
            try VisualizerCredentialStore.clear(from: credentialVault)
            refreshVisualizerCredentialPresence()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func buildVisualizerPayloadInput(
        entry: ShotHistoryEntry,
        samples: [ShotPoint]
    ) -> VisualizerShotPayloadInput {
        let curveItem = allCurveLibraryItems.first(where: { $0.id == entry.curveId })
        let factory = factoryCurveCatalog?.curve(id: entry.curveId) ?? curveItem?.factoryCurve
        let custom = customCurves.first(where: { $0.id == entry.curveId }) ?? curveItem?.customDocument
        let curveTitle = factory?.name ?? custom?.name ?? curveItem?.name ?? entry.curveId
        let notes = brewJournalEntries[entry.id]?.notes
        let beanMeta: BeanMetadata? = notes?.beanId.flatMap { beanMetadataSnapshot.beans[$0] }
        let roastDate: String? = notes?.beanId.flatMap { beanId -> String? in
            guard let balance = beanBalances.first(where: { $0.batch.bean.id == beanId }) else {
                return nil
            }
            if let override = beanMetadataSnapshot.batches[balance.batch.id]?.roastedOnOverride,
               !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return override
            }
            if let epochDay = balance.batch.roastedOnEpochDay {
                let date = Date(timeIntervalSince1970: Double(epochDay) * 86_400.0)
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "yyyy-MM-dd"
                return formatter.string(from: date)
            }
            return nil
        }
        let appInfo = makeTraceAppInfoInternal()

        return VisualizerShotPayloadInput(
            entry: entry,
            samples: samples,
            curveTitle: curveTitle,
            customCurve: custom,
            factoryCurve: factory,
            journalNotes: notes,
            beanMetadata: beanMeta,
            batchRoastDate: roastDate,
            appVersion: appInfo.versionName
        )
    }

    func uploadShotToVisualizer(
        entry: ShotHistoryEntry,
        samples: [ShotPoint]
    ) async throws -> VisualizerUploadResult {
        let input = buildVisualizerPayloadInput(entry: entry, samples: samples)
        let creds = loadVisualizerCredentials()
        return try await Self.sharedVisualizerClient.upload(
            input: input,
            credentials: creds,
            runtimeMode: runtimeMode
        )
    }

    // MARK: - Post-Shot 3s Quick Review Bar

    func presentPostShotQuickReviewIfEligible(shotId: String) {
        guard !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pendingQuickReviewShotId = shotId
    }

    func dismissPostShotQuickReview() {
        pendingQuickReviewShotId = nil
    }

    func initialGrindForQuickReview(shotId: String) -> String {
        if let existing = brewJournalEntries[shotId]?.notes.grind,
           !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return existing
        }
        if let beanId = brewJournalEntries[shotId]?.notes.beanId,
           let lastGrind = beanMetadataSnapshot.beans[beanId]?.lastGrind,
           !lastGrind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return lastGrind
        }
        let activeBeanId: String?
        switch effectiveBeanState {
        case .explicitOverride(let dose, _, _):
            activeBeanId = dose.beanId
        case .defaultReady(_, let beanId, _, _),
             .defaultInsufficient(_, let beanId, _, _, _),
             .defaultDepleted(let beanId, _),
             .defaultArchived(let beanId, _),
             .defaultMissing(let beanId, _):
            activeBeanId = beanId
        case .skippedForNextShot(let defaultBeanId, _, _, _):
            activeBeanId = defaultBeanId
        case .none:
            activeBeanId = nil
        }
        if let activeBeanId,
           let lastGrind = beanMetadataSnapshot.beans[activeBeanId]?.lastGrind,
           !lastGrind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return lastGrind
        }
        return ""
    }

    func savePostShotQuickReview(
        shotId: String,
        rating: Int?,
        grind: String,
        flavorTags: [String]
    ) async -> String? {
        do {
            let trimmedGrind = grind.trimmingCharacters(in: .whitespacesAndNewlines)
            try await updateBrewJournalNotes(shotId: shotId) { notes in
                if let rating {
                    notes.rating = rating
                }
                if !trimmedGrind.isEmpty {
                    notes.grind = trimmedGrind
                }
                if !flavorTags.isEmpty {
                    let existing = notes.taste.trimmingCharacters(in: .whitespacesAndNewlines)
                    let joined = flavorTags.joined(separator: "、")
                    if existing.isEmpty {
                        notes.taste = joined
                    } else {
                        let missing = flavorTags.filter { !existing.contains($0) }
                        if !missing.isEmpty {
                            notes.taste = "\(existing)、\(missing.joined(separator: "、"))"
                        }
                    }
                }
            }
            if pendingQuickReviewShotId == shotId {
                pendingQuickReviewShotId = nil
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
