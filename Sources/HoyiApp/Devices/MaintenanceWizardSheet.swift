import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI

// MARK: - Boiler Thermal Stability & Preheat ETA Badge

/// Compact in-place indicator displaying boiler preheat ETA, 20-second thermal stabilization,
/// optional grouphead soak countdown (with inline Skip), and honest ready state.
/// Explicitly distinguishes boiler-only stability from completed grouphead soak and never
/// misrepresents boiler temperature as measured grouphead temperature.
struct BoilerStabilityBadgeView: View {
    let assessment: BoilerStabilityAssessment
    let compact: Bool
    var etaSnapshot: PreheatEtaSnapshot? = nil
    var store: AppShellStore? = nil

    @State private var showPreheatPopover: Bool = false
    @State private var hapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiIsNarrow) private var isNarrow

    private var effectiveEtaSnapshot: PreheatEtaSnapshot? {
        etaSnapshot ?? store?.preheatEtaSnapshot
    }

    var body: some View {
        if let snapshot = effectiveEtaSnapshot, snapshot.phase != .unavailable {
            etaPhaseBadgeRow(snapshot: snapshot)
                .hoyiHaptic(.selection, trigger: hapticTick)
        } else {
            legacyAssessmentBadge
                .hoyiHaptic(.selection, trigger: hapticTick)
        }
    }

    @ViewBuilder
    private func etaPhaseBadgeRow(snapshot: PreheatEtaSnapshot) -> some View {
        let lang = strings.language
        let primary = snapshot.primaryStatusText(language: lang)
        let secondary = compact ? nil : snapshot.secondaryStatusText(language: lang)
        let isSoaking: Bool = {
            if case .soaking = snapshot.phase { return true }
            return false
        }()

        if let primary {
            HStack(spacing: 8) {
                if let store {
                    Button {
                        hapticTick &+= 1
                        showPreheatPopover = true
                    } label: {
                        etaCapsuleContent(
                            phase: snapshot.phase,
                            primary: primary,
                            secondary: secondary,
                            interactive: true
                        )
                        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt), alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.hoyiChrome)
                    .accessibilityIdentifier(etaAccessibilityIdentifier(for: snapshot.phase))
                    .popover(isPresented: $showPreheatPopover, arrowEdge: .bottom) {
                        BoilerPreheatPopoverView(
                            store: store,
                            onDismiss: { showPreheatPopover = false }
                        )
                        .hoyiTypeBoundary()
                    }
                } else {
                    etaCapsuleContent(
                        phase: snapshot.phase,
                        primary: primary,
                        secondary: secondary,
                        interactive: false
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(etaAccessibilityIdentifier(for: snapshot.phase))
                }

                if isSoaking, let store {
                    Button {
                        hapticTick &+= 1
                        store.skipPreheatSoak()
                    } label: {
                        Text(HoyiV011Strings.string("preheat_soak_skip", language: lang))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .capsule))
                    .accessibilityIdentifier("boiler_preheat_skip_soak_button")
                }
            }
            .hoyiTypeBoundary()
        }
    }

    private func etaCapsuleContent(
        phase: PreheatPhase,
        primary: String,
        secondary: String?,
        interactive: Bool
    ) -> some View {
        let style = badgeStyle(for: phase)
        let stackSecondary = isNarrow && !compact && secondary != nil && !(secondary?.isEmpty ?? true)
        let shape = RoundedRectangle(cornerRadius: stackSecondary ? 14 : 999, style: .continuous)

        return HStack(spacing: 6) {
            badgeLeadingGlyph(for: phase, tint: style.iconTint)

            if stackSecondary, let secondary {
                VStack(alignment: .leading, spacing: 2) {
                    Text(primary)
                        .hoyiTypography(.caption, weightOverride: style.primaryWeight, singleLine: true)
                        .foregroundStyle(style.primaryInk)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(secondary.replacingOccurrences(of: "· ", with: ""))
                        .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            } else {
                Text(primary)
                    .hoyiTypography(.caption, weightOverride: style.primaryWeight, singleLine: true)
                    .foregroundStyle(style.primaryInk)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                if let secondary, !secondary.isEmpty {
                    Text(secondary)
                        .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }

            if interactive {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme.muted)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(shape.fill(style.fill))
        .overlay {
            if let stroke = style.stroke {
                shape.strokeBorder(stroke, lineWidth: 0.75)
            }
        }
    }

    @ViewBuilder
    private func badgeLeadingGlyph(for phase: PreheatPhase, tint: Color) -> some View {
        switch phase {
        case .ready:
            Image(systemName: "thermometer.medium")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(tint)
        case .cooling:
            Image(systemName: "thermometer.snowflake")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
        case .soaking:
            Image(systemName: "timer")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(tint)
        case .heating, .estimating, .stabilizing, .unavailable:
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
        }
    }

    private struct BadgeVisualStyle {
        let iconTint: Color
        let primaryInk: Color
        let primaryWeight: Int
        let fill: Color
        let stroke: Color?
    }

    private func badgeStyle(for phase: PreheatPhase) -> BadgeVisualStyle {
        switch phase {
        case .ready:
            return BadgeVisualStyle(
                iconTint: theme.success,
                primaryInk: theme.success,
                primaryWeight: 700,
                fill: theme.success.opacity(theme.isDark ? 0.18 : 0.12),
                stroke: nil
            )
        case .heating, .soaking:
            return BadgeVisualStyle(
                iconTint: theme.preheatAmber,
                primaryInk: theme.ink,
                primaryWeight: 700,
                fill: theme.warningSurface,
                stroke: theme.warningBorder.opacity(0.65)
            )
        case .stabilizing:
            return BadgeVisualStyle(
                iconTint: theme.preheatAmber,
                primaryInk: theme.ink,
                primaryWeight: 550,
                fill: theme.innerCellFill,
                stroke: nil
            )
        case .estimating:
            return BadgeVisualStyle(
                iconTint: theme.preheatAmber,
                primaryInk: theme.ink,
                primaryWeight: 550,
                fill: theme.innerCellFill,
                stroke: nil
            )
        case .cooling:
            return BadgeVisualStyle(
                iconTint: theme.water,
                primaryInk: theme.ink,
                primaryWeight: 550,
                fill: theme.innerCellFill,
                stroke: nil
            )
        case .unavailable:
            return BadgeVisualStyle(
                iconTint: theme.muted,
                primaryInk: theme.muted,
                primaryWeight: 500,
                fill: theme.innerCellFill,
                stroke: nil
            )
        }
    }

    private func etaAccessibilityIdentifier(for phase: PreheatPhase) -> String {
        switch phase {
        case .ready:
            return "boiler_stability_stable_badge"
        case .stabilizing:
            return "boiler_stability_stabilizing_badge"
        case .soaking:
            return "boiler_preheat_soaking_badge"
        case .heating:
            return "boiler_preheat_heating_badge"
        case .estimating:
            return "boiler_preheat_estimating_badge"
        case .cooling:
            return "boiler_preheat_cooling_badge"
        case .unavailable:
            return "boiler_stability_unavailable_badge"
        }
    }

    @ViewBuilder
    private var legacyAssessmentBadge: some View {
        switch assessment.status {
        case .unavailable:
            EmptyView()
        case .boilerStable:
            let pill = HStack(spacing: 5) {
                Image(systemName: "thermometer.medium")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(theme.success)
                Text(strings.bi("锅炉温稳", "Boiler Temp Stable"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.success)
                if !compact {
                    Text(strings.bi("· 锅炉稳温（非冲煮头热透）", "· Boiler steady (not grouphead)"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(theme.success.opacity(theme.isDark ? 0.18 : 0.12)))

            if let store {
                Button {
                    hapticTick &+= 1
                    showPreheatPopover = true
                } label: {
                    pill
                        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt), alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.hoyiChrome)
                .accessibilityIdentifier("boiler_stability_stable_badge")
                .popover(isPresented: $showPreheatPopover, arrowEdge: .bottom) {
                    BoilerPreheatPopoverView(
                        store: store,
                        onDismiss: { showPreheatPopover = false }
                    )
                    .hoyiTypeBoundary()
                }
            } else {
                pill
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("boiler_stability_stable_badge")
            }
        case .stabilizing:
            if let remaining = assessment.remainingStableSeconds {
                HStack(spacing: 5) {
                    Circle()
                        .fill(theme.preheatAmber)
                        .frame(width: 6, height: 6)
                    Text(strings.bi("锅炉稳温中", "Boiler Stabilizing"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                    Text(verbatim: "\(remaining)s")
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.preheatAmber)
                        .monospacedDigit()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("boiler_stability_stabilizing_badge")
            }
        case .outOfBand:
            if !compact, let delta = assessment.deltaHundredthsC {
                let signed = String(format: "%+.1f°C", Double(delta) / 100.0)
                HStack(spacing: 5) {
                    Circle()
                        .fill(theme.muted)
                        .frame(width: 6, height: 6)
                    Text(strings.bi("锅炉温差", "Boiler Delta"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Text(verbatim: signed)
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(theme.innerCellFill))
            }
        }
    }
}

/// Interactive popover attached to `BoilerStabilityBadgeView` allowing instant adjustment of
/// optional grouphead soak duration, preheat ready alert mode, and chime preview.
private struct BoilerPreheatPopoverView: View {
    @Bindable var store: AppShellStore
    let onDismiss: () -> Void

    @State private var hapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var alertOptions: [PreheatReadyAlertMode] {
        [.chime, .chimeVoice, .off]
    }

    var body: some View {
        let lang = strings.language
        let settings = store.baristaPresenceSettings
        let liveSnapshot = store.preheatEtaSnapshot
        let isSoaking: Bool = {
            if case .soaking = liveSnapshot.phase { return true }
            return false
        }()

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.bi("预热与到温提醒", "Preheat & Ready Alert"))
                        .hoyiTypography(.section, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                    if let primary = liveSnapshot.primaryStatusText(language: lang) {
                        Text(primary)
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 8)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(theme.muted)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiChrome)
                .accessibilityLabel(strings("island_pop_close"))
            }

            HoyiHairlineDivider()

            soakSection(currentMinutes: settings.preheatSoakMinutes, isSoaking: isSoaking, lang: lang)
                .hoyiTypeBoundary()

            HoyiHairlineDivider()

            alertSection(currentMode: settings.preheatReadyAlertMode, lang: lang)
                .hoyiTypeBoundary()
        }
        .padding(16)
        .frame(minWidth: 300, idealWidth: 340, maxWidth: 380, alignment: .leading)
        .background(theme.surface)
        .task {
            await store.refreshPreheatNotificationStatus()
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("boiler_preheat_popover")
    }

    private func soakSection(currentMinutes: Int, isSoaking: Bool, lang: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(HoyiV011Strings.string("preheat_soak_setting_title", language: lang))
                    .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 4)
                if isSoaking {
                    Button {
                        hapticTick &+= 1
                        store.skipPreheatSoak()
                    } label: {
                        Text(HoyiV011Strings.string("preheat_soak_skip", language: lang))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .capsule))
                    .accessibilityIdentifier("preheat_popover_skip_soak_button")
                }
            }

            HStack(spacing: 6) {
                ForEach(BaristaPresenceSettings.allowedPreheatSoakMinutes, id: \.self) { minutes in
                    let selected = currentMinutes == minutes
                    let label = minutes == 0
                        ? HoyiV011Strings.string("preheat_soak_off", language: lang)
                        : HoyiV011Strings.format("preheat_soak_minutes_format", language: lang, minutes)
                    Button {
                        hapticTick &+= 1
                        Task { await store.updatePreheatSoakMinutes(minutes) }
                    } label: {
                        Text(label)
                            .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(
                        selected
                            ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
                    )
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("preheat_popover_soak_\(minutes)")
                }
            }

            HoyiInlineFooterNote(
                text: strings.bi(
                    "在锅炉稳温后附加习惯热透倒计时（非冲煮头实测温度），可随时跳过。",
                    "Optional habit timer after boiler stabilizes (not measured grouphead temp). Skip anytime."
                )
            )
        }
    }

    private func alertSection(currentMode: PreheatReadyAlertMode, lang: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(HoyiV011Strings.string("preheat_alert_setting_title", language: lang))
                .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.ink)

            VStack(spacing: 6) {
                ForEach(alertOptions, id: \.self) { mode in
                    let selected = currentMode == mode
                    Button {
                        hapticTick &+= 1
                        Task { await store.updatePreheatReadyAlertMode(mode) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: alertModeIcon(mode))
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(selected ? theme.onPrimary : theme.muted)
                                .frame(width: 20)
                            Text(alertModeLabel(mode, lang: lang))
                                .hoyiTypography(.auxiliary, weightOverride: selected ? 700 : 500, singleLine: true)
                                .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(theme.onPrimary)
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(
                        selected
                            ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
                    )
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("preheat_popover_alert_\(mode.rawValue)")
                }
            }

            let isPlayingPreheat = store.brewAcousticSynthPlayer.isPlaying
                && store.brewAcousticSynthPlayer.activePreviewKind == .preheatReady

            Button {
                hapticTick &+= 1
                store.togglePreviewPreheatReadyChime()
            } label: {
                Label(
                    isPlayingPreheat
                        ? strings.bi("正在试听预热提醒…（点击停止）", "Playing Preheat Alert… (Tap to Stop)")
                        : strings.bi("试听预热提醒", "Preview Preheat Alert"),
                    systemImage: isPlayingPreheat ? "stop.fill" : "bell.and.waves.left.and.right"
                )
                .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                .lineLimit(1)
                .minimumScaleFactor(0.80)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(
                isPlayingPreheat
                    ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                    : .hoyiTinted(shape: .rounded(theme.innerCellRadius))
            )
            .accessibilityIdentifier("preheat_popover_preview_chime_button")

            if store.brewAcousticSynthPlayer.showZeroVolumeHint {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "speaker.slash.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.top, 2)
                    Text(strings.bi(
                        "当前系统媒体音量为静音，请按侧边音量键调高后试听。",
                        "Media volume is muted. Turn up system volume to hear previews."
                    ))
                    .hoyiTypography(.caption, weightOverride: 550)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("preheat_popover_zero_volume_banner")
            }

            if store.preheatNotificationDenied && currentMode != .off {
                HoyiInlineFooterNote(
                    text: HoyiV011Strings.string("preheat_notification_denied_note", language: lang)
                )
                .accessibilityIdentifier("preheat_popover_notification_denied_note")
            }
        }
    }

    private func alertModeLabel(_ mode: PreheatReadyAlertMode, lang: AppLanguage) -> String {
        switch mode {
        case .chime:
            return HoyiV011Strings.string("preheat_alert_chime", language: lang)
        case .chimeVoice:
            return HoyiV011Strings.string("preheat_alert_chime_voice", language: lang)
        case .off:
            return HoyiV011Strings.string("preheat_alert_off", language: lang)
        }
    }

    private func alertModeIcon(_ mode: PreheatReadyAlertMode) -> String {
        switch mode {
        case .chime: return "bell.fill"
        case .chimeVoice: return "waveform.and.mic"
        case .off: return "bell.slash"
        }
    }
}

// MARK: - Maintenance Overview Card (Mounted in Coffee Device Detail)

struct MaintenanceOverviewCardView: View {
    @Bindable var store: AppShellStore
    let photoWallpaper: Bool

    @State private var activeWizardKind: MaintenanceItemKind?
    @State private var editingKind: MaintenanceItemKind?
    @State private var editDays: Int = 14
    @State private var editCups: Int = 50
    @State private var editWaterLitersTenths: Int = 50
    @State private var enableCupsLimit: Bool = true
    @State private var enableWaterLimit: Bool = false
    @State private var feedbackMessage: String?
    @State private var hapticSuccessTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("保养提醒与向导", "Care Schedule & Guide"),
            footer: strings.bi(
                "按天数、杯数与累计用水量提醒；向导仅作步骤指引，不会自动操控机器。",
                "Tracks days, cups, and water volume. Step guide only — never controls the machine."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            if let feedbackMessage {
                Text(feedbackMessage)
                    .hoyiTypography(.caption, weightOverride: 550)
                    .foregroundStyle(theme.success)
            }

            HStack(spacing: 8) {
                Text(strings.bi("累计记录用水", "Tracked Water"))
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                Text(verbatim: formatWaterVolume(store.maintenanceTrackedWaterMl))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
                Spacer(minLength: 4)
                if let cups = store.currentMachineCupCount {
                    Text(strings.bi("机器杯数", "Cups"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Text(verbatim: "\(cups)")
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)

            VStack(spacing: 8) {
                ForEach(store.maintenanceEvaluations) { eval in
                    maintenanceItemRow(eval)
                }
            }

            if let editingKind {
                thresholdEditorPanel(for: editingKind)
            }
        }
        .task {
            await store.refreshMaintenanceSnapshot()
        }
        .sheet(item: $activeWizardKind) { kind in
            MaintenanceWizardSheet(store: store, initialKind: kind)
        }
        .hoyiHaptic(.success, trigger: hapticSuccessTick)
        .hoyiTypeBoundary()
    }

    private func maintenanceItemRow(_ eval: MaintenanceItemEvaluation) -> some View {
        let kind = eval.record.kind
        let badge = statusBadge(for: eval.status)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(strings.bi(kind.titleZh, kind.titleEn))
                    .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(badge.label)
                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                    .foregroundStyle(badge.foreground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule(style: .continuous).fill(badge.background))
            }

            Text(verbatim: progressSummary(for: eval))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    activeWizardKind = kind
                } label: {
                    Text(strings.bi("安全向导", "Wizard"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("maintenance_wizard_\(kind.rawValue)")

                Button {
                    Task {
                        if let err = await store.recordMaintenanceCompletion(kind: kind) {
                            feedbackMessage = err
                        } else {
                            feedbackMessage = strings.bi("已完成「\(kind.titleZh)」打卡重置", "Checked off \(kind.titleEn)")
                            hapticSuccessTick &+= 1
                        }
                    }
                } label: {
                    Text(strings.bi("记录完成", "Mark Done"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("maintenance_checkin_\(kind.rawValue)")

                Button {
                    if editingKind == kind {
                        editingKind = nil
                    } else {
                        loadEditor(from: eval.record)
                    }
                } label: {
                    Image(systemName: editingKind == kind ? "chevron.up" : "slider.horizontal.3")
                        .font(.system(size: 14, weight: .semibold))
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityLabel(strings.bi("调整周期阈值", "Edit Thresholds"))
            }
        }
        .padding(10)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }

    private func thresholdEditorPanel(for kind: MaintenanceItemKind) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(strings.bi("自定义周期阈值 · \(kind.titleZh)", "Custom Thresholds · \(kind.titleEn)"))
                .hoyiTypography(.caption, weightOverride: 700)
                .foregroundStyle(theme.ink)

            HoyiNumericStepperRow(
                title: strings.bi("天数周期", "Days Interval"),
                value: $editDays,
                range: 1...365,
                step: 1,
                format: .integer(unit: strings.bi("天", "d")),
                accent: theme.primary
            )

            Toggle(strings.bi("启用杯数阈值", "Enable Cup Threshold"), isOn: $enableCupsLimit)
                .tint(theme.switchOn)
                .hoyiTypography(.caption, weightOverride: 550)
                .frame(minHeight: 48)

            if enableCupsLimit {
                HoyiNumericStepperRow(
                    title: strings.bi("杯数周期", "Cup Interval"),
                    value: $editCups,
                    range: 1...2_000,
                    step: 5,
                    format: .integer(unit: strings.bi("杯", "cups")),
                    accent: theme.coffee
                )
            }

            Toggle(strings.bi("启用累计水量阈值", "Enable Water Volume Threshold"), isOn: $enableWaterLimit)
                .tint(theme.switchOn)
                .hoyiTypography(.caption, weightOverride: 550)
                .frame(minHeight: 48)

            if enableWaterLimit {
                HoyiNumericStepperRow(
                    title: strings.bi("水量周期", "Water Interval"),
                    value: $editWaterLitersTenths,
                    range: 5...5_000, // 0.5 L .. 500.0 L
                    step: 10,
                    format: .tenths(unit: "L"),
                    accent: theme.flow
                )
            }

            HStack(spacing: 8) {
                Button {
                    editingKind = nil
                } label: {
                    Text(strings("curve_back"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))

                Button {
                    Task {
                        let cups = enableCupsLimit ? editCups : nil
                        let waterMl = enableWaterLimit ? (editWaterLitersTenths * 100) : nil
                        if let err = await store.updateMaintenanceSchedule(
                            kind: kind,
                            intervalDays: editDays,
                            intervalCups: cups,
                            intervalWaterMl: waterMl
                        ) {
                            feedbackMessage = err
                        } else {
                            feedbackMessage = strings.bi("已更新「\(kind.titleZh)」周期阈值", "Updated thresholds for \(kind.titleEn)")
                            editingKind = nil
                            hapticSuccessTick &+= 1
                        }
                    }
                } label: {
                    Text(strings.bi("保存周期", "Save Schedule"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            }
        }
        .padding(12)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }

    private func loadEditor(from record: MaintenanceItemRecord) {
        editingKind = record.kind
        editDays = record.intervalDays
        enableCupsLimit = record.intervalCups != nil
        editCups = record.intervalCups ?? 50
        enableWaterLimit = record.intervalWaterMl != nil
        editWaterLitersTenths = max(5, (record.intervalWaterMl ?? 5_000) / 100)
    }

    private func statusBadge(for status: MaintenanceStatus) -> (label: String, foreground: Color, background: Color) {
        switch status {
        case .neverRecorded:
            return (strings.bi("未打卡", "Unset"), theme.muted, theme.selected)
        case .ok:
            return (strings.bi("正常", "OK"), theme.success, theme.success.opacity(theme.isDark ? 0.18 : 0.12))
        case .dueSoon:
            return (strings.bi("即将到期", "Due Soon"), theme.ink, theme.warningSurface)
        case .overdue:
            return (strings.bi("已到期", "Overdue"), theme.alarm, theme.alarm.opacity(theme.isDark ? 0.22 : 0.14))
        }
    }

    private func progressSummary(for eval: MaintenanceItemEvaluation) -> String {
        guard eval.record.lastCompletedAtMs != nil else {
            return strings.bi(
                "周期：每 \(eval.record.intervalDays) 天"
                    + (eval.record.intervalCups.map { " / \($0) 杯" } ?? "")
                    + (eval.record.intervalWaterMl.map { " / \(formatWaterVolume($0))" } ?? ""),
                "Cycle: every \(eval.record.intervalDays)d"
                    + (eval.record.intervalCups.map { " / \($0) cups" } ?? "")
                    + (eval.record.intervalWaterMl.map { " / \(formatWaterVolume($0))" } ?? "")
            )
        }
        var parts: [String] = []
        let days = eval.daysElapsed ?? 0
        parts.append("\(days)/\(eval.record.intervalDays)\(strings.bi("天", "d"))")
        if let cupLimit = eval.record.intervalCups {
            let cupsText = eval.cupsElapsed.map(String.init) ?? "—"
            parts.append("\(cupsText)/\(cupLimit)\(strings.bi("杯", "c"))")
        }
        if let waterLimit = eval.record.intervalWaterMl {
            let waterText = eval.waterElapsedMl.map(formatWaterVolume) ?? "—"
            parts.append("\(waterText)/\(formatWaterVolume(waterLimit))")
        }
        return parts.joined(separator: " · ")
    }

    private func formatWaterVolume(_ ml: Int) -> String {
        if ml >= 1_000 {
            return String(format: "%.1f L", Double(ml) / 1_000.0)
        }
        return "\(ml) mL"
    }
}

// MARK: - Interactive Semi-Automatic Maintenance Safety Wizard Sheet

struct MaintenanceWizardStep: Identifiable, Equatable, Sendable {
    let id: Int
    let titleZh: String
    let titleEn: String
    let physicalActionZh: String
    let physicalActionEn: String
    let detailZh: String
    let detailEn: String
    let countdownSeconds: Int?
}

/// Interactive step-by-step semi-automatic maintenance safety wizard.
/// - Enforces live thermal & steam-switch preflight interlock before descaling (`<= 60.0°C` & steam heating OFF).
/// - Explicitly labels every physical valve / blind-basket manual step + provides a local step countdown timer.
/// - Strictly ZERO unauthorized BLE writes (`OutboundWritePolicy` is never bypassed).
struct MaintenanceWizardSheet: View {
    @Bindable var store: AppShellStore
    let initialKind: MaintenanceItemKind

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var selectedKind: MaintenanceItemKind
    @State private var stepIndex: Int = 0
    @State private var timerRemainingSeconds: Int = 0
    @State private var timerRunning: Bool = false
    @State private var timerTask: Task<Void, Never>?
    @State private var completionBanner: String?
    @State private var hapticSuccessTick: Int = 0

    init(store: AppShellStore, initialKind: MaintenanceItemKind) {
        self.store = store
        self.initialKind = initialKind
        _selectedKind = State(initialValue: initialKind)
    }

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var steps: [MaintenanceWizardStep] {
        Self.steps(for: selectedKind)
    }

    private var currentStep: MaintenanceWizardStep {
        steps[min(max(stepIndex, 0), steps.count - 1)]
    }

    private var descalingDecision: MaintenanceDescalingSafetyDecision {
        store.descalingSafetyDecision
    }

    private var isBlockedByThermalInterlock: Bool {
        selectedKind.requiresDescalingThermalInterlock && !descalingDecision.isSafe
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    kindSelector
                    zeroBleNoticeBanner

                    if selectedKind.requiresDescalingThermalInterlock {
                        descalingThermalInterlockCard.hoyiTypeBoundary()
                    }

                    if let completionBanner {
                        Text(completionBanner)
                            .hoyiTypography(.auxiliary, weightOverride: 550)
                            .foregroundStyle(theme.success)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
                    }

                    if !isBlockedByThermalInterlock {
                        activeStepCard.hoyiTypeBoundary()
                        navigationControls.hoyiTypeBoundary()
                    }
                }
                .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.top, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.bottom, 28)
                .hoyiReadableContentWidth(enabled: true)
            }
            .hoyiTypeBoundary()
            .background(isPhotoWallpaper ? theme.page.opacity(0.92) : theme.page)
            .navigationTitle(strings.bi("保养向导", "Care Guide"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("share_workbench_close")) {
                        stopTimer()
                        dismiss()
                    }
                    .frame(minWidth: 48, minHeight: 48)
                }
            }
            .onDisappear {
                stopTimer()
            }
            .onChange(of: selectedKind) { _, _ in
                stopTimer()
                stepIndex = 0
                resetTimerForCurrentStep()
            }
            .onAppear {
                resetTimerForCurrentStep()
            }
            .hoyiHaptic(.success, trigger: hapticSuccessTick)
        }
        .hoyiTypeBoundary()
    }

    private var kindSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MaintenanceItemKind.allCases) { kind in
                    let selected = selectedKind == kind
                    Button {
                        selectedKind = kind
                    } label: {
                        Text(strings.bi(kind.titleZh, kind.titleEn))
                            .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(selected ? .hoyiPrimary(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                    .accessibilityIdentifier("wizard_kind_\(kind.rawValue)")
                }
            }
        }
    }

    private var zeroBleNoticeBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.primary)
                .padding(.top, 2)
            Text(strings.bi(
                "向导仅提供步骤说明与计时，不会向咖啡机发送指令。请按步骤手动操作拨杆、盲碗与阀门。",
                "Instructions and timer only — no commands are sent to the machine. Operate levers, blind basket, and valves manually."
            ))
            .hoyiTypography(.caption, weightOverride: 500)
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
    }

    private var descalingThermalInterlockCard: some View {
        let steamSwitchText: String = {
            guard let enabled = store.latestSettings?.steamHeating else {
                return strings.bi("未读取到机器设置", "Settings unavailable")
            }
            return enabled ? strings.bi("开启（需关闭）", "On (turn off first)") : strings.bi("已关闭", "Off")
        }()
        let steamTempText: String = {
            guard store.machineHomeReadings.isFresh,
                  let tempHundredths = store.currentSteamTemperatureHundredthsC else {
                return "—"
            }
            return String(format: "%.1f°C", Double(tempHundredths) / 100.0)
        }()

        return HoyiGroupedSection(
            title: strings.bi("除垢前安全检查", "Descaling Safety Check"),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 10
        ) {
            HStack {
                Text(strings.bi("蒸汽加热开关", "Steam Heating"))
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.muted)
                Spacer()
                Text(verbatim: steamSwitchText)
                    .hoyiTypography(.auxiliary, weightOverride: 700)
                    .foregroundStyle(store.latestSettings?.steamHeating == false ? theme.success : theme.alarm)
            }
            HoyiHairlineDivider()
            HStack {
                Text(strings.bi("蒸汽锅炉温度（需 ≤ 60.0°C）", "Steam Boiler Temp (≤ 60.0°C)"))
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.muted)
                Spacer()
                Text(verbatim: steamTempText)
                    .hoyiTypography(.auxiliary, weightOverride: 700)
                    .foregroundStyle(descalingDecision.isSafe ? theme.success : theme.alarm)
                    .monospacedDigit()
            }

            if case .blocked(let reasons) = descalingDecision {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.octagon.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(theme.alarm)
                        Text(strings.bi("请先关闭蒸汽并等待降温", "Cooldown Required Before Descaling"))
                            .hoyiTypography(.auxiliary, weightOverride: 700)
                            .foregroundStyle(theme.alarm)
                    }
                    ForEach(Array(reasons.enumerated()), id: \.offset) { _, reason in
                        Text(verbatim: "• \(blockReasonText(reason))")
                            .hoyiTypography(.caption, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius)
                .accessibilityIdentifier("descaling_interlock_blocked_banner")
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(theme.success)
                    Text(strings.bi("已满足安全条件，可以开始除垢", "Safe to begin descaling"))
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.success)
                }
                .accessibilityIdentifier("descaling_interlock_passed_banner")
            }
        }
    }

    private var activeStepCard: some View {
        let step = currentStep
        return HoyiGroupedSection(
            title: "\(strings.bi("步骤", "Step")) \(stepIndex + 1)/\(steps.count) · \(strings.bi(step.titleZh, step.titleEn))",
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 14,
            spacing: 12
        ) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "wrench.and.screwdriver.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.preheatAmber)
                    Text(strings.bi("请手动操作", "Manual Step"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.preheatAmber)
                }
                Text(strings.bi(step.physicalActionZh, step.physicalActionEn))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)

            Text(strings.bi(step.detailZh, step.detailEn))
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)

            if let duration = step.countdownSeconds {
                HoyiHairlineDivider()
                countdownControls(defaultSeconds: duration)
            }
        }
    }

    private func countdownControls(defaultSeconds: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(strings.bi("分步倒计时", "Step Timer"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                Spacer()
                Text(verbatim: formatCountdown(timerRemainingSeconds))
                    .hoyiNumericReadout(.metricHero, weightOverride: 700, rounded: true)
                    .foregroundStyle(timerRemainingSeconds == 0 ? theme.success : theme.ink)
                    .accessibilityIdentifier("wizard_countdown_readout")
            }

            HStack(spacing: 8) {
                Button {
                    if timerRunning {
                        stopTimer()
                    } else {
                        if timerRemainingSeconds <= 0 {
                            timerRemainingSeconds = defaultSeconds
                        }
                        startTimer()
                    }
                } label: {
                    Text(timerRunning
                        ? strings.bi("暂停计时", "Pause")
                        : strings.bi("开始倒计时", "Start Timer"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("wizard_timer_toggle_button")

                Button {
                    stopTimer()
                    timerRemainingSeconds = defaultSeconds
                } label: {
                    Text(strings.bi("重置", "Reset"))
                        .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                        .padding(.horizontal, 16)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            }
        }
    }

    private var navigationControls: some View {
        let isLast = (stepIndex >= steps.count - 1)
        return HStack(spacing: 10) {
            if stepIndex > 0 {
                Button {
                    stopTimer()
                    stepIndex -= 1
                    resetTimerForCurrentStep()
                } label: {
                    Text(strings.bi("上一步", "Previous"))
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.primaryActionRadius)))
            }

            if isLast {
                Button {
                    stopTimer()
                    Task {
                        if let err = await store.recordMaintenanceCompletion(kind: selectedKind) {
                            completionBanner = err
                        } else {
                            hapticSuccessTick &+= 1
                            completionBanner = strings.bi("已完成「\(selectedKind.titleZh)」并打卡重置周期", "Completed \(selectedKind.titleEn) and reset cycle")
                            dismiss()
                        }
                    }
                } label: {
                    Text(strings.bi("完成并记录", "Complete & Log"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                .accessibilityIdentifier("wizard_complete_checkin_button")
            } else {
                Button {
                    stopTimer()
                    stepIndex += 1
                    resetTimerForCurrentStep()
                } label: {
                    Text(strings.bi("下一步", "Next Step"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                .accessibilityIdentifier("wizard_next_step_button")
            }
        }
    }

    // MARK: - Timer & Helpers

    private func resetTimerForCurrentStep() {
        timerRemainingSeconds = currentStep.countdownSeconds ?? 0
    }

    private func startTimer() {
        stopTimer()
        timerRunning = true
        timerTask = Task { @MainActor in
            while !Task.isCancelled && timerRemainingSeconds > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                timerRemainingSeconds = max(0, timerRemainingSeconds - 1)
            }
            timerRunning = false
            if timerRemainingSeconds == 0 {
                hapticSuccessTick &+= 1
            }
        }
    }

    private func stopTimer() {
        timerTask?.cancel()
        timerTask = nil
        timerRunning = false
    }

    private func formatCountdown(_ seconds: Int) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private func blockReasonText(_ reason: MaintenanceDescalingBlockReason) -> String {
        switch reason {
        case .extractionActive:
            return strings.bi("当前正在萃取中，请先结束萃取。", "Extraction is active; finish brewing first.")
        case .settingsUnavailable:
            return strings.bi("尚未读取到机器设置，无法确认蒸汽加热是否已关闭。", "Machine settings unavailable; cannot confirm steam heating is off.")
        case .steamHeatingEnabled:
            return strings.bi("蒸汽加热仍处于开启状态，请先在首页或机器设置中关闭。", "Steam heating is on; turn it off from Home or Machine Settings first.")
        case .steamTemperatureUnavailable:
            return strings.bi("暂未获取到蒸汽锅炉温度，请确认咖啡机已连接。", "Steam boiler temperature unavailable. Check that the machine is connected.")
        case .steamBoilerTooHot(let current, let limit):
            return strings.bi(
                String(format: "蒸汽锅炉当前 %.1f°C 高于 %.1f°C 安全阈值，请关闭蒸汽加热并等待自然降温。", Double(current) / 100.0, Double(limit) / 100.0),
                String(format: "Steam boiler is %.1f°C (above %.1f°C safe limit). Turn off steam heating and let it cool down.", Double(current) / 100.0, Double(limit) / 100.0)
            )
        }
    }

    private static func steps(for kind: MaintenanceItemKind) -> [MaintenanceWizardStep] {
        switch kind {
        case .dailyWaterBackflush:
            return [
                MaintenanceWizardStep(
                    id: 0,
                    titleZh: "装入盲碗并清理分水网",
                    titleEn: "Insert Blind Basket & Wipe Screen",
                    physicalActionZh: "手动拆下粉碗，换装橡胶/金属盲碗并拧紧手柄至冲煮头。",
                    physicalActionEn: "Replace filter basket with blind basket and lock portafilter into grouphead.",
                    detailZh: "先用微湿抹布擦拭分水网与胶圈残粉，确认水箱有充足清水。",
                    detailEn: "Wipe shower screen and gasket, and confirm fresh water in the tank.",
                    countdownSeconds: nil
                ),
                MaintenanceWizardStep(
                    id: 1,
                    titleZh: "清水加压反冲 5 次（10s/次）",
                    titleEn: "5× 10s Plain-Water Backflush Cycles",
                    physicalActionZh: "手动拉起冲煮拨杆加压约 10 秒后归位泄压至接水盘，重复 5 次。",
                    physicalActionEn: "Manually pull brew lever for 10s, release to vent into drip tray; repeat 5 times.",
                    detailZh: "可使用下方 10 秒倒计时辅助节拍，每次泄压间隔 5 秒。",
                    detailEn: "Use the 10s timer below to pace each cycle with a 5s pause between vents.",
                    countdownSeconds: 10
                ),
                MaintenanceWizardStep(
                    id: 2,
                    titleZh: "拆下手柄空放冲洗",
                    titleEn: "Remove Portafilter & Rinse",
                    physicalActionZh: "取下盲碗手柄，手动空放少量清水冲洗分水网并倒空接水盘。",
                    physicalActionEn: "Remove blind portafilter, run a brief plain-water group flush, and empty drip tray.",
                    detailZh: "完成后点击下方按钮打卡重置日常反冲周期。",
                    detailEn: "Tap Finish & Check Off below to record today's water backflush.",
                    countdownSeconds: 5
                ),
            ]
        case .detergentBackflush:
            return [
                MaintenanceWizardStep(
                    id: 0,
                    titleZh: "盲碗加入清洁药粉",
                    titleEn: "Add Detergent to Blind Basket",
                    physicalActionZh: "在盲碗中加入约 2–3g 意式咖啡机专用反冲清洁粉，锁紧至冲煮头。",
                    physicalActionEn: "Place 2–3g espresso backflush detergent into blind basket and lock portafilter.",
                    detailZh: "确保清洁粉完全落在盲碗中心，避免撒在密封胶圈上。",
                    detailEn: "Keep powder centered inside the blind basket away from the group gasket.",
                    countdownSeconds: nil
                ),
                MaintenanceWizardStep(
                    id: 1,
                    titleZh: "药粉加压反冲与静置浸泡",
                    titleEn: "Detergent Backflush & Soak",
                    physicalActionZh: "手动拉起冲煮拨杆加压 10 秒后归位泄压，重复 5 轮后静置浸泡 30 秒。",
                    physicalActionEn: "Manually run 5× 10s pressure/vent cycles, then soak for 30s.",
                    detailZh: "浸泡可软化电磁阀与分水网内侧油脂沉积。",
                    detailEn: "Soaking dissolves coffee oils inside the 3-way solenoid and shower screen.",
                    countdownSeconds: 30
                ),
                MaintenanceWizardStep(
                    id: 2,
                    titleZh: "彻底清水漂洗（无残留）",
                    titleEn: "Thorough Plain-Water Rinse",
                    physicalActionZh: "取下手柄彻底洗净盲碗残留泡沫，重新上锁再手动清水反冲 5 次（10s/次）。",
                    physicalActionEn: "Rinse blind basket clean, re-lock, and perform 5× 10s plain-water backflush cycles.",
                    detailZh: "最后拆下手柄空放热水，再做一杯弃饮浓缩即可完成。",
                    detailEn: "Flush screen without portafilter and pull one seasoning shot before drinking.",
                    countdownSeconds: 10
                ),
            ]
        case .descaling:
            return [
                MaintenanceWizardStep(
                    id: 0,
                    titleZh: "确认降温与配制除垢液",
                    titleEn: "Verify Cooldown & Mix Descaler",
                    physicalActionZh: "确认蒸汽锅炉已冷却至 ≤60°C，取出水箱滤芯，按比例配制咖啡机专用除垢液注入水箱。",
                    physicalActionEn: "Confirm steam boiler <=60°C, remove tank water filter, and fill tank with mixed descaler.",
                    detailZh: "切勿带滤芯除垢，防止除垢液损坏树脂滤芯。",
                    detailEn: "Never descale with a resin water filter installed.",
                    countdownSeconds: nil
                ),
                MaintenanceWizardStep(
                    id: 1,
                    titleZh: "分路引流除垢液并静置",
                    titleEn: "Draw Descaler Through Group & Hot-Water Valve",
                    physicalActionZh: "在冲煮头与热水口下放置大容器，手动开启冲煮拨杆和热水阀各排出约 150 mL 后关闭，静置反应 2 分钟。",
                    physicalActionEn: "Place vessels under group and hot-water spout; manually draw ~150 mL each, close valves, and soak 2 min.",
                    detailZh: "使用下方 2 分钟倒计时，反应期间请勿重新开启蒸汽加热。",
                    detailEn: "Use the 2-minute timer below; keep steam heating OFF during soak.",
                    countdownSeconds: 120
                ),
                MaintenanceWizardStep(
                    id: 2,
                    titleZh: "排空除垢液并换满清水彻底冲洗",
                    titleEn: "Flush Tank Twice with Fresh Water",
                    physicalActionZh: "倒空并彻底洗净水箱，加满清水后手动通过冲煮拨杆与热水阀分批排空至少 2 箱清水。",
                    physicalActionEn: "Wash tank thoroughly, refill with fresh water, and manually flush at least 2 full tanks.",
                    detailZh: "确认出水无异味、无酸味后再装回滤芯并完成打卡。",
                    detailEn: "Confirm neutral taste/odor before reinstalling filter and checking off.",
                    countdownSeconds: 60
                ),
            ]
        case .filterReplacement:
            return [
                MaintenanceWizardStep(
                    id: 0,
                    titleZh: "浸泡活化新滤芯",
                    titleEn: "Pre-Soak New Filter Cartridge",
                    physicalActionZh: "将新水箱滤芯浸入洁净冷水约 60 秒并轻摇排出内部气泡。",
                    physicalActionEn: "Submerge new filter cartridge in clean cold water for 60s and shake out trapped air.",
                    detailZh: "充分排气可防止水泵吸入空气导致 C9/C10 进水异常。",
                    detailEn: "Purging air prevents pump cavitation or inlet flow faults.",
                    countdownSeconds: 60
                ),
                MaintenanceWizardStep(
                    id: 1,
                    titleZh: "安装滤芯并重置水路周期",
                    titleEn: "Install Cartridge & Check Off",
                    physicalActionZh: "取下旧滤芯，将活化后的新滤芯压紧插回水箱底部接口，加满清水并空放约 100 mL。",
                    physicalActionEn: "Remove old cartridge, seat new filter firmly in tank adapter, refill, and flush ~100 mL.",
                    detailZh: "完成后点击下方按钮记录本次换芯日期与基准水量。",
                    detailEn: "Tap Finish & Check Off to reset filter days and water volume counters.",
                    countdownSeconds: nil
                ),
            ]
        }
    }
}
