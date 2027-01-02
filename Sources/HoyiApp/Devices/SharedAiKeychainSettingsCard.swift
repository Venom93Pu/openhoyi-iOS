import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI

/// Opt-in shared iCloud Keychain AI credential bridge settings card rendered under
/// Settings -> HOYI.AI (`AppSettingsM1View`).
///
/// Safety & layout invariants:
/// - Default OFF for open-source / free self-signed builds (`ThisDeviceOnly` local Keychain intact).
/// - Surfaces a `.interactiveDismissDisabled(true)` modal conflict sheet whenever enabling sync
///   discovers differing non-empty API keys in local vs shared slots (never silently overwrites).
/// - Toggling OFF copies active keys locally and NEVER deletes keys from the shared group.
/// - Non-generic shallow SwiftUI view tree with `.hoyiTypeBoundary()` and `>= 48×48pt` hit targets.
struct SharedAiKeychainSettingsCard: View {
    @Bindable var store: AppShellStore
    var photoWallpaper: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var pendingConflicts: [SharedAiKeyConflict] = []
    @State private var showingConflictSheet: Bool = false
    @State private var isUpdating: Bool = false
    @State private var statusNotice: String?
    @State private var statusWarning: Bool = false
    @State private var hapticTick: Int = 0

    private var availability: SharedAiKeychainAvailability {
        SharedAiKeychainAvailability.evaluate()
    }

    private var isMockMode: Bool {
        store.runtimeMode == .mock
    }

    private var isKeychainBackendReady: Bool {
        !isMockMode
            && availability.isAvailable
            && (store.aiCoordinator?.keyStore.isSharedKeychainBackendConfigured == true)
    }

    private var isSharedSyncEnabled: Bool {
        _ = store.sharedAiKeychainSyncRevision
        guard isKeychainBackendReady else { return false }
        return store.aiCoordinator?.keyStore.isSharedKeychainSyncEnabled == true
    }

