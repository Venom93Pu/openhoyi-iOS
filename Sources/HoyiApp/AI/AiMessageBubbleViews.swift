import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Environment Media & In-Place Verification Actions

/// Environment bridge allowing `AiWorkbenchView` to wire zoomable image previews and
/// in-place calibrated bottomless video moment verification into `AiUserMessageRow` and
/// `AiAssistantMessageRow` without altering `AiTranscriptListView` initializers.
struct AiTranscriptMediaActions: Sendable {
    var activeShotVideoContext: AiActiveShotVideoVerificationContext? = nil
    var loadAttachmentPreviewData: @MainActor @Sendable (AiTranscriptAttachmentRef) -> Data? = { _ in nil }
    var loadAttachmentPreviewDataAsync: @MainActor @Sendable (AiTranscriptAttachmentRef) async -> Data? = { _ in nil }
    var onOpenImageLightbox: (@MainActor @Sendable (AiImagePreviewLightboxItem) -> Void)? = nil
    var onSelectVideoMoment: (@MainActor @Sendable (ShotReviewVideoMoment, [ShotReviewVideoMoment], AiActiveShotVideoVerificationContext) -> Void)? = nil
}

private struct AiTranscriptMediaActionsKey: EnvironmentKey {
    static let defaultValue = AiTranscriptMediaActions()
}

extension EnvironmentValues {
    var aiTranscriptMediaActions: AiTranscriptMediaActions {
        get { self[AiTranscriptMediaActionsKey.self] }
        set { self[AiTranscriptMediaActionsKey.self] = newValue }
    }
}

// MARK: - User Message Row

/// Right-aligned user message bubble with zoomable attachment preview cards, fallback attachment
/// badge, copy action, and flat `.hoyiTypeBoundary()`.
struct AiUserMessageRow: View {
    let message: AiTranscriptMessage

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.aiTranscriptMediaActions) private var mediaActions

    init(message: AiTranscriptMessage) {
        self.message = message
    }

    var body: some View {
        let nonPreviewAttachmentCount = max(0, message.attachmentCount - message.attachmentPreviews.count)

        HStack(alignment: .bottom, spacing: 0) {
            Spacer(minLength: 44)

            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachmentPreviews.isEmpty {
                    AiUserAttachmentPreviewStripView(
                        previews: message.attachmentPreviews,
                        mediaActions: mediaActions
                    )
                }

                if nonPreviewAttachmentCount > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "paperclip")
                            .font(.system(size: 11, weight: .semibold))
                        Text(
                            strings.bi(
                                message.attachmentPreviews.isEmpty
                                    ? "附带 \(nonPreviewAttachmentCount) 个附件"
                                    : "另附 \(nonPreviewAttachmentCount) 个附件",
                                message.attachmentPreviews.isEmpty
                                    ? "\(nonPreviewAttachmentCount) attachment(s)"
                                    : "+\(nonPreviewAttachmentCount) more attachment(s)"
                            )
                        )
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    }
                    .foregroundStyle(theme.muted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(theme.innerCellFill)
                    )
                }

                Text(message.text)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .hoyiSurface(.selectedCard, cornerRadius: 16)
                    .contextMenu {
                        Button {
                            AiClipboardHelper.copy(message.text)
                        } label: {
                            Label(strings.bi("复制内容", "Copy"), systemImage: "doc.on.doc")
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .hoyiTypeBoundary()
    }
}

private struct AiUserAttachmentPreviewStripView: View {
    let previews: [AiTranscriptAttachmentRef]
    let mediaActions: AiTranscriptMediaActions

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(previews) { ref in
                    AiUserAttachmentPreviewCardView(
                        ref: ref,
                        mediaActions: mediaActions
                    )
                }
            }
            .padding(.vertical, 2)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .hoyiTypeBoundary()
    }
}

private struct AiUserAttachmentPreviewCardView: View {
    let ref: AiTranscriptAttachmentRef
    let mediaActions: AiTranscriptMediaActions

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var loadedData: Data? = nil
    @State private var didAttemptAsyncLoad: Bool = false

    private var resolvedData: Data? {
        loadedData ?? mediaActions.loadAttachmentPreviewData(ref)
    }

    private var elapsedBadgeText: String? {
        guard ref.timelineCalibrated == true,
              let elapsedMs = ref.shotElapsedMs,
              elapsedMs >= 0 else {
            return nil
        }
        return String(format: "%.1fs", Double(elapsedMs) / 1_000.0)
    }

