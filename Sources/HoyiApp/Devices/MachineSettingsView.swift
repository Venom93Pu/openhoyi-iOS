import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI

/// M1 Machine Settings readback & guarded writes:
/// brew/steam temp, compensation, modes (studio/piped/lever), standby delay/temp,
/// weekly sleep schedule, cup reset (explicit 2-step confirmation), and manual recovery confirmation.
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

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var canWrite: Bool {
        store.coffeeState == .ready
            && store.sleepRaw != 1
            && !store.isShotActiveOrUnsettled
            && !store.preheatSnapshot.isWarming
            && !store.isUnknownOutcomeActive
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
            VStack(alignment: .leading, spacing: 16) {
                if store.runtimeMode == .mock {
                    Text(strings("machine_settings_mock_disclaimer"))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.ink)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.warningSurface))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
                }

                // Manual recovery confirmation banner when any write/shot is UNKNOWN
                if store.isUnknownOutcomeActive {
                    manualRecoveryCard
                } else if !canWrite, let reason = writeDisabledReason {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(store.hasBlockingAlarm ? theme.alarm : theme.preheatAmber)
                        Text(reason)
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.warningSurface))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
                }

                if let feedbackMessage {
                    Text(feedbackMessage)
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.selected))
                }

                if decision.twoPaneAllowed {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(spacing: 16) {
                            temperaturesCard
                            modesAndTogglesCard
                        }
                        .frame(maxWidth: .infinity)

                        VStack(spacing: 16) {
                            standbyCard
                            weeklySleepCard
                            cupResetCard
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    temperaturesCard
                    modesAndTogglesCard
                    standbyCard
                    weeklySleepCard
                    cupResetCard
                }
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .onAppear { syncDraftsFromMachineIfEmpty() }
        .alert(
            strings("machine_settings_cup_confirm_title"),
            isPresented: $showCupResetConfirm
        ) {
            Button(strings("machine_settings_cup_send"), role: .destructive) {
                guard let expected = Int(cupResetDraft.trimmingCharacters(in: .whitespaces)) else {
                    feedbackMessage = strings("machine_settings_cup_input_error")
                    return
                }
                Task {
                    feedbackMessage = await store.resetCupCount(expected: expected)
                }
            }
            Button(strings("curve_back"), role: .cancel) {}
        } message: {
            Text(strings("machine_settings_cup_confirm_message"))
        }
    }

    private var manualRecoveryCard: some View {
        let amberButtonInk = Color(red: 0.10, green: 0.10, blue: 0.10)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(strings("island_unknown_pop_title"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Text(store.unknownWriteDetail ?? strings("history_unknown_warning"))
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
                    .accessibilityIdentifier("machine_settings_resync_unknown_button")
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

    private var temperaturesCard: some View {
        let settings = store.latestSettings
        return cardContainer(title: strings.bi("锅炉温度与温差补偿", "Temperatures & Compensation")) {
            VStack(alignment: .leading, spacing: 12) {
                guardedNumberRow(
                    label: "\(strings("machine_settings_brew_label")) (\(settings.map { "\($0.brewTemperatureC) °C" } ?? "—"))",
                    placeholder: "75–105",
                    text: $brewTempDraft,
                    buttonTitle: strings("machine_settings_brew_set")
                ) {
                    guard let value = Int(brewTempDraft.trimmingCharacters(in: .whitespaces)), (75...105).contains(value) else {
                        feedbackMessage = strings("machine_settings_brew_error")
                        return
                    }
                    Task {
                        let err = await store.changeMachineSetting(.brewTemperature(celsius: value))
                        feedbackMessage = err ?? strings.bi("已提交冲泡温度 \(value)°C", "Submitted brew temp \(value)°C")
                    }
                }

                guardedNumberRow(
                    label: "\(strings("machine_settings_steam_label")) (\(settings.map { "\($0.steamTemperatureC) °C" } ?? "—"))",
                    placeholder: "110–145",
                    text: $steamTempDraft,
                    buttonTitle: strings("machine_settings_steam_set")
                ) {
                    guard let value = Int(steamTempDraft.trimmingCharacters(in: .whitespaces)), (110...145).contains(value) else {
                        feedbackMessage = strings("machine_settings_steam_error")
                        return
                    }
                    Task {
                        let err = await store.changeMachineSetting(.steamTemperature(celsius: value))
                        feedbackMessage = err ?? strings.bi("已提交蒸汽温度 \(value)°C", "Submitted steam temp \(value)°C")
                    }
                }

                guardedNumberRow(
                    label: "\(strings("machine_settings_compensation_input")) (\(settings.map { "\($0.brewCompensationTenthsC / 10) °C" } ?? "—"))",
                    placeholder: "0–5",
                    text: $compensationDraft,
                    buttonTitle: strings("machine_settings_compensation_set")
                ) {
                    guard let value = Int(compensationDraft.trimmingCharacters(in: .whitespaces)), (0...5).contains(value) else {
                        feedbackMessage = strings("machine_settings_compensation_error")
                        return
                    }
                    Task {
                        let err = await store.changeMachineSetting(.brewCompensation(celsius: value))
                        feedbackMessage = err ?? strings.bi("已提交温差补偿 \(value)°C", "Submitted compensation \(value)°C")
                    }
                }

                Text(strings("machine_settings_compensation_warning"))
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.muted)
            }
        }
    }

    private var modesAndTogglesCard: some View {
        let settings = store.latestSettings
        return cardContainer(title: strings.bi("运行模式与开关", "Modes & Switches")) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(strings.bi("Studio 模式", "Studio mode"), isOn: Binding(
                    get: { settings?.studioMode ?? false },
                    set: { enabled in Task { feedbackMessage = await store.changeMachineSetting(.runMode(studio: enabled)) } }
                ))
                .disabled(!canWrite)
                .hoyiTouchTarget()

                Toggle(strings.bi("外接水源（勾选为直连进水）", "Piped water supply"), isOn: Binding(
                    get: { settings?.pipedWaterSupply ?? false },
                    set: { piped in Task { feedbackMessage = await store.changeMachineSetting(.waterSupply(piped: piped)) } }
                ))
                .disabled(!canWrite)
                .hoyiTouchTarget()

                Toggle(strings("machine_settings_brew_heating_toggle"), isOn: Binding(
                    get: { settings?.brewHeating ?? false },
                    set: { on in Task { feedbackMessage = await store.changeMachineSetting(.brewHeating(on)) } }
                ))
                .disabled(!canWrite)
                .hoyiTouchTarget()

                Toggle(strings("machine_settings_steam_heating_toggle"), isOn: Binding(
                    get: { settings?.steamHeating ?? false },
                    set: { on in Task { feedbackMessage = await store.changeMachineSetting(.steamHeating(on)) } }
                ))
                .disabled(!canWrite)
                .hoyiTouchTarget()

                Toggle(strings("machine_settings_light_toggle"), isOn: Binding(
                    get: { settings?.lightEnabled ?? false },
                    set: { on in Task { feedbackMessage = await store.changeMachineSetting(.light(on)) } }
                ))
                .disabled(!canWrite)
                .hoyiTouchTarget()

                Toggle(strings.bi("拨杆压力跟随", "Lever pressure follow"), isOn: Binding(
                    get: { settings?.leverPressureFollow ?? false },
                    set: { follow in
                        let flow = settings?.leverVariableFlow ?? false
                        Task { feedbackMessage = await store.changeMachineSetting(.leverMode(pressure: follow, flow: flow)) }
                    }
                ))
                .disabled(!canWrite)
                .hoyiTouchTarget()

                Toggle(strings.bi("拨杆变流模式", "Lever variable flow"), isOn: Binding(
                    get: { settings?.leverVariableFlow ?? false },
                    set: { flow in
                        let follow = settings?.leverPressureFollow ?? false
                        Task { feedbackMessage = await store.changeMachineSetting(.leverMode(pressure: follow, flow: flow)) }
                    }
                ))
                .disabled(!canWrite)
                .hoyiTouchTarget()
            }
        }
    }

    private var standbyCard: some View {
        let settings = store.latestSettings
        let delayMinutes = settings?.standbyMinutes ?? 30
        let standbyTemp = settings?.standbyTemperatureC ?? 80
        return cardContainer(title: strings("machine_settings_standby_title")) {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(MachineSettingChange.standbyDelays, id: \.self) { minutes in
                            let selected = delayMinutes == minutes
                            Button {
                                Task {
                                    let err = await store.changeMachineSetting(.standbyDelay(minutes: minutes, temperatureC: standbyTemp))
                                    feedbackMessage = err ?? strings.bi("已提交自动待机 \(minutes) 分钟", "Submitted standby delay \(minutes) min")
                                }
                            } label: {
                                Text(delayLabel(minutes))
                                    .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500)
                                    .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                                    .padding(.horizontal, 12)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                    .background(Capsule().fill(selected ? theme.primary : theme.page))
                                    .overlay(Capsule().stroke(selected ? theme.primary : theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(!canWrite)
                        }
                    }
                }

                guardedNumberRow(
                    label: "\(strings("machine_settings_standby_input")) (\(settings.map { "\($0.standbyTemperatureC) °C" } ?? "—"))",
                    placeholder: "0–100",
                    text: $standbyTempDraft,
                    buttonTitle: strings("machine_settings_standby_set")
                ) {
                    guard let value = Int(standbyTempDraft.trimmingCharacters(in: .whitespaces)), (0...100).contains(value) else {
                        feedbackMessage = strings("machine_settings_standby_error")
                        return
                    }
                    Task {
                        let err = await store.changeMachineSetting(.standbyTemperature(celsius: value, minutes: delayMinutes))
                        feedbackMessage = err ?? strings.bi("已提交待机温度 \(value)°C", "Submitted standby temp \(value)°C")
                    }
                }
            }
        }
    }

    private var weeklySleepCard: some View {
        let schedule = store.latestSleepSchedule
        let settings = store.latestSettings
        let names = store.language == .chinese ? dayNamesZh : dayNamesEn

        return cardContainer(title: strings.bi("每周睡眠计划", "Weekly Sleep Schedule")) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(strings.bi("启用定时睡眠计划", "Enable sleep schedule"), isOn: Binding(
                    get: { settings?.sleepScheduleEnabled ?? false },
                    set: { enabled in Task { feedbackMessage = await store.changeMachineSetting(.sleepScheduleEnabled(enabled)) } }
                ))
                .disabled(!canWrite)
                .hoyiTouchTarget()

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(0..<7, id: \.self) { index in
                            let selected = editingDayIndex == index
                            Button {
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
                                    .hoyiTypography(.navBottomLabel, weightOverride: selected ? 700 : 500)
                                    .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                                    .padding(.horizontal, 10)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                    .background(Capsule().fill(selected ? theme.primary : theme.page))
                                    .overlay(Capsule().stroke(selected ? theme.primary : theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Toggle(strings.bi("当天启用", "Enabled on selected day"), isOn: $dayEnabledDraft)
                    .hoyiTouchTarget()

                HStack(spacing: 8) {
                    smallField(label: strings("machine_settings_sleep_hour"), text: $sleepHourDraft)
                    smallField(label: strings("machine_settings_sleep_minute"), text: $sleepMinuteDraft)
                }
                HStack(spacing: 8) {
                    smallField(label: strings.bi("唤醒时 (0–23)", "Wake hour (0–23)"), text: $wakeHourDraft)
                    smallField(label: strings.bi("唤醒分 (0–59)", "Wake min (0–59)"), text: $wakeMinuteDraft)
                }

                Toggle(strings.bi("应用到全部 7 天", "Apply to all 7 days"), isOn: $applyAllDays)
                    .hoyiTouchTarget()

                if store.runtimeMode == .live && store.coffeeState == .ready && schedule == nil {
                    Button {
                        Task {
                            let err = await store.refreshMachineSettings(includeSleepSchedule: true)
                            feedbackMessage = err ?? strings.bi("已同步睡眠计划", "Synced weekly sleep schedule.")
                            syncDraftsFromMachineIfEmpty()
                        }
                    } label: {
                        Text(strings.bi("同步睡眠计划", "Sync Schedule"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(canWrite ? theme.ink : theme.onDisabled)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(canWrite ? theme.selected : theme.disabled))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canWrite)
                    .accessibilityIdentifier("machine_settings_sync_schedule_button")
                }

                Button {
                    guard let current = schedule,
                          let sh = Int(sleepHourDraft), let sm = Int(sleepMinuteDraft),
                          let wh = Int(wakeHourDraft), let wm = Int(wakeMinuteDraft) else {
                        feedbackMessage = strings.bi("请输入合法的时间（时 0–23，分 0–59）", "Enter valid times (hour 0–23, min 0–59).")
                        return
                    }
                    let newTime = SleepDay(sleepHour: sh, sleepMinute: sm, wakeHour: wh, wakeMinute: wm)
                    guard newTime.isValidTime else {
                        feedbackMessage = strings.bi("时间超出有效范围", "Time out of valid range.")
                        return
                    }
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
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(canWrite && schedule != nil ? theme.onPrimary : theme.onDisabled)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(canWrite && schedule != nil ? theme.primary : theme.disabled))
                }
                .buttonStyle(.plain)
                .disabled(!canWrite || schedule == nil)
            }
        }
    }

    private var cupResetCard: some View {
        let currentCups = store.latestSettings?.cupCount
        return cardContainer(title: strings("machine_settings_cup_confirm_title")) {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(strings.bi("当前累计杯数", "Current total cups")): \(currentCups.map(String.init) ?? "—")")
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)

                TextField(strings("machine_settings_cup_input_hint"), text: $cupResetDraft)
                    .keyboardType(.numberPad)
                    .hoyiTypography(.body)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))

                Button {
                    showCupResetConfirm = true
                } label: {
                    Text(strings("machine_settings_cup_send"))
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(theme.alarm)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.alarm.opacity(0.5), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(!canWrite)
            }
        }
    }

    private func guardedNumberRow(
        label: String,
        placeholder: String,
        text: Binding<String>,
        buttonTitle: String,
        onCommit: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
            HStack(spacing: 8) {
                TextField(placeholder, text: text)
                    .keyboardType(.numberPad)
                    .hoyiTypography(.body)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))

                Button(action: onCommit) {
                    Text(buttonTitle)
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                        .foregroundStyle(canWrite ? theme.onPrimary : theme.onDisabled)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(canWrite ? theme.primary : theme.disabled))
                }
                .buttonStyle(.plain)
                .disabled(!canWrite)
            }
        }
    }

    private func smallField(label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)
            TextField("00", text: text)
                .keyboardType(.numberPad)
                .hoyiTypography(.body)
                .padding(.horizontal, 10)
                .frame(minHeight: 48)
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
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

    private func cardContainer<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .hoyiTypography(.action, weightOverride: 700)
                .foregroundStyle(theme.ink)
            content()
        }
        .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }
}
