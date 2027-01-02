@preconcurrency import AVFoundation
import HoyiData
import HoyiNetwork
import HoyiPresentation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Shared Camera Control Formatting Helpers

enum ShotCameraTorchUiHelper {
    static func nextLevel(after current: ShotCameraTorchLevel) -> ShotCameraTorchLevel {
        switch current {
        case .off: return .low
        case .low: return .medium
        case .medium: return .high
        case .high: return .off
        }
    }

    static func symbolName(for level: ShotCameraTorchLevel) -> String {
        switch level {
        case .off: return "flashlight.off.fill"
        case .low, .medium, .high: return "flashlight.on.fill"
        }
    }

    static func shortLabel(for level: ShotCameraTorchLevel, strings: HoyiStrings) -> String {
        switch level {
        case .off: return strings.bi("补光关", "Torch Off")
        case .low: return strings.bi("补光低", "Low")
        case .medium: return strings.bi("补光中", "Med")
        case .high: return strings.bi("补光高", "High")
        }
    }

    static func formatRecClock(seconds: Int) -> String {
        let clamped = max(0, seconds)
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

// MARK: - Reusable Live AVCaptureVideoPreviewLayer & Mock Viewfinder Surface

/// Renders a live `AVCaptureVideoPreviewLayer` in `.live` mode (with tap-to-focus coordinate
/// conversion and automatic rotation handling), or a crisp deterministic synthetic viewfinder
/// in `.mock` mode so Simulator UI tests and offline demos work without hardware camera permissions.
struct ShotCameraPreviewSurfaceView: View {
    let captureSession: AVCaptureSession?
    let snapshotData: Data?
    let isMockMode: Bool
    let lensLabel: String
    let torchLevel: ShotCameraTorchLevel
    let isFocusLocked: Bool
    var onAttachPreviewLayer: ((AVCaptureVideoPreviewLayer) -> Void)? = nil
    var onDetachPreviewLayer: ((AVCaptureVideoPreviewLayer) -> Void)? = nil
    let onTapFocus: ((CGPoint) -> Void)?

    @State private var focusIndicatorLocation: CGPoint? = nil
    @State private var focusIndicatorOpacity: Double = 0
    @State private var focusHideTask: Task<Void, Never>? = nil

    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black

                if !isMockMode, let captureSession {
                    ShotCameraAVPreviewRepresentable(
                        session: captureSession,
                        onAttachPreviewLayer: onAttachPreviewLayer,
                        onDetachPreviewLayer: onDetachPreviewLayer,
                        onTapPoint: { viewPoint, normalizedPoint in
                            triggerFocusFeedback(at: viewPoint)
                            onTapFocus?(normalizedPoint)
                        }
                    )
                } else {
                    mockOrSnapshotPreviewLayer(size: geometry.size)
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            let w = max(1, geometry.size.width)
                            let h = max(1, geometry.size.height)
                            let normalized = CGPoint(
                                x: min(1, max(0, location.x / w)),
                                y: min(1, max(0, location.y / h))
                            )
                            triggerFocusFeedback(at: location)
                            onTapFocus?(normalized)
                        }
                }

                if let loc = focusIndicatorLocation, focusIndicatorOpacity > 0 {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isFocusLocked ? Color.yellow : Color.white,
                            lineWidth: 2
                        )
                        .frame(width: 64, height: 64)
                        .position(loc)
                        .opacity(focusIndicatorOpacity)
                        .allowsHitTesting(false)
                }
            }
            .clipped()
        }
        .onDisappear {
            focusHideTask?.cancel()
            focusHideTask = nil
        }
        .hoyiTypeBoundary()
    }

    @ViewBuilder
    private func mockOrSnapshotPreviewLayer(size: CGSize) -> some View {
        ZStack {
            #if canImport(UIKit)
            if let snapshotData, let image = UIImage(data: snapshotData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                syntheticDarkPreview(size: size)
            }
            #else
            syntheticDarkPreview(size: size)
            #endif
        }
    }

    private func syntheticDarkPreview(size: CGSize) -> some View {
        let minSide = min(size.width, size.height)
        return ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.07, blue: 0.06),
                    Color(red: 0.14, green: 0.11, blue: 0.09),
                    Color(red: 0.06, green: 0.06, blue: 0.06),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 0.34, green: 0.22, blue: 0.14).opacity(torchLevel == .off ? 0.42 : 0.72),
                            Color(red: 0.16, green: 0.11, blue: 0.08).opacity(0.65),
                            Color.black.opacity(0.20),
                        ],
                        center: .center,
                        startRadius: 8,
                        endRadius: max(48, minSide * 0.34)
                    )
                )
                .frame(width: minSide * 0.52, height: minSide * 0.52)

            VStack(spacing: 4) {
                Spacer()
                HStack(spacing: 6) {
                    Text(verbatim: lensLabel)
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(Color.white.opacity(0.85))
                    if isMockMode {
                        Text(strings.bi("模拟取景器", "Demo Viewfinder"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                            .foregroundStyle(Color.white.opacity(0.65))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule(style: .continuous).fill(Color.black.opacity(0.55)))
                .padding(.bottom, 12)
            }
        }
    }

    private func triggerFocusFeedback(at location: CGPoint) {
        focusHideTask?.cancel()
        focusIndicatorLocation = location
        withAnimation(.easeOut(duration: 0.16)) {
            focusIndicatorOpacity = 1.0
        }
        focusHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.28)) {
                focusIndicatorOpacity = 0
            }
        }
    }
}

