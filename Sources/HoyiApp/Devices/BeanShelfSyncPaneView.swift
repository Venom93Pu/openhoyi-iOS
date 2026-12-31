import HoyiData
import HoyiNetwork
import HoyiPresentation
import SwiftUI

/// BeanShelf LAN bidirectional sync management pane (`_openhoyi-sync._tcp`).
///
/// Flat SwiftUI structure (all top-level non-generic subviews ending with `.hoyiTypeBoundary()`,
/// bounded `VStack` short lists, `>= 48×48pt` hit targets, zero internal enum copy, zero safety Toasts).
struct BeanShelfSyncPaneView: View {
    @Bindable var store: AppShellStore
    let coordinator: AppLanCoordinator
    var photoWallpaper: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var aliasDraft: String = ""
    @State private var didSeedAliasDraft: Bool = false
    @State private var aliasSavedFeedback: Bool = false
    @State private var copiedAddressFeedback: Bool = false
    @State private var pendingUnpairPeer: BeanShelfPairedPeerInfo? = nil
    @State private var hapticTick: Int = 0

    private var effectivePort: UInt16 {
        coordinator.beanShelfBoundPort ?? coordinator.wireIdentity.beanShelfDefaultPort
    }

    private var displayAddressText: String {
        "\(coordinator.effectiveHost):\(effectivePort)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if store.isShotActiveOrUnsettled {
                    BeanShelfExtractionLockBanner(photoWallpaper: photoWallpaper)
                }

                BeanShelfHeroHeaderView(
                    coordinator: coordinator,
                    effectivePort: effectivePort,
                    photoWallpaper: photoWallpaper,
                    onToggleEnabled: { enabled in
                        hapticTick &+= 1
                        Task { await coordinator.setBeanShelfEnabled(enabled) }
                    }
                )

                if coordinator.beanShelfState == .localNetworkPermissionDenied {
                    LanLocalNetworkPermissionDeniedCard(
                        serviceTitle: strings.bi("BeanShelf 豆仓同步", "BeanShelf Sync"),
                        photoWallpaper: photoWallpaper,
                        onRetry: {
                            hapticTick &+= 1
                            Task { await coordinator.setBeanShelfEnabled(true) }
                        }
                    )
                }

                if case .failed = coordinator.beanShelfState {
                    BeanShelfServiceFaultCard(
                        photoWallpaper: photoWallpaper,
                        onRetry: {
                            hapticTick &+= 1
                            Task { await coordinator.setBeanShelfEnabled(true) }
                        }
                    )
                } else if let errorMsg = coordinator.lastErrorMessage, !errorMsg.isEmpty {
                    BeanShelfInlineErrorCard(
                        message: errorMsg,
                        photoWallpaper: photoWallpaper,
                        onDismiss: { coordinator.clearErrorBanner() }
                    )
                }

                if !coordinator.pendingBeanShelfPairs.isEmpty {
                    BeanShelfPendingPairsSectionView(
                        requests: coordinator.pendingBeanShelfPairs,
                        photoWallpaper: photoWallpaper,
                        onReject: { id in
                            hapticTick &+= 1
                            Task { await coordinator.rejectBeanShelfPairing(pairSessionId: id) }
                        },
                        onApprove: { id in
                            hapticTick &+= 1
                            Task { await coordinator.approveBeanShelfPairing(pairSessionId: id) }
                        }
                    )
                }

                if coordinator.beanShelfEnabled {
                    BeanShelfPairingCardView(
                        pinInfo: coordinator.beanShelfPin,
                        qrURI: coordinator.beanShelfQrURI,
                        photoWallpaper: photoWallpaper,
                        onRotatePin: {
                            hapticTick &+= 1
                            Task { await coordinator.rotateBeanShelfPin() }
                        }
                    )
                }

                BeanShelfNetworkIdentityCardView(
                    coordinator: coordinator,
                    displayAddressText: displayAddressText,
                    aliasDraft: $aliasDraft,
                    aliasSavedFeedback: aliasSavedFeedback,
                    copiedAddressFeedback: copiedAddressFeedback,
                    photoWallpaper: photoWallpaper,
                    onSaveAlias: {
                        hapticTick &+= 1
                        aliasSavedFeedback = false
                        let draft = aliasDraft
                        Task {
                            await coordinator.setDisplayAlias(draft)
                            aliasDraft = coordinator.displayAlias ?? ""
                            aliasSavedFeedback = true
                        }
                    },
                    onCopyAddress: {
                        hapticTick &+= 1
                        LanUiFormatters.copyToPasteboard(displayAddressText)
                        copiedAddressFeedback = true
                    },
                    onRefreshNetwork: {
                        hapticTick &+= 1
                        copiedAddressFeedback = false
                        Task { await coordinator.refreshNetworkAddress() }
                    }
                )

