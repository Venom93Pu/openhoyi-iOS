import CoreImage
import CoreImage.CIFilterBuiltins
import HoyiNetwork
import HoyiPresentation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Crisp offline QR code renderer backed by `CoreImage` (`CIQRCodeGenerator`) with nearest-neighbor
/// scaling (`.interpolation(.none)`) inside a fixed pure-white quiet-zone rounded pad so QR codes
/// remain cleanly scannable on both light surfaces and OLED pure-black themes.
struct LanQrCodeView: View {
    let payload: String
    var size: CGFloat = 124
    var accessibilityId: String? = nil
    var accessibilityLabelText: String = ""

    @Environment(\.hoyiStrings) private var strings

    @MainActor
    private static let ciContext = CIContext()

    private var renderedImage: CGImage? {
        Self.makeQRCodeCGImage(from: payload)
    }

    var body: some View {
        let padShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let base = ZStack {
            padShape.fill(Color.white)

            if let cgImage = renderedImage {
                Image(decorative: cgImage, scale: 1.0)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(8)
            } else {
                VStack(spacing: 4) {
                    Image(systemName: "qrcode")
                        .font(.system(size: 28, weight: .regular))
                        .foregroundStyle(Color.black.opacity(0.35))
                    Text(strings.bi("未启用", "Inactive"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                        .foregroundStyle(Color.black.opacity(0.45))
                }
                .padding(8)
            }
        }
        .frame(width: size, height: size)
        .overlay(
            padShape.strokeBorder(Color.black.opacity(0.10), lineWidth: 0.75)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText.isEmpty ? strings.bi("局域网配对二维码", "LAN Pairing QR Code") : accessibilityLabelText)

        Group {
            if let accessibilityId, !accessibilityId.isEmpty {
                base.accessibilityIdentifier(accessibilityId)
            } else {
                base
            }
        }
        .hoyiTypeBoundary()
    }

    @MainActor
    private static func makeQRCodeCGImage(from text: String) -> CGImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return nil
        }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else {
            return nil
        }
        return ciContext.createCGImage(output, from: output.extent)
    }
}

// MARK: - Shared Pure LAN & Open MCP UI Helpers (Zero Internal Enum Copy)

enum LanUiFormatters {
    /// Formats a 6-digit PIN as `482 916` for tabular legibility.
    static func formatPin6(_ pin: String) -> String {
        let digits = pin.filter(\.isNumber)
        guard digits.count == 6 else { return pin }
        let idx = digits.index(digits.startIndex, offsetBy: 3)
        return "\(digits[..<idx]) \(digits[idx...])"
    }

