import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI

/// Native iOS / iPadOS Home Dashboard (Home v2 Bento layout):
/// - Wide landscape (`decision.twoPaneAllowed`): 40/60 upper hero (Left: OpenHOYI header + Active Curve Hero Card
///   with sparkline, primary Brew CTA, Preheat/Tare row, inline scale & software-tare status; Right: Side-by-side
///   Dual Boiler Cards + compact utility bar) + full-width bottom 4-card `[A–D]` preset strip.
/// - Portrait / narrow (`!decision.twoPaneAllowed`): Readable centered column (`<=720pt`) with compact active-curve
///   hero, Dual Boiler cards (`ViewThatFits` side-by-side when width allows), `2×2` `[A–D]` preset grid, and compact
///   device/sleep utility bar.
/// - Fresh blocking hardware alarms and unknown-write recovery cards always surface ABOVE primary actions (never Toast).
/// - Removes redundant 2×2 `task_brew_machine_readings` card; boiler cards are the sole authoritative temperature & pressure readout.
struct HomeView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision
    let onOpenExtraction: () -> Void
    var onOpenStandbyDashboard: () -> Void = {}

    @State private var showConnectionSheet: Bool = false
    @State private var showOneShotOverrideSheet: Bool = false
    @State private var showTodayBeanMenuSheet: Bool = false
    @State private var softHapticTrigger: Int = 0
    @State private var mediumHapticTrigger: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiIsPortrait) private var isPortrait

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var controlsEnabled: Bool {
        store.coffeeState == .ready
            && store.sleepRaw != 1
            && !store.isShotActiveOrUnsettled
            && !store.preheatSnapshot.isWarming
            && !store.isUnknownOutcomeActive
            && !store.hasBlockingAlarm
            && !store.controlUnresponsive
    }

    private var machineActionBlocked: Bool {
        store.coffeeState != .ready
            || store.sleepRaw == 1
            || store.isShotActiveOrUnsettled
            || store.isUnknownOutcomeActive
            || store.hasBlockingAlarm
            || store.controlUnresponsive
    }

    private var canHardwareTare: Bool {
        store.scaleState == .ready
            && !store.isShotActiveOrUnsettled
            && !store.isReadOnlySoftwareTareScale
            && (store.latestScaleCapabilities?.tare ?? true)
    }

    private var activeTargetC: Int {
        store.effectiveActiveCurveTemperatureC ?? 93
    }

    var body: some View {
        let readings = store.machineHomeReadings
        let outerPadding: CGFloat = decision.compactHome ? 12 : CGFloat(HoyiDesignMetrics.cardPaddingPt)
        let isWideFloatingBeanMenu = decision.twoPaneAllowed && !decision.compactHome
        let hasTopBanner = store.primaryBlockingAlarm != nil
            || store.controlUnresponsive
            || store.machineRecoveryGuide != nil
            || store.isTareUnknownActive
        let topBannerTrailingMargin = CGFloat(
            HomeTopBannerLayout.topOverlayEndMarginPt(
                isPhonePortrait: !decision.twoPaneAllowed,
                isCompactLandscape: decision.compactHome,
                pageSidePt: Double(outerPadding)
            )
        )

        GeometryReader { geometry in
            let contentWidth = max(280, geometry.size.width - outerPadding * 2)

            ScrollView {
                VStack(alignment: .leading, spacing: decision.compactHome ? 12 : CGFloat(HoyiDesignMetrics.groupGapPt)) {
                    // Fresh blocking hardware alarms always render ABOVE primary actions (never Toast).
                    if let blocking = store.primaryBlockingAlarm {
                        blockingAlarmCard(blocking)
                            .padding(.trailing, topBannerTrailingMargin)
                            .hoyiTypeBoundary()
                    }

                    // Persistent downlink control-unresponsive danger alert.
                    if store.controlUnresponsive {
                        downlinkUnresponsiveCard
                            .padding(.trailing, topBannerTrailingMargin)
                            .hoyiTypeBoundary()
                    }

                    // Plain-language safety recovery banner (`#367`/`#371`, quiet non-safety writes suppressed).
                    if let guide = store.machineRecoveryGuide {
                        homeRecoveryBanner(guide)
                            .padding(.trailing, topBannerTrailingMargin)
                            .hoyiTypeBoundary()
                    } else if store.isTareUnknownActive {
                        scaleTareRecoveryBanner
                            .padding(.trailing, topBannerTrailingMargin)
                            .hoyiTypeBoundary()
                    }

                    if decision.twoPaneAllowed {
                        landscapeBentoLayout(
                            readings: readings,
                            contentWidth: contentWidth,
                            reserveTopRightOverlayLane: isWideFloatingBeanMenu && !hasTopBanner
                        )
                        .hoyiTypeBoundary()
                    } else {
                        portraitStackLayout(readings: readings, contentWidth: contentWidth).hoyiTypeBoundary()
                    }
                }
                .padding(outerPadding)
                .hoyiReadableContentWidth(enabled: isPortrait && !decision.twoPaneAllowed)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .topTrailing) {
            if isWideFloatingBeanMenu {
                homeBeanMenuButton
                    .padding(.top, 6)
                    .padding(.trailing, CGFloat(HomeTopBannerLayout.todayMenuEndMarginPt))
            }
        }
        .hoyiTypeBoundary()
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.homePage)
        .hoyiHaptic(.softImpact, trigger: softHapticTrigger)
        .hoyiHaptic(.mediumImpact, trigger: mediumHapticTrigger)
        .sheet(isPresented: $showConnectionSheet) {
            NavigationStack {
                DeviceConnectionView(store: store, decision: decision, presentedInSheet: true)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(strings("island_pop_close")) {
                                showConnectionSheet = false
                            }
                        }
                    }
            }
        }
        .sheet(isPresented: $showOneShotOverrideSheet) {
            OneShotOverrideSheet(store: store)
        }
        .sheet(isPresented: $showTodayBeanMenuSheet) {
            TodayBeanMenuSheetView(
                store: store,
                decision: decision,
                onBrewPrepared: {
                    softHapticTrigger &+= 1
                },
                onOpenBeansTab: {
                    store.selectDestination(.beans)
                }
            )
            .todayMenuPagePresentationSizing()
        }
    }

    // MARK: - Wide Landscape Bento Layout (40/60 Upper Hero + Full-Width [A–D] Bottom Strip)

    private func landscapeBentoLayout(
        readings: MachineHomeReadings,
        contentWidth: CGFloat,
        reserveTopRightOverlayLane: Bool
    ) -> some View {
        let paneGap = CGFloat(TaskLayoutMetrics.paneGapPt)
        let leftWidth = max(296, floor((contentWidth - paneGap) * 0.40))
        let rightWidth = max(340, contentWidth - paneGap - leftWidth)

        return VStack(alignment: .leading, spacing: decision.compactHome ? 12 : 16) {
            HStack(alignment: .top, spacing: paneGap) {
                VStack(alignment: .leading, spacing: decision.compactHome ? 8 : 12) {
                    landscapeBrandHeader(availableWidth: leftWidth)
                    activeCurveHeroCard(compact: decision.compactHome).hoyiTypeBoundary()
                }
                .frame(width: leftWidth, alignment: .topLeading)

                VStack(alignment: .leading, spacing: decision.compactHome ? 10 : 12) {
                    if decision.compactHome {
                        compactLandscapeRightHeader
                    } else if reserveTopRightOverlayLane {
                        // Align right column cleanly below the floating top-right Bean Menu overlay
                        // whenever no top safety banner already reserves the upper lane.
                        Color.clear
                            .frame(height: 44)
                            .accessibilityHidden(true)
                    }
                    if !readings.isFresh && !store.isWithinReadbackTelemetryGrace {
                        staleTelemetryNoticeBar
                    }
                    dualBoilerSection(readings: readings, availableWidth: rightWidth).hoyiTypeBoundary()
                    if store.preheatEtaSnapshot.phase != .unavailable
                        || store.boilerStabilityAssessment.status != .unavailable {
                        BoilerStabilityBadgeView(
                            assessment: store.boilerStabilityAssessment,
                            compact: decision.compactHome,
                            etaSnapshot: store.preheatEtaSnapshot,
                            store: store
                        )
                        .hoyiTypeBoundary()
                    }
                    utilityActionBar(compact: decision.compactHome, includeStandbyButton: true).hoyiTypeBoundary()
                }
                .frame(width: rightWidth, alignment: .topLeading)
            }

            presetStripSection(columns: 4).hoyiTypeBoundary()
        }
    }

    @ViewBuilder
    private func landscapeBrandHeader(availableWidth: CGFloat) -> some View {
        if decision.compactHome {
            // Compact phone landscape: dock frameless Bean Menu at top-right of the left machine column
            // symmetric with the Studio/Classic badge, reserving 78pt trailing space to prevent crowding.
            ZStack(alignment: .trailing) {
                HStack(spacing: 6) {
                    Text("OpenHOYI")
                        .hoyiTypography(.section, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .fixedSize(horizontal: true, vertical: false)

                    Text(theme.isStudio ? "Studio" : "Classic")
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.innerCellFill))

                    Circle()
                        .fill(store.coffeeState == .ready ? theme.success : theme.muted)
                        .frame(width: 7, height: 7)

                    Spacer(minLength: 0)
                }
                .padding(.trailing, CGFloat(TodayBeanMenuPresentation.compactLandscapeBadgeTrailingInsetPt))

                homeBeanMenuButton
            }
            .frame(minHeight: CGFloat(TodayBeanMenuPresentation.homeEntryMinHitTargetPt))
        } else {
            let showThemeBadge = availableWidth >= 350
            let showConnectionLabel = availableWidth >= 320
            HStack(spacing: 8) {
                Text("OpenHOYI")
                    .hoyiTypography(.title, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(2)

                if showThemeBadge {
                    Text(theme.isStudio ? "Studio" : "Classic")
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                }

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    Circle()
                        .fill(store.coffeeState == .ready ? theme.success : theme.muted)
                        .frame(width: 7, height: 7)
                    if showConnectionLabel {
                        Text(store.coffeeState == .ready ? strings("home_connected") : strings("task_shell_machine_unavailable"))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .allowsTightening(true)
                    }
                }
                .layoutPriority(1)

                homeOpenAiButton
            }
        }
    }

    private var compactLandscapeRightHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Circle()
                    .fill(store.coffeeState == .ready ? theme.success : theme.muted)
                    .frame(width: 7, height: 7)
                Text(store.coffeeState == .ready ? strings("home_connected") : strings("task_shell_machine_unavailable"))
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            homeOpenAiButton
        }
        .frame(minHeight: CGFloat(TodayBeanMenuPresentation.homeEntryMinHitTargetPt))
    }

    /// Minimalist frameless Home Bean Menu entry button (PR #385):
    /// - 17pt thin-stroke coffee-bean card icon + 5pt gap + 12pt Medium `豆单 / Menu`
    /// - 30pt visual height (matching `HOYI.AI`), >= 48×48pt outer touch target
    /// - High-contrast foreground (>10:1 across Studio Light/OLED Dark & Classic Light/Dark)
    /// - Completely frameless on solid/mist/slate backgrounds; translucent capsule backing ONLY when photo wallpaper is active.
    private var homeBeanMenuButton: some View {
        let foreground: Color = {
            if theme.isStudio {
                return theme.isDark
                    ? Color(.sRGB, red: 0xD8 / 255.0, green: 0xD8 / 255.0, blue: 0xDE / 255.0, opacity: 1.0)
                    : Color(.sRGB, red: 0x3A / 255.0, green: 0x3A / 255.0, blue: 0x3F / 255.0, opacity: 1.0)
            }
            return theme.isDark
                ? Color(.sRGB, red: 0xDC / 255.0, green: 0xE6 / 255.0, blue: 0xE5 / 255.0, opacity: 1.0)
                : Color(.sRGB, red: 0x2E / 255.0, green: 0x3A / 255.0, blue: 0x40 / 255.0, opacity: 1.0)
        }()
        let scaledFontSize = TodayBeanMenuPresentation.homeEntryFontSizePt * HoyiFontPolicy.scale(for: store.fontSize)
        let labelText = HoyiV010Strings.string("home_bean_menu_entry", language: store.language)
        let photoBackingFill: Color = theme.isDark
            ? Color(.sRGB, red: 0x12 / 255.0, green: 0x12 / 255.0, blue: 0x15 / 255.0, opacity: Double(0xA8) / 255.0)
            : Color.white.opacity(Double(0xB8) / 255.0)
        let photoBackingStroke: Color = theme.isDark
            ? Color.white.opacity(Double(0x2E) / 255.0)
            : Color.black.opacity(Double(0x24) / 255.0)

        return Button {
            softHapticTrigger &+= 1
            showTodayBeanMenuSheet = true
        } label: {
            HStack(spacing: CGFloat(TodayBeanMenuPresentation.homeEntryIconLabelSpacingPt)) {
                TodayMenuBeanCardIcon(
                    color: foreground,
                    size: CGFloat(TodayBeanMenuPresentation.homeEntryIconSizePt)
                )
                Text(labelText)
                    .font(HoyiTypography.font(
                        size: scaledFontSize,
                        weight: TodayBeanMenuPresentation.homeEntryFontWeight,
                        language: store.language
                    ))
                    .foregroundStyle(foreground)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, CGFloat(TodayBeanMenuPresentation.homeEntryHorizontalPaddingPt))
            .frame(height: CGFloat(TodayBeanMenuPresentation.homeEntryVisualHeightPt))
            .background {
                if isPhotoWallpaper {
                    Capsule(style: .continuous)
                        .fill(photoBackingFill)
                }
            }
            .overlay {
                if isPhotoWallpaper {
                    Capsule(style: .continuous)
                        .strokeBorder(photoBackingStroke, lineWidth: 0.75)
                }
            }
            .hoyiTouchTarget(
                minWidth: CGFloat(TodayBeanMenuPresentation.homeEntryMinHitTargetPt),
                minHeight: CGFloat(TodayBeanMenuPresentation.homeEntryMinHitTargetPt)
            )
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
        .buttonStyle(.hoyiChrome)
        .accessibilityLabel(strings("today_menu_open_cd"))
        .accessibilityIdentifier("home_open_bean_menu_button")
    }

    private func homeOpenStandbyButton(compactIconOnly: Bool) -> some View {
        Button {
            softHapticTrigger &+= 1
            onOpenStandbyDashboard()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "display")
                    .font(.system(size: 13, weight: .semibold))
                if !compactIconOnly {
                    Text(strings.bi("吧台看板", "Bar Board"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, compactIconOnly ? 10 : 12)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
        .buttonStyle(.hoyiSubtle(shape: .capsule))
        .accessibilityLabel(strings.bi("吧台看板", "Bar Board"))
        .accessibilityIdentifier("home_open_standby_button")
    }

    private var homeOpenAiButton: some View {
        let bgState = store.aiBackgroundActivityState
        let a11yLabel: String = {
            switch bgState {
            case .running:
                return strings.bi("HOYI.AI 正在后台分析，点击查看进度", "HOYI.AI is analyzing in background, tap to view")
            case .unreadCompleted:
                return strings.bi("HOYI.AI 后台分析已完成，点击查看", "HOYI.AI background analysis completed, tap to view")
            case .unreadFailed:
                return strings.bi("HOYI.AI 后台分析未完成，点击查看", "HOYI.AI background analysis needs attention, tap to view")
            case .idle:
                return strings.bi("打开 HOYI.AI 顾问", "Open HOYI.AI Advisor")
            }
        }()
        return Button {
            softHapticTrigger &+= 1
            store.openAiWorkbench()
        } label: {
            HStack(spacing: 5) {
                AiEntryStatusIconView(state: bgState, iconSize: 13, slotSize: 16)
                Text("HOYI.AI")
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 12)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
        .buttonStyle(.hoyiTinted(shape: .capsule))
        .accessibilityLabel(a11yLabel)
        .accessibilityIdentifier("home_open_ai_button")
    }

    // MARK: - Portrait / Narrow Stack Layout

    private func portraitStackLayout(readings: MachineHomeReadings, contentWidth: CGFloat) -> some View {
        let effectiveWidth = min(contentWidth, CGFloat(HoyiDesignMetrics.readableColumnMaxWidthPt))
        return VStack(alignment: .leading, spacing: 12) {
            // Machine header with docked top-right frameless Bean Menu (96pt badge anti-crowding inset)
            ZStack(alignment: .trailing) {
                HStack(spacing: 6) {
                    Text("OpenHOYI")
                        .hoyiTypography(.section, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Text(theme.isStudio ? "Studio" : "Classic")
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.innerCellFill))

                    Spacer(minLength: 0)
                }
                .padding(.trailing, CGFloat(TodayBeanMenuPresentation.phonePortraitBadgeTrailingInsetPt))

                homeBeanMenuButton
            }
            .frame(minHeight: CGFloat(TodayBeanMenuPresentation.homeEntryMinHitTargetPt))

            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(store.coffeeState == .ready ? theme.success : theme.muted)
                        .frame(width: 7, height: 7)
                    Text(store.coffeeState == .ready ? strings("home_connected") : strings("task_shell_machine_unavailable"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                homeOpenStandbyButton(compactIconOnly: false)
                homeOpenAiButton
            }

            activeCurveHeroCard(compact: true).hoyiTypeBoundary()

            if !readings.isFresh && !store.isWithinReadbackTelemetryGrace {
                staleTelemetryNoticeBar
            }

            dualBoilerSection(readings: readings, availableWidth: effectiveWidth).hoyiTypeBoundary()

            if store.preheatEtaSnapshot.phase != .unavailable
                || store.boilerStabilityAssessment.status != .unavailable {
                BoilerStabilityBadgeView(
                    assessment: store.boilerStabilityAssessment,
                    compact: false,
                    etaSnapshot: store.preheatEtaSnapshot,
                    store: store
                )
                .hoyiTypeBoundary()
            }

            presetStripSection(columns: 2).hoyiTypeBoundary()

            utilityActionBar(compact: true, includeStandbyButton: false).hoyiTypeBoundary()
        }
    }

    // MARK: - Active-Curve Hero Card (Sparkline + Brew / Preheat / Tare + Inline Scale Footer)

    private func activeCurveHeroCard(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings("home_current_curve"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    activeCurveTitleRow
                }
                Spacer(minLength: 6)
                Button {
                    softHapticTrigger &+= 1
                    store.selectDestination(.curves)
                } label: {
                    HStack(spacing: 3) {
                        Text(strings("home_curve_browse"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .capsule))
            }

            HStack(alignment: .center, spacing: 8) {
                activeCurveMetaLine
                Spacer(minLength: 4)
                if store.canUseOneShotOverrideOnActiveCurve {
                    Button {
                        softHapticTrigger &+= 1
                        showOneShotOverrideSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 12, weight: .semibold))
                            Text(strings.bi("本次微调", "Quick Tweak"))
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiTinted(shape: .capsule))
                    .disabled(store.isNavigationLocked)
                    .accessibilityIdentifier("home_oneshot_override_button")
                }
            }

            if let overrideSummary = store.activeOneShotOverrideSummaryText {
                activeOneShotOverridePill(summary: overrideSummary)
            }

            // Sparkline inside Level-2 borderless trough
            activeCurveSparklineTrough(height: compact ? 58 : 82)

            // Primary CTA: Open Live Extraction
            Button {
                mediumHapticTrigger &+= 1
                onOpenExtraction()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 17, weight: .bold))
                    Text(strings("task_brew_title"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
                .hoyiPrimaryTouchTarget()
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
            .accessibilityIdentifier("home_open_extraction")

            // Compact secondary action row: Preheat / Cancel Preheat + Scale Tare
            HStack(spacing: 8) {
                preheatActionButton
                tareActionButton
            }

            HoyiHairlineDivider()

            // Inline scale telemetry & software-tare status
            inlineScaleFooter
        }
        .padding(compact ? 14 : CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: isPhotoWallpaper)
    }

    @ViewBuilder
    private var activeCurveTitleRow: some View {
        if let activeItem = store.activeCurveItem {
            let localizedName = CurveLibraryFilterPolicy.displayName(for: activeItem, language: store.language)
            let badge = CurveLibraryFilterPolicy.modeBadge(for: activeItem)
            HStack(spacing: 6) {
                Text(localizedName)
                    .hoyiTypography(.section, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                switch badge {
                case .advancedPreset, .advancedCustom:
                    curveKindChip(badge.label(language: store.language))
                case .custom:
                    curveKindChip(strings.bi("自建", "Custom"))
                case .sequencePreset:
                    curveKindChip(strings.bi("预设序列", "Preset Seq"))
                case .sequenceCustom:
                    curveKindChip(strings.bi("序列", "Sequence"))
                case .factory:
                    EmptyView()
                }
            }
        } else if let curve = store.activeCurve {
            Text(curve.name)
                .hoyiTypography(.section, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        } else {
            Text(strings("home_curve_missing"))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
        }
    }

    private func curveKindChip(_ text: String) -> some View {
        Text(text)
            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule(style: .continuous).fill(theme.selected))
    }

    private func activeOneShotOverridePill(summary: String) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(theme.preheatAmber)
                Text(verbatim: "\(strings.bi("本次微调", "This Shot")) · \(summary)")
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            Spacer(minLength: 4)
            Button {
                softHapticTrigger &+= 1
                store.clearOneShotOverride()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.muted)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.plain)
            .disabled(store.isNavigationLocked)
            .accessibilityLabel(strings.bi("清除本次微调", "Clear One-Shot Override"))
            .accessibilityIdentifier("home_oneshot_override_clear_button")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
        .accessibilityIdentifier("home_oneshot_override_pill")
    }

    @ViewBuilder
    private var activeCurveMetaLine: some View {
        if let factory = store.activeCurveItem?.factoryCurve ?? store.activeCurve {
            let displayTemp = store.effectiveActiveCurveTemperatureC ?? factory.temperatureC
            Text(verbatim: "\(displayTemp)°C · \(factory.flowMl) ml · \(factory.segmentCount)\(strings.bi("段", " stg"))")
                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                .foregroundStyle(theme.muted)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .allowsTightening(true)
        } else if let custom = store.activeCurveItem?.customDocument {
            if custom.isAdvancedMode {
                let presentation = CurveLibraryFilterPolicy.recipePresentation(for: custom)
                let displayTemp = store.effectiveActiveCurveTemperatureC ?? presentation.temperatureC
                let effectiveTargetHg = store.effectiveActiveCurveTargetHundredthsGram
                let stagesText = presentation.stageCount == 1
                    ? HoyiV010Strings.string("curve_stage_single", language: store.language)
                    : HoyiV010Strings.format("curve_stage_count_format", language: store.language, presentation.stageCount)
                let modeText = presentation.modeLabel(language: store.language)
                let targetOrBudget = effectiveTargetHg > 0
                    ? "\(CurveLibraryFilterPolicy.formatGramsCompact(hundredthsGram: effectiveTargetHg)) g"
                    : "\(presentation.totalWaterBudgetMl) mL"
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "\(displayTemp)°C · \(stagesText) · \(modeText) · \(targetOrBudget)")
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)
                        .allowsTightening(true)
                    if store.isAdvancedScaleRequiredBlocked {
                        HStack(spacing: 4) {
                            Image(systemName: "scalemass.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text(HoyiV010Strings.string("curve_advanced_requires_scale", language: store.language))
                                .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                                .lineLimit(1)
                        }
                        .foregroundStyle(theme.preheatAmber)
                    }
                }
            } else {
                let displayTemp = store.effectiveActiveCurveTemperatureC ?? custom.temperatureC
                Text(verbatim: "\(displayTemp)°C · \(custom.assignedWaterTenthsMl / 10) ml · \(custom.stages.count)\(strings.bi("段", " stg"))")
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .allowsTightening(true)
            }
        } else if let seq = store.activeCurveItem?.sequenceDocument {
            let runs = seq.buildRuns()
            let totalMl = runs.reduce(0) { $0 + $1.plannedWaterMl }
            let highPressure = SequenceSafetyInspector.hasHighPressureChannelingRisk(seq)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(runs.count)\(strings.bi("轮", " runs")) · \(totalMl) ml")
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                    .lineLimit(1)
                if highPressure {
                    Text(strings.bi("含较高压力段（> 2.0 bar），请注意通道风险", "Includes > 2.0 bar stage; watch for channeling"))
                        .hoyiTypography(.caption, weightOverride: 500)
                        .foregroundStyle(theme.alarm)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func activeCurveSparklineTrough(height: CGFloat) -> some View {
        Group {
            if let factory = store.activeCurveItem?.factoryCurve ?? store.activeCurve {
                FactoryCurveSparklineView(curve: factory, showAreaFill: true)
            } else if let custom = store.activeCurveItem?.customDocument {
                CustomCurveSparklineView(document: custom, showAreaFill: true)
            } else if let seq = store.activeCurveItem?.sequenceDocument {
                SequenceTimelinePreviewView(document: seq)
            } else {
                Text("—")
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
    }

    @ViewBuilder
    private var preheatActionButton: some View {
        if store.preheatSnapshot.isWarming || store.preheatSnapshot.holdingReady {
            let cancelDisabled = store.coffeeState != .ready
                || store.sleepRaw == 1
                || store.isShotActiveOrUnsettled
                || store.controlUnresponsive
            let cancelText = store.preheatSnapshot.isWarming
                ? strings("preheat_nav_cancel")
                : strings.bi("取消保温 (\(store.preheatTargetC ?? activeTargetC)°C)", "Cancel Hold (\(store.preheatTargetC ?? activeTargetC)°C)")
            Button {
                mediumHapticTrigger &+= 1
                Task { await store.cancelPreheat() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(cancelDisabled ? theme.onDisabled : theme.preheatAmber)
                    Text(cancelText)
                        .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                        .foregroundStyle(cancelDisabled ? theme.onDisabled : theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
            }
            .buttonStyle(.hoyiChrome)
            .disabled(cancelDisabled)
            .accessibilityIdentifier("home_cancel_preheat_button")
        } else {
            Button {
                mediumHapticTrigger &+= 1
                Task { await store.startPreheat(targetC: activeTargetC, curveName: store.activeCurveDisplayName) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "flame")
                        .font(.system(size: 13, weight: .medium))
                    Text("\(strings("extraction_notice_cta_preheat")) \(activeTargetC)°C")
                        .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
            .disabled(machineActionBlocked)
            .accessibilityIdentifier("home_start_preheat_button")
        }
    }

    private var tareActionButton: some View {
        Button {
            softHapticTrigger &+= 1
            Task { await store.tareScale() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "scalemass")
                    .font(.system(size: 13, weight: .medium))
                Text(strings("home_tare_button"))
                    .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
        .disabled(!canHardwareTare)
        .accessibilityIdentifier("home_tare_button")
    }

    private var inlineScaleFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(store.scaleState == .ready ? theme.success : theme.muted)
                        .frame(width: 7, height: 7)
                    Text(strings("home_scale"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                }

                if store.scaleState == .ready, let battery = store.latestScaleBatteryPercent {
                    let lowBattery = ScaleBatteryPolicy.isLowBattery(battery)
                    HStack(spacing: 3) {
                        if lowBattery {
                            Image(systemName: "battery.25")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(theme.alarm)
                        }
                        Text(verbatim: lowBattery
                            ? "\(strings.bi("低电", "Low")) \(battery)%"
                            : "\(battery)%")
                            .hoyiTypography(.caption, weightOverride: lowBattery ? 700 : 500, singleLine: true)
                            .foregroundStyle(lowBattery ? theme.alarm : theme.muted)
                            .monospacedDigit()
                    }
                }

                Spacer(minLength: 4)

                Text(store.freshWeightText)
                    .hoyiNumericReadout(.action, weightOverride: 700, rounded: true)
                    .foregroundStyle(theme.weight)
                    .lineLimit(1)
            }

            if store.isReadOnlySoftwareTareScale {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.top, 1)
                    Text(strings.bi(
                        "此秤不支持远程去皮，开始萃取时会自动软件归零（秤屏显示毛重）。",
                        "Remote tare unavailable. App zeroing applies on brew start (scale shows gross weight)."
                    ))
                    .hoyiTypography(.caption, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
            } else {
                HStack(spacing: 6) {
                    Text("\(strings("home_tare_prefix"))\(strings(store.scaleTareStatusKey))")
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                    if let proto = store.latestScaleProtocolId, store.scaleState == .ready {
                        Text("· \(proto)")
                            .hoyiTypography(.caption, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - Dual Boiler Section (Sole Authoritative Temperature & Pressure Readout)

    private func dualBoilerSection(readings: MachineHomeReadings, availableWidth: CGFloat) -> some View {
        let settings = store.latestSettings
        let sideBySideFits = availableWidth >= (theme.isStudio ? 380 : 390)
        let dialDiameter: CGFloat = decision.compactHome
            ? 156
            : (decision.twoPaneAllowed ? min(204, max(168, floor((availableWidth - 56) / 2))) : 172)

        let brewDial = BoilerTemperatureDialView(
            title: strings("home_brew_boiler"),
            currentTemperatureC: readings.correctedBrewTempC,
            currentTemperatureText: readings.brewTemperature,
            pressureText: readings.brewPressure,
            targetTemperatureC: store.effectiveBrewTargetC ?? settings?.brewTemperatureC,
            heatingEnabled: settings?.brewHeating ?? false,
            steam: false,
            controlsEnabled: controlsEnabled,
            diameter: dialDiameter,
            compact: decision.compactHome || !decision.twoPaneAllowed,
            photoWallpaper: isPhotoWallpaper,
            onAdjustTarget: { nextC in
                Task {
                    if let err = await store.adjustBoilerTemperature(boiler: .brew, targetC: nextC) {
                        store.statusBannerMessage = err
                    }
                }
            },
            onToggleHeating: { enabled in
                Task {
                    if let err = await store.changeMachineSetting(.brewHeating(enabled)) {
                        store.statusBannerMessage = err
                    }
                }
            }
        )

        let steamDial = BoilerTemperatureDialView(
            title: strings("home_steam_boiler"),
            currentTemperatureC: readings.steamTempC,
            currentTemperatureText: readings.steamTemperature,
            pressureText: readings.steamPressure,
            targetTemperatureC: store.effectiveSteamTargetC ?? settings?.steamTemperatureC,
            heatingEnabled: settings?.steamHeating ?? false,
            steam: true,
            controlsEnabled: controlsEnabled,
            diameter: dialDiameter,
            compact: decision.compactHome || !decision.twoPaneAllowed,
            photoWallpaper: isPhotoWallpaper,
            pausedDuringExtraction: readings.steamPausedDuringExtraction,
            onAdjustTarget: { nextC in
                Task {
                    if let err = await store.adjustBoilerTemperature(boiler: .steam, targetC: nextC) {
                        store.statusBannerMessage = err
                    }
                }
            },
            onToggleHeating: { enabled in
                Task {
                    if let err = await store.changeMachineSetting(.steamHeating(enabled)) {
                        store.statusBannerMessage = err
                    }
                }
            }
        )

        return Group {
            if sideBySideFits {
                HStack(alignment: .top, spacing: decision.twoPaneAllowed ? 12 : 10) {
                    brewDial
                    steamDial
                }
            } else {
                VStack(spacing: 10) {
                    brewDial
                    steamDial
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Stale telemetry (>1.5s) notice placed strictly outside `brew_dial_face`.
    private var staleTelemetryNoticeBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "clock.badge.exclamationmark")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.preheatAmber)
            Text(strings.bi("设备数据超过 1.5s 未更新，暂显示 —", "Machine data paused (>1.5s); showing —"))
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
    }

    // MARK: - Compact Utility Action Bar (Sleep, Bar Standby in Landscape, Retarget Preheat, Device Manager)

    private func utilityActionBar(compact: Bool, includeStandbyButton: Bool) -> some View {
        let needsRetarget = store.preheatSnapshot.holdingReady
            && store.preheatTargetC != nil
            && store.preheatTargetC != activeTargetC
        let horizontalButtonPadding: CGFloat = compact ? 8 : 12

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    softHapticTrigger &+= 1
                    Task { await store.sleepNow() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "moon.zzz")
                            .font(.system(size: 13, weight: .medium))
                        Text(strings("task_shell_action_sleep"))
                            .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .allowsTightening(true)
                    }
                    .padding(.horizontal, horizontalButtonPadding)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(machineActionBlocked)

                if includeStandbyButton {
                    Button {
                        softHapticTrigger &+= 1
                        onOpenStandbyDashboard()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "display")
                                .font(.system(size: 13, weight: .medium))
                            Text(strings.bi("吧台看板", "Bar Board"))
                                .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                                .allowsTightening(true)
                        }
                        .padding(.horizontal, horizontalButtonPadding)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityLabel(strings.bi("吧台看板", "Bar Board"))
                    .accessibilityIdentifier("home_open_standby_button")
                }

                Button {
                    softHapticTrigger &+= 1
                    if store.isNavigationLocked {
                        store.statusBannerMessage = strings("extraction_nav_locked_toast")
                    } else if store.navigationVisibility.isVisible(.scale) {
                        store.selectDestination(.scale)
                    } else {
                        showConnectionSheet = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 13, weight: .medium))
                        Text(strings("scale_connection_manager"))
                            .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                            .allowsTightening(true)
                    }
                    .padding(.horizontal, horizontalButtonPadding)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            }

            if needsRetarget {
                Button {
                    mediumHapticTrigger &+= 1
                    Task { await store.startPreheat(targetC: activeTargetC, curveName: store.activeCurveDisplayName) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "flame")
                            .font(.system(size: 13, weight: .medium))
                        Text("\(strings("extraction_notice_cta_preheat")) \(activeTargetC)°C")
                            .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(machineActionBlocked)
                .accessibilityIdentifier("home_retarget_preheat_button")
            }
        }
        .padding(compact ? 10 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: isPhotoWallpaper)
    }

    // MARK: - [A–D] Quick Preset Cards Strip (Full Curve Names, Pastel Letter Badges)

    private struct PresetBadgeColors {
        let letter: String
        let background: Color
        let foreground: Color
    }

    private func presetBadgeColors(for slot: Int) -> PresetBadgeColors {
        switch slot {
        case 1:
            return PresetBadgeColors(
                letter: "A",
                background: theme.isDark
                    ? Color(.sRGB, red: 0.149, green: 0.173, blue: 0.275, opacity: 1)
                    : Color(.sRGB, red: 0.902, green: 0.918, blue: 0.996, opacity: 1),
                foreground: theme.isDark
                    ? Color(.sRGB, red: 0.659, green: 0.714, blue: 0.973, opacity: 1)
                    : Color(.sRGB, red: 0.267, green: 0.318, blue: 0.604, opacity: 1)
            )
        case 2:
            return PresetBadgeColors(
                letter: "B",
                background: theme.isDark
                    ? Color(.sRGB, red: 0.122, green: 0.204, blue: 0.165, opacity: 1)
                    : Color(.sRGB, red: 0.882, green: 0.937, blue: 0.906, opacity: 1),
                foreground: theme.isDark
                    ? Color(.sRGB, red: 0.541, green: 0.835, blue: 0.690, opacity: 1)
                    : Color(.sRGB, red: 0.169, green: 0.412, blue: 0.298, opacity: 1)
            )
        case 3:
            return PresetBadgeColors(
                letter: "C",
                background: theme.isDark
                    ? Color(.sRGB, red: 0.227, green: 0.173, blue: 0.125, opacity: 1)
                    : Color(.sRGB, red: 0.957, green: 0.918, blue: 0.878, opacity: 1),
                foreground: theme.isDark
                    ? Color(.sRGB, red: 0.894, green: 0.718, blue: 0.533, opacity: 1)
                    : Color(.sRGB, red: 0.529, green: 0.345, blue: 0.165, opacity: 1)
            )
        default:
            return PresetBadgeColors(
                letter: "D",
                background: theme.isDark
                    ? Color(.sRGB, red: 0.231, green: 0.137, blue: 0.176, opacity: 1)
                    : Color(.sRGB, red: 0.961, green: 0.890, blue: 0.918, opacity: 1),
                foreground: theme.isDark
                    ? Color(.sRGB, red: 0.902, green: 0.627, blue: 0.722, opacity: 1)
                    : Color(.sRGB, red: 0.557, green: 0.239, blue: 0.353, opacity: 1)
            )
        }
    }

    private func presetStripSection(columns: Int) -> some View {
        let slots = Array(PresetSlots.userFacingSlots)
        let gap: CGFloat = columns == 4 ? 12 : 10
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(strings.bi("预设 A–D", "Presets A–D"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                Spacer(minLength: 0)
                Text(strings.bi("点按切换当前曲线", "Tap to switch active curve"))
                    .hoyiTypography(.navBottomLabel, singleLine: true)
                    .foregroundStyle(theme.muted)
            }
            .padding(.horizontal, 2)

            if columns == 4 {
                HStack(spacing: gap) {
                    ForEach(slots, id: \.self) { slot in
                        presetSlotCard(slot: slot)
                    }
                }
            } else {
                VStack(spacing: gap) {
                    HStack(spacing: gap) {
                        ForEach(Array(slots.prefix(2)), id: \.self) { slot in
                            presetSlotCard(slot: slot)
                        }
                    }
                    HStack(spacing: gap) {
                        ForEach(Array(slots.dropFirst(2)), id: \.self) { slot in
                            presetSlotCard(slot: slot)
                        }
                    }
                }
            }
        }
    }

    private func presetSlotCard(slot: Int) -> some View {
        let badge = presetBadgeColors(for: slot)
        let assignedId = store.quickSlotCurveIds[slot]
        let matchedItem = assignedId.flatMap { id in
            store.allCurveLibraryItems.first(where: { $0.id == id })
        }
        let fallbackFactory = assignedId.flatMap { store.factoryCurveCatalog?.curve(id: $0) }
        let curveName = matchedItem.map {
            CurveLibraryFilterPolicy.displayName(for: $0, language: store.language)
        } ?? fallbackFactory?.name
        let metaText: String = {
            if let factory = matchedItem?.factoryCurve ?? fallbackFactory {
                return "\(factory.temperatureC)°C · \(factory.flowMl) ml"
            }
            if let custom = matchedItem?.customDocument {
                if custom.isAdvancedMode {
                    let pres = CurveLibraryFilterPolicy.recipePresentation(for: custom)
                    let targetOrWater = pres.targetWeightHundredthsGram > 0
                        ? "\(CurveLibraryFilterPolicy.formatGramsCompact(hundredthsGram: pres.targetWeightHundredthsGram)) g"
                        : "\(pres.totalWaterBudgetMl) mL"
                    return "\(pres.temperatureC)°C · \(targetOrWater)"
                }
                return "\(custom.temperatureC)°C · \(custom.assignedWaterTenthsMl / 10) ml"
            }
            if let seq = matchedItem?.sequenceDocument {
                let runs = seq.buildRuns()
                let totalMl = runs.reduce(0) { $0 + $1.plannedWaterMl }
                let tempPrefix = runs.first.map { "\($0.desiredTemperatureC)°C · " } ?? ""
                return "\(tempPrefix)\(totalMl) ml"
            }
            return strings.bi("点按选择曲线", "Tap to assign")
        }()
        let isSelected = assignedId != nil && assignedId == store.activeCurveId
        let roleTag: String = {
            if isSelected { return strings.bi("当前", "Active") }
            if let custom = matchedItem?.customDocument, custom.isAdvancedMode {
                let pres = CurveLibraryFilterPolicy.recipePresentation(for: custom)
                return "\(pres.stageCount)\(strings.bi("段", " stg"))"
            }
            if matchedItem?.customDocument != nil { return strings.bi("自建", "Custom") }
            if matchedItem?.sequenceDocument != nil { return strings.bi("序列", "Seq") }
            if let factory = matchedItem?.factoryCurve ?? fallbackFactory {
                return "\(factory.segmentCount)\(strings.bi("段", " stg"))"
            }
            return "—"
        }()

        let cardShape = RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous)

        return Button {
            softHapticTrigger &+= 1
            if let assignedId {
                Task { await store.selectCurve(id: assignedId) }
            } else {
                store.selectDestination(.curves)
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(badge.letter)
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(badge.foreground)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(badge.background)
                        )

                    Spacer(minLength: 4)

                    Text(roleTag)
                        .hoyiTypography(.navBottomLabel, weightOverride: isSelected ? 700 : 500, singleLine: true)
                        .foregroundStyle(isSelected ? theme.ink : theme.muted)
                        .lineLimit(1)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(curveName ?? strings.bi("未绑定", "Empty"))
                        .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                        .foregroundStyle(curveName == nil ? theme.muted : theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .allowsTightening(true)

                    Text(metaText)
                        .hoyiTypography(.navBottomLabel, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
            .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: isPhotoWallpaper)
            .overlay(
                cardShape.strokeBorder(
                    isSelected ? theme.ink : Color.clear,
                    lineWidth: isSelected ? 1.5 : 0
                )
            )
        }
        .buttonStyle(.hoyiRow(cornerRadius: theme.groupedCardRadius))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("home_preset_slot_\(badge.letter)")
    }

    // MARK: - Persistent Safety Cards (Never Toast)

    private func blockingAlarmCard(_ alarm: CoffeeAlarm) -> some View {
        let description = store.language == .chinese ? alarm.localizedMessage : alarm.message
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.alarm)
                Text(strings("alarm_blocking_heading"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.alarm)
            }
            Text(strings.format("alarm_row", alarm.code, description))
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticAlarm, photoWallpaper: isPhotoWallpaper)
    }

    private var downlinkUnresponsiveCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(theme.alarm)
                Text(strings("downlink_unresponsive_dialog_title"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.alarm)
            }
            Text(strings("extraction_start_blocked_downlink_unresponsive"))
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                softHapticTrigger &+= 1
                if store.navigationVisibility.isVisible(.scale) && !store.isNavigationLocked {
                    store.selectDestination(.scale)
                } else {
                    showConnectionSheet = true
                }
            } label: {
                Text(strings("task_shell_action_downlink_retry"))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .padding(.horizontal, 14)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("home_downlink_retry_button")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticAlarm, photoWallpaper: isPhotoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home_downlink_danger_banner")
    }

    private func homeRecoveryTitleKey(for kind: MachineRecoveryGuide.Kind) -> String {
        switch kind {
        case .setting, .split: return "home_recovery_setting_title"
        case .sleepSchedule: return "home_recovery_schedule_title"
        case .cupReset: return "home_recovery_cups_title"
        case .sleepNow: return "home_recovery_sleep_title"
        case .brewWait: return "home_recovery_preheat_title"
        case .shot: return "home_recovery_shot_title"
        case .unknown: return "recovery_guide_title_unknown"
        }
    }

    private func homeRecoveryBodyKey(for kind: MachineRecoveryGuide.Kind) -> String {
        switch kind {
        case .setting, .split: return "home_recovery_setting_message"
        case .sleepSchedule: return "home_recovery_schedule_message"
        case .cupReset: return "home_recovery_cups_message"
        case .sleepNow: return "home_recovery_sleep_message"
        case .brewWait: return "home_recovery_preheat_message"
        case .shot: return "home_recovery_shot_message"
        case .unknown: return "recovery_guide_body_unknown"
        }
    }

    private func homeRecoveryBanner(_ guide: MachineRecoveryGuide) -> some View {
        let amberButtonInk = Color(red: 0.10, green: 0.10, blue: 0.10)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(strings(homeRecoveryTitleKey(for: guide.kind)))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Text(strings(homeRecoveryBodyKey(for: guide.kind)))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if guide.canRefreshReadback {
                    Button {
                        softHapticTrigger &+= 1
                        Task { await store.resyncUnknownMachineWrite() }
                    } label: {
                        Text(strings.bi("重新同步确认", "Resync"))
                            .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(
                                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                    .fill(theme.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                    .strokeBorder(theme.warningBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.hoyiChrome)
                    .disabled(guide.refreshBusy)
                    .accessibilityIdentifier("home_resync_unknown_button")
                }

                if store.shouldShowHomeRecoveryAcknowledgeButton {
                    if guide.canDismiss {
                        Button {
                            mediumHapticTrigger &+= 1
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
                        .accessibilityIdentifier("home_recovery_dismiss_button")
                    } else if guide.canAcknowledge {
                        Button {
                            mediumHapticTrigger &+= 1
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
                        .accessibilityIdentifier("home_recovery_acknowledge_button")
                    }
                } else if !guide.canDismiss && guide.canConnect {
                    Button {
                        softHapticTrigger &+= 1
                        if store.navigationVisibility.isVisible(.scale) && !store.isNavigationLocked {
                            store.selectDestination(.scale)
                        } else {
                            showConnectionSheet = true
                        }
                    } label: {
                        Text(strings("scale_connection_manager"))
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, photoWallpaper: isPhotoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home_recovery_banner")
    }

    private var scaleTareRecoveryBanner: some View {
        let amberButtonInk = Color(red: 0.10, green: 0.10, blue: 0.10)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi("电子秤去皮结果未确认", "Scale tare unconfirmed"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Text(strings.bi(
                    "请看一眼电子秤读数是否已归零，确认没问题后可直接关闭提醒。",
                    "Check if the scale zeroed properly, then dismiss this reminder."
                ))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                mediumHapticTrigger &+= 1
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
            .accessibilityIdentifier("home_recovery_dismiss_button")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, photoWallpaper: isPhotoWallpaper)
    }
}
