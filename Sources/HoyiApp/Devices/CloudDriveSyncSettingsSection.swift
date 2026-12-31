import HoyiData
import HoyiPresentation
import SwiftUI

/// Independent zero-entitlement iCloud Drive incremental sync section rendered in `AppSettingsM1View`.
///
/// Layout & safety invariants:
/// - Shallow SwiftUI type tree with `.hoyiTypeBoundary()` at section and sub-block boundaries.
/// - Every tappable control meets `>= 48×48pt` (`hoyiTouchTarget`).
/// - All numeric counts, timestamps, and device IDs use `Text(verbatim:)`.
/// - Zero `LazyVGrid`; Studio & Classic theme tokens + photo wallpaper translucency supported.
/// - Persistent inline alarm/warning banners for permission loss, Mock isolation, and active extraction pause.
struct CloudDriveSyncSettingsSection: View {
    @Bindable var store: AppShellStore
    var photoWallpaper: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var isSelectingFolder: Bool = false
    @State private var folderPickerError: String?
    @State private var syncNotice: String?
    @State private var hapticTick: Int = 0

    private var coordinator: CloudDriveSyncCoordinator {
        store.cloudDriveSyncCoordinator
    }

    private var isMockMode: Bool {
        store.runtimeMode == .mock
    }

    private var isSyncBlockedByDevice: Bool {
        store.isDeviceBusyForCloudDriveSync
    }

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("iCloud Drive 同步", "iCloud Drive Sync"),
            footer: strings.bi(
                "通过您选定的 iCloud Drive 文件夹在多台设备间自动同步曲线、豆仓与记录。密码、API 密钥、授权令牌与模拟数据不会同步。",
                "Syncs curves, beans, and shots across devices using your chosen iCloud Drive folder. Passwords, API keys, tokens, and demo data are excluded."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 10,
            titleAccessibilityIdentifier: "settings_cloud_sync_section"
        ) {
            if isMockMode {
                HoyiInlineFooterNote(
                    text: strings.bi(
                        "当前为模拟沙盒，iCloud 同步已暂停，不会读写正式同步目录。",
                        "Demo Sandbox active: iCloud sync is paused and won't touch your live folder."
                    ),
                    warning: true
                )
            }

            if coordinator.isPermissionLost && !isMockMode {
                permissionLostBanner
            }

            folderControlsBlock
                .hoyiTypeBoundary()

            HoyiHairlineDivider(insetLeading: 36)

            syncTogglesBlock
                .hoyiTypeBoundary()

            statusSummaryCard
                .hoyiTypeBoundary()

            syncActionButton

            if let folderPickerError {
                inlineBanner(text: folderPickerError, warning: true)
            }

            if let syncNotice {
                HoyiInlineFooterNote(text: syncNotice)
            }
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiFolderDropTarget(
            isEnabled: !isMockMode && !coordinator.isSyncing && !isSelectingFolder,
            cornerRadius: theme.cardRadius,
            dropPromptZh: "松开以设为 iCloud 同步目录",
            dropPromptEn: "Drop to set as iCloud Sync folder"
        ) { outcome in
            handleFolderPickOutcome(outcome, source: .drop, expectedMode: store.runtimeMode)
        }
        .hoyiTypeBoundary()
    }

    // MARK: - Folder Selection via Standalone UIKit Presenter & iPadOS Drag-and-Drop

    private func openSyncFolderPicker() {
        guard !isMockMode, !coordinator.isSyncing, !isSelectingFolder else { return }
        let expectedMode = store.runtimeMode
        folderPickerError = nil
        syncNotice = nil

        SystemFolderPickerPresenter.shared.presentFolderPicker { outcome in
            handleFolderPickOutcome(outcome, source: .picker, expectedMode: expectedMode)
        }
    }

