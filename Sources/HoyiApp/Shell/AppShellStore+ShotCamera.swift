import AVFoundation
import Foundation
import HoyiData
import HoyiNetwork
import HoyiSession
import Observation

// MARK: - Cross-Tab Deep-Link Routers (DeviceHub & Settings)

@MainActor
@Observable
final class DeviceHubNavigationRouter {
    static let shared = DeviceHubNavigationRouter()

    private(set) var pendingSection: DeviceHubSection? = nil
    private(set) var requestNonce: UInt64 = 0

    func request(_ section: DeviceHubSection) {
        pendingSection = section
        requestNonce &+= 1
    }

    func consumePendingSection() -> DeviceHubSection? {
        let next = pendingSection
        pendingSection = nil
        return next
    }
}

@MainActor
@Observable
final class SettingsCategoryNavigationRouter {
    static let shared = SettingsCategoryNavigationRouter()

    private(set) var pendingCategoryId: String? = nil
    private(set) var requestNonce: UInt64 = 0

    func request(_ categoryId: String) {
        pendingCategoryId = categoryId
        requestNonce &+= 1
    }

    func consumePendingCategoryId() -> String? {
        let next = pendingCategoryId
        pendingCategoryId = nil
        return next
    }
}

// MARK: - AppShellStore Shot Camera Facade, Sandbox Lifecycle & Companion BLE Isolation

extension AppShellStore {
    // MARK: - Cross-Tab Deep-Link Navigation (DeviceHub `.camera` & Settings Categories)

    var requestedDeviceHubSection: DeviceHubSection? {
        DeviceHubNavigationRouter.shared.pendingSection
    }

    var requestedDeviceHubSectionNonce: UInt64 {
        DeviceHubNavigationRouter.shared.requestNonce
    }

    func openDeviceHub(section: DeviceHubSection) {
        guard !isNavigationLocked else {
            statusBannerMessage = strings("extraction_nav_locked_toast")
            return
        }
        selectDestination(.scale)
        guard selectedDestination == .scale else { return }
        DeviceHubNavigationRouter.shared.request(section)
    }

    func consumeRequestedDeviceHubSection() -> DeviceHubSection? {
        DeviceHubNavigationRouter.shared.consumePendingSection()
    }

    var requestedSettingsCategoryId: String? {
        SettingsCategoryNavigationRouter.shared.pendingCategoryId
    }

    var requestedSettingsCategoryNonce: UInt64 {
        SettingsCategoryNavigationRouter.shared.requestNonce
    }

    func openSettings(categoryId: String) {
        guard !isNavigationLocked else {
            statusBannerMessage = strings("extraction_nav_locked_toast")
            return
        }
        selectDestination(.settings)
        guard selectedDestination == .settings else { return }
        SettingsCategoryNavigationRouter.shared.request(categoryId)
    }

    func consumeRequestedSettingsCategoryId() -> String? {
        SettingsCategoryNavigationRouter.shared.consumePendingCategoryId()
    }
    // MARK: - UI Convenience Projections (Wave 2B Task 8 & Task 9)

    var shotCameraMode: ShotCameraMode {
        shotCaptureCoordinator?.mode ?? .off
    }

    var isShotCameraCaptureEnabled: Bool {
        shotCameraMode != .off
    }

    var canEnterShotCameraCompanionMode: Bool {
        !isShotActiveOrUnsettled
            && !isStartingExtraction
            && !manualShotActive
            && !isSwitchingMode
    }

    var shotCameraCompanionBlockReason: String? {
        guard !canEnterShotCameraCompanionMode else { return nil }
        return strings.bi(
            "当前正在进行萃取或模式切换，完成后才能进入镜头伴侣模式。",
            "Finish the active extraction or mode switch before entering Companion Camera mode."
        )
    }

    var shotCameraCompanionStatus: ShotCameraCompanionStatus {
        let lan = lanCoordinator
        return ShotCameraCompanionStatus(
            isActive: isShotCameraCompanionActive,
            isServerRunning: lan?.shotCameraState.isRunning ?? false,
            boundPort: lan?.shotCameraBoundPort,
            lanHost: lan?.lanIPv4 ?? lan?.effectiveHost,
            isRecording: isCompanionServerRecording,
            activeShotId: companionServerRecordingShotId,
            recordingElapsedSeconds: companionServerRecordingElapsedSeconds,
            isBleAutoReconnectPaused: isShotCameraCompanionActive && runtimeMode == .live,
            activePin: lan?.shotCameraPin,
            qrURI: lan?.shotCameraQrURI,
            pairedPeerCount: lan?.pairedShotCameraPeers.count ?? 0,
            pendingPairCount: lan?.pendingShotCameraPairs.count ?? 0
        )
    }

