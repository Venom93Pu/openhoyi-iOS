import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI

// MARK: - Minimalist Thin-Stroke Coffee Bean Card Vector Icon (PR #385)

/// Minimalist thin-stroke coffee-bean card vector icon (`"todayMenu"` in PR #385):
/// - Outer rounded rectangle `(3.5, 2.8, 20.5, 21.2)` (`r = 2.9`) in a `24×24` coordinate grid
/// - Centered coffee bean ellipse `(8.3, 6.7, 15.7, 17.3)` rotated clockwise `24°` around `(12, 12)`
/// - S-shaped center crease `M 12.2,7.0 C 9.8,10.2 14.2,13.8 11.8,17.0` rotated with the bean
struct TodayMenuBeanCardIcon: View {
    let color: Color
    var size: CGFloat = CGFloat(TodayBeanMenuPresentation.homeEntryIconSizePt)

    var body: some View {
        Canvas { context, canvasSize in
            let scale = min(canvasSize.width, canvasSize.height) / 24.0
            let lineWidth = max(1.15, 1.55 * scale)
            let strokeStyle = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            // Outer rounded card border: (3.5, 2.8) .. (20.5, 21.2), corner radius 2.9
            let outerRect = CGRect(
                x: 3.5 * scale,
                y: 2.8 * scale,
                width: 17.0 * scale,
                height: 18.4 * scale
            )
            let cardPath = Path(roundedRect: outerRect, cornerRadius: 2.9 * scale, style: .continuous)
            context.stroke(cardPath, with: .color(color), style: strokeStyle)

            // Coffee bean ellipse + S-curve crease rotated +24° clockwise around (12, 12)
            let center = CGPoint(x: 12.0 * scale, y: 12.0 * scale)
            let angle = Angle.degrees(24.0)
            var beanContext = context
            beanContext.translateBy(x: center.x, y: center.y)
            beanContext.rotate(by: angle)
            beanContext.translateBy(x: -center.x, y: -center.y)

            let beanRect = CGRect(
                x: 8.3 * scale,
                y: 6.7 * scale,
                width: 7.4 * scale,
                height: 10.6 * scale
            )
            let ellipsePath = Path(ellipseIn: beanRect)
            beanContext.stroke(ellipsePath, with: .color(color), style: strokeStyle)

            var creasePath = Path()
            creasePath.move(to: CGPoint(x: 12.2 * scale, y: 7.0 * scale))
            creasePath.addCurve(
                to: CGPoint(x: 11.8 * scale, y: 17.0 * scale),
                control1: CGPoint(x: 9.8 * scale, y: 10.2 * scale),
                control2: CGPoint(x: 14.2 * scale, y: 13.8 * scale)
            )
            beanContext.stroke(creasePath, with: .color(color), style: strokeStyle)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Shared 3-State Front-Card Grind Row (PR #385)

/// Renders the front-card grind recommendation row adhering to `CardGrindRowVisibility`:
/// - `.visible`: inline hairline + single-line monospaced `研磨 / Grind` and primary setting (tail-truncated if long)
/// - `.invisiblePlaceholder`: identical layout height at `opacity(0)` and `.accessibilityHidden(true)` so
///   wide horizontal cards stay aligned `0pt` along their bottom edge
/// - `.gone`: collapses completely (`0pt`) when `showCardGrind == false`, on phone portrait, or when no card has grind
struct TodayMenuCardGrindRow: View {
    let visibility: CardGrindRowVisibility
    let recommendationText: String?
    let language: AppLanguage

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        switch visibility {
        case .gone:
            EmptyView()
        case .invisiblePlaceholder:
            rowContent(value: "—")
                .opacity(0)
                .accessibilityHidden(true)
        case .visible:
            rowContent(value: recommendationText ?? "")
                .accessibilityIdentifier("today_menu_card_grind_row")
        }
    }

    private func rowContent(value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HoyiHairlineDivider()
            HStack(spacing: 8) {
                Text(TodayBeanMenuPresentation.cardGrindLabel(language: language))
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                Text(verbatim: value)
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.top, 2)
    }
}

// MARK: - Today Bean Menu Full Presentation Model

struct TodayBeanMenuEntry: Identifiable {
    let index: Int
    let balance: BatchBalance
    let beanMeta: BeanMetadata
    let batchMeta: BatchMetadata
    let phase: BeanPhaseInfo
    let displayName: String
    let isPrepared: Bool
    let isDefaultBean: Bool
    let isLastCup: Bool
    let defaultCurveName: String?
    let grindEvaluation: BeanGrindRecommendation.EvaluationResult

    var id: String { balance.batch.id }
    var grindRecommendation: BeanGrindRecommendation? { grindEvaluation.recommendation }
    var latestNextAdjustment: String? { grindEvaluation.latestNextAdjustment }
}

// MARK: - Guest-Facing Today's Bean Menu Sheet (PR #385)

/// Full guest-facing「今日豆单 / Today's Bean Menu」modal sheet with:
/// - Bar signature header, on-shelf counter, and Management modal (`show_card_grind` toggle + curation)
/// - Wide horizontal tasting-card carousel (3-state `CardGrindRowVisibility` with `0pt` bottom alignment)
///   and compact vertical card list on phone portrait (collapsing empty grind rows to `0pt`)
/// - Guest bean detail overlay/sheet with 2×2 spec grid, warm light-grey「参考研磨 / Reference Grind」strip
///   (always shown when data exists even if front cards hide grind), and「冲这一支 → / Brew This →」action.
struct TodayBeanMenuSheetView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision
    var onBrewPrepared: (() -> Void)? = nil
    var onOpenBeansTab: (() -> Void)? = nil

    @State private var selectedEntryId: String?
    @State private var showingManageSheet: Bool = false
    @State private var inlineErrorMessage: String?
    @State private var isPreparingBrew: Bool = false
    @State private var hapticTrigger: Int = 0

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiIsPortrait) private var isPortrait

    private var todayEpochDay: Int64 {
        BeanCalendarDay.todayEpochDay()
    }

    private var visibleEntries: [TodayBeanMenuEntry] {
        let menu = store.todayMenuSnapshot
        let filtered = store.beanBalances.filter { balance in
            let batchId = balance.batch.id
            let batchMeta = store.beanMetadataSnapshot.batches[batchId]
            let status = BeanMetadataStore.effectiveStorageStatus(batchMeta)
            let isHold = status == BeanMetadataStore.statusFrozen || status == BeanMetadataStore.statusTransit
            let isExplicitlyShownHold = (status == BeanMetadataStore.statusFrozen
                || status == BeanMetadataStore.statusTransit
                || status == BeanMetadataStore.statusChilled)
                && menu.shownHoldBatchIds.contains(batchId)
                && balance.balanceMg > 0
                && status != BeanMetadataStore.statusDone
            let archivedOrEmpty = balance.balanceMg <= 0
                || batchMeta?.archived == true
                || status == BeanMetadataStore.statusDone

            if menu.hiddenBatchIds.contains(batchId) {
                return false
            }
            if isExplicitlyShownHold {
                return true
            }
            if isHold || archivedOrEmpty {
                return false
            }
            return true
        }
        let sorted = filtered.sorted { lhs, rhs in
            let lhsPinned = store.beanMetadataSnapshot.beans[lhs.batch.bean.id]?.pinned == true
            let rhsPinned = store.beanMetadataSnapshot.beans[rhs.batch.bean.id]?.pinned == true
            if lhsPinned != rhsPinned {
                return lhsPinned
            }
            let lhsName = resolvedDisplayName(for: lhs.batch)
            let rhsName = resolvedDisplayName(for: rhs.batch)
            if lhsName != rhsName {
                return lhsName.localizedStandardCompare(rhsName) == .orderedAscending
            }
            return lhs.batch.id < rhs.batch.id
        }
        return sorted.enumerated().map { index, balance in
            let beanMeta = store.beanMetadataSnapshot.beans[balance.batch.bean.id] ?? BeanMetadata()
            let batchMeta = store.beanMetadataSnapshot.batches[balance.batch.id] ?? BatchMetadata()
            let phase = BeanMetadataStore.beanPhase(
                batch: balance.batch,
                beanMeta: beanMeta,
                batchMeta: batchMeta,
                todayEpochDay: todayEpochDay
            )
            let doseMg = (beanMeta.defaultDoseMg).flatMap { $0 > 0 ? $0 : nil } ?? 18_000
            let isLastCup = balance.balanceMg > 0 && balance.balanceMg < doseMg * 2
            let eval = store.evaluateGrindRecommendation(
                for: balance.batch.bean.id,
                brewStyleCode: beanMeta.brewStyle,
                defaultCurveId: beanMeta.defaultCurveId,
                lastGrind: beanMeta.lastGrind
            )
            let curveName = resolvedCurveName(for: beanMeta.defaultCurveId)
            return TodayBeanMenuEntry(
                index: index,
                balance: balance,
                beanMeta: beanMeta,
                batchMeta: batchMeta,
                phase: phase,
                displayName: resolvedDisplayName(for: balance.batch),
                isPrepared: store.beanPreparationState?.batchId == balance.batch.id,
                isDefaultBean: store.isDefaultBeanBatchBadgeVisible(for: balance),
                isLastCup: isLastCup,
                defaultCurveName: curveName,
                grindEvaluation: eval
            )
        }
    }

    private var selectedEntry: TodayBeanMenuEntry? {
        guard let selectedEntryId else { return nil }
        return visibleEntries.first(where: { $0.id == selectedEntryId })
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let isWideHorizontal = !isPortrait && geometry.size.width >= 600
                let entries = visibleEntries
                let anyHasGrind = entries.contains { $0.grindRecommendation != nil }

                VStack(alignment: .leading, spacing: 0) {
                    menuHeaderBar(count: entries.count).hoyiTypeBoundary()

                    if let inlineErrorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(theme.alarm)
                            Text(inlineErrorMessage)
                                .hoyiTypography(.caption, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius)
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .hoyiTypeBoundary()
                    }

                    if entries.isEmpty {
                        emptyStateView.hoyiTypeBoundary()
                    } else if isWideHorizontal {
                        wideCarouselContent(
                            entries: entries,
                            anyHasGrind: anyHasGrind,
                            availableHeight: geometry.size.height
                        )
                        .hoyiTypeBoundary()
                    } else {
                        portraitListContent(
                            entries: entries,
                            anyHasGrind: anyHasGrind
                        )
                        .hoyiTypeBoundary()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background(theme.page)
            .toolbar(.hidden, for: .navigationBar)
            .hoyiHaptic(.softImpact, trigger: hapticTrigger)
            .sheet(isPresented: $showingManageSheet) {
                TodayBeanMenuManageSheet(store: store)
            }
            .sheet(
                isPresented: Binding(
                    get: { selectedEntry != nil },
                    set: { if !$0 { selectedEntryId = nil } }
                )
            ) {
                if let entry = selectedEntry {
                    TodayBeanMenuDetailSheet(
                        entry: entry,
                        isBusy: isPreparingBrew,
                        onBrewThis: {
                            Task { await brewSelectedEntry(entry) }
                        }
                    )
                }
            }
        }
        .hoyiTypeBoundary()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today_bean_menu_sheet_root")
    }

    // MARK: - Top Header Bar

    private func menuHeaderBar(count: Int) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.todayMenuSnapshot.barSignature)
                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .textCase(.uppercase)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(strings("today_menu_title"))
                        .hoyiTypography(decision.compactHome ? .section : .title, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    if count > 0 {
                        Text(strings.format("today_menu_on_shelf_count", count))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 8)

            Button {
                hapticTrigger &+= 1
                showingManageSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .semibold))
                    Text(strings("today_menu_manage"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                }
                .padding(.horizontal, 12)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .capsule))
            .accessibilityIdentifier("today_menu_manage_button")

            Button {
                hapticTrigger &+= 1
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.ink)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(theme.innerCellFill))
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiChrome)
            .accessibilityLabel(strings("today_menu_close_cd"))
            .accessibilityIdentifier("today_menu_close_button")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) {
            HoyiHairlineDivider()
        }
    }

    // MARK: - Wide Horizontal Carousel (0pt Equal-Bottom Alignment)

    private func wideCarouselContent(
        entries: [TodayBeanMenuEntry],
        anyHasGrind: Bool,
        availableHeight: CGFloat
    ) -> some View {
        let cardWidth: CGFloat = decision.compactHome ? 276 : 304
        let cardMinHeight: CGFloat = decision.compactHome ? 226 : min(340, max(268, availableHeight - 170))
        return VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(entries) { entry in
                        let visibility = TodayBeanMenuPresentation.cardGrindRowVisibility(
                            showCardGrind: store.todayMenuShowCardGrind,
                            hasGrind: entry.grindRecommendation != nil,
                            isWideHorizontalLayout: true,
                            anyVisibleCardHasGrind: anyHasGrind
                        )
                        TodayBeanMenuCardView(
                            entry: entry,
                            grindVisibility: visibility,
                            showCardGrind: store.todayMenuShowCardGrind,
                            isHorizontalCard: true,
                            cardMinHeight: cardMinHeight,
                            onSelect: {
                                hapticTrigger &+= 1
                                selectedEntryId = entry.id
                            }
                        )
                        .frame(width: cardWidth)
                        .hoyiTypeBoundary()
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }

            HStack(spacing: 6) {
                Image(systemName: "hand.draw")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.muted)
                Text(strings.format("today_menu_carousel_hint", entries.count))
                    .hoyiTypography(.caption, weightOverride: 400, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
        }
    }

    // MARK: - Portrait Vertical Stack (Compact, Zero Empty Grind Placeholder)

    private func portraitListContent(
        entries: [TodayBeanMenuEntry],
        anyHasGrind: Bool
    ) -> some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(entries) { entry in
                    let visibility = TodayBeanMenuPresentation.cardGrindRowVisibility(
                        showCardGrind: store.todayMenuShowCardGrind,
                        hasGrind: entry.grindRecommendation != nil,
                        isWideHorizontalLayout: false,
                        anyVisibleCardHasGrind: anyHasGrind
                    )
                    TodayBeanMenuCardView(
                        entry: entry,
                        grindVisibility: visibility,
                        showCardGrind: store.todayMenuShowCardGrind,
                        isHorizontalCard: false,
                        cardMinHeight: nil,
                        onSelect: {
                            hapticTrigger &+= 1
                            selectedEntryId = entry.id
                        }
                    )
                    .hoyiTypeBoundary()
                }
            }
            .padding(16)
            .hoyiReadableContentWidth(enabled: true)
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            TodayMenuBeanCardIcon(color: theme.muted, size: 34)
            Text(strings("today_menu_empty_title"))
                .hoyiTypography(.section, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .multilineTextAlignment(.center)
            Text(strings("today_menu_empty_subtitle"))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            HStack(spacing: 10) {
                Button {
                    hapticTrigger &+= 1
                    showingManageSheet = true
                } label: {
                    Text(strings("today_menu_empty_manage_action"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .padding(.horizontal, 18)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .capsule))

                if let onOpenBeansTab {
                    Button {
                        hapticTrigger &+= 1
                        dismiss()
                        onOpenBeansTab()
                    } label: {
                        Text(strings("today_menu_empty_return_beans"))
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 18)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .capsule))
                }
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions & Helpers

    private func resolvedDisplayName(for batch: BeanBatch) -> String {
        let custom = store.beanMetadataSnapshot.beans[batch.bean.id]?.displayName
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? batch.bean.name : custom
    }

    private func resolvedCurveName(for rawCurveId: String) -> String? {
        let trimmed = rawCurveId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let item = store.allCurveLibraryItems.first(where: { $0.id == trimmed }) {
            return CurveLibraryFilterPolicy.displayName(for: item, language: store.language)
        }
        if let spec = AdvancedCurveCatalog.template(for: trimmed) {
            return spec.name(localeIsZh: store.language == .chinese)
        }
        if let factory = store.factoryCurveCatalog?.curve(id: trimmed) {
            return factory.name
        }
        return nil
    }

    private func brewSelectedEntry(_ entry: TodayBeanMenuEntry) async {
        guard !isPreparingBrew else { return }
        isPreparingBrew = true
        inlineErrorMessage = nil
        defer { isPreparingBrew = false }

        do {
            if entry.balance.balanceMg > 0 {
                let resolved = store.beanDoseLookup.resolveDose(
                    beanId: entry.balance.batch.bean.id,
                    beanMeta: entry.beanMeta
                )
                let doseMg = min(max(1_000, resolved.doseMg), entry.balance.balanceMg)
                _ = try await store.prepareBeanDose(batchId: entry.balance.batch.id, doseMg: doseMg)
            }
            let curveId = entry.beanMeta.defaultCurveId.trimmingCharacters(in: .whitespacesAndNewlines)
            if !curveId.isEmpty,
               store.allCurveLibraryItems.contains(where: { $0.id == curveId }) {
                await store.selectCurve(id: curveId)
            }
            selectedEntryId = nil
            dismiss()
            onBrewPrepared?()
        } catch {
            inlineErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - Guest-Facing Bean Card

private struct TodayBeanMenuCardView: View {
    let entry: TodayBeanMenuEntry
    let grindVisibility: CardGrindRowVisibility
    let showCardGrind: Bool
    let isHorizontalCard: Bool
    let cardMinHeight: CGFloat?
    let onSelect: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var glaze: (start: Color, end: Color) {
        let light: [(UInt32, UInt32)] = [
            (0xC7D6B6, 0xB4C6A3),
            (0xE8C4C6, 0xD9AEB3),
            (0xE6D4BC, 0xD6BFA2),
            (0xBACDE3, 0xA3B9D4),
            (0xCEC7E3, 0xB9B0D3),
        ]
        let dark: [(UInt32, UInt32)] = [
            (0x364938, 0x29382B),
            (0x583A42, 0x432B31),
            (0x544635, 0x3F3427),
            (0x354960, 0x273749),
            (0x463E5E, 0x342E47),
        ]
        let pair = (theme.isDark ? dark : light)[entry.index % 5]
        return (srgb(pair.0), srgb(pair.1))
    }

    private func srgb(_ hex: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: 1.0
        )
    }

    private var badgeText: String {
        if let days = entry.phase.daysSinceRoast, days >= 0 {
            let capped = min(days, 999)
            return capped < 10 ? "D+0\(capped)" : "D+\(capped)"
        }
        let oneBased = min(max(entry.index + 1, 1), 99)
        return oneBased < 10 ? "0\(oneBased)" : "\(oneBased)"
    }

    private var subtitleParts: [String] {
        [entry.beanMeta.roaster, entry.beanMeta.country, entry.beanMeta.process]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var roastSegments: Int? {
        let normalized = entry.beanMeta.roastLevel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normalized.isEmpty {
            if normalized.contains("极浅") || normalized.contains("extra light") || normalized.contains("nordic") { return 1 }
            if normalized.contains("中浅") || normalized.contains("light-medium") || normalized.contains("light medium") || normalized.contains("medium-light") { return 3 }
            if normalized.contains("浅") || normalized.contains("light") { return 2 }
            if normalized.contains("中深") || normalized.contains("medium-dark") || normalized.contains("medium dark") { return 5 }
            if normalized.contains("深") || normalized.contains("dark") || normalized.contains("french") || normalized.contains("italian") { return 6 }
            if normalized.contains("中") || normalized.contains("medium") || normalized.contains("omni") || normalized.contains("全能") { return 4 }
        }
        if let agtron = entry.beanMeta.agtron, agtron > 0 {
            switch agtron {
            case 80...: return 1
            case 70..<80: return 2
            case 62..<70: return 3
            case 52..<62: return 4
            case 42..<52: return 5
            default: return 6
            }
        }
        return nil
    }

    private var roastLabel: String {
        [entry.beanMeta.roastLevel, entry.beanMeta.agtron.map { "#\($0)" }]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private var phaseTagText: String? {
        switch entry.phase.phase {
        case .resting:
            if let days = entry.phase.daysSinceRoast {
                return strings.format("bean_v3_phase_resting_short", days)
            }
            return strings("today_menu_phase_resting")
        case .peak: return strings("today_menu_phase_peak")
        case .decline: return strings("today_menu_phase_decline")
        case .frozen: return strings("bean_v3_phase_frozen")
        case .chilled: return strings("bean_v3_phase_chilled")
        case .transit: return strings("bean_v3_status_transit")
        case .done, .unknown: return nil
        }
    }

    private var combinedAccessibilityLabel: String {
        var parts = [entry.displayName]
        if !subtitleParts.isEmpty {
            parts.append(subtitleParts.joined(separator: ", "))
        }
        if let phase = phaseTagText {
            parts.append(phase)
        }
        if let grindFragment = TodayBeanMenuPresentation.cardAccessibilityGrindFragment(
            showCardGrind: showCardGrind,
            recommendation: entry.grindRecommendation,
            language: strings.language
        ) {
            parts.append(grindFragment)
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        let coverInk: Color = theme.isDark
            ? Color(.sRGB, red: 0.94, green: 0.94, blue: 0.95, opacity: 1)
            : Color(.sRGB, red: 0.11, green: 0.11, blue: 0.13, opacity: 1)
        let flavorText = entry.beanMeta.flavorNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let cardShape = RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous)

        return Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 0) {
                // Morandi glaze header band
                HStack(alignment: .center, spacing: 8) {
                    StudioDotMatrixView(
                        text: badgeText,
                        dotStep: 2.7,
                        dotRadius: 1.15,
                        onColor: coverInk,
                        offColor: coverInk.opacity(theme.isDark ? 0.18 : 0.14),
                        showOffDots: true,
                        fallbackRole: .action,
                        fallbackWeight: 700,
                        fallbackColor: coverInk,
                        accessibilityLabelText: badgeText
                    )
                    Spacer(minLength: 6)
                    if entry.isLastCup {
                        Text(strings("today_menu_last_cup"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.isDark ? Color(red: 0.10, green: 0.10, blue: 0.10) : .white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.isDark ? theme.preheatAmber : coverInk.opacity(0.84))
                            )
                    } else if entry.isPrepared {
                        Text(strings.bi("已备豆", "Prepared"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(coverInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(coverInk.opacity(theme.isDark ? 0.18 : 0.12))
                            )
                    } else if let tag = phaseTagText {
                        Text(tag)
                            .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                            .foregroundStyle(coverInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(coverInk.opacity(theme.isDark ? 0.16 : 0.10))
                            )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [glaze.start, glaze.end],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

                // Spec plaque body
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .center, spacing: 6) {
                        if entry.beanMeta.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(theme.primary)
                        }
                        Text(entry.displayName)
                            .hoyiTypography(.section, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        if entry.isDefaultBean {
                            Text(strings("default_bean_badge"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.onPrimary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule(style: .continuous).fill(theme.primary))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        Spacer(minLength: 0)
                    }

                    if !subtitleParts.isEmpty {
                        Text(subtitleParts.joined(separator: " · "))
                            .hoyiTypography(.caption, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }

                    if let roastSegments {
                        HStack(spacing: 6) {
                            HStack(spacing: 3) {
                                ForEach(1...6, id: \.self) { step in
                                    Capsule(style: .continuous)
                                        .fill(step <= roastSegments
                                            ? (theme.isStudio ? theme.ink : theme.coffee)
                                            : theme.border.opacity(theme.isDark ? 0.55 : 0.45))
                                        .frame(width: 14, height: 4)
                                }
                            }
                            if !roastLabel.isEmpty {
                                Text(roastLabel)
                                    .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                                    .foregroundStyle(theme.muted)
                                    .lineLimit(1)
                            }
                        }
                    }

                    if !flavorText.isEmpty {
                        Text(flavorText)
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let curveName = entry.defaultCurveName, !curveName.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "waveform.path")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(theme.muted)
                            Text(curveName)
                                .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                    }

                    if isHorizontalCard {
                        Spacer(minLength: 4)
                    }

                    // 3-state front-card grind recommendation row (aligned 0pt on wide horizontal layouts)
                    TodayMenuCardGrindRow(
                        visibility: grindVisibility,
                        recommendationText: entry.grindRecommendation?.displayText,
                        language: strings.language
                    )

                    HStack {
                        Text(verbatim: "\(BeanQuantity.formatGrams(entry.balance.balanceMg)) g")
                            .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                        Spacer(minLength: 6)
                        Text(strings("today_menu_tap_to_brew"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: cardMinHeight, alignment: .topLeading)
            }
            .clipShape(cardShape)
            .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius)
        }
        .buttonStyle(.hoyiRow(cornerRadius: theme.groupedCardRadius))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(combinedAccessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("today_menu_card_\(entry.id)")
    }
}

// MARK: - Guest Bean Detail Sheet (2×2 Spec Grid + Warm Reference Grind Strip + Brew CTA)

private struct TodayBeanMenuDetailSheet: View {
    let entry: TodayBeanMenuEntry
    let isBusy: Bool
    let onBrewThis: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var originValue: String {
        let parts = [entry.beanMeta.country, entry.beanMeta.region, entry.beanMeta.farm, entry.beanMeta.altitude]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private var processValue: String {
        let parts = [entry.beanMeta.process, entry.beanMeta.variety]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private var roastValue: String {
        let parts = [entry.beanMeta.roastLevel, entry.beanMeta.agtron.map { "Agtron #\($0)" }]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private var agingValue: String {
        let phaseLabel: String = {
            switch entry.phase.phase {
            case .resting: return strings("today_menu_phase_resting")
            case .peak: return strings("today_menu_phase_peak")
            case .decline: return strings("today_menu_phase_decline")
            case .frozen: return strings("bean_v3_phase_frozen")
            case .chilled: return strings("bean_v3_phase_chilled")
            case .transit: return strings("bean_v3_status_transit")
            case .done: return strings("bean_v3_phase_done")
            case .unknown: return strings("today_menu_status_on_bar")
            }
        }()
        if let days = entry.phase.daysSinceRoast, days >= 0 {
            return "\(phaseLabel) · D+\(days)"
        }
        return phaseLabel
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Header Card
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(entry.displayName)
                                .hoyiTypography(.title, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            Text(verbatim: "\(BeanQuantity.formatGrams(entry.balance.balanceMg)) g")
                                .hoyiNumericReadout(.action, weightOverride: 700)
                                .foregroundStyle(theme.muted)
                        }

                        if !entry.beanMeta.roaster.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(entry.beanMeta.roaster)
                                .hoyiTypography(.auxiliary, weightOverride: 550)
                                .foregroundStyle(theme.muted)
                        }

                        let flavor = entry.beanMeta.flavorNotes.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !flavor.isEmpty {
                            Text(flavor)
                                .hoyiTypography(.body)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 4)
                        }

                        if let curveName = entry.defaultCurveName, !curveName.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "waveform.path")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(theme.muted)
                                Text(strings.bi("默认曲线：\(curveName)", "Default profile: \(curveName)"))
                                    .hoyiTypography(.caption, weightOverride: 550)
                                    .foregroundStyle(theme.muted)
                                    .lineLimit(1)
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius)
                    .hoyiTypeBoundary()

                    // 2×2 Spec Grid (non-lazy VStack + HStack — zero LazyVGrid)
                    VStack(spacing: 10) {
                        HStack(alignment: .top, spacing: 10) {
                            specCell(title: strings("today_menu_spec_origin_altitude"), value: originValue)
                            specCell(title: strings("bean_v3_process"), value: processValue)
                        }
                        HStack(alignment: .top, spacing: 10) {
                            specCell(title: strings("bean_v3_roast_level"), value: roastValue)
                            specCell(title: strings("today_menu_spec_status_window"), value: agingValue)
                        }
                    }
                    .hoyiTypeBoundary()

                    // Warm light-grey Reference Grind strip strictly BETWEEN 2×2 spec grid and Brew CTA.
                    // Always displayed whenever data exists even when front-card showCardGrind == false.
                    if TodayBeanMenuPresentation.shouldShowDetailReferenceGrindCard(
                        recommendation: entry.grindRecommendation,
                        latestNextAdjustment: entry.latestNextAdjustment
                    ) {
                        BeanReferenceGrindStrip(
                            recommendation: entry.grindRecommendation,
                            latestNextAdjustment: entry.latestNextAdjustment,
                            language: strings.language
                        )
                        .hoyiTypeBoundary()
                    }

                    // Primary CTA: Brew This Bean
                    VStack(spacing: 6) {
                        Button(action: onBrewThis) {
                            HStack(spacing: 8) {
                                Text(strings("today_menu_brew_this_cta"))
                                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            }
                            .frame(maxWidth: .infinity)
                            .hoyiPrimaryTouchTarget()
                        }
                        .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                        .disabled(isBusy)
                        .accessibilityIdentifier("today_menu_brew_this_button")

                        Text(strings("today_menu_detail_brew_hint"))
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .multilineTextAlignment(.center)
                    }
                    .hoyiTypeBoundary()
                }
                .padding(16)
                .hoyiReadableContentWidth(enabled: true)
            }
            .background(theme.page)
            .navigationTitle(strings("today_menu_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("today_menu_close_cd")) {
                        dismiss()
                    }
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
            }
        }
        .hoyiTypeBoundary()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today_menu_detail_sheet")
    }

    private func specCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.muted)
                .lineLimit(1)
            Text(verbatim: value)
                .hoyiTypography(.auxiliary, weightOverride: 550)
                .foregroundStyle(value == "—" ? theme.muted : theme.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius)
    }
}

// MARK: - Management Modal (Show Card Grind Toggle + Bar Signature + Visibility Curation)

private struct TodayBeanMenuManageSheet: View {
    @Bindable var store: AppShellStore

    @State private var signatureDraft: String = ""
    @State private var didLoadSignature: Bool = false
    @State private var expandHoldSection: Bool = false
    @State private var isBusy: Bool = false
    @State private var errorMessage: String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var eligibleBalances: [BatchBalance] {
        store.beanBalances.filter { balance in
            let meta = store.beanMetadataSnapshot.batches[balance.batch.id]
            let status = BeanMetadataStore.effectiveStorageStatus(meta)
            let isHold = status == BeanMetadataStore.statusFrozen || status == BeanMetadataStore.statusTransit
            let archivedOrEmpty = balance.balanceMg <= 0
                || meta?.archived == true
                || status == BeanMetadataStore.statusDone
            return !isHold && !archivedOrEmpty
        }
        .sorted { lhs, rhs in
            displayName(for: lhs.batch).localizedStandardCompare(displayName(for: rhs.batch)) == .orderedAscending
        }
    }

    private var holdBalances: [BatchBalance] {
        store.beanBalances.filter { balance in
            let meta = store.beanMetadataSnapshot.batches[balance.batch.id]
            let status = BeanMetadataStore.effectiveStorageStatus(meta)
            return (status == BeanMetadataStore.statusFrozen || status == BeanMetadataStore.statusTransit)
                && balance.balanceMg > 0
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(theme.alarm)
                            Text(errorMessage)
                                .hoyiTypography(.caption, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius)
                        .hoyiTypeBoundary()
                    }

                    // Card grind display toggle (persisted immediately to `today_bean_menu/show_card_grind`)
                    HoyiGroupedSection(title: strings.bi("卡片显示", "Card Display")) {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(HoyiV010Strings.string("today_menu_manage_show_card_grind", language: strings.language))
                                    .hoyiTypography(.action, weightOverride: 700)
                                    .foregroundStyle(theme.ink)
                                Text(HoyiV010Strings.string("today_menu_manage_show_card_grind_desc", language: strings.language))
                                    .hoyiTypography(.caption)
                                    .foregroundStyle(theme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Toggle(
                                HoyiV010Strings.string("today_menu_manage_show_card_grind", language: strings.language),
                                isOn: Binding(
                                    get: { store.todayMenuShowCardGrind },
                                    set: { nextValue in
                                        Task { await store.updateTodayMenuShowCardGrind(nextValue) }
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(StudioMonochromeToggleStyle())
                            .accessibilityLabel(HoyiV010Strings.string("today_menu_manage_show_card_grind", language: strings.language))
                            .accessibilityIdentifier("today_menu_show_card_grind_toggle")
                        }
                    }
                    .hoyiTypeBoundary()

                    // Bar Signature
                    HoyiGroupedSection(title: strings("today_menu_manage_signature_label")) {
                        HStack(spacing: 8) {
                            TextField(TodayBeanMenuStore.defaultBarSignature, text: $signatureDraft)
                                .textFieldStyle(.plain)
                                .hoyiTypography(.body)
                                .foregroundStyle(theme.ink)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 48)
                                .hoyiSurface(.inputField)
                                .onChange(of: signatureDraft) { _, newValue in
                                    let capped = capUTF16(newValue, maxUnits: TodayBeanMenuStore.maxSignatureChars)
                                    if capped != newValue {
                                        signatureDraft = capped
                                    }
                                }

                            Text(verbatim: "\(signatureDraft.utf16.count)/\(TodayBeanMenuStore.maxSignatureChars)")
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()

                            Button {
                                Task { await saveSignature() }
                            } label: {
                                Text(strings.bi("保存", "Save"))
                                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                    .padding(.horizontal, 14)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(.hoyiPrimary(shape: .capsule))
                            .disabled(isBusy)
                        }
                    }
                    .hoyiTypeBoundary()

                    // On-Bar Visibility Selection
                    HoyiGroupedSection(title: strings("today_menu_manage_filter_label")) {
                        if eligibleBalances.isEmpty {
                            Text(strings("today_menu_manage_no_eligible"))
                                .hoyiTypography(.auxiliary)
                                .foregroundStyle(theme.muted)
                                .padding(.vertical, 4)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(eligibleBalances, id: \.batch.id) { balance in
                                    let isVisible = !store.todayMenuSnapshot.hiddenBatchIds.contains(balance.batch.id)
                                    Button {
                                        Task { await toggleHidden(batchId: balance.batch.id) }
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: isVisible ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 18, weight: .medium))
                                                .foregroundStyle(isVisible ? theme.primary : theme.muted)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(displayName(for: balance.batch))
                                                    .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                                                    .foregroundStyle(theme.ink)
                                                    .lineLimit(1)
                                                Text(verbatim: "\(BeanQuantity.formatGrams(balance.balanceMg)) g")
                                                    .hoyiTypography(.navBottomLabel, singleLine: true)
                                                    .foregroundStyle(theme.muted)
                                                    .monospacedDigit()
                                            }
                                            Spacer(minLength: 4)
                                        }
                                        .padding(.horizontal, 10)
                                        .frame(minHeight: 48)
                                        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius)
                                    }
                                    .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))
                                }
                            }
                        }
                    }
                    .hoyiTypeBoundary()

                    // Optional Hold Batches (Transit / Frozen)
                    if !holdBalances.isEmpty {
                        HoyiGroupedSection(
                            title: strings.format(
                                "today_menu_manage_hold_section_shown",
                                holdBalances.count,
                                store.todayMenuSnapshot.shownHoldBatchIds.count
                            )
                        ) {
                            Button {
                                expandHoldSection.toggle()
                            } label: {
                                HStack {
                                    Text(expandHoldSection
                                        ? strings("today_menu_manage_hold_collapse")
                                        : strings("today_menu_manage_hold_expand"))
                                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                        .foregroundStyle(theme.ink)
                                    Spacer()
                                    Image(systemName: expandHoldSection ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(theme.muted)
                                }
                                .frame(minHeight: 48)
                            }
                            .buttonStyle(.plain)

                            if expandHoldSection {
                                VStack(spacing: 6) {
                                    ForEach(holdBalances, id: \.batch.id) { hold in
                                        let shown = store.todayMenuSnapshot.shownHoldBatchIds.contains(hold.batch.id)
                                        Button {
                                            Task { await toggleHold(batchId: hold.batch.id) }
                                        } label: {
                                            HStack(spacing: 10) {
                                                Image(systemName: shown ? "checkmark.circle.fill" : "circle")
                                                    .font(.system(size: 18, weight: .medium))
                                                    .foregroundStyle(shown ? theme.primary : theme.muted)
                                                Text(displayName(for: hold.batch))
                                                    .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                                                    .foregroundStyle(theme.ink)
                                                    .lineLimit(1)
                                                Spacer(minLength: 4)
                                                Text(verbatim: "\(BeanQuantity.formatGrams(hold.balanceMg)) g")
                                                    .hoyiTypography(.navBottomLabel, singleLine: true)
                                                    .foregroundStyle(theme.muted)
                                                    .monospacedDigit()
                                            }
                                            .padding(.horizontal, 10)
                                            .frame(minHeight: 48)
                                            .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius)
                                        }
                                        .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))
                                    }
                                }
                            }
                        }
                        .hoyiTypeBoundary()
                    }
                }
                .padding(16)
                .hoyiReadableContentWidth(enabled: true)
            }
            .background(theme.page)
            .navigationTitle(strings("today_menu_manage_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(strings("today_menu_manage_done")) {
                        dismiss()
                    }
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .accessibilityIdentifier("today_menu_manage_done_button")
                }
            }
            .onAppear {
                if !didLoadSignature {
                    didLoadSignature = true
                    signatureDraft = store.todayMenuSnapshot.customBarSignature ?? store.todayMenuSnapshot.barSignature
                }
            }
        }
        .hoyiTypeBoundary()
    }

    private func displayName(for batch: BeanBatch) -> String {
        let custom = store.beanMetadataSnapshot.beans[batch.bean.id]?.displayName
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? batch.bean.name : custom
    }

    private func capUTF16(_ value: String, maxUnits: Int) -> String {
        guard value.utf16.count > maxUnits else { return value }
        var out = ""
        var used = 0
        for scalar in value.unicodeScalars {
            let cost = scalar.utf16.count
            if used + cost > maxUnits { break }
            out.unicodeScalars.append(scalar)
            used += cost
        }
        return out
    }

    private func saveSignature() async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await store.setTodayMenuSignature(signatureDraft)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func toggleHidden(batchId: String) async {
        do {
            try await store.toggleTodayMenuHidden(batchId: batchId)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func toggleHold(batchId: String) async {
        do {
            try await store.toggleTodayMenuHold(batchId: batchId)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

extension View {
    @ViewBuilder
    func todayMenuPagePresentationSizing() -> some View {
        if #available(iOS 18.0, *) {
            self.presentationSizing(.page)
        } else {
            self
        }
    }
}
