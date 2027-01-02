import Foundation
import HoyiData
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession

// MARK: - Domain Store Bundle & Configuration

/// Immutable bundle of sandbox-scoped domain store actors consumed by `LanEcosystemCoordinator`.
/// Re-supplied on backup restore so both BeanShelf and Open MCP immediately bind to freshly reloaded stores.
public struct LanDomainStores: Sendable {
    public let beanInventory: BeanInventoryStore
    public let beanMetadata: BeanMetadataStore
    public let beanPreparation: BeanPreparationStore
    public let defaultBeanPreference: DefaultBeanPreferenceStore?
    public let shotHistory: ShotHistoryStore
    public let brewJournal: BrewJournalStore
    public let shotReviews: ShotReviewAttemptsStore
    public let customCurves: CustomCurveStore
    public let curveSequences: CurveSequenceStore
    public let beanSyncLinks: BeanSyncLinkStore
    public let factoryCatalog: BundledFactoryCurveCatalog
    public let samplesProvider: @Sendable (String) async -> [ShotPoint]
    public let curveMetaProvider: @Sendable (String) async -> BeanShelfCurveMeta

    public init(
        beanInventory: BeanInventoryStore,
        beanMetadata: BeanMetadataStore,
        beanPreparation: BeanPreparationStore,
        shotHistory: ShotHistoryStore,
        brewJournal: BrewJournalStore,
        shotReviews: ShotReviewAttemptsStore,
        customCurves: CustomCurveStore,
        curveSequences: CurveSequenceStore,
        beanSyncLinks: BeanSyncLinkStore,
        factoryCatalog: BundledFactoryCurveCatalog,
        defaultBeanPreference: DefaultBeanPreferenceStore? = nil,
        samplesProvider: @escaping @Sendable (String) async -> [ShotPoint] = { _ in [] },
        curveMetaProvider: @escaping @Sendable (String) async -> BeanShelfCurveMeta = {
            BeanShelfCurveMeta.defaultResolve(curveId: $0)
        }
    ) {
        self.beanInventory = beanInventory
        self.beanMetadata = beanMetadata
        self.beanPreparation = beanPreparation
        self.defaultBeanPreference = defaultBeanPreference
        self.shotHistory = shotHistory
        self.brewJournal = brewJournal
        self.shotReviews = shotReviews
        self.customCurves = customCurves
        self.curveSequences = curveSequences
        self.beanSyncLinks = beanSyncLinks
        self.factoryCatalog = factoryCatalog
        self.samplesProvider = samplesProvider
        self.curveMetaProvider = curveMetaProvider
    }
}

/// Configuration for `LanEcosystemCoordinator`.
/// Production uses Bonjour + default Live/Mock ports (`19731/19733` vs `19732/19734`);
/// hermetic loopback tests set `enableBonjour: false`, `loopbackOnly: true`, and port `0`.
public struct LanEcosystemConfig: Sendable {
    public let sandbox: StorageSandbox
    public let preferencesStore: PreferencesStore
    public let credentialVault: any CredentialVault
    public let deviceClass: LanDeviceClass
    public let serverVersionName: String
    public let enableBonjour: Bool
    public let loopbackOnly: Bool
    public let preferredBeanShelfPort: UInt16?
    public let preferredOpenMcpPort: UInt16?
    public let preferredShotCameraPort: UInt16?
    public let enableAddressMonitor: Bool
    public let telemetryThrottleMs: Int64
    public let normalizerOfflineDebounceMs: Int64
    public let normalizerStaleTelemetryMs: Int64
    public let monotonicClockMs: @Sendable () -> Int64
    public let wallClockMs: @Sendable () -> Int64
    public let diagnostics: LanDiagnosticRecorder

    public init(
        sandbox: StorageSandbox,
        preferencesStore: PreferencesStore,
        credentialVault: any CredentialVault,
        deviceClass: LanDeviceClass = .iPad,
        serverVersionName: String = "1.0.0",
        enableBonjour: Bool = true,
        loopbackOnly: Bool = false,
        preferredBeanShelfPort: UInt16? = nil,
        preferredOpenMcpPort: UInt16? = nil,
        preferredShotCameraPort: UInt16? = nil,
        enableAddressMonitor: Bool = true,
        telemetryThrottleMs: Int64 = LanEcosystemCoordinator.telemetryThrottleIntervalMs,
        normalizerOfflineDebounceMs: Int64 = OpenMcpDeviceStateNormalizer.defaultOfflineDebounceMs,
        normalizerStaleTelemetryMs: Int64 = OpenMcpDeviceStateNormalizer.defaultStaleTelemetryMs,
        monotonicClockMs: @escaping @Sendable () -> Int64 = OpenMcpDeviceStateNormalizer.defaultMonotonicMs,
        wallClockMs: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs,
        diagnostics: LanDiagnosticRecorder = LanDiagnosticRecorder()
    ) {
        self.sandbox = sandbox
        self.preferencesStore = preferencesStore
        self.credentialVault = credentialVault
        self.deviceClass = deviceClass
        self.serverVersionName = serverVersionName
        self.enableBonjour = enableBonjour
        self.loopbackOnly = loopbackOnly
        self.preferredBeanShelfPort = preferredBeanShelfPort
        self.preferredOpenMcpPort = preferredOpenMcpPort
        self.preferredShotCameraPort = preferredShotCameraPort
        self.enableAddressMonitor = enableAddressMonitor
        self.telemetryThrottleMs = max(100, telemetryThrottleMs)
        self.normalizerOfflineDebounceMs = max(0, normalizerOfflineDebounceMs)
        self.normalizerStaleTelemetryMs = max(TelemetryFreshness.defaultMaxAgeMs, normalizerStaleTelemetryMs)
        self.monotonicClockMs = monotonicClockMs
        self.wallClockMs = wallClockMs
        self.diagnostics = diagnostics
    }
}

// MARK: - Consolidated Read-Only Snapshot (Zero Raw Secrets)

/// Consolidated flat snapshot published by `LanEcosystemCoordinator` to `AppLanCoordinator` and SwiftUI.
/// Strictly omits raw BeanShelf HMAC `authToken`s and raw Open MCP Bearer tokens.
public struct LanEcosystemSnapshot: Equatable, Sendable {
    public let mode: AppRuntimeMode
    public let wireIdentity: LanWireIdentity
    public let displayAlias: String?
    public let lanAddress: LANAddressSnapshot

    public let beanShelfEnabled: Bool
    public let beanShelfState: LanServerState
    public let beanShelfServerId: String
    public let beanShelfBoundPort: UInt16?
    public let beanShelfPin: BeanShelfActivePinInfo?
    public let beanShelfQrURI: String?
    public let pendingBeanShelfPairs: [BeanShelfPendingPairRequest]
    public let pairedBeanShelfPeers: [BeanShelfPairedPeerInfo]
    public let beanShelfLastSyncAtMs: Int64
    public let beanShelfLastSyncSummary: String
    public let beanShelfRecentLogs: [BeanShelfSyncLogEntry]

    public let openMcpEnabled: Bool
    public let openMcpState: LanServerState
    public let openMcpServerId: String
    public let openMcpBoundPort: UInt16?
    public let openMcpEndpointURL: String?
    public let openMcpPin: OpenMcpServerHost.ActivePinInfo?
    public let openMcpQrURI: String?
    public let pendingMcpPairs: [OpenMcpServerHost.PendingPairRequest]
    public let mcpClients: [OpenMcpClientStore.ClientRecord]
    public let pendingProposals: [OpenMcpProposalInbox.Entry]
    public let allProposals: [OpenMcpProposalInbox.Entry]
    public let auditEntries: [OpenMcpAuditLog.Entry]
    public let activeSseCount: Int
    public let activeMcpSessionCount: Int

    public let shotCameraEnabled: Bool
    public let shotCameraState: LanServerState
    public let shotCameraServerId: String
    public let shotCameraBoundPort: UInt16?
    public let shotCameraPin: ShotCameraActivePinInfo?
    public let shotCameraQrURI: String?
    public let pendingShotCameraPairs: [ShotCameraPendingPairRequest]
    public let pairedShotCameraPeers: [ShotCameraPairedPeerSummary]
    public let shotCameraCompanionActive: Bool

    public let hasInFlightWriteTransaction: Bool
    public let isAnyServiceRunning: Bool
    public let isWriteBarrierActive: Bool
    public let isBackupRestoreSuspended: Bool

    public var pendingAttentionCount: Int {
        pendingBeanShelfPairs.count + pendingMcpPairs.count + pendingProposals.count + pendingShotCameraPairs.count
    }

