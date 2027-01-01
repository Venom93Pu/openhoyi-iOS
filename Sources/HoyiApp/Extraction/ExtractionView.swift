import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI
import UIKit

/// Live Extraction cockpit:
/// - 7-priority `ExtractionDynamicIslandView` (`0pt` / absent when idle).
/// - Studio v2.1 monochrome 5-state `ExtractionHeaderBeanPill` in the top bar.
/// - `StudioManualHeaderPresentation` monochrome manual header (no redundant 1/1 stepper) on pure left-lever shots.
/// - Hardware safety gate (`ExtractionActionDockPolicy`): strictly hides red `#D9413C` BLE emergency stop on pure
///   physical left-lever `observeOnly` shots (honest monochrome observation bar on iPad; collapsed dock feeding
///   height back to the chart on Studio iPhone portrait).
/// - 6+1 `LiveExtractionCanvasChart` with shared right flow axis, monochrome left-lever opening + 180ms pill,
///   and Settings-toggleable `#378` display smoothing.
/// - Mock-only 30s left-lever simulation toggle (`extraction_mock_manual_lever_button`).
/// - Flat child views with `.hoyiTypeBoundary()` to safeguard the 1 MB iOS main-thread stack.
struct ExtractionView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision
    let onBackToHome: () -> Void

    @State private var showStartConfirmation: Bool = false
    @State private var showMockDebugPanel: Bool = false
    @State private var showReconnectSheet: Bool = false
    @State private var showCompletionReviewSheet: Bool = false
    @State private var showGhostPicker: Bool = false
    @State private var focusedFlowMetric: LiveChartMetric? = nil
    @State private var softHapticTrigger: Int = 0
    @State private var mediumHapticTrigger: Int = 0
    @State private var heavyHapticTrigger: Int = 0
    @State private var errorHapticTrigger: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var isPhoneDevice: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

    private var isPhonePortrait: Bool {
        isPhoneDevice && horizontalSizeClass == .compact && !decision.isPhoneLandscape
    }

    private var currentFrame: ExtractionTelemetry? {
        guard let frame = store.latestCoffeeFrame,
              case .extraction(let ext) = frame,
              store.machineHomeReadings.isFresh else {
            return nil
        }
        return ext
    }

    private var elapsedText: String {
        let secs = Double(store.activeShotElapsedMs) / 1_000.0
        return String(format: "%.1f s", secs)
    }

    private var targetWaterFlowMlPerSecond: Double? {
        store.liveTargetWaterFlowMlPerSecond
    }

    private var shouldCollapseFooterDock: Bool {
        ExtractionActionDockPolicy.shouldCollapseFooter(
            isPhone: isPhoneDevice,
            portrait: isPhonePortrait,
            pureManualLeverActive: store.isPureLeftLeverObserveOnly,
            scaleReadoutVisible: false,
            actionButtonsVisible: false
        )
    }

    private var resolvedChartHeight: CGFloat {
        if decision.compactLandscapeExtraction {
            return 170
        }
        if shouldCollapseFooterDock {
            return 296
        }
        return decision.twoPaneAllowed ? 286 : 236
    }

    var body: some View {
        let manualHeader = StudioManualHeaderPresentation.resolve(
            compactPhonePortrait: isPhonePortrait,
            pureManualLeverActive: store.isPureLeftLeverObserveOnly
        )

        VStack(spacing: 0) {
            // 9-tier Dynamic Island pinned above ScrollView (strictly 0pt / absent when idle).
            if store.islandState.isVisible {
                ExtractionDynamicIslandView(
                    store: store,
                    compact: decision.navigation == .bottomBar || decision.compactLandscapeExtraction,
                    onRequestReconnect: handleReconnectRequest
                )
                .hoyiTypeBoundary()
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.vertical, 6)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("extraction_dynamic_island")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: decision.compactLandscapeExtraction ? 8 : 12) {
                    ExtractionHeaderBarView(
                        store: store,
                        elapsedText: elapsedText,
                        compact: decision.compactLandscapeExtraction || isPhonePortrait,
                        isPhonePortrait: isPhonePortrait,
                        photoWallpaper: isPhotoWallpaper,
                        onBack: {
                            softHapticTrigger &+= 1
                            onBackToHome()
                        },
                        onCycleAcousticRadar: {
                            softHapticTrigger &+= 1
                            Task { await store.cycleBrewAcousticRadarMode() }
                        },
                        onToggleMockPanel: {
                            softHapticTrigger &+= 1
                            showMockDebugPanel.toggle()
                        },
                        onToggleMockManualLever: {
                            mediumHapticTrigger &+= 1
                            Task {
                                if store.mockManualLeverActive {
                                    await store.stopMockManualLever()
                                } else {
                                    _ = await store.startMockManualLever()
                                }
                            }
                        },
                        onTapAiReviewTool: {
                            softHapticTrigger &+= 1
                            if store.aiCompletionReviewTicket != nil {
                                showCompletionReviewSheet = true
                            } else {
                                store.openAiWorkbench()
                            }
                        }
                    )
                    .hoyiTypeBoundary()

                    // Persistent read-only software-tare hint (never Toast!)
                    if store.isReadOnlySoftwareTareScale {
                        readOnlySoftwareTareBanner
                    }

                    // Persistent scale low-battery warning (<=20%; strictly silent when battery is nil)
                    if store.isScaleLowBattery, let pct = store.latestScaleBatteryPercent {
                        scaleLowBatteryBanner(percent: pct)
                    }

                    // Active Curve summary OR Studio Manual Left-Lever header (zero redundant 1/1 stepper)
                    if manualHeader.showStepper {
                        ExtractionActiveCurveStripView(
                            store: store,
                            photoWallpaper: isPhotoWallpaper,
                            onSelectCurve: {
                                softHapticTrigger &+= 1
                                store.selectDestination(.curves)
                            }
                        )
                        .hoyiTypeBoundary()
                    } else {
                        ExtractionStudioManualHeaderView(
                            spec: manualHeader,
                            leverOpeningPercent: store.latestLeverOpeningPercent,
                            photoWallpaper: isPhotoWallpaper
                        )
                        .hoyiTypeBoundary()
                    }

                    // Active advanced curve 1–20 stage live hot-switch progress bar
                    if let hotSwitchStatus = store.activeHotSwitchStatus,
                       hotSwitchStatus.active || store.isShotActiveOrUnsettled
                    {
                        ExtractionAdvancedStageProgressView(
                            status: hotSwitchStatus,
                            language: store.language,
                            photoWallpaper: isPhotoWallpaper
                        )
                        .hoyiTypeBoundary()
                    }

                    // 4-tile live telemetry strip ("—" when stale; raw pressure/temp/weight never smoothed)
                    ExtractionLiveMetricsGridView(
                        store: store,
                        currentFrame: currentFrame,
                        compact: decision.compactLandscapeExtraction,
                        useFourColumns: horizontalSizeClass == .regular || decision.navigation == .rail,
                        photoWallpaper: isPhotoWallpaper,
                        focusedFlowMetric: focusedFlowMetric,
                        onCycleDualFlowFocus: {
                            softHapticTrigger &+= 1
                            focusedFlowMetric = SharedFlowAxis.nextDualFocus(focusedFlowMetric)
                        }
                    )
                    .hoyiTypeBoundary()

                    // 60fps Canvas 6+1 curve chart (shared right flow axis, monochrome lever + 180ms pill, #378 smoother, M7 Ghost overlay, v0.10.0 live weight target & stage cut lines)
                    LiveExtractionCanvasChart(
                        points: store.liveShotPoints,
                        axisMode: decision.fullWidthChartAxisMode,
                        seriesSelection: store.chartSeriesSelection,
                        smoothingPolicy: store.chartDisplaySmoother,
                        leverAvailable: store.hasLeverOpeningInLiveShot,
                        liveLeverOpeningPercent: store.latestLeverOpeningPercent,
                        targetWaterFlowMlPerSecond: store.isPureLeftLeverObserveOnly ? nil : targetWaterFlowMlPerSecond,
                        targetLiquidWeightGrams: store.isPureLeftLeverObserveOnly ? nil : store.liveNextStageTargetWeightGrams,
                        stageMarkers: store.liveHotSwitchStageMarkers,
                        isLiveMode: true,
                        height: resolvedChartHeight,
                        photoWallpaper: isPhotoWallpaper,
                        focusedFlowMetric: focusedFlowMetric,
                        ghostTrack: store.activeGhostTrack,
                        ghostEnabled: store.ghostReferenceEnabled,
                        onToggleGhost: {
                            softHapticTrigger &+= 1
                            Task { await store.toggleGhostReference() }
                        },
                        onOpenGhostPicker: {
                            softHapticTrigger &+= 1
                            showGhostPicker = true
                        },
                        onCycleDualFlowFocus: {
                            softHapticTrigger &+= 1
                            focusedFlowMetric = SharedFlowAxis.nextDualFocus(focusedFlowMetric)
                        },
                        onToggleMetric: { metric in
                            Task { await store.toggleChartSeriesMetric(metric) }
                        }
                    )

                    if let stopReason = store.lastStopReasonText,
                       !store.isShotActiveOrUnsettled,
                       !store.manualShotActive
                    {
                        Text("\(strings("history_status_ended")): \(stopReason)")
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.muted)
                    }

                    // Settled-state 3s post-shot quick review bar (strictly hidden during active extraction / emergency stop)
                    if !store.isShotActiveOrUnsettled,
                       !store.manualShotActive,
                       !store.isStartingExtraction,
                       let quickReviewShotId = store.pendingQuickReviewShotId
                    {
                        PostShotQuickReviewBar(
                            store: store,
                            shotId: quickReviewShotId,
                            photoWallpaper: isPhotoWallpaper
                        )
                    }

                    // Mock-only fault & scenario injector for smoke checklist verification
                    if store.runtimeMode == .mock && showMockDebugPanel {
                        ExtractionMockFaultControlsView(
                            store: store,
                            photoWallpaper: isPhotoWallpaper,
                            onActionHaptic: { softHapticTrigger &+= 1 }
                        )
                        .hoyiTypeBoundary()
                    }
                }
                .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.top, decision.compactLandscapeExtraction ? 6 : 12)
                .padding(.bottom, 12)
            }

            // Fixed bottom action dock (strictly inside safe areas; collapsed on iPhone portrait pure left-lever)
            if !shouldCollapseFooterDock {
                ExtractionBottomActionDockView(
                    store: store,
                    photoWallpaper: isPhotoWallpaper,
                    onRequestStart: {
                        mediumHapticTrigger &+= 1
                        showStartConfirmation = true
                    },
                    onRequestEmergencyStop: {
                        heavyHapticTrigger &+= 1
                        Task { await store.stopExtraction(reason: strings("extraction_stop_manual")) }
                    },
                    onAcknowledgeUnknown: {
                        errorHapticTrigger &+= 1
                        Task { await store.acknowledgeUnknownOutcome() }
                    },
                    onResyncUnknown: {
                        softHapticTrigger &+= 1
                        Task { await store.resyncUnknownMachineWrite() }
                    },
                    onStartPreheat: { targetC in
                        mediumHapticTrigger &+= 1
                        Task { await store.startPreheat(targetC: targetC, curveName: store.activeCurveDisplayName) }
                    },
                    onCancelPreheat: {
                        softHapticTrigger &+= 1
                        Task { await store.cancelPreheat() }
                    },
                    onRequestReconnectScale: handleReconnectRequest
                )
                .hoyiTypeBoundary()
            }
        }
        .hoyiTypeBoundary()
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .hoyiHaptic(.softImpact, trigger: softHapticTrigger)
        .hoyiHaptic(.mediumImpact, trigger: mediumHapticTrigger)
        .hoyiHaptic(.heavyImpact, trigger: heavyHapticTrigger)
        .hoyiHaptic(.error, trigger: errorHapticTrigger)
        .alert(
            strings("extraction_start"),
            isPresented: $showStartConfirmation
        ) {
            Button(strings("extraction_start")) {
                mediumHapticTrigger &+= 1
                Task { await store.startExtraction() }
            }
            Button(strings("curve_back"), role: .cancel) {}
        } message: {
            Text(startConfirmationSummary)
        }
        .sheet(isPresented: $showReconnectSheet) {
            NavigationStack {
                DeviceConnectionView(store: store, decision: decision, presentedInSheet: true)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(strings("island_pop_close")) {
                                showReconnectSheet = false
                            }
                        }
                    }
            }
        }
        .sheet(isPresented: $showCompletionReviewSheet) {
            ExtractionAiCompletionReviewSheet(
                store: store,
                photoWallpaper: isPhotoWallpaper,
                onDismiss: { showCompletionReviewSheet = false }
            )
        }
        .sheet(isPresented: $showGhostPicker) {
            GhostShotPickerSheet(
                store: store,
                photoWallpaper: isPhotoWallpaper
            )
        }
        .task(id: "\(store.ghostReferenceEnabled)|\(store.pinnedGhostShotId ?? "")|\(store.ghostTargetCurveId ?? "")|\(store.ghostDefaultBeanId ?? "")|\(store.historyEntries.count)") {
            await store.refreshActiveGhostTrack()
        }
    }

    private func handleReconnectRequest() {
        if store.isNavigationLocked {
            store.statusBannerMessage = strings("extraction_nav_locked_toast")
            return
        }
        if store.navigationVisibility.isVisible(.scale) {
            store.selectDestination(.scale)
        } else {
            showReconnectSheet = true
        }
    }

    private var readOnlySoftwareTareBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.preheatAmber)
            Text(strings("extraction_software_tare_banner"))
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("extraction_readonly_tare_banner")
    }

    private func scaleLowBatteryBanner(percent: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "battery.25")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(theme.alarm)
            Text(verbatim: strings.bi(
                "蓝牙秤电量偏低（\(percent)%），建议尽快充电。",
                "Scale battery low (\(percent)%). Charge soon."
            ))
            .hoyiTypography(.auxiliary, weightOverride: 550)
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("extraction_scale_low_battery_banner")
    }

    private var startConfirmationSummary: String {
        let modeText = store.runtimeMode == .mock
            ? strings.bi("模拟沙盒", "Demo")
            : strings.bi("实机模式", "Live")
        let safetyNote = strings.bi(
            "确认后机器将开始冲煮，请先放好接液杯。",
            "Brewing starts right away. Place your cup first."
        )
        if let factory = store.activeCurveItem?.factoryCurve ?? store.activeCurve {
            let targetText = factory.weightTenthsGram > 0
                ? String(format: "%.1f g", Double(factory.weightTenthsGram) / 10.0)
                : strings.bi("按水量停止", "Stop by volume")
            return strings.format(
                "extraction_start_message",
                factory.name,
                modeText,
                String(factory.temperatureC),
                String(factory.flowMl),
                targetText,
                safetyNote
            )
        }
        if let custom = store.activeCurveItem?.customDocument {
            if let adv = custom.advancedProfile {
                let effectiveTemp = store.effectiveActiveCurveTemperatureC ?? custom.temperatureC
                let effectiveTarget = store.effectiveActiveCurveTargetHundredthsGram
                let targetText = effectiveTarget > 0
                    ? String(format: "%.1f g", locale: Locale(identifier: "en_US_POSIX"), Double(effectiveTarget) / 100.0)
                    : strings("curve_advanced_end_by_stage")
                return strings.format(
                    "extraction_start_message",
                    custom.name,
                    modeText,
                    String(effectiveTemp),
                    String(adv.totalSafetyWaterBudgetMl),
                    targetText,
                    safetyNote
                )
            }
            let waterMl = custom.assignedWaterTenthsMl / 10
            let targetText = custom.targetHundredthsGram > 0
                ? String(format: "%.1f g", Double(custom.targetHundredthsGram) / 100.0)
                : strings.bi("按水量停止", "Stop by volume")
            return strings.format(
                "extraction_start_message",
                custom.name,
                modeText,
                String(custom.temperatureC),
                String(waterMl),
                targetText,
                safetyNote
            )
        }
        if let seq = store.activeCurveItem?.sequenceDocument {
            let runs = seq.buildRuns()
            let firstTemp = runs.first?.desiredTemperatureC ?? 93
            let totalMl = runs.reduce(0) { $0 + $1.plannedWaterMl }
            let targetText = seq.targetHundredthsGram > 0
                ? String(format: "%.1f g", Double(seq.targetHundredthsGram) / 100.0)
                : strings.bi("共 \(runs.count) 轮序列", "\(runs.count)-run sequence")
            return strings.format(
                "extraction_start_message",
                seq.name,
                modeText,
                String(firstTemp),
                String(totalMl),
                targetText,
                safetyNote
            )
        }
        return strings("home_curve_missing")
    }
}

