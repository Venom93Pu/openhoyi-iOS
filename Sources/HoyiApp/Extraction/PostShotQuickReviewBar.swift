import HoyiData
import HoyiPresentation
import SwiftUI

/// Lightweight, non-blocking 3-second post-shot quick review bar mounted in settled extraction state.
/// - One-tap 1/3/5 rating, ±0.5 grind adjustment, scrollable quick flavor tags (zero `LazyVGrid`),
///   direct write to `BrewJournalStore`, collapse/dismiss toggles.
/// - Never rendered while extracting or when emergency stop is visible; never obscures bottom safe area.
struct PostShotQuickReviewBar: View {
    private static let quickFlavorTagKeys: [String] = [
        "review_tag_balanced",
        "review_tag_sweet",
        "review_tag_clean",
        "review_tag_body",
        "review_tag_sour",
        "review_tag_bitter",
        "review_tag_astringent",
    ]

    @Bindable var store: AppShellStore
    let shotId: String
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var isCollapsed: Bool = false
    @State private var selectedRating: Int? = nil
    @State private var grindDraft: String = ""
    @State private var selectedTags: Set<String> = []
    @State private var isSaving: Bool = false
    @State private var errorMessage: String?
    @State private var hapticSelectionTick: Int = 0
    @State private var hapticSuccessTick: Int = 0

    private var hasAnyInput: Bool {
        selectedRating != nil
            || !grindDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !selectedTags.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow

            if !isCollapsed {
                if let errorMessage {
                    Text(errorMessage)
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.alarm)
                }

                // 1) One-tap 1 / 3 / 5 quick rating row
                HStack(spacing: 8) {
                    ratingButton(score: 1, title: strings("review_rating_bad"))
                    ratingButton(score: 3, title: strings("review_rating_ok"))
                    ratingButton(score: 5, title: strings("review_rating_good"))
                }

                // 2) ±0.5 grind micro-adjustment row
                HStack(spacing: 8) {
                    Text(strings("journal_grind"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)

                    Spacer(minLength: 4)

                    Button {
                        grindDraft = QuickGrindAdjuster.adjust(grindDraft, delta: -QuickGrindAdjuster.defaultStep)
                        hapticSelectionTick &+= 1
                    } label: {
                        Text(verbatim: "−0.5")
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .monospacedDigit()
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("quick_review_grind_minus")

                    Text(verbatim: grindDraft.isEmpty ? "—" : grindDraft)
                        .hoyiNumericReadout(.auxiliary, weightOverride: 700, rounded: true)
                        .foregroundStyle(theme.ink)
                        .frame(minWidth: 52)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("quick_review_grind_value")

                    Button {
                        grindDraft = QuickGrindAdjuster.adjust(grindDraft, delta: QuickGrindAdjuster.defaultStep)
                        hapticSelectionTick &+= 1
                    } label: {
                        Text(verbatim: "+0.5")
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .monospacedDigit()
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("quick_review_grind_plus")
                }

                // 3) Quick flavor tags (horizontal HStack, strictly zero LazyVGrid)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.quickFlavorTagKeys, id: \.self) { key in
                            let label = strings(key)
                            let isSelected = selectedTags.contains(label)
                            Button {
                                if isSelected {
                                    selectedTags.remove(label)
                                } else {
                                    selectedTags.insert(label)
                                }
                                hapticSelectionTick &+= 1
                            } label: {
                                Text(label)
                                    .hoyiTypography(.caption, weightOverride: isSelected ? 700 : 500, singleLine: true)
                                    .padding(.horizontal, 12)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(isSelected ? .hoyiTinted(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                        }
                    }
                }

                // 4) Direct save button
                Button {
                    Task { await saveReview() }
                } label: {
                    HStack(spacing: 6) {
                        if isSaving {
                            ProgressView().tint(theme.onPrimary)
                        }
                        Text(strings.bi("保存快评", "Save Quick Review"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                .disabled(isSaving || !hasAnyInput)
                .accessibilityIdentifier("quick_review_save_button")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: photoWallpaper)
        .onAppear {
            loadInitialDraft()
        }
        .onChange(of: shotId) { _, _ in
            loadInitialDraft()
        }
        .hoyiHaptic(.selection, trigger: hapticSelectionTick)
        .hoyiHaptic(.success, trigger: hapticSuccessTick)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("post_shot_quick_review_bar")
        .hoyiTypeBoundary()
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "star.bubble.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.primary)

            VStack(alignment: .leading, spacing: 1) {
                Text(strings.bi("3 秒冲后快评", "3-Sec Quick Review"))
                    .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                if isCollapsed {
                    Text(strings.bi("点击展开记录评分、研磨度与风味", "Tap to rate, tweak grind, or tag flavors"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 400, singleLine: true)
                        .foregroundStyle(theme.muted)
                }
            }

            Spacer(minLength: 4)

            Button {
                isCollapsed.toggle()
                hapticSelectionTick &+= 1
            } label: {
                Image(systemName: isCollapsed ? "chevron.up" : "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.muted)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .circle))
            .accessibilityLabel(isCollapsed ? strings.bi("展开快评", "Expand") : strings.bi("折叠快评", "Collapse"))
            .accessibilityIdentifier("quick_review_collapse_button")

            Button {
                store.dismissPostShotQuickReview()
                hapticSelectionTick &+= 1
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.muted)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .circle))
            .accessibilityLabel(strings.bi("忽略快评", "Dismiss"))
            .accessibilityIdentifier("quick_review_dismiss_button")
        }
    }

    private func ratingButton(score: Int, title: String) -> some View {
        let selected = selectedRating == score
        return Button {
            selectedRating = (selectedRating == score) ? nil : score
            hapticSelectionTick &+= 1
        } label: {
            Text(title)
                .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(selected ? .hoyiTinted(shape: .rounded(theme.innerCellRadius)) : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
        .accessibilityIdentifier("quick_review_rating_\(score)")
    }

    private func loadInitialDraft() {
        isCollapsed = false
        errorMessage = nil
        selectedRating = store.brewJournalEntries[shotId]?.notes.rating
        grindDraft = store.initialGrindForQuickReview(shotId: shotId)
        selectedTags = []
    }

    private func saveReview() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        let orderedTags = Self.quickFlavorTagKeys
            .map { strings($0) }
            .filter { selectedTags.contains($0) }
        if let err = await store.savePostShotQuickReview(
            shotId: shotId,
            rating: selectedRating,
            grind: grindDraft,
            flavorTags: orderedTags
        ) {
            errorMessage = err
        } else {
            hapticSuccessTick &+= 1
        }
    }
}
