import HoyiData
import HoyiNetwork
import HoyiPresentation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Compact camera status pill mounted in `ExtractionView` strictly when `coordinator.mode != .off`.
///
/// Visual height matches `ExtractionHeaderBeanPill` (`34pt`) while guaranteeing a `>= 48×48pt`
/// touch target. Tapping opens a lightweight pre-brew framing sheet (live local preview or
/// on-demand remote snapshot refresh + lens/torch controls) without obscuring extraction controls.
struct ExtractionCameraPillView: View {
    @Bindable var store: AppShellStore
    let coordinator: ShotCaptureCoordinator
    var compact: Bool = false
    var photoWallpaper: Bool = false

    @State private var showFramingSheet: Bool = false
    @State private var hapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private enum PillVisualState {
        case recording
        case transferring
        case needsAttention
        case ready
    }

    private var visualState: PillVisualState {
        if coordinator.isRecording {
            return .recording
        }
        if coordinator.isTransferring {
            return .transferring
        }
        if coordinator.cameraPermissionDenied {
            return .needsAttention
        }
        if coordinator.mode == .remoteCompanion {
            if coordinator.activeRemoteEndpointId == nil || coordinator.remoteCompanionActive == false {
                return .needsAttention
            }
        }
        return .ready
    }

    private var labelText: String {
        switch visualState {
        case .recording:
            if compact {
                return strings.bi("录制中", "REC")
            }
            let clock = ShotCameraTorchUiHelper.formatRecClock(seconds: coordinator.recordingElapsedSeconds)
            return "\(strings.bi("录制中", "REC")) \(clock)"
        case .transferring:
            if let progress = coordinator.transferProgress {
                let pct = Int((min(1, max(0, progress)) * 100).rounded())
                return "\(strings.bi("回传中", "Syncing")) \(pct)%"
            }
            return strings.bi("回传中", "Transferring")
        case .needsAttention:
            if coordinator.mode == .remoteCompanion && coordinator.activeRemoteEndpointId == nil {
                return strings.bi("未选镜头", "No Camera")
            }
            if coordinator.mode == .remoteCompanion && coordinator.remoteCompanionActive == false {
                return strings.bi("镜头待唤醒", "Open Cam")
            }
            return strings.bi("镜头需检查", "Check Cam")
        case .ready:
            return strings.bi("镜头就绪", "Cam Ready")
        }
    }

    private var dotColor: Color {
        switch visualState {
        case .recording: return theme.alarm
        case .transferring: return theme.tokens.waterFlow.color
        case .needsAttention: return theme.preheatAmber
        case .ready: return theme.success
        }
    }

    private var pillFill: Color {
        switch visualState {
        case .recording:
            return theme.alarm.opacity(theme.isDark ? 0.24 : 0.12)
        case .needsAttention:
            return theme.warningSurface
        case .transferring, .ready:
            return photoWallpaper ? theme.surface.opacity(0.95) : theme.surface
        }
    }

    private var pillStroke: Color {
        switch visualState {
        case .recording: return theme.alarm.opacity(0.65)
        case .needsAttention: return theme.warningBorder
        case .transferring, .ready: return theme.cardBorderStroke
        }
    }

