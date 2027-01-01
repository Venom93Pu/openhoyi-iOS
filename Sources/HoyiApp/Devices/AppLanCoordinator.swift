import Foundation
import HoyiData
import HoyiDiagnostics
import HoyiNetwork
import HoyiProtocol
import HoyiSession
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// One-shot manual Open MCP client credentials returned immediately on creation for user copy.
/// Never persisted in plaintext; dismissed once the sheet closes.
struct CreatedMcpManualClient: Identifiable, Equatable, Sendable {
    var id: String { record.clientId }

    let record: OpenMcpClientStore.ClientRecord
    let rawToken: String
    let endpointURL: String
    let mcpConfigJSON: String
}

/// `@MainActor @Observable` adapter wrapping `LanEcosystemCoordinator` for SwiftUI views (`DeviceHubWorkbenchView`,
/// `BeanShelfSyncPaneView`, `OpenMcpPaneView`, `OpenMcpProposalInboxView`, `AdaptiveRootShell`), managing
/// `UIApplication.shared.beginBackgroundTask(withName: "OpenHOYI.LanGracefulDrain")` with an expiration safety net.
///
/// Publishes flat, zero-secret UI snapshots with diff-before-assign so idle refreshes emit zero SwiftUI invalidations.
@MainActor
@Observable
final class AppLanCoordinator {
    let runtimeMode: AppRuntimeMode
    let sandbox: StorageSandbox

    @ObservationIgnored let engine: LanEcosystemCoordinator
    @ObservationIgnored private let onIdleTimerEligibilityChanged: @MainActor () -> Void
    @ObservationIgnored private let onLocalDataMutated: @MainActor (String) async -> Void
    @ObservationIgnored private var backgroundDrainWorkTask: Task<Void, Never>?
    #if canImport(UIKit)
    @ObservationIgnored private var backgroundDrainTaskId: UIBackgroundTaskIdentifier = .invalid
    #endif

    // MARK: - Observable Flat UI Snapshot (Zero Raw Secrets)

    private(set) var wireIdentity: LanWireIdentity
    private(set) var displayAlias: String? = nil
    private(set) var lanAddress: LANAddressSnapshot = LANAddressSnapshot(lanIPv4: nil)

    private(set) var beanShelfEnabled: Bool = false
    private(set) var beanShelfState: LanServerState = .stopped
    private(set) var beanShelfServerId: String = ""
    private(set) var beanShelfBoundPort: UInt16? = nil
    private(set) var beanShelfPin: BeanShelfActivePinInfo? = nil
    private(set) var beanShelfQrURI: String? = nil
    private(set) var pendingBeanShelfPairs: [BeanShelfPendingPairRequest] = []
    private(set) var pairedBeanShelfPeers: [BeanShelfPairedPeerInfo] = []
    private(set) var beanShelfLastSyncAtMs: Int64 = 0
    private(set) var beanShelfLastSyncSummary: String = ""
    private(set) var beanShelfRecentLogs: [BeanShelfSyncLogEntry] = []

    private(set) var openMcpEnabled: Bool = false
    private(set) var openMcpState: LanServerState = .stopped
    private(set) var openMcpServerId: String = ""
    private(set) var openMcpBoundPort: UInt16? = nil
    private(set) var openMcpEndpointURL: String? = nil
    private(set) var openMcpPin: OpenMcpServerHost.ActivePinInfo? = nil
    private(set) var openMcpQrURI: String? = nil
    private(set) var pendingMcpPairs: [OpenMcpServerHost.PendingPairRequest] = []
    private(set) var mcpClients: [OpenMcpClientStore.ClientRecord] = []
    private(set) var pendingProposals: [OpenMcpProposalInbox.Entry] = []
    private(set) var allProposals: [OpenMcpProposalInbox.Entry] = []
    private(set) var auditEntries: [OpenMcpAuditLog.Entry] = []
    private(set) var activeSseCount: Int = 0
    private(set) var activeMcpSessionCount: Int = 0