                BeanShelfPairedPeersSectionView(
                    peers: coordinator.pairedBeanShelfPeers,
                    photoWallpaper: photoWallpaper,
                    onRequestUnpair: { peer in
                        hapticTick &+= 1
                        pendingUnpairPeer = peer
                    }
                )

                if !coordinator.beanShelfRecentLogs.isEmpty {
                    BeanShelfRecentLogsSectionView(
                        logs: Array(coordinator.beanShelfRecentLogs.suffix(5).reversed()),
                        photoWallpaper: photoWallpaper
                    )
                }
            }
            .hoyiReadableContentWidth(enabled: true)
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if !didSeedAliasDraft {
                aliasDraft = coordinator.displayAlias ?? ""
                didSeedAliasDraft = true
            }
        }
        .onChange(of: coordinator.displayAlias) { _, newValue in
            aliasDraft = newValue ?? ""
        }
        .task(id: coordinator.beanShelfState) {
            if coordinator.beanShelfState.isRunning && coordinator.beanShelfPin == nil {
                await coordinator.ensureBeanShelfPin()
            }
        }
        .alert(
            strings.bi("确认解除配对？", "Unpair BeanShelf Device?"),
            isPresented: Binding(
                get: { pendingUnpairPeer != nil },
                set: { presented in if !presented { pendingUnpairPeer = nil } }
            ),
            presenting: pendingUnpairPeer
        ) { peer in
            Button(strings.bi("取消", "Cancel"), role: .cancel) {
                pendingUnpairPeer = nil
            }
            Button(strings.bi("确认解绑", "Unpair"), role: .destructive) {
                let id = peer.clientId
                pendingUnpairPeer = nil
                Task { await coordinator.revokeBeanShelfPeer(peerId: id) }
            }
        } message: { peer in
            Text(strings.bi(
                "解绑「\(peer.clientDeviceName)」后，该设备将无法继续同步豆仓与出杯记录，如需恢复请重新扫码或输入配对码。",
                "Unpairing \"\(peer.clientDeviceName)\" revokes its sync token immediately. Pair again via QR or PIN to reconnect."
            ))
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }
}

// MARK: - BeanShelf Subviews

private struct BeanShelfExtractionLockBanner: View {
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.preheatAmber)
                .padding(.top, 2)
            Text(strings.bi(
                "当前正在萃取或结算中：蓝牙控制已锁定，局域网同步状态仍可正常查看。",
                "Extraction in progress: Bluetooth control is locked, while LAN sync status remains readable."
            ))
            .hoyiTypography(.caption, weightOverride: 500)
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

