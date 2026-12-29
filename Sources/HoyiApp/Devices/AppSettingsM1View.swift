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
    let theme: HoyiTheme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "photo")
                .font(.system(size: 14, weight: .medium))
            Text(title)
                .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(selected ? theme.onPrimary : theme.ink)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        .background(
            RoundedRectangle(cornerRadius: theme.controlRadius)
                .fill(selected ? theme.primary : theme.page)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.controlRadius)
                .stroke(selected ? theme.primary : theme.border, lineWidth: 1)
        )
    }
}

private struct StagedRestorePayload: Identifiable {
    let id = UUID()
    let archiveURL: URL
    let manifest: AppBackupManifest
}

/// M1 + M2 App Settings:
/// - Appearance (dark/light, Studio/Classic, 4 palettes).
/// - Wallpaper mode (Solid / Mist / Slate / Photo), `68..90%` readability mask slider & preview.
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
    @State private var showFolderPicker: Bool = false
    @State private var folderPickerExpectedMode: AppRuntimeMode?
    @State private var folderPickerExpectedGeneration: UInt64?
    @State private var folderPickerError: String?
    @State private var modeGeneration: UInt64 = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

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
        store.isNavigationLocked || store.isUnknownOutcomeActive || store.isShotActiveOrUnsettled
    }

    private var isBackupBusy: Bool {
        store.isBackupOperationInFlight || backupCoordinator.isRunningBackup
    }

    private var backupSummaryReloadKey: String {
        "\(store.runtimeMode.rawValue)|\(store.sandbox.rootDirectory.path)|\(store.lastBackupManifest?.createdAtMs ?? 0)|\(store.pageBackgroundConfig.key)"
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
                            wallpaperCard
                            fontSizeCard
                        }
                        .frame(maxWidth: .infinity)

                        VStack(spacing: 16) {
                            languageCard
                            brewFeedbackCard
                            backupCard
                            navigationVisibilityCard
                            idleTimerCard
                            diagnosticsCard
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    sandboxCard
                    appearanceCard
                    wallpaperCard
                    fontSizeCard
                    languageCard
                    brewFeedbackCard
                    backupCard
                    navigationVisibilityCard
                    idleTimerCard
                    diagnosticsCard
                }
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        }
        // Keep transparent when a non-solid backdrop is active so the unified window wallpaper shines behind cards.
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .task {
            await store.refreshDiagnosticsStorage()
        }
        .task(id: backupSummaryReloadKey) {
            await refreshBackupSummary()
        }
        .onChange(of: store.runtimeMode) { _, _ in
            modeGeneration &+= 1
            showFolderPicker = false
            folderPickerExpectedMode = nil
            folderPickerExpectedGeneration = nil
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
        .fileExporter(
            isPresented: $showExportPicker,
            document: exportDocument,
            contentType: .zip,
            defaultFilename: exportDefaultFilename
        ) { result in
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
        .fileImporter(
            isPresented: $showRestoreImporter,
            allowedContentTypes: [.zip],
            allowsMultipleSelection: false
        ) { result in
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
                Task {
                    await inspectSelectedRestoreArchive(
                        url,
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
        .sheet(item: $pendingRestorePayload, onDismiss: {
            clearPendingRestore()
        }) { payload in
            restoreConfirmationSheet(payload: payload)
        }
        .sheet(isPresented: $showFolderPicker, onDismiss: {
            folderPickerExpectedMode = nil
            folderPickerExpectedGeneration = nil
        }) {
            BackupFolderPickerSheet(
                onPick: { url in
                    let expectedMode = folderPickerExpectedMode
                    let expectedGeneration = folderPickerExpectedGeneration
                    folderPickerExpectedMode = nil
                    folderPickerExpectedGeneration = nil
                    showFolderPicker = false
                    guard let expectedMode,
                          let expectedGeneration,
                          store.runtimeMode == expectedMode,
                          modeGeneration == expectedGeneration else {
                        return
                    }
                    do {
                        let label = try backupCoordinator.selectFolder(url: url)
                        folderPickerError = nil
                        backupNotice = strings.format("backup_auto_folder_selected", label)
                    } catch {
                        folderPickerError = strings("backup_auto_folder_denied")
                    }
                },
                onCancel: {
                    folderPickerExpectedMode = nil
                    folderPickerExpectedGeneration = nil
                    showFolderPicker = false
                }
            )
        }
    }

    // MARK: - Existing M1 Cards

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

    // MARK: - M2 Wallpaper Card

    private var wallpaperCard: some View {
        let currentChoice = store.pageBackgroundConfig.choice
        return sectionCard(title: strings("background_title")) {
            Text(strings("background_hint"))
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)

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
                let activeTheme = theme
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    WallpaperPhotoPickerLabel(
                        title: photoTitle,
                        selected: photoSelected,
                        theme: activeTheme
                    )
                }
                .disabled(isImportingWallpaper)
                .accessibilityIdentifier("settings_wallpaper_mode_photo")
            }

            // Readability mask preview swatch
            wallpaperPreviewSwatch

            // Mask slider (`68%...90%`, backed by `strength` `10...32%`)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(strings.format("background_mask", effectiveMaskLevel))
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                    Spacer()
                    Text("\(effectiveMaskLevel)%")
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(theme.selected))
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
                .disabled(!store.pageBackgroundConfig.isBackdropActive)
                .frame(minHeight: 48)
                .accessibilityIdentifier("settings_wallpaper_mask_slider")
            }

            if store.pageBackgroundConfig.isPhoto || store.pageBackgroundConfig.isBackdropActive {
                Button {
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
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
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

    private var wallpaperPreviewSwatch: some View {
        let previewConfig = PageBackgroundConfig(
            choice: store.pageBackgroundConfig.choice,
            strength: effectiveStrength
        )
        return ZStack {
            theme.page
            switch previewConfig.choice {
            case .solid:
                EmptyView()
            case .mist, .slate:
                if let pair = PageBackgroundConfig.gradient(for: previewConfig.choice, dark: theme.isDark) {
                    LinearGradient(
                        colors: [pair.start.color, pair.end.color],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .opacity(previewConfig.effectiveOpacity)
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
                }
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings("background_preview"))
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Text(strings("background_preview_detail"))
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
            .padding(10)
        }
        .frame(height: 76)
        .clipShape(RoundedRectangle(cornerRadius: theme.controlRadius))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
    }

    private func wallpaperModeButton(
        title: String,
        selected: Bool,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500)
                .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                .background(
                    RoundedRectangle(cornerRadius: theme.controlRadius)
                        .fill(selected ? theme.primary : theme.page)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: theme.controlRadius)
                        .stroke(selected ? theme.primary : theme.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private func applyWallpaperChoice(_ choice: PageBackgroundChoice) {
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

    // MARK: - M2 Brew Feedback Audio Card

    private var brewFeedbackCard: some View {
        sectionCard(title: strings("feedback_enabled")) {
            Toggle(isOn: Binding(
                get: { store.brewFeedbackEnabled },
                set: { enabled in
                    Task { await store.setBrewFeedbackEnabled(enabled) }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings("feedback_enabled"))
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                    Text(strings("feedback_enabled_description"))
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
                }
            }
            .hoyiTouchTarget()
            .accessibilityIdentifier("settings_brew_feedback_toggle")

            HStack(spacing: 8) {
                Button {
                    audioPlayer.previewBravo()
                } label: {
                    Label(strings("feedback_preview"), systemImage: "speaker.wave.2")
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.onPrimary)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings_brew_feedback_preview_button")

                Button {
                    audioPlayer.stop()
                } label: {
                    Text(strings("feedback_stop_preview"))
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings_brew_feedback_stop_button")
            }

            Text("\(strings("feedback_preview_description")) \(strings("feedback_note"))")
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)
        }
    }

    // MARK: - M2 Manual & External 5-Copy Auto-Backup Card

    private var backupCard: some View {
        sectionCard(title: strings("backup_card_title")) {
            // Persistent PERMISSION_LOST banner (never a transient Toast!).
            if backupCoordinator.isPermissionLost {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(theme.alarm)
                            .font(.system(size: 16, weight: .semibold))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(strings("backup_auto_folder_permission_lost"))
                                .hoyiTypography(.auxiliary, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                            if let err = backupCoordinator.scheduleState.lastAutoError, !err.isEmpty {
                                Text(err)
                                    .hoyiTypography(.navBottomLabel)
                                    .foregroundStyle(theme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    Button {
                        openFolderPicker()
                    } label: {
                        Text(strings("backup_auto_folder_change"))
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.onPrimary)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.alarm))
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.warningSurface))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.alarm, lineWidth: 1.5))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settings_backup_permission_lost_banner")
            }

            Text(strings("backup_card_scope"))
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)

            if store.runtimeMode == .mock {
                Text(strings.bi(
                    "当前处于 Mock 沙盒：备份与目录授权仅作用于 mock-sandbox/，与真实数据隔离。",
                    "Mock sandbox active: backups and folder bookmarks stay isolated to mock-sandbox/."
                ))
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.preheatAmber)
            }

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
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.ink)
            }

            if let lastManualAt = backupCoordinator.scheduleState.lastManualBackupAtMs {
                Text(strings.format("backup_last_time", formatBackupTimestamp(lastManualAt)))
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.muted)
            } else {
                Text(strings("backup_last_time_never"))
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.muted)
            }

            let exportDisabled = isPreparingExport || isBackupBusy || store.appBackupEngine == nil
            let restoreDisabled = isDeviceBusyForRestore || isInspectingRestore || isBackupBusy || store.appBackupEngine == nil
            HStack(spacing: 8) {
                Button {
                    Task { await prepareManualBackupExport() }
                } label: {
                    Text(isPreparingExport || store.isBackupOperationInFlight ? strings("backup_exporting") : strings("backup_export_action"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(exportDisabled ? theme.onDisabled : theme.onPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(exportDisabled ? theme.disabled : theme.primary))
                }
                .buttonStyle(.plain)
                .disabled(exportDisabled)
                .accessibilityIdentifier("settings_backup_export_button")

                Button {
                    openRestoreImporter()
                } label: {
                    Text(isInspectingRestore ? strings("backup_inspecting") : strings("backup_restore_action"))
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(restoreDisabled ? theme.onDisabled : theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(restoreDisabled ? theme.disabled : theme.page))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(restoreDisabled)
                .accessibilityIdentifier("settings_backup_restore_button")
            }

            if isDeviceBusyForRestore {
                inlineNoticeBanner(text: strings("backup_restore_blocked_busy"), warning: true)
            }

            if let lastExportedBackupURL {
                ShareLink(item: lastExportedBackupURL) {
                    Label(lastExportedBackupURL.lastPathComponent, systemImage: "square.and.arrow.up")
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.selected))
                }
                .accessibilityIdentifier("settings_backup_share_link")
            }

            Divider()
                .background(theme.border)
                .padding(.vertical, 2)

            // External 5-copy Auto-Backup section
            Text(strings("backup_auto_title"))
                .hoyiTypography(.auxiliary, weightOverride: 700)
                .foregroundStyle(theme.ink)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings("backup_auto_folder_label"))
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
                    Text(backupCoordinator.folderDisplayName ?? strings("backup_auto_folder_unset"))
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
            }

            HStack(spacing: 8) {
                Button {
                    openFolderPicker()
                } label: {
                    Text(backupCoordinator.folderDisplayName == nil ? strings("backup_auto_folder_choose") : strings("backup_auto_folder_change"))
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings_backup_select_folder_button")

                if backupCoordinator.folderDisplayName != nil || backupCoordinator.isPermissionLost {
                    Button {
                        backupCoordinator.clearFolder()
                        folderPickerError = nil
                    } label: {
                        Text(strings.bi("清除目录", "Clear"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings_backup_clear_folder_button")
                }
            }

            Toggle(strings("backup_auto_title"), isOn: Binding(
                get: { backupCoordinator.scheduleState.autoEnabled },
                set: { enabled in backupCoordinator.updateAutoEnabled(enabled) }
            ))
            .disabled(!backupCoordinator.hasAuthorizedFolder)
            .hoyiTouchTarget()
            .accessibilityIdentifier("settings_backup_auto_toggle")

            Picker(strings("backup_auto_interval_label"), selection: Binding(
                get: { backupCoordinator.scheduleState.interval },
                set: { interval in backupCoordinator.updateInterval(interval) }
            )) {
                Text(strings("backup_auto_interval_daily")).tag(AppBackupInterval.daily)
                Text(strings("backup_auto_interval_every_3_days")).tag(AppBackupInterval.every3Days)
                Text(strings("backup_auto_interval_weekly")).tag(AppBackupInterval.weekly)
            }
            .pickerStyle(.segmented)
            .disabled(!backupCoordinator.hasAuthorizedFolder)

            Text(strings.format("backup_auto_retention_hint", AppBackupSpec.autoBackupRetention))
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)

            let runAutoDisabled = !backupCoordinator.hasAuthorizedFolder || isDeviceBusyForRestore || isBackupBusy || store.appBackupEngine == nil
            Button {
                Task { await runAutoBackupNow() }
            } label: {
                Text(backupCoordinator.isRunningBackup ? strings("backup_auto_running") : strings("backup_auto_run_now"))
                    .hoyiTypography(.action, weightOverride: 500)
                    .foregroundStyle(runAutoDisabled ? theme.onDisabled : theme.ink)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(
                        RoundedRectangle(cornerRadius: theme.controlRadius)
                            .fill(runAutoDisabled ? theme.disabled : theme.selected)
                    )
            }
            .buttonStyle(.plain)
            .disabled(runAutoDisabled)
            .accessibilityIdentifier("settings_backup_run_auto_now_button")

            autoBackupStatusText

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
                Text(backupNotice)
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.muted)
            }
        }
    }

    @ViewBuilder
    private var autoBackupStatusText: some View {
        let state = backupCoordinator.scheduleState
        if state.lastAutoOutcome == .success, let ts = state.lastAutoBackupAtMs {
            Text(strings.format("backup_auto_status_success", formatBackupTimestamp(ts)))
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.success)
        } else if state.lastAutoOutcome == .failed, let err = state.lastAutoError {
            Text(strings.format("backup_auto_status_failed", err))
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.preheatAmber)
        } else if state.lastAutoOutcome != .permissionLost {
            Text(strings("backup_auto_status_pending"))
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)
        }
    }

    private func restoreConfirmationSheet(payload: StagedRestorePayload) -> some View {
        let manifest = payload.manifest
        let wallpaperText = strings(manifest.summary.hasCustomWallpaper ? "backup_restore_confirm_wallpaper_yes" : "backup_restore_confirm_wallpaper_no")
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(strings("backup_restore_confirm_title"))
                        .hoyiTypography(.title)
                        .foregroundStyle(theme.ink)

                    Text(
                        strings.bi(
                            "备份时间：\(formatBackupTimestamp(manifest.createdAtMs))\n来源版本：\(manifest.appInfo.versionName) (\(manifest.appInfo.buildType))\n\n备份内容：\n• 自建曲线：\(manifest.summary.customCurves) 条（序列 \(manifest.summary.curveSequences) 条）\n• 咖啡豆批次：\(manifest.summary.beans) 条\n• 冲煮记录：\(manifest.summary.shots) 条（采样曲线 \(manifest.summary.shotSamples) 条）\n• 自定义壁纸：\(wallpaperText)\n• 应用设置：\(manifest.summary.preferenceGroups) 组\n\n恢复将覆盖当前沙盒的上述数据并立即重新加载；蓝牙配对、AI 密钥与设备安全记录保持不变。",
                            "Backup time: \(formatBackupTimestamp(manifest.createdAtMs))\nSource version: \(manifest.appInfo.versionName) (\(manifest.appInfo.buildType))\n\nContents:\n• Custom curves: \(manifest.summary.customCurves) (\(manifest.summary.curveSequences) sequences)\n• Bean batches: \(manifest.summary.beans)\n• Brew records: \(manifest.summary.shots) (\(manifest.summary.shotSamples) curve samples)\n• Custom wallpaper: \(wallpaperText)\n• App settings: \(manifest.summary.preferenceGroups) groups\n\nRestoring replaces these items in the current sandbox and reloads them immediately. Bluetooth pairings, AI keys, and device safety records remain unchanged."
                        )
                    )
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)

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
                                .hoyiTypography(.action, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        Button {
                            Task { await performConfirmedRestore(payload: payload) }
                        } label: {
                            Text(store.isBackupOperationInFlight ? strings("backup_restoring") : strings("backup_restore_confirm_action"))
                                .hoyiTypography(.action, weightOverride: 700)
                                .foregroundStyle(confirmDisabled ? theme.onDisabled : theme.onPrimary)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(confirmDisabled ? theme.disabled : theme.alarm))
                        }
                        .buttonStyle(.plain)
                        .disabled(confirmDisabled)
                        .accessibilityIdentifier("settings_backup_restore_confirm_button")
                    }
                }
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

    private func openFolderPicker() {
        folderPickerExpectedMode = store.runtimeMode
        folderPickerExpectedGeneration = modeGeneration
        showFolderPicker = true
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
            let accessing = pickedURL.startAccessingSecurityScopedResource()
            defer {
                if accessing { pickedURL.stopAccessingSecurityScopedResource() }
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

    // MARK: - Remaining M1 Cards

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

    // MARK: - Helpers

    private func inlineNoticeBanner(text: String, warning: Bool) -> some View {
        Text(text)
            .hoyiTypography(.navBottomLabel)
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(warning ? theme.warningSurface : theme.page))
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(warning ? theme.warningBorder : theme.border, lineWidth: 1))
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

private extension PageBackgroundChoice {
    var isPhotoChoice: Bool {
        if case .photo = self { return true }
        return false
    }
}