#if canImport(UIKit)
private final class ShotCameraPreviewUIView: UIView {
    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // Guaranteed by `layerClass`.
        layer as! AVCaptureVideoPreviewLayer
    }

    var onTapPoint: ((CGPoint, CGPoint) -> Void)?
    var onAttachPreviewLayer: ((AVCaptureVideoPreviewLayer) -> Void)?
    var onDetachPreviewLayer: ((AVCaptureVideoPreviewLayer) -> Void)?
    private var didAttachToCoordinator: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        previewLayer.videoGravity = .resizeAspectFill
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            attachIfNeeded()
            updateFallbackVideoRotationIfNeeded()
        } else {
            detachIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        attachIfNeeded()
        updateFallbackVideoRotationIfNeeded()
    }

    func attachIfNeeded() {
        guard !didAttachToCoordinator, let onAttachPreviewLayer else { return }
        didAttachToCoordinator = true
        onAttachPreviewLayer(previewLayer)
    }

    func detachIfNeeded() {
        guard didAttachToCoordinator else { return }
        didAttachToCoordinator = false
        onDetachPreviewLayer?(previewLayer)
    }

    func updateFallbackVideoRotationIfNeeded() {
        // When `AVCaptureDevice.RotationCoordinator` is bound via `onAttachPreviewLayer`, it owns
        // horizon-level preview rotation directly; only fall back to interfaceOrientation otherwise.
        guard !didAttachToCoordinator,
              let connection = previewLayer.connection,
              let orientation = window?.windowScene?.interfaceOrientation else {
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

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        let normalized = previewLayer.captureDevicePointConverted(fromLayerPoint: point)
        let clamped = CGPoint(
            x: min(1.0, max(0.0, normalized.x)),
            y: min(1.0, max(0.0, normalized.y))
        )
        onTapPoint?(point, clamped)
    }
}

private struct ShotCameraAVPreviewRepresentable: UIViewRepresentable {
    let session: AVCaptureSession
    let onAttachPreviewLayer: ((AVCaptureVideoPreviewLayer) -> Void)?
    let onDetachPreviewLayer: ((AVCaptureVideoPreviewLayer) -> Void)?
    let onTapPoint: (CGPoint, CGPoint) -> Void

    func makeUIView(context: Context) -> ShotCameraPreviewUIView {
        let view = ShotCameraPreviewUIView()
        view.previewLayer.session = session
        view.onAttachPreviewLayer = onAttachPreviewLayer
        view.onDetachPreviewLayer = onDetachPreviewLayer
        view.onTapPoint = onTapPoint
        return view
    }

    func updateUIView(_ uiView: ShotCameraPreviewUIView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
        uiView.onAttachPreviewLayer = onAttachPreviewLayer
        uiView.onDetachPreviewLayer = onDetachPreviewLayer
        uiView.onTapPoint = onTapPoint
        uiView.attachIfNeeded()
        uiView.updateFallbackVideoRotationIfNeeded()
    }

    static func dismantleUIView(_ uiView: ShotCameraPreviewUIView, coordinator: ()) {
        uiView.detachIfNeeded()
    }
}
#endif

