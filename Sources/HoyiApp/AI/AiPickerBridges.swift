import Foundation
import HoyiAI
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Picker Types & Payloads

/// Modal picker kind presented from `AiComposerDockView`.
enum AiComposerPickerKind: String, Identifiable, Equatable, Hashable, Sendable {
    case camera
    case photoLibrary
    case document

    var id: String { rawValue }
}

/// In-memory image payload returned by camera or Photo Library pickers before `AiAttachmentImages`
/// EXIF-stripping, downsampling, and encrypted vault staging.
struct AiPickedImagePayload: Sendable {
    let data: Data
    let displayName: String

    init(data: Data, displayName: String) {
        self.data = data
        self.displayName = displayName
    }
}

/// In-memory document or plain-text payload returned by `AiDocumentPickerBridge`.
struct AiPickedDocumentPayload: Sendable {
    let data: Data
    let displayName: String
    let fileExtension: String
    let isTextDocument: Bool

    init(data: Data, displayName: String, fileExtension: String, isTextDocument: Bool) {
        self.data = data
        self.displayName = displayName
        self.fileExtension = fileExtension
        self.isTextDocument = isTextDocument
    }
}

/// Sanitized user-facing picker failure (zero raw system paths or internal enum jargon).
enum AiPickerBridgeError: Error, Equatable, Sendable {
    case cameraUnavailable
    case unsupportedFormat
    case legacyOfficeFormatUnsupported
    case fileTooLarge
    case readFailed

    func localizedMessage(zh: Bool) -> String {
        switch self {
        case .cameraUnavailable:
            return zh
                ? "当前设备不支持拍照，请改用相册选择图片。"
                : "Camera is unavailable on this device. Please choose a photo from your library."
        case .unsupportedFormat:
            return zh
                ? "暂不支持该文件格式。支持 PDF、DOCX、PPTX、TXT、Markdown、CSV 与 JSON。"
                : "Unsupported file format. Supported formats: PDF, DOCX, PPTX, TXT, Markdown, CSV, and JSON."
        case .legacyOfficeFormatUnsupported:
            return zh
                ? "暂不支持旧版 .doc 或 .ppt 文件，请转换为 .docx、.pptx 或 PDF 后重试。"
                : "Legacy .doc and .ppt files are not supported. Convert to .docx, .pptx, or PDF and try again."
        case .fileTooLarge:
            return zh
                ? "所选文件超出大小限制，请压缩或拆分后再试。"
                : "The selected file exceeds the maximum allowed size."
        case .readFailed:
            return zh
                ? "未能读取所选文件或图片，请重试。"
                : "Could not read the selected file or photo. Please try again."
        }
    }
}

// MARK: - PHPickerViewController Bridge

/// Photo Library picker wrapping `PHPickerViewController` with bounded selection count and
/// direct in-memory image data loading (zero temporary file leaks).
struct AiPhotoLibraryPickerBridge: UIViewControllerRepresentable {
    let maxSelectionCount: Int
    let onPickImages: @MainActor @Sendable ([AiPickedImagePayload]) -> Void
    let onError: @MainActor @Sendable (AiPickerBridgeError) -> Void
    let onCancel: @MainActor @Sendable () -> Void

