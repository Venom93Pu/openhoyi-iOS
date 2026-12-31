# icloud-drive-incremental-sync Specification

## MODIFIED Requirements

### Requirement: Zero-Entitlement iCloud Drive Folder Authorization and Safe Coordination
The app SHALL authorize sync and auto-backup folders via an independent UIKit `SystemFolderPickerPresenter` using `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])`, synchronously acquiring security-scoped access in `didPickDocumentsAt` before async probing and bookmark creation (`.minimalBookmark` with `[]` fallback), with zero iCloud entitlements. Probes MUST run off `@MainActor` with a 10s `NSFileCoordinator` timeout, non-atomic writes with `.tmp` fallback, and path-free diagnostics.

#### Scenario: Async FileProvider folder probe succeeds without blocking main actor
- **WHEN** a user selects a writable folder via `SystemFolderPickerPresenter` on iPad or iPhone (including iPhone 18 Pro Max)
- **THEN** the presenter SHALL synchronously call `startAccessingSecurityScopedResource()` before `didPickDocumentsAt` returns, hold the scope through off-`@MainActor` non-atomic probing (falling back to a visible `.tmp` file if dot-files fail) and bookmark creation, release it via `defer`, auto-enable sync on first bind, and record only path-free `cloud_sync.folder_pick` diagnostics (live iCloud FileProvider verified on device)

#### Scenario: Unmaterialized FileProvider coordination times out cleanly at 10 seconds
- **WHEN** `NSFileCoordinator` blocks for 10 seconds on an unmaterialized iCloud Drive folder during probing
- **THEN** `CloudDriveFolderAccess` MUST invoke `coordinator.cancel()`, throw `CloudDriveSyncError.downloadTimeout`, release the security scope, and surface a clear non-sensitive timeout message without leaving the picker button stuck

#### Scenario: Zero-entitlement authorized folder handles `.icloud` placeholders safely
- **WHEN** a user authorizes an iCloud Drive folder on a self-signed universal build and a peer device's file appears as an unmaterialized `.icloud` placeholder
- **THEN** the engine SHALL trigger `startDownloadingUbiquitousItem(at:)` within a bounded timeout without requiring iCloud entitlements, and SHALL gracefully degrade without corrupting local stores if download times out

#### Scenario: Symlink or permission loss halts sync safely
- **WHEN** a sync path resolves to a symlink or the Security-Scoped Bookmark loses access permission
- **THEN** the sync engine MUST abort access immediately, MUST NOT follow the symlink, and SHALL surface a clear non-sensitive error with a re-authorization recovery entry in settings
