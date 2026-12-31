import HoyiData
import HoyiNetwork
import HoyiPresentation
import SwiftUI

/// LAN Full Cross-Device Incremental Sync card rendered in `AppSettingsM1View` directly above
/// iCloud Drive Sync. Works seamlessly across iPad and iPhone over local Wi-Fi without requiring
/// iCloud entitlements or the system folder picker (ideal for personal/third-party re-signing).
///
/// Layout & stack safety invariants:
/// - Shallow SwiftUI hierarchy with `.hoyiTypeBoundary()` at every section & subview boundary.
/// - All tappable controls >= 48x48pt (`hoyiTouchTarget`).
/// - All IPs, ports, PINs, and counters use `Text(verbatim:)`.
/// - Zero `LazyVGrid`; Studio & Classic theme tokens + photo wallpaper translucency supported.
struct LanFullSyncSettingsSection: View {
    @Bindable var store: AppShellStore
    var photoWallpaper: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var showHostQrCode: Bool = false
    @State private var copiedAddress: Bool = false
    @State private var syncNotice: String? = nil
    @State private var confirmUnpair: Bool = false
    @State private var hapticTick: Int = 0

    private var syncCoordinator: LanFullSyncCoordinator {
        store.lanFullSyncCoordinator
    }

    private var lanHost: AppLanCoordinator? {
        store.lanCoordinator
    }

    private var isMockMode: Bool {
        store.runtimeMode == .mock
    }

    private var isSyncBlockedByDevice: Bool {
        store.isDeviceBusyForCloudDriveSync
    }

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("局域网全量同步", "LAN Full Sync"),
            footer: strings.bi(
                "在同一 Wi-Fi 下直接同步两台 OpenHOYI 的历史萃取、曲线、日志、豆仓、AI 分析报告与脱敏会话。不依赖 iCloud 目录权限，密码与 API 密钥不会同步。",
                "Syncs shots, curves, journal, beans, AI reports, and sanitized chats directly over local Wi-Fi. Needs no iCloud folder permissions; passwords and API keys stay local."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 12,
            titleAccessibilityIdentifier: "settings_lan_full_sync_section"
        ) {
            if isMockMode {
                HoyiInlineFooterNote(
                    text: strings.bi(
                        "当前为模拟沙盒，局域网全量同步已暂停，不会读写正式数据。",
                        "Demo Sandbox active: LAN full sync is paused and won't touch live data."
                    ),
                    warning: true
                )
            }

            if let host = lanHost {
                LanFullSyncHostControlBlock(
                    host: host,
                    isMockMode: isMockMode,
                    photoWallpaper: photoWallpaper,
                    showQrCode: $showHostQrCode,
                    copiedAddress: $copiedAddress,
                    onHaptic: { hapticTick &+= 1 }
                )
            }

            HoyiHairlineDivider(insetLeading: 36)

            LanFullSyncClientControlBlock(
                store: store,
                coordinator: syncCoordinator,
                isMockMode: isMockMode,
                isBlocked: isSyncBlockedByDevice,
                photoWallpaper: photoWallpaper,
                syncNotice: $syncNotice,
                onRequestUnpair: {
                    hapticTick &+= 1
                    confirmUnpair = true
                },
                onHaptic: { hapticTick &+= 1 }
            )
        }
        .alert(
            strings.bi("解除主机配对？", "Unpair Sync Host?"),
            isPresented: $confirmUnpair
        ) {
            Button(strings.bi("取消", "Cancel"), role: .cancel) {}
            Button(strings.bi("解除配对", "Unpair"), role: .destructive) {
                store.unpairLanFullSyncHost()
                syncNotice = nil
            }
        } message: {
            Text(strings.bi(
                "解除后本机将停止向该主机自动同步，已有本地数据不会被删除；随时可重新配对。",
                "Automatic sync with this host will stop while keeping all local data intact. You can pair again anytime."
            ))
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }
}

// MARK: - Host Subview (Usually iPad)

private struct LanFullSyncHostControlBlock: View {
    let host: AppLanCoordinator
    let isMockMode: Bool
    let photoWallpaper: Bool
    @Binding var showQrCode: Bool
    @Binding var copiedAddress: Bool
    let onHaptic: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var effectivePort: UInt16 {
        host.beanShelfBoundPort ?? host.wireIdentity.beanShelfDefaultPort
    }

