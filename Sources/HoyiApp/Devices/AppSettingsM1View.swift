import HoyiData
import HoyiPresentation
import SwiftUI

/// M1 App Settings:
/// - Appearance (dark/light, Studio/Classic, 4 palettes).
/// - Independent 3-tier font size with explicit **Preview / Apply** (never persisted on preview).
/// - Instant bilingual switching (`zh-Hans` / `en`).
/// - Screen idle-timer toggle.
/// - Optional navigation visibility (`beans` / `scale`).
/// - Mock sandbox toggle (`.live` <-> `.mock`).
/// - Diagnostic ZIP export & log cleanup.
struct AppSettingsM1View: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision

    // Unsaved preview state: font size changes ONLY persist when Apply is tapped.
    @State private var previewFontSize: AppFontSize?
    @State private var diagnosticsNotice: String?

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var activePreviewFontSize: AppFontSize {
        previewFontSize ?? store.fontSize
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(strings("settings_appearance_language"))
                    .hoyiTypography(.settingsChapter)
                    .foregroundStyle(theme.ink)

                if decision.twoPaneAllowed {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(spacing: 16) {
                            sandboxCard
                            appearanceCard
                            fontSizeCard
                        }
                        .frame(maxWidth: .infinity)

                        VStack(spacing: 16) {
                            languageCard
                            navigationVisibilityCard
                            idleTimerCard
                            diagnosticsCard
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    sandboxCard
                    appearanceCard
                    fontSizeCard
                    languageCard
                    navigationVisibilityCard
                    idleTimerCard
                    diagnosticsCard
                }
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
        .background(theme.page)
        .task {
            await store.refreshDiagnosticsStorage()
        }
    }

    private var sandboxCard: some View {
        sectionCard(title: strings.bi("运行沙盒模式", "Runtime Sandbox")) {
            Picker("", selection: Binding(
                get: { store.runtimeMode },
                set: { mode in Task { await store.switchRuntimeMode(to: mode) } }
            )) {
                Text(strings.bi("真实蓝牙", "Live BLE")).tag(AppRuntimeMode.live)
                Text(strings.bi("Mock 沙盒", "Mock Sandbox")).tag(AppRuntimeMode.mock)
            }
            .pickerStyle(.segmented)
            .disabled(store.isSwitchingMode || store.isNavigationLocked)

            if store.runtimeMode == .mock {
                Text(strings("mock_runtime_sample_notice"))
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.preheatAmber)
            }
        }
    }

    private var appearanceCard: some View {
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
    }

    private var fontSizeCard: some View {
        sectionCard(title: strings("font_size_title")) {
            Picker(strings("font_size_title"), selection: Binding(
                get: { activePreviewFontSize },
                set: { size in previewFontSize = size }
            )) {
                Text(strings("font_size_small")).tag(AppFontSize.small)
                Text(strings("font_size_medium")).tag(AppFontSize.medium)
                Text(strings("font_size_large")).tag(AppFontSize.large)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings_font_picker")

            // Live non-persisted preview sample
            VStack(alignment: .leading, spacing: 4) {
                Text(strings("font_size_preview"))
                    .hoyiTypography(.section, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                Text(strings("font_size_preview_detail"))
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.muted)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
            .environment(\.hoyiFontSize, activePreviewFontSize)
            .environment(\.hoyiFontScale, HoyiFontPolicy.scale(for: activePreviewFontSize))

            if let pending = previewFontSize, pending != store.fontSize {
                HStack(spacing: 8) {
                    Button {
                        previewFontSize = nil
                    } label: {
                        Text(strings("font_size_cancel"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        let chosen = pending
                        previewFontSize = nil
                        Task { await store.updateFontSize(chosen) }
                    } label: {
                        Text(strings("font_size_apply"))
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.onPrimary)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings_font_apply")
                }
            }
        }
    }

    private var languageCard: some View {
        sectionCard(title: strings("language_title")) {
            Picker(strings("language_title"), selection: Binding(
                get: { store.language },
                set: { lang in Task { await store.updateLanguage(lang) } }
            )) {
                Text("简体中文").tag(AppLanguage.chinese)
                Text("English").tag(AppLanguage.english)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings_language_picker")
        }
    }

    private var navigationVisibilityCard: some View {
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

    private var idleTimerCard: some View {
        sectionCard(title: strings.bi("屏幕常亮", "Keep Screen Awake")) {
            Toggle(strings.bi("连接、预热或萃取时保持常亮", "Disable auto-lock while connected, preheating, or brewing"), isOn: Binding(
                get: { store.keepScreenAwakeEnabled },
                set: { enabled in Task { await store.updateKeepScreenAwake(enabled) } }
            ))
            .hoyiTouchTarget()
        }
    }

    private var diagnosticsCard: some View {
        let sizeText = ByteCountFormatter.string(fromByteCount: store.diagnosticsStorageBytes, countStyle: .file)
        return sectionCard(title: strings("settings_diagnostics_devices")) {
            Text(strings.format("diagnostic_storage_size", sizeText))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)

            Text(strings("app_settings_export_hint"))
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)

            HStack(spacing: 8) {
                Button {
                    Task {
                        if let url = await store.exportDiagnosticsZip() {
                            diagnosticsNotice = strings.bi("已导出诊断包：\(url.lastPathComponent)", "Exported archive: \(url.lastPathComponent)")
                        }
                    }
                } label: {
                    Text(store.isExportingDiagnostics ? strings.bi("正在导出…", "Exporting…") : strings("app_settings_export"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.onPrimary)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
                }
                .buttonStyle(.plain)
                .disabled(store.isExportingDiagnostics)
                .accessibilityIdentifier("settings_export_diagnostics")

                Button {
                    Task {
                        await store.clearDiagnosticsLogs()
                        diagnosticsNotice = strings("diagnostic_storage_cleared")
                    }
                } label: {
                    Text(strings("diagnostic_storage_clear"))
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            if let zipURL = store.lastExportedZipURL {
                ShareLink(item: zipURL) {
                    Label(zipURL.lastPathComponent, systemImage: "square.and.arrow.up")
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.selected))
                }
                .accessibilityIdentifier("settings_diagnostics_share_link")
            }

            if let diagnosticsNotice {
                Text(diagnosticsNotice)
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.muted)
            }
        }
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .hoyiTypography(.action, weightOverride: 700)
                .foregroundStyle(theme.ink)
            content()
        }
        .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }
}