    // MARK: - Media Record Queries & Mutations (Task 9 History & AI)

    func mediaRecord(forShotId shotId: String) -> ShotMediaRecord? {
        shotCaptureCoordinator?.record(forShotId: shotId)
    }

    func shotVideoFileURL(forShotId shotId: String) -> URL? {
        shotCaptureCoordinator?.videoFileURL(forShotId: shotId)
    }

    func awaitShotClipReady(forShotId shotId: String, timeoutSeconds: Double = 10.0) async -> ShotMediaRecord? {
        await shotCaptureCoordinator?.awaitClipReady(forShotId: shotId, timeoutSeconds: timeoutSeconds)
    }

    @discardableResult
    func setShotMediaPinned(_ pinned: Bool, forShotId shotId: String) async throws -> ShotMediaRecord {
        guard let coordinator = shotCaptureCoordinator else {
            throw ShotMediaStoreError.ioFailed("ShotCaptureCoordinator unavailable")
        }
        return try await coordinator.setPinned(pinned, forShotId: shotId)
    }

    @discardableResult
    func updateShotMediaManualOffset(
        adjustMs: Int64,
        markCalibrated: Bool,
        alignmentMethod: ShotMediaAlignmentMethod? = nil,
        autoAlignConfidence: Double? = nil,
        forShotId shotId: String
    ) async throws -> ShotMediaRecord {
        guard let coordinator = shotCaptureCoordinator else {
            throw ShotMediaStoreError.ioFailed("ShotCaptureCoordinator unavailable")
        }
        return try await coordinator.updateManualOffset(
            adjustMs: adjustMs,
            markCalibrated: markCalibrated,
            alignmentMethod: alignmentMethod,
            autoAlignConfidence: autoAlignConfidence,
            forShotId: shotId
        )
    }

    func rememberedStreamAlignmentRoi(forSourceKind sourceKind: ShotCameraSourceKind) -> ShotVideoStreamRoi? {
        shotCaptureCoordinator?.streamAlignmentRoi(forSourceKind: sourceKind)
    }

    func saveRememberedStreamAlignmentRoi(
        _ roi: ShotVideoStreamRoi?,
        forSourceKind sourceKind: ShotCameraSourceKind
    ) async {
        await shotCaptureCoordinator?.setStreamAlignmentRoi(roi, forSourceKind: sourceKind)
    }

    private static func isRecordHardwareClockCalibrated(_ record: ShotMediaRecord) -> Bool {
        if record.sourceKind == .localCamera { return true }
        if record.calibrationRttMs != nil { return true }
        return record.calibrationState == .calibrated && record.videoStartOffsetMs != 0
    }

