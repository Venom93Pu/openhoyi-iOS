import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI

/// Live Extraction cockpit:
/// - 7-priority `ExtractionDynamicIslandView` (`0pt` / absent when idle).
/// - Persistent read-only software-tare banner (never Toast) when connected to a read-only scale.
/// - Borderless Level-2 telemetry tiles with locked 4-metric semantic accent bars (5×7 LED dot-matrix in Studio,
///   `SF Pro Rounded` `.metricHero` in Classic).
/// - 60fps SwiftUI `Canvas` 4-metric chart honoring `.allScales` vs `.focusedScale`.
/// - Explicit 2-step confirmation before starting extraction.
/// - Fixed translucent chrome bottom dock with red Emergency Stop button (`>= 48×56pt`) inside safe areas.
struct ExtractionView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision
    let onBackToHome: () -> Void

    @State private var showStartConfirmation: Bool = false
    @State private var showMockDebugPanel: Bool = false
    @State private var showReconnectSheet: Bool = false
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

    private var currentFrame: ExtractionTelemetry? {
        guard let frame = store.latestCoffeeFrame,
              case .extraction(let ext) = frame,
              store.machineHomeReadings.isFresh else {
            return nil
        }
        return ext
    }

    private var pressureText: String {
        guard let ext = currentFrame else {
            return store.machineHomeReadings.brewPressure
        }
        return String(format: "%.1f bar", Double(ext.pressureTenthsBar) / 10.0)
    }

    private var flowText: String {
        guard let ext = currentFrame else { return MachineHomeReadings.placeholder }
        return String(format: "%.1f ml/s", Double(ext.flowTenthsMlPerSecond) / 10.0)
    }

    private var temperatureText: String {
        store.machineHomeReadings.brewTemperature
    }

    private var elapsedText: String {
        let secs = Double(store.activeShotElapsedMs) / 1_000.0
        return String(format: "%.1f s", secs)
    }

    private var isStopDockVisible: Bool {
        store.isShotActiveOrUnsettled || store.isStartingExtraction || store.shotState == .outcomeUnknown
    }

    var body: some View {
        VStack(spacing: 0) {
            // 7-tier Dynamic Island pinned above ScrollView (strictly 0pt / absent when idle; never scrolls off-screen).
            if store.islandState.isVisible {
                ExtractionDynamicIslandView(
                    store: store,
                    compact: decision.navigation == .bottomBar || decision.compactLandscapeExtraction,
                    onRequestReconnect: handleReconnectRequest
                )
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.vertical, 6)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("extraction_dynamic_island")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: decision.compactLandscapeExtraction ? 8 : 12) {
                    headerBar.hoyiTypeBoundary()

                    // Persistent read-only software-tare hint (never Toast!)
                    if store.isReadOnlySoftwareTareScale {
                        readOnlySoftwareTareBanner
                    }

                    // Active Curve summary
                    activeCurveStrip.hoyiTypeBoundary()

                    // 4-metric live telemetry strip ("—" when stale)
                    liveMetricsGrid.hoyiTypeBoundary()

                    // 60fps Canvas 4-metric chart (ExtractionView spans full content width, never split two-pane).
                    LiveExtractionCanvasChart(
                        points: store.liveShotPoints,
                        axisMode: decision.fullWidthChartAxisMode,
                        height: decision.compactLandscapeExtraction ? 170 : (decision.twoPaneAllowed ? 280 : 230),
                        photoWallpaper: isPhotoWallpaper
                    )

                    if let stopReason = store.lastStopReasonText, !store.isShotActiveOrUnsettled {
                        Text("\(strings("history_status_ended")): \(stopReason)")
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.muted)
                    }

                    // Mock-only fault & scenario injector for smoke checklist verification
                    if store.runtimeMode == .mock {
                        mockFaultControls.hoyiTypeBoundary()
                    }
                }
                .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.top, decision.compactLandscapeExtraction ? 6 : 12)
                .padding(.bottom, 12)
            }

            // Fixed bottom action dock (strictly inside safe areas for iPhone 18 Pro Max & iPad)
            bottomActionDock.hoyiTypeBoundary()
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

    // MARK: - Subviews

    private var headerBar: some View {
        HStack(spacing: 10) {
            Button {
                softHapticTrigger &+= 1
                onBackToHome()
            } label: {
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
                    .hoyiTypography(decision.compactLandscapeExtraction ? .action : .section, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                Text("\(strings("extraction_elapsed")): \(elapsedText)")
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            Spacer(minLength: 8)

            if store.runtimeMode == .mock {
                Button {
                    softHapticTrigger &+= 1
                    showMockDebugPanel.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 12, weight: .medium))
                        Text(strings.bi("模拟注入", "Mock Inject"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    }
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(Capsule(style: .continuous).fill(theme.warningSurface))
                    .overlay(Capsule(style: .continuous).strokeBorder(theme.warningBorder, lineWidth: 1))
                }
                .buttonStyle(.hoyiChrome)
                .accessibilityIdentifier("extraction_mock_inject_toggle")
            }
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

    private var activeCurveStrip: some View {
        HStack(spacing: 12) {
            if let factory = store.activeCurveItem?.factoryCurve ?? store.activeCurve {
                FactoryCurveSparklineView(curve: factory)
                    .frame(width: 56, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(factory.name)
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    Text("\(factory.temperatureC)°C · \(factory.flowMl) ml")
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
            } else if let custom = store.activeCurveItem?.customDocument {
                CustomCurveSparklineView(document: custom)
                    .frame(width: 56, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(custom.name)
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        Text(strings.bi("自建", "Custom"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule(style: .continuous).fill(theme.selected))
                    }
                    Text("\(custom.temperatureC)°C · \(custom.assignedWaterTenthsMl / 10) ml · \(custom.stages.count)\(strings.bi("段", " stg"))")
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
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
            Button {
                softHapticTrigger &+= 1
                store.selectDestination(.curves)
            } label: {
                Text(strings("home_curve_select"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .capsule))
            .disabled(store.isNavigationLocked)
        }
        .padding(10)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: isPhotoWallpaper)
    }

    private var liveMetricsGrid: some View {
        let columnCount = (horizontalSizeClass == .regular || decision.navigation == .rail) ? 4 : 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount)
        return LazyVGrid(
            columns: columns,
            spacing: 8
        ) {
            metricCard(label: strings("task_chart_pressure"), rawValue: pressureText, unit: "bar", color: theme.pressure)
            metricCard(label: strings("task_chart_flow"), rawValue: flowText, unit: "ml/s", color: theme.flow)
            metricCard(label: strings("task_chart_temperature"), rawValue: temperatureText, unit: "°C", color: theme.temperature)
            metricCard(label: strings("task_chart_weight"), rawValue: store.freshWeightText, unit: "g", color: theme.weight)
        }
    }

    private func metricCard(label: String, rawValue: String, unit: String, color: Color) -> some View {
        let digits = numericDigits(from: rawValue, removingUnit: unit)
        let showUnit = digits != MachineHomeReadings.placeholder && digits != "-" && digits != "--"
        let compact = decision.compactLandscapeExtraction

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
        .hoyiSurface(.innerCell, cornerRadius: theme.cardRadius, photoWallpaper: isPhotoWallpaper)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(rawValue)")
    }

    private func numericDigits(from raw: String, removingUnit unit: String) -> String {
        let stripped = raw
            .replacingOccurrences(of: unit, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? MachineHomeReadings.placeholder : stripped
    }

    @ViewBuilder
    private var mockFaultControls: some View {
        if showMockDebugPanel {
            VStack(alignment: .leading, spacing: 8) {
                Text(strings.bi("Mock 故障注入（仅演示沙盒）", "Mock Fault Injection (Sandbox Only)"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                    Button {
                        softHapticTrigger &+= 1
                        store.injectMockUnknownOutcome(kind: .generic)
                    } label: {
                        mockChipLabel(strings.bi("注入 UNKNOWN", "Inject UNKNOWN"))
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("mock_inject_unknown")

                    Button {
                        softHapticTrigger &+= 1
                        Task { await store.injectMockAlarm(bits: 0x0400) }
                    } label: {
                        mockChipLabel(strings.bi("注入 C11 缺水告警", "Inject C11 Tank Alarm"))
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("mock_inject_c11")

                    Button {
                        softHapticTrigger &+= 1
                        Task { await store.injectMockAlarm(bits: 0) }
                    } label: {
                        mockChipLabel(strings.bi("清除模拟告警", "Clear Mock Alarm"))
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("mock_clear_alarm")

                    Button {
                        softHapticTrigger &+= 1
                        store.setMockReadOnlySoftwareTareScale(!store.mockReadOnlyScaleMode)
                    } label: {
                        mockChipLabel(store.mockReadOnlyScaleMode
                            ? strings.bi("恢复普通秤", "Restore Normal Scale")
                            : strings.bi("切换只读软去皮秤", "Read-Only Software Tare"))
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("mock_toggle_readonly_scale")
                }
            }
            .padding(12)
            .hoyiSurface(.semanticWarning, cornerRadius: theme.cardRadius, photoWallpaper: isPhotoWallpaper)
        }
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

    // MARK: - Fixed Safe-Area Bottom Action Dock (Emergency Stop Always Reachable)

    private var bottomActionDock: some View {
        VStack(spacing: 8) {
            if store.shotState == .outcomeUnknown {
                HStack(spacing: 8) {
                    Button {
                        heavyHapticTrigger &+= 1
                        Task { await store.stopExtraction(reason: strings("extraction_stop_manual")) }
                    } label: {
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

                    Button {
                        errorHapticTrigger &+= 1
                        Task { await store.acknowledgeUnknownOutcome() }
                    } label: {
                        Text(strings("island_unknown_pop_action"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 16)
                            .hoyiPrimaryTouchTarget()
                            .hoyiSurface(.semanticWarning, cornerRadius: theme.primaryActionRadius, photoWallpaper: isPhotoWallpaper)
                    }
                    .buttonStyle(.hoyiChrome)
                    .accessibilityIdentifier("extraction_acknowledge_unknown")
                }
            } else if isStopDockVisible {
                Button {
                    heavyHapticTrigger &+= 1
                    Task { await store.stopExtraction(reason: strings("extraction_stop_manual")) }
                } label: {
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
                    if liveStudioBlocked, let targetC = studioInfo?.targetC {
                        return strings.bi("需先预热至 \(targetC)°C", "Preheat to \(targetC)°C First")
                    }
                    return strings("extraction_start")
                }()

                Button {
                    mediumHapticTrigger &+= 1
                    showStartConfirmation = true
                } label: {
                    Text(buttonTitle)
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                .disabled(startDisabled)
                .accessibilityIdentifier("extraction_start_button")
            }
        }
        .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .padding(.vertical, 10)
        .hoyiChromeMaterial(
            photoWallpaper: isPhotoWallpaper,
            backdropActive: store.pageBackgroundConfig.isBackdropActive,
            edges: [.bottom, .horizontal]
        )
        .overlay(alignment: .top) {
            HoyiHairlineDivider()
        }
    }

    @ViewBuilder
    private func startBlockStatusCard(
        blockedReason: String?,
        studioInfo: (currentC: Double, targetC: Int)?
    ) -> some View {
        let amberButtonInk = Color(red: 0.10, green: 0.10, blue: 0.10)
        let isBlockingAlarm = blockedReason != nil && store.hasBlockingAlarm
        HStack(spacing: 10) {
            Image(systemName: blockedReason != nil ? "exclamationmark.triangle.fill" : "thermometer.medium")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isBlockingAlarm ? theme.alarm : theme.preheatAmber)
            Text(blockedReason ?? store.studioTemperatureMismatchReason ?? "")
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if blockedReason != nil && store.isUnknownOutcomeActive {
                HStack(spacing: 6) {
                    if store.canResyncUnknownWrite {
                        Button {
                            softHapticTrigger &+= 1
                            Task { await store.resyncUnknownMachineWrite() }
                        } label: {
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
                    Button {
                        errorHapticTrigger &+= 1
                        Task { await store.acknowledgeUnknownOutcome() }
                    } label: {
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
            } else if blockedReason == nil, let info = studioInfo {
                if store.preheatSnapshot.isWarming {
                    Button {
                        softHapticTrigger &+= 1
                        Task { await store.cancelPreheat() }
                    } label: {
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
                            Button {
                                softHapticTrigger &+= 1
                                Task { await store.cancelPreheat() }
                            } label: {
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
                            mediumHapticTrigger &+= 1
                            Task { await store.startPreheat(targetC: info.targetC, curveName: store.activeCurveDisplayName) }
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
            photoWallpaper: isPhotoWallpaper
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("extraction_start_block_card")
    }

    private var startConfirmationSummary: String {
        let modeText = store.runtimeMode == .mock ? "MOCK" : "LIVE"
        let safetyNote = strings.bi(
            "确认后将立即发送启动指令，请先放置接液杯并确认周边安全。",
            "Pressing Start sends the brew command immediately. Ensure cup placement and machine clearance."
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
