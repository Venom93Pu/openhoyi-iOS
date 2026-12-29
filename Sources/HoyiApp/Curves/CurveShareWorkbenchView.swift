import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Sendable PNG wrapper enabling native iOS `ShareLink` export without leaving temp files behind.
private struct ShareablePosterPNG: Transferable, Sendable {
    let data: Data
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            item.data
        }
        .suggestedFileName { item in
            item.filename
        }
    }
}

/// Off-screen 1080px CurveShare poster workbench supporting Porcelain/Obsidian themes,
/// QR code toggle (`ECC = L`), optional brew note (`<= 160` chars), passphrase/link copy,
/// and PNG `ShareLink` export via `PosterCardRenderer`.
struct CurveShareWorkbenchView: View {
    @Bindable var store: AppShellStore
    let item: CurveLibraryItem

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var selectedTheme: ShareCardTheme
    @State private var includeQR: Bool
    @State private var brewNote: String
    @State private var renderedPoster: UIImage?
    @State private var renderedPNGData: Data?
    @State private var shareURLString: String?
    @State private var deepLinkString: String?
    @State private var encodeWarning: String?
    @State private var copiedLabel: String?
    @State private var brewNoteDebounceTask: Task<Void, Never>?

    init(store: AppShellStore, item: CurveLibraryItem) {
        self.store = store
        self.item = item
        let opts = store.curveShareOptions
        _selectedTheme = State(initialValue: opts.theme)
        _includeQR = State(initialValue: opts.includeQr)
        _brewNote = State(initialValue: opts.brewNote)
    }

    private var isPhotoWallpaper: Bool {
        if case .photo = store.pageBackgroundConfig.choice { return true }
        return false
    }

    private var currentOptions: CurveShareOptions {
        CurveShareOptions(
            theme: selectedTheme,
            includeQr: includeQR && shareURLString != nil,
            brewNote: brewNote
        )
    }