    private var lightboxSubtitle: String? {
        if let elapsed = elapsedBadgeText {
            return strings.bi("已校准 · \(elapsed)", "Calibrated · \(elapsed)")
        }
        if ref.kind == .shotContactSheet {
            if ref.timelineCalibrated == true {
                return strings.bi("已校准无底关键帧", "Calibrated Bottomless Keyframes")
            }
            if ref.timelineCalibrated == false {
                return strings.bi("未校准无底关键帧", "Uncalibrated Bottomless Keyframes")
            }
        }
        return nil
    }

    var body: some View {
        let currentData = resolvedData

        Button {
            guard let data = currentData, !data.isEmpty else { return }
            let item = AiImagePreviewLightboxItem(
                id: ref.id,
                title: ref.title,
                subtitle: lightboxSubtitle,
                imageData: data,
                shotId: ref.shotId
            )
            mediaActions.onOpenImageLightbox?(item)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                thumbnailBox(imageData: currentData)

                HStack(spacing: 4) {
                    Text(ref.title)
                        .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let elapsed = elapsedBadgeText {
                        Spacer(minLength: 2)
                        Text(verbatim: elapsed)
                            .hoyiNumericReadout(.navBottomLabel, weightOverride: 700, rounded: false)
                            .foregroundStyle(theme.pressure)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(width: 140)
            .hoyiSurface(.innerCell, cornerRadius: 12)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.hoyiChrome())
        .disabled(currentData == nil)
        .accessibilityIdentifier("ai_user_attachment_preview_\(ref.id)")
        .accessibilityLabel(
            currentData != nil
                ? strings.bi("查看大图：\(ref.title)", "Inspect image: \(ref.title)")
                : strings.bi("图片暂未同步：\(ref.title)", "Preview unavailable: \(ref.title)")
        )
        .task(id: ref.id) {
            guard !didAttemptAsyncLoad else { return }
            didAttemptAsyncLoad = true
            if let syncData = mediaActions.loadAttachmentPreviewData(ref), !syncData.isEmpty {
                loadedData = syncData
                return
            }
            if let asyncData = await mediaActions.loadAttachmentPreviewDataAsync(ref), !asyncData.isEmpty {
                loadedData = asyncData
            }
        }
        .hoyiTypeBoundary()
    }

    @ViewBuilder
    private func thumbnailBox(imageData: Data?) -> some View {
        ZStack(alignment: .topTrailing) {
            #if canImport(UIKit)
            if let imageData, let uiImage = UIImage(data: imageData) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 140, height: 86)
                    .clipped()
            } else {
                placeholderThumbnail
            }
            #else
            placeholderThumbnail
            #endif

            if imageData != nil {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(Circle().fill(Color.black.opacity(0.56)))
                    .padding(6)
            }
        }
        .frame(width: 140, height: 86)
    }

    private var placeholderThumbnail: some View {
        VStack(spacing: 4) {
            Image(systemName: "photo")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(theme.muted)
            Text(strings.bi("预览待同步", "Not Synced"))
                .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                .foregroundStyle(theme.muted)
        }
        .frame(width: 140, height: 86)
        .background(theme.innerCellFill)
    }
}

// MARK: - Assistant Message Row

