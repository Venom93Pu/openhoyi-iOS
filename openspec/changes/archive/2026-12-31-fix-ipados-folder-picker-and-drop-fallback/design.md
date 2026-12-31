# Design: iPadOS Folder Picker Hardening, Drag-and-Drop Authorization & App-Documents Auto-Backup

## 1. Root Cause Analysis

1. **Delegate Overwrite in `SystemFolderPickerPresenter` (`v0.7.3`)**:
   - Runtime instrumentation on iPadOS 27.3 Simulator proved that `UIDocumentPickerViewController` assigns **itself** as `picker.presentationController?.delegate` during `present(_:animated:)`.
   - Overwriting `picker.presentationController?.delegate = self` interferes with UIKit's built-in dismissal wiring. Removing `UIAdaptivePresentationControllerDelegate` lets `UIDocumentPickerViewController` manage its own dismissal and deliver `documentPickerWasCancelled(_:)` natively.
   - Using `.fullScreen` avoids floating Liquid Glass `.formSheet` toolbar layout issues on iPadOS while keeping native top-left close and top-right "Open" actions.

2. **Third-Party Re-Signed iPadOS `DocumentManager` Fallback**:
   - When `OpenHOYI-*-unsigned.ipa` is re-signed via third-party tools (wildcard/shared profiles or mismatched `hostIdentifier`), `com.apple.DocumentManagerUICore.Service` may silently ignore taps on the enabled blue "Open" button for `.folder` pickers.
   - **iPadOS Drag-and-Drop (`onDrop`)**: Users can open Apple's native Files app side-by-side (Split View / Slide Over / iPadOS windowed mode) and drag any iCloud Drive or On My iPad folder directly onto the Sync or Auto-Backup card.
   - Inside `NSItemProvider.loadInPlaceFileRepresentation(forTypeIdentifier: UTType.folder.identifier)`, the handler checks `isInPlace == true` and rejects any URL inside `FileManager.default.temporaryDirectory`, then **synchronously** calls `url.startAccessingSecurityScopedResource()` before returning and hands `SecurityScopedFolderSelection` to the exact same `CloudDriveFolderAccess.authorizeFolderAsync(url:alreadyAccessingSecurityScope: true)` pipeline.

3. **One-Tap App Documents Auto-Backup Folder**:
   - `OpenHOYI` already enables `UIFileSharingEnabled = true` and `LSSupportsOpeningDocumentsInPlace = true`.
   - In `.live` mode, `Documents/OpenHOYI-AutoBackups/` is immediately visible in Apple Files (`On My iPad / On My iPhone › OpenHOYI › OpenHOYI-AutoBackups`), strictly outside `StorageSandbox` (`Application Support/OpenHoyi/live/`), never backed up recursively, and resolves dynamically by container `documentDirectory` so it survives re-signing and container UUID changes without stale bookmarks.
   - In `.mock` mode, the same one-tap action strictly targets `sandbox.rootDirectory.appendingPathComponent("auto-backups", isDirectory: true)` inside `mock-sandbox/`, maintaining physical isolation from live `Documents/`.

## 2. Security & Safety Boundaries

- Zero private APIs; zero new entitlements; single Universal target preserved.
- Temporary copies (`isInPlace == false` or under `temporaryDirectory`) are strictly rejected for folder authorization.
- All dropped URLs still pass `CloudDriveFolderAccess.probeFolderReadWrite` (symlink check, directory check, non-atomic write probe with `.tmp` fallback, 10s `NSFileCoordinator` timeout).
- Diagnostics (`cloud_sync.folder_pick`) record only closed-set tokens (`target`, `source`, `outcome`, `detail`, `errorCode`, `scopeAccessed`) — never paths, folder names, bundle IDs, or bookmarks.
- Shallow SwiftUI type trees preserved with `.hoyiTypeBoundary()`; all new buttons meet `>= 48x48pt` touch targets.
