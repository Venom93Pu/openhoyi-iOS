@preconcurrency import AVFoundation
import HoyiData
import HoyiNetwork
import HoyiPresentation
import ImageIO
import PhotosUI
import SwiftUI
@preconcurrency import Vision
#if canImport(UIKit)
import UIKit
#endif

// MARK: - DeviceHub `.camera` Detail Pane

/// DeviceHub `.camera` settings and pairing hub supporting:
/// - Mode switcher (`关闭` / `本机摄像头（含 USB-C 外接）` / `无线镜头伴侣（iPhone / 开源摄像头）`)
/// - Bonjour `_openhoyi-cam._tcp` auto-discovery, 6-digit PIN + QR pairing sheet, manual LAN open camera form
/// - Live test framing preview snapshot & torch toggle
/// - Full-screen "将本机作为无线镜头" Companion launcher with extraction safety lock
/// - Resolution, rolling cache quota, live storage usage, unpinned cleanup, 30-day pin explanation,
///   and unified HOYI.AI review guidance linking to Settings → HOYI.AI.
///
/// Flat subview hierarchy with `.hoyiTypeBoundary()`, non-lazy small button groups, `>= 48×48pt`
/// touch targets, and `Text(verbatim:)` for all IPs, ports, and PINs.
struct ShotCameraSettingsView: View {
    @Bindable var store: AppShellStore
    let coordinator: ShotCaptureCoordinator
    var photoWallpaper: Bool = false

    @State private var showingCompanionCover: Bool = false
    @State private var showingPairSheet: Bool = false
    @State private var pairSheetPrefillHost: String? = nil
    @State private var pairSheetPrefillPort: Int? = nil
    @State private var pairSheetPrefillName: String? = nil
    @State private var pendingUnpairHost: ShotCameraPairedHost? = nil
    @State private var pendingDeleteManualCam: ShotCameraManualEndpointConfig? = nil
    @State private var showingPruneConfirm: Bool = false
    @State private var pruneResultMessage: String? = nil
    @State private var remotePreviewLens: String? = nil
    @State private var remotePreviewTorch: ShotCameraTorchLevel = .off
    @State private var hapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if store.isShotActiveOrUnsettled {
                    ShotCameraExtractionLockBanner(photoWallpaper: photoWallpaper)
                }

                if coordinator.cameraPermissionDenied {
                    ShotCameraPermissionDeniedCard(photoWallpaper: photoWallpaper)
                }

                if let err = coordinator.lastErrorNotice, !err.isEmpty {
                    ShotCameraInlineErrorCard(
                        message: err,
                        photoWallpaper: photoWallpaper,
                        onDismiss: { coordinator.clearErrorNotice() }
                    )
                }

                if coordinator.isRecording || coordinator.isTransferring {
                    ShotCameraLiveStatusBanner(
                        coordinator: coordinator,
                        photoWallpaper: photoWallpaper
                    )
                }

                ShotCameraModeSelectorSection(
                    coordinator: coordinator,
                    isMockMode: store.runtimeMode == .mock,
                    disabled: store.isShotActiveOrUnsettled,
                    photoWallpaper: photoWallpaper,
                    onSelectMode: { newMode in
                        hapticTick &+= 1
                        Task { await coordinator.setMode(newMode) }
                    }
                )

                if coordinator.mode == .local {
                    ShotCameraLocalPreviewSection(
                        coordinator: coordinator,
                        photoWallpaper: photoWallpaper,
                        onSelectLens: { wireId in
                            hapticTick &+= 1
                            Task { await coordinator.selectLens(wireId) }
                        },
                        onCycleTorch: {
                            hapticTick &+= 1
                            let next = ShotCameraTorchUiHelper.nextLevel(after: coordinator.framingState.torchLevel)
                            Task { await coordinator.setTorchLevel(next) }
                        },
                        onRefreshPreview: {
                            hapticTick &+= 1
                            Task { await coordinator.refreshPreviewSnapshot() }
                        }
                    )
                }

                if coordinator.mode == .remoteCompanion {
                    ShotCameraWirelessCompanionSection(
                        store: store,
                        coordinator: coordinator,
                        remotePreviewLens: $remotePreviewLens,
                        remotePreviewTorch: $remotePreviewTorch,
                        photoWallpaper: photoWallpaper,
                        onOpenPairSheet: { host, port, name in
                            hapticTick &+= 1
                            pairSheetPrefillHost = host
                            pairSheetPrefillPort = port
                            pairSheetPrefillName = name
                            showingPairSheet = true
                        },
                        onRequestUnpairHost: { host in
                            hapticTick &+= 1
                            pendingUnpairHost = host
                        },
                        onRequestDeleteManualCam: { cam in
                            hapticTick &+= 1
                            pendingDeleteManualCam = cam
                        }
                    )
                }

                ShotCameraCompanionLauncherSection(
                    store: store,
                    photoWallpaper: photoWallpaper,
                    onLaunchCompanion: {
                        hapticTick &+= 1
                        Task { @MainActor in
                            let entered = await store.enterShotCameraCompanionMode()
                            if entered {
                                showingCompanionCover = true
                            }
                        }
                    }
                )

                ShotCameraRecordingStorageSection(
                    coordinator: coordinator,
                    pruneResultMessage: pruneResultMessage,
                    photoWallpaper: photoWallpaper,
                    onSelectResolution: { preset in
                        hapticTick &+= 1
                        Task { await coordinator.setResolution(preset) }
                    },
                    onSelectQuota: { quota in
                        hapticTick &+= 1
                        Task { await coordinator.updateQuota(quota) }
                    },
                    onRequestPruneUnpinned: {
                        hapticTick &+= 1
                        showingPruneConfirm = true
                    }
                )

                ShotCameraAiReviewGuidanceSection(
                    photoWallpaper: photoWallpaper,
                    onOpenAiSettings: {
                        hapticTick &+= 1
                        store.openSettings(categoryId: "ai")
                    }
                )
            }
            .hoyiReadableContentWidth(enabled: true)
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
        .scrollDismissesKeyboard(.interactively)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shot_camera_settings_root")
        .onAppear {
            if coordinator.mode == .remoteCompanion {
                Task {
                    await coordinator.startPeerDiscovery(excludeServerId: store.lanCoordinator?.shotCameraServerId)
                    _ = await coordinator.refreshRemoteEndpointInfo()
                    remotePreviewLens = coordinator.framingState.selectedLensId
                }
            }
        }
        .onDisappear {
            Task { await coordinator.stopPeerDiscovery() }
        }
        .onChange(of: coordinator.mode) { _, newMode in
            Task {
                if newMode == .remoteCompanion {
                    await coordinator.startPeerDiscovery(excludeServerId: store.lanCoordinator?.shotCameraServerId)
                    _ = await coordinator.refreshRemoteEndpointInfo()
                    remotePreviewLens = coordinator.framingState.selectedLensId
                } else {
                    await coordinator.stopPeerDiscovery()
                }
            }
        }
        .fullScreenCover(isPresented: $showingCompanionCover) {
            ShotCameraCompanionView(
                store: store,
                coordinator: coordinator,
                onExit: { showingCompanionCover = false }
            )
            .hoyiTypeBoundary()
        }
        .sheet(isPresented: $showingPairSheet) {
            ShotCameraPairSheet(
                store: store,
                coordinator: coordinator,
                prefill: nil,
                initialHost: pairSheetPrefillHost,
                initialPort: pairSheetPrefillPort,
                initialDeviceName: pairSheetPrefillName,
                onDismiss: {
                    showingPairSheet = false
                    pairSheetPrefillHost = nil
                    pairSheetPrefillPort = nil
                    pairSheetPrefillName = nil
                }
            )
            .hoyiTypeBoundary()
        }
        .alert(
            strings.bi("确认解除无线镜头配对？", "Unpair Wireless Camera?"),
            isPresented: Binding(
                get: { pendingUnpairHost != nil },
                set: { if !$0 { pendingUnpairHost = nil } }
            ),
            presenting: pendingUnpairHost
        ) { host in
            Button(strings.bi("取消", "Cancel"), role: .cancel) {
                pendingUnpairHost = nil
            }
            Button(strings.bi("确认解绑", "Unpair"), role: .destructive) {
                let sid = host.serverId
                pendingUnpairHost = nil
                Task { await coordinator.removePairedHost(serverId: sid) }
            }
        } message: { host in
            Text(strings.bi(
                "解绑「\(host.deviceName.isEmpty ? host.serverId : host.deviceName)」后，需要重新扫码或输入 6 位配对码才能连接。",
                "Unpairing \"\(host.deviceName.isEmpty ? host.serverId : host.deviceName)\" revokes its credentials. Pair again via QR or PIN to reconnect."
            ))
        }
        .alert(
            strings.bi("移除开源摄像头？", "Remove Open Camera?"),
            isPresented: Binding(
                get: { pendingDeleteManualCam != nil },
                set: { if !$0 { pendingDeleteManualCam = nil } }
            ),
            presenting: pendingDeleteManualCam
        ) { cam in
            Button(strings.bi("取消", "Cancel"), role: .cancel) {
                pendingDeleteManualCam = nil
            }
            Button(strings.bi("确认移除", "Remove"), role: .destructive) {
                let id = cam.id
                pendingDeleteManualCam = nil
                Task { await coordinator.removeManualOpenCamera(id: id) }
            }
        } message: { cam in
            Text(verbatim: "\(cam.displayName) (\(cam.host):\(cam.port))")
        }
        .alert(
            strings.bi("清理未收藏视频？", "Clear Unpinned Videos?"),
            isPresented: $showingPruneConfirm
        ) {
            Button(strings.bi("取消", "Cancel"), role: .cancel) {}
            Button(strings.bi("确认清理", "Clear Now"), role: .destructive) {
                Task {
                    let removed = await coordinator.pruneUnpinnedNow()
                    pruneResultMessage = removed > 0
                        ? strings.bi("已清理 \(removed) 段未收藏视频。", "Cleared \(removed) unpinned video clip(s).")
                        : strings.bi("当前没有可清理的未收藏视频。", "No unpinned clips to clear.")
                }
            }
        } message: {
            Text(strings.bi(
                "仅删除未收藏的萃取视频文件，不会影响萃取曲线、品鉴笔记或已收藏视频。",
                "Deletes only unpinned video files. Extraction curves, brew notes, and pinned videos are preserved."
            ))
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }
}

