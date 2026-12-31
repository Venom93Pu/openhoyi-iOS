# lan-full-peer-sync Specification

## Purpose
定义同局域网 Wi-Fi 下 iPad 与 iPhone 的全量双向增量同步规格（基于 `_openhoyi-sync._tcp` 兼容扩展、HMAC-SHA256 认证、大文件分块校验、Bonjour 发现、QR/PIN/批准配对、萃取与模拟沙盒安全门禁及零密钥泄漏边界）。

## Requirements

### Requirement: Mirror Export and Strict Path Allowlist
The sync mirror store SHALL export local live-sandbox data into a private backup-excluded mirror directory and MUST enforce a strict relative-path allowlist rejecting traversal, hidden files, symlinks, and oversized payloads.

#### Scenario: Allowlist accepts canonical sync paths and rejects unsafe paths
- **WHEN** a peer requests or uploads a file path under `devices/<deviceId>/<allowed>.json`, `shots/<shotId>.json|.tsv`, or `assets/bg-<64-hex>.jpg`
- **THEN** `LanFullSyncPathValidator` SHALL validate the path and enforce per-type byte limits
- **AND** any path containing `..`, leading `/`, `\`, control characters, unknown filenames, or symlinks MUST be rejected with an error.

#### Scenario: Mirror directory stays excluded from backup archives
- **WHEN** a full backup ZIP is exported while `<sandbox>/lan-full-sync-mirror/` contains mirrored sync artifacts
- **THEN** `AppBackupEngine` MUST exclude the mirror directory from the generated backup archive.

### Requirement: Backward-Compatible HMAC Full-Sync HTTP Endpoints
The LAN sync server host SHALL extend `_openhoyi-sync._tcp` with four HMAC-authenticated `POST` endpoints (`/v1/full-sync/index`, `/v1/full-sync/download`, `/v1/full-sync/upload`, `/v1/full-sync/commit`), MUST advertise `"full_sync_v1"` in `/v1/hello` when enabled, and MUST keep all nine existing BeanShelf endpoints and the 4 MiB body limit intact.

#### Scenario: Authenticated bidirectional incremental sync completes over loopback HTTP
- **WHEN** a paired client exchanges index, downloads missing files, uploads local changes in chunks, and calls `/v1/full-sync/commit`
- **THEN** both host and client SHALL converge on identical shots (with sample TSVs), custom curves, sequences, brew journal, shot reviews, bean inventory, AI reports, portable AI sessions, and allowed preferences
- **AND** requests with missing signatures, bad HMAC, replayed nonces, or expired timestamps MUST fail with HTTP `401`.

#### Scenario: Chunked upload transfers wallpapers larger than 4 MiB atomically
- **WHEN** a client uploads a `> 4.5 MiB` wallpaper asset split into `<= 1.5 MiB` raw chunks
- **THEN** each HTTP request body SHALL remain below the 4 MiB `HoyiHTTPLimits.beanShelfMaxBodyBytes` cap
- **AND** the host MUST verify the final SHA-256 digest before atomically committing the asset into the mirror directory.

### Requirement: Hardware, Extraction, Mock, and Secret Safety Gates
Full peer sync SHALL strictly pause during active or unsettled extractions, MUST refuse cross-mode or `.mock` leakage into `.live` storage, and MUST exclude all credentials, BLE UUIDs, and local bookmarks from sync traffic.

#### Scenario: Active extraction or backup write barrier rejects sync writes
- **WHEN** the host is actively extracting, unsettled, or paused by a backup export/restore write barrier
- **THEN** `/v1/full-sync/*` write endpoints MUST reject requests with HTTP `503 SERVICE_UNAVAILABLE` without corrupting local stores
- **AND** the client SHALL defer automatic sync until the extraction settles.

#### Scenario: Secrets and local device credentials never leak across peers
- **WHEN** two paired devices run full bidirectional LAN sync
- **THEN** BLE passwords, AI API keys, `credentialEpoch`, LAN HMAC tokens, Open MCP tokens, Visualizer credentials, local `"devices"` BLE UUIDs, and `mock-sandbox/` data MUST never appear in mirrored files or HTTP payloads
- **AND** the client HMAC token MUST reside exclusively in `CredentialVault`.

### Requirement: Bonjour Discovery, QR/PIN Pairing, and Adaptive Settings UI
The app SHALL discover nearby OpenHOYI LAN sync hosts via `_openhoyi-sync._tcp`, support 6-digit PIN, host-approval, QR deep-link (`openhoyi://sync-pair?...`), and manual IP pairing, and render a flat stack-safe Settings card for both iPad and iPhone (including iPhone 18 Pro Max).

#### Scenario: QR pairing deep link opens pairing flow without polluting curve import
- **WHEN** the app receives an `openhoyi://sync-pair?v=1&host=...&port=...&sid=...` URL
- **THEN** `AppShellStore` SHALL stage the parsed pairing payload for the LAN pairing sheet
- **AND** `pendingIncomingCurveImport` MUST remain `nil`.

#### Scenario: Settings card and pairing sheet meet touch, layout, and offline UX invariants
- **WHEN** the user opens Settings on iPad landscape two-pane or iPhone portrait single-column
- **THEN** the LAN full sync card SHALL render above iCloud Drive sync with `>= 48x48pt` controls, `Text(verbatim:)` for addresses/ports/PINs, `.hoyiTypeBoundary()` isolation, and quiet status fallback when the host is offline
- **AND** unit/loopback E2E and dual-simulator XCUITest coverage SHALL be reported separately from real-hardware Wi-Fi verification.
