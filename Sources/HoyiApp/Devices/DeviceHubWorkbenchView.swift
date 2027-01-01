import HoyiBluetooth
import HoyiData
import HoyiNetwork
import HoyiPresentation
import HoyiSession
import SwiftUI

/// Strictly two-group navigation model for `DeviceHubWorkbenchView`.
/// - Group 1 (Devices): `.coffee`, `.scale`, `.camera`
/// - Group 2 (LAN Links): `.beanShelf`, `.openMcp`
enum DeviceHubSection: String, CaseIterable, Hashable, Identifiable {
    case coffee
    case scale
    case camera
    case beanShelf
    case openMcp

    var id: String { rawValue }

    static let deviceItems: [DeviceHubSection] = [.coffee, .scale, .camera]
    static let lanItems: [DeviceHubSection] = [.beanShelf, .openMcp]

    var accessibilityIdentifier: String {
        switch self {
        case .coffee: return "device_hub_item_coffee"
        case .scale: return "device_hub_item_scale"
        case .camera: return "device_hub_item_camera"
        case .beanShelf: return "device_hub_item_beanshelf"
        case .openMcp: return "device_hub_item_open_mcp"
        }
    }

    var systemImage: String {
        switch self {
        case .coffee: return "cup.and.saucer.fill"
        case .scale: return "scalemass.fill"
        case .camera: return "video.fill"
        case .beanShelf: return "arrow.triangle.2.circlepath.circle.fill"
        case .openMcp: return "network"
        }
    }
}