// MARK: - Top Status & Alert Subviews

private struct ShotCameraExtractionLockBanner: View {
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.preheatAmber)
                .padding(.top, 2)
            Text(strings.bi(
                "萃取进行中：镜头模式切换与伴侣启动已暂时锁定，当前录拍不受影响。",
                "Extraction in progress: mode switching and companion launch are paused while recording continues."
            ))
            .hoyiTypography(.caption, weightOverride: 500)
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

private struct ShotCameraPermissionDeniedCard: View {
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(theme.alarm)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("相机权限未开启", "Camera Permission Needed"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.alarm)
                    Text(strings.bi(
                        "请在系统设置中允许 OpenHOYI 访问相机（仅录制无声视频，绝不请求麦克风权限）。",
                        "Allow OpenHOYI camera access in System Settings (video-only recording; microphone is never requested)."
                    ))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                LanUiFormatters.openSystemSettings()
            } label: {
                Label(strings.bi("前往系统设置", "Open System Settings"), systemImage: "gear")
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
        }
        .padding(14)
        .hoyiSurface(.semanticAlarm, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

private struct ShotCameraInlineErrorCard: View {
    let message: String
    let photoWallpaper: Bool
    let onDismiss: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(theme.alarm)
                .padding(.top, 2)
            Text(verbatim: message)
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(theme.muted)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiChrome)
            .accessibilityLabel(strings.bi("关闭提示", "Dismiss"))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

private struct ShotCameraLiveStatusBanner: View {
    let coordinator: ShotCaptureCoordinator
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if coordinator.isRecording {
                    Circle()
                        .fill(theme.alarm)
                        .frame(width: 8, height: 8)
                    Text(verbatim: "\(strings.bi("正在录拍无底萃取", "Recording Shot")) · \(ShotCameraTorchUiHelper.formatRecClock(seconds: coordinator.recordingElapsedSeconds))")
                        .hoyiNumericReadout(.action, weightOverride: 700, rounded: false)
                        .foregroundStyle(theme.ink)
                } else {
                    ProgressView()
                        .controlSize(.small)
                    Text(strings.bi("正在从无线镜头回传视频片段…", "Downloading shot clip from wireless camera…"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                }
                Spacer(minLength: 0)
            }
            if coordinator.isTransferring, let progress = coordinator.transferProgress {
                ProgressView(value: min(1.0, max(0.0, progress)))
                    .tint(theme.primary)
            }
        }
        .padding(12)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

// MARK: - Section 1: Mode Selector

private struct ShotCameraModeSelectorSection: View {
    let coordinator: ShotCaptureCoordinator
    let isMockMode: Bool
    let disabled: Bool
    let photoWallpaper: Bool
    let onSelectMode: (ShotCameraMode) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("无底萃取录拍模式", "Bottomless Extraction Capture Mode"),
            footer: strings.bi(
                "全程仅录无声画面，绝不请求麦克风权限；开萃自动起录，停泵后短暂续录尾滴并自动关联至历史记录。",
                "Silent video-only recording (never requests microphone access). Starts automatically on brew and links each clip to shot history."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 8
        ) {
            VStack(spacing: 8) {
                modeRow(
                    mode: .off,
                    icon: "video.slash",
                    title: strings.bi("关闭", "Off"),
                    subtitle: strings.bi("萃取时不自动录拍视频", "Do not record extraction clips"),
                    accessibilityId: "shot_camera_mode_off"
                )

                modeRow(
                    mode: .local,
                    icon: "camera.viewfinder",
                    title: strings.bi("本机摄像头（含 USB-C 外接）", "Local Camera (incl. USB-C)"),
                    subtitle: isMockMode
                        ? strings.bi("模拟沙盒自动合成无底萃取演示视频，免真实相机权限", "Demo sandbox synthesizes playable bottomless extraction clips with zero hardware access")
                        : strings.bi("使用本机摄像头或 iPadOS 外接 USB-C 摄像头静默录拍", "Record silently with built-in cameras or an iPadOS USB-C UVC camera"),
                    accessibilityId: "shot_camera_mode_local"
                )

                modeRow(
                    mode: .remoteCompanion,
                    icon: "iphone.radiowaves.left.and.right",
                    title: strings.bi("无线镜头伴侣（iPhone / 开源摄像头）", "Wireless Companion (iPhone / Open Camera)"),
                    subtitle: strings.bi("通过局域网遥控另一台 iPhone 或 ESP32-CAM 等开源摄像头录拍并自动回传", "Trigger another iPhone or LAN open camera over Wi-Fi and auto-transfer clips"),
                    accessibilityId: "shot_camera_mode_remote"
                )
            }
        }
        .hoyiTypeBoundary()
    }

    private func modeRow(
        mode: ShotCameraMode,
        icon: String,
        title: String,
        subtitle: String,
        accessibilityId: String
    ) -> some View {
        let selected = coordinator.mode == mode
        let shape = RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)

        return Button {
            onSelectMode(mode)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(selected ? theme.primary : theme.muted)
                    .frame(width: 26, alignment: .center)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .hoyiTypography(.action, weightOverride: selected ? 700 : 550)
                        .foregroundStyle(theme.ink)
                    Text(subtitle)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(selected ? theme.primary : theme.muted.opacity(0.55))
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiTouchTarget(minWidth: 48, minHeight: 56)
            .background(shape.fill(selected ? theme.selected : (photoWallpaper ? theme.page.opacity(0.90) : theme.innerCellFill)))
            .overlay(shape.strokeBorder(selected ? theme.primary : theme.cardBorderStroke, lineWidth: selected ? 1.25 : 0.75))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled && !selected ? 0.55 : 1.0)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityId)
    }
}

// MARK: - Section 2A: Local Camera Quick Preview & Framing Controls