    /// Runs strictly offline on-device visual↔telemetry auto-alignment (`ShotVideoActivityExtractor`
    /// + `ShotVideoAutoAligner`) for a ready shot video clip without mutating persisted state.
    /// When `pinnedDisplayRoi` (or a remembered per-source ROI) is present, evaluates the high-res
    /// `16×16` cropped ROI first and gracefully falls back to full-frame `48×48` auto mode if the
    /// pinned region fails to yield an applicable match (e.g. tripod moved).
    func estimateShotVideoAutoAlignment(
        forShotId shotId: String,
        samples providedSamples: [ShotPoint]? = nil,
        shotDurationMs providedShotDurationMs: Int64 = 0,
        pinnedDisplayRoi explicitRoi: ShotVideoStreamRoi? = nil,
        allowFallbackToAuto: Bool = true
    ) async -> ShotVideoAutoAlignEstimate? {
        guard let record = mediaRecord(forShotId: shotId),
              record.transferState == .ready,
              let videoURL = shotVideoFileURL(forShotId: shotId) else {
            return nil
        }

        let samples: [ShotPoint]
        if let providedSamples, !providedSamples.isEmpty {
            samples = providedSamples
        } else if let history = shotHistoryStore {
            samples = (try? await history.loadSamples(id: shotId)) ?? []
        } else {
            samples = []
        }
        guard !samples.isEmpty else { return nil }

        let resolvedShotDurationMs: Int64 = {
            if providedShotDurationMs > 0 { return providedShotDurationMs }
            if let entry = historyEntries.first(where: { $0.id == shotId }), let el = entry.elapsedMs, el > 0 {
                return el
            }
            return samples.map(\.elapsedMs).max() ?? 0
        }()

        let isHardwareCal = Self.isRecordHardwareClockCalibrated(record)
        let activeRoi = explicitRoi ?? rememberedStreamAlignmentRoi(forSourceKind: record.sourceKind)

        if let activeRoi {
            if let extracted = try? await ShotVideoActivityExtractor.extractActivity(
                from: videoURL,
                pinnedDisplayRoi: activeRoi,
                displayRotationDegrees: record.displayRotationDegrees
            ) {
                let clipDurationMs = max(record.durationMs, extracted.durationMs)
                let pinnedEstimate = ShotVideoAutoAligner.estimateAlignment(
                    visualSamples: extracted.samples,
                    telemetryPoints: samples,
                    baselineOffsetMs: record.videoStartOffsetMs,
                    clipDurationMs: clipDurationMs,
                    shotDurationMs: resolvedShotDurationMs,
                    isHardwareCalibrated: isHardwareCal
                )
                if pinnedEstimate.isApplicableByUserAction || !allowFallbackToAuto {
                    recordShotVideoAutoAlignTrace(
                        source: "manual",
                        shotId: shotId,
                        baselineOffsetMs: record.videoStartOffsetMs,
                        isHardwareCalibrated: isHardwareCal,
                        roiMode: "pinned",
                        estimate: pinnedEstimate,
                        visualBins: extracted.samples.count,
                        sampleCount: samples.count,
                        applied: false
                    )
                    return pinnedEstimate
                }
            }
        }

        guard let extracted = try? await ShotVideoActivityExtractor.extractActivity(
            from: videoURL,
            pinnedDisplayRoi: nil,
            displayRotationDegrees: record.displayRotationDegrees
        ) else {
            traceStore?.record(kind: "shot_video.auto_align", fields: [
                "source": "manual",
                "shotId": shotId,
                "conf": "extract_failed",
                "sBins": String(samples.count),
            ])
            return nil
        }
        let clipDurationMs = max(record.durationMs, extracted.durationMs)
        let estimate = ShotVideoAutoAligner.estimateAlignment(
            visualSamples: extracted.samples,
            telemetryPoints: samples,
            baselineOffsetMs: record.videoStartOffsetMs,
            clipDurationMs: clipDurationMs,
            shotDurationMs: resolvedShotDurationMs,
            isHardwareCalibrated: isHardwareCal
        )
        recordShotVideoAutoAlignTrace(
            source: "manual",
            shotId: shotId,
            baselineOffsetMs: record.videoStartOffsetMs,
            isHardwareCalibrated: isHardwareCal,
            roiMode: activeRoi != nil ? "pinned_fallback_auto" : "auto",
            estimate: estimate,
            visualBins: extracted.samples.count,
            sampleCount: samples.count,
            applied: false
        )
        return estimate
    }

