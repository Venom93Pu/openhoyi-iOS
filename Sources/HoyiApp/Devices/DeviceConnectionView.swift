import HoyiBluetooth
import HoyiPresentation
import HoyiSession
import SwiftUI

/// M1 Devices & BLE Connection workbench:
/// - Coffee & Scale BLE scan/connect with live protocol badge & battery percentage.
/// - 6-digit password Keychain prompt (unsaved input preserved across font-size changes & resizes).
/// - Persistent read-only software-tare capability banner when applicable.
/// - Quick toggle into `MachineSettingsView` for guarded machine writes.
struct DeviceConnectionView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision
    var presentedInSheet: Bool = false

    @State private var selectedSection: Int = 0 // 0 = Connections, 1 = Machine Settings
    @State private var passwordPromptTarget: PasswordPromptTarget?
    @State private var lastPromptedDeviceId: UUID?
    @State private var passwordDraft: String = ""
    @State private var passwordErrorMessage: String?
    @State private var isConnectingCoffee: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(spacing: 0) {
            if presentedInSheet, let banner = store.statusBannerMessage, !banner.isEmpty {
                sheetStatusBanner(banner)
            }

            Picker("", selection: $selectedSection) {
                Text(strings.bi("设备连接", "Connections")).tag(0)
                Text(strings.bi("机器设置", "Machine Settings")).tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .padding(.vertical, 10)

            if selectedSection == 0 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if store.isUnknownOutcomeActive {
                            connectionUnknownRecoveryCard
                        }
                        if decision.twoPaneAllowed {
                            HStack(alignment: .top, spacing: 16) {
                                connectedDevicesPane
                                    .frame(maxWidth: .infinity)
                                scannerPane
                                    .frame(maxWidth: .infinity)
                            }
                        } else {
                            connectedDevicesPane
                            scannerPane
                        }
                    }
                    .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                }
            } else {
                MachineSettingsView(store: store, decision: decision)
            }
        }
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .sheet(item: $passwordPromptTarget) { target in
            passwordPromptSheet(for: target.device)
        }
        .onChange(of: passwordPromptTarget?.id) { _, newTargetId in
            if let newTargetId, newTargetId != lastPromptedDeviceId {
                passwordDraft = ""
                lastPromptedDeviceId = newTargetId
            } else if newTargetId == nil {
                passwordDraft = ""
                passwordErrorMessage = nil
                lastPromptedDeviceId = nil
            }
        }
    }

    private var connectedDevicesPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Coffee machine card
            cardContainer {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(strings("home_coffee"), systemImage: "cup.and.saucer")
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        Spacer()
                        stateChip(ready: store.coffeeState == .ready)
                    }

                    Text(store.coffeeDeviceAddress ?? strings("task_shell_machine_unavailable"))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)

                    if store.runtimeMode == .mock {
                        Text(strings("machine_settings_mock_connection"))
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(theme.preheatAmber)
                    } else if let addr = store.coffeeDeviceAddress, store.hasSavedPassword(for: addr) {
                        HStack(spacing: 8) {
                            Text(strings.bi("6 位密码已安全保存于 Keychain", "6-digit password saved securely in Keychain"))
                                .hoyiTypography(.navBottomLabel)
                                .foregroundStyle(theme.success)
                            Spacer(minLength: 4)
                            Button {
                                resetSavedPasswordAndPrompt(forAddress: addr)
                            } label: {
                                Text(strings.bi("重设密码", "Reset Password"))
                                    .hoyiTypography(.navBottomLabel, weightOverride: 500)
                                    .foregroundStyle(theme.ink)
                                    .padding(.horizontal, 10)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(store.isShotActiveOrUnsettled)
                        }
                    }

                    if store.runtimeMode == .live,
                       (store.coffeeState == .failed || store.coffeeAuthFailureAddress != nil),
                       let failedAddr = store.coffeeAuthFailureAddress ?? store.coffeeDeviceAddress {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(strings.bi(
                                "咖啡机连接或密码认证失败，请核对 6 位密码后重试。",
                                "Coffee machine connection or password authentication failed. Verify the 6-digit password and try again."
                            ))
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(theme.alarm)
                            .fixedSize(horizontal: false, vertical: true)

                            Button {
                                openPasswordPrompt(forAddress: failedAddr, errorMessage: nil)
                            } label: {
                                Text(strings("coffee_guide_password_reenter"))
                                    .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                                    .foregroundStyle(theme.onPrimary)
                                    .frame(maxWidth: .infinity)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
                            }
                            .buttonStyle(.plain)
                            .disabled(store.isShotActiveOrUnsettled)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.alarm.opacity(theme.isDark ? 0.18 : 0.09)))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.alarm, lineWidth: 1))
                    }

                    if store.coffeeState == .ready {
                        Button {
                            Task { await store.disconnectCoffeeDevice() }
                        } label: {
                            Text(strings("home_coffee_disconnect"))
                                .hoyiTypography(.action, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isShotActiveOrUnsettled)
                    }
                }
            }

            // Scale card
            cardContainer {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(strings("home_scale"), systemImage: "scalemass")
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        Spacer()
                        stateChip(ready: store.scaleState == .ready)
                    }

                    HStack(spacing: 8) {
                        Text(store.freshWeightText)
                            .hoyiTypography(.section, weightOverride: 700)
                            .foregroundStyle(theme.weight)
                            .monospacedDigit()
                        Spacer()
                        if let battery = store.latestScaleBatteryPercent {
                            Label(strings.format("scale_battery_value", battery), systemImage: "battery.75")
                                .hoyiTypography(.auxiliary, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                        } else {
                            Text(strings("scale_battery_unavailable"))
                                .hoyiTypography(.navBottomLabel)
                                .foregroundStyle(theme.muted)
                        }
                    }

                    if let proto = store.latestScaleProtocolId {
                        Text("\(strings.bi("协议", "Protocol")): \(proto)")
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(theme.selected))
                    }

                    if store.isReadOnlySoftwareTareScale {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(theme.preheatAmber)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(strings("scale_read_only_software_live"))
                                    .hoyiTypography(.auxiliary, weightOverride: 500)
                                    .foregroundStyle(theme.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(strings.bi(
                                    "蓝牙硬件去皮按钮已禁用：开始萃取时将自动执行零写入软件归零。",
                                    "Hardware BLE tare is disabled: zero-write software tare runs automatically on brew start."
                                ))
                                .hoyiTypography(.navBottomLabel)
                                .foregroundStyle(theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.warningSurface))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
                    }

                    let canHardwareTare = store.scaleState == .ready
                        && !store.isShotActiveOrUnsettled
                        && !store.isReadOnlySoftwareTareScale
                        && (store.latestScaleCapabilities?.tare ?? true)

                    HStack(spacing: 8) {
                        Button {
                            Task { await store.tareScale() }
                        } label: {
                            Text(strings("scale_tare"))
                                .hoyiTypography(.action, weightOverride: 500)
                                .foregroundStyle(canHardwareTare ? theme.ink : theme.onDisabled)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(canHardwareTare ? theme.selected : theme.disabled))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canHardwareTare)

                        if store.scaleState == .ready {
                            Button {
                                Task { await store.disconnectScaleDevice() }
                            } label: {
                                Text(strings("home_scale_disconnect"))
                                    .hoyiTypography(.action, weightOverride: 500)
                                    .foregroundStyle(theme.ink)
                                    .frame(maxWidth: .infinity)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(store.isShotActiveOrUnsettled)
                        }
                    }
                }
            }
        }
    }

    private var scannerPane: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(strings("scale_connection_subtitle"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Spacer()
                }

                HStack(spacing: 8) {
                    Button {
                        Task {
                            if store.isScanningBLE {
                                await store.stopBLEScan()
                            } else {
                                await store.startBLEScan()
                            }
                        }
                    } label: {
                        Text(store.isScanningBLE ? strings("scale_scanning") : strings("scale_scan"))
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(store.runtimeMode == .live ? theme.onPrimary : theme.onDisabled)
                            .frame(maxWidth: .infinity)
                            .hoyiPrimaryTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(store.runtimeMode == .live ? theme.primary : theme.disabled))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.runtimeMode != .live || store.isNavigationLocked)
                }

                if let msg = store.bleScanMessage {
                    Text(msg)
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                }

                if store.discoveredDevices.isEmpty {
                    Text(strings("scale_scan_empty"))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 8) {
                        ForEach(store.discoveredDevices, id: \.id) { device in
                            discoveredRow(device)
                        }
                    }
                }
            }
        }
    }

    private func discoveredRow(_ device: DiscoveredBluetoothDevice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: device.candidateRole == .coffee ? "cup.and.saucer.fill" : "scalemass.fill")
                .foregroundStyle(theme.ink)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.advertisedName)
                    .hoyiTypography(.action, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("RSSI \(device.rssi)")
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
                    if let proto = device.scaleProtocolId {
                        Text(proto)
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(theme.selected))
                    }
                }
            }
            Spacer(minLength: 8)
            if device.candidateRole == .coffee && store.hasSavedPassword(for: device.id.uuidString) {
                Button {
                    store.clearSavedCoffeePassword(for: device.id.uuidString)
                    passwordDraft = ""
                    passwordErrorMessage = nil
                    lastPromptedDeviceId = device.id
                    passwordPromptTarget = PasswordPromptTarget(device: device)
                } label: {
                    Text(strings.bi("重设密码", "Reset Password"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 10)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(store.isNavigationLocked)
            }
            Button {
                if device.candidateRole == .coffee {
                    if store.hasSavedPassword(for: device.id.uuidString) {
                        Task {
                            if let error = await store.connectCoffeeDevice(address: device.id.uuidString, password: nil) {
                                passwordDraft = ""
                                passwordErrorMessage = error
                                lastPromptedDeviceId = device.id
                                passwordPromptTarget = PasswordPromptTarget(device: device)
                            }
                        }
                    } else {
                        passwordDraft = ""
                        passwordErrorMessage = nil
                        lastPromptedDeviceId = device.id
                        passwordPromptTarget = PasswordPromptTarget(device: device)
                    }
                } else {
                    Task { await store.connectScaleDevice(device) }
                }
            } label: {
                Text(device.candidateRole == .coffee ? strings("home_connect") : strings("scale_connect"))
                    .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                    .foregroundStyle(theme.onPrimary)
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
            }
            .buttonStyle(.plain)
            .disabled(store.isNavigationLocked)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
    }

    private func passwordPromptSheet(for device: DiscoveredBluetoothDevice) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(strings("home_connect_coffee_title"))
                .hoyiTypography(.title)
                .foregroundStyle(theme.ink)

            Text(device.advertisedName)
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)

            SecureField(strings.bi("输入 6 位数字密码", "Enter 6-digit password"), text: $passwordDraft)
                .keyboardType(.numberPad)
                .hoyiTypography(.body)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(passwordErrorMessage == nil ? theme.border : theme.alarm, lineWidth: 1))
                .onChange(of: passwordDraft) { _, newValue in
                    let filtered = String(newValue.filter { $0.isASCII && $0.isNumber }.prefix(6))
                    if filtered != newValue {
                        passwordDraft = filtered
                    }
                    if passwordErrorMessage != nil {
                        passwordErrorMessage = nil
                    }
                }

            if let passwordErrorMessage {
                Text(passwordErrorMessage)
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.alarm)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.alarm.opacity(theme.isDark ? 0.18 : 0.09)))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.alarm, lineWidth: 1))
            }

            Text(strings.bi("密码仅存于本机 Keychain，不写入日志或 iCloud 同步。", "Password is stored only in this device's Keychain (never logged or synced)."))
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)

            HStack(spacing: 12) {
                Button {
                    passwordDraft = ""
                    passwordErrorMessage = nil
                    passwordPromptTarget = nil
                } label: {
                    Text(strings("curve_back"))
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isConnectingCoffee)

                Button {
                    let entered = passwordDraft
                    let addr = device.id.uuidString
                    isConnectingCoffee = true
                    Task {
                        let error = await store.connectCoffeeDevice(address: addr, password: entered)
                        isConnectingCoffee = false
                        if let error {
                            // Keep sheet open and draft intact on failure.
                            passwordErrorMessage = error
                        } else {
                            passwordDraft = ""
                            passwordErrorMessage = nil
                            passwordPromptTarget = nil
                        }
                    }
                } label: {
                    Text(isConnectingCoffee ? strings.bi("正在连接…", "Connecting…") : strings("home_connect_with_password"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(passwordDraft.count == 6 && !isConnectingCoffee ? theme.onPrimary : theme.onDisabled)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(passwordDraft.count == 6 && !isConnectingCoffee ? theme.primary : theme.disabled))
                }
                .buttonStyle(.plain)
                .disabled(passwordDraft.count != 6 || isConnectingCoffee)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(theme.surface)
    }

    private func resetSavedPasswordAndPrompt(forAddress address: String) {
        store.clearSavedCoffeePassword(for: address)
        openPasswordPrompt(forAddress: address, errorMessage: nil)
    }

    private func openPasswordPrompt(forAddress address: String, errorMessage: String?) {
        let device: DiscoveredBluetoothDevice
        if let found = store.discoveredDevices.first(where: { $0.id.uuidString.caseInsensitiveCompare(address) == .orderedSame }) {
            device = found
        } else if let uuid = UUID(uuidString: address) {
            device = DiscoveredBluetoothDevice(
                id: uuid,
                advertisedName: address,
                rssi: 0,
                candidateRole: .coffee,
                scaleProtocolId: nil
            )
        } else {
            return
        }
        passwordDraft = ""
        passwordErrorMessage = errorMessage
        lastPromptedDeviceId = device.id
        passwordPromptTarget = PasswordPromptTarget(device: device)
    }

    private func sheetStatusBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(theme.preheatAmber)
            Text(message)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                store.dismissStatusBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.muted)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings("island_pop_close"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.warningSurface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.warningBorder).frame(height: 1)
        }
    }

    private var connectionUnknownRecoveryCard: some View {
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
                    .accessibilityIdentifier("device_connection_resync_unknown_button")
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
                .accessibilityIdentifier("device_connection_acknowledge_unknown_button")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.warningSurface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.warningBorder, lineWidth: 1.5))
    }

    private func stateChip(ready: Bool) -> some View {
        HStack(spacing: 6) {
            Circle().fill(ready ? theme.success : theme.muted).frame(width: 8, height: 8)
            Text(ready ? strings("home_connected") : strings("task_shell_machine_unavailable"))
                .hoyiTypography(.navBottomLabel, weightOverride: 500)
                .foregroundStyle(theme.ink)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(theme.page))
        .overlay(Capsule().stroke(theme.border, lineWidth: 1))
    }

    private func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }
}

private struct PasswordPromptTarget: Identifiable {
    let device: DiscoveredBluetoothDevice
    var id: UUID { device.id }
}
