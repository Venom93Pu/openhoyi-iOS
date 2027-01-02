import Foundation
import HoyiBluetooth
import HoyiData
import HoyiDiagnostics
import HoyiNetwork
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// Single `@MainActor` root shell store coordinating runtime mode switching (`.live` / `.mock`),
/// isolated `StorageSandbox` instances, preferences, navigation lock, preheat shell projection,
/// active curve/quick slots, live extraction samples, 7-tier Dynamic Island state, shot history,
/// BLE device discovery/Keychain credentials, `LiveRuntimeBridge` (on `@HoyiSessionActor`),
/// machine settings, and diagnostic ZIP exports.
@MainActor
@Observable
final class AppShellStore {
    private static let presetsGroup = PreferenceGroup.presets
    private static let idleTimerGroupName = "app_idle_timer"
    private static let maxLivePoints = ShotHistoryStore.maxPoints

    private(set) var runtimeMode: AppRuntimeMode
    private(set) var sandbox: StorageSandbox
    private(set) var preferencesStore: PreferencesStore
    private(set) var shotHistoryStore: ShotHistoryStore?
    private(set) var credentialVault: any CredentialVault
    private(set) var factoryCurveCatalog: BundledFactoryCurveCatalog?
    private(set) var traceStore: TraceStore?
    private(set) var crashReportStore: CrashReportStore?
    private(set) var bluetoothCoordinator: CentralManagerCoordinator?
    private(set) var liveBridge: LiveRuntimeBridge?
    private(set) var mockRuntime: MockDeviceRuntime?
    @ObservationIgnored private(set) var mockSnapshot: MockSnapshot?

    var selectedDestination: TaskDestination = .brew
    private(set) var appearance: AppAppearance = AppAppearance()
    private(set) var fontSize: AppFontSize = .medium
    private(set) var language: AppLanguage = .chinese
    private(set) var navigationVisibility: NavigationVisibility = NavigationVisibility()
    private(set) var keepScreenAwakeEnabled: Bool = true

    // Active curve & quick slots (1...5)
    private(set) var activeCurveId: String?
    private(set) var quickSlotCurveIds: [Int: String] = [:]

    // M2 Curves & Sequences state (Task 9)
    let pendingCurveDeletionState = PendingCurveDeletionState()
    let xBloomImporter = XBloomCurveImporter()
    var customCurveStore: CustomCurveStore?
    var curveSequenceStore: CurveSequenceStore?
    var curveUsageLedger: CurveUsageLedger?
    var curveLibrary: CurveLibrary?
    var customCurves: [CustomCurveDocument] = []
    var userSequences: [CurveSequenceDocument] = []
    var presetSequences: [CurveSequenceDocument] = CurveSequenceCatalog.allPresets
    var allCurveLibraryItems: [CurveLibraryItem] = []
    var quickSlotBindings: [Int: String] = [:]
    var pendingDeletionBanner: PendingCurveDeletionBanner?
    var pendingIncomingCurveImport: String?
    var curveUsageStatsById: [String: CurveUsageStats] = [:]
    var activeSequenceStatus: SequenceExecutionController.LiveStatus?
    var activeSequenceTerminalReason: String?
    var pendingDeletionCountdownTask: Task<Void, Never>?
    var mockSequenceTask: Task<Void, Never>?
    var mockSequenceController: SequenceExecutionController?
    var mockSequenceStopRequested: Bool = false
    var mockSequenceStopReason: String = StopReason.manual.rawValue
    var activeHotSwitchStatus: HotSwitchExecutionController.LiveStatus? {
        didSet {
            observeHotSwitchStatusChangeForAcousticRadar(oldValue: oldValue, newValue: activeHotSwitchStatus)
        }
    }
    var advancedScaleDisconnectAlertActive: Bool = false
    var mockHotSwitchTask: Task<Void, Never>?
    var mockHotSwitchController: HotSwitchExecutionController?
    var mockHotSwitchStopRequested: Bool = false
    var mockHotSwitchStopReason: String = StopReason.manual.rawValue
    @ObservationIgnored var pendingAdvancedStageMarkers: [ShotStageMarker]? = nil
    var activeShotCurveId: String?
    var activeShotSlot: Int = 7
    var activeShotSequenceDoc: CurveSequenceDocument?

    // M2 Beans & Brew Journal state (Task 10) + M5a Default Bean, Cup Estimate & Review Attempts
    var beanInventoryStore: BeanInventoryStore?
    var beanMetadataStore: BeanMetadataStore?
    var todayBeanMenuStore: TodayBeanMenuStore?
    var beanPreparationStore: BeanPreparationStore?
    var brewJournalStore: BrewJournalStore?
    var defaultBeanPreferenceStore: DefaultBeanPreferenceStore?
    var shotReviewAttemptsStore: ShotReviewAttemptsStore?
    var aiAnalysisReportStore: AiAnalysisReportStore?
    var beanBalances: [BatchBalance] = []
    var beanInventoryEvents: [InventoryEvent] = []
    var beanMetadataSnapshot = BeanMetadataSnapshot()
    var todayMenuSnapshot = TodayBeanMenuSnapshot(
        barSignature: TodayBeanMenuStore.defaultBarSignature,
        customBarSignature: nil,
        sharedShopSignature: nil,
        hiddenBatchIds: [],
        shownHoldBatchIds: []
    )
    var beanPreparationState: BeanPreparationDose?
    var unconfirmedDoseBanner: BeanPreparationDose?
    var brewJournalEntries: [String: BrewJournalEntry] = [:]
    var lastBeanSettlementReport: BeanSettlementReport?
    var defaultBeanConfig: DefaultBeanConfig?
    var defaultBeanSkipNextShot: Bool = false
    var defaultBeanRevision: UInt64 = 0
    var effectiveBeanState: DefaultBeanResolver.EffectiveBeanState = .none
    var resolvedDefaultBadgeBatchId: String?
    var beanDoseLookup = BeanCupEstimate.DoseLookup(
        journalEntries: [],
        inventoryBatches: [],
        inventoryEvents: []
    )
    var beanInventoryCupSummary: BeanCupEstimate.InventoryCupSummary?
    var beanShotOriginLookup: [String: BeanLedgerReasonFormatter.ShotOrigin] = [:]
    var shotReviewAttempts: [String: ShotReviewResult] = [:]
    var aiAnalysisReports: [AiAnalysisReport] = []

    // M5a Chart series visibility (`chart_series`) & toggleable `#378` pure-display smoothing (`chart_display`)
    private(set) var chartSeriesSelection: ChartSeriesSelection.State = .default
    private(set) var chartAdaptiveSmoothingEnabled: Bool = FixedChartAxes.defaultAdaptiveSmoothing

    // M7 Ghost reference shot overlay state (see AppShellStore+GhostShot.swift)
    var ghostReferenceEnabled: Bool = false
    var pinnedGhostShotId: String? = nil
    var activeGhostTrack: GhostShotTrack? = nil

    // M2 Media, Preferences, Audio Hook & Backup state (Task 11)
    // Concrete media/audio/backup-folder coordinators bind to these hooks without Task 8 referencing sibling files.
    var appBackupEngine: AppBackupEngine?
    var pageBackgroundConfig = PageBackgroundConfig()
    var brewFeedbackEnabled: Bool = false
    var onBrewFeedbackReady: ((BrewFeedbackLevel) -> Void)?
    var brewFeedbackTracker = BrewFeedbackTracker()
    var activeFeedbackShotId: String?
    var shotShareOptions = ShotShareOptions()
    var curveShareOptions = CurveShareOptions()
    var lastBackupManifest: AppBackupManifest?
    var isBackupOperationInFlight: Bool = false

    // M5b Multi-Provider HOYI.AI Coordinator & single-point Sheet routing
    private(set) var aiCoordinator: AppAiCoordinator?
    var activeAiWorkbenchRequest: AiWorkbenchSheetRequest?
    var pendingCurveAiHandoffRequest: AiWorkbenchSheetRequest?

    // M5c LAN Ecosystem (BeanShelf Sync + Open MCP) Coordinator & Proposal Handoff
    private(set) var lanCoordinator: AppLanCoordinator?
    var activeMcpEditorHandoffRequest: McpEditorHandoffRequest?
    var beanSyncLinkStore: BeanSyncLinkStore?
    @ObservationIgnored var lanShotUpdatedDebounceTasks: [String: Task<Void, Never>] = [:]

    // Shot Video Capture & Companion Mode (sandbox-isolated, zero BLE write handles)
    private(set) var shotMediaStore: ShotMediaStore?
    private(set) var shotCaptureCoordinator: ShotCaptureCoordinator?
    private(set) var isShotCameraCompanionActive: Bool = false
    private(set) var isCompanionServerRecording: Bool = false
    private(set) var companionServerRecordingShotId: String? = nil
    private(set) var companionServerRecordingElapsedSeconds: Int = 0
    var pendingShotCameraPairPayload: ShotCameraPairingQRPayload? = nil
    @ObservationIgnored private var companionRecordingTimerTask: Task<Void, Never>? = nil
    @ObservationIgnored private var companionRecordingStartedDate: Date? = nil

    // V0.13.0 Extraction Lab: Blind A/B/C Cupping Lab (sandbox-isolated, backup-excluded)
    private(set) var blindCuppingStore: BlindCuppingStore?
    private(set) var blindCuppingSessions: [BlindCuppingSession] = []
    var activeBlindCuppingSession: BlindCuppingSession?

    // M7 Zero-Entitlement & Paid Native iCloud Incremental Sync Coordinator
    let cloudDriveSyncCoordinator = CloudDriveSyncCoordinator()
    var coffeeHubLabRoastCacheStore: CoffeeHubLabRoastCacheStore?
    var coffeeHubLabRoastSnapshot = CoffeeHubLabRoastCacheSnapshot()
    var sharedAiKeychainSyncRevision: UInt64 = 0
    @ObservationIgnored var isApplyingCloudDriveSyncReload: Bool = false
    @ObservationIgnored var cloudDriveObservationArmed: Bool = false

    // M8 LAN Full Cross-Device Incremental Sync Coordinator (`_openhoyi-sync._tcp`, `full_sync_v1`)
    let lanFullSyncCoordinator = LanFullSyncCoordinator()
    @ObservationIgnored let lanFullSyncHostBusyBox = LanFullSyncBusyFlagBox()
    var pendingLanFullSyncPairRequest: LanFullSyncPairLaunchRequest? = nil

    // M9 Manual Bean Lifecycle Undo Banner (6s timed lossless undo for mark_done / delete)
    struct PendingBeanLifecycleUndo: Identifiable, Equatable, Sendable {
        let id: String
        let actionLabelZh: String
        let actionLabelEn: String
        let token: BeanLifecycleOps.LifecycleUndo

        init(
            id: String = UUID().uuidString.lowercased(),
            actionLabelZh: String,
            actionLabelEn: String,
            token: BeanLifecycleOps.LifecycleUndo
        ) {
            self.id = id
            self.actionLabelZh = actionLabelZh
            self.actionLabelEn = actionLabelEn
            self.token = token
        }
    }
    var pendingBeanLifecycleUndo: PendingBeanLifecycleUndo? = nil
    @ObservationIgnored var pendingBeanUndoExpiryTask: Task<Void, Never>? = nil

    // M7 Module B: One-Shot Brew Override & Adaptive Predictive Stop state
    struct PendingPostStopDripShot {
        let shotId: String
        let curveId: String
        let initialWeightHundredthsGram: Int?
        let points: [ShotPoint]
        let stageMarkers: [ShotStageMarker]
        let observedRunning: Bool
        let shouldTriggerAiReview: Bool
        let runtimeMode: AppRuntimeMode
    }
    var oneShotBrewOverride: OneShotBrewOverride?
    var predictiveStopEnabled: Bool = false
    var adaptiveStopLagStore: AdaptiveStopLagStore?
    var adaptiveStopLagEntries: [String: AdaptiveStopLagEntry] = [:]
    var lastAppliedPostStopDripSeq: UInt64 = 0
    @ObservationIgnored var pendingPostStopDripShot: PendingPostStopDripShot? = nil
    @ObservationIgnored var pendingPostStopDripTimeoutTask: Task<Void, Never>? = nil

    // M7 Eco-Care state (Maintenance Schedule, 20s Boiler Stability, Visualizer, Post-Shot Quick Review)
    var maintenanceScheduleStore: MaintenanceScheduleStore?
    var maintenanceEvaluations: [MaintenanceItemEvaluation] = []
    var maintenanceTrackedWaterMl: Int = 0
    @ObservationIgnored var boilerStabilityTracker = BoilerStabilityTracker()
    var boilerStabilityAssessment: BoilerStabilityAssessment = .unavailable
    var pendingQuickReviewShotId: String?
    var visualizerHasCredentials: Bool = false
    var visualizerUsernameHint: String?

    // V0.11.0 Barista Presence, Acoustic Radar, Preheat ETA & OLED Dim Standby state
    var baristaPresencePreferencesStore: BaristaPresencePreferencesStore?
    var baristaPresenceSettings: BaristaPresenceSettings = BaristaPresenceSettings()
    var preheatEtaSnapshot: PreheatEtaSnapshot = .unavailable
    var preheatNotificationDenied: Bool = false
    var lastAcousticCue: BrewAcousticCue?
    var acousticPulseNonce: Int = 0
    var isAppForegroundActive: Bool = true
    var cupWakeTriggerEvent: CupWakeEvent?
    var cupWakeTriggerNonce: Int = 0
    @ObservationIgnored let screenBrightnessController = ScreenBrightnessController()
    @ObservationIgnored let brewAcousticSynthPlayer = BrewAcousticSynthPlayer()
    @ObservationIgnored let preheatNotificationBridge = PreheatReadyNotificationBridge()
    @ObservationIgnored var preheatEtaEstimator = PreheatEtaEstimator()
    @ObservationIgnored var lastNotifiedPreheatAlertCycleId: UInt64 = 0
    @ObservationIgnored var preheatSlopePersistTask: Task<Void, Never>?
    @ObservationIgnored var brewAcousticRadarEngine = BrewAcousticRadarEngine()
    @ObservationIgnored var brewAcousticRadarShotActive: Bool = false
    @ObservationIgnored var brewAcousticRadarActiveShotId: String?
    @ObservationIgnored var brewAcousticRadarActiveKind: BrewRadarShotKind?
    @ObservationIgnored var brewAcousticRadarConfiguredTargetWeightHg: Int?
    @ObservationIgnored var brewAcousticRadarLastHotSwitchStageIndex: Int = 0
    @ObservationIgnored var brewAcousticRadarLastHotSwitchTargetTenths: Int?
    @ObservationIgnored var brewAcousticRadarLastHotSwitchIsPressure: Bool = false
    @ObservationIgnored var cupWakeDetector = CupWakeDetector()
    @ObservationIgnored var lastCupWakeSampleReceivedAtMs: Int64?

    // Live / mock hardware telemetry projections driving shell status, Home, Extraction & locks
    private(set) var shotState: ExtractionState = .idle
    private(set) var manualShotActive: Bool = false
    private(set) var rightLeverAutoActive: Bool = false
    private(set) var canDismissUnconfirmedWriteReminder: Bool = false
    private(set) var latestLeverOpeningPercent: Int?
    private(set) var hasRawUnconfirmedMachineWriteForRemoteControl: Bool = false
    private(set) var rawMachineWriteRecoveryKind: MachineWriteRecoveryState.Kind?
    private(set) var scalePreflight: Bool = false
    private(set) var brewPreparationState: BrewPreparation.State = .idle
    private(set) var preheatTargetC: Int?
    private(set) var preheatCurveName: String?
    private(set) var correctedTempHundredthsC: Int?
    private(set) var coffeeState: DeviceState = .disconnected
    private(set) var scaleState: DeviceState = .disconnected
    private(set) var sleepRaw: Int?

    private(set) var latestCoffeeFrame: HoyiMessage?
    private(set) var latestCoffeeAtMs: Int64?
    private(set) var latestSettings: CoffeeSettings?
    private(set) var latestSettingsAtMs: Int64?
    private(set) var latestSleepSchedule: WeeklySleepSchedule?
    private(set) var latestAlarmBits: UInt16?
    private(set) var latestAlarmAtMs: Int64?
    private(set) var latestScaleObservation: ScaleObservation?
    private(set) var latestScaleCapabilities: ScaleCapabilities?
    private(set) var latestScaleProtocolId: String?
    private(set) var latestScaleBatteryPercent: Int?
    private(set) var scaleTareStatusKey: String = "home_tare_idle"
    private(set) var tareState: StandaloneTare.State = .idle
    private(set) var machineWriteBusy: Bool = false
    private(set) var canResyncUnknownWrite: Bool = false
    private(set) var effectiveBrewTargetC: Int?
    private(set) var effectiveSteamTargetC: Int?
    private(set) var latestReadbackGapAtMs: Int64?
    private(set) var pendingIdleFreshStartActive: Bool = false
    private(set) var lastObservedMonotonicMs: Int64 = 0

    // Dynamic Island & fault/recovery state
    private(set) var controlUnresponsive: Bool = false
    private(set) var startUnresponsive: Bool = false
    private(set) var reconnectedNotice: Bool = false
    private(set) var unknownWriteKind: ExtractionIslandUnknownWriteKind?
    private(set) var unknownWriteDetail: String?
    private(set) var liveShotRecoveryPending: Bool = false
    private(set) var injectedUnknownActive: Bool = false
    private var islandController = ExtractionIslandController()
    private(set) var islandState = ExtractionIslandController.State(items: [], collapsed: false, popoverOpen: false)

    // Live extraction chart & shot persistence
    private(set) var liveShotPoints: [ShotPoint] = []
    @ObservationIgnored private var beverageWeightEstimator = BeverageWeightEstimator()
    private(set) var activeShotId: String?
    private(set) var activeShotStartWallMs: Int64?
    private(set) var activeShotStartMonotonicMs: Int64?
    private(set) var activeShotElapsedMs: Int64 = 0
    private(set) var lastStopReasonText: String?
    private(set) var isStartingExtraction: Bool = false
    private(set) var isStoppingExtraction: Bool = false
    private var emergencyStopRequestedDuringStart: Bool = false
    private var activeShotObservedRunning: Bool = false
    var activeShotIsPassive: Bool = false
    var activeShotPassiveRightLever: Bool = false

    // History list & selection
    private(set) var historyEntries: [ShotHistoryEntry] = []
    private(set) var emptySampleHistoryIds: Set<String> = []
    var hideEmptySampleHistory: Bool = false
    var selectedHistoryId: String?

    // Devices & BLE scanning
    private(set) var discoveredDevices: [DiscoveredBluetoothDevice] = []
    private(set) var isScanningBLE: Bool = false
    private(set) var coffeeDeviceAddress: String?
    private(set) var scaleDeviceAddress: String?
    private(set) var savedCoffeePasswordAddresses: Set<String> = []
    private(set) var coffeeAuthFailureAddress: String?
    private(set) var coffeeLastFailure: CoffeeSessionFailure?
    private(set) var bleScanMessage: String?
    private(set) var rememberedDevices: RememberedDevicePreferences = RememberedDevicePreferences()
    private(set) var coffeeAutoConnectPausedRemainingSec: Int?
    private(set) var scaleAutoConnectPausedRemainingSec: Int?

    // Diagnostics storage & ZIP export
    private(set) var diagnosticsStorageBytes: Int64 = 0
    private(set) var diagnosticsStorageFiles: Int = 0
    private(set) var lastExportedZipURL: URL?
    private(set) var isExportingDiagnostics: Bool = false

    // Mock-only UI simulation toggles
    private(set) var mockReadOnlyScaleMode: Bool = false
    private(set) var mockManualLeverActive: Bool = false
    private var mockPassiveShotDetector = PassiveShotDetector()

    var statusBannerMessage: String?
    private(set) var isSwitchingMode: Bool = false
    private(set) var isBootstrapped: Bool = false
    private(set) var strings: HoyiStrings

    @ObservationIgnored private var mockPollingTask: Task<Void, Never>?
    @ObservationIgnored private var mockPollingIdleMode: Bool = false
    @ObservationIgnored private var mockLastObservedMonotonicMs: Int64 = 0
    private var livePollingTask: Task<Void, Never>?
    private var liveNotificationTask: Task<Void, Never>?
    private var lastDrainedExtractionSampleSeq: UInt64 = 0
    private var coffeeAutoConnectPolicy = AutoConnectRolePolicy()
    private var scaleAutoConnectPolicy = AutoConnectRolePolicy()
    private var autoConnectEvaluationInFlight: Bool = false
    private var liveSnapshotEpoch: UInt64 = 0
    private var lastAppliedBridgeMessageSeq: UInt64 = 0
    private var pendingCoffeePasswordToPersist: (address: String, password: String)?
    private var appInForeground: Bool = true
    private let baseDirectoryOverride: URL?
    private var cachedTraceStores: [AppRuntimeMode: TraceStore] = [:]
    private var cachedCrashStores: [AppRuntimeMode: CrashReportStore] = [:]
    private var cachedExitReasonStores: [AppRuntimeMode: ExitReasonStore] = [:]

    var isStartingOrStopping: Bool {
        isStartingExtraction || isStoppingExtraction
    }

    var theme: HoyiTheme {
        HoyiTheme(appearance: appearance)
    }

    var activeCurve: FactoryCurve? {
        guard let activeCurveId else { return nil }
        return factoryCurveCatalog?.curve(id: activeCurveId)
    }

    var isPureLeftLeverObserveOnly: Bool {
        manualShotActive && !rightLeverAutoActive
    }

    var chartDisplaySmoother: any ChartDisplaySmoothingPolicy {
        ChartDisplaySmoother.policy(adaptiveSmoothingEnabled: chartAdaptiveSmoothingEnabled)
    }