    private(set) var shotCameraEnabled: Bool = false
    private(set) var shotCameraState: LanServerState = .stopped
    private(set) var shotCameraServerId: String = ""
    private(set) var shotCameraBoundPort: UInt16? = nil
    private(set) var shotCameraPin: ShotCameraActivePinInfo? = nil
    private(set) var shotCameraQrURI: String? = nil
    private(set) var pendingShotCameraPairs: [ShotCameraPendingPairRequest] = []
    private(set) var pairedShotCameraPeers: [ShotCameraPairedPeerSummary] = []
    private(set) var shotCameraCompanionActive: Bool = false

    private(set) var hasInFlightWriteTransaction: Bool = false
    private(set) var isAnyServiceRunning: Bool = false
    private(set) var isWriteBarrierActive: Bool = false
    private(set) var isBackupRestoreSuspended: Bool = false
    private(set) var lastErrorMessage: String? = nil

    // MARK: - UI Convenience Computed Projections

    var isMockMode: Bool { runtimeMode == .mock }
    var beanShelfStatus: LanServerState { beanShelfState }
    var openMcpStatus: LanServerState { openMcpState }
    var shotCameraStatus: LanServerState { shotCameraState }
    var effectiveHost: String { lanAddress.effectiveHost }
    var lanIPv4: String? { lanAddress.lanIPv4 }
    var displayName: String { wireIdentity.displayName }

    var pendingAttentionCount: Int {
        pendingBeanShelfPairs.count
            + pendingMcpPairs.count
            + pendingProposals.count
            + pendingShotCameraPairs.count
    }

    var isLocalNetworkPermissionDenied: Bool {
        beanShelfState == .localNetworkPermissionDenied
            || openMcpState == .localNetworkPermissionDenied
            || shotCameraState == .localNetworkPermissionDenied
    }

    init(
        sandbox: StorageSandbox,
        preferencesStore: PreferencesStore,
        credentialVault: any CredentialVault,
        stores: LanDomainStores,
        deviceBridge: any HoyiNetworkDeviceBridge,
        traceStore: TraceStore?,
        serverVersionName: String,
        deviceClass: LanDeviceClass = AppLanCoordinator.currentDeviceClass(),
        enableBonjour: Bool = true,
        onIdleTimerEligibilityChanged: @escaping @MainActor () -> Void,
        onLocalDataMutated: @escaping @MainActor (String) async -> Void
    ) throws {
        self.runtimeMode = sandbox.mode
        self.sandbox = sandbox
        self.wireIdentity = LanWireIdentity.forMode(sandbox.mode, deviceClass: deviceClass, customAlias: nil)
        self.onIdleTimerEligibilityChanged = onIdleTimerEligibilityChanged
        self.onLocalDataMutated = onLocalDataMutated

        let config = LanEcosystemConfig(
            sandbox: sandbox,
            preferencesStore: preferencesStore,
            credentialVault: credentialVault,
            deviceClass: deviceClass,
            serverVersionName: serverVersionName,
            enableBonjour: enableBonjour,
            loopbackOnly: false,
            enableAddressMonitor: true,
            diagnostics: LanDiagnosticRecorder(traceStore: traceStore)
        )
        self.engine = try LanEcosystemCoordinator(
            config: config,
            stores: stores,
            deviceBridge: deviceBridge
        )
    }

    // MARK: - Lifecycle & Scene Phase (`.inactive` vs `.background`)

