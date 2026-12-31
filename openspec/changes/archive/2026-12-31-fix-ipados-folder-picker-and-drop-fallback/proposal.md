# Proposal: Fix iPadOS Folder Picker Delegate Override & Add Drag-and-Drop / App-Folder Fallbacks

## Why

Real-device testing of `v0.7.3` on iPadOS (re-signed via third-party signing tools) confirmed two issues when authorizing sync and auto-backup folders:

1. `SystemFolderPickerPresenter` overwrote `UIDocumentPickerViewController`'s own internal `presentationController?.delegate` (verified in simulator logs where `UIDocumentPickerViewController` assigns itself during `present(_:animated:)`), and forced `.formSheet` presentation on iPadOS.
2. Under certain third-party re-signed iPadOS installs, tapping the enabled blue "Open" button inside `com.apple.DocumentManagerUICore.Service` does nothing for both iCloud Drive and On My iPad, leaving users unable to pick a folder via `UIDocumentPickerViewController` alone even though the exact same code succeeds on Apple's iPadOS simulator.

This change fixes the UIKit presenter (removes the delegate hijack, uses `.fullScreen` presentation), adds native iPadOS Files-app Drag-and-Drop folder authorization (`.onDrop` with in-place security-scoped URL acquisition) onto both the iCloud Drive Sync and Auto-Backup cards, adds a one-tap app-documents directory option (`Files › OpenHOYI › OpenHOYI-AutoBackups`) for local auto-backup, and upgrades UI tests to verify real enabled "Open" button taps end-to-end.

## What Changes

- **Fix `SystemFolderPickerPresenter`**: Remove `UIAdaptivePresentationControllerDelegate` and never overwrite `picker.presentationController?.delegate`; switch to `.fullScreen` modal presentation; enrich path-free `cloud_sync.folder_pick` trace with closed-set `source` and `detail` fields.
- **Add iPadOS Drag-and-Drop folder authorization**: Add `HoyiFolderDropTargetModifier` using `NSItemProvider.loadInPlaceFileRepresentation(forTypeIdentifier: UTType.folder.identifier)` with synchronous `startAccessingSecurityScopedResource()` inside the callback, rejecting non-in-place `/tmp/` copies cleanly, wired into `CloudDriveSyncSettingsSection` and `AppSettingsM1View`.
- **Add one-tap App Documents auto-backup folder**: Extend `BackupFolderCoordinator` with `selectAppDocumentsFolder(sandbox:)` using `Documents/OpenHOYI-AutoBackups/` in `.live` mode (exposed in Apple Files app via `UIFileSharingEnabled`) and `mock-sandbox/auto-backups/` in `.mock` mode, resilient to container UUID shifts on re-signing.
- **Add real-selection regression tests**: Unit tests for drop error handling, temp-copy rejection, and app-documents backup isolation; dual-simulator XCUITest navigating into a real folder and tapping the enabled blue "Open" button plus testing one-tap app-documents backup authorization.

## Impact

- `Sources/HoyiApp/Devices/SystemFolderPickerPresenter.swift`
- `Sources/HoyiApp/Devices/CloudDriveSyncSettingsSection.swift`
- `Sources/HoyiApp/Devices/BackupFolderCoordinator.swift`
- `Sources/HoyiApp/Devices/AppSettingsM1View.swift`
- `Sources/HoyiApp/Shell/AppShellStore+CloudDriveSync.swift`
- `Tests/HoyiDataTests/CloudDriveSyncTests.swift`
- `UITests/HoyiAppUITests/M2SettingsAndBackupUITests.swift`
- Zero new entitlements, zero new targets, zero private APIs, zero change to sync file schema (`schemaVersion = 1`).
