import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI

/// M1 Machine Settings readback & guarded writes (M3 Native iOS/iPadOS `.insetGrouped` upgrade):
/// brew/steam temp, compensation, modes (studio/piped/lever), standby delay/temp,
/// weekly sleep schedule (with live sync trigger), cup reset (native `.alert` 2-step confirmation),
/// disabled-reason explanation, and manual resync/recovery confirmation.
struct MachineSettingsView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision

    // Unsaved draft text preserved across font-size changes & Split View resizes.
    @State private var brewTempDraft: String = ""
    @State private var steamTempDraft: String = ""
    @State private var compensationDraft: String = ""
    @State private var standbyTempDraft: String = ""
    @State private var cupResetDraft: String = ""
    @State private var feedbackMessage: String?
    @State private var showCupResetConfirm: Bool = false

    // Weekly sleep schedule editing drafts (Sunday-first index 0...6)
    @State private var editingDayIndex: Int = 1
    @State private var sleepHourDraft: String = "23"
    @State private var sleepMinuteDraft: String = "00"
    @State private var wakeHourDraft: String = "07"
    @State private var wakeMinuteDraft: String = "00"
    @State private var dayEnabledDraft: Bool = true
    @State private var applyAllDays: Bool = false

    // Explicit user-action haptic triggers
    @State private var selectionHapticTick: Int = 0
    @State private var softImpactHapticTick: Int = 0
    @State private var mediumImpactHapticTick: Int = 0
    @State private var heavyImpactHapticTick: Int = 0
    @State private var errorHapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var canWrite: Bool {
        store.coffeeState == .ready
            && store.sleepRaw != 1
            && !store.isShotActiveOrUnsettled
            && !store.preheatSnapshot.isWarming
            && store.machineRecoveryGuide == nil
            && !store.hasBlockingAlarm
            && !store.controlUnresponsive
    }

    private var writeDisabledReason: String? {
        if store.coffeeState != .ready {
            return strings("task_shell_machine_unavailable")
        }
        if store.sleepRaw == 1 {
            return strings("task_shell_machine_asleep")
        }
        if let alarm = store.primaryBlockingAlarm {
            let desc = store.language == .chinese ? alarm.localizedMessage : alarm.message
            return strings.format("alarm_start_block", alarm.code, desc)
        }
        if store.controlUnresponsive {
            return strings("extraction_start_blocked_downlink_unresponsive")
        }
        if store.isShotActiveOrUnsettled {
            return strings("extraction_nav_locked_toast")
        }
        if store.preheatSnapshot.isWarming {
            return strings.bi("正在预热中，取消预热或预热完成后可修改机器设置。", "Preheating in progress; cancel or wait for preheat before changing settings.")
        }
        return nil
    }

    private let dayNamesZh = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    private let dayNamesEn = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if store.runtimeMode == .mock {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(theme.preheatAmber)
                            .padding(.top, 2)
                        Text(strings("machine_settings_mock_disclaimer"))
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius)
                }

                // Persistent downlink control-unresponsive danger alert is always preserved.
                if store.controlUnresponsive {
                    downlinkDangerBanner.hoyiTypeBoundary()
                }

                // Quiet non-safety machine recovery writes (`setting`, `cupReset`, `sleepSchedule`, `sleepNow`)
                // are silently filtered by `store.machineRecoveryGuide`; only safety recovery cards surface here.
                if let guide = store.machineRecoveryGuide {
                    manualRecoveryCard(guide).hoyiTypeBoundary()
                } else if !store.controlUnresponsive, !canWrite, let reason = writeDisabledReason {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: store.hasBlockingAlarm ? "exclamationmark.triangle.fill" : "info.circle.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(store.hasBlockingAlarm ? theme.alarm : theme.preheatAmber)
                            .padding(.top, 2)
                        Text(reason)
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(
                        store.hasBlockingAlarm ? .semanticAlarm : .semanticWarning,
                        cornerRadius: theme.innerCellRadius
                    )
                }

                if let feedbackMessage {
                    Text(feedbackMessage)
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                .fill(theme.selected)
                        )
                }

                if decision.twoPaneAllowed {
                    HStack(alignment: .top, spacing: CGFloat(HoyiDesignMetrics.cardPaddingPt)) {
                        VStack(spacing: 20) {
                            temperaturesCard
                            modesAndTogglesCard
                        }
                        .frame(maxWidth: .infinity)

                        VStack(spacing: 20) {
                            standbyCard
                            weeklySleepCard
                            cupResetCard
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 20) {
                        temperaturesCard
                        modesAndTogglesCard
                        standbyCard
                        weeklySleepCard
                        cupResetCard
                    }
                }
            }
            .hoyiReadableContentWidth(enabled: !decision.twoPaneAllowed)
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
        .hoyiTypeBoundary()
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .hoyiHaptic(.selection, trigger: selectionHapticTick)
        .hoyiHaptic(.softImpact, trigger: softImpactHapticTick)
        .hoyiHaptic(.mediumImpact, trigger: mediumImpactHapticTick)
        .hoyiHaptic(.heavyImpact, trigger: heavyImpactHapticTick)
        .hoyiHaptic(.error, trigger: errorHapticTick)
        .onAppear { syncDraftsFromMachineIfEmpty() }
        .alert(
            strings("machine_settings_cup_confirm_title"),
            isPresented: $showCupResetConfirm
        ) {
            Button(strings("machine_settings_cup_send"), role: .destructive) {
                guard let expected = Int(cupResetDraft.trimmingCharacters(in: .whitespaces)) else {
                    errorHapticTick &+= 1
                    feedbackMessage = strings("machine_settings_cup_input_error")
                    return
                }
                heavyImpactHapticTick &+= 1
                Task {
                    feedbackMessage = await store.resetCupCount(expected: expected)
                }
            }
            Button(strings("curve_back"), role: .cancel) {}
        } message: {
            Text(strings("machine_settings_cup_confirm_message"))
        }
    }

    private var downlinkDangerBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(theme.alarm)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(strings("downlink_unresponsive_dialog_title"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.alarm)
                Text(strings("extraction_start_blocked_downlink_unresponsive"))
                    .hoyiTypography(.auxiliary, weightOverride: 550)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(strings("downlink_unresponsive_dialog_body"))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticAlarm)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("machine_settings_downlink_danger_banner")
    }

    private func manualRecoveryCard(_ guide: MachineRecoveryGuide) -> some View {
        let amberButtonInk = Color(red: 0.10, green: 0.10, blue: 0.10)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(theme.preheatAmber)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings(guide.titleKey))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Text(strings(guide.bodyKey))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !guide.canDismiss && !guide.steps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(guide.steps, id: \.labelKey) { step in
                        HStack(spacing: 8) {
                            Image(systemName: step.satisfied ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(step.satisfied ? theme.success : theme.muted)
                            Text(strings(step.labelKey))
                                .hoyiTypography(.caption, weightOverride: step.satisfied ? 550 : 400)
                                .foregroundStyle(step.satisfied ? theme.ink : theme.muted)
                        }
                    }
                }
                .padding(.top, 2)
            }

            HStack(spacing: 8) {
                if guide.canRefreshReadback {
                    Button {
                        softImpactHapticTick &+= 1
                        Task { await store.resyncUnknownMachineWrite() }
                    } label: {
                        Text(strings.bi("重新同步确认", "Resync"))
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .disabled(guide.refreshBusy)
                    .accessibilityIdentifier("machine_settings_resync_unknown_button")
                }

                if guide.canDismiss {
                    Button {
                        mediumImpactHapticTick &+= 1
                        Task { _ = await store.dismissUnconfirmedWriteReminder() }
                    } label: {
                        Text(strings(guide.dismissActionKey))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .foregroundStyle(amberButtonInk)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(
                                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                    .fill(theme.preheatAmber)
                            )
                    }
                    .buttonStyle(.hoyiChrome)
                    .accessibilityIdentifier("machine_settings_dismiss_recovery_button")
                } else if guide.canAcknowledge {
                    Button {
                        mediumImpactHapticTick &+= 1
                        Task { await store.acknowledgeUnknownOutcome() }
                    } label: {
                        Text(strings("home_recovery_button"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .foregroundStyle(amberButtonInk)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(
                                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                    .fill(theme.preheatAmber)
                            )
                    }
                    .buttonStyle(.hoyiChrome)
                    .accessibilityIdentifier("machine_settings_acknowledge_recovery_button")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("machine_settings_recovery_card")
    }

    private var temperaturesCard: some View {
        let settings = store.latestSettings
        return HoyiGroupedSection(
            title: strings.bi("锅炉温度与温差补偿", "Temperatures & Compensation"),
            footer: strings("machine_settings_compensation_warning"),
            photoWallpaper: isPhotoWallpaper
        ) {
            guardedNumberRow(
                label: "\(strings("machine_settings_brew_label")) (\(settings.map { "\($0.brewTemperatureC) °C" } ?? "—"))",
                placeholder: "75–105",
                text: $brewTempDraft,
                buttonTitle: strings("machine_settings_brew_set")
            ) {
                guard let value = Int(brewTempDraft.trimmingCharacters(in: .whitespaces)), (75...105).contains(value) else {
                    errorHapticTick &+= 1
                    feedbackMessage = strings("machine_settings_brew_error")
                    return
                }
                softImpactHapticTick &+= 1
                Task {
                    let err = await store.changeMachineSetting(.brewTemperature(celsius: value))
                    feedbackMessage = err ?? strings.bi("已提交冲泡温度 \(value)°C", "Submitted brew temp \(value)°C")
                }
            }

            HoyiHairlineDivider()

            guardedNumberRow(
                label: "\(strings("machine_settings_steam_label")) (\(settings.map { "\($0.steamTemperatureC) °C" } ?? "—"))",
                placeholder: "110–145",
                text: $steamTempDraft,
                buttonTitle: strings("machine_settings_steam_set")
            ) {
                guard let value = Int(steamTempDraft.trimmingCharacters(in: .whitespaces)), (110...145).contains(value) else {
                    errorHapticTick &+= 1
                    feedbackMessage = strings("machine_settings_steam_error")
                    return
                }
                softImpactHapticTick &+= 1
                Task {
                    let err = await store.changeMachineSetting(.steamTemperature(celsius: value))
                    feedbackMessage = err ?? strings.bi("已提交蒸汽温度 \(value)°C", "Submitted steam temp \(value)°C")
                }
            }

            HoyiHairlineDivider()

            guardedNumberRow(
                label: "\(strings("machine_settings_compensation_input")) (\(settings.map { "\($0.brewCompensationTenthsC / 10) °C" } ?? "—"))",
                placeholder: "0–5",
                text: $compensationDraft,
                buttonTitle: strings("machine_settings_compensation_set")
            ) {
                guard let value = Int(compensationDraft.trimmingCharacters(in: .whitespaces)), (0...5).contains(value) else {
                    errorHapticTick &+= 1
                    feedbackMessage = strings("machine_settings_compensation_error")
                    return
                }
                softImpactHapticTick &+= 1
                Task {
                    let err = await store.changeMachineSetting(.brewCompensation(celsius: value))
                    feedbackMessage = err ?? strings.bi("已提交温差补偿 \(value)°C", "Submitted compensation \(value)°C")
                }
            }
        }
    }

    private var modesAndTogglesCard: some View {
        let settings = store.latestSettings
        return HoyiGroupedSection(
            title: strings.bi("运行模式与开关", "Modes & Switches"),
            photoWallpaper: isPhotoWallpaper,
            spacing: 0
        ) {
            machineToggleRow(
                title: strings.bi("Studio 模式", "Studio mode"),
                systemImage: "slider.horizontal.3",
                isOn: Binding(
                    get: { settings?.studioMode ?? false },
                    set: { enabled in
                        softImpactHapticTick &+= 1
                        Task { feedbackMessage = await store.changeMachineSetting(.runMode(studio: enabled)) }
                    }
                )
            )

            HoyiHairlineDivider(insetLeading: 36)

            machineToggleRow(
                title: strings.bi("外接水源（勾选为直连进水）", "Piped water supply"),
                systemImage: "drop.fill",
                isOn: Binding(
                    get: { settings?.pipedWaterSupply ?? false },
                    set: { piped in
                        softImpactHapticTick &+= 1
                        Task { feedbackMessage = await store.changeMachineSetting(.waterSupply(piped: piped)) }
                    }
                )
            )

            HoyiHairlineDivider(insetLeading: 36)

            machineToggleRow(
                title: strings("machine_settings_brew_heating_toggle"),
                systemImage: "flame.fill",
                isOn: Binding(
                    get: { settings?.brewHeating ?? false },
                    set: { on in
                        softImpactHapticTick &+= 1
                        Task { feedbackMessage = await store.changeMachineSetting(.brewHeating(on)) }
                    }
                )
            )

            HoyiHairlineDivider(insetLeading: 36)

            machineToggleRow(
                title: strings("machine_settings_steam_heating_toggle"),
                systemImage: "cloud.fill",
                isOn: Binding(
                    get: { settings?.steamHeating ?? false },
                    set: { on in
                        softImpactHapticTick &+= 1
                        Task { feedbackMessage = await store.changeMachineSetting(.steamHeating(on)) }
                    }
                )
            )

            HoyiHairlineDivider(insetLeading: 36)

            machineToggleRow(
                title: strings("machine_settings_light_toggle"),
                systemImage: "lightbulb.fill",
                isOn: Binding(
                    get: { settings?.lightEnabled ?? false },
                    set: { on in
                        softImpactHapticTick &+= 1
                        Task { feedbackMessage = await store.changeMachineSetting(.light(on)) }
                    }
                )
            )

            HoyiHairlineDivider(insetLeading: 36)

            machineToggleRow(
                title: strings.bi("拨杆压力跟随", "Lever pressure follow"),
                systemImage: "gauge.with.needle.fill",
                isOn: Binding(
                    get: { settings?.leverPressureFollow ?? false },
                    set: { follow in
                        softImpactHapticTick &+= 1
                        let flow = settings?.leverVariableFlow ?? false
                        Task { feedbackMessage = await store.changeMachineSetting(.leverMode(pressure: follow, flow: flow)) }
                    }
                )
            )

            HoyiHairlineDivider(insetLeading: 36)

            machineToggleRow(
                title: strings.bi("拨杆变流模式", "Lever variable flow"),
                systemImage: "waveform.path.ecg",
                isOn: Binding(
                    get: { settings?.leverVariableFlow ?? false },
                    set: { flow in
                        softImpactHapticTick &+= 1
                        let follow = settings?.leverPressureFollow ?? false
                        Task { feedbackMessage = await store.changeMachineSetting(.leverMode(pressure: follow, flow: flow)) }
                    }
                )
            )
        }
    }

    private func machineToggleRow(
        title: String,
        systemImage: String,
        isOn: Binding<Bool>
    ) -> some View {
        HoyiGroupedRow(
            title: title,
            systemImage: systemImage
        ) {
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(!canWrite)
                .accessibilityLabel(title)
        }
    }

    private var standbyCard: some View {
        let settings = store.latestSettings
        let delayMinutes = settings?.standbyMinutes ?? 30
        let standbyTemp = settings?.standbyTemperatureC ?? 80
        return HoyiGroupedSection(
            title: strings("machine_settings_standby_title"),
            photoWallpaper: isPhotoWallpaper
        ) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MachineSettingChange.standbyDelays, id: \.self) { minutes in
                        let selected = delayMinutes == minutes
                        Button {
                            selectionHapticTick &+= 1
                            Task {
                                let err = await store.changeMachineSetting(.standbyDelay(minutes: minutes, temperatureC: standbyTemp))
                                feedbackMessage = err ?? strings.bi("已提交自动待机 \(minutes) 分钟", "Submitted standby delay \(minutes) min")
                            }
                        } label: {
                            Text(delayLabel(minutes))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500, singleLine: true)
                                .padding(.horizontal, 14)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(selected ? .hoyiPrimary(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                        .disabled(!canWrite)
                    }
                }
            }

            HoyiHairlineDivider()

            guardedNumberRow(
                label: "\(strings("machine_settings_standby_input")) (\(settings.map { "\($0.standbyTemperatureC) °C" } ?? "—"))",
                placeholder: "0–100",
                text: $standbyTempDraft,
                buttonTitle: strings("machine_settings_standby_set")
            ) {
                guard let value = Int(standbyTempDraft.trimmingCharacters(in: .whitespaces)), (0...100).contains(value) else {
                    errorHapticTick &+= 1
                    feedbackMessage = strings("machine_settings_standby_error")
                    return
                }
                softImpactHapticTick &+= 1
                Task {
                    let err = await store.changeMachineSetting(.standbyTemperature(celsius: value, minutes: delayMinutes))
                    feedbackMessage = err ?? strings.bi("已提交待机温度 \(value)°C", "Submitted standby temp \(value)°C")
                }
            }
        }
    }

    private var weeklySleepCard: some View {
        let schedule = store.latestSleepSchedule
        let settings = store.latestSettings
        let names = store.language == .chinese ? dayNamesZh : dayNamesEn

        return HoyiGroupedSection(
            title: strings.bi("每周睡眠计划", "Weekly Sleep Schedule"),
            photoWallpaper: isPhotoWallpaper
        ) {
            HoyiGroupedRow(
                title: strings.bi("启用定时睡眠计划", "Enable sleep schedule"),
                systemImage: "moon.zzz.fill"
            ) {
                Toggle("", isOn: Binding(
                    get: { settings?.sleepScheduleEnabled ?? false },
                    set: { enabled in
                        softImpactHapticTick &+= 1
                        Task { feedbackMessage = await store.changeMachineSetting(.sleepScheduleEnabled(enabled)) }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(!canWrite)
                .accessibilityLabel(strings.bi("启用定时睡眠计划", "Enable sleep schedule"))
            }

            HoyiHairlineDivider(insetLeading: 36)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(0..<7, id: \.self) { index in
                        let selected = editingDayIndex == index
                        Button {
                            selectionHapticTick &+= 1
                            editingDayIndex = index
                            if let day = schedule?.days[index] {
                                dayEnabledDraft = day.enabled
                                sleepHourDraft = String(format: "%02d", day.time.sleepHour)
                                sleepMinuteDraft = String(format: "%02d", day.time.sleepMinute)
                                wakeHourDraft = String(format: "%02d", day.time.wakeHour)
                                wakeMinuteDraft = String(format: "%02d", day.time.wakeMinute)
                            }
                        } label: {
                            Text(names[index])
                                .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(selected ? .hoyiPrimary(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                    }
                }
            }

            HoyiGroupedRow(
                title: strings.bi("当天启用", "Enabled on selected day")
            ) {
                Toggle("", isOn: $dayEnabledDraft)
                    .labelsHidden()
                    .tint(theme.switchOn)
                    .accessibilityLabel(strings.bi("当天启用", "Enabled on selected day"))
            }

            HStack(spacing: 8) {
                smallField(label: strings("machine_settings_sleep_hour"), text: $sleepHourDraft)
                smallField(label: strings("machine_settings_sleep_minute"), text: $sleepMinuteDraft)
            }
            HStack(spacing: 8) {
                smallField(label: strings.bi("唤醒时 (0–23)", "Wake hour (0–23)"), text: $wakeHourDraft)
                smallField(label: strings.bi("唤醒分 (0–59)", "Wake min (0–59)"), text: $wakeMinuteDraft)
            }

            HoyiGroupedRow(
                title: strings.bi("应用到全部 7 天", "Apply to all 7 days")
            ) {
                Toggle("", isOn: $applyAllDays)
                    .labelsHidden()
                    .tint(theme.switchOn)
                    .accessibilityLabel(strings.bi("应用到全部 7 天", "Apply to all 7 days"))
            }

            if store.runtimeMode == .live && store.coffeeState == .ready && schedule == nil {
                Button {
                    softImpactHapticTick &+= 1
                    Task {
                        let err = await store.refreshMachineSettings(includeSleepSchedule: true)
                        feedbackMessage = err ?? strings.bi("已同步睡眠计划", "Synced weekly sleep schedule.")
                        syncDraftsFromMachineIfEmpty()
                    }
                } label: {
                    Text(strings.bi("同步睡眠计划", "Sync Schedule"))
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(!canWrite)
                .accessibilityIdentifier("machine_settings_sync_schedule_button")
            }

            Button {
                guard let current = schedule,
                      let sh = Int(sleepHourDraft), let sm = Int(sleepMinuteDraft),
                      let wh = Int(wakeHourDraft), let wm = Int(wakeMinuteDraft) else {
                    errorHapticTick &+= 1
                    feedbackMessage = strings.bi("请输入合法的时间（时 0–23，分 0–59）", "Enter valid times (hour 0–23, min 0–59).")
                    return
                }
                let newTime = SleepDay(sleepHour: sh, sleepMinute: sm, wakeHour: wh, wakeMinute: wm)
                guard newTime.isValidTime else {
                    errorHapticTick &+= 1
                    feedbackMessage = strings.bi("时间超出有效范围", "Time out of valid range.")
                    return
                }
                mediumImpactHapticTick &+= 1
                let nextDay = WeeklySleepDay(enabled: dayEnabledDraft, time: newTime)
                var days = current.days
                if applyAllDays {
                    days = Array(repeating: nextDay, count: 7)
                } else {
                    days[editingDayIndex] = nextDay
                }
                guard let targetSchedule = try? WeeklySleepSchedule(days: days) else { return }
                Task {
                    let err = await store.updateWeeklySleepSchedule(expected: current, target: targetSchedule, allDays: applyAllDays)
                    feedbackMessage = err ?? strings.bi("已更新睡眠计划", "Weekly sleep schedule updated.")
                }
            } label: {
                Text(strings.bi("写入睡眠计划", "Save Sleep Schedule"))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            .disabled(!canWrite || schedule == nil)
        }
    }

    private var cupResetCard: some View {
        let currentCups = store.latestSettings?.cupCount
        return HoyiGroupedSection(
            title: strings("machine_settings_cup_confirm_title"),
            photoWallpaper: isPhotoWallpaper
        ) {
            HoyiGroupedRow(
                title: strings.bi("当前累计杯数", "Current total cups"),
                systemImage: "number.circle.fill"
            ) {
                Text(currentCups.map(String.init) ?? "—")
                    .hoyiNumericReadout(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
            }

            HoyiHairlineDivider(insetLeading: 36)

            TextField(strings("machine_settings_cup_input_hint"), text: $cupResetDraft)
                .keyboardType(.numberPad)
                .hoyiTypography(.body)
                .monospacedDigit()
                .padding(.horizontal, 12)
                .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)

            Button {
                softImpactHapticTick &+= 1
                showCupResetConfirm = true
            } label: {
                Text(strings("machine_settings_cup_send"))
                    .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
            .disabled(!canWrite)
        }
    }

    private func guardedNumberRow(
        label: String,
        placeholder: String,
        text: Binding<String>,
        buttonTitle: String,
        onCommit: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
            HStack(spacing: 8) {
                TextField(placeholder, text: text)
                    .keyboardType(.numberPad)
                    .hoyiTypography(.body)
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                    .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)

                Button(action: onCommit) {
                    Text(buttonTitle)
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 700, singleLine: true)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(!canWrite)
            }
        }
    }

    private func smallField(label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
            TextField("00", text: text)
                .keyboardType(.numberPad)
                .hoyiTypography(.body)
                .monospacedDigit()
                .padding(.horizontal, 12)
                .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)
        }
    }

    private func delayLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0: return strings("machine_settings_standby_never")
        case 15: return strings("machine_settings_standby_15")
        case 30: return strings("machine_settings_standby_30")
        case 60: return strings("machine_settings_standby_60")
        case 120: return strings("machine_settings_standby_120")
        default: return "\(minutes)m"
        }
    }

    private func syncDraftsFromMachineIfEmpty() {
        guard let settings = store.latestSettings else { return }
        if brewTempDraft.isEmpty { brewTempDraft = String(settings.brewTemperatureC) }
        if steamTempDraft.isEmpty { steamTempDraft = String(settings.steamTemperatureC) }
        if compensationDraft.isEmpty { compensationDraft = String(settings.brewCompensationTenthsC / 10) }
        if standbyTempDraft.isEmpty { standbyTempDraft = String(settings.standbyTemperatureC) }
        if let day = store.latestSleepSchedule?.days[editingDayIndex] {
            dayEnabledDraft = day.enabled
            sleepHourDraft = String(format: "%02d", day.time.sleepHour)
            sleepMinuteDraft = String(format: "%02d", day.time.sleepMinute)
            wakeHourDraft = String(format: "%02d", day.time.wakeHour)
            wakeMinuteDraft = String(format: "%02d", day.time.wakeMinute)
        }
    }
}
