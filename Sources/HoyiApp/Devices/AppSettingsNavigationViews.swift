import HoyiData
import HoyiPresentation
import SwiftUI

/// Fixed 5-category Settings IA mirroring `DeviceHubWorkbenchView`'s universal adaptive shell:
/// 1. `.appearance` (`"appearance"`) — Appearance & Display
/// 2. `.barAndSound` (`"bar_sound"`) — Bar & Sound
/// 3. `.aiAdvisor` (`"ai"`) — HOYI.AI Advisor
/// 4. `.syncAndBackup` (`"sync_backup"`) — Sync & Backup
/// 5. `.systemAndDiagnostics` (`"system"`) — System & Diagnostics
enum SettingsCategory: String, CaseIterable, Hashable, Identifiable {
    case appearance = "appearance"
    case barAndSound = "bar_sound"
    case aiAdvisor = "ai"
    case syncAndBackup = "sync_backup"
    case systemAndDiagnostics = "system"

    var id: String { rawValue }

    var accessibilityIdentifier: String {
        "settings_nav_item_\(rawValue)"
    }

    var systemImage: String {
        switch self {
        case .appearance:
            return "paintbrush.fill"
        case .barAndSound:
            return "bell.and.waves.left.and.right.fill"
        case .aiAdvisor:
            return "sparkles"
        case .syncAndBackup:
            return "arrow.triangle.2.circlepath"
        case .systemAndDiagnostics:
            return "wrench.and.screwdriver.fill"
        }
    }

    func title(strings: HoyiStrings) -> String {
        switch self {
        case .appearance:
            return strings.bi("外观与显示", "Appearance & Display")
        case .barAndSound:
            return strings.bi("吧台与音效", "Bar & Sound")
        case .aiAdvisor:
            return strings.bi("HOYI.AI 顾问", "HOYI.AI Advisor")
        case .syncAndBackup:
            return strings.bi("同步与备份", "Sync & Backup")
        case .systemAndDiagnostics:
            return strings.bi("系统与诊断", "System & Diagnostics")
        }
    }
}

// MARK: - Wide Sidebar (`268pt`, Mirroring `DeviceHubSidebarView`)

struct SettingsSidebarView: View {
    @Bindable var store: AppShellStore
    let backupCoordinator: BackupFolderCoordinator
    let selectedCategory: SettingsCategory
    let photoWallpaper: Bool
    let onSelect: (SettingsCategory) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(strings.bi("设置", "Settings"))
                        .hoyiTypography(.section, weightOverride: 700)
                        .foregroundStyle(theme.ink)

                    if store.runtimeMode == .mock {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(theme.preheatAmber)
                                .frame(width: 6, height: 6)
                            Text(strings.bi("模拟沙盒隔离中", "Demo Sandbox Isolated"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.ink)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule(style: .continuous).fill(theme.warningSurface))
                        .overlay(Capsule(style: .continuous).strokeBorder(theme.warningBorder, lineWidth: 0.75))
                    }
                }
                .padding(.horizontal, 4)

                VStack(spacing: 6) {
                    ForEach(SettingsCategory.allCases) { category in
                        SettingsNavRowButton(
                            store: store,
                            backupCoordinator: backupCoordinator,
                            category: category,
                            selected: selectedCategory == category,
                            showChevron: false,
                            photoWallpaper: photoWallpaper,
                            onTap: { onSelect(category) }
                        )
                    }
                }
            }
            .padding(14)
        }
        .background(photoWallpaper ? Color.clear : theme.page)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings_sidebar")
        .hoyiTypeBoundary()
    }
}

// MARK: - Narrow Overview List (iPhone Portrait / Narrow Split)

struct SettingsNarrowOverviewView: View {
    @Bindable var store: AppShellStore
    let backupCoordinator: BackupFolderCoordinator
    let photoWallpaper: Bool
    let onOpenCategory: (SettingsCategory) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    Text(strings.bi("设置", "Settings"))
                        .hoyiTypography(.settingsChapter)
                        .foregroundStyle(theme.ink)

                    Spacer(minLength: 8)