    var hasLeverOpeningInLiveShot: Bool {
        isPureLeftLeverObserveOnly || liveShotPoints.contains { $0.leverOpeningPercent != nil }
    }

    var machineRecoveryGuide: MachineRecoveryGuide? {
        if liveShotRecoveryPending || (shotState == .outcomeUnknown && !canDismissUnconfirmedWriteReminder) {
            return MachineRecoveryGuide.build(
                kind: .shot,
                connectedOriginal: coffeeState == .ready,
                awakeIdle: coffeeState == .ready && sleepRaw != 1 && !isShotActiveOrUnsettled && !manualShotActive,
                freshEvidenceReady: machineHomeReadings.isFresh,
                canAcknowledge: coffeeState == .ready && sleepRaw != 1 && !isShotActiveOrUnsettled && !manualShotActive,
                canRefreshReadback: canResyncUnknownWrite,
                refreshBusy: machineWriteBusy,
                canDismiss: false
            )
        }
        let writeKind = currentMachineWriteRecoveryKind
        if let visibleKind = MachineRecoveryGuide.visibleKindForWrite(
            kind: writeKind,
            preparation: brewPreparationState,
            consumedByActiveShot: manualShotActive
        ) {
            return MachineRecoveryGuide.build(
                kind: visibleKind,
                connectedOriginal: coffeeState == .ready,
                awakeIdle: coffeeState == .ready && sleepRaw != 1 && !isShotActiveOrUnsettled && !manualShotActive,
                freshEvidenceReady: machineHomeReadings.isFresh,
                canAcknowledge: coffeeState == .ready && sleepRaw != 1 && machineHomeReadings.isFresh,
                canRefreshReadback: canResyncUnknownWrite,
                refreshBusy: machineWriteBusy,
                canDismiss: canDismissUnconfirmedWriteReminder
            )
        }
        if writeKind == nil && brewPreparationState == .unknown && canDismissUnconfirmedWriteReminder {
            return MachineRecoveryGuide.build(
                kind: .brewWait,
                connectedOriginal: coffeeState == .ready,
                awakeIdle: coffeeState == .ready && sleepRaw != 1 && !isShotActiveOrUnsettled && !manualShotActive,
                freshEvidenceReady: machineHomeReadings.isFresh,
                canAcknowledge: coffeeState == .ready && sleepRaw != 1 && machineHomeReadings.isFresh,
                canRefreshReadback: canResyncUnknownWrite,
                refreshBusy: machineWriteBusy,
                canDismiss: true
            )
        }
        return nil
    }

    var shouldShowHomeRecoveryAcknowledgeButton: Bool {
        HomeRecoveryNoticePolicy.shouldShowAcknowledgeButton(
            splitRecovery: false,
            hasManualSafetyMessage: liveShotRecoveryPending || shotState == .outcomeUnknown || isTareUnknownActive,
            machineWriteRecoveryKind: currentMachineWriteRecoveryKind,
            brewPreparationState: brewPreparationState,
            brewWaitConsumedByActiveShot: manualShotActive,
            machineWriteAcknowledgementAvailable: coffeeState == .ready && sleepRaw != 1,
            localWriteProgress: machineWriteBusy,
            canDismissWrite: canDismissUnconfirmedWriteReminder
        )
    }

    var isNavigationLocked: Bool {
        ExtractionNavigationLock.isLocked(
            shotState: shotState,
            manualShotActive: manualShotActive,
            scalePreflight: scalePreflight
        )
    }

    var isShotActiveOrUnsettled: Bool {
        shotState == .starting
            || shotState == .running
            || shotState == .stopRequested
            || mockSequenceTask != nil
            || mockHotSwitchTask != nil
    }

    var isTareUnknownActive: Bool {
        tareState == .unknown
    }

    var isUnknownOutcomeActive: Bool {
        shotState == .outcomeUnknown || unknownWriteKind != nil || liveShotRecoveryPending || isTareUnknownActive
    }

    var isDeviceBusyForBackup: Bool {
        isNavigationLocked
            || isUnknownOutcomeActive
            || isShotActiveOrUnsettled
            || isStartingOrStopping
            || hasLanInFlightWriteTransaction
    }

    var preheatSnapshot: PreheatShellSnapshot {
        PreheatShellPolicy.resolve(
            running: isBootstrapped,
            coffeeState: coffeeState,
            preparationState: brewPreparationState,
            effectiveTargetC: preheatTargetC,
            correctedHundredthsC: correctedTempHundredthsC,
            curveName: preheatCurveName,
            canCancel: coffeeState == .ready && !isNavigationLocked && sleepRaw != 1,
            shotActive: isNavigationLocked,
            sleepRaw: sleepRaw
        )
    }

    var shouldDisableIdleTimer: Bool {
        if isShotCameraCompanionActive {
            return true
        }
        guard keepScreenAwakeEnabled else { return false }
        let machineAwake = coffeeState == .ready && sleepRaw != 1
        let deviceConnected = coffeeState == .ready || scaleState == .ready
        return IdleTimerPolicy.shouldDisableIdleTimer(
            isAwake: machineAwake,
            isConnected: deviceConnected,
            isBrewing: isNavigationLocked,
            isPreheating: preheatSnapshot.isWarming,
            isLanServiceRunning: isAnyLanServiceRunning
        )
    }

    var machineHomeReadings: MachineHomeReadings {
        MachineHomeReadings.from(
            frame: latestCoffeeFrame,
            receivedAtMs: effectiveCoffeeAtMs,
            nowMs: effectiveFreshnessNowMs,
            brewCompensationTenthsC: latestSettings?.brewCompensationTenthsC
        )
    }

    var isWithinReadbackTelemetryGrace: Bool {
        guard runtimeMode == .live, coffeeState == .ready else { return false }
        return MachineHomeReadings.isWithinReadbackGrace(
            gapAtMs: latestReadbackGapAtMs,
            coffeeAtMs: latestCoffeeAtMs,
            nowMs: currentMonotonicNowMs
        )
    }

    var freshWeightText: String {
        MachineHomeReadings.formattedWeight(
            hundredthsGram: latestScaleObservation?.hundredthsGram,
            receivedAtMs: effectiveScaleAtMs,
            nowMs: effectiveFreshnessNowMs
        )
    }

    var freshScaleFlowText: String {
        MachineHomeReadings.formattedFlow(
            hundredthsPerSec: latestScaleObservation?.hundredthsGramPerSecond,
            receivedAtMs: effectiveScaleAtMs,
            nowMs: effectiveFreshnessNowMs
        )
    }

    var isReadOnlySoftwareTareScale: Bool {
        guard scaleState == .ready, let caps = latestScaleCapabilities else { return false }
        return caps.readOnlyTransport && !caps.tare && caps.softwareTare
    }

    var activeAlarms: [CoffeeAlarm] {
        guard let bits = latestAlarmBits,
              TelemetryFreshness.isFresh(atMs: effectiveAlarmAtMs, nowMs: effectiveFreshnessNowMs) else {
            return []
        }
        return CoffeeAlarmCatalog.decode(bits)
    }

    var primaryBlockingAlarm: CoffeeAlarm? {
        guard let bits = latestAlarmBits,
              TelemetryFreshness.isFresh(atMs: effectiveAlarmAtMs, nowMs: effectiveFreshnessNowMs) else {
            return nil
        }
        return CoffeeAlarmPolicy.firstBlockingAlarm(for: bits)
    }

    var hasBlockingAlarm: Bool {
        primaryBlockingAlarm != nil
    }

    var extractionIslandFacts: ExtractionIslandFacts {
        let freshAlarmBits: UInt16?
        if TelemetryFreshness.isFresh(atMs: effectiveAlarmAtMs, nowMs: effectiveFreshnessNowMs) {
            freshAlarmBits = latestAlarmBits
        } else {
            freshAlarmBits = nil
        }
        let blocking = primaryBlockingAlarm
        let alarmShort = blocking.map { language == .chinese ? $0.localizedMessage : $0.message }
        let studio = latestSettings?.studioMode ?? false
        let targetTemp = preheatTargetC ?? effectiveActiveCurveTemperatureC ?? latestSettings?.brewTemperatureC
        let preheatUnknown = unknownWriteKind == .preheat
        let genericUnknown = (unknownWriteKind != nil && unknownWriteKind != .preheat) || liveShotRecoveryPending
        let resolvedUnknownDetail: String? = unknownWriteDetail ?? (isTareUnknownActive
            ? strings.bi(
                "电子秤去皮结果未确认：请核对电子秤读数并手动清除后再开始新萃取。",
                "Scale tare outcome unconfirmed: inspect the scale and acknowledge before starting."
            )
            : nil)

        return ExtractionIslandFacts(
            extracting: isShotActiveOrUnsettled || manualShotActive,
            observeOnly: isPureLeftLeverObserveOnly,
            running: isBootstrapped && (coffeeState == .ready || isUnknownOutcomeActive),
            alarmBits: freshAlarmBits,
            primaryAlarmShortLabel: alarmShort,
            alarmDetail: blocking.map { "\($0.code) · \(language == .chinese ? $0.localizedMessage : $0.message)" },
            preheatRecoveryUnknown: preheatUnknown,
            genericWriteUnknown: genericUnknown || shotState == .outcomeUnknown || isTareUnknownActive,
            unknownDetail: resolvedUnknownDetail,
            unknownKind: unknownWriteKind ?? (isUnknownOutcomeActive ? .generic : nil),
            unconfirmedDoseBeanName: unconfirmedDoseBanner?.beanName,
            unconfirmedDoseAmountMg: unconfirmedDoseBanner?.amountMg,
            studio: studio,
            targetTempC: targetTemp,
            correctedTempHundredthsC: machineHomeReadings.isFresh ? correctedTempHundredthsC : nil,
            controlUnresponsive: controlUnresponsive,
            startUnresponsive: startUnresponsive,
            reconnectedNotice: reconnectedNotice,
            advancedScaleDisconnected: isAdvancedScaleDisconnectedAlertVisible,
            advancedScaleRequired: isAdvancedScaleRequiredBlocked
        )
    }

    var extractionIslandEvaluation: ExtractionIslandEvaluation {
        ExtractionIslandPolicy.evaluate(extractionIslandFacts)
    }

    var visiblePrimaryDestinations: [TaskDestination] {
        TaskNavigationModel.visiblePrimary(in: navigationVisibility)
    }

    var visibleToolDestinations: [TaskDestination] {
        TaskNavigationModel.visibleTools(in: navigationVisibility)
    }

    var visibleAllDestinations: [TaskDestination] {
        TaskNavigationModel.visibleAll(in: navigationVisibility)
    }

    private var currentMonotonicNowMs: Int64 {
        max(lastObservedMonotonicMs, Self.monotonicNowMs())
    }

    private var effectiveFreshnessNowMs: Int64 {
        if runtimeMode == .mock {
            return max(mockLastObservedMonotonicMs, Self.monotonicNowMs())
        }
        return currentMonotonicNowMs
    }

    private var effectiveCoffeeAtMs: Int64? {
        if runtimeMode == .mock {
            guard coffeeState == .ready, latestCoffeeFrame != nil else { return nil }
            return effectiveFreshnessNowMs
        }
        return latestCoffeeAtMs
    }

    private var effectiveAlarmAtMs: Int64? {
        if runtimeMode == .mock {
            guard coffeeState == .ready, latestAlarmBits != nil else { return nil }
            return effectiveFreshnessNowMs
        }
        return latestAlarmAtMs
    }

    private var effectiveSettingsAtMs: Int64? {
        if runtimeMode == .mock {
            guard coffeeState == .ready, latestSettings != nil else { return nil }
            return effectiveFreshnessNowMs
        }
        return latestSettingsAtMs
    }

    private var effectiveScaleAtMs: Int64? {
        if runtimeMode == .mock {
            guard scaleState == .ready, latestScaleObservation != nil else { return nil }
            return effectiveFreshnessNowMs
        }
        return latestScaleObservation?.receivedAtMs
    }

    private var isMockActivelySimulating: Bool {
        shotState == .starting
            || shotState == .running
            || shotState == .stopRequested
            || manualShotActive
            || mockManualLeverActive
            || mockSequenceTask != nil
            || mockHotSwitchTask != nil
            || brewPreparationState == .waitingTemp
            || preheatTargetC != nil
    }

    init(
        initialMode: AppRuntimeMode? = nil,
        baseDirectory: URL? = nil
    ) {
        let resolvedMode: AppRuntimeMode
        if let initialMode {
            resolvedMode = initialMode
        } else {
            #if HOYI_MOCK_DEFAULT
            resolvedMode = .mock
            #else
            resolvedMode = .live
            #endif
        }
        self.runtimeMode = resolvedMode
        self.baseDirectoryOverride = baseDirectory

        let initialSandbox = Self.makeSandbox(mode: resolvedMode, baseDirectory: baseDirectory)
        self.sandbox = initialSandbox
        self.preferencesStore = PreferencesStore(sandbox: initialSandbox)
        self.credentialVault = initialSandbox.makeCredentialVault()
        self.blindCuppingStore = BlindCuppingStore(sandbox: initialSandbox)
        self.strings = HoyiStrings.make(language: .chinese)
    }

    func bootstrap() async {
        guard !isBootstrapped else { return }
        factoryCurveCatalog = try? BundledFactoryCurveCatalog.loadBundled()
        await activateSandbox(for: runtimeMode)
        if runtimeMode == .live {
            let liveSandbox = Self.makeSandbox(mode: .live, baseDirectory: baseDirectoryOverride)
            await MetricKitBridge.shared.attach(
                liveCrashStore: cachedOrMakeCrashStore(for: .live, sandbox: liveSandbox),
                liveExitReasonStore: cachedOrMakeExitReasonStore(for: .live, sandbox: liveSandbox)
            )
        }
        isBootstrapped = true
        syncIslandState()
        syncIdleTimer()
        Task { [weak self] in
            await self?.bootstrapCloudDriveSync()
            await self?.bootstrapLanFullSync()
        }
    }

    // MARK: - Runtime Mode Switch (`.live` <-> `.mock`)

    func switchRuntimeMode(to targetMode: AppRuntimeMode) async {
        guard targetMode != runtimeMode, !isSwitchingMode else { return }
        guard !isNavigationLocked else {
            statusBannerMessage = strings("extraction_nav_locked_toast")
            return
        }

        isSwitchingMode = true
        liveSnapshotEpoch &+= 1
        defer {
            isSwitchingMode = false
            syncIslandState()
            syncIdleTimer()
            handleCloudDriveSyncRuntimeModeChanged()
            handleLanFullSyncRuntimeModeChanged()
        }

        if targetMode == .mock {
            stopLivePolling()
            var faultMessage: String?
            if let coordinator = bluetoothCoordinator {
                await coordinator.setBluetoothStateObserver(nil)
            }
            if let bridge = liveBridge {
                do {
                    try await bridge.shutdown()
                    liveBridge = nil
                } catch {
                    statusBannerMessage = "BLE transport close failed while switching to Mock: \(error.localizedDescription)"
                    startLivePolling()
                    return
                }
            }
            if let coordinator = bluetoothCoordinator {
                do {
                    try await coordinator.setRuntimeMode(.mock)
                } catch let error as BluetoothCoordinatorError {
                    if case .transportCloseFailed(let detail) = error {
                        faultMessage = "BLE transport close failed while switching to Mock: \(detail)"
                    } else {
                        let actualMode = await coordinator.runtimeMode
                        statusBannerMessage = error.localizedDescription
                        if actualMode == .mock {
                            resetTransientFaultState()
                            runtimeMode = .mock
                            await activateSandbox(for: .mock)
                        }
                        return
                    }
                } catch {
                    let actualMode = await coordinator.runtimeMode
                    statusBannerMessage = error.localizedDescription
                    if actualMode == .mock {
                        resetTransientFaultState()
                        runtimeMode = .mock
                        await activateSandbox(for: .mock)
                    }
                    return
                }
            }
            resetTransientFaultState()
            runtimeMode = .mock
            await activateSandbox(for: .mock)
            if let faultMessage {
                statusBannerMessage = faultMessage
            }
        } else {
            stopMockPolling()
            mockRuntime = nil
            mockSnapshot = nil
            resetTransientFaultState()
            runtimeMode = .live
            var faultMessage: String?
            if let coordinator = bluetoothCoordinator {
                do {
                    try await coordinator.setRuntimeMode(.live)
                } catch {
                    faultMessage = error.localizedDescription
                }
            }
            await activateSandbox(for: .live)
            if let faultMessage {
                statusBannerMessage = faultMessage
            }
        }
    }

    // MARK: - Navigation

    func selectDestination(_ destination: TaskDestination) {
        guard !isNavigationLocked else {
            statusBannerMessage = strings("extraction_nav_locked_toast")
            return
        }
        selectedDestination = TaskNavigationModel.fallbackDestination(
            from: destination,
            visibility: navigationVisibility
        )
    }

    func setDestinationVisible(_ visible: Bool, for destination: TaskDestination) async -> Bool {
        let result = TaskNavigationModel.setVisible(visible, for: destination, in: navigationVisibility)
        guard result.accepted else { return false }
        let previous = navigationVisibility
        navigationVisibility = result.visibility
        selectedDestination = TaskNavigationModel.fallbackDestination(
            from: selectedDestination,
            visibility: navigationVisibility
        )
        do {
            try await preferencesStore.writeNavigationVisibility(result.visibility)
            return true
        } catch {
            navigationVisibility = previous
            statusBannerMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Curves & Quick Slots (M1 Factory Picker)

    func isWireProofValid(for curve: FactoryCurve, scaleConnected: Bool = false, slot: Int = 7) -> Bool {
        guard let catalog = factoryCurveCatalog else { return false }
        return (try? catalog.validatedProfile(for: curve.id, scaleConnected: scaleConnected, slot: slot)) != nil
    }

    func activeCurveProfile(scaleConnected: Bool? = nil, slot: Int = 7) -> CurveProfile? {
        guard let curve = activeCurve, let catalog = factoryCurveCatalog else { return nil }
        let useScale = scaleConnected ?? (scaleState == .ready && latestScaleCapabilities?.eligibleForTargetWeight == true)
        return try? catalog.validatedProfile(for: curve.id, scaleConnected: useScale, slot: slot)
    }

    func selectActiveCurve(_ curveId: String) async {
        await selectCurve(id: curveId)
    }

    func assignCurve(_ curveId: String, toSlot slot: Int) async {
        await bindQuickSlot(slot, toCurveId: curveId)
    }

    func setActiveCurveIdInternal(_ curveId: String?) {
        activeCurveId = curveId
    }

    func setQuickSlotCurveIdsInternal(_ map: [Int: String]) {
        quickSlotCurveIds = map
    }

    func setShotStateInternal(_ next: ExtractionState) {
        shotState = next
    }

    func setLatestCoffeeFrameInternal(_ frame: HoyiMessage?) {
        latestCoffeeFrame = frame
    }

    func setLiveShotPointsInternal(_ points: [ShotPoint]) {
        liveShotPoints = points
        if points.isEmpty {
            beverageWeightEstimator.reset()
        }
    }

    func appendShotPointInternal(_ point: ShotPoint) {
        guard liveShotPoints.count < Self.maxLivePoints else { return }
        liveShotPoints.append(point)
    }

    func appendProjectedSequenceShotPointInternal(
        rawElapsedMs: Int64,
        frame: ExtractionTelemetry,
        brewing: Bool,
        observation: ScaleObservation?,
        scaleReady: Bool,
        scaleEpoch: Int64,
        confirmedBeverageHundredthsGram: Int?,
        nowMonoMs: Int64,
        compensationTenths: Int
    ) {
        guard liveShotPoints.count < Self.maxLivePoints else { return }
        let lastElapsed = liveShotPoints.last?.elapsedMs ?? -1
        let elapsed = max(max(0, rawElapsedMs), lastElapsed + 1)
        activeShotElapsedMs = elapsed

        let freshWeight: Int? = {
            guard scaleReady,
                  let obs = observation,
                  ScaleReadingPolicy.isFresh(
                      hundredthsGram: obs.hundredthsGram,
                      atMs: obs.receivedAtMs,
                      nowMs: nowMonoMs
                  ) else {
                return nil
            }
            return obs.hundredthsGram
        }()
        let beverage = beverageWeightEstimator.observe(
            elapsedMs: elapsed,
            freshRaw: freshWeight,
            scaleEpoch: scaleEpoch,
            confirmedNet: confirmedBeverageHundredthsGram
        )

        let point = ShotPoint(
            elapsedMs: elapsed,
            pressureTenthsBar: frame.pressureTenthsBar,
            machineFlowTenthsMlPerSecond: frame.flowTenthsMlPerSecond,
            waterTenthsMl: frame.totalWaterTenthsMl,
            temperatureHundredthsC: frame.brewTemperatureHundredthsC,
            weightHundredthsGram: freshWeight,
            scaleFlowHundredths: freshWeight != nil ? observation?.hundredthsGramPerSecond : nil,
            brewing: brewing,
            statusBits: frame.statusBits,
            beverageHundredthsGram: beverage?.hundredthsGram,
            beverageSource: beverage?.source,
            beverageSegmentId: beverage?.segmentId,
            brewCompensationTenthsC: compensationTenths
        )
        liveShotPoints.append(point)
        observeAcousticRadarSample(point: point, nowMs: nowMonoMs, scaleConnected: scaleReady)
    }

    func setActiveShotMetadataInternal(
        shotId: String?,
        startWallMs: Int64?,
        startMonoMs: Int64?,
        elapsedMs: Int64,
        observedRunning: Bool
    ) {
        let previousShotId = activeShotId
        activeShotId = shotId
        activeShotStartWallMs = startWallMs
        activeShotStartMonotonicMs = startMonoMs
        activeShotElapsedMs = elapsedMs
        activeShotObservedRunning = observedRunning
        if let shotId, shotId != previousShotId {
            notifyShotCameraStarted(shotId: shotId, startedAtMs: startWallMs ?? Self.wallNowMs())
        }
    }

    func setLastStopReasonTextInternal(_ text: String?) {
        lastStopReasonText = text
    }

    func setReconnectedNoticeInternal(_ value: Bool) {
        reconnectedNotice = value
    }

    func setShotHistoryStoreInternal(_ store: ShotHistoryStore?) {
        shotHistoryStore = store
        if !isApplyingCloudDriveSyncReload {
            activeBlindCuppingSession = nil
        }
    }

    func setStartingExtractionInternal(_ value: Bool) {
        isStartingExtraction = value
    }

    func setEmergencyStopRequestedDuringStartInternal(_ value: Bool) {
        emergencyStopRequestedDuringStart = value
    }

    var isEmergencyStopRequestedDuringStartInternal: Bool {
        emergencyStopRequestedDuringStart
    }

    func reloadPreferencesFromExtension() async {
        await reloadPreferences()
        await reloadBlindCuppingForCurrentSandbox(clearActiveSession: !isApplyingCloudDriveSyncReload)
    }

    func ownsMockRuntimeInternal(_ mock: MockDeviceRuntime) -> Bool {
        ownsMockRuntime(mock)
    }

    func ownsLiveBridgeInternal(_ bridge: LiveRuntimeBridge) -> Bool {
        ownsLiveBridge(bridge)
    }

    func finalizeActiveShotFromExtension(status: ShotStatus, reason: String?) async {
        await finalizeActiveShotIfNeeded(status: status, reason: reason)
    }

    func refreshMockSnapshotFromExtension() async {
        await refreshMockSnapshot()
    }

    func refreshLiveSnapshotFromExtension() async {
        await refreshLiveSnapshot()
    }

    func bumpLiveSnapshotEpochInternal() {
        liveSnapshotEpoch &+= 1
    }

    func monotonicNowMsInternal() -> Int64 {
        Self.monotonicNowMs()
    }

    var currentMonotonicNowMsInternal: Int64 {
        effectiveFreshnessNowMs
    }

    var effectiveCoffeeAtMsInternal: Int64? {
        effectiveCoffeeAtMs
    }

    var effectiveAlarmAtMsInternal: Int64? {
        effectiveAlarmAtMs
    }

    var effectiveSettingsAtMsInternal: Int64? {
        effectiveSettingsAtMs
    }

    var effectiveScaleAtMsInternal: Int64? {
        effectiveScaleAtMs
    }

    func setAiCoordinatorInternal(_ coordinator: AppAiCoordinator?) {
        aiCoordinator = coordinator
    }

    func setLanCoordinatorInternal(_ coordinator: AppLanCoordinator?) {
        lanCoordinator = coordinator
    }

    func setShotMediaStoreInternal(_ store: ShotMediaStore?) {
        shotMediaStore = store
    }

    func setShotCaptureCoordinatorInternal(_ coordinator: ShotCaptureCoordinator?) {
        shotCaptureCoordinator = coordinator
    }

    func setBlindCuppingStoreInternal(_ store: BlindCuppingStore?) {
        blindCuppingStore = store
    }

    func setBlindCuppingSessionsInternal(_ sessions: [BlindCuppingSession]) {
        blindCuppingSessions = sessions
    }

    func setShotCameraCompanionActiveInternal(_ active: Bool) {
        if isShotCameraCompanionActive != active {
            isShotCameraCompanionActive = active
        }
    }

    func setCompanionServerRecordingInternal(recording: Bool, shotId: String?) {
        if isCompanionServerRecording != recording {
            isCompanionServerRecording = recording
        }
        if companionServerRecordingShotId != shotId {
            companionServerRecordingShotId = shotId
        }
        if !recording {
            companionServerRecordingElapsedSeconds = 0
        }
    }

    func handleCompanionServerRecordingStateChangedInternal(recording: Bool, shotId: String?) {
        setCompanionServerRecordingInternal(recording: recording, shotId: shotId)
        if recording {
            companionRecordingStartedDate = Date()
            companionServerRecordingElapsedSeconds = 0
            companionRecordingTimerTask?.cancel()
            companionRecordingTimerTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard !Task.isCancelled,
                          let self,
                          self.isCompanionServerRecording,
                          let start = self.companionRecordingStartedDate else {
                        break
                    }
                    let secs = max(0, Int(Date().timeIntervalSince(start)))
                    if self.companionServerRecordingElapsedSeconds != secs {
                        self.companionServerRecordingElapsedSeconds = secs
                    }
                }
            }
        } else {
            stopCompanionRecordingTimerInternal()
        }
    }