    private var addressText: String {
        "\(host.effectiveHost):\(effectivePort)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HoyiGroupedRow(
                title: strings.bi("作为同步主机（推荐 iPad）", "Act as Sync Host (Recommended on iPad)"),
                subtitle: host.beanShelfState.isRunning
                    ? strings.bi("前台运行中 · 另一台设备可扫码或自动发现", "Active in foreground · Discoverable on local Wi-Fi")
                    : strings.bi("开启后允许同一 Wi-Fi 下的 iPhone / iPad 连接同步", "Allow nearby iPhone or iPad on the same Wi-Fi to sync"),
                systemImage: "wifi.router"
            ) {
                Toggle("", isOn: Binding(
                    get: { host.beanShelfEnabled },
                    set: { enabled in
                        onHaptic()
                        Task { await host.setBeanShelfEnabled(enabled) }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(isMockMode || host.isBackupRestoreSuspended)
                .accessibilityLabel(strings.bi("作为同步主机", "Act as Sync Host"))
                .accessibilityIdentifier("settings_lan_full_sync_host_toggle")
            }

            if !isMockMode && host.beanShelfEnabled {
                if host.beanShelfState == .localNetworkPermissionDenied {
                    HoyiInlineFooterNote(
                        text: strings.bi(
                            "未获得本地网络权限：请前往系统「设置 → 隐私与安全性 → 本地网络」开启 OpenHOYI 后重试。",
                            "Local Network permission is off. Enable OpenHOYI in iOS Settings -> Privacy & Security -> Local Network."
                        ),
                        warning: true
                    )
                } else if host.beanShelfState.isRunning {
                    hostRunningSummary
                }

                if !host.pendingBeanShelfPairs.isEmpty {
                    pendingApprovalsList
                }
            }
        }
        .hoyiTypeBoundary()
    }

    private var hostRunningSummary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.bi("主机地址", "Host Address"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Text(verbatim: addressText)
                        .hoyiNumericReadout(.auxiliary, weightOverride: 700, rounded: false)
                        .foregroundStyle(theme.ink)
                        .accessibilityIdentifier("settings_lan_full_sync_host_address")
                }

                Spacer(minLength: 8)

                Button {
                    onHaptic()
                    LanUiFormatters.copyToPasteboard(addressText)
                    copiedAddress = true
                } label: {
                    Text(copiedAddress ? strings.bi("已复制", "Copied") : strings.bi("复制", "Copy"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            }

            HoyiHairlineDivider()

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.bi("6 位配对码", "6-Digit PIN"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Text(verbatim: host.beanShelfPin.map { LanUiFormatters.formatPin6($0.pin) } ?? "--- ---")
                        .hoyiNumericReadout(.section, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .accessibilityIdentifier("settings_lan_full_sync_host_pin")
                }

                Spacer(minLength: 8)

                Button {
                    onHaptic()
                    Task { await host.rotateBeanShelfPin() }
                } label: {
                    Text(strings.bi("刷新码", "Refresh"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("settings_lan_full_sync_rotate_pin_button")

                Button {
                    onHaptic()
                    showQrCode.toggle()
                    if showQrCode && host.beanShelfPin == nil {
                        Task { await host.ensureBeanShelfPin() }
                    }
                } label: {
                    Text(showQrCode ? strings.bi("收起码", "Hide QR") : strings.bi("二维码", "QR Code"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("settings_lan_full_sync_qr_toggle_button")
            }

            if showQrCode {
                HStack(spacing: 12) {
                    LanQrCodeView(
                        payload: host.beanShelfQrURI ?? "",
                        size: 124,
                        accessibilityId: "settings_lan_full_sync_host_qr",
                        accessibilityLabelText: strings.bi("局域网同步配对二维码", "LAN Sync Pairing QR Code")
                    )
                    Text(strings.bi(
                        "用另一台设备的系统相机直接扫码，或在对方「局域网全量同步」中自动发现本机并输入配对码。",
                        "Scan directly with the other device's Camera app, or pick this host automatically in LAN Full Sync."
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }

            if !host.pairedBeanShelfPeers.isEmpty {
                let countText = strings.bi(
                    "已配对 \(host.pairedBeanShelfPeers.count) 台设备",
                    "\(host.pairedBeanShelfPeers.count) paired device(s)"
                )
                Text(verbatim: countText)
                    .hoyiTypography(.caption, weightOverride: 550)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }

    private var pendingApprovalsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(host.pendingBeanShelfPairs, id: \.pairSessionId) { req in
                VStack(alignment: .leading, spacing: 8) {
                    Text(strings.bi(
                        "「\(req.clientDeviceName.isEmpty ? req.clientId : req.clientDeviceName)」请求配对同步",
                        "\"\(req.clientDeviceName.isEmpty ? req.clientId : req.clientDeviceName)\" wants to pair for sync"
                    ))
                    .hoyiTypography(.caption, weightOverride: 700)
                    .foregroundStyle(theme.ink)

                    HStack(spacing: 8) {
                        Button {
                            onHaptic()
                            Task { await host.rejectBeanShelfPairing(pairSessionId: req.pairSessionId) }
                        } label: {
                            Text(strings.bi("拒绝", "Reject"))
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))

                        Button {
                            onHaptic()
                            Task { await host.approveBeanShelfPairing(pairSessionId: req.pairSessionId) }
                        } label: {
                            Text(strings.bi("批准配对", "Approve"))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
            }
        }
    }
}

// MARK: - Client Subview (Usually iPhone)

private struct LanFullSyncClientControlBlock: View {
    @Bindable var store: AppShellStore
    let coordinator: LanFullSyncCoordinator
    let isMockMode: Bool
    let isBlocked: Bool
    let photoWallpaper: Bool
    @Binding var syncNotice: String?
    let onRequestUnpair: () -> Void
    let onHaptic: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let paired = coordinator.pairedHost {
                pairedHostBlock(paired)
            } else {
                unpairedPromptBlock
            }

            if let syncNotice {
                HoyiInlineFooterNote(text: syncNotice)
            }
        }
        .hoyiTypeBoundary()
    }

    private var unpairedPromptBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HoyiGroupedRow(
                title: strings.bi("连接到同步主机（推荐 iPhone）", "Connect to Sync Host (Recommended on iPhone)"),
                subtitle: strings.bi("尚未配对主机，点击下方即可自动发现并连接", "Not paired yet — tap below to discover nearby hosts"),
                systemImage: "ipad.and.iphone"
            ) {
                EmptyView()
            }

            Button {
                onHaptic()
                store.presentLanFullSyncPairing()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "link.badge.plus")
                        .font(.system(size: 14, weight: .semibold))
                    Text(strings.bi("连接局域网主机", "Connect to LAN Host"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            .disabled(isMockMode || isBlocked)
            .accessibilityIdentifier("settings_lan_full_sync_pair_button")
        }
    }

    private func pairedHostBlock(_ paired: LanFullSyncPairedHost) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HoyiGroupedRow(
                title: strings.bi("已配对主机：\(paired.displayTitle)", "Paired Host: \(paired.displayTitle)"),
                subtitle: paired.endpointDisplay,
                systemImage: "ipad.and.iphone"
            ) {
                HStack(spacing: 6) {
                    Button {
                        onHaptic()
                        store.presentLanFullSyncPairing()
                    } label: {
                        Text(strings.bi("重配", "Re-pair"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .disabled(isMockMode || coordinator.isSyncing)

                    Button {
                        onRequestUnpair()
                    } label: {
                        Text(strings.bi("解绑", "Unpair"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .disabled(coordinator.isSyncing)
                    .accessibilityIdentifier("settings_lan_full_sync_unpair_button")
                }
            }

            HoyiGroupedRow(
                title: strings.bi("自动同步", "Auto Sync"),
                subtitle: strings.bi("打开应用、出杯结束或修改数据后自动与主机合并", "Merges on launch, after shots, and on local edits"),
                systemImage: "arrow.triangle.2.circlepath.circle"
            ) {
                Toggle("", isOn: Binding(
                    get: { coordinator.settings.autoSyncEnabled },
                    set: { enabled in
                        onHaptic()
                        store.setLanFullSyncAutoEnabled(enabled)
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(isMockMode)
                .accessibilityLabel(strings.bi("自动同步", "Auto Sync"))
                .accessibilityIdentifier("settings_lan_full_sync_auto_toggle")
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
                        onHaptic()
                        store.setLanFullSyncAppearanceAndWallpaper(enabled)
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(isMockMode)
                .accessibilityLabel(strings.bi("同步外观与壁纸", "Sync Appearance & Wallpaper"))
                .accessibilityIdentifier("settings_lan_full_sync_appearance_toggle")
            }

            clientStatusCard

            Button {
                onHaptic()
                syncNotice = nil
                Task {
                    let result = await store.runLanFullSyncNow()
                    switch result {
                    case .succeeded(let summary):
                        syncNotice = strings.bi(
                            "同步完成（上传 \(summary.shotsUploaded) 杯，拉取 \(summary.shotsDownloaded) 杯）",
                            "Sync complete (uploaded \(summary.shotsUploaded), downloaded \(summary.shotsDownloaded) shots)"
                        )
                    case .offline:
                        syncNotice = strings.bi(
                            "当前未找到主机，请确认两台设备在同一 Wi-Fi 且主机已打开 OpenHOYI。",
                            "Host unreachable. Ensure both devices share the same Wi-Fi and OpenHOYI is open on the host."
                        )
                    case .pausedMock:
                        syncNotice = strings.bi("模拟沙盒下已暂停同步", "Sync paused in Demo Sandbox")
                    case .pausedBrewing:
                        syncNotice = strings.bi("萃取进行中，已自动延后同步", "Deferred while brewing")
                    case .unauthorized, .failed, .skippedBusy, .skippedDisabled, .skippedUnpaired:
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
                    Text(syncButtonTitle)
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            .disabled(isMockMode || coordinator.isSyncing || isBlocked)
            .accessibilityIdentifier("settings_lan_full_sync_now_button")
        }
    }

    private var syncButtonTitle: String {
        guard coordinator.isSyncing else {
            return strings.bi("立即同步", "Sync Now")
        }
        guard let progress = coordinator.syncProgress else {
            return strings.bi("正在同步…", "Syncing…")
        }
        switch progress.phase {
        case .connecting:
            return strings.bi("正在连接主机…", "Connecting…")
        case .indexing:
            return strings.bi("正在比对清单…", "Comparing…")
        case .downloading:
            return strings.bi(
                "正在拉取 \(progress.completedItems + 1)/\(max(1, progress.totalItems))…",
                "Downloading \(progress.completedItems + 1)/\(max(1, progress.totalItems))…"
            )
        case .uploading:
            return strings.bi(
                "正在上传 \(progress.completedItems + 1)/\(max(1, progress.totalItems))…",
                "Uploading \(progress.completedItems + 1)/\(max(1, progress.totalItems))…"
            )
        case .committing, .mergingLocal:
            return strings.bi("正在合并数据…", "Merging…")
        }
    }

    private var clientStatusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let lastAt = coordinator.settings.lastSyncAtMs {
                let timeLabel = formatTimestamp(lastAt)
                Text(verbatim: strings.bi("最近同步：\(timeLabel)", "Last synced: \(timeLabel)"))
                    .hoyiTypography(.auxiliary, weightOverride: 550)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
            } else {
                Text(strings.bi("已配对，尚未执行首次同步", "Paired — ready for first sync"))
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.muted)
            }

            if let summary = coordinator.settings.lastSummary {
                let local = summary.localSummary
                let curveTotal = local.curvesMerged + local.sequencesMerged
                let statsLine = strings.bi(
                    "杯数 +\(summary.shotsUploaded)/↓\(summary.shotsDownloaded) · 曲线 \(curveTotal) · 日志 \(local.journalMerged) · 豆账本 \(local.beanEventsMerged) · AI 报告 \(local.aiReportsMerged) · AI 会话 \(local.aiSessionsMerged)",
                    "Shots +\(summary.shotsUploaded)/↓\(summary.shotsDownloaded) · Curves \(curveTotal) · Journal \(local.journalMerged) · Beans \(local.beanEventsMerged) · Reports \(local.aiReportsMerged) · AI \(local.aiSessionsMerged)"
                )
                Text(verbatim: statsLine)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isBlocked && !isMockMode {
                Text(strings.bi(
                    "冲煮或操作进行中，同步已暂停，完成后自动恢复。",
                    "Sync is paused while brewing and resumes automatically."
                ))
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.preheatAmber)
                .fixedSize(horizontal: false, vertical: true)
            } else if coordinator.settings.lastOutcome == .offline {
                Text(strings.bi(
                    "主机当前不在同一局域网，回到同一 Wi-Fi 并打开主机后将自动同步。",
                    "Host is currently offline. Sync will resume automatically on the same Wi-Fi."
                ))
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            } else if coordinator.settings.lastOutcome == .unauthorized {
                Text(strings.bi(
                    "配对授权已失效，请点击「重配」重新连接主机。",
                    "Pairing authorization expired. Tap Re-pair to reconnect."
                ))
                .hoyiTypography(.caption, weightOverride: 550)
                .foregroundStyle(theme.alarm)
                .fixedSize(horizontal: false, vertical: true)
            } else if coordinator.settings.lastOutcome == .failed,
                      let err = coordinator.settings.lastError, !err.isEmpty {
                Text(verbatim: strings.bi("上次同步未完成：\(err)", "Last sync failed: \(err)"))
                    .hoyiTypography(.caption, weightOverride: 500)
                    .foregroundStyle(theme.preheatAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }

    private func formatTimestamp(_ epochMs: Int64) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: store.language.rawValue)
        return formatter.string(from: Date(timeIntervalSince1970: Double(epochMs) / 1_000.0))
    }
}
