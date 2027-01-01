import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// Modal preview sheet converting a recorded extraction shot (especially a manual left-lever pull)
/// into a strictly validated Schema 4 `AdvancedCurveProfile` via `LeverToAutoCurveFitter`.
///
/// Layout & safety invariants:
/// - Root wrapped in `NavigationStack` with `.interactiveDismissDisabled(true)` so `956×440pt`
///   landscape scroll overshoots never accidentally dismiss the preview.
/// - Non-lazy 3-tier granularity bar and 4-metric error summary strip (`HStack`, zero `LazyVGrid`),
///   all interactive controls `>= 48×48pt`.
/// - Live overlay `Canvas` plots raw measured `P(t)` (muted dashed) beneath fitted stage plateaus
///   planned by `CurveStageSplinePlanner` (solid constant pressure, dashed follow pressure, solid
///   flow, dashed zero-baseline bloom, smooth C¹ S-bridges, vertical stage cut markers, and
///   collision-free bottom-axis compact exit annotations).
/// - Every static sub-section boundary is wrapped in `.hoyiTypeBoundary()` to keep Release `arm64`
///   SwiftUI stack depth well inside the 1 MB real-device limit.
struct LeverToAutoCloneSheetView: View {
    private struct FitCacheKey: Equatable {
        let sourceEntryId: String
        let sampleCount: Int
        let granularity: CurveFitGranularity
        let localeIsZh: Bool
        let curveId: String
    }

    let sourceEntry: ShotHistoryEntry
    let sourceName: String
    let samples: [ShotPoint]
    let photoWallpaper: Bool
    let onOpenInEditor: (CurveFitResult) -> Void
    let onDismiss: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var granularity: CurveFitGranularity = .balanced
    @State private var selectedStageIndex: Int? = nil
    @State private var draftCurveId: String = CustomCurveDocument.newId()
    @State private var cachedKey: FitCacheKey? = nil
    @State private var cachedOutcome: Result<CurveFitResult, LeverToAutoCurveFitError>? = nil
    @State private var hapticTrigger: Int = 0

    private static let posix = Locale(identifier: "en_US_POSIX")

    init(
        sourceEntry: ShotHistoryEntry,
        sourceName: String,
        samples: [ShotPoint],
        photoWallpaper: Bool,
        onOpenInEditor: @escaping (CurveFitResult) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.sourceEntry = sourceEntry
        self.sourceName = sourceName
        self.samples = samples
        self.photoWallpaper = photoWallpaper
        self.onOpenInEditor = onOpenInEditor
        self.onDismiss = onDismiss
    }

    private var localeIsZh: Bool {
        strings.language == .chinese
    }

    private var currentCacheKey: FitCacheKey {
        FitCacheKey(
            sourceEntryId: sourceEntry.id,
            sampleCount: samples.count,
            granularity: granularity,
            localeIsZh: localeIsZh,
            curveId: draftCurveId
        )
    }

    private var activeSamples: [ShotPoint] {
        Self.normalizeActiveSamples(samples)
    }

    private var resolvedOutcome: Result<CurveFitResult, LeverToAutoCurveFitError> {
        if cachedKey == currentCacheKey, let cachedOutcome {
            return cachedOutcome
        }
        return computeFit(for: currentCacheKey)
    }