/// Universal dual-group DeviceHub workbench mounted inside the `.scale` root tab.
///
/// - iPad landscape / wide (`decision.twoPaneAllowed == true`): fixed `268pt` dual-group sidebar +
///   adaptive scrolling detail area.
/// - iPhone 18 Pro Max portrait (`440×956pt`) & narrow splits (`decision.twoPaneAllowed == false`):
///   dual-group overview list (pinning pending MCP proposals & pairing requests at top) pushing detail
///   subpages via `NavigationStack`, strictly respecting Dynamic Island and Home Indicator safe areas.
/// - Preserves shallow SwiftUI type depth (`.hoyiTypeBoundary()` + `VStack` lists) for 1 MB stack safety.
struct DeviceHubWorkbenchView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision

    @State private var selectedSection: DeviceHubSection = .coffee
    @State private var narrowNavigationPath: [DeviceHubSection] = []
    @State private var selectionHapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    var body: some View {
        Group {
            if decision.twoPaneAllowed {
                twoPaneBody
            } else {
                narrowStackBody
            }
        }
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("device_hub_root")
        .onAppear {
            applyRequestedSectionIfNeeded()
        }
        .onChange(of: store.requestedDeviceHubSectionNonce) { _, _ in
            applyRequestedSectionIfNeeded()
        }
        .onChange(of: decision.twoPaneAllowed) { _, wide in
            if wide && !narrowNavigationPath.isEmpty {
                if let last = narrowNavigationPath.last {
                    selectedSection = last
                }
                narrowNavigationPath.removeAll()
            }
        }
        .hoyiHaptic(.selection, trigger: selectionHapticTick)
        .hoyiTypeBoundary()
    }

    private func applyRequestedSectionIfNeeded() {
        guard let target = store.consumeRequestedDeviceHubSection() else { return }
        selectedSection = target
        if !decision.twoPaneAllowed {
            narrowNavigationPath = [target]
        }
    }

    // MARK: - Wide Two-Pane Layout (iPad Landscape / iPhone 18 Pro Max Landscape)

    private var twoPaneBody: some View {
        HStack(spacing: 0) {
            DeviceHubSidebarView(
                store: store,
                selectedSection: selectedSection,
                photoWallpaper: isPhotoWallpaper,
                onSelect: { section in
                    selectionHapticTick &+= 1
                    selectedSection = section
                }
            )
            .frame(width: 268)
            .frame(maxHeight: .infinity)

            HoyiHairlineDivider(axis: .vertical)

            DeviceHubDetailHostView(
                store: store,
                decision: decision,
                section: selectedSection,
                photoWallpaper: isPhotoWallpaper
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .hoyiTypeBoundary()
    }

    // MARK: - Narrow NavigationStack Layout (iPhone 18 Pro Max Portrait / Narrow Split)

    private var narrowStackBody: some View {
        NavigationStack(path: $narrowNavigationPath) {
            DeviceHubNarrowOverviewView(
                store: store,
                photoWallpaper: isPhotoWallpaper,
                onOpenSection: { section in
                    selectionHapticTick &+= 1
                    selectedSection = section
                    narrowNavigationPath = [section]
                }
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: DeviceHubSection.self) { section in
                DeviceHubDetailHostView(
                    store: store,
                    decision: decision,
                    section: section,
                    photoWallpaper: isPhotoWallpaper
                )
                .navigationTitle(DeviceHubCopy.title(for: section, strings: strings))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.visible, for: .navigationBar)
                .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
            }
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - Wide Sidebar (`268pt`, Dual Group)

private struct DeviceHubSidebarView: View {
    @Bindable var store: AppShellStore
    let selectedSection: DeviceHubSection
    let photoWallpaper: Bool
    let onSelect: (DeviceHubSection) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(strings.bi("设备与局域网联动", "Devices & LAN Hub"))
                        .hoyiTypography(.section, weightOverride: 700)
                        .foregroundStyle(theme.ink)

                    if store.runtimeMode == .mock {
                        DeviceHubMockPortBadgeView()
                    }
                }
                .padding(.horizontal, 4)

                VStack(alignment: .leading, spacing: 6) {
                    Text(strings.bi("设备", "Devices"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .padding(.horizontal, 8)

                    VStack(spacing: 6) {
                        ForEach(DeviceHubSection.deviceItems) { section in
                            DeviceHubNavRowButton(
                                store: store,
                                section: section,
                                selected: selectedSection == section,
                                showChevron: false,
                                photoWallpaper: photoWallpaper,
                                onTap: { onSelect(section) }
                            )
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(strings.bi("局域网联动", "LAN Links"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .padding(.horizontal, 8)

                    VStack(spacing: 6) {
                        ForEach(DeviceHubSection.lanItems) { section in
                            DeviceHubNavRowButton(
                                store: store,
                                section: section,
                                selected: selectedSection == section,
                                showChevron: false,
                                photoWallpaper: photoWallpaper,
                                onTap: { onSelect(section) }
                            )
                        }
                    }
                }
            }
            .padding(14)
        }
        .background(photoWallpaper ? Color.clear : theme.page)
        .hoyiTypeBoundary()
    }
}

// MARK: - Narrow Dual-Group Overview List (Top-Pinned Proposals & Pair Requests)

private struct DeviceHubNarrowOverviewView: View {
    @Bindable var store: AppShellStore
    let photoWallpaper: Bool
    let onOpenSection: (DeviceHubSection) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var beanShelfPendingCount: Int {
        store.lanCoordinator?.pendingBeanShelfPairs.count ?? 0
    }

    private var mcpPendingCount: Int {
        guard let lan = store.lanCoordinator else { return 0 }
        return lan.pendingMcpPairs.count + lan.pendingProposals.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if store.runtimeMode == .mock {
                    DeviceHubMockPortBadgeView()
                }

                if store.isShotActiveOrUnsettled {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(theme.preheatAmber)
                            .padding(.top, 2)
                        Text(strings.bi(
                            "萃取进行中：蓝牙控制已锁定，仍可随时查看局域网联动状态。",
                            "Extraction active: Bluetooth control is locked; LAN status remains readable."
                        ))
                        .hoyiTypography(.caption, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                }

                // Pinned pending MCP proposals / pairing attention strip at top of narrow overview
                if mcpPendingCount > 0 || beanShelfPendingCount > 0 {
                    DeviceHubPinnedAttentionCard(
                        mcpPendingCount: mcpPendingCount,
                        beanShelfPendingCount: beanShelfPendingCount,
                        photoWallpaper: photoWallpaper,
                        onOpenMcp: { onOpenSection(.openMcp) },
                        onOpenBeanShelf: { onOpenSection(.beanShelf) }
                    )
                }

                if store.controlUnresponsive || store.machineRecoveryGuide != nil || store.isTareUnknownActive {
                    DeviceConnectionAlertCardsView(
                        store: store,
                        showCoffeeAlerts: true,
                        showScaleAlerts: true,
                        onPromptCoffeePassword: { _, _ in
                            onOpenSection(.coffee)
                        }
                    )
                }

                HoyiGroupedSection(
                    title: strings.bi("设备", "Devices"),
                    photoWallpaper: photoWallpaper,
                    spacing: 8
                ) {
                    VStack(spacing: 8) {
                        ForEach(DeviceHubSection.deviceItems) { section in
                            DeviceHubNavRowButton(
                                store: store,
                                section: section,
                                selected: false,
                                showChevron: true,
                                photoWallpaper: photoWallpaper,
                                onTap: { onOpenSection(section) }
                            )
                        }
                    }
                }

                HoyiGroupedSection(
                    title: strings.bi("局域网联动", "LAN Links"),
                    footer: strings.bi(
                        "仅在前台常亮运行时开放局域网同步与 Open MCP；不设后台保活。",
                        "LAN sync and Open MCP run strictly while foregrounded & awake; zero background keep-alive."
                    ),
                    photoWallpaper: photoWallpaper,
                    spacing: 8
                ) {
                    VStack(spacing: 8) {
                        ForEach(DeviceHubSection.lanItems) { section in
                            DeviceHubNavRowButton(
                                store: store,
                                section: section,
                                selected: false,
                                showChevron: true,
                                photoWallpaper: photoWallpaper,
                                onTap: { onOpenSection(section) }
                            )
                        }
                    }
                }
            }
            .hoyiReadableContentWidth(enabled: true)
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .hoyiTypeBoundary()
    }
}

private struct DeviceHubPinnedAttentionCard: View {
    let mcpPendingCount: Int
    let beanShelfPendingCount: Int
    let photoWallpaper: Bool
    let onOpenMcp: () -> Void
    let onOpenBeanShelf: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(theme.preheatAmber)
                Text(strings.bi("待你确认的局域网请求", "Pending LAN Requests"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                if mcpPendingCount > 0 {
                    Button(action: onOpenMcp) {
                        Text(strings.bi("查看 Open MCP（\(mcpPendingCount)）", "Review Open MCP (\(mcpPendingCount))"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                }
                if beanShelfPendingCount > 0 {
                    Button(action: onOpenBeanShelf) {
                        Text(strings.bi("查看 BeanShelf（\(beanShelfPendingCount)）", "Review BeanShelf (\(beanShelfPendingCount))"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

// MARK: - Shared Row Button & Mock Port Badge

private struct DeviceHubNavRowButton: View {
    @Bindable var store: AppShellStore
    let section: DeviceHubSection
    let selected: Bool
    let showChevron: Bool
    let photoWallpaper: Bool
    let onTap: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var statusDotColor: Color {
        switch section {
        case .coffee:
            return store.coffeeState == .ready ? theme.success : theme.muted
        case .scale:
            return store.scaleState == .ready ? theme.success : theme.muted
        case .camera:
            if store.isShotCameraCompanionActive {
                return store.shotCameraCompanionStatus.isRecording ? theme.alarm : theme.success
            }
            guard let cam = store.shotCaptureCoordinator else { return theme.muted }
            if cam.isRecording { return theme.alarm }
            if cam.cameraPermissionDenied { return theme.alarm }
            switch cam.mode {
            case .off:
                return theme.muted
            case .local:
                return theme.success
            case .remoteCompanion:
                if cam.activeRemoteEndpointId == nil || cam.remoteCompanionActive == false {
                    return theme.preheatAmber
                }
                return theme.success
            }
        case .beanShelf:
            guard let lan = store.lanCoordinator else { return theme.muted }
            return LanUiFormatters.statusDotColor(for: lan.beanShelfState, theme: theme)
        case .openMcp:
            guard let lan = store.lanCoordinator else { return theme.muted }
            return LanUiFormatters.statusDotColor(for: lan.openMcpState, theme: theme)
        }
    }

    private var iconTintColor: Color {
        switch section {
        case .coffee: return theme.coffee
        case .scale: return theme.weight
        case .camera: return theme.tokens.waterFlow.color
        case .beanShelf: return theme.success
        case .openMcp: return theme.pressure
        }
    }

    private var subtitleText: String {
        switch section {
        case .coffee:
            if store.coffeeState == .ready {
                return strings("home_connected")
            }
            return strings("task_shell_machine_unavailable")
        case .scale:
            if store.scaleState == .ready {
                if store.isScaleLowBattery, let pct = store.latestScaleBatteryPercent {
                    return "\(store.freshWeightText) · \(strings.bi("低电", "Low")) \(pct)%"
                }
                return store.freshWeightText
            }
            return strings("scale_disconnected")
        case .camera:
            if store.isShotCameraCompanionActive {
                return store.shotCameraCompanionStatus.isRecording
                    ? strings.bi("无线镜头录制中", "Companion REC")
                    : strings.bi("无线镜头待命中", "Companion Ready")
            }
            guard let cam = store.shotCaptureCoordinator else {
                return strings.bi("已关闭", "Off")
            }
            if cam.isRecording {
                return strings.bi("正在录拍萃取", "Recording Shot")
            }
            switch cam.mode {
            case .off:
                return strings.bi("已关闭", "Off")
            case .local:
                return store.runtimeMode == .mock
                    ? strings.bi("模拟无底镜头", "Demo Camera")
                    : strings.bi("本机 / USB-C", "Local / USB-C")
            case .remoteCompanion:
                if let name = cam.activeRemoteDisplayName {
                    return name
                }
                return strings.bi("无线镜头 · 未选", "Wireless · Unset")
            }
        case .beanShelf:
            guard let lan = store.lanCoordinator else {
                return strings.bi("已关闭", "Off")
            }
            let status = LanUiFormatters.statusLabel(for: lan.beanShelfState, strings: strings)
            if let port = lan.beanShelfBoundPort {
                return "\(status) · :\(port)"
            }
            return status
        case .openMcp:
            guard let lan = store.lanCoordinator else {
                return strings.bi("已关闭", "Off")
            }
            let status = LanUiFormatters.statusLabel(for: lan.openMcpState, strings: strings)
            if let port = lan.openMcpBoundPort {
                return "\(status) · :\(port)"
            }
            return status
        }
    }

    private var attentionBadgeCount: Int {
        switch section {
        case .coffee:
            return store.overdueMaintenanceCount
        case .scale:
            return store.isScaleLowBattery ? 1 : 0
        case .camera:
            let pendingPairs = store.lanCoordinator?.pendingShotCameraPairs.count ?? 0
            let pendingClips = store.shotCaptureCoordinator?.pendingDownloadShotIds.count ?? 0
            return pendingPairs + pendingClips
        case .beanShelf:
            return store.lanCoordinator?.pendingBeanShelfPairs.count ?? 0
        case .openMcp:
            guard let lan = store.lanCoordinator else { return 0 }
            return lan.pendingMcpPairs.count + lan.pendingProposals.count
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
                Image(systemName: section.systemImage)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(selected ? activeInk : iconTintColor)
                    .frame(width: 24, alignment: .center)

                VStack(alignment: .leading, spacing: 2) {
                    Text(DeviceHubCopy.title(for: section, strings: strings))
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
                        .foregroundStyle(Color(red: 0.10, green: 0.10, blue: 0.10))
                        .monospacedDigit()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(theme.preheatAmber))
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
        .accessibilityIdentifier(section.accessibilityIdentifier)
        .hoyiTypeBoundary()
    }
}

private struct DeviceHubMockPortBadgeView: View {
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(theme.preheatAmber)
                .frame(width: 6, height: 6)
            Text(verbatim: "\(strings.bi("模拟", "Demo")) · :\(LanWireIdentity.mockBeanShelfPort) / :\(LanWireIdentity.mockOpenMcpPort)")
                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule(style: .continuous).fill(theme.warningSurface))
        .overlay(Capsule(style: .continuous).strokeBorder(theme.warningBorder, lineWidth: 0.75))
        .hoyiTypeBoundary()
    }
}

// MARK: - Detail Host & Coffee / Scale Detail Panes

private struct DeviceHubDetailHostView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision
    let section: DeviceHubSection
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        Group {
            switch section {
            case .coffee:
                DeviceHubCoffeeDetailView(
                    store: store,
                    decision: decision,
                    photoWallpaper: photoWallpaper
                )
            case .scale:
                DeviceHubScaleDetailView(
                    store: store,
                    photoWallpaper: photoWallpaper
                )
            case .camera:
                if let cameraCoordinator = store.shotCaptureCoordinator {
                    ShotCameraSettingsView(
                        store: store,
                        coordinator: cameraCoordinator,
                        photoWallpaper: photoWallpaper
                    )
                } else {
                    DeviceHubLanLoadingPlaceholderView()
                }
            case .beanShelf:
                if let lan = store.lanCoordinator {
                    BeanShelfSyncPaneView(
                        store: store,
                        coordinator: lan,
                        photoWallpaper: photoWallpaper
                    )
                } else {
                    DeviceHubLanLoadingPlaceholderView()
                }
            case .openMcp:
                if let lan = store.lanCoordinator {
                    OpenMcpPaneView(
                        store: store,
                        coordinator: lan,
                        photoWallpaper: photoWallpaper
                    )
                } else {
                    DeviceHubLanLoadingPlaceholderView()
                }
            }
        }
        .hoyiTypeBoundary()
    }
}

private struct DeviceHubCoffeeDetailView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision
    let photoWallpaper: Bool

    @State private var selectedSubTab: Int = 0 // 0 = Connection, 1 = Machine Settings
    @State private var passwordPromptTarget: DevicePasswordPromptTarget?
    @State private var passwordErrorMessage: String?
    @State private var selectionHapticTick: Int = 0

    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedSubTab) {
                Text(strings.bi("设备连接", "Connections")).tag(0)
                Text(strings.bi("机器设置", "Machine Settings")).tag(1)
            }
            .pickerStyle(.segmented)
            .hoyiReadableContentWidth(enabled: true)
            .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .padding(.vertical, 10)
            .accessibilityIdentifier("device_hub_coffee_subtab_picker")
            .onChange(of: selectedSubTab) { _, _ in
                selectionHapticTick &+= 1
            }

            if selectedSubTab == 0 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        DeviceConnectionAlertCardsView(
                            store: store,
                            showCoffeeAlerts: true,
                            showScaleAlerts: false,
                            onPromptCoffeePassword: { addr, err in
                                openPasswordPrompt(forAddress: addr, errorMessage: err)
                            }
                        )

                        DeviceCoffeeConnectionCardView(
                            store: store,
                            photoWallpaper: photoWallpaper,
                            onPromptPassword: { addr, err in
                                openPasswordPrompt(forAddress: addr, errorMessage: err)
                            },
                            onResetPassword: { addr in
                                store.clearSavedCoffeePassword(for: addr)
                                openPasswordPrompt(forAddress: addr, errorMessage: nil)
                            }
                        )

                        MaintenanceOverviewCardView(
                            store: store,
                            photoWallpaper: photoWallpaper
                        )

                        DeviceBleScannerSectionView(
                            store: store,
                            photoWallpaper: photoWallpaper,
                            roleFilter: .coffee,
                            onPromptCoffeeDevice: { device, err in
                                passwordErrorMessage = err
                                passwordPromptTarget = DevicePasswordPromptTarget(device: device)
                            }
                        )
                    }
                    .hoyiReadableContentWidth(enabled: true)
                    .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                }
            } else {
                MachineSettingsView(store: store, decision: decision)
            }
        }
        .sheet(item: $passwordPromptTarget) { target in
            DeviceCoffeePasswordPromptSheet(
                store: store,
                device: target.device,
                initialErrorMessage: passwordErrorMessage,
                onDismiss: {
                    passwordErrorMessage = nil
                    passwordPromptTarget = nil
                }
            )
        }
        .hoyiHaptic(.selection, trigger: selectionHapticTick)
        .hoyiTypeBoundary()
    }

    private func openPasswordPrompt(forAddress address: String, errorMessage: String?) {
        guard let device = DeviceConnectionHelpers.resolveDiscoveredDevice(address: address, in: store) else {
            return
        }
        passwordErrorMessage = errorMessage
        passwordPromptTarget = DevicePasswordPromptTarget(device: device)
    }
}

private struct DeviceHubScaleDetailView: View {
    @Bindable var store: AppShellStore
    let photoWallpaper: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                DeviceConnectionAlertCardsView(
                    store: store,
                    showCoffeeAlerts: false,
                    showScaleAlerts: true,
                    onPromptCoffeePassword: { _, _ in }
                )

                DeviceScaleConnectionCardView(
                    store: store,
                    photoWallpaper: photoWallpaper
                )

                DeviceBleScannerSectionView(
                    store: store,
                    photoWallpaper: photoWallpaper,
                    roleFilter: .scale,
                    onPromptCoffeeDevice: { _, _ in }
                )
            }
            .hoyiReadableContentWidth(enabled: true)
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
        .hoyiTypeBoundary()
    }
}

private struct DeviceHubLanLoadingPlaceholderView: View {
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(strings.bi("正在准备局域网服务…", "Preparing LAN services…"))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .hoyiTypeBoundary()
    }
}

private enum DeviceHubCopy {
    static func title(for section: DeviceHubSection, strings: HoyiStrings) -> String {
        switch section {
        case .coffee:
            return strings("home_coffee")
        case .scale:
            return strings("home_scale")
        case .camera:
            return strings.bi("镜头", "Camera")
        case .beanShelf:
            return strings.bi("BeanShelf 豆仓同步", "BeanShelf Sync")
        case .openMcp:
            return strings.bi("开放 MCP 服务", "Open MCP Server")
        }
    }
}