private struct BeanShelfHeroHeaderView: View {
    let coordinator: AppLanCoordinator
    let effectivePort: UInt16
    let photoWallpaper: Bool
    let onToggleEnabled: (Bool) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Frameless Hero Header
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(LanUiFormatters.statusDotColor(for: coordinator.beanShelfState, theme: theme))
                    .frame(width: 10, height: 10)

                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.bi("BeanShelf 豆仓局域网同步", "BeanShelf LAN Sync"))
                        .hoyiTypography(.section, weightOverride: 700)
                        .foregroundStyle(theme.ink)

                    HStack(spacing: 8) {
                        Text(LanUiFormatters.statusLabel(for: coordinator.beanShelfState, strings: strings))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(LanUiFormatters.statusDotColor(for: coordinator.beanShelfState, theme: theme))
                        Text(verbatim: ":\(effectivePort)")
                            .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                            .foregroundStyle(theme.muted)
                    }
                }

                Spacer(minLength: 8)

                if coordinator.isMockMode {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(theme.preheatAmber)
                            .frame(width: 6, height: 6)
                        Text(verbatim: "\(strings.bi("模拟", "Demo")) · :\(effectivePort)")
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule(style: .continuous).fill(theme.warningSurface))
                    .overlay(Capsule(style: .continuous).strokeBorder(theme.warningBorder, lineWidth: 0.75))
                }
            }

            // Prominent Foreground-Only + Bonjour Capsule
            HStack(spacing: 6) {
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.preheatAmber)
                Text(strings.bi(
                    "仅前台常亮活跃 · Bonjour _openhoyi-sync._tcp",
                    "Foreground & Screen-Awake Only · Bonjour _openhoyi-sync._tcp"
                ))
                .hoyiTypography(.caption, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule(style: .continuous).fill(theme.selected))

            // Primary Enable Switch Card
            HoyiGroupedSection(photoWallpaper: photoWallpaper, spacing: 8) {
                Toggle(
                    isOn: Binding(
                        get: { coordinator.beanShelfEnabled },
                        set: { onToggleEnabled($0) }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings.bi("开启 BeanShelf 局域网同步", "Enable BeanShelf LAN Sync"))
                            .hoyiTypography(.action, weightOverride: 550)
                            .foregroundStyle(theme.ink)
                        Text(strings.bi(
                            "前台保持屏幕常亮，切入后台时自动暂停，回到前台恢复。",
                            "Keeps screen awake while open; pauses in background and resumes automatically."
                        ))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(theme.switchOn)
                .disabled(coordinator.isBackupRestoreSuspended)
                .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                .accessibilityIdentifier("beanshelf_enable_toggle")

                if coordinator.beanShelfLastSyncAtMs > 0 {
                    HoyiHairlineDivider()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings.bi(
                            "最近同步：\(LanUiFormatters.formatEpochTime(coordinator.beanShelfLastSyncAtMs, zh: true))",
                            "Last sync: \(LanUiFormatters.formatEpochTime(coordinator.beanShelfLastSyncAtMs, zh: false))"
                        ))
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .monospacedDigit()
                        if !coordinator.beanShelfLastSyncSummary.isEmpty {
                            Text(coordinator.beanShelfLastSyncSummary)
                                .hoyiTypography(.caption)
                                .foregroundStyle(theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .hoyiTypeBoundary()
    }
}

private struct BeanShelfServiceFaultCard: View {
    let photoWallpaper: Bool
    let onRetry: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(theme.preheatAmber)
                    .padding(.top, 2)
                Text(strings.bi(
                    "BeanShelf 局域网端口未能启动，请检查 Wi-Fi 或本地网络设置后重试。",
                    "BeanShelf LAN server could not start. Check Wi-Fi and Local Network settings, then retry."
                ))
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: onRetry) {
                Text(strings.bi("重新启动服务", "Restart Service"))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

private struct BeanShelfInlineErrorCard: View {
    let message: String
    let photoWallpaper: Bool
    let onDismiss: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(theme.alarm)
                .padding(.top, 2)
            Text(message)
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(theme.muted)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiChrome)
            .accessibilityLabel(strings.bi("关闭提示", "Dismiss"))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

private struct BeanShelfPendingPairsSectionView: View {
    let requests: [BeanShelfPendingPairRequest]
    let photoWallpaper: Bool
    let onReject: (String) -> Void
    let onApprove: (String) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("待确认的配对请求（\(requests.count)）", "Pending Pairing Requests (\(requests.count))"),
            photoWallpaper: photoWallpaper,
            spacing: 12
        ) {
            VStack(spacing: 12) {
                ForEach(requests, id: \.pairSessionId) { req in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "iphone.radiowaves.left.and.right")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(theme.preheatAmber)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(req.clientDeviceName.isEmpty ? req.clientId : req.clientDeviceName)
                                    .hoyiTypography(.action, weightOverride: 700)
                                    .foregroundStyle(theme.ink)
                                Text(strings.bi(
                                    "请求配对同步豆仓与出杯记录 · 核对码 \(LanUiFormatters.formatPin6(req.confirmationPin))",
                                    "Requests bean & shot sync pairing · Code \(LanUiFormatters.formatPin6(req.confirmationPin))"
                                ))
                                .hoyiTypography(.caption)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }

                        HStack(spacing: 10) {
                            Button {
                                onReject(req.pairSessionId)
                            } label: {
                                Text(strings.bi("拒绝", "Reject"))
                                    .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                                    .frame(maxWidth: .infinity)
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))

                            Button {
                                onApprove(req.pairSessionId)
                            } label: {
                                Text(strings.bi("批准配对", "Approve Pairing"))
                                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                    .frame(maxWidth: .infinity)
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                }
            }
        }
        .hoyiTypeBoundary()
    }
}

