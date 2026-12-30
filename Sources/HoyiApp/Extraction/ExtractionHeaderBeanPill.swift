import HoyiData
import HoyiPresentation
import SwiftUI

/// Studio v2.1 monochrome 5-state default extraction bean capsule:
/// - `DEFAULT_READY`: inverse monochrome `默认` pill + bean name + dose (`18g`) + chevron.
/// - `OVERRIDE_OR_PLAIN`: monochrome `仅本杯` tag (when overriding default) or bean icon + name + dose.
/// - `SKIPPED`: subtle monochrome capsule `本杯不用豆 · 点此恢复默认`; single tap restores default immediately.
/// - `WARNING`: warm-amber warning capsule for insufficient / depleted / archived / missing default bean.
/// - `EMPTY_SELECT`: minimal `+ 选择咖啡豆` monochrome capsule.
///
/// Visual height stays crisp at `34pt` while the interactive touch target is guaranteed `>= 48pt`.
/// Strictly zero green in Studio monochrome mode; flat subviews with `.hoyiTypeBoundary()` protect
/// the 1 MB iOS main-thread stack.
struct ExtractionHeaderBeanPill: View {
    @Bindable var store: AppShellStore
    var compact: Bool = false
    var disabled: Bool = false
    var photoWallpaper: Bool = false

    @State private var showSheet: Bool = false
    @State private var softHapticTrigger: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    fileprivate enum VisualState: Equatable {
        case defaultReady(beanName: String, doseMg: Int64)
        case overrideOrPlain(beanName: String, doseMg: Int64, overridesDefault: Bool)
        case skipped(beanName: String, doseMg: Int64)
        case warning(beanName: String, badge: String)
        case emptySelect

        var isSkipped: Bool {
            if case .skipped = self { return true }
            return false
        }
    }

    private var resolvedVisualState: VisualState {
        switch store.effectiveBeanState {
        case .defaultReady(_, _, let beanName, let doseMg):
            return .defaultReady(beanName: beanName, doseMg: doseMg)
        case .explicitOverride(let dose, let defaultBeanId, _):
            let overrides = defaultBeanId != nil && !(defaultBeanId?.isEmpty ?? true)
            return .overrideOrPlain(beanName: dose.beanName, doseMg: dose.amountMg, overridesDefault: overrides)
        case .skippedForNextShot(_, let beanName, let doseMg, _):
            return .skipped(beanName: beanName, doseMg: doseMg)
        case .defaultInsufficient(_, _, let beanName, let remainingMg, _):
            let rem = BeanQuantity.formatGrams(remainingMg)
            return .warning(
                beanName: beanName,
                badge: strings.format("extraction_bean_quick_insufficient", rem)
            )
        case .defaultDepleted(_, let beanName):
            return .warning(
                beanName: beanName,
                badge: strings("extraction_bean_quick_depleted")
            )
        case .defaultArchived(_, let beanName):
            return .warning(
                beanName: beanName,
                badge: strings("extraction_bean_fallback_disabled_title")
            )
        case .defaultMissing(_, let beanName):
            return .warning(
                beanName: beanName ?? strings("default_bean_badge"),
                badge: strings("extraction_bean_quick_missing")
            )
        case .none:
            return .emptySelect
        }
    }

    var body: some View {
        let state = resolvedVisualState
        Button {
            handleTap(state: state)
        } label: {
            ExtractionBeanPillChromeView(
                visualState: state,
                compact: compact,
                photoWallpaper: photoWallpaper
            )
            .frame(height: 34)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiChrome)
        .disabled(disabled)
        .opacity(disabled ? 0.58 : 1.0)
        .accessibilityLabel(accessibilitySummary(for: state))
        .accessibilityIdentifier("extraction_header_bean_pill")
        .hoyiHaptic(.softImpact, trigger: softHapticTrigger)
        .sheet(isPresented: $showSheet) {
            ExtractionBeanManagementSheet(store: store, photoWallpaper: photoWallpaper)
                .hoyiTypeBoundary()
        }
        .hoyiTypeBoundary()
    }

    private func handleTap(state: VisualState) {
        softHapticTrigger &+= 1
        if case .skipped = state {
            Task {
                _ = await store.restoreDefaultBeanAfterSkip()
            }
        } else {
            showSheet = true
        }
    }