/// Left-aligned assistant message card rendering bounded `AiMarkdown`, optional collapsible
/// reasoning notes, calibrated bottomless video evidence strip, read-only tool count pill,
/// partial-completion warning, and copy/share controls.
struct AiAssistantMessageRow: View {
    let message: AiTranscriptMessage
    let onRequestOpenExternalURL: (URL) -> Void
    let onShareLongImage: ((AiTranscriptMessage) -> Void)?

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiLanguage) private var language
    @Environment(\.aiTranscriptMediaActions) private var mediaActions

    @State private var isReasoningExpanded: Bool = false
    @State private var didCopyFeedback: Bool = false
    @State private var hapticTick: Int = 0

    init(
        message: AiTranscriptMessage,
        onRequestOpenExternalURL: @escaping (URL) -> Void,
        onShareLongImage: ((AiTranscriptMessage) -> Void)? = nil
    ) {
        self.message = message
        self.onRequestOpenExternalURL = onRequestOpenExternalURL
        self.onShareLongImage = onShareLongImage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            assistantMetaHeader

            if let reasoning = message.reasoningSummary,
               !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                reasoningDisclosureBox(reasoning)
                    .hoyiTypeBoundary()
            }

            if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                AiMarkdownContentView(
                    markdown: message.text,
                    onRequestOpenExternalURL: onRequestOpenExternalURL
                )
            }

            if let videoContext = mediaActions.activeShotVideoContext,
               videoContext.isCalibratedReady,
               !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                AiAssistantVideoEvidenceSectionView(
                    messageText: message.text,
                    videoContext: videoContext,
                    isChinese: language == .chinese,
                    onSelectMoment: { moment, allMoments in
                        mediaActions.onSelectVideoMoment?(moment, allMoments, videoContext)
                    }
                )
            }

            if message.isPartial {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.top, 2)
                    Text(
                        strings.bi(
                            "本轮回答达到单次输出长度上限已提前结束，未执行任何草稿或工具操作。",
                            "This response reached the output length limit and stopped early without executing any draft tools."
                        )
                    )
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticWarning, cornerRadius: 12)
            }

            assistantFooterActions
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card)
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }

    private var assistantMetaHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.pressure)
                Text("HOYI.AI")
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
            }

            if message.toolCallCount > 0 {
                Text(
                    strings.bi(
                        "已查阅 \(message.toolCallCount) 项只读数据",
                        "\(message.toolCallCount) read-only check(s)"
                    )
                )
                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                .foregroundStyle(theme.muted)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.innerCellFill)
                )
            }

            Spacer(minLength: 4)
        }
    }

    private func reasoningDisclosureBox(_ reasoning: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                hapticTick &+= 1
                withAnimation(HoyiMotion.quickFade) {
                    isReasoningExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.muted)
                    Text(strings.bi("思考过程", "Reasoning Summary"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Spacer(minLength: 4)
                    Image(systemName: isReasoningExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.muted)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                .contentShape(Rectangle())
            }
            .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))

            if isReasoningExpanded {
                HoyiHairlineDivider()
                    .padding(.horizontal, 12)
                Text(reasoning)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .hoyiSurface(.innerCell)
    }

    private var assistantFooterActions: some View {
        HStack(spacing: 8) {
            Button {
                hapticTick &+= 1
                AiClipboardHelper.copy(message.text)
                didCopyFeedback = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.6))
                    didCopyFeedback = false
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: didCopyFeedback ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                    Text(
                        didCopyFeedback
                            ? strings.bi("已复制", "Copied")
                            : strings.bi("复制", "Copy")
                    )
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                }
                .foregroundStyle(didCopyFeedback ? theme.success : theme.muted)
                .padding(.horizontal, 10)
                .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiChrome())

            if let onShareLongImage,
               !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    hapticTick &+= 1
                    onShareLongImage(message)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 12, weight: .medium))
                        Text(strings.bi("分享长图", "Share Image"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    }
                    .foregroundStyle(theme.pressure)
                    .padding(.horizontal, 10)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiChrome())
                .accessibilityIdentifier("ai_message_share_long_image_button")
                .accessibilityLabel(strings.bi("分享本条分析报告长图", "Share analysis report as long image"))
            }

            Spacer(minLength: 8)

            Text(strings.bi("仅提供建议 · 不直写不控机", "Advisory only · Read-only"))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
        }
    }
}

private struct AiAssistantVideoEvidenceSectionView: View {
    let messageText: String
    let videoContext: AiActiveShotVideoVerificationContext
    let isChinese: Bool
    let onSelectMoment: (ShotReviewVideoMoment, [ShotReviewVideoMoment]) -> Void

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        let moments = ShotReviewMomentExtractor.extractMoments(
            fromTexts: [messageText],
            shotDurationMs: videoContext.shotDurationMs,
            clipDurationMs: videoContext.mediaRecord.durationMs,
            effectiveVideoStartOffsetMs: videoContext.mediaRecord.effectiveVideoStartOffsetMs,
            isTimelineCalibrated: true,
            physicsSummary: videoContext.physicsSummary,
            stageMarkers: videoContext.stageMarkers,
            maxCount: 6,
            isChinese: isChinese
        )

        if !moments.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "video.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.pressure)
                    Text(
                        isChinese
                            ? "无底视频对照 · 点击原位慢放核验"
                            : "Bottomless Video Evidence · Tap for 0.5× Review"
                    )
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                }

                ShotVideoEvidenceStripView(
                    moments: moments,
                    mediaRecord: videoContext.mediaRecord,
                    videoURL: videoContext.videoURL,
                    isChinese: isChinese,
                    onSelectMoment: { selected in
                        onSelectMoment(selected, moments)
                    }
                )
            }
            .padding(.top, 4)
            .hoyiTypeBoundary()
        }
    }
}

