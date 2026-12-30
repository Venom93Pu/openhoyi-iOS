import HoyiData
import HoyiNetwork
import HoyiPresentation
import SwiftUI

/// Open MCP Streamable HTTP + SSE server management pane (`_openhoyi-mcp._tcp`).
///
/// Flat SwiftUI structure (`hoyiTypeBoundary()` on every section, bounded `VStack` short lists,
/// `>= 48×48pt` hit targets, 7-level color-coded Scope pills with amber warning borders on `control:*`,
/// pinned Proposal Inbox, white-padded QR + 6-digit PIN, manual client & audit log sheets).
struct OpenMcpPaneView: View {
    @Bindable var store: AppShellStore
    let coordinator: AppLanCoordinator
    var photoWallpaper: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var copiedEndpointFeedback: Bool = false
    @State private var showManualClientSheet: Bool = false
    @State private var showAuditLogSheet: Bool = false
    @State private var editingScopesClient: EditingMcpClientTarget? = nil
    @State private var revokingClient: OpenMcpClientStore.ClientRecord? = nil
    @State private var hapticTick: Int = 0

    private var effectivePort: UInt16 {
        coordinator.openMcpBoundPort ?? coordinator.wireIdentity.openMcpDefaultPort
    }

    private var effectiveEndpointURL: String {
        coordinator.openMcpEndpointURL
            ?? "http://\(coordinator.effectiveHost):\(effectivePort)\(OpenMcpProtocol.mcpPath)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if store.isShotActiveOrUnsettled {
                    OpenMcpExtractionLockBanner(photoWallpaper: photoWallpaper)
                }

                OpenMcpHeroHeaderView(
                    coordinator: coordinator,
                    effectivePort: effectivePort,
                    effectiveEndpointURL: effectiveEndpointURL,
                    copiedEndpointFeedback: copiedEndpointFeedback,
                    photoWallpaper: photoWallpaper,
                    onToggleEnabled: { enabled in
                        hapticTick &+= 1
                        Task { await coordinator.setOpenMcpEnabled(enabled) }
                    },
                    onCopyEndpoint: {
                        hapticTick &+= 1
                        LanUiFormatters.copyToPasteboard(effectiveEndpointURL)
                        copiedEndpointFeedback = true
                    },
                    onRefreshNetwork: {
                        hapticTick &+= 1
                        copiedEndpointFeedback = false
                        Task { await coordinator.refreshNetworkAddress() }
                    }
                )

                if coordinator.openMcpState == .localNetworkPermissionDenied {
                    LanLocalNetworkPermissionDeniedCard(
                        serviceTitle: strings.bi("开放 MCP 服务", "Open MCP Server"),
                        photoWallpaper: photoWallpaper,
                        onRetry: {
                            hapticTick &+= 1
                            Task { await coordinator.setOpenMcpEnabled(true) }
                        }
                    )
                }

                if case .failed = coordinator.openMcpState {
                    OpenMcpServiceFaultCard(
                        photoWallpaper: photoWallpaper,
                        onRetry: {
                            hapticTick &+= 1
                            Task { await coordinator.setOpenMcpEnabled(true) }
                        }
                    )
                } else if let errorMsg = coordinator.lastErrorMessage, !errorMsg.isEmpty {
                    OpenMcpInlineErrorCard(
                        message: errorMsg,
                        photoWallpaper: photoWallpaper,
                        onDismiss: { coordinator.clearErrorBanner() }
                    )
                }

                // Pinned pending MCP pairing requests (7-level scope approval, strictly default read-only)
                if !coordinator.pendingMcpPairs.isEmpty {
                    OpenMcpPendingPairsSectionView(
                        requests: coordinator.pendingMcpPairs,
                        photoWallpaper: photoWallpaper,
                        onReject: { id in
                            hapticTick &+= 1
                            Task { await coordinator.rejectOpenMcpPairing(pairSessionId: id) }
                        },
                        onApprove: { id, scopes in
                            hapticTick &+= 1
                            Task { await coordinator.approveOpenMcpPairing(pairSessionId: id, grantedScopes: scopes) }
                        }
                    )
                }

                // Pinned External Proposal Approval Inbox
                OpenMcpProposalInboxView(
                    store: store,
                    coordinator: coordinator,
                    photoWallpaper: photoWallpaper
                )

