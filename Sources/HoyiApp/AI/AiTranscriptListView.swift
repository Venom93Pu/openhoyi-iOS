import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI

extension HoyiTheme {
    /// Deterministic appearance identity token used to key `LazyVStack` containers so iOS 26
    /// never freezes stale cell caches across light/dark, palette, or Studio/Classic switches.
    var appearanceKey: String {
        "\(appearance.dark ? "dark" : "light")|\(appearance.palette.rawValue)|\(appearance.interfaceStyle.rawValue)"
    }
}

/// Centered conversation transcript list for the Universal HOYI.AI workbench.
///
/// Hard architectural invariants:
/// - `LazyVStack` is explicitly keyed with `"\(theme.appearanceKey)|\(viewModel.activeProfileId)|\(viewModel.activeModelId)|\(viewModel.sessionGeneration)"`
///   to guarantee zero cell-cache freeze on iOS 26 theme, profile, model, or session changes.
/// - Flat SwiftUI view hierarchy with `.hoyiTypeBoundary()` at every section & row boundary
///   to stay well within the 1 MB real-device main-thread stack limit.
/// - Renders fail-closed unreadable session recovery (`preserveUnreadableSession()`), provider
///   key/consent guidance, persistent error banners (never toast), transcript rows, live streaming
///   preview, verified curve recommendation cards, and 4-domain anti-ABA draft proposal cards.
struct AiTranscriptListView: View {
    let viewModel: AiChatViewModel
    var photoWallpaper: Bool = false
    var maxReadingWidth: CGFloat = 760
    let onOpenProviderManager: () -> Void
    var onShareAssistantMessage: ((AiTranscriptMessage) -> Void)? = nil

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiLanguage) private var language
    @Environment(\.hoyiIsNarrow) private var isNarrow

    private var transcriptIdentity: String {
        "\(theme.appearanceKey)|\(viewModel.activeProfileId)|\(viewModel.activeModelId)|\(viewModel.sessionGeneration)"
    }

    private var isConversationEmpty: Bool {
        viewModel.transcript.isEmpty
            && !viewModel.isStreaming
            && viewModel.presentedCurveCards.isEmpty
            && viewModel.displayedCurveProposals.isEmpty
            && viewModel.displayedActionProposals.isEmpty
    }

    private var scrollTriggerKey: String {
        "\(viewModel.transcript.count)|\(viewModel.displayedCurveProposals.count)|\(viewModel.displayedActionProposals.count)|\(viewModel.presentedCurveCards.count)|\(viewModel.isStreaming ? 1 : 0)|\(viewModel.sessionGeneration)"
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: !HoyiMotion.isDisabledForUITests) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let lockReason = viewModel.sessionLockReason {
                        AiUnreadableSessionCardView(
                            reason: lockReason,
                            photoWallpaper: photoWallpaper,
                            onPreserveAndReset: {
                                Task { _ = await viewModel.preserveUnreadableSession() }
                            }
                        )
                    }

                    if !viewModel.isMockMode && !viewModel.activeProfileHasApiKeyOrAllowedEmpty {
                        AiMissingApiKeyCardView(
                            profile: viewModel.activeProfile,
                            photoWallpaper: photoWallpaper,
                            onOpenProviderManager: onOpenProviderManager
                        )
                    } else if !viewModel.isMockMode && !viewModel.hasAcceptedConsentForActiveProfile {
                        AiProviderConsentCardView(
                            profile: viewModel.activeProfile,
                            photoWallpaper: photoWallpaper,
                            onAcceptConsent: {
                                Task { await viewModel.acceptActiveProfileConsent() }
                            }
                        )
                    }

                    if let errorMessage = viewModel.lastErrorMessage, !errorMessage.isEmpty {
                        AiPersistentErrorBannerView(
                            message: errorMessage,
                            photoWallpaper: photoWallpaper,
                            onDismiss: { viewModel.clearError() }
                        )
                    }

                    if viewModel.activeSessionScopeShotId == nil,
                       let shotId = viewModel.contextShotId,
                       let shotLabel = viewModel.contextShotLabel(zh: language == .chinese) {
                        AiScopedShotContextCardView(
                            shotId: shotId,
                            shotLabel: shotLabel,
                            photoWallpaper: photoWallpaper,
                            onClearScope: { viewModel.clearContextShotScope() }
                        )
                    }

                    if isConversationEmpty {
                        AiTranscriptEmptyStateView(
                            viewModel: viewModel,
                            photoWallpaper: photoWallpaper,
                            onSelectTemplate: { template in
                                viewModel.applyQuickTemplate(template, language: language)
                            }
                        )
                    } else {
                        ForEach(viewModel.transcript) { message in
                            transcriptRowView(for: message)
                                .id(message.id)
                        }
                    }

                    if viewModel.isStreaming {
                        AiStreamingBubbleView(
                            preview: viewModel.streamPreview,
                            availableToolCount: viewModel.availableToolCount,
                            compactionThresholdTokens: viewModel.compactionThresholdTokens,
                            onRequestOpenExternalURL: { url in
                                viewModel.requestOpenExternalURL(url)
                            }
                        )
                        .id("ai_live_streaming_bubble")
                    }

                    if !viewModel.presentedCurveCards.isEmpty {
                        ForEach(viewModel.presentedCurveCards) { card in
                            AiCurveRecommendationCardView(
                                card: card,
                                photoWallpaper: photoWallpaper,
                                onOpenInExtraction: {
                                    Task { await viewModel.openRecommendedCurveInExtraction(curveId: card.id) }
                                }
                            )
                            .id("rec_\(card.id)")
                        }
                    }

                    if !viewModel.displayedCurveProposals.isEmpty {
                        ForEach(viewModel.displayedCurveProposals) { proposalItem in
                            AiCurveProposalCardView(
                                item: proposalItem,
                                photoWallpaper: photoWallpaper,
                                onOpenInEditor: {
                                    Task { _ = await viewModel.openCurveProposalInEditor(id: proposalItem.id) }
                                },
                                onDismissProposal: proposalItem.status == .pending ? {
                                    Task { await viewModel.cancelCurveProposal(id: proposalItem.id) }
                                } : nil
                            )
                            .id("curve_prop_\(proposalItem.id)")
                        }
                    }

                    if !viewModel.displayedActionProposals.isEmpty {
                        ForEach(viewModel.displayedActionProposals) { actionItem in
                            AiActionProposalCardView(
                                item: actionItem,
                                photoWallpaper: photoWallpaper,
                                onOpenInEditor: {
                                    Task { _ = await viewModel.openActionProposalInEditor(id: actionItem.id) }
                                },
                                onApplyDirect: { selectedIds in
                                    Task { _ = await viewModel.applyDirectActionProposal(id: actionItem.id, selectedIds: selectedIds) }
                                },
                                onUndoDirect: {
                                    Task { _ = await viewModel.undoDirectActionProposal(id: actionItem.id) }
                                },
                                onDismissProposal: actionItem.status == .pending ? {
                                    Task { await viewModel.cancelActionProposal(id: actionItem.id) }
                                } : nil
                            )
                            .id("action_prop_\(actionItem.id)")
                        }
                    }

                    Color.clear
                        .frame(height: 4)
                        .id("ai_transcript_bottom_anchor")
                }
                .id(transcriptIdentity)
                .frame(maxWidth: maxReadingWidth, alignment: .leading)
                .padding(.horizontal, isNarrow ? 12 : 20)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("ai_transcript_list")
            .onChange(of: scrollTriggerKey) { _, _ in
                guard !isConversationEmpty else { return }
                withAnimation(HoyiMotion.quickFade) {
                    proxy.scrollTo("ai_transcript_bottom_anchor", anchor: .bottom)
                }
            }
        }
        .hoyiTypeBoundary()
    }

    @ViewBuilder
    private func transcriptRowView(for message: AiTranscriptMessage) -> some View {
        switch message.role {
        case .user:
            AiUserMessageRow(message: message)
        case .assistant:
            AiAssistantMessageRow(
                message: message,
                onRequestOpenExternalURL: { url in
                    viewModel.requestOpenExternalURL(url)
                },
                onShareLongImage: onShareAssistantMessage
            )
        case .compactionNotice:
            AiCompactionNoticeRow(text: message.text)
        }
    }
}