    public init(
        mode: AppRuntimeMode,
        wireIdentity: LanWireIdentity,
        displayAlias: String?,
        lanAddress: LANAddressSnapshot,
        beanShelfEnabled: Bool,
        beanShelfState: LanServerState,
        beanShelfServerId: String,
        beanShelfBoundPort: UInt16?,
        beanShelfPin: BeanShelfActivePinInfo?,
        beanShelfQrURI: String?,
        pendingBeanShelfPairs: [BeanShelfPendingPairRequest],
        pairedBeanShelfPeers: [BeanShelfPairedPeerInfo],
        beanShelfLastSyncAtMs: Int64,
        beanShelfLastSyncSummary: String,
        beanShelfRecentLogs: [BeanShelfSyncLogEntry],
        openMcpEnabled: Bool,
        openMcpState: LanServerState,
        openMcpServerId: String,
        openMcpBoundPort: UInt16?,
        openMcpEndpointURL: String?,
        openMcpPin: OpenMcpServerHost.ActivePinInfo?,
        openMcpQrURI: String?,
        pendingMcpPairs: [OpenMcpServerHost.PendingPairRequest],
        mcpClients: [OpenMcpClientStore.ClientRecord],
        pendingProposals: [OpenMcpProposalInbox.Entry],
        allProposals: [OpenMcpProposalInbox.Entry],
        auditEntries: [OpenMcpAuditLog.Entry],
        activeSseCount: Int,
        activeMcpSessionCount: Int,
        shotCameraEnabled: Bool = false,
        shotCameraState: LanServerState = .stopped,
        shotCameraServerId: String = "",
        shotCameraBoundPort: UInt16? = nil,
        shotCameraPin: ShotCameraActivePinInfo? = nil,
        shotCameraQrURI: String? = nil,
        pendingShotCameraPairs: [ShotCameraPendingPairRequest] = [],
        pairedShotCameraPeers: [ShotCameraPairedPeerSummary] = [],
        shotCameraCompanionActive: Bool = false,
        hasInFlightWriteTransaction: Bool,
        isAnyServiceRunning: Bool,
        isWriteBarrierActive: Bool,
        isBackupRestoreSuspended: Bool
    ) {
        self.mode = mode
        self.wireIdentity = wireIdentity
        self.displayAlias = displayAlias
        self.lanAddress = lanAddress
        self.beanShelfEnabled = beanShelfEnabled
        self.beanShelfState = beanShelfState
        self.beanShelfServerId = beanShelfServerId
        self.beanShelfBoundPort = beanShelfBoundPort
        self.beanShelfPin = beanShelfPin
        self.beanShelfQrURI = beanShelfQrURI
        self.pendingBeanShelfPairs = pendingBeanShelfPairs
        self.pairedBeanShelfPeers = pairedBeanShelfPeers
        self.beanShelfLastSyncAtMs = beanShelfLastSyncAtMs
        self.beanShelfLastSyncSummary = beanShelfLastSyncSummary
        self.beanShelfRecentLogs = beanShelfRecentLogs
        self.openMcpEnabled = openMcpEnabled
        self.openMcpState = openMcpState
        self.openMcpServerId = openMcpServerId
        self.openMcpBoundPort = openMcpBoundPort
        self.openMcpEndpointURL = openMcpEndpointURL
        self.openMcpPin = openMcpPin
        self.openMcpQrURI = openMcpQrURI
        self.pendingMcpPairs = pendingMcpPairs
        self.mcpClients = mcpClients
        self.pendingProposals = pendingProposals
        self.allProposals = allProposals
        self.auditEntries = auditEntries
        self.activeSseCount = activeSseCount
        self.activeMcpSessionCount = activeMcpSessionCount
        self.shotCameraEnabled = shotCameraEnabled
        self.shotCameraState = shotCameraState
        self.shotCameraServerId = shotCameraServerId
        self.shotCameraBoundPort = shotCameraBoundPort
        self.shotCameraPin = shotCameraPin
        self.shotCameraQrURI = shotCameraQrURI
        self.pendingShotCameraPairs = pendingShotCameraPairs
        self.pairedShotCameraPeers = pairedShotCameraPeers
        self.shotCameraCompanionActive = shotCameraCompanionActive
        self.hasInFlightWriteTransaction = hasInFlightWriteTransaction
        self.isAnyServiceRunning = isAnyServiceRunning
        self.isWriteBarrierActive = isWriteBarrierActive
        self.isBackupRestoreSuspended = isBackupRestoreSuspended
    }
}

// MARK: - Lock-Protected Weak Boxes (Zero Retain Cycles)

private final class AtomicIdentityBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: LanWireIdentity

    init(_ initial: LanWireIdentity) {
        self.value = initial
    }

    func get() -> LanWireIdentity {
        lock.withLock { value }
    }

    func set(_ next: LanWireIdentity) {
        lock.withLock { value = next }
    }
}

private final class WeakCoordinatorBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var coordinator: LanEcosystemCoordinator?

    func bind(_ coordinator: LanEcosystemCoordinator) {
        lock.withLock { self.coordinator = coordinator }
    }

    func get() -> LanEcosystemCoordinator? {
        lock.withLock { coordinator }
    }
}

// MARK: - LanEcosystemCoordinator Actor