    private func handleFolderPickOutcome(
        _ outcome: FolderPickOutcome,
        source: FolderPickSource,
        expectedMode: AppRuntimeMode
    ) {
        guard store.runtimeMode == expectedMode, store.runtimeMode == .live else {
            if case .picked(let selection) = outcome {
                selection.release()
            }
            store.recordFolderPickDiagnostic(
                target: "icloud_sync",
                outcome: "stale_mode_discarded",
                source: source.rawValue
            )
            return
        }

        switch outcome {
        case .picked(let selection):
            isSelectingFolder = true
            folderPickerError = nil
            syncNotice = nil
            Task { @MainActor in
                defer {
                    selection.release()
                    isSelectingFolder = false
                }
                do {
                    let label = try await store.selectCloudDriveSyncFolder(
                        url: selection.url,
                        alreadyAccessingSecurityScope: true
                    )
                    guard store.runtimeMode == expectedMode, store.runtimeMode == .live else {
                        return
                    }
                    folderPickerError = nil
                    syncNotice = coordinator.settings.enabled
                        ? strings.bi(
                            "已启用同步目录：\(label)，正在同步…",
                            "Sync folder enabled: \(label). Syncing…"
                        )
                        : strings.bi(
                            "已授权同步目录：\(label)",
                            "Sync folder authorized: \(label)"
                        )
                    hapticTick &+= 1
                    store.recordFolderPickDiagnostic(
                        target: "icloud_sync",
                        outcome: "authorized",
                        source: source.rawValue,
                        detail: source == .drop ? "in_place" : "did_pick",
                        securityScopeAccessed: selection.accessed
                    )
                } catch {
                    let code = CloudDriveFolderAccess.nonSensitiveErrorCodeSummary(for: error)
                    store.recordFolderPickDiagnostic(
                        target: "icloud_sync",
                        outcome: "authorize_failed",
                        source: source.rawValue,
                        errorCode: code,
                        securityScopeAccessed: selection.accessed
                    )
                    guard store.runtimeMode == expectedMode else { return }
                    folderPickerError = CloudDriveFolderAccess.userFacingFolderErrorMessage(
                        for: error,
                        localeIsZh: store.language == .chinese
                    )
                }
            }

        case .cancelled:
            store.recordFolderPickDiagnostic(
                target: "icloud_sync",
                outcome: "cancelled",
                source: source.rawValue,
                detail: "was_cancelled"
            )
            syncNotice = strings.bi("已取消选择目录。", "Folder selection cancelled.")

        case .failed(let pickerError):
            store.recordFolderPickDiagnostic(
                target: "icloud_sync",
                outcome: "picker_failed",
                source: source.rawValue,
                errorCode: pickerError.diagnosticCode
            )
            folderPickerError = pickerError.userFacingMessage(localeIsZh: store.language == .chinese)
        }
    }

    // MARK: - Subviews