    private var currentFitResult: CurveFitResult? {
        if case .success(let result) = resolvedOutcome {
            return result
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                // Use `verticalSizeClass` instead of `proxy.size.height` so iPadOS software
                // keyboard appearance never flips `isWideSplit` / `isCompactHeight`, while
                // compact-height iPhone landscape (`956×440pt`) still collapses to single-column.
                let isWideSplit = proxy.size.width >= 760 && verticalSizeClass != .compact
                let isCompactHeight = verticalSizeClass == .compact
                let outcome = resolvedOutcome
                let active = activeSamples

                Group {
                    if isWideSplit {
                        splitLayoutContent(
                            totalWidth: proxy.size.width,
                            outcome: outcome,
                            activeSamples: active
                        )
                    } else {
                        singleColumnContent(
                            outcome: outcome,
                            activeSamples: active,
                            isCompactHeight: isCompactHeight
                        )
                    }
                }
                .hoyiTypeBoundary()
            }
            .hoyiTypeBoundary()
            .background(theme.page)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomActionBar(fitResult: currentFitResult)
                    .hoyiTypeBoundary()
            }
            .hoyiHaptic(.selection, trigger: hapticTrigger)
            .navigationTitle(strings.bi("克隆为高级曲线", "Clone to Advanced Curve"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onDismiss) {
                        Text(strings.bi("关闭", "Close"))
                            .hoyiTouchTarget()
                    }
                    .accessibilityIdentifier("clone_sheet_close_button")
                }
            }
            .onAppear {
                refreshFitCache()
            }
            .onChange(of: granularity) { _, _ in
                selectedStageIndex = nil
                refreshFitCache()
            }
            .onChange(of: strings.language) { _, _ in
                refreshFitCache()
            }
            .onChange(of: sourceEntry.id) { _, _ in
                selectedStageIndex = nil
                refreshFitCache()
            }
            .onChange(of: samples.count) { _, _ in
                refreshFitCache()
            }
        }
        .interactiveDismissDisabled(true)
        .cloneSheetPagePresentationSizing()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lever_to_auto_clone_sheet_root")
    }

    // MARK: - Dual-Device Adaptive Layouts

    private func splitLayoutContent(
        totalWidth: CGFloat,
        outcome: Result<CurveFitResult, LeverToAutoCurveFitError>,
        activeSamples: [ShotPoint]
    ) -> some View {
        let leftWidth = min(max(totalWidth * 0.54, 400), 600)
        return HStack(alignment: .top, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    sourceSummaryCard(fitResult: outcome.successValue, activeSamples: activeSamples)
                        .hoyiTypeBoundary()
                    granularitySelectorSection
                        .hoyiTypeBoundary()

                    switch outcome {
                    case .success(let result):
                        overlayPreviewSection(
                            result: result,
                            activeSamples: activeSamples,
                            chartHeight: 226
                        )
                        .hoyiTypeBoundary()

                        errorSummarySection(result: result)
                            .hoyiTypeBoundary()

                        if result.degradedWithoutScale {
                            noScaleNoticeBanner
                                .hoyiTypeBoundary()
                        }

                    case .failure(let error):
                        fitErrorBanner(error)
                            .hoyiTypeBoundary()
                    }
                }
                .padding(.vertical, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.leading, CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .frame(width: leftWidth)
            .hoyiTypeBoundary()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch outcome {
                    case .success(let result):
                        stageListSection(result: result)
                            .hoyiTypeBoundary()
                    case .failure:
                        insufficientSamplesGuidanceCard
                            .hoyiTypeBoundary()
                    }
                }
                .padding(.vertical, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.trailing, CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .frame(maxWidth: .infinity)
            .hoyiTypeBoundary()
        }
    }

    private func singleColumnContent(
        outcome: Result<CurveFitResult, LeverToAutoCurveFitError>,
        activeSamples: [ShotPoint],
        isCompactHeight: Bool
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isCompactHeight ? 10 : 14) {
                sourceSummaryCard(fitResult: outcome.successValue, activeSamples: activeSamples)
                    .hoyiTypeBoundary()
                granularitySelectorSection
                    .hoyiTypeBoundary()

                switch outcome {
                case .success(let result):
                    overlayPreviewSection(
                        result: result,
                        activeSamples: activeSamples,
                        chartHeight: isCompactHeight ? 186 : 214
                    )
                    .hoyiTypeBoundary()

                    errorSummarySection(result: result)
                        .hoyiTypeBoundary()

                    if result.degradedWithoutScale {
                        noScaleNoticeBanner
                            .hoyiTypeBoundary()
                    }

                    stageListSection(result: result)
                        .hoyiTypeBoundary()

                case .failure(let error):
                    fitErrorBanner(error)
                        .hoyiTypeBoundary()
                }
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .hoyiReadableContentWidth(enabled: true)
        }
    }

    // MARK: - Source Shot Summary Header

    private func sourceSummaryCard(
        fitResult: CurveFitResult?,
        activeSamples: [ShotPoint]
    ) -> some View {
        let trimmedName = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty
            ? strings.bi("历史萃取记录", "Recorded Shot")
            : trimmedName
        let durationSeconds = resolvedDurationSeconds(activeSamples: activeSamples)
        let netGrams = resolvedNetBeverageGrams(fitResult: fitResult, activeSamples: activeSamples)

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(strings.bi("源杯萃取参考", "Source Shot"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                Text(displayName)
                    .hoyiTypography(.body, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if let durationSeconds {
                    compactMetaPill(
                        text: String(format: "%.1fs", locale: Self.posix, durationSeconds),
                        tint: theme.ink,
                        background: theme.innerCellFill
                    )
                }
                if let netGrams {
                    compactMetaPill(
                        text: "\(netGrams)g",
                        tint: theme.weight,
                        background: theme.weight.opacity(theme.isDark ? 0.22 : 0.12)
                    )
                } else if fitResult?.degradedWithoutScale == true {
                    compactMetaPill(
                        text: strings.bi("无秤", "No Scale"),
                        tint: theme.preheatAmber,
                        background: theme.preheatAmber.opacity(theme.isDark ? 0.22 : 0.14)
                    )
                }
                if let stageCount = fitResult?.profile.stages.count {
                    compactMetaPill(
                        text: strings.bi("\(stageCount) 段", "\(stageCount) stg"),
                        tint: theme.pressure,
                        background: theme.pressure.opacity(theme.isDark ? 0.22 : 0.12)
                    )
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
    }

    private func compactMetaPill(text: String, tint: Color, background: Color) -> some View {
        Text(verbatim: text)
            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
            .foregroundStyle(tint)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule(style: .continuous).fill(background))
    }

    // MARK: - 3-Tier Granularity Selector (Non-Lazy `HStack`, `>= 48×48pt`)

    private var granularitySelectorSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(strings.bi("拟合精细度", "Fit Granularity"))
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.muted)
                .padding(.horizontal, 6)

            HStack(spacing: 6) {
                ForEach(CurveFitGranularity.allCases, id: \.self) { tier in
                    granularityButton(for: tier)
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity)
            .hoyiSurface(.card, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        }
    }

    private func granularityButton(for tier: CurveFitGranularity) -> some View {
        let selected = (granularity == tier)
        return Button {
            guard granularity != tier else { return }
            granularity = tier
            hapticTrigger &+= 1
        } label: {
            Text(granularityTitle(for: tier))
                .hoyiTypography(.caption, weightOverride: selected ? 700 : 550, singleLine: true)
                .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.74)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                .background(
                    RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                        .fill(selected ? theme.primary : theme.innerCellFill)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(granularityAccessibilityId(for: tier))
    }

    private func granularityTitle(for tier: CurveFitGranularity) -> String {
        switch tier {
        case .simple:
            return strings.bi("精简 · 3–4 段", "Simple · 3–4")
        case .balanced:
            return strings.bi("均衡 · 5–8 段", "Balanced · 5–8")
        case .detailed:
            return strings.bi("精细 · 最多 16 段", "Detailed · Up to 16")
        }
    }

    private func granularityAccessibilityId(for tier: CurveFitGranularity) -> String {
        switch tier {
        case .simple:
            return "clone_granularity_simple"
        case .balanced:
            return "clone_granularity_balanced"
        case .detailed:
            return "clone_granularity_detailed"
        }
    }

    // MARK: - Live Overlay Preview Section

    private func overlayPreviewSection(
        result: CurveFitResult,
        activeSamples: [ShotPoint],
        chartHeight: CGFloat
    ) -> some View {
        let hasConstantPressure = result.stageSpans.contains { $0.stage.action == .pressureConstant }
        let hasFollowPressure = result.stageSpans.contains { $0.stage.action == .pressureFollow }
        let hasFlow = result.stageSpans.contains { $0.stage.action == .flow }
        let hasBloom = result.stageSpans.contains { $0.stage.action == .bloom }

        return HoyiGroupedSection(
            title: strings.bi("实测与拟合叠加预览", "Measured vs. Fitted Overlay"),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            overlayLegendStrip(
                hasConstantPressure: hasConstantPressure,
                hasFollowPressure: hasFollowPressure,
                hasFlow: hasFlow,
                hasBloom: hasBloom
            )

            LeverToAutoOverlayCanvasView(
                rawSamples: activeSamples,
                fitResult: result,
                selectedStageIndex: selectedStageIndex,
                onSelectStage: { tappedIndex in
                    if selectedStageIndex == tappedIndex {
                        selectedStageIndex = nil
                    } else {
                        selectedStageIndex = tappedIndex
                    }
                    hapticTrigger &+= 1
                }
            )
            .frame(maxWidth: .infinity)
            .frame(height: chartHeight)
            .padding(8)
            .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
            .accessibilityIdentifier("clone_overlay_preview_canvas")

            if let activeIdx = selectedStageIndex, result.stageSpans.indices.contains(activeIdx) {
                let span = result.stageSpans[activeIdx]
                HStack(spacing: 8) {
                    Text(verbatim: "#\(activeIdx + 1)")
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(stageAccentColor(for: span.stage.action))
                    Text(stageDisplayTitle(span: span, index: activeIdx))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(verbatim: stageTargetReadout(span.stage))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(stageAccentColor(for: span.stage.action))
                        .monospacedDigit()
                    Text(verbatim: "·")
                        .foregroundStyle(theme.muted)
                    Text(stageExitCopy(stage: span.stage, isFinalStage: activeIdx + 1 == result.stageSpans.count))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private func overlayLegendStrip(
        hasConstantPressure: Bool,
        hasFollowPressure: Bool,
        hasFlow: Bool,
        hasBloom: Bool
    ) -> some View {
        let bloomColor = theme.isDark
            ? Color(.sRGB, red: 0.62, green: 0.66, blue: 0.72, opacity: 0.90)
            : Color(.sRGB, red: 0.42, green: 0.46, blue: 0.52, opacity: 0.88)

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                legendSwatch(
                    label: strings.bi("实测压力", "Measured P"),
                    color: theme.muted,
                    dashed: true
                )
                if hasConstantPressure {
                    legendSwatch(
                        label: strings.bi("恒压", "Constant"),
                        color: theme.pressure,
                        dashed: false
                    )
                }
                if hasFollowPressure {
                    legendSwatch(
                        label: strings.bi("变压", "Follow"),
                        color: theme.pressure,
                        dashed: true
                    )
                }
                if hasFlow {
                    legendSwatch(
                        label: strings.bi("限流", "Flow"),
                        color: theme.tokens.waterFlow.color,
                        dashed: false
                    )
                }
                if hasBloom {
                    legendSwatch(
                        label: strings.bi("闷蒸", "Bloom"),
                        color: bloomColor,
                        dashed: true
                    )
                }
            }
        }
    }

    private func legendSwatch(label: String, color: Color, dashed: Bool) -> some View {
        HStack(spacing: 5) {
            Canvas { context, size in
                var line = Path()
                line.move(to: CGPoint(x: 0, y: size.height * 0.5))
                line.addLine(to: CGPoint(x: size.width, y: size.height * 0.5))
                let style = dashed
                    ? StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3.5, 2.5])
                    : StrokeStyle(lineWidth: 2.2, lineCap: .round)
                context.stroke(line, with: .color(color), style: style)
            }
            .frame(width: 14, height: 10)

            Text(label)
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.muted)
                .lineLimit(1)
        }
    }

    // MARK: - Honest Error Summary Strip (Non-Lazy `HStack`)

    private func errorSummarySection(result: CurveFitResult) -> some View {
        let metrics = result.metrics
        let rmseText = String(format: "±%.2f bar", locale: Self.posix, metrics.pressureRmseBar)
        let peakDeltaText = String(format: "±%.2f bar", locale: Self.posix, metrics.peakPressureDeltaBar)
        let tempText = "\(metrics.inferredTemperatureC) °C"
        let exitBasisText = metrics.usedScaleWeightExits
            ? strings.bi("液重优先", "Weight-First")
            : strings.bi("水量 / 时长", "Water / Time")

        return HStack(spacing: 8) {
            errorMetricCell(
                label: strings.bi("压力偏差", "P RMSE"),
                verbatimValue: rmseText,
                accent: theme.pressure
            )
            errorMetricCell(
                label: strings.bi("峰值偏差", "Peak Δ"),
                verbatimValue: peakDeltaText,
                accent: theme.ink
            )
            errorMetricCell(
                label: strings.bi("推算水温", "Brew Temp"),
                verbatimValue: tempText,
                accent: theme.temperature
            )
            errorMetricCell(
                label: strings.bi("切段依据", "Exit Basis"),
                verbatimValue: exitBasisText,
                accent: metrics.usedScaleWeightExits ? theme.weight : theme.water
            )
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("clone_error_summary_strip")
    }

    private func errorMetricCell(
        label: String,
        verbatimValue: String,
        accent: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.80)
            Text(verbatim: verbatimValue)
                .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                .foregroundStyle(accent)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.70)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }

    // MARK: - Unscaled Degradation Amber Notice Banner

    private var noScaleNoticeBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.preheatAmber)
                .padding(.top, 2)

            Text(strings.bi(
                "源杯无净液重记录，已自动改用注水量 / 时长切段，无秤也可直接运行",
                "No scale net weight recorded — switched to water / time exits so this profile runs without a scale."
            ))
            .hoyiTypography(.auxiliary, weightOverride: 550)
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning)
        .accessibilityIdentifier("clone_degraded_without_scale_banner")
    }

    // MARK: - Stage List Preview (Natural Barista Copy)

    private func stageListSection(result: CurveFitResult) -> some View {
        let spans = result.stageSpans
        let finalTargetText = finalStopTargetSummary(profile: result.profile)

        return HoyiGroupedSection(
            title: strings.bi("拟合阶段（\(spans.count) 段）", "Fitted Stages (\(spans.count))"),
            footer: strings.bi(
                "轻点任一阶段可在上方叠加图高亮对应区间，进入编辑器后可自由增删段与微调。",
                "Tap any stage to highlight its span above. You can add, remove, or fine-tune stages in the editor."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 8
        ) {
            if let finalTargetText {
                HStack(spacing: 8) {
                    Text(strings.bi("全段自动衔接", "Auto Stage Handoff"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Spacer(minLength: 4)
                    Text(finalTargetText)
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(result.profile.requiresScale ? theme.weight : theme.water)
                        .monospacedDigit()
                }
                .padding(.bottom, 2)
            }

            VStack(spacing: 8) {
                ForEach(Array(spans.enumerated()), id: \.offset) { idx, span in
                    stagePreviewRow(
                        index: idx,
                        span: span,
                        isFinalStage: idx + 1 == spans.count
                    )
                }
            }
        }
        .accessibilityIdentifier("clone_stage_list_section")
    }

    private func stagePreviewRow(
        index idx: Int,
        span: CurveFitStageSpan,
        isFinalStage: Bool
    ) -> some View {
        let isSelected = selectedStageIndex == idx
        let tint = stageAccentColor(for: span.stage.action)
        let actionBadge = stageActionBadgeTitle(span.stage.action)
        let targetText = stageTargetReadout(span.stage)
        let exitText = stageExitCopy(stage: span.stage, isFinalStage: isFinalStage)
        let timeSpanText = formatTimeSpan(startMs: span.startElapsedMs, endMs: span.endElapsedMs)

        return Button {
            selectedStageIndex = isSelected ? nil : idx
            hapticTrigger &+= 1
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Text(verbatim: "#\(idx + 1)")
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(isSelected ? theme.onPrimary : tint)
                    .monospacedDigit()
                    .frame(minWidth: 28, minHeight: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? tint : tint.opacity(theme.isDark ? 0.20 : 0.12))
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(stageDisplayTitle(span: span, index: idx))
                            .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)

                        Text(actionBadge)
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(tint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(tint.opacity(theme.isDark ? 0.20 : 0.12))
                            )
                    }

                    HStack(spacing: 6) {
                        Text(verbatim: timeSpanText)
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()

                        Text(verbatim: "·")
                            .foregroundStyle(theme.muted)

                        Text(verbatim: stageMeasuredMeanText(span))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 3) {
                    Text(verbatim: targetText)
                        .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                        .foregroundStyle(tint)
                        .monospacedDigit()
                        .lineLimit(1)

                    Text(exitText)
                        .hoyiTypography(.caption, weightOverride: isFinalStage ? 700 : 550, singleLine: true)
                        .foregroundStyle(isFinalStage ? theme.ink : theme.muted)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt), alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .fill(isSelected ? theme.selected : theme.innerCellFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .strokeBorder(
                        isSelected ? tint.opacity(0.85) : Color.clear,
                        lineWidth: isSelected ? 1.25 : 0
                    )
            )
        }
        .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))
        .accessibilityIdentifier("clone_stage_row_\(idx)")
    }

    // MARK: - Calm Empty / Error State

    private func fitErrorBanner(_ error: LeverToAutoCurveFitError) -> some View {
        let isInsufficient = (error == .insufficientSamples)
        let title = isInsufficient
            ? strings.bi("源杯采样不足，暂无法拟合曲线", "Not Enough Samples to Fit Curve")
            : strings.bi("当前记录暂无法生成有效曲线", "Unable to Build Valid Curve")
        let message = isInsufficient
            ? strings.bi(
                "需要至少 2 秒且包含有效压力或流速变化的连续萃取采样，才能生成可运行的高级自动曲线。",
                "At least 2 seconds of continuous extraction telemetry with active pressure or flow is needed to fit a runnable advanced curve."
            )
            : strings.bi(
                "当前分段拟合结果未能通过参数范围校验，请尝试切换精细度或选择其他完整萃取记录。",
                "The fitted stages fell outside allowed curve limits. Try another granularity or choose a complete extraction shot."
            )

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: isInsufficient ? "waveform.path.ecg" : "exclamationmark.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isInsufficient ? theme.preheatAmber : theme.alarm)
                Text(title)
                    .hoyiTypography(.section, weightOverride: 700)
                    .foregroundStyle(theme.ink)
            }
            Text(message)
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(isInsufficient ? .semanticWarning : .semanticAlarm)
        .accessibilityIdentifier("clone_insufficient_samples_banner")
    }

    private var insufficientSamplesGuidanceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(strings.bi("如何获得更好的克隆效果", "Tips for Cleaner Curve Cloning"))
                .hoyiTypography(.action, weightOverride: 700)
                .foregroundStyle(theme.ink)
            Text(strings.bi(
                "选择完整拉完且保留实测压力曲线的历史萃取记录；若同时连接电子秤记录净液重，克隆出的曲线将自动按出液重精准切段与停机。",
                "Pick a completed shot with recorded pressure telemetry. When scale net weight is recorded, cloned profiles automatically cut and stop by beverage weight."
            ))
            .hoyiTypography(.auxiliary)
            .foregroundStyle(theme.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
    }

    // MARK: - Single Bottom Primary CTA

    private func bottomActionBar(fitResult: CurveFitResult?) -> some View {
        VStack(spacing: 0) {
            HoyiHairlineDivider()

            Button {
                guard let fitResult else { return }
                hapticTrigger &+= 1
                onOpenInEditor(fitResult)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .semibold))
                    Text(strings.bi("进入高级曲线编辑器微调", "Refine in Advanced Curve Editor"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                }
                .frame(maxWidth: .infinity)
                .hoyiPrimaryTouchTarget()
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
            .disabled(fitResult == nil)
            .accessibilityIdentifier("clone_open_editor_button")
            .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .padding(.top, 10)
            .padding(.bottom, 12)
            .hoyiReadableContentWidth(enabled: true)
        }
        .hoyiChromeMaterial(photoWallpaper: photoWallpaper, edges: .bottom)
    }

    // MARK: - Fitting & Formatting Helpers

    private func refreshFitCache() {
        let key = currentCacheKey
        cachedKey = key
        cachedOutcome = computeFit(for: key)
    }

    private func computeFit(for key: FitCacheKey) -> Result<CurveFitResult, LeverToAutoCurveFitError> {
        do {
            let result = try LeverToAutoCurveFitter.fit(
                points: samples,
                sourceName: sourceName,
                granularity: key.granularity,
                localeIsZh: key.localeIsZh,
                curveId: key.curveId
            )
            return .success(result)
        } catch let fitError as LeverToAutoCurveFitError {
            return .failure(fitError)
        } catch {
            return .failure(.invalidFittedProfile(error.localizedDescription))
        }
    }

    private func stageAccentColor(for action: AdvancedCurveProfile.StageAction) -> Color {
        switch action {
        case .pressureConstant, .pressureFollow:
            return theme.pressure
        case .flow:
            return theme.tokens.waterFlow.color
        case .bloom:
            return theme.muted
        }
    }

    private func stageActionBadgeTitle(_ action: AdvancedCurveProfile.StageAction) -> String {
        switch action {
        case .pressureConstant:
            return strings.bi("恒压", "Constant")
        case .pressureFollow:
            return strings.bi("变压", "Follow")
        case .flow:
            return strings.bi("限流", "Flow")
        case .bloom:
            return strings.bi("闷蒸", "Bloom")
        }
    }

    private func stageDisplayTitle(span: CurveFitStageSpan, index: Int) -> String {
        let trimmed = span.stage.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return strings.bi("第 \(index + 1) 段", "Stage \(index + 1)")
    }

    private func stageTargetReadout(_ stage: AdvancedCurveProfile.Stage) -> String {
        switch stage.action {
        case .pressureConstant:
            return "\(CurveLibraryFilterPolicy.formatTenths(stage.targetTenths)) bar"
        case .pressureFollow:
            return "~\(CurveLibraryFilterPolicy.formatTenths(stage.targetTenths)) bar"
        case .flow:
            return "\(CurveLibraryFilterPolicy.formatTenths(stage.targetTenths)) mL/s"
        case .bloom:
            return strings.bi("停泵静置", "Pump Paused")
        }
    }

    private func stageExitCopy(
        stage: AdvancedCurveProfile.Stage,
        isFinalStage: Bool
    ) -> String {
        switch stage.exitType {
        case .weight:
            let grams = CurveLibraryFilterPolicy.formatGramsCompact(hundredthsGram: stage.exitValue)
            if isFinalStage {
                return strings.bi("停机目标 \(grams)g", "Stop Target \(grams)g")
            }
            return strings.bi("达到 \(grams)g", "At \(grams)g")
        case .time:
            if isFinalStage {
                return strings.bi("持续 \(stage.exitValue)s · 停机", "Hold \(stage.exitValue)s · Stop")
            }
            return strings.bi("持续 \(stage.exitValue)s", "Hold \(stage.exitValue)s")
        case .water:
            let ml = CurveLibraryFilterPolicy.formatTenthsCompact(stage.exitValue)
            if isFinalStage {
                return strings.bi("注水 \(ml)mL · 停机", "Water \(ml)mL · Stop")
            }
            return strings.bi("注水 \(ml)mL", "Water \(ml)mL")
        }
    }

    private func finalStopTargetSummary(profile: AdvancedCurveProfile) -> String? {
        if profile.finalTargetWeightHundredthsGram > 0 {
            let grams = CurveLibraryFilterPolicy.formatGramsCompact(
                hundredthsGram: profile.finalTargetWeightHundredthsGram
            )
            return strings.bi("停机目标 \(grams)g", "Stop Target \(grams)g")
        }
        guard let last = profile.stages.last else { return nil }
        return stageExitCopy(stage: last, isFinalStage: true)
    }

    private func stageMeasuredMeanText(_ span: CurveFitStageSpan) -> String {
        switch span.stage.action {
        case .flow:
            let q = String(format: "%.1f", locale: Self.posix, span.meanWaterFlowMlPerSec)
            return strings.bi("实测均流 \(q) mL/s", "Avg \(q) mL/s")
        case .bloom:
            let p = String(format: "%.1f", locale: Self.posix, span.meanPressureBar)
            return strings.bi("静置残压 \(p) bar", "Soak \(p) bar")
        case .pressureConstant, .pressureFollow:
            let p = String(format: "%.1f", locale: Self.posix, span.meanPressureBar)
            return strings.bi("实测均压 \(p) bar", "Avg \(p) bar")
        }
    }

    private func formatTimeSpan(startMs: Int64, endMs: Int64) -> String {
        let startSec = max(0.0, Double(startMs) / 1_000.0)
        let endSec = max(startSec, Double(endMs) / 1_000.0)
        return String(format: "%.1f–%.1fs", locale: Self.posix, startSec, endSec)
    }

    private func resolvedDurationSeconds(activeSamples: [ShotPoint]) -> Double? {
        if let first = activeSamples.first, let last = activeSamples.last, last.elapsedMs > first.elapsedMs {
            return Double(last.elapsedMs - first.elapsedMs) / 1_000.0
        }
        if let elapsedMs = sourceEntry.elapsedMs, elapsedMs > 0 {
            return Double(elapsedMs) / 1_000.0
        }
        return nil
    }

    private func resolvedNetBeverageGrams(
        fitResult: CurveFitResult?,
        activeSamples: [ShotPoint]
    ) -> String? {
        if let fitResult, fitResult.degradedWithoutScale {
            return nil
        }
        if let lastNet = activeSamples.compactMap(\.beverageHundredthsGram).last, lastNet > 0 {
            return CurveLibraryFilterPolicy.formatGramsCompact(hundredthsGram: lastNet)
        }
        if let fitResult, fitResult.profile.finalTargetWeightHundredthsGram > 0 {
            return CurveLibraryFilterPolicy.formatGramsCompact(
                hundredthsGram: fitResult.profile.finalTargetWeightHundredthsGram
            )
        }
        return nil
    }

    private static func normalizeActiveSamples(_ points: [ShotPoint]) -> [ShotPoint] {
        let active = points.filter { $0.elapsedMs >= 0 && $0.brewing != false }
        guard !active.isEmpty else { return [] }
        var strictlyOrdered = true
        for idx in 1..<active.count {
            if active[idx].elapsedMs <= active[idx - 1].elapsedMs {
                strictlyOrdered = false
                break
            }
        }
        if strictlyOrdered {
            return active
        }
        var dedup: [ShotPoint] = []
        dedup.reserveCapacity(active.count)
        for point in active.sorted(by: { $0.elapsedMs < $1.elapsedMs }) {
            if let last = dedup.last, last.elapsedMs == point.elapsedMs {
                dedup[dedup.count - 1] = point
            } else {
                dedup.append(point)
            }
        }
        return dedup
    }
}

