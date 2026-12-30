#if canImport(AppIntents)
import CryptoKit
import Foundation
import HoyiBluetooth
import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession

/// In-process bridge connecting Apple `AppIntents` (Siri / Shortcuts / Action Button)
/// to the active `AppShellStore` and strictly read-only `StorageSandbox.live` stores.
///
/// Safety boundaries:
/// - Single-target in-process only (zero App Extensions, zero CloudKit, zero new entitlements).
/// - Read-only intents (`CheckBeanInventoryIntent`, `GetLatestShotReviewIntent`) strictly read
///   `StorageSandbox.live` without ever mutating disk files or mixing `mock-sandbox/`.
/// - `SleepCoffeeMachineIntent` ONLY executes in `.live` mode after evaluating all 12 conservative
///   raw safety gates + `LiveRuntimeBridge.canAcceptRemoteSleepCommand()`, calling
///   `LiveRuntimeBridge.enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)`.
@MainActor
final class AppIntentLiveBridge {
    static let shared = AppIntentLiveBridge()

    private weak var store: AppShellStore?
    private var openAiForLatestShot: (() -> Void)?
    private var pendingOpenAiLatestShot: Bool = false

    private init() {}

    func bind(
        store: AppShellStore,
        openAiForLatestShot: @escaping () -> Void
    ) {
        self.store = store
        self.openAiForLatestShot = openAiForLatestShot
        if pendingOpenAiLatestShot {
            pendingOpenAiLatestShot = false
            openAiForLatestShot()
        }
    }

    func requestOpenAiLatestShot() {
        if let handler = openAiForLatestShot {
            pendingOpenAiLatestShot = false
            handler()
        } else {
            pendingOpenAiLatestShot = true
        }
    }

    func currentPreferredLanguage() async -> AppLanguage {
        if let store {
            return store.language
        }
        if let liveSandbox = try? StorageSandbox.applicationSupport(mode: .live),
           let stored = try? await PreferencesStore(sandbox: liveSandbox).readLanguage() {
            return stored
        }
        if let preferred = Locale.preferredLanguages.first, preferred.lowercased().hasPrefix("en") {
            return .english
        }
        return .chinese
    }

    // MARK: - Read-Only Live Sandbox Queries (Zero Mutation, Zero Mock Mixing)

    func readLiveBeanInventorySummary() async -> String {
        let isMockActive = store?.runtimeMode == .mock
        let language = await currentPreferredLanguage()

        // When active in Live mode, read directly from the already-opened Live stores.
        if let store, store.runtimeMode == .live, store.isBootstrapped,
           let inventory = store.beanInventoryStore,
           let defaultPref = store.defaultBeanPreferenceStore {
            return await Self.computeBeanInventorySummary(
                defaultPref: defaultPref,
                inventory: inventory,
                metadata: store.beanMetadataStore,
                journalEntries: Array(store.brewJournalEntries.values),
                isMockActive: false,
                language: language
            )
        }

        // Cold-launch or Mock-active path: read strictly from `StorageSandbox.live` without creating/mutating files.
        guard let liveSandbox = try? StorageSandbox.applicationSupport(mode: .live) else {
            return BarStandbyPolicy.formatBeanInventorySummary(
                beanName: nil,
                remainingGrams: nil,
                estimatedCups: nil,
                isUnderOneCup: false,
                isMockActive: isMockActive,
                language: language
            )
        }

        let defaultPref = DefaultBeanPreferenceStore(sandbox: liveSandbox)
        let inventory = try? BeanInventoryStore(sandbox: liveSandbox)
        let metadata = try? BeanMetadataStore(sandbox: liveSandbox)

        guard let inventory else {
            return BarStandbyPolicy.formatBeanInventorySummary(
                beanName: nil,
                remainingGrams: nil,
                estimatedCups: nil,
                isUnderOneCup: false,
                isMockActive: isMockActive,
                language: language
            )
        }

        return await Self.computeBeanInventorySummary(
            defaultPref: defaultPref,
            inventory: inventory,
            metadata: metadata,
            journalEntries: [],
            isMockActive: isMockActive,
            language: language
        )
    }

