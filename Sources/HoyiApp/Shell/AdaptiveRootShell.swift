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
    @State private var loadedWallpaperImage: UIImage?
    @State private var loadedWallpaperCacheKey: String?
    @State private var wallpaperPhotoUnavailable: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var wallpaperLoadKey: String {
        guard let photoId = store.pageBackgroundConfig.photoId else {
            return "none"
        }
        return "\(store.sandbox.rootDirectory.path)|\(photoId)"
    }

    private var hasRenderedPhotoBackdrop: Bool {
        store.pageBackgroundConfig.isPhoto && loadedWallpaperImage != nil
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
            let decision = TaskLayoutMetrics.resolve(
                windowWidth: fullWindowWidth,
                availableHeight: fullWindowHeight,
                portrait: isPortrait,
                smallestScreenWidth: min(fullWindowWidth, fullWindowHeight),
                horizontalSafeAreaInsets: leadingInset + trailingInset
            )

            Group {
                if decision.navigation == .rail {
                    railShell(decision: decision)
                } else {
                    bottomBarShell(decision: decision)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(alignment: .topLeading) {
                WallpaperBackdropLayer(
                    config: store.pageBackgroundConfig,
                    loadedPhoto: loadedWallpaperImage,
                    windowSize: CGSize(
                        width: max(1, CGFloat(fullWindowWidth)),
                        height: max(1, CGFloat(fullWindowHeight))
                    ),
                    theme: theme
                )
                .ignoresSafeArea()
            }
            .task(id: wallpaperLoadKey) {
                await reloadWallpaperImageIfNeeded()
            }
            .onChange(of: store.shotState) { _, newState in
                if newState == .starting || newState == .running || newState == .stopRequested || newState == .outcomeUnknown {
                    showingExtraction = true
                }
            }
            .onChange(of: store.selectedDestination) { _, _ in
                dismissKeyboard()
            }
            .onChange(of: showingExtraction) { _, _ in
                dismissKeyboard()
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

        let loaded = await Task.detached(priority: .userInitiated) {
            WallpaperImageNormalizer.loadImage(id: photoId, in: targetSandbox)
        }.value

        guard !Task.isCancelled, wallpaperLoadKey == targetKey else { return }
        loadedWallpaperImage = loaded
        loadedWallpaperCacheKey = loaded == nil ? nil : targetKey
        wallpaperPhotoUnavailable = (loaded == nil)
    }

    @ViewBuilder
    private var navigationChromeBackground: some View {
        if hasRenderedPhotoBackdrop {
            ZStack {
                theme.page.opacity(PageBackgroundConfig.photoScrimAlpha)
                Rectangle().fill(.ultraThinMaterial)
                theme.surface.opacity(0.84)
            }
        } else if store.pageBackgroundConfig.isBackdropActive {
            theme.surface.opacity(0.68)
        } else {
            theme.surface
        }
    }

    private func dismissKeyboard() {
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    // MARK: - Landscape Rail Shell (iPad Landscape & iPhone 18 Pro Max Landscape)

    private func railShell(decision: TaskLayoutDecision) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: decision.compactHome ? 4 : 8) {
                if store.runtimeMode == .mock {
                    mockPill
                        .padding(.top, 2)
                }

                // Opaque fixed-geometry card (strict 0pt invariant across states & wallpapers).
                PreheatShellStatusCard(
                    snapshot: store.preheatSnapshot,
                    coffeeState: store.coffeeState,
                    sleepRaw: store.sleepRaw,
                    isBrewing: store.isNavigationLocked,
                    variant: .rail,
                    onAction: { Task { await store.handleStatusCardAction() } }
                )

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: decision.compactHome) {
                        VStack(spacing: decision.compactHome ? 2 : 6) {
                            ForEach(store.visiblePrimaryDestinations, id: \.self) { destination in
                                railTabButton(destination, compact: decision.compactHome)
                                    .id(destination)
                            }

                            Divider()
                                .background(theme.border)
                                .padding(.horizontal, 8)
                                .padding(.vertical, decision.compactHome ? 2 : 4)

                            ForEach(store.visibleToolDestinations, id: \.self) { destination in
                                railTabButton(destination, compact: decision.compactHome)
                                    .id(destination)
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .accessibilityIdentifier("nav_rail_scroll")
                    .onChange(of: store.selectedDestination) { _, destination in
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(destination, anchor: .center)
                        }
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, decision.compactHome ? 4 : 8)
            .frame(width: CGFloat(decision.railWidthPt))
            .frame(maxHeight: .infinity)
            .background {
                navigationChromeBackground
                    .ignoresSafeArea(edges: [.leading, .top, .bottom])
            }
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(theme.border)
                    .frame(width: 1)
            }

            VStack(spacing: 0) {
                bannerStack
                tabBodyHost(decision: decision)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Portrait / Narrow Bottom-Bar Shell (iPad Portrait, Split View, iPhone 18 Pro Max Portrait)

    private func bottomBarShell(decision: TaskLayoutDecision) -> some View {
        VStack(spacing: 0) {
            topChromeBar
            bannerStack
            tabBodyHost(decision: decision)
            bottomTabBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var topChromeBar: some View {
        HStack(spacing: 8) {
            Text(destinationLabel(store.selectedDestination, forBottomBar: true))
                .hoyiTypography(.section, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .lineLimit(1)

            Spacer(minLength: 8)

            PreheatShellStatusCard(
                snapshot: store.preheatSnapshot,
                coffeeState: store.coffeeState,
                sleepRaw: store.sleepRaw,
                isBrewing: store.isNavigationLocked,
                variant: .compactChip,
                onAction: { Task { await store.handleStatusCardAction() } }
            )

            if store.runtimeMode == .mock {
                mockPill
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(minHeight: 48)
        .background {
            navigationChromeBackground
                .ignoresSafeArea(edges: [.top, .horizontal])
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.border)
                .frame(height: 1)
        }
    }

    private var bottomTabBar: some View {
        HStack(spacing: 2) {
            ForEach(store.visibleAllDestinations, id: \.self) { destination in
                bottomTabButton(destination)
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 4)
        .background {
            navigationChromeBackground
                .ignoresSafeArea(edges: [.bottom, .horizontal])
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(theme.border)
                .frame(height: 1)
        }
    }

    // MARK: - Banners (Never Toast for safety/mode alerts; always opaque for wallpaper legibility)

    @ViewBuilder
    private var bannerStack: some View {
        VStack(spacing: 0) {
            if store.runtimeMode == .mock {
                HStack(spacing: 8) {
                    Text("MOCK")
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                        .foregroundStyle(theme.onPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(theme.preheatAmber))

                    Text(strings("mock_runtime_sample_notice"))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(theme.warningSurface)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(theme.warningBorder)
                        .frame(height: 1)
                }
            }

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
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings("auto_preheat_dismiss"))
                }
                .padding(.leading, 16)
                .padding(.trailing, 4)
                .background(theme.surface)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(theme.border)
                        .frame(height: 1)
                }
            }
        }
    }

    private var mockPill: some View {
        Text("MOCK")
            .hoyiTypography(.navBottomLabel, weightOverride: 700)
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(theme.warningSurface))
            .overlay(Capsule().stroke(theme.warningBorder, lineWidth: 1))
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
                    .accessibilityHidden(!active)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func tabPlaceholderView(for destination: TaskDestination, decision: TaskLayoutDecision) -> some View {
        switch destination {
        case .brew:
            ZStack {
                HomeView(
                    store: store,
                    decision: decision,
                    onOpenExtraction: { showingExtraction = true }
                )
                .opacity(showingExtraction ? 0 : 1)
                .allowsHitTesting(!showingExtraction)
                .accessibilityHidden(showingExtraction)

                ExtractionView(
                    store: store,
                    decision: decision,
                    onBackToHome: { showingExtraction = false }
                )
                .opacity(showingExtraction ? 1 : 0)
                .allowsHitTesting(showingExtraction)
                .accessibilityHidden(!showingExtraction)
            }
        case .curves:
            CurvesM1PickerView(store: store, decision: decision)
        case .history:
            HistoryListAndDetailView(store: store, decision: decision)
        case .beans:
            GenericTabPlaceholderView(
                title: strings("ui_beans"),
                subtitle: strings.bi("豆子档案与今日菜单将在 M2 开放", "Bean archive and daily menu arrive in M2"),
                iconName: "leaf"
            )
        case .scale:
            DeviceConnectionView(store: store, decision: decision)
        case .settings:
            AppSettingsM1View(
                store: store,
                decision: decision,
                audioPlayer: audioPlayer,
                backupCoordinator: backupCoordinator,
                loadedWallpaperImage: loadedWallpaperImage,
                wallpaperPhotoUnavailable: wallpaperPhotoUnavailable
            )
        }
    }

    // MARK: - Tab Buttons

    private func railTabButton(_ destination: TaskDestination, compact: Bool) -> some View {
        let active = store.selectedDestination == destination
        let locked = store.isNavigationLocked && !active
        let label = destinationLabel(destination, forBottomBar: false)
        return Button {
            store.selectDestination(destination)
        } label: {
            VStack(spacing: compact ? 2 : 4) {
                Image(systemName: destinationIcon(destination))
                    .font(.system(size: compact ? 17 : 20, weight: active ? .semibold : .regular))
                Text(label)
                    .hoyiTypography(compact ? .navBottomLabel : .navRailCompactLabel, weightOverride: active ? 700 : 500)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(locked ? theme.onDisabled : (active ? theme.ink : theme.muted))
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            .background(
                RoundedRectangle(cornerRadius: theme.controlRadius)
                    .fill(active ? theme.selected : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(locked ? strings.format("extraction_nav_locked", label) : label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("nav_rail_\(destination.rawValue)")
    }

    private func bottomTabButton(_ destination: TaskDestination) -> some View {
        let active = store.selectedDestination == destination
        let locked = store.isNavigationLocked && !active
        let label = destinationLabel(destination, forBottomBar: true)
        return Button {
            store.selectDestination(destination)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: destinationIcon(destination))
                    .font(.system(size: 18, weight: active ? .semibold : .regular))
                Text(label)
                    .hoyiTypography(.navBottomLabel, weightOverride: active ? 700 : 500)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(locked ? theme.onDisabled : (active ? theme.ink : theme.muted))
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            .background(
                RoundedRectangle(cornerRadius: theme.controlRadius)
                    .fill(active ? theme.selected : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(locked ? strings.format("extraction_nav_locked", label) : label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("nav_bottom_\(destination.rawValue)")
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

    private func destinationIcon(_ destination: TaskDestination) -> String {
        switch destination {
        case .brew: return "cup.and.saucer"
        case .curves: return "waveform.path.ecg"
        case .history: return "clock.arrow.circlepath"
        case .beans: return "leaf"
        case .scale: return "scalemass"
        case .settings: return "gearshape"
        }
    }
}

// MARK: - M2 Milestone Placeholder

private struct GenericTabPlaceholderView: View {
    let title: String
    let subtitle: String
    let iconName: String

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: iconName)
                .font(.system(size: 32, weight: .regular))
                .foregroundStyle(theme.muted)
            Text(title)
                .hoyiTypography(.title)
                .foregroundStyle(theme.ink)
            Text(subtitle)
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