// MARK: - Compaction Notice Row

/// Centered lightweight divider pill shown for `AiTranscriptRole.compactionNotice`.
struct AiCompactionNoticeRow: View {
    let text: String

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    init(text: String) {
        self.text = text
    }

    var body: some View {
        HStack(spacing: 10) {
            HoyiHairlineDivider()
            Text(
                text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? strings.bi("以上较早对话已整理为摘要", "Earlier turns compacted into summary")
                    : text
            )
            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
            .foregroundStyle(theme.muted)
            .layoutPriority(1)
            HoyiHairlineDivider()
        }
        .padding(.vertical, 6)
        .hoyiTypeBoundary()
    }
}

// MARK: - Live Streaming Bubble Row

/// Live streaming assistant preview combining `AiStreamProgressView` with incremental
/// bounded `AiMarkdownContentView`.
struct AiStreamingBubbleView: View {
    let preview: AiStreamPreview
    let availableToolCount: Int
    let compactionThresholdTokens: Int
    let onRequestOpenExternalURL: (URL) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    init(
        preview: AiStreamPreview,
        availableToolCount: Int = AiToolName.deepSeekOfficialToolNames.count,
        compactionThresholdTokens: Int = AiContextPolicy.compactionTriggerTokens,
        onRequestOpenExternalURL: @escaping (URL) -> Void
    ) {
        self.preview = preview
        self.availableToolCount = availableToolCount
        self.compactionThresholdTokens = compactionThresholdTokens
        self.onRequestOpenExternalURL = onRequestOpenExternalURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.pressure)
                Text("HOYI.AI")
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                Spacer()
            }

            AiStreamProgressView(
                preview: preview,
                availableToolCount: availableToolCount,
                compactionThresholdTokens: compactionThresholdTokens,
                isActive: true
            )

            if !preview.answerText.isEmpty {
                AiMarkdownContentView(
                    markdown: preview.answerText,
                    onRequestOpenExternalURL: onRequestOpenExternalURL
                )
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card)
        .hoyiTypeBoundary()
    }
}

// MARK: - Bounded AiMarkdown Renderer

/// Renders `HoyiAI.AiMarkdown` AST cleanly across iPad and narrow iPhone viewports:
/// - Tables automatically project into readable key-value cards on narrow viewports (`isNarrow` or >3 cols)
/// - Markdown image syntax `![alt](url)` stays verbatim plain text (zero remote fetch)
/// - External link taps are intercepted and routed through `onRequestOpenExternalURL` for safety alert confirmation
struct AiMarkdownContentView: View {
    let document: AiMarkdownDocument
    let onRequestOpenExternalURL: (URL) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    init(
        markdown: String,
        onRequestOpenExternalURL: @escaping (URL) -> Void
    ) {
        self.document = AiMarkdown.parse(markdown)
        self.onRequestOpenExternalURL = onRequestOpenExternalURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in
                AiMarkdownBlockView(
                    block: block,
                    onRequestOpenExternalURL: onRequestOpenExternalURL
                )
            }

            if document.truncated {
                Text(strings.bi("（内容较长，已安全截断显示）", "(Long content safely truncated for display)"))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiTypeBoundary()
    }
}