/// Unified Swift 6 actor orchestrating BeanShelf LAN Sync and Open MCP services under the
/// foreground-only screen-awake contract, backup export/restore concurrency barriers,
/// `.live <-> .mock` sandbox isolation, normalizer deadline ticks, and ~1 Hz telemetry throttling.
public actor LanEcosystemCoordinator {
    /// Backed-up preference group (`PreferenceGroup.beanshelfSyncPrefs`, Android-compatible).
    public static let beanShelfEnabledGroup = PreferenceGroup.beanshelfSyncPrefs
    public static let beanShelfEnabledKey = "enabled"

    /// Device-local non-backed-up preference group for Open MCP enabled state.
    public static let openMcpServiceGroup = "open_mcp_service"
    public static let openMcpEnabledKey = "enabled"

    /// Device-local non-backed-up preference group for Shot Camera companion host enabled state.
    public static let shotCameraServiceGroup = "shot_camera_service"
    public static let shotCameraEnabledKey = "enabled"

    /// Device-local non-backed-up preference group for LAN display alias & server IDs.
    public static let lanDeviceIdentityGroup = LanDeviceIdentityStore.preferenceGroup

    public static let backgroundSuspendSseComment = ": server-suspending-background\n\n"
    public static let backupReloadSseComment = ": server-reloading-backup\n\n"
    public static let telemetryThrottleIntervalMs: Int64 = 1_000

    public typealias SnapshotObserver = @Sendable (LanEcosystemSnapshot) async -> Void
    public typealias LocalDataMutationObserver = @Sendable (String) async -> Void

    // MARK: - Pure Deep-Link Guard

    /// Returns `true` for LAN pairing QR deep links (`openhoyi://sync-pair?...`, `openhoyi://mcp-pair?...`,
    /// and `openhoyi://cam-pair?...`) so `AppShellStore.handleIncomingURL` safely ignores them without
    /// polluting `pendingIncomingCurveImport`.
    public nonisolated static func isLanPairingDeepLink(_ url: URL) -> Bool {
        if let scheme = url.scheme?.lowercased(), scheme == "openhoyi",
           let host = url.host?.lowercased(),
           (host == "sync-pair" || host == "mcp-pair" || host == "cam-pair") {
            return true
        }
        return isLanPairingDeepLink(rawURL: url.absoluteString)
    }

    public nonisolated static func isLanPairingDeepLink(rawURL: String) -> Bool {
        let lower = rawURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let syncPrefix = SyncPairingQRCodec.prefix.lowercased()
        let mcpPrefix = OpenMcpPairingQRCodec.prefix.lowercased()
        let camPrefix = ShotCameraPairingQRCodec.prefix.lowercased()
        return lower == syncPrefix
            || lower.hasPrefix("\(syncPrefix)?")
            || lower.hasPrefix("\(syncPrefix)/")
            || lower == mcpPrefix
            || lower.hasPrefix("\(mcpPrefix)?")
            || lower.hasPrefix("\(mcpPrefix)/")
            || lower == camPrefix
            || lower.hasPrefix("\(camPrefix)?")
            || lower.hasPrefix("\(camPrefix)/")
    }

    // MARK: - Owned Services & Stores

    public let config: LanEcosystemConfig
    public let identityStore: LanDeviceIdentityStore
    public let addressMonitor: LANAddressMonitor

    public let beanShelfSecrets: BeanSyncSecretsStore
    public private(set) var beanShelfBackend: BeanShelfSyncBackend
    public private(set) var beanShelfHost: BeanShelfSyncServerHost

    public let openMcpClientStore: OpenMcpClientStore
    public let openEventLog: OpenEventLog
    public let proposalInbox: OpenMcpProposalInbox
    public let auditLog: OpenMcpAuditLog
    public let openMcpSseHub: OpenMcpSseHub
    public let openMcpToolRegistry: OpenMcpToolRegistry
    public let openMcpHost: OpenMcpServerHost

    public let shotCameraSecrets: ShotCameraSecretsStore
    public let shotCameraHost: ShotCameraServerHost

    private var stores: LanDomainStores
    private let identityBox: AtomicIdentityBox
    private let selfBox = WeakCoordinatorBox()

    private var displayAlias: String?
    private var wireIdentity: LanWireIdentity

    private var beanShelfEnabled: Bool = false
    private var openMcpEnabled: Bool = false
    private var shotCameraEnabled: Bool = false
    private var beanShelfState: LanServerState = .stopped
    private var openMcpState: LanServerState = .stopped
    private var shotCameraState: LanServerState = .stopped
    private var beanShelfServer: HoyiNWHTTPServer?
    private var openMcpServer: HoyiNWHTTPServer?
    private var shotCameraServer: HoyiNWHTTPServer?
    private var beanShelfServerGeneration: UInt64 = 0
    private var openMcpServerGeneration: UInt64 = 0
    private var shotCameraServerGeneration: UInt64 = 0

    private var isStarted: Bool = false
    private var isForeground: Bool = true
    private var isTornDown: Bool = false
    private var isBackgroundSuspended: Bool = false
    private var isRestoreSuspended: Bool = false
    private var exportWriteBarrierDepth: Int = 0
    private var callbacksWired: Bool = false

    private var normalizer: OpenMcpDeviceStateNormalizer
    private var normalizerDeadlineTask: Task<Void, Never>?
    private var lastObservedTelemetrySource: McpLiveTelemetrySourceSnapshot?
    private var lastNormalizedView: OpenMcpDeviceStateNormalizer.NormalizedView?
    private var lastTelemetrySentMonotonicMs: Int64 = Int64.min / 2
    private var pendingTelemetryTask: Task<Void, Never>?

    private var onSnapshotChanged: SnapshotObserver?
    private var onLocalDataMutated: LocalDataMutationObserver?
    private var fullSyncDelegate: (any LanFullSyncServerDelegate)?

    public init(
        config: LanEcosystemConfig,
        stores: LanDomainStores,
        deviceBridge: any HoyiNetworkDeviceBridge = UnavailableHoyiNetworkDeviceBridge(),
        onSnapshotChanged: SnapshotObserver? = nil,
        onLocalDataMutated: LocalDataMutationObserver? = nil
    ) throws {
        self.config = config
        self.stores = stores
        self.onSnapshotChanged = onSnapshotChanged
        self.onLocalDataMutated = onLocalDataMutated

        let initialIdentity = LanWireIdentity.forMode(
            config.sandbox.mode,
            deviceClass: config.deviceClass,
            customAlias: nil
        )
        self.wireIdentity = initialIdentity
        self.identityBox = AtomicIdentityBox(initialIdentity)

        self.identityStore = LanDeviceIdentityStore(preferencesStore: config.preferencesStore)
        self.addressMonitor = LANAddressMonitor(diagnostics: config.diagnostics)

        self.beanShelfSecrets = try BeanSyncSecretsStore(vault: config.credentialVault)
        let idBox = self.identityBox
        let weakBox = self.selfBox
        let backend = BeanShelfSyncBackend(
            identityProvider: { idBox.get() },
            serverVersionName: config.serverVersionName,
            inventoryStore: stores.beanInventory,
            metadataStore: stores.beanMetadata,
            journalStore: stores.brewJournal,
            linkStore: stores.beanSyncLinks,
            secretsStore: self.beanShelfSecrets,
            samplesProvider: stores.samplesProvider,
            curveMetaProvider: stores.curveMetaProvider,
            clock: config.wallClockMs,
            onLocalDataMutated: {
                await weakBox.get()?.handleLocalDataMutated(domain: "beanshelf")
            }
        )
        self.beanShelfBackend = backend
        self.beanShelfHost = BeanShelfSyncServerHost(
            backend: backend,
            secretsStore: self.beanShelfSecrets,
            linkStore: stores.beanSyncLinks,
            identityProvider: { idBox.get() },
            serverVersionName: config.serverVersionName,
            clock: config.wallClockMs,
            diagnostics: config.diagnostics,
            onStateChanged: {
                await weakBox.get()?.notifySnapshotChanged()
            }
        )

        self.openMcpClientStore = OpenMcpClientStore(
            vault: config.credentialVault,
            clock: config.wallClockMs
        )
        self.openEventLog = OpenEventLog(
            sandbox: config.sandbox,
            clock: config.wallClockMs
        )
        self.proposalInbox = OpenMcpProposalInbox(
            sandbox: config.sandbox,
            clock: config.wallClockMs
        )
        self.auditLog = OpenMcpAuditLog(
            sandbox: config.sandbox,
            clock: config.wallClockMs
        )
        self.openMcpSseHub = OpenMcpSseHub(
            diagnostics: config.diagnostics
        )
        let prefsStore = config.preferencesStore
        self.openMcpToolRegistry = OpenMcpToolRegistry(
            bridge: deviceBridge,
            beanInventory: stores.beanInventory,
            beanMetadata: stores.beanMetadata,
            beanPreparation: stores.beanPreparation,
            shotHistory: stores.shotHistory,
            brewJournal: stores.brewJournal,
            shotReviews: stores.shotReviews,
            customCurves: stores.customCurves,
            curveSequences: stores.curveSequences,
            factoryCatalog: stores.factoryCatalog,
            eventLog: self.openEventLog,
            proposalInbox: self.proposalInbox,
            auditLog: self.auditLog,
            defaultBeanPreference: stores.defaultBeanPreference,
            clock: config.wallClockMs,
            pinnedGhostShotIdProvider: {
                guard let entries = try? await prefsStore.readEntries(group: .chartDisplay),
                      case .string(let rawId) = entries["ghost_pinned_shot_id"] else {
                    return nil
                }
                let trimmed = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
        )
        self.openMcpHost = OpenMcpServerHost(
            identity: initialIdentity,
            serverVersionName: config.serverVersionName,
            clientStore: self.openMcpClientStore,
            eventLog: self.openEventLog,
            sseHub: self.openMcpSseHub,
            toolRegistry: self.openMcpToolRegistry,
            diagnostics: config.diagnostics,
            clock: config.wallClockMs
        )
        self.shotCameraSecrets = try ShotCameraSecretsStore(vault: config.credentialVault)
        self.shotCameraHost = ShotCameraServerHost(
            secretsStore: self.shotCameraSecrets,
            delegate: UnavailableShotCameraServerDelegate(),
            identityProvider: { idBox.get() },
            clock: config.wallClockMs,
            diagnostics: config.diagnostics,
            onStateChanged: {
                await weakBox.get()?.notifySnapshotChanged()
            }
        )
        self.normalizer = OpenMcpDeviceStateNormalizer(
            offlineDebounceMs: config.normalizerOfflineDebounceMs,
            staleTelemetryMs: config.normalizerStaleTelemetryMs,
            monotonicClockMs: config.monotonicClockMs,
            wallClockMs: config.wallClockMs
        )
    }

    // MARK: - Computed Concurrency & Idle-Timer State

    public var isAnyServiceRunning: Bool {
        beanShelfState.isRunning || openMcpState.isRunning || shotCameraState.isRunning
    }

    public var hasInFlightWriteTransaction: Bool {
        get async {
            let beanWrites = await beanShelfHost.inFlightWriteCount
            let mcpWrites = await openMcpHost.inFlightWriteCount()
            return (beanWrites + mcpWrites) > 0
        }
    }

    // MARK: - Observers & Bridge Wiring

    public func setObservers(
        onSnapshotChanged: SnapshotObserver? = nil,
        onLocalDataMutated: LocalDataMutationObserver? = nil
    ) {
        self.onSnapshotChanged = onSnapshotChanged
        self.onLocalDataMutated = onLocalDataMutated
    }

    public func updateDeviceBridge(_ bridge: any HoyiNetworkDeviceBridge) async {
        await openMcpToolRegistry.updateDeviceBridge(bridge)
    }

    public func setFullSyncDelegate(_ delegate: (any LanFullSyncServerDelegate)?) async {
        self.fullSyncDelegate = delegate
        await beanShelfHost.setFullSyncDelegate(delegate)
    }

    public func setShotCameraDelegate(_ delegate: (any ShotCameraServerDelegate)?) async {
        await shotCameraHost.setDelegate(delegate ?? UnavailableShotCameraServerDelegate())
        if config.enableBonjour,
           let server = shotCameraServer,
           await server.state.isRunning {
            let sid = await shotCameraSecrets.serverId()
            await server.updateBonjour(await makeShotCameraBonjourConfig(serverId: sid))
        }
        await notifySnapshotChanged()
    }

    private func ensureCallbacksWired() async {
        guard !callbacksWired else { return }
        callbacksWired = true
        selfBox.bind(self)

        let mcpHost = self.openMcpHost
        let weakBox = self.selfBox
        await openMcpToolRegistry.setBusinessEventEmitter { type, shotId, proposalId, summary in
            _ = await mcpHost.emitBusinessEvent(
                type: type,
                shotId: shotId,
                proposalId: proposalId,
                summary: summary
            )
            await weakBox.get()?.notifySnapshotChanged()
        }
        await openMcpToolRegistry.setOnInboxOrAuditChanged {
            await weakBox.get()?.notifySnapshotChanged()
        }
        await openMcpToolRegistry.setOnLocalDataMutated { domain in
            await weakBox.get()?.handleLocalDataMutated(domain: domain)
        }
        await openMcpHost.setObservers(
            onPendingPairRequestsChanged: { _ in
                await weakBox.get()?.notifySnapshotChanged()
            },
            onClientPaired: { _, _, _ in
                await weakBox.get()?.notifySnapshotChanged()
            }
        )
    }

    // MARK: - Bootstrap & Preference Loading

    public func start(isForeground: Bool = true) async {
        await ensureCallbacksWired()
        self.isTornDown = false
        self.isStarted = true
        self.isForeground = isForeground
        self.isBackgroundSuspended = !isForeground

        await reloadPreferencesAndIdentity()
        await syncAcceptingWrites()

        if config.enableAddressMonitor {
            let weakBox = self.selfBox
            _ = await addressMonitor.start { _ in
                await weakBox.get()?.notifySnapshotChanged()
            }
        } else {
            _ = await addressMonitor.refresh()
        }

        if isForeground && !isRestoreSuspended {
            if beanShelfEnabled {
                await startBeanShelfServer()
            } else {
                await stopBeanShelfServer(targetState: .stopped)
            }
            if openMcpEnabled {
                await startOpenMcpServer()
            } else {
                await stopOpenMcpServer(targetState: .stopped)
            }
            if shotCameraEnabled {
                await startShotCameraServer()
            } else {
                await stopShotCameraServer(targetState: .stopped)
            }
        } else {
            beanShelfState = beanShelfEnabled ? .suspendedInBackground : .stopped
            openMcpState = openMcpEnabled ? .suspendedInBackground : .stopped
            shotCameraState = shotCameraEnabled ? .suspendedInBackground : .stopped
        }

        await notifySnapshotChanged()
    }

    // MARK: - Scene Phase Lifecycle (`.inactive` vs `.background` Strict Contract)

    /// Unified scene-phase router:
    /// - `.inactive` (`!isActive && !isBackground`, e.g. iOS local-network permission prompt / Control Center):
    ///   strictly a NO-OP preserving active `NWListener`, Bonjour advertisement, and live SSE streams.
    /// - `.background` (`isBackground`): drains in-flight writes (`<= 15s`), emits `: server-suspending-background\n\n`,
    ///   and tears down listeners/Bonjour -> `.suspendedInBackground`.
    /// - `.active` (`isActive`): idempotent no-op if already `.running`; rebuilds only if suspended or enabled-while-stopped.
    public func handleScenePhaseChange(
        isActive: Bool,
        isBackground: Bool,
        maxDrainSeconds: Double = 15
    ) async {
        if isBackground {
            await handleBackgroundTransition(maxDrainSeconds: maxDrainSeconds)
        } else if isActive {
            await handleForegroundActive()
        } else {
            // `.inactive`: NEVER tear down listeners, Bonjour, or SSE!
            return
        }
    }

    /// Invoked STRICTLY on `scenePhase == .background`.
    /// Pauses writes, awaits in-flight write drain (`<= maxDrainSeconds`), sends `: server-suspending-background\n\n`
    /// to SSE clients, and tears down both `NWListener` + Bonjour registrations cleanly.
    public func handleBackgroundTransition(maxDrainSeconds: Double = 15) async {
        await ensureCallbacksWired()
        guard !isTornDown else { return }

        let wasAnyRunning = isAnyServiceRunning
        isForeground = false
        isBackgroundSuspended = true

        normalizerDeadlineTask?.cancel()
        normalizerDeadlineTask = nil
        pendingTelemetryTask?.cancel()
        pendingTelemetryTask = nil

        await syncAcceptingWrites()

        let timeoutMs = Int64(max(0.1, maxDrainSeconds) * 1_000)
        _ = await drainInFlightWrites(timeoutMs: timeoutMs)

        await openMcpSseHub.stop(shutdownComment: Self.backgroundSuspendSseComment)
        await shotCameraHost.setCompanionActive(false)

        await stopBeanShelfServer(targetState: beanShelfEnabled ? .suspendedInBackground : .stopped)
        await stopOpenMcpServer(targetState: openMcpEnabled ? .suspendedInBackground : .stopped)
        await stopShotCameraServer(targetState: shotCameraEnabled ? .suspendedInBackground : .stopped)

        if config.enableAddressMonitor {
            await addressMonitor.stop()
        }

        if wasAnyRunning {
            config.diagnostics.record(.serverBackgroundSuspended)
        }
        await notifySnapshotChanged()
    }

    /// Invoked on `scenePhase == .active`.
    /// Idempotent no-op when returning from `.inactive` while all enabled services are already `.running`.
    /// Rebuilds listeners only when resuming from `.suspendedInBackground` or an enabled service is not running.
    public func handleForegroundActive() async {
        await ensureCallbacksWired()
        isForeground = true
        guard !isTornDown, isStarted else { return }
        guard !isRestoreSuspended else {
            await notifySnapshotChanged()
            return
        }

        let previousIP = await addressMonitor.currentSnapshot.lanIPv4
        if config.enableAddressMonitor {
            let weakBox = self.selfBox
            _ = await addressMonitor.start { _ in
                await weakBox.get()?.notifySnapshotChanged()
            }
        } else {
            _ = await addressMonitor.refresh()
        }
        let refreshedIP = await addressMonitor.currentSnapshot.lanIPv4

        let needsBeanStart = beanShelfEnabled && !beanShelfState.isRunning
        let needsMcpStart = openMcpEnabled && !openMcpState.isRunning
        let needsShotCamStart = shotCameraEnabled && !shotCameraState.isRunning
        let wasBackgroundSuspended = isBackgroundSuspended

        if !wasBackgroundSuspended && !needsBeanStart && !needsMcpStart && !needsShotCamStart {
            // Returning from `.inactive`: listeners/Bonjour/SSE are already intact.
            if previousIP != refreshedIP {
                await notifySnapshotChanged()
            }
            return
        }

        isBackgroundSuspended = false
        await syncAcceptingWrites()

        if needsBeanStart {
            await startBeanShelfServer()
        }
        if needsMcpStart {
            await startOpenMcpServer()
        }
        if needsShotCamStart {
            await startShotCameraServer()
        }

        if wasBackgroundSuspended && (beanShelfState.isRunning || openMcpState.isRunning || shotCameraState.isRunning) {
            config.diagnostics.record(.serverForegroundResumed)
        }
        await notifySnapshotChanged()
    }

    // MARK: - Lightweight Export Write-Pause Barrier (No Listener/SSE Teardown)

    /// Rejects new BeanShelf `/v1/sync/*` and Open MCP mutating writes with HTTP `503` and awaits
    /// in-flight write transactions (`<= maxDrainSeconds`) WITHOUT tearing down `NWListener`, Bonjour, or SSE.
    @discardableResult
    public func pauseWritesForBackupExport(maxDrainSeconds: Double = 10) async -> Bool {
        await ensureCallbacksWired()
        exportWriteBarrierDepth += 1
        config.diagnostics.record(.backupBarrierEntered, reason: "export_write_pause")
        await syncAcceptingWrites()
        let timeoutMs = Int64(max(0.1, maxDrainSeconds) * 1_000)
        let drained = await drainInFlightWrites(timeoutMs: timeoutMs)
        await notifySnapshotChanged()
        return drained
    }

    /// Releases one export write-pause barrier acquisition and re-enables writes when no other barrier holds.
    public func resumeWritesAfterBackupExport() async {
        exportWriteBarrierDepth = max(0, exportWriteBarrierDepth - 1)
        await syncAcceptingWrites()
        config.diagnostics.record(.backupBarrierReleased, reason: "export_write_pause")
        await notifySnapshotChanged()
    }

    // MARK: - Backup Restore Concurrency Barrier (Success & Catch Rollback)

    /// Invoked BEFORE `AppBackupEngine.restoreBackup` touches disk:
    /// pauses writes, drains in-flight transactions, emits `: server-reloading-backup\n\n` on SSE,
    /// tears down listeners/Bonjour, resets transient state, and invalidates `DomainEditorDraftTokens.shared`.
    public func suspendForBackupRestore(maxDrainSeconds: Double = 15) async {
        await ensureCallbacksWired()
        isRestoreSuspended = true
        config.diagnostics.record(.backupBarrierEntered, reason: "backup_restore")

        normalizerDeadlineTask?.cancel()
        normalizerDeadlineTask = nil
        pendingTelemetryTask?.cancel()
        pendingTelemetryTask = nil

        await syncAcceptingWrites()

        let timeoutMs = Int64(max(0.1, maxDrainSeconds) * 1_000)
        _ = await drainInFlightWrites(timeoutMs: timeoutMs)

        await openMcpSseHub.stop(shutdownComment: Self.backupReloadSseComment)
        await shotCameraHost.setCompanionActive(false)

        await stopBeanShelfServer(targetState: .stopped)
        await stopOpenMcpServer(targetState: .stopped)
        await stopShotCameraServer(targetState: .stopped)

        await beanShelfHost.resetRuntimeState()
        await openMcpHost.clearTransientState()
        await shotCameraHost.resetRuntimeState()
        normalizer.reset()
        await DomainEditorDraftTokens.shared.invalidateAll()

        await notifySnapshotChanged()
    }

    /// Invoked AFTER `AppBackupEngine.restoreBackup` completes (BOTH on success AND in `catch` rollback):
    /// rebinds reloaded domain stores, reloads `BeanSyncLinkStore` + vault/network stores, expires stale proposals,
    /// reloads restored `beanshelf_sync_prefs` while preserving local `open_mcp_service` & `lan_device_identity`,
    /// and restarts enabled services if in foreground.
    public func resumeAfterBackupRestore(
        isForeground: Bool,
        updatedStores: LanDomainStores? = nil
    ) async {
        await ensureCallbacksWired()
        self.isForeground = isForeground
        guard !isTornDown else { return }

        if let updatedStores {
            self.stores = updatedStores
            await openMcpToolRegistry.rebindStores(
                beanInventory: updatedStores.beanInventory,
                beanMetadata: updatedStores.beanMetadata,
                beanPreparation: updatedStores.beanPreparation,
                shotHistory: updatedStores.shotHistory,
                brewJournal: updatedStores.brewJournal,
                shotReviews: updatedStores.shotReviews,
                customCurves: updatedStores.customCurves,
                curveSequences: updatedStores.curveSequences,
                defaultBeanPreference: updatedStores.defaultBeanPreference
            )
            rebuildBeanShelfStack(with: updatedStores)
        }

        // Reload persisted link store, vault secrets, and <root>/network/ state.
        try? await stores.beanSyncLinks.reloadFromDisk()
        try? await beanShelfSecrets.reloadFromVault()
        try? await shotCameraSecrets.reloadFromVault()
        await openMcpClientStore.reloadFromVault()
        await openEventLog.reloadFromDisk()
        await proposalInbox.reloadFromDisk()
        await auditLog.reloadFromDisk()

        // Revalidate pending proposals against restored domain stores and mark stale ones expired.
        await expireStaleProposalsLocked(reason: "backup_restore_stale")

        // Reload preferences: `beanshelf_sync_prefs` comes from backup, `open_mcp_service` & `lan_device_identity` stay local.
        await reloadPreferencesAndIdentity()

        isRestoreSuspended = false
        isBackgroundSuspended = !isForeground
        await syncAcceptingWrites()

        if isForeground {
            if beanShelfEnabled {
                await startBeanShelfServer()
            } else {
                await stopBeanShelfServer(targetState: .stopped)
            }
            if openMcpEnabled {
                await startOpenMcpServer()
            } else {
                await stopOpenMcpServer(targetState: .stopped)
            }
            if shotCameraEnabled {
                await startShotCameraServer()
            } else {
                await stopShotCameraServer(targetState: .stopped)
            }
        } else {
            beanShelfState = beanShelfEnabled ? .suspendedInBackground : .stopped
            openMcpState = openMcpEnabled ? .suspendedInBackground : .stopped
            shotCameraState = shotCameraEnabled ? .suspendedInBackground : .stopped
        }

        config.diagnostics.record(.backupBarrierReleased, reason: "backup_restore")
        await notifySnapshotChanged()
    }

    // MARK: - Sandbox Switch Teardown (`.live <-> .mock`)

    /// Immediately stops listeners, closes all SSE connections, wipes in-memory PINs/nonces/rate-limits/sessions,
    /// and invalidates `DomainEditorDraftTokens.shared` before switching sandboxes.
    public func teardownForSandboxSwitch() async {
        isTornDown = true
        normalizerDeadlineTask?.cancel()
        normalizerDeadlineTask = nil
        pendingTelemetryTask?.cancel()
        pendingTelemetryTask = nil

        await syncAcceptingWrites()
        await addressMonitor.stop()
        await openMcpSseHub.stop()
        await shotCameraHost.setCompanionActive(false)

        await stopBeanShelfServer(targetState: .stopped)
        await stopOpenMcpServer(targetState: .stopped)
        await stopShotCameraServer(targetState: .stopped)

        await beanShelfHost.resetRuntimeState()
        await openMcpHost.clearTransientState()
        await shotCameraHost.resetRuntimeState()
        normalizer.reset()
        await DomainEditorDraftTokens.shared.invalidateAll()

        await notifySnapshotChanged()
    }

    // MARK: - Service Toggles & Display Alias

    public func setBeanShelfEnabled(_ enabled: Bool) async throws {
        await ensureCallbacksWired()
        let previous = beanShelfEnabled
        beanShelfEnabled = enabled
        do {
            try await config.preferencesStore.writeEntries(
                [Self.beanShelfEnabledKey: .bool(enabled)],
                group: Self.beanShelfEnabledGroup
            )
        } catch {
            beanShelfEnabled = previous
            throw error
        }

        if enabled {
            if isForeground && !isRestoreSuspended && !isBackgroundSuspended && !isTornDown {
                await startBeanShelfServer()
            } else if !isTornDown {
                beanShelfState = .suspendedInBackground
            }
        } else {
            await stopBeanShelfServer(targetState: .stopped)
            await beanShelfHost.resetRuntimeState()
        }
        await notifySnapshotChanged()
    }

    public func setOpenMcpEnabled(_ enabled: Bool) async throws {
        await ensureCallbacksWired()
        let previous = openMcpEnabled
        openMcpEnabled = enabled
        do {
            try await config.preferencesStore.writeEntries(
                [Self.openMcpEnabledKey: .bool(enabled)],
                group: Self.openMcpServiceGroup
            )
        } catch {
            openMcpEnabled = previous
            throw error
        }

        if enabled {
            if isForeground && !isRestoreSuspended && !isBackgroundSuspended && !isTornDown {
                await startOpenMcpServer()
            } else if !isTornDown {
                openMcpState = .suspendedInBackground
            }
        } else {
            await openMcpSseHub.stop()
            await stopOpenMcpServer(targetState: .stopped)
            await openMcpHost.clearTransientState()
            normalizer.reset()
        }
        await notifySnapshotChanged()
    }

    public func setShotCameraEnabled(_ enabled: Bool) async throws {
        await ensureCallbacksWired()
        let previous = shotCameraEnabled
        shotCameraEnabled = enabled
        do {
            try await config.preferencesStore.writeEntries(
                [Self.shotCameraEnabledKey: .bool(enabled)],
                group: Self.shotCameraServiceGroup
            )
        } catch {
            shotCameraEnabled = previous
            throw error
        }

        if enabled {
            if isForeground && !isRestoreSuspended && !isBackgroundSuspended && !isTornDown {
                await startShotCameraServer()
            } else if !isTornDown {
                shotCameraState = .suspendedInBackground
            }
        } else {
            await shotCameraHost.setCompanionActive(false)
            await stopShotCameraServer(targetState: .stopped)
            await shotCameraHost.resetRuntimeState()
        }
        await notifySnapshotChanged()
    }

    /// Toggles the Companion camera privacy lock (`companionActive`).
    /// Only when `active == true` are `/v1/camera/snapshot`, `/start`, and `/stop` allowed;
    /// `/info` and pending clip `Range` downloads / `DELETE` continue working whenever the server is running.
    public func setShotCameraCompanionActive(_ active: Bool) async {
        await ensureCallbacksWired()
        let effective = active && isForeground && !isRestoreSuspended && !isBackgroundSuspended && !isTornDown
        await shotCameraHost.setCompanionActive(effective)
        await notifySnapshotChanged()
    }

    @discardableResult
    public func setDisplayAlias(_ alias: String?) async throws -> LanWireIdentity {
        await ensureCallbacksWired()
        let sanitized = try await identityStore.writeAlias(alias)
        displayAlias = sanitized
        wireIdentity = LanWireIdentity.forMode(
            config.sandbox.mode,
            deviceClass: config.deviceClass,
            customAlias: sanitized
        )
        identityBox.set(wireIdentity)
        await openMcpHost.updateIdentity(wireIdentity)

        if config.enableBonjour {
            if let server = beanShelfServer, await server.state.isRunning {
                let sid = await beanShelfSecrets.serverId()
                await server.updateBonjour(makeBeanShelfBonjourConfig(serverId: sid))
            }
            if let server = openMcpServer, await server.state.isRunning {
                let sid = await openMcpClientStore.serverId()
                await server.updateBonjour(makeOpenMcpBonjourConfig(serverId: sid))
            }
            if let server = shotCameraServer, await server.state.isRunning {
                let sid = await shotCameraSecrets.serverId()
                await server.updateBonjour(await makeShotCameraBonjourConfig(serverId: sid))
            }
        }

        await notifySnapshotChanged()
        return wireIdentity
    }

    @discardableResult
    public func refreshNetworkAddress() async -> LANAddressSnapshot {
        let snap = await addressMonitor.refresh()
        await notifySnapshotChanged()
        return snap
    }

    // MARK: - BeanShelf Interactive Pairing & Peer Controls

    @discardableResult
    public func ensureBeanShelfPin() async -> BeanShelfActivePinInfo {
        let info = await beanShelfHost.ensureActivePin()
        await notifySnapshotChanged()
        return info
    }

    @discardableResult
    public func rotateBeanShelfPin() async -> BeanShelfActivePinInfo {
        let info = await beanShelfHost.rotatePin()
        await notifySnapshotChanged()
        return info
    }

    @discardableResult
    public func approveBeanShelfPairing(pairSessionId: String) async throws -> BeanSyncPairedDevice? {
        let device = try await beanShelfHost.approvePairing(pairSessionId: pairSessionId)
        await notifySnapshotChanged()
        return device
    }

    @discardableResult
    public func rejectBeanShelfPairing(pairSessionId: String) async -> Bool {
        let ok = await beanShelfHost.rejectPairing(pairSessionId: pairSessionId)
        await notifySnapshotChanged()
        return ok
    }

    @discardableResult
    public func revokeBeanShelfPeer(peerId: String) async throws -> Bool {
        let ok = try await beanShelfHost.revokePeer(peerId: peerId)
        await notifySnapshotChanged()
        return ok
    }

    // MARK: - Shot Camera Interactive Pairing & Peer Controls

    @discardableResult
    public func ensureShotCameraPin() async -> ShotCameraActivePinInfo {
        let info = await shotCameraHost.ensureActivePin()
        await notifySnapshotChanged()
        return info
    }

    @discardableResult
    public func rotateShotCameraPin() async -> ShotCameraActivePinInfo {
        let info = await shotCameraHost.rotatePin()
        await notifySnapshotChanged()
        return info
    }

    @discardableResult
    public func approveShotCameraPairing(pairSessionId: String) async throws -> ShotCameraPairedClient? {
        let client = try await shotCameraHost.approvePendingPair(pairSessionId: pairSessionId)
        await notifySnapshotChanged()
        return client
    }

    @discardableResult
    public func rejectShotCameraPairing(pairSessionId: String) async -> Bool {
        let ok = await shotCameraHost.rejectPendingPair(pairSessionId: pairSessionId)
        await notifySnapshotChanged()
        return ok
    }

    @discardableResult
    public func revokeShotCameraPeer(clientId: String) async throws -> Bool {
        let ok = try await shotCameraHost.revokePeer(clientId: clientId)
        await notifySnapshotChanged()
        return ok
    }

    // MARK: - Open MCP Interactive Pairing, Clients & Proposals

    @discardableResult
    public func ensureOpenMcpPin() async -> OpenMcpServerHost.ActivePinInfo {
        let info = await openMcpHost.ensureActivePin()
        await notifySnapshotChanged()
        return info
    }

    @discardableResult
    public func rotateOpenMcpPin() async -> OpenMcpServerHost.ActivePinInfo {
        let info = await openMcpHost.rotatePin()
        await notifySnapshotChanged()
        return info
    }

    @discardableResult
    public func approveOpenMcpPairing(
        pairSessionId: String,
        grantedScopes: Set<OpenMcpScope> = OpenMcpScope.defaultScopes
    ) async throws -> Bool {
        let ok = try await openMcpHost.approvePairRequest(
            pairSessionId: pairSessionId,
            grantedScopes: grantedScopes
        )
        await notifySnapshotChanged()
        return ok
    }

    @discardableResult
    public func rejectOpenMcpPairing(pairSessionId: String) async -> Bool {
        let ok = await openMcpHost.rejectPairRequest(pairSessionId: pairSessionId)
        await notifySnapshotChanged()
        return ok
    }

    public func createManualMcpClient(
        clientName: String,
        scopes: Set<OpenMcpScope> = OpenMcpScope.defaultScopes
    ) async throws -> (record: OpenMcpClientStore.ClientRecord, rawToken: String, mcpConfigJSON: String) {
        let created = try await openMcpClientStore.createManualClient(
            clientName: clientName,
            scopes: scopes
        )
        let configJSON = await buildStandardMcpConfigJSON(bearerToken: created.rawToken)
        await notifySnapshotChanged()
        return (created.record, created.rawToken, configJSON)
    }

    @discardableResult
    public func updateMcpClientScopes(
        clientId: String,
        scopes: Set<OpenMcpScope>
    ) async throws -> OpenMcpClientStore.ClientRecord? {
        let updated = try await openMcpClientStore.updateScopes(clientId: clientId, scopes: scopes)
        await notifySnapshotChanged()
        return updated
    }

    @discardableResult
    public func revokeMcpClient(clientId: String) async throws -> Bool {
        let removed = try await openMcpHost.revokeClient(clientId: clientId)
        await notifySnapshotChanged()
        return removed
    }

    public func buildStandardMcpConfigJSON(
        bearerToken: String,
        serverKey: String = "openhoyi"
    ) async -> String {
        let host = await addressMonitor.currentSnapshot.effectiveHost
        let port = openMcpState.runningPort ?? wireIdentity.openMcpDefaultPort
        return OpenMcpServerHost.buildStandardMcpConfigJSON(
            host: host,
            port: port,
            bearerToken: bearerToken,
            serverKey: serverKey
        )
    }

    @discardableResult
    public func markProposalResolved(
        proposalId: String,
        status: OpenMcpProposalInbox.Status,
        reason: String? = nil
    ) async -> OpenMcpProposalInbox.Entry? {
        guard let resolved = await proposalInbox.markResolved(proposalId: proposalId, status: status) else {
            return nil
        }
        var summaryFields: [String: OpenMcpJSONValue] = [
            "proposalId": .string(resolved.proposalId),
            "domain": .string(resolved.domain.wireLowercase),
            "operation": .string(resolved.operation),
            "status": .string(resolved.status.wire),
        ]
        if let reason, !reason.isEmpty {
            summaryFields["reason"] = .string(reason)
        }
        _ = await openMcpHost.emitBusinessEvent(
            type: OpenMcpProtocol.eventProposalResolved,
            proposalId: resolved.proposalId,
            summary: .object(summaryFields)
        )
        await notifySnapshotChanged()
        return resolved
    }

    @discardableResult
    public func expireStaleProposals() async -> [OpenMcpProposalInbox.Entry] {
        let expired = await expireStaleProposalsLocked(reason: "source_changed")
        if !expired.isEmpty {
            await notifySnapshotChanged()
        }
        return expired
    }

    public func findProposal(proposalId: String) async -> OpenMcpProposalInbox.Entry? {
        await proposalInbox.find(proposalId: proposalId)
    }

    // MARK: - Device State Normalizer, Deadline Tick & ~1 Hz Live Telemetry

    /// Feeds raw device telemetry into `OpenMcpDeviceStateNormalizer`, schedules debounce/staleness deadline
    /// ticks, emits denoised connectivity/alarm business events, and pushes ~1 Hz `openhoyi://telemetry/live`
    /// ONLY when `openMcpSseHub.telemetrySubscriberCount > 0` (zero serialization overhead when 0 subscribers).
    public func observeDeviceTelemetry(_ source: McpLiveTelemetrySourceSnapshot) async {
        guard !isTornDown, !isRestoreSuspended, !isBackgroundSuspended else { return }
        lastObservedTelemetrySource = source

        let result = normalizer.observe(
            source.asNormalizerInput(),
            nowMonotonicMs: source.nowMonotonicMs,
            nowEpochMs: config.wallClockMs()
        )
        lastNormalizedView = result.view

        await emitNormalizedEvents(result.events)
        scheduleNormalizerDeadline(result.nextDeadlineMonotonicMs, nowMonotonicMs: source.nowMonotonicMs)

        guard await openMcpSseHub.telemetrySubscriberCount > 0 else { return }
        await pushTelemetryThrottled(
            source: source,
            view: result.view,
            forceImmediate: result.semanticChanged
        )
    }

    private func handleNormalizerDeadlineTick() async {
        normalizerDeadlineTask = nil
        guard !isTornDown, !isRestoreSuspended, !isBackgroundSuspended else { return }
        let nowMono = config.monotonicClockMs()
        guard let result = normalizer.tick(nowMonotonicMs: nowMono, nowEpochMs: config.wallClockMs()) else {
            return
        }
        lastNormalizedView = result.view
        await emitNormalizedEvents(result.events)
        scheduleNormalizerDeadline(result.nextDeadlineMonotonicMs, nowMonotonicMs: nowMono)

        if result.semanticChanged,
           let source = lastObservedTelemetrySource,
           await openMcpSseHub.telemetrySubscriberCount > 0 {
            await pushTelemetryThrottled(source: source, view: result.view, forceImmediate: true)
        }
    }

    private func emitNormalizedEvents(_ events: [OpenMcpDeviceStateNormalizer.EmittedEvent]) async {
        guard !events.isEmpty else { return }
        for ev in events {
            _ = await openMcpHost.emitBusinessEvent(
                type: ev.type,
                summary: ev.summary,
                occurredAtMs: ev.occurredAtMs
            )
        }
    }

    private func scheduleNormalizerDeadline(_ deadlineMs: Int64?, nowMonotonicMs: Int64) {
        normalizerDeadlineTask?.cancel()
        normalizerDeadlineTask = nil
        guard let deadlineMs else { return }
        let delayMs = max(10, deadlineMs - nowMonotonicMs)
        normalizerDeadlineTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled else { return }
            await self?.handleNormalizerDeadlineTick()
        }
    }

    private func pushTelemetryThrottled(
        source: McpLiveTelemetrySourceSnapshot,
        view: OpenMcpDeviceStateNormalizer.NormalizedView,
        forceImmediate: Bool
    ) async {
        let nowMono = source.nowMonotonicMs
        let elapsed = nowMono - lastTelemetrySentMonotonicMs
        if forceImmediate || elapsed >= config.telemetryThrottleMs {
            pendingTelemetryTask?.cancel()
            pendingTelemetryTask = nil
            lastTelemetrySentMonotonicMs = nowMono
            let payloadJSON = OpenMcpToolRegistry.buildLiveTelemetryJSON(
                source: source,
                nowMonotonicMs: nowMono,
                nowEpochMs: config.wallClockMs(),
                normalizedView: view
            )
            await openMcpHost.broadcastLiveTelemetry(payloadJSON: payloadJSON)
            return
        }

        guard pendingTelemetryTask == nil else { return }
        let remainingMs = max(10, config.telemetryThrottleMs - elapsed)
        pendingTelemetryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(remainingMs))
            guard !Task.isCancelled else { return }
            await self?.flushPendingTelemetry()
        }
    }

    private func flushPendingTelemetry() async {
        pendingTelemetryTask = nil
        guard !isTornDown, !isRestoreSuspended, !isBackgroundSuspended else { return }
        guard await openMcpSseHub.telemetrySubscriberCount > 0 else { return }
        guard let source = lastObservedTelemetrySource else { return }
        let nowMono = max(source.nowMonotonicMs, config.monotonicClockMs())
        lastTelemetrySentMonotonicMs = nowMono
        let payloadJSON = OpenMcpToolRegistry.buildLiveTelemetryJSON(
            source: source,
            nowMonotonicMs: nowMono,
            nowEpochMs: config.wallClockMs(),
            normalizedView: lastNormalizedView
        )
        await openMcpHost.broadcastLiveTelemetry(payloadJSON: payloadJSON)
    }

    // MARK: - Domain Business Events (`shot.completed` / `shot.updated` / `shot.reverted`)

    public func emitShotCompleted(
        shotId: String,
        curveId: String,
        curveName: String? = nil,
        elapsedMs: Int64,
        finalWeightHundredths: Int? = nil,
        beanId: String? = nil,
        beanName: String? = nil,
        doseMg: Int64? = nil
    ) async {
        guard !isTornDown else { return }
        _ = try? await stores.beanSyncLinks.bumpBrewSeq()

        var fields: [String: OpenMcpJSONValue] = [
            "shotId": .string(shotId),
            "curveId": .string(curveId),
            "status": .string("ENDED"),
            "elapsedMs": .int(max(0, elapsedMs)),
        ]
        if let curveName, !curveName.isEmpty {
            fields["curveName"] = .string(curveName)
        }
        if let finalWeightHundredths {
            fields["yieldGrams"] = .double(Double(finalWeightHundredths) / 100.0)
        }
        if let beanId, !beanId.isEmpty {
            fields["beanId"] = .string(beanId)
        }
        if let beanName, !beanName.isEmpty {
            fields["beanName"] = .string(beanName)
        }
        if let doseMg, doseMg > 0 {
            fields["doseGrams"] = .double(Double(doseMg) / 1_000.0)
        }
        _ = await openMcpHost.emitBusinessEvent(
            type: OpenMcpProtocol.eventShotCompleted,
            shotId: shotId,
            summary: .object(fields)
        )
    }

    public func emitShotUpdated(shotId: String, notesSummary: String? = nil) async {
        guard !isTornDown else { return }
        _ = try? await stores.beanSyncLinks.bumpBrewSeq()

        var fields: [String: OpenMcpJSONValue] = [
            "shotId": .string(shotId),
        ]
        if let notesSummary, !notesSummary.isEmpty {
            fields["summary"] = .string(String(notesSummary.prefix(160)))
        }
        _ = await openMcpHost.emitBusinessEvent(
            type: OpenMcpProtocol.eventShotUpdated,
            shotId: shotId,
            summary: .object(fields)
        )
    }

    public func emitShotReverted(shotId: String, reason: String? = nil) async {
        guard !isTornDown else { return }
        _ = try? await stores.beanSyncLinks.bumpBrewSeq()

        var fields: [String: OpenMcpJSONValue] = [
            "shotId": .string(shotId),
        ]
        if let reason, !reason.isEmpty {
            fields["reason"] = .string(String(reason.prefix(160)))
        }
        _ = await openMcpHost.emitBusinessEvent(
            type: OpenMcpProtocol.eventShotReverted,
            shotId: shotId,
            summary: .object(fields)
        )
    }

    // MARK: - Snapshot Construction

    public func currentSnapshot() async -> LanEcosystemSnapshot {
        let lanAddr = await addressMonitor.currentSnapshot
        let beanSnap = await beanShelfHost.snapshot()
        let beanPort = beanShelfState.runningPort
        let beanQr: String?
        if let beanPort {
            beanQr = try? await beanShelfHost.pairingQRURI(
                host: lanAddr.effectiveHost,
                port: beanPort,
                ensurePin: false
            )
        } else {
            beanQr = nil
        }

        let mcpServerId = await openMcpClientStore.serverId()
        let mcpPin = await openMcpHost.currentPinInfo()
        let mcpPort = openMcpState.runningPort
        let mcpEndpoint: String? = mcpPort.map { "http://\(lanAddr.effectiveHost):\($0)\(OpenMcpProtocol.mcpPath)" }
        let mcpQr: String?
        if let mcpPort {
            let payload = OpenMcpPairingQRCodec.Payload(
                protocolVersion: OpenMcpProtocol.pairProtocolVersion,
                host: lanAddr.effectiveHost,
                port: mcpPort,
                pin: mcpPin?.pin ?? "",
                serverId: mcpServerId,
                serverAppId: wireIdentity.serverAppId,
                serverBuildType: wireIdentity.serverBuildType,
                deviceName: wireIdentity.displayName,
                mcpPath: OpenMcpProtocol.mcpPath
            )
            mcpQr = try? OpenMcpPairingQRCodec.encode(payload)
        } else {
            mcpQr = nil
        }

        let pendingMcpPairs = await openMcpHost.getPendingPairRequests()
        let mcpClients = await openMcpClientStore.listClients()
        let pendingProposals = await proposalInbox.pendingEntries()
        let allProposals = await proposalInbox.allEntries()
        let auditEntries = await auditLog.recent(limit: OpenMcpProtocol.maxAuditLogSize)
        let sseCount = await openMcpSseHub.activeCount
        let sessionCount = await openMcpHost.activeSessionCount()
        let shotCamSnap = await shotCameraHost.snapshot()
        let shotCamPort = shotCameraState.runningPort
        let shotCamQr: String?
        if let shotCamPort {
            shotCamQr = await shotCameraHost.pairingQRURI(
                host: lanAddr.effectiveHost,
                port: shotCamPort,
                ensurePin: false
            )
        } else {
            shotCamQr = nil
        }
        let inFlightWrites = await hasInFlightWriteTransaction

        return LanEcosystemSnapshot(
            mode: config.sandbox.mode,
            wireIdentity: wireIdentity,
            displayAlias: displayAlias,
            lanAddress: lanAddr,
            beanShelfEnabled: beanShelfEnabled,
            beanShelfState: beanShelfState,
            beanShelfServerId: beanSnap.serverId,
            beanShelfBoundPort: beanPort,
            beanShelfPin: beanSnap.activePin,
            beanShelfQrURI: beanQr,
            pendingBeanShelfPairs: beanSnap.pendingPairRequests,
            pairedBeanShelfPeers: beanSnap.pairedPeers,
            beanShelfLastSyncAtMs: beanSnap.lastSyncAtMs,
            beanShelfLastSyncSummary: beanSnap.lastSyncSummary,
            beanShelfRecentLogs: beanSnap.recentLogs,
            openMcpEnabled: openMcpEnabled,
            openMcpState: openMcpState,
            openMcpServerId: mcpServerId,
            openMcpBoundPort: mcpPort,
            openMcpEndpointURL: mcpEndpoint,
            openMcpPin: mcpPin,
            openMcpQrURI: mcpQr,
            pendingMcpPairs: pendingMcpPairs,
            mcpClients: mcpClients,
            pendingProposals: pendingProposals,
            allProposals: allProposals,
            auditEntries: auditEntries,
            activeSseCount: sseCount,
            activeMcpSessionCount: sessionCount,
            shotCameraEnabled: shotCameraEnabled,
            shotCameraState: shotCameraState,
            shotCameraServerId: shotCamSnap.serverId,
            shotCameraBoundPort: shotCamPort,
            shotCameraPin: shotCamSnap.activePin,
            shotCameraQrURI: shotCamQr,
            pendingShotCameraPairs: shotCamSnap.pendingPairRequests,
            pairedShotCameraPeers: shotCamSnap.pairedPeers,
            shotCameraCompanionActive: shotCamSnap.companionActive,
            hasInFlightWriteTransaction: inFlightWrites,
            isAnyServiceRunning: isAnyServiceRunning,
            isWriteBarrierActive: exportWriteBarrierDepth > 0,
            isBackupRestoreSuspended: isRestoreSuspended
        )
    }

    // MARK: - Private Server Management Helpers

    private func reloadPreferencesAndIdentity() async {
        if let entries = try? await config.preferencesStore.readEntries(group: Self.beanShelfEnabledGroup),
           case .bool(let enabled) = entries[Self.beanShelfEnabledKey] {
            beanShelfEnabled = enabled
        } else {
            beanShelfEnabled = false
        }

        if let entries = try? await config.preferencesStore.readEntries(group: Self.openMcpServiceGroup),
           case .bool(let enabled) = entries[Self.openMcpEnabledKey] {
            openMcpEnabled = enabled
        } else {
            openMcpEnabled = false
        }

        if let entries = try? await config.preferencesStore.readEntries(group: Self.shotCameraServiceGroup),
           case .bool(let enabled) = entries[Self.shotCameraEnabledKey] {
            shotCameraEnabled = enabled
        } else {
            shotCameraEnabled = false
        }

        let alias = try? await identityStore.readAlias()
        displayAlias = alias
        wireIdentity = LanWireIdentity.forMode(
            config.sandbox.mode,
            deviceClass: config.deviceClass,
            customAlias: alias
        )
        identityBox.set(wireIdentity)
        await openMcpHost.updateIdentity(wireIdentity)
    }

    private func rebuildBeanShelfStack(with updatedStores: LanDomainStores) {
        let idBox = self.identityBox
        let weakBox = self.selfBox
        let backend = BeanShelfSyncBackend(
            identityProvider: { idBox.get() },
            serverVersionName: config.serverVersionName,
            inventoryStore: updatedStores.beanInventory,
            metadataStore: updatedStores.beanMetadata,
            journalStore: updatedStores.brewJournal,
            linkStore: updatedStores.beanSyncLinks,
            secretsStore: beanShelfSecrets,
            samplesProvider: updatedStores.samplesProvider,
            curveMetaProvider: updatedStores.curveMetaProvider,
            clock: config.wallClockMs,
            onLocalDataMutated: {
                await weakBox.get()?.handleLocalDataMutated(domain: "beanshelf")
            }
        )
        self.beanShelfBackend = backend
        self.beanShelfHost = BeanShelfSyncServerHost(
            backend: backend,
            secretsStore: beanShelfSecrets,
            linkStore: updatedStores.beanSyncLinks,
            identityProvider: { idBox.get() },
            serverVersionName: config.serverVersionName,
            clock: config.wallClockMs,
            diagnostics: config.diagnostics,
            onStateChanged: {
                await weakBox.get()?.notifySnapshotChanged()
            },
            fullSyncDelegate: fullSyncDelegate
        )
    }

    private func syncAcceptingWrites() async {
        let accepting = !isTornDown
            && !isRestoreSuspended
            && !isBackgroundSuspended
            && exportWriteBarrierDepth == 0
        await beanShelfHost.setAcceptingWrites(accepting)
        await openMcpHost.setAcceptingWrites(accepting)
    }

    private func drainInFlightWrites(timeoutMs: Int64) async -> Bool {
        let beanHost = self.beanShelfHost
        let mcpHost = self.openMcpHost
        async let beanDrained = beanHost.waitForInFlightWritesToDrain(timeoutMs: timeoutMs)
        async let mcpDrained = mcpHost.waitForInFlightWritesToDrain(timeoutMs: timeoutMs)
        let (b, m) = await (beanDrained, mcpDrained)
        return b && m
    }

    private func startBeanShelfServer() async {
        guard !isTornDown, !isRestoreSuspended, !isBackgroundSuspended else { return }
        if let existing = beanShelfServer, await existing.state.isRunning {
            beanShelfState = await existing.state
            return
        }
        await stopBeanShelfServer(targetState: .starting)
        await syncAcceptingWrites()
        _ = await beanShelfHost.ensureActivePin()

        beanShelfServerGeneration &+= 1
        let gen = beanShelfServerGeneration
        let sid = await beanShelfSecrets.serverId()
        let bonjour = config.enableBonjour ? makeBeanShelfBonjourConfig(serverId: sid) : nil
        let serverConfig = HoyiNWHTTPServerConfig(
            serviceKind: .beanShelf,
            preferredPort: config.preferredBeanShelfPort ?? wireIdentity.beanShelfDefaultPort,
            allowEphemeralFallback: true,
            limits: .beanShelf,
            bonjour: bonjour,
            loopbackOnly: config.loopbackOnly
        )
        let weakBox = self.selfBox
        let handler = await beanShelfHost.makeRequestHandler()
        let server = HoyiNWHTTPServer(
            config: serverConfig,
            diagnostics: config.diagnostics,
            onStateChanged: { newState in
                await weakBox.get()?.handleServerStateChange(service: .beanShelf, generation: gen, state: newState)
            },
            handler: handler
        )
        beanShelfServer = server
        do {
            let port = try await server.start()
            if beanShelfServerGeneration == gen {
                beanShelfState = .running(port: port)
            }
        } catch HoyiNWHTTPServerError.localNetworkPermissionDenied {
            if beanShelfServerGeneration == gen {
                beanShelfState = .localNetworkPermissionDenied
            }
        } catch {
            if beanShelfServerGeneration == gen {
                beanShelfState = .failed(String(describing: error))
            }
        }
    }

    private func stopBeanShelfServer(targetState: LanServerState) async {
        beanShelfServerGeneration &+= 1
        let existing = beanShelfServer
        beanShelfServer = nil
        if let existing {
            await existing.stop(transitionTo: targetState)
        }
        beanShelfState = targetState
    }

    private func startOpenMcpServer() async {
        guard !isTornDown, !isRestoreSuspended, !isBackgroundSuspended else { return }
        if let existing = openMcpServer, await existing.state.isRunning {
            openMcpState = await existing.state
            return
        }
        await stopOpenMcpServer(targetState: .starting)
        await syncAcceptingWrites()
        _ = await openMcpHost.ensureActivePin()
        await openMcpSseHub.start()

        openMcpServerGeneration &+= 1
        let gen = openMcpServerGeneration
        let sid = await openMcpClientStore.serverId()
        let bonjour = config.enableBonjour ? makeOpenMcpBonjourConfig(serverId: sid) : nil
        let serverConfig = HoyiNWHTTPServerConfig(
            serviceKind: .openMcp,
            preferredPort: config.preferredOpenMcpPort ?? wireIdentity.openMcpDefaultPort,
            allowEphemeralFallback: true,
            limits: .openMcp,
            bonjour: bonjour,
            loopbackOnly: config.loopbackOnly
        )
        let weakBox = self.selfBox
        let server = HoyiNWHTTPServer(
            config: serverConfig,
            diagnostics: config.diagnostics,
            onStateChanged: { newState in
                await weakBox.get()?.handleServerStateChange(service: .openMcp, generation: gen, state: newState)
            },
            handler: openMcpHost.makeRequestHandler()
        )
        openMcpServer = server
        do {
            let port = try await server.start()
            if openMcpServerGeneration == gen {
                openMcpState = .running(port: port)
            }
        } catch HoyiNWHTTPServerError.localNetworkPermissionDenied {
            await openMcpSseHub.stop()
            if openMcpServerGeneration == gen {
                openMcpState = .localNetworkPermissionDenied
            }
        } catch {
            await openMcpSseHub.stop()
            if openMcpServerGeneration == gen {
                openMcpState = .failed(String(describing: error))
            }
        }
    }

    private func stopOpenMcpServer(targetState: LanServerState) async {
        openMcpServerGeneration &+= 1
        let existing = openMcpServer
        openMcpServer = nil
        if let existing {
            await existing.stop(transitionTo: targetState)
        }
        openMcpState = targetState
    }

    private func startShotCameraServer() async {
        guard !isTornDown, !isRestoreSuspended, !isBackgroundSuspended else { return }
        if let existing = shotCameraServer, await existing.state.isRunning {
            shotCameraState = await existing.state
            return
        }
        await stopShotCameraServer(targetState: .starting)
        _ = await shotCameraHost.ensureActivePin()

        shotCameraServerGeneration &+= 1
        let gen = shotCameraServerGeneration
        let sid = await shotCameraSecrets.serverId()
        let bonjour = config.enableBonjour ? await makeShotCameraBonjourConfig(serverId: sid) : nil
        let serverConfig = HoyiNWHTTPServerConfig(
            serviceKind: .shotCamera,
            preferredPort: config.preferredShotCameraPort ?? wireIdentity.shotCameraDefaultPort,
            allowEphemeralFallback: true,
            limits: .shotCamera,
            bonjour: bonjour,
            loopbackOnly: config.loopbackOnly
        )
        let weakBox = self.selfBox
        let handler = await shotCameraHost.makeRequestHandler()
        let server = HoyiNWHTTPServer(
            config: serverConfig,
            diagnostics: config.diagnostics,
            onStateChanged: { newState in
                await weakBox.get()?.handleServerStateChange(service: .shotCamera, generation: gen, state: newState)
            },
            handler: handler
        )
        shotCameraServer = server
        do {
            let port = try await server.start()
            if shotCameraServerGeneration == gen {
                shotCameraState = .running(port: port)
            }
        } catch HoyiNWHTTPServerError.localNetworkPermissionDenied {
            if shotCameraServerGeneration == gen {
                shotCameraState = .localNetworkPermissionDenied
            }
        } catch {
            if shotCameraServerGeneration == gen {
                shotCameraState = .failed(String(describing: error))
            }
        }
    }

    private func stopShotCameraServer(targetState: LanServerState) async {
        shotCameraServerGeneration &+= 1
        let existing = shotCameraServer
        shotCameraServer = nil
        if let existing {
            await existing.stop(transitionTo: targetState)
        }
        shotCameraState = targetState
    }

    private func makeBeanShelfBonjourConfig(serverId: String) -> BonjourServiceConfig {
        BonjourServiceConfig(
            serviceKind: .beanShelf,
            protocolVersion: SyncProtocol.protocolVersion,
            serverId: serverId,
            wireIdentity: wireIdentity,
            endpointPath: nil
        )
    }

    private func makeOpenMcpBonjourConfig(serverId: String) -> BonjourServiceConfig {
        BonjourServiceConfig(
            serviceKind: .openMcp,
            protocolVersion: OpenMcpProtocol.pairProtocolVersion,
            serverId: serverId,
            wireIdentity: wireIdentity,
            endpointPath: OpenMcpProtocol.mcpPath
        )
    }

    private func makeShotCameraBonjourConfig(serverId: String) async -> BonjourServiceConfig {
        let caps = await shotCameraHost.currentCapabilities()
        return BonjourServiceConfig(
            serviceKind: .shotCamera,
            protocolVersion: ShotCameraProtocol.protocolVersion,
            serverId: serverId,
            wireIdentity: wireIdentity,
            endpointPath: nil,
            extraTXT: [
                ShotCameraProtocol.txtKind: caps.kind.rawValue,
                ShotCameraProtocol.txtMode: caps.mode.rawValue,
            ]
        )
    }

    private func handleServerStateChange(
        service: LanServiceKind,
        generation: UInt64,
        state: LanServerState
    ) async {
        switch service {
        case .beanShelf:
            guard beanShelfServerGeneration == generation else { return }
            beanShelfState = state
        case .openMcp:
            guard openMcpServerGeneration == generation else { return }
            openMcpState = state
        case .shotCamera:
            guard shotCameraServerGeneration == generation else { return }
            shotCameraState = state
        }
        await notifySnapshotChanged()
    }

    @discardableResult
    private func expireStaleProposalsLocked(reason: String) async -> [OpenMcpProposalInbox.Entry] {
        let catalog = stores.factoryCatalog
        let expired = await proposalInbox.expireStaleProposals(
            customCurveStore: stores.customCurves,
            curveSequenceStore: stores.curveSequences,
            beanInventoryStore: stores.beanInventory,
            beanMetadataStore: stores.beanMetadata,
            brewJournalStore: stores.brewJournal,
            resolveFactory: { id in catalog.curve(id: id) }
        )
        for entry in expired {
            _ = await openMcpHost.emitBusinessEvent(
                type: OpenMcpProtocol.eventProposalResolved,
                proposalId: entry.proposalId,
                summary: .object([
                    "proposalId": .string(entry.proposalId),
                    "domain": .string(entry.domain.wireLowercase),
                    "operation": .string(entry.operation),
                    "status": .string(OpenMcpProposalInbox.Status.expired.wire),
                    "reason": .string(reason),
                ])
            )
        }
        return expired
    }

    private func handleLocalDataMutated(domain: String) async {
        await onLocalDataMutated?(domain)
        await notifySnapshotChanged()
    }

    private func notifySnapshotChanged() async {
        guard let observer = onSnapshotChanged else { return }
        let snap = await currentSnapshot()
        await observer(snap)
    }
}