    /// Non-blocking background post-capture auto-alignment: runs only for real `.live` clips
    /// that haven't been manually edited, applying strictly on `.high` confidence within bounds.
    private func scheduleAutomaticPostCaptureVisualAlignment(
        record: ShotMediaRecord,
        videoURL: URL,
        expectedSandbox: StorageSandbox
    ) {
        guard runtimeMode == .live,
              record.sourceKind != .mock,
              record.manualOffsetAdjustMs == 0 else {
            return
        }
        let shotId = record.shotId
        let initialSha = record.sha256
        let rememberedRoi = rememberedStreamAlignmentRoi(forSourceKind: record.sourceKind)
        Task { @MainActor [weak self] in
            guard let self, self.sandbox == expectedSandbox else { return }
            let samples: [ShotPoint]
            if let history = self.shotHistoryStore {
                samples = (try? await history.loadSamples(id: shotId)) ?? []
            } else {
                samples = []
            }
            guard self.sandbox == expectedSandbox, !samples.isEmpty else { return }
            let shotDurationMs = self.historyEntries.first(where: { $0.id == shotId })?.elapsedMs
                ?? (samples.map(\.elapsedMs).max() ?? 0)

            var chosenEstimate: ShotVideoAutoAlignEstimate?
            var chosenVisualBins = 0
            var roiMode = "auto"
            let isHardwareCal = Self.isRecordHardwareClockCalibrated(record)

            if let rememberedRoi,
               let extracted = try? await ShotVideoActivityExtractor.extractActivity(
                   from: videoURL,
                   pinnedDisplayRoi: rememberedRoi,
                   displayRotationDegrees: record.displayRotationDegrees
               ) {
                let est = ShotVideoAutoAligner.estimateAlignment(
                    visualSamples: extracted.samples,
                    telemetryPoints: samples,
                    baselineOffsetMs: record.videoStartOffsetMs,
                    clipDurationMs: max(record.durationMs, extracted.durationMs),
                    shotDurationMs: shotDurationMs,
                    isHardwareCalibrated: isHardwareCal
                )
                if est.isEligibleForAutomaticApply {
                    chosenEstimate = est
                    chosenVisualBins = extracted.samples.count
                    roiMode = "pinned"
                }
            }

            if chosenEstimate == nil {
                guard let extracted = try? await ShotVideoActivityExtractor.extractActivity(
                    from: videoURL,
                    pinnedDisplayRoi: nil,
                    displayRotationDegrees: record.displayRotationDegrees
                ) else {
                    self.traceStore?.record(kind: "shot_video.auto_align", fields: [
                        "source": "post_capture",
                        "shotId": shotId,
                        "conf": "extract_failed",
                        "sBins": String(samples.count),
                    ])
                    return
                }
                chosenVisualBins = extracted.samples.count
                roiMode = rememberedRoi != nil ? "pinned_fallback_auto" : "auto"
                chosenEstimate = ShotVideoAutoAligner.estimateAlignment(
                    visualSamples: extracted.samples,
                    telemetryPoints: samples,
                    baselineOffsetMs: record.videoStartOffsetMs,
                    clipDurationMs: max(record.durationMs, extracted.durationMs),
                    shotDurationMs: shotDurationMs,
                    isHardwareCalibrated: isHardwareCal
                )
            }

            guard self.sandbox == expectedSandbox,
                  let latest = self.mediaRecord(forShotId: shotId),
                  latest.sha256 == initialSha,
                  latest.manualOffsetAdjustMs == 0,
                  let estimate = chosenEstimate else {
                return
            }
            let eligible = estimate.isEligibleForAutomaticApply
            self.recordShotVideoAutoAlignTrace(
                source: "post_capture",
                shotId: shotId,
                baselineOffsetMs: latest.videoStartOffsetMs,
                isHardwareCalibrated: isHardwareCal,
                roiMode: roiMode,
                estimate: estimate,
                visualBins: chosenVisualBins,
                sampleCount: samples.count,
                applied: eligible
            )
            guard eligible else { return }
            _ = try? await self.updateShotMediaManualOffset(
                adjustMs: estimate.suggestedDeltaMs,
                markCalibrated: true,
                alignmentMethod: .visualAuto,
                autoAlignConfidence: estimate.correlation,
                forShotId: shotId
            )
        }
    }

    private func recordShotVideoAutoAlignTrace(
        source: String,
        shotId: String,
        baselineOffsetMs: Int64,
        isHardwareCalibrated: Bool,
        roiMode: String,
        estimate: ShotVideoAutoAlignEstimate,
        visualBins: Int,
        sampleCount: Int,
        applied: Bool
    ) {
        let posix = Locale(identifier: "en_US_POSIX")
        traceStore?.record(kind: "shot_video.auto_align", fields: [
            "source": source,
            "shotId": shotId,
            "baseOff": String(baselineOffsetMs),
            "cal": isHardwareCalibrated ? "1" : "0",
            "roi": roiMode,
            "conf": estimate.confidence.rawValue,
            "ncc": String(format: "%.3f", locale: posix, estimate.correlation),
            "envNcc": String(format: "%.3f", locale: posix, estimate.envCorrelation),
            "edgeNcc": String(format: "%.3f", locale: posix, estimate.edgeCorrelation),
            "margin": String(format: "%.3f", locale: posix, estimate.peakMargin),
            "deltaMs": String(estimate.suggestedDeltaMs),
            "shake": String(format: "%.3f", locale: posix, estimate.shakeFraction),
            "signal": estimate.signalSource.rawValue,
            "vBins": String(visualBins),
            "sBins": String(sampleCount),
            "applied": applied ? "1" : "0",
        ])
    }