    private func accessibilitySummary(for state: VisualState) -> String {
        switch state {
        case .defaultReady(let beanName, let doseMg):
            return strings.format("extraction_bean_default_ready_desc", beanName, BeanQuantity.formatGrams(doseMg))
        case .overrideOrPlain(let beanName, let doseMg, _):
            return strings.format("extraction_bean_quick_ready_desc", beanName, BeanQuantity.formatGrams(doseMg))
        case .skipped(let beanName, let doseMg):
            return strings.format("extraction_bean_restore_desc", beanName, BeanQuantity.formatGrams(doseMg))
        case .warning(let beanName, let badge):
            return "\(beanName) · \(badge)"
        case .emptySelect:
            return strings("extraction_bean_pill_select_desc")
        }
    }

    // MARK: - Monochrome Studio v2.1 Capsule Chrome

    private struct ExtractionBeanPillChromeView: View {
        let visualState: VisualState
        let compact: Bool
        let photoWallpaper: Bool

        @Environment(\.hoyiTheme) private var theme
        @Environment(\.hoyiStrings) private var strings

        private var pillFill: Color {
            switch visualState {
            case .warning:
                return theme.warningSurface
            case .skipped, .emptySelect:
                return photoWallpaper ? theme.surface.opacity(0.92) : theme.innerCellFill
            case .defaultReady, .overrideOrPlain:
                return photoWallpaper ? theme.surface.opacity(0.96) : theme.surface
            }
        }

        private var pillStroke: Color {
            switch visualState {
            case .warning:
                return theme.warningBorder
            case .skipped:
                return theme.muted.opacity(theme.isDark ? 0.45 : 0.38)
            case .emptySelect:
                return theme.cardBorderStroke
            case .defaultReady, .overrideOrPlain:
                return theme.isStudio
                    ? theme.ink.opacity(theme.isDark ? 0.22 : 0.16)
                    : theme.cardBorderStroke
            }
        }

        private var pillStrokeWidth: CGFloat {
            switch visualState {
            case .warning: return 1.0
            case .skipped: return 0.85
            default: return 0.65
            }
        }

        var body: some View {
            HStack(spacing: 6) {
                switch visualState {
                case .defaultReady(let beanName, let doseMg):
                    monochromeBadge(
                        text: strings("default_bean_badge"),
                        inverted: true
                    )
                    Text(beanName)
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    separatorBar
                    Text(strings.format("extraction_bean_quick_ready", BeanQuantity.formatGrams(doseMg)))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                    chevronIcon

                case .overrideOrPlain(let beanName, let doseMg, let overridesDefault):
                    if overridesDefault {
                        monochromeBadge(
                            text: strings("extraction_bean_pill_this_cup_only"),
                            inverted: false
                        )
                    } else {
                        Image(systemName: "cup.and.saucer")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.ink)
                    }
                    Text(beanName)
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    separatorBar
                    Text(strings.format("extraction_bean_quick_ready", BeanQuantity.formatGrams(doseMg)))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                    chevronIcon

                case .skipped(_, let doseMg):
                    let label = compact
                        ? strings.format("extraction_bean_restore_short", BeanQuantity.formatGrams(doseMg))
                        : strings("extraction_bean_pill_skipped")
                    Text(label)
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                case .warning(let beanName, let badge):
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.preheatAmber)
                    if !compact {
                        Text(beanName)
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Text(badge)
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    chevronIcon

                case .emptySelect:
                    Text(strings("extraction_bean_pill_select"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, compact ? 10 : 12)
            .frame(height: 34)
            .background(
                Capsule(style: .continuous)
                    .fill(pillFill)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        pillStroke,
                        style: visualState.isSkipped
                            ? StrokeStyle(lineWidth: pillStrokeWidth, dash: [4, 3])
                            : StrokeStyle(lineWidth: pillStrokeWidth)
                    )
            )
        }

        private func monochromeBadge(text: String, inverted: Bool) -> some View {
            // Studio v2.1 monochrome: strictly black/white/warm-gray, zero green.
            let bg: Color = inverted ? theme.ink : theme.selected
            let fg: Color = inverted ? theme.surface : theme.ink
            return Text(text)
                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                .foregroundStyle(fg)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule(style: .continuous).fill(bg))
                .fixedSize(horizontal: true, vertical: false)
        }

        private var separatorBar: some View {
            Rectangle()
                .fill(theme.hairlineColor)
                .frame(width: 1, height: 12)
        }