private struct ShotCameraLocalPreviewSection: View {
    let coordinator: ShotCaptureCoordinator
    let photoWallpaper: Bool
    let onSelectLens: (String) -> Void
    let onCycleTorch: () -> Void
    let onRefreshPreview: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("本机镜头与构图测试", "Local Camera & Framing Test"),
            photoWallpaper: photoWallpaper,
            spacing: 12
        ) {
            ZStack {
                ShotCameraSnapshotPreviewBox(
                    snapshotData: coordinator.previewSnapshotData,
                    isRefreshing: coordinator.isRefreshingPreview,
                    emptyHint: strings.bi("点击下方「刷新构图预览」确认无底粉碗取景位置", "Tap Refresh Preview below to check bottomless framing")
                )

                ShotCameraBottomlessReticleView(
                    isRecording: coordinator.isRecording,
                    showHintCaption: false,
                    accessibilityId: nil
                )
            }
            .frame(maxWidth: .infinity)
            .frame(height: 196)
            .clipShape(RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .strokeBorder(theme.cardBorderStroke, lineWidth: 0.75)
            )

            if !coordinator.framingState.availableLenses.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(strings.bi("选择镜头", "Lens"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)

                    HStack(spacing: 8) {
                        ForEach(coordinator.framingState.availableLenses.prefix(4)) { lens in
                            let selected = coordinator.framingState.selectedLensId == lens.wireId
                            Button {
                                onSelectLens(lens.wireId)
                            } label: {
                                Text(verbatim: lens.displayName)
                                    .hoyiTypography(.caption, weightOverride: selected ? 700 : 550, singleLine: true)
                                    .frame(maxWidth: .infinity)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(selected
                                ? ShotCameraAnyButtonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                                : ShotCameraAnyButtonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius))))
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                Button(action: onRefreshPreview) {
                    Label(
                        coordinator.isRefreshingPreview
                            ? strings.bi("刷新中…", "Refreshing…")
                            : strings.bi("刷新构图预览", "Refresh Framing Preview"),
                        systemImage: "arrow.clockwise"
                    )
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .disabled(coordinator.isRefreshingPreview)
                .accessibilityIdentifier("shot_camera_refresh_preview_button")

                if coordinator.framingState.supportsTorch || coordinator.isMockMode {
                    Button(action: onCycleTorch) {
                        Label(
                            ShotCameraTorchUiHelper.shortLabel(for: coordinator.framingState.torchLevel, strings: strings),
                            systemImage: ShotCameraTorchUiHelper.symbolName(for: coordinator.framingState.torchLevel)
                        )
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(coordinator.framingState.torchLevel == .off
                        ? ShotCameraAnyButtonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        : ShotCameraAnyButtonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius))))
                    .accessibilityIdentifier("shot_camera_torch_button")
                }
            }
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - Section 2B: Wireless Companion (Bonjour Discovery, Pairing, Manual LAN Open Camera, Test Preview)

private struct ShotCameraWirelessCompanionSection: View {
    @Bindable var store: AppShellStore
    let coordinator: ShotCaptureCoordinator
    @Binding var remotePreviewLens: String?
    @Binding var remotePreviewTorch: ShotCameraTorchLevel
    let photoWallpaper: Bool
    let onOpenPairSheet: (String?, Int?, String?) -> Void
    let onRequestUnpairHost: (ShotCameraPairedHost) -> Void
    let onRequestDeleteManualCam: (ShotCameraManualEndpointConfig) -> Void

