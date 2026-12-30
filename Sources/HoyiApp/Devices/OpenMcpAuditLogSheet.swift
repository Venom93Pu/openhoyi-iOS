import HoyiNetwork
import HoyiPresentation
import SwiftUI

/// Read-only bounded Open MCP write & control audit log timeline sheet.
///
/// Strictly omits raw bearer tokens (defensively redacts any `ohmcp_<hex>` patterns)
/// and renders bounded items in a flat `VStack` (zero `LazyVStack`).
struct OpenMcpAuditLogSheet: View {
    let coordinator: AppLanCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var displayLimit: Int = 50

    private var entries: [OpenMcpAuditLog.Entry] {
        coordinator.auditEntries
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.shield")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(theme.pressure)
                            .padding(.top, 2)
                        Text(strings.bi(
                            "仅记录最近 200 条外部 MCP 写入与设备控制调用，存于本机非备份目录，绝不保存或展示任何明文令牌。",
                            "Stores up to 200 recent external MCP write & control calls locally (excluded from backups). Never stores or displays raw bearer tokens."
                        ))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.card, cornerRadius: theme.innerCellRadius)

                    if entries.isEmpty {
                        HoyiGroupedSection {
                            VStack(spacing: 8) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .font(.system(size: 24, weight: .regular))
                                    .foregroundStyle(theme.muted)
                                Text(strings.bi("暂无外部写入或控制审计记录", "No Write or Control Audit Entries Yet"))
                                    .hoyiTypography(.auxiliary, weightOverride: 550)
                                    .foregroundStyle(theme.ink)
                                Text(strings.bi(
                                    "当外部 MCP 客户端执行写数据或设备控制工具时，审计记录会按时间倒序记录在此。",
                                    "Audit records appear here in reverse chronological order whenever an MCP client invokes write or device-control tools."
                                ))
                                .hoyiTypography(.caption)
                                .foregroundStyle(theme.muted)
                                .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                        }
                    } else {
                        let visible = Array(entries.prefix(displayLimit))
                        VStack(spacing: 10) {
                            ForEach(Array(visible.enumerated()), id: \.offset) { _, entry in
                                OpenMcpAuditEntryRow(entry: entry)
                            }
                        }

                        if entries.count > displayLimit {
                            Button {
                                displayLimit = min(entries.count, displayLimit + 50)
                            } label: {
                                Text(strings.bi(
                                    "加载更多（已显示 \(visible.count) / \(entries.count)）",
                                    "Load More (\(visible.count) / \(entries.count))"
                                ))
                                .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                            }
                            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        }
                    }
                }
                .hoyiReadableContentWidth(enabled: true)
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .background(theme.page)
            .navigationTitle(strings.bi("MCP 写入审计日志", "MCP Write Audit Log"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close")) {
                        dismiss()
                    }
                    .hoyiTouchTarget()
                    .accessibilityIdentifier("open_mcp_audit_log_close_button")
                }
            }
        }
        .accessibilityIdentifier("open_mcp_audit_log_sheet")
        .hoyiTypeBoundary()
    }
}

private struct OpenMcpAuditEntryRow: View {
    let entry: OpenMcpAuditLog.Entry

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var parsedScope: OpenMcpScope? {
        OpenMcpScope.fromWire(entry.scope)
    }

    private var outcomeDisplay: (text: String, color: Color) {
        let lower = entry.outcome.lowercased()
        if lower == "ok" || lower == "success" || lower == "succeeded" || lower == "accepted" {
            return (strings.bi("成功", "Success"), theme.success)
        }
        if lower == "queued" || lower == "pending" {
            return (strings.bi("已入箱", "Queued"), theme.pressure)
        }
        if lower == "rejected" || lower == "denied" || lower == "blocked" || lower == "forbidden" {
            return (strings.bi("已拦截", "Blocked"), theme.alarm)
        }
        if lower == "noop" || lower == "already_disconnected" {
            return (strings.bi("无需变更", "No-Op"), theme.muted)
        }
        return (strings.bi("已记录", "Recorded"), theme.muted)
    }

    var body: some View {
        let outcome = outcomeDisplay
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(entry.toolName)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(outcome.text)
                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                    .foregroundStyle(outcome.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule(style: .continuous).fill(outcome.color.opacity(theme.isDark ? 0.20 : 0.12)))
            }

            HStack(spacing: 8) {
                Text(Self.redactSecrets(entry.clientName.isEmpty ? entry.clientId : entry.clientName))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.ink)

                if let scope = parsedScope {
                    OpenMcpScopePillView(scope: scope, compact: true)
                }

                Spacer(minLength: 4)

                Text(LanUiFormatters.formatEpochTime(entry.timestampMs, zh: strings.language == .chinese))
                    .hoyiTypography(.navBottomLabel, weightOverride: 400, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            let safeSummary = Self.redactSecrets(entry.summary)
            if !safeSummary.isEmpty {
                Text(safeSummary)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius)
        .hoyiTypeBoundary()
    }

    private static let tokenRedactionRegex = try? NSRegularExpression(pattern: #"ohmcp_[0-9a-fA-F]{8,}"#)

    private static func redactSecrets(_ text: String) -> String {
        guard let regex = tokenRedactionRegex, !text.isEmpty else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "ohmcp_[REDACTED]")
    }
}