        private var chevronIcon: some View {
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(theme.muted)
        }
    }
}

// MARK: - Bean Action & Switch Sheet (Flat Subviews + .hoyiTypeBoundary())

private struct ExtractionBeanManagementSheet: View {
    private enum SelectionMode: String, CaseIterable, Identifiable {
        case thisCup
        case setDefault

        var id: String { rawValue }
    }

    @Bindable var store: AppShellStore
    let photoWallpaper: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var selectionMode: SelectionMode = .thisCup
    @State private var doseTenthsGram: Int = 180
    @State private var actionError: String?
    @State private var isBusy: Bool = false
    @State private var hapticTrigger: Int = 0

    private var activeBatches: [BatchBalance] {
        store.beanBalances.filter { balance in
            let meta = store.beanMetadataSnapshot.batches[balance.batch.id]
            let status = BeanMetadataStore.effectiveStorageStatus(meta)
            let disabled = meta?.archived == true
                || status.caseInsensitiveCompare(BeanMetadataStore.statusDone) == .orderedSame
                || status.caseInsensitiveCompare(BeanMetadataStore.statusFrozen) == .orderedSame
            return !disabled && balance.balanceMg > 0
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    currentStatusCard.hoyiTypeBoundary()

                    if let actionError {
                        Text(actionError)
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(theme.alarm)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius)
                    }

                    quickControlsCard.hoyiTypeBoundary()
                    beanPickerCard.hoyiTypeBoundary()
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .hoyiReadableContentWidth(enabled: true)
            }
            .hoyiTypeBoundary()
            .background(theme.page)
            .navigationTitle(strings("default_bean_toggle_label"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("extraction_bean_dialog_close")) {
                        dismiss()
                    }
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
            }
            .onAppear {
                syncInitialDoseAndMode()
            }
            .hoyiHaptic(.selection, trigger: hapticTrigger)
        }
    }

    private var currentStatusCard: some View {
        HoyiGroupedSection(photoWallpaper: false, contentPadding: 12, spacing: 10) {
            switch store.effectiveBeanState {
            case .defaultReady(_, _, let beanName, let doseMg):
                HStack(spacing: 8) {
                    Text(strings("default_bean_badge"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.surface)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.ink))
                    Text(beanName)
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(BeanQuantity.formatGrams(doseMg)) g")
                        .hoyiNumericReadout(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                }
                HoyiInlineFooterNote(
                    text: strings("default_bean_dose_dialog_hint")
                )

            case .explicitOverride(let dose, let defaultBeanId, let defaultBeanName):
                HStack(spacing: 8) {
                    Text(strings("extraction_bean_dialog_this_cup_badge"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.selected))
                    Text(dose.beanName)
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(BeanQuantity.formatGrams(dose.amountMg)) g")
                        .hoyiNumericReadout(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                }
                if defaultBeanId != nil, let defaultName = defaultBeanName, !defaultName.isEmpty {
                    HoyiInlineFooterNote(
                        text: strings.format("extraction_bean_override_notice", defaultName)
                    )
                }

            case .skippedForNextShot(_, let beanName, let doseMg, _):
                VStack(alignment: .leading, spacing: 6) {
                    Text(strings("home_dose_default_skipped"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Text(strings.format("extraction_bean_restore_desc", beanName, BeanQuantity.formatGrams(doseMg)))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                }

            case .defaultInsufficient(let batchId, _, let beanName, let remainingMg, let requestedMg):
                VStack(alignment: .leading, spacing: 8) {
                    Label(strings("extraction_bean_fallback_insufficient_title"), systemImage: "exclamationmark.triangle.fill")
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.preheatAmber)
                    Text(
                        strings.format(
                            "extraction_bean_fallback_insufficient_body",
                            beanName,
                            BeanQuantity.formatGrams(remainingMg),
                            BeanQuantity.formatGrams(requestedMg)
                        )
                    )
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)

                    Button {
                        performAction {
                            _ = try await store.prepareBeanDose(batchId: batchId, doseMg: remainingMg)
                            dismiss()
                        }
                    } label: {
                        Text(strings.format("extraction_bean_fallback_use_remaining", BeanQuantity.formatGrams(remainingMg)))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                    .disabled(isBusy)
                }

            case .defaultDepleted(_, let beanName):
                warningStatusBlock(
                    title: strings("extraction_bean_fallback_depleted_title"),
                    body: strings.format("extraction_bean_fallback_depleted_body", beanName)
                )

            case .defaultArchived(_, let beanName):
                warningStatusBlock(
                    title: strings("extraction_bean_fallback_disabled_title"),
                    body: strings.format("extraction_bean_fallback_disabled_body", beanName)
                )

            case .defaultMissing(_, let beanName):
                warningStatusBlock(
                    title: strings("extraction_bean_fallback_disabled_title"),
                    body: strings.format("extraction_bean_fallback_disabled_body", beanName ?? strings("default_bean_badge"))
                )

            case .none:
                Text(strings("extraction_bean_pill_select_desc"))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
            }
        }
    }

    private func warningStatusBlock(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .hoyiTypography(.action, weightOverride: 700)
                .foregroundStyle(theme.preheatAmber)
            Text(body)
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var quickControlsCard: some View {
        HoyiGroupedSection(photoWallpaper: false, contentPadding: 12, spacing: 10) {
            HoyiNumericStepperRow(
                title: strings("journal_dose"),
                value: $doseTenthsGram,
                range: 10...1000,
                step: 5,
                format: .tenths(unit: "g"),
                accent: theme.ink,
                accessibilityId: "extraction_bean_dose_stepper"
            )

            switch store.effectiveBeanState {
            case .defaultReady(_, let beanId, _, let currentDoseMg):
                let targetDoseMg = Int64(doseTenthsGram) * 100
                if targetDoseMg != currentDoseMg {
                    Button {
                        performAction {
                            _ = try await store.updateDefaultBeanDose(beanId: beanId, doseMg: targetDoseMg)
                            dismiss()
                        }
                    } label: {
                        Text(strings("default_bean_dose_save"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                    .disabled(isBusy)
                }

                HStack(spacing: 8) {
                    Button {
                        performAction {
                            _ = try await store.skipDefaultBeanForNextShot()
                            dismiss()
                        }
                    } label: {
                        Text(strings("extraction_bean_skip_action"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .disabled(isBusy)
                    .accessibilityIdentifier("extraction_bean_skip_button")

                    Button {
                        performAction {
                            try await store.clearDefaultBean()
                            dismiss()
                        }
                    } label: {
                        Text(strings("extraction_bean_clear_default"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                    .disabled(isBusy)
                    .accessibilityIdentifier("extraction_bean_clear_default_button")
                }

            case .explicitOverride(let dose, let defaultBeanId, _):
                VStack(spacing: 8) {
                    Button {
                        performAction {
                            try await store.clearPreparedBeanDose()
                            dismiss()
                        }
                    } label: {
                        Text(defaultBeanId != nil
                            ? strings("extraction_bean_cancel_override")
                            : strings.bi("取消本杯备豆", "Clear prepared bean"))
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .disabled(isBusy)
                    .accessibilityIdentifier("extraction_bean_cancel_override_button")

                    if store.defaultBeanConfig?.beanId != dose.beanId {
                        Button {
                            performAction {
                                try await store.setDefaultBean(
                                    beanId: dose.beanId,
                                    preferredBatchId: dose.batchId,
                                    doseMg: Int64(doseTenthsGram) * 100
                                )
                                try? await store.clearPreparedBeanDose()
                                dismiss()
                            }
                        } label: {
                            Text(strings("extraction_bean_set_as_default"))
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                        .disabled(isBusy)
                        .accessibilityIdentifier("extraction_bean_promote_default_button")
                    }
                }

            case .skippedForNextShot:
                Button {
                    performAction {
                        _ = await store.restoreDefaultBeanAfterSkip()
                        dismiss()
                    }
                } label: {
                    Text(strings.bi("恢复默认萃取豆", "Restore default bean"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .disabled(isBusy)
                .accessibilityIdentifier("extraction_bean_restore_button")

            case .defaultInsufficient, .defaultDepleted, .defaultArchived, .defaultMissing:
                Button {
                    performAction {
                        try await store.clearDefaultBean()
                        dismiss()
                    }
                } label: {
                    Text(strings("extraction_bean_clear_default"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                .disabled(isBusy)
                .accessibilityIdentifier("extraction_bean_clear_default_button")

            case .none:
                EmptyView()
            }
        }
    }

    private var beanPickerCard: some View {
        HoyiGroupedSection(
            title: strings("extraction_bean_info_change"),
            photoWallpaper: false,
            contentPadding: 12,
            spacing: 10
        ) {
            Picker(strings("extraction_bean_info_change"), selection: $selectionMode) {
                Text(strings("extraction_bean_pill_this_cup_only")).tag(SelectionMode.thisCup)
                Text(strings("extraction_bean_set_as_default")).tag(SelectionMode.setDefault)
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 48)

            if activeBatches.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(strings.bi("豆仓暂无可用库存豆，请先前往豆仓添加咖啡豆。", "No active beans in stock. Add beans in the Beans tab first."))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                    if store.navigationVisibility.isVisible(.beans) {
                        Button {
                            dismiss()
                            store.selectDestination(.beans)
                        } label: {
                            Text(strings.bi("前往豆仓", "Open Beans"))
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    }
                }
            } else {
                // Use VStack (not unkeyed LazyVStack) to prevent iOS 26 theme-switch cell caching glitches.
                VStack(spacing: 8) {
                    ForEach(activeBatches, id: \.batch.id) { item in
                        beanRowButton(for: item)
                    }
                }
            }
        }
    }

    private func beanRowButton(for item: BatchBalance) -> some View {
        let beanId = item.batch.bean.id
        let displayName = store.beanMetadataSnapshot.beans[beanId]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (displayName?.isEmpty == false) ? displayName! : item.batch.bean.name
        let isCurrentDefault = store.defaultBeanConfig?.beanId == beanId
        let requestedMg = Int64(doseTenthsGram) * 100
        let insufficientForThisCup = selectionMode == .thisCup && item.balanceMg < requestedMg

        return Button {
            performAction {
                let doseMg = min(requestedMg, item.balanceMg)
                switch selectionMode {
                case .thisCup:
                    _ = try await store.prepareBeanDose(batchId: item.batch.id, doseMg: max(100, doseMg))
                case .setDefault:
                    try await store.setDefaultBean(
                        beanId: beanId,
                        preferredBatchId: item.batch.id,
                        doseMg: requestedMg
                    )
                    if store.beanPreparationState?.shotId == nil && store.beanPreparationState != nil {
                        try? await store.clearPreparedBeanDose()
                    }
                }
                dismiss()
            }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .hoyiTypography(.action, weightOverride: 550)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        if isCurrentDefault {
                            Text(strings("default_bean_badge"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.surface)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule(style: .continuous).fill(theme.ink))
                        }
                    }
                    Text("\(strings.bi("剩余", "Left")) \(BeanQuantity.formatGrams(item.balanceMg)) g")
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(insufficientForThisCup ? theme.preheatAmber : theme.muted)
                        .monospacedDigit()
                }
                Spacer(minLength: 4)
                Text(selectionMode == .setDefault
                    ? strings("extraction_bean_set_as_default")
                    : (insufficientForThisCup
                        ? strings.format("extraction_bean_fallback_use_remaining", BeanQuantity.formatGrams(item.balanceMg))
                        : "\(BeanQuantity.formatGrams(requestedMg)) g"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius)
        }
        .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))
        .disabled(isBusy)
    }

    private func syncInitialDoseAndMode() {
        switch store.effectiveBeanState {
        case .defaultReady(_, _, _, let doseMg):
            doseTenthsGram = max(10, min(1000, Int((doseMg + 50) / 100)))
            selectionMode = .thisCup
        case .explicitOverride(let dose, _, _):
            doseTenthsGram = max(10, min(1000, Int((dose.amountMg + 50) / 100)))
            selectionMode = .thisCup
        case .skippedForNextShot(_, _, let doseMg, _):
            doseTenthsGram = max(10, min(1000, Int((doseMg + 50) / 100)))
            selectionMode = .thisCup
        case .defaultInsufficient(_, _, _, _, let requestedMg):
            doseTenthsGram = max(10, min(1000, Int((requestedMg + 50) / 100)))
            selectionMode = .setDefault
        case .defaultDepleted, .defaultArchived, .defaultMissing:
            doseTenthsGram = 180
            selectionMode = .setDefault
        case .none:
            doseTenthsGram = 180
            selectionMode = .setDefault
        }
    }

    private func performAction(_ operation: @escaping () async throws -> Void) {
        actionError = nil
        isBusy = true
        hapticTrigger &+= 1
        Task {
            defer { isBusy = false }
            do {
                try await operation()
            } catch {
                actionError = error.localizedDescription
            }
        }
    }
}