    @State private var manualNameInput: String = ""
    @State private var manualHostInput: String = ""
    @State private var manualPortInput: String = String(ShotCameraProtocol.defaultPortRelease)
    @State private var manualCaptureMode: ShotCameraCaptureMode = .clip
    @State private var manualTokenInput: String = ""
    @State private var manualSubmitError: String? = nil
    @State private var manualAddedNotice: String? = nil
    @State private var isAddingManual: Bool = false
    @State private var hapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var trimmedManualHost: String {
        manualHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isManualHostInvalid: Bool {
        !trimmedManualHost.isEmpty && !ShotCameraLanAddressPolicy.isAllowedPrivateHost(trimmedManualHost)
    }

    private var manualParsedPort: Int? {
        guard let num = Int(manualPortInput.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65_535).contains(num) else {
            return nil
        }
        return num
    }

    private var isManualTokenEmpty: Bool {
        manualTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            bonjourDiscoverySection
            pairedAndManualEndpointsSection
            if coordinator.activeRemoteEndpointId != nil {
                activeRemotePreviewSection
            }
            manualOpenCameraFormSection
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }

    // MARK: Bonjour `_openhoyi-cam._tcp` Peers

    private var bonjourDiscoverySection: some View {
        HoyiGroupedSection(
            title: strings.bi("附近发现的无线镜头", "Nearby Wireless Cameras"),
            footer: strings.bi(
                "请在另一台 iPhone 上打开「设备 → 镜头 → 将本机作为无线镜头」，并保持两台设备在同一家庭 Wi-Fi 下。",
                "Open Devices -> Camera -> Use This Device as Wireless Camera on your companion iPhone on the same Wi-Fi."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            if coordinator.isLocalNetworkPermissionDenied {
                LanLocalNetworkPermissionDeniedCard(
                    serviceTitle: strings.bi("无线镜头发现", "Wireless Camera Discovery"),
                    photoWallpaper: photoWallpaper,
                    onRetry: {
                        Task {
                            await coordinator.startPeerDiscovery(excludeServerId: store.lanCoordinator?.shotCameraServerId)
                        }
                    }
                )
            } else if coordinator.isMockMode {
                HoyiInlineFooterNote(
                    text: strings.bi(
                        "模拟沙盒模式下不会扫描真实局域网设备；你仍可在下方测试扫码/配对码流程或验证开源摄像头局域网地址规则。",
                        "Demo sandbox does not scan real LAN devices. You can still test pairing sheets and LAN open-camera IP validation below."
                    )
                )
            } else if coordinator.discoveredPeers.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(strings.bi("正在搜索同一 Wi-Fi 下的无线镜头…", "Searching local Wi-Fi for wireless cameras…"))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                }
                .padding(.vertical, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach(coordinator.discoveredPeers) { peer in
                        discoveredPeerRow(peer)
                    }
                }
            }

            Button {
                onOpenPairSheet(nil, nil, nil)
            } label: {
                Label(strings.bi("扫码或输入 6 位配对码连接", "Pair via QR Code or 6-Digit PIN"), systemImage: "qrcode.viewfinder")
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("shot_camera_open_pair_sheet_button")
        }
        .hoyiTypeBoundary()
    }

    private func discoveredPeerRow(_ peer: DiscoveredShotCameraHost) -> some View {
        let alreadyPaired = coordinator.pairedHosts.contains(where: { $0.serverId == peer.serverId })
        let isSelected = coordinator.activeRemoteEndpointId == peer.serverId

        return Button {
            hapticTick &+= 1
            if alreadyPaired {
                Task { await coordinator.selectRemoteEndpoint(id: peer.serverId) }
            } else {
                onOpenPairSheet(peer.host, peer.port.map(Int.init), peer.displayTitle)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: peer.kind == .iphoneCompanion ? "iphone.rear.camera" : "web.camera.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSelected ? theme.primary : theme.muted)

                VStack(alignment: .leading, spacing: 2) {
                    Text(peer.displayTitle)
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Text(verbatim: peer.endpointDisplay ?? strings.bi("正在解析局域网地址…", "Resolving LAN address…"))
                        .hoyiNumericReadout(.caption, weightOverride: 500, rounded: false)
                        .foregroundStyle(theme.muted)
                }

                Spacer(minLength: 8)

                Text(alreadyPaired
                     ? (isSelected ? strings.bi("当前使用", "Active") : strings.bi("已配对", "Paired"))
                     : strings.bi("配对", "Pair"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(isSelected ? theme.primary : theme.muted)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiTouchTarget(minWidth: 48, minHeight: 52)
            .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
        }
        .buttonStyle(.plain)
    }

    // MARK: Paired Companion Hosts & Added Open Cameras

    private var pairedAndManualEndpointsSection: some View {
        HoyiGroupedSection(
            title: strings.bi("已配置的无线镜头", "Configured Wireless Cameras"),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            if coordinator.pairedHosts.isEmpty && coordinator.manualOpenCameras.isEmpty {
                Text(strings.bi("尚未配对或添加任何无线镜头。", "No wireless cameras paired or added yet."))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach(coordinator.pairedHosts) { host in
                        pairedHostRow(host)
                    }
                    ForEach(coordinator.manualOpenCameras) { cam in
                        manualOpenCameraRow(cam)
                    }
                }
            }
        }
        .hoyiTypeBoundary()
    }

    private func pairedHostRow(_ host: ShotCameraPairedHost) -> some View {
        let active = coordinator.activeRemoteEndpointId == host.serverId
        let shape = RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)

        return HStack(spacing: 10) {
            Button {
                hapticTick &+= 1
                Task { await coordinator.selectRemoteEndpoint(id: host.serverId) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: active ? "checkmark.circle.fill" : "iphone.rear.camera")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(active ? theme.primary : theme.muted)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(host.deviceName.isEmpty ? host.serverId : host.deviceName)
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        Text(verbatim: "\(host.host):\(host.port)")
                            .hoyiNumericReadout(.caption, weightOverride: 500, rounded: false)
                            .foregroundStyle(theme.muted)
                    }
                    Spacer(minLength: 4)
                }
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.plain)

            Button {
                onRequestUnpairHost(host)
            } label: {
                Text(strings.bi("解绑", "Unpair"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
        }
        .padding(10)
        .background(shape.fill(active ? theme.selected : (photoWallpaper ? theme.page.opacity(0.90) : theme.innerCellFill)))
        .overlay(shape.strokeBorder(active ? theme.primary : theme.cardBorderStroke, lineWidth: active ? 1.25 : 0.75))
    }

    private func manualOpenCameraRow(_ cam: ShotCameraManualEndpointConfig) -> some View {
        let active = coordinator.activeRemoteEndpointId == cam.id
        let shape = RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    hapticTick &+= 1
                    Task { await coordinator.selectRemoteEndpoint(id: cam.id) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: active ? "checkmark.circle.fill" : "web.camera.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(active ? theme.primary : theme.muted)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(cam.displayName)
                                .hoyiTypography(.action, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                            HStack(spacing: 6) {
                                Text(verbatim: "\(cam.host):\(cam.port)")
                                    .hoyiNumericReadout(.caption, weightOverride: 500, rounded: false)
                                    .foregroundStyle(theme.muted)
                                Text(cam.mode == .snapshotBridge
                                     ? strings.bi("快照桥接", "Snapshot Bridge")
                                     : strings.bi("视频片段", "Clip Mode"))
                                    .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                                    .foregroundStyle(theme.muted)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.plain)

                Button {
                    onRequestDeleteManualCam(cam)
                } label: {
                    Text(strings.bi("移除", "Remove"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
            }

            if !cam.hasBearerToken {
                HoyiInlineFooterNote(
                    text: strings.bi(
                        "未设置令牌，仅建议在受信任家庭局域网使用",
                        "No Bearer token set. Recommended only on a trusted home LAN."
                    ),
                    warning: true
                )
            }
        }
        .padding(10)
        .background(shape.fill(active ? theme.selected : (photoWallpaper ? theme.page.opacity(0.90) : theme.innerCellFill)))
        .overlay(shape.strokeBorder(active ? theme.primary : theme.cardBorderStroke, lineWidth: active ? 1.25 : 0.75))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shot_camera_manual_endpoint_row_\(cam.host)")
    }

    // MARK: Active Remote Snapshot Preview & Torch

    private var activeRemotePreviewSection: some View {
        HoyiGroupedSection(
            title: strings.bi("当前无线镜头构图测试", "Active Wireless Framing Preview"),
            photoWallpaper: photoWallpaper,
            spacing: 12
        ) {
            if coordinator.remoteCompanionActive == false {
                HoyiInlineFooterNote(
                    text: strings.bi(
                        "对端 iPhone 当前未停留在全屏「镜头伴侣」界面，请先在对方设备上打开后再试。",
                        "Companion iPhone is not on its full-screen Companion Camera screen. Open it on the remote iPhone first."
                    ),
                    warning: true
                )
            }

            ZStack {
                ShotCameraSnapshotPreviewBox(
                    snapshotData: coordinator.previewSnapshotData,
                    isRefreshing: coordinator.isRefreshingPreview,
                    emptyHint: strings.bi("点击「刷新构图预览」拉取一帧远端画面", "Tap Refresh Preview to fetch a snapshot from the remote camera")
                )

                ShotCameraBottomlessReticleView(
                    isRecording: coordinator.isRecording,
                    showHintCaption: false,
                    accessibilityId: nil
                )
            }
            .frame(maxWidth: .infinity)
            .frame(height: 196)
            .clipShape(RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .strokeBorder(theme.cardBorderStroke, lineWidth: 0.75)
            )

            if !coordinator.framingState.availableLenses.isEmpty {
                HStack(spacing: 8) {
                    ForEach(coordinator.framingState.availableLenses.prefix(4)) { lens in
                        let active = (remotePreviewLens ?? coordinator.framingState.selectedLensId) == lens.wireId
                        Button {
                            hapticTick &+= 1
                            remotePreviewLens = lens.wireId
                            Task { await triggerRemotePreviewRefresh() }
                        } label: {
                            Text(verbatim: lens.displayName)
                                .hoyiTypography(.caption, weightOverride: active ? 700 : 550, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(active
                            ? ShotCameraAnyButtonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                            : ShotCameraAnyButtonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius))))
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    hapticTick &+= 1
                    Task { await triggerRemotePreviewRefresh() }
                } label: {
                    Label(
                        coordinator.isRefreshingPreview
                            ? strings.bi("刷新中…", "Refreshing…")
                            : strings.bi("刷新构图预览", "Refresh Framing Preview"),
                        systemImage: "arrow.clockwise"
                    )
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .disabled(coordinator.isRefreshingPreview)
                .accessibilityIdentifier("shot_camera_refresh_preview_button")

                Button {
                    hapticTick &+= 1
                    remotePreviewTorch = ShotCameraTorchUiHelper.nextLevel(after: remotePreviewTorch)
                    Task { await triggerRemotePreviewRefresh() }
                } label: {
                    Label(
                        ShotCameraTorchUiHelper.shortLabel(for: remotePreviewTorch, strings: strings),
                        systemImage: ShotCameraTorchUiHelper.symbolName(for: remotePreviewTorch)
                    )
                    .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                    .padding(.horizontal, 14)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(remotePreviewTorch == .off
                    ? ShotCameraAnyButtonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    : ShotCameraAnyButtonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius))))
                .accessibilityIdentifier("shot_camera_torch_button")
            }
        }
        .hoyiTypeBoundary()
    }

    // MARK: Manual LAN Open Camera Form (ESP32-CAM / Raspberry Pi)

    private var manualOpenCameraFormSection: some View {
        HoyiGroupedSection(
            title: strings.bi("手动添加开源摄像头（局域网）", "Add Open LAN Camera Manually"),
            footer: strings.bi(
                "面向 ESP32-CAM、树莓派等遵循 OpenHOYI 开源镜头接口的自制设备；严格限制私有局域网 IP，禁止访问公网地址。",
                "For ESP32-CAM, Raspberry Pi, or DIY cameras implementing the OpenHOYI Shot Camera interface. Strictly limited to private LAN IP addresses."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("设备名称（可选）", "Device Name (Optional)"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    TextField(strings.bi("例如：吧台 ESP32 镜头", "e.g. Espresso Bar ESP32 Cam"), text: $manualNameInput)
                        .textFieldStyle(.plain)
                        .hoyiTypography(.body)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                        .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                        .accessibilityIdentifier("shot_camera_manual_name_field")
                }

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings.bi("局域网 IP", "Private LAN IP"))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                        TextField("192.168.1.88", text: $manualHostInput)
                            .textFieldStyle(.plain)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .hoyiNumericReadout(.body, weightOverride: 500, rounded: false)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 12)
                            .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                            .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                            .accessibilityIdentifier("shot_camera_manual_host_field")
                            .onChange(of: manualHostInput) { _, _ in
                                manualSubmitError = nil
                                manualAddedNotice = nil
                            }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings.bi("端口", "Port"))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                        TextField(String(ShotCameraProtocol.defaultPortRelease), text: $manualPortInput)
                            .textFieldStyle(.plain)
                            .keyboardType(.numberPad)
                            .hoyiNumericReadout(.body, weightOverride: 500, rounded: false)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 12)
                            .frame(width: 96)
                            .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                            .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                            .accessibilityIdentifier("shot_camera_manual_port_field")
                            .onChange(of: manualPortInput) { _, _ in
                                manualSubmitError = nil
                            }
                    }
                }

                if isManualHostInvalid {
                    Text(strings.bi(
                        "仅允许私有局域网 IP（192.168.x.x / 10.x.x.x / 172.16-31.x.x / 127.0.0.1），已拦截公网或非法地址。",
                        "Only private LAN IPs (192.168.x.x, 10.x.x.x, 172.16-31.x.x, 127.0.0.1) are allowed. Public or invalid addresses are rejected."
                    ))
                    .hoyiTypography(.caption, weightOverride: 550)
                    .foregroundStyle(theme.alarm)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                    .accessibilityIdentifier("shot_camera_manual_host_error")
                } else if let manualSubmitError {
                    Text(verbatim: manualSubmitError)
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.alarm)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                        .accessibilityIdentifier("shot_camera_manual_host_error")
                }

                HStack(spacing: 8) {
                    captureModeOptionButton(
                        mode: .clip,
                        title: strings.bi("视频片段（推荐）", "Clip Upload")
                    )
                    captureModeOptionButton(
                        mode: .snapshotBridge,
                        title: strings.bi("快照桥接（ESP32）", "Snapshot Bridge")
                    )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("访问令牌 Bearer Token（可选）", "Bearer Token (Optional)"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    SecureField(strings.bi("留空则无令牌直连", "Leave empty for tokenless LAN access"), text: $manualTokenInput)
                        .textFieldStyle(.plain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .hoyiTypography(.body)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                        .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                        .accessibilityIdentifier("shot_camera_manual_token_field")
                }

                if isManualTokenEmpty {
                    HoyiInlineFooterNote(
                        text: strings.bi(
                            "未设置令牌，仅建议在受信任家庭局域网使用",
                            "No Bearer token set. Recommended only on a trusted home LAN."
                        ),
                        warning: true
                    )
                    .accessibilityIdentifier("shot_camera_missing_token_warning")
                }

                if let manualAddedNotice {
                    HoyiInlineFooterNote(text: manualAddedNotice)
                }

                Button {
                    hapticTick &+= 1
                    submitManualOpenCamera()
                } label: {
                    HStack(spacing: 6) {
                        if isAddingManual {
                            ProgressView().controlSize(.small)
                        }
                        Text(strings.bi("添加开源摄像头", "Add Open LAN Camera"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(trimmedManualHost.isEmpty || isAddingManual)
                .accessibilityIdentifier("shot_camera_manual_add_button")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shot_camera_manual_open_cam_section")
        .hoyiTypeBoundary()
    }

    private func captureModeOptionButton(mode: ShotCameraCaptureMode, title: String) -> some View {
        let selected = manualCaptureMode == mode
        return Button {
            hapticTick &+= 1
            manualCaptureMode = mode
        } label: {
            Text(title)
                .hoyiTypography(.caption, weightOverride: selected ? 700 : 550, singleLine: true)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(selected
            ? ShotCameraAnyButtonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            : ShotCameraAnyButtonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius))))
    }

    private func triggerRemotePreviewRefresh() async {
        _ = await coordinator.refreshRemoteEndpointInfo()
        let options = ShotCameraPreviewOptions(
            lens: remotePreviewLens ?? coordinator.framingState.selectedLensId,
            torch: remotePreviewTorch,
            focusPoint: nil,
            maxWidth: 960
        )
        await coordinator.refreshPreviewSnapshot(options: options)
    }

    private func submitManualOpenCamera() {
        manualSubmitError = nil
        manualAddedNotice = nil

        let host = trimmedManualHost
        guard ShotCameraLanAddressPolicy.isAllowedPrivateHost(host) else {
            manualSubmitError = strings.bi(
                "仅允许私有局域网 IP（192.168.x.x / 10.x.x.x / 172.16-31.x.x / 127.0.0.1），已拦截公网或非法地址。",
                "Only private LAN IPs (192.168.x.x, 10.x.x.x, 172.16-31.x.x, 127.0.0.1) are allowed. Public or invalid addresses are rejected."
            )
            return
        }
        guard let port = manualParsedPort else {
            manualSubmitError = strings.bi("端口须在 1 到 65535 之间。", "Port must be between 1 and 65535.")
            return
        }

        let name = manualNameInput
        let mode = manualCaptureMode
        let token = manualTokenInput
        isAddingManual = true
        Task { @MainActor in
            defer { isAddingManual = false }
            do {
                let added = try await coordinator.addManualOpenCamera(
                    displayName: name,
                    host: host,
                    port: port,
                    mode: mode,
                    bearerToken: token.isEmpty ? nil : token
                )
                manualNameInput = ""
                manualHostInput = ""
                manualTokenInput = ""
                manualAddedNotice = strings.bi(
                    "已添加「\(added.displayName)」并设为当前无线镜头。",
                    "Added \"\(added.displayName)\" and selected it as the active camera."
                )
            } catch {
                manualSubmitError = error.localizedDescription
            }
        }
    }
}

// MARK: - Section 3: Use This Device as Wireless Companion Launcher

private struct ShotCameraCompanionLauncherSection: View {
    @Bindable var store: AppShellStore
    let photoWallpaper: Bool
    let onLaunchCompanion: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("将本机作为无线镜头", "Use This Device as a Wireless Camera"),
            footer: strings.bi(
                "进入全屏伴侣模式后，本机将自动暂停蓝牙自动重连以免与主控 iPad 抢占咖啡机或电子秤连接，退出后自动恢复。",
                "Entering full-screen Companion mode pauses local BLE auto-reconnect so this device never steals Bluetooth peripherals from your main iPad."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            if let reason = store.shotCameraCompanionBlockReason {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.top, 2)
                    Text(reason)
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
            }

            if let lan = store.lanCoordinator, !lan.pendingShotCameraPairs.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(strings.bi(
                        "有 \(lan.pendingShotCameraPairs.count) 条主控设备配对请求待批准",
                        "\(lan.pendingShotCameraPairs.count) controller pairing request(s) pending"
                    ))
                    .hoyiTypography(.caption, weightOverride: 700)
                    .foregroundStyle(theme.ink)

                    ForEach(lan.pendingShotCameraPairs) { req in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(req.clientDeviceName.isEmpty ? req.clientId : req.clientDeviceName)
                                    .hoyiTypography(.auxiliary, weightOverride: 700)
                                    .foregroundStyle(theme.ink)
                                Text(verbatim: "\(strings.bi("核对码", "Code")): \(LanUiFormatters.formatPin6(req.confirmationPin))")
                                    .hoyiNumericReadout(.caption, weightOverride: 500, rounded: false)
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer(minLength: 4)
                            Button {
                                Task { await lan.rejectShotCameraPairing(pairSessionId: req.pairSessionId) }
                            } label: {
                                Text(strings.bi("拒绝", "Reject"))
                                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                    .padding(.horizontal, 12)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))

                            Button {
                                Task { await lan.approveShotCameraPairing(pairSessionId: req.pairSessionId) }
                            } label: {
                                Text(strings.bi("批准", "Approve"))
                                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                    .padding(.horizontal, 12)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                        }
                    }
                }
                .padding(10)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
            }

            Button(action: onLaunchCompanion) {
                Label(strings.bi("将本机作为无线镜头", "Start Wireless Camera Mode"), systemImage: "iphone.rear.camera")
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            .disabled(!store.canEnterShotCameraCompanionMode)
            .accessibilityIdentifier("shot_camera_enter_companion_button")
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - Section 4: Recording Quality, Rolling Cache Quota & Storage Cleanup

private struct ShotCameraRecordingStorageSection: View {
    let coordinator: ShotCaptureCoordinator
    let pruneResultMessage: String?
    let photoWallpaper: Bool
    let onSelectResolution: (ShotCameraResolutionPreset) -> Void
    let onSelectQuota: (ShotMediaQuota) -> Void
    let onRequestPruneUnpinned: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private static let clipPresets: [Int] = [15, 30, 50]
    private static let bytePresets: [(label: String, bytes: Int64)] = [
        ("512 MB", 512 * 1024 * 1024),
        ("1 GB", 1_073_741_824),
        ("2 GB", 2 * 1_073_741_824),
    ]

    private var usage: ShotMediaStorageUsage {
        coordinator.storageUsage
    }

    private var hasUnpinnedToClear: Bool {
        usage.unpinnedBytes > 0 || (usage.readyClipCount > usage.pinnedClipCount)
    }

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("录拍清晰度与本地缓存", "Recording Quality & Local Storage"),
            photoWallpaper: photoWallpaper,
            spacing: 14
        ) {
            // Resolution
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.bi("录拍清晰度", "Resolution"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)

                HStack(spacing: 8) {
                    resolutionButton(
                        preset: .p720,
                        title: strings.bi("720p（推荐）", "720p (Default)"),
                        accessibilityId: "shot_camera_res_720p"
                    )
                    resolutionButton(
                        preset: .p1080,
                        title: strings.bi("1080p（高清）", "1080p (HD)"),
                        accessibilityId: "shot_camera_res_1080p"
                    )
                }
            }

            HoyiHairlineDivider()

            // Clip Count Preset
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.bi("滚动缓存段数上限", "Rolling Clip Limit"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)

                HStack(spacing: 8) {
                    ForEach(Self.clipPresets, id: \.self) { count in
                        let selected = coordinator.quota.maxClipCount == count
                        Button {
                            onSelectQuota(ShotMediaQuota(
                                maxClipCount: count,
                                maxTotalBytes: coordinator.quota.maxTotalBytes
                            ))
                        } label: {
                            Text(strings.bi("\(count) 段", "\(count) clips"))
                                .hoyiTypography(.caption, weightOverride: selected ? 700 : 550, singleLine: true)
                                .monospacedDigit()
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(selected
                            ? ShotCameraAnyButtonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                            : ShotCameraAnyButtonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius))))
                    }
                }
            }

            // Storage Bytes Preset
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.bi("滚动缓存空间上限", "Rolling Storage Cap"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)

                HStack(spacing: 8) {
                    ForEach(Self.bytePresets, id: \.bytes) { preset in
                        let selected = coordinator.quota.maxTotalBytes == preset.bytes
                        Button {
                            onSelectQuota(ShotMediaQuota(
                                maxClipCount: coordinator.quota.maxClipCount,
                                maxTotalBytes: preset.bytes
                            ))
                        } label: {
                            Text(verbatim: preset.label)
                                .hoyiNumericReadout(.caption, weightOverride: selected ? 700 : 550, rounded: false)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(selected
                            ? ShotCameraAnyButtonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                            : ShotCameraAnyButtonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius))))
                    }
                }
            }

            HoyiHairlineDivider()

            // Live storage readout
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(strings.bi("当前已占用空间", "Current Storage Used"))
                        .hoyiTypography(.auxiliary, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                    Spacer(minLength: 8)
                    Text(verbatim: "\(Self.formatBytes(usage.totalBytes)) / \(Self.formatBytes(usage.quota.maxTotalBytes))")
                        .hoyiNumericReadout(.auxiliary, weightOverride: 700, rounded: false)
                        .foregroundStyle(theme.ink)
                }

                Text(strings.bi(
                    "共 \(usage.totalClipCount) 段视频（已收藏 \(usage.pinnedClipCount) 段，占 \(Self.formatBytes(usage.pinnedBytes))）",
                    "\(usage.totalClipCount) clips total (\(usage.pinnedClipCount) pinned, \(Self.formatBytes(usage.pinnedBytes)))"
                ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .monospacedDigit()

                if usage.pendingClipCount > 0 {
                    Text(strings.bi(
                        "另有 \(usage.pendingClipCount) 段无线视频待补拉，可在对应历史详情中一键下载。",
                        "\(usage.pendingClipCount) wireless clip(s) pending download in Shot History."
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.preheatAmber)
                }

                if let pruneResultMessage {
                    HoyiInlineFooterNote(text: pruneResultMessage)
                }

                Button(action: onRequestPruneUnpinned) {
                    Label(strings.bi("清理未收藏视频", "Clear Unpinned Videos"), systemImage: "trash")
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(!hasUnpinnedToClear)
                .accessibilityIdentifier("shot_camera_prune_unpinned_button")

                HoyiInlineFooterNote(
                    text: strings.bi(
                        "收藏可在 30 天历史期内免受滚动缓存自动清理；如需永久留存，请导出到相册。",
                        "Pinned clips are protected from rolling-cache cleanup during the 30-day history window. Export to Photos to keep them permanently."
                    )
                )
                .accessibilityIdentifier("shot_camera_pin_retention_note")
            }
        }
        .hoyiTypeBoundary()
    }

    private func resolutionButton(
        preset: ShotCameraResolutionPreset,
        title: String,
        accessibilityId: String
    ) -> some View {
        let selected = coordinator.resolution == preset
        return Button {
            onSelectResolution(preset)
        } label: {
            Text(title)
                .hoyiTypography(.caption, weightOverride: selected ? 700 : 550, singleLine: true)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(selected
            ? ShotCameraAnyButtonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            : ShotCameraAnyButtonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius))))
        .accessibilityIdentifier(accessibilityId)
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

