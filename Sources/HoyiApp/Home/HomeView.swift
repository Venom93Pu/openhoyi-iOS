import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI

/// M1 Home Dashboard:
/// - Two-pane landscape on `>=840pt` (`decision.twoPaneAllowed`), single scrollable column on narrow/portrait.
/// - Fresh blocking hardware alarms always surface above primary actions (never Toast).
/// - Boiler dials update target values strictly in place with zero confirmation banner/toast/layout shift.
/// - Live telemetry readings render `"—"` when stale (`>1500ms`).
struct HomeView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision
    let onOpenExtraction: () -> Void

    @State private var showConnectionSheet: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        let readings = store.machineHomeReadings

        ScrollView {
            VStack(alignment: .leading, spacing: CGFloat(HoyiDesignMetrics.groupGapPt)) {
                // Fresh blocking hardware alarms always render ABOVE primary actions (never Toast).
                if let blocking = store.primaryBlockingAlarm {
                    blockingAlarmCard(blocking)
                }

                // Persistent unknown recovery reminder if present.
                if store.isUnknownOutcomeActive {
                    unknownRecoveryCard
                }

                if decision.twoPaneAllowed {
                    HStack(alignment: .top, spacing: CGFloat(TaskLayoutMetrics.paneGapPt)) {
                        leftPane(readings: readings)
                            .frame(maxWidth: .infinity)
                        rightPane(readings: readings)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    leftPane(readings: readings)
                    rightPane(readings: readings)
                }
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.homePage)
        .sheet(isPresented: $showConnectionSheet) {
            NavigationStack {
                DeviceConnectionView(store: store, decision: decision, presentedInSheet: true)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(strings("island_pop_close")) {
                                showConnectionSheet = false
                            }
                        }
                    }
            }
        }
    }

    // MARK: - Left Pane (Boiler Dials, Fresh Readings, Active Curve & Quick Slots)

    private func leftPane(readings: MachineHomeReadings) -> some View {
        VStack(alignment: .leading, spacing: CGFloat(HoyiDesignMetrics.groupGapPt)) {
            // Dual Boiler Dials (in-place readback, zero confirmation row or layout shift).
            // ViewThatFits keeps side-by-side layout when room allows and stacks cleanly on narrow Split View.
            let settings = store.latestSettings
            let controlsEnabled = store.coffeeState == .ready
                && store.sleepRaw != 1
                && !store.isShotActiveOrUnsettled
                && !store.preheatSnapshot.isWarming
                && !store.isUnknownOutcomeActive
                && !store.hasBlockingAlarm
                && !store.controlUnresponsive
            let dialDiameter: CGFloat = decision.compactHome ? 164 : (decision.twoPaneAllowed ? 204 : 176)

            let brewDial = BoilerTemperatureDialView(
                title: strings("home_brew_boiler"),
                currentTemperatureC: readings.correctedBrewTempC,
                currentTemperatureText: readings.brewTemperature,
                pressureText: readings.brewPressure,
                targetTemperatureC: settings?.brewTemperatureC,
                heatingEnabled: settings?.brewHeating ?? false,
                steam: false,
                controlsEnabled: controlsEnabled,
                diameter: dialDiameter,
                onAdjustTarget: { nextC in
                    Task {
                        if let err = await store.changeMachineSetting(.brewTemperature(celsius: nextC)) {
                            store.statusBannerMessage = err
                        }
                    }
                },
                onToggleHeating: { enabled in
                    Task {
                        if let err = await store.changeMachineSetting(.brewHeating(enabled)) {
                            store.statusBannerMessage = err
                        }
                    }
                }
            )

            let steamDial = BoilerTemperatureDialView(
                title: strings("home_steam_boiler"),
                currentTemperatureC: readings.steamTempC,
                currentTemperatureText: readings.steamTemperature,
                pressureText: readings.steamPressure,
                targetTemperatureC: settings?.steamTemperatureC,
                heatingEnabled: settings?.steamHeating ?? false,
                steam: true,
                controlsEnabled: controlsEnabled,
                diameter: dialDiameter,
                onAdjustTarget: { nextC in
                    Task {
                        if let err = await store.changeMachineSetting(.steamTemperature(celsius: nextC)) {
                            store.statusBannerMessage = err
                        }
                    }
                },
                onToggleHeating: { enabled in
                    Task {
                        if let err = await store.changeMachineSetting(.steamHeating(enabled)) {
                            store.statusBannerMessage = err
                        }
                    }
                }
            )

            ViewThatFits(in: .horizontal) {
                HStack(spacing: decision.twoPaneAllowed ? 20 : 14) {
                    brewDial
                    steamDial
                }
                VStack(spacing: 14) {
                    brewDial
                    steamDial
                }
            }
            .frame(maxWidth: .infinity)

            // Live freshness-checked telemetry grid ("—" when stale >1500ms)
            cardContainer {
                VStack(alignment: .leading, spacing: 10) {
                    Text(strings("task_brew_machine_readings"))
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(theme.ink)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        readingCell(label: strings("home_brew_temperature"), value: readings.brewTemperature, color: theme.temperature)
                        readingCell(label: strings("home_brew_pressure"), value: readings.brewPressure, color: theme.pressure)
                        readingCell(label: strings("home_steam_temperature"), value: readings.steamTemperature, color: theme.temperature)
                        readingCell(label: strings("home_steam_pressure"), value: readings.steamPressure, color: theme.pressure)
                    }
                }
            }

            // Active Curve & Quick Slots 1–5
            cardContainer {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(strings("home_current_curve"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                        Spacer()
                        Button {
                            store.selectDestination(.curves)
                        } label: {
                            Text(strings("home_curve_browse"))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(Capsule().fill(theme.selected))
                        }
                        .buttonStyle(.plain)
                    }

                    if let activeItem = store.activeCurveItem {
                        activeCurveSummaryRow(for: activeItem)
                    } else if let curve = store.activeCurve {
                        HStack(spacing: 12) {
                            FactoryCurveSparklineView(curve: curve)
                                .frame(width: 76, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(curve.name)
                                    .hoyiTypography(.section, weightOverride: 500)
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(1)
                                Text("\(curve.temperatureC)°C · \(curve.flowMl) ml · \(curve.segmentCount)\(strings.bi("段", " stg"))")
                                    .hoyiTypography(.auxiliary)
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer(minLength: 0)
                        }
                    } else {
                        Text(strings("home_curve_missing"))
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.muted)
                    }

                    // Quick Slots 1–4 selector strip (PresetSlots.userFacingSlots)
                    HStack(spacing: 8) {
                        ForEach(Array(PresetSlots.userFacingSlots), id: \.self) { slot in
                            let assignedId = store.quickSlotCurveIds[slot]
                            let assignedName = assignedId.flatMap { id -> String? in
                                store.allCurveLibraryItems.first(where: { $0.id == id })?.name
                                    ?? store.factoryCurveCatalog?.curve(id: id)?.name
                            }
                            let isSelected = assignedId != nil && assignedId == store.activeCurveId
                            Button {
                                if let assignedId {
                                    Task { await store.selectCurve(id: assignedId) }
                                } else {
                                    store.selectDestination(.curves)
                                }
                            } label: {
                                VStack(spacing: 2) {
                                    Text("S\(slot)")
                                        .hoyiTypography(.navBottomLabel, weightOverride: 700)
                                    Text(assignedName.map { String($0.prefix(4)) } ?? "—")
                                        .hoyiTypography(.navBottomLabel)
                                        .lineLimit(1)
                                }
                                .foregroundStyle(isSelected ? theme.onPrimary : (assignedName == nil ? theme.muted : theme.ink))
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(isSelected ? theme.primary : theme.page))
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(isSelected ? theme.primary : theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Right Pane (Connection Status, Scale Tare, Preheat, Sleep & Enter Extraction)

    private func rightPane(readings: MachineHomeReadings) -> some View {
        VStack(alignment: .leading, spacing: CGFloat(HoyiDesignMetrics.groupGapPt)) {
            // Primary jump to Live Extraction screen
            Button(action: onOpenExtraction) {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 18, weight: .semibold))
                    Text(strings("task_brew_title"))
                        .hoyiTypography(.action, weightOverride: 700)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(theme.onPrimary)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
                .hoyiPrimaryTouchTarget()
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home_open_extraction")

            // Coffee & Scale Connection Status
            cardContainer {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(strings("home_coffee"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                        Spacer()
                        statusBadge(
                            text: store.coffeeState == .ready ? strings("home_connected") : strings("task_shell_machine_unavailable"),
                            active: store.coffeeState == .ready
                        )
                    }

                    HStack {
                        Text(strings("home_scale"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                        Spacer()
                        statusBadge(
                            text: store.scaleState == .ready
                                ? (store.latestScaleBatteryPercent.map { strings.format("task_shell_scale_connected_battery_desc", $0) } ?? strings("home_connected"))
                                : strings("scale_disconnected"),
                            active: store.scaleState == .ready
                        )
                    }

                    HStack {
                        Text(strings("task_chart_weight"))
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.muted)
                        Spacer()
                        Text(store.freshWeightText)
                            .hoyiTypography(.section, weightOverride: 700)
                            .foregroundStyle(theme.weight)
                            .monospacedDigit()
                    }

                    if let proto = store.latestScaleProtocolId, store.scaleState == .ready {
                        Text("\(strings.bi("协议", "Protocol")): \(proto)")
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(theme.muted)
                    }

                    let canHardwareTare = store.scaleState == .ready
                        && !store.isShotActiveOrUnsettled
                        && !store.isReadOnlySoftwareTareScale
                        && (store.latestScaleCapabilities?.tare ?? true)

                    HStack(spacing: 8) {
                        Button {
                            Task { await store.tareScale() }
                        } label: {
                            Text(strings("home_tare_button"))
                                .hoyiTypography(.action, weightOverride: 500)
                                .foregroundStyle(canHardwareTare ? theme.ink : theme.onDisabled)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(canHardwareTare ? theme.selected : theme.disabled))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canHardwareTare)
                        .accessibilityIdentifier("home_tare_button")

                        Button {
                            if store.isNavigationLocked {
                                store.statusBannerMessage = strings("extraction_nav_locked_toast")
                            } else if store.navigationVisibility.isVisible(.scale) {
                                store.selectDestination(.scale)
                            } else {
                                showConnectionSheet = true
                            }
                        } label: {
                            Text(strings("scale_connection_manager"))
                                .hoyiTypography(.action, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    if store.isReadOnlySoftwareTareScale {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(theme.preheatAmber)
                            Text(strings.bi(
                                "此电子秤为只读协议，不支持蓝牙硬件去皮；开始萃取时将自动零写入软件归零（秤屏显示毛重）。",
                                "Read-only scale: hardware BLE tare is unsupported; zero-write software tare applies automatically on brew start (scale shows gross weight)."
                            ))
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.warningSurface))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
                    } else {
                        Text("\(strings("home_tare_prefix"))\(strings(store.scaleTareStatusKey))")
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(theme.muted)
                    }
                }
            }

            // Preheat & Sleep actions
            cardContainer {
                VStack(alignment: .leading, spacing: 10) {
                    Text(strings.bi("预热与休眠", "Preheat & Sleep"))
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(theme.ink)

                    let machineActionBlocked = store.coffeeState != .ready
                        || store.sleepRaw == 1
                        || store.isShotActiveOrUnsettled
                        || store.isUnknownOutcomeActive
                        || store.hasBlockingAlarm
                        || store.controlUnresponsive
                    let activeTargetC = store.activeCurveTemperatureC ?? 93

                    HStack(spacing: 8) {
                        if store.preheatSnapshot.isWarming || store.preheatSnapshot.holdingReady {
                            Button {
                                Task { await store.cancelPreheat() }
                            } label: {
                                let cancelText = store.preheatSnapshot.isWarming
                                    ? strings("preheat_nav_cancel")
                                    : strings.bi("取消保温 (\(store.preheatTargetC ?? activeTargetC)°C)", "Cancel Hold (\(store.preheatTargetC ?? activeTargetC)°C)")
                                Text(cancelText)
                                    .hoyiTypography(.action, weightOverride: 500)
                                    .foregroundStyle(theme.ink)
                                    .frame(maxWidth: .infinity)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.warningSurface))
                                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(store.coffeeState != .ready || store.sleepRaw == 1 || store.isShotActiveOrUnsettled || store.controlUnresponsive)
                            .accessibilityIdentifier("home_cancel_preheat_button")
                        } else {
                            Button {
                                Task { await store.startPreheat(targetC: activeTargetC, curveName: store.activeCurveDisplayName) }
                            } label: {
                                Text("\(strings("extraction_notice_cta_preheat")) \(activeTargetC)°C")
                                    .hoyiTypography(.action, weightOverride: 500)
                                    .foregroundStyle(machineActionBlocked ? theme.onDisabled : theme.ink)
                                    .frame(maxWidth: .infinity)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(machineActionBlocked ? theme.disabled : theme.selected))
                            }
                            .buttonStyle(.plain)
                            .disabled(machineActionBlocked)
                            .accessibilityIdentifier("home_start_preheat_button")
                        }

                        Button {
                            Task { await store.sleepNow() }
                        } label: {
                            Text(strings("task_shell_action_sleep"))
                                .hoyiTypography(.action, weightOverride: 500)
                                .foregroundStyle(machineActionBlocked ? theme.onDisabled : theme.ink)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(machineActionBlocked ? theme.disabled : theme.page))
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(machineActionBlocked)
                    }

                    if store.preheatSnapshot.holdingReady,
                       let heldC = store.preheatTargetC,
                       activeTargetC != heldC {
                        Button {
                            Task { await store.startPreheat(targetC: activeTargetC, curveName: store.activeCurveDisplayName) }
                        } label: {
                            Text("\(strings("extraction_notice_cta_preheat")) \(activeTargetC)°C")
                                .hoyiTypography(.action, weightOverride: 500)
                                .foregroundStyle(machineActionBlocked ? theme.onDisabled : theme.ink)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(machineActionBlocked ? theme.disabled : theme.selected))
                        }
                        .buttonStyle(.plain)
                        .disabled(machineActionBlocked)
                        .accessibilityIdentifier("home_retarget_preheat_button")
                    }

                    if !readings.isFresh {
                        Text(strings.bi("遥测已超过 1.5s 未更新，读数显示为 —", "Telemetry stale (>1.5s); readings show —"))
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(theme.muted)
                    }
                }
            }
        }
    }

    // MARK: - Persistent Safety Cards (Never Toast)

    private func blockingAlarmCard(_ alarm: CoffeeAlarm) -> some View {
        let description = store.language == .chinese ? alarm.localizedMessage : alarm.message
        return VStack(alignment: .leading, spacing: 6) {
            Text(strings("alarm_blocking_heading"))
                .hoyiTypography(.action, weightOverride: 700)
                .foregroundStyle(theme.alarm)
            Text(strings.format("alarm_row", alarm.code, description))
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.alarm.opacity(theme.isDark ? 0.18 : 0.09)))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.alarm, lineWidth: 1.5))
    }

    private var unknownRecoveryCard: some View {
        let amberButtonInk = Color(red: 0.10, green: 0.10, blue: 0.10)
        let detail = store.unknownWriteDetail ?? (store.isTareUnknownActive
            ? strings.bi(
                "电子秤去皮结果未确认，请核对电子秤实际状态后再手动清除。",
                "Scale tare outcome unconfirmed; inspect the scale before clearing."
            )
            : strings("history_unknown_warning"))
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(strings("island_unknown_pop_title"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Text(detail)
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if store.canResyncUnknownWrite {
                    Button {
                        Task { await store.resyncUnknownMachineWrite() }
                    } label: {
                        Text(strings.bi("重新同步确认", "Resync"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home_resync_unknown_button")
                }
                Button {
                    Task { await store.acknowledgeUnknownOutcome() }
                } label: {
                    Text(strings("island_unknown_pop_action"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(amberButtonInk)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.preheatAmber))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.warningSurface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.warningBorder, lineWidth: 1.5))
    }

    private func readingCell(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .hoyiTypography(.navBottomLabel, weightOverride: 500)
                .foregroundStyle(color)
                .lineLimit(1)
            Text(value)
                .hoyiTypography(.compactMetric, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
    }

    private func statusBadge(text: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(active ? theme.success : theme.muted)
                .frame(width: 8, height: 8)
            Text(text)
                .hoyiTypography(.navBottomLabel, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(theme.page))
        .overlay(Capsule().stroke(theme.border, lineWidth: 1))
    }

    @ViewBuilder
    private func activeCurveSummaryRow(for item: CurveLibraryItem) -> some View {
        if let factory = item.factoryCurve {
            HStack(spacing: 12) {
                FactoryCurveSparklineView(curve: factory)
                    .frame(width: 76, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(factory.name)
                        .hoyiTypography(.section, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    Text("\(factory.temperatureC)°C · \(factory.flowMl) ml · \(factory.segmentCount)\(strings.bi("段", " stg"))")
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                }
                Spacer(minLength: 0)
            }
        } else if let custom = item.customDocument {
            HStack(spacing: 12) {
                CustomCurveSparklineView(document: custom)
                    .frame(width: 76, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(custom.name)
                            .hoyiTypography(.section, weightOverride: 500)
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
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                }
                Spacer(minLength: 0)
            }
        } else if let seq = item.sequenceDocument {
            let runs = seq.buildRuns()
            let totalMl = runs.reduce(0) { $0 + $1.plannedWaterMl }
            let highPressure = SequenceSafetyInspector.hasHighPressureChannelingRisk(seq)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    SequenceTimelinePreviewView(document: seq)
                        .frame(width: 76, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(seq.name)
                                .hoyiTypography(.section, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .lineLimit(1)
                            Text(seq.isPreset ? strings.bi("预设序列", "Preset Seq") : strings.bi("序列", "Sequence"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(theme.selected))
                        }
                        Text("\(runs.count)\(strings.bi("轮", " runs")) · \(totalMl) ml")
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.muted)
                    }
                    Spacer(minLength: 0)
                }
                if highPressure {
                    Text(strings.bi("含 > 2.0 bar 压力段，请注意通道效应风险", "Contains > 2.0 bar pressure stage; watch for channeling"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 500)
                        .foregroundStyle(theme.alarm)
                }
            }
        }
    }

    private func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }
}