    private var shareFilename: String {
        let sanitized = item.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "_")
        return "OpenHOYI_\(sanitized.prefix(40)).png"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let encodeWarning {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(theme.preheatAmber)
                            Text(encodeWarning)
                                .hoyiTypography(.auxiliary)
                                .foregroundStyle(theme.ink)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.warningSurface))
                        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.warningBorder, lineWidth: 1))
                    }

                    previewCard
                    controlsCard
                    exportActionsCard
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .background(theme.page)
            .navigationTitle(strings.bi("分享曲线海报", "Share Recipe Poster"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close")) {
                        dismiss()
                    }
                    .hoyiTouchTarget()
                }
            }
            .onAppear {
                prepareEncodedLinks()
                rerenderPoster()
            }
            .onDisappear {
                brewNoteDebounceTask?.cancel()
                brewNoteDebounceTask = nil
            }
            .onChange(of: selectedTheme) { _, _ in
                brewNoteDebounceTask?.cancel()
                brewNoteDebounceTask = nil
                persistAndRerender()
            }
            .onChange(of: includeQR) { _, _ in
                brewNoteDebounceTask?.cancel()
                brewNoteDebounceTask = nil
                persistAndRerender()
            }
            .onChange(of: brewNote) { _, newValue in
                if newValue.count > CurveShareRenderInput.maxBrewNoteLength {
                    brewNote = String(newValue.prefix(CurveShareRenderInput.maxBrewNoteLength))
                    return
                }
                scheduleDebouncedPersistAndRerender()
            }
        }
    }

    private var previewCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(strings.bi("1080px 离线海报预览", "1080px Poster Preview"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Spacer()
                    Text(selectedTheme == .porcelain ? "Porcelain" : "Obsidian")
                        .hoyiTypography(.navBottomLabel, weightOverride: 700)
                        .foregroundStyle(theme.muted)
                }

                if let renderedPoster {
                    Image(uiImage: renderedPoster)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: theme.controlRadius))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 220)
                }
            }
        }
    }

    private var controlsCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                Text(strings.bi("海报样式", "Poster Style"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)

                Picker(strings.bi("主题", "Theme"), selection: $selectedTheme) {
                    Text(strings.bi("白瓷 Porcelain", "Porcelain")).tag(ShareCardTheme.porcelain)
                    Text(strings.bi("黑曜 Obsidian", "Obsidian")).tag(ShareCardTheme.obsidian)
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 48)
                .accessibilityIdentifier("curve_share_theme_picker")

                Toggle(isOn: $includeQR) {
                    Text(strings.bi("包含扫码导入二维码 (ECC-L)", "Include QR Code (ECC-L)"))
                        .hoyiTypography(.body)
                        .foregroundStyle(theme.ink)
                }
                .frame(minHeight: 48)
                .tint(theme.primary)
                .disabled(shareURLString == nil)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(strings.bi("冲煮备注（可选）", "Brew Note (Optional)"))
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(theme.muted)
                        Spacer()
                        Text("\(brewNote.count)/\(CurveShareRenderInput.maxBrewNoteLength)")
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                    }
                    TextField(
                        strings.bi("例如：C40 24格 / 浅烘水洗埃塞", "e.g. C40 24 clicks / Washed Ethiopia"),
                        text: $brewNote,
                        axis: .vertical
                    )
                    .lineLimit(2...4)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
            }
        }
    }

    private var exportActionsCard: some View {
        cardContainer {
            VStack(spacing: 10) {
                if let pngData = renderedPNGData, let renderedPoster {
                    let payload = ShareablePosterPNG(data: pngData, filename: shareFilename)
                    ShareLink(
                        item: payload,
                        preview: SharePreview(item.name, image: Image(uiImage: renderedPoster))
                    ) {
                        Label(strings.bi("导出 / 分享 PNG 海报", "Share PNG Poster"), systemImage: "square.and.arrow.up")
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.onPrimary)
                            .frame(maxWidth: .infinity)
                            .hoyiPrimaryTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
                    }
                    .accessibilityIdentifier("curve_share_export_png")
                }

                if let shareURLString {
                    HStack(spacing: 8) {
                        Button {
                            let message = CurveShareCodec.formatShareMessage(
                                headerLine: "☕ \(item.name)",
                                summaryLine: buildSummaryLine(),
                                brewNote: brewNote,
                                footerLine: strings.bi("复制整段在 OpenHOYI 打开即可导入", "Copy & open in OpenHOYI to import"),
                                shareUrl: shareURLString
                            )
                            copyToClipboard(message, label: "msg")
                        } label: {
                            Text(copiedLabel == "msg"
                                ? strings.bi("已复制口令 ✓", "Copied Text ✓")
                                : strings.bi("复制分享口令", "Copy Share Text"))
                                .hoyiTypography(.action, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        Button {
                            copyToClipboard(deepLinkString ?? shareURLString, label: "link")
                        } label: {
                            Text(copiedLabel == "link"
                                ? strings.bi("已复制链接 ✓", "Copied Link ✓")
                                : strings.bi("复制深链", "Copy Deep Link"))
                                .hoyiTypography(.action, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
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

    private func copyToClipboard(_ value: String, label: String) {
        UIPasteboard.general.string = value
        copiedLabel = label
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if copiedLabel == label {
                copiedLabel = nil
            }
        }
    }

    private func prepareEncodedLinks() {
        encodeWarning = nil
        do {
            if let doc = item.customDocument {
                shareURLString = try CurveShareCodec.encodeShareUrl(doc)
                deepLinkString = try CurveShareCodec.encodeDeepLink(doc)
            } else if let seq = item.sequenceDocument {
                shareURLString = try CurveShareCodec.encodeShareUrl(seq)
                deepLinkString = try CurveShareCodec.encodeDeepLink(seq)
            } else {
                shareURLString = nil
                deepLinkString = nil
                encodeWarning = strings.bi("仅自定义曲线与编排序列支持编码分享二维码。", "Only custom curves and sequences support QR share encoding.")
            }
        } catch {
            shareURLString = nil
            deepLinkString = nil
            encodeWarning = strings.bi(
                "分享编码超出二维码上限或校验失败，已切换为仅海报展示模式（\(error.localizedDescription)）。",
                "Payload could not be encoded for QR sharing; rendering poster without QR (\(error.localizedDescription))."
            )
        }
    }

    private func scheduleDebouncedPersistAndRerender() {
        brewNoteDebounceTask?.cancel()
        brewNoteDebounceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            persistAndRerender()
        }
    }

    private func persistAndRerender() {
        let nextOpts = CurveShareOptions(theme: selectedTheme, includeQr: includeQR, brewNote: brewNote)
        Task {
            await store.updateCurveShareOptions(nextOpts)
        }
        rerenderPoster()
    }

    private func rerenderPoster() {
        let input = buildRenderInput()
        let img = PosterCardRenderer.renderCurveShare(input: input, options: currentOptions)
        renderedPoster = img
        renderedPNGData = PosterCardRenderer.pngData(for: img)
    }

    private func buildSummaryLine() -> String {
        if let doc = item.customDocument {
            return "\(doc.temperatureC)°C · \(doc.assignedWaterTenthsMl / 10) ml · \(doc.stages.count) \(strings.bi("段", "stages"))"
        }
        if let seq = item.sequenceDocument {
            let runs = seq.buildRuns()
            let totalMl = runs.reduce(0) { $0 + $1.plannedWaterMl }
            return "\(runs.count) \(strings.bi("轮", "runs")) · \(totalMl) ml"
        }
        return item.name
    }

    private func buildRenderInput() -> CurveShareRenderInput {
        let signature = store.todayMenuSnapshot.customBarSignature ?? store.todayMenuSnapshot.sharedShopSignature
        let note = brewNote.trimmingCharacters(in: .whitespacesAndNewlines)

        if let doc = item.customDocument {
            let kpis: [PosterKpiItem] = [
                PosterKpiItem(label: strings.bi("温度", "TEMP"), value: "\(doc.temperatureC)", unit: "°C"),
                PosterKpiItem(label: strings.bi("水量", "WATER"), value: "\(doc.assignedWaterTenthsMl / 10)", unit: "ml"),
                PosterKpiItem(label: strings.bi("分段", "STAGES"), value: "\(doc.stages.count)", unit: ""),
                PosterKpiItem(
                    label: strings.bi("目标重", "TARGET"),
                    value: doc.targetHundredthsGram > 0 ? String(format: "%.1f", Double(doc.targetHundredthsGram) / 100.0) : "—",
                    unit: doc.targetHundredthsGram > 0 ? "g" : ""
                ),
            ]
            let rows = doc.stages.enumerated().map { idx, stage in
                let isFlow = doc.isFlowStage(index: idx)
                let unit = isFlow ? "ml/s" : "bar"
                let val = String(format: "%.1f %@", Double(stage.target) / 10.0, unit)
                return CurveSummaryLine(
                    title: strings.bi("阶段 \(idx + 1)", "Stage \(idx + 1)"),
                    detail: "\(val) · \(stage.waterTenthsMl / 10) ml",
                    accent: isFlow ? .waterFlow : .pressure
                )
            }
            let points = doc.stages.enumerated().map { idx, stage in
                let isFlow = doc.isFlowStage(index: idx)
                let unit = isFlow ? "ml/s" : "bar"
                return CurvePlotPoint(
                    label: "S\(idx + 1)",
                    value: Double(stage.target) / 10.0,
                    volumeRatio: max(Double(stage.waterTenthsMl) / 10.0, 1.0),
                    valueText: String(format: "%.1f %@", Double(stage.target) / 10.0, unit),
                    subLabel: "\(stage.waterTenthsMl / 10) ml",
                    accent: isFlow ? .waterFlow : .pressure
                )
            }
            return CurveShareRenderInput(
                title: doc.name,
                subtitle: doc.category,
                kindLabel: doc.controlMode == .flow ? strings.bi("流量曲线", "FLOW CURVE") : strings.bi("压力曲线", "PRESSURE CURVE"),
                eyebrow: "OPENHOYI RECIPE",
                kpis: kpis,
                summaryLines: rows,
                plottedPoints: points,
                brewNote: note.isEmpty ? nil : note,
                qrPayload: shareURLString,
                shopSignature: signature,
                language: store.language
            )
        }

        if let seq = item.sequenceDocument {
            let runs = seq.buildRuns()
            let totalMl = runs.reduce(0) { $0 + $1.plannedWaterMl }
            let totalSec = runs.reduce(0) { $0 + $1.estimatedPourSeconds + $1.minRestAfterSeconds }
            let firstTemp = runs.first?.desiredTemperatureC ?? 93
            let kpis: [PosterKpiItem] = [
                PosterKpiItem(label: strings.bi("轮数", "RUNS"), value: "\(runs.count)", unit: ""),
                PosterKpiItem(label: strings.bi("总水量", "WATER"), value: "\(totalMl)", unit: "ml"),
                PosterKpiItem(label: strings.bi("首段温", "TEMP"), value: "\(firstTemp)", unit: "°C"),
                PosterKpiItem(label: strings.bi("总时长", "TIME"), value: "\(totalSec)", unit: "s"),
            ]
            let rows = runs.prefix(12).map { run in
                CurveSummaryLine(
                    title: "#\(run.index + 1) \(run.title)",
                    detail: "\(run.desiredTemperatureC)°C · \(run.plannedWaterMl) ml · ~\(run.estimatedPourSeconds)s",
                    accent: run.maxPressureTenthsBar > 0 ? .pressure : .stage(run.index)
                )
            }
            let points = runs.prefix(10).map { run in
                CurvePlotPoint(
                    label: "#\(run.index + 1)",
                    value: Double(run.plannedWaterMl),
                    volumeRatio: Double(max(run.estimatedPourSeconds, 1)),
                    valueText: "\(run.plannedWaterMl) ml",
                    subLabel: "\(run.desiredTemperatureC)°C",
                    accent: run.maxPressureTenthsBar > 0 ? .pressure : .stage(run.index)
                )
            }
            let effectiveNote = note.isEmpty ? seq.brewNote : note
            return CurveShareRenderInput(
                title: seq.name,
                subtitle: seq.mode == .autoPour ? "AUTO_POUR" : "CUSTOM_GROUP",
                kindLabel: seq.isPreset ? strings.bi("预设序列", "PRESET SEQ") : strings.bi("编排序列", "SEQUENCE"),
                eyebrow: "OPENHOYI SEQUENCE",
                kpis: kpis,
                summaryLines: rows,
                plottedPoints: points,
                brewNote: effectiveNote,
                qrPayload: shareURLString,
                shopSignature: signature,
                language: store.language
            )
        }

        return CurveShareRenderInput(
            title: item.name,
            kindLabel: strings.bi("配方", "PROFILE"),
            brewNote: note.isEmpty ? nil : note,
            qrPayload: shareURLString,
            shopSignature: signature,
            language: store.language
        )
    }
}
