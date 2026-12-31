# Tasks: LAN Full Cross-Device Incremental Sync (`v0.8.0`)

## 1. OpenSpec & Data Mirror Layer (`HoyiData`)
- [x] 1.1 Validate OpenSpec change `lan-full-peer-sync` (`openspec validate --all --strict --no-interactive`).
- [x] 1.2 Expose `CloudDriveSyncEngine.publishLocalSnapshot(to:syncAppearanceAndWallpaper:isExtractionActive:)` in `Sources/HoyiData/Sync/CloudDriveSyncEngine.swift`.
- [x] 1.3 Implement `LanFullSyncPathValidator` and `LanFullSyncMirrorStore` in `Sources/HoyiData/Sync/LanFullSyncMirror.swift` (allowlist, SHA-256 manifest, chunked staging & atomic commit, symlink/size guards).

## 2. Protocol, Host Bridge, Bonjour Discovery & Client (`HoyiNetwork`)
- [x] 2.1 Add `LanFullSyncProtocol` wire DTOs, error types, and delegate protocol in `Sources/HoyiNetwork/FullSync/LanFullSyncProtocol.swift`.
- [x] 2.2 Implement `LanFullSyncHostBridge` in `Sources/HoyiNetwork/FullSync/LanFullSyncHostBridge.swift`.
- [x] 2.3 Extend `BeanShelfSyncServerHost` (`Sources/HoyiNetwork/BeanShelf/BeanShelfSyncServerHost.swift`) with optional `fullSyncDelegate`, dynamic `"full_sync_v1"` capability, and HMAC/barrier-guarded `/v1/full-sync/{index,download,upload,commit}` routes.
- [x] 2.4 Expose `setFullSyncDelegate(_:)` in `LanEcosystemCoordinator` and preserve wiring across `rebuildBeanShelfStack`.
- [x] 2.5 Implement `LanSyncPeerBrowser` (`NWBrowser` for `_openhoyi-sync._tcp`) in `Sources/HoyiNetwork/FullSync/LanSyncPeerBrowser.swift`.
- [x] 2.6 Implement `LanFullSyncClient` (ephemeral no-redirect `URLSession`, LAN/loopback host policy, PIN & approval pairing, chunked bidirectional sync) in `Sources/HoyiNetwork/FullSync/LanFullSyncClient.swift`.

## 3. App Integration & Universal Settings UI (`HoyiApp`)
- [x] 3.1 Implement `LanFullSyncCoordinator` in `Sources/HoyiApp/Devices/LanFullSyncCoordinator.swift` (Keychain token storage, Bonjour IP auto-refresh, 4s debounced auto-sync, quiet offline status).
- [x] 3.2 Implement `AppShellStore+LanFullSync.swift` and wire lifecycle hooks (launch, foreground, post-shot, `@Observable` local edits, host bridge attachment, backup restore rebind, `openhoyi://sync-pair?...` deep-link routing without polluting `pendingIncomingCurveImport`).
- [x] 3.3 Build flat stack-safe `LanFullSyncSettingsSection.swift` and `LanFullSyncPairSheet.swift` and mount in `AppSettingsM1View.swift` & `AdaptiveRootShell.swift`.
- [x] 3.4 Run `xcodegen generate` to sync `OpenHOYI.xcodeproj`.

## 4. Automated Verification, Packaging & Release (`v0.8.0`)
- [x] 4.1 Add loopback two-device HTTP E2E & security/chunking tests in `Tests/HoyiNetworkTests/LanFullSyncLoopbackE2ETests.swift` and run `swift test`.
- [x] 4.2 Add dual-simulator UI coverage in `UITests/HoyiAppUITests/M2SettingsAndBackupUITests.swift` and run `bash scripts/run_dual_sim_uitests.sh --suite M2SettingsAndBackupUITests,M5cDeviceHubLanUITests`.
- [x] 4.3 Archive `lan-full-peer-sync`, replace any `TBD` Purpose in archived spec, and run `openspec validate --all --strict --no-interactive && openspec validate --archived --strict --no-interactive`.
- [x] 4.4 Run Release `arm64` build + `python3 scripts/audit_release_stack_depth.py` (`DEMANGLE_BAILOUTS=0`, `MAX_DEMANGLED < 12,000`), package `build/OpenHOYI-v0.8.0-unsigned.ipa` + `build/SHA256SUMS.txt`, update `README.md` / `README_EN.md` / `website/`, run `python3 scripts/audit_public_safety.py`, push to `Venom93Pu/openhoyi-iOS`, and publish GitHub Release `v0.8.0`.