                    if store.runtimeMode == .mock {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(theme.preheatAmber)
                                .frame(width: 6, height: 6)
                            Text(strings.bi("模拟沙盒", "Demo Sandbox"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.ink)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule(style: .continuous).fill(theme.warningSurface))
                        .overlay(Capsule(style: .continuous).strokeBorder(theme.warningBorder, lineWidth: 0.75))
                    }
                }
                .padding(.horizontal, 4)

                HoyiGroupedSection(
                    photoWallpaper: photoWallpaper,
                    spacing: 8
                ) {
                    VStack(spacing: 8) {
                        ForEach(SettingsCategory.allCases) { category in
                            SettingsNavRowButton(
                                store: store,
                                backupCoordinator: backupCoordinator,
                                category: category,
                                selected: false,
                                showChevron: true,
                                photoWallpaper: photoWallpaper,
                                onTap: { onOpenCategory(category) }
                            )
                        }
                    }
                }
            }
            .hoyiReadableContentWidth(enabled: true)
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings_narrow_overview")
        .hoyiTypeBoundary()
    }
}

// MARK: - Shared Settings Navigation Row Button

private struct SettingsNavRowButton: View {
    @Bindable var store: AppShellStore
    let backupCoordinator: BackupFolderCoordinator
    let category: SettingsCategory
    let selected: Bool
    let showChevron: Bool
    let photoWallpaper: Bool
    let onTap: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var iconTintColor: Color {
        switch category {
        case .appearance:
            return theme.accent
        case .barAndSound:
            return theme.preheatAmber
        case .aiAdvisor:
            return theme.pressure
        case .syncAndBackup:
            return theme.success
        case .systemAndDiagnostics:
            return theme.muted
        }
    }

    private var hasAlarmAttention: Bool {
        switch category {
        case .aiAdvisor:
            return store.aiCoordinator?.isAutoShotReviewRevocationUnconfirmed == true
                || store.aiCoordinator?.visualAutoShotReviewRevocationUnconfirmed == true
        case .syncAndBackup:
            return backupCoordinator.isPermissionLost
                || (store.runtimeMode == .live && store.cloudDriveSyncCoordinator.isPermissionLost)
        default:
            return false
        }
    }

    private var attentionBadgeCount: Int {
        switch category {
        case .syncAndBackup:
            let permAlert = hasAlarmAttention ? 1 : 0
            return permAlert + store.lanPendingAttentionCount
        case .aiAdvisor:
            return hasAlarmAttention ? 1 : 0
        default:
            return 0
        }
    }

    private var statusDotColor: Color {
        if hasAlarmAttention {
            return theme.alarm
        }
        switch category {
        case .appearance:
            return theme.accent
        case .barAndSound:
            let anyAudio = store.baristaPresenceSettings.preheatReadyAlertMode != .off
                || store.baristaPresenceSettings.brewAcousticRadarMode != .off
                || store.brewFeedbackEnabled
            return anyAudio ? theme.success : theme.muted
        case .aiAdvisor:
            return (store.aiCoordinator?.isAutoShotReviewEnabled == true) ? theme.success : theme.muted
        case .syncAndBackup:
            if store.lanFullSyncCoordinator.pairedHost != nil
                || store.lanCoordinator?.beanShelfState.isRunning == true
                || backupCoordinator.hasAuthorizedFolder {
                return theme.success
            }
            return theme.muted
        case .systemAndDiagnostics:
            return store.runtimeMode == .mock ? theme.preheatAmber : theme.success
        }
    }