    static func remainingSeconds(until expiresAtMs: Int64, now: Date = Date()) -> Int {
        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)
        return max(0, Int((expiresAtMs - nowMs + 999) / 1_000))
    }

    static func formatEpochTime(_ epochMs: Int64, zh: Bool) -> String {
        guard epochMs > 0 else {
            return zh ? "暂无记录" : "None yet"
        }
        let date = Date(timeIntervalSince1970: Double(epochMs) / 1_000.0)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: zh ? "zh_CN" : "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    static func statusLabel(for state: LanServerState, strings: HoyiStrings) -> String {
        switch state {
        case .stopped:
            return strings.bi("已关闭", "Off")
        case .starting:
            return strings.bi("正在启动…", "Starting…")
        case .running:
            return strings.bi("前台运行中", "Active in Foreground")
        case .suspendedInBackground:
            return strings.bi("后台已暂停", "Paused in Background")
        case .localNetworkPermissionDenied:
            return strings.bi("本地网络权限未开启", "Local Network Access Denied")
        case .failed:
            return strings.bi("局域网监听暂不可用", "LAN Listener Unavailable")
        }
    }

    static func statusDotColor(for state: LanServerState, theme: HoyiTheme) -> Color {
        switch state {
        case .running:
            return theme.success
        case .starting, .suspendedInBackground:
            return theme.preheatAmber
        case .localNetworkPermissionDenied, .failed:
            return theme.alarm
        case .stopped:
            return theme.muted
        }
    }

    @MainActor
    static func copyToPasteboard(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
    }

    @MainActor
    static func openSystemSettings() {
        #if canImport(UIKit)
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
        #endif
    }

    // MARK: - 7-Level Open MCP Scope Presentation

    static func scopeTitle(_ scope: OpenMcpScope, strings: HoyiStrings) -> String {
        switch scope {
        case .read:
            return strings.bi("只读查询", "Read Only")
        case .propose:
            return strings.bi("提交审批提案", "Submit Proposals")
        case .writeNotes:
            return strings.bi("写入冲煮复盘", "Write Brew Notes")
        case .writeBeans:
            return strings.bi("写入豆仓库存", "Write Bean Inventory")
        case .writeCurves:
            return strings.bi("写入自定义曲线", "Write Custom Curves")
        case .controlDevice:
            return strings.bi("断开蓝牙设备", "Disconnect Bluetooth")
        case .controlPower:
            return strings.bi("咖啡机待机休眠", "Idle Machine Sleep")
        }
    }

    static func scopeSubtitle(_ scope: OpenMcpScope, strings: HoyiStrings) -> String {
        switch scope {
        case .read:
            return strings.bi("必选基础权限：查看状态、记录、豆仓与曲线，零写入。", "Required baseline: inspect status, shots, beans, and curves.")
        case .propose:
            return strings.bi("允许提交曲线/豆仓/序列/复盘草稿进入审批箱，须由你手动保存。", "Queue drafts into the Proposal Inbox for your manual approval.")
        case .writeNotes:
            return strings.bi("允许直接更新历史出杯的冲煮复盘笔记与评分。", "Directly update brew review notes and ratings on existing shots.")
        case .writeBeans:
            return strings.bi("允许直接增改豆款批次、扣减/调整库存与备豆。", "Directly edit bean batches, stock adjustments, and prepared dose.")
        case .writeCurves:
            return strings.bi("允许直接保存自定义曲线与编排序列（不含工厂曲线）。", "Directly save custom curves and sequences (never factory curves).")
        case .controlDevice:
            return strings.bi("高敏感：允许断开咖啡机或蓝牙秤连接并暂停自动重连 5 分钟。", "Sensitive: disconnect coffee machine or scale and pause auto-reconnect for 5 min.")
        case .controlPower:
            return strings.bi("高敏感：仅在空闲且通过全部安全门禁时发送待机休眠，严禁加热或萃取。", "Sensitive: sleep coffee machine only when fully idle & safe; never heats or brews.")
        }
    }

    static func scopeColor(_ scope: OpenMcpScope, theme: HoyiTheme) -> Color {
        switch scope {
        case .read:
            return theme.success
        case .propose:
            return theme.pressure
        case .writeNotes, .writeBeans, .writeCurves:
            return theme.tokens.waterFlow.color
        case .controlDevice, .controlPower:
            return theme.preheatAmber
        }
    }
}

/// Reusable color-coded scope badge pill with a distinct amber warning border on `control:*` scopes.
struct OpenMcpScopePillView: View {
    let scope: OpenMcpScope
    var compact: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        let accent = LanUiFormatters.scopeColor(scope, theme: theme)
        let label = compact ? scope.wire : "\(LanUiFormatters.scopeTitle(scope, strings: strings)) · \(scope.wire)"
        let shape = Capsule(style: .continuous)

        HStack(spacing: 4) {
            if scope.isControlScope {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(theme.preheatAmber)
            }
            Text(label)
                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                .foregroundStyle(scope.isControlScope ? theme.ink : accent)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            shape.fill(scope.isControlScope ? theme.warningSurface : accent.opacity(theme.isDark ? 0.20 : 0.12))
        )
        .overlay(
            shape.strokeBorder(
                scope.isControlScope ? theme.warningBorder : Color.clear,
                lineWidth: scope.isControlScope ? 1.25 : 0
            )
        )
        .hoyiTypeBoundary()
    }
}

/// Reusable persistent local-network permission-denied card (NEVER Toast).
struct LanLocalNetworkPermissionDeniedCard: View {
    let serviceTitle: String
    let photoWallpaper: Bool
    let onRetry: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(theme.alarm)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("本地网络权限被拒绝", "Local Network Permission Denied"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.alarm)
                    Text(strings.bi(
                        "请在系统设置中为 OpenHOYI 开启「本地网络」权限，以便 \(serviceTitle) 在局域网内监听与广播 Bonjour 服务。",
                        "Enable Local Network permission for OpenHOYI in System Settings so \(serviceTitle) can listen on LAN and advertise via Bonjour."
                    ))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                Button {
                    LanUiFormatters.openSystemSettings()
                } label: {
                    Label(strings.bi("前往系统设置", "Open System Settings"), systemImage: "gear")
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))

                Button(action: onRetry) {
                    Text(strings.bi("重试", "Retry"))
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 16)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticAlarm, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}