private struct AiMarkdownBlockView: View {
    let block: AiMarkdownBlock
    let onRequestOpenExternalURL: (URL) -> Void

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        switch block {
        case .heading(let level, let inlines):
            AiMarkdownInlineTextView(
                inlines: inlines,
                baseRole: level <= 2 ? .action : .body,
                weightOverride: level <= 2 ? 700 : 550,
                textColor: theme.ink,
                onRequestOpenExternalURL: onRequestOpenExternalURL
            )
            .padding(.top, level <= 2 ? 4 : 2)

        case .paragraph(let inlines):
            AiMarkdownInlineTextView(
                inlines: inlines,
                baseRole: .body,
                weightOverride: nil,
                textColor: theme.ink,
                onRequestOpenExternalURL: onRequestOpenExternalURL
            )

        case .bulletList(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, itemInlines in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .hoyiTypography(.body, weightOverride: 700)
                            .foregroundStyle(theme.muted)
                        AiMarkdownInlineTextView(
                            inlines: itemInlines,
                            baseRole: .body,
                            weightOverride: nil,
                            textColor: theme.ink,
                            onRequestOpenExternalURL: onRequestOpenExternalURL
                        )
                    }
                }
            }
            .hoyiTypeBoundary()

        case .orderedList(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, itemInlines in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).")
                            .hoyiNumericReadout(.auxiliary, weightOverride: 550, rounded: false)
                            .foregroundStyle(theme.muted)
                            .frame(minWidth: 20, alignment: .trailing)
                        AiMarkdownInlineTextView(
                            inlines: itemInlines,
                            baseRole: .body,
                            weightOverride: nil,
                            textColor: theme.ink,
                            onRequestOpenExternalURL: onRequestOpenExternalURL
                        )
                    }
                }
            }
            .hoyiTypeBoundary()

        case .codeBlock(let language, let code):
            AiMarkdownCodeBlockView(language: language, code: code)

        case .blockquote(let inlines):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(theme.pressure.opacity(0.65))
                    .frame(width: 3)
                AiMarkdownInlineTextView(
                    inlines: inlines,
                    baseRole: .auxiliary,
                    weightOverride: nil,
                    textColor: theme.muted,
                    onRequestOpenExternalURL: onRequestOpenExternalURL
                )
            }
            .padding(.vertical, 4)
            .hoyiTypeBoundary()

        case .table(let table):
            AiMarkdownTableView(
                table: table,
                onRequestOpenExternalURL: onRequestOpenExternalURL
            )

        case .thematicBreak:
            HoyiHairlineDivider()
                .padding(.vertical, 4)
        }
    }
}

private struct AiMarkdownInlineTextView: View {
    let inlines: [AiMarkdownInline]
    let baseRole: HoyiTextRole
    let weightOverride: Int?
    let textColor: Color
    let onRequestOpenExternalURL: (URL) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiFontScale) private var fontScale
    @Environment(\.hoyiLanguage) private var language
    @Environment(\.hoyiIsPortrait) private var isPortrait
    @Environment(\.hoyiIsNarrow) private var isNarrow

    var body: some View {
        Text(buildAttributedString())
            .hoyiTypography(baseRole, weightOverride: weightOverride)
            .foregroundStyle(textColor)
            .tint(theme.pressure)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                onRequestOpenExternalURL(url)
                return .handled
            })
    }

    private func buildAttributedString() -> AttributedString {
        let resolvedSpec = HoyiFontPolicy.resolvePortraitSpec(
            baseRole.spec,
            portrait: isPortrait,
            narrow: isNarrow
        )
        let scaledSize = HoyiFontPolicy.scaledPointSize(base: resolvedSpec.sizePt, scale: fontScale)
        let codeFont = Font.system(size: max(11, CGFloat(scaledSize) - 1), weight: .regular, design: .monospaced)
        let strongFont = HoyiTypography.font(size: scaledSize, weight: 700, language: language)

        var output = AttributedString()
        for inline in inlines {
            switch inline {
            case .text(let value):
                output.append(AttributedString(value))
            case .strong(let value):
                var part = AttributedString(value)
                part.font = strongFont
                output.append(part)
            case .emphasis(let value):
                var part = AttributedString(value)
                part.inlinePresentationIntent = .emphasized
                output.append(part)
            case .code(let value):
                var part = AttributedString(" \(value) ")
                part.font = codeFont
                part.backgroundColor = theme.innerCellFill
                output.append(part)
            case .link(let label, let url):
                var part = AttributedString(label)
                part.link = url
                part.foregroundColor = theme.pressure
                part.underlineStyle = .single
                output.append(part)
            }
        }
        return output
    }
}

private struct AiMarkdownCodeBlockView: View {
    let language: String?
    let code: String

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiFontScale) private var fontScale

    @State private var copied: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language?.isEmpty == false ? language! : strings.bi("代码", "Code"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)

                Spacer(minLength: 8)

                Button {
                    AiClipboardHelper.copy(code)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.4))
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                        Text(copied ? strings.bi("已复制", "Copied") : strings.bi("复制", "Copy"))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    }
                    .foregroundStyle(copied ? theme.success : theme.muted)
                    .padding(.horizontal, 8)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiChrome())
            }
            .padding(.horizontal, 12)

            HoyiHairlineDivider()

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: CGFloat(HoyiFontPolicy.scaledPointSize(base: 13, scale: fontScale)), design: .monospaced))
                    .foregroundStyle(theme.ink)
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .hoyiSurface(.innerCell)
        .hoyiTypeBoundary()
    }
}