    func readLiveLatestShotReviewSummary() async -> String {
        let isMockActive = store?.runtimeMode == .mock
        let language = await currentPreferredLanguage()

        // Active Live path: use already-open Live stores without spawning duplicate store instances.
        if let store, store.runtimeMode == .live, store.isBootstrapped {
            guard let latestEnded = store.historyEntries.first(where: { $0.status == .ended }) else {
                return BarStandbyPolicy.formatLatestShotSummary(
                    curveName: nil,
                    durationSeconds: nil,
                    yieldGrams: nil,
                    aiReviewLines: nil,
                    isMockActive: false,
                    language: language
                )
            }
            let curveName = store.resolveCurveDisplayName(for: latestEnded.curveId)
                ?? Self.fallbackCurveDisplayName(for: latestEnded.curveId, language: language)
            let durationSec = latestEnded.observedMachineElapsedSeconds
                ?? latestEnded.elapsedMs.map { Int(($0 + 500) / 1_000) }

            var yieldGrams = latestEnded.weightHundredthsGram.map { Double($0) / 100.0 }
            if let historyStore = store.shotHistoryStore,
               let points = try? await historyStore.loadSamples(id: latestEnded.id) {
                if let lastBev = points.last(where: { $0.beverageHundredthsGram != nil })?.beverageHundredthsGram {
                    yieldGrams = Double(lastBev) / 100.0
                } else if yieldGrams == nil,
                          let lastRaw = points.last(where: { $0.weightHundredthsGram != nil })?.weightHundredthsGram {
                    yieldGrams = Double(lastRaw) / 100.0
                }
            }

            let reviewResult: ShotReviewResult?
            if let cached = store.shotReviewAttempts[latestEnded.id] {
                reviewResult = cached
            } else {
                reviewResult = await store.shotReviewAttemptsStore?.read(shotId: latestEnded.id)
            }
            let reviewLines: [String]? = (reviewResult?.status == .ready)
                ? reviewResult?.text?.components(separatedBy: .newlines)
                : nil

            return BarStandbyPolicy.formatLatestShotSummary(
                curveName: curveName,
                durationSeconds: durationSec,
                yieldGrams: yieldGrams,
                aiReviewLines: reviewLines,
                isMockActive: false,
                language: language
            )
        }

        // Cold-launch or Mock-active path: strictly read-only file reads on `StorageSandbox.live`
        // (NEVER instantiating mutating `ShotHistoryStore.init` on `live/`).
        guard let liveSandbox = try? StorageSandbox.applicationSupport(mode: .live) else {
            return BarStandbyPolicy.formatLatestShotSummary(
                curveName: nil,
                durationSeconds: nil,
                yieldGrams: nil,
                aiReviewLines: nil,
                isMockActive: isMockActive,
                language: language
            )
        }

        let liveEntries = Self.readOnlyLiveShotEntries(sandbox: liveSandbox)
        guard let latestEnded = liveEntries.first(where: { $0.status == .ended }) else {
            return BarStandbyPolicy.formatLatestShotSummary(
                curveName: nil,
                durationSeconds: nil,
                yieldGrams: nil,
                aiReviewLines: nil,
                isMockActive: isMockActive,
                language: language
            )
        }

        let curveName = await Self.resolveLiveCurveNameReadOnly(
            curveId: latestEnded.curveId,
            sandbox: liveSandbox,
            language: language
        )
        let durationSec = latestEnded.observedMachineElapsedSeconds
            ?? latestEnded.elapsedMs.map { Int(($0 + 500) / 1_000) }
        let yieldGrams = Self.readOnlyLiveYieldGrams(
            shot: latestEnded,
            sandbox: liveSandbox
        )

        let reviewStore = ShotReviewAttemptsStore(sandbox: liveSandbox)
        let review = await reviewStore.read(shotId: latestEnded.id)
        let reviewLines: [String]? = (review?.status == .ready)
            ? review?.text?.components(separatedBy: .newlines)
            : nil

        return BarStandbyPolicy.formatLatestShotSummary(
            curveName: curveName,
            durationSeconds: durationSec,
            yieldGrams: yieldGrams,
            aiReviewLines: reviewLines,
            isMockActive: isMockActive,
            language: language
        )
    }

