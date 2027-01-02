@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import HoyiData
import HoyiDiagnostics
import HoyiNetwork
import Observation

/// `@MainActor @Observable` coordinator owning extraction video capture lifecycle,
/// multi-source camera orchestration (`LocalAVShotCameraSource`, `RemoteHttpShotCameraSource`,
/// `MockShotCameraSource`), local rolling cache (`ShotMediaStore`), Bonjour `_openhoyi-cam._tcp`
/// discovery, and non-backed-up local camera preferences (`shot_camera_v1`).
///
/// Hardware safety invariant: holds strictly ZERO BLE write handles (`GattQueue` /
/// `ExtractionController` / `LiveRuntimeBridge` / `CentralManagerCoordinator`). All extraction
/// lifecycle notifications enter asynchronously as fire-and-forget read-only events.
@MainActor
@Observable
final class ShotCaptureCoordinator {
    static let preferencesGroup = "shot_camera_v1"

    private enum PrefKey {
        static let mode = "mode"
        static let resolution = "resolution"
        static let quotaMaxClips = "quota_max_clips"
        static let quotaMaxBytes = "quota_max_bytes"
        static let activeRemoteEndpointId = "active_remote_endpoint_id"
        static let manualOpenCamerasJSON = "manual_open_cameras_json"
        static let autoAttachDeepReview = "auto_attach_deep_review"
        static let preferredLensId = "preferred_lens_id"
        static let preferredTorchLevel = "preferred_torch_level"
        static let streamAlignmentRoisJSON = "stream_alignment_rois_json"
    }

    private struct ActiveCaptureBinding {
        let shotId: String
        let clipId: String
        let startedAtMs: Int64
        let ack: ShotCameraStartAck
        let source: any ShotCameraSource
    }

    let runtimeMode: AppRuntimeMode
    let sandbox: StorageSandbox
    let mediaStore: ShotMediaStore

    @ObservationIgnored private let preferencesStore: PreferencesStore
    @ObservationIgnored private let secretsStore: ShotCameraSecretsStore
    @ObservationIgnored private let peerBrowser: ShotCameraPeerBrowser
    @ObservationIgnored private let client: ShotCameraClient
    @ObservationIgnored private let traceStore: TraceStore?
    @ObservationIgnored private let localSource: LocalAVShotCameraSource?
    @ObservationIgnored private let mockSource: MockShotCameraSource?
    @ObservationIgnored private var remoteSource: RemoteHttpShotCameraSource?
    @ObservationIgnored private var localServerDelegate: LocalCompanionServerDelegate?
    @ObservationIgnored private var mockServerDelegate: MockShotCameraServerDelegate?

    @ObservationIgnored private var sessionTracker = ShotCaptureSessionTracker()
    @ObservationIgnored private var activeCapture: ActiveCaptureBinding?
    @ObservationIgnored private var captureSerialTail: Task<Void, Never>?
    @ObservationIgnored private var tailDeadlineTask: Task<Void, Never>?
    @ObservationIgnored private var elapsedTimerTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightFinalizeShotIds: Set<String> = []
    @ObservationIgnored private var clipReadyWaiters: [String: [(id: UUID, continuation: CheckedContinuation<ShotMediaRecord?, Never>)]] = [:]
    @ObservationIgnored private var recordingStartedMonoDate: Date?
    @ObservationIgnored private var activeCaptureGeneration: UInt64 = 0
    @ObservationIgnored private var isShutdown: Bool = false
    /// Invoked non-blockingly when a newly captured clip finishes saving on disk so `AppShellStore`
    /// can attempt high-confidence visual auto-alignment against saved shot telemetry.
    @ObservationIgnored var onClipReadyForAutoAlign: (@MainActor (ShotMediaRecord, URL) -> Void)?

    // MARK: - Observable UI State (Flat, Zero Secrets)

    private(set) var mode: ShotCameraMode = .off
    private(set) var resolution: ShotCameraResolutionPreset = .p720
    private(set) var quota: ShotMediaQuota = .default
    private(set) var storageUsage: ShotMediaStorageUsage
    private(set) var discoveredPeers: [DiscoveredShotCameraHost] = []
    private(set) var isDiscoveringPeers: Bool = false
    private(set) var isLocalNetworkPermissionDenied: Bool = false
    private(set) var pairedHosts: [ShotCameraPairedHost] = []
    /// Per-source remembered stream ROI (`sourceKind.rawValue -> ShotVideoStreamRoi`) persisted in
    /// local non-backed-up `shot_camera_v1` so fixed countertop tripods lock onto the portafilter automatically.
    private(set) var streamAlignmentRois: [String: ShotVideoStreamRoi] = [:]
    private(set) var manualOpenCameras: [ShotCameraManualEndpointConfig] = []
    private(set) var activeRemoteEndpointId: String? = nil

    private(set) var isRecording: Bool = false
    private(set) var recordingShotId: String? = nil
    private(set) var recordingElapsedSeconds: Int = 0
    private(set) var isInPostStopTail: Bool = false
    private(set) var isTransferring: Bool = false
    private(set) var transferProgress: Double? = nil
    private(set) var lastErrorNotice: String? = nil

    private(set) var previewSnapshotData: Data? = nil
    private(set) var previewSnapshotUpdatedAtMs: Int64? = nil
    private(set) var isRefreshingPreview: Bool = false
    private(set) var framingState: ShotCameraFramingState = .default
    private(set) var cameraPermissionDenied: Bool = false

    private(set) var remoteCompanionServerState: ShotCameraServerRuntimeState? = nil
    private(set) var remoteCompanionActive: Bool? = nil
    private(set) var remoteCompanionBatteryPercent: Int? = nil

    private(set) var autoAttachShotVideoInDeepReview: Bool = true
    private(set) var mediaRecordsByShotId: [String: ShotMediaRecord] = [:]

    // MARK: - Convenience Projections for Wave 2B UI

    var isMockMode: Bool { runtimeMode == .mock }
    var isCaptureEnabled: Bool { mode != .off }

    /// Live `AVCaptureSession` exposed for SwiftUI `AVCaptureVideoPreviewLayer` in `.live` mode (`nil` in `.mock`).
    var localCaptureSession: AVCaptureSession? {
        localSource?.captureSession
    }

