import AVFoundation
import CoreImage
import HoyiData
import HoyiPresentation
import HoyiProtocol
import ImageIO
import PhotosUI
import SwiftUI
import UIKit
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
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var cameraPermissionState: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var didConsumeInitialInput: Bool = false
    @State private var consumedIncomingURL: String?
    @State private var programmaticInputPending: String?
    @State private var statusMessage: String?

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
                        pasteInputCard
                    case .cameraQR:
                        cameraScannerCard
                    case .photoQR:
                        photoPickerCard
                    }

                    if let errorMessage {
                        alertBanner(title: strings.bi("导入失败", "Import Error"), message: errorMessage, color: theme.alarm)
                    }

                    if let statusMessage {
                        alertBanner(title: strings.bi("提示", "Notice"), message: statusMessage, color: theme.primary)
                    }

                    if let decodedShare {
                        previewCard(decodedShare)
                    }
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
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
        }
    }

    private var tabSelector: some View {
        HStack(spacing: 8) {
            ForEach(ImportTab.allCases) { tab in
                let selected = activeTab == tab
                Button {
                    activeTab = tab
                    errorMessage = nil
                    if tab == .cameraQR {
                        requestCameraPermissionIfNeeded()
                    }
                } label: {
                    Text(tabTitle(tab))
                        .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500)
                        .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(selected ? theme.primary : theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(selected ? theme.primary : theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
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
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.bi(
                    "支持 openhoyi://curve、Pages 分享链接、JSON 或 xBloom 官方链接",
                    "Supports openhoyi://curve, Pages links, JSON, or official xBloom URLs"
                ))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)

                TextField(
                    strings.bi("粘贴分享文本、口令或链接", "Paste share text, code, or URL"),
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
                    errorMessage = nil
                    statusMessage = nil
                }
                .padding(12)
                .frame(minHeight: 72, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                .accessibilityIdentifier("curve_import_text_field")

                HStack(spacing: 8) {
                    Button {
                        if let clipboard = UIPasteboard.general.string {
                            rawInput = clipboard
                            errorMessage = nil
                        } else {
                            statusMessage = strings.bi("剪贴板为空或无文本内容", "Clipboard is empty or has no text")
                        }
                    } label: {
                        Label(strings.bi("粘贴剪贴板", "Paste"), systemImage: "doc.on.clipboard")
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    if !rawInput.isEmpty {
                        Button {
                            rawInput = ""
                            decodedShare = nil
                            xBloomMeta = nil
                            errorMessage = nil
                            statusMessage = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(theme.muted)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(.plain)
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
                    .foregroundStyle(!rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isDecoding ? theme.onPrimary : theme.onDisabled)
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                    .background(
                        RoundedRectangle(cornerRadius: theme.controlRadius)
                            .fill(!rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isDecoding ? theme.primary : theme.disabled)
                    )
                }
                .buttonStyle(.plain)
                .disabled(rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isDecoding)
                .accessibilityIdentifier("curve_import_decode_button")
            }
        }
    }

    private var cameraScannerCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                Text(strings.bi("实时扫描二维码", "Live QR Scanner"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)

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
                    .clipShape(RoundedRectangle(cornerRadius: theme.controlRadius))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.primary, lineWidth: 1.5))

                    Text(strings.bi("将 OpenHOYI 配方海报二维码置于取景框内", "Align an OpenHOYI recipe QR code inside the frame"))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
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
                            .foregroundStyle(theme.onPrimary)
                            .frame(maxWidth: .infinity)
                            .hoyiPrimaryTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func fallbackCameraBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "camera.metering.unknown")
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
                        .foregroundStyle(theme.onPrimary)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
                }
                .buttonStyle(.plain)

                Button {
                    activeTab = .paste
                } label: {
                    Text(strings.bi("粘贴链接", "Paste Link"))
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.warningSurface))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
    }

    private var photoPickerCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                Text(strings.bi("从相册图片识别二维码", "Decode QR from Photo Library"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Text(strings.bi(
                    "图片将在本地按 ≤ 2048px 降采样并用 Vision 离线识别，不会上传至服务器。",
                    "Selected images are downsampled locally to <= 2048px and scanned offline with Vision."
                ))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)

                let decodingNow = isDecoding
                PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                    PhotoPickerTriggerLabel(isDecoding: decodingNow)
                }
            }
        }
    }

    private func previewCard(_ share: DecodedCurveShare) -> some View {
        let conflict = conflictState
        return cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                switch share {
                case .singleCurve(let doc):
                    HStack {
                        Text(doc.name)
                            .hoyiTypography(.section, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        Spacer()
                        Text(doc.controlMode.rawValue.uppercased())
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(theme.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(theme.selected))
                    }
                    CustomCurveSparklineView(document: doc, showAxes: true)
                        .frame(maxWidth: .infinity)
                        .frame(height: 120)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                    Text("\(doc.temperatureC)°C · \(doc.assignedWaterTenthsMl / 10) ml · \(doc.stages.count) \(strings.bi("段", "stages"))")
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)

                case .sequence(let seq):
                    HStack {
                        Text(seq.name)
                            .hoyiTypography(.section, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        Spacer()
                        Text(seq.mode.rawValue.uppercased())
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(theme.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(theme.selected))
                    }
                    SequenceTimelinePreviewView(document: seq, showAxes: true)
                        .frame(maxWidth: .infinity)
                        .frame(height: 110)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                    let runs = seq.buildRuns()
                    let totalMl = runs.reduce(0) { $0 + $1.plannedWaterMl }
                    Text("\(runs.count) \(strings.bi("轮", "runs")) · \(totalMl) ml")
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                    if SequenceSafetyInspector.hasHighPressureChannelingRisk(seq) {
                        alertBanner(
                            title: strings.bi("高压通道效应警告 (> 2.0 bar)", "High-Pressure Warning (> 2.0 bar)"),
                            message: strings.bi("此导入序列包含高于 2.0 bar 的压力段，请谨慎使用。", "Imported sequence contains non-flow stages above 2.0 bar."),
                            color: theme.preheatAmber
                        )
                    }
                }

                if let xBloomMeta {
                    xBloomMetaCard(xBloomMeta)
                }

                if conflict == .conflictingContent {
                    alertBanner(
                        title: strings.bi("检测到 ID 冲突", "ID Conflict Detected"),
                        message: strings.bi(
                            "本地已存在同 ID 但内容不同的配方。为保护原记录，请点击“另存为副本”。",
                            "A different recipe with the same ID already exists locally. Save as a copy to avoid overwriting it."
                        ),
                        color: theme.preheatAmber
                    )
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
                            .foregroundStyle(theme.onPrimary)
                            .frame(maxWidth: .infinity)
                            .hoyiPrimaryTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaving)
                        .accessibilityIdentifier("curve_import_save_button")
                    }

                    Button {
                        Task { await saveShare(share, asCopy: true) }
                    } label: {
                        Text(strings.bi("另存为副本", "Save Copy"))
                            .hoyiTypography(.action, weightOverride: conflict == .conflictingContent ? 700 : 500)
                            .foregroundStyle(conflict == .conflictingContent ? theme.onPrimary : theme.ink)
                            .frame(maxWidth: .infinity)
                            .hoyiPrimaryTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(conflict == .conflictingContent ? theme.primary : theme.page))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(conflict == .conflictingContent ? theme.primary : theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(isSaving)
                    .accessibilityIdentifier(conflict == .conflictingContent ? "curve_import_save_button" : "curve_import_save_copy_button")
                }
            }
        }
    }

    private func xBloomMetaCard(_ meta: XBloomMappedImport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(strings.bi("xBloom 配方映射提示", "xBloom Mapping Notes"))
                .hoyiTypography(.auxiliary, weightOverride: 700)
                .foregroundStyle(theme.ink)
            Text(meta.persistedNote)
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if meta.hasPatternOrAgitation {
                Text(strings.bi(
                    "提示：原配方包含画圈/震荡动作，HOYI 将以固定分水网执行。",
                    "Note: Original recipe includes pattern/agitation; HOYI runs with a fixed shower screen."
                ))
                .hoyiTypography(.navBottomLabel, weightOverride: 500)
                .foregroundStyle(theme.preheatAmber)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
    }

    private func alertBanner(title: String, message: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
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
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(color, lineWidth: 1.5))
    }

    private func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: theme.cardRadius)
                    .fill(isPhotoWallpaper ? theme.surface.opacity(0.98) : theme.surface)
            )
            .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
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
        decodedShare = nil
        isDecoding = true
        defer { isDecoding = false }

        do {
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
        } catch let error as CurveShareError {
            guard rawInput.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            errorMessage = error.description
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
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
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
