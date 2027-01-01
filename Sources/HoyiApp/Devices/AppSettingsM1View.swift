import HoyiData
import HoyiPresentation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// `FileDocument` wrapper used strictly for exporting a staged backup ZIP via `fileExporter`.
private struct BackupZipExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.zip]

    let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: fileURL, options: [])
    }
}

private struct WallpaperPhotoPickerLabel: View {
    let title: String
    let selected: Bool
    let photoWallpaper: Bool
    let theme: HoyiTheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "photo")
                .font(.system(size: 14, weight: .medium))
            Text(title)
                .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500, singleLine: true)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(selected ? theme.onPrimary : theme.ink)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        .background(
            shape.fill(selected ? theme.primary : (photoWallpaper ? theme.page.opacity(0.92) : theme.innerCellFill))
        )
        .contentShape(shape)
    }
}

private struct StagedRestorePayload: Identifiable {
    let id = UUID()
    let archiveURL: URL
    let manifest: AppBackupManifest
}

/// M1 + M2 App Settings (M3 Native iOS/iPadOS `.insetGrouped` upgrade):
/// - Appearance (dark/light, Studio/Classic, 4 palettes).
/// - Wallpaper mode (Solid / Mist / Slate / Photo), live miniature preview & `68..90%` mask slider.
/// - Independent 3-tier font size with explicit **Preview / Apply** (never persisted on preview).
/// - Instant bilingual switching (`zh-Hans` / `en`).
/// - Local 14-clip brew completion audio feedback toggle & Bravo preview.
/// - Manual ZIP backup/restore + external 5-copy auto-backup folder UI with persistent `PERMISSION_LOST` banner.
/// - Screen idle-timer toggle, navigation visibility, Mock sandbox toggle & diagnostic ZIP export.
struct AppSettingsM1View: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision
    let audioPlayer: BrewFeedbackAudioPlayer
    let backupCoordinator: BackupFolderCoordinator
    let loadedWallpaperImage: UIImage?
    let wallpaperPhotoUnavailable: Bool

    // Unsaved preview state: font size changes ONLY persist when Apply is tapped.
    @State private var previewFontSize: AppFontSize?
    @State private var diagnosticsNotice: String?

    // Wallpaper picker & mask slider draft state
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isImportingWallpaper: Bool = false
    @State private var wallpaperNotice: String?
    @State private var maskDraftLevel: Int?
    @State private var maskCommitTask: Task<Void, Never>?

    // Backup & restore state
    @State private var backupSummary: AppBackupSummary?
    @State private var backupNotice: String?
    @State private var backupErrorMessage: String?
    @State private var isPreparingExport: Bool = false
    @State private var isInspectingRestore: Bool = false
    @State private var exportDocument: BackupZipExportDocument?
    @State private var exportDefaultFilename: String = "openhoyi-backup.zip"
    @State private var showExportPicker: Bool = false
    @State private var exportExpectedMode: AppRuntimeMode?
    @State private var exportExpectedGeneration: UInt64?
    @State private var lastExportedBackupURL: URL?
    @State private var showRestoreImporter: Bool = false
    @State private var restoreImporterExpectedMode: AppRuntimeMode?
    @State private var restoreImporterExpectedGeneration: UInt64?
    @State private var pendingRestorePayload: StagedRestorePayload?
    @State private var stagedRestoreTempDir: URL?
    @State private var isSelectingBackupFolder: Bool = false
    @State private var folderPickerError: String?
    @State private var modeGeneration: UInt64 = 0

    // Device-local global haptics preference (excluded from 23-group backup).
    @AppStorage(HoyiHapticsPreference.storageKey) private var hapticsEnabled: Bool = true

    // Explicit user-action haptic triggers (never bound to telemetry or scroll)
    @State private var selectionHapticTick: Int = 0
    @State private var softImpactHapticTick: Int = 0
    @State private var mediumImpactHapticTick: Int = 0
    @State private var heavyImpactHapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var activePreviewFontSize: AppFontSize {
        previewFontSize ?? store.fontSize
    }

    private var effectiveMaskLevel: Int {
        maskDraftLevel ?? store.pageBackgroundConfig.maskLevel
    }

    private var effectiveStrength: Int {
        min(max(100 - effectiveMaskLevel, PageBackgroundConfig.minStrength), PageBackgroundConfig.maxStrength)
    }

    private var isDeviceBusyForRestore: Bool {
        store.isDeviceBusyForBackup
    }

    private var isBackupBusy: Bool {
        store.isBackupOperationInFlight || backupCoordinator.isRunningBackup
    }

    private var backupSummaryReloadKey: String {
        "\(store.runtimeMode.rawValue)|\(store.sandbox.rootDirectory.path)|\(store.lastBackupManifest?.createdAtMs ?? 0)|\(store.pageBackgroundConfig.key)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CGFloat(HoyiDesignMetrics.sectionGapPt)) {
                Text(strings("settings_appearance_language"))
                    .hoyiTypography(.settingsChapter)
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 4)

                // Preserve exact left/right column control ownership for landscape two-pane UITest compatibility:
                // Left column: sandbox, appearance, wallpaper, fontSize, chartDisplay, aiAdvisor, lanShortcut
                // Right column: language, brewFeedback, backup, navigationVisibility, idleTimer, diagnostics
                if decision.twoPaneAllowed {
                    HStack(alignment: .top, spacing: CGFloat(HoyiDesignMetrics.cardPaddingPt)) {
                        VStack(spacing: 20) {
                            sandboxCard
                            appearanceCard
                            wallpaperCard
                            fontSizeCard
                            chartDisplayCard
                            AiSettingsSectionCard(store: store, photoWallpaper: isPhotoWallpaper)
                            LanEcosystemSettingsShortcutCard(store: store, photoWallpaper: isPhotoWallpaper)
                        }
                        .frame(maxWidth: .infinity)

                        VStack(spacing: 20) {
                            languageCard
                            brewFeedbackCard
                            hapticsCard
                            backupCard
                            navigationVisibilityCard
                            idleTimerCard
                            diagnosticsCard
                            LanFullSyncSettingsSection(store: store, photoWallpaper: isPhotoWallpaper)
                            CloudDriveSyncSettingsSection(store: store, photoWallpaper: isPhotoWallpaper)
                            BaristaPresenceSettingsSection(store: store, photoWallpaper: isPhotoWallpaper)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 20) {
                        sandboxCard
                        appearanceCard
                        wallpaperCard
                        fontSizeCard
                        chartDisplayCard
                        AiSettingsSectionCard(store: store, photoWallpaper: isPhotoWallpaper)
                        LanEcosystemSettingsShortcutCard(store: store, photoWallpaper: isPhotoWallpaper)
                        languageCard
                        brewFeedbackCard
                        hapticsCard
                        backupCard
                        navigationVisibilityCard
                        idleTimerCard
                        diagnosticsCard
                        LanFullSyncSettingsSection(store: store, photoWallpaper: isPhotoWallpaper)
                        CloudDriveSyncSettingsSection(store: store, photoWallpaper: isPhotoWallpaper)
                        BaristaPresenceSettingsSection(store: store, photoWallpaper: isPhotoWallpaper)
                    }
                }
            }
            .hoyiReadableContentWidth(enabled: !decision.twoPaneAllowed)
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
        .hoyiTypeBoundary()
        // Keep transparent when a non-solid backdrop is active so the unified window wallpaper shines behind cards.
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .hoyiHaptic(.selection, trigger: selectionHapticTick)
        .hoyiHaptic(.softImpact, trigger: softImpactHapticTick)
        .hoyiHaptic(.mediumImpact, trigger: mediumImpactHapticTick)
        .hoyiHaptic(.heavyImpact, trigger: heavyImpactHapticTick)
        .task {
            await store.refreshDiagnosticsStorage()
        }
        .task(id: backupSummaryReloadKey) {
            await refreshBackupSummary()
        }
        .onChange(of: store.runtimeMode) { _, _ in
            modeGeneration &+= 1
            showRestoreImporter = false
            restoreImporterExpectedMode = nil
            restoreImporterExpectedGeneration = nil
            cleanupLastManualExport()
            clearPendingRestore()
            maskDraftLevel = nil
            maskCommitTask?.cancel()
            maskCommitTask = nil
            wallpaperNotice = nil
            backupNotice = nil
            backupErrorMessage = nil
            folderPickerError = nil
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            selectedPhotoItem = nil
            Task { await importSelectedPhoto(newItem) }
        }
        .onChange(of: store.pageBackgroundConfig) { _, _ in
            if maskCommitTask == nil {
                maskDraftLevel = nil
            }
        }
        .onDisappear {
            maskCommitTask?.cancel()
            maskCommitTask = nil
        }
        .background {
            Color.clear
                .allowsHitTesting(false)
                .fileExporter(
                    isPresented: $showExportPicker,
                    document: exportDocument,
                    contentType: .zip,
                    defaultFilename: exportDefaultFilename
                ) { result in
                    handleManualExportResult(result)
                }
        }
        .background {
            Color.clear
                .allowsHitTesting(false)
                .fileImporter(
                    isPresented: $showRestoreImporter,
                    allowedContentTypes: [.zip],
                    allowsMultipleSelection: false
                ) { result in
                    handleRestoreImportResult(result)
                }
        }
        .sheet(item: $pendingRestorePayload, onDismiss: {
            clearPendingRestore()
        }) { payload in
            restoreConfirmationSheet(payload: payload)
        }
    }

    // MARK: - Left Column Sections (Sandbox, Appearance, Wallpaper, Font Size)

    private var sandboxCard: some View {
        HoyiGroupedSection(
            title: strings.bi("运行模式", "App Mode"),
            photoWallpaper: isPhotoWallpaper
        ) {
            Picker("", selection: Binding(
                get: { store.runtimeMode },
                set: { mode in
                    selectionHapticTick &+= 1
                    Task { await store.switchRuntimeMode(to: mode) }
                }
            )) {
                Text(strings.bi("实机连接", "Live Machine")).tag(AppRuntimeMode.live)
                Text(strings.bi("模拟沙盒", "Demo Sandbox")).tag(AppRuntimeMode.mock)
            }
            .pickerStyle(.segmented)
            .disabled(store.isSwitchingMode || store.isNavigationLocked)

            if store.runtimeMode == .mock {
                HoyiInlineFooterNote(
                    text: strings("mock_runtime_sample_notice"),
                    warning: true
                )
            }
        }
    }

    private var appearanceCard: some View {
        HoyiGroupedSection(
            title: strings("theme_palette_title"),
            photoWallpaper: isPhotoWallpaper,
            spacing: 0
        ) {
            HoyiGroupedRow(
                title: strings("theme_dark_mode"),
                systemImage: store.appearance.dark ? "moon.fill" : "sun.max.fill"
            ) {
                Toggle("", isOn: Binding(
                    get: { store.appearance.dark },
                    set: { dark in
                        softImpactHapticTick &+= 1
                        var next = store.appearance
                        next.dark = dark
                        Task { await store.updateAppearance(next) }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .accessibilityLabel(strings("theme_dark_mode"))
            }

            HoyiHairlineDivider(insetLeading: 36)

            VStack(alignment: .leading, spacing: 8) {
                Text(strings("settings_interface_style_title"))
                    .hoyiTypography(.caption, weightOverride: 500)
                    .foregroundStyle(theme.muted)

                Picker(strings("settings_interface_style_title"), selection: Binding(
                    get: { store.appearance.interfaceStyle },
                    set: { style in
                        selectionHapticTick &+= 1
                        var next = store.appearance
                        next.interfaceStyle = style
                        Task { await store.updateAppearance(next) }
                    }
                )) {
                    Text(strings("settings_interface_style_studio")).tag(AppInterfaceStyle.studio)
                    Text(strings("settings_interface_style_classic")).tag(AppInterfaceStyle.classic)
                }
                .pickerStyle(.segmented)
            }
            .padding(.vertical, 10)

            HoyiHairlineDivider(insetLeading: 36)

            HoyiGroupedRow(
                title: strings("theme_palette_title"),
                systemImage: "paintpalette.fill"
            ) {
                Picker(strings("theme_palette_title"), selection: Binding(
                    get: { store.appearance.palette },
                    set: { palette in
                        selectionHapticTick &+= 1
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
                .tint(theme.accent)
            }
        }
    }

    // MARK: - M2 Wallpaper Section

    private var wallpaperCard: some View {
        let currentChoice = store.pageBackgroundConfig.choice
        return HoyiGroupedSection(
            title: strings("background_title"),
            footer: strings("background_hint"),
            photoWallpaper: isPhotoWallpaper
        ) {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8),
                ],
                spacing: 8
            ) {
                wallpaperModeButton(
                    title: strings("background_solid"),
                    selected: currentChoice == .solid,
                    identifier: "settings_wallpaper_mode_solid"
                ) {
                    applyWallpaperChoice(.solid)
                }

                wallpaperModeButton(
                    title: strings("background_mist"),
                    selected: currentChoice == .mist,
                    identifier: "settings_wallpaper_mode_mist"
                ) {
                    applyWallpaperChoice(.mist)
                }

                wallpaperModeButton(
                    title: strings("background_slate"),
                    selected: currentChoice == .slate,
                    identifier: "settings_wallpaper_mode_slate"
                ) {
                    applyWallpaperChoice(.slate)
                }

                let photoTitle = isImportingWallpaper ? strings("background_preparing") : strings("background_choose_photo")
                let photoSelected = currentChoice.isPhotoChoice
                let photoBackdrop = isPhotoWallpaper
                let activeTheme = theme
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    WallpaperPhotoPickerLabel(
                        title: photoTitle,
                        selected: photoSelected,
                        photoWallpaper: photoBackdrop,
                        theme: activeTheme
                    )
                }
                .disabled(isImportingWallpaper)
                .accessibilityIdentifier("settings_wallpaper_mode_photo")
            }

            // Live miniature backdrop & readability mask preview
            wallpaperPreviewSwatch.hoyiTypeBoundary()

            HoyiHairlineDivider()

            // Mask slider (`68%...90%`, backed by `strength` `10...32%`)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(strings.format("background_mask", effectiveMaskLevel))
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                    Spacer()
                    Text("\(effectiveMaskLevel)%")
                        .hoyiNumericReadout(.caption, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule(style: .continuous).fill(theme.selected))
                }

                Slider(
                    value: Binding(
                        get: { Double(effectiveMaskLevel) },
                        set: { newValue in
                            let clamped = min(max(Int(newValue.rounded()), 100 - PageBackgroundConfig.maxStrength), 100 - PageBackgroundConfig.minStrength)
                            maskDraftLevel = clamped
                            scheduleMaskCommit(maskLevel: clamped)
                        }
                    ),
                    in: Double(100 - PageBackgroundConfig.maxStrength)...Double(100 - PageBackgroundConfig.minStrength),
                    step: 1,
                    onEditingChanged: { editing in
                        if !editing, let draft = maskDraftLevel {
                            commitMaskLevelImmediately(draft)
                        }
                    }
                )
                .tint(theme.accent)
                .disabled(!store.pageBackgroundConfig.isBackdropActive)
                .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                .accessibilityIdentifier("settings_wallpaper_mask_slider")
            }

            if store.pageBackgroundConfig.isPhoto || store.pageBackgroundConfig.isBackdropActive {
                Button {
                    softImpactHapticTick &+= 1
                    maskCommitTask?.cancel()
                    maskCommitTask = nil
                    maskDraftLevel = nil
                    wallpaperNotice = nil
                    Task {
                        await store.updatePageBackground(
                            PageBackgroundConfig(choice: .solid, strength: PageBackgroundConfig.defaultStrength)
                        )
                    }
                } label: {
                    Text(strings("background_restore"))
                        .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("settings_wallpaper_clear_photo")
            }

            if wallpaperPhotoUnavailable && store.pageBackgroundConfig.isPhoto {
                inlineNoticeBanner(
                    text: strings("background_photo_unavailable"),
                    warning: true
                )
            }

            if let wallpaperNotice {
                inlineNoticeBanner(text: wallpaperNotice, warning: true)
            }
        }
    }

    private var wallpaperPreviewModeTitle: String {
        switch store.pageBackgroundConfig.choice {
        case .solid: return strings("background_solid")
        case .mist: return strings("background_mist")
        case .slate: return strings("background_slate")
        case .photo: return strings("background_choose_photo")
        }
    }

    private var wallpaperPreviewSwatch: some View {
        let previewConfig = PageBackgroundConfig(
            choice: store.pageBackgroundConfig.choice,
            strength: effectiveStrength
        )
        let shape = RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
        return ZStack(alignment: .bottomLeading) {
            // Live backdrop layer matching AdaptiveRootShell + live maskLevel opacity overlay.
            ZStack {
                theme.page
                switch previewConfig.choice {
                case .solid:
                    LinearGradient(
                        colors: [theme.page, theme.innerCellFill],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                case .mist, .slate:
                    if let pair = PageBackgroundConfig.gradient(for: previewConfig.choice, dark: theme.isDark) {
                        LinearGradient(
                            colors: [pair.start.color, pair.end.color],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .overlay(theme.page.opacity(Double(previewConfig.maskLevel) / 100.0))
                    }
                case .photo:
                    if let loadedWallpaperImage {
                        Color.clear
                            .overlay {
                                Image(uiImage: loadedWallpaperImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            }
                            .clipped()
                            .overlay(theme.page.opacity(Double(previewConfig.maskLevel) / 100.0))
                    } else {
                        ZStack {
                            theme.innerCellFill
                            Image(systemName: "photo")
                                .font(.system(size: 24, weight: .regular))
                                .foregroundStyle(theme.muted.opacity(0.55))
                        }
                    }
                }
            }

            // Miniature live app preview overlay (leaves backdrop & live mask clearly visible).
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(
                        previewConfig.isBackdropActive
                            ? "\(wallpaperPreviewModeTitle) · \(effectiveMaskLevel)%"
                            : wallpaperPreviewModeTitle
                    )
                    .hoyiNumericReadout(.caption, weightOverride: 550)
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(theme.surface.opacity(0.90))
                    )

                    Spacer(minLength: 4)

                    if let pair = PageBackgroundConfig.gradient(for: previewConfig.choice, dark: theme.isDark) {
                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [pair.start.color, pair.end.color],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: 34, height: 12)
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(theme.cardBorderStroke, lineWidth: 0.5)
                            )
                    }
                }

                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(theme.homeAccent)
                        .frame(width: 4, height: 30)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings("background_preview"))
                            .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                        Text(strings("background_preview_detail"))
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text("93.0°")
                        .hoyiNumericReadout(.caption, weightOverride: 700)
                        .foregroundStyle(theme.temperature)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .hoyiSurface(.card, cornerRadius: 10, photoWallpaper: previewConfig.isPhoto)
            }
            .padding(10)
        }
        .frame(height: 116)
        .clipShape(shape)
        .overlay(shape.strokeBorder(theme.cardBorderStroke, lineWidth: 0.5))
    }

    private func wallpaperModeButton(
        title: String,
        selected: Bool,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500, singleLine: true)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(
            selected
                ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private func applyWallpaperChoice(_ choice: PageBackgroundChoice) {
        selectionHapticTick &+= 1
        maskCommitTask?.cancel()
        maskCommitTask = nil
        wallpaperNotice = nil
        let targetStrength = effectiveStrength
        Task {
            await store.updatePageBackground(PageBackgroundConfig(choice: choice, strength: targetStrength))
        }
    }

    private func scheduleMaskCommit(maskLevel: Int) {
        maskCommitTask?.cancel()
        maskCommitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            commitMaskLevelImmediately(maskLevel)
        }
    }

    private func commitMaskLevelImmediately(_ maskLevel: Int) {
        maskCommitTask?.cancel()
        maskCommitTask = nil
        let nextStrength = min(max(100 - maskLevel, PageBackgroundConfig.minStrength), PageBackgroundConfig.maxStrength)
        let currentChoice = store.pageBackgroundConfig.choice
        maskDraftLevel = nil
        guard nextStrength != store.pageBackgroundConfig.strength else { return }
        Task {
            await store.updatePageBackground(PageBackgroundConfig(choice: currentChoice, strength: nextStrength))
        }
    }

    private func importSelectedPhoto(_ item: PhotosPickerItem) async {
        isImportingWallpaper = true
        wallpaperNotice = nil
        defer { isImportingWallpaper = false }

        do {
            guard let data = try await item.loadTransferable(type: Data.self), !data.isEmpty else {
                wallpaperNotice = strings("background_import_failed")
                return
            }
            let targetSandbox = store.sandbox
            let targetMode = store.runtimeMode
            let targetStrength = effectiveStrength
            let targetStore = store
            let commitPreference: @Sendable (String) async throws -> Void = { newPhotoId in
                try await Self.commitImportedWallpaper(
                    id: newPhotoId,
                    store: targetStore,
                    expectedMode: targetMode,
                    strength: targetStrength
                )
            }
            _ = try await WallpaperImageNormalizer.importImageData(
                data,
                into: targetSandbox,
                commitPreference: commitPreference
            )
            softImpactHapticTick &+= 1
        } catch {
            wallpaperNotice = strings("background_import_failed")
        }
    }

    @MainActor
    private static func commitImportedWallpaper(
        id: String,
        store: AppShellStore,
        expectedMode: AppRuntimeMode,
        strength: Int
    ) async throws {
        guard store.runtimeMode == expectedMode else {
            throw WallpaperNormalizationError.ioFailed("runtime mode changed during import")
        }
        let nextConfig = PageBackgroundConfig(choice: .photo(id: id), strength: strength)
        await store.updatePageBackground(nextConfig)
        guard store.pageBackgroundConfig == nextConfig else {
            throw WallpaperNormalizationError.ioFailed("background preference commit failed")
        }
    }

    // MARK: - Right Column Sections (Language, Brew Feedback, Backup, Navigation, Idle Timer, Diagnostics)

    private var brewFeedbackCard: some View {
        HoyiGroupedSection(
            title: strings("feedback_enabled"),
            footer: "\(strings("feedback_preview_description")) \(strings("feedback_note"))",
            photoWallpaper: isPhotoWallpaper,
            spacing: 0
        ) {
            HoyiGroupedRow(
                title: strings("feedback_enabled"),
                subtitle: strings("feedback_enabled_description"),
                systemImage: "speaker.wave.2.fill"
            ) {
                Toggle("", isOn: Binding(
                    get: { store.brewFeedbackEnabled },
                    set: { enabled in
                        softImpactHapticTick &+= 1
                        Task { await store.setBrewFeedbackEnabled(enabled) }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .accessibilityLabel(strings("feedback_enabled"))
                .accessibilityIdentifier("settings_brew_feedback_toggle")
            }

            HoyiHairlineDivider(insetLeading: 36)

            HStack(spacing: 8) {
                Button {
                    softImpactHapticTick &+= 1
                    audioPlayer.previewBravo()
                } label: {
                    Label(strings("feedback_preview"), systemImage: "play.fill")
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("settings_brew_feedback_preview_button")

                Button {
                    softImpactHapticTick &+= 1
                    audioPlayer.stop()
                } label: {
                    Text(strings("feedback_stop_preview"))
                        .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("settings_brew_feedback_stop_button")
            }
            .padding(.top, 12)
        }
    }

    private var hapticsCard: some View {
        HoyiGroupedSection(
            title: strings.bi("触觉反馈", "Haptic Feedback"),
            photoWallpaper: isPhotoWallpaper,
            spacing: 0
        ) {
            HoyiGroupedRow(
                title: strings.bi("触觉反馈", "Haptic Feedback"),
                subtitle: strings.bi(
                    "操作确认、步进调节与曲线探测时提供轻震动反馈（仅本机生效）",
                    "Tactile feedback for controls, steppers, and chart scrubbing (device-local)"
                ),
                systemImage: "hand.tap.fill"
            ) {
                Toggle("", isOn: Binding(
                    get: { hapticsEnabled },
                    set: { enabled in
                        hapticsEnabled = enabled
                        if enabled {
                            softImpactHapticTick &+= 1
                        }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .accessibilityLabel(strings.bi("触觉反馈", "Haptic Feedback"))
                .accessibilityIdentifier("settings_haptics_toggle")
            }
        }
        .hoyiTypeBoundary()
    }

    // MARK: - M2 Manual & External 5-Copy Auto-Backup Section

    private var backupCard: some View {
        HoyiGroupedSection(
            title: strings("backup_card_title"),
            footer: strings("backup_card_scope"),
            photoWallpaper: isPhotoWallpaper
        ) {
            // Persistent PERMISSION_LOST banner (never a transient Toast!).
            if backupCoordinator.isPermissionLost {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(theme.alarm)
                            .font(.system(size: 16, weight: .bold))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(strings("backup_auto_folder_permission_lost"))
                                .hoyiTypography(.auxiliary, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                            if let err = backupCoordinator.scheduleState.lastAutoError, !err.isEmpty {
                                Text(err)
                                    .hoyiTypography(.caption)
                                    .foregroundStyle(theme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    Button {
                        softImpactHapticTick &+= 1
                        openFolderPicker()
                    } label: {
                        Text(strings("backup_auto_folder_change"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
                    .disabled(isSelectingBackupFolder || backupCoordinator.isRunningBackup)
                }
                .padding(12)
                .hoyiSurface(.semanticAlarm)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settings_backup_permission_lost_banner")
                .hoyiTypeBoundary()
            }

            if store.runtimeMode == .mock {
                HoyiInlineFooterNote(
                    text: strings.bi(
                        "当前为模拟沙盒，备份与目录设置仅作用于演示数据，不会影响正式记录。",
                        "Demo Sandbox active. Backups and folder settings stay separate from your live data."
                    ),
                    warning: true
                )
            }

            // Borderless tonal backup summary & last timestamp cell
            VStack(alignment: .leading, spacing: 4) {
                if let backupSummary {
                    Text(
                        backupSummary.hasCustomWallpaper
                            ? strings.format(
                                "backup_current_data_summary_wallpaper",
                                backupSummary.customCurves + backupSummary.curveSequences,
                                backupSummary.beans,
                                backupSummary.shots
                            )
                            : strings.format(
                                "backup_current_data_summary",
                                backupSummary.customCurves + backupSummary.curveSequences,
                                backupSummary.beans,
                                backupSummary.shots
                            )
                    )
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
                }

                if let lastManualAt = backupCoordinator.scheduleState.lastManualBackupAtMs {
                    Text(strings.format("backup_last_time", formatBackupTimestamp(lastManualAt)))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                } else {
                    Text(strings("backup_last_time_never"))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)

            let exportDisabled = isPreparingExport || isBackupBusy || store.appBackupEngine == nil
            let restoreDisabled = isDeviceBusyForRestore || isInspectingRestore || isBackupBusy || store.appBackupEngine == nil
            HStack(spacing: 8) {
                Button {
                    mediumImpactHapticTick &+= 1
                    Task { await prepareManualBackupExport() }
                } label: {
                    Text(isPreparingExport || store.isBackupOperationInFlight ? strings("backup_exporting") : strings("backup_export_action"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .disabled(exportDisabled)
                .accessibilityIdentifier("settings_backup_export_button")

                Button {
                    softImpactHapticTick &+= 1
                    openRestoreImporter()
                } label: {
                    Text(isInspectingRestore ? strings("backup_inspecting") : strings("backup_restore_action"))
                        .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(restoreDisabled)
                .accessibilityIdentifier("settings_backup_restore_button")
            }

            if isDeviceBusyForRestore {
                inlineNoticeBanner(text: strings("backup_restore_blocked_busy"), warning: true)
            }

            if let lastExportedBackupURL {
                ShareLink(item: lastExportedBackupURL) {
                    Label(lastExportedBackupURL.lastPathComponent, systemImage: "square.and.arrow.up")
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(
                            RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                .fill(theme.selected)
                        )
                }
                .accessibilityIdentifier("settings_backup_share_link")
            }

            HoyiHairlineDivider()

            // External 5-copy Auto-Backup sub-group (uses standalone `SystemFolderPickerPresenter`
            // so SwiftUI view updates never drop folder picker callbacks).
            VStack(alignment: .leading, spacing: 10) {
                HoyiGroupedRow(
                    title: strings("backup_auto_folder_label"),
                    subtitle: autoBackupFolderSubtitle,
                    systemImage: "folder.fill"
                ) {
                    EmptyView()
                }

                HStack(spacing: 8) {
                    Button {
                        softImpactHapticTick &+= 1
                        openFolderPicker()
                    } label: {
                        HStack(spacing: 6) {
                            if isSelectingBackupFolder {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(
                                isSelectingBackupFolder
                                    ? strings.bi("正在检查目录…", "Checking Folder…")
                                    : (backupCoordinator.folderDisplayName == nil
                                        ? strings("backup_auto_folder_choose")
                                        : strings("backup_auto_folder_change"))
                            )
                            .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    .disabled(isSelectingBackupFolder || backupCoordinator.isRunningBackup)
                    .accessibilityIdentifier("settings_backup_select_folder_button")

                    if !backupCoordinator.usesAppDocumentsFolder {
                        Button {
                            softImpactHapticTick &+= 1
                            useAppDocumentsAutoBackupFolder()
                        } label: {
                            Text(strings.bi("使用文稿目录", "Use App Folder"))
                                .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        .disabled(isSelectingBackupFolder || backupCoordinator.isRunningBackup)
                        .accessibilityIdentifier("settings_backup_use_app_folder_button")
                    }

                    if backupCoordinator.folderDisplayName != nil || backupCoordinator.isPermissionLost {
                        Button {
                            softImpactHapticTick &+= 1
                            backupCoordinator.clearFolder()
                            folderPickerError = nil
                        } label: {
                            Text(strings.bi("清除", "Clear"))
                                .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        .disabled(isSelectingBackupFolder || backupCoordinator.isRunningBackup)
                        .accessibilityIdentifier("settings_backup_clear_folder_button")
                    }
                }
                .hoyiTypeBoundary()

                HoyiInlineFooterNote(
                    text: strings.bi(
                        "可点“选择目录”进入子文件夹后点“打开”，或在 iPad 分屏从“文件”App 直接拖入文件夹；也可一键“使用文稿目录”直接保存在“文件 App › OpenHOYI”。",
                        "Tap \"Choose Folder\" and tap \"Open\" inside a subfolder, drag a folder from Apple's Files app on iPad, or tap \"Use App Folder\" to save directly in Files › OpenHOYI."
                    )
                )

                HoyiHairlineDivider(insetLeading: 36)

                HoyiGroupedRow(
                    title: strings("backup_auto_title"),
                    systemImage: "arrow.triangle.2.circlepath"
                ) {
                    Toggle("", isOn: Binding(
                        get: { backupCoordinator.scheduleState.autoEnabled },
                        set: { enabled in
                            softImpactHapticTick &+= 1
                            backupCoordinator.updateAutoEnabled(enabled)
                        }
                    ))
                    .labelsHidden()
                    .tint(theme.switchOn)
                    .disabled(!backupCoordinator.hasAuthorizedFolder)
                    .accessibilityLabel(strings("backup_auto_title"))
                    .accessibilityIdentifier("settings_backup_auto_toggle")
                }

                Picker(strings("backup_auto_interval_label"), selection: Binding(
                    get: { backupCoordinator.scheduleState.interval },
                    set: { interval in
                        selectionHapticTick &+= 1
                        backupCoordinator.updateInterval(interval)
                    }
                )) {
                    Text(strings("backup_auto_interval_daily")).tag(AppBackupInterval.daily)
                    Text(strings("backup_auto_interval_every_3_days")).tag(AppBackupInterval.every3Days)
                    Text(strings("backup_auto_interval_weekly")).tag(AppBackupInterval.weekly)
                }
                .pickerStyle(.segmented)
                .disabled(!backupCoordinator.hasAuthorizedFolder)

                HoyiInlineFooterNote(
                    text: strings.format("backup_auto_retention_hint", AppBackupSpec.autoBackupRetention)
                )

                let runAutoDisabled = !backupCoordinator.hasAuthorizedFolder || isDeviceBusyForRestore || isBackupBusy || store.appBackupEngine == nil
                Button {
                    softImpactHapticTick &+= 1
                    Task { await runAutoBackupNow() }
                } label: {
                    Text(backupCoordinator.isRunningBackup ? strings("backup_auto_running") : strings("backup_auto_run_now"))
                        .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(runAutoDisabled)
                .accessibilityIdentifier("settings_backup_run_auto_now_button")

                autoBackupStatusText
            }
            .hoyiFolderDropTarget(
                isEnabled: !isSelectingBackupFolder && !backupCoordinator.isRunningBackup,
                cornerRadius: theme.innerCellRadius,
                dropPromptZh: "松开以设为自动备份目录",
                dropPromptEn: "Drop to set as Auto-Backup folder"
            ) { outcome in
                handleAutoBackupFolderOutcome(
                    outcome,
                    source: .drop,
                    expectedMode: store.runtimeMode,
                    expectedGeneration: modeGeneration
                )
            }

            if let pruneWarning = backupCoordinator.lastPruneWarning, !pruneWarning.isEmpty {
                inlineNoticeBanner(
                    text: strings.bi("旧备份清理告警：\(pruneWarning)", "Auto-backup pruning warning: \(pruneWarning)"),
                    warning: true
                )
            }

            if let folderPickerError {
                inlineNoticeBanner(text: folderPickerError, warning: true)
            }

            if let backupErrorMessage {
                inlineNoticeBanner(text: backupErrorMessage, warning: true)
            }

            if let backupNotice {
                HoyiInlineFooterNote(text: backupNotice)
            }
        }
    }

    @ViewBuilder
    private var autoBackupStatusText: some View {
        let state = backupCoordinator.scheduleState
        if state.lastAutoOutcome == .success, let ts = state.lastAutoBackupAtMs {
            Text(strings.format("backup_auto_status_success", formatBackupTimestamp(ts)))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.success)
                .monospacedDigit()
        } else if state.lastAutoOutcome == .failed, let err = state.lastAutoError {
            Text(strings.format("backup_auto_status_failed", err))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.preheatAmber)
        } else if state.lastAutoOutcome != .permissionLost {
            Text(strings("backup_auto_status_pending"))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
        }
    }

    private func restoreConfirmationSheet(payload: StagedRestorePayload) -> some View {
        let manifest = payload.manifest
        let wallpaperText = strings(manifest.summary.hasCustomWallpaper ? "backup_restore_confirm_wallpaper_yes" : "backup_restore_confirm_wallpaper_no")
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(strings("backup_restore_confirm_title"))
                        .hoyiTypography(.title)
                        .foregroundStyle(theme.ink)

                    HoyiGroupedSection(photoWallpaper: false) {
                        Text(
                            strings.bi(
                                "备份时间：\(formatBackupTimestamp(manifest.createdAtMs))\n来源版本：\(manifest.appInfo.versionName) (\(manifest.appInfo.buildType))\n\n备份内容：\n• 自建曲线：\(manifest.summary.customCurves) 条（序列 \(manifest.summary.curveSequences) 条）\n• 咖啡豆批次：\(manifest.summary.beans) 条\n• 冲煮记录：\(manifest.summary.shots) 条（采样曲线 \(manifest.summary.shotSamples) 条）\n• 自定义壁纸：\(wallpaperText)\n• 应用设置：\(manifest.summary.preferenceGroups) 组\n\n恢复将覆盖当前沙盒的上述数据并立即重新加载；蓝牙配对、AI 密钥与设备安全记录保持不变。",
                                "Backup time: \(formatBackupTimestamp(manifest.createdAtMs))\nSource version: \(manifest.appInfo.versionName) (\(manifest.appInfo.buildType))\n\nContents:\n• Custom curves: \(manifest.summary.customCurves) (\(manifest.summary.curveSequences) sequences)\n• Bean batches: \(manifest.summary.beans)\n• Brew records: \(manifest.summary.shots) (\(manifest.summary.shotSamples) curve samples)\n• Custom wallpaper: \(wallpaperText)\n• App settings: \(manifest.summary.preferenceGroups) groups\n\nRestoring replaces these items in the current sandbox and reloads them immediately. Bluetooth pairings, AI keys, and device safety records remain unchanged."
                            )
                        )
                        .hoyiTypography(.body)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    if isDeviceBusyForRestore {
                        inlineNoticeBanner(text: strings("backup_restore_blocked_busy"), warning: true)
                    } else if backupCoordinator.isRunningBackup {
                        inlineNoticeBanner(text: strings("backup_auto_running"), warning: true)
                    }

                    let confirmDisabled = isDeviceBusyForRestore || isBackupBusy
                    HStack(spacing: 12) {
                        Button {
                            pendingRestorePayload = nil
                        } label: {
                            Text(strings("background_cancel"))
                                .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))

                        Button {
                            heavyImpactHapticTick &+= 1
                            Task { await performConfirmedRestore(payload: payload) }
                        } label: {
                            Text(store.isBackupOperationInFlight ? strings("backup_restoring") : strings("backup_restore_confirm_action"))
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
                        .disabled(confirmDisabled)
                        .accessibilityIdentifier("settings_backup_restore_confirm_button")
                    }
                }
                .hoyiReadableContentWidth(enabled: true)
                .padding(20)
            }
            .background(theme.page)
        }
    }

    private func refreshBackupSummary() async {
        guard let engine = store.appBackupEngine else {
            backupSummary = nil
            return
        }
        backupSummary = try? await engine.summarizeCurrent()
    }

    private var autoBackupFolderSubtitle: String {
        guard let label = backupCoordinator.folderDisplayName else {
            return strings("backup_auto_folder_unset")
        }
        if backupCoordinator.usesAppDocumentsFolder {
            return store.runtimeMode == .live
                ? strings.bi("\(label)（文件 App › OpenHOYI）", "\(label) (Files › OpenHOYI)")
                : strings.bi("\(label)（模拟沙盒）", "\(label) (Demo Sandbox)")
        }
        return label
    }

    private func useAppDocumentsAutoBackupFolder() {
        guard !isSelectingBackupFolder, !backupCoordinator.isRunningBackup else { return }
        let expectedMode = store.runtimeMode
        let expectedGeneration = modeGeneration
        isSelectingBackupFolder = true
        folderPickerError = nil
        backupErrorMessage = nil
        backupNotice = nil

        Task { @MainActor in
            defer { isSelectingBackupFolder = false }
            do {
                let label = try await backupCoordinator.selectAppDocumentsFolder()
                guard store.runtimeMode == expectedMode,
                      modeGeneration == expectedGeneration else {
                    return
                }
                folderPickerError = nil
                backupNotice = strings.format("backup_auto_folder_selected", label)
                softImpactHapticTick &+= 1
                store.recordFolderPickDiagnostic(
                    target: "auto_backup",
                    outcome: "authorized",
                    source: FolderPickSource.appDocuments.rawValue,
                    detail: "app_documents"
                )
            } catch {
                let code = CloudDriveFolderAccess.nonSensitiveErrorCodeSummary(for: error)
                store.recordFolderPickDiagnostic(
                    target: "auto_backup",
                    outcome: "authorize_failed",
                    source: FolderPickSource.appDocuments.rawValue,
                    errorCode: code
                )
                guard store.runtimeMode == expectedMode,
                      modeGeneration == expectedGeneration else {
                    return
                }
                folderPickerError = CloudDriveFolderAccess.userFacingFolderErrorMessage(
                    for: error,
                    localeIsZh: store.language == .chinese
                )
            }
        }
    }

    private func openFolderPicker() {
        guard !isSelectingBackupFolder, !backupCoordinator.isRunningBackup else { return }
        let expectedMode = store.runtimeMode
        let expectedGeneration = modeGeneration
        folderPickerError = nil
        backupErrorMessage = nil
        backupNotice = nil

        SystemFolderPickerPresenter.shared.presentFolderPicker { outcome in
            handleAutoBackupFolderOutcome(
                outcome,
                source: .picker,
                expectedMode: expectedMode,
                expectedGeneration: expectedGeneration
            )
        }
    }

    private func handleAutoBackupFolderOutcome(
        _ outcome: FolderPickOutcome,
        source: FolderPickSource,
        expectedMode: AppRuntimeMode,
        expectedGeneration: UInt64
    ) {
        guard store.runtimeMode == expectedMode,
              modeGeneration == expectedGeneration else {
            if case .picked(let selection) = outcome {
                selection.release()
            }
            store.recordFolderPickDiagnostic(
                target: "auto_backup",
                outcome: "stale_mode_discarded",
                source: source.rawValue
            )
            return
        }

        switch outcome {
        case .picked(let selection):
            isSelectingBackupFolder = true
            folderPickerError = nil
            backupNotice = nil
            Task { @MainActor in
                defer {
                    selection.release()
                    isSelectingBackupFolder = false
                }
                do {
                    let label = try await backupCoordinator.selectFolder(
                        url: selection.url,
                        alreadyAccessingSecurityScope: true
                    )
                    guard store.runtimeMode == expectedMode,
                          modeGeneration == expectedGeneration else {
                        return
                    }
                    folderPickerError = nil
                    backupNotice = strings.format("backup_auto_folder_selected", label)
                    softImpactHapticTick &+= 1
                    store.recordFolderPickDiagnostic(
                        target: "auto_backup",
                        outcome: "authorized",
                        source: source.rawValue,
                        detail: source == .drop ? "in_place" : "did_pick",
                        securityScopeAccessed: selection.accessed
                    )
                } catch {
                    let code = CloudDriveFolderAccess.nonSensitiveErrorCodeSummary(for: error)
                    store.recordFolderPickDiagnostic(
                        target: "auto_backup",
                        outcome: "authorize_failed",
                        source: source.rawValue,
                        errorCode: code,
                        securityScopeAccessed: selection.accessed
                    )
                    guard store.runtimeMode == expectedMode,
                          modeGeneration == expectedGeneration else {
                        return
                    }
                    folderPickerError = CloudDriveFolderAccess.userFacingFolderErrorMessage(
                        for: error,
                        localeIsZh: store.language == .chinese
                    )
                }
            }

        case .cancelled:
            store.recordFolderPickDiagnostic(
                target: "auto_backup",
                outcome: "cancelled",
                source: source.rawValue,
                detail: "was_cancelled"
            )
            backupNotice = strings.bi("已取消选择目录。", "Folder selection cancelled.")

        case .failed(let pickerError):
            store.recordFolderPickDiagnostic(
                target: "auto_backup",
                outcome: "picker_failed",
                source: source.rawValue,
                errorCode: pickerError.diagnosticCode
            )
            folderPickerError = pickerError.userFacingMessage(localeIsZh: store.language == .chinese)
        }
    }

    private func handleManualExportResult(_ result: Result<URL, Error>) {
        let expectedMode = exportExpectedMode
        let expectedGeneration = exportExpectedGeneration
        exportExpectedMode = nil
        exportExpectedGeneration = nil
        guard let expectedMode,
              let expectedGeneration,
              store.runtimeMode == expectedMode,
              modeGeneration == expectedGeneration else {
            cleanupLastManualExport()
            return
        }
        switch result {
        case .success:
            let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
            backupCoordinator.recordManualBackupSuccess(atMs: nowMs)
            backupErrorMessage = nil
            if let summary = store.lastBackupManifest?.summary {
                backupNotice = strings.format(
                    "backup_export_success",
                    summary.customCurves + summary.curveSequences,
                    summary.beans,
                    summary.shots
                )
            } else {
                backupNotice = strings("backup_auto_run_success")
            }
        case .failure(let error):
            let nsError = error as NSError
            if !(nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError) {
                backupErrorMessage = strings.format("backup_export_failed", error.localizedDescription)
            }
        }
    }

    private func handleRestoreImportResult(_ result: Result<[URL], Error>) {
        let expectedMode = restoreImporterExpectedMode
        let expectedGeneration = restoreImporterExpectedGeneration
        restoreImporterExpectedMode = nil
        restoreImporterExpectedGeneration = nil
        guard let expectedMode,
              let expectedGeneration,
              store.runtimeMode == expectedMode,
              modeGeneration == expectedGeneration else {
            return
        }
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            // Acquire security scope synchronously before hopping into an async Task.
            let accessed = url.startAccessingSecurityScopedResource()
            let selection = SecurityScopedFolderSelection(url: url, accessed: accessed)
            Task { @MainActor in
                defer { selection.release() }
                await inspectSelectedRestoreArchive(
                    selection.url,
                    alreadyAccessingSecurityScope: true,
                    expectedMode: expectedMode,
                    expectedGeneration: expectedGeneration
                )
            }
        case .failure(let error):
            let nsError = error as NSError
            if !(nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError) {
                backupErrorMessage = strings.format("backup_inspect_failed", error.localizedDescription)
            }
        }
    }

    private func openRestoreImporter() {
        restoreImporterExpectedMode = store.runtimeMode
        restoreImporterExpectedGeneration = modeGeneration
        showRestoreImporter = true
    }

    private func prepareManualBackupExport() async {
        guard !isPreparingExport, !isBackupBusy else { return }
        let expectedMode = store.runtimeMode
        let expectedGeneration = modeGeneration
        isPreparingExport = true
        backupErrorMessage = nil
        backupNotice = nil
        defer { isPreparingExport = false }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let fileName = AppBackupSpec.manualFileName(createdAtMs: nowMs)
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openhoyi-manual-export-\(expectedMode.rawValue)", isDirectory: true)
        let destURL = stagingDir.appendingPathComponent(fileName)

        do {
            try FileManager.default.createDirectory(
                at: stagingDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            if let oldURL = lastExportedBackupURL {
                try? FileManager.default.removeItem(at: oldURL)
            }
            // Clear ShareLink/exporter state before deleting/overwriting so a failed export never leaves a dangling link.
            lastExportedBackupURL = nil
            exportDocument = nil
            exportExpectedMode = nil
            exportExpectedGeneration = nil
            try? FileManager.default.removeItem(at: destURL)
            _ = try await store.exportBackup(kind: .manual, to: destURL)
            guard store.runtimeMode == expectedMode, modeGeneration == expectedGeneration else {
                try? FileManager.default.removeItem(at: destURL)
                return
            }
            lastExportedBackupURL = destURL
            exportDefaultFilename = fileName
            exportExpectedMode = expectedMode
            exportExpectedGeneration = expectedGeneration
            exportDocument = BackupZipExportDocument(fileURL: destURL)
            showExportPicker = true
        } catch {
            try? FileManager.default.removeItem(at: destURL)
            guard store.runtimeMode == expectedMode, modeGeneration == expectedGeneration else { return }
            backupErrorMessage = strings.format("backup_export_failed", error.localizedDescription)
        }
    }

    private func inspectSelectedRestoreArchive(
        _ pickedURL: URL,
        alreadyAccessingSecurityScope: Bool = false,
        expectedMode: AppRuntimeMode,
        expectedGeneration: UInt64
    ) async {
        guard store.runtimeMode == expectedMode, modeGeneration == expectedGeneration else { return }
        isInspectingRestore = true
        backupErrorMessage = nil
        backupNotice = nil
        defer { isInspectingRestore = false }

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openhoyi-restore-staging-\(UUID().uuidString)", isDirectory: true)
        let stagedURL = stagingDir.appendingPathComponent("restore-candidate.zip")

        do {
            try FileManager.default.createDirectory(
                at: stagingDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let acquiredLocally = alreadyAccessingSecurityScope ? false : pickedURL.startAccessingSecurityScopedResource()
            defer {
                if acquiredLocally { pickedURL.stopAccessingSecurityScopedResource() }
            }
            try FileManager.default.copyItem(at: pickedURL, to: stagedURL)
            let manifest = try await store.inspectBackup(at: stagedURL)
            guard store.runtimeMode == expectedMode, modeGeneration == expectedGeneration else {
                try? FileManager.default.removeItem(at: stagingDir)
                return
            }
            clearPendingRestore()
            stagedRestoreTempDir = stagingDir
            pendingRestorePayload = StagedRestorePayload(archiveURL: stagedURL, manifest: manifest)
        } catch AppBackupError.unsupportedVersion(let version) {
            try? FileManager.default.removeItem(at: stagingDir)
            guard store.runtimeMode == expectedMode, modeGeneration == expectedGeneration else { return }
            backupErrorMessage = strings.format("backup_inspect_unsupported_version", version)
        } catch AppBackupError.invalidArchive,
                AppBackupError.checksumMismatch,
                AppBackupError.sizeMismatch,
                AppBackupError.disallowedPath,
                AppBackupError.duplicateEntry,
                AppBackupError.symlinkDetected {
            try? FileManager.default.removeItem(at: stagingDir)
            guard store.runtimeMode == expectedMode, modeGeneration == expectedGeneration else { return }
            backupErrorMessage = strings("backup_inspect_invalid")
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            guard store.runtimeMode == expectedMode, modeGeneration == expectedGeneration else { return }
            backupErrorMessage = strings.format("backup_inspect_failed", error.localizedDescription)
        }
    }

    private func performConfirmedRestore(payload: StagedRestorePayload) async {
        guard !isDeviceBusyForRestore else {
            backupErrorMessage = strings("backup_restore_blocked_busy")
            return
        }
        guard !isBackupBusy else {
            if backupCoordinator.isRunningBackup {
                backupErrorMessage = strings("backup_auto_running")
            }
            return
        }
        let expectedMode = store.runtimeMode
        let expectedGeneration = modeGeneration
        backupErrorMessage = nil
        backupNotice = nil
        let archiveURL = payload.archiveURL
        let tempDir = archiveURL.deletingLastPathComponent()
        do {
            _ = try await store.restoreBackup(from: archiveURL)
            pendingRestorePayload = nil
            stagedRestoreTempDir = nil
            try? FileManager.default.removeItem(at: tempDir)
            guard store.runtimeMode == expectedMode, modeGeneration == expectedGeneration else { return }
            await refreshBackupSummary()
            backupNotice = strings("backup_restore_completed")
        } catch {
            pendingRestorePayload = nil
            stagedRestoreTempDir = nil
            try? FileManager.default.removeItem(at: tempDir)
            guard store.runtimeMode == expectedMode, modeGeneration == expectedGeneration else { return }
            backupErrorMessage = strings.format("backup_restore_failed", error.localizedDescription)
        }
    }

    private func runAutoBackupNow() async {
        guard let engine = store.appBackupEngine,
              !isDeviceBusyForRestore,
              !isBackupBusy else {
            return
        }
        let expectedMode = store.runtimeMode
        let expectedGeneration = modeGeneration
        backupErrorMessage = nil
        backupNotice = nil
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let result = await backupCoordinator.runAutoBackupNow(
            engine: engine,
            appInfo: store.makeTraceAppInfoInternal(),
            isDeviceOperationActive: isDeviceBusyForRestore,
            nowMs: nowMs
        )
        guard store.runtimeMode == expectedMode, modeGeneration == expectedGeneration else { return }
        switch result {
        case .succeeded:
            backupNotice = strings("backup_auto_run_success")
        case .permissionLost:
            backupErrorMessage = strings("backup_auto_folder_permission_lost")
        case .failed(let message):
            backupErrorMessage = strings.format("backup_auto_status_failed", message)
        case .skippedDeviceActive:
            backupErrorMessage = strings("backup_restore_blocked_busy")
        case .skippedBusy, .skippedNotDue, .skippedNoFolder:
            break
        }
    }

    private func clearPendingRestore() {
        if let dir = stagedRestoreTempDir {
            try? FileManager.default.removeItem(at: dir)
            stagedRestoreTempDir = nil
        }
        if let payload = pendingRestorePayload {
            try? FileManager.default.removeItem(at: payload.archiveURL.deletingLastPathComponent())
        }
        pendingRestorePayload = nil
    }

    private func cleanupLastManualExport() {
        if let lastExportedBackupURL {
            try? FileManager.default.removeItem(at: lastExportedBackupURL)
        }
        lastExportedBackupURL = nil
        exportDocument = nil
        exportExpectedMode = nil
        exportExpectedGeneration = nil
        showExportPicker = false
    }

    private func formatBackupTimestamp(_ epochMs: Int64) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: store.language.rawValue)
        return formatter.string(from: Date(timeIntervalSince1970: Double(epochMs) / 1_000.0))
    }

    // MARK: - Remaining Sections (Font Size, Language, Navigation Visibility, Idle Timer, Diagnostics)

    private var fontSizeCard: some View {
        HoyiGroupedSection(
            title: strings("font_size_title"),
            photoWallpaper: isPhotoWallpaper
        ) {
            Picker(strings("font_size_title"), selection: Binding(
                get: { activePreviewFontSize },
                set: { size in
                    selectionHapticTick &+= 1
                    previewFontSize = size
                }
            )) {
                Text(strings("font_size_small")).tag(AppFontSize.small)
                Text(strings("font_size_medium")).tag(AppFontSize.medium)
                Text(strings("font_size_large")).tag(AppFontSize.large)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings_font_picker")

            // Live non-persisted preview sample (borderless Level 2 tonal cell)
            VStack(alignment: .leading, spacing: 4) {
                Text(strings("font_size_preview"))
                    .hoyiTypography(.section, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                Text(strings("font_size_preview_detail"))
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.muted)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
            .environment(\.hoyiFontSize, activePreviewFontSize)
            .environment(\.hoyiFontScale, HoyiFontPolicy.scale(for: activePreviewFontSize))

            if let pending = previewFontSize, pending != store.fontSize {
                HStack(spacing: 8) {
                    Button {
                        softImpactHapticTick &+= 1
                        previewFontSize = nil
                    } label: {
                        Text(strings("font_size_cancel"))
                            .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))

                    Button {
                        mediumImpactHapticTick &+= 1
                        let chosen = pending
                        previewFontSize = nil
                        Task { await store.updateFontSize(chosen) }
                    } label: {
                        Text(strings("font_size_apply"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("settings_font_apply")
                }
            }
        }
    }

    private var chartDisplayCard: some View {
        HoyiGroupedSection(
            title: strings.bi("图表显示", "Chart Display"),
            footer: strings.bi(
                "开启后柔和显示实时与历史曲线，减少传感器轻微抖动；仅影响图表显示，不改动原始记录、导出数据或到重停机。",
                "Smooths minor sensor jitter on live and history charts. Display-only — raw data, exports, and stop-by-weight are unaffected."
            ),
            photoWallpaper: isPhotoWallpaper,
            spacing: 0,
            titleAccessibilityIdentifier: "settings_chart_display_section"
        ) {
            HoyiGroupedRow(
                title: strings.bi("曲线自适应平滑", "Adaptive curve smoothing"),
                systemImage: "waveform.path.ecg"
            ) {
                Toggle("", isOn: Binding(
                    get: { store.chartAdaptiveSmoothingEnabled },
                    set: { enabled in
                        softImpactHapticTick &+= 1
                        Task { await store.updateChartAdaptiveSmoothing(enabled) }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .accessibilityLabel(strings.bi("曲线自适应平滑", "Adaptive curve smoothing"))
                .accessibilityIdentifier("settings_chart_smoothing_toggle")
            }
        }
        .hoyiTypeBoundary()
    }

    private var languageCard: some View {
        HoyiGroupedSection(
            title: strings("language_title"),
            photoWallpaper: isPhotoWallpaper
        ) {
            Picker(strings("language_title"), selection: Binding(
                get: { store.language },
                set: { lang in
                    selectionHapticTick &+= 1
                    Task { await store.updateLanguage(lang) }
                }
            )) {
                Text("简体中文").tag(AppLanguage.chinese)
                Text("English").tag(AppLanguage.english)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings_language_picker")
        }
    }

    private var navigationVisibilityCard: some View {
        HoyiGroupedSection(
            title: strings("settings_nav_visibility_title"),
            photoWallpaper: isPhotoWallpaper,
            spacing: 0
        ) {
            HoyiGroupedRow(
                title: strings("settings_nav_show_beans"),
                systemImage: "leaf.fill"
            ) {
                Toggle("", isOn: Binding(
                    get: { store.navigationVisibility.showBeans },
                    set: { show in
                        softImpactHapticTick &+= 1
                        Task { _ = await store.setDestinationVisible(show, for: .beans) }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .accessibilityLabel(strings("settings_nav_show_beans"))
            }

            HoyiHairlineDivider(insetLeading: 36)

            HoyiGroupedRow(
                title: strings("settings_nav_show_scale"),
                systemImage: "scalemass.fill"
            ) {
                Toggle("", isOn: Binding(
                    get: { store.navigationVisibility.showScale },
                    set: { show in
                        softImpactHapticTick &+= 1
                        Task { _ = await store.setDestinationVisible(show, for: .scale) }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .accessibilityLabel(strings("settings_nav_show_scale"))
            }
        }
    }

    private var idleTimerCard: some View {
        HoyiGroupedSection(
            title: strings.bi("屏幕常亮", "Keep Screen Awake"),
            photoWallpaper: isPhotoWallpaper,
            spacing: 0
        ) {
            HoyiGroupedRow(
                title: strings.bi("连接、预热或萃取时保持常亮", "Disable auto-lock while connected, preheating, or brewing"),
                systemImage: "sun.max.fill"
            ) {
                Toggle("", isOn: Binding(
                    get: { store.keepScreenAwakeEnabled },
                    set: { enabled in
                        softImpactHapticTick &+= 1
                        Task { await store.updateKeepScreenAwake(enabled) }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .accessibilityLabel(strings.bi("连接、预热或萃取时保持常亮", "Disable auto-lock while connected, preheating, or brewing"))
            }
        }
    }

    private var diagnosticsCard: some View {
        let sizeText = ByteCountFormatter.string(fromByteCount: store.diagnosticsStorageBytes, countStyle: .file)
        return HoyiGroupedSection(
            title: strings("settings_diagnostics_devices"),
            footer: strings("app_settings_export_hint"),
            photoWallpaper: isPhotoWallpaper
        ) {
            HoyiGroupedRow(
                title: strings.format("diagnostic_storage_size", sizeText),
                systemImage: "internaldrive.fill"
            ) {
                EmptyView()
            }

            HoyiHairlineDivider(insetLeading: 36)

            HStack(spacing: 8) {
                Button {
                    mediumImpactHapticTick &+= 1
                    Task {
                        if let url = await store.exportDiagnosticsZip() {
                            diagnosticsNotice = strings.bi("已导出诊断包：\(url.lastPathComponent)", "Exported archive: \(url.lastPathComponent)")
                        }
                    }
                } label: {
                    Text(store.isExportingDiagnostics ? strings.bi("正在导出…", "Exporting…") : strings("app_settings_export"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .disabled(store.isExportingDiagnostics)
                .accessibilityIdentifier("settings_export_diagnostics")

                Button {
                    softImpactHapticTick &+= 1
                    Task {
                        await store.clearDiagnosticsLogs()
                        diagnosticsNotice = strings("diagnostic_storage_cleared")
                    }
                } label: {
                    Text(strings("diagnostic_storage_clear"))
                        .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            }

            if let zipURL = store.lastExportedZipURL {
                ShareLink(item: zipURL) {
                    Label(zipURL.lastPathComponent, systemImage: "square.and.arrow.up")
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(
                            RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                .fill(theme.selected)
                        )
                }
                .accessibilityIdentifier("settings_diagnostics_share_link")
            }

            if let diagnosticsNotice {
                HoyiInlineFooterNote(text: diagnosticsNotice)
            }
        }
    }

    // MARK: - Helpers

    private func inlineNoticeBanner(text: String, warning: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if warning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.preheatAmber)
                    .padding(.top, 2)
            }
            Text(text)
                .hoyiTypography(.caption)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(warning ? .semanticWarning : .innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
    }
}

private extension PageBackgroundChoice {
    var isPhotoChoice: Bool {
        if case .photo = self { return true }
        return false
    }
}

/// Compact shortcut card appended strictly at the bottom of `AppSettingsM1View`'s left column
/// (immediately after `AiSettingsSectionCard`), preserving `0pt` vertical displacement on all
/// existing Settings controls and opening the `.scale` (`DeviceHubWorkbenchView`) tab cleanly.
struct LanEcosystemSettingsShortcutCard: View {
    @Bindable var store: AppShellStore
    var photoWallpaper: Bool = false

    @State private var hapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var summarySubtitle: String {
        guard let lan = store.lanCoordinator else {
            return strings.bi("管理 BeanShelf 豆仓同步与 Open MCP 服务端", "Manage BeanShelf LAN Sync & Open MCP Server")
        }
        let beanText = lan.beanShelfState.isRunning
            ? strings.bi("BeanShelf 运行中", "BeanShelf Running")
            : strings.bi("BeanShelf 已关闭", "BeanShelf Off")
        let mcpText = lan.openMcpState.isRunning
            ? strings.bi("MCP 运行中", "MCP Running")
            : strings.bi("MCP 已关闭", "MCP Off")
        return "\(beanText) · \(mcpText)"
    }

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("局域网联动与 Open MCP", "LAN Sync & Open MCP"),
            footer: strings.bi(
                "局域网豆仓同步与 Open MCP 仅在应用前台常亮时运行，可在设备工作台管理配对与审批。",
                "Runs while the app is open and awake. Manage pairing and approvals in Devices."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 0
        ) {
            Button {
                hapticTick &+= 1
                store.selectDestination(.scale)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "network")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.pressure)
                        .frame(width: 24, alignment: .center)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings.bi("前往设备与局域网工作台", "Open Devices & LAN Hub"))
                            .hoyiTypography(.auxiliary, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        Text(summarySubtitle)
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    if store.lanPendingAttentionCount > 0 {
                        let count = store.lanPendingAttentionCount
                        Text(count > 9 ? "9+" : "\(count)")
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(Color(red: 0.10, green: 0.10, blue: 0.10))
                            .monospacedDigit()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule(style: .continuous).fill(theme.preheatAmber))
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.muted)
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))
            .disabled(store.isNavigationLocked)
            .accessibilityIdentifier("settings_lan_shortcut_section")
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }
}

/// Device-local v0.11.0 Barista Presence & Audio settings section mounted in `AppSettingsM1View`.
/// Preserves the 23-group cross-device backup boundary, uses zero `LazyVGrid`, meets `>= 48×48pt`
/// touch targets on every control, and isolates view depth with `.hoyiTypeBoundary()`.
struct BaristaPresenceSettingsSection: View {
    @Bindable var store: AppShellStore
    var photoWallpaper: Bool = false

    @State private var selectionHapticTick: Int = 0
    @State private var softImpactHapticTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var alertOptions: [PreheatReadyAlertMode] {
        [.chime, .chimeVoice, .off]
    }

    private var radarOptions: [BrewAcousticRadarMode] {
        [.keyEvents, .full, .off]
    }

    private var dimFirstRowMinutes: [Int] { [0, 3, 5] }
    private var dimSecondRowMinutes: [Int] { [10, 15] }

    var body: some View {
        let lang = strings.language
        let settings = store.baristaPresenceSettings

        HoyiGroupedSection(
            title: HoyiV011Strings.string("bar_presence_settings_section", language: lang),
            footer: strings.bi(
                "以上偏好仅保存在当前设备（不随 23 组跨端备份覆盖其他设备），便于桌面 iPad 与随身 iPhone 各自独立设置。",
                "Stored locally on this device outside cross-device backup so a desktop iPad and pocket iPhone stay independent."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 12,
            titleAccessibilityIdentifier: "settings_bar_presence_section"
        ) {
            soakDurationBlock(currentMinutes: settings.preheatSoakMinutes, lang: lang)
                .hoyiTypeBoundary()

            HoyiHairlineDivider()

            readyAlertBlock(currentMode: settings.preheatReadyAlertMode, lang: lang)
                .hoyiTypeBoundary()

            HoyiHairlineDivider()

            acousticRadarBlock(currentMode: settings.brewAcousticRadarMode, lang: lang)
                .hoyiTypeBoundary()

            HoyiHairlineDivider()

            standbyDimTimeoutBlock(currentMinutes: settings.barStandbyDimAfterMinutes, lang: lang)
                .hoyiTypeBoundary()

            HoyiHairlineDivider()

            cupWakeBlock(settings: settings, lang: lang)
                .hoyiTypeBoundary()
        }
        .task {
            await store.refreshPreheatNotificationStatus()
        }
        .hoyiHaptic(.selection, trigger: selectionHapticTick)
        .hoyiHaptic(.softImpact, trigger: softImpactHapticTick)
        .hoyiTypeBoundary()
    }

    private func soakDurationBlock(currentMinutes: Int, lang: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(HoyiV011Strings.string("preheat_soak_setting_title", language: lang))
                .hoyiTypography(.auxiliary, weightOverride: 550)
                .foregroundStyle(theme.ink)

            HStack(spacing: 6) {
                ForEach(BaristaPresenceSettings.allowedPreheatSoakMinutes, id: \.self) { minutes in
                    let selected = currentMinutes == minutes
                    let title = minutes == 0
                        ? HoyiV011Strings.string("preheat_soak_off", language: lang)
                        : HoyiV011Strings.format("preheat_soak_minutes_format", language: lang, minutes)
                    Button {
                        selectionHapticTick &+= 1
                        Task { await store.updatePreheatSoakMinutes(minutes) }
                    } label: {
                        Text(title)
                            .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(
                        selected
                            ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
                    )
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("settings_bar_presence_soak_\(minutes)")
                }
            }

            HoyiInlineFooterNote(
                text: strings.bi(
                    "锅炉稳温后附加习惯热透计时（不代表冲煮头实测温度），随时可点跳过直接冲煮。",
                    "Optional habit timer after boiler stabilizes (not measured grouphead temp). Skip anytime."
                )
            )
        }
    }

    private func readyAlertBlock(currentMode: PreheatReadyAlertMode, lang: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(HoyiV011Strings.string("preheat_alert_setting_title", language: lang))
                .hoyiTypography(.auxiliary, weightOverride: 550)
                .foregroundStyle(theme.ink)

            VStack(spacing: 6) {
                ForEach(alertOptions, id: \.self) { mode in
                    let selected = currentMode == mode
                    Button {
                        selectionHapticTick &+= 1
                        Task { await store.updatePreheatReadyAlertMode(mode) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: alertModeIcon(mode))
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(selected ? theme.onPrimary : theme.muted)
                                .frame(width: 20)
                            Text(alertModeLabel(mode, lang: lang))
                                .hoyiTypography(.auxiliary, weightOverride: selected ? 700 : 500, singleLine: true)
                                .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(theme.onPrimary)
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(
                        selected
                            ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
                    )
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("settings_bar_presence_alert_\(mode.rawValue)")
                }
            }

            Button {
                softImpactHapticTick &+= 1
                store.previewPreheatReadyChime()
            } label: {
                Label(
                    HoyiV011Strings.string("preheat_alert_preview", language: lang),
                    systemImage: "bell.and.waves.left.and.right"
                )
                .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("settings_bar_presence_preview_chime_button")

            if store.preheatNotificationDenied && currentMode != .off {
                HoyiInlineFooterNote(
                    text: HoyiV011Strings.string("preheat_notification_denied_note", language: lang)
                )
                .accessibilityIdentifier("settings_bar_presence_notification_denied_note")
            }
        }
    }

    private func acousticRadarBlock(currentMode: BrewAcousticRadarMode, lang: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(HoyiV011Strings.string("radar_setting_title", language: lang))
                .hoyiTypography(.auxiliary, weightOverride: 550)
                .foregroundStyle(theme.ink)

            HStack(spacing: 6) {
                ForEach(radarOptions, id: \.self) { mode in
                    let selected = currentMode == mode
                    Button {
                        selectionHapticTick &+= 1
                        Task { await store.setBrewAcousticRadarMode(mode) }
                    } label: {
                        Text(radarModeLabel(mode, lang: lang))
                            .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.horizontal, 8)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(
                        selected
                            ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
                    )
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("settings_bar_presence_radar_\(mode.rawValue)")
                }
            }

            HoyiInlineFooterNote(
                text: strings.bi(
                    "萃取时以轻音与触觉播报首滴、热切切段与最后 3g 倒数；完整模式额外提示流速偏离与通道风险，不打断背景音乐。",
                    "Plays gentle cues for first drop, hot-switch stages, and final 3g countdown without interrupting music; Full adds flow/channeling alerts."
                )
            )
        }
    }

    private func standbyDimTimeoutBlock(currentMinutes: Int, lang: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(HoyiV011Strings.string("bar_standby_dim_timeout_title", language: lang))
                .hoyiTypography(.auxiliary, weightOverride: 550)
                .foregroundStyle(theme.ink)

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(dimFirstRowMinutes, id: \.self) { minutes in
                        dimTimeoutButton(minutes: minutes, selected: currentMinutes == minutes, lang: lang)
                    }
                }
                HStack(spacing: 6) {
                    ForEach(dimSecondRowMinutes, id: \.self) { minutes in
                        dimTimeoutButton(minutes: minutes, selected: currentMinutes == minutes, lang: lang)
                    }
                }
            }

            HoyiInlineFooterNote(
                text: strings.bi(
                    "吧台看板闲置满设定时长后自动切入纯黑 5×7 点阵护眼暗屏并降低亮度；轻点屏幕或退出即恢复原亮度。",
                    "Automatically enters pure-black 5×7 OLED dim standby after idle timeout; tapping or leaving restores original brightness."
                )
            )
        }
    }

    private func dimTimeoutButton(minutes: Int, selected: Bool, lang: AppLanguage) -> some View {
        let title = minutes == 0
            ? HoyiV011Strings.string("bar_standby_dim_off", language: lang)
            : HoyiV011Strings.format("bar_standby_dim_minutes_format", language: lang, minutes)
        return Button {
            selectionHapticTick &+= 1
            Task { await store.updateBarStandbyDimAfterMinutes(minutes) }
        } label: {
            Text(title)
                .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(
            selected
                ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings_bar_presence_dim_\(minutes)")
    }

    private func cupWakeBlock(settings: BaristaPresenceSettings, lang: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HoyiGroupedRow(
                title: HoyiV011Strings.string("bar_standby_cup_wake_title", language: lang),
                subtitle: strings.bi(
                    "在吧台看板（含暗屏）放上咖啡杯即自动退看板进入备萃，忽略磨豆机短时震动。",
                    "Placing a cup on the scale exits standby (bright or dimmed) to brew while ignoring brief vibrations."
                ),
                systemImage: "cup.and.saucer.fill"
            ) {
                Toggle("", isOn: Binding(
                    get: { settings.barStandbyCupWakeEnabled },
                    set: { enabled in
                        softImpactHapticTick &+= 1
                        Task { await store.updateBarStandbyCupWakeEnabled(enabled) }
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .accessibilityLabel(HoyiV011Strings.string("bar_standby_cup_wake_title", language: lang))
                .accessibilityIdentifier("settings_bar_presence_cup_wake_toggle")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(HoyiV011Strings.string("bar_standby_cup_wake_destination_title", language: lang))
                    .hoyiTypography(.caption, weightOverride: 550)
                    .foregroundStyle(settings.barStandbyCupWakeEnabled ? theme.ink : theme.muted)

                HStack(spacing: 8) {
                    ForEach(CupWakeDestination.allCases, id: \.self) { destination in
                        let selected = settings.barStandbyCupWakeDestination == destination
                        let title = destination == .home
                            ? HoyiV011Strings.string("bar_standby_cup_wake_dest_home", language: lang)
                            : HoyiV011Strings.string("bar_standby_cup_wake_dest_extraction", language: lang)
                        Button {
                            selectionHapticTick &+= 1
                            Task { await store.updateBarStandbyCupWakeDestination(destination) }
                        } label: {
                            Text(title)
                                .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                                .padding(.horizontal, 8)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(
                            selected
                                ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                                : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
                        )
                        .disabled(!settings.barStandbyCupWakeEnabled)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("settings_bar_presence_cup_wake_dest_\(destination.rawValue)")
                    }
                }
            }
        }
    }

    private func alertModeLabel(_ mode: PreheatReadyAlertMode, lang: AppLanguage) -> String {
        switch mode {
        case .chime:
            return HoyiV011Strings.string("preheat_alert_chime", language: lang)
        case .chimeVoice:
            return HoyiV011Strings.string("preheat_alert_chime_voice", language: lang)
        case .off:
            return HoyiV011Strings.string("preheat_alert_off", language: lang)
        }
    }

    private func alertModeIcon(_ mode: PreheatReadyAlertMode) -> String {
        switch mode {
        case .chime: return "bell.fill"
        case .chimeVoice: return "waveform.and.mic"
        case .off: return "bell.slash"
        }
    }

    private func radarModeLabel(_ mode: BrewAcousticRadarMode, lang: AppLanguage) -> String {
        switch mode {
        case .keyEvents:
            return HoyiV011Strings.string("radar_mode_key_events", language: lang)
        case .full:
            return HoyiV011Strings.string("radar_mode_full", language: lang)
        case .off:
            return HoyiV011Strings.string("radar_mode_off", language: lang)
        }
    }
}
