import HoyiData
import HoyiPresentation
import HoyiSession
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension PageBackgroundConfig {
    var isPhoto: Bool {
        if case .photo = choice { return true }
        return false
    }

    var photoId: String? {
        if case .photo(let id) = choice { return id }
        return nil
    }

    var isBackdropActive: Bool {
        choice != .solid
    }
}

/// Full-window cross-pane wallpaper layer anchored in unified window coordinates
/// so the navigation rail/bottom bar and main content share a single seamless backdrop.
private struct WallpaperBackdropLayer: View {
    let config: PageBackgroundConfig
    let loadedPhoto: UIImage?
    let windowSize: CGSize
    let theme: HoyiTheme

    var body: some View {
        ZStack {
            theme.page

            switch config.choice {
            case .solid:
                EmptyView()
            case .mist, .slate:
                if let pair = PageBackgroundConfig.gradient(for: config.choice, dark: theme.isDark) {
                    LinearGradient(
                        colors: [pair.start.color, pair.end.color],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .opacity(config.effectiveOpacity)
                }
            case .photo:
                if let loadedPhoto {
                    Image(uiImage: loadedPhoto)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: windowSize.width, height: windowSize.height)
                        .clipped()
                        .overlay(theme.page.opacity(Double(config.maskLevel) / 100.0))
                }
            }
        }
        .frame(width: windowSize.width, height: windowSize.height)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Universal adaptive shell supporting iPad Split View / landscape / portrait and iPhone
/// (including iPhone 18 Pro Max `440×956pt` portrait and `956×440pt` landscape).
/// Keeps all 6 root tabs alive in a `ZStack` without tearing down view state on switch.
struct AdaptiveRootShell: View {
    @Bindable var store: AppShellStore
    let audioPlayer: BrewFeedbackAudioPlayer
    let backupCoordinator: BackupFolderCoordinator

    @State private var showingExtraction: Bool = false
    @State private var showingScaleConnectionSheet: Bool = false
    @State private var showingBarStandby: Bool = false
    @State private var barStandbyDisplayMode: BarStandbyDisplayMode = .bright
    @State private var barStandbyIdleResetNonce: Int = 0
    @State private var pendingIntentOpenAiLatestShot: Bool = false
    @State private var loadedWallpaperImage: UIImage?
    @State private var loadedWallpaperCacheKey: String?
    @State private var wallpaperPhotoUnavailable: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.scenePhase) private var scenePhase

    private var mustDismissBarStandby: Bool {
        BarStandbyPolicy.mustDismiss(
            hasBlockingAlarm: store.hasBlockingAlarm,
            controlUnresponsive: store.controlUnresponsive,
            isShotActiveOrUnsettled: store.isShotActiveOrUnsettled
                || store.manualShotActive
                || store.rightLeverAutoActive
                || store.scalePreflight,
            hasSafetyRecoveryBanner: store.machineRecoveryGuide != nil
                || store.isTareUnknownActive
                || store.shotState == .outcomeUnknown
                || store.liveShotRecoveryPending
        )
    }

    private struct StandbyIdleSyncKey: Equatable {
        let visible: Bool
        let isForeground: Bool
        let coffeeState: DeviceState
        let sleepRaw: Int?
        let keepAwake: Bool
    }

    private var standbyIdleSyncKey: StandbyIdleSyncKey {
        StandbyIdleSyncKey(
            visible: barStandbyVisible,
            isForeground: scenePhase == .active,
            coffeeState: store.coffeeState,
            sleepRaw: store.sleepRaw,
            keepAwake: store.keepScreenAwakeEnabled
        )
    }

    private struct CupWakeArmSyncKey: Equatable {
        let visible: Bool
        let enabled: Bool
    }

    private var cupWakeArmSyncKey: CupWakeArmSyncKey {
        CupWakeArmSyncKey(
            visible: barStandbyVisible,
            enabled: store.baristaPresenceSettings.barStandbyCupWakeEnabled
        )
    }

    private var barStandbyVisible: Bool {
        showingBarStandby && !mustDismissBarStandby
    }

    private var preheatRailEtaInlineText: String? {
        store.preheatEtaSnapshot.railInlineStatusText(language: store.language)
    }

    private var wallpaperLoadKey: String {
        guard let photoId = store.pageBackgroundConfig.photoId else {
            return "none"
        }
        return "\(store.sandbox.rootDirectory.path)|\(photoId)"
    }

    private var activeWallpaperImage: UIImage? {
        loadedWallpaperCacheKey == wallpaperLoadKey ? loadedWallpaperImage : nil
    }

    private var hasRenderedPhotoBackdrop: Bool {
        store.pageBackgroundConfig.isPhoto && activeWallpaperImage != nil
    }

    var body: some View {
        GeometryReader { geometry in
            let leadingInset = Double(geometry.safeAreaInsets.leading)
            let trailingInset = Double(geometry.safeAreaInsets.trailing)
            let topInset = Double(geometry.safeAreaInsets.top)
            let bottomInset = Double(geometry.safeAreaInsets.bottom)
            // Resolve navigation/two-pane from the full logical window dimensions (matching Android
            // `windowWidthDp` / `windowHeightDp` and preserving two-pane layout while the soft keyboard
            // is visible so iPhone landscape text fields never tear down and lose focus), while deducting
            // horizontal safe-area insets + rail for chart width.
            let fullWindowWidth = Double(geometry.size.width) + leadingInset + trailingInset
            let fullWindowHeight = Double(geometry.size.height) + topInset + bottomInset
            let isPortrait = fullWindowHeight >= fullWindowWidth
            let isNarrow = HoyiFontPolicy.isNarrowViewport(windowWidth: fullWindowWidth)
            let decision = TaskLayoutMetrics.resolve(
                windowWidth: fullWindowWidth,
                availableHeight: fullWindowHeight,
                portrait: isPortrait,
                smallestScreenWidth: min(fullWindowWidth, fullWindowHeight),
                horizontalSafeAreaInsets: leadingInset + trailingInset
            )

            Group {
                if decision.navigation == .rail {
                    railShell(decision: decision).hoyiTypeBoundary()
                } else {
                    bottomBarShell(decision: decision, isNarrow: isNarrow).hoyiTypeBoundary()
                }
            }
            .hoyiTypeBoundary()
            .environment(\.hoyiIsPortrait, isPortrait)
            .environment(\.hoyiIsNarrow, isNarrow)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(alignment: .topLeading) {
                WallpaperBackdropLayer(
                    config: store.pageBackgroundConfig,
                    loadedPhoto: activeWallpaperImage,
                    windowSize: CGSize(
                        width: max(1, CGFloat(fullWindowWidth)),
                        height: max(1, CGFloat(fullWindowHeight))
                    ),
                    theme: theme
                )
                .ignoresSafeArea()
            }
            .hoyiTypeBoundary()
            .overlay {
                if barStandbyVisible {
                    BarStandbyDashboardView(
                        store: store,
                        decision: decision,
                        displayMode: barStandbyDisplayMode,
                        mustDismiss: mustDismissBarStandby,
                        isForegroundActive: scenePhase == .active,
                        idleResetNonce: barStandbyIdleResetNonce,
                        onRequestEnterDim: { enterBarStandbyDim() },
                        onWakeTrigger: { trigger in handleBarStandbyWake(trigger: trigger) },
                        onExit: { closeBarStandbyAndRestoreBrightness() }
                    )
                    .transition(.opacity)
                    .zIndex(50)
                }
            }
            .hoyiTypeBoundary()
            .onAppear {
                bindAppIntentBridge()
                store.updateAppSceneActive(scenePhase == .active)
                syncCupWakeArming()
                syncBarStandbyIdleTimer()
            }
            .onDisappear {
                store.screenBrightnessController.restoreIfNeeded()
                store.disarmCupWake()
            }
            .task(id: wallpaperLoadKey) {
                await reloadWallpaperImageIfNeeded()
            }
            .onChange(of: scenePhase) { _, newPhase in
                store.updateAppSceneActive(newPhase == .active)
                if newPhase != .active {
                    store.screenBrightnessController.restoreIfNeeded()
                    if barStandbyDisplayMode == .dimmed {
                        barStandbyDisplayMode = .bright
                    }
                }
                barStandbyIdleResetNonce &+= 1
            }
            .onChange(of: mustDismissBarStandby) { _, blocked in
                if blocked {
                    handleBarStandbyWake(trigger: .safetyMustDismiss)
                }
            }
            .onChange(of: showingBarStandby) { _, visible in
                if !visible {
                    store.screenBrightnessController.restoreIfNeeded()
                    barStandbyDisplayMode = .bright
                    store.disarmCupWake()
                }
            }
            .onChange(of: cupWakeArmSyncKey) { _, _ in
                syncCupWakeArming()
            }
            .onChange(of: store.runtimeMode) { _, _ in
                store.screenBrightnessController.restoreIfNeeded()
                barStandbyDisplayMode = .bright
                barStandbyIdleResetNonce &+= 1
                syncCupWakeArming()
            }
            .onChange(of: store.sleepRaw) { oldSleep, newSleep in
                if barStandbyVisible && oldSleep == 1 && newSleep == 0 {
                    handleBarStandbyWake(trigger: .machineAwoke)
                }
            }
            .onChange(of: store.cupWakeTriggerNonce) { _, _ in
                guard barStandbyVisible,
                      case .cupPlaced = store.cupWakeTriggerEvent else {
                    return
                }
                // `AppShellStore.evaluateBarStandbyCupWake` already plays `.cupWake` chime + haptic
                // atomically when bumping `cupWakeTriggerNonce`; do not play a duplicate cue here.
                handleBarStandbyWake(trigger: .cupPlaced)
            }
            .onChange(of: standbyIdleSyncKey) { oldKey, newKey in
                if oldKey.visible != newKey.visible {
                    dismissKeyboard()
                }
                syncBarStandbyIdleTimer()
            }
            .onChange(of: store.isBootstrapped) { _, bootstrapped in
                if bootstrapped && pendingIntentOpenAiLatestShot {
                    pendingIntentOpenAiLatestShot = false
                    openAiForLatestShotFromIntent()
                }
            }
            .onChange(of: store.shotState) { _, newState in
                if newState == .starting || newState == .running || newState == .stopRequested || newState == .outcomeUnknown {
                    closeBarStandbyAndRestoreBrightness()
                    showingScaleConnectionSheet = false
                    store.closeAiWorkbench()
                    store.closeMcpEditorHandoff()
                    store.dismissLanFullSyncPairing()
                    store.dismissPendingShotCameraPairPayload()
                    showingExtraction = true
                }
            }
            .onChange(of: store.isShotActiveOrUnsettled) { _, active in
                if active {
                    closeBarStandbyAndRestoreBrightness()
                    showingScaleConnectionSheet = false
                    store.closeAiWorkbench()
                    store.closeMcpEditorHandoff()
                    store.dismissLanFullSyncPairing()
                    store.dismissPendingShotCameraPairPayload()
                }
            }
            .onChange(of: store.selectedDestination) { _, _ in
                dismissKeyboard()
            }
            .onChange(of: showingExtraction) { _, _ in
                dismissKeyboard()
            }
            .onChange(of: store.activeAiWorkbenchRequest?.id) { _, _ in
                dismissKeyboard()
            }
            .onChange(of: store.activeMcpEditorHandoffRequest?.id) { _, _ in
                dismissKeyboard()
            }
            .sheet(isPresented: $showingScaleConnectionSheet) {
                NavigationStack {
                    DeviceConnectionView(store: store, decision: decision, presentedInSheet: true)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(strings("island_pop_close")) {
                                    showingScaleConnectionSheet = false
                                }
                            }
                        }
                }
            }
            .sheet(
                item: $store.activeAiWorkbenchRequest,
                onDismiss: {
                    store.closeAiWorkbench()
                }
            ) { request in
                if let coordinator = store.aiCoordinator {
                    AiWorkbenchView(
                        store: store,
                        coordinator: coordinator,
                        request: request
                    )
                    .scrollIndicators(HoyiMotion.isDisabledForUITests ? .hidden : .automatic)
                    .aiPagePresentationSizing()
                } else {
                    AiWorkbenchBootstrapFallbackView {
                        store.closeAiWorkbench()
                    }
                    .aiPagePresentationSizing()
                }
            }
            .sheet(
                item: $store.activeMcpEditorHandoffRequest,
                onDismiss: {
                    store.closeMcpEditorHandoff()
                    store.consumePendingCurveAiHandoffIfNeeded()
                }
            ) { mcpRequest in
                AiEditorHandoffSheetHost(
                    store: store,
                    request: mcpRequest.handoff,
                    source: .openMcp(clientName: mcpRequest.clientName),
                    onDismiss: {
                        store.closeMcpEditorHandoff()
                    }
                )
                .scrollIndicators(HoyiMotion.isDisabledForUITests ? .hidden : .automatic)
            }
            .sheet(
                item: $store.pendingLanFullSyncPairRequest,
                onDismiss: {
                    store.dismissLanFullSyncPairing()
                }
            ) { request in
                LanFullSyncPairSheet(
                    store: store,
                    prefill: request.prefill,
                    onDismiss: {
                        store.dismissLanFullSyncPairing()
                    }
                )
            }
            .sheet(
                isPresented: Binding(
                    get: { store.pendingShotCameraPairPayload != nil && store.shotCaptureCoordinator != nil },
                    set: { presented in
                        if !presented {
                            store.dismissPendingShotCameraPairPayload()
                        }
                    }
                ),
                onDismiss: {
                    store.dismissPendingShotCameraPairPayload()
                }
            ) {
                if let payload = store.pendingShotCameraPairPayload,
                   let coordinator = store.shotCaptureCoordinator {
                    ShotCameraPairSheet(
                        store: store,
                        coordinator: coordinator,
                        prefill: payload,
                        onDismiss: {
                            store.dismissPendingShotCameraPairPayload()
                        }
                    )
                    .hoyiTypeBoundary()
                }
            }
        }
    }

    private func reloadWallpaperImageIfNeeded() async {
        guard let photoId = store.pageBackgroundConfig.photoId else {
            loadedWallpaperImage = nil
            loadedWallpaperCacheKey = nil
            wallpaperPhotoUnavailable = false
            return
        }
        let targetSandbox = store.sandbox
        let targetKey = "\(targetSandbox.rootDirectory.path)|\(photoId)"
        if loadedWallpaperCacheKey == targetKey, loadedWallpaperImage != nil {
            wallpaperPhotoUnavailable = false
            return
        }

        // Clear any previous sandbox/photo immediately before async decode so it never flashes across switches.
        loadedWallpaperImage = nil
        loadedWallpaperCacheKey = nil
        wallpaperPhotoUnavailable = false

        let loaded = await Task.detached(priority: .userInitiated) {
            WallpaperImageNormalizer.loadImage(id: photoId, in: targetSandbox)
        }.value

        guard !Task.isCancelled, wallpaperLoadKey == targetKey else { return }
        loadedWallpaperImage = loaded
        loadedWallpaperCacheKey = loaded == nil ? nil : targetKey
        wallpaperPhotoUnavailable = (loaded == nil)
    }

    private func dismissKeyboard() {
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    private func bindAppIntentBridge() {
        #if canImport(AppIntents)
        AppIntentLiveBridge.shared.bind(
            store: store,
            openAiForLatestShot: {
                if store.isBootstrapped {
                    openAiForLatestShotFromIntent()
                } else {
                    pendingIntentOpenAiLatestShot = true
                }
            }
        )
        #endif
    }

    private func openAiForLatestShotFromIntent() {
        closeBarStandbyAndRestoreBrightness()
        showingScaleConnectionSheet = false
        if let latestEnded = store.historyEntries.first(where: { $0.status == .ended }) {
            store.openAiDeepAnalysis(forShotId: latestEnded.id)
        } else {
            store.openAiWorkbench()
        }
    }

    private func enterBarStandbyDim() {
        guard barStandbyVisible,
              scenePhase == .active,
              !mustDismissBarStandby else {
            return
        }
        barStandbyDisplayMode = .dimmed
        store.screenBrightnessController.enterDim()
    }

    private func closeBarStandbyAndRestoreBrightness() {
        store.screenBrightnessController.restoreIfNeeded()
        barStandbyDisplayMode = .bright
        showingBarStandby = false
        store.disarmCupWake()
    }

    private func syncCupWakeArming() {
        if barStandbyVisible && store.baristaPresenceSettings.barStandbyCupWakeEnabled {
            store.armCupWake()
        } else {
            store.disarmCupWake()
        }
    }

    private func handleBarStandbyWake(trigger: BarStandbyWakeTrigger) {
        let action = BarStandbyDimPolicy.wakeAction(
            currentMode: barStandbyDisplayMode,
            trigger: trigger,
            cupWakeDestination: store.baristaPresenceSettings.barStandbyCupWakeDestination
        )
        switch action {
        case .none:
            break
        case .brightenToStandby:
            store.screenBrightnessController.restoreIfNeeded()
            barStandbyDisplayMode = .bright
            barStandbyIdleResetNonce &+= 1
            if barStandbyVisible && store.baristaPresenceSettings.barStandbyCupWakeEnabled {
                store.armCupWake()
            }
        case .exitStandby(let destination):
            closeBarStandbyAndRestoreBrightness()
            store.selectDestination(.brew)
            switch destination {
            case .home:
                showingExtraction = false
            case .extraction:
                showingExtraction = true
            }
        case .forceDismissSafety:
            closeBarStandbyAndRestoreBrightness()
        }
    }

    private func syncBarStandbyIdleTimer() {
        #if canImport(UIKit)
        if barStandbyVisible {
            let shouldKeepAwake = BarStandbyPolicy.shouldKeepScreenAwake(
                isStandbyVisible: true,
                keepScreenAwakeEnabled: store.keepScreenAwakeEnabled,
                isForeground: scenePhase == .active,
                baseShouldDisableIdleTimer: store.shouldDisableIdleTimer
            )
            if UIApplication.shared.isIdleTimerDisabled != shouldKeepAwake {
                UIApplication.shared.isIdleTimerDisabled = shouldKeepAwake
            }
        } else {
            store.syncIdleTimer()
        }
        #endif
    }

    // MARK: - Landscape Rail Shell (iPad Landscape & iPhone 18 Pro Max Landscape)

    private static let railScaleCardHeight: CGFloat = 80

    private func railShell(decision: TaskLayoutDecision) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: decision.compactHome ? 2 : 10) {
                if store.runtimeMode == .mock {
                    mockPill
                        .padding(.top, decision.compactHome ? 0 : 2)
                }

                if decision.compactHome {
                    // Compact short-landscape rail keeps PreheatShellStatusCard pinned at top (`0pt` minY delta).
                    PreheatShellStatusCard(
                        snapshot: store.preheatSnapshot,
                        coffeeState: store.coffeeState,
                        sleepRaw: store.sleepRaw,
                        isBrewing: store.isNavigationLocked,
                        variant: .rail,
                        compact: true,
                        etaInlineText: preheatRailEtaInlineText,
                        onAction: { Task { await store.handleStatusCardAction() } }
                    )
                }

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: !HoyiMotion.isDisabledForUITests && decision.compactHome) {
                        VStack(spacing: decision.compactHome ? 0 : 8) {
                            ForEach(store.visiblePrimaryDestinations, id: \.self) { destination in
                                railTabButton(destination, compact: decision.compactHome)
                                    .id(destination)
                            }

                            HoyiHairlineDivider()
                                .padding(.horizontal, decision.compactHome ? 8 : 12)
                                .padding(.vertical, decision.compactHome ? 2 : 10)

                            ForEach(store.visibleToolDestinations, id: \.self) { destination in
                                railTabButton(destination, compact: decision.compactHome)
                                    .id(destination)
                            }
                        }
                        .padding(.top, decision.compactHome ? 0 : 6)
                        .padding(.bottom, decision.compactHome ? 0 : 8)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicators(HoyiMotion.isDisabledForUITests ? .hidden : (decision.compactHome ? .visible : .automatic))
                    .frame(maxHeight: .infinity)
                    .accessibilityIdentifier("nav_rail_scroll")
                    .onChange(of: store.selectedDestination) { _, destination in
                        withAnimation(HoyiMotion.quickFade) {
                            proxy.scrollTo(destination, anchor: .center)
                        }
                    }
                }

                if !decision.compactHome {
                    // Non-compact Rail bottom dock: strictly fixed heights so `preheat_rail_card.minY`
                    // maintains a strict 0pt delta across `.standby`/`.warming`, scale updates, and tab switches.
                    PreheatShellStatusCard(
                        snapshot: store.preheatSnapshot,
                        coffeeState: store.coffeeState,
                        sleepRaw: store.sleepRaw,
                        isBrewing: store.isNavigationLocked,
                        variant: .rail,
                        compact: false,
                        etaInlineText: preheatRailEtaInlineText,
                        onAction: { Task { await store.handleStatusCardAction() } }
                    )

                    railScaleStatusCard
                }
            }
            .padding(.horizontal, decision.compactHome ? 6 : 10)
            .padding(.top, decision.compactHome ? 2 : 12)
            .padding(.bottom, decision.compactHome ? 2 : 12)
            .frame(width: CGFloat(decision.railWidthPt))
            .frame(maxHeight: .infinity)
            .hoyiChromeMaterial(
                photoWallpaper: hasRenderedPhotoBackdrop,
                backdropActive: store.pageBackgroundConfig.isBackdropActive,
                edges: [.leading, .top, .bottom]
            )
            .overlay(alignment: .trailing) {
                HoyiHairlineDivider(axis: .vertical)
            }

            VStack(spacing: 0) {
                bannerStack.hoyiTypeBoundary()
                tabBodyHost(decision: decision).hoyiTypeBoundary()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Fixed-height (`80pt`) compact scale telemetry card docked below `PreheatShellStatusCard` on wide Rail.
    private var railScaleStatusCard: some View {
        let connected = store.scaleState == .ready
        let cardShape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
        return Button {
            if store.isNavigationLocked {
                return
            } else if store.navigationVisibility.isVisible(.scale) {
                store.selectDestination(.scale)
            } else {
                showingScaleConnectionSheet = true
            }
        } label: {
            VStack(alignment: .center, spacing: 4) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(connected ? theme.success : theme.muted)
                        .frame(width: 7, height: 7)
                    Text(strings.bi("电子秤", "Scale"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .allowsTightening(true)
                }
                .frame(maxWidth: .infinity, alignment: .center)

                Text(connected ? store.freshWeightText : strings.bi("未连接", "Offline"))
                    .hoyiNumericReadout(.auxiliary, weightOverride: 700, rounded: true)
                    .foregroundStyle(connected ? theme.weight : theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .allowsTightening(true)

                Text(connected
                    ? (store.latestScaleBatteryPercent.map { "\($0)%" } ?? strings("home_connected"))
                    : strings.bi("点击连接", "Tap to link"))
                    .hoyiTypography(.navBottomLabel, weightOverride: 400, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(7)
            .frame(maxWidth: .infinity, minHeight: Self.railScaleCardHeight, maxHeight: Self.railScaleCardHeight, alignment: .center)
            .background(cardShape.fill(theme.surface))
            .overlay(cardShape.strokeBorder(theme.cardBorderStroke, lineWidth: 0.5))
        }
        .buttonStyle(.hoyiChrome)
        .disabled(store.isNavigationLocked)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            connected
                ? "\(strings.bi("电子秤", "Scale")) \(store.freshWeightText)"
                : "\(strings("scale_disconnected")) · \(strings.bi("点击连接", "Tap to link"))"
        )
        .accessibilityIdentifier("nav_rail_scale_status_card")
    }

    // MARK: - Portrait / Narrow Bottom-Bar Shell (iPad Portrait, Split View, iPhone 18 Pro Max Portrait)

    private func bottomBarShell(decision: TaskLayoutDecision, isNarrow: Bool) -> some View {
        VStack(spacing: 0) {
            topChromeBar.hoyiTypeBoundary()
            bannerStack.hoyiTypeBoundary()
            tabBodyHost(decision: decision).hoyiTypeBoundary()
            bottomTabBar(isNarrow: isNarrow).hoyiTypeBoundary()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var topChromeBar: some View {
        HStack(spacing: 8) {
            Text(destinationLabel(store.selectedDestination, forBottomBar: true))
                .hoyiTypography(.section, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.ink)
                .lineLimit(1)

            Spacer(minLength: 8)

            PreheatShellStatusCard(
                snapshot: store.preheatSnapshot,
                coffeeState: store.coffeeState,
                sleepRaw: store.sleepRaw,
                isBrewing: store.isNavigationLocked,
                variant: .compactChip,
                etaInlineText: preheatRailEtaInlineText,
                onAction: { Task { await store.handleStatusCardAction() } }
            )

            if store.runtimeMode == .mock {
                mockPill
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(minHeight: 48)
        .hoyiChromeMaterial(
            photoWallpaper: hasRenderedPhotoBackdrop,
            backdropActive: store.pageBackgroundConfig.isBackdropActive,
            edges: [.top, .horizontal]
        )
        .overlay(alignment: .bottom) {
            HoyiHairlineDivider()
        }
    }

    private func bottomTabBar(isNarrow: Bool) -> some View {
        HStack(spacing: isNarrow ? 2 : 6) {
            ForEach(store.visibleAllDestinations, id: \.self) { destination in
                bottomTabButton(destination, isNarrow: isNarrow)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, isNarrow ? 4 : 16)
        .padding(.top, 4)
        .padding(.bottom, 4)
        .hoyiChromeMaterial(
            photoWallpaper: hasRenderedPhotoBackdrop,
            backdropActive: store.pageBackgroundConfig.isBackdropActive,
            edges: [.bottom, .horizontal]
        )
        .overlay(alignment: .top) {
            HoyiHairlineDivider()
        }
    }

    // MARK: - Banners (Never Toast for safety/mode alerts; always opaque for wallpaper legibility)

    @ViewBuilder
    private var bannerStack: some View {
        if let message = store.statusBannerMessage {
            HStack(spacing: 8) {
                Text(message)
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)

                Spacer(minLength: 8)

                Button {
                    store.dismissStatusBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.ink)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiChrome)
                .accessibilityLabel(strings("auto_preheat_dismiss"))
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .background(theme.surface)
            .overlay(alignment: .bottom) {
                HoyiHairlineDivider()
            }
        }
    }

    private var mockPill: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(theme.preheatAmber)
                .frame(width: 6, height: 6)
            Text(strings.bi("模拟沙盒", "Demo"))
                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.ink)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule(style: .continuous).fill(theme.warningSurface))
        .overlay(Capsule(style: .continuous).strokeBorder(theme.warningBorder.opacity(0.75), lineWidth: 0.5))
        .accessibilityLabel(strings("mock_runtime_sample_notice"))
    }

    // MARK: - Persistent 6-Tab Host (Keep-Alive ZStack)

    private func tabBodyHost(decision: TaskLayoutDecision) -> some View {
        ZStack {
            ForEach(TaskNavigationModel.all, id: \.self) { destination in
                let active = store.selectedDestination == destination
                tabPlaceholderView(for: destination, decision: decision)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(active ? 1 : 0)
                    .allowsHitTesting(active)
                    .zIndex(active ? 1 : 0)
                    .offset(x: active ? 0 : 10_000)
                    .accessibilityHidden(!active)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func tabPlaceholderView(for destination: TaskDestination, decision: TaskLayoutDecision) -> some View {
        switch destination {
        case .brew:
            if showingExtraction {
                ExtractionView(
                    store: store,
                    decision: decision,
                    onBackToHome: { showingExtraction = false }
                )
            } else {
                HomeView(
                    store: store,
                    decision: decision,
                    onOpenExtraction: { showingExtraction = true },
                    onOpenStandbyDashboard: {
                        if !mustDismissBarStandby {
                            barStandbyDisplayMode = .bright
                            barStandbyIdleResetNonce &+= 1
                            showingBarStandby = true
                        }
                    }
                )
            }
        case .curves:
            CurvesM1PickerView(store: store, decision: decision)
        case .history:
            HistoryListAndDetailView(store: store, decision: decision)
        case .beans:
            BeansWorkbenchView(store: store, layout: decision)
        case .scale:
            DeviceHubWorkbenchView(store: store, decision: decision)
        case .settings:
            AppSettingsM1View(
                store: store,
                decision: decision,
                audioPlayer: audioPlayer,
                backupCoordinator: backupCoordinator,
                loadedWallpaperImage: activeWallpaperImage,
                wallpaperPhotoUnavailable: wallpaperPhotoUnavailable
            )
        }
    }

    // MARK: - Tab Buttons

    private func railTabButton(_ destination: TaskDestination, compact: Bool) -> some View {
        let active = store.selectedDestination == destination
        let locked = store.isNavigationLocked && !active
        let label = destinationLabel(destination, forBottomBar: false)
        let activeFill: Color = theme.isStudio ? theme.primary : theme.selected
        let activeForeground: Color = theme.isStudio ? theme.onPrimary : theme.ink
        let attentionCount = destination == .scale ? store.lanPendingAttentionCount : 0
        return Button {
            store.selectDestination(destination)
        } label: {
            VStack(spacing: compact ? 1 : 5) {
                Image(systemName: destinationIcon(destination, active: active))
                    .font(.system(size: compact ? 15 : 19, weight: active ? .bold : .regular))
                    .frame(height: compact ? 18 : 22)
                    .overlay(alignment: .topTrailing) {
                        if attentionCount > 0 {
                            tabAttentionBadge(count: attentionCount)
                                .offset(x: 10, y: -5)
                        }
                    }
                Text(label)
                    .hoyiTypography(compact ? .navBottomLabel : .navRailCompactLabel, weightOverride: active ? 700 : 500, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .allowsTightening(true)
            }
            .foregroundStyle(locked ? theme.onDisabled : (active ? activeForeground : theme.muted))
            .padding(.vertical, compact ? 0 : 7)
            .frame(maxWidth: .infinity)
            .frame(minHeight: compact ? 48 : 56)
            .frame(height: compact ? 48 : nil)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            .background(
                RoundedRectangle(cornerRadius: compact ? theme.innerCellRadius : 14, style: .continuous)
                    .fill(active ? activeFill : Color.clear)
            )
        }
        .buttonStyle(.hoyiChrome(scaleOnPress: false))
        .accessibilityLabel(locked ? strings.format("extraction_nav_locked", label) : label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("nav_rail_\(destination.rawValue)")
    }

    private func bottomTabButton(_ destination: TaskDestination, isNarrow: Bool) -> some View {
        let active = store.selectedDestination == destination
        let locked = store.isNavigationLocked && !active
        let label = destinationLabel(destination, forBottomBar: true)
        let activeTint = theme.isStudio ? theme.ink : theme.primary
        let attentionCount = destination == .scale ? store.lanPendingAttentionCount : 0
        return Button {
            store.selectDestination(destination)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: destinationIcon(destination, active: active))
                    .font(.system(size: 18, weight: active ? .bold : .regular))
                    .frame(height: 22)
                    .overlay(alignment: .topTrailing) {
                        if attentionCount > 0 {
                            tabAttentionBadge(count: attentionCount)
                                .offset(x: 10, y: -5)
                        }
                    }
                Text(label)
                    .hoyiTypography(.navBottomLabel, weightOverride: active ? 700 : 500, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .allowsTightening(true)
            }
            .foregroundStyle(locked ? theme.onDisabled : (active ? activeTint : theme.muted))
            .padding(.horizontal, isNarrow ? 2 : 6)
            .frame(maxWidth: isNarrow ? .infinity : 112)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            .background(
                Capsule(style: .continuous)
                    .fill(active ? (theme.isStudio ? theme.selected.opacity(0.65) : theme.primary.opacity(theme.isDark ? 0.16 : 0.10)) : Color.clear)
                    .padding(.horizontal, isNarrow ? 2 : 6)
                    .padding(.vertical, 2)
            )
        }
        .buttonStyle(.hoyiChrome(scaleOnPress: false))
        .accessibilityLabel(locked ? strings.format("extraction_nav_locked", label) : label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("nav_bottom_\(destination.rawValue)")
    }

    private func tabAttentionBadge(count: Int) -> some View {
        Text(count > 9 ? "9+" : "\(count)")
            .font(.system(size: 10, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Color(red: 0.10, green: 0.10, blue: 0.10))
            .padding(.horizontal, 4.5)
            .frame(minWidth: 16, minHeight: 16)
            .background(Capsule(style: .continuous).fill(theme.preheatAmber))
            .allowsHitTesting(false)
            .accessibilityIdentifier("nav_scale_pending_badge")
    }

    private func destinationLabel(_ destination: TaskDestination, forBottomBar: Bool) -> String {
        switch destination {
        case .brew: return strings(forBottomBar ? "task_home_tab" : "ui_brew")
        case .curves: return strings("ui_curves")
        case .history: return strings("ui_history")
        case .beans: return strings("ui_beans")
        case .scale: return strings(forBottomBar ? "task_scale_bottom_tab" : "task_scale_studio_tab")
        case .settings: return strings("ui_settings")
        }
    }

    private func destinationIcon(_ destination: TaskDestination, active: Bool) -> String {
        switch destination {
        case .brew: return active ? "cup.and.saucer.fill" : "cup.and.saucer"
        case .curves: return "waveform.path.ecg"
        case .history: return "clock.arrow.circlepath"
        case .beans: return active ? "leaf.fill" : "leaf"
        case .scale: return active ? "cpu.fill" : "cpu"
        case .settings: return active ? "gearshape.fill" : "gearshape"
        }
    }
}