// MARK: - Fail-Closed Unreadable Session Recovery Card

private struct AiUnreadableSessionCardView: View {
    let reason: AiSessionUnreadableReason
    let photoWallpaper: Bool
    let onPreserveAndReset: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var reasonDescription: String {
        switch reason {
        case .missingMasterKey:
            return strings.bi(
                "本机缺少解密该加密会话所需的主密钥（例如重置钥匙串或换机后），为避免覆写原记录已暂停加载。",
                "This device is missing the local master key required to decrypt the saved conversation. Loading paused to protect existing data."
            )
        case .authenticationFailed:
            return strings.bi(
                "该模型的本地加密会话校验未通过（可能因更换密钥或服务端点），为保护原密文已安全锁定。",
                "Encrypted conversation verification failed (for example after rotating the API key or endpoint). Locked to protect existing ciphertext."
            )
        case .corruptedFormat:
            return strings.bi(
                "本地加密会话文件格式异常，为防止静默覆盖已暂停读取。",
                "The saved encrypted conversation file is unreadable. Loading paused to avoid silent overwrite."
            )
        case .oversized:
            return strings.bi(
                "本地会话文件超过安全容量上限，已暂停读取以保护原记录。",
                "The saved encrypted conversation exceeds the safety size limit. Loading paused to protect existing data."
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(theme.alarm)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("历史加密会话暂不可读取", "Encrypted Session Locked"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)

                    Text(reasonDescription)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button(action: onPreserveAndReset) {
                Text(strings.bi("归档原密文并开启新对话", "Archive Ciphertext & Start Fresh"))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("ai_session_preserve_button")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticAlarm, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_unreadable_session_card")
        .hoyiTypeBoundary()
    }
}

// MARK: - Missing Key / Provider Consent / Error / Scoped Shot Cards

private struct AiMissingApiKeyCardView: View {
    let profile: AiProviderProfile
    let photoWallpaper: Bool
    let onOpenProviderManager: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.preheatAmber)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text(strings.bi("尚未配置「\(profile.name)」的访问密钥", "API Key Needed for \(profile.name)"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)

                    Text(strings.bi(
                        "密钥仅保存在本机钥匙串中，不回显、不入日志、不随备份导出。",
                        "Keys stay strictly in this device's Keychain, never echoed back, logged, or included in backups."
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button(action: onOpenProviderManager) {
                Text(strings.bi("前往配置密钥与模型服务", "Configure Provider & Key"))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("ai_missing_key_configure_button")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

private struct AiProviderConsentCardView: View {
    let profile: AiProviderProfile
    let photoWallpaper: Bool
    let onAcceptConsent: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "hand.raised.app.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.pressure)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("联网发送确认 · \(profile.name)", "Provider Disclosure · \(profile.name)"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)

                    Text(strings.bi(
                        "开始对话后，你的提问与按需读取的萃取/豆仓/曲线数据将发送至「\(profile.name)」（\(profile.protocolKind.displayNameZh)）。HOYI.AI 始终仅提供只读建议与草稿，绝不直接改写数据或控制咖啡机。",
                        "Your prompts and read-only coffee context will be sent to \(profile.name) (\(profile.protocolKind.displayNameEn)). HOYI.AI remains strictly read-only and draft-only with zero machine control."
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button(action: onAcceptConsent) {
                Text(strings.bi("我已知晓并继续使用", "Acknowledge & Continue"))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("ai_consent_accept_button")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

private struct AiPersistentErrorBannerView: View {
    let message: String
    let photoWallpaper: Bool
    let onDismiss: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.preheatAmber)
                .padding(.top, 2)

            Text(message)
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.muted)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiChrome())
            .accessibilityLabel(strings.bi("关闭提示", "Dismiss Notice"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, cornerRadius: 12, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_error_banner")
        .hoyiTypeBoundary()
    }
}

private struct AiScopedShotContextCardView: View {
    let shotId: String
    let shotLabel: String
    let photoWallpaper: Bool
    let onClearScope: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.pressure)

            VStack(alignment: .leading, spacing: 2) {
                Text(strings.bi("已聚焦单杯萃取记录", "Scoped to Exact Shot"))
                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.pressure)
                Text(shotLabel)
                    .hoyiTypography(.auxiliary, weightOverride: 550)
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            Button(action: onClearScope) {
                Text(strings.bi("取消聚焦", "Clear"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .padding(.horizontal, 10)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiSubtle(shape: .capsule))
            .accessibilityIdentifier("ai_scoped_shot_clear_button")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: 12, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_scoped_shot_context_banner")
        .accessibilityValue(shotId)
        .hoyiTypeBoundary()
    }
}

// MARK: - Empty State Welcome & Starter Prompts

private struct AiTranscriptEmptyStateView: View {
    let viewModel: AiChatViewModel
    let photoWallpaper: Bool
    let onSelectTemplate: (AiQuickPromptTemplate) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiLanguage) private var language

    private var starterTemplates: [AiQuickPromptTemplate] {
        Array(viewModel.quickTemplates.prefix(4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(theme.pressure)
                    Text(strings.bi("HOYI.AI 咖啡顾问", "HOYI.AI Coffee Advisor"))
                        .hoyiTypography(.section, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                }

                Text(strings.bi(
                    "分析你的萃取曲线、豆仓与冲煮序列。所有修改建议都会以草稿形式打开，由你确认后保存，不直接改写数据或控机。",
                    "Analyzes your extraction curves, beans, and sequences. Every suggestion opens as a draft for your review — never edits data directly or controls the machine."
                ))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                capabilityBadge(
                    icon: viewModel.supportsVision ? "eye" : "text.alignleft",
                    text: viewModel.supportsVision
                        ? strings.bi("支持识图", "Vision")
                        : strings.bi("纯文本模式", "Text Only"),
                    tint: viewModel.supportsVision ? theme.pressure : theme.muted
                )
                capabilityBadge(
                    icon: "wrench.and.screwdriver",
                    text: strings.bi("\(viewModel.availableToolCount) 项工具", "\(viewModel.availableToolCount) Tools"),
                    tint: theme.tokens.waterFlow.color
                )
                capabilityBadge(
                    icon: viewModel.effectiveDocumentExtractionMode == .deepSeekCloudOcr ? "doc.text.magnifyingglass" : "doc.text",
                    text: viewModel.effectiveDocumentExtractionMode == .deepSeekCloudOcr
                        ? strings.bi("云端 OCR 可选", "Cloud OCR")
                        : strings.bi("本机离线提取", "Offline Docs"),
                    tint: theme.success
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(strings.bi("快速开始", "Quick Starters"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.muted)

                ForEach(starterTemplates) { template in
                    let blocked = template.requiresVision && !viewModel.supportsVision
                    Button {
                        onSelectTemplate(template)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: template.requiresVision ? (blocked ? "eye.slash" : "viewfinder") : "sparkle")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(blocked ? theme.muted : theme.pressure)
                                .frame(width: 22)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(language == .chinese ? template.titleZh : template.titleEn)
                                    .hoyiTypography(.auxiliary, weightOverride: 550)
                                    .foregroundStyle(blocked ? theme.muted : theme.ink)
                                    .lineLimit(1)

                                if blocked {
                                    Text(strings.bi("需支持视觉的模型", "Requires a vision-capable model"))
                                        .hoyiTypography(.navBottomLabel)
                                        .foregroundStyle(theme.muted)
                                }
                            }

                            Spacer(minLength: 4)

                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.muted)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt), alignment: .leading)
                        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                    }
                    .buttonStyle(.hoyiChrome())
                    .opacity(blocked ? 0.72 : 1.0)
                    .accessibilityIdentifier("ai_welcome_starter_\(template.id)")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_empty_welcome_card")
        .hoyiTypeBoundary()
    }

    private func capabilityBadge(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
            Text(text)
                .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(tint.opacity(theme.isDark ? 0.18 : 0.10)))
    }
}