// MARK: - Centered Circular Bottomless Portafilter Alignment Reticle

struct ShotCameraBottomlessReticleView: View {
    let isRecording: Bool
    var showHintCaption: Bool = true
    var accessibilityId: String? = "shot_camera_companion_reticle"

    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        GeometryReader { geometry in
            let minSide = min(geometry.size.width, geometry.size.height)
            let diameter = max(120, min(280, minSide * 0.56))
            let ringColor: Color = isRecording
                ? Color(red: 0.92, green: 0.30, blue: 0.27).opacity(0.88)
                : Color.white.opacity(0.82)

            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .strokeBorder(
                            ringColor,
                            style: StrokeStyle(lineWidth: 2, dash: [7, 5])
                        )
                        .frame(width: diameter, height: diameter)

                    Circle()
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
                        .frame(width: diameter * 0.62, height: diameter * 0.62)

                    // Center crosshair ticks
                    Rectangle()
                        .fill(ringColor.opacity(0.75))
                        .frame(width: 14, height: 1.5)
                    Rectangle()
                        .fill(ringColor.opacity(0.75))
                        .frame(width: 1.5, height: 14)
                }
                .shadow(color: Color.black.opacity(0.55), radius: 3, x: 0, y: 1)

                if showHintCaption && !isRecording {
                    Text(strings.bi("对准无底粉碗底部中心", "Align bottomless basket center"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(Color.white.opacity(0.92))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.52)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.bi("无底粉碗圆形对准参考框", "Bottomless portafilter alignment reticle"))
        .modifier(OptionalAccessibilityIdModifier(id: accessibilityId))
        .hoyiTypeBoundary()
    }
}

private struct OptionalAccessibilityIdModifier: ViewModifier {
    let id: String?