                // 6-digit PIN + Pure-White QR Pairing Card
                if coordinator.openMcpEnabled {
                    OpenMcpPairingCardView(
                        pinInfo: coordinator.openMcpPin,
                        qrURI: coordinator.openMcpQrURI,
                        photoWallpaper: photoWallpaper,
                        onRotatePin: {
                            hapticTick &+= 1
                            Task { await coordinator.rotateOpenMcpPin() }
                        }
                    )
                }

                // Authorized MCP Clients + Manual Add + Audit Log Entry
                OpenMcpClientsSectionView(
                    clients: coordinator.mcpClients,
                    auditCount: coordinator.auditEntries.count,
                    photoWallpaper: photoWallpaper,
                    onManualAdd: {
                        hapticTick &+= 1
                        showManualClientSheet = true
                    },
                    onOpenAuditLog: {
                        hapticTick &+= 1
                        showAuditLogSheet = true
                    },
                    onEditScopes: { client in
                        hapticTick &+= 1
                        editingScopesClient = EditingMcpClientTarget(client: client)
                    },
                    onRequestRevoke: { client in
                        hapticTick &+= 1
                        revokingClient = client
                    }
                )
            }
            .hoyiReadableContentWidth(enabled: true)
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
        .scrollDismissesKeyboard(.interactively)
        .task(id: coordinator.openMcpState) {
            if coordinator.openMcpState.isRunning && coordinator.openMcpPin == nil {
                await coordinator.ensureOpenMcpPin()
            }
        }
        .sheet(isPresented: $showManualClientSheet) {
            OpenMcpManualClientSheet(coordinator: coordinator)
                .scrollIndicators(HoyiMotion.isDisabledForUITests ? .hidden : .automatic)
        }
        .sheet(isPresented: $showAuditLogSheet) {
            OpenMcpAuditLogSheet(coordinator: coordinator)
                .scrollIndicators(HoyiMotion.isDisabledForUITests ? .hidden : .automatic)
        }
        .sheet(item: $editingScopesClient) { target in
            OpenMcpEditScopesSheet(client: target.client, coordinator: coordinator)
                .scrollIndicators(HoyiMotion.isDisabledForUITests ? .hidden : .automatic)
        }
        .alert(
            strings.bi("确认吊销 MCP 客户端？", "Revoke MCP Client?"),
            isPresented: Binding(
                get: { revokingClient != nil },
                set: { presented in if !presented { revokingClient = nil } }
            ),
            presenting: revokingClient
        ) { client in
            Button(strings.bi("取消", "Cancel"), role: .cancel) {
                revokingClient = nil
            }
            Button(strings.bi("确认吊销", "Revoke"), role: .destructive) {
                let id = client.clientId
                revokingClient = nil
                Task { await coordinator.revokeMcpClient(clientId: id) }
            }
        } message: { client in
            Text(strings.bi(
                "吊销「\(client.clientName)」后将立即断开其全部活跃 SSE 与会话，原 Bearer 令牌即刻失效。",
                "Revoking \"\(client.clientName)\" closes all active SSE streams and sessions immediately and invalidates its Bearer token."
            ))
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }
}

private struct EditingMcpClientTarget: Identifiable {
    let client: OpenMcpClientStore.ClientRecord
    var id: String { client.clientId }
}

// MARK: - Open MCP Subviews

private struct OpenMcpExtractionLockBanner: View {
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
                "当前正在萃取或结算中：蓝牙设备控制已锁定，开放 MCP 状态、只读遥测与提案箱仍可查看。",
                "Extraction in progress: Bluetooth control is locked, while Open MCP status, telemetry, and proposal inbox remain readable."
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

private struct OpenMcpHeroHeaderView: View {
    let coordinator: AppLanCoordinator
    let effectivePort: UInt16
    let effectiveEndpointURL: String
    let copiedEndpointFeedback: Bool
    let photoWallpaper: Bool
    let onToggleEnabled: (Bool) -> Void
    let onCopyEndpoint: () -> Void
    let onRefreshNetwork: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Frameless Hero Header
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(LanUiFormatters.statusDotColor(for: coordinator.openMcpState, theme: theme))
                    .frame(width: 10, height: 10)

                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.bi("Open MCP 局域网服务端", "Open MCP LAN Server"))
                        .hoyiTypography(.section, weightOverride: 700)
                        .foregroundStyle(theme.ink)