    func stopCompanionRecordingTimerInternal() {
        companionRecordingTimerTask?.cancel()
        companionRecordingTimerTask = nil
        companionRecordingStartedDate = nil
        companionServerRecordingElapsedSeconds = 0
    }

    func disconnectIdleBluetoothPeripheralsForCompanionMode() async {
        guard runtimeMode == .live else { return }
        if isScanningBLE {
            await stopBLEScan()
        }
        guard let bridge = liveBridge else { return }
        guard !isShotActiveOrUnsettled && !isStartingExtraction && !manualShotActive else { return }

        var disconnectedAny = false
        if coffeeState != .disconnected {
            liveSnapshotEpoch &+= 1
            try? await bridge.disconnectCoffee()
            if ownsLiveBridge(bridge) {
                liveSnapshotEpoch &+= 1
                coffeeDeviceAddress = nil
                pendingCoffeePasswordToPersist = nil
                coffeeAuthFailureAddress = nil
                coffeeLastFailure = nil
                disconnectedAny = true
            }
        }
        if scaleState != .disconnected {
            try? await bridge.disconnectScale()
            if ownsLiveBridge(bridge) {
                scaleDeviceAddress = nil
                disconnectedAny = true
            }
        }
        if disconnectedAny, ownsLiveBridge(bridge) {
            await refreshLiveSnapshot(triggerTick: false)
        }
    }

    func requestAutoConnectSoonAfterCompanionExitInternal() {
        guard runtimeMode == .live, appInForeground, !isShotCameraCompanionActive else { return }
        let now = Self.monotonicNowMs()
        coffeeAutoConnectPolicy.requestSoon(nowMs: now)
        scaleAutoConnectPolicy.requestSoon(nowMs: now)
        Task { [weak self] in
            await self?.evaluateAutoConnectIfEligible(reason: "companion_mode_exited")
        }
    }

    var appInForegroundInternal: Bool {
        appInForeground
    }

    func pauseCoffeeAutoConnectForManualDisconnectInternal(nowMs: Int64) {
        coffeeAutoConnectPolicy.pauseForManualDisconnect(nowMs: nowMs)
        updateAutoConnectPauseDisplays(nowMs: nowMs)
    }

    func pauseScaleAutoConnectForManualDisconnectInternal(nowMs: Int64) {
        scaleAutoConnectPolicy.pauseForManualDisconnect(nowMs: nowMs)
        updateAutoConnectPauseDisplays(nowMs: nowMs)
    }

    func clearCoffeeDeviceAddressForMcpDisconnectInternal() {
        coffeeDeviceAddress = nil
        pendingCoffeePasswordToPersist = nil
        coffeeAuthFailureAddress = nil
        coffeeLastFailure = nil
    }

    func clearScaleDeviceAddressForMcpDisconnectInternal() {
        scaleDeviceAddress = nil
    }

    func wallNowMsInternal() -> Int64 {
        Self.wallNowMs()
    }

    func makeTraceAppInfoInternal() -> AppBackupAppInfo {
        let info = Self.makeTraceAppInfo(mode: runtimeMode)
        return AppBackupAppInfo(
            versionName: info.versionName,
            versionCode: info.versionCode,
            buildType: info.buildType
        )
    }

