import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI

/// Persistent natural-language document text extraction & DeepSeek paid OCR confirmation strip
/// anchored directly above `AiComposerDockView`.
///
/// Hard invariants:
/// - Zero internal enum jargon (`IN_FLIGHT`, `UNKNOWN`, `READY`, `STAGED`, etc.) in user copy.
/// - DeepSeek cloud OCR displays explicit paid confirmation (`待确认文字提取 · 调用 DeepSeek OCR 按页计费`
///   + `确认提取文字` + `改用本机离线提取`), never uploading before confirmation and never auto-retrying
///   unconfirmed interruptions.
/// - Non-DeepSeek profiles and local-offline mode display zero-cost on-device progress/completion
///   (`本机离线提取中…` / `本机已提取 N 页（免费离线）`).
/// - All action buttons enforce `>= 48×48pt` hit targets; safety/billing banners never use transient toasts.
struct AiOcrConfirmStripView: View {
    let documentDrafts: [AiPreparedAttachment]
    let isExtracting: Bool
    let onConfirmCloudOcr: (String) -> Void
    let onExtractLocally: (String) -> Void
    let onRemoveAttachment: (String) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    init(
        documentDrafts: [AiPreparedAttachment],
        isExtracting: Bool,
        onConfirmCloudOcr: @escaping (String) -> Void,
        onExtractLocally: @escaping (String) -> Void,
        onRemoveAttachment: @escaping (String) -> Void
    ) {
        self.documentDrafts = documentDrafts
        self.isExtracting = isExtracting
        self.onConfirmCloudOcr = onConfirmCloudOcr
        self.onExtractLocally = onExtractLocally
        self.onRemoveAttachment = onRemoveAttachment
    }

    var body: some View {
        if !documentDrafts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(documentDrafts) { attachment in
                    if let record = attachment.ocrRecord {
                        AiOcrStripItemCard(
                            attachment: attachment,
                            record: record,
                            isExtracting: isExtracting,
                            onConfirmCloudOcr: { onConfirmCloudOcr(attachment.id) },
                            onExtractLocally: { onExtractLocally(attachment.id) },
                            onRemove: { onRemoveAttachment(attachment.id) }
                        )
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ai_ocr_confirm_strip")
            .hoyiTypeBoundary()
        }
    }
}

private struct AiOcrStripItemCard: View {
    let attachment: AiPreparedAttachment
    let record: AiOcrRecord
    let isExtracting: Bool
    let onConfirmCloudOcr: () -> Void
    let onExtractLocally: () -> Void
    let onRemove: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var hapticTick: Int = 0

    private var bannerText: String {
        strings.language == .chinese ? record.userFacingBannerZh : record.userFacingBannerEn
    }

    private var surfaceLevel: HoyiSurfaceLevel {
        switch (record.track, record.status) {
        case (.deepSeekCloudOcr, .unknown):
            return .semanticAlarm
        case (.deepSeekCloudOcr, .staged),
             (.deepSeekCloudOcr, .inFlight),
             (.deepSeekCloudOcr, .incomplete),
             (.deepSeekCloudOcr, .failed),
             (.localOffline, .incomplete),
             (.localOffline, .unknown),
             (.localOffline, .failed):
            return .semanticWarning
        case (.deepSeekCloudOcr, .ready),
             (.localOffline, .staged),
             (.localOffline, .inFlight),
             (.localOffline, .ready):
            return .innerCell
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                statusLeadingGlyph
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text(bannerText)
                        .hoyiTypography(.auxiliary, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(fileSummarySubtitle)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Button {
                    hapticTick &+= 1
                    onRemove()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.muted)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiChrome())
                .accessibilityLabel(
                    strings.bi("移除文档 \(attachment.displayName)", "Remove document \(attachment.displayName)")
                )
            }

            actionButtonsRow
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(surfaceLevel, cornerRadius: 14)
        .hoyiHaptic(.softImpact, trigger: hapticTick)
        .hoyiTypeBoundary()
    }