// MARK: - Flat Header Bar (with Studio Default Bean Pill & Mock 30s Lever Button)

private struct ExtractionHeaderBarView: View {
    @Bindable var store: AppShellStore
    let elapsedText: String
    let compact: Bool
    let isPhonePortrait: Bool
    let photoWallpaper: Bool
    let onBack: () -> Void
    let onCycleAcousticRadar: () -> Void
    let onToggleMockPanel: () -> Void
    let onToggleMockManualLever: () -> Void
    let onTapAiReviewTool: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var activeShotCameraCoordinator: ShotCaptureCoordinator? {
        guard let coordinator = store.shotCaptureCoordinator, coordinator.mode != .off else {
            return nil
        }
        return coordinator
    }

    private var reviewDotColor: Color? {
        switch store.aiExtractionReviewDotState {
        case .hidden:
            return nil
        case .pending:
            return theme.preheatAmber
        case .ready:
            return theme.success
        case .failedOrUnknown:
            return theme.alarm
        }
    }

    private var showsSecondaryToolRow: Bool {
        isPhonePortrait || (store.runtimeMode == .mock && compact)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .bold))
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .circle))
                .disabled(store.isNavigationLocked)
                .accessibilityLabel(strings("task_home_tab"))
                .accessibilityIdentifier("extraction_back_button")

                VStack(alignment: .leading, spacing: 1) {
                    Text(strings("extraction_live_data"))
                        .hoyiTypography(compact ? .action : .section, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    Text("\(strings("extraction_elapsed")): \(elapsedText)")
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
                .layoutPriority(1)

                Spacer(minLength: 4)

                ExtractionHeaderBeanPill(
                    store: store,
                    compact: compact,
                    disabled: store.isNavigationLocked,
                    photoWallpaper: photoWallpaper
                )

                if !isPhonePortrait {
                    ExtractionAcousticRadarCapsule(
                        mode: store.baristaPresenceSettings.brewAcousticRadarMode,
                        pulseNonce: store.acousticPulseNonce,
                        language: store.language,
                        compact: compact,
                        photoWallpaper: photoWallpaper,
                        onTap: onCycleAcousticRadar
                    )
                    .hoyiTypeBoundary()

                    if let cameraCoordinator = activeShotCameraCoordinator {
                        ExtractionCameraPillView(
                            store: store,
                            coordinator: cameraCoordinator,
                            compact: compact,
                            photoWallpaper: photoWallpaper
                        )
                    }
                }

                aiReviewToolButton

                if store.runtimeMode == .mock && !compact {
                    mockManualLeverButton
                    mockInjectToggleButton
                }
            }

            if showsSecondaryToolRow {
                HStack(spacing: 8) {
                    if isPhonePortrait {
                        ExtractionAcousticRadarCapsule(
                            mode: store.baristaPresenceSettings.brewAcousticRadarMode,
                            pulseNonce: store.acousticPulseNonce,
                            language: store.language,
                            compact: compact,
                            photoWallpaper: photoWallpaper,
                            onTap: onCycleAcousticRadar
                        )
                        .hoyiTypeBoundary()

                        if let cameraCoordinator = activeShotCameraCoordinator {
                            ExtractionCameraPillView(
                                store: store,
                                coordinator: cameraCoordinator,
                                compact: false,
                                photoWallpaper: photoWallpaper
                            )
                        }
                    }
                    if store.runtimeMode == .mock && compact {
                        mockManualLeverButton
                        mockInjectToggleButton
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var aiReviewToolButton: some View {
        Button(action: onTapAiReviewTool) {
            Image(systemName: "sparkles")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 24, height: 24)
                .overlay(alignment: .topTrailing) {
                    if let dotColor = reviewDotColor {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 6, height: 6)
                            .offset(x: 2, y: -2)
                            .allowsHitTesting(false)
                            .accessibilityIdentifier("extraction_ai_review_dot")
                    }
                }
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiSubtle(shape: .circle))
        .disabled(store.isNavigationLocked)
        .accessibilityLabel(strings.bi("HOYI.AI 与自动单杯点评", "HOYI.AI & Shot Review"))
        .accessibilityIdentifier("extraction_ai_review_button")
    }

    private var mockManualLeverButton: some View {
        let active = store.mockManualLeverActive
        let disabled = !active && (store.isStartingOrStopping || store.isShotActiveOrUnsettled)
        return Button(action: onToggleMockManualLever) {
            HStack(spacing: 5) {
                Image(systemName: active ? "stop.circle.fill" : "dial.medium")
                    .font(.system(size: 12, weight: .semibold))
                Text(active
                    ? strings("mock_manual_lever_stop")
                    : strings.bi("演示左拨杆", "Demo Left Lever"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .lineLimit(1)
            }
            .foregroundStyle(active ? theme.surface : theme.ink)
            .padding(.horizontal, 11)
            .frame(height: 34)
            .background(
                Capsule(style: .continuous)
                    .fill(active ? theme.ink : theme.innerCellFill)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(active ? theme.ink : theme.cardBorderStroke, lineWidth: 0.75)
            )
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiChrome)
        .disabled(disabled)
        .accessibilityIdentifier("extraction_mock_manual_lever_button")
    }

    private var mockInjectToggleButton: some View {
        Button(action: onToggleMockPanel) {
            HStack(spacing: 5) {
                Image(systemName: "wrench.and.screwdriver")
                    .font(.system(size: 12, weight: .medium))
                Text(strings.bi("演示工具", "Demo Tools"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
            }
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Capsule(style: .continuous).fill(theme.warningSurface))
            .overlay(Capsule(style: .continuous).strokeBorder(theme.warningBorder, lineWidth: 1))
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiChrome)
        .accessibilityIdentifier("extraction_mock_inject_toggle")
    }
}

// MARK: - 3-State Acoustic Radar Capsule (48×48pt Touch Target, ~0.8s Micro-Bar Pulse)

private struct ExtractionAcousticRadarCapsule: View {
    let mode: BrewAcousticRadarMode
    let pulseNonce: Int
    let language: AppLanguage
    let compact: Bool
    let photoWallpaper: Bool
    let onTap: () -> Void

    @State private var pulseStep: Int = 0
    @State private var pulseTask: Task<Void, Never>?

    @Environment(\.hoyiTheme) private var theme

    private var modeLabel: String {
        switch mode {
        case .keyEvents:
            return HoyiV011Strings.string("radar_pill_key_events", language: language)
        case .full:
            return HoyiV011Strings.string("radar_pill_full", language: language)
        case .off:
            return HoyiV011Strings.string("radar_pill_off", language: language)
        }
    }

    private var pillFill: Color {
        switch mode {
        case .off:
            return photoWallpaper ? theme.surface.opacity(0.90) : theme.innerCellFill
        case .keyEvents:
            return photoWallpaper ? theme.surface.opacity(0.96) : theme.surface
        case .full:
            return theme.isStudio
                ? theme.ink
                : theme.primary.opacity(theme.isDark ? 0.24 : 0.14)
        }
    }

    private var pillStroke: Color {
        switch mode {
        case .off:
            return theme.cardBorderStroke
        case .keyEvents:
            return theme.isStudio
                ? theme.ink.opacity(theme.isDark ? 0.22 : 0.16)
                : theme.cardBorderStroke
        case .full:
            return theme.isStudio ? theme.ink : theme.primary.opacity(0.42)
        }
    }

    private var foregroundInk: Color {
        switch mode {
        case .off:
            return theme.muted
        case .keyEvents:
            return theme.ink
        case .full:
            return theme.isStudio ? theme.surface : theme.primary
        }
    }

    private var microBarColor: Color {
        switch mode {
        case .off:
            return theme.muted
        case .keyEvents:
            return theme.isStudio ? theme.ink : theme.primary
        case .full:
            return theme.isStudio ? theme.surface : theme.primary
        }
    }

    private var barHeights: (CGFloat, CGFloat, CGFloat) {
        switch pulseStep {
        case 1:
            return (11, 6, 12)
        case 2:
            return (6, 13, 8)
        case 3:
            return (10, 8, 5)
        default:
            return mode == .full ? (7, 12, 8) : (5, 9, 6)
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Group {
                    if mode == .off {
                        Image(systemName: "speaker.slash")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(foregroundInk)
                    } else {
                        let heights = barHeights
                        HStack(alignment: .center, spacing: 2) {
                            Capsule(style: .continuous)
                                .fill(microBarColor)
                                .frame(width: 2.2, height: heights.0)
                            Capsule(style: .continuous)
                                .fill(microBarColor)
                                .frame(width: 2.2, height: heights.1)
                            Capsule(style: .continuous)
                                .fill(microBarColor)
                                .frame(width: 2.2, height: heights.2)
                        }
                    }
                }
                .frame(width: 12, height: 14, alignment: .center)

                Text(modeLabel)
                    .hoyiTypography(.caption, weightOverride: mode == .off ? 550 : 700, singleLine: true)
                    .foregroundStyle(foregroundInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, compact ? 10 : 12)
            .frame(height: 34)
            .background(
                Capsule(style: .continuous)
                    .fill(pillFill)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(pillStroke, lineWidth: mode == .off ? 0.75 : 0.85)
            )
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiChrome)
        .accessibilityLabel("\(HoyiV011Strings.string("radar_setting_title", language: language)) · \(modeLabel)")
        .accessibilityIdentifier("extraction_acoustic_radar_toggle")
        .onChange(of: pulseNonce) { _, _ in
            triggerPulse()
        }
        .onChange(of: mode) { _, next in
            if next == .off {
                pulseTask?.cancel()
                pulseTask = nil
                pulseStep = 0
            }
        }
        .onDisappear {
            pulseTask?.cancel()
            pulseTask = nil
        }
    }

    private func triggerPulse() {
        pulseTask?.cancel()
        guard mode != .off else {
            pulseStep = 0
            return
        }
        pulseTask = Task { @MainActor in
            withAnimation(.easeInOut(duration: 0.18)) { pulseStep = 1 }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.18)) { pulseStep = 2 }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.18)) { pulseStep = 3 }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.20)) { pulseStep = 0 }
        }
    }
}