    init(
        maxSelectionCount: Int = AiAttachmentPolicy.maxAttachmentsPerTurn,
        onPickImages: @escaping @MainActor @Sendable ([AiPickedImagePayload]) -> Void,
        onError: @escaping @MainActor @Sendable (AiPickerBridgeError) -> Void,
        onCancel: @escaping @MainActor @Sendable () -> Void
    ) {
        self.maxSelectionCount = max(1, min(maxSelectionCount, AiAttachmentPolicy.maxAttachmentsPerTurn))
        self.onPickImages = onPickImages
        self.onError = onError
        self.onCancel = onCancel
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPickImages: onPickImages, onError: onError, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = maxSelectionCount
        config.filter = .images
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private final class BatchCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var remaining: Int
            private var slots: [AiPickedImagePayload?]
            private var firstError: AiPickerBridgeError?
            private let onPickImages: @MainActor @Sendable ([AiPickedImagePayload]) -> Void
            private let onError: @MainActor @Sendable (AiPickerBridgeError) -> Void
            private let onCancel: @MainActor @Sendable () -> Void

            init(
                count: Int,
                onPickImages: @escaping @MainActor @Sendable ([AiPickedImagePayload]) -> Void,
                onError: @escaping @MainActor @Sendable (AiPickerBridgeError) -> Void,
                onCancel: @escaping @MainActor @Sendable () -> Void
            ) {
                self.remaining = count
                self.slots = Array(repeating: nil, count: count)
                self.onPickImages = onPickImages
                self.onError = onError
                self.onCancel = onCancel
            }

            func record(index: Int, result: Result<AiPickedImagePayload, AiPickerBridgeError>) {
                let completed: ([AiPickedImagePayload], AiPickerBridgeError?)? = lock.withLock {
                    switch result {
                    case .success(let payload):
                        if index >= 0 && index < slots.count {
                            slots[index] = payload
                        }
                    case .failure(let error):
                        if firstError == nil {
                            firstError = error
                        }
                    }
                    remaining -= 1
                    guard remaining == 0 else { return nil }
                    return (slots.compactMap { $0 }, firstError)
                }

                guard let (loaded, error) = completed else { return }
                let pick = onPickImages
                let fail = onError
                let cancel = onCancel
                Task { @MainActor in
                    if !loaded.isEmpty {
                        pick(loaded)
                    } else if let error {
                        fail(error)
                    } else {
                        cancel()
                    }
                }
            }
        }

        private let onPickImages: @MainActor @Sendable ([AiPickedImagePayload]) -> Void
        private let onError: @MainActor @Sendable (AiPickerBridgeError) -> Void
        private let onCancel: @MainActor @Sendable () -> Void

        init(
            onPickImages: @escaping @MainActor @Sendable ([AiPickedImagePayload]) -> Void,
            onError: @escaping @MainActor @Sendable (AiPickerBridgeError) -> Void,
            onCancel: @escaping @MainActor @Sendable () -> Void
        ) {
            self.onPickImages = onPickImages
            self.onError = onError
            self.onCancel = onCancel
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !results.isEmpty else {
                onCancel()
                return
            }

            let collector = BatchCollector(
                count: results.count,
                onPickImages: onPickImages,
                onError: onError,
                onCancel: onCancel
            )
            let preferredIdentifiers = [
                UTType.image.identifier,
                UTType.jpeg.identifier,
                UTType.png.identifier,
                UTType.heic.identifier,
                UTType.webP.identifier,
            ]

            for (index, result) in results.enumerated() {
                let provider = result.itemProvider
                let suggestedName = provider.suggestedName
                guard let matchedType = preferredIdentifiers.first(where: {
                    provider.hasItemConformingToTypeIdentifier($0)
                }) else {
                    collector.record(index: index, result: .failure(.unsupportedFormat))
                    continue
                }

                provider.loadDataRepresentation(forTypeIdentifier: matchedType) { data, _ in
                    guard let data, !data.isEmpty else {
                        collector.record(index: index, result: .failure(.readFailed))
                        return
                    }
                    guard data.count <= AiAttachmentPolicy.maxSourceImageBytes else {
                        collector.record(index: index, result: .failure(.fileTooLarge))
                        return
                    }
                    let trimmedName = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let rawName = (trimmedName?.isEmpty == false)
                        ? "\(trimmedName!).jpg"
                        : "photo-\(index + 1).jpg"
                    let cleanName = AiAttachmentDraftLimits.sanitizeDisplayName(rawName)
                    collector.record(
                        index: index,
                        result: .success(AiPickedImagePayload(data: data, displayName: cleanName))
                    )
                }
            }
        }
    }
}

