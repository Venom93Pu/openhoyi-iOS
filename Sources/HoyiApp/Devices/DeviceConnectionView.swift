import HoyiBluetooth
import HoyiPresentation
import HoyiSession
import SwiftUI

/// M1 Devices & BLE Connection workbench (M3 Native iOS/iPadOS `.insetGrouped` upgrade):
/// - Coffee & Scale BLE scan/connect with live protocol badge & battery percentage.
/// - 6-digit password Keychain prompt (unsaved input preserved across font-size changes & resizes).
/// - Persistent read-only software-tare capability banner when applicable.
/// - Inline sheet status banner & unknown-write resync/acknowledge recovery card.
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

    // Explicit user-action haptic triggers
    @State private var selectionHapticTick: Int = 0
    @State private var softImpactHapticTick: Int = 0
    @State private var mediumImpactHapticTick: Int = 0
    @State private var errorHapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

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
            .hoyiReadableContentWidth(enabled: !decision.twoPaneAllowed)
            .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .padding(.vertical, 10)
            .onChange(of: selectedSection) { _, _ in
                selectionHapticTick &+= 1
            }

            if selectedSection == 0 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if store.controlUnresponsive {
                            downlinkDangerBanner.hoyiTypeBoundary()
                        }

                        if let guide = store.machineRecoveryGuide {
                            machineRecoveryCard(guide).hoyiTypeBoundary()
                        } else if store.isTareUnknownActive {
                            scaleTareRecoveryCard.hoyiTypeBoundary()
                        }

                        if decision.twoPaneAllowed {
                            HStack(alignment: .top, spacing: CGFloat(HoyiDesignMetrics.cardPaddingPt)) {
                                connectedDevicesPane
                                    .hoyiTypeBoundary()
                                    .frame(maxWidth: .infinity)
                                scannerPane
                                    .hoyiTypeBoundary()
                                    .frame(maxWidth: .infinity)
                            }
                        } else {
                            VStack(spacing: 20) {
                                connectedDevicesPane.hoyiTypeBoundary()
                                scannerPane.hoyiTypeBoundary()
                            }
                        }
                    }
                    .hoyiReadableContentWidth(enabled: !decision.twoPaneAllowed)
                    .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                }
            } else {
                MachineSettingsView(store: store, decision: decision)
            }
        }
        .hoyiTypeBoundary()
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .hoyiHaptic(.selection, trigger: selectionHapticTick)
        .hoyiHaptic(.softImpact, trigger: softImpactHapticTick)
        .hoyiHaptic(.mediumImpact, trigger: mediumImpactHapticTick)
        .hoyiHaptic(.error, trigger: errorHapticTick)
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
        VStack(alignment: .leading, spacing: 20) {
            // Coffee machine section
            HoyiGroupedSection(
                title: strings("home_coffee"),
                photoWallpaper: isPhotoWallpaper
            ) {
                let coffeeDisplayTitle: String = {
                    if let addr = store.coffeeDeviceAddress {
                        return store.rememberedDevices.coffeeName ?? addr
                    }
                    if let remembered = store.rememberedDevices.coffeeName ?? store.rememberedDevices.coffeeAddress {
                        return remembered
                    }
                    return strings("task_shell_machine_unavailable")
                }()

                HoyiGroupedRow(
                    title: coffeeDisplayTitle,
                    subtitle: store.coffeeDeviceAddress == nil && store.rememberedDevices.coffeeAddress != nil
                        ? strings.bi("已记住设备", "Remembered device")
                        : nil,
                    systemImage: "cup.and.saucer.fill"
                ) {
                    stateChip(ready: store.coffeeState == .ready)
                }

                if store.runtimeMode == .live {
                    HoyiHairlineDivider(insetLeading: 36)

                    Toggle(
                        isOn: Binding(
                            get: { store.rememberedDevices.coffeeAutoConnect },
                            set: { enabled in
                                selectionHapticTick &+= 1
                                Task { await store.setCoffeeAutoConnect(enabled) }
                            }
                        )
                    ) {
                        HStack(spacing: 10) {
                            Image(systemName: "bolt.horizontal.circle.fill")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(theme.coffee)
                                .frame(width: 24, alignment: .center)
                            Text(strings.bi("自动连接咖啡机", "Auto-connect coffee machine"))
                                .hoyiTypography(.auxiliary, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                        }
                    }
                    .tint(theme.switchOn)
                    .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                    .accessibilityIdentifier("coffee_auto_connect_toggle")

                    if let pausedSec = store.coffeeAutoConnectPausedRemainingSec {
                        HoyiInlineFooterNote(
                            text: strings.bi(
                                "手动断开后已暂停自动连接（剩余 \(formatCountdown(pausedSec))）",
                                "Auto-connect paused after manual disconnect (\(formatCountdown(pausedSec)) left)"
                            )
                        )
                    }
                }

                if store.runtimeMode == .mock {
                    HoyiInlineFooterNote(
                        text: strings("machine_settings_mock_connection"),
                        warning: true
                    )
                } else if let addr = store.coffeeDeviceAddress ?? store.rememberedDevices.coffeeAddress,
                          store.hasSavedPassword(for: addr) {
                    HoyiHairlineDivider(insetLeading: 36)

                    HoyiGroupedRow(
                        title: strings.bi("6 位密码已安全保存于 Keychain", "6-digit password saved securely in Keychain"),
                        systemImage: "lock.shield.fill"
                    ) {
                        Button {
                            softImpactHapticTick &+= 1
                            resetSavedPasswordAndPrompt(forAddress: addr)
                        } label: {
                            Text(strings.bi("重设密码", "Reset Password"))
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        .disabled(store.isShotActiveOrUnsettled)
                    }
                }

                if store.runtimeMode == .live,
                   (store.coffeeState == .failed || store.coffeeAuthFailureAddress != nil),
                   let failedAddr = store.coffeeAuthFailureAddress ?? store.coffeeDeviceAddress {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(theme.alarm)
                            Text(strings.bi(
                                "咖啡机连接或密码认证失败，请核对 6 位密码后重试。",
                                "Coffee machine connection or password authentication failed. Verify the 6-digit password and try again."
                            ))
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(theme.alarm)
                            .fixedSize(horizontal: false, vertical: true)
                        }

                        Button {
                            softImpactHapticTick &+= 1
                            openPasswordPrompt(forAddress: failedAddr, errorMessage: nil)
                        } label: {
                            Text(strings("coffee_guide_password_reenter"))
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
                        .disabled(store.isShotActiveOrUnsettled)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius)
                }

                if store.coffeeState == .ready {
                    HoyiHairlineDivider()

                    Button {
                        softImpactHapticTick &+= 1
                        Task { await store.disconnectCoffeeDevice() }
                    } label: {
                        Text(strings("home_coffee_disconnect"))
                            .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .disabled(store.isShotActiveOrUnsettled)
                } else if store.runtimeMode == .live, let rememberedAddr = store.rememberedDevices.coffeeAddress {
                    HoyiHairlineDivider()

                    HStack(spacing: 8) {
                        Button {
                            mediumImpactHapticTick &+= 1
                            Task {
                                if let err = await store.reconnectRememberedCoffee() {
                                    errorHapticTick &+= 1
                                    openPasswordPrompt(forAddress: rememberedAddr, errorMessage: err)
                                }
                            }
                        } label: {
                            Text(strings.bi("立即重连", "Reconnect"))
                                .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                        .disabled(store.isShotActiveOrUnsettled)

                        Button {
                            softImpactHapticTick &+= 1
                            Task { await store.forgetRememberedCoffee() }
                        } label: {
                            Text(strings.bi("忘记设备", "Forget"))
                                .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                                .padding(.horizontal, 14)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        .disabled(store.isShotActiveOrUnsettled)
                    }
                }
            }

            // Scale section
            HoyiGroupedSection(
                title: strings("home_scale"),
                photoWallpaper: isPhotoWallpaper
            ) {
                HStack(spacing: 12) {
                    Image(systemName: "scalemass.fill")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.weight)
                        .frame(width: 24, alignment: .center)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.freshWeightText)
                            .hoyiNumericReadout(.section, weightOverride: 700)
                            .foregroundStyle(theme.weight)
                        if store.scaleState != .ready,
                           let rememberedScale = store.rememberedDevices.scaleName ?? store.rememberedDevices.scaleAddress {
                            Text(rememberedScale)
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    stateChip(ready: store.scaleState == .ready)
                }
                .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))

                if store.runtimeMode == .live {
                    HoyiHairlineDivider(insetLeading: 36)

                    Toggle(
                        isOn: Binding(
                            get: { store.rememberedDevices.scaleAutoConnect },
                            set: { enabled in
                                selectionHapticTick &+= 1
                                Task { await store.setScaleAutoConnect(enabled) }
                            }
                        )
                    ) {
                        HStack(spacing: 10) {
                            Image(systemName: "bolt.horizontal.circle.fill")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(theme.weight)
                                .frame(width: 24, alignment: .center)
                            Text(strings.bi("自动连接蓝牙秤", "Auto-connect Bluetooth scale"))
                                .hoyiTypography(.auxiliary, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                        }
                    }
                    .tint(theme.switchOn)
                    .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                    .accessibilityIdentifier("scale_auto_connect_toggle")

                    if let pausedSec = store.scaleAutoConnectPausedRemainingSec {
                        HoyiInlineFooterNote(
                            text: strings.bi(
                                "手动断开后已暂停自动连接（剩余 \(formatCountdown(pausedSec))）",
                                "Auto-connect paused after manual disconnect (\(formatCountdown(pausedSec)) left)"
                            )
                        )
                    }
                }

                HoyiHairlineDivider(insetLeading: 36)

                HStack(spacing: 8) {
                    if let proto = store.latestScaleProtocolId ?? store.rememberedDevices.scaleProtocolId {
                        Text("\(strings.bi("协议", "Protocol")): \(proto)")
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule(style: .continuous).fill(theme.selected))
                    }
                    Spacer(minLength: 8)
                    if let battery = store.latestScaleBatteryPercent {
                        Label(strings.format("scale_battery_value", battery), systemImage: "battery.75")
                            .hoyiNumericReadout(.auxiliary, weightOverride: 500, rounded: false)
                            .foregroundStyle(theme.ink)
                    } else {
                        Text(strings("scale_battery_unavailable"))
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                    }
                }

                if store.isReadOnlySoftwareTareScale {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(theme.preheatAmber)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(strings("scale_read_only_software_live"))
                                .hoyiTypography(.auxiliary, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(strings.bi(
                                "蓝牙硬件去皮按钮已禁用：开始萃取时将自动执行零写入软件归零。",
                                "Hardware BLE tare is disabled: zero-write software tare runs automatically on brew start."
                            ))
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius)
                }

                let canHardwareTare = store.scaleState == .ready
                    && !store.isShotActiveOrUnsettled
                    && !store.isReadOnlySoftwareTareScale
                    && (store.latestScaleCapabilities?.tare ?? true)

                HStack(spacing: 8) {
                    Button {
                        softImpactHapticTick &+= 1
                        Task { await store.tareScale() }
                    } label: {
                        Text(strings("scale_tare"))
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    .disabled(!canHardwareTare)

                    if store.scaleState == .ready {
                        Button {
                            softImpactHapticTick &+= 1
                            Task { await store.disconnectScaleDevice() }
                        } label: {
                            Text(strings("home_scale_disconnect"))
                                .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        .disabled(store.isShotActiveOrUnsettled)
                    } else if store.runtimeMode == .live,
                              store.rememberedDevices.scaleAddress != nil,
                              store.rememberedDevices.scaleProtocolId != nil {
                        Button {
                            mediumImpactHapticTick &+= 1
                            Task { await store.reconnectRememberedScale() }
                        } label: {
                            Text(strings.bi("立即重连", "Reconnect"))
                                .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        .disabled(store.isShotActiveOrUnsettled)

                        Button {
                            softImpactHapticTick &+= 1
                            Task { await store.forgetRememberedScale() }
                        } label: {
                            Text(strings.bi("忘记", "Forget"))
                                .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        .disabled(store.isShotActiveOrUnsettled)
                    }
                }
            }
        }
    }

    private var scannerPane: some View {
        HoyiGroupedSection(
            title: strings("scale_connection_subtitle"),
            photoWallpaper: isPhotoWallpaper
        ) {
            Button {
                mediumImpactHapticTick &+= 1
                Task {
                    if store.isScanningBLE {
                        await store.stopBLEScan()
                    } else {
                        await store.startBLEScan()
                    }
                }
            } label: {
                Label(
                    store.isScanningBLE ? strings("scale_scanning") : strings("scale_scan"),
                    systemImage: store.isScanningBLE ? "stop.circle.fill" : "antenna.radiowaves.left.and.right"
                )
                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                .frame(maxWidth: .infinity)
                .hoyiPrimaryTouchTarget()
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
            .disabled(store.runtimeMode != .live || store.isNavigationLocked)

            if let msg = store.bleScanMessage {
                HoyiInlineFooterNote(text: msg)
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

    private func discoveredRow(_ device: DiscoveredBluetoothDevice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: device.candidateRole == .coffee ? "cup.and.saucer.fill" : "scalemass.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(device.candidateRole == .coffee ? theme.coffee : theme.weight)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.advertisedName)
                    .hoyiTypography(.action, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("RSSI \(device.rssi)")
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                    if let proto = device.scaleProtocolId {
                        Text(proto)
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Capsule(style: .continuous).fill(theme.selected))
                    }
                }
            }
            Spacer(minLength: 8)
            if device.candidateRole == .coffee && store.hasSavedPassword(for: device.id.uuidString) {
                Button {
                    softImpactHapticTick &+= 1
                    store.clearSavedCoffeePassword(for: device.id.uuidString)
                    passwordDraft = ""
                    passwordErrorMessage = nil
                    lastPromptedDeviceId = device.id
                    passwordPromptTarget = PasswordPromptTarget(device: device)
                } label: {
                    Text(strings.bi("重设密码", "Reset Password"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 10)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(store.isNavigationLocked)
            }
            Button {
                mediumImpactHapticTick &+= 1
                if device.candidateRole == .coffee {
                    if store.hasSavedPassword(for: device.id.uuidString) {
                        Task {
                            if let error = await store.connectCoffeeDevice(
                                address: device.id.uuidString,
                                password: nil,
                                deviceName: device.advertisedName
                            ) {
                                errorHapticTick &+= 1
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
                    .hoyiTypography(.navRailCompactLabel, weightOverride: 700, singleLine: true)
                    .padding(.horizontal, 14)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
            .disabled(store.isNavigationLocked)
        }
        .padding(10)
        .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
    }

    private func passwordPromptSheet(for device: DiscoveredBluetoothDevice) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings("home_connect_coffee_title"))
                            .hoyiTypography(.title)
                            .foregroundStyle(theme.ink)

                        Text(device.advertisedName)
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.muted)
                    }

                    HoyiGroupedSection(
                        footer: strings.bi("密码仅存于本机 Keychain，不写入日志或 iCloud 同步。", "Password is stored only in this device's Keychain (never logged or synced)."),
                        photoWallpaper: false
                    ) {
                        SecureField(strings.bi("输入 6 位数字密码", "Enter 6-digit password"), text: $passwordDraft)
                            .keyboardType(.numberPad)
                            .hoyiTypography(.body)
                            .monospacedDigit()
                            .padding(12)
                            .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                            .hoyiSurface(
                                passwordErrorMessage == nil ? .inputField : .semanticAlarm,
                                cornerRadius: theme.innerCellRadius
                            )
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
                                .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius)
                        }
                    }

                    HStack(spacing: 12) {
                        Button {
                            passwordDraft = ""
                            passwordErrorMessage = nil
                            passwordPromptTarget = nil
                        } label: {
                            Text(strings("curve_back"))
                                .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        .disabled(isConnectingCoffee)

                        Button {
                            let entered = passwordDraft
                            let addr = device.id.uuidString
                            isConnectingCoffee = true
                            mediumImpactHapticTick &+= 1
                            Task {
                                let error = await store.connectCoffeeDevice(
                                    address: addr,
                                    password: entered,
                                    deviceName: device.advertisedName
                                )
                                isConnectingCoffee = false
                                if let error {
                                    errorHapticTick &+= 1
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
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                        .disabled(passwordDraft.count != 6 || isConnectingCoffee)
                    }
                }
                .hoyiReadableContentWidth(enabled: true)
                .padding(20)
            }
            .background(theme.page)
        }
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
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.preheatAmber)
                Text(message)
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button {
                    softImpactHapticTick &+= 1
                    store.dismissStatusBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(theme.muted)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiChrome)
                .accessibilityLabel(strings("island_pop_close"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.warningSurface)

            HoyiHairlineDivider(colorOverride: theme.warningBorder)
        }
    }

    private var downlinkDangerBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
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
            if store.runtimeMode == .live,
               let rememberedAddr = store.rememberedDevices.coffeeAddress,
               !store.isShotActiveOrUnsettled {
                Button {
                    mediumImpactHapticTick &+= 1
                    Task {
                        if let err = await store.reconnectRememberedCoffee() {
                            errorHapticTick &+= 1
                            openPasswordPrompt(forAddress: rememberedAddr, errorMessage: err)
                        }
                    }
                } label: {
                    Text(strings("task_shell_action_downlink_retry"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticAlarm)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("device_connection_downlink_danger_banner")
    }

    private func machineRecoveryCard(_ guide: MachineRecoveryGuide) -> some View {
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

            // Omit checklist steps completely when dismissible (`guide.canDismiss == true` -> `guide.steps == []`).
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

            if guide.needsReconnectForBaseline {
                Text(strings("recovery_guide_step_reconnect_settings"))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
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
                    .accessibilityIdentifier("device_connection_resync_unknown_button")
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
                    .accessibilityIdentifier("device_connection_acknowledge_unknown_button")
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
                    .accessibilityIdentifier("device_connection_acknowledge_unknown_button")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("device_connection_recovery_card")
    }

    private var scaleTareRecoveryCard: some View {
        let amberButtonInk = Color(red: 0.10, green: 0.10, blue: 0.10)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(theme.preheatAmber)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("电子秤去皮结果未确认", "Scale tare unconfirmed"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Text(strings.bi(
                        "请核对电子秤读数是否已归零，确认无误后可直接关闭提醒。",
                        "Inspect the scale reading and dismiss this reminder when ready."
                    ))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                mediumImpactHapticTick &+= 1
                Task { await store.acknowledgeUnknownOutcome() }
            } label: {
                Text(strings(MachineRecoveryGuide.dismissActionKey))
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
            .accessibilityIdentifier("device_connection_acknowledge_unknown_button")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning)
    }

    private func formatCountdown(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let mins = clamped / 60
        let secs = clamped % 60
        if mins > 0 {
            return String(format: "%d:%02d", mins, secs)
        }
        return "\(secs)s"
    }

    private func stateChip(ready: Bool) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(ready ? theme.success : theme.muted)
                .frame(width: 8, height: 8)
            Text(ready ? strings("home_connected") : strings("task_shell_machine_unavailable"))
                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                .foregroundStyle(theme.ink)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(ready ? theme.selected : theme.innerCellFill))
    }
}

private struct PasswordPromptTarget: Identifiable {
    let device: DiscoveredBluetoothDevice
    var id: UUID { device.id }
}
