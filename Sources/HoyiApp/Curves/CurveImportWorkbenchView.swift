import AVFoundation
import CoreImage
import HoyiAI
import HoyiData
import HoyiPresentation
import HoyiProtocol
import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision

/// Unified import workbench supporting:
/// 1) Clipboard / manual paste (`openhoyi://curve`, Pages URL, JSON, xBloom links)
/// 2) Live camera QR scanner (`AVCaptureSession` + `Vision` `VNDetectBarcodesRequest`) with graceful simulator/permission fallback
/// 3) Photo library QR decode (`PhotosPicker` + `CGImageSource` downsampled `<= 2048px` + `VNDetectBarcodesRequest`)
/// Always previews before saving and provides explicit "Save Copy" conflict resolution.
struct CurveImportWorkbenchView: View {
    private enum ImportTab: String, CaseIterable, Identifiable {
        case paste
        case cameraQR
        case photoQR

        var id: String { rawValue }
    }

    private enum ExistingConflict: Equatable {
        case none
        case alreadyExists
        case conflictingContent
    }

    @Bindable var store: AppShellStore
    var initialInput: String?
    var onSaved: ((CurveLibraryItem) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var activeTab: ImportTab = .paste
    @State private var rawInput: String = ""
    @State private var isDecoding: Bool = false
    @State private var isSaving: Bool = false
    @State private var errorMessage: String?
    @State private var decodedShare: DecodedCurveShare?
    @State private var xBloomMeta: XBloomMappedImport?
    @State private var externalImportResult: ExternalCurveImportResult?
    @State private var acknowledgedLossyWarnings: Bool = false
    @State private var showingFileImporter: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var cameraPermissionState: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var didConsumeInitialInput: Bool = false
    @State private var consumedIncomingURL: String?
    @State private var programmaticInputPending: String?
    @State private var statusMessage: String?
    @State private var showConflictDiffSheet: Bool = false

    private var isPhotoWallpaper: Bool {
        if case .photo = store.pageBackgroundConfig.choice { return true }
        return false
    }

    private var hasCameraHardware: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return AVCaptureDevice.default(for: .video) != nil
        #endif
    }

    private var conflictingExistingCurve: CustomCurveDocument? {
        guard case .singleCurve(let doc) = decodedShare else { return nil }
        guard let existing = store.customCurves.first(where: { $0.id == doc.id }), existing != doc else {
            return nil
        }
        return existing
    }

    private var conflictingExistingSequence: CurveSequenceDocument? {
        guard case .sequence(let seq) = decodedShare, !seq.isPreset else { return nil }
        guard let existing = store.userSequences.first(where: { $0.id == seq.id }), existing != seq else {
            return nil
        }
        return existing
    }