// MARK: - UIImagePickerController (.camera) Bridge with Immediate In-Memory Transcode

/// Camera capture bridge wrapping `UIImagePickerController` (`.camera`).
/// Immediately renders and transcodes the captured frame into EXIF-free in-memory JPEG bytes
/// without writing to temporary disk files or the Photo Library.
struct AiCameraPickerBridge: UIViewControllerRepresentable {
    let onCaptureImage: @MainActor (AiPickedImagePayload) -> Void
    let onError: @MainActor (AiPickerBridgeError) -> Void
    let onCancel: @MainActor () -> Void

    static var isCameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    init(
        onCaptureImage: @escaping @MainActor (AiPickedImagePayload) -> Void,
        onError: @escaping @MainActor (AiPickerBridgeError) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.onCaptureImage = onCaptureImage
        self.onError = onError
        self.onCancel = onCancel
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onCaptureImage: onCaptureImage, onError: onError, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            picker.sourceType = .camera
            picker.mediaTypes = [UTType.image.identifier]
            picker.cameraCaptureMode = .photo
        } else {
            picker.sourceType = .photoLibrary
            picker.mediaTypes = [UTType.image.identifier]
        }
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let onCaptureImage: @MainActor (AiPickedImagePayload) -> Void
        private let onError: @MainActor (AiPickerBridgeError) -> Void
        private let onCancel: @MainActor () -> Void

        init(
            onCaptureImage: @escaping @MainActor (AiPickedImagePayload) -> Void,
            onError: @escaping @MainActor (AiPickerBridgeError) -> Void,
            onCancel: @escaping @MainActor () -> Void
        ) {
            self.onCaptureImage = onCaptureImage
            self.onError = onError
            self.onCancel = onCancel
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            guard let captured = (info[.originalImage] as? UIImage) else {
                Task { @MainActor in
                    self.onError(.readFailed)
                }
                return
            }

            // Immediate in-memory orientation normalization & EXIF-free JPEG transcode.
            let jpegData = Self.transcodeCapturedImageInMemory(captured)
            Task { @MainActor in
                guard let jpegData, !jpegData.isEmpty else {
                    self.onError(.readFailed)
                    return
                }
                let stamp = Int64(Date().timeIntervalSince1970)
                let payload = AiPickedImagePayload(
                    data: jpegData,
                    displayName: "camera-\(stamp).jpg"
                )
                self.onCaptureImage(payload)
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            Task { @MainActor in
                self.onCancel()
            }
        }

        /// Re-draws the UIImage into a fresh sRGB bitmap context capped at `maxOutputImageDimension`
        /// so orientation is baked upright and zero camera EXIF/GPS dictionaries survive in memory.
        private static func transcodeCapturedImageInMemory(_ image: UIImage) -> Data? {
            let sourceSize = image.size
            guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }

            let maxDim = CGFloat(AiAttachmentPolicy.maxOutputImageDimension)
            let longest = max(sourceSize.width * image.scale, sourceSize.height * image.scale)
            let ratio = longest > maxDim ? (maxDim / longest) : 1.0
            let targetWidth = max(1, (sourceSize.width * image.scale * ratio).rounded(.down))
            let targetHeight = max(1, (sourceSize.height * image.scale * ratio).rounded(.down))

            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: targetWidth, height: targetHeight), format: format)
            let normalized = renderer.image { _ in
                image.draw(in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            }
            return normalized.jpegData(compressionQuality: 0.88)
        }
    }
}

// MARK: - UIDocumentPickerViewController Bridge

/// Document & text picker wrapping `UIDocumentPickerViewController`.
/// Supports `.pdf`, `.plainText`, `.commaSeparatedText`, `.json`, Markdown (`.md`/`.markdown`),
/// `.docx`, and `.pptx`, explicitly rejecting legacy `.doc`/`.ppt` and oversized containers before read.
struct AiDocumentPickerBridge: UIViewControllerRepresentable {
    let onPickDocument: @MainActor (AiPickedDocumentPayload) -> Void
    let onError: @MainActor (AiPickerBridgeError) -> Void
    let onCancel: @MainActor () -> Void