// MARK: - Live Measured vs. Fitted Overlay Canvas

private struct LeverToAutoOverlayCanvasView: View {
    let rawSamples: [ShotPoint]
    let fitResult: CurveFitResult
    let selectedStageIndex: Int?
    let onSelectStage: (Int) -> Void

    @Environment(\.hoyiTheme) private var theme

    private var timeBounds: (tMin: Int64, durationMs: Double) {
        let rawFirst = rawSamples.first?.elapsedMs
        let spanFirst = fitResult.stageSpans.first?.startElapsedMs
        let tMin: Int64
        switch (rawFirst, spanFirst) {
        case let (a?, b?): tMin = min(a, b)
        case let (a?, nil): tMin = a
        case let (nil, b?): tMin = b
        case (nil, nil): tMin = 0
        }

        let rawLast = rawSamples.last?.elapsedMs
        let spanLast = fitResult.stageSpans.last?.endElapsedMs
        let tMax: Int64
        switch (rawLast, spanLast) {
        case let (a?, b?): tMax = max(a, b)
        case let (a?, nil): tMax = a
        case let (nil, b?): tMax = b
        case (nil, nil): tMax = 1_000
        }

        return (tMin, max(Double(tMax - tMin), 1_000.0))
    }

    private var timeAlignedStageSegments: [CurveStageSegment] {
        let bounds = timeBounds
        let spans = fitResult.stageSpans
        return spans.enumerated().map { idx, span in
            let rawStart = Double(span.startElapsedMs - bounds.tMin) / bounds.durationMs
            let rawEnd = Double(span.endElapsedMs - bounds.tMin) / bounds.durationMs
            let startX = min(max(rawStart, 0.0), 0.998)
            let endX = min(max(rawEnd, startX + 0.002), 1.0)

            let visualKind: CurveStageVisualKind
            let normalizedY: Double
            switch span.stage.action {
            case .pressureConstant:
                visualKind = .pressureConstant
                normalizedY = min(max(Double(span.stage.targetTenths) / 120.0, 0.0), 1.0)
            case .pressureFollow:
                visualKind = .pressureFollow
                normalizedY = min(max(Double(span.stage.targetTenths) / 120.0, 0.0), 1.0)
            case .flow:
                visualKind = .flow
                normalizedY = min(max(Double(span.stage.targetTenths) / 100.0, 0.0), 1.0)
            case .bloom:
                visualKind = .bloom
                normalizedY = 0.0
            }

            let exitKind: CurveStageExitAnnotation.Kind
            switch span.stage.exitType {
            case .weight: exitKind = .weight
            case .time: exitKind = .time
            case .water: exitKind = .water
            }

            let annotation = CurveStageExitAnnotation(
                stageIndex: idx,
                stageNumber: idx + 1,
                stageName: span.stage.name,
                kind: exitKind,
                rawValue: span.stage.exitValue,
                isFinalStage: idx + 1 == spans.count
            )

            return CurveStageSegment(
                startX: startX,
                endX: endX,
                normalizedY: normalizedY,
                isFlow: visualKind.isFlow,
                visualKind: visualKind,
                exitAnnotation: annotation
            )
        }
    }