    @discardableResult
    func updateShotMediaDisplayRotation(
        degrees: Int,
        forShotId shotId: String
    ) async throws -> ShotMediaRecord {
        guard let coordinator = shotCaptureCoordinator else {
            throw ShotMediaStoreError.ioFailed("ShotCaptureCoordinator unavailable")
        }
        return try await coordinator.updateDisplayRotation(
            degrees: degrees,
            forShotId: shotId
        )
    }

    func deleteShotMedia(forShotId shotId: String) async {
        await shotCaptureCoordinator?.deleteMedia(forShotId: shotId)
    }

    @discardableResult
    func retryPendingShotVideoDownload(forShotId shotId: String) async -> Bool {
        await shotCaptureCoordinator?.retryPendingDownload(forShotId: shotId) ?? false
    }

    // MARK: - Companion Mode Entry & Exit (Strict BLE Anti-Hijack + Privacy Lock)

    /// Enters full-screen iPhone Companion Camera mode:
    /// 1. Refuses entry while any extraction is active or starting.
    /// 2. Requests video-only camera permission in `.live` mode.
    /// 3. Pauses local BLE auto-reconnect (`isShotCameraCompanionActive = true`) and disconnects idle
    ///    coffee/scale peripherals so this device never hijacks an iPad's single-connection BLE peripherals.
    /// 4. Enables the `_openhoyi-cam._tcp` server, attaches the capture delegate, ensures PIN, and unlocks
    ///    `companionActive = true` while starting live viewfinder preview.
    @discardableResult
    func enterShotCameraCompanionMode() async -> Bool {
        guard canEnterShotCameraCompanionMode else {
            statusBannerMessage = shotCameraCompanionBlockReason
            return false
        }
        if isShotCameraCompanionActive {
            return true
        }

        if runtimeMode == .live {
            let granted = await LocalAVShotCameraSource.requestVideoAccessIfNeeded()
            guard granted else {
                shotCaptureCoordinator?.markCameraPermissionDenied()
                statusBannerMessage = strings.bi(
                    "需要相机权限才能将本机作为无线镜头伴侣。",
                    "Camera permission is required to use this device as a wireless companion camera."
                )
                return false
            }
        }

        setShotCameraCompanionActiveInternal(true)
        await disconnectIdleBluetoothPeripheralsForCompanionMode()

        if let lan = lanCoordinator {
            await attachShotCameraServerDelegateIfAvailable(to: lan)
            if !lan.shotCameraEnabled {
                await lan.setShotCameraEnabled(true)
            }
            await lan.ensureShotCameraPin()
            await lan.setShotCameraCompanionActive(true)
        }

        _ = await shotCaptureCoordinator?.startLocalPreview()
        syncIdleTimer()
        traceStore?.record(kind: "shot_camera.companion_entered", fields: [
            "mode": runtimeMode.rawValue,
        ])
        return true
    }

    /// Exits full-screen Companion Camera mode:
    /// 1. Immediately flips `companionActive = false` (forcing `409 COMPANION_INACTIVE` on capture routes
    ///    while preserving `/info` and pending clip `Range` downloads + `DELETE`).
    /// 2. Stops local preview & turns off torch if idle.
    /// 3. Re-enables local BLE auto-reconnect if foregrounded in `.live` mode.
    func exitShotCameraCompanionMode() async {
        let wasActive = isShotCameraCompanionActive
        stopCompanionRecordingTimerInternal()
        setShotCameraCompanionActiveInternal(false)
        setCompanionServerRecordingInternal(recording: false, shotId: nil)

        if let lan = lanCoordinator {
            await lan.setShotCameraCompanionActive(false)
        }
        await shotCaptureCoordinator?.stopLocalPreview()
        syncIdleTimer()

        if wasActive {
            traceStore?.record(kind: "shot_camera.companion_exited", fields: [
                "mode": runtimeMode.rawValue,
            ])
            if runtimeMode == .live && appInForegroundInternal {
                requestAutoConnectSoonAfterCompanionExitInternal()
            }
        }
    }

    // MARK: - Sandbox Lifecycle, LAN Delegate Binding & Backup Barriers