    func persistPresetSelections() async {
        var entries: [String: PreferenceValue] = [:]
        for slot in PresetSlots.persistedSlots {
            if let binding = quickSlotBindings[slot], !binding.isEmpty {
                entries["slot_\(slot)"] = .string(binding)
            }
        }
        do {
            try await preferencesStore.writeEntries(entries, group: Self.presetsGroup)
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    // MARK: - Preferences

    func updateAppearance(_ next: AppAppearance) async {
        let previous = appearance
        appearance = next
        do {
            try await preferencesStore.writeAppearance(next)
        } catch {
            appearance = previous
            statusBannerMessage = strings("theme_palette_save_failed")
        }
        syncIslandState()
    }

    func updateFontSize(_ next: AppFontSize) async {
        let previous = fontSize
        fontSize = next
        do {
            try await preferencesStore.writeFontSize(next)
        } catch {
            fontSize = previous
            statusBannerMessage = strings("font_size_save_failed")
        }
    }

    func updateLanguage(_ next: AppLanguage) async {
        let previousLanguage = language
        let previousStrings = strings
        language = next
        strings = HoyiStrings.make(language: next)
        do {
            try await preferencesStore.writeLanguage(next)
            await rebuildLocalizedCurveLibraryForLanguage()
        } catch {
            language = previousLanguage
            strings = previousStrings
            statusBannerMessage = strings("language_save_failed")
        }
        syncIslandState()
    }

    func updateKeepScreenAwake(_ enabled: Bool) async {
        let previous = keepScreenAwakeEnabled
        keepScreenAwakeEnabled = enabled
        syncIdleTimer()
        do {
            try await preferencesStore.writeEntries(
                ["enabled": .bool(enabled)],
                group: Self.idleTimerGroupName
            )
        } catch {
            keepScreenAwakeEnabled = previous
            syncIdleTimer()
            statusBannerMessage = error.localizedDescription
        }
    }

    // MARK: - Chart Series Visibility & Adaptive Display Smoothing (`#372` / `#378` / `#379`)

    func updateChartSeriesSelection(_ next: ChartSeriesSelection.State) async {
        let previous = chartSeriesSelection
        chartSeriesSelection = next
        do {
            var entries = (try? await preferencesStore.readEntries(group: .chartSeries)) ?? [:]
            entries[ChartSeriesSelection.visibleKey] = .stringSet(ChartSeriesSelection.encode(next.visible))
            entries[ChartSeriesSelection.leverVisibleKey] = .bool(next.leverOpeningVisible)
            try await preferencesStore.writeEntries(entries, group: .chartSeries)
        } catch {
            chartSeriesSelection = previous
            statusBannerMessage = error.localizedDescription
        }
    }

    func toggleChartSeriesMetric(_ metric: LiveChartMetric) async {
        let next = chartSeriesSelection.toggling(metric)
        guard next != chartSeriesSelection else { return }
        await updateChartSeriesSelection(next)
    }

    func setLeverOpeningCurveVisible(_ visible: Bool) async {
        guard chartSeriesSelection.leverOpeningVisible != visible else { return }
        var next = chartSeriesSelection
        next.leverOpeningVisible = visible
        await updateChartSeriesSelection(next)
    }

    func updateChartAdaptiveSmoothing(_ enabled: Bool) async {
        let previous = chartAdaptiveSmoothingEnabled
        chartAdaptiveSmoothingEnabled = enabled
        do {
            try await preferencesStore.writeChartAdaptiveSmoothing(enabled)
        } catch {
            chartAdaptiveSmoothingEnabled = previous
            statusBannerMessage = error.localizedDescription
        }
    }

    // MARK: - Dynamic Island Controls

    func syncIslandState() {
        let next = islandController.update(extractionIslandEvaluation.items)
        if islandState != next {
            islandState = next
        }
    }

    func collapseIslandTop() {
        islandState = islandController.collapseTop()
    }

    func expandIslandFromMini() {
        islandState = islandController.expandFromMini()
    }

    func toggleIslandPopover() {
        islandState = islandController.togglePopover()
    }

    func closeIslandPopover() {
        islandState = islandController.closePopover()
    }

    func dismissReconnectedNotice() {
        reconnectedNotice = false
        if runtimeMode == .live, let bridge = liveBridge {
            Task {
                await bridge.dismissReconnectedNotice()
            }
        }
        syncIslandState()
    }

    func dismissStatusBanner() {
        let upToSeq = lastAppliedBridgeMessageSeq
        statusBannerMessage = nil
        if runtimeMode == .live, let bridge = liveBridge {
            Task {
                await bridge.clearLastMessage(upToSeq: upToSeq)
            }
        }
    }

    // MARK: - Mock Fault Injection & Manual Recovery Confirmation

    func injectMockUnknownOutcome(kind: ExtractionIslandUnknownWriteKind = .generic) {
        guard runtimeMode == .mock else { return }
        injectedUnknownActive = true
        if kind == .preheat {
            brewPreparationState = .unknown
            rawMachineWriteRecoveryKind = .brewWait
            canDismissUnconfirmedWriteReminder = true
        } else {
            shotState = .outcomeUnknown
            rawMachineWriteRecoveryKind = .unknown
            canDismissUnconfirmedWriteReminder = false
        }
        unknownWriteKind = kind
        unknownWriteDetail = strings.bi(
            "模拟写入结果未确认：请核对咖啡机实际状态后再手动清除。",
            "Simulated outcome unknown: inspect the coffee machine before manually clearing."
        )
        syncIslandState()
    }

    /// Starts the Mock-only 30-second simulated physical left-lever extraction (`slot 7`, `0x40`,
    /// `3% -> 85% -> 12%` opening profile) routed through passive left-lever tracking and `v5` sample capture.
    @discardableResult
    func startMockManualLever() async -> String? {
        guard runtimeMode == .mock, let mock = mockRuntime else {
            return strings("machine_settings_mock_connection")
        }
        guard !isStartingOrStopping, !isShotActiveOrUnsettled, !mockManualLeverActive else {
            return strings("extraction_nav_locked_toast")
        }
        if isUnknownOutcomeActive {
            let msg = strings("island_unknown_pop_title")
            statusBannerMessage = msg
            return msg
        }
        if let alarm = primaryBlockingAlarm {
            let desc = language == .chinese ? alarm.localizedMessage : alarm.message
            let msg = strings.format("alarm_start_block", alarm.code, desc)
            statusBannerMessage = msg
            return msg
        }
        if sleepRaw == 1 {
            let msg = strings("task_shell_machine_asleep")
            statusBannerMessage = msg
            return msg
        }

        let startMonoMs = Self.monotonicNowMs()
        let startWallMs = Self.wallNowMs()
        if let err = await mock.startManualLever(nowMs: startMonoMs) {
            guard ownsMockRuntime(mock) else { return nil }
            let message = localizedMockRuntimeError(err)
            statusBannerMessage = message
            return message
        }
        guard ownsMockRuntime(mock) else { return nil }

        mockPassiveShotDetector = PassiveShotDetector()
        mockManualLeverActive = true
        manualShotActive = true
        rightLeverAutoActive = false
        latestLeverOpeningPercent = MockDeviceRuntime.manualLeverOpeningAt(elapsedMs: 0)
        await beginPassiveShotIfNeeded(
            rightLeverAuto: false,
            startMonoMs: startMonoMs,
            startWallMs: startWallMs
        )
        guard ownsMockRuntime(mock) else { return nil }
        traceStore?.record(kind: "mock.manual_lever.start", fields: ["slot": String(MockDeviceRuntime.manualLeverSlot)])
        await refreshMockSnapshot()
        syncIslandState()
        syncIdleTimer()
        return nil
    }

    /// Stops an active Mock 30-second left-lever simulation and settles history (`v5`), journal (`v6`), and bean rinse guard.
    func stopMockManualLever() async {
        guard runtimeMode == .mock, let mock = mockRuntime else { return }
        guard mockManualLeverActive else { return }
        await mock.stopManualLever()
        guard ownsMockRuntime(mock) else { return }
        mockManualLeverActive = false
        manualShotActive = false
        rightLeverAutoActive = false
        latestLeverOpeningPercent = nil
        mockPassiveShotDetector = PassiveShotDetector()
        lastStopReasonText = "手动停止"
        await finalizeActiveShotIfNeeded(status: .ended, reason: "手动停止")
        guard ownsMockRuntime(mock) else { return }
        traceStore?.record(kind: "mock.manual_lever.stop", fields: [:])
        await refreshMockSnapshot()
        syncIslandState()
        syncIdleTimer()
    }

    /// Explicit offline-capable dismissal of a dismissible unconfirmed write reminder (0 BLE writes).
    @discardableResult
    func dismissUnconfirmedWriteReminder() async -> Bool {
        if runtimeMode == .live, let bridge = liveBridge {
            liveSnapshotEpoch &+= 1
            let dismissed = await bridge.dismissUnconfirmedWriteReminder()
            guard ownsLiveBridge(bridge) else { return false }
            if dismissed {
                statusBannerMessage = nil
            }
            liveSnapshotEpoch &+= 1
            await refreshLiveSnapshot(triggerTick: false)
            return dismissed
        }

        guard canDismissUnconfirmedWriteReminder else { return false }
        injectedUnknownActive = false
        unknownWriteKind = nil
        unknownWriteDetail = nil
        rawMachineWriteRecoveryKind = nil
        canDismissUnconfirmedWriteReminder = false
        if brewPreparationState == .unknown {
            brewPreparationState = .idle
        }
        if shotState == .outcomeUnknown {
            shotState = .idle
        }
        statusBannerMessage = nil
        syncIslandState()
        return true
    }

    func injectMockAlarm(bits: UInt16) async {
        guard runtimeMode == .mock, let mock = mockRuntime else { return }
        await mock.setAlarmBits(bits)
        guard ownsMockRuntime(mock) else { return }
        await refreshMockSnapshot()
    }

    func setMockReadOnlySoftwareTareScale(_ enabled: Bool) {
        guard runtimeMode == .mock else { return }
        mockReadOnlyScaleMode = enabled
        if enabled {
            latestScaleCapabilities = ScaleCapabilities(
                weight: true,
                tare: false,
                deviceFlow: true,
                battery: latestScaleBatteryPercent != nil,
                validatedWeightControl: false,
                protocolSupportedWeightControl: false,
                automaticTare: false,
                softwareTare: true,
                readOnlyTransport: true
            )
            latestScaleProtocolId = "timemore-legacy-read-only"
            scaleTareStatusKey = "scale_tare_software_hint"
        } else if let mockSnapshot {
            latestScaleCapabilities = mockSnapshot.scaleCapabilities
            latestScaleProtocolId = "mock-scale"
            scaleTareStatusKey = "home_tare_idle"
        }
    }

    func acknowledgeUnknownOutcome() async {
        if runtimeMode == .live, let bridge = liveBridge {
            liveSnapshotEpoch &+= 1
            let error = await bridge.acknowledgeUnknownOutcome()
            guard ownsLiveBridge(bridge) else { return }
            if let error {
                statusBannerMessage = error
                return
            }
            statusBannerMessage = nil
            liveSnapshotEpoch &+= 1
            await refreshLiveSnapshot()
            return
        }

        injectedUnknownActive = false
        unknownWriteKind = nil
        unknownWriteDetail = nil
        rawMachineWriteRecoveryKind = nil
        canDismissUnconfirmedWriteReminder = false
        liveShotRecoveryPending = false
        tareState = .idle
        canResyncUnknownWrite = false
        if brewPreparationState == .unknown {
            brewPreparationState = .idle
        }
        if shotState == .outcomeUnknown {
            shotState = .idle
        }
        statusBannerMessage = nil
        if runtimeMode == .mock, let mock = mockRuntime {
            await refreshMockSnapshot()
            guard ownsMockRuntime(mock) else { return }
        }
        syncIslandState()
    }

    func resyncUnknownMachineWrite() async {
        guard runtimeMode == .live, let bridge = liveBridge else { return }
        liveSnapshotEpoch &+= 1
        let err = await bridge.resyncUnknownMachineWrite()
        guard ownsLiveBridge(bridge) else { return }
        if let err {
            statusBannerMessage = err
        } else {
            statusBannerMessage = strings.bi(
                "已发送时间同步以重新确认机器状态…",
                "Sent time sync to resync machine state…"
            )
        }
        liveSnapshotEpoch &+= 1
        await refreshLiveSnapshot()
    }

    func refreshMachineSettings(includeSleepSchedule: Bool = false) async -> String? {
        guard runtimeMode == .live, let bridge = liveBridge else { return nil }
        let err = await bridge.refreshMachineSettings(requireSleepSchedule: includeSleepSchedule)
        guard ownsLiveBridge(bridge) else { return nil }
        await refreshLiveSnapshot()
        return err
    }

    // MARK: - Preheat / Sleep Shell Actions

    func handleStatusCardAction() async {
        let snapshot = preheatSnapshot
        if snapshot.isWarming {
            await cancelPreheat()
            return
        }
        await performSleepAction(for: snapshot)
    }

    func sleepNow() async {
        await performSleepAction(for: preheatSnapshot)
    }

    func startMockPreheatPreview(targetC: Int = 96, curveName: String = "Studio Preview") async {
        await startPreheat(targetC: targetC, curveName: curveName)
    }

    func startPreheat(targetC: Int, curveName: String? = nil) async {
        guard (75...105).contains(targetC) else { return }
        guard !isUnknownOutcomeActive && !hasBlockingAlarm else {
            statusBannerMessage = startBlockReason ?? strings("island_unknown_pop_title")
            return
        }
        if let fwCapWarning = OneShotBrewOverride.preheatCapWarning(
            requestedTemperatureC: targetC,
            studioMode: latestSettings?.studioMode ?? false,
            firmwareInteger: latestSettings?.firmwareInteger
        ) {
            statusBannerMessage = fwCapWarning
            return
        }
        if runtimeMode == .mock, let mock = mockRuntime {
            let snapshot = await mock.sample(now: Self.monotonicNowMs())
            guard ownsMockRuntime(mock) else { return }
            if let settings = snapshot.settings, !settings.brewHeating {
                statusBannerMessage = strings.bi(
                    "冲泡锅炉加热已关闭，请先开启冲泡锅炉加热再预热。",
                    "Brew boiler heating is off; enable brew heating before preheating."
                )
                return
            }
            if let settings = snapshot.settings, (settings.flags & 0x04) == 0 {
                let modeErr = await mock.changeSetting(.runMode(studio: true))
                guard ownsMockRuntime(mock) else { return }
                if let modeErr {
                    statusBannerMessage = localizedMockRuntimeError(modeErr)
                    return
                }
            }
            let err = await mock.beginPreheat(targetC: targetC, now: Self.monotonicNowMs())
            guard ownsMockRuntime(mock) else { return }
            if let err {
                statusBannerMessage = localizedMockRuntimeError(err)
                return
            }
            preheatTargetC = targetC
            preheatCurveName = curveName ?? activeCurveDisplayName ?? "Studio"
            brewPreparationState = .waitingTemp
            await refreshMockSnapshot()
            guard ownsMockRuntime(mock) else { return }
            syncIslandState()
            syncIdleTimer()
            return
        }
        if runtimeMode == .live, let bridge = liveBridge {
            let profileId = activeCurveId ?? "studio-preheat"
            let err = await bridge.startPreheat(targetC: targetC, profileId: profileId)
            guard ownsLiveBridge(bridge) else { return }
            if let err {
                statusBannerMessage = localizedBridgeError(err)
            } else {
                preheatCurveName = curveName ?? activeCurveDisplayName ?? "Studio"
            }
            await refreshLiveSnapshot()
            return
        }
        statusBannerMessage = strings("task_shell_machine_unavailable")
    }

    func cancelPreheat() async {
        if runtimeMode == .mock, let mock = mockRuntime {
            let err = await mock.cancelPreheat(now: Self.monotonicNowMs())
            guard ownsMockRuntime(mock) else { return }
            if let err {
                statusBannerMessage = localizedMockRuntimeError(err)
                return
            }
            brewPreparationState = .idle
            preheatTargetC = nil
            preheatCurveName = nil
            statusBannerMessage = strings("auto_preheat_cancel_written")
            await refreshMockSnapshot()
            guard ownsMockRuntime(mock) else { return }
            syncIslandState()
            syncIdleTimer()
            return
        }
        if runtimeMode == .live, let bridge = liveBridge {
            let err = await bridge.cancelPreheat()
            guard ownsLiveBridge(bridge) else { return }
            if let err {
                statusBannerMessage = localizedBridgeError(err)
            }
            await refreshLiveSnapshot()
            return
        }
        statusBannerMessage = strings("service_shot_cancel_queued")
    }

    private func performSleepAction(for snapshot: PreheatShellSnapshot) async {
        guard !isUnknownOutcomeActive && !hasBlockingAlarm else {
            statusBannerMessage = startBlockReason ?? strings("island_unknown_pop_title")
            return
        }
        let plan = PreheatShellPolicy.sleepActionPlan(for: snapshot)
        if runtimeMode == .mock, let mock = mockRuntime {
            if plan == .chainCancelPreheatThenSleep {
                let cancelErr = await mock.cancelPreheat(now: Self.monotonicNowMs())
                guard ownsMockRuntime(mock) else { return }
                if let cancelErr {
                    statusBannerMessage = localizedMockRuntimeError(cancelErr)
                    return
                }
                brewPreparationState = .idle
                preheatTargetC = nil
                preheatCurveName = nil
            }
            let sleepErr = await mock.sleepNow()
            guard ownsMockRuntime(mock) else { return }
            if let sleepErr {
                statusBannerMessage = localizedMockRuntimeError(sleepErr)
                return
            }
            await refreshMockSnapshot()
            guard ownsMockRuntime(mock) else { return }
            syncIslandState()
            syncIdleTimer()
            return
        }
        if runtimeMode == .live, let bridge = liveBridge {
            let err = await bridge.enterSleep(cancelPreheatFirst: plan == .chainCancelPreheatThenSleep)
            guard ownsLiveBridge(bridge) else { return }
            if let err {
                statusBannerMessage = localizedBridgeError(err)
            }
            await refreshLiveSnapshot()
            return
        }
        statusBannerMessage = strings("home_sleep_writing_suffix")
    }

    // MARK: - Live Extraction Start / Stop

    var studioTemperatureMismatchInfo: (currentC: Double, targetC: Int)? {
        guard coffeeState == .ready,
              sleepRaw != 1,
              latestSettings?.studioMode == true,
              let targetC = effectiveActiveCurveTemperatureC,
              machineHomeReadings.isFresh,
              let corrected = correctedTempHundredthsC,
              !BrewTemperaturePolicy.isAtTarget(correctedHundredthsC: corrected, targetC: targetC) else {
            return nil
        }
        return (currentC: Double(corrected) / 100.0, targetC: targetC)
    }

    var studioNeedsPreheatBeforeStart: Bool {
        studioTemperatureMismatchInfo != nil
    }

    var studioTemperatureMismatchReason: String? {
        guard let info = studioTemperatureMismatchInfo else { return nil }
        let currentText = String(format: "%.1f", info.currentC)
        return strings.bi(
            "Studio 模式需先预热：当前冲泡锅炉 \(currentText)°C，曲线目标 \(info.targetC)°C（需在 ±1.0°C 内）。",
            "Studio mode requires preheat: boiler is \(currentText)°C, curve target is \(info.targetC)°C (±1.0°C)."
        )
    }

    var activeCurveHasTargetWeight: Bool {
        effectiveActiveCurveTargetHundredthsGram > 0
    }

    var startBlockReason: String? {
        if isUnknownOutcomeActive {
            if isTareUnknownActive && shotState != .outcomeUnknown && unknownWriteKind == nil && !liveShotRecoveryPending {
                return strings.bi(
                    "电子秤去皮结果未确认，请先核对电子秤状态并手动清除。",
                    "Scale tare outcome unconfirmed; inspect the scale and acknowledge first."
                )
            }
            return strings("island_unknown_pop_title")
        }
        if let alarm = primaryBlockingAlarm {
            let desc = language == .chinese ? alarm.localizedMessage : alarm.message
            return strings.format("alarm_start_block", alarm.code, desc)
        }
        if activeCurve == nil && activeCurveItem == nil {
            return strings("home_curve_missing")
        }
        if coffeeState != .ready {
            return strings("task_shell_machine_unavailable")
        }
        if sleepRaw == 1 {
            return strings("task_shell_machine_asleep")
        }
        if controlUnresponsive {
            return strings("extraction_start_blocked_downlink_unresponsive")
        }
        if isAdvancedScaleRequiredBlocked {
            return strings("island_advanced_scale_required_desc")
        }
        if isShotActiveOrUnsettled || manualShotActive {
            return strings("extraction_nav_locked_toast")
        }
        if runtimeMode == .live && machineWriteBusy {
            return strings.bi(
                "上一条机器指令正在等待回读，请稍候片刻。",
                "Previous machine command is awaiting readback; please wait."
            )
        }
        if runtimeMode == .live && !machineHomeReadings.isFresh && !isWithinReadbackTelemetryGrace {
            return strings.bi(
                "设备数据超过 1.5s 未更新，请等待读数恢复后再启动。",
                "Machine data paused (>1.5s). Wait for a fresh reading before starting."
            )
        }
        if runtimeMode == .live,
           activeCurveHasTargetWeight,
           scaleState == .ready,
           latestScaleCapabilities?.eligibleForTargetWeight == true,
           !TelemetryFreshness.isFresh(atMs: latestScaleObservation?.receivedAtMs, nowMs: currentMonotonicNowMs) {
            return strings.bi(
                "电子秤读数超过 1.5s 未更新，请等待读数恢复后再启动。",
                "Scale reading paused (>1.5s). Wait for a fresh reading before starting."
            )
        }
        return nil
    }

    func startExtraction() async {
        guard !isStartingExtraction && !isStoppingExtraction else { return }
        flushPendingPostStopDripShot(reason: "new_shot")
        if let block = startBlockReason {
            statusBannerMessage = block
            return
        }
        guard let item = activeCurveItem ?? activeCurve.map({
            CurveLibraryItem(id: $0.id, name: $0.name, category: $0.category, details: "", controlProfile: nil, factoryCurve: $0)
        }) else {
            statusBannerMessage = strings("home_curve_missing")
            return
        }
        if let sequence = item.sequenceDocument {
            await startSequencePour(sequence)
            return
        }
        if let custom = item.customDocument, custom.isAdvancedMode {
            await startAdvancedExtraction(custom)
            return
        }
        guard let extractionPlan = await resolveEffectiveExtractionPlan(slot: 7) else {
            statusBannerMessage = strings("home_curve_missing")
            return
        }
        let profile = extractionPlan.profile
        let predictiveStop = extractionPlan.predictiveStop
        if let relaxNotice = extractionPlan.overrideResult?.notices.first {
            statusBannerMessage = relaxNotice
        }
        let curve = item

        isStartingExtraction = true
        emergencyStopRequestedDuringStart = false
        liveSnapshotEpoch &+= 1
        defer {
            isStartingExtraction = false
            emergencyStopRequestedDuringStart = false
            syncIslandState()
            syncIdleTimer()
        }

        if runtimeMode == .mock, let mock = mockRuntime {
            let startWallMs = Self.wallNowMs()
            let startMonoMs = Self.monotonicNowMs()
            let history = shotHistoryStore
            var createdShotId: String?

            // Persist history entry first so mock.start() cannot leave an untracked running shot.
            if let history {
                do {
                    createdShotId = try await history.begin(curveId: curve.id, atMs: startWallMs, slot: 7)
                } catch {
                    guard ownsMockRuntime(mock) else { return }
                    statusBannerMessage = error.localizedDescription
                    return
                }
                guard ownsMockRuntime(mock) else {
                    if let createdShotId {
                        try? await history.markNotStarted(id: createdShotId, reason: "mode switched", atMs: Self.wallNowMs())
                    }
                    return
                }
            }

            if emergencyStopRequestedDuringStart {
                if let history, let createdShotId {
                    try? await history.markNotStarted(id: createdShotId, reason: strings("extraction_stop_manual"), atMs: Self.wallNowMs())
                    guard ownsMockRuntime(mock) else { return }
                    await refreshHistory()
                }
                await refreshMockSnapshot()
                return
            }

            do {
                try await mock.start(now: startMonoMs, slot: 7, parameters: profile.parameters)
                guard ownsMockRuntime(mock) else {
                    await mock.stop()
                    if let history, let createdShotId {
                        try? await history.abandon(id: createdShotId, reason: "mode switched", atMs: Self.wallNowMs())
                    }
                    return
                }
                if emergencyStopRequestedDuringStart {
                    await mock.stop()
                    if let history, let createdShotId {
                        try? await history.abandon(id: createdShotId, reason: strings("extraction_stop_manual"), atMs: Self.wallNowMs())
                        guard ownsMockRuntime(mock) else { return }
                        await refreshHistory()
                    }
                    await refreshMockSnapshot()
                    return
                }
                if let history, createdShotId != nil {
                    _ = try await history.observeRunning()
                    guard ownsMockRuntime(mock) else {
                        await mock.stop()
                        if let createdShotId {
                            try? await history.abandon(id: createdShotId, reason: "mode switched", atMs: Self.wallNowMs())
                        }
                        return
                    }
                    if emergencyStopRequestedDuringStart {
                        await mock.stop()
                        if let createdShotId {
                            try? await history.abandon(id: createdShotId, reason: strings("extraction_stop_manual"), atMs: Self.wallNowMs())
                            guard ownsMockRuntime(mock) else { return }
                            await refreshHistory()
                        }
                        await refreshMockSnapshot()
                        return
                    }
                }
                liveShotPoints.removeAll(keepingCapacity: true)
                beverageWeightEstimator.reset()
                activeShotId = createdShotId
                activeShotCurveId = curve.id
                activeShotSlot = 7
                activeShotIsPassive = false
                activeShotPassiveRightLever = false
                activeShotSequenceDoc = nil
                activeShotStartWallMs = startWallMs
                activeShotStartMonotonicMs = startMonoMs
                activeShotElapsedMs = 0
                activeShotObservedRunning = true
                lastStopReasonText = nil
                pendingQuickReviewShotId = nil
                reconnectedNotice = false
                shotState = .running
                if let createdShotId {
                    notifyShotCameraStarted(shotId: createdShotId, startedAtMs: startWallMs)
                    await claimAndBeginFeedbackOnShotStart(shotId: createdShotId, curveItem: item, slot: 8)
                } else {
                    beginAcousticRadarForShot(
                        shotId: nil,
                        kind: .singleCurve,
                        targetWeightHundredthsGram: resolveAcousticRadarTargetWeightHundredthsGram(
                            kind: .singleCurve,
                            curveItem: item
                        ),
                        startedAtMs: startMonoMs
                    )
                }
                await refreshHistory()
                guard ownsMockRuntime(mock) else { return }
                traceStore?.record(kind: "mock.extraction.start", fields: ["curveId": curve.id])
                await refreshMockSnapshot()
            } catch {
                await mock.stop()
                if let history, let createdShotId {
                    try? await history.abandon(id: createdShotId, reason: error.localizedDescription, atMs: Self.wallNowMs())
                }
                guard ownsMockRuntime(mock) else { return }
                if history != nil {
                    await refreshHistory()
                    guard ownsMockRuntime(mock) else { return }
                }
                activeShotId = nil
                activeShotCurveId = nil
                activeShotSequenceDoc = nil
                activeFeedbackShotId = nil
                brewFeedbackTracker = BrewFeedbackTracker()
                beverageWeightEstimator.reset()
                activeShotStartWallMs = nil
                activeShotStartMonotonicMs = nil
                activeShotObservedRunning = false
                shotState = .idle
                statusBannerMessage = error.localizedDescription
            }
            return
        }

        if runtimeMode == .live, let bridge = liveBridge {
            let startWallMs = Self.wallNowMs()
            let startMonoMs = Self.monotonicNowMs()
            let history = shotHistoryStore
            var createdShotId: String?
            if let history {
                do {
                    createdShotId = try await history.begin(curveId: curve.id, atMs: startWallMs, slot: 7)
                } catch {
                    guard ownsLiveBridge(bridge) else { return }
                    statusBannerMessage = error.localizedDescription
                    return
                }
                guard ownsLiveBridge(bridge) else {
                    if let createdShotId {
                        try? await history.markNotStarted(id: createdShotId, reason: "mode switched", atMs: Self.wallNowMs())
                    }
                    return
                }
            }
            if emergencyStopRequestedDuringStart {
                if let history, let createdShotId {
                    try? await history.markNotStarted(id: createdShotId, reason: strings("extraction_stop_manual"), atMs: Self.wallNowMs())
                    guard ownsLiveBridge(bridge) else { return }
                    await refreshHistory()
                }
                guard ownsLiveBridge(bridge) else { return }
                liveSnapshotEpoch &+= 1
                await refreshLiveSnapshot()
                return
            }
            await authorizeBridgeForCurveIfNeeded(bridge: bridge, item: item, profile: profile)
            guard ownsLiveBridge(bridge) else {
                await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
                if let history, let createdShotId {
                    try? await history.markNotStarted(id: createdShotId, reason: "mode switched", atMs: Self.wallNowMs())
                }
                return
            }
            if emergencyStopRequestedDuringStart {
                await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
                if let history, let createdShotId {
                    try? await history.markNotStarted(id: createdShotId, reason: strings("extraction_stop_manual"), atMs: Self.wallNowMs())
                    guard ownsLiveBridge(bridge) else { return }
                    await refreshHistory()
                }
                guard ownsLiveBridge(bridge) else { return }
                liveSnapshotEpoch &+= 1
                await refreshLiveSnapshot()
                return
            }
            let err = await bridge.startExtraction(profile: profile, predictiveStop: predictiveStop)
            guard ownsLiveBridge(bridge) else {
                await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
                if let history, let createdShotId {
                    if let err {
                        try? await history.markNotStarted(id: createdShotId, reason: err, atMs: Self.wallNowMs())
                    } else {
                        try? await history.abandon(id: createdShotId, reason: "mode switched", atMs: Self.wallNowMs())
                    }
                }
                return
            }
            if let err {
                await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
                if let history, let createdShotId {
                    try? await history.markNotStarted(id: createdShotId, reason: err, atMs: Self.wallNowMs())
                    guard ownsLiveBridge(bridge) else { return }
                    await refreshHistory()
                }
                guard ownsLiveBridge(bridge) else { return }
                statusBannerMessage = localizedBridgeError(err)
                liveSnapshotEpoch &+= 1
                await refreshLiveSnapshot()
                return
            }
            liveShotPoints.removeAll(keepingCapacity: true)
            beverageWeightEstimator.reset()
            activeShotId = createdShotId
            activeShotCurveId = curve.id
            activeShotSlot = 7
            activeShotIsPassive = false
            activeShotPassiveRightLever = false
            activeShotSequenceDoc = nil
            activeShotStartWallMs = startWallMs
            activeShotStartMonotonicMs = startMonoMs
            activeShotElapsedMs = 0
            activeShotObservedRunning = false
            lastStopReasonText = nil
            pendingQuickReviewShotId = nil
            if let createdShotId {
                if !emergencyStopRequestedDuringStart {
                    notifyShotCameraStarted(shotId: createdShotId, startedAtMs: startWallMs)
                }
                await claimAndBeginFeedbackOnShotStart(shotId: createdShotId, curveItem: item, slot: 8)
                guard ownsLiveBridge(bridge) else { return }
            } else {
                beginAcousticRadarForShot(
                    shotId: nil,
                    kind: .singleCurve,
                    targetWeightHundredthsGram: resolveAcousticRadarTargetWeightHundredthsGram(
                        kind: .singleCurve,
                        curveItem: item
                    ),
                    startedAtMs: startMonoMs
                )
            }
            liveSnapshotEpoch &+= 1
            if emergencyStopRequestedDuringStart {
                shotState = .stopRequested
                await bridge.stopExtraction()
                guard ownsLiveBridge(bridge) else { return }
            } else {
                shotState = .starting
            }
            if history != nil {
                await refreshHistory()
                guard ownsLiveBridge(bridge) else { return }
            }
            await refreshLiveSnapshot()
            return
        }

        statusBannerMessage = strings("task_shell_machine_unavailable")
    }

    func stopExtraction(reason: String? = nil) async {
        // Emergency stop MUST penetrate immediately even while `startExtraction()` is awaiting.
        if isStartingExtraction {
            emergencyStopRequestedDuringStart = true
        }
        guard !isStoppingExtraction else { return }
        isStoppingExtraction = true
        liveSnapshotEpoch &+= 1
        defer {
            isStoppingExtraction = false
            syncIslandState()
            syncIdleTimer()
        }

        if runtimeMode == .mock, let mock = mockRuntime {
            let stopReason = reason ?? strings("extraction_stop_manual")
            lastStopReasonText = stopReason
            if mockSequenceController != nil || mockSequenceTask != nil {
                mockSequenceStopRequested = true
                mockSequenceStopReason = stopReason
                shotState = .stopRequested
                await mock.stop()
                return
            }
            if mockHotSwitchController != nil || mockHotSwitchTask != nil {
                mockHotSwitchStopRequested = true
                mockHotSwitchStopReason = StopReason.manual.rawValue
                shotState = .stopRequested
                await mock.stop()
                return
            }
            shotState = .stopRequested
            await mock.stop()
            guard ownsMockRuntime(mock) else { return }
            await finalizeActiveShotIfNeeded(status: .ended, reason: stopReason)
            guard ownsMockRuntime(mock) else { return }
            await refreshMockSnapshot()
            return
        }

        if runtimeMode == .live, let bridge = liveBridge {
            shotState = .stopRequested
            let stopReason = reason ?? strings("extraction_stop_manual")
            lastStopReasonText = stopReason
            await bridge.stopExtraction()
            guard ownsLiveBridge(bridge) else { return }
            liveSnapshotEpoch &+= 1
            await refreshLiveSnapshot()
            return
        }

        statusBannerMessage = strings("task_shell_machine_unavailable")
    }

    private func beginPassiveShotIfNeeded(
        rightLeverAuto: Bool,
        startMonoMs: Int64,
        startWallMs: Int64
    ) async {
        guard activeShotId == nil, !activeShotIsPassive else { return }
        flushPendingPostStopDripShot(reason: "passive_shot")
        let expectedMode = runtimeMode
        let curveId = rightLeverAuto ? ShotHistoryStore.leverAutoCurveId : ShotHistoryStore.manualCurveId
        let slot = rightLeverAuto ? ShotHistoryStore.rightLeverSlot : 6
        liveShotPoints.removeAll(keepingCapacity: true)
        beverageWeightEstimator.reset()
        activeShotIsPassive = true
        activeShotPassiveRightLever = rightLeverAuto
        activeShotCurveId = curveId
        activeShotSlot = slot
        activeShotSequenceDoc = nil
        activeShotStartWallMs = startWallMs
        activeShotStartMonotonicMs = startMonoMs
        activeShotElapsedMs = 0
        activeShotObservedRunning = true
        lastStopReasonText = nil
        pendingQuickReviewShotId = nil
        beginAcousticRadarForShot(
            shotId: nil,
            kind: .passiveLever,
            targetWeightHundredthsGram: nil,
            startedAtMs: startMonoMs
        )

        if let history = shotHistoryStore {
            if let createdShotId = try? await history.begin(curveId: curveId, atMs: startWallMs, slot: slot) {
                guard runtimeMode == expectedMode, activeShotIsPassive else {
                    try? await history.abandon(id: createdShotId, reason: "mode switched", atMs: Self.wallNowMs())
                    return
                }
                activeShotId = createdShotId
                notifyShotCameraStarted(shotId: createdShotId, startedAtMs: startWallMs)
                updateAcousticRadarActiveShotId(createdShotId)
                _ = try? await claimBeanDoseIfReady(shotId: createdShotId, passive: true)
            }
        }
    }

    private func finalizeActiveShotIfNeeded(
        status: ShotStatus,
        reason: String?,
        deferPostStopDripWeight: Bool = false
    ) async {
        guard let shotId = activeShotId, let history = shotHistoryStore else {
            activeShotId = nil
            activeShotCurveId = nil
            activeShotIsPassive = false
            activeShotPassiveRightLever = false
            activeShotSequenceDoc = nil
            activeFeedbackShotId = nil
            brewFeedbackTracker = BrewFeedbackTracker()
            beverageWeightEstimator.reset()
            activeShotStartWallMs = nil
            activeShotStartMonotonicMs = nil
            activeShotObservedRunning = false
            resetAcousticRadarTrackingState()
            return
        }
        let expectedMode = runtimeMode
        let capturedCurveId = activeShotCurveId ?? activeCurveId ?? "unknown"
        let capturedStartWallMs = activeShotStartWallMs ?? Self.wallNowMs()
        let capturedElapsedMs = activeShotElapsedMs
        let capturedPoints = liveShotPoints
        let capturedSlot = activeShotSlot
        let capturedIsPassive = activeShotIsPassive
        let capturedObservedRunning = activeShotObservedRunning
        let capturedSequenceDoc = activeShotSequenceDoc
        let capturedStageMarkers = pendingAdvancedStageMarkers ?? []
        pendingAdvancedStageMarkers = nil
        let endWallMs = Self.wallNowMs()
        let shouldWaitForDripTail = deferPostStopDripWeight && status == .ended
        notifyShotCameraEnded(shotId: shotId, endedAtMs: endWallMs, waitForDrip: shouldWaitForDripTail)
        let finalWeight = liveShotPoints.reversed().compactMap(\.weightHundredthsGram).first
        let elapsedSeconds = activeShotElapsedMs > 0 ? Int(activeShotElapsedMs / 1_000) : nil
        let timing = elapsedSeconds.map { secs in
            ShotTimingEvidence(
                shotId: shotId,
                seconds: min(max(secs, 0), 65_535),
                sampleCoverageMs: max(activeShotElapsedMs, 1),
                interrupted: status == .unknown
            )
        }
        var persistedShotSuccessfully = false
        do {
            if !liveShotPoints.isEmpty {
                try await history.saveSamples(
                    id: shotId,
                    points: liveShotPoints,
                    stageMarkers: capturedStageMarkers.isEmpty ? nil : capturedStageMarkers
                )
                guard runtimeMode == expectedMode, activeShotId == shotId else { return }
            }
            try await history.transition(
                status: status,
                reason: reason,
                weightHundredthsGram: status == .ended ? finalWeight : nil,
                atMs: endWallMs,
                timing: timing
            )
            guard runtimeMode == expectedMode, activeShotId == shotId else { return }
            persistedShotSuccessfully = true
            traceStore?.record(kind: "shot.finalized", fields: [
                "status": status.rawValue,
                "points": String(liveShotPoints.count),
            ])
        } catch {
            guard runtimeMode == expectedMode, activeShotId == shotId else { return }
            statusBannerMessage = error.localizedDescription
        }
        guard runtimeMode == expectedMode, activeShotId == shotId else { return }
        await recordPostShotM2SideEffects(
            shotId: shotId,
            curveId: capturedCurveId,
            slot: capturedSlot,
            isPassiveShot: capturedIsPassive,
            status: status,
            reason: reason,
            startedAtMs: capturedStartWallMs,
            endedAtMs: endWallMs,
            elapsedMs: capturedElapsedMs,
            observedRunning: capturedObservedRunning,
            points: capturedPoints,
            finalWeightHundredths: finalWeight,
            sequenceDocument: capturedSequenceDoc
        )
        guard runtimeMode == expectedMode, activeShotId == shotId else { return }
        activeShotId = nil
        activeShotCurveId = nil
        activeShotIsPassive = false
        activeShotPassiveRightLever = false
        activeShotSequenceDoc = nil
        activeShotStartWallMs = nil
        activeShotStartMonotonicMs = nil
        activeShotObservedRunning = false
        beverageWeightEstimator.reset()
        if !capturedIsPassive {
            clearOneShotOverride()
        }
        await refreshHistory()
        if let persistedEntry = historyEntries.first(where: { $0.id == shotId }) {
            selectedHistoryId = shotId
            if persistedShotSuccessfully && status == .ended {
                await recordMaintenanceWaterFromShot(points: capturedPoints)
                presentPostShotQuickReviewIfEligible(shotId: shotId)
            }
            let canTriggerAi = persistedShotSuccessfully && status == .ended && capturedObservedRunning && !capturedPoints.isEmpty
            let effectiveObservedRunning = persistedEntry.observedRunning || capturedObservedRunning
            if deferPostStopDripWeight && persistedShotSuccessfully && status == .ended {
                armPendingPostStopDripShot(
                    shotId: shotId,
                    curveId: capturedCurveId,
                    initialWeightHundredthsGram: finalWeight,
                    points: capturedPoints,
                    stageMarkers: capturedStageMarkers,
                    observedRunning: effectiveObservedRunning,
                    shouldTriggerAiReview: canTriggerAi
                )
            } else {
                if canTriggerAi {
                    handlePersistedShotForAiReview(
                        entry: persistedEntry,
                        points: capturedPoints,
                        observedRunning: effectiveObservedRunning
                    )
                }
                notifyCloudDriveShotSettled()
            }
        } else {
            notifyCloudDriveShotSettled()
        }
    }

    // MARK: - History

    /// Non-`NOT_STARTED` local history entries (default visibility baseline matching upstream `HistoryBrowserFilter`).
    var baseVisibleHistoryEntries: [ShotHistoryEntry] {
        ShotHistoryCleanupPolicy.visibleEntries(
            historyEntries,
            emptySampleIds: emptySampleHistoryIds,
            activeShotId: activeShotId,
            hideEmptySamples: false
        )
    }

    /// History entries visible in the UI after default `.notStarted` filtering and optional `hideEmptySampleHistory`.
    var visibleHistoryEntries: [ShotHistoryEntry] {
        ShotHistoryCleanupPolicy.visibleEntries(
            historyEntries,
            emptySampleIds: emptySampleHistoryIds,
            activeShotId: activeShotId,
            hideEmptySamples: hideEmptySampleHistory
        )
    }

    /// Count of non-`.notStarted` empty-sample entries currently hidden by `hideEmptySampleHistory`.
    var hiddenEmptyHistoryCount: Int {
        max(0, baseVisibleHistoryEntries.count - visibleHistoryEntries.count)
    }

    /// Empty-sample (or `.notStarted`) history entry IDs strictly safe for one-tap cleanup:
    /// excludes active/unsettled shots, entries with `BrewJournalNotes`, and entries with active un-reverted bean deductions.
    var cleanableEmptyHistoryIds: [String] {
        ShotHistoryCleanupPolicy.cleanableEmptyShotIds(
            entries: historyEntries,
            emptySampleIds: emptySampleHistoryIds,
            activeShotId: activeShotId,
            journalNotesByShotId: brewJournalEntries.mapValues(\.notes),
            inventoryEvents: beanInventoryEvents,
            preparationDose: beanPreparationState
        )
    }

    func setHideEmptySampleHistory(_ hidden: Bool) {
        guard hideEmptySampleHistory != hidden else { return }
        hideEmptySampleHistory = hidden
        syncSelectedHistoryIdToVisibleEntries()
    }

    func toggleHideEmptySampleHistory() {
        setHideEmptySampleHistory(!hideEmptySampleHistory)
    }

    private func syncSelectedHistoryIdToVisibleEntries() {
        let visible = visibleHistoryEntries
        if let selected = selectedHistoryId, visible.contains(where: { $0.id == selected }) {
            return
        }
        selectedHistoryId = visible.first?.id
    }

    func refreshHistory() async {
        guard let history = shotHistoryStore else {
            historyEntries = []
            emptySampleHistoryIds = []
            selectedHistoryId = nil
            beanShotOriginLookup = [:]
            shotReviewAttempts = [:]
            return
        }
        let loadedEntries = await history.entries()
        let loadedEmptyIds = await history.emptySampleShotIds()
        guard shotHistoryStore === history else { return }
        historyEntries = loadedEntries
        emptySampleHistoryIds = loadedEmptyIds
        if let journal = brewJournalStore {
            let observations = loadedEntries
                .filter { $0.status != .notStarted }
                .map(BrewJournalObservation.init(shotHistoryEntry:))
            if !observations.isEmpty,
               (try? await journal.reconcileRecent(observations)) == true {
                guard shotHistoryStore === history, brewJournalStore === journal else { return }
                var map: [String: BrewJournalEntry] = [:]
                for entry in await journal.entries() {
                    map[entry.observation.id] = entry
                }
                guard shotHistoryStore === history, brewJournalStore === journal else { return }
                brewJournalEntries = map
            }
        }
        syncSelectedHistoryIdToVisibleEntries()
        beanShotOriginLookup = BeanLedgerReasonFormatter.buildLookupMap(
            historyEntries: historyEntries,
            journalEntries: Array(brewJournalEntries.values)
        )
        await refreshShotReviewAttempts()
        await refreshActiveGhostTrack()
        var survivingShotIds = Set(loadedEntries.map(\.id))
        if let activeShotId {
            survivingShotIds.insert(activeShotId)
        }
        await shotCaptureCoordinator?.reconcile(survivingShotIds: survivingShotIds)
    }

    func loadHistorySamples(id: String) async -> [ShotPoint] {
        guard let history = shotHistoryStore else { return [] }
        return (try? await history.loadSamples(id: id)) ?? []
    }

    func deleteHistoryEntry(id: String) async {
        guard !isNavigationLocked, let history = shotHistoryStore else { return }
        do {
            _ = try await history.delete(id: id)
            try? await history.deleteSamples(id: id)
            await shotCaptureCoordinator?.deleteMedia(forShotId: id)
            await cleanupPerShotAiSession(forShotId: id)
            await refreshHistory()
            notifyCloudDriveLocalChange(reason: "delete_history")
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    /// Re-verifies authoritative store state across history, journal, inventory, and preparation actors,
    /// then atomically deletes eligible empty-sample / `.notStarted` records via `deleteBatch(ids:)`.
    @discardableResult
    func cleanEmptyHistoryEntries() async -> Int {
        guard !isNavigationLocked, let history = shotHistoryStore else { return 0 }
        let liveEntries = await history.entries()
        let liveEmptyIds = await history.emptySampleShotIds()
        let liveInventoryEvents = await beanInventoryStore?.events() ?? beanInventoryEvents
        let livePrepDose = await beanPreparationStore?.current() ?? beanPreparationState
        var liveNotesByShotId = brewJournalEntries.mapValues(\.notes)
        if let journal = brewJournalStore {
            let entries = await journal.entries()
            var map: [String: BrewJournalNotes] = [:]
            map.reserveCapacity(entries.count)
            for entry in entries {
                map[entry.observation.id] = entry.notes
            }
            liveNotesByShotId = map
        }
        guard !isNavigationLocked, shotHistoryStore === history else { return 0 }

        let targetIds = ShotHistoryCleanupPolicy.cleanableEmptyShotIds(
            entries: liveEntries,
            emptySampleIds: liveEmptyIds,
            activeShotId: activeShotId,
            journalNotesByShotId: liveNotesByShotId,
            inventoryEvents: liveInventoryEvents,
            preparationDose: livePrepDose
        )
        guard !targetIds.isEmpty else {
            await refreshHistory()
            return 0
        }
        do {
            let deletedIds = try await history.deleteBatch(ids: Set(targetIds))
            guard shotHistoryStore === history else { return deletedIds.count }
            for deletedId in deletedIds {
                await cleanupPerShotAiSession(forShotId: deletedId)
            }
            await refreshHistory()
            return deletedIds.count
        } catch {
            statusBannerMessage = error.localizedDescription
            return 0
        }
    }

    // MARK: - Devices, BLE Scan, Keychain Password & Machine Settings

    func startBLEScan() async {
        guard runtimeMode == .live else {
            bleScanMessage = strings("machine_settings_mock_connection")
            return
        }
        guard !isNavigationLocked else {
            bleScanMessage = strings("extraction_nav_locked_toast")
            return
        }
        guard let coordinator = bluetoothCoordinator else {
            bleScanMessage = strings("task_shell_machine_unavailable")
            return
        }
        discoveredDevices.removeAll()
        isScanningBLE = true
        bleScanMessage = nil
        do {
            try await coordinator.startScan(
                owner: .manual,
                durationMs: 8_000,
                onDevice: { [weak self] device in
                    Task { @MainActor [weak self] in
                        self?.upsertDiscoveredDevice(device)
                    }
                },
                onFinished: { [weak self] reason in
                    Task { @MainActor [weak self] in
                        self?.isScanningBLE = false
                        if let reason {
                            self?.bleScanMessage = reason
                        }
                    }
                }
            )
        } catch {
            isScanningBLE = false
            bleScanMessage = String(describing: error)
        }
    }

    func stopBLEScan() async {
        guard let coordinator = bluetoothCoordinator else {
            isScanningBLE = false
            return
        }
        await coordinator.cancelScan(owner: .manual)
        isScanningBLE = false
    }

    private func upsertDiscoveredDevice(_ device: DiscoveredBluetoothDevice) {
        if let idx = discoveredDevices.firstIndex(where: { $0.id == device.id }) {
            discoveredDevices[idx] = device
        } else {
            discoveredDevices.append(device)
        }
        if device.candidateRole == .coffee {
            refreshSavedPasswordPresence(for: device.id.uuidString)
        }
    }

    private func refreshSavedPasswordPresence(for address: String?) {
        guard let address, !address.isEmpty else { return }
        let normalized = address.lowercased()
        let exists = ((try? credentialVault.read(key: "coffee_password_\(normalized)")) ?? nil) != nil
        if exists {
            savedCoffeePasswordAddresses.insert(normalized)
        } else {
            savedCoffeePasswordAddresses.remove(normalized)
        }
    }

    func saveCoffeePassword(_ password: String, for address: String) -> Bool {
        let digits = Array(password.utf8)
        guard digits.count == 6, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else {
            return false
        }
        let key = "coffee_password_\(address.lowercased())"
        do {
            try credentialVault.writeString(password, forKey: key)
            savedCoffeePasswordAddresses.insert(address.lowercased())
            traceStore?.record(kind: "vault.coffee_password_saved", fields: ["redacted": "true"])
            return true
        } catch {
            statusBannerMessage = error.localizedDescription
            return false
        }
    }

    func loadCoffeePassword(for address: String) -> String? {
        let key = "coffee_password_\(address.lowercased())"
        return (try? credentialVault.readString(key: key)) ?? nil
    }

    func hasSavedPassword(for address: String) -> Bool {
        savedCoffeePasswordAddresses.contains(address.lowercased())
    }

    func clearSavedCoffeePassword(for address: String) {
        let normalized = address.lowercased()
        let key = "coffee_password_\(normalized)"
        do {
            try credentialVault.delete(key: key)
            savedCoffeePasswordAddresses.remove(normalized)
            if pendingCoffeePasswordToPersist?.address == normalized {
                pendingCoffeePasswordToPersist = nil
            }
            traceStore?.record(kind: "vault.coffee_password_cleared", fields: ["redacted": "true"])
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    /// Returns `nil` on success, or a persistent error string on failure (without overwriting Keychain on failure).
    func connectCoffeeDevice(address: String, password: String?, deviceName: String? = nil) async -> String? {
        let effectivePassword: String
        let newlyProvidedPassword: String?
        if let password, !password.isEmpty {
            let digits = Array(password.utf8)
            guard digits.count == 6, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else {
                return strings.bi("咖啡机密码必须为 6 位数字", "Coffee machine password must be exactly 6 digits.")
            }
            effectivePassword = password
            newlyProvidedPassword = password
        } else if let saved = loadCoffeePassword(for: address) {
            effectivePassword = saved
            newlyProvidedPassword = nil
        } else {
            return strings.bi("请先输入 6 位数字密码", "Enter the 6-digit password first.")
        }

        coffeeAutoConnectPolicy.clearPauseAndBackoff()
        updateAutoConnectPauseDisplays(nowMs: Self.monotonicNowMs())

        guard runtimeMode == .live else {
            coffeeDeviceAddress = address
            if let newlyProvidedPassword, !saveCoffeePassword(newlyProvidedPassword, for: address) {
                statusBannerMessage = strings.bi("已切换连接，但保存密码至 Keychain 失败。", "Connected, but saving password to Keychain failed.")
            } else {
                statusBannerMessage = strings("machine_settings_mock_connection")
            }
            return nil
        }
        guard let bridge = liveBridge else {
            return strings("task_shell_machine_unavailable")
        }
        liveSnapshotEpoch &+= 1
        do {
            try await bridge.connectCoffee(address: address, password: effectivePassword)
            guard ownsLiveBridge(bridge) else { return nil }
            liveSnapshotEpoch &+= 1
            coffeeDeviceAddress = address
            refreshSavedPasswordPresence(for: address)
            coffeeAuthFailureAddress = nil
            coffeeLastFailure = nil
            if let resolvedName = deviceName ?? discoveredName(for: address) {
                rememberedDevices.coffeeName = resolvedName
            }
            if let newlyProvidedPassword {
                // Defer Keychain persistence until coffeeSession actually reaches `.ready` (0x05 auth succeeded).
                pendingCoffeePasswordToPersist = (address: address.lowercased(), password: newlyProvidedPassword)
            } else {
                pendingCoffeePasswordToPersist = nil
            }
            await refreshLiveSnapshot(triggerTick: false)
            return nil
        } catch {
            guard ownsLiveBridge(bridge) else { return nil }
            liveSnapshotEpoch &+= 1
            let msg = String(describing: error)
            statusBannerMessage = msg
            return msg
        }
    }

    func connectScaleDevice(_ device: DiscoveredBluetoothDevice) async {
        guard let protocolId = device.scaleProtocolId else { return }
        await connectScaleDevice(
            address: device.id.uuidString,
            protocolId: protocolId,
            deviceName: device.advertisedName
        )
    }

    func connectScaleDevice(address: String, protocolId: String, deviceName: String? = nil) async {
        scaleAutoConnectPolicy.clearPauseAndBackoff()
        updateAutoConnectPauseDisplays(nowMs: Self.monotonicNowMs())

        guard runtimeMode == .live else {
            scaleDeviceAddress = address
            latestScaleProtocolId = protocolId
            return
        }
        guard let bridge = liveBridge else {
            statusBannerMessage = strings("task_shell_machine_unavailable")
            return
        }
        do {
            try await bridge.connectScale(address: address, protocolId: protocolId)
            guard ownsLiveBridge(bridge) else { return }
            scaleDeviceAddress = address
            latestScaleProtocolId = protocolId
            if let resolvedName = deviceName ?? discoveredName(for: address) {
                rememberedDevices.scaleName = resolvedName
            }
            await refreshLiveSnapshot(triggerTick: false)
        } catch {
            guard ownsLiveBridge(bridge) else { return }
            statusBannerMessage = String(describing: error)
        }
    }

    func disconnectCoffeeDevice() async {
        if runtimeMode == .mock {
            coffeeDeviceAddress = nil
            statusBannerMessage = strings("machine_settings_mock_connection")
            return
        }
        guard let bridge = liveBridge else { return }
        let now = Self.monotonicNowMs()
        coffeeAutoConnectPolicy.pauseForManualDisconnect(nowMs: now)
        updateAutoConnectPauseDisplays(nowMs: now)
        liveSnapshotEpoch &+= 1
        do {
            try await bridge.disconnectCoffee()
            guard ownsLiveBridge(bridge) else { return }
            liveSnapshotEpoch &+= 1
            coffeeDeviceAddress = nil
            pendingCoffeePasswordToPersist = nil
            coffeeAuthFailureAddress = nil
            coffeeLastFailure = nil
            await refreshLiveSnapshot(triggerTick: false)
        } catch {
            guard ownsLiveBridge(bridge) else { return }
            liveSnapshotEpoch &+= 1
            statusBannerMessage = String(describing: error)
        }
    }

    func disconnectScaleDevice() async {
        if runtimeMode == .mock, let mock = mockRuntime {
            await mock.setScaleConnected(false)
            guard ownsMockRuntime(mock) else { return }
            await refreshMockSnapshot()
            return
        }
        guard let bridge = liveBridge else { return }
        let now = Self.monotonicNowMs()
        scaleAutoConnectPolicy.pauseForManualDisconnect(nowMs: now)
        updateAutoConnectPauseDisplays(nowMs: now)
        do {
            try await bridge.disconnectScale()
            guard ownsLiveBridge(bridge) else { return }
            scaleDeviceAddress = nil
            await refreshLiveSnapshot(triggerTick: false)
        } catch {
            guard ownsLiveBridge(bridge) else { return }
            statusBannerMessage = String(describing: error)
        }
    }

    // MARK: - Remembered Devices & Auto-Connect Orchestration

    func setCoffeeAutoConnect(_ enabled: Bool) async {
        rememberedDevices.coffeeAutoConnect = enabled
        if enabled {
            coffeeAutoConnectPolicy.clearPauseAndBackoff()
            updateAutoConnectPauseDisplays(nowMs: Self.monotonicNowMs())
        }
        await persistRememberedDevices()
        if enabled {
            await evaluateAutoConnectIfEligible(reason: "coffee_toggle_enabled")
        }
    }

    func setScaleAutoConnect(_ enabled: Bool) async {
        rememberedDevices.scaleAutoConnect = enabled
        if enabled {
            scaleAutoConnectPolicy.clearPauseAndBackoff()
            updateAutoConnectPauseDisplays(nowMs: Self.monotonicNowMs())
        }
        await persistRememberedDevices()
        if enabled {
            await evaluateAutoConnectIfEligible(reason: "scale_toggle_enabled")
        }
    }

    func reconnectRememberedCoffee() async -> String? {
        guard let addr = rememberedDevices.coffeeAddress else {
            return strings("task_shell_machine_unavailable")
        }
        return await connectCoffeeDevice(
            address: addr,
            password: nil,
            deviceName: rememberedDevices.coffeeName
        )
    }

    func reconnectRememberedScale() async {
        guard let addr = rememberedDevices.scaleAddress,
              let proto = rememberedDevices.scaleProtocolId else {
            return
        }
        await connectScaleDevice(
            address: addr,
            protocolId: proto,
            deviceName: rememberedDevices.scaleName
        )
    }

    func forgetRememberedCoffee() async {
        if let addr = rememberedDevices.coffeeAddress {
            clearSavedCoffeePassword(for: addr)
        }
        rememberedDevices.coffeeAddress = nil
        rememberedDevices.coffeeName = nil
        coffeeAutoConnectPolicy.clearPauseAndBackoff()
        updateAutoConnectPauseDisplays(nowMs: Self.monotonicNowMs())
        await persistRememberedDevices()
    }

    func forgetRememberedScale() async {
        rememberedDevices.scaleAddress = nil
        rememberedDevices.scaleName = nil
        rememberedDevices.scaleProtocolId = nil
        scaleAutoConnectPolicy.clearPauseAndBackoff()
        updateAutoConnectPauseDisplays(nowMs: Self.monotonicNowMs())
        await persistRememberedDevices()
    }

    private func discoveredName(for address: String) -> String? {
        discoveredDevices.first(where: { $0.id.uuidString.caseInsensitiveCompare(address) == .orderedSame })?.advertisedName
    }

    private func persistRememberedDevices() async {
        try? await preferencesStore.writeRememberedDevices(rememberedDevices)
    }

    private func updateAutoConnectPauseDisplays(nowMs: Int64) {
        if let remaining = coffeeAutoConnectPolicy.remainingPauseMs(nowMs: nowMs), remaining > 0 {
            coffeeAutoConnectPausedRemainingSec = Int((remaining + 999) / 1_000)
        } else {
            coffeeAutoConnectPausedRemainingSec = nil
        }
        if let remaining = scaleAutoConnectPolicy.remainingPauseMs(nowMs: nowMs), remaining > 0 {
            scaleAutoConnectPausedRemainingSec = Int((remaining + 999) / 1_000)
        } else {
            scaleAutoConnectPausedRemainingSec = nil
        }
    }

    private var currentMachineWriteRecoveryKind: MachineWriteRecoveryState.Kind? {
        if let rawMachineWriteRecoveryKind {
            return rawMachineWriteRecoveryKind
        }
        switch unknownWriteKind {
        case .preheat: return .brewWait
        case .sleep: return .sleepNow
        case .setting: return .setting
        case .generic: return .unknown
        case nil: return nil
        }
    }

    func evaluateAutoConnectIfEligible(reason: String) async {
        guard runtimeMode == .live,
              appInForeground,
              !isSwitchingMode,
              !isShotCameraCompanionActive,
              !autoConnectEvaluationInFlight,
              let bridge = liveBridge,
              let coordinator = bluetoothCoordinator else {
            return
        }
        let btState = await coordinator.bluetoothState
        guard btState == .poweredOn else { return }

        autoConnectEvaluationInFlight = true
        defer { autoConnectEvaluationInFlight = false }

        let now = Self.monotonicNowMs()
        updateAutoConnectPauseDisplays(nowMs: now)

        // 1. Coffee machine auto-connect
        if (coffeeState == .disconnected || coffeeState == .failed),
           let coffeeAddr = rememberedDevices.coffeeAddress,
           coffeeAuthFailureAddress?.caseInsensitiveCompare(coffeeAddr) != .orderedSame,
           let savedPassword = loadCoffeePassword(for: coffeeAddr),
           coffeeAutoConnectPolicy.canAttemptNow(nowMs: now),
           AutomaticConnectionGate.allows(
               role: .coffee,
               runtimeIsLive: runtimeMode == .live,
               enabled: rememberedDevices.coffeeAutoConnect,
               paused: coffeeAutoConnectPolicy.isPaused(nowMs: now) || isShotCameraCompanionActive,
               foregroundActive: appInForeground,
               manualScanning: isScanningBLE,
               shot: shotState,
               shotRecoveryPending: liveShotRecoveryPending,
               machineWriteRecoveryKind: currentMachineWriteRecoveryKind,
               ordinaryWorkBusy: machineWriteBusy,
               brewPreparationState: brewPreparationState,
               manualShotActive: manualShotActive
           ) {
            coffeeAutoConnectPolicy.recordAttemptDispatched(nowMs: now)
            traceStore?.record(kind: "ble.auto_connect.attempt", fields: [
                "role": "coffee",
                "reason": reason,
            ])
            do {
                try await bridge.connectCoffee(address: coffeeAddr, password: savedPassword)
                guard ownsLiveBridge(bridge) else { return }
                coffeeDeviceAddress = coffeeAddr
                refreshSavedPasswordPresence(for: coffeeAddr)
            } catch {
                guard ownsLiveBridge(bridge) else { return }
                coffeeAutoConnectPolicy.recordFailure(nowMs: Self.monotonicNowMs())
                traceStore?.record(kind: "ble.auto_connect.failed", fields: [
                    "role": "coffee",
                    "reason": String(describing: error),
                ])
            }
        }

        // 2. Bluetooth scale auto-connect (independent of coffee; allowed during normal Studio preheat)
        if (scaleState == .disconnected || scaleState == .failed),
           let scaleAddr = rememberedDevices.scaleAddress,
           let scaleProto = rememberedDevices.scaleProtocolId,
           scaleAutoConnectPolicy.canAttemptNow(nowMs: now),
           AutomaticConnectionGate.allows(
               role: .scale,
               runtimeIsLive: runtimeMode == .live,
               enabled: rememberedDevices.scaleAutoConnect,
               paused: scaleAutoConnectPolicy.isPaused(nowMs: now) || isShotCameraCompanionActive,
               foregroundActive: appInForeground,
               manualScanning: isScanningBLE,
               shot: shotState,
               shotRecoveryPending: liveShotRecoveryPending,
               machineWriteRecoveryKind: currentMachineWriteRecoveryKind,
               ordinaryWorkBusy: false,
               brewPreparationState: brewPreparationState,
               manualShotActive: manualShotActive
           ) {
            scaleAutoConnectPolicy.recordAttemptDispatched(nowMs: now)
            traceStore?.record(kind: "ble.auto_connect.attempt", fields: [
                "role": "scale",
                "protocol": scaleProto,
                "reason": reason,
            ])
            do {
                try await bridge.connectScale(address: scaleAddr, protocolId: scaleProto)
                guard ownsLiveBridge(bridge) else { return }
                scaleDeviceAddress = scaleAddr
                latestScaleProtocolId = scaleProto
            } catch {
                guard ownsLiveBridge(bridge) else { return }
                scaleAutoConnectPolicy.recordFailure(nowMs: Self.monotonicNowMs())
                traceStore?.record(kind: "ble.auto_connect.failed", fields: [
                    "role": "scale",
                    "reason": String(describing: error),
                ])
            }
        }
    }

    func tareScale() async {
        if isReadOnlySoftwareTareScale {
            scaleTareStatusKey = "scale_tare_software_hint"
            statusBannerMessage = strings.bi(
                "此秤不支持远程去皮，开始萃取时会自动软件归零。",
                "Remote tare unavailable; app zeroing applies automatically on brew start."
            )
            return
        }
        if scaleState == .ready, let caps = latestScaleCapabilities, !caps.tare {
            scaleTareStatusKey = "scale_tare_unsupported"
            statusBannerMessage = strings("scale_tare_unsupported")
            return
        }
        if runtimeMode == .mock, let mock = mockRuntime {
            scaleTareStatusKey = "home_tare_writing"
            let err = await mock.tare()
            guard ownsMockRuntime(mock) else { return }
            if let err {
                scaleTareStatusKey = "home_tare_unknown"
                statusBannerMessage = localizedMockRuntimeError(err)
            } else {
                scaleTareStatusKey = "home_tare_confirmed"
            }
            await refreshMockSnapshot()
            return
        }
        if runtimeMode == .live, let bridge = liveBridge {
            scaleTareStatusKey = "home_tare_writing"
            let err = await bridge.tareScale()
            guard ownsLiveBridge(bridge) else { return }
            if let err {
                scaleTareStatusKey = "home_tare_unknown"
                statusBannerMessage = localizedBridgeError(err)
            }
            await refreshLiveSnapshot()
            return
        }
        statusBannerMessage = strings("scale_tare_disconnected_hint")
    }

    func adjustBoilerTemperature(boiler: BoilerTargetSteps.Boiler, targetC: Int) async -> String? {
        guard boiler.limits.contains(targetC) else {
            return strings.bi("目标温度超出允许范围", "Target temperature is out of range.")
        }
        if runtimeMode == .mock {
            return await changeMachineSetting(boiler.change(value: targetC))
        }
        if runtimeMode == .live, let bridge = liveBridge {
            let err = await bridge.queueBoilerTemperatureTarget(boiler: boiler, targetC: targetC)
            guard ownsLiveBridge(bridge) else { return nil }
            await refreshLiveSnapshot(triggerTick: false)
            return err.map(localizedBridgeError)
        }
        return strings("task_shell_machine_unavailable")
    }

    func changeMachineSetting(_ change: MachineSettingChange) async -> String? {
        do {
            try change.validate()
        } catch {
            return error.localizedDescription
        }
        if runtimeMode == .mock, let mock = mockRuntime {
            guard !isUnknownOutcomeActive && !hasBlockingAlarm else {
                return startBlockReason ?? strings("island_unknown_pop_title")
            }
            let err = await mock.changeSetting(change)
            guard ownsMockRuntime(mock) else { return nil }
            await refreshMockSnapshot()
            guard ownsMockRuntime(mock) else { return nil }
            syncIslandState()
            return err.map(localizedMockRuntimeError)
        }
        if runtimeMode == .live, let bridge = liveBridge {
            let err = await bridge.writeSetting(change)
            guard ownsLiveBridge(bridge) else { return nil }
            await refreshLiveSnapshot()
            return err.map(localizedBridgeError)
        }
        return strings("task_shell_machine_unavailable")
    }

    func updateWeeklySleepSchedule(
        expected: WeeklySleepSchedule,
        target: WeeklySleepSchedule,
        allDays: Bool
    ) async -> String? {
        if runtimeMode == .mock, let mock = mockRuntime {
            guard !isUnknownOutcomeActive && !hasBlockingAlarm else {
                return startBlockReason ?? strings("island_unknown_pop_title")
            }
            let err = await mock.changeSchedule(expected: expected, target: target, allDays: allDays)
            guard ownsMockRuntime(mock) else { return nil }
            await refreshMockSnapshot()
            return err.map(localizedMockRuntimeError)
        }
        if runtimeMode == .live, let bridge = liveBridge {
            let err = await bridge.writeWeeklySleepSchedule(expected: expected, target: target)
            guard ownsLiveBridge(bridge) else { return nil }
            await refreshLiveSnapshot()
            return err.map(localizedBridgeError)
        }
        return strings("task_shell_machine_unavailable")
    }

    func resetCupCount(expected: Int) async -> String? {
        if runtimeMode == .mock {
            return strings("machine_settings_mock_cup_unavailable")
        }
        if runtimeMode == .live, let bridge = liveBridge {
            let err = await bridge.resetCupCount(expected: expected)
            guard ownsLiveBridge(bridge) else { return nil }
            await refreshLiveSnapshot()
            return err.map(localizedBridgeError)
        }
        return strings("task_shell_machine_unavailable")
    }

    // MARK: - User-Facing Error & Stop Reason Localization

    func localizedMockRuntimeError(_ error: MockRuntimeError) -> String {
        switch error {
        case .shotRunning:
            return strings("extraction_nav_locked_toast")
        case .sleeping:
            return strings("task_shell_machine_asleep")
        case .preheating:
            return strings.bi("正在预热中，请先取消预热或等待完成。", "Preheating in progress; cancel or wait first.")
        case .notStudioMode:
            return strings.bi("需开启 Studio 模式才能预热。", "Enable Studio mode before preheating.")
        case .preheatRange:
            return strings.bi("预热温度需在 75–105°C 之间。", "Preheat temperature must be 75–105°C.")
        case .targetReached:
            return strings.bi("当前锅炉已达目标温度。", "Boiler is already at target temperature.")
        case .noPreheat:
            return strings.bi("当前未在进行预热。", "No active preheat to cancel.")
        case .standbyTemperatureChanged, .standbyDelayChanged, .scheduleChanged, .cupsChanged:
            return strings.bi("机器状态已更新，请核对后再试。", "Machine state updated; please review and try again.")
        case .singleDayOnly:
            return strings.bi("请先选择需要修改的星期。", "Select a day to update first.")
        case .invalidSlot:
            return strings.bi("当前曲线暂不支持直接启动。", "Selected curve cannot be started directly.")
        }
    }

    func localizedStopReason(_ reason: StopReason) -> String {
        switch reason {
        case .targetWeight:
            return BrewFeedbackCompletion.stopReasonLabel(.targetWeight, language: language)
        case .stageComplete:
            return BrewFeedbackCompletion.stopReasonLabel(.stageComplete, language: language)
        case .scaleUnavailable:
            return strings.bi("电子秤连接中断", "Scale disconnected")
        case .tareUnconfirmed:
            return strings.bi("电子秤去皮未确认", "Scale tare unconfirmed")
        case .startConditionsChanged:
            return strings.bi("启动条件已变化", "Start conditions changed")
        case .manual:
            return strings("extraction_stop_manual")
        }
    }

    func localizedStopReasonText(_ raw: String?, fallback: String? = nil) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return fallback ?? strings("history_status_ended")
        }
        if let known = StopReason(rawValue: trimmed) {
            return localizedStopReason(known)
        }
        switch trimmed.lowercased() {
        case "manual":
            return strings("extraction_stop_manual")
        case "alarm":
            return strings("extraction_start_blocked_alarm")
        case "completed", "ended", "ended_observed":
            return strings("history_status_ended")
        case "disconnected":
            return strings.bi("连接已断开", "Disconnected")
        case "aborted before start":
            return strings.bi("启动前已中止", "Aborted before start")
        default:
            return localizedBridgeError(trimmed)
        }
    }

    func localizedBridgeError(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if let range = trimmed.range(of: " / ") {
            let zhPart = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let enPart = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !zhPart.isEmpty && !enPart.isEmpty {
                return language == .chinese ? zhPart : enPart
            }
        }
        switch trimmed {
        case "Bridge shut down":
            return strings("task_shell_machine_unavailable")
        case "Coffee machine not ready":
            return strings.bi("咖啡机尚未就绪", "Coffee machine is not ready")
        case "Physical lever extraction is active":
            return strings.bi("左拨杆正在手动萃取中", "Left-lever brew is active")
        case "No active preheat to cancel":
            return strings.bi("当前未在进行预热", "No active preheat to cancel")
        case "Unresolved shot blocks sleep", "Unresolved write blocks sleep":
            return strings("island_unknown_pop_title")
        case "Active extraction blocks sleep":
            return strings("extraction_nav_locked_toast")
        case "Preheat active blocks sleep", "Preheat state blocks sleep":
            return strings.bi("正在预热中，请先取消预热", "Preheating in progress; cancel preheat first")
        case "Sleep command already pending":
            return strings("home_sleep_writing_suffix").trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
        case "Previous write is awaiting readback; please wait":
            return strings.bi("上一条设置正在等待确认，请稍候", "Previous change is awaiting confirmation; please wait")
        case "Operation still in progress; wait for completion or timeout":
            return strings.bi("操作仍在进行中，请稍候", "Operation still in progress; please wait")
        case "No unconfirmed outcome to clear":
            return strings.bi("当前没有待清除的提醒", "No unconfirmed alert to clear")
        default:
            return trimmed
        }
    }

    // MARK: - Diagnostics Storage & ZIP Export

    func refreshDiagnosticsStorage() async {
        guard let traceStore else {
            diagnosticsStorageBytes = 0
            diagnosticsStorageFiles = 0
            return
        }
        let exitReasonStore = cachedOrMakeExitReasonStore(for: runtimeMode, sandbox: sandbox)
        let exitSummary = await exitReasonStore.storageSummary()
        let crashFiles = await crashReportStore?.listCrashFiles().count ?? 0
        let crashBytes = await crashReportStore?.storageBytes() ?? 0
        if let info = try? await traceStore.storageInfo() {
            diagnosticsStorageBytes = info.bytes + crashBytes + exitSummary.bytes
            diagnosticsStorageFiles = info.files + crashFiles + exitSummary.files
        } else {
            diagnosticsStorageBytes = crashBytes + exitSummary.bytes
            diagnosticsStorageFiles = crashFiles + exitSummary.files
        }
    }

    func clearDiagnosticsLogs() async {
        guard let traceStore else { return }
        let exitReasonStore = cachedOrMakeExitReasonStore(for: runtimeMode, sandbox: sandbox)
        _ = try? await traceStore.clear()
        _ = await crashReportStore?.clear()
        try? await exitReasonStore.clearAll()
        await refreshDiagnosticsStorage()
    }

    func exportDiagnosticsZip() async -> URL? {
        guard !isExportingDiagnostics,
              let traceStore,
              let crashStore = crashReportStore else {
            return nil
        }
        isExportingDiagnostics = true
        defer { isExportingDiagnostics = false }

        let exitReasonStore = cachedOrMakeExitReasonStore(for: runtimeMode, sandbox: sandbox)
        let exportsDir = sandbox.exportsDirectory
        let timestamp = Int64(Date().timeIntervalSince1970)
        let zipURL = exportsDir.appendingPathComponent("openhoyi-diagnostics-\(runtimeMode.rawValue)-\(timestamp).zip")
        do {
            let exitReasons = await exitReasonStore.allExitReasons()
            let exported = try await DiagnosticsExporter.exportZip(
                traceStore: traceStore,
                crashStore: crashStore,
                exitReasons: exitReasons,
                to: zipURL
            )
            lastExportedZipURL = exported
            await refreshDiagnosticsStorage()
            return exported
        } catch {
            statusBannerMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: - Scene Lifecycle & Idle Timer

    func handleForegroundStateChange(isActive: Bool) {
        appInForeground = isActive
        updateAppSceneActive(isActive)
        syncIdleTimer()
        handleCloudDriveSyncForegroundChange(isActive: isActive)
        handleLanFullSyncForegroundChange(isActive: isActive)
        if isActive && runtimeMode == .live {
            let now = Self.monotonicNowMs()
            coffeeAutoConnectPolicy.requestSoon(nowMs: now)
            scaleAutoConnectPolicy.requestSoon(nowMs: now)
            Task { [weak self] in
                await self?.evaluateAutoConnectIfEligible(reason: "foreground_active")
            }
        }
    }

    func syncIdleTimer() {
        #if canImport(UIKit)
        let shouldDisable = appInForeground && shouldDisableIdleTimer
        if UIApplication.shared.isIdleTimerDisabled != shouldDisable {
            UIApplication.shared.isIdleTimerDisabled = shouldDisable
        }
        #endif
    }

    // MARK: - Sandbox Activation

    private func activateSandbox(for mode: AppRuntimeMode) async {
        await teardownShotCameraForSandboxSwitch()
        resetBlindCuppingForSandboxSwitch()
        await teardownLanForSandboxSwitch()
        await teardownAiForSandboxSwitch()
        stopMockPolling()
        stopLivePolling()
        stopMockSequenceTask()
        stopMockHotSwitchTask()
        stopPendingDeletionCountdown()
        pendingCurveDeletionState.clear()
        await DomainEditorDraftTokens.shared.invalidateAll()

        // Strictly reset in-memory sandbox-scoped state & UI preferences before loading target sandbox
        // so stale preferences never leak across `.live` <-> `.mock` switches or on preference load errors.
        resetM2SnapshotsForSandboxSwitch()
        appearance = AppAppearance()
        fontSize = .medium
        language = .chinese
        strings = HoyiStrings.make(language: .chinese)
        navigationVisibility = NavigationVisibility()
        chartSeriesSelection = .default
        chartAdaptiveSmoothingEnabled = FixedChartAxes.defaultAdaptiveSmoothing
        selectedDestination = TaskNavigationModel.fallbackDestination(
            from: selectedDestination,
            visibility: navigationVisibility
        )
        liveSnapshotEpoch &+= 1
        lastAppliedBridgeMessageSeq = 0
        pendingCoffeePasswordToPersist = nil
        coffeeAuthFailureAddress = nil
        coffeeLastFailure = nil
        activeShotObservedRunning = false
        emergencyStopRequestedDuringStart = false
        activeCurveId = nil
        quickSlotCurveIds = [:]
        keepScreenAwakeEnabled = true
        selectedHistoryId = nil
        historyEntries = []
        emptySampleHistoryIds = []
        hideEmptySampleHistory = false
        lastExportedZipURL = nil
        diagnosticsStorageBytes = 0
        diagnosticsStorageFiles = 0
        discoveredDevices = []
        isScanningBLE = false
        bleScanMessage = nil
        scaleTareStatusKey = "home_tare_idle"
        lastStopReasonText = nil
        statusBannerMessage = nil
        savedCoffeePasswordAddresses = []
        rememberedDevices = RememberedDevicePreferences()
        coffeeAutoConnectPolicy = AutoConnectRolePolicy()
        scaleAutoConnectPolicy = AutoConnectRolePolicy()
        coffeeAutoConnectPausedRemainingSec = nil
        scaleAutoConnectPausedRemainingSec = nil
        lastDrainedExtractionSampleSeq = 0
        effectiveBrewTargetC = nil
        effectiveSteamTargetC = nil
        latestReadbackGapAtMs = nil
        pendingIdleFreshStartActive = false
        coffeeDeviceAddress = nil
        scaleDeviceAddress = nil
        latestCoffeeFrame = nil
        latestCoffeeAtMs = nil
        latestSettings = nil
        latestSettingsAtMs = nil
        latestSleepSchedule = nil
        latestAlarmBits = nil
        latestAlarmAtMs = nil
        latestScaleObservation = nil
        latestScaleCapabilities = nil
        latestScaleProtocolId = nil
        latestScaleBatteryPercent = nil
        coffeeState = .disconnected
        scaleState = .disconnected
        shotState = .idle
        brewPreparationState = .idle
        preheatTargetC = nil
        preheatCurveName = nil
        correctedTempHundredthsC = nil
        sleepRaw = nil
        resetTransientFaultState()

        let nextSandbox = Self.makeSandbox(mode: mode, baseDirectory: baseDirectoryOverride)
        do {
            try nextSandbox.prepareDirectories()
        } catch {
            statusBannerMessage = error.localizedDescription
        }
        sandbox = nextSandbox
        preferencesStore = PreferencesStore(sandbox: nextSandbox)
        credentialVault = nextSandbox.makeCredentialVault()
        shotHistoryStore = try? ShotHistoryStore(sandbox: nextSandbox)
        await instantiateM2Stores(sandbox: nextSandbox)

        traceStore = cachedOrMakeTraceStore(for: mode, sandbox: nextSandbox)
        crashReportStore = cachedOrMakeCrashStore(for: mode, sandbox: nextSandbox)

        await reloadPreferences()
        await reloadM2PreferencesAndSnapshots()
        guard runtimeMode == mode else { return }

        if activeCurveId == nil {
            activeCurveId = factoryCurveCatalog?.curves.first?.id
        }
        await bootstrapShotCameraForCurrentSandbox()
        guard runtimeMode == mode else { return }
        await bootstrapBlindCuppingForCurrentSandbox()
        guard runtimeMode == mode else { return }
        await refreshHistory()
        await refreshDiagnosticsStorage()
        await bootstrapAiForCurrentSandbox()
        guard runtimeMode == mode else { return }

        if mode == .mock {
            let mock = MockDeviceRuntime(
                clock: { Self.monotonicNowMs() },
                noticeMessage: "MOCK"
            )
            mockRuntime = mock
            coffeeDeviceAddress = "MOCK-HOYI-001"
            scaleDeviceAddress = "MOCK-SCALE-001"
            latestScaleProtocolId = "mock-scale"
            mockReadOnlyScaleMode = false
            await refreshMockSnapshot()
            guard ownsMockRuntime(mock) else { return }
            startMockPolling()
        } else {
            mockRuntime = nil
            mockSnapshot = nil
            let allowedFrames = factoryCurveCatalog?.wireProof.allowedFrames() ?? []
            do {
                let existingCoordinator = bluetoothCoordinator
                let bridge = try await LiveRuntimeBridge(
                    recoveryDirectory: nextSandbox.recoveryDirectory,
                    traceStore: traceStore,
                    allowedStartFrames: allowedFrames,
                    coordinator: existingCoordinator,
                    clock: { Self.monotonicNowMs() }
                )
                guard runtimeMode == .live else {
                    do {
                        try await bridge.shutdown()
                    } catch {
                        statusBannerMessage = error.localizedDescription
                    }
                    return
                }
                liveBridge = bridge
                bluetoothCoordinator = bridge.coordinator
                await bridge.startInternalTicker(intervalMs: 100)
                await bridge.coordinator.setBluetoothStateObserver { [weak self] state in
                    guard state == .poweredOn else { return }
                    Task { @MainActor [weak self] in
                        await self?.evaluateAutoConnectIfEligible(reason: "bluetooth_powered_on")
                    }
                }
                await refreshLiveSnapshot()
                guard ownsLiveBridge(bridge) else { return }
                startLivePolling()
                await evaluateAutoConnectIfEligible(reason: "sandbox_activated")
            } catch {
                statusBannerMessage = error.localizedDescription
            }
        }
        await bootstrapLanForCurrentSandbox()
        guard runtimeMode == mode else { return }
        await attachShotCameraServerDelegateIfAvailable()
        guard runtimeMode == mode else { return }
        syncIslandState()
        syncIdleTimer()
    }

    private func reloadPreferences() async {
        if let loadedAppearance = try? await preferencesStore.readAppearance() {
            appearance = loadedAppearance
        }
        if let loadedFontSize = try? await preferencesStore.readFontSize() {
            fontSize = loadedFontSize
        }
        if let loadedLanguage = try? await preferencesStore.readLanguage() {
            language = loadedLanguage
            strings = HoyiStrings.make(language: loadedLanguage)
        }
        if let loadedVisibility = try? await preferencesStore.readNavigationVisibility() {
            navigationVisibility = loadedVisibility
            selectedDestination = TaskNavigationModel.fallbackDestination(
                from: selectedDestination,
                visibility: loadedVisibility
            )
        }
        if let presets = try? await preferencesStore.readEntries(group: Self.presetsGroup) {
            var rawBindings: [Int: String] = [:]
            var resolvedBare: [Int: String] = [:]
            for slot in PresetSlots.persistedSlots {
                if case .string(let stored) = presets["slot_\(slot)"] {
                    rawBindings[slot] = stored
                    if let library = curveLibrary,
                       let curveId = try? await PresetSlots.curveId(slot: slot, raw: stored, library: library),
                       curveId != PresetSlots.empty {
                        resolvedBare[slot] = curveId
                    } else if let bare = try? PresetSlots.curveId(slot: slot, raw: stored),
                              bare != PresetSlots.empty {
                        resolvedBare[slot] = bare
                    }
                }
            }
            quickSlotBindings = rawBindings
            quickSlotCurveIds = resolvedBare
        }
        if let idleEntries = try? await preferencesStore.readEntries(group: Self.idleTimerGroupName),
           case .bool(let enabled) = idleEntries["enabled"] {
            keepScreenAwakeEnabled = enabled
        }
        if let chartSeriesEntries = try? await preferencesStore.readEntries(group: .chartSeries) {
            let visibleSet: Set<LiveChartMetric>
            if case .stringSet(let rawNames) = chartSeriesEntries[ChartSeriesSelection.visibleKey] {
                visibleSet = ChartSeriesSelection.decode(rawNames)
            } else {
                visibleSet = ChartSeriesSelection.defaults
            }
            let leverVisible: Bool
            if case .bool(let flag) = chartSeriesEntries[ChartSeriesSelection.leverVisibleKey] {
                leverVisible = flag
            } else {
                leverVisible = ChartSeriesSelection.leverDefaultVisible
            }
            chartSeriesSelection = ChartSeriesSelection.State(
                visible: visibleSet,
                leverOpeningVisible: leverVisible
            )
        } else {
            chartSeriesSelection = .default
        }
        if let adaptiveSmoothing = try? await preferencesStore.readChartAdaptiveSmoothing() {
            chartAdaptiveSmoothingEnabled = adaptiveSmoothing
        } else {
            chartAdaptiveSmoothingEnabled = FixedChartAxes.defaultAdaptiveSmoothing
        }
        await loadGhostPreferences()
        if let loadedDevices = try? await preferencesStore.readRememberedDevices() {
            rememberedDevices = loadedDevices
            refreshSavedPasswordPresence(for: loadedDevices.coffeeAddress)
        } else {
            rememberedDevices = RememberedDevicePreferences()
        }
    }

    private func resetTransientFaultState() {
        injectedUnknownActive = false
        controlUnresponsive = false
        startUnresponsive = false
        reconnectedNotice = false
        unknownWriteKind = nil
        unknownWriteDetail = nil
        rawMachineWriteRecoveryKind = nil
        canDismissUnconfirmedWriteReminder = false
        hasRawUnconfirmedMachineWriteForRemoteControl = false
        manualShotActive = false
        rightLeverAutoActive = false
        latestLeverOpeningPercent = nil
        mockManualLeverActive = false
        mockPassiveShotDetector = PassiveShotDetector()
        liveShotRecoveryPending = false
        tareState = .idle
        machineWriteBusy = false
        canResyncUnknownWrite = false
        activeShotId = nil
        activeShotIsPassive = false
        activeShotPassiveRightLever = false
        activeShotStartWallMs = nil
        activeShotStartMonotonicMs = nil
        activeShotElapsedMs = 0
        activeShotObservedRunning = false
        liveShotPoints.removeAll()
        pendingAdvancedStageMarkers = nil
        activeHotSwitchStatus = nil
        advancedScaleDisconnectAlertActive = false
        beverageWeightEstimator.reset()
        resetBoilerStability()
        resetPreheatEtaSessionState()
        pendingQuickReviewShotId = nil
        mockReadOnlyScaleMode = false
        islandController.reset()
        islandState = ExtractionIslandController.State(items: [], collapsed: false, popoverOpen: false)
    }

    private func startMockPolling() {
        stopMockPolling()
        let uiTestQuietIdle = HoyiMotion.isDisabledForUITests
        mockPollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let idleQuiet = uiTestQuietIdle && !self.isMockActivelySimulating
                self.mockPollingIdleMode = idleQuiet
                let intervalMs: Int = idleQuiet ? 5_000 : 250
                try? await Task.sleep(for: .milliseconds(intervalMs))
                guard !Task.isCancelled else { break }
                await self.refreshMockSnapshot()
            }
        }
    }

    private func stopMockPolling() {
        mockPollingTask?.cancel()
        mockPollingTask = nil
        mockPollingIdleMode = false
    }

    private func startLivePolling() {
        stopLivePolling()
        guard let bridge = liveBridge else { return }
        // Reactive push consumer: reflects every BLE frame/readback immediately without 250ms polling lag.
        liveNotificationTask = Task { [weak self, bridge] in
            let stream = await bridge.stateNotifications()
            for await _ in stream {
                guard !Task.isCancelled, let self else { break }
                await self.refreshLiveSnapshot(triggerTick: false)
            }
        }
        // Lightweight 500ms heartbeat keeps freshness timestamps, pause countdowns & backoff schedules moving.
        livePollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { break }
                await self.refreshLiveSnapshot(triggerTick: true)
            }
        }
    }

    private func stopLivePolling() {
        liveNotificationTask?.cancel()
        liveNotificationTask = nil
        livePollingTask?.cancel()
        livePollingTask = nil
    }

    private func ownsMockRuntime(_ mock: MockDeviceRuntime) -> Bool {
        !Task.isCancelled && runtimeMode == .mock && mockRuntime === mock
    }

    private func ownsLiveBridge(_ bridge: LiveRuntimeBridge) -> Bool {
        !Task.isCancelled && runtimeMode == .live && liveBridge === bridge
    }

    private func cachedOrMakeTraceStore(for mode: AppRuntimeMode, sandbox: StorageSandbox) -> TraceStore {
        if let existing = cachedTraceStores[mode] {
            return existing
        }
        let store = TraceStore(
            directory: sandbox.tracesDirectory,
            appInfo: Self.makeTraceAppInfo(mode: mode)
        )
        cachedTraceStores[mode] = store
        return store
    }

    private func cachedOrMakeCrashStore(for mode: AppRuntimeMode, sandbox: StorageSandbox) -> CrashReportStore {
        if let existing = cachedCrashStores[mode] {
            return existing
        }
        let store = CrashReportStore(directory: sandbox.crashesDirectory)
        cachedCrashStores[mode] = store
        return store
    }

    private func cachedOrMakeExitReasonStore(for mode: AppRuntimeMode, sandbox: StorageSandbox) -> ExitReasonStore {
        if let existing = cachedExitReasonStores[mode] {
            return existing
        }
        let store = ExitReasonStore(directory: sandbox.crashesDirectory)
        cachedExitReasonStores[mode] = store
        return store
    }

    private func refreshLiveSnapshot(triggerTick: Bool = true) async {
        guard let bridge = liveBridge else { return }
        let epoch = liveSnapshotEpoch
        let snap = triggerTick ? await bridge.tick() : await bridge.snapshot()
        guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }

        let previousCoffeeState = coffeeState
        let previousScaleState = scaleState
        let previousCoffeeAddress = coffeeDeviceAddress
        let wasManualShotActive = manualShotActive
        let wasRightLeverAuto = rightLeverAutoActive
        lastObservedMonotonicMs = snap.nowMs
        coffeeState = snap.coffeeState
        coffeeDeviceAddress = snap.coffeeAddress
        coffeeLastFailure = snap.coffeeLastFailure
        if snap.coffeeAddress != previousCoffeeAddress {
            refreshSavedPasswordPresence(for: snap.coffeeAddress)
        }
        scaleState = snap.scaleState
        scaleDeviceAddress = snap.scaleAddress
        latestScaleProtocolId = snap.scaleProtocolId
        latestScaleCapabilities = snap.scaleCapabilities
        latestScaleObservation = snap.scaleObservation
        latestScaleBatteryPercent = snap.scaleObservation?.batteryPercent
        latestCoffeeFrame = snap.coffeeFrame
        latestCoffeeAtMs = snap.coffeeAtMs
        latestAlarmBits = snap.alarmBits
        latestAlarmAtMs = snap.alarmAtMs
        latestSettings = snap.settings
        latestSettingsAtMs = snap.settingsAtMs
        latestSleepSchedule = snap.sleepSchedule
        sleepRaw = snap.sleepRaw
        correctedTempHundredthsC = snap.correctedTempHundredthsC
        brewPreparationState = snap.brewPreparationState
        preheatTargetC = snap.preheatTargetC
        controlUnresponsive = snap.downlinkUnresponsive
        startUnresponsive = snap.startUnresponsive
        reconnectedNotice = snap.reconnectedNotice
        liveShotRecoveryPending = snap.shotRecoveryUnknown
        tareState = snap.tareStatus
        machineWriteBusy = snap.machineWritePendingBusy
        canResyncUnknownWrite = snap.canResyncUnknownWrite
        effectiveBrewTargetC = snap.effectiveBrewTargetC ?? snap.settings?.brewTemperatureC
        effectiveSteamTargetC = snap.effectiveSteamTargetC ?? snap.settings?.steamTemperatureC
        latestReadbackGapAtMs = snap.settingsReadbackGapAtMs
        pendingIdleFreshStartActive = snap.pendingIdleFreshStartActive
        activeSequenceStatus = snap.sequenceStatus
        activeSequenceTerminalReason = snap.sequenceTerminalReason
        activeHotSwitchStatus = snap.hotSwitchStatus
        if snap.hotSwitchStatus?.abortedByScaleDisconnect == true {
            advancedScaleDisconnectAlertActive = true
        }
        clearAdvancedScaleDisconnectAlertIfScaleReady()
        manualShotActive = snap.manualShotActive
        rightLeverAutoActive = snap.rightLeverAutoActive
        canDismissUnconfirmedWriteReminder = snap.canDismissUnconfirmedWriteReminder
        latestLeverOpeningPercent = snap.latestLeverOpeningPercent
        hasRawUnconfirmedMachineWriteForRemoteControl = snap.hasRawUnconfirmedMachineWriteForRemoteControl
        rawMachineWriteRecoveryKind = snap.unknownWriteKind

        // Passive physical-lever shot start transition (live BLE PassiveShotDetector).
        if !wasManualShotActive && snap.manualShotActive && !activeShotIsPassive && activeShotId == nil && !isShotActiveOrUnsettled {
            await beginPassiveShotIfNeeded(
                rightLeverAuto: snap.rightLeverAutoActive,
                startMonoMs: snap.nowMs,
                startWallMs: Self.wallNowMs()
            )
            guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }
        } else if activeShotIsPassive && snap.manualShotActive && snap.rightLeverAutoActive != activeShotPassiveRightLever {
            activeShotPassiveRightLever = snap.rightLeverAutoActive
        }

        // Remember connected coffee machine & scale locally (outside backup ZIPs; passwords remain in Keychain).
        var rememberedChanged = false
        let coffeeFailureDecision: CoffeeAutoConnectFailureDecision? = snap.coffeeState == .failed
            ? CoffeeAutoConnectFailurePolicy.evaluate(
                failure: snap.coffeeLastFailure,
                hasPendingNewPassword: pendingCoffeePasswordToPersist != nil
            )
            : nil
        if snap.coffeeState == .ready, let addr = snap.coffeeAddress {
            if previousCoffeeState != .ready {
                coffeeAutoConnectPolicy.recordConnected()
                scaleAutoConnectPolicy.requestSoon(nowMs: snap.nowMs)
            }
            if rememberedDevices.coffeeAddress?.caseInsensitiveCompare(addr) != .orderedSame {
                rememberedDevices.coffeeAddress = addr
                rememberedChanged = true
            }
            if let discovered = discoveredName(for: addr), rememberedDevices.coffeeName != discovered {
                rememberedDevices.coffeeName = discovered
                rememberedChanged = true
            }
        } else if snap.coffeeState == .failed && previousCoffeeState != .failed {
            if coffeeFailureDecision?.retryKind == .connectTimeout {
                coffeeAutoConnectPolicy.recordConnectTimeout(nowMs: snap.nowMs)
            } else {
                coffeeAutoConnectPolicy.recordFailure(nowMs: snap.nowMs)
            }
        }

        if snap.scaleState == .ready, let addr = snap.scaleAddress, let proto = snap.scaleProtocolId {
            if previousScaleState != .ready {
                scaleAutoConnectPolicy.recordConnected()
                coffeeAutoConnectPolicy.requestSoon(nowMs: snap.nowMs)
            }
            if rememberedDevices.scaleAddress?.caseInsensitiveCompare(addr) != .orderedSame
                || rememberedDevices.scaleProtocolId != proto {
                rememberedDevices.scaleAddress = addr
                rememberedDevices.scaleProtocolId = proto
                rememberedChanged = true
            }
            if let discovered = discoveredName(for: addr), rememberedDevices.scaleName != discovered {
                rememberedDevices.scaleName = discovered
                rememberedChanged = true
            }
        } else if snap.scaleState == .failed && previousScaleState != .failed {
            if previousScaleState == .connecting {
                scaleAutoConnectPolicy.recordConnectTimeout(nowMs: snap.nowMs)
            } else {
                scaleAutoConnectPolicy.recordFailure(nowMs: snap.nowMs)
            }
        }

        if rememberedChanged {
            await persistRememberedDevices()
            guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }
        }