// MARK: - Studio Monochrome Manual Left-Lever Header (Zero 1/1 Stepper Noise)

private struct ExtractionStudioManualHeaderView: View {
    let spec: StudioManualHeaderPresentation.Spec
    let leverOpeningPercent: Int?
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "dial.medium.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(theme.ink)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(theme.innerCellFill)
                )

            VStack(alignment: .leading, spacing: 2) {
                if let secondaryKey = spec.secondaryTextKey {
                    Text(strings(secondaryKey))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                }
                if let primaryKey = spec.primaryTextKey {
                    Text(strings(primaryKey))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                }
            }

            Spacer(minLength: 8)

            if let pct = leverOpeningPercent {
                let clamped = min(max(pct, 0), 100)
                HStack(spacing: 5) {
                    Text(strings("chart_series_lever_opening"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Text("\(clamped)%")
                        .hoyiNumericReadout(.action, weightOverride: 700, rounded: true)
                        .foregroundStyle(theme.ink)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.innerCellFill)
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("extraction_studio_manual_header")
    }
}

// MARK: - Active Curve Strip

private struct ExtractionActiveCurveStripView: View {
    @Bindable var store: AppShellStore
    let photoWallpaper: Bool
    let onSelectCurve: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(spacing: 12) {
            if let factory = store.activeCurveItem?.factoryCurve ?? store.activeCurve {
                FactoryCurveSparklineView(curve: factory)
                    .frame(width: 56, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(factory.name)
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        if store.rightLeverAutoActive {
                            rightLeverBadge
                        }
                    }
                    Text("\(factory.temperatureC)°C · \(factory.flowMl) ml")
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
            } else if let item = store.activeCurveItem, let custom = item.customDocument {
                let badgeText: String = custom.isAdvancedMode
                    ? CurveLibraryFilterPolicy.modeBadgeText(for: item, language: store.language)
                    : strings.bi("自建", "Custom")
                let detailLine: String = {
                    if custom.isAdvancedMode {
                        return CurveLibraryFilterPolicy.rowSummary(for: custom, language: store.language)
                    }
                    return "\(custom.temperatureC)°C · \(custom.assignedWaterTenthsMl / 10) ml · \(custom.stages.count)\(strings.bi("段", " stg"))"
                }()
                CustomCurveSparklineView(document: custom)
                    .frame(width: 56, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(CurveLibraryFilterPolicy.displayName(for: item, language: store.language))
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        Text(badgeText)
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule(style: .continuous).fill(theme.selected))
                        if store.rightLeverAutoActive {
                            rightLeverBadge
                        }
                    }
                    Text(verbatim: detailLine)
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            } else if let seq = store.activeCurveItem?.sequenceDocument {
                let runs = seq.buildRuns()
                let totalMl = runs.reduce(0) { $0 + $1.plannedWaterMl }
                let tempPrefix = runs.first.map { "\($0.desiredTemperatureC)°C · " } ?? ""
                SequenceTimelinePreviewView(document: seq)
                    .frame(width: 56, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(seq.name)
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        Text(seq.isPreset ? strings.bi("预设序列", "Preset Seq") : strings.bi("序列", "Sequence"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule(style: .continuous).fill(theme.selected))
                    }
                    Text("\(tempPrefix)\(runs.count)\(strings.bi("轮", " runs")) · \(totalMl) ml")
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
            } else {
                Text(strings("home_curve_missing"))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
            }
            Spacer(minLength: 8)
            Button(action: onSelectCurve) {
                Text(strings("home_curve_select"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .capsule))
            .disabled(store.isNavigationLocked)
        }
        .padding(10)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: photoWallpaper)
    }

    private var rightLeverBadge: some View {
        Text(strings("lever_toolbar_label"))
            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
            .foregroundStyle(theme.surface)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule(style: .continuous).fill(theme.ink))
    }
}