// MARK: - Section 5: HOYI.AI Review Guidance (Single Source of Truth in Settings → HOYI.AI)

private struct ShotCameraAiReviewGuidanceSection: View {
    let photoWallpaper: Bool
    let onOpenAiSettings: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("HOYI.AI 复盘联动", "HOYI.AI Review Integration"),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.pressure)
                    .padding(.top, 2)

                Text(strings.bi(
                    "录制的无底视频会自动用于 HOYI.AI 复盘，可在「设置 → HOYI.AI 顾问」调整附带策略。",
                    "Recorded videos feed HOYI.AI reviews automatically. Adjust attachment options in Settings → HOYI.AI."
                ))
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("shot_camera_ai_review_guidance_note")

            Button(action: onOpenAiSettings) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                    Text(strings.bi("前往设置 → HOYI.AI 顾问", "Open Settings → HOYI.AI"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("shot_camera_open_ai_settings_button")
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - Shared Snapshot Preview Box

private struct ShotCameraSnapshotPreviewBox: View {
    let snapshotData: Data?
    let isRefreshing: Bool
    let emptyHint: String

    var body: some View {
        ZStack {
            Color.black

            #if canImport(UIKit)
            if let snapshotData, let image = UIImage(data: snapshotData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "camera.metering.center.weighted")
                        .font(.system(size: 26, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.55))
                    Text(emptyHint)
                        .hoyiTypography(.caption)
                        .foregroundStyle(Color.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }
            }
            #endif

            if isRefreshing {
                ProgressView()
                    .tint(Color.white)
                    .padding(10)
                    .background(Circle().fill(Color.black.opacity(0.60)))
            }
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - Wireless Camera Pairing Sheet (QR Scanner + Photo QR + 6-Digit PIN + Host Approval)

struct ShotCameraPairSheet: View {
    @Bindable var store: AppShellStore
    let coordinator: ShotCaptureCoordinator
    let prefill: ShotCameraPairingQRPayload?
    var initialHost: String? = nil
    var initialPort: Int? = nil
    var initialDeviceName: String? = nil
    let onDismiss: () -> Void

    @State private var hostInput: String = ""
    @State private var portInput: String = String(ShotCameraProtocol.defaultPortRelease)
    @State private var pinInput: String = ""
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var showingLiveQRScanner: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var waitingSessionId: String? = nil
    @State private var waitingTargetLabel: String = ""
    @State private var pollTask: Task<Void, Never>? = nil
    @State private var errorMessage: String? = nil
    @State private var infoMessage: String? = nil
    @State private var hapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var cleanedHost: String {
        hostInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var resolvedPort: Int? {
        guard let num = Int(portInput.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65_535).contains(num) else {
            return nil
        }
        return num
    }

    private var cleanedPin: String {
        pinInput.filter(\.isNumber)
    }

    private var canSubmitEndpoint: Bool {
        !cleanedHost.isEmpty && resolvedPort != nil && !isSubmitting && waitingSessionId == nil
    }

    private var localClientDeviceName: String {
        if let alias = store.lanCoordinator?.displayName, !alias.isEmpty {
            return alias
        }
        #if canImport(UIKit)
        return UIDevice.current.name
        #else
        return "OpenHOYI"
        #endif
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    qrQuickFillSection
                    hostAddressSection
                    verificationSection

                    if let errorMessage {
                        Text(verbatim: errorMessage)
                            .hoyiTypography(.caption, weightOverride: 550)
                            .foregroundStyle(theme.alarm)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius)
                    }

                    if let infoMessage {
                        HoyiInlineFooterNote(text: infoMessage)
                    }
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .scrollDismissesKeyboard(.interactively)
            .background(theme.page)
            .navigationTitle(strings.bi("配对无线镜头", "Pair Wireless Camera"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close")) {
                        cancelApprovalPolling()
                        onDismiss()
                    }
                    .accessibilityIdentifier("shot_camera_pair_close_button")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shot_camera_pair_sheet_root")
        .onAppear {
            if let prefill {
                applyQRPayload(prefill)
            } else {
                if let initialHost, !initialHost.isEmpty {
                    hostInput = initialHost
                }
                if let initialPort, (1...65_535).contains(initialPort) {
                    portInput = String(initialPort)
                }
                if let initialDeviceName, !initialDeviceName.isEmpty {
                    infoMessage = strings.bi(
                        "已选中「\(initialDeviceName)」，输入 6 位配对码或发起批准即可。",
                        "Selected \"\(initialDeviceName)\". Enter the 6-digit PIN or request approval below."
                    )
                }
            }
        }
        .onDisappear {
            cancelApprovalPolling()
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task { await decodeQRCodeFromPhoto(newItem) }
        }
        .sheet(isPresented: $showingLiveQRScanner) {
            ShotCameraQRScannerSheet(
                onScannedPayload: { payload in
                    showingLiveQRScanner = false
                    applyQRPayload(payload)
                },
                onDismiss: { showingLiveQRScanner = false }
            )
            .hoyiTypeBoundary()
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }

    // MARK: QR Scan / Photo QR / Paste

    private var qrQuickFillSection: some View {
        HoyiGroupedSection(
            title: strings.bi("扫码或粘贴配对信息", "Scan QR or Paste Pairing Link"),
            spacing: 10
        ) {
            HStack(spacing: 8) {
                Button {
                    hapticTick &+= 1
                    if store.runtimeMode == .mock {
                        infoMessage = strings.bi("模拟模式下不支持调用真机扫码，请直接粘贴配对链接或手动输入。", "Live QR scanning is disabled in Demo mode. Paste a pairing link or enter details below.")
                    } else {
                        showingLiveQRScanner = true
                    }
                } label: {
                    Label(strings.bi("扫描二维码", "Scan QR"), systemImage: "qrcode.viewfinder")
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("shot_camera_pair_scan_qr_button")

                PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                    ShotCameraPhotoPickerLabel()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            }

            Button {
                hapticTick &+= 1
                pasteFromClipboard()
            } label: {
                Label(strings.bi("从剪贴板粘贴配对链接或 IP", "Paste Pairing Link or IP"), systemImage: "doc.on.clipboard")
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .disabled(isSubmitting || waitingSessionId != nil)
        }
        .hoyiTypeBoundary()
    }

    // MARK: Host & Port

    private var hostAddressSection: some View {
        HoyiGroupedSection(
            title: strings.bi("镜头设备局域网地址", "Companion Camera LAN Address"),
            spacing: 10
        ) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("IP 地址", "IP Address"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    TextField("192.168.1.32", text: $hostInput)
                        .textFieldStyle(.plain)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .hoyiNumericReadout(.body, weightOverride: 500, rounded: false)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                        .hoyiSurface(.inputField)
                        .accessibilityIdentifier("shot_camera_pair_host_field")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("端口", "Port"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    TextField(String(ShotCameraProtocol.defaultPortRelease), text: $portInput)
                        .textFieldStyle(.plain)
                        .keyboardType(.numberPad)
                        .hoyiNumericReadout(.body, weightOverride: 500, rounded: false)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .frame(width: 96)
                        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                        .hoyiSurface(.inputField)
                        .accessibilityIdentifier("shot_camera_pair_port_field")
                }
            }
        }
        .hoyiTypeBoundary()
    }

    // MARK: 6-Digit PIN & No-PIN Host Approval

    private var verificationSection: some View {
        HoyiGroupedSection(
            title: strings.bi("验证并配对", "Verify & Pair"),
            footer: strings.bi(
                "输入镜头 iPhone 屏幕显示的 6 位配对码即可立即完成绑定；也可免配对码发起请求，在对方屏幕点击「批准配对」。",
                "Enter the 6-digit PIN shown on the companion iPhone, or send a request and tap Approve on the companion screen."
            ),
            spacing: 10
        ) {
            if waitingSessionId != nil {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(strings.bi(
                            "正在等待「\(waitingTargetLabel)」批准配对… 请在对方屏幕上点击「批准」。",
                            "Waiting for \"\(waitingTargetLabel)\" to approve… Tap Approve on the companion device."
                        ))
                        .hoyiTypography(.auxiliary, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        hapticTick &+= 1
                        cancelApprovalPolling()
                    } label: {
                        Text(strings.bi("取消等待", "Cancel Request"))
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                }
                .padding(12)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius)
            } else {
                TextField(strings.bi("输入 6 位配对码", "6-Digit PIN"), text: $pinInput)
                    .textFieldStyle(.plain)
                    .keyboardType(.numberPad)
                    .hoyiNumericReadout(.section, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 12)
                    .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                    .hoyiSurface(.inputField)
                    .accessibilityIdentifier("shot_camera_pair_pin_field")

                Button {
                    hapticTick &+= 1
                    submitPinPair()
                } label: {
                    HStack(spacing: 8) {
                        if isSubmitting {
                            ProgressView().controlSize(.small)
                        }
                        Text(isSubmitting
                             ? strings.bi("正在配对…", "Pairing…")
                             : strings.bi("使用 6 位配对码绑定", "Pair with 6-Digit PIN"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .disabled(!canSubmitEndpoint || cleanedPin.count != 6)
                .accessibilityIdentifier("shot_camera_pair_pin_submit_button")

                Button {
                    hapticTick &+= 1
                    startHostApprovalPair()
                } label: {
                    Text(strings.bi("免配对码：向镜头发起批准请求", "No PIN: Request Approval on Camera"))
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(!canSubmitEndpoint)
                .accessibilityIdentifier("shot_camera_pair_approval_button")
            }
        }
        .hoyiTypeBoundary()
    }

    // MARK: Actions

    private func applyQRPayload(_ payload: ShotCameraPairingQRPayload) {
        hostInput = payload.host
        portInput = String(payload.port)
        if !payload.pin.isEmpty {
            pinInput = payload.pin
        }
        errorMessage = nil
        let label = payload.deviceName.isEmpty ? payload.host : payload.deviceName
        infoMessage = strings.bi(
            "已填入「\(label)」配对信息，点击下方按钮完成绑定。",
            "Filled pairing details for \"\(label)\". Tap below to complete pairing."
        )
    }

    private func pasteFromClipboard() {
        #if canImport(UIKit)
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            infoMessage = strings.bi("剪贴板为空。", "Clipboard is empty.")
            return
        }
        if let decoded = ShotCameraPairingQRCodec.decode(raw) {
            applyQRPayload(decoded)
            return
        }
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2, let port = Int(parts[1]), (1...65_535).contains(port) {
            hostInput = parts[0]
            portInput = String(port)
        } else {
            hostInput = raw
        }
        errorMessage = nil
        infoMessage = strings.bi("已填入局域网地址。", "LAN address filled.")
        #endif
    }

    private func decodeQRCodeFromPhoto(_ item: PhotosPickerItem) async {
        defer { selectedPhotoItem = nil }
        errorMessage = nil
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                errorMessage = strings.bi("无法读取所选图片。", "Could not load selected image.")
                return
            }
            let raw = try await Task.detached(priority: .userInitiated) {
                try Self.detectFirstQRPayload(in: data)
            }.value
            guard let raw, let decoded = ShotCameraPairingQRCodec.decode(raw) else {
                errorMessage = strings.bi("图片中未识别到有效的 OpenHOYI 镜头配对二维码。", "No valid OpenHOYI camera pairing QR code found in the image.")
                return
            }
            applyQRPayload(decoded)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private nonisolated static func detectFirstQRPayload(in data: Data) throws -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        return request.results?
            .compactMap(\.payloadStringValue)
            .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }

    private func submitPinPair() {
        let host = cleanedHost
        guard ShotCameraLanAddressPolicy.isAllowedPrivateHost(host) else {
            errorMessage = strings.bi("仅允许私有局域网 IP 地址。", "Only private LAN IP addresses are allowed.")
            return
        }
        guard let port = resolvedPort, cleanedPin.count == 6 else { return }
        errorMessage = nil
        infoMessage = nil
        isSubmitting = true
        let pin = cleanedPin
        let clientName = localClientDeviceName

        Task { @MainActor in
            defer { isSubmitting = false }
            do {
                _ = try await coordinator.pairRemotePeer(
                    host: host,
                    port: port,
                    pin: pin,
                    clientDeviceName: clientName
                )
                if coordinator.mode == .off {
                    await coordinator.setMode(.remoteCompanion)
                }
                onDismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startHostApprovalPair() {
        let host = cleanedHost
        guard ShotCameraLanAddressPolicy.isAllowedPrivateHost(host) else {
            errorMessage = strings.bi("仅允许私有局域网 IP 地址。", "Only private LAN IP addresses are allowed.")
            return
        }
        guard let port = resolvedPort else { return }
        errorMessage = nil
        infoMessage = nil
        isSubmitting = true
        let clientName = localClientDeviceName

        Task { @MainActor in
            do {
                let req = try await coordinator.requestManualPairRemotePeer(
                    host: host,
                    port: port,
                    clientDeviceName: clientName
                )
                isSubmitting = false
                let sessionId = req.pairSessionId
                guard !sessionId.isEmpty else {
                    errorMessage = strings.bi("对端未返回配对会话，请重试。", "Companion did not return a pair session.")
                    return
                }
                waitingSessionId = sessionId
                waitingTargetLabel = req.deviceName?.isEmpty == false ? (req.deviceName ?? host) : host
                startApprovalPolling(host: host, port: port, sessionId: sessionId)
            } catch {
                isSubmitting = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startApprovalPolling(host: String, port: Int, sessionId: String) {
        pollTask?.cancel()
        let deadline = Date().addingTimeInterval(90)
        pollTask = Task { @MainActor in
            while !Task.isCancelled && Date() < deadline {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard !Task.isCancelled else { return }
                do {
                    if let _ = try await coordinator.pollManualPairStatus(
                        host: host,
                        port: port,
                        pairSessionId: sessionId
                    ) {
                        waitingSessionId = nil
                        if coordinator.mode == .off {
                            await coordinator.setMode(.remoteCompanion)
                        }
                        onDismiss()
                        return
                    }
                } catch {
                    waitingSessionId = nil
                    errorMessage = error.localizedDescription
                    return
                }
            }
            if !Task.isCancelled && waitingSessionId == sessionId {
                waitingSessionId = nil
                errorMessage = strings.bi("等待对端批准超时，请重试。", "Timed out waiting for companion approval.")
            }
        }
    }

    private func cancelApprovalPolling() {
        pollTask?.cancel()
        pollTask = nil
        waitingSessionId = nil
    }
}

// MARK: - Standalone PhotosPicker Label (Swift 6 Strict Concurrency Safe)

private struct ShotCameraPhotoPickerLabel: View {
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        Label(strings.bi("相册识码", "From Photo"), systemImage: "photo")
            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
    }
}

// MARK: - Live Camera QR Scanner Sheet (`openhoyi://cam-pair?...`)

private struct ShotCameraQRScannerSheet: View {
    let onScannedPayload: (ShotCameraPairingQRPayload) -> Void
    let onDismiss: () -> Void

    @State private var permissionDenied: Bool = false
    @State private var invalidQRHint: String? = nil

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if permissionDenied {
                    VStack(spacing: 14) {
                        Text(strings.bi("需要相机权限才能扫描配对二维码。", "Camera permission is required to scan pairing QR codes."))
                            .hoyiTypography(.body)
                            .foregroundStyle(Color.white)
                            .multilineTextAlignment(.center)
                        Button {
                            LanUiFormatters.openSystemSettings()
                        } label: {
                            Text(strings.bi("前往系统设置", "Open Settings"))
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .padding(.horizontal, 20)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                    }
                    .padding(24)
                } else {
                    #if canImport(UIKit)
                    ShotCameraQRScannerRepresentable(
                        onCodeDetected: { raw in
                            if let payload = ShotCameraPairingQRCodec.decode(raw) {
                                onScannedPayload(payload)
                            } else {
                                invalidQRHint = strings.bi(
                                    "识别到的二维码不是 OpenHOYI 无线镜头配对码。",
                                    "Scanned QR code is not an OpenHOYI camera pairing code."
                                )
                            }
                        }
                    )
                    .ignoresSafeArea()
                    #endif

                    VStack {
                        Spacer()
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.85), lineWidth: 2)
                            .frame(width: 240, height: 240)
                        Spacer()
                        Text(invalidQRHint ?? strings.bi("将镜头伴侣屏幕上的配对二维码置于框内", "Align the companion pairing QR code inside the frame"))
                            .hoyiTypography(.caption, weightOverride: 550)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.65)))
                            .padding(.bottom, 28)
                    }
                    .allowsHitTesting(false)
                }
            }
            .navigationTitle(strings.bi("扫描镜头配对二维码", "Scan Camera QR Code"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close"), action: onDismiss)
                }
            }
        }
        .task {
            let granted = await LocalAVShotCameraSource.requestVideoAccessIfNeeded()
            permissionDenied = !granted
        }
        .hoyiTypeBoundary()
    }
}

#if canImport(UIKit)
private struct ShotCameraQRScannerRepresentable: UIViewControllerRepresentable {
    let onCodeDetected: @MainActor (String) -> Void

    func makeUIViewController(context: Context) -> ShotCameraQRScannerViewController {
        let vc = ShotCameraQRScannerViewController()
        vc.onCodeDetected = onCodeDetected
        return vc
    }

    func updateUIViewController(_ uiViewController: ShotCameraQRScannerViewController, context: Context) {
        uiViewController.onCodeDetected = onCodeDetected
    }
}

private final class ShotCameraQRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCodeDetected: (@MainActor (String) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "io.openhoyi.camera.qr-scanner")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var didDeliverValidCode = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer

        configureAndStartSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        updatePreviewRotationIfSupported()
    }

    private func updatePreviewRotationIfSupported() {
        guard let connection = previewLayer?.connection,
              let orientation = view.window?.windowScene?.interfaceOrientation else {
            return
        }
        let angle = CGFloat(
            ShotCameraRotationLockPolicy.fallbackCaptureAngle(
                interfaceOrientationRaw: orientation.rawValue,
                isExternalUVC: false
            )
        )
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let captureSession = session
        sessionQueue.async {
            if captureSession.isRunning {
                captureSession.stopRunning()
            }
        }
    }

    private func configureAndStartSession() {
        let captureSession = session
        sessionQueue.async { [weak self] in
            guard let self else { return }
            captureSession.beginConfiguration()
            captureSession.automaticallyConfiguresApplicationAudioSession = false
            if let device = AVCaptureDevice.default(for: .video),
               let input = try? AVCaptureDeviceInput(device: device),
               captureSession.canAddInput(input) {
                captureSession.addInput(input)
            }
            let output = AVCaptureMetadataOutput()
            if captureSession.canAddOutput(output) {
                captureSession.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
                if output.availableMetadataObjectTypes.contains(.qr) {
                    output.metadataObjectTypes = [.qr]
                }
            }
            captureSession.commitConfiguration()
            captureSession.startRunning()
        }
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = readable.stringValue,
              !value.isEmpty else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self, !self.didDeliverValidCode else { return }
            if ShotCameraPairingQRCodec.decode(value) != nil {
                self.didDeliverValidCode = true
            }
            self.onCodeDetected?(value)
        }
    }
}
#endif