private struct BeanShelfPairingCardView: View {
    let pinInfo: BeanShelfActivePinInfo?
    let qrURI: String?
    let photoWallpaper: Bool
    let onRotatePin: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("扫码或输入 6 位配对码", "Scan QR or Enter 6-Digit PIN"),
            footer: strings.bi(
                "配对码每 60 秒过期；连续输错 5 次将按设备与 IP 自动锁定 5 分钟。二维码采用固定白底静区，深色模式下亦可清晰扫码。",
                "PIN expires after 60s; 5 failed attempts lock pairing by client and IP for 5 min. QR uses a fixed white quiet zone for reliable scanning in dark mode."
            ),
            photoWallpaper: photoWallpaper
        ) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(strings.bi("一次性 6 位配对码", "One-Time 6-Digit PIN"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)

                    Text(pinInfo.map { LanUiFormatters.formatPin6($0.pin) } ?? "--- ---")
                        .hoyiNumericReadout(.title, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .accessibilityIdentifier("beanshelf_pin_code")

                    BeanShelfPinCountdownLabel(pinInfo: pinInfo)

                    Button(action: onRotatePin) {
                        Label(strings.bi("刷新配对码", "Refresh PIN"), systemImage: "arrow.clockwise")
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("beanshelf_rotate_pin_button")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                LanQrCodeView(
                    payload: qrURI ?? "",
                    size: 124,
                    accessibilityId: "beanshelf_qr_card",
                    accessibilityLabelText: strings.bi("BeanShelf 局域网配对二维码", "BeanShelf LAN Pairing QR Code")
                )
            }
        }
        .hoyiTypeBoundary()
    }
}

private struct BeanShelfPinCountdownLabel: View {
    let pinInfo: BeanShelfActivePinInfo?

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        if let pinInfo {
            if HoyiMotion.isDisabledForUITests {
                let sec = LanUiFormatters.remainingSeconds(until: pinInfo.expiresAtMs)
                countdownText(sec)
            } else {
                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                    let sec = LanUiFormatters.remainingSeconds(until: pinInfo.expiresAtMs, now: context.date)
                    countdownText(sec)
                }
            }
        } else {
            Text(strings.bi("点击刷新生成配对码", "Tap Refresh to generate a PIN"))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
        }
    }

    private func countdownText(_ sec: Int) -> some View {
        Text(
            sec > 0
                ? strings.bi("有效期剩余 \(sec) 秒", "Valid for \(sec)s")
                : strings.bi("配对码已过期，请点击刷新", "PIN expired — tap Refresh")
        )
        .hoyiTypography(.caption, weightOverride: 550)
        .foregroundStyle(sec > 10 ? theme.muted : theme.preheatAmber)
        .monospacedDigit()
    }
}

private struct BeanShelfNetworkIdentityCardView: View {
    let coordinator: AppLanCoordinator
    let displayAddressText: String
    @Binding var aliasDraft: String
    let aliasSavedFeedback: Bool
    let copiedAddressFeedback: Bool
    let photoWallpaper: Bool
    let onSaveAlias: () -> Void
    let onCopyAddress: () -> Void
    let onRefreshNetwork: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("本机局域网地址与展示名", "LAN Address & Local Display Name"),
            footer: strings.bi(
                "局域网展示名仅保存于本机（不随跨设备备份导出），Bonjour 广播时自动截断至 ≤32 字节 UTF-8。",
                "Local display name stays on this device (excluded from cross-device backups) and truncates safely to <=32 UTF-8 bytes in Bonjour TXT."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 12
        ) {
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.bi("局域网展示名", "LAN Display Name"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)

                HStack(spacing: 8) {
                    TextField(
                        coordinator.wireIdentity.deviceClass.defaultDisplayName,
                        text: $aliasDraft
                    )
                    .textFieldStyle(.plain)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .submitLabel(.done)
                    .onSubmit(onSaveAlias)
                    .padding(.horizontal, 12)
                    .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                    .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                    .accessibilityIdentifier("beanshelf_alias_field")

                    Button(action: onSaveAlias) {
                        Text(aliasSavedFeedback ? strings.bi("已保存", "Saved") : strings.bi("保存", "Save"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("beanshelf_alias_save_button")
                }

                Text(strings.bi(
                    "当前广播展示名：\(coordinator.wireIdentity.bonjourDisplayName)",
                    "Active Bonjour name: \(coordinator.wireIdentity.bonjourDisplayName)"
                ))
                .hoyiTypography(.navBottomLabel, weightOverride: 400)
                .foregroundStyle(theme.muted)
            }

            HoyiHairlineDivider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings.bi("当前局域网地址", "Current LAN Address"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                        Text(displayAddressText)
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                            .foregroundStyle(theme.ink)
                            .textSelection(.enabled)
                    }
                    Spacer(minLength: 4)
                    if coordinator.lanIPv4 == nil {
                        Text(strings.bi("仅环回", "Loopback"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.preheatAmber)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule(style: .continuous).fill(theme.warningSurface))
                    }
                }

                HStack(spacing: 8) {
                    Button(action: onCopyAddress) {
                        Label(
                            copiedAddressFeedback
                                ? strings.bi("已复制地址", "Address Copied")
                                : strings.bi("复制地址", "Copy Address"),
                            systemImage: copiedAddressFeedback ? "checkmark.circle.fill" : "doc.on.doc"
                        )
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))

                    Button(action: onRefreshNetwork) {
                        Label(strings.bi("刷新网络地址", "Refresh IP"), systemImage: "arrow.triangle.2.circlepath")
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                }
            }
        }
        .hoyiTypeBoundary()
    }
}

