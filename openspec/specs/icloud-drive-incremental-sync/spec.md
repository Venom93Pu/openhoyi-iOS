# icloud-drive-incremental-sync Specification

## Purpose
Define zero-entitlement iCloud Drive folder incremental sync across iPad and iPhone self-signed universal builds, covering per-device directory isolation, immutable shot shards, content-addressed wallpaper sync, bean inventory anti-double-deduction, strict credential exclusion, and cross-device portable AI session re-encryption.

## Requirements

### Requirement: Zero-Entitlement iCloud Drive Folder Authorization and Safe Coordination
The app SHALL sync through a user-authorized iCloud Drive folder using `UIDocumentPickerViewController` (`.folder`), local-only Security-Scoped Bookmarks, and `NSFileCoordinator` without adding any iCloud or CloudKit Entitlements. Sync I/O MUST reject symlinks and path traversal, and SHALL request on-demand download for `.icloud` placeholder files with bounded timeout and graceful fallback.

#### Scenario: Zero-entitlement authorized folder handles `.icloud` placeholders safely
- **WHEN** a user authorizes an iCloud Drive folder on a self-signed universal build and a peer device's file appears as an unmaterialized `.icloud` placeholder
- **THEN** the engine SHALL trigger `startDownloadingUbiquitousItem(at:)` within a bounded timeout without requiring iCloud entitlements, and SHALL gracefully degrade without corrupting local stores if download times out

#### Scenario: Symlink or permission loss halts sync safely
- **WHEN** a sync path resolves to a symlink or the Security-Scoped Bookmark loses access permission
- **THEN** the sync engine MUST abort access immediately, MUST NOT follow the symlink, and SHALL surface a re-authorization recovery entry in settings

### Requirement: Per-Device Conflict-Free Directory Layout and Deterministic Plaintext Merge
Sync MUST use plaintext JSON (`schemaVersion = 1`) with no passphrase encryption. Devices SHALL write mutable files only under `devices/<deviceId>/`, immutable shots under `shots/<shotId>.*`, and wallpapers under `assets/bg-<sha256>.jpg`. Merging SHALL combine all device folders via `updatedAtMs` LWW + `SyncTombstone`, bean ledger deduplication (`>= 0g` floor), and `AppBackupSpec.allPreferences` gated by `syncAppearanceAndWallpaper`.

#### Scenario: Concurrent two-device edits and bean deductions merge without conflict copies
- **WHEN** iPad and iPhone independently brew shots, deduct bean inventory, edit different curves, and delete one curve with a tombstone
- **THEN** each device SHALL write only under its own `devices/<deviceId>/` directory and immutable `shots/<shotId>` files, and merging SHALL preserve both bean deductions with `>= 0g` balance, union both shots, and honor the deletion tombstone

#### Scenario: Appearance and wallpaper toggle scopes cross-device preference sync
- **WHEN** `syncAppearanceAndWallpaper` is disabled while syncing `AppBackupSpec.allPreferences`
- **THEN** functional preferences SHALL sync across devices while local appearance and wallpaper groups MUST remain device-local and unchanged

### Requirement: Portable Sanitized AI Session Re-Encryption Sync
`PortableAiSessionSync` SHALL export decrypted readable AI sessions (text turns, tool summaries, structured proposals) plus non-sensitive `provider_profiles_v1.json`, and MUST strip all images, screenshots, PDF binaries, API keys, and `credentialEpoch`. Peer devices SHALL merge and re-encrypt sessions into `AiSessionStore` using local `AiKeyStore` master key and `credentialEpoch` while keeping fail-closed protection.

#### Scenario: Cross-device AI session sync strips media and re-encrypts with peer local key
- **WHEN** Device A exports an AI session containing text turns, a structured curve proposal, and attached screenshot/PDF items, and Device B imports it
- **THEN** the synced `ai_sessions.json` MUST contain zero image/PDF binaries and zero API keys or `credentialEpoch`, and Device B SHALL re-encrypt the merged session using Device B's local `AiKeyStore` master key and `credentialEpoch`

### Requirement: Strict Security Exclusions, Active-Shot Pause, and Mock Isolation
Sync MUST exclude BLE passwords, AI API keys, `credentialEpoch`, BeanShelf HMAC, Open MCP tokens, Visualizer credentials, `"devices"` BLE UUIDs, bookmark data, and `mock-sandbox/`. Auto-sync (launch, foreground, post-shot, 4s debounce) MUST pause when `isShotActiveOrUnsettled` is true or in `.mock` mode. `CloudDriveSyncSettingsSection` SHALL maintain `>= 48x48pt` targets and `.hoyiTypeBoundary()`.

#### Scenario: Active extraction or Mock sandbox strictly blocks sync disk I/O
- **WHEN** an extraction is active or unsettled (`isShotActiveOrUnsettled == true`) or the app is running in `.mock` sandbox mode
- **THEN** `CloudDriveSyncCoordinator` MUST suppress automatic sync triggers and MUST NOT write any files to the authorized sync folder

#### Scenario: Sensitive credentials and local BLE identities never enter sync directory
- **WHEN** a full sync export runs after configuring coffee passwords, AI keys, BeanShelf/Open MCP/Visualizer secrets, and remembered BLE devices
- **THEN** the serialized files in the sync folder MUST contain zero credential material, zero `"devices"` BLE UUID entries, and zero `mock-sandbox/` data
