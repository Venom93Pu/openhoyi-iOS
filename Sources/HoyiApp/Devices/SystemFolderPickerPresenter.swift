import Foundation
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

/// Non-sensitive presentation/selection failure reasons from `SystemFolderPickerPresenter`.
enum SystemFolderPickerError: Error, Equatable, Sendable {
    case presenterUnavailable
    case alreadyPresenting
    case emptySelection

    var diagnosticCode: String {
        switch self {
        case .presenterUnavailable: return "PRESENTER_UNAVAILABLE"
        case .alreadyPresenting: return "PICKER_BUSY"
        case .emptySelection: return "EMPTY_SELECTION"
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
        }
    }
}

/// Outcome returned by `SystemFolderPickerPresenter.presentFolderPicker`.
enum FolderPickOutcome {
    case picked(SecurityScopedFolderSelection)
    case cancelled
    case failed(SystemFolderPickerError)
}

/// Standalone UIKit folder picker presenter completely decoupled from SwiftUI's view tree.
///
/// Why UIKit instead of nested SwiftUI `.fileImporter(.folder)`:
/// - SwiftUI views inside `@Observable` + `.hoyiTypeBoundary()` subtrees can rebuild while
///   the system Files modal is presented, silently dropping nested `.fileImporter` callbacks.
/// - `UIDocumentPickerDelegate.documentPicker(_:didPickDocumentsAt:)` MUST call
///   `startAccessingSecurityScopedResource()` **synchronously before returning** so iOS
///   FileProvider security scopes stay alive throughout off-main-actor probing & bookmarking.
@MainActor
final class SystemFolderPickerPresenter: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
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
        picker.modalPresentationStyle = .formSheet
        picker.presentationController?.delegate = self

        activePicker = picker
        activeCompletion = completion

        let animated = UIView.areAnimationsEnabled
        presenter.present(picker, animated: animated) { [weak self, weak picker] in
            guard let self, let picker, self.activePicker === picker else { return }
            if picker.presentingViewController == nil {
                self.finishActivePick(with: .failed(.presenterUnavailable))
                return
            }
            picker.presentationController?.delegate = self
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

    // MARK: - UIAdaptivePresentationControllerDelegate

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard let activePicker, activePicker === presentationController.presentedViewController else {
            return
        }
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