    var body: some View {
        HoyiGroupedSection(
            title: strings.bi("跨应用 AI 凭据共享", "Shared AI Credentials"),
            footer: strings.bi(
                "开启后，本机与同账号下的 BeanHub 通过 iCloud 钥匙串安全共享 AI 服务商 API Key；若远端更换密钥或接口地址，自动单杯点评授权将自动失效以保护隐私。",
                "When enabled, AI provider API keys are securely shared with BeanHub via iCloud Keychain under your Apple ID. Remote key or endpoint changes automatically revoke automatic shot review consent until re-confirmed."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 10,
            titleAccessibilityIdentifier: "settings_ai_shared_keychain_section"
        ) {
            if isMockMode {
                HoyiInlineFooterNote(
                    text: strings.bi(
                        "模拟沙盒模式下已隔离本机钥匙串，不会访问共享 iCloud 钥匙串。",
                        "Demo Sandbox isolates credentials in memory and will not access shared iCloud Keychain."
                    ),
                    warning: true
                )
            } else if !availability.isAvailable {
                HoyiInlineFooterNote(
                    text: strings.bi(
                        "当前构建为本机独立钥匙串模式。如需与 BeanHub 自动共享 AI 密钥，请使用已配置共享钥匙串组的个人付费开发者签名重新构建。",
                        "This build uses private on-device Keychain storage. To share AI API keys with BeanHub via iCloud Keychain, build with a paid Apple Developer shared Keychain Access Group."
                    )
                )
            }

            HoyiGroupedRow(
                title: strings.bi("与 BeanHub 共享 AI 服务商（iCloud 钥匙串）", "Share AI Providers with BeanHub (iCloud Keychain)"),
                subtitle: isSharedSyncEnabled
                    ? strings.bi("已开启 · 密钥通过共享 iCloud 钥匙串同步", "Enabled · API keys sync via shared iCloud Keychain")
                    : strings.bi("默认关闭 · 密钥仅存于本机私有钥匙串", "Off by default · Keys stay in this device's private Keychain"),
                systemImage: "key.icloud"
            ) {
                Toggle("", isOn: Binding(
                    get: { isSharedSyncEnabled },
                    set: { wantsOn in
                        hapticTick &+= 1
                        handleToggleChanged(wantsOn)
                    }
                ))
                .labelsHidden()
                .tint(theme.switchOn)
                .disabled(!isKeychainBackendReady || isUpdating)
                .accessibilityLabel(strings.bi("与 BeanHub 共享 AI 服务商", "Share AI Providers with BeanHub"))
                .accessibilityIdentifier("settings_ai_shared_keychain_toggle")
            }

            if let statusNotice {
                HoyiInlineFooterNote(text: statusNotice, warning: statusWarning)
            }
        }
        .hoyiHaptic(.selection, trigger: hapticTick)
        .sheet(isPresented: $showingConflictSheet) {
            SharedAiKeyConflictResolutionSheet(
                conflicts: pendingConflicts,
                profileDisplayNames: profileDisplayNamesMap,
                localeIdentifier: store.language.rawValue,
                isSubmitting: isUpdating,
                onConfirm: { decisions in
                    handleConfirmConflictResolutions(decisions)
                },
                onCancel: {
                    pendingConflicts = []
                    showingConflictSheet = false
                    statusWarning = false
                    statusNotice = strings.bi(
                        "已取消开启共享，本机与共享钥匙串中的现有密钥均未被修改。",
                        "Cancelled enabling shared Keychain. Neither local nor shared keys were modified."
                    )
                }
            )
            .presentationDetents([.medium, .large])
            .interactiveDismissDisabled(true)
            .hoyiTypeBoundary()
        }
        .hoyiTypeBoundary()
    }

    private var profileDisplayNamesMap: [String: String] {
        var map: [String: String] = [:]
        for profile in store.aiCoordinator?.profiles ?? [] {
            map[profile.id] = profile.name
        }
        return map
    }

    private func handleToggleChanged(_ wantsOn: Bool) {
        guard isKeychainBackendReady, !isUpdating else { return }
        statusNotice = nil
        statusWarning = false
        isUpdating = true

        Task { @MainActor in
            defer { isUpdating = false }
            if wantsOn {
                do {
                    let conflicts = try await store.enableSharedAiKeychainSync()
                    if conflicts.isEmpty {
                        statusWarning = false
                        statusNotice = strings.bi(
                            "已开启跨应用共享 iCloud 钥匙串。",
                            "Shared iCloud Keychain sync enabled."
                        )
                    } else {
                        pendingConflicts = conflicts
                        showingConflictSheet = true
                    }
                } catch {
                    statusWarning = true
                    statusNotice = strings.bi(
                        "未能开启共享 iCloud 钥匙串，请确认系统已登录 iCloud 且签名权限有效。",
                        "Could not enable shared iCloud Keychain. Verify iCloud sign-in and Keychain entitlements."
                    )
                }
            } else {
                do {
                    let copied = try await store.disableSharedAiKeychainSync()
                    statusWarning = false
                    statusNotice = copied.isEmpty
                        ? strings.bi(
                            "已关闭共享并切回本机私有钥匙串，共享组中的密钥未被删除。",
                            "Sharing disabled and switched back to local private Keychain. Shared Keychain items were preserved."
                        )
                        : strings.bi(
                            "已关闭共享：已将 \(copied.count) 个生效密钥无损拷贝回本机私有钥匙串，共享钥匙串中的密钥已完整保留（不影响 BeanHub）。",
                            "Sharing disabled: copied \(copied.count) active key(s) to this device's private Keychain and left shared Keychain intact for BeanHub."
                        )
                } catch {
                    statusWarning = true
                    statusNotice = strings.bi(
                        "关闭共享时未能完成本地拷贝，请重试。",
                        "Failed to copy active keys locally while disabling sharing. Please try again."
                    )
                }
            }
        }
    }

    private func handleConfirmConflictResolutions(
        _ decisions: [String: SharedAiKeyConflictResolution]
    ) {
        guard !isUpdating else { return }
        isUpdating = true
        Task { @MainActor in
            defer { isUpdating = false }
            do {
                let rotated = try await store.resolveSharedAiKeychainConflicts(decisions)
                pendingConflicts = []
                showingConflictSheet = false
                statusWarning = false
                if rotated.isEmpty {
                    statusNotice = strings.bi(
                        "冲突已按您的选择完成合并，共享 iCloud 钥匙串已开启。",
                        "Conflicts resolved and shared iCloud Keychain sync enabled."
                    )
                } else {
                    statusNotice = strings.bi(
                        "冲突已合并并开启共享。因有 \(rotated.count) 个服务商改用了共享密钥，如已开启自动单杯点评请重新确认授权。",
                        "Conflicts resolved and sharing enabled. \(rotated.count) provider(s) switched to shared keys; re-confirm automatic shot review if needed."
                    )
                }
            } catch {
                statusWarning = true
                statusNotice = strings.bi(
                    "请为每一项冲突明确选择保留本机或共享密钥。",
                    "Please choose Keep Local or Keep Shared for every conflicting provider."
                )
            }
        }
    }
}

// MARK: - Conflict Resolution Modal Sheet (Non-Generic, Interactive Dismiss Disabled)

private struct SharedAiKeyConflictResolutionSheet: View {
    let conflicts: [SharedAiKeyConflict]
    let profileDisplayNames: [String: String]
    let localeIdentifier: String
    let isSubmitting: Bool
    let onConfirm: ([String: SharedAiKeyConflictResolution]) -> Void
    let onCancel: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var selections: [String: SharedAiKeyConflictResolution] = [:]

