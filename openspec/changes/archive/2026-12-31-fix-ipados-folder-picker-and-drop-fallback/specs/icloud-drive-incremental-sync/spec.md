## MODIFIED Requirements

### Requirement: Zero-Entitlement iCloud Drive Folder Authorization and Safe Coordination
The app SHALL authorize sync and auto-backup folders via an independent UIKit `SystemFolderPickerPresenter` using `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])` presented `.fullScreen` without overwriting `picker.presentationController?.delegate`, AND via native iPadOS Files-app drag-and-drop (`loadInPlaceFileRepresentation` for `.folder`), synchronously acquiring security-scoped access before off-`@MainActor` 10s-bounded non-atomic probing and bookmarking with path-free diagnostics.

#### Scenario: Async FileProvider folder probe succeeds without blocking main actor
- **WHEN** a user opens `SystemFolderPickerPresenter`, navigates into a writable folder, and taps "Open" on iPad or iPhone (including iPhone 18 Pro Max)
- **THEN** the presenter SHALL leave `picker.presentationController?.delegate` untouched, synchronously call `startAccessingSecurityScopedResource()` before `didPickDocumentsAt` returns, hold the scope through off-`@MainActor` non-atomic probing (falling back to a visible `.tmp` file if dot-files fail) and bookmark creation, release it via `defer`, auto-enable sync on first bind, and record only path-free `cloud_sync.folder_pick` diagnostics (live iCloud FileProvider verified on device)

#### Scenario: Dragging an in-place folder from Files app authorizes sync or auto-backup
- **WHEN** a user drags a real folder from Apple's Files app onto the iCloud Drive Sync or Auto-Backup section on iPadOS
- **THEN** the drop handler SHALL require `isInPlace == true` (rejecting temporary copies cleanly), synchronously acquire security-scoped access inside the provider callback, run the same off-`@MainActor` probe and bookmark creation pipeline, and record path-free `source=drop` diagnostics

#### Scenario: Local auto-backup supports one-tap app-documents folder with Mock isolation
- **WHEN** a user taps the app-documents backup folder action in Settings
- **THEN** `.live` mode SHALL authorize `Documents/OpenHOYI-AutoBackups` (visible in Apple Files without needing a bookmark across re-signs), while `.mock` mode MUST isolate backups inside `mock-sandbox/auto-backups` without writing to live `Documents/`

#### Scenario: Unmaterialized FileProvider coordination times out cleanly at 10 seconds
- **WHEN** `NSFileCoordinator` blocks for 10 seconds on an unmaterialized iCloud Drive folder during probing
- **THEN** `CloudDriveFolderAccess` MUST invoke `coordinator.cancel()`, throw `CloudDriveSyncError.downloadTimeout`, release the security scope, and surface a clear non-sensitive timeout message without leaving the picker button stuck

#### Scenario: Zero-entitlement authorized folder handles `.icloud` placeholders safely
- **WHEN** a user authorizes an iCloud Drive folder on a self-signed universal build and a peer device's file appears as an unmaterialized `.icloud` placeholder
- **THEN** the engine SHALL trigger `startDownloadingUbiquitousItem(at:)` within a bounded timeout without requiring iCloud entitlements, and SHALL gracefully degrade without corrupting local stores if download times out

#### Scenario: Symlink or permission loss halts sync safely
- **WHEN** a sync path resolves to a symlink or the Security-Scoped Bookmark loses access permission
- **THEN** the sync engine MUST abort access immediately, MUST NOT follow the symlink, and SHALL surface a clear non-sensitive error with a re-authorization recovery entry in settings