    // MARK: - 12-Gate Conservative Live Sleep (Exact Open MCP Safety Path)

    func requestConservativeSleep() async -> String {
        let language = await currentPreferredLanguage()
        guard let store, store.isBootstrapped else {
            return BarStandbyPolicy.formatSleepRefusal(
                reasonCode: "service_unavailable",
                isMockActive: false,
                isConnected: false,
                language: language
            )
        }

        guard store.runtimeMode == .live else {
            return BarStandbyPolicy.formatSleepRefusal(
                reasonCode: "mock_mode",
                isMockActive: true,
                isConnected: false,
                language: language
            )
        }

        guard let bridge = store.liveBridge else {
            return BarStandbyPolicy.formatSleepRefusal(
                reasonCode: "service_unavailable",
                isMockActive: false,
                isConnected: false,
                language: language
            )
        }

        // Exact 12-gate raw unfiltered evaluation mirrored 1:1 from Open MCP (`OpenMcpDeviceControl.sleepCoffeeMachine`).
        let gate = await bridge.remoteSleepGateSnapshot()
        if let rejection = Self.evaluateTwelveGateRefusal(gate: gate) {
            return BarStandbyPolicy.formatSleepRefusal(
                reasonCode: rejection.reasonCode,
                isMockActive: false,
                isConnected: rejection.isConnected,
                language: language
            )
        }

        // Defense-in-depth second-chance verification directly on `@HoyiSessionActor` before writing BLE.
        guard await bridge.canAcceptRemoteSleepCommand() else {
            return BarStandbyPolicy.formatSleepRefusal(
                reasonCode: "not_idle",
                isMockActive: false,
                isConnected: gate.coffeeState == .ready,
                language: language
            )
        }

        if (await bridge.enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)) != nil {
            return BarStandbyPolicy.formatSleepRefusal(
                reasonCode: "sleep_rejected",
                isMockActive: false,
                isConnected: gate.coffeeState == .ready,
                language: language
            )
        }