    func bootstrap(isForeground: Bool) async {
        await engine.setObservers(
            onSnapshotChanged: { [weak self] snapshot in
                await MainActor.run { [weak self] in
                    self?.apply(snapshot: snapshot)
                }
            },
            onLocalDataMutated: { [weak self] domain in
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    Task { @MainActor [weak self] in
                        await self?.onLocalDataMutated(domain)
                    }
                }
            }
        )
        await engine.start(isForeground: isForeground)
        await refreshSnapshot()
    }

    /// Strictly distinguishes `.inactive` (local-network permission prompt / Control Center -> NO-OP)
    /// from `.background` (bounded `UIApplication.shared.beginBackgroundTask` <= 15s graceful drain)
    /// and `.active` (idempotent foreground rebuild when previously suspended).
    func handleScenePhaseChange(isActive: Bool, isBackground: Bool) {
        if isBackground {
            beginBackgroundGracefulDrain()
        } else if isActive {
            cancelBackgroundDrainTaskIfNeeded()
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.engine.handleForegroundActive()
                await self.refreshSnapshot()
            }
        } else {
            // `.inactive`: NEVER tear down active NWListener, Bonjour, or SSE connections.
            return
        }
    }

    private func beginBackgroundGracefulDrain() {
        cancelBackgroundDrainTaskIfNeeded()

        #if canImport(UIKit)
        var taskId: UIBackgroundTaskIdentifier = .invalid
        taskId = UIApplication.shared.beginBackgroundTask(withName: "OpenHOYI.LanGracefulDrain") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.backgroundDrainWorkTask?.cancel()
                self.backgroundDrainWorkTask = nil
                // Expiration safety net: force immediate stop without waiting further.
                await self.engine.handleBackgroundTransition(maxDrainSeconds: 0.1)
                await self.refreshSnapshot()
                self.endBackgroundTaskIfNeeded()
            }
        }
        backgroundDrainTaskId = taskId
        #endif

        backgroundDrainWorkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.engine.handleBackgroundTransition(maxDrainSeconds: 15)
            guard !Task.isCancelled else {
                self.endBackgroundTaskIfNeeded()
                return
            }
            await self.refreshSnapshot()
            self.endBackgroundTaskIfNeeded()
        }
    }

    private func cancelBackgroundDrainTaskIfNeeded() {
        backgroundDrainWorkTask?.cancel()
        backgroundDrainWorkTask = nil
        endBackgroundTaskIfNeeded()
    }

    private func endBackgroundTaskIfNeeded() {
        #if canImport(UIKit)
        if backgroundDrainTaskId != .invalid {
            let idToEnd = backgroundDrainTaskId
            backgroundDrainTaskId = .invalid
            UIApplication.shared.endBackgroundTask(idToEnd)
        }
        #endif
    }

    // MARK: - Backup Export & Restore Concurrency Barriers

    @discardableResult
    func pauseWritesForBackupExport(maxDrainSeconds: Double = 10) async -> Bool {
        let drained = await engine.pauseWritesForBackupExport(maxDrainSeconds: maxDrainSeconds)
        await refreshSnapshot()
        return drained
    }

    func resumeWritesAfterBackupExport() async {
        await engine.resumeWritesAfterBackupExport()
        await refreshSnapshot()
    }

    func prepareForBackupRestore(maxDrainSeconds: Double = 15) async {
        cancelBackgroundDrainTaskIfNeeded()
        await engine.suspendForBackupRestore(maxDrainSeconds: maxDrainSeconds)
        await refreshSnapshot()
    }

    func reloadAfterBackupRestore(isForeground: Bool, updatedStores: LanDomainStores?) async {
        await engine.resumeAfterBackupRestore(isForeground: isForeground, updatedStores: updatedStores)
        await refreshSnapshot()
    }

    func teardownForSandboxSwitch() async {
        cancelBackgroundDrainTaskIfNeeded()
        await engine.teardownForSandboxSwitch()
        await refreshSnapshot()
    }

    func checkHasInFlightWriteTransaction() async -> Bool {
        let busy = await engine.hasInFlightWriteTransaction
        if hasInFlightWriteTransaction != busy {
            hasInFlightWriteTransaction = busy
        }
        return busy
    }

    // MARK: - Service Toggles & Alias Controls

    func setFullSyncDelegate(_ delegate: (any LanFullSyncServerDelegate)?) async {
        await engine.setFullSyncDelegate(delegate)
    }

    func setShotCameraDelegate(_ delegate: (any ShotCameraServerDelegate)?) async {
        await engine.setShotCameraDelegate(delegate)
        await refreshSnapshot()
    }

    func setShotCameraEnabled(_ enabled: Bool) async {
        lastErrorMessage = nil
        do {
            try await engine.setShotCameraEnabled(enabled)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshSnapshot()
    }

    func setShotCameraCompanionActive(_ active: Bool) async {
        await engine.setShotCameraCompanionActive(active)
        await refreshSnapshot()
    }

    func ensureShotCameraPin() async {
        _ = await engine.ensureShotCameraPin()
        await refreshSnapshot()
    }

    func rotateShotCameraPin() async {
        _ = await engine.rotateShotCameraPin()
        await refreshSnapshot()
    }

    func approveShotCameraPairing(pairSessionId: String) async {
        lastErrorMessage = nil
        do {
            _ = try await engine.approveShotCameraPairing(pairSessionId: pairSessionId)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshSnapshot()
    }

    func rejectShotCameraPairing(pairSessionId: String) async {
        _ = await engine.rejectShotCameraPairing(pairSessionId: pairSessionId)
        await refreshSnapshot()
    }

    func revokeShotCameraPeer(clientId: String) async {
        lastErrorMessage = nil
        do {
            _ = try await engine.revokeShotCameraPeer(clientId: clientId)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshSnapshot()
    }

    func setBeanShelfEnabled(_ enabled: Bool) async {
        lastErrorMessage = nil
        do {
            try await engine.setBeanShelfEnabled(enabled)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshSnapshot()
    }

    func setOpenMcpEnabled(_ enabled: Bool) async {
        lastErrorMessage = nil
        do {
            try await engine.setOpenMcpEnabled(enabled)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshSnapshot()
    }

    func setDisplayAlias(_ alias: String?) async {
        lastErrorMessage = nil
        do {
            _ = try await engine.setDisplayAlias(alias)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshSnapshot()
    }

    func refreshNetworkAddress() async {
        _ = await engine.refreshNetworkAddress()
        await refreshSnapshot()
    }

    // MARK: - BeanShelf Interactive Pairing Controls

    func ensureBeanShelfPin() async {
        _ = await engine.ensureBeanShelfPin()
        await refreshSnapshot()
    }

    func rotateBeanShelfPin() async {
        _ = await engine.rotateBeanShelfPin()
        await refreshSnapshot()
    }

    func approveBeanShelfPairing(pairSessionId: String) async {
        lastErrorMessage = nil
        do {
            _ = try await engine.approveBeanShelfPairing(pairSessionId: pairSessionId)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshSnapshot()
    }

    func rejectBeanShelfPairing(pairSessionId: String) async {
        _ = await engine.rejectBeanShelfPairing(pairSessionId: pairSessionId)
        await refreshSnapshot()
    }

    func revokeBeanShelfPeer(peerId: String) async {
        lastErrorMessage = nil
        do {
            _ = try await engine.revokeBeanShelfPeer(peerId: peerId)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshSnapshot()
    }

    // MARK: - Open MCP Interactive Pairing, Clients & Proposals

    func ensureOpenMcpPin() async {
        _ = await engine.ensureOpenMcpPin()
        await refreshSnapshot()
    }

    func rotateOpenMcpPin() async {
        _ = await engine.rotateOpenMcpPin()
        await refreshSnapshot()
    }

    func approveOpenMcpPairing(
        pairSessionId: String,
        grantedScopes: Set<OpenMcpScope> = OpenMcpScope.defaultScopes
    ) async {
        lastErrorMessage = nil
        do {
            _ = try await engine.approveOpenMcpPairing(
                pairSessionId: pairSessionId,
                grantedScopes: grantedScopes
            )
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshSnapshot()
    }

    func rejectOpenMcpPairing(pairSessionId: String) async {
        _ = await engine.rejectOpenMcpPairing(pairSessionId: pairSessionId)
        await refreshSnapshot()
    }

    func createManualMcpClient(
        clientName: String,
        scopes: Set<OpenMcpScope> = OpenMcpScope.defaultScopes
    ) async -> CreatedMcpManualClient? {
        lastErrorMessage = nil
        do {
            let created = try await engine.createManualMcpClient(clientName: clientName, scopes: scopes)
            await refreshSnapshot()
            let host = effectiveHost
            let port = openMcpBoundPort ?? wireIdentity.openMcpDefaultPort
            let endpoint = "http://\(host):\(port)\(OpenMcpProtocol.mcpPath)"
            return CreatedMcpManualClient(
                record: created.record,
                rawToken: created.rawToken,
                endpointURL: endpoint,
                mcpConfigJSON: created.mcpConfigJSON
            )
        } catch {
            lastErrorMessage = error.localizedDescription
            await refreshSnapshot()
            return nil
        }
    }

    func updateMcpClientScopes(clientId: String, scopes: Set<OpenMcpScope>) async {
        lastErrorMessage = nil
        do {
            _ = try await engine.updateMcpClientScopes(clientId: clientId, scopes: scopes)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshSnapshot()
    }

    func revokeMcpClient(clientId: String) async {
        lastErrorMessage = nil
        do {
            _ = try await engine.revokeMcpClient(clientId: clientId)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshSnapshot()
    }

    func dismissProposal(proposalId: String) async {
        _ = await engine.markProposalResolved(
            proposalId: proposalId,
            status: .dismissed,
            reason: "user_dismissed"
        )
        await refreshSnapshot()
    }

    func markProposalAccepted(proposalId: String) async {
        _ = await engine.markProposalResolved(
            proposalId: proposalId,
            status: .accepted,
            reason: "user_saved"
        )
        await refreshSnapshot()
    }

    func markProposalExpired(proposalId: String) async {
        _ = await engine.markProposalResolved(
            proposalId: proposalId,
            status: .expired,
            reason: "source_changed"
        )
        await refreshSnapshot()
    }

    func expireStaleProposals() async {
        _ = await engine.expireStaleProposals()
        await refreshSnapshot()
    }

    func findProposal(proposalId: String) async -> OpenMcpProposalInbox.Entry? {
        await engine.findProposal(proposalId: proposalId)
    }

    func clearErrorBanner() {
        lastErrorMessage = nil
    }

    // MARK: - Device Telemetry & Shot Event Forwarding

    func updateDeviceBridge(_ bridge: any HoyiNetworkDeviceBridge) async {
        await engine.updateDeviceBridge(bridge)
    }

    func observeDeviceTelemetry(_ source: McpLiveTelemetrySourceSnapshot) async {
        await engine.observeDeviceTelemetry(source)
    }

    func emitShotCompleted(
        shotId: String,
        curveId: String,
        curveName: String? = nil,
        elapsedMs: Int64,
        finalWeightHundredths: Int? = nil,
        beanId: String? = nil,
        beanName: String? = nil,
        doseMg: Int64? = nil
    ) async {
        await engine.emitShotCompleted(
            shotId: shotId,
            curveId: curveId,
            curveName: curveName,
            elapsedMs: elapsedMs,
            finalWeightHundredths: finalWeightHundredths,
            beanId: beanId,
            beanName: beanName,
            doseMg: doseMg
        )
    }

    func emitShotUpdated(shotId: String, notesSummary: String? = nil) async {
        await engine.emitShotUpdated(shotId: shotId, notesSummary: notesSummary)
    }

    func emitShotReverted(shotId: String, reason: String? = nil) async {
        await engine.emitShotReverted(shotId: shotId, reason: reason)
    }

    func refreshSnapshot() async {
        let snapshot = await engine.currentSnapshot()
        apply(snapshot: snapshot)
    }

    // MARK: - Diff-Before-Assign Snapshot Application

    private func apply(snapshot: LanEcosystemSnapshot) {
        let previousRunning = isAnyServiceRunning

        if wireIdentity != snapshot.wireIdentity { wireIdentity = snapshot.wireIdentity }
        if displayAlias != snapshot.displayAlias { displayAlias = snapshot.displayAlias }
        if lanAddress != snapshot.lanAddress { lanAddress = snapshot.lanAddress }

        if beanShelfEnabled != snapshot.beanShelfEnabled { beanShelfEnabled = snapshot.beanShelfEnabled }
        if beanShelfState != snapshot.beanShelfState { beanShelfState = snapshot.beanShelfState }
        if beanShelfServerId != snapshot.beanShelfServerId { beanShelfServerId = snapshot.beanShelfServerId }
        if beanShelfBoundPort != snapshot.beanShelfBoundPort { beanShelfBoundPort = snapshot.beanShelfBoundPort }
        if beanShelfPin != snapshot.beanShelfPin { beanShelfPin = snapshot.beanShelfPin }
        if beanShelfQrURI != snapshot.beanShelfQrURI { beanShelfQrURI = snapshot.beanShelfQrURI }
        if pendingBeanShelfPairs != snapshot.pendingBeanShelfPairs { pendingBeanShelfPairs = snapshot.pendingBeanShelfPairs }
        if pairedBeanShelfPeers != snapshot.pairedBeanShelfPeers { pairedBeanShelfPeers = snapshot.pairedBeanShelfPeers }
        if beanShelfLastSyncAtMs != snapshot.beanShelfLastSyncAtMs { beanShelfLastSyncAtMs = snapshot.beanShelfLastSyncAtMs }
        if beanShelfLastSyncSummary != snapshot.beanShelfLastSyncSummary { beanShelfLastSyncSummary = snapshot.beanShelfLastSyncSummary }
        if beanShelfRecentLogs != snapshot.beanShelfRecentLogs { beanShelfRecentLogs = snapshot.beanShelfRecentLogs }

        if openMcpEnabled != snapshot.openMcpEnabled { openMcpEnabled = snapshot.openMcpEnabled }
        if openMcpState != snapshot.openMcpState { openMcpState = snapshot.openMcpState }
        if openMcpServerId != snapshot.openMcpServerId { openMcpServerId = snapshot.openMcpServerId }
        if openMcpBoundPort != snapshot.openMcpBoundPort { openMcpBoundPort = snapshot.openMcpBoundPort }
        if openMcpEndpointURL != snapshot.openMcpEndpointURL { openMcpEndpointURL = snapshot.openMcpEndpointURL }
        if openMcpPin != snapshot.openMcpPin { openMcpPin = snapshot.openMcpPin }
        if openMcpQrURI != snapshot.openMcpQrURI { openMcpQrURI = snapshot.openMcpQrURI }
        if pendingMcpPairs != snapshot.pendingMcpPairs { pendingMcpPairs = snapshot.pendingMcpPairs }
        if mcpClients != snapshot.mcpClients { mcpClients = snapshot.mcpClients }
        if pendingProposals != snapshot.pendingProposals { pendingProposals = snapshot.pendingProposals }
        if allProposals != snapshot.allProposals { allProposals = snapshot.allProposals }
        if auditEntries != snapshot.auditEntries { auditEntries = snapshot.auditEntries }
        if activeSseCount != snapshot.activeSseCount { activeSseCount = snapshot.activeSseCount }
        if activeMcpSessionCount != snapshot.activeMcpSessionCount { activeMcpSessionCount = snapshot.activeMcpSessionCount }

        if shotCameraEnabled != snapshot.shotCameraEnabled { shotCameraEnabled = snapshot.shotCameraEnabled }
        if shotCameraState != snapshot.shotCameraState { shotCameraState = snapshot.shotCameraState }
        if shotCameraServerId != snapshot.shotCameraServerId { shotCameraServerId = snapshot.shotCameraServerId }
        if shotCameraBoundPort != snapshot.shotCameraBoundPort { shotCameraBoundPort = snapshot.shotCameraBoundPort }
        if shotCameraPin != snapshot.shotCameraPin { shotCameraPin = snapshot.shotCameraPin }
        if shotCameraQrURI != snapshot.shotCameraQrURI { shotCameraQrURI = snapshot.shotCameraQrURI }
        if pendingShotCameraPairs != snapshot.pendingShotCameraPairs { pendingShotCameraPairs = snapshot.pendingShotCameraPairs }
        if pairedShotCameraPeers != snapshot.pairedShotCameraPeers { pairedShotCameraPeers = snapshot.pairedShotCameraPeers }
        if shotCameraCompanionActive != snapshot.shotCameraCompanionActive { shotCameraCompanionActive = snapshot.shotCameraCompanionActive }

        if hasInFlightWriteTransaction != snapshot.hasInFlightWriteTransaction {
            hasInFlightWriteTransaction = snapshot.hasInFlightWriteTransaction
        }
        if isAnyServiceRunning != snapshot.isAnyServiceRunning {
            isAnyServiceRunning = snapshot.isAnyServiceRunning
        }
        if isWriteBarrierActive != snapshot.isWriteBarrierActive {
            isWriteBarrierActive = snapshot.isWriteBarrierActive
        }
        if isBackupRestoreSuspended != snapshot.isBackupRestoreSuspended {
            isBackupRestoreSuspended = snapshot.isBackupRestoreSuspended
        }

        if previousRunning != snapshot.isAnyServiceRunning {
            onIdleTimerEligibilityChanged()
        }
    }

    static func currentDeviceClass() -> LanDeviceClass {
        #if canImport(UIKit)
        return UIDevice.current.userInterfaceIdiom == .phone ? .iPhone : .iPad
        #else
        return .iPad
        #endif
    }
}
