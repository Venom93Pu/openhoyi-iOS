import HoyiData
import HoyiPresentation
import HoyiSession
import SwiftUI

/// Universal adaptive shell supporting iPad Split View / landscape / portrait and iPhone
/// (including iPhone 18 Pro Max `440×956pt` portrait and `956×440pt` landscape).
/// Keeps all 6 root tabs alive in a `ZStack` without tearing down view state on switch.
struct AdaptiveRootShell: View {
    @Bindable var store: AppShellStore

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        GeometryReader { geometry in
            let leadingInset = Double(geometry.safeAreaInsets.leading)
            let trailingInset = Double(geometry.safeAreaInsets.trailing)
            let topInset = Double(geometry.safeAreaInsets.top)
            let bottomInset = Double(geometry.safeAreaInsets.bottom)
            // Resolve navigation/two-pane from the full logical window dimensions (matching Android
            // `windowWidthDp`), while deducting horizontal safe-area insets + rail for chart width.
            let fullWindowWidth = Double(geometry.size.width) + leadingInset + trailingInset
            let fullWindowHeight = Double(geometry.size.height) + topInset + bottomInset
            let isPortrait = fullWindowHeight >= fullWindowWidth
            let decision = TaskLayoutMetrics.resolve(
                windowWidth: fullWindowWidth,
                availableHeight: Double(geometry.size.height),
                portrait: isPortrait,
                smallestScreenWidth: min(fullWindowWidth, fullWindowHeight),
                horizontalSafeAreaInsets: leadingInset + trailingInset
            )

            ZStack {
                theme.page.ignoresSafeArea()

                Group {
                    if decision.navigation == .rail {
                        railShell(decision: decision)
                    } else {
                        bottomBarShell(decision: decision)
                    }
                }
            }
        }
    }

    // MARK: - Landscape Rail Shell (iPad Landscape & iPhone 18 Pro Max Landscape)

    private func railShell(decision: TaskLayoutDecision) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: decision.compactHome ? 4 : 8) {
                if store.runtimeMode == .mock {
                    mockPill
                        .padding(.top, 2)
                }

                PreheatShellStatusCard(
                    snapshot: store.preheatSnapshot,
                    coffeeState: store.coffeeState,
                    sleepRaw: store.sleepRaw,
                    isBrewing: store.isNavigationLocked,
                    variant: .rail,
                    onAction: { Task { await store.handleStatusCardAction() } }
                )

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: decision.compactHome ? 2 : 6) {
                        ForEach(store.visiblePrimaryDestinations, id: \.self) { destination in
                            railTabButton(destination, compact: decision.compactHome)
                        }

                        Divider()
                            .background(theme.border)
                            .padding(.horizontal, 8)
                            .padding(.vertical, decision.compactHome ? 2 : 4)

                        ForEach(store.visibleToolDestinations, id: \.self) { destination in
                            railTabButton(destination, compact: decision.compactHome)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, decision.compactHome ? 4 : 8)
            .frame(width: CGFloat(decision.railWidthPt))
            .frame(maxHeight: .infinity)
            .background {
                theme.surface.ignoresSafeArea(edges: [.leading, .top, .bottom])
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
            theme.surface.ignoresSafeArea(edges: [.top, .horizontal])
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
            theme.surface.ignoresSafeArea(edges: [.bottom, .horizontal])
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(theme.border)
                .frame(height: 1)
        }
    }

    // MARK: - Banners (Never Toast for safety/mode alerts)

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
                        store.statusBannerMessage = nil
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
            BrewShellPlaceholderView(store: store, decision: decision)
        case .curves:
            GenericTabPlaceholderView(
                title: strings("ui_curves"),
                subtitle: "\(store.factoryCurveCatalog?.curves.count ?? 0) factory curves",
                iconName: "waveform.path.ecg"
            )
        case .history:
            GenericTabPlaceholderView(
                title: strings("ui_history"),
                subtitle: store.sandbox.rootDirectory.lastPathComponent,
                iconName: "clock.arrow.circlepath"
            )
        case .beans:
            GenericTabPlaceholderView(
                title: strings("ui_beans"),
                subtitle: strings("task_brew_dose_entry"),
                iconName: "leaf"
            )
        case .scale:
            GenericTabPlaceholderView(
                title: strings("scale_title"),
                subtitle: store.scaleState.rawValue,
                iconName: "scalemass"
            )
        case .settings:
            SettingsShellPlaceholderView(store: store)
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

// MARK: - Task 10 Replacement Placeholders

