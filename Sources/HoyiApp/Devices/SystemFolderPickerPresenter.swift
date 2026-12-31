import Foundation
import HoyiData
import HoyiPresentation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Holds a user-picked URL together with its synchronously acquired security-scoped
/// access token (`startAccessingSecurityScopedResource()`), ensuring idempotent release
/// after async probing/bookmarking finishes (with a `deinit` safety net).
final class SecurityScopedFolderSelection: @unchecked Sendable {
    let url: URL
    let accessed: Bool

    private let lock = NSLock()
    private var released: Bool = false

    init(url: URL, accessed: Bool) {
        self.url = url
        self.accessed = accessed
    }

    /// Idempotently stops security-scoped resource access if it was acquired.
    func release() {
        let shouldStop: Bool = lock.withLock {
            guard accessed, !released else { return false }
            released = true
            return true
        }
        if shouldStop {
            url.stopAccessingSecurityScopedResource()
        }
    }

    deinit {
        release()
    }
}

/// Closed-set acquisition source for non-sensitive `cloud_sync.folder_pick` diagnostics.
enum FolderPickSource: String, Sendable {
    case picker = "picker"
    case drop = "drop"
    case appDocuments = "app_documents"
}

/// Non-sensitive presentation/selection failure reasons from `SystemFolderPickerPresenter`
/// and `HoyiFolderDropTargetModifier`.
enum SystemFolderPickerError: Error, Equatable, Sendable {
    case presenterUnavailable
    case alreadyPresenting
    case emptySelection
    case dropUnsupportedItem
    case dropReturnedTempCopy
    case dropLoadFailed

    var diagnosticCode: String {
        switch self {
        case .presenterUnavailable: return "PRESENTER_UNAVAILABLE"
        case .alreadyPresenting: return "PICKER_BUSY"
        case .emptySelection: return "EMPTY_SELECTION"
        case .dropUnsupportedItem: return "DROP_UNSUPPORTED"
        case .dropReturnedTempCopy: return "DROP_TEMP_COPY"
        case .dropLoadFailed: return "DROP_LOAD_FAILED"
        }
    }

    func userFacingMessage(localeIsZh: Bool) -> String {
        switch self {
        case .presenterUnavailable:
            return localeIsZh
                ? "暂时无法打开系统文件选择器，请返回设置页重试。"
                : "Could not open the system file picker right now. Please try again."
        case .alreadyPresenting:
            return localeIsZh
                ? "系统文件选择器已打开，请先完成或关闭当前窗口。"
                : "The file picker is already open. Please finish or close it first."
        case .emptySelection:
            return localeIsZh
                ? "未获取到所选文件夹，请进入目标子文件夹后再点右上角“打开”。"
                : "No folder was selected. Open your target subfolder and tap \"Open\"."
        case .dropUnsupportedItem:
            return localeIsZh
                ? "请从“文件”App 拖入一个真实文件夹（而不是单个文件）。"
                : "Please drag a real folder from the Files app (not an individual file)."
        case .dropReturnedTempCopy:
            return localeIsZh
                ? "系统仅返回了临时副本，无法持续同步。请直接从苹果自带“文件”App 拖入原文件夹，或检查签名工具的文件权限设置。"
                : "iPadOS provided a temporary copy instead of the original folder. Drag the folder directly from Apple's Files app or check your signing tool's file permissions."
        case .dropLoadFailed:
            return localeIsZh
                ? "无法读取拖入的文件夹，请确认该文件夹已在“文件”App 中加载完成后重试。"
                : "Could not read the dropped folder. Open it once in the Files app and try dropping it again."
        }
    }
}

/// Outcome returned by `SystemFolderPickerPresenter.presentFolderPicker` or folder drop handlers.
enum FolderPickOutcome {
    case picked(SecurityScopedFolderSelection)
    case cancelled
    case failed(SystemFolderPickerError)
}

/// Standalone UIKit folder picker presenter completely decoupled from SwiftUI's view tree.
///
/// Key invariants:
/// - Never overwrites `picker.presentationController?.delegate`: UIKit's `UIDocumentPickerViewController`
///   assigns itself as its own presentation controller delegate during `present(_:animated:)` so
///   interactive dismissals cleanly deliver `documentPickerWasCancelled(_:)`.
/// - Uses `.fullScreen` modal presentation to avoid iPadOS floating sheet toolbar hit-testing issues.
/// - `UIDocumentPickerDelegate.documentPicker(_:didPickDocumentsAt:)` calls
///   `startAccessingSecurityScopedResource()` **synchronously before returning** so FileProvider
///   security scopes stay alive throughout off-main-actor probing and bookmark creation.
@MainActor
final class SystemFolderPickerPresenter: NSObject, UIDocumentPickerDelegate {
    static let shared = SystemFolderPickerPresenter()