    func attachLocalPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        localSource?.attachPreviewLayer(layer)
    }

    func detachLocalPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        localSource?.detachPreviewLayer(layer)
    }

    var activePairedHost: ShotCameraPairedHost? {
        guard let activeRemoteEndpointId else { return nil }
        return pairedHosts.first(where: { $0.serverId == activeRemoteEndpointId })
    }

    var activeManualOpenCamera: ShotCameraManualEndpointConfig? {
        guard let activeRemoteEndpointId else { return nil }
        return manualOpenCameras.first(where: { $0.id == activeRemoteEndpointId })
    }

    var activeRemoteDisplayName: String? {
        if let paired = activePairedHost {
            return paired.deviceName.isEmpty ? paired.serverId : paired.deviceName
        }
        if let manual = activeManualOpenCamera {
            return manual.displayName.isEmpty ? "\(manual.host):\(manual.port)" : manual.displayName
        }
        return nil
    }

    var activeRemoteEndpointKind: ShotCameraDeviceKind? {
        if let paired = activePairedHost { return paired.kind }
        if activeManualOpenCamera != nil { return .openCamera }
        return nil
    }

    /// True when the currently selected manual open camera has no Bearer token configured
    /// (used by DeviceHub settings UI to surface the trusted-LAN inline advisory).
    var activeRemoteHasMissingTokenWarning: Bool {
        guard let manual = activeManualOpenCamera else { return false }
        return !manual.hasBearerToken
    }

    var pendingDownloadShotIds: [String] {
        mediaRecordsByShotId.values
            .filter { $0.transferState == .pendingDownload }
            .sorted { $0.createdAtMs > $1.createdAtMs }
            .map(\.shotId)
    }

    // MARK: - Initialization

    init(
        sandbox: StorageSandbox,
        mediaStore: ShotMediaStore,
        preferencesStore: PreferencesStore,
        credentialVault: any CredentialVault,
        traceStore: TraceStore? = nil
    ) throws {
        self.runtimeMode = sandbox.mode
        self.sandbox = sandbox
        self.mediaStore = mediaStore
        self.preferencesStore = preferencesStore
        self.secretsStore = try ShotCameraSecretsStore(vault: credentialVault)
        self.peerBrowser = ShotCameraPeerBrowser()
        self.client = ShotCameraClient()
        self.traceStore = traceStore
        self.storageUsage = ShotMediaStorageUsage(
            totalClipCount: 0,
            readyClipCount: 0,
            pendingClipCount: 0,
            pinnedClipCount: 0,
            totalBytes: 0,
            pinnedBytes: 0,
            unpinnedBytes: 0,
            quota: .default
        )

        if sandbox.mode == .mock {
            self.localSource = nil
            self.mockSource = MockShotCameraSource(sandbox: sandbox)
        } else {
            self.localSource = LocalAVShotCameraSource(sandbox: sandbox)
            self.mockSource = nil
        }

        self.remoteSource = RemoteHttpShotCameraSource(
            client: self.client,
            sandbox: sandbox,
            endpointProvider: { [weak self] in
                await self?.resolveSelectedRemoteEndpoint()
            },
            onDownloadProgress: { [weak self] progress in
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if progress.totalBytes > 0 {
                        let ratio = min(1.0, max(0.0, Double(progress.bytesReceived) / Double(progress.totalBytes)))
                        self.transferProgress = ratio
                    }
                }
            }
        )
    }

    // MARK: - Bootstrap & Teardown

    func bootstrap(excludeServerId: String? = nil) async {
        isShutdown = false
        await loadLocalPreferences()
        await mediaStore.updateQuotaBestEffort(quota)
        await refreshMediaSnapshots()
        await refreshPairedHosts()
        await refreshFramingState()

        if mode == .remoteCompanion && runtimeMode == .live {
            await startPeerDiscovery(excludeServerId: excludeServerId)
        }
    }

    func shutdownForSandboxSwitch() async {
        isShutdown = true
        await cancelAllForBackupRestore()
        await stopPeerDiscovery()
        await stopLocalPreview()
        await localServerDelegate?.clearSpoolForSandboxOrRestore()
        await mockServerDelegate?.clearSpoolForSandboxOrRestore()
        failAllClipReadyWaiters()
    }

    func makeServerDelegate(
        onRecordingStateChanged: (@Sendable (Bool, String?) async -> Void)? = nil
    ) -> any ShotCameraServerDelegate {
        if runtimeMode == .mock, let mockSource {
            let delegate = MockShotCameraServerDelegate(
                mockSource: mockSource,
                sandbox: sandbox,
                onRecordingStateChanged: onRecordingStateChanged
            )
            mockServerDelegate = delegate
            return delegate
        }
        if let localSource {
            let delegate = LocalCompanionServerDelegate(
                source: localSource,
                sandbox: sandbox,
                onRecordingStateChanged: onRecordingStateChanged
            )
            localServerDelegate = delegate
            return delegate
        }
        return UnavailableShotCameraServerDelegate()
    }

    // MARK: - Settings & Preferences (`shot_camera_v1`, Non-Backed-Up Local Group)

    func setMode(_ newMode: ShotCameraMode) async {
        guard mode != newMode else { return }
        lastErrorNotice = nil
        cameraPermissionDenied = false

        if newMode == .local && runtimeMode == .live {
            let granted = await LocalAVShotCameraSource.requestVideoAccessIfNeeded()
            if !granted {
                cameraPermissionDenied = true
                lastErrorNotice = "Camera permission is required for local shot recording."
                return
            }
        }

        mode = newMode
        await persistLocalPreferences()

        if newMode == .remoteCompanion && runtimeMode == .live {
            await startPeerDiscovery()
            _ = await refreshRemoteEndpointInfo()
        } else {
            await stopPeerDiscovery()
            remoteCompanionServerState = nil
            remoteCompanionActive = nil
            remoteCompanionBatteryPercent = nil
        }

        if newMode != .local {
            await stopLocalPreview()
        }
        await refreshFramingState()
    }

    func setResolution(_ newResolution: ShotCameraResolutionPreset) async {
        guard resolution != newResolution else { return }
        resolution = newResolution
        await persistLocalPreferences()
    }

    func updateQuota(_ newQuota: ShotMediaQuota) async {
        let clamped = ShotMediaQuota(
            maxClipCount: max(1, newQuota.maxClipCount),
            maxTotalBytes: max(50 * 1024 * 1024, newQuota.maxTotalBytes)
        )
        quota = clamped
        await persistLocalPreferences()
        do {
            try await mediaStore.updateQuota(clamped)
        } catch {
            lastErrorNotice = error.localizedDescription
        }
        await refreshMediaSnapshots()
    }

    func setAutoAttachShotVideoInDeepReview(_ enabled: Bool) async {
        guard autoAttachShotVideoInDeepReview != enabled else { return }
        autoAttachShotVideoInDeepReview = enabled
        await persistLocalPreferences()
    }

    func clearErrorNotice() {
        lastErrorNotice = nil
    }

    func markCameraPermissionDenied() {
        cameraPermissionDenied = true
    }

    // MARK: - Local Preview & Optical Framing Controls

    func startLocalPreview() async -> Bool {
        cameraPermissionDenied = false
        if runtimeMode == .mock {
            await refreshFramingState()
            await refreshPreviewSnapshot()
            return true
        }
        guard let localSource else { return false }
        let ok = await localSource.startPreviewSession(resolution: resolution)
        if !ok && LocalAVShotCameraSource.authorizationStatus() != .authorized {
            cameraPermissionDenied = true
        }
        await refreshFramingState()
        return ok
    }

    func stopLocalPreview() async {
        guard let localSource else { return }
        await localSource.stopPreviewSessionIfIdle()
        await refreshFramingState()
    }

    func selectLens(_ wireId: String) async {
        if let localSource {
            framingState = await localSource.selectLens(wireId)
        } else if let mockSource {
            framingState = await mockSource.selectLens(wireId)
            await refreshPreviewSnapshot()
        } else {
            framingState.selectedLensId = wireId
        }
        await persistLocalPreferences()
    }

    func focusAndExpose(at normalizedPoint: CGPoint, lock: Bool) async {
        if let localSource {
            framingState = await localSource.focusAndExpose(at: normalizedPoint, lock: lock)
        } else if let mockSource {
            framingState = await mockSource.focusAndExpose(at: normalizedPoint, lock: lock)
        }
    }

    func setFocusAndExposureLocked(_ locked: Bool) async {
        if let localSource {
            framingState = await localSource.setFocusAndExposureLocked(locked)
        } else if let mockSource {
            framingState = await mockSource.setFocusAndExposureLocked(locked)
        }
    }

    func setTorchLevel(_ level: ShotCameraTorchLevel) async {
        if let localSource {
            framingState = await localSource.setTorchLevel(level)
        } else if let mockSource {
            framingState = await mockSource.setTorchLevel(level)
            await refreshPreviewSnapshot()
        } else {
            framingState.torchLevel = level
        }
        await persistLocalPreferences()
    }

    func refreshPreviewSnapshot(options: ShotCameraPreviewOptions? = nil) async {
        guard !isRefreshingPreview else { return }
        isRefreshingPreview = true
        defer { isRefreshingPreview = false }
        lastErrorNotice = nil

        let effectiveOptions = options ?? ShotCameraPreviewOptions(
            lens: framingState.selectedLensId,
            torch: framingState.torchLevel,
            focusPoint: framingState.focusPoint,
            maxWidth: 960
        )

        guard let source = resolvePreviewSource() else {
            lastErrorNotice = "No camera source available."
            return
        }

        do {
            let data = try await source.capturePreviewSnapshot(options: effectiveOptions)
            previewSnapshotData = data
            previewSnapshotUpdatedAtMs = Self.wallNowMs()
        } catch ShotCameraSourceError.permissionDenied {
            cameraPermissionDenied = true
            lastErrorNotice = "Camera permission denied."
        } catch {
            lastErrorNotice = error.localizedDescription
        }
    }

    @discardableResult
    func refreshRemoteEndpointInfo() async -> ShotCameraInfoResponse? {
        guard runtimeMode == .live,
              let endpoint = await resolveSelectedRemoteEndpoint() else {
            remoteCompanionServerState = nil
            remoteCompanionActive = nil
            remoteCompanionBatteryPercent = nil
            return nil
        }

        do {
            let info = try await client.fetchInfo(endpoint: endpoint)
            remoteCompanionServerState = info.state
            remoteCompanionActive = info.companionActive
            remoteCompanionBatteryPercent = info.batteryPercent
            let remoteLenses = info.lenses.map { wire in
                ShotCameraLensOption(
                    wireId: wire,
                    displayName: wire.replacingOccurrences(of: "x", with: "×")
                )
            }
            if mode == .remoteCompanion {
                framingState = ShotCameraFramingState(
                    selectedLensId: framingState.selectedLensId ?? remoteLenses.first?.wireId,
                    torchLevel: framingState.torchLevel,
                    isFocusAndExposureLocked: false,
                    focusPoint: framingState.focusPoint,
                    availableLenses: remoteLenses,
                    supportsTorch: info.supportsTorch,
                    supportsFocusLock: false,
                    activeSourceKind: info.mode == .snapshotBridge
                        ? .openCameraSnapshotBridge
                        : (info.kind == .iphoneCompanion ? .iphoneCompanion : .openCamera)
                )
            }
            return info
        } catch {
            remoteCompanionServerState = nil
            remoteCompanionActive = nil
            remoteCompanionBatteryPercent = nil
            return nil
        }
    }

    // MARK: - Bonjour Peer Discovery, Pairing & Open Dev Cameras

    func startPeerDiscovery(excludeServerId: String? = nil) async {
        // Strict Mock sandbox isolation: never browse real LAN devices in Mock mode.
        guard runtimeMode == .live else {
            discoveredPeers = []
            isDiscoveringPeers = false
            isLocalNetworkPermissionDenied = false
            return
        }

        let expectedBuildType = LanWireIdentity.liveServerBuildType
        isDiscoveringPeers = true
        await peerBrowser.start(
            excludeServerId: excludeServerId,
            expectedBuildType: expectedBuildType,
            onHostsChanged: { [weak self] hosts in
                await MainActor.run { [weak self] in
                    guard let self, !self.isShutdown else { return }
                    if self.discoveredPeers != hosts {
                        self.discoveredPeers = hosts
                    }
                    Task { @MainActor [weak self] in
                        await self?.reconcileDiscoveredPeerEndpoints(hosts)
                    }
                }
            },
            onPermissionDeniedChanged: { [weak self] denied in
                await MainActor.run { [weak self] in
                    guard let self, !self.isShutdown else { return }
                    if self.isLocalNetworkPermissionDenied != denied {
                        self.isLocalNetworkPermissionDenied = denied
                    }
                }
            }
        )
    }

    func stopPeerDiscovery() async {
        await peerBrowser.stop()
        isDiscoveringPeers = false
        discoveredPeers = []
        isLocalNetworkPermissionDenied = false
    }

    @discardableResult
    func pairRemotePeer(
        host: String,
        port: Int,
        pin: String,
        clientDeviceName: String
    ) async throws -> ShotCameraPairedHost {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        try ensureHostAllowedForCurrentMode(trimmedHost)
        let localClientId = await secretsStore.localClientId()
        let appId = runtimeMode == .mock ? LanWireIdentity.mockServerAppId : LanWireIdentity.liveServerAppId
        let endpoint = ShotCameraEndpoint(
            host: trimmedHost,
            port: port,
            kind: .iphoneCompanion,
            mode: .clip,
            auth: .none
        )
        let paired = try await client.pairWithPin(
            endpoint: endpoint,
            pin: pin,
            clientDeviceName: clientDeviceName,
            clientId: localClientId,
            clientAppId: appId
        )
        try await secretsStore.savePairedHost(paired)
        await refreshPairedHosts()
        await selectRemoteEndpoint(id: paired.serverId)
        lastErrorNotice = nil
        return paired
    }

    @discardableResult
    func pairRemotePeer(
        fromQRPayload payload: ShotCameraPairingQRPayload,
        clientDeviceName: String
    ) async throws -> ShotCameraPairedHost {
        try await pairRemotePeer(
            host: payload.host,
            port: payload.port,
            pin: payload.pin,
            clientDeviceName: clientDeviceName
        )
    }

    func requestManualPairRemotePeer(
        host: String,
        port: Int,
        clientDeviceName: String
    ) async throws -> ShotCameraPairPollResponse {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        try ensureHostAllowedForCurrentMode(trimmedHost)
        let localClientId = await secretsStore.localClientId()
        let appId = runtimeMode == .mock ? LanWireIdentity.mockServerAppId : LanWireIdentity.liveServerAppId
        let endpoint = ShotCameraEndpoint(
            host: trimmedHost,
            port: port,
            kind: .iphoneCompanion,
            mode: .clip,
            auth: .none
        )
        return try await client.requestManualPair(
            endpoint: endpoint,
            clientId: localClientId,
            clientAppId: appId,
            clientDeviceName: clientDeviceName
        )
    }

    func pollManualPairStatus(
        host: String,
        port: Int,
        pairSessionId: String
    ) async throws -> ShotCameraPairedHost? {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        try ensureHostAllowedForCurrentMode(trimmedHost)
        let localClientId = await secretsStore.localClientId()
        let endpoint = ShotCameraEndpoint(
            host: trimmedHost,
            port: port,
            kind: .iphoneCompanion,
            mode: .clip,
            auth: .none
        )
        let poll = try await client.pollPairStatus(
            endpoint: endpoint,
            clientId: localClientId,
            pairSessionId: pairSessionId
        )
        guard poll.status == SyncProtocol.pairStatusApproved,
              let authToken = poll.authToken, !authToken.isEmpty else {
            return nil
        }

        let info = try? await client.fetchInfo(endpoint: endpoint)
        let resolvedServerId = poll.serverId ?? info?.serverId ?? "\(trimmedHost):\(port)"
        let resolvedName = poll.deviceName ?? info?.deviceName ?? resolvedServerId
        let now = Self.wallNowMs()
        let paired = ShotCameraPairedHost(
            serverId: resolvedServerId,
            deviceName: resolvedName,
            host: trimmedHost,
            port: port,
            kind: info?.kind ?? .iphoneCompanion,
            mode: info?.mode ?? .clip,
            clientId: localClientId,
            authToken: authToken,
            serverAppId: info?.serverAppId ?? "",
            serverBuildType: info?.serverBuildType ?? "",
            pairedAtMs: now,
            lastConnectedAtMs: now
        )
        try await secretsStore.savePairedHost(paired)
        await refreshPairedHosts()
        await selectRemoteEndpoint(id: paired.serverId)
        lastErrorNotice = nil
        return paired
    }

    func removePairedHost(serverId: String) async {
        _ = try? await secretsStore.removePairedHost(serverId: serverId)
        await refreshPairedHosts()
        if activeRemoteEndpointId == serverId {
            activeRemoteEndpointId = pairedHosts.first?.serverId ?? manualOpenCameras.first?.id
            await persistLocalPreferences()
        }
    }

    @discardableResult
    func addManualOpenCamera(
        displayName: String,
        host: String,
        port: Int,
        mode: ShotCameraCaptureMode = .clip,
        bearerToken: String? = nil
    ) async throws -> ShotCameraManualEndpointConfig {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ShotCameraLanAddressPolicy.isAllowedPrivateHost(trimmedHost) else {
            throw ShotCameraClientError.disallowedHost(trimmedHost)
        }
        guard (1...65_535).contains(port) else {
            throw ShotCameraClientError.invalidPort(port)
        }

        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let config = ShotCameraManualEndpointConfig(
            displayName: trimmedName.isEmpty ? "\(trimmedHost):\(port)" : trimmedName,
            host: trimmedHost,
            port: port,
            mode: mode,
            hasBearerToken: !trimmedToken.isEmpty,
            createdAtMs: Self.wallNowMs()
        )

        if !trimmedToken.isEmpty {
            try await secretsStore.saveBearerToken(trimmedToken, forEndpointId: config.id)
        }
        manualOpenCameras.append(config)
        activeRemoteEndpointId = config.id
        await persistLocalPreferences()
        _ = await refreshRemoteEndpointInfo()
        return config
    }

    func removeManualOpenCamera(id: String) async {
        manualOpenCameras.removeAll { $0.id == id }
        try? await secretsStore.deleteBearerToken(forEndpointId: id)
        if activeRemoteEndpointId == id {
            activeRemoteEndpointId = pairedHosts.first?.serverId ?? manualOpenCameras.first?.id
        }
        await persistLocalPreferences()
    }

    func selectRemoteEndpoint(id: String?) async {
        activeRemoteEndpointId = id
        await persistLocalPreferences()
        _ = await refreshRemoteEndpointInfo()
    }

    // MARK: - Media Record Queries & Mutations (Task 9 History & AI)

    func record(forShotId shotId: String) -> ShotMediaRecord? {
        mediaRecordsByShotId[shotId]
    }

    func videoFileURL(forShotId shotId: String) -> URL? {
        guard let rec = mediaRecordsByShotId[shotId], rec.transferState == .ready else {
            return nil
        }
        return mediaStore.videoFileURL(forShotId: shotId)
    }

    func keyframeSheetURL(forShotId shotId: String) -> URL? {
        mediaStore.keyframeSheetURL(forShotId: shotId)
    }

    func keyframeDetailURL(forShotId shotId: String, index: Int) -> URL? {
        mediaStore.keyframeDetailURL(forShotId: shotId, index: index)
    }

    @discardableResult
    func setPinned(_ pinned: Bool, forShotId shotId: String) async throws -> ShotMediaRecord {
        let updated = try await mediaStore.setPinned(pinned, forShotId: shotId)
        await refreshMediaSnapshots()
        return updated
    }

    @discardableResult
    func updateManualOffset(
        adjustMs: Int64,
        markCalibrated: Bool,
        alignmentMethod: ShotMediaAlignmentMethod? = nil,
        autoAlignConfidence: Double? = nil,
        forShotId shotId: String
    ) async throws -> ShotMediaRecord {
        let updated = try await mediaStore.updateManualOffset(
            adjustMs: adjustMs,
            markCalibrated: markCalibrated,
            alignmentMethod: alignmentMethod,
            autoAlignConfidence: autoAlignConfidence,
            forShotId: shotId
        )
        await refreshMediaSnapshots()
        return updated
    }

    @discardableResult
    func updateDisplayRotation(
        degrees: Int,
        forShotId shotId: String
    ) async throws -> ShotMediaRecord {
        let updated = try await mediaStore.updateDisplayRotation(
            degrees: degrees,
            forShotId: shotId
        )
        await refreshMediaSnapshots()
        return updated
    }

    func deleteMedia(forShotId shotId: String) async {
        try? await mediaStore.deleteMedia(forShotId: shotId)
        await refreshMediaSnapshots()
    }

    @discardableResult
    func pruneUnpinnedNow() async -> Int {
        let removed = (try? await mediaStore.pruneUnpinnedNow()) ?? 0
        await refreshMediaSnapshots()
        return removed
    }

    /// Retries downloading a `.pendingDownload` clip from its remote companion/open-camera host.
    @discardableResult
    func retryPendingDownload(forShotId shotId: String) async -> Bool {
        guard let existing = mediaRecordsByShotId[shotId],
              existing.transferState == .pendingDownload || existing.transferState == .failed,
              let clipId = existing.remoteClipId ?? (existing.clipId.isEmpty ? nil : existing.clipId) else {
            return false
        }

        guard let remoteSource,
              let endpoint = await resolveEndpointForPendingRetry(peerId: existing.remotePeerId) else {
            lastErrorNotice = "Remote camera peer is unavailable for retry."
            return false
        }
        if runtimeMode == .mock && endpoint.host != "127.0.0.1" {
            lastErrorNotice = "Mock mode blocks real LAN camera transfers."
            return false
        }

        isTransferring = true
        transferProgress = 0
        lastErrorNotice = nil
        defer {
            isTransferring = false
            transferProgress = nil
        }

        do {
            let completed = try await remoteSource.retryPendingDownload(
                forShotId: shotId,
                clipId: clipId,
                endpoint: endpoint,
                previousRecord: existing
            )
            await persistCompletedClip(completed)
            return mediaRecordsByShotId[shotId]?.transferState == .ready
        } catch {
            var updated = existing
            updated.lastError = error.localizedDescription
            _ = try? await mediaStore.savePendingRecord(updated)
            lastErrorNotice = error.localizedDescription
            await refreshMediaSnapshots()
            return false
        }
    }

    /// Bounded wait for Task 9 opt-in visual auto-review: returns immediately if the clip is already
    /// `.ready` or if no capture/transfer is active for `shotId`; otherwise awaits completion up to `timeoutSeconds`.
    func awaitClipReady(forShotId shotId: String, timeoutSeconds: Double = 10.0) async -> ShotMediaRecord? {
        if let existing = mediaRecordsByShotId[shotId], existing.transferState == .ready {
            return existing
        }

        let isStillActiveForShot = (sessionTracker.activeShotId == shotId)
            || (recordingShotId == shotId)
            || inFlightFinalizeShotIds.contains(shotId)
        guard isStillActiveForShot, timeoutSeconds > 0 else {
            return mediaRecordsByShotId[shotId]?.transferState == .ready ? mediaRecordsByShotId[shotId] : nil
        }

        let clampedTimeout = min(30.0, max(0.1, timeoutSeconds))
        let waiterId = UUID()
        return await withCheckedContinuation { continuation in
            clipReadyWaiters[shotId, default: []].append((id: waiterId, continuation: continuation))
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(clampedTimeout * 1_000_000_000))
                guard let self else { return }
                let current = self.mediaRecordsByShotId[shotId]
                self.resumeSingleClipReadyWaiter(
                    forShotId: shotId,
                    waiterId: waiterId,
                    result: current?.transferState == .ready ? current : nil
                )
            }
        }
    }

    // MARK: - Extraction Lifecycle Hooks (Read-Only, Fire-and-Forget, Zero BLE Blocking)

    func handleShotStarted(shotId: String, startedAtMs: Int64) async {
        guard !isShutdown, mode != .off else { return }
        let actions = sessionTracker.handleShotStarted(shotId: shotId, startedAtMs: startedAtMs)
        guard !actions.isEmpty else { return }
        cancelTailDeadlineTimer()
        dispatchTrackerActions(actions)
    }

    func handleShotEnded(shotId: String, endedAtMs: Int64, waitForDrip: Bool) async {
        guard !isShutdown else { return }
        let action = sessionTracker.onShotEnded(shotId: shotId, endedAtMs: endedAtMs, waitForDrip: waitForDrip)
        guard action != .ignore else { return }
        dispatchTrackerActions([action])
    }

    func handlePostStopDripSettled(shotId: String, settledAtMs: Int64) async {
        guard !isShutdown else { return }
        let action = sessionTracker.onPostStopDripSettled(shotId: shotId, settledAtMs: settledAtMs)
        guard action != .ignore else { return }
        cancelTailDeadlineTimer()
        dispatchTrackerActions([action])
    }

    func handleShotAbortedBeforeStart(shotId: String) async {
        guard sessionTracker.activeShotId == shotId else { return }
        cancelTailDeadlineTimer()
        let action = sessionTracker.cancelAllForBackupRestore()
        if action != .ignore {
            dispatchTrackerActions([action])
        }
    }

    func reconcile(survivingShotIds: Set<String>) async {
        var protected = survivingShotIds
        if let active = sessionTracker.activeShotId {
            protected.insert(active)
        }
        for pending in inFlightFinalizeShotIds {
            protected.insert(pending)
        }
        _ = try? await mediaStore.reconcile(survivingShotIds: protected)
        await refreshMediaSnapshots()
    }

    func cancelAllForBackupRestore() async {
        activeCaptureGeneration &+= 1
        cancelTailDeadlineTimer()
        stopElapsedTimer()

        let action = sessionTracker.cancelAllForBackupRestore()
        if case .cancelCapture(let shotId) = action {
            enqueueCaptureOp { [weak self] in
                await self?.executeCancelCapture(shotId: shotId)
            }
        } else if activeCapture != nil {
            enqueueCaptureOp { [weak self] in
                await self?.executeCancelCapture(shotId: nil)
            }
        }

        if let tail = captureSerialTail {
            _ = await tail.value
        }

        isRecording = false
        isInPostStopTail = false
        isTransferring = false
        transferProgress = nil
        recordingShotId = nil
        recordingElapsedSeconds = 0
        inFlightFinalizeShotIds.removeAll()
        failAllClipReadyWaiters()
    }

    func reloadAfterBackupRestore() async {
        try? await mediaStore.reload()
        try? await secretsStore.reloadFromVault()
        await loadLocalPreferences()
        await mediaStore.updateQuotaBestEffort(quota)
        await refreshMediaSnapshots()
        await refreshPairedHosts()
        await refreshFramingState()
    }

    // MARK: - Deterministic Serial Capture Execution Queue (Review Focus #1 Safe)

    private func dispatchTrackerActions(_ actions: [ShotCaptureAction]) {
        for action in actions {
            switch action {
            case .ignore:
                break

            case .startCapture(let shotId, let startedAtMs):
                isRecording = true
                isInPostStopTail = false
                recordingShotId = shotId
                recordingElapsedSeconds = 0
                recordingStartedMonoDate = Date()
                startElapsedTimer()
                let gen = activeCaptureGeneration
                enqueueCaptureOp { [weak self] in
                    await self?.executeStartCapture(shotId: shotId, startedAtMs: startedAtMs, generation: gen)
                }

            case .enterTail(let shotId, let deadlineMs):
                isInPostStopTail = true
                armTailDeadlineTimer(shotId: shotId, deadlineMs: deadlineMs)

            case .stopCaptureImmediately(let shotId):
                inFlightFinalizeShotIds.insert(shotId)
                isInPostStopTail = false
                if recordingShotId == shotId {
                    isRecording = false
                    recordingShotId = nil
                    stopElapsedTimer()
                }
                let gen = activeCaptureGeneration
                enqueueCaptureOp { [weak self] in
                    await self?.executeStopCapture(shotId: shotId, generation: gen)
                }

            case .stopCaptureAfterTail(let shotId, _):
                inFlightFinalizeShotIds.insert(shotId)
                isInPostStopTail = false
                if recordingShotId == shotId {
                    isRecording = false
                    recordingShotId = nil
                    stopElapsedTimer()
                }
                let gen = activeCaptureGeneration
                enqueueCaptureOp { [weak self] in
                    await self?.executeStopCapture(shotId: shotId, generation: gen)
                }

            case .cancelCapture(let shotId):
                isInPostStopTail = false
                if recordingShotId == shotId {
                    isRecording = false
                    recordingShotId = nil
                    stopElapsedTimer()
                }
                enqueueCaptureOp { [weak self] in
                    await self?.executeCancelCapture(shotId: shotId)
                }
            }
        }
    }

    private func enqueueCaptureOp(_ op: @escaping @MainActor () async -> Void) {
        let previous = captureSerialTail
        captureSerialTail = Task { @MainActor in
            if let previous {
                _ = await previous.value
            }
            await op()
        }
    }

    private func executeStartCapture(shotId: String, startedAtMs: Int64, generation: UInt64) async {
        guard generation == activeCaptureGeneration, !isShutdown else { return }
        guard let source = resolveRecordingSource() else {
            lastErrorNotice = "No camera source configured."
            if recordingShotId == shotId {
                isRecording = false
                recordingShotId = nil
                stopElapsedTimer()
            }
            return
        }

        let request = ShotCameraStartRequest(
            shotId: shotId,
            shotStartedAtMs: startedAtMs,
            maxDurationSeconds: ShotCameraProtocol.defaultMaxDurationSeconds,
            resolution: resolution,
            fps: 30,
            lens: framingState.selectedLensId,
            torch: framingState.torchLevel == .off ? nil : framingState.torchLevel
        )

        do {
            let ack = try await source.startRecording(request: request)
            guard generation == activeCaptureGeneration, !isShutdown else {
                await source.cancelRecording(clipId: ack.clipId)
                return
            }
            activeCapture = ActiveCaptureBinding(
                shotId: shotId,
                clipId: ack.clipId,
                startedAtMs: startedAtMs,
                ack: ack,
                source: source
            )
            lastErrorNotice = nil
            traceStore?.record(kind: "shot_camera.recording_started", fields: [
                "shotId": shotId,
                "sourceKind": ack.sourceKind.rawValue,
                "calibrated": ack.calibrationState.rawValue,
            ])
        } catch ShotCameraSourceError.permissionDenied {
            cameraPermissionDenied = true
            lastErrorNotice = "Camera permission denied."
            clearFailedStartState(forShotId: shotId)
        } catch {
            lastErrorNotice = error.localizedDescription
            clearFailedStartState(forShotId: shotId)
            traceStore?.record(kind: "shot_camera.start_failed", fields: [
                "shotId": shotId,
                "error": error.localizedDescription,
            ])
        }
    }

    private func executeStopCapture(shotId: String, generation: UInt64) async {
        defer {
            inFlightFinalizeShotIds.remove(shotId)
        }
        guard generation == activeCaptureGeneration, !isShutdown else {
            resumeClipReadyWaiters(forShotId: shotId, result: nil)
            return
        }
        guard let binding = activeCapture, binding.shotId == shotId else {
            resumeClipReadyWaiters(forShotId: shotId, result: mediaRecordsByShotId[shotId])
            return
        }
        activeCapture = nil

        let isRemote = (binding.ack.sourceKind == .iphoneCompanion || binding.ack.sourceKind == .openCamera)
        if isRemote {
            isTransferring = true
            transferProgress = 0
        }
        defer {
            if isRemote {
                isTransferring = false
                transferProgress = nil
            }
        }

        // Tail wait already occurred via `ShotCaptureSessionTracker` timer/drip settlement -> `tailMs: 0`.
        let stopRequest = ShotCameraStopRequest(clipId: binding.clipId, shotId: shotId, tailMs: 0)
        do {
            let completed = try await binding.source.stopRecording(request: stopRequest)
            guard generation == activeCaptureGeneration, !isShutdown else {
                if let url = completed.videoFileURL {
                    try? FileManager.default.removeItem(at: url)
                }
                resumeClipReadyWaiters(forShotId: shotId, result: nil)
                return
            }
            await persistCompletedClip(completed)
        } catch {
            lastErrorNotice = error.localizedDescription
            traceStore?.record(kind: "shot_camera.stop_failed", fields: [
                "shotId": shotId,
                "error": error.localizedDescription,
            ])
            resumeClipReadyWaiters(forShotId: shotId, result: nil)
        }
    }

    private func executeCancelCapture(shotId: String?) async {
        guard let binding = activeCapture else { return }
        if let shotId, binding.shotId != shotId { return }
        activeCapture = nil
        await binding.source.cancelRecording(clipId: binding.clipId)
        resumeClipReadyWaiters(forShotId: binding.shotId, result: nil)
    }

    private func persistCompletedClip(_ completed: ShotCameraCompletedClip) async {
        let nowMs = Self.wallNowMs()
        let record = ShotMediaRecord(
            shotId: completed.shotId,
            clipId: completed.clipId,
            sourceKind: completed.sourceKind,
            sourceDisplayName: completed.sourceDisplayName,
            createdAtMs: nowMs,
            durationMs: completed.durationMs,
            videoStartOffsetMs: completed.videoStartOffsetMs,
            manualOffsetAdjustMs: 0,
            calibrationState: completed.calibrationState,
            calibrationRttMs: completed.calibrationRttMs,
            width: completed.width,
            height: completed.height,
            fps: completed.fps,
            sizeBytes: completed.sizeBytes,
            sha256: completed.sha256,
            pinned: false,
            transferState: completed.transferState,
            remotePeerId: completed.remotePeerId,
            remoteClipId: completed.remoteClipId,
            lastError: completed.lastError,
            alignmentMethod: completed.calibrationState == .calibrated ? .hardware : nil
        )

        var savedRecord: ShotMediaRecord?
        do {
            if completed.transferState == .ready, let sourceURL = completed.videoFileURL {
                defer { try? FileManager.default.removeItem(at: sourceURL) }
                savedRecord = try await mediaStore.saveClip(record: record, sourceVideoURL: sourceURL)
            } else {
                savedRecord = try await mediaStore.savePendingRecord(record)
            }
            traceStore?.record(kind: "shot_camera.clip_saved", fields: [
                "shotId": completed.shotId,
                "state": completed.transferState.rawValue,
                "bytes": String(savedRecord?.sizeBytes ?? 0),
                "calibrated": completed.calibrationState.rawValue,
            ])
        } catch {
            lastErrorNotice = error.localizedDescription
            traceStore?.record(kind: "shot_camera.save_failed", fields: [
                "shotId": completed.shotId,
                "error": error.localizedDescription,
            ])
        }

        await refreshMediaSnapshots()
        let readyRecord = savedRecord?.transferState == .ready ? savedRecord : nil
        resumeClipReadyWaiters(forShotId: completed.shotId, result: readyRecord)
        if let readyRecord,
           let fileURL = mediaStore.videoFileURL(forShotId: completed.shotId) {
            onClipReadyForAutoAlign?(readyRecord, fileURL)
        }
    }

    // MARK: - Tail Deadline & Recording Elapsed Timers

    private func armTailDeadlineTimer(shotId: String, deadlineMs: Int64) {
        cancelTailDeadlineTimer()
        let delayMs = max(0, deadlineMs - Self.wallNowMs())
        tailDeadlineTask = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
            }
            guard !Task.isCancelled, let self, !self.isShutdown else { return }
            let action = self.sessionTracker.onTailDeadlineReached(nowMs: Self.wallNowMs())
            if action != .ignore {
                self.dispatchTrackerActions([action])
            }
        }
    }

    private func cancelTailDeadlineTimer() {
        tailDeadlineTask?.cancel()
        tailDeadlineTask = nil
    }

    private func startElapsedTimer() {
        stopElapsedTimer()
        elapsedTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self, self.isRecording, let start = self.recordingStartedMonoDate else {
                    break
                }
                let secs = max(0, Int(Date().timeIntervalSince(start)))
                if self.recordingElapsedSeconds != secs {
                    self.recordingElapsedSeconds = secs
                }
            }
        }
    }

    private func stopElapsedTimer() {
        elapsedTimerTask?.cancel()
        elapsedTimerTask = nil
        recordingStartedMonoDate = nil
    }

    // MARK: - Waiters, Snapshots & Endpoint Resolution

    private func clearFailedStartState(forShotId shotId: String) {
        if sessionTracker.activeShotId == shotId {
            cancelTailDeadlineTimer()
            _ = sessionTracker.cancelAllForBackupRestore()
            isInPostStopTail = false
        }
        if recordingShotId == shotId {
            isRecording = false
            recordingShotId = nil
            stopElapsedTimer()
        }
        resumeClipReadyWaiters(forShotId: shotId, result: nil)
    }

    private func resumeSingleClipReadyWaiter(
        forShotId shotId: String,
        waiterId: UUID,
        result: ShotMediaRecord?
    ) {
        guard var list = clipReadyWaiters[shotId],
              let idx = list.firstIndex(where: { $0.id == waiterId }) else {
            return
        }
        let entry = list.remove(at: idx)
        if list.isEmpty {
            clipReadyWaiters.removeValue(forKey: shotId)
        } else {
            clipReadyWaiters[shotId] = list
        }
        entry.continuation.resume(returning: result)
    }

    private func resumeClipReadyWaiters(forShotId shotId: String, result: ShotMediaRecord?) {
        guard let waiters = clipReadyWaiters.removeValue(forKey: shotId) else { return }
        for waiter in waiters {
            waiter.continuation.resume(returning: result)
        }
    }

    private func failAllClipReadyWaiters() {
        let all = clipReadyWaiters
        clipReadyWaiters.removeAll()
        for waiters in all.values {
            for waiter in waiters {
                waiter.continuation.resume(returning: nil)
            }
        }
    }

    private func ensureHostAllowedForCurrentMode(_ trimmedHost: String) throws {
        guard ShotCameraLanAddressPolicy.isAllowedPrivateHost(trimmedHost) else {
            throw ShotCameraClientError.disallowedHost(trimmedHost)
        }
        if runtimeMode == .mock && trimmedHost != "127.0.0.1" {
            throw ShotCameraClientError.disallowedHost(trimmedHost)
        }
    }

    private func resolveRecordingSource() -> (any ShotCameraSource)? {
        if runtimeMode == .mock {
            return mode == .off ? nil : mockSource
        }
        switch mode {
        case .off:
            return nil
        case .local:
            return localSource
        case .remoteCompanion:
            return remoteSource
        }
    }

    private func resolvePreviewSource() -> (any ShotCameraSource)? {
        if runtimeMode == .mock {
            return mockSource
        }
        switch mode {
        case .off, .local:
            return localSource
        case .remoteCompanion:
            return remoteSource
        }
    }

    private func resolveSelectedRemoteEndpoint() async -> ShotCameraEndpoint? {
        if let paired = activePairedHost {
            return .pairedCompanion(paired)
        }
        if let manual = activeManualOpenCamera {
            let token = await secretsStore.bearerToken(forEndpointId: manual.id)
            return .openCamera(
                host: manual.host,
                port: manual.port,
                mode: manual.mode,
                bearerToken: token,
                deviceName: manual.displayName
            )
        }
        if let firstPaired = pairedHosts.first {
            return .pairedCompanion(firstPaired)
        }
        if let firstManual = manualOpenCameras.first {
            let token = await secretsStore.bearerToken(forEndpointId: firstManual.id)
            return .openCamera(
                host: firstManual.host,
                port: firstManual.port,
                mode: firstManual.mode,
                bearerToken: token,
                deviceName: firstManual.displayName
            )
        }
        return nil
    }

    private func resolveEndpointForPendingRetry(peerId: String?) async -> ShotCameraEndpoint? {
        if let peerId, !peerId.isEmpty {
            if let paired = pairedHosts.first(where: { $0.serverId == peerId }) {
                return .pairedCompanion(paired)
            }
            if let manual = manualOpenCameras.first(where: { $0.id == peerId }) {
                let token = await secretsStore.bearerToken(forEndpointId: manual.id)
                return .openCamera(
                    host: manual.host,
                    port: manual.port,
                    mode: manual.mode,
                    bearerToken: token,
                    deviceName: manual.displayName
                )
            }
        }
        return await resolveSelectedRemoteEndpoint()
    }

    private func reconcileDiscoveredPeerEndpoints(_ hosts: [DiscoveredShotCameraHost]) async {
        var anyUpdated = false
        let now = Self.wallNowMs()
        for discovered in hosts {
            guard !discovered.serverId.isEmpty,
                  let resolvedHost = discovered.host, !resolvedHost.isEmpty,
                  let resolvedPort = discovered.port, resolvedPort > 0 else {
                continue
            }
            if let existing = pairedHosts.first(where: { $0.serverId == discovered.serverId }),
               (existing.host != resolvedHost || existing.port != Int(resolvedPort)) {
                try? await secretsStore.updatePairedHostEndpoint(
                    serverId: existing.serverId,
                    host: resolvedHost,
                    port: Int(resolvedPort),
                    nowMs: now
                )
                anyUpdated = true
            }
        }
        if anyUpdated {
            await refreshPairedHosts()
        }
    }

    private func refreshMediaSnapshots() async {
        let all = await mediaStore.allRecords()
        var map: [String: ShotMediaRecord] = [:]
        map.reserveCapacity(all.count)
        for rec in all {
            map[rec.shotId] = rec
        }
        if mediaRecordsByShotId != map {
            mediaRecordsByShotId = map
        }
        let usage = await mediaStore.storageUsage()
        if storageUsage != usage {
            storageUsage = usage
        }
    }

    private func refreshPairedHosts() async {
        let loaded = await secretsStore.pairedHosts()
        if pairedHosts != loaded {
            pairedHosts = loaded
        }
        if activeRemoteEndpointId == nil {
            activeRemoteEndpointId = loaded.first?.serverId ?? manualOpenCameras.first?.id
        }
    }

    private func refreshFramingState() async {
        if let localSource {
            framingState = await localSource.currentFramingState()
        } else if let mockSource {
            framingState = await mockSource.currentFramingState()
        }
    }

    // MARK: - Local Preferences Persistence (`shot_camera_v1`)

    private func loadLocalPreferences() async {
        guard let entries = try? await preferencesStore.readEntries(group: Self.preferencesGroup) else {
            return
        }
        if case .string(let rawMode) = entries[PrefKey.mode], let parsed = ShotCameraMode(rawValue: rawMode) {
            mode = parsed
        } else {
            mode = .off
        }
        if case .string(let rawRes) = entries[PrefKey.resolution], let parsed = ShotCameraResolutionPreset(rawValue: rawRes) {
            resolution = parsed
        } else {
            resolution = .p720
        }
        let maxClips: Int = {
            if case .int(let v) = entries[PrefKey.quotaMaxClips] { return max(1, Int(v)) }
            return ShotMediaQuota.defaultMaxClipCount
        }()
        let maxBytes: Int64 = {
            if case .long(let v) = entries[PrefKey.quotaMaxBytes] { return max(50 * 1024 * 1024, v) }
            return ShotMediaQuota.defaultMaxTotalBytes
        }()
        quota = ShotMediaQuota(maxClipCount: maxClips, maxTotalBytes: maxBytes)

        if case .string(let endpointId) = entries[PrefKey.activeRemoteEndpointId], !endpointId.isEmpty {
            activeRemoteEndpointId = endpointId
        } else {
            activeRemoteEndpointId = nil
        }

        if case .string(let rawManual) = entries[PrefKey.manualOpenCamerasJSON],
           let data = rawManual.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([ShotCameraManualEndpointConfig].self, from: data) {
            manualOpenCameras = decoded
        } else {
            manualOpenCameras = []
        }

        if case .bool(let autoAttach) = entries[PrefKey.autoAttachDeepReview] {
            autoAttachShotVideoInDeepReview = autoAttach
        } else {
            autoAttachShotVideoInDeepReview = true
        }

        if case .string(let lensId) = entries[PrefKey.preferredLensId], !lensId.isEmpty {
            if let localSource {
                framingState = await localSource.selectLens(lensId)
            } else if let mockSource {
                framingState = await mockSource.selectLens(lensId)
            } else {
                framingState.selectedLensId = lensId
            }
        }
        if case .string(let torchRaw) = entries[PrefKey.preferredTorchLevel],
           let parsedTorch = ShotCameraTorchLevel(rawValue: torchRaw) {
            framingState.torchLevel = parsedTorch
        }
        if case .string(let rawRois) = entries[PrefKey.streamAlignmentRoisJSON],
           let data = rawRois.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String: ShotVideoStreamRoi].self, from: data) {
            streamAlignmentRois = decoded
        } else {
            streamAlignmentRois = [:]
        }
    }

    func streamAlignmentRoi(forSourceKind sourceKind: ShotCameraSourceKind) -> ShotVideoStreamRoi? {
        streamAlignmentRois[sourceKind.rawValue]
    }

    func setStreamAlignmentRoi(_ roi: ShotVideoStreamRoi?, forSourceKind sourceKind: ShotCameraSourceKind) async {
        if let roi {
            streamAlignmentRois[sourceKind.rawValue] = roi
        } else {
            streamAlignmentRois.removeValue(forKey: sourceKind.rawValue)
        }
        await persistLocalPreferences()
    }

    private func persistLocalPreferences() async {
        var entries: [String: PreferenceValue] = [
            PrefKey.mode: .string(mode.rawValue),
            PrefKey.resolution: .string(resolution.rawValue),
            PrefKey.quotaMaxClips: .int(Int32(clamping: quota.maxClipCount)),
            PrefKey.quotaMaxBytes: .long(quota.maxTotalBytes),
            PrefKey.autoAttachDeepReview: .bool(autoAttachShotVideoInDeepReview),
            PrefKey.preferredTorchLevel: .string(framingState.torchLevel.rawValue),
        ]
        if let activeRemoteEndpointId, !activeRemoteEndpointId.isEmpty {
            entries[PrefKey.activeRemoteEndpointId] = .string(activeRemoteEndpointId)
        }
        if let lensId = framingState.selectedLensId, !lensId.isEmpty {
            entries[PrefKey.preferredLensId] = .string(lensId)
        }
        if let encoded = try? JSONEncoder().encode(manualOpenCameras),
           let json = String(data: encoded, encoding: .utf8) {
            entries[PrefKey.manualOpenCamerasJSON] = .string(json)
        }
        if let encodedRois = try? JSONEncoder().encode(streamAlignmentRois),
           let json = String(data: encodedRois, encoding: .utf8) {
            entries[PrefKey.streamAlignmentRoisJSON] = .string(json)
        }
        try? await preferencesStore.writeEntries(entries, group: Self.preferencesGroup)
    }

    private static func wallNowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1_000)
    }
}

private extension ShotMediaStore {
    func updateQuotaBestEffort(_ quota: ShotMediaQuota) {
        try? updateQuota(quota)
    }
}
