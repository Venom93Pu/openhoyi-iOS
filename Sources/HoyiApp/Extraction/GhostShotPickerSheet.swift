import HoyiData
import HoyiPresentation
import SwiftUI

/// Lightweight modal sheet for configuring the live Ghost reference curve:
/// - Toggle Ghost overlay on/off (display-only, zero BLE commands)
/// - Switch between automatic recommendation ("default bean + active curve latest 5★")
///   and manually pinning any historical shot with stored samples.
struct GhostShotPickerSheet: View {
    @Bindable var store: AppShellStore
    var photoWallpaper: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var eligibleCandidates: [GhostShotCandidate] {
        store.ghostShotCandidates.filter { $0.status != .notStarted && $0.hasSamples }
    }

    private var autoCandidate: GhostShotSelectionResult? {
        GhostShotProjection.recommend(
            candidates: eligibleCandidates,
            activeCurveId: store.ghostTargetCurveId,
            defaultBeanId: store.ghostDefaultBeanId,
            pinnedShotId: nil
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    toggleCard.hoyiTypeBoundary()
                    autoRecommendationCard.hoyiTypeBoundary()
                    candidateListCard.hoyiTypeBoundary()
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .hoyiReadableContentWidth(enabled: true)
            }
            .background(theme.page)
            .navigationTitle(strings.bi("Ghost 参考曲线", "Ghost Reference"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(strings("island_pop_close")) {
                        dismiss()
                    }
                    .frame(minWidth: 48, minHeight: 48)
                }
            }
        }
        .hoyiTypeBoundary()
    }

    private var toggleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(strings.bi("实时图叠底参考轨", "Live Dashed Ghost Overlay"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Text(strings.bi(
                        "按萃取时间对齐显示压力、流速与净液重虚线轨道，仅作视觉对比，零硬件控制交互。",
                        "Overlays semi-transparent dashed pressure, flow, and net-yield tracks aligned by elapsed seconds (display-only, zero BLE actions)."
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle(
                    "",
                    isOn: Binding(
                        get: { store.ghostReferenceEnabled },
                        set: { enabled in
                            Task { await store.setGhostReferenceEnabled(enabled) }
                        }
                    )
                )
                .labelsHidden()
                .accessibilityIdentifier("ghost_picker_enable_toggle")
            }
        }
        .padding(14)
        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
    }

    private var autoRecommendationCard: some View {
        let isAutoMode = store.pinnedGhostShotId == nil
        return VStack(alignment: .leading, spacing: 8) {
            Text(strings.bi("自动推荐模式", "Automatic Recommendation"))
                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.muted)

            Button {
                Task {
                    await store.unpinGhostShot()
                    if !store.ghostReferenceEnabled {
                        await store.setGhostReferenceEnabled(true)
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: isAutoMode ? "checkmark.circle.fill" : "sparkles")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isAutoMode ? theme.primary : theme.muted)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings.bi(
                            "自动匹配当前默认豆 + 当前曲线最近 5★",
                            "Auto: latest 5★ for default bean + active curve"
                        ))
                        .hoyiTypography(.auxiliary, weightOverride: isAutoMode ? 700 : 500)
                        .foregroundStyle(theme.ink)
                        .multilineTextAlignment(.leading)

                        if let auto = autoCandidate {
                            let durationText = auto.candidate.elapsedMs.map { String(format: "%.1fs", Double($0) / 1_000.0) } ?? "—"
                            let beanPrefix = auto.candidate.beanName.map { "\($0) · " } ?? ""
                            Text(verbatim: "\(beanPrefix)\(auto.candidate.curveName) · \(durationText)")
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                        } else {
                            Text(strings.bi(
                                "暂无匹配的 5★ 好评记录，可在下方手动钉选任意历史杯。",
                                "No matching 5★ shot found yet. Pin any historical shot below."
                            ))
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                .hoyiSurface(isAutoMode ? .selectedCard : .innerCell, cornerRadius: theme.innerCellRadius)
            }
            .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))
            .accessibilityIdentifier("ghost_picker_auto_mode_button")
        }
        .padding(14)
        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
    }

    private var candidateListCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(strings.bi("手动钉选历史标杆", "Pin a Historical Benchmark"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.muted)
                Spacer()
                Text(verbatim: "\(eligibleCandidates.count)")
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            if eligibleCandidates.isEmpty {
                Text(strings.bi(
                    "暂无含采样点的历史萃取记录。",
                    "No historical shots with saved telemetry samples yet."
                ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .padding(.vertical, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(eligibleCandidates.prefix(30)) { item in
                        let isPinned = store.pinnedGhostShotId == item.shotId
                        Button {
                            Task {
                                await store.pinGhostShot(id: item.shotId)
                                dismiss()
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isPinned ? "pin.fill" : "waveform.path.ecg")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(isPinned ? theme.primary : theme.muted)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(verbatim: item.curveName)
                                            .hoyiTypography(.auxiliary, weightOverride: isPinned ? 700 : 550)
                                            .foregroundStyle(theme.ink)
                                            .lineLimit(1)
                                        if let rating = item.rating, rating > 0 {
                                            HStack(spacing: 2) {
                                                Image(systemName: "star.fill")
                                                    .font(.system(size: 9, weight: .semibold))
                                                    .foregroundStyle(theme.preheatAmber)
                                                Text(verbatim: "\(rating)")
                                                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                                    .foregroundStyle(theme.muted)
                                                    .monospacedDigit()
                                            }
                                        }
                                    }

                                    HStack(spacing: 6) {
                                        Text(verbatim: formattedCompactDate(item.startedAtMs))
                                            .hoyiTypography(.caption, singleLine: true)
                                            .foregroundStyle(theme.muted)
                                            .monospacedDigit()
                                        if let bean = item.beanName, !bean.isEmpty {
                                            Text("·")
                                                .foregroundStyle(theme.muted)
                                            Text(verbatim: bean)
                                                .hoyiTypography(.caption, singleLine: true)
                                                .foregroundStyle(theme.muted)
                                                .lineLimit(1)
                                        }
                                        if let elapsed = item.elapsedMs {
                                            Text("·")
                                                .foregroundStyle(theme.muted)
                                            Text(verbatim: String(format: "%.1fs", Double(elapsed) / 1_000.0))
                                                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                                                .foregroundStyle(theme.ink)
                                                .monospacedDigit()
                                        }
                                    }
                                }

                                Spacer(minLength: 4)
                                if isPinned {
                                    Text(strings.bi("标杆", "Pinned"))
                                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                        .foregroundStyle(theme.primary)
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                            .hoyiSurface(isPinned ? .selectedCard : .innerCell, cornerRadius: theme.innerCellRadius)
                        }
                        .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))
                        .accessibilityIdentifier("ghost_picker_shot_\(item.shotId)")
                    }
                }
            }
        }
        .padding(14)
        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
    }

    private func formattedCompactDate(_ ms: Int64) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1_000.0))
    }
}
