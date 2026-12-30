import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI
import UIKit

/// Bottom composer dock designed for `.safeAreaInset(edge: .bottom)` so the software keyboard
/// lifts input, attachments, and OCR confirmation cleanly with zero occlusion.
///
/// Key capabilities:
/// - Automatically hides the horizontal quick-template chip bar (`ai_template_chip_<key>`) while
///   the software keyboard is visible to protect transcript reading area on iPhone 18 Pro Max.
/// - Hardware keyboard `Enter` sends and `Shift+Enter` inserts a newline while strictly respecting
///   Chinese/CJK IME composition (`markedTextRange != nil`).
/// - `+` attachment menu (`ai_composer_attach_button`) offers Camera / Photo Library / Document,
///   disabling Camera & Photo Library with a clear explanation whenever `supportsVision == false`.
/// - Enforces `>= 48×48pt` hit targets across input, `+`, send/stop, templates, and remove badges.
struct AiComposerDockView: View {
    @Bindable var viewModel: AiChatViewModel
    let showOcrStrip: Bool
    let onOpenProviderManager: (() -> Void)?

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiFontScale) private var fontScale
    @Environment(\.hoyiLanguage) private var language
    @Environment(\.hoyiIsNarrow) private var isNarrow

    @State private var isInputFocused: Bool = false
    @State private var isSoftwareKeyboardVisible: Bool = false
    @State private var inputContentHeight: CGFloat = 44
    @State private var actionHapticTick: Int = 0

    init(
        viewModel: AiChatViewModel,
        showOcrStrip: Bool = true,
        onOpenProviderManager: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.showOcrStrip = showOcrStrip
        self.onOpenProviderManager = onOpenProviderManager
    }

    var body: some View {
        VStack(spacing: 0) {
            HoyiHairlineDivider()

            VStack(alignment: .leading, spacing: 8) {
                if let notice = activeComposerNotice {
                    composerNoticeBanner(notice)
                        .hoyiTypeBoundary()
                }

                if let shotLabel = viewModel.contextShotLabel(zh: language == .chinese) {
                    contextShotScopePill(label: shotLabel)
                        .hoyiTypeBoundary()
                }

                if showOcrStrip && !viewModel.documentDrafts.isEmpty {
                    AiOcrConfirmStripView(
                        documentDrafts: viewModel.documentDrafts,
                        isExtracting: viewModel.isExtractingDocument,
                        onConfirmCloudOcr: { id in
                            Task { await viewModel.confirmCloudOcr(attachmentId: id) }
                        },
                        onExtractLocally: { id in
                            Task { await viewModel.extractDocumentLocally(attachmentId: id) }
                        },
                        onRemoveAttachment: { id in
                            Task { await viewModel.removeDraftAttachment(id: id) }
                        }
                    )
                }

                if !viewModel.draftAttachments.isEmpty {
                    attachmentDraftChipsStrip
                        .hoyiTypeBoundary()
                }

                if !isSoftwareKeyboardVisible && !viewModel.isStreaming {
                    quickTemplateStrip
                        .hoyiTypeBoundary()
                }

                composerInputBar
            }
            .padding(.horizontal, isNarrow ? 10 : 16)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
        .hoyiChromeMaterial(photoWallpaper: false, edges: .bottom)
        .hoyiHaptic(.softImpact, trigger: actionHapticTick)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { notification in
            let endFrame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            // Only collapse quick-template strip when a real on-screen software keyboard appears
            // (ignoring compact hardware-keyboard shortcut bars on iPad).
            if endFrame.height >= 140 {
                withAnimation(HoyiMotion.quickFade) {
                    isSoftwareKeyboardVisible = true
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(HoyiMotion.quickFade) {
                isSoftwareKeyboardVisible = false
            }
        }
        .sheet(item: $viewModel.activePicker) { pickerKind in
            pickerSheetContent(for: pickerKind)
        }
        .hoyiTypeBoundary()
    }

    // MARK: - Composer Notice Banner (Vision Block / Picker / Missing Key Guidance)

    private var activeComposerNotice: String? {
        if let notice = viewModel.composerNoticeMessage, !notice.isEmpty {
            return notice
        }
        if viewModel.hasVisionBlockedImageDrafts {
            return strings.bi(
                "当前所选模型不支持图片识别。请移除待发送图片，或切换至支持视觉的模型后再发送。",
                "The active model does not support images. Remove attached photos or switch to a vision-capable model."
            )
        }
        return nil
    }

    private func composerNoticeBanner(_ text: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.preheatAmber)

            Text(text)
                .hoyiTypography(.caption)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            if let onOpenProviderManager, viewModel.hasVisionBlockedImageDrafts {
                Button {
                    onOpenProviderManager()
                } label: {
                    Text(strings.bi("切换模型", "Switch"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 10)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .capsule))
            } else if viewModel.composerNoticeMessage != nil {
                Button {
                    viewModel.composerNoticeMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.muted)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiChrome())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .hoyiSurface(.semanticWarning, cornerRadius: 12)
    }

    // MARK: - Scoped Shot Context Pill

    private func contextShotScopePill(label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.pressure)

            Text(strings.bi("聚焦单杯：\(label)", "Focused shot: \(label)"))
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Button {
                actionHapticTick &+= 1
                viewModel.clearContextShotScope()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.muted)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiChrome())
            .accessibilityLabel(strings.bi("取消单杯聚焦", "Clear focused shot"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(minHeight: 40)
        .hoyiSurface(.innerCell, cornerRadius: 12)
    }

    // MARK: - Staged Attachment Chips

    private var attachmentDraftChipsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(viewModel.draftAttachments) { attachment in
                    attachmentDraftChip(attachment)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func attachmentDraftChip(_ attachment: AiPreparedAttachment) -> some View {
        let isVisionBlocked = attachment.kind == .image && !viewModel.supportsVision
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file)

        return HStack(spacing: 6) {
            Image(systemName: attachmentIconName(attachment))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isVisionBlocked ? theme.preheatAmber : theme.pressure)

            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.displayName)
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                    .frame(maxWidth: 160, alignment: .leading)

                Text(attachmentSubtitle(attachment, sizeText: sizeText, isVisionBlocked: isVisionBlocked))
                    .hoyiTypography(.caption, weightOverride: 400, singleLine: true)
                    .foregroundStyle(isVisionBlocked ? theme.preheatAmber : theme.muted)
            }

            Button {
                actionHapticTick &+= 1
                Task { await viewModel.removeDraftAttachment(id: attachment.id) }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.muted)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiChrome())
            .accessibilityIdentifier("ai_attachment_remove_\(attachment.id)")
            .accessibilityLabel(
                strings.bi("移除附件 \(attachment.displayName)", "Remove attachment \(attachment.displayName)")
            )
        }
        .padding(.leading, 10)
        .padding(.trailing, 2)
        .hoyiSurface(isVisionBlocked ? .semanticWarning : .innerCell, cornerRadius: 12)
    }

    // MARK: - Horizontal Quick-Template Strip (Hidden When Soft Keyboard Shows)

    private var quickTemplateStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(viewModel.quickTemplates) { template in
                    let blockedByVision = template.requiresVision && !viewModel.supportsVision
                    Button {
                        actionHapticTick &+= 1
                        viewModel.applyQuickTemplate(template, language: language)
                    } label: {
                        HStack(spacing: 5) {
                            if template.requiresVision {
                                Image(systemName: blockedByVision ? "eye.slash" : "viewfinder")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            Text(language == .chinese ? template.titleZh : template.titleEn)
                                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        }
                        .foregroundStyle(blockedByVision ? theme.muted : theme.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.innerCellFill)
                        )
                        .opacity(blockedByVision ? 0.65 : 1.0)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiChrome())
                    .accessibilityIdentifier("ai_template_chip_\(template.id)")
                }
            }
        }
    }

    // MARK: - Main Input Row (+ Menu / IME-Safe Input / Send-Stop)

    private var composerInputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            attachMenuButton

            ZStack(alignment: .leading) {
                if viewModel.draftText.isEmpty {
                    Text(inputPlaceholder)
                        .hoyiTypography(.body)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .allowsHitTesting(false)
                }

                AiHardwareKeyboardTextView(
                    text: $viewModel.draftText,
                    measuredHeight: $inputContentHeight,
                    isFocused: $isInputFocused,
                    fontSize: HoyiFontPolicy.scaledPointSize(base: HoyiTextRole.body.spec.sizePt, scale: fontScale),
                    language: language,
                    textColor: UIColor(theme.ink),
                    tintColor: UIColor(theme.pressure),
                    isEditable: !viewModel.isStreaming,
                    accessibilityId: "ai_composer_input",
                    onSubmit: {
                        guard viewModel.canSend else { return }
                        actionHapticTick &+= 1
                        Task { await viewModel.sendCurrentDraft() }
                    }
                )
                .frame(height: clampedInputHeight)
            }
            .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
            .hoyiSurface(.inputField, cornerRadius: 16)

            sendOrStopButton
        }
    }

    private var clampedInputHeight: CGFloat {
        min(max(inputContentHeight, 44), 128)
    }

    private var inputPlaceholder: String {
        if viewModel.isStreaming {
            return strings.bi("正在回复中…", "Responding…")
        }
        if viewModel.supportsVision {
            return strings.bi("问 HOYI.AI 萃取、曲线、豆仓或附截图…", "Ask HOYI.AI about shots, curves, beans, or photos…")
        }
        return strings.bi("问 HOYI.AI 萃取、曲线、豆仓或附文档…", "Ask HOYI.AI about shots, curves, beans, or docs…")
    }

    private var attachMenuButton: some View {
        Menu {
            if !viewModel.supportsVision {
                Section(
                    strings.bi(
                        "当前模型为纯文本模式，拍照与相册已停用；可切换支持视觉的模型，或附加文档进行文字提取。",
                        "Current model is text-only; Camera and Photo Library are disabled. Switch to a vision model or attach a document."
                    )
                ) {
                    cameraMenuButton
                    photoLibraryMenuButton
                }
            } else {
                cameraMenuButton
                photoLibraryMenuButton
            }

            Button {
                viewModel.openPicker(.document, language: language)
            } label: {
                Label(
                    strings.bi("选择文档或文本（PDF / DOCX / PPTX / TXT）", "Choose Document or Text"),
                    systemImage: "doc.text"
                )
            }
            .disabled(!viewModel.canAddMoreAttachments)

            if viewModel.isMockMode {
                Divider()
                Button {
                    actionHapticTick &+= 1
                    Task { await viewModel.stageMockDemoDocument() }
                } label: {
                    Label(
                        strings.bi("附加示例 PDF（演示文字提取）", "Attach Sample PDF (Demo)"),
                        systemImage: "doc.badge.plus"
                    )
                }
                .disabled(!viewModel.canAddMoreAttachments)
            }
        } label: {
            Group {
                if viewModel.isImportingAttachment {
                    ProgressView()
                        .controlSize(.small)
                        .tint(theme.ink)
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(viewModel.canAddMoreAttachments ? theme.ink : theme.muted)
                }
            }
            .frame(width: 44, height: 44)
            .background(Circle().fill(theme.innerCellFill))
            .hoyiTouchTarget()
        }
        .disabled(viewModel.isStreaming || viewModel.isImportingAttachment)
        .accessibilityIdentifier("ai_composer_attach_button")
        .accessibilityLabel(strings.bi("添加图片或文档附件", "Attach photo or document"))
    }

    private var cameraMenuButton: some View {
        let cameraReady = viewModel.supportsVision
            && AiCameraPickerBridge.isCameraAvailable
            && viewModel.canAddMoreAttachments
        let title: String
        if !viewModel.supportsVision {
            title = strings.bi("拍照（当前模型不支持图片）", "Take Photo (Unsupported by model)")
        } else if !AiCameraPickerBridge.isCameraAvailable {
            title = strings.bi("拍照（当前设备不可用）", "Take Photo (Unavailable)")
        } else {
            title = strings.bi("拍照", "Take Photo")
        }
        return Button {
            viewModel.openPicker(.camera, language: language)
        } label: {
            Label(title, systemImage: "camera")
        }
        .disabled(!cameraReady)
    }

    private var photoLibraryMenuButton: some View {
        let libraryReady = viewModel.supportsVision && viewModel.canAddMoreAttachments
        let title = viewModel.supportsVision
            ? strings.bi("从相册选择图片", "Choose from Photo Library")
            : strings.bi("从相册选择（当前模型不支持图片）", "Photo Library (Unsupported by model)")
        return Button {
            viewModel.openPicker(.photoLibrary, language: language)
        } label: {
            Label(title, systemImage: "photo.on.rectangle")
        }
        .disabled(!libraryReady)
    }

    private var sendOrStopButton: some View {
        Group {
            if viewModel.isStreaming {
                Button {
                    actionHapticTick &+= 1
                    Task { await viewModel.cancelActiveTurn() }
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 44, height: 44)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiDestructive(prominent: false, shape: .circle))
                .accessibilityIdentifier("ai_composer_send_button")
                .accessibilityLabel(strings.bi("停止生成", "Stop Generating"))
            } else {
                Button {
                    actionHapticTick &+= 1
                    Task { await viewModel.sendCurrentDraft() }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .bold))
                        .frame(width: 44, height: 44)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .circle))
                .disabled(!viewModel.canSend)
                .accessibilityIdentifier("ai_composer_send_button")
                .accessibilityLabel(strings.bi("发送消息", "Send Message"))
            }
        }
    }

    // MARK: - Picker Sheet Routing

    @ViewBuilder
    private func pickerSheetContent(for kind: AiComposerPickerKind) -> some View {
        switch kind {
        case .photoLibrary:
            AiPhotoLibraryPickerBridge(
                maxSelectionCount: viewModel.remainingAttachmentSlots,
                onPickImages: { images in
                    Task { await viewModel.stagePickedImages(images) }
                },
                onError: { error in
                    viewModel.handlePickerError(error, language: language)
                },
                onCancel: {
                    viewModel.activePicker = nil
                }
            )
            .ignoresSafeArea()

        case .camera:
            AiCameraPickerBridge(
                onCaptureImage: { payload in
                    Task { await viewModel.stagePickedImages([payload]) }
                },
                onError: { error in
                    viewModel.handlePickerError(error, language: language)
                },
                onCancel: {
                    viewModel.activePicker = nil
                }
            )
            .ignoresSafeArea()

        case .document:
            AiDocumentPickerBridge(
                onPickDocument: { payload in
                    Task { await viewModel.stagePickedDocument(payload) }
                },
                onError: { error in
                    viewModel.handlePickerError(error, language: language)
                },
                onCancel: {
                    viewModel.activePicker = nil
                }
            )
            .ignoresSafeArea()
        }
    }

    // MARK: - Attachment Helpers

    private func attachmentIconName(_ attachment: AiPreparedAttachment) -> String {
        switch attachment.kind {
        case .image: return "photo"
        case .text, .ocrText: return "doc.plaintext"
        case .document: return "doc.richtext"
        }
    }

    private func attachmentSubtitle(
        _ attachment: AiPreparedAttachment,
        sizeText: String,
        isVisionBlocked: Bool
    ) -> String {
        if isVisionBlocked {
            return strings.bi("当前模型不支持图片", "Unsupported by model")
        }
        switch attachment.kind {
        case .image:
            return strings.bi("已去隐私信息 · \(sizeText)", "EXIF stripped · \(sizeText)")
        case .text, .ocrText:
            return strings.bi("文本已就绪 · \(sizeText)", "Text ready · \(sizeText)")
        case .document:
            if attachment.isReadyForSend {
                return strings.bi("文字已提取 · \(sizeText)", "Text ready · \(sizeText)")
            }
            return strings.bi("待提取文字 · \(sizeText)", "Pending extraction · \(sizeText)")
        }
    }
}