        let wasCoffeePaused = coffeeAutoConnectPausedRemainingSec != nil
        let wasScalePaused = scaleAutoConnectPausedRemainingSec != nil
        updateAutoConnectPauseDisplays(nowMs: snap.nowMs)
        let pauseJustExpired = (wasCoffeePaused && coffeeAutoConnectPausedRemainingSec == nil)
            || (wasScalePaused && scaleAutoConnectPausedRemainingSec == nil)
        if pauseJustExpired || triggerTick {
            Task { [weak self] in
                await self?.evaluateAutoConnectIfEligible(reason: pauseJustExpired ? "pause_expired" : "heartbeat")
            }
        }

        // Persist newly entered coffee password ONLY once `.ready` confirms BLE connect & 0x05 auth succeeded.
        if snap.coffeeState == .ready {
            coffeeAuthFailureAddress = nil
            if let pending = pendingCoffeePasswordToPersist,
               let addr = snap.coffeeAddress?.lowercased(),
               pending.address == addr {
                pendingCoffeePasswordToPersist = nil
                if !saveCoffeePassword(pending.password, for: addr) {
                    statusBannerMessage = strings.bi(
                        "已连接咖啡机，但未能保存密码，下次需重新输入。",
                        "Connected, but couldn't save the password. You'll need to enter it next time."
                    )
                }
            }
        } else if snap.coffeeState == .failed {
            let failedAddr = snap.coffeeAddress ?? pendingCoffeePasswordToPersist?.address ?? previousCoffeeAddress
            pendingCoffeePasswordToPersist = nil
            if coffeeFailureDecision?.blocksAutoConnectForAuth == true, let failedAddr {
                coffeeAuthFailureAddress = failedAddr
            }
        }