private struct BeanShelfPairedPeersSectionView: View {
    let peers: [BeanShelfPairedPeerInfo]
    let photoWallpaper: Bool
    let onRequestUnpair: (BeanShelfPairedPeerInfo) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("已配对的 BeanShelf 设备（\(peers.count)）", "Paired BeanShelf Devices (\(peers.count))"),
            footer: strings.bi(
                "配对签名密钥仅保存于本机钥匙串（Mock 模式存于内存），不进入跨设备备份；同步链接关系随备份无损保留。",
                "HMAC signing tokens stay in device-only Keychain (in-memory in Mock) and never enter backups; sync links round-trip cleanly in backups."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            if peers.isEmpty {
                Text(strings.bi(
                    "尚未配对 BeanShelf 设备。开启服务后，在同局域网内的 BeanShelf App 中扫码或输入 6 位配对码即可完成双向绑定。",
                    "No paired BeanShelf devices yet. Turn on sync, then scan the QR code or enter the 6-digit PIN from BeanShelf on the same Wi-Fi."
                ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 10) {
                    ForEach(peers, id: \.clientId) { peer in
                        HStack(alignment: .center, spacing: 10) {
                            Image(systemName: "iphone")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(theme.primary)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(peer.clientDeviceName)
                                    .hoyiTypography(.auxiliary, weightOverride: 700)
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(1)

                                if !peer.lastSyncSummary.isEmpty {
                                    Text(peer.lastSyncSummary)
                                        .hoyiTypography(.caption)
                                        .foregroundStyle(theme.muted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Text(
                                    peer.lastSyncMs > 0
                                        ? strings.bi(
                                            "最近同步 \(LanUiFormatters.formatEpochTime(peer.lastSyncMs, zh: true))",
                                            "Last sync \(LanUiFormatters.formatEpochTime(peer.lastSyncMs, zh: false))"
                                        )
                                        : strings.bi(
                                            "配对于 \(LanUiFormatters.formatEpochTime(peer.pairedAtMs, zh: true))",
                                            "Paired \(LanUiFormatters.formatEpochTime(peer.pairedAtMs, zh: false))"
                                        )
                                )
                                .hoyiTypography(.navBottomLabel, weightOverride: 400, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                            }

                            Spacer(minLength: 4)

                            Button {
                                onRequestUnpair(peer)
                            } label: {
                                Text(strings.bi("解绑", "Unpair"))
                                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                    .padding(.horizontal, 12)
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                        }
                        .padding(10)
                        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
                    }
                }
            }
        }
        .hoyiTypeBoundary()
    }
}

private struct BeanShelfRecentLogsSectionView: View {
    let logs: [BeanShelfSyncLogEntry]
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("最近同步动态", "Recent Sync Activity"),
            photoWallpaper: photoWallpaper,
            spacing: 6
        ) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(logs, id: \.id) { log in
                    HStack(alignment: .top, spacing: 8) {
                        Text(LanUiFormatters.formatEpochTime(log.timestampMs, zh: strings.language == .chinese))
                            .hoyiTypography(.navBottomLabel, weightOverride: 400, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                        Text(log.message)
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .hoyiTypeBoundary()
    }
}