    private static func plotRect(for size: CGSize, hasFlowAxis: Bool) -> CGRect {
        let leftGutter: CGFloat = 42
        let rightGutter: CGFloat = hasFlowAxis ? 44 : 10
        let topGutter: CGFloat = 10
        let bottomGutter: CGFloat = 20
        return CGRect(
            x: leftGutter,
            y: topGutter,
            width: max(size.width - leftGutter - rightGutter, 1),
            height: max(size.height - topGutter - bottomGutter, 1)
        )
    }

    var body: some View {
        let segments = timeAlignedStageSegments
        let bounds = timeBounds
        let hasFlow = segments.contains { $0.visualKind.isFlow }
        let samples = rawSamples
        let activeIdx = selectedStageIndex
        let isDark = theme.isDark
        let gridColor = theme.hairlineColor
        let inkColor = theme.ink
        let mutedColor = theme.muted
        let surfaceColor = theme.surface
        let pressureColor = theme.pressure
        let flowColor = theme.tokens.waterFlow.color
        let bloomColor = isDark
            ? Color(.sRGB, red: 0.62, green: 0.66, blue: 0.72, opacity: 0.90)
            : Color(.sRGB, red: 0.42, green: 0.46, blue: 0.52, opacity: 0.88)
        let stageColors = theme.stageColors

        func color(for kind: CurveStageVisualKind) -> Color {
            switch kind {
            case .pressureConstant, .pressureFollow:
                return pressureColor
            case .flow:
                return flowColor
            case .bloom:
                return bloomColor
            }
        }

        return GeometryReader { proxy in
            Canvas { context, size in
                let plotRect = Self.plotRect(for: size, hasFlowAxis: hasFlow)
                let plan = CurveStageSplinePlanner.plan(
                    stages: segments,
                    plotMinX: Double(plotRect.minX),
                    plotWidth: Double(plotRect.width),
                    plotMinY: Double(plotRect.minY),
                    plotHeight: Double(plotRect.height)
                )

                // Pass 0: Selected stage highlight band
                if let activeIdx, segments.indices.contains(activeIdx) {
                    let stage = segments[activeIdx]
                    let bandMinX = plotRect.minX + CGFloat(stage.startX) * plotRect.width
                    let bandWidth = max(CGFloat(stage.endX - stage.startX) * plotRect.width, 4)
                    let bandRect = CGRect(
                        x: bandMinX,
                        y: plotRect.minY,
                        width: bandWidth,
                        height: plotRect.height
                    )
                    let tint = stage.visualKind.isBloom
                        ? bloomColor
                        : (stageColors.isEmpty
                            ? color(for: stage.visualKind)
                            : stageColors[activeIdx % stageColors.count])

                    context.fill(
                        Path(roundedRect: bandRect, cornerRadius: 4),
                        with: .color(tint.opacity(isDark ? 0.22 : 0.13))
                    )
                    let topAccent = CGRect(
                        x: bandMinX + 2,
                        y: plotRect.minY,
                        width: max(bandWidth - 4, 2),
                        height: 2.5
                    )
                    context.fill(
                        Path(roundedRect: topAccent, cornerRadius: 1.25),
                        with: .color(tint.opacity(isDark ? 0.90 : 0.78))
                    )
                }

                // Pass 1: Horizontal reference gridlines + vertical dashed stage cut markers
                for step in 0...2 {
                    let y = plotRect.minY + plotRect.height * CGFloat(step) / 2.0
                    var grid = Path()
                    grid.move(to: CGPoint(x: plotRect.minX, y: y))
                    grid.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                    let style = step == 2
                        ? StrokeStyle(lineWidth: 0.75)
                        : StrokeStyle(lineWidth: 0.65, dash: [3, 3])
                    context.stroke(grid, with: .color(gridColor), style: style)
                }

                if plan.stageBoundaries.count > 1 {
                    for idx in 0..<(plan.stageBoundaries.count - 1) {
                        let cutX = CGFloat(plan.stageBoundaries[idx].endX)
                        var cutPath = Path()
                        cutPath.move(to: CGPoint(x: cutX, y: plotRect.minY))
                        cutPath.addLine(to: CGPoint(x: cutX, y: plotRect.maxY))
                        context.stroke(
                            cutPath,
                            with: .color(gridColor.opacity(isDark ? 0.90 : 0.95)),
                            style: StrokeStyle(lineWidth: 0.8, dash: [2.5, 2.5])
                        )
                    }
                }

                // Pass 2: Left pressure axis (`0..12 bar`), optional right flow axis (`0..10 mL/s`),
                // and non-overlapping bottom-axis compact exit annotations
                let leftAxisColor = hasFlow ? pressureColor.opacity(0.85) : mutedColor
                context.draw(
                    Text(verbatim: "12 bar").font(.system(size: 9, weight: .medium)).foregroundStyle(leftAxisColor),
                    at: CGPoint(x: plotRect.minX - 5, y: plotRect.minY + 4),
                    anchor: .trailing
                )
                context.draw(
                    Text(verbatim: "6").font(.system(size: 9, weight: .medium)).foregroundStyle(leftAxisColor),
                    at: CGPoint(x: plotRect.minX - 5, y: plotRect.midY),
                    anchor: .trailing
                )
                context.draw(
                    Text(verbatim: "0").font(.system(size: 9, weight: .medium)).foregroundStyle(leftAxisColor),
                    at: CGPoint(x: plotRect.minX - 5, y: plotRect.maxY - 2),
                    anchor: .trailing
                )

                if hasFlow {
                    let rightAxisColor = flowColor.opacity(0.85)
                    context.draw(
                        Text(verbatim: "10 mL/s").font(.system(size: 9, weight: .medium)).foregroundStyle(rightAxisColor),
                        at: CGPoint(x: plotRect.maxX + 5, y: plotRect.minY + 4),
                        anchor: .leading
                    )
                    context.draw(
                        Text(verbatim: "5").font(.system(size: 9, weight: .medium)).foregroundStyle(rightAxisColor),
                        at: CGPoint(x: plotRect.maxX + 5, y: plotRect.midY),
                        anchor: .leading
                    )
                    context.draw(
                        Text(verbatim: "0").font(.system(size: 9, weight: .medium)).foregroundStyle(rightAxisColor),
                        at: CGPoint(x: plotRect.maxX + 5, y: plotRect.maxY - 2),
                        anchor: .leading
                    )
                }

                drawStageCutAnnotations(
                    context: &context,
                    boundaries: plan.stageBoundaries,
                    plotRect: plotRect,
                    activeIndex: activeIdx,
                    inkColor: inkColor,
                    mutedColor: mutedColor,
                    colorForKind: color
                )

                // Pass 3: Subtle area fill under non-bloom fitted runs
                let topFillAlpha: Double = isDark ? 0.14 : 0.09
                let bottomFillAlpha: Double = 0.01
                for run in plan.runs where !run.visualKind.isBloom {
                    guard let first = run.cubics.first, let last = run.cubics.last else { continue }
                    let fillColor = color(for: run.visualKind)
                    let runTopAlpha = run.visualKind == .pressureFollow ? topFillAlpha * 0.7 : topFillAlpha

                    var fillPath = Path()
                    fillPath.move(to: CGPoint(x: first.start.x, y: Double(plotRect.maxY)))
                    fillPath.addLine(to: CGPoint(x: first.start.x, y: first.start.y))
                    for cubic in run.cubics {
                        fillPath.addCurve(
                            to: CGPoint(x: cubic.end.x, y: cubic.end.y),
                            control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y),
                            control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y)
                        )
                    }
                    fillPath.addLine(to: CGPoint(x: last.end.x, y: Double(plotRect.maxY)))
                    fillPath.closeSubpath()

                    context.fill(
                        fillPath,
                        with: .linearGradient(
                            Gradient(colors: [
                                fillColor.opacity(runTopAlpha),
                                fillColor.opacity(bottomFillAlpha),
                            ]),
                            startPoint: CGPoint(x: plotRect.midX, y: plotRect.minY),
                            endPoint: CGPoint(x: plotRect.midX, y: plotRect.maxY)
                        )
                    )
                }

                for bridge in plan.bridges where !(bridge.fromVisualKind.isBloom && bridge.toVisualKind.isBloom) {
                    let seg = bridge.segment
                    let fromColor = bridge.fromVisualKind.isBloom
                        ? color(for: bridge.toVisualKind).opacity(0.0)
                        : color(for: bridge.fromVisualKind).opacity(topFillAlpha)
                    let toColor = bridge.toVisualKind.isBloom
                        ? color(for: bridge.fromVisualKind).opacity(0.0)
                        : color(for: bridge.toVisualKind).opacity(topFillAlpha)

                    var bridgeFillPath = Path()
                    bridgeFillPath.move(to: CGPoint(x: seg.start.x, y: Double(plotRect.maxY)))
                    bridgeFillPath.addLine(to: CGPoint(x: seg.start.x, y: seg.start.y))
                    bridgeFillPath.addCurve(
                        to: CGPoint(x: seg.end.x, y: seg.end.y),
                        control1: CGPoint(x: seg.control1.x, y: seg.control1.y),
                        control2: CGPoint(x: seg.control2.x, y: seg.control2.y)
                    )
                    bridgeFillPath.addLine(to: CGPoint(x: seg.end.x, y: Double(plotRect.maxY)))
                    bridgeFillPath.closeSubpath()

                    let endX = max(seg.end.x, seg.start.x + 1.0)
                    let bottomMaskRatio = bottomFillAlpha / topFillAlpha
                    context.drawLayer { layer in
                        layer.clip(to: bridgeFillPath)
                        layer.fill(
                            Path(plotRect),
                            with: .linearGradient(
                                Gradient(colors: [fromColor, toColor]),
                                startPoint: CGPoint(x: seg.start.x, y: Double(plotRect.minY)),
                                endPoint: CGPoint(x: endX, y: Double(plotRect.minY))
                            )
                        )
                        layer.blendMode = .destinationIn
                        layer.fill(
                            Path(plotRect),
                            with: .linearGradient(
                                Gradient(colors: [
                                    Color.white.opacity(1.0),
                                    Color.white.opacity(bottomMaskRatio),
                                ]),
                                startPoint: CGPoint(x: plotRect.midX, y: plotRect.minY),
                                endPoint: CGPoint(x: plotRect.midX, y: plotRect.maxY)
                            )
                        )
                    }
                }

                // Pass 4: Raw observed pressure `P(t)` polyline (muted dashed, gap-aware)
                if samples.count >= 2 {
                    var rawPath = Path()
                    var previousMs: Int64? = nil
                    for pt in samples {
                        let normX = min(max(Double(pt.elapsedMs - bounds.tMin) / bounds.durationMs, 0.0), 1.0)
                        let pressureBar = min(max(Double(pt.pressureTenthsBar) / 10.0, 0.0), 12.0)
                        let normY = pressureBar / 12.0
                        let point = CGPoint(
                            x: plotRect.minX + CGFloat(normX) * plotRect.width,
                            y: plotRect.maxY - CGFloat(normY) * plotRect.height
                        )
                        if let prev = previousMs, (pt.elapsedMs - prev) <= ShotPhysicsDiagnostics.continuousGapMaxMs {
                            rawPath.addLine(to: point)
                        } else {
                            rawPath.move(to: point)
                        }
                        previousMs = pt.elapsedMs
                    }
                    context.stroke(
                        rawPath,
                        with: .color(mutedColor.opacity(isDark ? 0.78 : 0.70)),
                        style: StrokeStyle(
                            lineWidth: 1.6,
                            lineCap: .round,
                            lineJoin: .round,
                            dash: [3.5, 3.0]
                        )
                    )
                }

                // Pass 5: Fitted stage target plateaus (solid constant P / dashed follow P / solid flow / dashed zero bloom)
                let strokeWidth: CGFloat = 2.6
                let bloomBaselineOffset: Double = 1.5

                for run in plan.runs {
                    guard let first = run.cubics.first else { continue }
                    let strokeColor = color(for: run.visualKind)
                    let yLift = run.visualKind.isBloom ? bloomBaselineOffset : 0.0

                    var strokePath = Path()
                    strokePath.move(to: CGPoint(x: first.start.x, y: first.start.y - yLift))
                    for cubic in run.cubics {
                        strokePath.addCurve(
                            to: CGPoint(x: cubic.end.x, y: cubic.end.y - yLift),
                            control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y - yLift),
                            control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y - yLift)
                        )
                    }