                    HStack(spacing: 8) {
                        Text(LanUiFormatters.statusLabel(for: coordinator.openMcpState, strings: strings))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(LanUiFormatters.statusDotColor(for: coordinator.openMcpState, theme: theme))
                        Text(verbatim: ":\(effectivePort)")
                            .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                            .foregroundStyle(theme.muted)
                        Text("SSE \(coordinator.activeSseCount)/\(OpenMcpProtocol.maxSseConnections)")
                            .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
                            .foregroundStyle(theme.tokens.waterFlow.color)
                    }
                }

                Spacer(minLength: 8)

                if coordinator.isMockMode {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(theme.preheatAmber)
                            .frame(width: 6, height: 6)
                        Text(verbatim: "MOCK · :\(effectivePort)")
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
                    "仅前台常亮活跃 · Bonjour _openhoyi-mcp._tcp",
                    "Foreground & Screen-Awake Only · Bonjour _openhoyi-mcp._tcp"
                ))
                .hoyiTypography(.caption, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule(style: .continuous).fill(theme.selected))

            // Primary Enable Toggle + Endpoint Copy + Safety Red-Line Banner
            HoyiGroupedSection(photoWallpaper: photoWallpaper, spacing: 12) {
                Toggle(
                    isOn: Binding(
                        get: { coordinator.openMcpEnabled },
                        set: { onToggleEnabled($0) }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings.bi("开启开放 MCP 局域网服务", "Enable Open MCP LAN Server"))
                            .hoyiTypography(.action, weightOverride: 550)
                            .foregroundStyle(theme.ink)
                        Text(strings.bi(
                            "支持 Streamable HTTP + SSE（MCP 2025-03-26），仅限本机启用，不随跨设备备份开启。",
                            "Streamable HTTP + SSE (MCP 2025-03-26). Device-local toggle excluded from cross-device backups."
                        ))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(theme.switchOn)
                .disabled(coordinator.isBackupRestoreSuspended)
                .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                .accessibilityIdentifier("open_mcp_enable_toggle")

                HoyiHairlineDivider()

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(strings.bi("MCP 端点地址", "MCP Endpoint"))
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .foregroundStyle(theme.muted)
                            Text(effectiveEndpointURL)
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(theme.ink)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(strings.bi("活跃 SSE", "Active SSE"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                                .foregroundStyle(theme.muted)
                            Text("\(coordinator.activeSseCount) / \(OpenMcpProtocol.maxSseConnections)")
                                .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                                .foregroundStyle(theme.tokens.waterFlow.color)
                        }
                    }

                    HStack(spacing: 8) {
                        Button(action: onCopyEndpoint) {
                            Label(
                                copiedEndpointFeedback
                                    ? strings.bi("已复制端点", "Endpoint Copied")
                                    : strings.bi("复制端点", "Copy Endpoint"),
                                systemImage: copiedEndpointFeedback ? "checkmark.circle.fill" : "doc.on.doc"
                            )
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                        }
                        .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))

                        Button(action: onRefreshNetwork) {
                            Label(strings.bi("刷新地址", "Refresh IP"), systemImage: "arrow.triangle.2.circlepath")
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    }
                }

                // Explicit hardware safety boundary notice
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.success)
                        .padding(.top, 1)
                    Text(strings.bi(
                        "安全红线：严禁加热、启停萃取与急停控制，严禁远程修改机器温度/计划/杯数设置；所有新客户端默认仅授予只读权限。",
                        "Safety boundary: Heating, brew start/stop, emergency stop, and machine settings writes are strictly forbidden; new clients default to read-only."
                    ))
                    .hoyiTypography(.caption, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
            }
        }
        .hoyiTypeBoundary()
    }
}

