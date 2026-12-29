import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI

/// M1 Live Extraction screen featuring:
/// - 7-priority `ExtractionDynamicIslandView` (`0pt` height when idle).
/// - Persistent read-only software-tare banner (never Toast) when connected to a read-only scale.
/// - 60fps SwiftUI `Canvas` 4-metric chart honoring `.allScales` vs `.focusedScale`.
/// - Explicit 2-step confirmation before starting extraction.
/// - Fixed red emergency Stop button (`>= 48×56pt`) inside safe areas on both iPad and iPhone 18 Pro Max.
struct ExtractionView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision
    let onBackToHome: () -> Void

    @State private var showStartConfirmation: Bool = false
    @State private var showMockDebugPanel: Bool = false
    @State private var showReconnectSheet: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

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
            // 7-tier Dynamic Island pinned above ScrollView (strictly 0pt height when idle; never scrolls off-screen).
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
                    headerBar

                    // Persistent read-only software-tare hint (never Toast!)
                    if store.isReadOnlySoftwareTareScale {
                        readOnlySoftwareTareBanner
                    }

                    // Active Curve summary
                    activeCurveStrip

                    // 4-metric live telemetry strip ("—" when stale)
                    liveMetricsGrid

                    // 60fps Canvas 4-metric chart (ExtractionView spans full content width, never split two-pane).
                    LiveExtractionCanvasChart(
                        points: store.liveShotPoints,
                        axisMode: decision.fullWidthChartAxisMode,
                        height: decision.compactLandscapeExtraction ? 170 : (decision.twoPaneAllowed ? 280 : 230)
                    )

                    if let stopReason = store.lastStopReasonText, !store.isShotActiveOrUnsettled {
                        Text("\(strings("history_status_ended")): \(stopReason)")
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.muted)
                    }

                    // Mock-only fault & scenario injector for M1 smoke checklist verification
                    if store.runtimeMode == .mock {
                        mockFaultControls
                    }
                }
                .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.top, decision.compactLandscapeExtraction ? 6 : 12)
                .padding(.bottom, 12)
            }

            // Fixed bottom action dock (strictly inside safe areas for iPhone 18 Pro Max & iPad)
            bottomActionDock
        }
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .alert(
            strings("extraction_start"),
            isPresented: $showStartConfirmation
        ) {
            Button(strings("extraction_start")) {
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
            Button(action: onBackToHome) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(store.isNavigationLocked ? theme.onDisabled : theme.ink)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(Circle().fill(theme.surface))
                    .overlay(Circle().stroke(theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(store.isNavigationLocked)
            .accessibilityLabel(strings("task_home_tab"))
            .accessibilityIdentifier("extraction_back_button")

            VStack(alignment: .leading, spacing: 1) {
                Text(strings("extraction_live_data"))
                    .hoyiTypography(decision.compactLandscapeExtraction ? .action : .section, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                Text("\(strings("extraction_elapsed")): \(elapsedText)")
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            Spacer(minLength: 8)

            if store.runtimeMode == .mock {
                Button {
                    showMockDebugPanel.toggle()
                } label: {
                    Text(strings.bi("模拟注入", "Mock Inject"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(Capsule().fill(theme.warningSurface))
                        .overlay(Capsule().stroke(theme.warningBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("extraction_mock_inject_toggle")
            }
        }
    }

    private var readOnlySoftwareTareBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(theme.preheatAmber)
            Text(strings("extraction_software_tare_banner"))
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.warningSurface))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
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
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    Text("\(factory.temperatureC)°C · \(factory.flowMl) ml")
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
                }
            } else if let custom = store.activeCurveItem?.customDocument {
                CustomCurveSparklineView(document: custom)
                    .frame(width: 56, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(custom.name)
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        Text(strings.bi("自建", "Custom"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(theme.selected))
                    }
                    Text("\(custom.temperatureC)°C · \(custom.assignedWaterTenthsMl / 10) ml · \(custom.stages.count)\(strings.bi("段", " stg"))")
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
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
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        Text(seq.isPreset ? strings.bi("预设序列", "Preset Seq") : strings.bi("序列", "Sequence"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(theme.selected))
                    }
                    Text("\(tempPrefix)\(runs.count)\(strings.bi("轮", " runs")) · \(totalMl) ml")
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
                }
            } else {
                Text(strings("home_curve_missing"))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
            }
            Spacer(minLength: 8)
            Button {
                store.selectDestination(.curves)
            } label: {
                Text(strings("home_curve_select"))
                    .hoyiTypography(.navBottomLabel, weightOverride: 500)
                    .foregroundStyle(store.isNavigationLocked ? theme.onDisabled : theme.ink)
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(Capsule().fill(theme.surface))
                    .overlay(Capsule().stroke(theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(store.isNavigationLocked)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }

    private var liveMetricsGrid: some View {
        let columnCount = (horizontalSizeClass == .regular || decision.navigation == .rail) ? 4 : 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount)
        return LazyVGrid(
            columns: columns,
            spacing: 8
        ) {
            metricCard(label: strings("task_chart_pressure"), value: pressureText, color: theme.pressure)
            metricCard(label: strings("task_chart_flow"), value: flowText, color: theme.flow)
            metricCard(label: strings("task_chart_temperature"), value: temperatureText, color: theme.temperature)
            metricCard(label: strings("task_chart_weight"), value: store.freshWeightText, color: theme.weight)
        }
    }

    private func metricCard(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .hoyiTypography(.navBottomLabel, weightOverride: 500)
                .foregroundStyle(color)
            Text(value)
                .hoyiTypography(decision.compactLandscapeExtraction ? .compactMetric : .section, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }

    @ViewBuilder
    private var mockFaultControls: some View {
        if showMockDebugPanel {
            VStack(alignment: .leading, spacing: 8) {
                Text(strings.bi("Mock 故障注入（仅演示沙盒）", "Mock Fault Injection (Sandbox Only)"))
                    .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                    .foregroundStyle(theme.ink)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                    Button {
                        store.injectMockUnknownOutcome(kind: .generic)
                    } label: {
                        mockChipLabel(strings.bi("注入 UNKNOWN", "Inject UNKNOWN"))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mock_inject_unknown")

                    Button {
                        Task { await store.injectMockAlarm(bits: 0x0400) }
                    } label: {
                        mockChipLabel(strings.bi("注入 C11 缺水告警", "Inject C11 Tank Alarm"))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mock_inject_c11")

                    Button {
                        Task { await store.injectMockAlarm(bits: 0) }
                    } label: {
                        mockChipLabel(strings.bi("清除模拟告警", "Clear Mock Alarm"))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mock_clear_alarm")

                    Button {
                        store.setMockReadOnlySoftwareTareScale(!store.mockReadOnlyScaleMode)
                    } label: {
                        mockChipLabel(store.mockReadOnlyScaleMode
                            ? strings.bi("恢复普通秤", "Restore Normal Scale")
                            : strings.bi("切换只读软去皮秤", "Read-Only Software Tare"))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mock_toggle_readonly_scale")
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.warningSurface))
            .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.warningBorder, lineWidth: 1))
        }
    }

    private func mockChipLabel(_ title: String) -> some View {
        Text(title)
            .hoyiTypography(.navBottomLabel, weightOverride: 500)
            .foregroundStyle(theme.ink)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
    }

    // MARK: - Fixed Safe-Area Bottom Action Dock (Emergency Stop Always Reachable)

    private var bottomActionDock: some View {
        VStack(spacing: 8) {
            if store.shotState == .outcomeUnknown {
                HStack(spacing: 8) {
                    Button {
                        Task { await store.stopExtraction(reason: strings("extraction_stop_manual")) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "stop.fill")
                            Text(strings("extraction_stop"))
                                .hoyiTypography(.action, weightOverride: 700)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.stop))
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await store.acknowledgeUnknownOutcome() }
                    } label: {
                        Text(strings("island_unknown_pop_action"))
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 16)
                            .hoyiPrimaryTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.warningSurface))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("extraction_acknowledge_unknown")
                }
            } else if isStopDockVisible {
                Button {
                    Task { await store.stopExtraction(reason: strings("extraction_stop_manual")) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "stop.fill")
                        Text(strings("extraction_stop"))
                            .hoyiTypography(.action, weightOverride: 700)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.stop))
                }
                .buttonStyle(.plain)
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
                    showStartConfirmation = true
                } label: {
                    Text(buttonTitle)
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(!startDisabled ? theme.onPrimary : theme.onDisabled)
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(!startDisabled ? theme.primary : theme.disabled))
                }
                .buttonStyle(.plain)
                .disabled(startDisabled)
                .accessibilityIdentifier("extraction_start_button")
            }
        }
        .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .padding(.vertical, 10)
        .background {
            theme.surface.ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            Rectangle().fill(theme.border).frame(height: 1)
        }
    }

    @ViewBuilder
    private func startBlockStatusCard(
        blockedReason: String?,
        studioInfo: (currentC: Double, targetC: Int)?
    ) -> some View {
        let amberButtonInk = Color(red: 0.10, green: 0.10, blue: 0.10)
        HStack(spacing: 10) {
            Image(systemName: blockedReason != nil ? "exclamationmark.triangle.fill" : "thermometer.medium")
                .foregroundStyle(blockedReason != nil && store.hasBlockingAlarm ? theme.alarm : theme.preheatAmber)
            Text(blockedReason ?? store.studioTemperatureMismatchReason ?? "")
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if blockedReason != nil && store.isUnknownOutcomeActive {
                HStack(spacing: 6) {
                    if store.canResyncUnknownWrite {
                        Button {
                            Task { await store.resyncUnknownMachineWrite() }
                        } label: {
                            Text(strings.bi("重新同步", "Resync"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("extraction_resync_unknown_button")
                    }
                    Button {
                        Task { await store.acknowledgeUnknownOutcome() }
                    } label: {
                        Text(strings("island_unknown_pop_action"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(amberButtonInk)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.preheatAmber))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("extraction_block_acknowledge_unknown_button")
                }
            } else if blockedReason == nil, let info = studioInfo {
                if store.preheatSnapshot.isWarming {
                    Button {
                        Task { await store.cancelPreheat() }
                    } label: {
                        Text(strings("preheat_nav_cancel"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("extraction_studio_cancel_preheat_button")
                } else {
                    HStack(spacing: 6) {
                        if store.preheatSnapshot.holdingReady {
                            Button {
                                Task { await store.cancelPreheat() }
                            } label: {
                                Text(strings.bi("取消保温", "Cancel Hold"))
                                    .hoyiTypography(.navBottomLabel, weightOverride: 700)
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("extraction_studio_cancel_hold_button")
                        }
                        Button {
                            Task { await store.startPreheat(targetC: info.targetC, curveName: store.activeCurveDisplayName) }
                        } label: {
                            Text(strings.bi("预热至 \(info.targetC)°C", "Preheat to \(info.targetC)°C"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700)
                                .foregroundStyle(amberButtonInk)
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.preheatAmber))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("extraction_studio_preheat_button")
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.warningSurface))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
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