    @ViewBuilder
    private var statusLeadingGlyph: some View {
        switch record.status {
        case .inFlight:
            ProgressView()
                .controlSize(.small)
                .tint(record.track == .deepSeekCloudOcr ? theme.preheatAmber : theme.pressure)
        case .ready:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.success)
        case .unknown:
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(record.track == .deepSeekCloudOcr ? theme.alarm : theme.preheatAmber)
        case .staged, .incomplete, .failed:
            Image(systemName: record.track == .deepSeekCloudOcr ? "doc.text.magnifyingglass" : "doc.text")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(record.track == .deepSeekCloudOcr ? theme.preheatAmber : theme.pressure)
        }
    }

    private var fileSummarySubtitle: String {
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file)
        let formatLabel = (attachment.documentFormat?.rawValue ?? "doc").uppercased()
        let base = "\(attachment.displayName) · \(formatLabel) · \(sizeText)"

        if record.track == .deepSeekCloudOcr {
            switch record.status {
            case .staged:
                return strings.bi(
                    "\(base) · 确认前不会联网或上传；开始后取消不保证不计费",
                    "\(base) · No upload before confirmation; cancelling after start may still be billed"
                )
            case .inFlight:
                return strings.bi(
                    "\(base) · 正在联网提取中，中断不保证不计费",
                    "\(base) · Extracting over network; cancelling may still be billed"
                )
            case .ready, .incomplete, .unknown, .failed:
                return base
            }
        }
        return base
    }

    @ViewBuilder
    private var actionButtonsRow: some View {
        switch (record.track, record.status) {
        case (.deepSeekCloudOcr, .staged):
            HStack(spacing: 8) {
                Button {
                    hapticTick &+= 1
                    onConfirmCloudOcr()
                } label: {
                    Text(strings.bi("确认提取文字", "Confirm Text Extraction"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .capsule))
                .disabled(isExtracting)
                .accessibilityIdentifier("ai_ocr_confirm_button")

                Button {
                    hapticTick &+= 1
                    onExtractLocally()
                } label: {
                    Text(strings.bi("改用本机离线提取", "Use Free Offline"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .capsule))
                .disabled(isExtracting)
                .accessibilityIdentifier("ai_ocr_local_fallback_button")

                Spacer(minLength: 0)
            }

        case (.deepSeekCloudOcr, .incomplete),
             (.deepSeekCloudOcr, .unknown),
             (.deepSeekCloudOcr, .failed):
            HStack(spacing: 8) {
                Button {
                    hapticTick &+= 1
                    onExtractLocally()
                } label: {
                    Text(strings.bi("改用本机离线提取", "Use Free Offline"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .capsule))
                .disabled(isExtracting)
                .accessibilityIdentifier("ai_ocr_local_fallback_button")

                Button {
                    hapticTick &+= 1
                    onConfirmCloudOcr()
                } label: {
                    Text(strings.bi("重新确认云端提取", "Retry Paid Cloud OCR"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .capsule))
                .disabled(isExtracting)
                .accessibilityIdentifier("ai_ocr_confirm_button")

                Spacer(minLength: 0)
            }

        case (.localOffline, .staged),
             (.localOffline, .incomplete),
             (.localOffline, .unknown),
             (.localOffline, .failed):
            HStack(spacing: 8) {
                Button {
                    hapticTick &+= 1
                    onExtractLocally()
                } label: {
                    Text(
                        record.status == .staged
                            ? strings.bi("开始本机离线提取", "Extract Offline Now")
                            : strings.bi("重新本机提取", "Retry Offline Extract")
                    )
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .padding(.horizontal, 14)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .capsule))
                .disabled(isExtracting)
                .accessibilityIdentifier("ai_ocr_confirm_button")

                Spacer(minLength: 0)
            }

        case (.deepSeekCloudOcr, .inFlight),
             (.deepSeekCloudOcr, .ready),
             (.localOffline, .inFlight),
             (.localOffline, .ready):
            EmptyView()
        }
    }
}