private struct OpenMcpServiceFaultCard: View {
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
                    "开放 MCP 局域网服务未能启动，请检查 Wi-Fi 或本地网络设置后重试。",
                    "Open MCP LAN server could not start. Check Wi-Fi and Local Network settings, then retry."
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

private struct OpenMcpInlineErrorCard: View {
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

// MARK: - Pinned Pending MCP Pair Requests (7-Level Scope Defaulting Strictly to `read` Only)

private struct OpenMcpPendingPairsSectionView: View {
    let requests: [OpenMcpServerHost.PendingPairRequest]
    let photoWallpaper: Bool
    let onReject: (String) -> Void
    let onApprove: (String, Set<OpenMcpScope>) -> Void

    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("待批准的 MCP 接入请求（\(requests.count)）", "Pending MCP Pairing Requests (\(requests.count))"),
            footer: strings.bi(
                "无论外部客户端请求哪些权限，此处严格默认仅勾选「只读查询 (read)」，其余 6 项须由你逐项显式勾选授权。",
                "Regardless of what scopes a client requests, only Read Only (read) is checked by default; all 6 elevated scopes require explicit opt-in."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 12
        ) {
            VStack(spacing: 12) {
                ForEach(requests, id: \.pairSessionId) { req in
                    OpenMcpPendingPairCardView(
                        request: req,
                        photoWallpaper: photoWallpaper,
                        onReject: { onReject(req.pairSessionId) },
                        onApprove: { scopes in onApprove(req.pairSessionId, scopes) }
                    )
                }
            }
        }
        .hoyiTypeBoundary()
    }
}

private struct OpenMcpPendingPairCardView: View {
    let request: OpenMcpServerHost.PendingPairRequest
    let photoWallpaper: Bool
    let onReject: () -> Void
    let onApprove: (Set<OpenMcpScope>) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    // Strictly default to `[.read]` ONLY — never pre-check elevated requested scopes!
    @State private var grantedScopes: Set<OpenMcpScope> = OpenMcpScope.defaultScopes

