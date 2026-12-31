import HoyiData
import HoyiNetwork
import HoyiPresentation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UTF-8 Visualizer Shot JSON `FileDocument` for local Files export.
struct ShotJsonFileDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]

    var content: String

    init(content: String) {
        self.content = content
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.content = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(content.utf8))
    }
}

/// Visualizer.coffee direct upload & standard Shot JSON local export workbench.
/// - Stores Basic Auth credentials exclusively inside `CredentialVault` (Keychain in `.live`),
///   never written to backup ZIPs, preferences, or logs.
/// - In `.mock` sandbox mode, simulates upload locally without issuing any outbound HTTP traffic.
struct VisualizerUploadSheet: View {
    @Bindable var store: AppShellStore
    let entry: ShotHistoryEntry
    let samples: [ShotPoint]
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var usernameDraft: String = ""
    @State private var passwordDraft: String = ""
    @State private var isUploading: Bool = false
    @State private var uploadResult: VisualizerUploadResult?
    @State private var feedbackMessage: String?
    @State private var feedbackIsError: Bool = false
    @State private var jsonDocument: ShotJsonFileDocument?
    @State private var showingJsonExporter: Bool = false
    @State private var hapticSuccessTrigger: Int = 0
    @State private var hapticErrorTrigger: Int = 0

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var payloadInput: VisualizerShotPayloadInput {
        store.buildVisualizerPayloadInput(entry: entry, samples: samples)
    }