    private var permissionLostBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(theme.alarm)
                    .padding(.top, 2)
                Text(
                    strings.bi(
                        "同步目录权限已失效，自动同步已暂停。请重新选择 iCloud Drive 同步目录以恢复。",
                        "Sync folder permission was lost and automatic sync is paused. Re-select your iCloud Drive folder to restore."
                    )
                )
                .hoyiTypography(.caption, weightOverride: 550)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                hapticTick &+= 1
                openSyncFolderPicker()
            } label: {
                Text(strings.bi("重新授权同步目录", "Re-authorize Sync Folder"))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
            .disabled(isMockMode || coordinator.isSyncing || isSelectingFolder)
            .accessibilityIdentifier("settings_cloud_sync_reauthorize_button")
        }
        .padding(12)
        .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings_cloud_sync_permission_lost_banner")
        .hoyiTypeBoundary()
    }

    private var folderControlsBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HoyiGroupedRow(
                title: strings.bi("同步目录", "Sync Folder"),
                subtitle: coordinator.folderDisplayName ?? strings.bi("未选择目录", "No folder selected"),
                systemImage: "icloud.fill"
            ) {
                Text(verbatim: coordinator.shortDeviceId)
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            HStack(spacing: 8) {
                Button {
                    hapticTick &+= 1
                    openSyncFolderPicker()
                } label: {
                    HStack(spacing: 6) {
                        if isSelectingFolder {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(
                            isSelectingFolder
                                ? strings.bi("正在检查目录…", "Checking Folder…")
                                : (coordinator.folderDisplayName == nil
                                    ? strings.bi("选择 iCloud 目录", "Choose Folder")
                                    : strings.bi("更换目录", "Change Folder"))
                        )
                        .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(isMockMode || coordinator.isSyncing || isSelectingFolder)
                .accessibilityIdentifier("settings_cloud_sync_select_folder_button")

                if coordinator.folderDisplayName != nil || coordinator.isPermissionLost {
                    Button {
                        hapticTick &+= 1
                        store.clearCloudDriveSyncFolder()
                        folderPickerError = nil
                        syncNotice = nil
                    } label: {
                        Text(strings.bi("清除", "Clear"))
                            .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .disabled(coordinator.isSyncing || isSelectingFolder)
                    .accessibilityIdentifier("settings_cloud_sync_clear_folder_button")
                }
            }

            HoyiInlineFooterNote(
                text: strings.bi(
                    "请在文件选择器中进入 iCloud 云盘内的目标子文件夹，再点右上角“打开”；在 iPad 上也可直接分屏从“文件”App 拖入该文件夹到此卡片。",
                    "In the file picker, open your target subfolder inside iCloud Drive and tap \"Open\". On iPad, you can also drag a folder from Apple's Files app directly onto this card."
                )
            )
        }
    }

    private var syncTogglesBlock: some View {
        VStack(spacing: 0) {
            HoyiGroupedRow(
                title: strings.bi("自动同步", "Auto Sync"),
                subtitle: strings.bi("打开应用、出杯结束或有修改时自动合并", "Merges on launch, shot finish, and local edits"),
                systemImage: "arrow.triangle.2.circlepath.circle"
            ) {
                Toggle("", isOn: Binding(
                    get: { coordinator.settings.enabled },
                    set: { enabled in
                        hapticTick &+= 1
                        store.setCloudDriveSyncEnabled(enabled)
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(isMockMode || !coordinator.hasAuthorizedFolder)
                .accessibilityLabel(strings.bi("自动同步", "Auto Sync"))
                .accessibilityIdentifier("settings_cloud_sync_toggle")
            }

            HoyiHairlineDivider(insetLeading: 36)

            HoyiGroupedRow(
                title: strings.bi("同步外观与壁纸", "Sync Appearance & Wallpaper"),
                subtitle: strings.bi("关闭后 iPad 与 iPhone 各自保留独立主题与背景图", "When off, each device keeps its own theme & wallpaper"),
                systemImage: "photo.on.rectangle.angled"
            ) {
                Toggle("", isOn: Binding(
                    get: { coordinator.settings.syncAppearanceAndWallpaper },
                    set: { enabled in
                        hapticTick &+= 1
                        store.setCloudDriveSyncAppearanceAndWallpaper(enabled)
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(isMockMode)
                .accessibilityLabel(strings.bi("同步外观与壁纸", "Sync Appearance & Wallpaper"))
                .accessibilityIdentifier("settings_cloud_sync_appearance_toggle")
            }
        }
    }

    private var statusSummaryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let lastAt = coordinator.settings.lastSyncAtMs {
                let timeLabel = formatTimestamp(lastAt)
                Text(
                    verbatim: strings.bi(
                        "最近同步：\(timeLabel)",
                        "Last synced: \(timeLabel)"
                    )
                )
                .hoyiTypography(.auxiliary, weightOverride: 550)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
            } else {
                Text(strings.bi("尚未执行过云端同步", "Not synced yet"))
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.muted)
            }

            if let summary = coordinator.settings.lastSummary {
                let curveTotal = summary.curvesMerged + summary.sequencesMerged
                let statsLine = strings.bi(
                    "杯数 +\(summary.shotsUploaded)/↓\(summary.shotsDownloaded) · 曲线 \(curveTotal) · 日志 \(summary.journalMerged) · 豆账本 \(summary.beanEventsMerged) · AI 报告 \(summary.aiReportsMerged) · AI 会话 \(summary.aiSessionsMerged) · 对端设备 \(summary.peerDeviceCount)",
                    "Shots +\(summary.shotsUploaded)/↓\(summary.shotsDownloaded) · Curves \(curveTotal) · Journal \(summary.journalMerged) · Beans \(summary.beanEventsMerged) · Reports \(summary.aiReportsMerged) · AI \(summary.aiSessionsMerged) · Peers \(summary.peerDeviceCount)"
                )
                Text(verbatim: statsLine)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)

                if summary.pendingCloudDownloads > 0 {
                    let pendingText = strings.bi(
                        "有 \(summary.pendingCloudDownloads) 个 iCloud 远端文件仍在按需下载中，稍后将自动补齐。",
                        "\(summary.pendingCloudDownloads) iCloud file(s) still downloading on demand and will merge on the next pass."
                    )
                    Text(verbatim: pendingText)
                        .hoyiTypography(.caption, weightOverride: 500)
                        .foregroundStyle(theme.preheatAmber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if isSyncBlockedByDevice && !isMockMode {
                Text(
                    strings.bi(
                        "冲煮或操作进行中，同步已暂停，完成后自动恢复。",
                        "Sync is paused while brewing or updating settings."
                    )
                )
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.preheatAmber)
                .fixedSize(horizontal: false, vertical: true)
            } else if coordinator.settings.lastOutcome == .failed,
                      let errorText = coordinator.settings.lastError,
                      !errorText.isEmpty {
                Text(verbatim: strings.bi("上次同步失败：\(errorText)", "Last sync failed: \(errorText)"))
                    .hoyiTypography(.caption, weightOverride: 500)
                    .foregroundStyle(theme.preheatAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }

    private var syncActionButton: some View {
        let disabled = isMockMode
            || !coordinator.hasAuthorizedFolder
            || coordinator.isSyncing
            || isSyncBlockedByDevice
        return Button {
            hapticTick &+= 1
            syncNotice = nil
            folderPickerError = nil
            Task {
                let result = await store.runCloudDriveSyncNow()
                switch result {
                case .succeeded(let summary):
                    syncNotice = strings.bi(
                        "同步完成（上传 \(summary.shotsUploaded) 杯，拉取 \(summary.shotsDownloaded) 杯）",
                        "Sync complete (uploaded \(summary.shotsUploaded), downloaded \(summary.shotsDownloaded) shots)"
                    )
                case .pausedMock:
                    syncNotice = strings.bi("模拟沙盒下已暂停同步", "Sync paused in Demo Sandbox")
                case .pausedBrewing:
                    syncNotice = strings.bi("萃取进行中，已延后同步", "Deferred while extraction is active")
                case .permissionLost, .failed, .skippedBusy, .skippedDisabled, .skippedNoFolder:
                    break
                }
            }
        } label: {
            HStack(spacing: 8) {
                if coordinator.isSyncing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(
                    coordinator.isSyncing
                        ? strings.bi("正在同步…", "Syncing…")
                        : strings.bi("立即同步", "Sync Now")
                )
                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
            }
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
        .disabled(disabled)
        .accessibilityIdentifier("settings_cloud_sync_now_button")
    }

    private func inlineBanner(text: String, warning: Bool) -> some View {
        Text(verbatim: text)
            .hoyiTypography(.caption, weightOverride: 500)
            .foregroundStyle(warning ? theme.preheatAmber : theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(warning ? .semanticWarning : .innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }

    private func formatTimestamp(_ epochMs: Int64) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: store.language.rawValue)
        return formatter.string(from: Date(timeIntervalSince1970: Double(epochMs) / 1_000.0))
    }
}