    private var requestedScopeSummary: String {
        OpenMcpScope.sortedWires(request.requestedScopes).joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "person.badge.key.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.preheatAmber)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.clientDeviceName.isEmpty ? request.clientId : request.clientDeviceName)
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Text(strings.bi(
                        "核对码 \(LanUiFormatters.formatPin6(request.confirmationPin)) · 对端请求：\(requestedScopeSummary)",
                        "Code \(LanUiFormatters.formatPin6(request.confirmationPin)) · Requested: \(requestedScopeSummary)"
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            // 7-level scope checkboxes (default read locked ON, other 6 OFF)
            VStack(spacing: 6) {
                ForEach(OpenMcpScope.allCases, id: \.self) { scope in
                    let isControl = scope.isControlScope
                    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                    Toggle(
                        isOn: Binding(
                            get: { scope == .read ? true : grantedScopes.contains(scope) },
                            set: { on in
                                guard scope != .read else { return }
                                if on {
                                    grantedScopes.insert(scope)
                                } else {
                                    grantedScopes.remove(scope)
                                }
                            }
                        )
                    ) {
                        HStack(spacing: 6) {
                            Text(LanUiFormatters.scopeTitle(scope, strings: strings))
                                .hoyiTypography(.caption, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                            Text(scope.wire)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(LanUiFormatters.scopeColor(scope, theme: theme))
                            if scope == .read {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(theme.muted)
                            }
                        }
                    }
                    .tint(isControl ? theme.preheatAmber : theme.switchOn)
                    .disabled(scope == .read)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                    .background(shape.fill(isControl ? theme.warningSurface : theme.surface))
                    .overlay(shape.strokeBorder(isControl ? theme.warningBorder : Color.clear, lineWidth: isControl ? 1.25 : 0))
                }
            }

            HStack(spacing: 10) {
                Button(action: onReject) {
                    Text(strings.bi("拒绝", "Reject"))
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))

                Button {
                    onApprove(grantedScopes.union([.read]))
                } label: {
                    Text(strings.bi("批准接入", "Approve Client"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

// MARK: - 6-Digit PIN & Pure-White QR Card

private struct OpenMcpPairingCardView: View {
    let pinInfo: OpenMcpServerHost.ActivePinInfo?
    let qrURI: String?
    let photoWallpaper: Bool
    let onRotatePin: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("客户端配对码与二维码", "Client Pairing PIN & QR Code"),
            footer: strings.bi(
                "配对码 60 秒后过期，批准接入后立即自动轮换；连续输错 5 次锁定 5 分钟。",
                "PIN expires after 60s and rotates immediately on approval; 5 bad attempts trigger a 5-minute lockout."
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
                        .accessibilityIdentifier("open_mcp_pin_code")

                    OpenMcpPinCountdownLabel(pinInfo: pinInfo)

                    Button(action: onRotatePin) {
                        Label(strings.bi("刷新配对码", "Refresh PIN"), systemImage: "arrow.clockwise")
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("open_mcp_rotate_pin_button")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                LanQrCodeView(
                    payload: qrURI ?? "",
                    size: 124,
                    accessibilityId: "open_mcp_qr_card",
                    accessibilityLabelText: strings.bi("Open MCP 局域网配对二维码", "Open MCP LAN Pairing QR Code")
                )
            }
        }
        .hoyiTypeBoundary()
    }
}

private struct OpenMcpPinCountdownLabel: View {
    let pinInfo: OpenMcpServerHost.ActivePinInfo?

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

// MARK: - Authorized Clients List + Manual Add + Audit Log Entry

private struct OpenMcpClientsSectionView: View {
    let clients: [OpenMcpClientStore.ClientRecord]
    let auditCount: Int
    let photoWallpaper: Bool
    let onManualAdd: () -> Void
    let onOpenAuditLog: () -> Void
    let onEditScopes: (OpenMcpClientStore.ClientRecord) -> Void
    let onRequestRevoke: (OpenMcpClientStore.ClientRecord) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("已授权 MCP 客户端（\(clients.count)）", "Authorized MCP Clients (\(clients.count))"),
            footer: strings.bi(
                "所有客户端令牌仅在本机钥匙串存储不可逆 SHA-256 摘要（Mock 模式存内存），永不进入备份 ZIP。",
                "Client tokens store only irreversible SHA-256 digests in local Keychain (in-memory in Mock) and never enter backup ZIPs."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 12
        ) {
            HStack(spacing: 8) {
                Button(action: onManualAdd) {
                    Label(strings.bi("手动添加", "Add Manually"), systemImage: "plus.circle.fill")
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("open_mcp_manual_add_button")

                Button(action: onOpenAuditLog) {
                    Label(
                        auditCount > 0
                            ? strings.bi("写入审计日志（\(auditCount)）", "Write Audit Log (\(auditCount))")
                            : strings.bi("写入审计日志", "Write Audit Log"),
                        systemImage: "list.bullet.clipboard"
                    )
                    .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("open_mcp_audit_log_button")
            }

            if clients.isEmpty {
                Text(strings.bi(
                    "暂无已授权客户端。点击「手动添加」生成一次性 Bearer 令牌和 mcpServers.openhoyi 配置 JSON，或通过局域网配对接入。",
                    "No authorized MCP clients yet. Tap Add Manually to generate a one-shot Bearer token & mcpServers.openhoyi JSON, or pair over LAN."
                ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 10) {
                    ForEach(clients, id: \.clientId) { client in
                        OpenMcpClientRowView(
                            client: client,
                            photoWallpaper: photoWallpaper,
                            onEditScopes: { onEditScopes(client) },
                            onRequestRevoke: { onRequestRevoke(client) }
                        )
                    }
                }
            }
        }
        .hoyiTypeBoundary()
    }
}

private struct OpenMcpClientRowView: View {
    let client: OpenMcpClientStore.ClientRecord
    let photoWallpaper: Bool
    let onEditScopes: () -> Void
    let onRequestRevoke: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var orderedScopes: [OpenMcpScope] {
        OpenMcpScope.allCases.filter { client.scopes.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(client.clientName)
                            .hoyiTypography(.auxiliary, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        Text(client.origin == .paired ? strings.bi("局域网配对", "Paired") : strings.bi("手动创建", "Manual"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule(style: .continuous).fill(theme.surface))
                    }
                    Text(client.tokenPreview)
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .foregroundStyle(theme.muted)
                }

                Spacer(minLength: 4)

                Text(
                    client.lastUsedAtMs > 0
                        ? LanUiFormatters.formatEpochTime(client.lastUsedAtMs, zh: strings.language == .chinese)
                        : strings.bi("尚未使用", "Unused")
                )
                .hoyiTypography(.navBottomLabel, weightOverride: 400, singleLine: true)
                .foregroundStyle(theme.muted)
                .monospacedDigit()
            }

            // 7-level color-coded Scope pills (non-lazy wrapping flow layout, amber warning border on control:*)
            OpenMcpScopeFlowLayout(spacing: 6) {
                ForEach(orderedScopes, id: \.self) { scope in
                    OpenMcpScopePillView(scope: scope, compact: true)
                }
            }

            HStack(spacing: 8) {
                Button(action: onEditScopes) {
                    Label(strings.bi("管理权限", "Edit Scopes"), systemImage: "slider.horizontal.3")
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))

                Button(action: onRequestRevoke) {
                    Label(strings.bi("吊销", "Revoke"), systemImage: "xmark.shield")
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

/// Non-lazy wrapping flow layout for bounded (`<= 7`) Open MCP scope badge pills,
/// preventing iOS 26 theme-switch cell caching glitches inside persistent `ZStack` tabs.
private struct OpenMcpScopeFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxUsedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            currentX += size.width + spacing
            maxUsedWidth = max(maxUsedWidth, currentX - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxWidth, maxUsedWidth), height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