// MARK: - Live Telemetry Grid (with Dual-Flow Column Slot)

private struct ExtractionLiveMetricsGridView: View {
    @Bindable var store: AppShellStore
    let currentFrame: ExtractionTelemetry?
    let compact: Bool
    let useFourColumns: Bool
    let photoWallpaper: Bool
    let focusedFlowMetric: LiveChartMetric?
    let onCycleDualFlowFocus: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var pressureText: String {
        guard let ext = currentFrame else {
            return store.machineHomeReadings.brewPressure
        }
        return String(format: "%.1f bar", Double(ext.pressureTenthsBar) / 10.0)
    }

    private var waterFlowText: String {
        guard let ext = currentFrame else { return MachineHomeReadings.placeholder }
        return String(format: "%.1f mL/s", Double(ext.flowTenthsMlPerSecond) / 10.0)
    }

    private var cupFlowValueText: String {
        guard !store.liveShotPoints.isEmpty else { return MachineHomeReadings.placeholder }
        let derived = store.chartDisplaySmoother.liveCupFlow(store.liveShotPoints)
        guard let last = derived.last, let val = last, val.isFinite else {
            return MachineHomeReadings.placeholder
        }
        return String(format: "%.1f", max(0.0, val))
    }

    private var waterFlowDigits: String {
        guard let ext = currentFrame else { return MachineHomeReadings.placeholder }
        return String(format: "%.1f", Double(ext.flowTenthsMlPerSecond) / 10.0)
    }