        await store.refreshLiveSnapshotFromExtension()
        return language == .chinese
            ? "已向咖啡机发送安全休眠指令，请以机身状态为准（蓝牙保持连接）。"
            : "Sent conservative sleep command to the coffee machine. Verify sleep state on the unit (Bluetooth remains connected)."
    }

    // MARK: - Private Read-Only & 12-Gate Helpers

    private static func evaluateTwelveGateRefusal(
        gate: LiveRuntimeRemoteSleepGateSnapshot
    ) -> (reasonCode: String, isConnected: Bool)? {
        // Gate 1: service_unavailable
        if !gate.serviceAvailable {
            return ("service_unavailable", false)
        }
        // Gate 2: firmware_unsupported (1.1.3-1.1.6 control allowlist)
        if gate.coffeeState == .unsupported || (gate.coffeeState == .ready && !gate.firmwareSupported) {
            return ("firmware_unsupported", gate.coffeeState == .ready)
        }
        // Gate 3: not_connected / downlink unresponsive
        if gate.coffeeState != .ready || gate.downlinkUnresponsive {
            return ("not_connected", false)
        }
        // Gate 4: extraction_active
        if DeviceConnectionGate.unsettled(gate.shotState)
            || gate.extractionActive
            || gate.scalePreflightActive
            || gate.sequenceActive
            || gate.pendingIdleFreshStartActive {
            return ("extraction_active", true)
        }
        // Gate 5: manual_extraction_active
        if gate.manualShotActive {
            return ("manual_extraction_active", true)
        }
        // Gate 6: preheat_active (never silently cancel preheat)
        if gate.brewPreparationState != .idle && gate.brewPreparationState != .unknown {
            return ("preheat_active", true)
        }
        // Gate 7: sleep_in_progress
        if gate.sleepWriteInProgress {
            return ("sleep_in_progress", true)
        }
        // Gate 8: machine_write_busy
        if gate.anyControlWriteInFlight {
            return ("machine_write_busy", true)
        }
        // Gate 9: recovery_required (raw unfiltered state, never UI-silenced)
        let hasRawRecovery = gate.machineWriteRecoveryPending
            || gate.restoredMachineWriteOrphan
            || gate.shotRecoveryPending
            || gate.restoredShotRecoveryOrphan
            || gate.manualSafetyActive
            || gate.anyWriteTrackerUnknown
            || gate.hasRawUnconfirmedMachineWrite
        if hasRawRecovery {
            return ("recovery_required", true)
        }
        // Gate 10: extraction telemetry frame / missing idle / stale telemetry
        if case .extraction = gate.lastCoffeeFrame {
            return ("extraction_active", true)
        }
        if !gate.hasIdleTelemetry {
            return ("not_idle", true)
        }
        if !gate.idleTelemetryFresh {
            return ("telemetry_stale", true)
        }
        // Gate 11: already_asleep / sleep_state_unknown
        if gate.sleepStateRaw == 1 {
            return ("already_asleep", true)
        }
        if gate.sleepStateRaw != 0 {
            return ("sleep_state_unknown", true)
        }
        // Gate 12: blocking_alarm (0xBFFF mask; only C16 / 0x4000 is non-blocking)
        let alarmBits = gate.alarmBits ?? 0
        if gate.blockingAlarm || !CoffeeAlarmPolicy.permitsNewControl(alarmBits) {
            return ("blocking_alarm", true)
        }
        if !gate.canAcceptRemoteSleep {
            return ("sleep_rejected", true)
        }
        return nil
    }

    private static func computeBeanInventorySummary(
        defaultPref: DefaultBeanPreferenceStore,
        inventory: BeanInventoryStore,
        metadata: BeanMetadataStore?,
        journalEntries: [BrewJournalEntry],
        isMockActive: Bool,
        language: AppLanguage
    ) async -> String {
        let defaultConfig = try? await defaultPref.current()
        let batches = await inventory.batches()
        let events = await inventory.events()
        let metaBeans = await metadata?.all() ?? [:]
        let metaBatches = await metadata?.allBatches() ?? [:]
        let lookup = BeanCupEstimate.DoseLookup(
            journalEntries: journalEntries,
            inventoryBatches: batches,
            inventoryEvents: events
        )

        if let defaultConfig {
            let snapshots = await DefaultBeanResolver.snapshots(from: inventory, metadata: metadata)
            let resolved = DefaultBeanResolver.resolve(
                defaultConfig: defaultConfig,
                skipNextShot: false,
                explicitPendingDose: nil,
                batches: snapshots,
                lastDoseMgForBean: { beanId in
                    if let configured = metaBeans[beanId]?.defaultDoseMg, configured > 0 {
                        return configured
                    }
                    let dose = lookup.resolveDose(beanId: beanId, beanMeta: metaBeans[beanId])
                    return dose.source == .brewStyleFallback ? nil : dose.doseMg
                },
                beanDisplayNameFor: { beanId, fallback in
                    let custom = metaBeans[beanId]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (custom?.isEmpty == false) ? custom : fallback
                }
            )

            switch resolved {
            case .defaultReady(let batchId, let beanId, let beanName, _):
                if let batch = batches.first(where: { $0.batch.id == batchId }) {
                    let est = BeanCupEstimate.estimateForBatch(batch, beanMeta: metaBeans[beanId], lookup: lookup)
                    return BarStandbyPolicy.formatBeanInventorySummary(
                        beanName: beanName,
                        remainingGrams: Double(max(0, batch.balanceMg)) / 1_000.0,
                        estimatedCups: est?.remainingCups,
                        isUnderOneCup: est?.isLessThanOneCup ?? false,
                        isMockActive: isMockActive,
                        language: language
                    )
                }
            case .defaultInsufficient(let batchId, let beanId, let beanName, let remainingMg, _):
                let batch = batches.first(where: { $0.batch.id == batchId })
                let est = batch.flatMap { BeanCupEstimate.estimateForBatch($0, beanMeta: metaBeans[beanId], lookup: lookup) }
                return BarStandbyPolicy.formatBeanInventorySummary(
                    beanName: beanName,
                    remainingGrams: Double(max(0, remainingMg)) / 1_000.0,
                    estimatedCups: est?.remainingCups ?? 0,
                    isUnderOneCup: remainingMg > 0,
                    isMockActive: isMockActive,
                    language: language
                )
            case .defaultDepleted(_, let beanName), .defaultArchived(_, let beanName):
                return BarStandbyPolicy.formatBeanInventorySummary(
                    beanName: beanName,
                    remainingGrams: 0,
                    estimatedCups: 0,
                    isUnderOneCup: false,
                    isMockActive: isMockActive,
                    language: language
                )
            case .defaultMissing(_, let beanName):
                return BarStandbyPolicy.formatBeanInventorySummary(
                    beanName: beanName,
                    remainingGrams: 0,
                    estimatedCups: 0,
                    isUnderOneCup: false,
                    isMockActive: isMockActive,
                    language: language
                )
            case .explicitOverride, .skippedForNextShot, .none:
                break
            }
        }

        // Fallback when no default bean is configured: summarize all active Live inventory batches.
        let activeBatches = batches.filter { balance in
            let batchMeta = metaBatches[balance.batch.id]
            let status = BeanMetadataStore.effectiveStorageStatus(batchMeta)
            let disabled = batchMeta?.archived == true
                || status.caseInsensitiveCompare(BeanMetadataStore.statusDone) == .orderedSame
                || status.caseInsensitiveCompare(BeanMetadataStore.statusFrozen) == .orderedSame
            return !disabled && balance.balanceMg > 0
        }
        let totalMg = activeBatches.reduce(Int64(0)) { $0 + max(0, $1.balanceMg) }
        let summary = BeanCupEstimate.summarizeInventoryCups(
            batches: activeBatches,
            metadataForBean: { metaBeans[$0] },
            lookup: lookup
        )
        return BarStandbyPolicy.formatBeanInventorySummary(
            beanName: nil,
            remainingGrams: totalMg > 0 ? Double(totalMg) / 1_000.0 : nil,
            estimatedCups: summary?.totalRemainingCups,
            isUnderOneCup: summary?.isLessThanOneCup ?? false,
            isMockActive: isMockActive,
            language: language
        )
    }

    private static func readOnlyLiveShotEntries(sandbox: StorageSandbox) -> [ShotHistoryEntry] {
        let historyURL = sandbox.historyDirectory.appendingPathComponent("entries_v1.tsv")
        guard let rawData = try? DurableFileStore.readData(at: historyURL),
              !rawData.isEmpty else {
            return []
        }
        let text = String(decoding: rawData, as: UTF8.self)
        var parsed: [ShotHistoryEntry] = []
        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = String(rawLine)
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let entry = decodeShotHistoryRow(line) else { continue }
            if RealExtractionClassifier.isShortManualRinse(
                curveId: entry.curveId,
                ended: entry.status == .ended,
                seconds: entry.observedMachineElapsedSeconds,
                interrupted: entry.machineTimingInterrupted
            ) {
                continue
            }
            parsed.append(entry)
        }
        return parsed.sorted { $0.startedAtMs > $1.startedAtMs }
    }

    private static func decodeShotHistoryRow(_ line: String) -> ShotHistoryEntry? {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard (8...14).contains(fields.count),
              let id = decodeBase64URL(fields[0]), !id.isEmpty,
              let curveId = decodeBase64URL(fields[1]), !curveId.isEmpty,
              let startedAtMs = Int64(fields[2]), startedAtMs >= 0,
              let status = ShotStatus(rawValue: fields[5]),
              let reasonRaw = decodeBase64URL(fields[6]) else {
            return nil
        }
        let endedAtMs = fields[3].isEmpty ? nil : Int64(fields[3])
        let elapsedMs = fields[4].isEmpty ? nil : Int64(fields[4])
        let weight = fields[7].isEmpty ? nil : Int(fields[7])
        let slot = (fields.count > 8 && !fields[8].isEmpty) ? Int(fields[8]) : nil
        let observedRunning = (fields.count > 9 && fields[9] == "true")
        let machineSeconds = (fields.count > 10 && !fields[10].isEmpty) ? Int(fields[10]) : nil
        let evidenceVersion = (fields.count > 11 && !fields[11].isEmpty) ? (Int(fields[11]) ?? 0) : 0
        let sampleCoverage = (fields.count > 12 && !fields[12].isEmpty) ? Int64(fields[12]) : nil
        let interrupted: Bool? = {
            guard fields.count > 13 && !fields[13].isEmpty else { return nil }
            if fields[13] == "true" { return true }
            if fields[13] == "false" { return false }
            return nil
        }()
        return ShotHistoryEntry(
            id: id,
            curveId: curveId,
            startedAtMs: startedAtMs,
            endedAtMs: endedAtMs,
            elapsedMs: elapsedMs,
            status: status,
            reason: reasonRaw.isEmpty ? nil : reasonRaw,
            weightHundredthsGram: weight,
            slot: slot,
            observedRunning: observedRunning,
            observedMachineElapsedSeconds: machineSeconds,
            timingEvidenceVersion: evidenceVersion,
            observedSampleCoverageMs: sampleCoverage,
            machineTimingInterrupted: interrupted
        )
    }

    private static func readOnlyLiveYieldGrams(
        shot: ShotHistoryEntry,
        sandbox: StorageSandbox
    ) -> Double? {
        if ShotHistoryStore.isValidShotId(shot.id) {
            let rawURL = sandbox.samplesDirectory.appendingPathComponent("samples-\(shot.id).tsv")
            let bevURL = sandbox.samplesDirectory.appendingPathComponent("beverage-samples-\(shot.id).tsv")
            if let rawData = try? DurableFileStore.readData(at: rawURL),
               let bevData = try? DurableFileStore.readData(at: bevURL),
               bevData.count <= ShotHistoryStore.maxSampleFileBytes {
                let rawDigest = SHA256.hash(data: rawData).map { String(format: "%02x", $0) }.joined()
                let lines = String(decoding: bevData, as: UTF8.self)
                    .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
                    .map(String.init)
                if lines.count >= 4,
                   lines[0] == "# openhoyi-shot-beverage-v1",
                   lines[2] == "# raw-sha256=\(rawDigest)" {
                    for line in lines.dropFirst(3).reversed() {
                        let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                        if cols.count == 4, let value = Int(cols[1]), value >= 0 {
                            return Double(value) / 100.0
                        }
                    }
                }
            }
        }
        return shot.weightHundredthsGram.map { Double($0) / 100.0 }
    }

    private static func resolveLiveCurveNameReadOnly(
        curveId: String,
        sandbox: StorageSandbox,
        language: AppLanguage
    ) async -> String {
        if curveId == ShotHistoryStore.manualCurveId {
            return language == .chinese ? "左拨杆手动萃取" : "Manual Left Lever"
        }
        if curveId == ShotHistoryStore.leverAutoCurveId {
            return language == .chinese ? "右拨杆自动萃取" : "Auto Right Lever"
        }
        if let preset = CurveSequenceCatalog.find(id: curveId) {
            return preset.name
        }
        if let seqStore = try? CurveSequenceStore(sandbox: sandbox),
           let name = await seqStore.historicalName(id: curveId) {
            return name
        }
        if let customStore = try? CustomCurveStore(sandbox: sandbox),
           let name = await customStore.historicalName(id: curveId) {
            return name
        }
        if let catalog = try? BundledFactoryCurveCatalog.loadBundled(),
           let factory = catalog.curve(id: curveId) {
            return factory.name
        }
        return fallbackCurveDisplayName(for: curveId, language: language)
    }

    private static func fallbackCurveDisplayName(for curveId: String, language: AppLanguage) -> String {
        if curveId == ShotHistoryStore.manualCurveId {
            return language == .chinese ? "左拨杆手动萃取" : "Manual Left Lever"
        }
        if curveId == ShotHistoryStore.leverAutoCurveId {
            return language == .chinese ? "右拨杆自动萃取" : "Auto Right Lever"
        }
        return curveId
    }

    private static func decodeBase64URL(_ text: String) -> String? {
        var base64 = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
#endif