        if snap.preheatRecoveryUnknown {
            unknownWriteKind = .preheat
        } else if let kind = snap.unknownWriteKind {
            switch kind {
            case .brewWait: unknownWriteKind = .preheat
            case .sleepNow, .sleepSchedule: unknownWriteKind = .sleep
            case .setting, .cupReset: unknownWriteKind = .setting
            case .unknown: unknownWriteKind = .generic
            }
        } else {
            unknownWriteKind = nil
        }

        switch snap.tareStatus {
        case .idle:
            scaleTareStatusKey = isReadOnlySoftwareTareScale ? "scale_tare_software_hint" : "home_tare_idle"
        case .writing: scaleTareStatusKey = "home_tare_writing"
        case .waitingZero: scaleTareStatusKey = "home_tare_waiting"
        case .confirmed: scaleTareStatusKey = "home_tare_confirmed"
        case .failed, .unknown: scaleTareStatusKey = "home_tare_unknown"
        }

        // Drain full-resolution 10Hz 0x80 extraction samples captured directly on @HoyiSessionActor.
        if activeSequenceStatus == nil && snap.latestExtractionSampleSeq > lastDrainedExtractionSampleSeq {
            let drained = await bridge.drainExtractionSamples(afterSeq: lastDrainedExtractionSampleSeq)
            guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }
            for sample in drained {
                lastDrainedExtractionSampleSeq = max(lastDrainedExtractionSampleSeq, sample.seq)
                appendLiveShotPointIfNeeded(
                    ext: sample.frame,
                    observation: sample.scaleObservation,
                    scaleReady: sample.scaleReady,
                    scaleEpoch: sample.scaleEpoch,
                    confirmedBeverageHundredthsGram: sample.confirmedBeverageHundredthsGram,
                    nowMonoMs: sample.receivedAtMs,
                    compensationTenths: sample.brewCompensationTenthsC
                )
                if let fbId = activeFeedbackShotId {
                    brewFeedbackTracker.observe(shotId: fbId, frame: sample.frame, atElapsedMs: activeShotElapsedMs)
                }
            }
        } else if let frame = snap.coffeeFrame {
            switch frame {
            case .extraction(let ext):
                appendLiveShotPointIfNeeded(
                    ext: ext,
                    observation: snap.scaleObservation,
                    scaleReady: snap.scaleState == .ready,
                    scaleEpoch: snap.scaleEpoch,
                    confirmedBeverageHundredthsGram: snap.confirmedBeverageHundredthsGram,
                    nowMonoMs: snap.nowMs,
                    compensationTenths: snap.settings?.brewCompensationTenthsC ?? 0
                )
                if let fbId = activeFeedbackShotId {
                    brewFeedbackTracker.observe(shotId: fbId, frame: ext, atElapsedMs: activeShotElapsedMs)
                }
            case .idle(let idle):
                if snap.shotState == .endedObserved, let fbId = activeFeedbackShotId, let atMs = snap.coffeeAtMs {
                    brewFeedbackTracker.observeEndCupCount(shotId: fbId, cupCount: idle.cupCount, atMs: atMs, nowMs: snap.nowMs)
                }
            default:
                break
            }
        }
        if let frame = snap.coffeeFrame,
           case .idle(let idle) = frame,
           snap.shotState == .endedObserved,
           let fbId = activeFeedbackShotId,
           let atMs = snap.coffeeAtMs {
            brewFeedbackTracker.observeEndCupCount(shotId: fbId, cupCount: idle.cupCount, atMs: atMs, nowMs: snap.nowMs)
        }

        // Passive physical-lever shot completion transition (after draining final buffered 0x80 frames).
        if wasManualShotActive && !snap.manualShotActive && activeShotIsPassive {
            let passiveStatus: ShotStatus = (snap.coffeeState == .ready) ? .ended : .unknown
            let passiveReason: String = (passiveStatus == .ended)
                ? (wasRightLeverAuto ? "右拨杆自动萃取" : "手动停止")
                : strings("history_unknown_warning")
            lastStopReasonText = passiveReason
            await finalizeActiveShotIfNeeded(status: passiveStatus, reason: passiveReason)
            guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }
        }

        let previousShot = shotState
        shotState = snap.shotState
        if !activeShotIsPassive && snap.shotState == .running && activeShotId != nil && !activeShotObservedRunning {
            if let history = shotHistoryStore {
                if (try? await history.observeRunning()) != nil {
                    activeShotObservedRunning = true
                }
                guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }
            } else {
                activeShotObservedRunning = true
            }
        }
        if !activeShotIsPassive && previousShot != .endedObserved && snap.shotState == .endedObserved && activeShotId != nil {
            let builtMarkers = await bridge.buildActiveHotSwitchStageMarkers(points: liveShotPoints.map(\.elapsedMs))
            guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }
            pendingAdvancedStageMarkers = builtMarkers.map {
                ShotStageMarker(stageNumber: $0.stageNumber, elapsedMs: $0.elapsedMs, summary: $0.summary)
            }
            let rawReason = snap.sequenceTerminalReason ?? snap.lastStopReason?.rawValue
            let displayReason = localizedStopReasonText(rawReason)
            let persistedReason: String? = (rawReason.flatMap(StopReason.init(rawValue:)) != nil)
                ? rawReason
                : displayReason
            lastStopReasonText = displayReason
            await finalizeActiveShotIfNeeded(
                status: .ended,
                reason: persistedReason,
                deferPostStopDripWeight: snap.isPostStopDripObserving
            )
            guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }
        } else if !activeShotIsPassive && previousShot != .outcomeUnknown && snap.shotState == .outcomeUnknown && activeShotId != nil {
            let builtMarkers = await bridge.buildActiveHotSwitchStageMarkers(points: liveShotPoints.map(\.elapsedMs))
            guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }
            pendingAdvancedStageMarkers = builtMarkers.map {
                ShotStageMarker(stageNumber: $0.stageNumber, elapsedMs: $0.elapsedMs, summary: $0.summary)
            }
            let displayReason = localizedStopReasonText(snap.sequenceTerminalReason, fallback: strings("history_unknown_warning"))
            lastStopReasonText = displayReason
            await finalizeActiveShotIfNeeded(status: .unknown, reason: displayReason)
            guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }
        } else if !activeShotIsPassive && snap.shotState == .idle && !snap.shotRecoveryUnknown && (activeShotId != nil || activeShotCurveId != nil || activeShotSequenceDoc != nil || activeFeedbackShotId != nil) {
            // Preflight tare/precondition abort (including before first poll) returned controller to .idle — abandon cleanly.
            let rawReason = snap.sequenceTerminalReason ?? snap.lastStopReason?.rawValue
            let reason = localizedStopReasonText(rawReason, fallback: strings.bi("启动前已中止", "Aborted before start"))
            lastStopReasonText = reason
            switch snap.lastStopReason {
            case .tareUnconfirmed:
                statusBannerMessage = strings.bi(
                    "启动前电子秤自动去皮未确认，已中止本次启动；请核对秤面归零后重试。",
                    "Pre-brew automatic scale tare was not confirmed; start aborted. Check scale zero and retry."
                )
            case .scaleUnavailable:
                statusBannerMessage = strings.bi(
                    "启动前电子秤断连或读数过期，已中止本次启动。",
                    "Scale disconnected or became stale before start; start aborted."
                )
            case .startConditionsChanged:
                statusBannerMessage = strings.bi(
                    "启动前咖啡机状态发生变化，已安全中止本次启动。",
                    "Machine conditions changed before start; start safely aborted."
                )
            default:
                break
            }
            let abandonedShotId = activeShotId
            let observedRunningBeforeAbort = activeShotObservedRunning
            activeShotId = nil
            activeShotCurveId = nil
            activeShotIsPassive = false
            activeShotPassiveRightLever = false
            activeShotSequenceDoc = nil
            activeFeedbackShotId = nil
            brewFeedbackTracker = BrewFeedbackTracker()
            beverageWeightEstimator.reset()
            activeShotStartWallMs = nil
            activeShotStartMonotonicMs = nil
            activeShotObservedRunning = false
            resetAcousticRadarTrackingState()
            if let shotId = abandonedShotId {
                notifyShotCameraAbortedBeforeStart(shotId: shotId)
                await cleanupAbandonedShotBeanClaim(shotId: shotId)
                guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }
            }
            if let history = shotHistoryStore, let shotId = abandonedShotId {
                if !observedRunningBeforeAbort {
                    try? await history.markNotStarted(id: shotId, reason: reason, atMs: Self.wallNowMs())
                } else {
                    try? await history.abandon(id: shotId, reason: reason, atMs: Self.wallNowMs())
                }
                guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }
                await refreshHistory()
                guard ownsLiveBridge(bridge), liveSnapshotEpoch == epoch else { return }
            }
        }

        if snap.lastMessageSeq > lastAppliedBridgeMessageSeq {
            lastAppliedBridgeMessageSeq = snap.lastMessageSeq
            if let msg = snap.lastMessage, !msg.isEmpty {
                statusBannerMessage = msg
            }
        }

        handleCompletedPostStopDripIfNeeded(
            observation: snap.completedPostStopDripObservation,
            resolution: snap.completedPostStopDripResolution,
            seq: snap.completedPostStopDripSeq
        )

        observeBoilerStability(
            frame: snap.coffeeFrame,
            settings: snap.settings,
            frameAtMs: snap.coffeeAtMs,
            nowMs: snap.nowMs,
            isExtracting: isShotActiveOrUnsettled || manualShotActive
        )
        observePreheatEta(
            frame: snap.coffeeFrame,
            settings: snap.settings,
            frameAtMs: snap.coffeeAtMs,
            nowMs: snap.nowMs,
            isExtracting: isShotActiveOrUnsettled || manualShotActive
        )
        observeScaleSampleForCupWakeIfArmed(
            observation: snap.scaleObservation,
            scaleReady: snap.scaleState == .ready,
            nowMs: snap.nowMs
        )
        forwardCurrentDeviceTelemetryToLanIfActive()
        syncIslandState()
        syncIdleTimer()
    }

    private static func scaleObservationContentEqual(_ lhs: ScaleObservation?, _ rhs: ScaleObservation?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (l?, r?):
            return l.hundredthsGram == r.hundredthsGram
                && l.hundredthsGramPerSecond == r.hundredthsGramPerSecond
                && l.batteryPercent == r.batteryPercent
                && l.unitVerified == r.unitVerified
                && l.raw == r.raw
                && l.secondaryHundredthsGram == r.secondaryHundredthsGram
                && l.evidence == r.evidence
        default:
            return false
        }
    }

    private func refreshMockSnapshot() async {
        guard let mock = mockRuntime else { return }
        let now = Self.monotonicNowMs()
        let snapshot = await mock.sample(now: now)
        let isPreheatActive = await mock.preheatActive
        let isSleeping = await mock.isSleeping
        let currentShotState = await mock.shotState
        let isMockLeverRunning = await mock.manualLeverActive
        guard ownsMockRuntime(mock) else { return }

        mockLastObservedMonotonicMs = now
        mockSnapshot = snapshot

        // Strict diff-before-assign on every `@Observable` property so idle Mock snapshots
        // emit zero SwiftUI invalidations and keep XCTest quiescence instantaneous.
        if coffeeState != snapshot.coffeeState { coffeeState = snapshot.coffeeState }
        if scaleState != snapshot.scaleState { scaleState = snapshot.scaleState }

        let coffeeFrameChanged = (latestCoffeeFrame != snapshot.coffee)
        if mockHotSwitchTask == nil && coffeeFrameChanged { latestCoffeeFrame = snapshot.coffee }
        if coffeeFrameChanged || ((latestCoffeeAtMs == nil) != (snapshot.coffeeAt == nil)) {
            latestCoffeeAtMs = snapshot.coffeeAt
        }

        let settingsChanged = (latestSettings != snapshot.settings)
        if settingsChanged { latestSettings = snapshot.settings }
        if settingsChanged || ((latestSettingsAtMs == nil) != (snapshot.settingsAt == nil)) {
            latestSettingsAtMs = snapshot.settingsAt
        }

        let nextBrewTarget = snapshot.settings?.brewTemperatureC
        if effectiveBrewTargetC != nextBrewTarget { effectiveBrewTargetC = nextBrewTarget }
        let nextSteamTarget = snapshot.settings?.steamTemperatureC
        if effectiveSteamTargetC != nextSteamTarget { effectiveSteamTargetC = nextSteamTarget }

        let nextSleepSchedule = WeeklySleepSchedule.fromReadback(
            first: snapshot.sleepFirst,
            second: snapshot.sleepSecond
        )
        if latestSleepSchedule != nextSleepSchedule { latestSleepSchedule = nextSleepSchedule }

        let alarmChanged = (latestAlarmBits != snapshot.alarmBits)
        if alarmChanged { latestAlarmBits = snapshot.alarmBits }
        if alarmChanged || ((latestAlarmAtMs == nil) != (snapshot.alarmAt == nil)) {
            latestAlarmAtMs = snapshot.alarmAt
        }

        if !Self.scaleObservationContentEqual(latestScaleObservation, snapshot.scaleObservation) {
            latestScaleObservation = snapshot.scaleObservation
        }
        let nextScaleBattery = snapshot.scaleObservation?.batteryPercent
        if latestScaleBatteryPercent != nextScaleBattery {
            latestScaleBatteryPercent = nextScaleBattery
        }

        let nextScaleCaps: ScaleCapabilities?
        if mockReadOnlyScaleMode {
            nextScaleCaps = ScaleCapabilities(
                weight: true,
                tare: false,
                deviceFlow: true,
                battery: snapshot.scaleObservation?.batteryPercent != nil,
                validatedWeightControl: false,
                protocolSupportedWeightControl: false,
                automaticTare: false,
                softwareTare: true,
                readOnlyTransport: true
            )
        } else {
            nextScaleCaps = snapshot.scaleCapabilities
        }
        if latestScaleCapabilities != nextScaleCaps {
            latestScaleCapabilities = nextScaleCaps
        }

        let nextSleepRaw = isSleeping ? 1 : 0
        if sleepRaw != nextSleepRaw { sleepRaw = nextSleepRaw }

        let compensationTenths = snapshot.settings?.brewCompensationTenthsC ?? 0
        if let frame = snapshot.coffee {
            _ = mockPassiveShotDetector.observe(
                frame,
                atMs: now,
                appShotInProgress: isShotActiveOrUnsettled
            )
            let rawHundredths: Int
            switch frame {
            case .extraction(let ext):
                rawHundredths = ext.brewTemperatureHundredthsC
                if mockManualLeverActive {
                    let nextOpening = ManualLeverOpening.extractPercent(ext)
                    if latestLeverOpeningPercent != nextOpening {
                        latestLeverOpeningPercent = nextOpening
                    }
                }
                if mockSequenceTask == nil && mockHotSwitchTask == nil {
                    appendLiveShotPointIfNeeded(
                        ext: ext,
                        observation: snapshot.scaleObservation,
                        scaleReady: snapshot.scaleState == .ready,
                        scaleEpoch: snapshot.scaleEpoch,
                        confirmedBeverageHundredthsGram: snapshot.confirmedBeverageHundredthsGram,
                        nowMonoMs: now,
                        compensationTenths: compensationTenths
                    )
                    if let fbId = activeFeedbackShotId {
                        brewFeedbackTracker.observe(shotId: fbId, frame: ext, atElapsedMs: activeShotElapsedMs)
                    }
                }
            case .idle(let idle):
                rawHundredths = idle.brewTemperatureHundredthsC
                if currentShotState == .endedObserved, let fbId = activeFeedbackShotId, let atMs = snapshot.coffeeAt {
                    brewFeedbackTracker.observeEndCupCount(shotId: fbId, cupCount: idle.cupCount, atMs: atMs, nowMs: now)
                }
            default:
                rawHundredths = correctedTempHundredthsC ?? 0
            }
            let nextCorrected = BrewPreparation.correctedTemperature(
                rawHundredthsC: rawHundredths,
                compensationTenthsC: compensationTenths
            )
            if correctedTempHundredthsC != nextCorrected {
                correctedTempHundredthsC = nextCorrected
            }
        }

        // Complete Mock 30s left-lever simulation when MockDeviceRuntime finishes naturally.
        if mockManualLeverActive && !isMockLeverRunning {
            mockManualLeverActive = false
            manualShotActive = false
            rightLeverAutoActive = false
            latestLeverOpeningPercent = nil
            mockPassiveShotDetector = PassiveShotDetector()
            lastStopReasonText = "手动停止"
            await finalizeActiveShotIfNeeded(status: .ended, reason: "手动停止")
            guard ownsMockRuntime(mock) else { return }
        }

        if !injectedUnknownActive && mockSequenceTask == nil && mockHotSwitchTask == nil && !activeShotIsPassive {
            let previousShot = shotState
            if shotState != currentShotState {
                shotState = currentShotState
            }
            if previousShot == .running && currentShotState == .endedObserved && activeShotId != nil {
                await finalizeActiveShotIfNeeded(status: .ended, reason: strings("history_status_ended"))
                guard ownsMockRuntime(mock) else { return }
            }
        }

        if isPreheatActive, let targetC = preheatTargetC {
            let nextPrep: BrewPreparation.State
            if let corrected = correctedTempHundredthsC,
               BrewPreparation.isAtTarget(correctedHundredthsC: corrected, targetC: targetC) {
                nextPrep = .ready
            } else {
                nextPrep = .waitingTemp
            }
            if brewPreparationState != nextPrep {
                brewPreparationState = nextPrep
            }
        } else if !isPreheatActive && brewPreparationState != .idle && !injectedUnknownActive {
            brewPreparationState = .idle
            if preheatTargetC != nil { preheatTargetC = nil }
            if preheatCurveName != nil { preheatCurveName = nil }
        }

        clearAdvancedScaleDisconnectAlertIfScaleReady()
        observeBoilerStability(
            frame: snapshot.coffee,
            settings: snapshot.settings,
            frameAtMs: snapshot.coffeeAt,
            nowMs: now,
            isExtracting: isShotActiveOrUnsettled || manualShotActive
        )
        observePreheatEta(
            frame: snapshot.coffee,
            settings: snapshot.settings,
            frameAtMs: snapshot.coffeeAt,
            nowMs: now,
            isExtracting: isShotActiveOrUnsettled || manualShotActive
        )
        observeScaleSampleForCupWakeIfArmed(
            observation: snapshot.scaleObservation,
            scaleReady: snapshot.scaleState == .ready,
            nowMs: now
        )
        forwardCurrentDeviceTelemetryToLanIfActive()
        syncIslandState()
        syncIdleTimer()

        // Wake quiet-idle UITest polling immediately at 250ms whenever Mock transitions into an active simulation.
        if mockPollingIdleMode && (isMockActivelySimulating || isPreheatActive || isMockLeverRunning) {
            startMockPolling()
        }
    }

    private func appendLiveShotPointIfNeeded(
        ext: ExtractionTelemetry,
        observation: ScaleObservation?,
        scaleReady: Bool,
        scaleEpoch: Int64,
        confirmedBeverageHundredthsGram: Int?,
        nowMonoMs: Int64,
        compensationTenths: Int
    ) {
        guard isShotActiveOrUnsettled || activeShotIsPassive || manualShotActive else { return }
        guard liveShotPoints.count < Self.maxLivePoints else { return }
        let start = activeShotStartMonotonicMs ?? nowMonoMs
        let rawElapsed = max(0, nowMonoMs - start)
        let lastElapsed = liveShotPoints.last?.elapsedMs ?? -1
        let elapsed = max(rawElapsed, lastElapsed + 1)
        activeShotElapsedMs = elapsed

        let leverOpening: Int? = (activeShotIsPassive && !activeShotPassiveRightLever)
            ? ManualLeverOpening.extractPercent(ext)
            : nil
        let isBrewing = ext.valveOpen && !ext.brewWait

        let freshWeight: Int? = {
            guard scaleReady,
                  let obs = observation,
                  ScaleReadingPolicy.isFresh(
                      hundredthsGram: obs.hundredthsGram,
                      atMs: obs.receivedAtMs,
                      nowMs: nowMonoMs
                  ) else {
                return nil
            }
            return obs.hundredthsGram
        }()
        let beverage = beverageWeightEstimator.observe(
            elapsedMs: elapsed,
            freshRaw: freshWeight,
            scaleEpoch: scaleEpoch,
            confirmedNet: confirmedBeverageHundredthsGram
        )

        let point = ShotPoint(
            elapsedMs: elapsed,
            pressureTenthsBar: ext.pressureTenthsBar,
            machineFlowTenthsMlPerSecond: ext.flowTenthsMlPerSecond,
            waterTenthsMl: ext.totalWaterTenthsMl,
            temperatureHundredthsC: ext.brewTemperatureHundredthsC,
            weightHundredthsGram: freshWeight,
            scaleFlowHundredths: freshWeight != nil ? observation?.hundredthsGramPerSecond : nil,
            brewing: isBrewing,
            statusBits: ext.statusBits,
            beverageHundredthsGram: beverage?.hundredthsGram,
            beverageSource: beverage?.source,
            beverageSegmentId: beverage?.segmentId,
            brewCompensationTenthsC: compensationTenths,
            leverOpeningPercent: leverOpening
        )
        liveShotPoints.append(point)
        observeAcousticRadarSample(point: point, nowMs: nowMonoMs, scaleConnected: scaleReady)
    }

    private static func makeSandbox(mode: AppRuntimeMode, baseDirectory: URL?) -> StorageSandbox {
        if let baseDirectory {
            return StorageSandbox(mode: mode, baseDirectory: baseDirectory)
        }
        if let appSupport = try? StorageSandbox.applicationSupport(mode: mode) {
            return appSupport
        }
        let fallbackBase = FileManager.default.temporaryDirectory
            .appendingPathComponent(StorageSandbox.appNamespace, isDirectory: true)
        return StorageSandbox(mode: mode, baseDirectory: fallbackBase)
    }

    private static func makeTraceAppInfo(mode: AppRuntimeMode) -> TraceAppInfo {
        let info = Bundle.main.infoDictionary
        let versionName = (info?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
        let buildString = (info?["CFBundleVersion"] as? String) ?? "1"
        let versionCode = Int64(buildString) ?? 1
        return TraceAppInfo(
            versionName: versionName,
            versionCode: max(0, versionCode),
            buildType: mode.rawValue
        )
    }

    private nonisolated static func monotonicNowMs() -> Int64 {
        Int64(ProcessInfo.processInfo.systemUptime * 1_000)
    }

    private nonisolated static func wallNowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1_000)
    }
}