    private var activePicker: UIDocumentPickerViewController?
    private var activeCompletion: (@MainActor (FolderPickOutcome) -> Void)?

    private override init() {
        super.init()
    }

    /// Presents the native system folder picker from the topmost active `UIViewController`.
    func presentFolderPicker(
        completion: @escaping @MainActor (FolderPickOutcome) -> Void
    ) {
        if let existing = activePicker {
            if existing.presentingViewController != nil || existing.isBeingPresented {
                completion(.failed(.alreadyPresenting))
                return
            }
            // Recover cleanly if a prior picker vanished without firing delegates.
            finishActivePick(with: .cancelled)
        }

        guard let presenter = Self.findTopViewController(),
              presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil else {
            completion(.failed(.presenterUnavailable))
            return
        }

        // Official single-parameter initializer for folder opening (never `asCopy:`).
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.modalPresentationStyle = .fullScreen

        activePicker = picker
        activeCompletion = completion

        let animated = UIView.areAnimationsEnabled
        presenter.present(picker, animated: animated) { [weak self, weak picker] in
            guard let self, let picker, self.activePicker === picker else { return }
            if picker.presentingViewController == nil {
                self.finishActivePick(with: .failed(.presenterUnavailable))
            }
        }
    }

    // MARK: - UIDocumentPickerDelegate

    func documentPicker(
        _ controller: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        guard activePicker === controller else { return }
        guard let url = urls.first else {
            finishActivePick(with: .failed(.emptySelection))
            return
        }

        // CRITICAL: Acquire security-scoped access synchronously BEFORE returning from the
        // delegate callback so FileProvider grants stay live across async probing/bookmarking.
        let accessed = url.startAccessingSecurityScopedResource()
        let selection = SecurityScopedFolderSelection(url: url, accessed: accessed)
        finishActivePick(with: .picked(selection))
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard activePicker === controller else { return }
        finishActivePick(with: .cancelled)
    }

    // MARK: - Presentation Anchor Discovery

    private static func findTopViewController() -> UIViewController? {
        let windowScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .sorted { scenePriority($0.activationState) > scenePriority($1.activationState) }

        for scene in windowScenes {
            guard scene.activationState == .foregroundActive
                    || scene.activationState == .foregroundInactive else {
                continue
            }
            let targetWindow = scene.windows.first(where: {
                $0.isKeyWindow && !$0.isHidden && $0.rootViewController != nil
            }) ?? scene.windows.first(where: {
                !$0.isHidden && $0.alpha > 0 && $0.rootViewController != nil
            })
            guard let root = targetWindow?.rootViewController else { continue }
            return topMostViewController(from: root)
        }
        return nil
    }

    private static func scenePriority(_ state: UIScene.ActivationState) -> Int {
        switch state {
        case .foregroundActive: return 3
        case .foregroundInactive: return 2
        case .background: return 1
        default: return 0
        }
    }

    private static func topMostViewController(from root: UIViewController) -> UIViewController {
        var current = root
        while let presented = current.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }

    private func finishActivePick(with outcome: FolderPickOutcome) {
        let completion = activeCompletion
        activeCompletion = nil
        activePicker = nil
        completion?(outcome)
    }
}

// MARK: - Native iPadOS Files-App Drag-and-Drop Folder Authorization

/// Accepts a folder dragged from Apple's Files app (Split View / Slide Over / windowed iPadOS),
/// acquires security-scoped access synchronously inside `loadInPlaceFileRepresentation`,
/// rejects temporary copies, and forwards a `FolderPickOutcome` to the caller.
struct HoyiFolderDropTargetModifier: ViewModifier {
    let isEnabled: Bool
    let cornerRadius: CGFloat
    let dropPromptZh: String
    let dropPromptEn: String
    let onOutcome: @MainActor (FolderPickOutcome) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @State private var isTargeted: Bool = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted && isEnabled {
                    ZStack(alignment: .top) {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                theme.primary,
                                style: StrokeStyle(lineWidth: 2, dash: [7, 5])
                            )
                            .background(
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .fill(theme.primary.opacity(0.08))
                            )

                        Label(strings.bi(dropPromptZh, dropPromptEn), systemImage: "folder.badge.plus")
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.onPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.primary)
                            )
                            .padding(.top, 10)
                    }
                    .allowsHitTesting(false)
                }
            }
            .onDrop(
                of: [UTType.folder, UTType.fileURL],
                delegate: HoyiFolderDropDelegate(
                    isEnabled: isEnabled,
                    isTargeted: $isTargeted,
                    onOutcome: onOutcome
                )
            )
    }
}

