import HoyiData
import HoyiNetwork
import HoyiPresentation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Sheet for discovering nearby OpenHOYI LAN sync hosts via Bonjour (`_openhoyi-sync._tcp`)
/// or entering/pasting a host address, then pairing via 6-digit PIN or one-tap host approval.
struct LanFullSyncPairSheet: View {
    @Bindable var store: AppShellStore
    let prefill: SyncPairingQRPayload?
    let onDismiss: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var hostInput: String = ""
    @State private var portInput: String = String(SyncProtocol.defaultPortRelease)
    @State private var pinInput: String = ""
    @State private var selectedServerId: String? = nil
    @State private var isSubmittingPin: Bool = false
    @State private var waitingApprovalSessionId: String? = nil
    @State private var waitingApprovalHostName: String = ""
    @State private var approvalPollTask: Task<Void, Never>? = nil
    @State private var errorMessage: String? = nil
    @State private var infoMessage: String? = nil
    @State private var hapticTick: Int = 0

    private var coordinator: LanFullSyncCoordinator {
        store.lanFullSyncCoordinator
    }

    private var resolvedPort: Int? {
        guard let num = Int(portInput.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65_535).contains(num) else {
            return nil
        }
        return num
    }

    private var cleanedHost: String {
        hostInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var cleanedPin: String {
        pinInput.filter(\.isNumber)
    }

    private var canSubmitEndpoint: Bool {
        !cleanedHost.isEmpty && resolvedPort != nil && !isSubmittingPin && waitingApprovalSessionId == nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    discoveredHostsSection
                    manualAddressSection
                    verificationSection

                    if let errorMessage {
                        Text(verbatim: errorMessage)
                            .hoyiTypography(.caption, weightOverride: 550)
                            .foregroundStyle(theme.alarm)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius)
                    }

                    if let infoMessage {
                        HoyiInlineFooterNote(text: infoMessage)
                    }
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .scrollDismissesKeyboard(.interactively)
            .background(theme.page)
            .navigationTitle(strings.bi("连接局域网同步主机", "Connect to LAN Sync Host"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close")) {
                        cancelApprovalPolling()
                        onDismiss()
                    }
                    .accessibilityIdentifier("lan_pair_close_button")
                }
            }
        }
        .onAppear {
            if let prefill {
                hostInput = prefill.host
                portInput = String(prefill.port)
                if !prefill.pin.isEmpty {
                    pinInput = prefill.pin
                }
                selectedServerId = prefill.serverId
                if !prefill.deviceName.isEmpty {
                    infoMessage = strings.bi(
                        "已从二维码填入主机「\(prefill.deviceName)」，点下方按钮即可完成配对。",
                        "Filled from QR for \"\(prefill.deviceName)\". Tap below to finish pairing."
                    )
                }
            }
            coordinator.startDiscovery(
                excludeServerId: store.lanCoordinator?.beanShelfServerId,
                expectedBuildType: store.lanFullSyncExpectedBuildType
            )
        }
        .onDisappear {
            cancelApprovalPolling()
            if !coordinator.isPaired {
                coordinator.stopDiscovery()
            }
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }

    // MARK: - Section 1: Bonjour Auto-Discovery

    private var discoveredHostsSection: some View {
        HoyiGroupedSection(
            title: strings.bi("附近发现的 OpenHOYI 设备", "Nearby OpenHOYI Devices"),
            footer: strings.bi(
                "请先在主机设备（如 iPad）的「设置 → 局域网全量同步」中开启主机开关，并保持两台设备在同一 Wi-Fi。",
                "Turn on Sync Host in Settings -> LAN Full Sync on your other device (e.g. iPad) on the same Wi-Fi."
            ),
            spacing: 10
        ) {
            if coordinator.browserPermissionDenied {
                HoyiInlineFooterNote(
                    text: strings.bi(
                        "系统本地网络权限未开启，无法自动发现附近设备。请到系统设置开启权限，或在下方手动输入主机 IP。",
                        "Local Network permission is off. Enable it in iOS Settings or enter the host IP manually below."
                    ),
                    warning: true
                )
            } else if coordinator.discoveredHosts.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(strings.bi("正在搜索同一 Wi-Fi 下的同步主机…", "Searching for sync hosts on local Wi-Fi…"))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                }
                .padding(.vertical, 6)
            } else {
                VStack(spacing: 8) {
                    ForEach(coordinator.discoveredHosts) { host in
                        discoveredHostRow(host)
                    }
                }
            }
        }
        .hoyiTypeBoundary()
    }

    private func discoveredHostRow(_ discovered: DiscoveredLanSyncHost) -> some View {
        let isSelected = selectedServerId == discovered.serverId && !discovered.serverId.isEmpty
        return Button {
            hapticTick &+= 1
            errorMessage = nil
            selectedServerId = discovered.serverId
            if let resolvedHost = discovered.host, !resolvedHost.isEmpty {
                hostInput = resolvedHost
            }
            if let resolvedPort = discovered.port, resolvedPort > 0 {
                portInput = String(resolvedPort)
            }
            infoMessage = discovered.endpointDisplay == nil
                ? strings.bi("正在解析该设备地址，请稍候…", "Resolving device address…")
                : strings.bi("已选中「\(discovered.displayTitle)」，输入配对码或发起批准即可。", "Selected \"\(discovered.displayTitle)\". Enter the PIN or request approval below.")
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "ipad.landscape")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isSelected ? theme.primary : theme.muted)

                VStack(alignment: .leading, spacing: 2) {
                    Text(discovered.displayTitle)
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Text(verbatim: discovered.endpointDisplay ?? strings.bi("正在解析地址…", "Resolving…"))
                        .hoyiNumericReadout(.caption, weightOverride: 500, rounded: false)
                        .foregroundStyle(theme.muted)
                }

                Spacer(minLength: 8)

                Text(isSelected ? strings.bi("已选", "Selected") : strings.bi("选择", "Select"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(isSelected ? theme.primary : theme.muted)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            .background(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .fill(isSelected ? theme.selected : theme.innerCellFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .strokeBorder(isSelected ? theme.primary : theme.cardBorderStroke, lineWidth: isSelected ? 1.25 : 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Section 2: Manual Address / Paste Pairing Link

    private var manualAddressSection: some View {
        HoyiGroupedSection(
            title: strings.bi("主机地址", "Host Address"),
            spacing: 10
        ) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("IP 地址", "IP Address"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    TextField("192.168.1.25", text: $hostInput)
                        .textFieldStyle(.plain)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .hoyiTypography(.body)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                        .hoyiSurface(.inputField)
                        .accessibilityIdentifier("lan_pair_host_field")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("端口", "Port"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    TextField("19731", text: $portInput)
                        .textFieldStyle(.plain)
                        .keyboardType(.numberPad)
                        .hoyiNumericReadout(.body, weightOverride: 500, rounded: false)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .frame(width: 96)
                        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                        .hoyiSurface(.inputField)
                        .accessibilityIdentifier("lan_pair_port_field")
                }
            }

            Button {
                hapticTick &+= 1
                pasteFromClipboard()
            } label: {
                Label(strings.bi("从剪贴板粘贴地址或配对链接", "Paste Address or Pairing Link"), systemImage: "doc.on.clipboard")
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .disabled(isSubmittingPin || waitingApprovalSessionId != nil)
        }
        .hoyiTypeBoundary()
    }

    // MARK: - Section 3: PIN or Host-Side Approval

    private var verificationSection: some View {
        HoyiGroupedSection(
            title: strings.bi("验证并配对", "Verify & Pair"),
            footer: strings.bi(
                "输入主机屏幕上显示的 6 位配对码即可立即完成配对；也可以不输配对码，发送请求后在主机屏幕上点击「批准配对」。",
                "Enter the 6-digit PIN shown on the host to pair immediately, or send a request and tap Approve on the host screen."
            ),
            spacing: 10
        ) {
            if waitingApprovalSessionId != nil {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text(strings.bi(
                            "正在等待「\(waitingApprovalHostName)」批准配对… 请在对方屏幕上点击「批准配对」。",
                            "Waiting for \"\(waitingApprovalHostName)\" to approve… Tap Approve on the host screen."
                        ))
                        .hoyiTypography(.auxiliary, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        hapticTick &+= 1
                        cancelApprovalPolling()
                    } label: {
                        Text(strings.bi("取消等待", "Cancel Request"))
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                }
                .padding(12)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius)
            } else {
                TextField(strings.bi("输入 6 位配对码（可选）", "6-Digit PIN (optional)"), text: $pinInput)
                    .textFieldStyle(.plain)
                    .keyboardType(.numberPad)
                    .hoyiNumericReadout(.section, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 12)
                    .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                    .hoyiSurface(.inputField)
                    .accessibilityIdentifier("lan_pair_pin_field")

                Button {
                    hapticTick &+= 1
                    submitPinPairing()
                } label: {
                    HStack(spacing: 8) {
                        if isSubmittingPin {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(isSubmittingPin
                            ? strings.bi("正在配对…", "Pairing…")
                            : strings.bi("使用配对码配对", "Pair with PIN"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .disabled(!canSubmitEndpoint || cleanedPin.count != 6)
                .accessibilityIdentifier("lan_pair_pin_submit_button")

                Button {
                    hapticTick &+= 1
                    startManualApprovalPairing()
                } label: {
                    Text(strings.bi("免配对码：向主机发送批准请求", "No PIN: Request Approval on Host"))
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(!canSubmitEndpoint)
                .accessibilityIdentifier("lan_pair_approval_button")
            }
        }
        .hoyiTypeBoundary()
    }

    // MARK: - Actions

    private func pasteFromClipboard() {
        #if canImport(UIKit)
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            infoMessage = strings.bi("剪贴板为空。", "Clipboard is empty.")
            return
        }
        if let decoded = SyncPairingQRCodec.decode(raw) {
            hostInput = decoded.host
            portInput = String(decoded.port)
            if !decoded.pin.isEmpty {
                pinInput = decoded.pin
            }
            selectedServerId = decoded.serverId
            errorMessage = nil
            infoMessage = strings.bi("已解析配对链接，点击下方即可配对。", "Parsed pairing link. Tap below to pair.")
            return
        }
        // Accept plain `IP:port` or plain `IP`
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2, let port = Int(parts[1]), (1...65_535).contains(port) {
            hostInput = parts[0]
            portInput = String(port)
            errorMessage = nil
            infoMessage = strings.bi("已填入主机地址。", "Host address filled.")
        } else {
            hostInput = raw
            errorMessage = nil
            infoMessage = strings.bi("已填入主机地址。", "Host address filled.")
        }
        #endif
    }

    private func submitPinPairing() {
        guard let port = resolvedPort, !cleanedHost.isEmpty, cleanedPin.count == 6 else { return }
        errorMessage = nil
        infoMessage = nil
        isSubmittingPin = true
        let targetHost = cleanedHost
        let targetPin = cleanedPin
        Task { @MainActor in
            defer { isSubmittingPin = false }
            do {
                _ = try await store.pairLanFullSyncWithPin(host: targetHost, port: port, pin: targetPin)
                onDismiss()
            } catch {
                errorMessage = LanFullSyncCoordinator.userFacingErrorMessage(
                    for: error,
                    zh: store.language == .chinese
                )
            }
        }
    }

    private func startManualApprovalPairing() {
        guard let port = resolvedPort, !cleanedHost.isEmpty else { return }
        errorMessage = nil
        infoMessage = nil
        isSubmittingPin = true
        let targetHost = cleanedHost
        Task { @MainActor in
            do {
                let req = try await store.requestLanFullSyncManualApproval(host: targetHost, port: port)
                isSubmittingPin = false
                waitingApprovalSessionId = req.pairSessionId
                waitingApprovalHostName = req.hello.deviceName.isEmpty ? targetHost : req.hello.deviceName
                startApprovalPolling(
                    host: targetHost,
                    port: port,
                    sessionId: req.pairSessionId,
                    hello: req.hello,
                    expiresInSeconds: req.expiresInSeconds
                )
            } catch {
                isSubmittingPin = false
                errorMessage = LanFullSyncCoordinator.userFacingErrorMessage(
                    for: error,
                    zh: store.language == .chinese
                )
            }
        }
    }

    private func startApprovalPolling(
        host: String,
        port: Int,
        sessionId: String,
        hello: HelloResponse,
        expiresInSeconds: Int
    ) {
        approvalPollTask?.cancel()
        let deadline = Date().addingTimeInterval(TimeInterval(max(15, expiresInSeconds + 5)))
        approvalPollTask = Task { @MainActor in
            while !Task.isCancelled && Date() < deadline {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard !Task.isCancelled else { return }
                do {
                    if let _ = try await store.pollLanFullSyncManualApproval(
                        host: host,
                        port: port,
                        pairSessionId: sessionId,
                        hello: hello
                    ) {
                        waitingApprovalSessionId = nil
                        onDismiss()
                        return
                    }
                } catch {
                    waitingApprovalSessionId = nil
                    errorMessage = LanFullSyncCoordinator.userFacingErrorMessage(
                        for: error,
                        zh: store.language == .chinese
                    )
                    return
                }
            }
            if !Task.isCancelled && waitingApprovalSessionId == sessionId {
                waitingApprovalSessionId = nil
                errorMessage = strings.bi("等待主机批准超时，请重试。", "Timed out waiting for host approval.")
            }
        }
    }

    private func cancelApprovalPolling() {
        approvalPollTask?.cancel()
        approvalPollTask = nil
        waitingApprovalSessionId = nil
    }
}