                    let style: StrokeStyle
                    switch run.visualKind {
                    case .pressureConstant, .flow:
                        style = StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)
                    case .pressureFollow:
                        style = StrokeStyle(
                            lineWidth: strokeWidth,
                            lineCap: .round,
                            lineJoin: .round,
                            dash: [6.5, 3.5]
                        )
                    case .bloom:
                        style = StrokeStyle(
                            lineWidth: 2.2,
                            lineCap: .round,
                            dash: [4.0, 3.5]
                        )
                    }

                    context.stroke(strokePath, with: .color(strokeColor), style: style)
                }

                // Pass 6: Smooth C¹ gradient S-bridges + midpoint handoff dots
                for bridge in plan.bridges {
                    let seg = bridge.segment
                    let fromColor = color(for: bridge.fromVisualKind)
                    let toColor = color(for: bridge.toVisualKind)
                    let fromLift = bridge.fromVisualKind.isBloom ? bloomBaselineOffset : 0.0
                    let toLift = bridge.toVisualKind.isBloom ? bloomBaselineOffset : 0.0

                    let startPt = CGPoint(x: seg.start.x, y: seg.start.y - fromLift)
                    let c1Pt = CGPoint(x: seg.control1.x, y: seg.control1.y - fromLift)
                    let c2Pt = CGPoint(x: seg.control2.x, y: seg.control2.y - toLift)
                    let endPt = CGPoint(x: seg.end.x, y: seg.end.y - toLift)

                    var bridgePath = Path()
                    bridgePath.move(to: startPt)
                    bridgePath.addCurve(to: endPt, control1: c1Pt, control2: c2Pt)

                    let bridgeStyle: StrokeStyle = (bridge.fromVisualKind.isBloom || bridge.toVisualKind.isBloom)
                        ? StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round, dash: [4, 3])
                        : StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)

                    context.stroke(
                        bridgePath,
                        with: .linearGradient(
                            Gradient(colors: [fromColor, toColor]),
                            startPoint: startPt,
                            endPoint: endPt
                        ),
                        style: bridgeStyle
                    )

                    let center = CGPoint(
                        x: bridge.handoffPoint.x,
                        y: bridge.handoffPoint.y - (fromLift + toLift) * 0.5
                    )
                    let dotR: CGFloat = 3.2
                    let haloR: CGFloat = 5.6
                    let haloRect = CGRect(x: center.x - haloR, y: center.y - haloR, width: haloR * 2, height: haloR * 2)
                    context.fill(
                        Path(ellipseIn: haloRect),
                        with: .linearGradient(
                            Gradient(colors: [
                                fromColor.opacity(isDark ? 0.28 : 0.20),
                                toColor.opacity(isDark ? 0.28 : 0.20),
                            ]),
                            startPoint: CGPoint(x: haloRect.minX, y: center.y),
                            endPoint: CGPoint(x: haloRect.maxX, y: center.y)
                        )
                    )
                    let dotRect = CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2)
                    let dotPath = Path(ellipseIn: dotRect)
                    context.fill(
                        dotPath,
                        with: .linearGradient(
                            Gradient(colors: [fromColor, toColor]),
                            startPoint: CGPoint(x: dotRect.minX, y: center.y),
                            endPoint: CGPoint(x: dotRect.maxX, y: center.y)
                        )
                    )
                    context.stroke(dotPath, with: .color(surfaceColor.opacity(0.9)), style: StrokeStyle(lineWidth: 0.9))
                }

                // Pass 7: Active stage marker dot
                if let activeIdx, segments.indices.contains(activeIdx) {
                    let stage = segments[activeIdx]
                    let midX = plotRect.minX + CGFloat((stage.startX + stage.endX) * 0.5) * plotRect.width
                    let yLift = stage.visualKind.isBloom ? CGFloat(bloomBaselineOffset) : 0
                    let pointY = plotRect.maxY - CGFloat(stage.normalizedY) * plotRect.height - yLift
                    let markerColor = color(for: stage.visualKind)
                    let haloR: CGFloat = 7.0
                    let dotR: CGFloat = 4.0

                    context.fill(
                        Path(ellipseIn: CGRect(x: midX - haloR, y: pointY - haloR, width: haloR * 2, height: haloR * 2)),
                        with: .color(markerColor.opacity(isDark ? 0.34 : 0.22))
                    )
                    let dotPath = Path(ellipseIn: CGRect(x: midX - dotR, y: pointY - dotR, width: dotR * 2, height: dotR * 2))
                    context.fill(dotPath, with: .color(markerColor))
                    context.stroke(dotPath, with: .color(surfaceColor), style: StrokeStyle(lineWidth: 1.4))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture(coordinateSpace: .local)
                    .onEnded { value in
                        let rect = Self.plotRect(for: proxy.size, hasFlowAxis: hasFlow)
                        let normalizedX = (Double(value.location.x) - Double(rect.minX)) / max(Double(rect.width), 1.0)
                        if let tapped = CurveStageSplinePlanner.stageIndex(
                            atNormalizedX: normalizedX,
                            in: segments
                        ) {
                            onSelectStage(tapped)
                        }
                    }
            )
        }
    }

    private func drawStageCutAnnotations(
        context: inout GraphicsContext,
        boundaries: [CurveStageBoundaryAnnotation],
        plotRect: CGRect,
        activeIndex: Int?,
        inkColor: Color,
        mutedColor: Color,
        colorForKind: (CurveStageVisualKind) -> Color
    ) {
        let annotated = boundaries.compactMap { b -> (index: Int, x: CGFloat, text: String, kind: CurveStageVisualKind)? in
            guard let exit = b.exitAnnotation else { return nil }
            return (index: b.stageIndex, x: CGFloat(b.endX), text: exit.compactLabel, kind: b.visualKind)
        }
        guard !annotated.isEmpty else { return }

        let minGap: CGFloat = 36
        var occupiedRanges: [(minX: CGFloat, maxX: CGFloat)] = []
        var toDraw: [(index: Int, x: CGFloat, text: String, kind: CurveStageVisualKind, isSelected: Bool)] = []

        func tryPlace(_ item: (index: Int, x: CGFloat, text: String, kind: CurveStageVisualKind), isSelected: Bool) {
            let halfWidth = max(CGFloat(item.text.count) * 3.1 + 4, minGap * 0.45)
            let edgeInset = min(halfWidth, plotRect.width * 0.5)
            let clampedX = min(max(item.x, plotRect.minX + edgeInset), plotRect.maxX - edgeInset)
            let candidate = (minX: clampedX - halfWidth, maxX: clampedX + halfWidth)
            let overlaps = occupiedRanges.contains { existing in
                !(candidate.maxX < existing.minX || candidate.minX > existing.maxX)
            }
            guard !overlaps else { return }
            occupiedRanges.append(candidate)
            toDraw.append((index: item.index, x: clampedX, text: item.text, kind: item.kind, isSelected: isSelected))
        }

        // Priority 1: Active selected stage
        if let activeIndex, let activeItem = annotated.first(where: { $0.index == activeIndex }) {
            tryPlace(activeItem, isSelected: true)
        }
        // Priority 2: Final stage cut (stop target)
        if let lastItem = annotated.last, lastItem.index != activeIndex {
            tryPlace(lastItem, isSelected: false)
        }
        // Priority 3: Remaining stage cuts left-to-right without overlap
        for item in annotated where item.index != activeIndex && item.index != annotated.last?.index {
            tryPlace(item, isSelected: false)
        }

        let labelY = plotRect.maxY + 11
        for item in toDraw {
            let labelColor: Color = item.isSelected ? colorForKind(item.kind) : mutedColor
            context.draw(
                Text(verbatim: item.text)
                    .font(.system(size: 9, weight: item.isSelected ? .bold : .medium))
                    .foregroundStyle(item.isSelected ? (item.kind.isBloom ? inkColor : labelColor) : labelColor),
                at: CGPoint(x: item.x, y: labelY),
                anchor: .center
            )
        }
    }
}

// MARK: - Private Presentation & Result Helpers

private extension Result where Success == CurveFitResult {
    var successValue: CurveFitResult? {
        if case .success(let value) = self {
            return value
        }
        return nil
    }
}

private extension View {
    @ViewBuilder
    func cloneSheetPagePresentationSizing() -> some View {
        if #available(iOS 18.0, *) {
            self.presentationSizing(.page)
        } else {
            self
        }
    }
}