    static var supportedContentTypes: [UTType] {
        var types: [UTType] = [
            .pdf,
            .plainText,
            .commaSeparatedText,
            .json,
        ]
        let extraIdentifiers = [
            "net.daringfireball.markdown",
            "org.openxmlformats.wordprocessingml.document",
            "org.openxmlformats.presentationml.presentation",
        ]
        for identifier in extraIdentifiers {
            if let utType = UTType(identifier), !types.contains(utType) {
                types.append(utType)
            }
        }
        for ext in ["md", "markdown", "docx", "pptx"] {
            if let utType = UTType(filenameExtension: ext), !types.contains(utType) {
                types.append(utType)
            }
        }
        return types
    }

    init(
        onPickDocument: @escaping @MainActor (AiPickedDocumentPayload) -> Void,
        onError: @escaping @MainActor (AiPickerBridgeError) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.onPickDocument = onPickDocument
        self.onError = onError
        self.onCancel = onCancel
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPickDocument: onPickDocument, onError: onError, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: Self.supportedContentTypes,
            asCopy: true
        )
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPickDocument: @MainActor (AiPickedDocumentPayload) -> Void
        private let onError: @MainActor (AiPickerBridgeError) -> Void
        private let onCancel: @MainActor () -> Void

        init(
            onPickDocument: @escaping @MainActor (AiPickedDocumentPayload) -> Void,
            onError: @escaping @MainActor (AiPickerBridgeError) -> Void,
            onCancel: @escaping @MainActor () -> Void
        ) {
            self.onPickDocument = onPickDocument
            self.onError = onError
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                onCancel()
                return
            }

            let onPick = self.onPickDocument
            let onErr = self.onError
            Task.detached(priority: .userInitiated) {
                let outcome = Self.readDocument(at: url)
                await MainActor.run {
                    switch outcome {
                    case .success(let payload):
                        onPick(payload)
                    case .failure(let error):
                        onErr(error)
                    }
                }
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }

        nonisolated private static func readDocument(at url: URL) -> Result<AiPickedDocumentPayload, AiPickerBridgeError> {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
                // `asCopy: true` delivers a sandbox-local temporary copy; clean it up after reading.
                if url.path.contains("/tmp/") || url.path.contains("-Inbox/") {
                    try? FileManager.default.removeItem(at: url)
                }
            }

            let rawExt = url.pathExtension
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()

            if AiAttachmentDocuments.rejectedLegacyDocumentExtensions.contains(rawExt) {
                return .failure(.legacyOfficeFormatUnsupported)
            }

            let isDocumentContainer = AiAttachmentDocumentFormat.from(fileExtension: rawExt) != nil
            let isTextDoc = AiAttachmentDocuments.allowedTextExtensions.contains(rawExt)

            guard isDocumentContainer || isTextDoc else {
                return .failure(.unsupportedFormat)
            }

            let sizeLimit = isDocumentContainer
                ? AiAttachmentPolicy.maxDocumentBytes
                : AiAttachmentPolicy.maxTextBytes

            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let fileSize = values.fileSize,
               fileSize > sizeLimit {
                return .failure(.fileTooLarge)
            }

            guard let data = try? Data(contentsOf: url), !data.isEmpty else {
                return .failure(.readFailed)
            }
            guard data.count <= sizeLimit else {
                return .failure(.fileTooLarge)
            }

            let cleanName = AiAttachmentDraftLimits.sanitizeDisplayName(url.lastPathComponent)
            return .success(
                AiPickedDocumentPayload(
                    data: data,
                    displayName: cleanName,
                    fileExtension: rawExt,
                    isTextDocument: isTextDoc
                )
            )
        }
    }
}
