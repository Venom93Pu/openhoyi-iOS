import HoyiNetwork
import HoyiPresentation
import SwiftUI

/// Manual Open MCP client creation sheet:
/// - 7-level Scope checklist strictly defaulting to `[.read]` ONLY (`.read` locked ON, other 6 OFF).
/// - Displays one-shot `ohmcp_<48hex>` bearer token + endpoint URL + `mcpServers.openhoyi` JSON
///   with one-tap copy buttons (`>= 48×48pt`), clearing plaintext credentials on dismiss.
struct OpenMcpManualClientSheet: View {
    let coordinator: AppLanCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var clientName: String = ""
    @State private var selectedScopes: Set<OpenMcpScope> = OpenMcpScope.defaultScopes
    @State private var isCreating: Bool = false
    @State private var errorMessage: String? = nil
    @State private var createdClient: CreatedMcpManualClient? = nil
    @State private var copiedKind: String? = nil
    @State private var hapticTick: Int = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let created = createdClient {
                        OpenMcpCreatedCredentialsView(
                            created: created,
                            copiedKind: copiedKind,
                            onCopy: { kind, text in
                                hapticTick &+= 1
                                LanUiFormatters.copyToPasteboard(text)
                                copiedKind = kind
                            },
                            onDone: {
                                createdClient = nil
                                dismiss()
                            }
                        )
                    } else {
                        createFormBody
                    }
                }
                .hoyiReadableContentWidth(enabled: true)
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .scrollDismissesKeyboard(.interactively)
            .background(theme.page)
            .navigationTitle(
                createdClient == nil
                    ? strings.bi("手动添加 MCP 客户端", "Add MCP Client Manually")
                    : strings.bi("一次性客户端凭据", "One-Shot Client Credentials")
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(createdClient == nil ? strings.bi("取消", "Cancel") : strings.bi("关闭", "Close")) {
                        createdClient = nil
                        dismiss()
                    }
                    .hoyiTouchTarget()
                }
            }
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }

    private var createFormBody: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let errorMessage {
                Text(errorMessage)
                    .hoyiTypography(.auxiliary, weightOverride: 550)
                    .foregroundStyle(theme.alarm)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.semanticAlarm, cornerRadius: theme.innerCellRadius)
            }

            HoyiGroupedSection(
                title: strings.bi("客户端名称", "Client Name"),
                footer: strings.bi(
                    "将生成仅显示一次的 Bearer 令牌；本机仅保存不可逆 SHA-256 摘要于钥匙串。",
                    "Generates a one-shot Bearer token. Only its irreversible SHA-256 digest is saved in local Keychain."
                )
            ) {
                TextField(
                    strings.bi("例如 Claude Desktop / Cursor / 脚本", "e.g. Claude Desktop / Cursor / Script"),
                    text: $clientName
                )
                .textFieldStyle(.plain)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .submitLabel(.done)
                .padding(.horizontal, 12)
                .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                .hoyiSurface(.inputField)
                .accessibilityIdentifier("open_mcp_manual_name_field")
            }

            OpenMcpScopeChecklistSection(
                title: strings.bi("最小权限范围（默认仅只读）", "Minimal Scopes (Read-Only Default)"),
                selectedScopes: $selectedScopes,
                idPrefix: "open_mcp_manual_scope",
                onToggle: { hapticTick &+= 1 }
            )

            Button {
                hapticTick &+= 1
                Task { await createClient() }
            } label: {
                HStack(spacing: 8) {
                    if isCreating {
                        ProgressView().tint(theme.onPrimary)
                    }
                    Text(strings.bi("创建并生成一次性令牌", "Create & Generate One-Shot Token"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                }
                .frame(maxWidth: .infinity)
                .hoyiPrimaryTouchTarget()
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
            .disabled(isCreating)
            .accessibilityIdentifier("open_mcp_manual_create_button")
        }
    }

    private func createClient() async {
        errorMessage = nil
        isCreating = true
        defer { isCreating = false }

        let trimmed = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = trimmed.isEmpty ? strings.bi("手动 MCP 客户端", "Manual MCP Client") : trimmed
        let effectiveScopes = selectedScopes.union([.read])

        if let created = await coordinator.createManualMcpClient(clientName: effectiveName, scopes: effectiveScopes) {
            createdClient = created
        } else {
            errorMessage = coordinator.lastErrorMessage ?? strings.bi("创建失败，请重试。", "Failed to create client. Please retry.")
        }
    }
}

// MARK: - One-Shot Created Credentials Display