    private var dualFlowVisible: Bool {
        let vis = store.chartSeriesSelection.visible
        return vis.contains(.waterFlow) && vis.contains(.flow)
    }

    var body: some View {
        let columnCount = useFourColumns ? 4 : 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount)
        let waterFlowColor = ChartThemeTokens.liveMetricColor(for: .waterFlow, appearance: theme.appearance).color
        let cupFlowColor = ChartThemeTokens.liveMetricColor(for: .flow, appearance: theme.appearance).color

        LazyVGrid(columns: columns, spacing: 8) {
            metricCard(
                label: strings("task_chart_pressure"),
                rawValue: pressureText,
                unit: "bar",
                color: theme.pressure
            )

            if dualFlowVisible {
                dualFlowSlotCard(waterColor: waterFlowColor, cupColor: cupFlowColor)
            } else if store.chartSeriesSelection.visible.contains(.waterFlow) {
                metricCard(
                    label: strings("task_chart_water_flow"),
                    rawValue: waterFlowText,
                    unit: "mL/s",
                    color: waterFlowColor
                )
            } else {
                metricCard(
                    label: strings("task_chart_flow"),
                    rawValue: "\(cupFlowValueText) g/s",
                    unit: "g/s",
                    color: cupFlowColor
                )
            }

            metricCard(
                label: strings("task_chart_temperature"),
                rawValue: store.machineHomeReadings.brewTemperature,
                unit: "°C",
                color: theme.temperature
            )

            metricCard(
                label: strings("task_chart_weight"),
                rawValue: store.freshWeightText,
                unit: "g",
                color: theme.weight
            )
        }
    }

    private func dualFlowSlotCard(waterColor: Color, cupColor: Color) -> some View {
        Button(action: onCycleDualFlowFocus) {
            HStack(spacing: 8) {
                VStack(spacing: 2) {
                    Capsule(style: .continuous)
                        .fill(waterColor)
                        .opacity(focusedFlowMetric == .flow ? 0.35 : 1.0)
                    Capsule(style: .continuous)
                        .fill(cupColor)
                        .opacity(focusedFlowMetric == .waterFlow ? 0.35 : 1.0)
                }
                .frame(width: 3.5)
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                    Text(strings("task_chart_flow_shared"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)

                    dualFlowAlignedRow(
                        label: strings("task_chart_water_flow_short"),
                        digits: waterFlowDigits,
                        unit: "mL/s",
                        color: waterColor,
                        dimmed: focusedFlowMetric == .flow
                    )
                    dualFlowAlignedRow(
                        label: strings("task_chart_cup_flow_short"),
                        digits: cupFlowValueText,
                        unit: "g/s",
                        color: cupColor,
                        dimmed: focusedFlowMetric == .waterFlow
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, compact ? 6 : 8)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .hoyiSurface(.innerCell, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        }
        .buttonStyle(.hoyiChrome)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(strings("task_chart_water_flow")) \(waterFlowDigits) mL/s, \(strings("task_chart_flow")) \(cupFlowValueText) g/s")
        .accessibilityIdentifier("extraction_dual_flow_tile")
    }

    private func dualFlowAlignedRow(
        label: String,
        digits: String,
        unit: String,
        color: Color,
        dimmed: Bool
    ) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                .foregroundStyle(color)
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(digits)
                .hoyiNumericReadout(.auxiliary, weightOverride: 700, rounded: true)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
            // Fixed unit column width matching DualFlowColumnLayout keeps decimals aligned
            Text(unit)
                .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                .foregroundStyle(theme.muted)
                .frame(width: 30, alignment: .leading)
        }
        .opacity(dimmed ? 0.45 : 1.0)
    }

    private func metricCard(label: String, rawValue: String, unit: String, color: Color) -> some View {
        let digits = numericDigits(from: rawValue, removingUnit: unit)
        let showUnit = digits != MachineHomeReadings.placeholder && digits != "-" && digits != "--"

        return HStack(spacing: 10) {
            Capsule(style: .continuous)
                .fill(color)
                .frame(width: 3.5)
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: compact ? 3 : 5) {
                Text(label)
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(color)
                    .lineLimit(1)

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if theme.isStudio {
                        StudioDotMatrixView(
                            text: digits,
                            dotStep: compact ? 2.6 : 3.2,
                            dotRadius: compact ? 1.15 : 1.4,
                            onColor: theme.ink,
                            offColor: theme.ink.opacity(theme.isDark ? 0.08 : 0.07),
                            showOffDots: true,
                            fallbackRole: compact ? .compactMetric : .metricHero,
                            fallbackWeight: 700,
                            accessibilityLabelText: rawValue
                        )
                    } else {
                        Text(digits)
                            .hoyiNumericReadout(compact ? .compactMetric : .metricHero, weightOverride: 700, rounded: true)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                    }

                    if showUnit {
                        Text(unit)
                            .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 8 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(rawValue)")
    }

    private func numericDigits(from raw: String, removingUnit unit: String) -> String {
        let stripped = raw
            .replacingOccurrences(of: unit, with: "")
            .replacingOccurrences(of: "ml/s", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? MachineHomeReadings.placeholder : stripped
    }
}

// MARK: - Mock Fault Injection Panel

private struct ExtractionMockFaultControlsView: View {
    @Bindable var store: AppShellStore
    let photoWallpaper: Bool
    let onActionHaptic: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(strings.bi("模拟状态演示（仅沙盒）", "Demo Scenarios (Sandbox)"))
                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.ink)

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        onActionHaptic()
                        store.injectMockUnknownOutcome(kind: .generic)
                    } label: {
                        mockChipLabel(strings.bi("模拟结果未确认", "Simulate Unconfirmed"))
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("mock_inject_unknown")

                    Button {
                        onActionHaptic()
                        store.setMockReadOnlySoftwareTareScale(!store.mockReadOnlyScaleMode)
                    } label: {
                        mockChipLabel(store.mockReadOnlyScaleMode
                            ? strings.bi("恢复普通秤", "Restore Normal Scale")
                            : strings.bi("模拟只读电子秤", "Simulate Read-Only Scale"))
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("mock_toggle_readonly_scale")
                }

                HStack(spacing: 8) {
                    Button {
                        onActionHaptic()
                        Task { await store.injectMockAlarm(bits: 0x0400) }
                    } label: {
                        mockChipLabel(strings.bi("模拟水箱缺水", "Simulate Tank Empty"))
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("mock_inject_c11")

                    Button {
                        onActionHaptic()
                        Task { await store.injectMockAlarm(bits: 0) }
                    } label: {
                        mockChipLabel(strings.bi("清除告警", "Clear Alarm"))
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("mock_clear_alarm")
                }
            }
        }
        .padding(12)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
    }

    private func mockChipLabel(_ title: String) -> some View {
        Text(title)
            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
    }
}

// MARK: - Safe-Area Bottom Action Dock (Hardware Safety Gate: Observe-Only vs Emergency Stop)

private struct ExtractionBottomActionDockView: View {
    @Bindable var store: AppShellStore
    let photoWallpaper: Bool
    let onRequestStart: () -> Void
    let onRequestEmergencyStop: () -> Void
    let onAcknowledgeUnknown: () -> Void
    let onResyncUnknown: () -> Void
    let onStartPreheat: (Int) -> Void
    let onCancelPreheat: () -> Void
    let onRequestReconnectScale: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var showEmergencyStop: Bool {
        ExtractionActionDockPolicy.shouldShowEmergencyStopButton(
            appShotActiveOrUnsettled: store.isShotActiveOrUnsettled || store.isStartingExtraction || store.shotState == .outcomeUnknown,
            rightLeverAutoActive: store.rightLeverAutoActive,
            pureLeftLeverObserveOnly: store.isPureLeftLeverObserveOnly
        )
    }

    var body: some View {
        VStack(spacing: 8) {
            if store.isPureLeftLeverObserveOnly {
                // Hardware safety red line: pure physical left lever is mechanically valved.
                // App CANNOT close the mechanical valve over BLE; strictly hide red BLE stop button
                // and display an honest monochrome observation bar.
                leftLeverObserveOnlyBar
            } else if store.shotState == .outcomeUnknown {
                HStack(spacing: 8) {
                    Button(action: onRequestEmergencyStop) {
                        HStack(spacing: 8) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 15, weight: .bold))
                            Text(strings("extraction_stop"))
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                    }
                    .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.primaryActionRadius)))

                    Button(action: onAcknowledgeUnknown) {
                        Text(strings("island_unknown_pop_action"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 16)
                            .hoyiPrimaryTouchTarget()
                            .hoyiSurface(.semanticWarning, cornerRadius: theme.primaryActionRadius, photoWallpaper: photoWallpaper)
                    }
                    .buttonStyle(.hoyiChrome)
                    .accessibilityIdentifier("extraction_acknowledge_unknown")
                }
            } else if showEmergencyStop {
                Button(action: onRequestEmergencyStop) {
                    HStack(spacing: 8) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 15, weight: .bold))
                        Text(strings("extraction_stop"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.primaryActionRadius)))
                .accessibilityIdentifier("extraction_emergency_stop")
            } else {
                idleStartDock
            }
        }
        .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .padding(.vertical, 10)
        .hoyiChromeMaterial(
            photoWallpaper: photoWallpaper,
            backdropActive: store.pageBackgroundConfig.isBackdropActive,
            edges: [.bottom, .horizontal]
        )
        .overlay(alignment: .top) {
            HoyiHairlineDivider()
        }
    }

    private var leftLeverObserveOnlyBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "eye.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.ink)
            Text(
                strings.bi(
                    "左拨杆手动萃取中 · 归位即可停水 · App 仅实时记录",
                    "Left lever active · Return lever to stop · Recording live"
                )
            )
            .hoyiTypography(.auxiliary, weightOverride: 550)
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: theme.primaryActionRadius, style: .continuous)
                .fill(theme.innerCellFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.primaryActionRadius, style: .continuous)
                .strokeBorder(theme.ink.opacity(theme.isDark ? 0.24 : 0.16), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("extraction_left_lever_observe_bar")
    }

    @ViewBuilder
    private var idleStartDock: some View {
        let blockedReason = store.startBlockReason
        let studioInfo = store.studioTemperatureMismatchInfo
        let liveStudioBlocked = store.runtimeMode == .live && store.studioNeedsPreheatBeforeStart
        let startDisabled = blockedReason != nil || liveStudioBlocked || store.isStartingOrStopping

        if blockedReason != nil || store.studioNeedsPreheatBeforeStart {
            startBlockStatusCard(blockedReason: blockedReason, studioInfo: studioInfo)
        }

        let buttonTitle: String = {
            if store.isUnknownOutcomeActive {
                return strings("island_unknown_pop_title")
            }
            if store.hasBlockingAlarm {
                return strings("extraction_start_blocked_alarm")
            }
            if store.controlUnresponsive {
                return strings("extraction_start_button_blocked_downlink")
            }
            if store.isAdvancedScaleRequiredBlocked {
                return strings("curve_advanced_requires_scale")
            }
            if liveStudioBlocked, let targetC = studioInfo?.targetC {
                if store.preheatSnapshot.isWarming {
                    return strings.bi("正在预热至 \(targetC)°C…", "Preheating to \(targetC)°C…")
                }
                return strings.bi("需先预热至 \(targetC)°C", "Preheat to \(targetC)°C First")
            }
            return strings("extraction_start")
        }()

        Button(action: onRequestStart) {
            Text(buttonTitle)
                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                .frame(maxWidth: .infinity)
                .hoyiPrimaryTouchTarget()
        }
        .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
        .disabled(startDisabled)
        .accessibilityIdentifier("extraction_start_button")
    }

    @ViewBuilder
    private func startBlockStatusCard(
        blockedReason: String?,
        studioInfo: (currentC: Double, targetC: Int)?
    ) -> some View {
        let amberButtonInk = Color(red: 0.10, green: 0.10, blue: 0.10)
        let isBlockingAlarm = blockedReason != nil && store.hasBlockingAlarm
        let isActivelyWarming = blockedReason == nil && store.preheatSnapshot.isWarming
        let statusIconName: String = {
            if blockedReason != nil {
                return "exclamationmark.triangle.fill"
            }
            return isActivelyWarming ? "flame.fill" : "thermometer.medium"
        }()
        let statusMessage: String = {
            if let blockedReason {
                return blockedReason
            }
            if isActivelyWarming, let info = studioInfo {
                let targetC = store.preheatTargetC ?? info.targetC
                let currentText = String(format: "%.1f", info.currentC)
                return strings.bi(
                    "正在预热至 \(targetC)°C（当前 \(currentText)°C），达温后即可启动萃取。",
                    "Preheating to \(targetC)°C (currently \(currentText)°C); ready to start once in range."
                )
            }
            return store.studioTemperatureMismatchReason ?? ""
        }()
        HStack(spacing: 10) {
            Image(systemName: statusIconName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isBlockingAlarm ? theme.alarm : theme.preheatAmber)
            Text(statusMessage)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if blockedReason != nil && store.isUnknownOutcomeActive {
                HStack(spacing: 6) {
                    if store.canResyncUnknownWrite {
                        Button(action: onResyncUnknown) {
                            Text(strings.bi("重新同步", "Resync"))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.ink)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(
                                    RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                        .fill(theme.surface)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                        .strokeBorder(theme.warningBorder, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.hoyiChrome)
                        .accessibilityIdentifier("extraction_resync_unknown_button")
                    }
                    Button(action: onAcknowledgeUnknown) {
                        Text(strings("island_unknown_pop_action"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .foregroundStyle(amberButtonInk)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(
                                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                    .fill(theme.preheatAmber)
                            )
                    }
                    .buttonStyle(.hoyiChrome)
                    .accessibilityIdentifier("extraction_block_acknowledge_unknown_button")
                }
            } else if blockedReason != nil && store.isAdvancedScaleRequiredBlocked {
                Button(action: onRequestReconnectScale) {
                    Text(strings.bi("连接电子秤", "Connect Scale"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(amberButtonInk)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(
                            RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                .fill(theme.preheatAmber)
                        )
                }
                .buttonStyle(.hoyiChrome)
                .accessibilityIdentifier("extraction_block_connect_scale_button")
            } else if blockedReason == nil, let info = studioInfo {
                if store.preheatSnapshot.isWarming {
                    Button(action: onCancelPreheat) {
                        Text(strings("preheat_nav_cancel"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(
                                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                    .fill(theme.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                    .strokeBorder(theme.warningBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.hoyiChrome)
                    .accessibilityIdentifier("extraction_studio_cancel_preheat_button")
                } else {
                    HStack(spacing: 6) {
                        if store.preheatSnapshot.holdingReady {
                            Button(action: onCancelPreheat) {
                                Text(strings.bi("取消保温", "Cancel Hold"))
                                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                    .background(
                                        RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                            .fill(theme.surface)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                            .strokeBorder(theme.warningBorder, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.hoyiChrome)
                            .accessibilityIdentifier("extraction_studio_cancel_hold_button")
                        }
                        Button {
                            onStartPreheat(info.targetC)
                        } label: {
                            Text(strings.bi("预热至 \(info.targetC)°C", "Preheat to \(info.targetC)°C"))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .foregroundStyle(amberButtonInk)
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(
                                    RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                        .fill(theme.preheatAmber)
                                )
                        }
                        .buttonStyle(.hoyiChrome)
                        .accessibilityIdentifier("extraction_studio_preheat_button")
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(
            isBlockingAlarm ? .semanticAlarm : .semanticWarning,
            cornerRadius: theme.innerCellRadius,
            photoWallpaper: photoWallpaper
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("extraction_start_block_card")
    }
}

// MARK: - Post-Shot Automatic Review Sheet (Exact `completionShotId` Ticket)

private struct ExtractionAiCompletionReviewSheet: View {
    @Bindable var store: AppShellStore
    let photoWallpaper: Bool
    let onDismiss: () -> Void

    @State private var showingReportShare: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let ticket = store.aiCompletionReviewTicket {
                        let result = store.aiCompletionReviewResult
                            ?? store.shotReviewResult(for: ticket.completionShotId)
                        let associatedReports = store.associatedAiReports(forShotId: ticket.completionShotId)
                        AiAutoShotReviewCardView(
                            shotId: ticket.completionShotId,
                            reviewResult: result,
                            activeProfileName: store.aiCoordinator?.effectiveShotReviewProfile.name,
                            isMockMode: store.isAiMockMode,
                            photoWallpaper: photoWallpaper,
                            hasShareableReport: !associatedReports.isEmpty,
                            hasShotVideo: store.mediaRecord(forShotId: ticket.completionShotId)?.transferState == .ready
                                && store.shotVideoFileURL(forShotId: ticket.completionShotId) != nil,
                            activeModelSupportsVision: store.aiCoordinator?.activeModelSupportsVision ?? true,
                            isVisualAutoReviewAuthorized: (store.aiCoordinator?.effectiveShotReviewSupportsVision == true)
                                && (store.aiCoordinator?.isVisualAutoShotReviewAuthorized == true),
                            autoAttachVideoInDeepReview: store.shotCaptureCoordinator?.autoAttachShotVideoInDeepReview ?? true,
                            showVideoHandoffHint: true,
                            onOpenDeepAnalysis: {
                                let shotId = ticket.completionShotId
                                onDismiss()
                                Task {
                                    await store.openAiFromCompletionReview(shotId: shotId)
                                }
                            },
                            onShareReport: {
                                showingReportShare = true
                            }
                        )
                        .hoyiTypeBoundary()

                        Button {
                            Task {
                                await store.aiCoordinator?.dismissCompletionReviewTicket()
                                onDismiss()
                            }
                        } label: {
                            Text(strings.bi("已阅并清除状态点", "Mark Read & Clear Dot"))
                                .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        .accessibilityIdentifier("extraction_ai_review_clear_dot_button")
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(strings.bi("暂无待查看的出杯点评", "No Pending Shot Review"))
                                .hoyiTypography(.action, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                            Button {
                                onDismiss()
                                store.openAiWorkbench()
                            } label: {
                                Text(strings.bi("打开 HOYI.AI 顾问", "Open HOYI.AI Advisor"))
                                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                    .frame(maxWidth: .infinity)
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                        }
                        .padding(14)
                        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
                    }
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .hoyiReadableContentWidth(enabled: true)
            }
            .background(theme.page)
            .navigationTitle(strings.bi("本杯 AI 自动点评", "Shot AI Review"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close"), action: onDismiss)
                        .hoyiTouchTarget()
                }
            }
            .sheet(isPresented: $showingReportShare) {
                if let ticket = store.aiCompletionReviewTicket {
                    let reports = store.associatedAiReports(forShotId: ticket.completionShotId)
                    let primary = reports.first
                    let fallbackText = (store.aiCompletionReviewResult ?? store.shotReviewResult(for: ticket.completionShotId))?.text ?? ""
                    let body = primary?.markdownBody ?? AiReportMarkdownParser.formatAutoShotReviewMarkdown(
                        rawText: fallbackText,
                        language: store.language
                    )
                    AiReportShareWorkbenchView(
                        store: store,
                        title: primary?.title ?? strings.bi("AI 自动单杯点评", "AI Auto Shot Review"),
                        markdownBody: body,
                        createdAtMs: primary?.createdAtMs ?? Int64(Date().timeIntervalSince1970 * 1_000),
                        modelName: primary?.modelLabel ?? store.aiCoordinator?.effectiveShotReviewProfile.name,
                        initialShotId: ticket.completionShotId,
                        associatedReports: reports,
                        onDismiss: { showingReportShare = false }
                    )
                }
            }
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - Live Advanced Curve 1–20 Stage Progress Banner (Flat, Stack-Safe)

private struct ExtractionAdvancedStageProgressView: View {
    let status: HotSwitchExecutionController.LiveStatus
    let language: AppLanguage
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme

    private var stageProgressLabel: String {
        HoyiV010Strings.format(
            "extraction_stage_progress",
            language: language,
            status.currentStageNumber,
            status.totalStages
        )
    }

    private var actionBadgeText: String {
        let mode = AdvancedCurveEditorCopyPolicy.stageActionCapsuleTitle(status.currentStageAction, language: language)
        switch status.currentStageAction {
        case .bloom:
            return mode
        case .flow:
            let rate = String(format: "%.1f mL/s", locale: Locale(identifier: "en_US_POSIX"), Double(status.currentStageTargetTenths) / 10.0)
            return "\(mode) \(rate)"
        case .pressureConstant, .pressureFollow:
            let bar = String(format: "%.1f bar", locale: Locale(identifier: "en_US_POSIX"), Double(status.currentStageTargetTenths) / 10.0)
            return "\(mode) \(bar)"
        }
    }

    private var exitTargetText: String {
        switch status.currentStageExitType {
        case .weight:
            return String(format: "→ %.1f g", locale: Locale(identifier: "en_US_POSIX"), Double(status.currentStageExitValue) / 100.0)
        case .time:
            return "→ \(status.currentStageExitValue) s"
        case .water:
            return String(format: "→ %.0f mL", locale: Locale(identifier: "en_US_POSIX"), Double(status.currentStageExitValue) / 10.0)
        }
    }

    private var activeStageAccent: Color {
        switch status.currentStageAction {
        case .pressureConstant, .pressureFollow:
            return theme.pressure
        case .flow:
            return ChartThemeTokens.liveMetricColor(for: .waterFlow, appearance: theme.appearance).color
        case .bloom:
            return theme.preheatAmber
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(verbatim: stageProgressLabel)
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.surface)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule(style: .continuous).fill(activeStageAccent))
                    .monospacedDigit()

                if !status.currentStageName.isEmpty {
                    Text(status.currentStageName)
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                }

                Text(verbatim: actionBadgeText)
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(verbatim: exitTargetText)
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(activeStageAccent)
                    .monospacedDigit()
                    .lineLimit(1)
            }

            HStack(spacing: 2) {
                ForEach(0..<max(status.totalStages, 1), id: \.self) { idx in
                    let isDone = idx < status.currentStageIndex
                    let isCurrent = idx == status.currentStageIndex
                    Capsule(style: .continuous)
                        .fill(
                            isCurrent
                                ? activeStageAccent
                                : (isDone ? activeStageAccent.opacity(0.45) : theme.hairlineColor)
                        )
                        .frame(height: isCurrent ? 5 : 3.5)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .hoyiSurface(.card, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("extraction_advanced_stage_progress")
    }
}