    private var conflictState: ExistingConflict {
        guard let decodedShare else { return .none }
        switch decodedShare {
        case .singleCurve(let doc):
            guard let existing = store.customCurves.first(where: { $0.id == doc.id }) else { return .none }
            return existing == doc ? .alreadyExists : .conflictingContent
        case .sequence(let seq):
            if seq.isPreset { return .none }
            guard let existing = store.userSequences.first(where: { $0.id == seq.id }) else { return .none }
            return existing == seq ? .alreadyExists : .conflictingContent
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    tabSelector

                    switch activeTab {
                    case .paste:
                        pasteInputCard.hoyiTypeBoundary()
                    case .cameraQR:
                        cameraScannerCard.hoyiTypeBoundary()
                    case .photoQR:
                        photoPickerCard.hoyiTypeBoundary()
                    }

                    if let errorMessage {
                        alertBanner(title: strings.bi("导入失败", "Import Error"), message: errorMessage, color: theme.alarm)
                    }

                    if let statusMessage {
                        alertBanner(title: strings.bi("提示", "Notice"), message: statusMessage, color: theme.primary)
                    }

                    if let decodedShare {
                        previewCard(decodedShare).hoyiTypeBoundary()
                    }
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .hoyiReadableContentWidth(enabled: true)
            }
            .hoyiTypeBoundary()
            .background(theme.page)
            .navigationTitle(strings.bi("导入曲线 / 序列", "Import Curve / Sequence"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close")) {
                        clearConsumedIncomingIfUnchanged()
                        dismiss()
                    }
                    .hoyiTouchTarget()
                }
            }
            .onAppear {
                cameraPermissionState = AVCaptureDevice.authorizationStatus(for: .video)
                if !didConsumeInitialInput {
                    didConsumeInitialInput = true
                    if let incoming = initialInput ?? store.pendingIncomingCurveImport {
                        consumeIncomingImport(incoming, isFromStore: initialInput == nil)
                    }
                } else if let pending = store.pendingIncomingCurveImport {
                    consumeIncomingImport(pending, isFromStore: true)
                }
            }
            .onChange(of: store.pendingIncomingCurveImport) { _, next in
                guard let next else { return }
                consumeIncomingImport(next, isFromStore: true)
            }
            .onDisappear {
                clearConsumedIncomingIfUnchanged()
            }
            .onChange(of: selectedPhotoItem) { _, item in
                guard let item else { return }
                Task { await decodeQRCode(from: item) }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.json, .plainText, .data],
                allowsMultipleSelection: false
            ) { result in
                handleImportedFileResult(result)
            }
            .sheet(isPresented: $showConflictDiffSheet) {
                if let decodedShare {
                    CurveImportConflictDiffSheet(
                        share: decodedShare,
                        existingCurve: conflictingExistingCurve,
                        existingSequence: conflictingExistingSequence,
                        language: store.language,
                        photoWallpaper: isPhotoWallpaper,
                        isSaving: isSaving,
                        onSaveAsCopy: {
                            showConflictDiffSheet = false
                            Task { await saveShare(decodedShare, asCopy: true) }
                        }
                    )
                }
            }
        }
    }

    private var tabSelector: some View {
        Picker(strings.bi("导入方式", "Import Method"), selection: $activeTab) {
            ForEach(ImportTab.allCases) { tab in
                Text(tabTitle(tab)).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .frame(minHeight: 48)
        .onChange(of: activeTab) { _, next in
            errorMessage = nil
            if next == .cameraQR {
                requestCameraPermissionIfNeeded()
            }
        }
    }

    private func tabTitle(_ tab: ImportTab) -> String {
        switch tab {
        case .paste: return strings.bi("文本 / 链接", "Paste / Link")
        case .cameraQR: return strings.bi("相机扫码", "Camera QR")
        case .photoQR: return strings.bi("相册二维码", "Photo QR")
        }
    }

    private var pasteInputCard: some View {
        HoyiGroupedSection(
            footer: strings.bi(
                "支持 OpenHOYI 分享链接、xBloom 链接，以及 Decent、GaggiMate、Meticulous 曲线近似导入。",
                "Supports OpenHOYI links, xBloom links, and approximate imports from Decent, GaggiMate, and Meticulous."
            ),
            photoWallpaper: isPhotoWallpaper
        ) {
            TextField(
                strings.bi("粘贴分享文本、口令、链接或社区曲线内容", "Paste share text, URL, or community profile (.tcl/JSON)"),
                text: $rawInput,
                axis: .vertical
            )
            .lineLimit(3...6)
            .hoyiTypography(.body)
            .foregroundStyle(theme.ink)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .onSubmit {
                Task { await decodeCurrentInput() }
            }
            .onChange(of: rawInput) { _, newValue in
                if newValue == programmaticInputPending {
                    programmaticInputPending = nil
                    return
                }
                decodedShare = nil
                xBloomMeta = nil
                externalImportResult = nil
                acknowledgedLossyWarnings = false
                errorMessage = nil
                statusMessage = nil
            }
            .padding(12)
            .frame(minHeight: 72, alignment: .topLeading)
            .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)
            .accessibilityIdentifier("curve_import_text_field")

            HStack(spacing: 8) {
                Button {
                    if let clipboard = Self.firstNonBlankClipboardText() {
                        rawInput = clipboard
                        errorMessage = nil
                        statusMessage = nil
                    } else {
                        statusMessage = strings.bi("剪贴板为空或无文本内容", "Clipboard is empty or has no text")
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 14, weight: .medium))
                        Text(strings.bi("粘贴剪贴板", "Paste"))
                            .hoyiTypography(.action, weightOverride: 500)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))

                Button {
                    showingFileImporter = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.badge.plus")
                            .font(.system(size: 14, weight: .medium))
                        Text(strings.bi("导入文件", "File (.tcl/.json)"))
                            .hoyiTypography(.action, weightOverride: 500, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("curve_import_file_button")

                if !rawInput.isEmpty {
                    Button {
                        rawInput = ""
                        decodedShare = nil
                        xBloomMeta = nil
                        externalImportResult = nil
                        acknowledgedLossyWarnings = false
                        errorMessage = nil
                        statusMessage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(theme.muted)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiChrome)
                }
            }

            Button {
                Task { await decodeCurrentInput() }
            } label: {
                HStack(spacing: 8) {
                    if isDecoding {
                        ProgressView().tint(theme.onPrimary)
                    }
                    Text(isDecoding ? strings.bi("解析中…", "Decoding…") : strings.bi("解析并预览", "Decode & Preview"))
                        .hoyiTypography(.action, weightOverride: 700)
                }
                .frame(maxWidth: .infinity)
                .hoyiPrimaryTouchTarget()
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
            .disabled(rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isDecoding)
            .accessibilityIdentifier("curve_import_decode_button")
        }
    }

    private var cameraScannerCard: some View {
        HoyiGroupedSection(
            title: strings.bi("实时扫描二维码", "Live QR Scanner"),
            photoWallpaper: isPhotoWallpaper
        ) {
            if !hasCameraHardware {
                fallbackCameraBanner(
                    strings.bi(
                        "当前设备或模拟器无可用摄像头，请改用“相册二维码”或“文本 / 链接”导入。",
                        "No camera is available on this device or simulator. Use Photo QR or Paste / Link instead."
                    )
                )
            } else if cameraPermissionState == .authorized {
                QRScannerCameraView { payload in
                    Task { @MainActor in
                        guard activeTab == .cameraQR else { return }
                        setRawInputProgrammatically(payload)
                        activeTab = .paste
                        await decodeCurrentInput()
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                        .strokeBorder(theme.primary, lineWidth: 1.5)
                )

                HoyiInlineFooterNote(
                    text: strings.bi("将 OpenHOYI 配方海报二维码置于取景框内", "Align an OpenHOYI recipe QR code inside the frame")
                )
            } else if cameraPermissionState == .denied || cameraPermissionState == .restricted {
                fallbackCameraBanner(
                    strings.bi(
                        "未获得相机权限，请在系统设置中授权相机，或改用“相册二维码”导入。",
                        "Camera access is denied. Enable it in Settings or switch to Photo QR."
                    )
                )
            } else {
                Button {
                    requestCameraPermissionIfNeeded()
                } label: {
                    Text(strings.bi("授权并使用相机扫码", "Enable Camera Scanner"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
            }
        }
    }

    private func fallbackCameraBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "camera.metering.unknown")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.preheatAmber)
                Text(message)
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button {
                    activeTab = .photoQR
                } label: {
                    Text(strings.bi("从相册选择", "Photo QR"))
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))

                Button {
                    activeTab = .paste
                } label: {
                    Text(strings.bi("粘贴链接", "Paste Link"))
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            }
        }
        .padding(12)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius)
    }

    private var photoPickerCard: some View {
        HoyiGroupedSection(
            title: strings.bi("从相册图片识别二维码", "Decode QR from Photo Library"),
            footer: strings.bi(
                "仅在本机离线识别图片中的二维码，不会上传。",
                "Scans QR codes offline on this device. Images are never uploaded."
            ),
            photoWallpaper: isPhotoWallpaper
        ) {
            let decodingNow = isDecoding
            PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                PhotoPickerTriggerLabel(isDecoding: decodingNow)
            }
        }
    }

    private func previewCard(_ share: DecodedCurveShare) -> some View {
        let conflict = conflictState
        return HoyiGroupedSection(
            title: strings.bi("解析预览", "Decoded Preview"),
            photoWallpaper: isPhotoWallpaper
        ) {
            switch share {
            case .singleCurve(let doc):
                if let adv = doc.advancedProfile {
                    let stageLines = CurveLibraryFilterPolicy.stageDetailLines(
                        for: adv,
                        language: store.language,
                        includeSafetyGuard: false
                    )
                    HStack(alignment: .top, spacing: 8) {
                        Text(doc.name)
                            .hoyiTypography(.section, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        Spacer(minLength: 4)
                        Text(strings.bi("高级 · Share v3", "Advanced · Share v3"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.pressure)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule(style: .continuous).fill(theme.pressure.opacity(theme.isDark ? 0.22 : 0.12)))
                    }

                    HStack(spacing: 6) {
                        Text(CurveLibraryFilterPolicy.controlModeLabel(for: adv, language: store.language))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule(style: .continuous).fill(theme.selected))
                        if adv.requiresScale {
                            Text(HoyiV010Strings.string("curve_advanced_requires_scale", language: store.language))
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .foregroundStyle(theme.weight)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule(style: .continuous).fill(theme.weight.opacity(theme.isDark ? 0.22 : 0.12)))
                        }
                        Spacer(minLength: 0)
                    }

                    CurveStageSparklineView(profile: adv, showAxes: true, showAreaFill: true)
                        .frame(maxWidth: .infinity)
                        .frame(height: 152)
                        .padding(10)
                        .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)

                    Text(CurveLibraryFilterPolicy.rowSummary(for: adv, temperatureC: doc.temperatureC, language: store.language))
                        .hoyiTypography(.auxiliary, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .monospacedDigit()

                    HStack(spacing: 10) {
                        Text(HoyiV010Strings.format("curve_advanced_safety_water_budget", language: store.language, adv.totalSafetyWaterBudgetMl))
                            .hoyiTypography(.caption, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                        if adv.compensationHundredthsGram != 0 {
                            let comp = CurveLibraryFilterPolicy.formatGramsCompact(hundredthsGram: adv.compensationHundredthsGram)
                            Text(HoyiV010Strings.format("curve_advanced_compensation_label", language: store.language, comp))
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                        }
                        Spacer(minLength: 0)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(stageLines.enumerated()), id: \.offset) { idx, line in
                            let st = adv.stages[idx]
                            let barColor: Color = st.action.isFlow
                                ? theme.tokens.waterFlow.color
                                : (st.action.isBloom ? theme.muted : theme.pressure)
                            HStack(alignment: .top, spacing: 8) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(barColor)
                                    .frame(width: 4, height: 15)
                                    .padding(.top, 2)
                                Text(verbatim: line)
                                    .hoyiTypography(.caption, weightOverride: 500)
                                    .foregroundStyle(theme.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .monospacedDigit()
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)

                    Text(HoyiV010Strings.string("curve_advanced_app_only_hint", language: store.language))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack {
                        Text(doc.name)
                            .hoyiTypography(.section, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        Spacer()
                        Text(doc.controlMode == .flow ? strings.bi("流控", "Flow") : strings.bi("压控", "Pressure"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule(style: .continuous).fill(theme.selected))
                    }
                    CustomCurveSparklineView(document: doc, showAxes: true)
                        .frame(maxWidth: .infinity)
                        .frame(height: 130)
                        .padding(10)
                        .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
                    Text(verbatim: "\(doc.temperatureC)°C · \(doc.assignedWaterTenthsMl / 10) ml · \(doc.stages.count) \(strings.bi("段", "stages"))")
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }

            case .sequence(let seq):
                HStack {
                    Text(seq.name)
                        .hoyiTypography(.section, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Spacer()
                    Text(seq.mode == .autoPour ? strings.bi("定时分段", "Auto Pour") : strings.bi("自由组合", "Custom Group"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.selected))
                }
                SequenceTimelinePreviewView(document: seq, showAxes: true)
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                    .padding(10)
                    .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
                let runs = seq.buildRuns()
                let totalMl = runs.reduce(0) { $0 + $1.plannedWaterMl }
                Text("\(runs.count) \(strings.bi("轮", "runs")) · \(totalMl) ml")
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                if SequenceSafetyInspector.hasHighPressureChannelingRisk(seq) {
                    alertBanner(
                        title: strings.bi("含较高压力段（> 2.0 bar）", "High-Pressure Stage (> 2.0 bar)"),
                        message: strings.bi("此导入序列包含高于 2.0 bar 的压力段，请留意通道风险。", "Imported sequence includes a pressure stage above 2.0 bar."),
                        color: theme.preheatAmber
                    )
                }
            }

            if let xBloomMeta {
                xBloomMetaCard(xBloomMeta)
            }

            if let externalImportResult {
                externalLossyWarningsCard(externalImportResult)
            }

            if conflict == .conflictingContent {
                VStack(alignment: .leading, spacing: 8) {
                    alertBanner(
                        title: strings.bi("检测到 ID 冲突", "ID Conflict Detected"),
                        message: strings.bi(
                            "本地已存在同 ID 但内容不同的配方。为保护原记录，请查看差异对比或点击“另存为副本”。",
                            "A different recipe with the same ID already exists locally. Inspect the diff or save as a copy to keep the existing one."
                        ),
                        color: theme.preheatAmber
                    )

                    Button {
                        showConflictDiffSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 13, weight: .semibold))
                            Text(strings.bi("查看冲突差异对比", "View Conflict Diff"))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("curve_import_conflict_diff_button")
                }
            } else if conflict == .alreadyExists {
                alertBanner(
                    title: strings.bi("配方已存在", "Already Imported"),
                    message: strings.bi(
                        "本地已存在内容完全相同的配方，可直接返回或另存为副本。",
                        "An identical recipe is already saved locally. You may also save a separate copy."
                    ),
                    color: theme.primary
                )
            }

            let requiresLossyConfirm = externalImportResult.map { !$0.lossyWarnings.isEmpty && !acknowledgedLossyWarnings } ?? false
            HStack(spacing: 10) {
                if conflict != .conflictingContent {
                    Button {
                        Task { await saveShare(share, asCopy: false) }
                    } label: {
                        HStack(spacing: 6) {
                            if isSaving { ProgressView().tint(theme.onPrimary) }
                            Text(strings.bi("保存导入", "Save"))
                                .hoyiTypography(.action, weightOverride: 700)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                    .disabled(isSaving || requiresLossyConfirm)
                    .accessibilityIdentifier("curve_import_save_button")
                }

                Button {
                    Task { await saveShare(share, asCopy: true) }
                } label: {
                    Text(strings.bi("另存为副本", "Save Copy"))
                        .hoyiTypography(.action, weightOverride: conflict == .conflictingContent ? 700 : 500)
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(conflict == .conflictingContent
                    ? .hoyiPrimary(shape: .rounded(theme.primaryActionRadius))
                    : .hoyiSubtle(shape: .rounded(theme.primaryActionRadius)))
                .disabled(isSaving || requiresLossyConfirm)
                .accessibilityIdentifier(conflict == .conflictingContent ? "curve_import_save_button" : "curve_import_save_copy_button")
            }
        }
    }

    private func externalLossyWarningsCard(_ result: ExternalCurveImportResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(theme.preheatAmber)
                Text(strings.bi(
                    "曲线近似转换说明（\(result.sourceFormat.displayNameZh)）",
                    "Approximate Conversion Notes (\(result.sourceFormat.displayNameEn))"
                ))
                .hoyiTypography(.auxiliary, weightOverride: 700)
                .foregroundStyle(theme.ink)
            }

            HStack(spacing: 8) {
                Text(strings.bi("原始段数", "Source stages"))
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                Text(verbatim: "\(result.originalStageCount) → \(result.document.stages.count)")
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
                if let author = result.sourceAuthor, !author.isEmpty {
                    Spacer(minLength: 4)
                    Text(verbatim: author)
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }
            }

            if !result.lossyWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(result.lossyWarnings.enumerated()), id: \.offset) { _, warning in
                        Text(verbatim: "• \(warning)")
                            .hoyiTypography(.caption, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HoyiHairlineDivider()

                Toggle(isOn: $acknowledgedLossyWarnings) {
                    Text(strings.bi(
                        "已了解以上差异，确认保存",
                        "I understand these differences — Save Curve"
                    ))
                    .hoyiTypography(.caption, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .tint(theme.switchOn)
                .frame(minHeight: 48)
                .accessibilityIdentifier("curve_import_lossy_confirm_toggle")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("curve_import_lossy_warnings_card")
    }

    private func handleImportedFileResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                guard data.count <= ExternalCurveImporter.maxInputBytes else {
                    errorMessage = ExternalCurveImportError.payloadTooLarge.description
                    return
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    errorMessage = strings.bi("无法读取所选曲线文件，请检查文件格式。", "Unable to read the selected curve file.")
                    return
                }
                setRawInputProgrammatically(text)
                Task { await decodeCurrentInput() }
            } catch {
                errorMessage = error.localizedDescription
            }
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    private func xBloomMetaCard(_ meta: XBloomMappedImport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(strings.bi("xBloom 配方映射提示", "xBloom Mapping Notes"))
                .hoyiTypography(.auxiliary, weightOverride: 700)
                .foregroundStyle(theme.ink)
            Text(meta.persistedNote)
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if meta.hasPatternOrAgitation {
                HoyiInlineFooterNote(
                    text: strings.bi(
                        "提示：原配方包含画圈/震荡动作，HOYI 将以固定分水网执行。",
                        "Note: Original recipe includes pattern/agitation; HOYI runs with a fixed shower screen."
                    ),
                    warning: true
                )
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
    }

    private func alertBanner(title: String, message: String, color: Color) -> some View {
        let level: HoyiSurfaceLevel = (color == theme.alarm)
            ? .semanticAlarm
            : (color == theme.preheatAmber ? .semanticWarning : .selectedCard)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .hoyiTypography(.auxiliary, weightOverride: 700)
                .foregroundStyle(color)
            Text(message)
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(level, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
    }

    private func requestCameraPermissionIfNeeded() {
        guard hasCameraHardware else { return }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        cameraPermissionState = status
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    cameraPermissionState = granted ? .authorized : .denied
                }
            }
        }
    }

    private static func firstNonBlankClipboardText() -> String? {
        if let candidates = UIPasteboard.general.strings {
            for item in candidates {
                let cleaned = CurveShareCodec.stripInvisibleFormatChars(item)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    return item
                }
            }
        }
        if let single = UIPasteboard.general.string {
            let cleaned = CurveShareCodec.stripInvisibleFormatChars(single)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return single
            }
        }
        if let urlString = UIPasteboard.general.url?.absoluteString {
            let cleaned = CurveShareCodec.stripInvisibleFormatChars(urlString)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return urlString
            }
        }
        return nil
    }

    private func setRawInputProgrammatically(_ value: String) {
        if rawInput != value {
            programmaticInputPending = value
            rawInput = value
        }
    }

    private func consumeIncomingImport(_ incoming: String, isFromStore: Bool) {
        let trimmed = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if isFromStore && store.pendingIncomingCurveImport == incoming {
                store.clearPendingIncomingCurveImport()
            }
            return
        }
        consumedIncomingURL = incoming
        if isFromStore && store.pendingIncomingCurveImport == incoming {
            store.clearPendingIncomingCurveImport()
        }
        activeTab = .paste
        setRawInputProgrammatically(incoming)
        Task { await decodeCurrentInput() }
    }

    private func clearConsumedIncomingIfUnchanged() {
        guard let consumed = consumedIncomingURL else { return }
        if store.pendingIncomingCurveImport == consumed {
            store.clearPendingIncomingCurveImport()
        }
        consumedIncomingURL = nil
    }

    private func decodeCurrentInput() async {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        errorMessage = nil
        statusMessage = nil
        xBloomMeta = nil
        externalImportResult = nil
        acknowledgedLossyWarnings = false
        decodedShare = nil
        isDecoding = true
        defer { isDecoding = false }

        do {
            if ExternalCurveImporter.detectFormat(trimmed) != nil {
                let mapped = try store.importExternalCurveText(trimmed)
                guard rawInput.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
                externalImportResult = mapped
                decodedShare = .singleCurve(mapped.document)
                return
            }
            let route = try store.importCurveText(trimmed)
            switch route {
            case .share(let share):
                guard rawInput.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
                decodedShare = share
            case .xBloom:
                let mapped = try await store.importXBloomLink(trimmed)
                guard rawInput.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
                xBloomMeta = mapped
                decodedShare = mapped.share
            }
        } catch let error as ExternalCurveImportError {
            guard rawInput.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            errorMessage = error.description
        } catch let error as CurveShareError {
            guard rawInput.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            switch error {
            case .unsupportedVersion(let found, let maxSupported):
                errorMessage = strings.bi(
                    "此分享链接使用协议版本 v\(found)，高于当前支持上限（v\(maxSupported)），请更新 OpenHOYI 后重试。",
                    "This share link uses version v\(found), which is newer than this app supports (up to v\(maxSupported)). Update OpenHOYI and try again."
                )
            case .checksumMismatch:
                errorMessage = strings.bi(
                    "分享内容校验失败，请确认链接或二维码完整无缺失。",
                    "Share payload checksum mismatch. Check that the link or QR code is complete."
                )
            case .invalidPayload:
                errorMessage = error.description
            }
        } catch let error as XBloomImportError {
            guard rawInput.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            errorMessage = error.description
        } catch {
            guard rawInput.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func decodeQRCode(from item: PhotosPickerItem) async {
        errorMessage = nil
        statusMessage = nil
        isDecoding = true
        defer {
            isDecoding = false
            selectedPhotoItem = nil
        }

        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                errorMessage = strings.bi("无法读取所选图片数据", "Failed to load selected image data")
                return
            }
            let payload = try await Task.detached(priority: .userInitiated) {
                try Self.detectFirstQRPayload(in: data)
            }.value
            guard let payload else {
                errorMessage = strings.bi("未在图片中识别到二维码", "No QR code detected in the selected photo")
                return
            }
            setRawInputProgrammatically(payload)
            activeTab = .paste
            await decodeCurrentInput()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private nonisolated static func detectFirstQRPayload(in data: Data) throws -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw CurveShareError.invalidPayload("Unable to decode image file")
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            throw CurveShareError.invalidPayload("Unable to downsample image for QR scanning")
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        return request.results?
            .compactMap(\.payloadStringValue)
            .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }

    private func saveShare(_ share: DecodedCurveShare, asCopy: Bool) async {
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        do {
            let saved = try await store.saveImportedCurveShare(share, asCopy: asCopy)
            clearConsumedIncomingIfUnchanged()
            onSaved?(saved)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Conflict Diff Modal (Traditional, Schema 4 Advanced 1–20 Stages, & Sequence)

private struct CurveImportConflictDiffSheet: View {
    let share: DecodedCurveShare
    let existingCurve: CustomCurveDocument?
    let existingSequence: CurveSequenceDocument?
    let language: AppLanguage
    let photoWallpaper: Bool
    let isSaving: Bool
    let onSaveAsCopy: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch share {
                    case .singleCurve(let incoming):
                        if let existing = existingCurve {
                            curveComparisonContent(existing: existing, incoming: incoming)
                        }
                    case .sequence(let incoming):
                        if let existing = existingSequence {
                            sequenceComparisonContent(existing: existing, incoming: incoming)
                        }
                    }

                    Button(action: onSaveAsCopy) {
                        HStack(spacing: 8) {
                            if isSaving { ProgressView().tint(theme.onPrimary) }
                            Text(strings.bi("另存为副本（保留本地原配方）", "Save as Copy (Keep Existing)"))
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                    .disabled(isSaving)
                    .accessibilityIdentifier("curve_import_conflict_save_copy_button")
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .hoyiReadableContentWidth(enabled: true)
            }
            .hoyiTypeBoundary()
            .background(theme.page)
            .navigationTitle(strings.bi("导入冲突对比", "Import Conflict Diff"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close")) { dismiss() }
                        .hoyiTouchTarget()
                }
            }
        }
        .hoyiTypeBoundary()
    }

    @ViewBuilder
    private func curveComparisonContent(
        existing: CustomCurveDocument,
        incoming: CustomCurveDocument
    ) -> some View {
        let diffs = AiCurveRecipeChanges.from(
            before: existing,
            after: incoming,
            localeIsZh: language == .chinese
        )

        HoyiGroupedSection(
            title: strings.bi("本地已有曲线", "Existing Local Curve"),
            photoWallpaper: photoWallpaper
        ) {
            Text(existing.name)
                .hoyiTypography(.action, weightOverride: 700)
                .foregroundStyle(theme.ink)
            CustomCurveSparklineView(document: existing, showAxes: true, showAreaFill: true)
                .frame(maxWidth: .infinity)
                .frame(height: 124)
                .padding(8)
                .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
            Text(CurveLibraryFilterPolicy.rowSummary(for: existing, language: language))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .monospacedDigit()
        }
        .hoyiTypeBoundary()

        HoyiGroupedSection(
            title: strings.bi("待导入曲线", "Incoming Curve"),
            photoWallpaper: photoWallpaper
        ) {
            Text(incoming.name)
                .hoyiTypography(.action, weightOverride: 700)
                .foregroundStyle(theme.ink)
            CustomCurveSparklineView(document: incoming, showAxes: true, showAreaFill: true)
                .frame(maxWidth: .infinity)
                .frame(height: 124)
                .padding(8)
                .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
            Text(CurveLibraryFilterPolicy.rowSummary(for: incoming, language: language))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .monospacedDigit()
        }
        .hoyiTypeBoundary()

        HoyiGroupedSection(
            title: strings.bi("逐项差异明细（\(diffs.count) 项）", "Detailed Differences (\(diffs.count))"),
            photoWallpaper: photoWallpaper
        ) {
            if diffs.isEmpty {
                Text(strings.bi("仅内部标识或元数据存在细微差异。", "Only metadata or identifiers differ."))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
            } else {
                ForEach(Array(diffs.enumerated()), id: \.offset) { idx, diff in
                    if idx > 0 { HoyiHairlineDivider() }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(diff.label)
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.muted)
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(diff.before)
                                .hoyiTypography(.caption)
                                .foregroundStyle(theme.muted)
                                .strikethrough(true, color: theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("→")
                                .hoyiTypography(.caption, weightOverride: 700)
                                .foregroundStyle(theme.pressure)
                            Text(diff.after)
                                .hoyiTypography(.caption, weightOverride: 550)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .hoyiTypeBoundary()
    }

    @ViewBuilder
    private func sequenceComparisonContent(
        existing: CurveSequenceDocument,
        incoming: CurveSequenceDocument
    ) -> some View {
        let existingRuns = existing.buildRuns()
        let incomingRuns = incoming.buildRuns()
        HoyiGroupedSection(
            title: strings.bi("编排序列对比", "Sequence Comparison"),
            photoWallpaper: photoWallpaper
        ) {
            VStack(alignment: .leading, spacing: 8) {
                Text(strings.bi("本地：\(existing.name)（\(existingRuns.count) 轮 · \(existingRuns.reduce(0) { $0 + $1.plannedWaterMl }) mL）", "Local: \(existing.name) (\(existingRuns.count) runs · \(existingRuns.reduce(0) { $0 + $1.plannedWaterMl }) mL)"))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                SequenceTimelinePreviewView(document: existing, showAxes: true)
                    .frame(maxWidth: .infinity)
                    .frame(height: 96)
                    .padding(8)
                    .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)

                HoyiHairlineDivider()

                Text(strings.bi("待导入：\(incoming.name)（\(incomingRuns.count) 轮 · \(incomingRuns.reduce(0) { $0 + $1.plannedWaterMl }) mL）", "Incoming: \(incoming.name) (\(incomingRuns.count) runs · \(incomingRuns.reduce(0) { $0 + $1.plannedWaterMl }) mL)"))
                    .hoyiTypography(.caption, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                SequenceTimelinePreviewView(document: incoming, showAxes: true)
                    .frame(maxWidth: .infinity)
                    .frame(height: 96)
                    .padding(8)
                    .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
            }
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - Live AVCaptureSession + Vision QR Scanner

private struct PhotoPickerTriggerLabel: View {
    let isDecoding: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(spacing: 8) {
            if isDecoding {
                ProgressView().tint(theme.onPrimary)
            } else {
                Image(systemName: "photo.badge.plus")
            }
            Text(strings.bi("选择包含二维码的图片", "Choose Image with QR Code"))
                .hoyiTypography(.action, weightOverride: 700)
        }
        .foregroundStyle(theme.onPrimary)
        .frame(maxWidth: .infinity)
        .hoyiPrimaryTouchTarget()
        .background(
            RoundedRectangle(cornerRadius: theme.primaryActionRadius, style: .continuous)
                .fill(theme.primary)
        )
    }
}

private struct QRScannerCameraView: UIViewRepresentable {
    let onDetected: @Sendable (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDetected: onDetected)
    }

    func makeUIView(context: Context) -> ScannerPreviewContainer {
        let view = ScannerPreviewContainer()
        context.coordinator.start(in: view)
        return view
    }

    func updateUIView(_ uiView: ScannerPreviewContainer, context: Context) {
        uiView.previewLayer.frame = uiView.bounds
        uiView.updateVideoOrientation()
    }

    static func dismantleUIView(_ uiView: ScannerPreviewContainer, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class ScannerPreviewContainer: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer {
            // Safe because layerClass is explicitly AVCaptureVideoPreviewLayer.
            layer as! AVCaptureVideoPreviewLayer
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            previewLayer.frame = bounds
            updateVideoOrientation()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateVideoOrientation()
        }

        func updateVideoOrientation() {
            guard let connection = previewLayer.connection,
                  let orientation = window?.windowScene?.interfaceOrientation else {
                return
            }
            let angle: CGFloat
            switch orientation {
            case .landscapeRight:
                angle = 0
            case .portrait:
                angle = 90
            case .landscapeLeft:
                angle = 180
            case .portraitUpsideDown:
                angle = 270
            default:
                return
            }
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
    }

    final class Coordinator: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
        private let onDetected: @Sendable (String) -> Void
        private let sessionQueue = DispatchQueue(label: "io.openhoyi.qrscanner.session")
        private let captureSession = AVCaptureSession()
        private var configured = false
        private var stopped = false
        private var lastPayload: String?
        private let payloadLock = NSLock()
        private let observerLock = NSLock()
        private var startRunningObserver: (any NSObjectProtocol)?
        @MainActor private weak var previewContainer: ScannerPreviewContainer?

        init(onDetected: @escaping @Sendable (String) -> Void) {
            self.onDetected = onDetected
        }

        deinit {
            removeStartRunningObserver()
        }

        @MainActor
        func start(in container: ScannerPreviewContainer) {
            previewContainer = container
            container.previewLayer.session = captureSession
            container.previewLayer.videoGravity = .resizeAspectFill
            container.updateVideoOrientation()
            installStartRunningObserver()
            sessionQueue.async { [weak self] in
                self?.configureAndStart()
            }
        }

        @MainActor
        func stop() {
            previewContainer = nil
            removeStartRunningObserver()
            sessionQueue.async { [weak self] in
                guard let self else { return }
                self.stopped = true
                if self.captureSession.isRunning {
                    self.captureSession.stopRunning()
                }
            }
        }

        private func installStartRunningObserver() {
            removeStartRunningObserver()
            let observer = NotificationCenter.default.addObserver(
                forName: .AVCaptureSessionDidStartRunning,
                object: captureSession,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.previewContainer?.updateVideoOrientation()
                }
            }
            observerLock.lock()
            startRunningObserver = observer
            observerLock.unlock()
        }

        private func removeStartRunningObserver() {
            observerLock.lock()
            let observer = startRunningObserver
            startRunningObserver = nil
            observerLock.unlock()
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        private func notifyOrientationRefreshOnMainActor() {
            Task { @MainActor [weak self] in
                self?.previewContainer?.updateVideoOrientation()
            }
        }

        private func configureAndStart() {
            guard !stopped else { return }
            if !configured {
                configured = true
                captureSession.beginConfiguration()
                captureSession.sessionPreset = .high
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      captureSession.canAddInput(input) else {
                    captureSession.commitConfiguration()
                    return
                }
                captureSession.addInput(input)

                let output = AVCaptureVideoDataOutput()
                output.alwaysDiscardsLateVideoFrames = true
                output.setSampleBufferDelegate(self, queue: sessionQueue)
                guard captureSession.canAddOutput(output) else {
                    captureSession.commitConfiguration()
                    return
                }
                captureSession.addOutput(output)
                captureSession.commitConfiguration()
                notifyOrientationRefreshOnMainActor()
            }
            if !captureSession.isRunning && !stopped {
                captureSession.startRunning()
                notifyOrientationRefreshOnMainActor()
            }
        }

        func captureOutput(
            _ output: AVCaptureOutput,
            didOutput sampleBuffer: CMSampleBuffer,
            from connection: AVCaptureConnection
        ) {
            guard !stopped, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            do {
                try handler.perform([request])
                guard let value = request.results?
                    .compactMap(\.payloadStringValue)
                    .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    return
                }
                payloadLock.lock()
                let isDuplicate = (lastPayload == value)
                if !isDuplicate { lastPayload = value }
                payloadLock.unlock()
                if !isDuplicate {
                    stopped = true
                    captureSession.stopRunning()
                    onDetected(value)
                }
            } catch {
                // Ignore transient single-frame Vision errors during live scanning.
            }
        }
    }
}