    private var dateSlug: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date(timeIntervalSince1970: Double(entry.startedAtMs) / 1_000.0))
    }

    private var jsonBaseFilename: String {
        "openhoyi-shot-\(dateSlug)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if store.runtimeMode == .mock {
                        mockSandboxBanner.hoyiTypeBoundary()
                    }

                    if let feedbackMessage {
                        feedbackBanner(message: feedbackMessage, isError: feedbackIsError)
                    }

                    if let uploadResult {
                        uploadSuccessCard(uploadResult).hoyiTypeBoundary()
                    }

                    payloadSummaryCard.hoyiTypeBoundary()
                    localJsonExportCard.hoyiTypeBoundary()
                    credentialsAndUploadCard.hoyiTypeBoundary()
                }
                .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.top, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.bottom, 28)
                .hoyiReadableContentWidth(enabled: true)
            }
            .hoyiTypeBoundary()
            .background(isPhotoWallpaper ? theme.page.opacity(0.92) : theme.page)
            .navigationTitle("Visualizer.coffee")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("share_workbench_close")) {
                        if let onDismiss {
                            onDismiss()
                        } else {
                            dismiss()
                        }
                    }
                    .frame(minWidth: 48, minHeight: 48)
                }
            }
            .onAppear {
                store.refreshVisualizerCredentialPresence()
                if usernameDraft.isEmpty, let savedUser = store.visualizerUsernameHint {
                    usernameDraft = savedUser
                }
            }
            .hoyiHaptic(.success, trigger: hapticSuccessTrigger)
            .hoyiHaptic(.error, trigger: hapticErrorTrigger)
            .fileExporter(
                isPresented: $showingJsonExporter,
                document: jsonDocument,
                contentType: .json,
                defaultFilename: jsonBaseFilename
            ) { result in
                switch result {
                case .success:
                    feedbackMessage = strings.bi(
                        "已导出标准 Shot JSON · \(jsonBaseFilename).json",
                        "Exported Shot JSON · \(jsonBaseFilename).json"
                    )
                    feedbackIsError = false
                    hapticSuccessTrigger &+= 1
                case .failure(let error):
                    feedbackMessage = error.localizedDescription
                    feedbackIsError = true
                    hapticErrorTrigger &+= 1
                }
            }
        }
        .hoyiTypeBoundary()
    }

    // MARK: - Sections

    private var mockSandboxBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.preheatAmber)
                .padding(.top, 1)
            Text(strings.bi(
                "Mock 沙盒模式：点击直传 Visualizer.coffee 将在本地模拟成功并生成示例链接，不会发起任何外网请求。",
                "Mock sandbox mode: direct upload simulates success locally without making any outbound network request."
            ))
            .hoyiTypography(.auxiliary, weightOverride: 500)
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
    }

    private func feedbackBanner(message: String, isError: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isError ? theme.alarm : theme.success)
            Text(message)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .hoyiSurface(isError ? .semanticAlarm : .card, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
    }

    private func uploadSuccessCard(_ result: VisualizerUploadResult) -> some View {
        HoyiGroupedSection(
            title: result.isSimulatedMock
                ? strings.bi("Mock 本地模拟直传成功", "Mock Simulated Upload Succeeded")
                : strings.bi("已上传至 Visualizer.coffee", "Uploaded to Visualizer.coffee"),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 10
        ) {
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi("分享链接", "Share Link"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                Text(verbatim: result.shareURL.absoluteString)
                    .hoyiTypography(.auxiliary, weightOverride: 550)
                    .foregroundStyle(theme.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)

            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = result.shareURL.absoluteString
                    feedbackMessage = strings.bi("已复制 Visualizer 分享链接", "Copied Visualizer share URL")
                    feedbackIsError = false
                    hapticSuccessTrigger &+= 1
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 14, weight: .medium))
                        Text(strings.bi("复制链接", "Copy Link"))
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("visualizer_copy_link_button")

                ShareLink(item: result.shareURL) {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .medium))
                        Text(strings.bi("系统分享", "Share"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    }
                    .foregroundStyle(theme.onPrimary)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(
                        RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                            .fill(theme.primary)
                    )
                }
            }
        }
    }

    private var payloadSummaryCard: some View {
        let input = payloadInput
        let enjoyment = VisualizerShotSerializer.enjoymentScore(fromRating: input.journalNotes?.rating)
        let hasNet = samples.contains { $0.beverageHundredthsGram != nil }
        let finalWeightText: String = {
            if let net = samples.reversed().compactMap(\.beverageHundredthsGram).first {
                return String(format: "%.1f g (%@)", Double(net) / 100.0, strings.bi("净液重", "Net"))
            }
            if let raw = entry.weightHundredthsGram {
                return String(format: "%.1f g", Double(raw) / 100.0)
            }
            return "—"
        }()

        return HoyiGroupedSection(
            title: strings.bi("单杯导出数据摘要", "Shot Payload Summary"),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 8
        ) {
            summaryRow(label: strings.bi("曲线名称", "Curve"), value: input.curveTitle)
            HoyiHairlineDivider()
            summaryRow(label: strings.bi("10Hz 遥测采样点", "Telemetry Samples"), value: "\(samples.count)")
            HoyiHairlineDivider()
            summaryRow(label: strings.bi("出液重量", "Yield Weight"), value: finalWeightText)
            if hasNet {
                HoyiInlineFooterNote(text: strings.bi("优先导出已核对的净液重 sidecar 序列", "Using net beverage weight sidecar series"))
            }
            if let beanName = input.journalNotes?.beanName, !beanName.isEmpty {
                HoyiHairlineDivider()
                summaryRow(label: strings.bi("关联豆种", "Bean"), value: beanName)
            }
            if let grind = input.journalNotes?.grind, !grind.isEmpty {
                HoyiHairlineDivider()
                summaryRow(label: strings.bi("研磨度", "Grind"), value: grind)
            }
            if let rating = input.journalNotes?.rating, let enjoyment {
                HoyiHairlineDivider()
                summaryRow(
                    label: "espresso_enjoyment",
                    value: "\(enjoyment)/100 (\(rating)/5)"
                )
            }
        }
    }

    private func summaryRow(label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.muted)
            Spacer(minLength: 8)
            Text(verbatim: value)
                .hoyiTypography(.auxiliary, weightOverride: 550)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(minHeight: 28)
    }

    private var localJsonExportCard: some View {
        HoyiGroupedSection(
            title: strings.bi("本地导出 Shot JSON", "Local Shot JSON Export"),
            footer: strings.bi(
                "生成标准 Visualizer v2 Shot JSON，可离线保存至“文件”或手动导入第三方分析工具。",
                "Generates standard Visualizer v2 Shot JSON for offline storage or third-party import."
            ),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 8
        ) {
            Button {
                triggerJsonExport()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 14, weight: .medium))
                    Text(strings.bi("导出 .json 文件", "Export .json File"))
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .disabled(samples.isEmpty)
            .accessibilityIdentifier("visualizer_export_json_button")
        }
    }

    private var credentialsAndUploadCard: some View {
        HoyiGroupedSection(
            title: strings.bi("直传 Visualizer.coffee（Basic Auth）", "Direct Upload to Visualizer.coffee"),
            footer: strings.bi(
                "账号密码仅存于本机钥匙串（CredentialVault），严格排除在备份 ZIP、日志及同步目录之外。",
                "Credentials are stored strictly in local Keychain (CredentialVault) and excluded from backup ZIPs, logs, and sync."
            ),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 10
        ) {
            if store.visualizerHasCredentials, let savedUser = store.visualizerUsernameHint {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.success)
                    Text(verbatim: savedUser)
                        .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(role: .destructive) {
                        clearCredentials()
                    } label: {
                        Text(strings.bi("清除凭证", "Clear"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiDestructive(prominent: false, shape: .capsule))
                    .accessibilityIdentifier("visualizer_clear_credentials_button")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(strings.bi("Visualizer 邮箱 / 用户名", "Visualizer Email / Username"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                TextField("you@example.com", text: $usernameDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.emailAddress)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)
                    .accessibilityIdentifier("visualizer_username_field")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(strings.bi("密码", "Password"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                SecureField(
                    store.visualizerHasCredentials
                        ? strings.bi("已保存在钥匙串（留空则沿用已存密码）", "Saved in Keychain (leave blank to reuse)")
                        : strings.bi("输入 Visualizer 密码", "Enter Visualizer password"),
                    text: $passwordDraft
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)
                .accessibilityIdentifier("visualizer_password_field")
            }

            HStack(spacing: 10) {
                Button {
                    saveCredentials()
                } label: {
                    Text(strings.bi("保存凭证", "Save Credentials"))
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(usernameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || passwordDraft.isEmpty)
                .accessibilityIdentifier("visualizer_save_credentials_button")

                Button {
                    Task { await performUpload() }
                } label: {
                    HStack(spacing: 6) {
                        if isUploading {
                            ProgressView().tint(theme.onPrimary)
                        } else {
                            Image(systemName: "icloud.and.arrow.up")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        Text(isUploading
                            ? strings.bi("上传中…", "Uploading…")
                            : strings.bi("直传 Visualizer", "Upload Shot"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                .disabled(isUploading || samples.isEmpty)
                .accessibilityIdentifier("visualizer_upload_button")
            }
        }
    }

    // MARK: - Actions

    private func triggerJsonExport() {
        do {
            let json = try VisualizerShotSerializer.serializeJSONString(payloadInput)
            jsonDocument = ShotJsonFileDocument(content: json)
            showingJsonExporter = true
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
            hapticErrorTrigger &+= 1
        }
    }

    private func saveCredentials() {
        if let err = store.saveVisualizerCredentials(username: usernameDraft, password: passwordDraft) {
            feedbackMessage = err
            feedbackIsError = true
            hapticErrorTrigger &+= 1
        } else {
            passwordDraft = ""
            feedbackMessage = strings.bi("凭证已安全保存至本机钥匙串", "Credentials saved securely in Keychain")
            feedbackIsError = false
            hapticSuccessTrigger &+= 1
        }
    }

    private func clearCredentials() {
        if let err = store.clearVisualizerCredentials() {
            feedbackMessage = err
            feedbackIsError = true
            hapticErrorTrigger &+= 1
        } else {
            passwordDraft = ""
            feedbackMessage = strings.bi("已从本机钥匙串清除 Visualizer 凭证", "Cleared Visualizer credentials from Keychain")
            feedbackIsError = false
            hapticSuccessTrigger &+= 1
        }
    }

    private func performUpload() async {
        // Persist newly entered credentials first if provided in live mode
        let trimmedUser = usernameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedUser.isEmpty && !passwordDraft.isEmpty {
            if let err = store.saveVisualizerCredentials(username: trimmedUser, password: passwordDraft) {
                feedbackMessage = err
                feedbackIsError = true
                hapticErrorTrigger &+= 1
                return
            }
            passwordDraft = ""
        }

        isUploading = true
        feedbackMessage = nil
        defer { isUploading = false }

        do {
            let result = try await store.uploadShotToVisualizer(entry: entry, samples: samples)
            uploadResult = result
            feedbackMessage = result.isSimulatedMock
                ? strings.bi("Mock 本地模拟直传成功（未发起外网请求）", "Mock upload simulated locally (zero network traffic)")
                : strings.bi("上传成功，已获取 Visualizer 分享链接", "Upload complete; Visualizer share link ready")
            feedbackIsError = false
            hapticSuccessTrigger &+= 1
        } catch let error as VisualizerUploadError {
            feedbackMessage = error.description
            feedbackIsError = true
            hapticErrorTrigger &+= 1
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
            hapticErrorTrigger &+= 1
        }
    }
}