    func bootstrapShotCameraForCurrentSandbox() async {
        let targetMode = runtimeMode
        let targetSandbox = sandbox
        let store = ShotMediaStore(sandbox: targetSandbox)
        setShotMediaStoreInternal(store)

        do {
            let coordinator = try ShotCaptureCoordinator(
                sandbox: targetSandbox,
                mediaStore: store,
                preferencesStore: preferencesStore,
                credentialVault: credentialVault,
                traceStore: traceStore
            )
            coordinator.onClipReadyForAutoAlign = { [weak self] readyRecord, fileURL in
                self?.scheduleAutomaticPostCaptureVisualAlignment(
                    record: readyRecord,
                    videoURL: fileURL,
                    expectedSandbox: targetSandbox
                )
            }
            setShotCaptureCoordinatorInternal(coordinator)
            await coordinator.bootstrap(excludeServerId: lanCoordinator?.shotCameraServerId)
            guard runtimeMode == targetMode, sandbox == targetSandbox else {
                await coordinator.shutdownForSandboxSwitch()
                return
            }
            if let lan = lanCoordinator {
                await attachShotCameraServerDelegateIfAvailable(to: lan)
            }
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    func attachShotCameraServerDelegateIfAvailable(to coordinator: AppLanCoordinator? = nil) async {
        guard let lan = coordinator ?? lanCoordinator,
              let capture = shotCaptureCoordinator else {
            return
        }
        let expectedSandbox = sandbox
        let delegate = capture.makeServerDelegate { [weak self] recording, shotId in
            await MainActor.run { [weak self] in
                guard let self, self.sandbox == expectedSandbox else { return }
                self.handleCompanionServerRecordingStateChangedInternal(recording: recording, shotId: shotId)
            }
        }
        await lan.setShotCameraDelegate(delegate)
    }

    func teardownShotCameraForSandboxSwitch() async {
        pendingShotCameraPairPayload = nil
        if isShotCameraCompanionActive {
            await exitShotCameraCompanionMode()
        } else {
            stopCompanionRecordingTimerInternal()
            setCompanionServerRecordingInternal(recording: false, shotId: nil)
        }
        if let existing = shotCaptureCoordinator {
            setShotCaptureCoordinatorInternal(nil)
            await existing.shutdownForSandboxSwitch()
        }
        setShotMediaStoreInternal(nil)
    }

    /// Invoked BEFORE `AppBackupEngine.restoreBackup` modifies sandbox files on disk.
    func prepareShotCameraForBackupRestore() async {
        if isShotCameraCompanionActive {
            await exitShotCameraCompanionMode()
        }
        await shotCaptureCoordinator?.cancelAllForBackupRestore()
    }

    /// Invoked AFTER `AppBackupEngine.restoreBackup` completes (on both success and rollback paths).
    func reloadShotCameraAfterBackupRestore() async {
        await shotCaptureCoordinator?.reloadAfterBackupRestore()
        if let lan = lanCoordinator {
            await attachShotCameraServerDelegateIfAvailable(to: lan)
        }
    }

    // MARK: - Fire-and-Forget Read-Only Extraction Lifecycle Forwarders (Zero BLE Blocking)

    func notifyShotCameraStarted(shotId: String, startedAtMs: Int64) {
        guard let coordinator = shotCaptureCoordinator, coordinator.mode != .off else { return }
        Task { @MainActor [weak coordinator] in
            await coordinator?.handleShotStarted(shotId: shotId, startedAtMs: startedAtMs)
        }
    }

    func notifyShotCameraEnded(shotId: String, endedAtMs: Int64, waitForDrip: Bool) {
        guard let coordinator = shotCaptureCoordinator else { return }
        Task { @MainActor [weak coordinator] in
            await coordinator?.handleShotEnded(shotId: shotId, endedAtMs: endedAtMs, waitForDrip: waitForDrip)
        }
    }

    func notifyShotCameraPostStopDripSettled(shotId: String, settledAtMs: Int64) {
        guard let coordinator = shotCaptureCoordinator else { return }
        Task { @MainActor [weak coordinator] in
            await coordinator?.handlePostStopDripSettled(shotId: shotId, settledAtMs: settledAtMs)
        }
    }

    func notifyShotCameraAbortedBeforeStart(shotId: String) {
        guard let coordinator = shotCaptureCoordinator else { return }
        Task { @MainActor [weak coordinator] in
            await coordinator?.handleShotAbortedBeforeStart(shotId: shotId)
        }
    }

    func dismissPendingShotCameraPairPayload() {
        pendingShotCameraPairPayload = nil
    }
}