    private var allConflictsResolved: Bool {
        !conflicts.isEmpty && conflicts.allSatisfy { selections[$0.profileId] != nil }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(
                        strings.bi(
                            "检测到以下 AI 服务商在本机与共享 iCloud 钥匙串中存在不同的 API Key。为避免静默覆盖，请逐项确认保留哪一端：",
                            "The providers below have different API keys locally and in shared iCloud Keychain. Choose which key to keep for each provider—nothing is overwritten automatically:"
                        )
                    )
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                    ForEach(conflicts) { conflict in
                        SharedAiKeyConflictRowCard(
                            conflict: conflict,
                            displayName: profileDisplayNames[conflict.profileId] ?? conflict.profileId,
                            localeIdentifier: localeIdentifier,
                            selection: selections[conflict.profileId],
                            onSelect: { choice in
                                selections[conflict.profileId] = choice
                            }
                        )
                        .hoyiTypeBoundary()
                    }

                    HoyiInlineFooterNote(
                        text: strings.bi(
                            "选择“保留共享密钥”会轮转该服务商的本机凭据版本，既有的自动单杯点评授权需要重新确认。",
                            "Choosing Keep Shared rotates that provider's local credential epoch and requires re-confirming automatic shot review."
                        )
                    )
                }
                .padding(16)
            }
            .background(theme.page.ignoresSafeArea())
            .navigationTitle(strings.bi("确认 AI 密钥冲突", "Resolve Key Conflicts"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("取消", "Cancel")) {
                        onCancel()
                    }
                    .disabled(isSubmitting)
                    .frame(minWidth: 48, minHeight: 48)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onConfirm(selections)
                    } label: {
                        Text(strings.bi("应用并开启", "Apply & Enable"))
                            .fontWeight(.semibold)
                    }
                    .disabled(!allConflictsResolved || isSubmitting)
                    .frame(minWidth: 48, minHeight: 48)
                }
            }
        }
        .interactiveDismissDisabled(true)
        .hoyiTypeBoundary()
    }
}

private struct SharedAiKeyConflictRowCard: View {
    let conflict: SharedAiKeyConflict
    let displayName: String
    let localeIdentifier: String
    let selection: SharedAiKeyConflictResolution?
    let onSelect: (SharedAiKeyConflictResolution) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var sharedIsNewer: Bool {
        guard let sharedTs = conflict.sharedKeyUpdatedAtMs else { return false }
        guard let localTs = conflict.localKeyUpdatedAtMs else { return true }
        return sharedTs > localTs
    }

    private var localIsNewer: Bool {
        guard let localTs = conflict.localKeyUpdatedAtMs else { return false }
        guard let sharedTs = conflict.sharedKeyUpdatedAtMs else { return true }
        return localTs > sharedTs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .hoyiTypography(.auxiliary, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Text(verbatim: conflict.profileId)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            VStack(spacing: 8) {
                optionButton(
                    title: strings.bi("保留共享密钥", "Keep Shared Key"),
                    maskedHint: conflict.sharedMaskedHint,
                    updatedAtMs: conflict.sharedKeyUpdatedAtMs,
                    isNewer: sharedIsNewer,
                    isSelected: selection == .keepShared,
                    accessibilityId: "shared_key_conflict_\(conflict.profileId)_keep_shared"
                ) {
                    onSelect(.keepShared)
                }

                optionButton(
                    title: strings.bi("保留本机密钥", "Keep Local Key"),
                    maskedHint: conflict.localMaskedHint,
                    updatedAtMs: conflict.localKeyUpdatedAtMs,
                    isNewer: localIsNewer,
                    isSelected: selection == .keepLocal,
                    accessibilityId: "shared_key_conflict_\(conflict.profileId)_keep_local"
                ) {
                    onSelect(.keepLocal)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.cardRadius)
        .hoyiTypeBoundary()
    }

    private func optionButton(
        title: String,
        maskedHint: String,
        updatedAtMs: Int64?,
        isNewer: Bool,
        isSelected: Bool,
        accessibilityId: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isSelected ? theme.primary : theme.muted)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .hoyiTypography(.auxiliary, weightOverride: 550)
                            .foregroundStyle(theme.ink)
                        if isNewer {
                            Text(strings.bi("较新", "Newer"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.primary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule(style: .continuous).fill(theme.primary.opacity(theme.isDark ? 0.22 : 0.12)))
                        }
                    }

                    HStack(spacing: 8) {
                        Text(verbatim: maskedHint)
                            .hoyiTypography(.caption, weightOverride: 500)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                        if let updatedAtMs, updatedAtMs > 0 {
                            Text(verbatim: formatDate(updatedAtMs))
                                .hoyiTypography(.caption)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                        }
                    }
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .fill(isSelected ? theme.primary.opacity(theme.isDark ? 0.18 : 0.10) : theme.innerCellFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .strokeBorder(isSelected ? theme.primary : theme.cardBorderStroke, lineWidth: isSelected ? 1.2 : 0.5)
            )
        }
        .buttonStyle(.plain)
        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        .accessibilityIdentifier(accessibilityId)
    }

    private func formatDate(_ epochMs: Int64) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: localeIdentifier)
        return formatter.string(from: Date(timeIntervalSince1970: Double(epochMs) / 1_000.0))
    }
}
