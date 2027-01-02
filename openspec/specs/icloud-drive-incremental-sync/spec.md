# icloud-drive-incremental-sync Specification

## Purpose
Define zero-entitlement iCloud Drive folder incremental sync across iPad and iPhone self-signed universal builds, covering per-device directory isolation, immutable shot shards, content-addressed wallpaper sync, bean inventory anti-double-deduction, strict credential exclusion, and cross-device portable AI session re-encryption.

## Requirements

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

### Requirement: Per-Device Conflict-Free Directory Layout and Deterministic Plaintext Merge
Sync MUST use plaintext JSON (`schemaVersion = 1`) with no passphrase encryption. Devices SHALL write mutable files only under `devices/<deviceId>/`, immutable shots under `shots/<shotId>.*`, and wallpapers under `assets/bg-<sha256>.jpg`. Merging SHALL combine all device folders via `updatedAtMs` LWW + `SyncTombstone`, bean ledger deduplication (`>= 0g` floor), and `AppBackupSpec.allPreferences` gated by `syncAppearanceAndWallpaper`.

#### Scenario: Concurrent two-device edits and bean deductions merge without conflict copies
- **WHEN** iPad and iPhone independently brew shots, deduct bean inventory, edit different curves, and delete one curve with a tombstone
- **THEN** each device SHALL write only under its own `devices/<deviceId>/` directory and immutable `shots/<shotId>` files, and merging SHALL preserve both bean deductions with `>= 0g` balance, union both shots, and honor the deletion tombstone

#### Scenario: Appearance and wallpaper toggle scopes cross-device preference sync
- **WHEN** `syncAppearanceAndWallpaper` is disabled while syncing `AppBackupSpec.allPreferences`
- **THEN** functional preferences SHALL sync across devices while local appearance and wallpaper groups MUST remain device-local and unchanged

### Requirement: Portable Sanitized AI Session Re-Encryption Sync
`PortableAiSessionSync` SHALL export decrypted readable AI sessions (text turns, tool summaries, structured proposals) plus non-sensitive `provider_profiles_v1.json`, and MUST strip all images, screenshots, PDF binaries, API keys, and `credentialEpoch`. Peer devices SHALL merge and persist synced `ai_sessions.json` (re-encrypted with local `AiKeyStore` master key when available) and `ai_reports.json` even without local API keys configured.

#### Scenario: Cross-device AI session sync strips media and re-encrypts with peer local key
- **WHEN** Device A exports an AI session containing text turns, a structured curve proposal, and attached screenshot/PDF items, and Device B imports it
- **THEN** the synced `ai_sessions.json` MUST contain zero image/PDF binaries and zero API keys or `credentialEpoch`, and Device B SHALL re-encrypt the merged session using Device B's local `AiKeyStore` master key and `credentialEpoch`

#### Scenario: Keyless peer imports synced AI sessions and reports for offline reading
- **WHEN** Device A syncs AI sessions and reports while Device B has zero AI API keys configured
- **THEN** Device B SHALL persist both `ai_sessions.json` and `ai_reports.json` without rejecting import due to missing API keys, enabling offline reading and long-image sharing

### Requirement: Strict Security Exclusions, Active-Shot Pause, and Mock Isolation
Sync MUST exclude BLE passwords, AI API keys, `credentialEpoch`, BeanShelf HMAC, Open MCP tokens, Visualizer credentials, `"devices"` BLE UUIDs, bookmark data, and `mock-sandbox/`. Auto-sync (launch, foreground, post-shot, 4s debounce) MUST pause when `isShotActiveOrUnsettled` is true or in `.mock` mode. `CloudDriveSyncSettingsSection` SHALL maintain `>= 48x48pt` targets and `.hoyiTypeBoundary()`.

#### Scenario: Active extraction or Mock sandbox strictly blocks sync disk I/O
- **WHEN** an extraction is active or unsettled (`isShotActiveOrUnsettled == true`) or the app is running in `.mock` sandbox mode
- **THEN** `CloudDriveSyncCoordinator` MUST suppress automatic sync triggers and MUST NOT write any files to the authorized sync folder

#### Scenario: Sensitive credentials and local BLE identities never enter sync directory
- **WHEN** a full sync export runs after configuring coffee passwords, AI keys, BeanShelf/Open MCP/Visualizer secrets, and remembered BLE devices
- **THEN** the serialized files in the sync folder MUST contain zero credential material, zero `"devices"` BLE UUID entries, and zero `mock-sandbox/` data

### Requirement: Optional Paid Native Private-Scope Ubiquity Container Transport and Single-Authority Scope
系统 SHALL 在保持现有零权限手工选文件夹同步模式 100% 兼容不变的基础上，支持通过本地签名配置可选启用原生私有域 Ubiquity Container 通道（`NSUbiquitousContainerIsDocumentScopePublic = false`，容器根目录而非 `Documents/`，监听范围严格为 `NSMetadataQueryUbiquitousDataScope`）。当原生共享容器通道激活时，`openhoyi/v1/` MUST 仅读写 OpenHOYI 专属数据域（曲线、序列、高密采样、自适应滞后、便携 AI 会话与壁纸偏好），将豆档、账本流水、冲煮摘要/品鉴与非敏感 AI Profile 四类重叠域交由 `coffee-hub/v1/` 唯一权威源承载，杜绝双域乒乓与墓碑复活。

#### Scenario: Paid native Ubiquity mode routes shared domains exclusively to coffee-hub/v1
- **WHEN** 应用配置了共享原生 Ubiquity 容器并启用原生 iCloud 模式执行一次全量同步
- **THEN** `CloudDriveSyncEngine` SHALL 仅向 `openhoyi/v1/` 写入 OpenHOYI 专属域而跳过 4 类重叠域，重叠域统一由 `CoffeeHubBridgeEngine` 经 `coffee-hub/v1/` 收敛，不产生双域回写冲突或已删豆复活

#### Scenario: Free self-signed build preserves zero-entitlement folder picker behavior unchanged
- **WHEN** 应用未配置付费原生 iCloud Entitlements 或用户选择零权限文件夹同步模式
- **THEN** 系统 SHALL 完全沿用既有的 `SystemFolderPickerPresenter` / 文件拖放授权与全量 `CloudDriveSyncEngine` 同步行为，零功能降级