// MARK: - Hardware-Keyboard & CJK IME-Safe UITextView Wrapper

/// Multi-line composer text view handling hardware keyboard `Enter` (send) vs `Shift+Enter`
/// (newline) while strictly respecting active IME composition (`markedTextRange != nil`).
private struct AiHardwareKeyboardTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    @Binding var isFocused: Bool
    let fontSize: Double
    let language: AppLanguage
    let textColor: UIColor
    let tintColor: UIColor
    let isEditable: Bool
    let accessibilityId: String
    let onSubmit: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ComposerInputUITextView {
        let view = ComposerInputUITextView()
        view.backgroundColor = .clear
        view.isScrollEnabled = false
        view.textContainerInset = UIEdgeInsets(top: 11, left: 8, bottom: 11, right: 8)
        view.textContainer.lineFragmentPadding = 4
        view.adjustsFontForContentSizeCategory = false
        view.returnKeyType = .default
        view.keyboardDismissMode = .interactive
        view.delegate = context.coordinator
        view.accessibilityIdentifier = accessibilityId
        view.onHardwareEnter = { [weak coordinator = context.coordinator] in
            coordinator?.handleHardwareEnter()
        }
        applyStyling(to: view)
        return view
    }

    func updateUIView(_ uiView: ComposerInputUITextView, context: Context) {
        context.coordinator.parent = self
        applyStyling(to: uiView)

        if uiView.markedTextRange == nil, uiView.text != text {
            uiView.text = text
        }
        uiView.isEditable = isEditable
        uiView.accessibilityIdentifier = accessibilityId
        recalculateHeight(for: uiView)
    }

    private func applyStyling(to textView: ComposerInputUITextView) {
        let resolvedFont = HoyiTypography.uiFont(size: fontSize, weight: 400, language: language)
        if textView.font != resolvedFont {
            textView.font = resolvedFont
        }
        textView.textColor = textColor
        textView.tintColor = tintColor
    }

    private func recalculateHeight(for textView: ComposerInputUITextView) {
        let width = textView.bounds.width
        guard width > 0 else { return }
        let fitting = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let clamped = min(max(ceil(fitting.height), 44), 128)
        textView.isScrollEnabled = fitting.height > 128
        if abs(measuredHeight - clamped) > 0.5 {
            DispatchQueue.main.async {
                self.measuredHeight = clamped
            }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: AiHardwareKeyboardTextView

        init(parent: AiHardwareKeyboardTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            parent.isFocused = true
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            parent.isFocused = false
        }

        func textViewDidChange(_ textView: UITextView) {
            // Respect IME composition: wait until marked text commits before overwriting binding
            // unless text is cleared.
            if textView.markedTextRange == nil || textView.text.isEmpty {
                parent.text = textView.text ?? ""
            }
            if let composerView = textView as? ComposerInputUITextView {
                parent.recalculateHeight(for: composerView)
            }
        }

        @MainActor
        func handleHardwareEnter() {
            parent.onSubmit()
        }
    }
}

private final class ComposerInputUITextView: UITextView {
    var onHardwareEnter: (@MainActor () -> Void)?

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            guard let key = press.key, key.keyCode == .keyboardReturnOrEnter else {
                continue
            }
            // Never intercept Return while Chinese/Japanese/Korean IME candidate composition is active.
            if markedTextRange != nil {
                super.pressesBegan(presses, with: event)
                return
            }
            // Shift+Enter (or Option/Control+Enter) inserts a standard newline.
            let newlineModifiers: UIKeyModifierFlags = [.shift, .alternate, .control]
            if !key.modifierFlags.intersection(newlineModifiers).isEmpty {
                super.pressesBegan(presses, with: event)
                return
            }
            // Bare hardware Enter submits the message.
            if let onHardwareEnter {
                onHardwareEnter()
                return
            }
        }
        super.pressesBegan(presses, with: event)
    }
}