private struct AiMarkdownTableView: View {
    let table: AiMarkdownTable
    let onRequestOpenExternalURL: (URL) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiIsNarrow) private var isNarrow

    var body: some View {
        if isNarrow || table.headers.count > 3 {
            narrowKeyValueCards
        } else {
            wideGridTable
        }
    }

    private var narrowKeyValueCards: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(table.keyValueCards.enumerated()), id: \.offset) { _, card in
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(card.enumerated()), id: \.offset) { pairIdx, pair in
                        HStack(alignment: .top, spacing: 8) {
                            AiMarkdownInlineTextView(
                                inlines: pair.parsedKeyInlines(),
                                baseRole: .caption,
                                weightOverride: 550,
                                textColor: theme.muted,
                                onRequestOpenExternalURL: onRequestOpenExternalURL
                            )
                            .frame(minWidth: 72, alignment: .leading)
                            Spacer(minLength: 4)
                            AiMarkdownInlineTextView(
                                inlines: pair.parsedValueInlines(),
                                baseRole: .auxiliary,
                                weightOverride: nil,
                                textColor: theme.ink,
                                onRequestOpenExternalURL: onRequestOpenExternalURL
                            )
                            .multilineTextAlignment(.trailing)
                        }
                        if pairIdx < card.count - 1 {
                            HoyiHairlineDivider()
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.innerCell)
            }
        }
        .hoyiTypeBoundary()
    }

    private var wideGridTable: some View {
        let parsedHeaders = table.parsedHeaderInlines()
        let parsedRows = table.parsedRowInlines()
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(Array(parsedHeaders.enumerated()), id: \.offset) { _, headerInlines in
                    AiMarkdownInlineTextView(
                        inlines: headerInlines,
                        baseRole: .caption,
                        weightOverride: 700,
                        textColor: theme.ink,
                        onRequestOpenExternalURL: onRequestOpenExternalURL
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(theme.innerCellFill)

            ForEach(Array(parsedRows.enumerated()), id: \.offset) { _, rowCells in
                HoyiHairlineDivider()
                HStack(alignment: .top, spacing: 10) {
                    ForEach(Array(rowCells.enumerated()), id: \.offset) { _, cellInlines in
                        AiMarkdownInlineTextView(
                            inlines: cellInlines,
                            baseRole: .auxiliary,
                            weightOverride: nil,
                            textColor: theme.ink,
                            onRequestOpenExternalURL: onRequestOpenExternalURL
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                .strokeBorder(theme.hairlineColor, lineWidth: 0.5)
        )
        .hoyiTypeBoundary()
    }
}

// MARK: - External Link Confirmation Alert Modifier

private struct AiExternalLinkConfirmModifier: ViewModifier {
    @Binding var pendingURL: URL?

    @Environment(\.hoyiStrings) private var strings
    @Environment(\.openURL) private var openURL

    private var isPresented: Binding<Bool> {
        Binding(
            get: { pendingURL != nil },
            set: { newValue in
                if !newValue {
                    pendingURL = nil
                }
            }
        )
    }

    func body(content: Content) -> some View {
        content.alert(
            strings.bi("即将打开外部链接", "Open External Link?"),
            isPresented: isPresented,
            presenting: pendingURL
        ) { targetURL in
            Button(strings.bi("取消", "Cancel"), role: .cancel) {
                pendingURL = nil
            }
            Button(strings.bi("打开链接", "Open Link")) {
                pendingURL = nil
                if let verified = AiWebSearch.safeUrl(targetURL.absoluteString) {
                    openURL(verified)
                }
            }
        } message: { targetURL in
            let host = targetURL.host ?? targetURL.absoluteString
            Text(
                strings.bi(
                    "您即将离开 OpenHOYI，在浏览器中访问外部站点：\n\(host)\n\n\(targetURL.absoluteString)",
                    "You are leaving OpenHOYI to open an external link in your browser:\n\(host)\n\n\(targetURL.absoluteString)"
                )
            )
        }
    }
}

extension View {
    /// Attaches the mandatory external-link safety confirmation `.alert` for HOYI.AI Markdown links.
    func aiExternalLinkConfirmationAlert(pendingURL: Binding<URL?>) -> some View {
        modifier(AiExternalLinkConfirmModifier(pendingURL: pendingURL))
    }
}

// MARK: - Clipboard Helper

private enum AiClipboardHelper {
    @MainActor
    static func copy(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
    }
}