    var body: some View {
        Button {
            hapticTick &+= 1
            showFramingSheet = true
        } label: {
            HStack(spacing: 5) {
                if visualState == .transferring {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                }

                Image(systemName: "video.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(visualState == .recording ? theme.alarm : theme.ink)

                Text(labelText)
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(visualState == .recording ? theme.alarm : theme.ink)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(Capsule(style: .continuous).fill(pillFill))
            .overlay(Capsule(style: .continuous).strokeBorder(pillStroke, lineWidth: 0.85))
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiChrome)
        .accessibilityLabel(strings.bi("萃取镜头状态与构图预览：\(labelText)", "Shot camera status and framing preview: \(labelText)"))
        .accessibilityIdentifier("extraction_camera_pill")
        .sheet(isPresented: $showFramingSheet) {
            ExtractionCameraFramingSheet(
                store: store,
                coordinator: coordinator,
                onDismiss: { showFramingSheet = false }
            )
            .presentationDetents([.medium, .large])
            .hoyiTypeBoundary()
        }
        .hoyiHaptic(.softImpact, trigger: hapticTick)
        .hoyiTypeBoundary()
    }
}

// MARK: - Lightweight Pre-Brew Framing Preview Sheet

private struct ExtractionCameraFramingSheet: View {
    @Bindable var store: AppShellStore
    let coordinator: ShotCaptureCoordinator
    let onDismiss: () -> Void

    @State private var remoteLensSelection: String? = nil
    @State private var remoteTorchLevel: ShotCameraTorchLevel = .off
    @State private var hapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var isLocalMode: Bool {
        coordinator.mode == .local
    }

    private var displayedLenses: [ShotCameraLensOption] {
        coordinator.framingState.availableLenses
    }

    private var effectiveTorchLevel: ShotCameraTorchLevel {
        isLocalMode ? coordinator.framingState.torchLevel : remoteTorchLevel
    }

    private var activeLensDisplay: String {
        let selected = isLocalMode ? coordinator.framingState.selectedLensId : remoteLensSelection
        if let selected, let found = displayedLenses.first(where: { $0.wireId == selected }) {
            return found.displayName
        }
        return displayedLenses.first?.displayName ?? "1×"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    statusStrip

                    if coordinator.cameraPermissionDenied {
                        permissionNoticeCard
                    } else if !isLocalMode && coordinator.activeRemoteEndpointId == nil {
                        unconfiguredRemoteCard
                    } else {
                        previewStageCard
                        opticalControlsCard
                    }

                    if let err = coordinator.lastErrorNotice, !err.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(theme.alarm)
                            Text(verbatim: err)
                                .hoyiTypography(.caption, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius)
                    }
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .background(theme.page)
            .navigationTitle(strings.bi("无底构图检查", "Bottomless Framing Check"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("完成", "Done"), action: onDismiss)
                        .accessibilityIdentifier("extraction_camera_framing_close")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("extraction_camera_framing_sheet")
        .task {
            if isLocalMode {
                _ = await coordinator.startLocalPreview()
            } else {
                _ = await coordinator.refreshRemoteEndpointInfo()
                remoteLensSelection = coordinator.framingState.selectedLensId
                await refreshRemoteSnapshot()
            }
        }
        .onDisappear {
            if isLocalMode {
                Task { await coordinator.stopLocalPreview() }
            }
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }

    private var statusStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: isLocalMode ? "camera.viewfinder" : "iphone.radiowaves.left.and.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.ink)

            VStack(alignment: .leading, spacing: 2) {
                Text(isLocalMode
                     ? (coordinator.isMockMode
                        ? strings.bi("模拟无底摄像头", "Demo Bottomless Camera")
                        : strings.bi("本机 / USB-C 摄像头", "Local / USB-C Camera"))
                     : (coordinator.activeRemoteDisplayName ?? strings.bi("无线镜头伴侣", "Wireless Companion")))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)

                Text(statusDetailLine)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            Spacer(minLength: 4)

            if let battery = coordinator.remoteCompanionBatteryPercent, !isLocalMode {
                HStack(spacing: 3) {
                    Image(systemName: battery <= 20 ? "battery.25" : "battery.75")
                        .font(.system(size: 12, weight: .semibold))
                    Text(verbatim: "\(battery)%")
                        .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
                }
                .foregroundStyle(battery <= 20 ? theme.alarm : theme.muted)
            }
        }
        .padding(12)
        .hoyiSurface(.groupedSection)
        .hoyiTypeBoundary()
    }

    private var statusDetailLine: String {
        if coordinator.isRecording {
            let clock = ShotCameraTorchUiHelper.formatRecClock(seconds: coordinator.recordingElapsedSeconds)
            return "\(strings.bi("正在录拍萃取视频", "Recording extraction")) · \(clock)"
        }
        if coordinator.isTransferring {
            if let p = coordinator.transferProgress {
                return strings.bi(
                    "正在回传片段（\(Int((min(1, max(0, p)) * 100).rounded()))%）",
                    "Transferring clip (\(Int((min(1, max(0, p)) * 100).rounded()))%)"
                )
            }
            return strings.bi("正在回传视频片段…", "Transferring clip…")
        }
        if !isLocalMode && coordinator.remoteCompanionActive == false {
            return strings.bi("请在对端 iPhone 打开全屏镜头伴侣页面以响应自动录拍", "Open full-screen Companion Camera on the remote iPhone to enable auto-recording")
        }
        return strings.bi("开萃时自动录拍，无需手动操作", "Records automatically when extraction starts")
    }

    private var previewStageCard: some View {
        ZStack {
            if isLocalMode {
                ShotCameraPreviewSurfaceView(
                    captureSession: coordinator.localCaptureSession,
                    snapshotData: coordinator.previewSnapshotData,
                    isMockMode: coordinator.isMockMode,
                    lensLabel: activeLensDisplay,
                    torchLevel: effectiveTorchLevel,
                    isFocusLocked: coordinator.framingState.isFocusAndExposureLocked,
                    onAttachPreviewLayer: { layer in
                        coordinator.attachLocalPreviewLayer(layer)
                    },
                    onDetachPreviewLayer: { layer in
                        coordinator.detachLocalPreviewLayer(layer)
                    },
                    onTapFocus: { normalizedPoint in
                        hapticTick &+= 1
                        let lock = coordinator.framingState.isFocusAndExposureLocked
                        Task { await coordinator.focusAndExpose(at: normalizedPoint, lock: lock) }
                    }
                )
            } else {
                remoteSnapshotStage
            }

            ShotCameraBottomlessReticleView(
                isRecording: coordinator.isRecording,
                showHintCaption: false,
                accessibilityId: nil
            )

            if coordinator.isRefreshingPreview {
                ProgressView()
                    .tint(Color.white)
                    .padding(12)
                    .background(Circle().fill(Color.black.opacity(0.6)))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 240)
        .clipShape(RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous)
                .strokeBorder(theme.cardBorderStroke, lineWidth: 0.75)
        )
        .hoyiTypeBoundary()
    }

    @ViewBuilder
    private var remoteSnapshotStage: some View {
        ZStack {
            Color.black
            #if canImport(UIKit)
            if let data = coordinator.previewSnapshotData, let img = UIImage(data: data) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "camera.metering.center.weighted")
                        .font(.system(size: 28, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.55))
                    Text(strings.bi("点击「刷新构图」获取远端画面", "Tap Refresh Framing to load a remote snapshot"))
                        .hoyiTypography(.caption)
                        .foregroundStyle(Color.white.opacity(0.75))
                }
            }
            #endif
        }
    }

    private var opticalControlsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !displayedLenses.isEmpty {
                HStack(spacing: 8) {
                    ForEach(displayedLenses.prefix(4)) { lens in
                        let selectedId = isLocalMode ? coordinator.framingState.selectedLensId : remoteLensSelection
                        let active = selectedId == lens.wireId
                        Button {
                            hapticTick &+= 1
                            if isLocalMode {
                                Task { await coordinator.selectLens(lens.wireId) }
                            } else {
                                remoteLensSelection = lens.wireId
                                Task { await refreshRemoteSnapshot() }
                            }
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
                    Task {
                        if isLocalMode {
                            await coordinator.refreshPreviewSnapshot()
                        } else {
                            await refreshRemoteSnapshot()
                        }
                    }
                } label: {
                    Label(
                        coordinator.isRefreshingPreview
                            ? strings.bi("刷新中…", "Refreshing…")
                            : strings.bi("刷新构图", "Refresh Framing"),
                        systemImage: "arrow.clockwise"
                    )
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .disabled(coordinator.isRefreshingPreview)
                .accessibilityIdentifier("extraction_camera_refresh_framing_button")

                if coordinator.framingState.supportsTorch || coordinator.isMockMode || !isLocalMode {
                    Button {
                        hapticTick &+= 1
                        let next = ShotCameraTorchUiHelper.nextLevel(after: effectiveTorchLevel)
                        if isLocalMode {
                            Task { await coordinator.setTorchLevel(next) }
                        } else {
                            remoteTorchLevel = next
                            Task { await refreshRemoteSnapshot() }
                        }
                    } label: {
                        Label(
                            ShotCameraTorchUiHelper.shortLabel(for: effectiveTorchLevel, strings: strings),
                            systemImage: ShotCameraTorchUiHelper.symbolName(for: effectiveTorchLevel)
                        )
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(effectiveTorchLevel == .off
                        ? ShotCameraAnyButtonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        : ShotCameraAnyButtonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius))))
                    .accessibilityIdentifier("extraction_camera_framing_torch_button")
                }
            }

            if isLocalMode && (coordinator.framingState.supportsFocusLock || coordinator.isMockMode) {
                Button {
                    hapticTick &+= 1
                    let next = !coordinator.framingState.isFocusAndExposureLocked
                    Task { await coordinator.setFocusAndExposureLocked(next) }
                } label: {
                    Label(
                        coordinator.framingState.isFocusAndExposureLocked
                            ? strings.bi("已锁定对焦与曝光（点此解锁）", "AE/AF Locked (Tap to Unlock)")
                            : strings.bi("锁定当前对焦与曝光", "Lock Focus & Exposure"),
                        systemImage: coordinator.framingState.isFocusAndExposureLocked ? "lock.fill" : "scope"
                    )
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            }
        }
        .padding(12)
        .hoyiSurface(.groupedSection)
        .hoyiTypeBoundary()
    }

    private var permissionNoticeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(strings.bi("需要相机权限以预览与录拍无底萃取视频。", "Camera permission is needed to preview and record bottomless shots."))
                .hoyiTypography(.auxiliary, weightOverride: 550)
                .foregroundStyle(theme.ink)
            Button {
                LanUiFormatters.openSystemSettings()
            } label: {
                Label(strings.bi("前往系统设置", "Open Settings"), systemImage: "gear")
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
        }
        .padding(12)
        .hoyiSurface(.semanticAlarm)
        .hoyiTypeBoundary()
    }

    private var unconfiguredRemoteCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(strings.bi("尚未选择无线镜头", "No Wireless Camera Selected"))
                .hoyiTypography(.action, weightOverride: 700)
                .foregroundStyle(theme.ink)
            Text(strings.bi("请前往「设备 → 镜头」配对另一台 iPhone 或添加局域网开源摄像头。", "Go to Devices -> Camera to pair another iPhone or add a LAN open camera."))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
        }
        .padding(12)
        .hoyiSurface(.semanticWarning)
        .hoyiTypeBoundary()
    }

    private func refreshRemoteSnapshot() async {
        let options = ShotCameraPreviewOptions(
            lens: remoteLensSelection,
            torch: remoteTorchLevel,
            focusPoint: nil,
            maxWidth: 960
        )
        await coordinator.refreshPreviewSnapshot(options: options)
    }
}

/// Lightweight local `ButtonStyle` type eraser to keep SwiftUI generic type depth shallow.
struct ShotCameraAnyButtonStyle: ButtonStyle {
    private let builder: (Configuration) -> AnyView

    init<S: ButtonStyle>(_ style: S) {
        self.builder = { config in AnyView(style.makeBody(configuration: config)) }
    }

    func makeBody(configuration: Configuration) -> some View {
        builder(configuration)
    }
}
