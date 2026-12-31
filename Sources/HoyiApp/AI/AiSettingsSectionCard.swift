import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI

/// Independent HOYI.AI settings section appended strictly at the bottom of `AppSettingsM1View`'s
/// LEFT column (immediately after `chartDisplayCard`), preserving 0pt displacement on all
/// existing Settings left/right column controls for zero UITest regression.
struct AiSettingsSectionCard: View {
    @Bindable var store: AppShellStore
    var photoWallpaper: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var hapticTick: Int = 0

    private var coordinator: AppAiCoordinator? {
        store.aiCoordinator
    }

    private var activeProfileSubtitle: String {
        guard let profile = store.aiActiveProfile else {
            return strings.bi("DeepSeek 官方 · deepseek-flash", "DeepSeek Official · deepseek-flash")
        }
        let proto = strings.bi(profile.protocolKind.displayNameZh, profile.protocolKind.displayNameEn)
        return "\(profile.name) · \(proto) · \(profile.modelId)"
    }

    private var autoShotReviewStatusText: String {
        guard let coordinator else {
            return strings.bi("已关闭", "Off")
        }
        if coordinator.isAutoShotReviewRevocationUnconfirmed {
            return strings.bi("待重试撤销", "Revocation Pending")
        }
        if coordinator.isAutoShotReviewEnabled {
            return strings.bi("已开启", "Enabled")
        }
        return strings.bi("已关闭", "Off")
    }

    private var autoShotReviewStatusColor: Color {
        guard let coordinator else { return theme.muted }
        if coordinator.isAutoShotReviewRevocationUnconfirmed {
            return theme.alarm
        }
        return coordinator.isAutoShotReviewEnabled ? theme.success : theme.muted
    }

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("HOYI.AI 咖啡顾问", "HOYI.AI Coffee Advisor"),
            footer: strings.bi(
                "支持 DeepSeek、OpenAI 兼容、Claude 与 Gemini；仅提供分析建议与草稿，不直接修改数据或操控咖啡机。API 密钥仅保存在本机钥匙串，不随备份导出。",
                "Connects to DeepSeek, OpenAI-compatible, Claude, and Gemini. Suggestions and drafts only — never edits data directly or controls the machine. API keys stay in device Keychain and never enter backups."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 0,
            titleAccessibilityIdentifier: "settings_ai_section"
        ) {
            // Persistent alarm-red alert if automatic shot review revocation was unconfirmed
            if coordinator?.isAutoShotReviewRevocationUnconfirmed == true {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.octagon.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(theme.alarm)
                            .padding(.top, 2)
                        Text(coordinator?.effectiveAutoShotReviewBanner ?? strings.bi(
                            ShotReviewPreferences.revocationWarningZh,
                            ShotReviewPreferences.revocationWarningEn
                        ))
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Button {
                        hapticTick &+= 1
                        store.openAiProviderManager()
                    } label: {
                        Text(strings.bi("前往重试撤销", "Open to Retry Revocation"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
                }
                .padding(10)
                .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                .padding(.bottom, 10)
            }

            HoyiGroupedRow(
                title: strings.bi("当前模型与服务商", "Active Provider & Model"),
                subtitle: activeProfileSubtitle,
                systemImage: "sparkles"
            ) {
                if store.isAiMockMode {
                    Text(strings.bi("模拟", "Demo"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.preheatAmber.opacity(theme.isDark ? 0.22 : 0.14)))
                }
            }

            HoyiHairlineDivider(insetLeading: 36)

            // Persisted reasoning effort selector (`PreferenceGroup.aiReasoning`)
            VStack(alignment: .leading, spacing: 8) {
                Text(strings.bi("默认思考强度（随备份保留）", "Default Reasoning Effort (Backed Up)"))
                    .hoyiTypography(.caption, weightOverride: 500)
                    .foregroundStyle(theme.muted)

                Picker(
                    strings.bi("思考强度", "Reasoning Effort"),
                    selection: Binding(
                        get: { store.aiReasoningEffort },
                        set: { effort in
                            hapticTick &+= 1
                            Task { await store.aiCoordinator?.setReasoningEffort(effort) }
                        }
                    )
                ) {
                    ForEach(AiReasoningEffort.allCases, id: \.self) { effort in
                        Text(strings.bi(effort.displayNameZh, effort.displayNameEn)).tag(effort)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("settings_ai_reasoning_picker")
            }
            .padding(.vertical, 10)

            HoyiHairlineDivider(insetLeading: 36)

            HoyiGroupedRow(
                title: strings.bi("自动单杯点评", "Automatic Shot Review"),
                subtitle: strings.bi("出杯后生成 3 行实测曲线点评", "3-line measured-curve review after confirmed shots"),
                systemImage: "text.badge.checkmark"
            ) {
                Text(autoShotReviewStatusText)
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(autoShotReviewStatusColor)
            }

            HoyiHairlineDivider(insetLeading: 36)

            VStack(spacing: 8) {
                Button {
                    hapticTick &+= 1
                    store.openAiWorkbench()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 14, weight: .semibold))
                        Text(strings.bi("打开 HOYI.AI 顾问", "Open HOYI.AI Advisor"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("settings_ai_open_button")

                HStack(spacing: 8) {
                    Button {
                        hapticTick &+= 1
                        store.openAiProviderManager()
                    } label: {
                        Text(strings.bi("供应商与密钥", "Providers & Keys"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("settings_ai_providers_button")

                    Button {
                        hapticTick &+= 1
                        store.openAiUsageSheet()
                    } label: {
                        Text(strings.bi("用量统计", "Usage"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("settings_ai_usage_button")
                }
            }
            .padding(.top, 12)
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }
}