    private var subtitleText: String {
        switch category {
        case .appearance:
            let modeLabel = store.appearance.dark
                ? strings.bi("深色", "Dark")
                : strings.bi("浅色", "Light")
            let paletteLabel: String = {
                switch store.appearance.palette {
                case .classic: return strings("theme_palette_classic")
                case .seaSalt: return strings("theme_palette_sea_salt")
                case .coffee: return strings("theme_palette_coffee")
                case .graphite: return strings("theme_palette_graphite")
                }
            }()
            let langLabel = store.language == .chinese ? "中文" : "EN"
            let fontLabel: String = {
                switch store.fontSize {
                case .small: return strings("font_size_small")
                case .medium: return strings("font_size_medium")
                case .large: return strings("font_size_large")
                }
            }()
            return "\(modeLabel) · \(paletteLabel) · \(langLabel) · \(fontLabel)"

        case .barAndSound:
            let settings = store.baristaPresenceSettings
            let alertLabel: String = {
                switch settings.preheatReadyAlertMode {
                case .chime: return strings.bi("预热风铃", "Chime")
                case .chimeVoice: return strings.bi("风铃+语音", "Chime+Voice")
                case .off: return strings.bi("预热静音", "Alert Off")
                }
            }()
            let radarLabel: String = {
                switch settings.brewAcousticRadarMode {
                case .keyEvents: return strings.bi("关键节点", "Key Cues")
                case .full: return strings.bi("完整雷达", "Full Radar")
                case .off: return strings.bi("听音关", "Radar Off")
                }
            }()
            let bravoLabel = store.brewFeedbackEnabled
                ? strings.bi("鼓励开", "Bravo On")
                : strings.bi("鼓励关", "Bravo Off")
            return "\(alertLabel) · \(radarLabel) · \(bravoLabel)"

        case .aiAdvisor:
            let profileName = store.aiActiveProfile?.name ?? "DeepSeek"
            let visionLabel = (store.aiCoordinator?.activeModelSupportsVision ?? true)
                ? strings.bi("支持看图", "Vision")
                : strings.bi("仅文本", "Text Only")
            let autoLabel = (store.aiCoordinator?.isAutoShotReviewEnabled ?? false)
                ? strings.bi("自动点评开", "Auto On")
                : strings.bi("自动点评关", "Auto Off")
            return "\(profileName) · \(visionLabel) · \(autoLabel)"

        case .syncAndBackup:
            if hasAlarmAttention {
                return strings.bi("目录权限待重新授权", "Folder Permission Needed")
            }
            let lanLabel: String = {
                if store.lanFullSyncCoordinator.pairedHost != nil {
                    return strings.bi("局域网已配对", "LAN Paired")
                }
                if store.lanCoordinator?.beanShelfState.isRunning == true {
                    return strings.bi("局域网主机运行中", "LAN Host On")
                }
                return strings.bi("局域网同步", "LAN Sync")
            }()
            let backupLabel = backupCoordinator.hasAuthorizedFolder
                ? strings.bi("自动备份就绪", "Auto ZIP Ready")
                : strings.bi("手动 ZIP 可用", "Manual ZIP")
            return "\(lanLabel) · \(backupLabel)"

        case .systemAndDiagnostics:
            let modeLabel = store.runtimeMode == .mock
                ? strings.bi("模拟沙盒", "Demo Sandbox")
                : strings.bi("实机连接", "Live Machine")
            let sizeText = ByteCountFormatter.string(fromByteCount: store.diagnosticsStorageBytes, countStyle: .file)
            return "\(modeLabel) · \(sizeText)"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
        let activeFill: Color = theme.isStudio ? theme.primary : theme.selected
        let activeInk: Color = theme.isStudio ? theme.onPrimary : theme.ink
        let activeSubInk: Color = theme.isStudio ? theme.onPrimary.opacity(0.82) : theme.muted
        let idleFill: Color = showChevron
            ? (photoWallpaper ? theme.page.opacity(0.92) : theme.innerCellFill)
            : Color.clear

        Button(action: onTap) {
            HStack(spacing: 10) {
                Image(systemName: category.systemImage)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(selected ? activeInk : iconTintColor)
                    .frame(width: 24, alignment: .center)

                VStack(alignment: .leading, spacing: 2) {
                    Text(category.title(strings: strings))
                        .hoyiTypography(.auxiliary, weightOverride: selected ? 700 : 550, singleLine: true)
                        .foregroundStyle(selected ? activeInk : theme.ink)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(selected && theme.isStudio ? activeInk : statusDotColor)
                            .frame(width: 6, height: 6)
                        Text(subtitleText)
                            .hoyiTypography(.navBottomLabel, weightOverride: 400, singleLine: true)
                            .foregroundStyle(selected ? activeSubInk : theme.muted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if attentionBadgeCount > 0 {
                    Text(attentionBadgeCount > 9 ? "9+" : "\(attentionBadgeCount)")
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(hasAlarmAttention ? Color.white : Color(red: 0.10, green: 0.10, blue: 0.10))
                        .monospacedDigit()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(hasAlarmAttention ? theme.alarm : theme.preheatAmber))
                }

                if showChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.muted)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiTouchTarget(minWidth: 48, minHeight: 52)
            .background(shape.fill(selected ? activeFill : idleFill))
        }
        .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(category.accessibilityIdentifier)
        .hoyiTypeBoundary()
    }
}

// MARK: - Category 2: Consolidated Sound & Audio Previews Card

struct SettingsSoundPreviewCard: View {
    @Bindable var store: AppShellStore
    let audioPlayer: BrewFeedbackAudioPlayer
    @Binding var hapticsEnabled: Bool
    let photoWallpaper: Bool

    @State private var selectionHapticTick: Int = 0
    @State private var softImpactHapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var alertOptions: [PreheatReadyAlertMode] {
        [.chime, .chimeVoice, .off]
    }

    private var radarOptions: [BrewAcousticRadarMode] {
        [.keyEvents, .full, .off]
    }

    var body: some View {
        let lang = strings.language
        let settings = store.baristaPresenceSettings
        let synthPlayer = store.brewAcousticSynthPlayer
        let showZeroVolumeBanner = audioPlayer.showZeroVolumeHint || synthPlayer.showZeroVolumeHint
        let isPlayingPreheat = synthPlayer.isPlaying && synthPlayer.activePreviewKind == .preheatReady
        let isPlayingRadar = synthPlayer.isPlaying && synthPlayer.activePreviewKind == .acousticRadar
        let isPlayingBravo = audioPlayer.isPlaying

        HoyiGroupedSection(
            title: strings.bi("声音与试听反馈", "Sound & Audio Previews"),
            footer: strings.bi(
                "静音键开启时试听与提醒仍可发声，同时不打断背景音乐；声音与触觉偏好仅保存在当前设备。",
                "Previews and alerts play even in Silent Mode without interrupting music. Sound and haptic preferences stay on this device."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 12,
            titleAccessibilityIdentifier: "settings_sound_preview_section"
        ) {
            if showZeroVolumeBanner {
                zeroVolumeBanner
            }

            readyAlertBlock(
                currentMode: settings.preheatReadyAlertMode,
                isPlaying: isPlayingPreheat,
                lang: lang
            )
            .hoyiTypeBoundary()

            HoyiHairlineDivider()

            acousticRadarBlock(
                currentMode: settings.brewAcousticRadarMode,
                isPlaying: isPlayingRadar,
                lang: lang
            )
            .hoyiTypeBoundary()

            HoyiHairlineDivider()

            brewFeedbackBlock(isPlaying: isPlayingBravo)
                .hoyiTypeBoundary()

            HoyiHairlineDivider()

            hapticsRow
                .hoyiTypeBoundary()
        }
        .task {
            await store.refreshPreheatNotificationStatus()
        }
        .hoyiHaptic(.selection, trigger: selectionHapticTick)
        .hoyiHaptic(.softImpact, trigger: softImpactHapticTick)
        .hoyiTypeBoundary()
    }

    private var zeroVolumeBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "speaker.slash.fill")
                .font(.system(size: 14, weight: .semibold))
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
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings_audio_zero_volume_banner")
    }

    private func readyAlertBlock(
        currentMode: PreheatReadyAlertMode,
        isPlaying: Bool,
        lang: AppLanguage
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(strings.bi("预热就绪提醒", "Preheat Ready Alert"))
                .hoyiTypography(.auxiliary, weightOverride: 550)
                .foregroundStyle(theme.ink)

            VStack(spacing: 6) {
                ForEach(alertOptions, id: \.self) { mode in
                    let selected = currentMode == mode
                    Button {
                        selectionHapticTick &+= 1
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
                    .accessibilityIdentifier("settings_bar_presence_alert_\(mode.rawValue)")
                }
            }

            Button {
                softImpactHapticTick &+= 1
                store.togglePreviewPreheatReadyChime()
            } label: {
                Label(
                    isPlaying
                        ? strings.bi("正在试听预热提醒…（点击停止）", "Playing Preheat Alert… (Tap to Stop)")
                        : strings.bi("试听预热提醒", "Preview Preheat Alert"),
                    systemImage: isPlaying ? "stop.fill" : "bell.and.waves.left.and.right"
                )
                .hoyiTypography(.action, weightOverride: isPlaying ? 700 : 550, singleLine: true)
                .lineLimit(1)
                .minimumScaleFactor(0.80)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(
                isPlaying
                    ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                    : .hoyiTinted(shape: .rounded(theme.innerCellRadius))
            )
            .accessibilityIdentifier("settings_bar_presence_preview_chime_button")

            if store.preheatNotificationDenied && currentMode != .off {
                HoyiInlineFooterNote(
                    text: HoyiV011Strings.string("preheat_notification_denied_note", language: lang)
                )
                .accessibilityIdentifier("settings_bar_presence_notification_denied_note")
            }
        }
    }

    private func acousticRadarBlock(
        currentMode: BrewAcousticRadarMode,
        isPlaying: Bool,
        lang: AppLanguage
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(strings.bi("听音辨萃（萃取实时轻音）", "Acoustic Brew Radar"))
                .hoyiTypography(.auxiliary, weightOverride: 550)
                .foregroundStyle(theme.ink)

            HStack(spacing: 6) {
                ForEach(radarOptions, id: \.self) { mode in
                    let selected = currentMode == mode
                    Button {
                        selectionHapticTick &+= 1
                        Task { await store.setBrewAcousticRadarMode(mode) }
                    } label: {
                        Text(radarModeLabel(mode, lang: lang))
                            .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.horizontal, 8)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(
                        selected
                            ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
                    )
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("settings_bar_presence_radar_\(mode.rawValue)")
                }
            }

            Button {
                softImpactHapticTick &+= 1
                store.togglePreviewBrewAcousticRadar()
            } label: {
                Label(
                    isPlaying
                        ? strings.bi("正在试听萃取轻音…（点击停止）", "Playing Brew Cues… (Tap to Stop)")
                        : strings.bi("试听萃取轻音（首滴 → 换段 → 收尾）", "Preview Brew Cues (Drop → Stage → Done)"),
                    systemImage: isPlaying ? "stop.fill" : "waveform"
                )
                .hoyiTypography(.action, weightOverride: isPlaying ? 700 : 550, singleLine: true)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(
                isPlaying
                    ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                    : .hoyiTinted(shape: .rounded(theme.innerCellRadius))
            )
            .accessibilityIdentifier("settings_bar_presence_preview_radar_button")

            HoyiInlineFooterNote(
                text: strings.bi(
                    "萃取时以轻音与触觉播报首滴、热切切段与最后 3g 倒数；完整模式额外提示流速偏离与通道风险，不打断背景音乐。",
                    "Plays gentle cues for first drop, hot-switch stages, and final 3g countdown without interrupting music; Full adds flow/channeling alerts."
                )
            )
        }
    }

    private func brewFeedbackBlock(isPlaying: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HoyiGroupedRow(
                title: strings.bi("出杯鼓励音效", "Brew Completion Encouragement"),
                subtitle: strings.bi(
                    "正常出杯后播放轻松提示与语音鼓励",
                    "Plays a cheerful chime & voice after normal shots"
                ),
                systemImage: "speaker.wave.2.fill"
            ) {
                Toggle("", isOn: Binding(
                    get: { store.brewFeedbackEnabled },
                    set: { enabled in
                        softImpactHapticTick &+= 1
                        Task { await store.setBrewFeedbackEnabled(enabled) }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .accessibilityLabel(strings.bi("出杯鼓励音效", "Brew Completion Encouragement"))
                .accessibilityIdentifier("settings_brew_feedback_toggle")
            }

            HStack(spacing: 8) {
                Button {
                    softImpactHapticTick &+= 1
                    audioPlayer.togglePreviewBravo()
                } label: {
                    Label(
                        isPlaying
                            ? strings.bi("正在试听鼓励音效…（点击停止）", "Playing Encouragement… (Tap to Stop)")
                            : strings.bi("试听鼓励音效", "Preview Encouragement"),
                        systemImage: isPlaying ? "stop.fill" : "play.fill"
                    )
                    .hoyiTypography(.action, weightOverride: isPlaying ? 700 : 550, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(
                    isPlaying
                        ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                        : .hoyiTinted(shape: .rounded(theme.innerCellRadius))
                )
                .accessibilityIdentifier("settings_brew_feedback_preview_button")

                Button {
                    softImpactHapticTick &+= 1
                    audioPlayer.stop()
                } label: {
                    Text(strings("feedback_stop_preview"))
                        .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("settings_brew_feedback_stop_button")
            }
        }
    }

    private var hapticsRow: some View {
        HoyiGroupedRow(
            title: strings.bi("触觉反馈", "Haptic Feedback"),
            subtitle: strings.bi(
                "操作确认、步进调节与曲线探测时提供轻震动反馈（仅本机生效）",
                "Tactile feedback for controls, steppers, and chart scrubbing (device-local)"
            ),
            systemImage: "hand.tap.fill"
        ) {
            Toggle("", isOn: Binding(
                get: { hapticsEnabled },
                set: { enabled in
                    hapticsEnabled = enabled
                    if enabled {
                        softImpactHapticTick &+= 1
                    }
                }
            ))
            .labelsHidden()
            .tint(theme.switchOn)
            .accessibilityLabel(strings.bi("触觉反馈", "Haptic Feedback"))
            .accessibilityIdentifier("settings_haptics_toggle")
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

    private func radarModeLabel(_ mode: BrewAcousticRadarMode, lang: AppLanguage) -> String {
        switch mode {
        case .keyEvents:
            return HoyiV011Strings.string("radar_mode_key_events", language: lang)
        case .full:
            return HoyiV011Strings.string("radar_mode_full", language: lang)
        case .off:
            return HoyiV011Strings.string("radar_mode_off", language: lang)
        }
    }
}

// MARK: - Category 2: Bar Presence & Display Card

struct SettingsBarPresenceCard: View {
    @Bindable var store: AppShellStore
    var photoWallpaper: Bool = false

    @State private var selectionHapticTick: Int = 0
    @State private var softImpactHapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var dimFirstRowMinutes: [Int] { [0, 3, 5] }
    private var dimSecondRowMinutes: [Int] { [10, 15] }

    var body: some View {
        let lang = strings.language
        let settings = store.baristaPresenceSettings

        HoyiGroupedSection(
            title: strings.bi("吧台临场与显示", "Bar Presence & Display"),
            footer: strings.bi(
                "以上偏好仅保存在当前设备（不随 23 组跨端备份覆盖其他设备），便于桌面 iPad 与随身 iPhone 各自独立设置。",
                "Stored locally on this device outside cross-device backup so a desktop iPad and pocket iPhone stay independent."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 12,
            titleAccessibilityIdentifier: "settings_bar_presence_section"
        ) {
            soakDurationBlock(currentMinutes: settings.preheatSoakMinutes, lang: lang)
                .hoyiTypeBoundary()

            HoyiHairlineDivider()

            standbyDimTimeoutBlock(currentMinutes: settings.barStandbyDimAfterMinutes, lang: lang)
                .hoyiTypeBoundary()

            HoyiHairlineDivider()

            cupWakeBlock(settings: settings, lang: lang)
                .hoyiTypeBoundary()
        }
        .hoyiHaptic(.selection, trigger: selectionHapticTick)
        .hoyiHaptic(.softImpact, trigger: softImpactHapticTick)
        .hoyiTypeBoundary()
    }

    private func soakDurationBlock(currentMinutes: Int, lang: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(HoyiV011Strings.string("preheat_soak_setting_title", language: lang))
                .hoyiTypography(.auxiliary, weightOverride: 550)
                .foregroundStyle(theme.ink)

            HStack(spacing: 6) {
                ForEach(BaristaPresenceSettings.allowedPreheatSoakMinutes, id: \.self) { minutes in
                    let selected = currentMinutes == minutes
                    let title = minutes == 0
                        ? HoyiV011Strings.string("preheat_soak_off", language: lang)
                        : HoyiV011Strings.format("preheat_soak_minutes_format", language: lang, minutes)
                    Button {
                        selectionHapticTick &+= 1
                        Task { await store.updatePreheatSoakMinutes(minutes) }
                    } label: {
                        Text(title)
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
                    .accessibilityIdentifier("settings_bar_presence_soak_\(minutes)")
                }
            }

            HoyiInlineFooterNote(
                text: strings.bi(
                    "锅炉稳温后附加习惯热透计时（不代表冲煮头实测温度），随时可点跳过直接冲煮。",
                    "Optional habit timer after boiler stabilizes (not measured grouphead temp). Skip anytime."
                )
            )
        }
    }

    private func standbyDimTimeoutBlock(currentMinutes: Int, lang: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(HoyiV011Strings.string("bar_standby_dim_timeout_title", language: lang))
                .hoyiTypography(.auxiliary, weightOverride: 550)
                .foregroundStyle(theme.ink)

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(dimFirstRowMinutes, id: \.self) { minutes in
                        dimTimeoutButton(minutes: minutes, selected: currentMinutes == minutes, lang: lang)
                    }
                }
                HStack(spacing: 6) {
                    ForEach(dimSecondRowMinutes, id: \.self) { minutes in
                        dimTimeoutButton(minutes: minutes, selected: currentMinutes == minutes, lang: lang)
                    }
                }
            }

            HoyiInlineFooterNote(
                text: strings.bi(
                    "吧台看板闲置满设定时长后自动切入纯黑 5×7 点阵护眼暗屏并降低亮度；轻点屏幕或退出即恢复原亮度。",
                    "Automatically enters pure-black 5×7 OLED dim standby after idle timeout; tapping or leaving restores original brightness."
                )
            )
        }
    }

    private func dimTimeoutButton(minutes: Int, selected: Bool, lang: AppLanguage) -> some View {
        let title = minutes == 0
            ? HoyiV011Strings.string("bar_standby_dim_off", language: lang)
            : HoyiV011Strings.format("bar_standby_dim_minutes_format", language: lang, minutes)
        return Button {
            selectionHapticTick &+= 1
            Task { await store.updateBarStandbyDimAfterMinutes(minutes) }
        } label: {
            Text(title)
                .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(
            selected
                ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings_bar_presence_dim_\(minutes)")
    }

    private func cupWakeBlock(settings: BaristaPresenceSettings, lang: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HoyiGroupedRow(
                title: HoyiV011Strings.string("bar_standby_cup_wake_title", language: lang),
                subtitle: strings.bi(
                    "在吧台看板（含暗屏）放上咖啡杯即自动退看板进入备萃，忽略磨豆机短时震动。",
                    "Placing a cup on the scale exits standby (bright or dimmed) to brew while ignoring brief vibrations."
                ),
                systemImage: "cup.and.saucer.fill"
            ) {
                Toggle("", isOn: Binding(
                    get: { settings.barStandbyCupWakeEnabled },
                    set: { enabled in
                        softImpactHapticTick &+= 1
                        Task { await store.updateBarStandbyCupWakeEnabled(enabled) }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .accessibilityLabel(HoyiV011Strings.string("bar_standby_cup_wake_title", language: lang))
                .accessibilityIdentifier("settings_bar_presence_cup_wake_toggle")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(HoyiV011Strings.string("bar_standby_cup_wake_destination_title", language: lang))
                    .hoyiTypography(.caption, weightOverride: 550)
                    .foregroundStyle(settings.barStandbyCupWakeEnabled ? theme.ink : theme.muted)

                HStack(spacing: 8) {
                    ForEach(CupWakeDestination.allCases, id: \.self) { destination in
                        let selected = settings.barStandbyCupWakeDestination == destination
                        let title = destination == .home
                            ? HoyiV011Strings.string("bar_standby_cup_wake_dest_home", language: lang)
                            : HoyiV011Strings.string("bar_standby_cup_wake_dest_extraction", language: lang)
                        Button {
                            selectionHapticTick &+= 1
                            Task { await store.updateBarStandbyCupWakeDestination(destination) }
                        } label: {
                            Text(title)
                                .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                                .padding(.horizontal, 8)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(
                            selected
                                ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                                : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
                        )
                        .disabled(!settings.barStandbyCupWakeEnabled)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("settings_bar_presence_cup_wake_dest_\(destination.rawValue)")
                    }
                }
            }
        }
    }
}