extension View {
    func hoyiFolderDropTarget(
        isEnabled: Bool,
        cornerRadius: CGFloat,
        dropPromptZh: String = "松开以授权此文件夹",
        dropPromptEn: String = "Drop to authorize this folder",
        onOutcome: @escaping @MainActor (FolderPickOutcome) -> Void
    ) -> some View {
        modifier(
            HoyiFolderDropTargetModifier(
                isEnabled: isEnabled,
                cornerRadius: cornerRadius,
                dropPromptZh: dropPromptZh,
                dropPromptEn: dropPromptEn,
                onOutcome: onOutcome
            )
        )
    }
}

private struct HoyiFolderDropDelegate: DropDelegate {
    let isEnabled: Bool
    @Binding var isTargeted: Bool
    let onOutcome: @MainActor (FolderPickOutcome) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        isEnabled && info.hasItemsConforming(to: [UTType.folder, UTType.fileURL])
    }

    func dropEntered(info: DropInfo) {
        guard isEnabled else { return }
        isTargeted = true
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: isEnabled ? .copy : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard isEnabled else { return false }

        let folderProviders = info.itemProviders(for: [UTType.folder])
        let fileURLProviders = info.itemProviders(for: [UTType.fileURL])
        guard let provider = folderProviders.first ?? fileURLProviders.first else {
            deliver(.failed(.dropUnsupportedItem))
            return false
        }

        let callback = onOutcome
        if provider.hasItemConformingToTypeIdentifier(UTType.folder.identifier) {
            let hasFileURLFallback = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            let providerBox = UncheckedItemProviderBox(provider: provider)
            _ = provider.loadInPlaceFileRepresentation(forTypeIdentifier: UTType.folder.identifier) { url, isInPlace, error in
                if let url, error == nil, isInPlace, !CloudDriveFolderAccess.isInsideTemporaryDirectory(url) {
                    // CRITICAL: Acquire security-scoped access synchronously BEFORE returning.
                    let accessed = url.startAccessingSecurityScopedResource()
                    let selection = SecurityScopedFolderSelection(url: url, accessed: accessed)
                    Task { @MainActor in
                        callback(.picked(selection))
                    }
                    return
                }

                // Some iPadOS FileProviders expose the original in-place URL only via `UTType.fileURL`.
                if hasFileURLFallback {
                    Self.loadFileURLFallback(
                        from: providerBox,
                        fallbackError: (!isInPlace && url != nil) ? .dropReturnedTempCopy : .dropLoadFailed,
                        callback: callback
                    )
                    return
                }

                let failure: SystemFolderPickerError = (!isInPlace && url != nil)
                    ? .dropReturnedTempCopy
                    : .dropLoadFailed
                Task { @MainActor in
                    callback(.failed(failure))
                }
            }
            return true
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            Self.loadFileURLFallback(
                from: UncheckedItemProviderBox(provider: provider),
                fallbackError: .dropLoadFailed,
                callback: callback
            )
            return true
        }

        deliver(.failed(.dropUnsupportedItem))
        return false
    }

    private func deliver(_ outcome: FolderPickOutcome) {
        let callback = onOutcome
        Task { @MainActor in
            callback(outcome)
        }
    }

    nonisolated private static func loadFileURLFallback(
        from providerBox: UncheckedItemProviderBox,
        fallbackError: SystemFolderPickerError,
        callback: @escaping @MainActor (FolderPickOutcome) -> Void
    ) {
        providerBox.provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
            guard error == nil else {
                Task { @MainActor in
                    callback(.failed(fallbackError))
                }
                return
            }

            let resolvedURL: URL?
            if let directURL = item as? URL {
                resolvedURL = directURL
            } else if let data = item as? Data {
                resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
            } else if let string = item as? String {
                resolvedURL = URL(string: string)
            } else {
                resolvedURL = nil
            }

            guard let url = resolvedURL, url.isFileURL else {
                Task { @MainActor in
                    callback(.failed(.dropUnsupportedItem))
                }
                return
            }

            guard !CloudDriveFolderAccess.isInsideTemporaryDirectory(url) else {
                Task { @MainActor in
                    callback(.failed(.dropReturnedTempCopy))
                }
                return
            }

            let accessed = url.startAccessingSecurityScopedResource()
            let selection = SecurityScopedFolderSelection(url: url, accessed: accessed)
            Task { @MainActor in
                callback(.picked(selection))
            }
        }
    }
}

private struct UncheckedItemProviderBox: @unchecked Sendable {
    let provider: NSItemProvider
}