private struct OpenMcpCreatedCredentialsView: View {
    let created: CreatedMcpManualClient
    let copiedKind: String?
    let onCopy: (String, String) -> Void
    let onDone: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(theme.preheatAmber)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("令牌仅展示这一次", "Shown Once Only"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Text(strings.bi(
                        "请立即复制下方令牌或完整 MCP 配置 JSON。关闭页面后将无法再次查看完整明文，如需更换可吊销后重新创建。",
                        "Copy the token or full MCP JSON config now. Plaintext cannot be viewed again after closing this sheet."
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.semanticWarning)

            HoyiGroupedSection(title: strings.bi("Bearer 令牌", "Bearer Token")) {
                Text(created.rawToken)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.innerCell)
                    .accessibilityIdentifier("open_mcp_created_token_text")

                Button {
                    onCopy("token", created.rawToken)
                } label: {
                    Label(
                        copiedKind == "token"
                            ? strings.bi("已复制令牌", "Token Copied")
                            : strings.bi("复制令牌", "Copy Token"),
                        systemImage: copiedKind == "token" ? "checkmark.circle.fill" : "doc.on.doc"
                    )
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("open_mcp_copy_token_button")
            }

            HoyiGroupedSection(title: strings.bi("MCP 服务端点", "MCP Server Endpoint")) {
                Text(created.endpointURL)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    onCopy("endpoint", created.endpointURL)
                } label: {
                    Label(
                        copiedKind == "endpoint"
                            ? strings.bi("已复制端点", "Endpoint Copied")
                            : strings.bi("复制端点地址", "Copy Endpoint URL"),
                        systemImage: copiedKind == "endpoint" ? "checkmark.circle.fill" : "doc.on.doc"
                    )
                    .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            }

            HoyiGroupedSection(title: strings.bi("mcpServers.openhoyi 配置 JSON", "mcpServers.openhoyi Config JSON")) {
                Text(created.mcpConfigJSON)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(theme.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.innerCell)
                    .accessibilityIdentifier("open_mcp_created_config_json")

                Button {
                    onCopy("json", created.mcpConfigJSON)
                } label: {
                    Label(
                        copiedKind == "json"
                            ? strings.bi("已复制配置 JSON", "Config JSON Copied")
                            : strings.bi("复制 MCP 配置 JSON", "Copy MCP Config JSON"),
                        systemImage: copiedKind == "json" ? "checkmark.circle.fill" : "doc.on.doc"
                    )
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("open_mcp_copy_json_button")
            }

            Button(action: onDone) {
                Text(strings.bi("我已保存，完成关闭", "I've Saved It · Done"))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.primaryActionRadius)))
            .accessibilityIdentifier("open_mcp_manual_done_button")
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - Reusable 7-Level Scope Checklist Section & Edit Sheet

struct OpenMcpScopeChecklistSection: View {
    let title: String
    @Binding var selectedScopes: Set<OpenMcpScope>
    let idPrefix: String
    var photoWallpaper: Bool = false
    var onToggle: (() -> Void)? = nil

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HoyiGroupedSection(
            title: title,
            footer: strings.bi(
                "严禁暴露加热、启停萃取、急停或修改机器参数接口；control:* 权限受保守安全门禁保护。",
                "Heating, brew start/stop, emergency stop, and machine settings writes are never exposed; control:* scopes remain strictly safety-gated."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 8
        ) {
            VStack(spacing: 8) {
                ForEach(OpenMcpScope.allCases, id: \.self) { scope in
                    OpenMcpScopeToggleRow(
                        scope: scope,
                        isOn: Binding(
                            get: { scope == .read ? true : selectedScopes.contains(scope) },
                            set: { enabled in
                                guard scope != .read else { return }
                                if enabled {
                                    selectedScopes.insert(scope)
                                } else {
                                    selectedScopes.remove(scope)
                                }
                                onToggle?()
                            }
                        ),
                        identifier: "\(idPrefix)_\(scope.wire)",
                        photoWallpaper: photoWallpaper
                    )
                }
            }
        }
        .hoyiTypeBoundary()
    }
}

private struct OpenMcpScopeToggleRow: View {
    let scope: OpenMcpScope
    @Binding var isOn: Bool
    let identifier: String
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        let isControl = scope.isControlScope
        let shape = RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)

        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(LanUiFormatters.scopeTitle(scope, strings: strings))
                        .hoyiTypography(.auxiliary, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Text(scope.wire)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(LanUiFormatters.scopeColor(scope, theme: theme))
                    if scope == .read {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.muted)
                    }
                }
                Text(LanUiFormatters.scopeSubtitle(scope, strings: strings))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(isControl ? theme.preheatAmber : theme.switchOn)
        .disabled(scope == .read)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
        .background(
            shape.fill(isControl ? theme.warningSurface : (photoWallpaper ? theme.page.opacity(0.92) : theme.innerCellFill))
        )
        .overlay(
            shape.strokeBorder(isControl ? theme.warningBorder : Color.clear, lineWidth: isControl ? 1.25 : 0)
        )
        .accessibilityIdentifier(identifier)
        .hoyiTypeBoundary()
    }
}

/// Sheet for modifying an existing authorized MCP client's 7-level scopes (`.read` stays locked ON).
struct OpenMcpEditScopesSheet: View {
    let client: OpenMcpClientStore.ClientRecord
    let coordinator: AppLanCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var editedScopes: Set<OpenMcpScope>
    @State private var isSaving: Bool = false
    @State private var hapticTick: Int = 0

    init(client: OpenMcpClientStore.ClientRecord, coordinator: AppLanCoordinator) {
        self.client = client
        self.coordinator = coordinator
        _editedScopes = State(initialValue: client.scopes.union([.read]))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HoyiGroupedSection(title: strings.bi("客户端信息", "Client Info")) {
                        HoyiGroupedRow(
                            title: client.clientName,
                            subtitle: client.tokenPreview,
                            systemImage: "desktopcomputer"
                        ) {
                            EmptyView()
                        }
                    }

                    OpenMcpScopeChecklistSection(
                        title: strings.bi("调整已授权限", "Edit Granted Scopes"),
                        selectedScopes: $editedScopes,
                        idPrefix: "open_mcp_edit_scope",
                        onToggle: { hapticTick &+= 1 }
                    )

                    Button {
                        hapticTick &+= 1
                        isSaving = true
                        Task {
                            await coordinator.updateMcpClientScopes(
                                clientId: client.clientId,
                                scopes: editedScopes.union([.read])
                            )
                            isSaving = false
                            dismiss()
                        }
                    } label: {
                        Text(strings.bi("保存权限变更", "Save Scope Changes"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiPrimaryTouchTarget()
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                    .disabled(isSaving)
                }
                .hoyiReadableContentWidth(enabled: true)
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .background(theme.page)
            .navigationTitle(strings.bi("管理客户端权限", "Manage Client Scopes"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("取消", "Cancel")) { dismiss() }
                        .hoyiTouchTarget()
                }
            }
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }
}