private struct BrewShellPlaceholderView: View {
    let store: AppShellStore
    let decision: TaskLayoutDecision

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CGFloat(HoyiDesignMetrics.groupGapPt)) {
                Text(strings("task_brew_title"))
                    .hoyiTypography(.title)
                    .foregroundStyle(theme.ink)

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 130), spacing: 12)],
                    spacing: 12
                ) {
                    metricChip(label: "Pressure", value: "0.0 bar", color: theme.pressure)
                    metricChip(label: "Flow", value: "0.0 ml/s", color: theme.flow)
                    metricChip(
                        label: "Temp",
                        value: "\(store.preheatSnapshot.formattedTemp()) °C",
                        color: theme.temperature
                    )
                    metricChip(label: "Weight", value: "0.0 g", color: theme.weight)
                }

                Text("Mode: \(store.runtimeMode.rawValue) · Two-pane: \(decision.twoPaneAllowed ? "ON" : "OFF") · Chart: \(decision.chartAxisMode.rawValue)")
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)

                if store.runtimeMode == .mock {
                    Button {
                        Task { await store.startMockPreheatPreview() }
                    } label: {
                        Text(strings("extraction_notice_cta_preheat"))
                            .hoyiTypography(.action)
                            .foregroundStyle(theme.onPrimary)
                            .frame(maxWidth: .infinity)
                            .hoyiPrimaryTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
    }

    private func metricChip(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(color)
            Text(value)
                .hoyiTypography(.compactMetric)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }
}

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
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SettingsShellPlaceholderView: View {
    @Bindable var store: AppShellStore

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(strings("settings_appearance_language"))
                    .hoyiTypography(.settingsChapter)
                    .foregroundStyle(theme.ink)

                // Runtime Sandbox Switch (.live <-> .mock)
                sectionCard(title: "Runtime Sandbox") {
                    Picker("Mode", selection: Binding(
                        get: { store.runtimeMode },
                        set: { mode in Task { await store.switchRuntimeMode(to: mode) } }
                    )) {
                        Text("Live BLE").tag(AppRuntimeMode.live)
                        Text("Mock Sandbox").tag(AppRuntimeMode.mock)
                    }
                    .pickerStyle(.segmented)
                    .disabled(store.isSwitchingMode || store.isNavigationLocked)
                }

                // Interface Style, Dark Mode & 4 Palettes
                sectionCard(title: strings("theme_palette_title")) {
                    Toggle(strings("theme_dark_mode"), isOn: Binding(
                        get: { store.appearance.dark },
                        set: { dark in
                            var next = store.appearance
                            next.dark = dark
                            Task { await store.updateAppearance(next) }
                        }
                    ))
                    .hoyiTouchTarget()

                    Picker(strings("settings_interface_style_title"), selection: Binding(
                        get: { store.appearance.interfaceStyle },
                        set: { style in
                            var next = store.appearance
                            next.interfaceStyle = style
                            Task { await store.updateAppearance(next) }
                        }
                    )) {
                        Text(strings("settings_interface_style_studio")).tag(AppInterfaceStyle.studio)
                        Text(strings("settings_interface_style_classic")).tag(AppInterfaceStyle.classic)
                    }
                    .pickerStyle(.segmented)

                    Picker(strings("theme_palette_title"), selection: Binding(
                        get: { store.appearance.palette },
                        set: { palette in
                            var next = store.appearance
                            next.palette = palette
                            Task { await store.updateAppearance(next) }
                        }
                    )) {
                        Text(strings("theme_palette_classic")).tag(AppThemePalette.classic)
                        Text(strings("theme_palette_sea_salt")).tag(AppThemePalette.seaSalt)
                        Text(strings("theme_palette_coffee")).tag(AppThemePalette.coffee)
                        Text(strings("theme_palette_graphite")).tag(AppThemePalette.graphite)
                    }
                    .pickerStyle(.menu)
                }

                // Independent 3-tier Font Size
                sectionCard(title: strings("font_size_title")) {
                    Picker(strings("font_size_title"), selection: Binding(
                        get: { store.fontSize },
                        set: { size in Task { await store.updateFontSize(size) } }
                    )) {
                        Text(strings("font_size_small")).tag(AppFontSize.small)
                        Text(strings("font_size_medium")).tag(AppFontSize.medium)
                        Text(strings("font_size_large")).tag(AppFontSize.large)
                    }
                    .pickerStyle(.segmented)
                }

                // Instant Bilingual Switching
                sectionCard(title: strings("language_title")) {
                    Picker(strings("language_title"), selection: Binding(
                        get: { store.language },
                        set: { lang in Task { await store.updateLanguage(lang) } }
                    )) {
                        Text("简体中文").tag(AppLanguage.chinese)
                        Text("English").tag(AppLanguage.english)
                    }
                    .pickerStyle(.segmented)
                }

                // Optional Navigation Visibility (beans / scale only)
                sectionCard(title: strings("settings_nav_visibility_title")) {
                    Toggle(strings("settings_nav_show_beans"), isOn: Binding(
                        get: { store.navigationVisibility.showBeans },
                        set: { show in Task { _ = await store.setDestinationVisible(show, for: .beans) } }
                    ))
                    .hoyiTouchTarget()

                    Toggle(strings("settings_nav_show_scale"), isOn: Binding(
                        get: { store.navigationVisibility.showScale },
                        set: { show in Task { _ = await store.setDestinationVisible(show, for: .scale) } }
                    ))
                    .hoyiTouchTarget()
                }
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .hoyiTypography(.action)
                .foregroundStyle(theme.ink)
            content()
        }
        .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }
}