    func body(content: Content) -> some View {
        if let id, !id.isEmpty {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}

// MARK: - Full-Screen Wireless Companion Camera Screen

/// Full-screen iPhone/iPad Companion Camera mode (`_openhoyi-cam._tcp`).
///
/// Safety & ergonomics invariants:
/// - Keeps screen awake (`UIApplication.shared.isIdleTimerDisabled = true`), gently dims brightness
///   when idle (never while recording), and restores original brightness & idle timer cleanly on exit.
/// - Displays live `AVCaptureVideoPreviewLayer` (or deterministic Mock viewfinder in `.mock` mode)
///   with centered circular bottomless-portafilter alignment reticle.
/// - Surfaces standby / `REC 00:XX` / BLE auto-reconnect paused / transfer progress badges clearly
///   while respecting Dynamic Island and Home Indicator safe areas on both portrait and 440pt landscape.
/// - All controls use non-lazy `HStack`/`VStack`, `>= 48×48pt` hit targets, and `.hoyiTypeBoundary()`.
struct ShotCameraCompanionView: View {
    @Bindable var store: AppShellStore
    let coordinator: ShotCaptureCoordinator
    let onExit: () -> Void

    @State private var showingPairingSheet: Bool = false
    @State private var didActivateCompanion: Bool = false
    @State private var isExiting: Bool = false
    @State private var savedScreenBrightness: CGFloat? = nil
    @State private var isIdleDimmed: Bool = false
    @State private var idleDimTask: Task<Void, Never>? = nil
    @State private var hapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.scenePhase) private var scenePhase

    private var companionStatus: ShotCameraCompanionStatus {
        store.shotCameraCompanionStatus
    }

    private var availableLenses: [ShotCameraLensOption] {
        let lenses = coordinator.framingState.availableLenses
        if !lenses.isEmpty {
            return lenses
        }
        return [
            ShotCameraLensOption(wireId: "0.5x", displayName: "0.5×"),
            ShotCameraLensOption(wireId: "1x", displayName: "1×"),
            ShotCameraLensOption(wireId: "2x", displayName: "2×"),
        ]
    }

    private var activeLensLabel: String {
        if let selected = coordinator.framingState.selectedLensId,
           let matched = availableLenses.first(where: { $0.wireId == selected }) {
            return matched.displayName
        }
        return availableLenses.first?.displayName ?? "1×"
    }

    var body: some View {
        GeometryReader { geometry in
            let isCompactLandscape = geometry.size.height <= 460 && geometry.size.width > geometry.size.height

            ZStack {
                ShotCameraPreviewSurfaceView(
                    captureSession: coordinator.localCaptureSession,
                    snapshotData: coordinator.previewSnapshotData,
                    isMockMode: coordinator.isMockMode,
                    lensLabel: activeLensLabel,
                    torchLevel: coordinator.framingState.torchLevel,
                    isFocusLocked: coordinator.framingState.isFocusAndExposureLocked,
                    onAttachPreviewLayer: { layer in
                        coordinator.attachLocalPreviewLayer(layer)
                    },
                    onDetachPreviewLayer: { layer in
                        coordinator.detachLocalPreviewLayer(layer)
                    },
                    onTapFocus: { normalizedPoint in
                        registerUserInteraction()
                        hapticTick &+= 1
                        let lock = coordinator.framingState.isFocusAndExposureLocked
                        Task {
                            await coordinator.focusAndExpose(at: normalizedPoint, lock: lock)
                        }
                    }
                )
                .ignoresSafeArea()

                ShotCameraBottomlessReticleView(
                    isRecording: companionStatus.isRecording,
                    showHintCaption: !isCompactLandscape,
                    accessibilityId: "shot_camera_companion_reticle"
                )

                // Subtle idle-dim touch-to-wake scrim (tapping anywhere restores full brightness)
                if isIdleDimmed && !companionStatus.isRecording {
                    Color.black.opacity(0.32)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

                VStack(spacing: 0) {
                    ShotCameraCompanionTopBarView(
                        status: companionStatus,
                        isTransferring: coordinator.isTransferring,
                        transferProgress: coordinator.transferProgress,
                        compact: isCompactLandscape,
                        onOpenPendingPairs: {
                            registerUserInteraction()
                            hapticTick &+= 1
                            showingPairingSheet = true
                        }
                    )

                    Spacer(minLength: 8)

                    ShotCameraCompanionControlsDockView(
                        lenses: availableLenses,
                        selectedLensId: coordinator.framingState.selectedLensId ?? availableLenses.first?.wireId,
                        isFocusLocked: coordinator.framingState.isFocusAndExposureLocked,
                        torchLevel: coordinator.framingState.torchLevel,
                        supportsTorch: coordinator.framingState.supportsTorch || coordinator.isMockMode,
                        pendingPairCount: companionStatus.pendingPairCount,
                        compactLandscape: isCompactLandscape,
                        onSelectLens: { wireId in
                            registerUserInteraction()
                            hapticTick &+= 1
                            Task { await coordinator.selectLens(wireId) }
                        },
                        onToggleAeAfLock: {
                            registerUserInteraction()
                            hapticTick &+= 1
                            let next = !coordinator.framingState.isFocusAndExposureLocked
                            Task { await coordinator.setFocusAndExposureLocked(next) }
                        },
                        onCycleTorch: {
                            registerUserInteraction()
                            hapticTick &+= 1
                            let next = ShotCameraTorchUiHelper.nextLevel(after: coordinator.framingState.torchLevel)
                            Task { await coordinator.setTorchLevel(next) }
                        },
                        onOpenPairing: {
                            registerUserInteraction()
                            hapticTick &+= 1
                            showingPairingSheet = true
                        },
                        onExit: {
                            hapticTick &+= 1
                            performExit()
                        }
                    )
                }
                .padding(.horizontal, isCompactLandscape ? 16 : 14)
                .padding(.top, isCompactLandscape ? 6 : 10)
                .padding(.bottom, isCompactLandscape ? 8 : 12)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden(false)
        .persistentSystemOverlays(.automatic)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shot_camera_companion_root")
        .sheet(isPresented: $showingPairingSheet) {
            ShotCameraCompanionPairingSheet(
                store: store,
                onDismiss: { showingPairingSheet = false }
            )
            .presentationDetents([.medium, .large])
            .hoyiTypeBoundary()
        }
        .task {
            await activateCompanionOnAppear()
        }
        .onChange(of: companionStatus.isRecording) { _, recording in
            if recording {
                restoreBrightnessIfDimmed()
                idleDimTask?.cancel()
            } else {
                scheduleIdleDimming()
            }
        }
        .onChange(of: store.isShotCameraCompanionActive) { _, active in
            if didActivateCompanion && !active && !isExiting {
                restoreBrightnessAndCancelDimming()
                onExit()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                restoreBrightnessAndCancelDimming()
            } else if phase == .active && didActivateCompanion && !isExiting {
                #if canImport(UIKit)
                UIApplication.shared.isIdleTimerDisabled = true
                #endif
                scheduleIdleDimming()
            }
        }
        .onDisappear {
            restoreBrightnessAndCancelDimming()
            if store.isShotCameraCompanionActive && !isExiting {
                Task { await store.exitShotCameraCompanionMode() }
            }
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }

    // MARK: - Lifecycle & Brightness / Idle Timer Safety

    private func activateCompanionOnAppear() async {
        #if canImport(UIKit)
        if savedScreenBrightness == nil {
            savedScreenBrightness = Self.activeScreen()?.brightness
        }
        UIApplication.shared.isIdleTimerDisabled = true
        #endif

        if !store.isShotCameraCompanionActive {
            let entered = await store.enterShotCameraCompanionMode()
            if !entered {
                restoreBrightnessAndCancelDimming()
                onExit()
                return
            }
        }
        didActivateCompanion = true
        scheduleIdleDimming()
    }

    private func performExit() {
        guard !isExiting else { return }
        isExiting = true
        restoreBrightnessAndCancelDimming()
        Task { @MainActor in
            await store.exitShotCameraCompanionMode()
            onExit()
        }
    }

    private func registerUserInteraction() {
        restoreBrightnessIfDimmed()
        scheduleIdleDimming()
    }

    private func scheduleIdleDimming() {
        idleDimTask?.cancel()
        guard !companionStatus.isRecording, !isExiting else { return }
        idleDimTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled, !isExiting, !companionStatus.isRecording else { return }
            applyIdleDimming()
        }
    }

    private func applyIdleDimming() {
        guard !isIdleDimmed else { return }
        isIdleDimmed = true
        #if canImport(UIKit)
        if let screen = Self.activeScreen() {
            let base = savedScreenBrightness ?? screen.brightness
            savedScreenBrightness = base
            screen.brightness = min(base, 0.22)
        }
        #endif
    }

    private func restoreBrightnessIfDimmed() {
        guard isIdleDimmed else { return }
        isIdleDimmed = false
        #if canImport(UIKit)
        if let original = savedScreenBrightness, let screen = Self.activeScreen() {
            screen.brightness = original
        }
        #endif
    }

    private func restoreBrightnessAndCancelDimming() {
        idleDimTask?.cancel()
        idleDimTask = nil
        if isIdleDimmed {
            restoreBrightnessIfDimmed()
        } else {
            #if canImport(UIKit)
            if let original = savedScreenBrightness, let screen = Self.activeScreen() {
                screen.brightness = original
            }
            #endif
        }
        store.syncIdleTimer()
    }

    #if canImport(UIKit)
    private static func activeScreen() -> UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?
            .screen
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?
                .screen
    }
    #endif
}

// MARK: - Companion Top Status Badges

private struct ShotCameraCompanionTopBarView: View {
    let status: ShotCameraCompanionStatus
    let isTransferring: Bool
    let transferProgress: Double?
    let compact: Bool
    let onOpenPendingPairs: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if status.isRecording {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(red: 0.92, green: 0.25, blue: 0.22))
                            .frame(width: 9, height: 9)
                        Text(verbatim: "REC \(ShotCameraTorchUiHelper.formatRecClock(seconds: status.recordingElapsedSeconds))")
                            .hoyiNumericReadout(.action, weightOverride: 700, rounded: false)
                            .foregroundStyle(Color.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule(style: .continuous).fill(Color(red: 0.55, green: 0.10, blue: 0.09).opacity(0.92)))
                    .overlay(Capsule(style: .continuous).strokeBorder(Color(red: 0.96, green: 0.42, blue: 0.39), lineWidth: 1))
                    .accessibilityIdentifier("shot_camera_companion_rec_badge")
                } else if isTransferring {
                    let pctText: String = {
                        if let p = transferProgress {
                            return " \(Int((min(1, max(0, p)) * 100).rounded()))%"
                        }
                        return ""
                    }()
                    HStack(spacing: 6) {
                        ProgressView()
                            .tint(Color.white)
                            .controlSize(.small)
                        Text(verbatim: "\(strings.bi("视频回传中", "Uploading"))\(pctText)")
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .foregroundStyle(Color.white)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule(style: .continuous).fill(Color.black.opacity(0.72)))
                    .accessibilityIdentifier("shot_camera_companion_transfer_badge")
                } else {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(status.isServerRunning ? theme.success : theme.preheatAmber)
                            .frame(width: 8, height: 8)
                        Text(status.isServerRunning
                             ? strings.bi("镜头待命中", "Standby · Ready")
                             : strings.bi("正在准备局域网服务…", "Starting LAN Camera…"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .foregroundStyle(Color.white)
                        if !compact, let port = status.boundPort {
                            Text(verbatim: ":\(port)")
                                .hoyiNumericReadout(.navBottomLabel, weightOverride: 500, rounded: false)
                                .foregroundStyle(Color.white.opacity(0.75))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule(style: .continuous).fill(Color.black.opacity(0.68)))
                    .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                    .accessibilityIdentifier("shot_camera_companion_standby_badge")
                }

                // BLE auto-reconnect paused indicator (always shown while Companion mode is active
                // so users know this iPhone will never steal Bluetooth peripherals from the host iPad).
                if status.isActive || status.isBleAutoReconnectPaused {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.slash.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(theme.preheatAmber)
                        Text(compact
                             ? strings.bi("蓝牙已暂停", "BLE Paused")
                             : strings.bi("已暂停蓝牙防抢连", "BLE Auto-Connect Paused"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(Color.white.opacity(0.94))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Capsule(style: .continuous).fill(Color.black.opacity(0.68)))
                    .overlay(Capsule(style: .continuous).strokeBorder(theme.preheatAmber.opacity(0.55), lineWidth: 0.85))
                    .accessibilityIdentifier("shot_camera_companion_ble_paused_badge")
                }

                Spacer(minLength: 4)
            }

            if status.pendingPairCount > 0 {
                Button(action: onOpenPendingPairs) {
                    HStack(spacing: 6) {
                        Image(systemName: "person.badge.key.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text(strings.bi(
                            "有 \(status.pendingPairCount) 条主控设备配对请求，点此批准",
                            "\(status.pendingPairCount) pairing request(s) waiting — Tap to review"
                        ))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    }
                    .foregroundStyle(Color(red: 0.10, green: 0.10, blue: 0.10))
                    .padding(.horizontal, 14)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(Capsule(style: .continuous).fill(theme.preheatAmber))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("shot_camera_companion_pending_pair_banner")
            }
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - Companion Bottom Controls Dock (Non-Lazy, >= 48x48pt)

private struct ShotCameraCompanionControlsDockView: View {
    let lenses: [ShotCameraLensOption]
    let selectedLensId: String?
    let isFocusLocked: Bool
    let torchLevel: ShotCameraTorchLevel
    let supportsTorch: Bool
    let pendingPairCount: Int
    let compactLandscape: Bool
    let onSelectLens: (String) -> Void
    let onToggleAeAfLock: () -> Void
    let onCycleTorch: () -> Void
    let onOpenPairing: () -> Void
    let onExit: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(spacing: compactLandscape ? 8 : 12) {
            if !compactLandscape {
                lensSwitcherRow
            }

            HStack(spacing: 8) {
                if compactLandscape {
                    lensSwitcherRow
                    Spacer(minLength: 6)
                }

                controlPillButton(
                    icon: isFocusLocked ? "lock.fill" : "scope",
                    label: isFocusLocked
                        ? strings.bi("AE/AF 锁", "AE/AF")
                        : strings.bi("对焦锁", "Lock"),
                    highlighted: isFocusLocked,
                    accent: theme.preheatAmber,
                    accessibilityId: "shot_camera_companion_aeaf_lock_button",
                    action: onToggleAeAfLock
                )

                if supportsTorch {
                    controlPillButton(
                        icon: ShotCameraTorchUiHelper.symbolName(for: torchLevel),
                        label: ShotCameraTorchUiHelper.shortLabel(for: torchLevel, strings: strings),
                        highlighted: torchLevel != .off,
                        accent: theme.preheatAmber,
                        accessibilityId: "shot_camera_companion_torch_button",
                        action: onCycleTorch
                    )
                }

                controlPillButton(
                    icon: "qrcode",
                    label: pendingPairCount > 0
                        ? strings.bi("配对(\(pendingPairCount))", "Pair (\(pendingPairCount))")
                        : strings.bi("配对码", "Pair QR"),
                    highlighted: pendingPairCount > 0,
                    accent: theme.preheatAmber,
                    accessibilityId: "shot_camera_companion_pair_button",
                    action: onOpenPairing
                )

                if !compactLandscape {
                    Spacer(minLength: 0)
                }

                Button(action: onExit) {
                    HStack(spacing: 5) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                        Text(strings.bi("退出", "Exit"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(Capsule(style: .continuous).fill(Color(red: 0.78, green: 0.22, blue: 0.20).opacity(0.90)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("shot_camera_companion_exit_button")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.black.opacity(0.70))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
            )
        }
        .hoyiTypeBoundary()
    }

    private var lensSwitcherRow: some View {
        HStack(spacing: 6) {
            ForEach(lenses.prefix(4)) { lens in
                let active = selectedLensId == lens.wireId
                Button {
                    onSelectLens(lens.wireId)
                } label: {
                    Text(verbatim: lens.displayName)
                        .hoyiTypography(.caption, weightOverride: active ? 700 : 550, singleLine: true)
                        .foregroundStyle(active ? Color.black : Color.white)
                        .frame(minWidth: 48, minHeight: 48)
                        .background(
                            Circle()
                                .fill(active ? theme.preheatAmber : Color.black.opacity(0.62))
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(active ? theme.preheatAmber : Color.white.opacity(0.24), lineWidth: 0.85)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("shot_camera_lens_\(lens.wireId)")
            }
        }
    }

    private func controlPillButton(
        icon: String,
        label: String,
        highlighted: Bool,
        accent: Color,
        accessibilityId: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                Text(label)
                    .hoyiTypography(.caption, weightOverride: highlighted ? 700 : 550, singleLine: true)
                    .lineLimit(1)
            }
            .foregroundStyle(highlighted ? Color.black : Color.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            .background(
                Capsule(style: .continuous)
                    .fill(highlighted ? accent : Color.white.opacity(0.14))
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityId)
    }
}

// MARK: - Companion Pairing QR, 6-Digit PIN & Pending Requests Sheet

struct ShotCameraCompanionPairingSheet: View {
    @Bindable var store: AppShellStore
    let onDismiss: () -> Void

    @State private var copiedFeedback: Bool = false
    @State private var hapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var lan: AppLanCoordinator? {
        store.lanCoordinator
    }

    private var addressText: String {
        guard let lan else { return "—" }
        let port = lan.shotCameraBoundPort ?? ShotCameraProtocol.defaultPortRelease
        return "\(lan.effectiveHost):\(port)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let lan, !lan.pendingShotCameraPairs.isEmpty {
                        pendingPairRequestsSection(lan: lan)
                    }

                    HoyiGroupedSection(
                        title: strings.bi("主控设备扫码或输入配对码", "Scan QR or Enter 6-Digit PIN on Main Device"),
                        footer: strings.bi(
                            "在主控 iPad 的「设备 → 镜头 → 无线镜头伴侣」中扫码或输入下方 6 位配对码即可完成绑定。二维码保持纯白静区，深色下亦可稳定识别。",
                            "On your main iPad, open Devices -> Camera -> Wireless Companion and scan this QR code or enter the 6-digit PIN below."
                        )
                    ) {
                        HStack(alignment: .center, spacing: 14) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(strings.bi("一次性 6 位配对码", "One-Time 6-Digit PIN"))
                                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                    .foregroundStyle(theme.muted)

                                Text(verbatim: lan?.shotCameraPin.map { LanUiFormatters.formatPin6($0.pin) } ?? "--- ---")
                                    .hoyiNumericReadout(.title, weightOverride: 700)
                                    .foregroundStyle(theme.ink)
                                    .accessibilityIdentifier("shot_camera_companion_pin_text")

                                Text(verbatim: addressText)
                                    .hoyiNumericReadout(.caption, weightOverride: 500, rounded: false)
                                    .foregroundStyle(theme.muted)

                                HStack(spacing: 8) {
                                    Button {
                                        hapticTick &+= 1
                                        Task { await lan?.rotateShotCameraPin() }
                                    } label: {
                                        Label(strings.bi("刷新配对码", "Refresh PIN"), systemImage: "arrow.clockwise")
                                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                            .padding(.horizontal, 12)
                                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                    }
                                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))

                                    if let qr = lan?.shotCameraQrURI, !qr.isEmpty {
                                        Button {
                                            hapticTick &+= 1
                                            LanUiFormatters.copyToPasteboard(qr)
                                            copiedFeedback = true
                                        } label: {
                                            Text(copiedFeedback
                                                 ? strings.bi("已复制", "Copied")
                                                 : strings.bi("复制链接", "Copy Link"))
                                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                                .padding(.horizontal, 12)
                                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                        }
                                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                                    }
                                }
                            }

                            Spacer(minLength: 4)

                            LanQrCodeView(
                                payload: lan?.shotCameraQrURI ?? "",
                                size: 136,
                                accessibilityId: "shot_camera_companion_qr_code",
                                accessibilityLabelText: strings.bi("无线镜头配对二维码", "Wireless Camera Pairing QR Code")
                            )
                        }
                    }

                    if let lan, !lan.pairedShotCameraPeers.isEmpty {
                        pairedControllersSection(lan: lan)
                    }
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .background(theme.page)
            .navigationTitle(strings.bi("无线镜头配对", "Wireless Camera Pairing"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("完成", "Done"), action: onDismiss)
                        .accessibilityIdentifier("shot_camera_companion_pair_sheet_close")
                }
            }
        }
        .task {
            if let lan, lan.shotCameraPin == nil {
                await lan.ensureShotCameraPin()
            }
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }

    private func pendingPairRequestsSection(lan: AppLanCoordinator) -> some View {
        HoyiGroupedSection(
            title: strings.bi("待确认的配对请求（\(lan.pendingShotCameraPairs.count)）", "Pending Pair Requests (\(lan.pendingShotCameraPairs.count))"),
            spacing: 10
        ) {
            VStack(spacing: 10) {
                ForEach(lan.pendingShotCameraPairs) { req in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(req.clientDeviceName.isEmpty ? req.clientId : req.clientDeviceName)
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.ink)

                        Text(verbatim: "\(strings.bi("核对码", "Code")): \(LanUiFormatters.formatPin6(req.confirmationPin))")
                            .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
                            .foregroundStyle(theme.muted)

                        HStack(spacing: 10) {
                            Button {
                                hapticTick &+= 1
                                Task { await lan.rejectShotCameraPairing(pairSessionId: req.pairSessionId) }
                            } label: {
                                Text(strings.bi("拒绝", "Reject"))
                                    .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                                    .frame(maxWidth: .infinity)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))

                            Button {
                                hapticTick &+= 1
                                Task { await lan.approveShotCameraPairing(pairSessionId: req.pairSessionId) }
                            } label: {
                                Text(strings.bi("批准配对", "Approve"))
                                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                    .frame(maxWidth: .infinity)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                        }
                    }
                    .padding(12)
                    .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius)
                }
            }
        }
        .hoyiTypeBoundary()
    }

    private func pairedControllersSection(lan: AppLanCoordinator) -> some View {
        HoyiGroupedSection(
            title: strings.bi("已配对的主控设备", "Paired Controller Devices"),
            spacing: 8
        ) {
            VStack(spacing: 8) {
                ForEach(lan.pairedShotCameraPeers) { peer in
                    HStack(spacing: 10) {
                        Image(systemName: "ipad.landscape")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(theme.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(peer.clientDeviceName)
                                .hoyiTypography(.auxiliary, weightOverride: 550)
                                .foregroundStyle(theme.ink)
                            Text(strings.bi(
                                "上次连接：\(LanUiFormatters.formatEpochTime(peer.lastConnectedAtMs, zh: true))",
                                "Last seen: \(LanUiFormatters.formatEpochTime(peer.lastConnectedAtMs, zh: false))"
                            ))
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                        }
                        Spacer(minLength: 8)
                        Button {
                            hapticTick &+= 1
                            Task { await lan.revokeShotCameraPeer(clientId: peer.clientId) }
                        } label: {
                            Text(strings.bi("解绑", "Revoke"))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                    }
                    .padding(10)
                    .hoyiSurface(.innerCell)
                }
            }
        }
        .hoyiTypeBoundary()
    }
}
