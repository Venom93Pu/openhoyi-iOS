# OpenHOYI iOS / iPadOS M5c（BeanShelf 局域网同步 + Open MCP 服务端 + 无打印机 DeviceHub 工作台）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:subagent-driven-development` (recommended) or `superpowers:executing-plans` to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver Milestone **M5c** (`m5c-lan-beanshelf-and-open-mcp`) of the standalone private Universal Swift 6 / SwiftUI app (`openhoyi-iOS`) — adding a zero-third-party-SDK pure Swift 6 `HoyiNetwork` module built on Apple `Network.framework` (`NWListener` / `NWConnection` / `NWListener.Service` Bonjour / `NWPathMonitor`), implementing full wire-compatible **BeanShelf LAN bidirectional sync** (9 endpoints, 6-digit PIN + 5-fail lockout, white-pad offline QR, HMAC-SHA256 + ±300s + 4096-entry Nonce cache, serial `syncTxLock`, P0 anti-double-deduction, `>=0g` floor convergence, `files/bean_sync_links_v1.json` via `BeanSyncLinkStore`) and **Open MCP Server** (`2025-03-26` Streamable HTTP + independent 8-slot SSE pool, 7-level minimal scopes defaulting to `read` only, all 26 tools reusing M5a `HoyiData/DomainBridge/`, 2 subscribable resources, 200-event `Last-Event-ID` replay, 20-item proposal inbox routed into native editors via `DomainEditorDraftTokens.shared`, 200-entry audit log, noise-filtered state normalizer, and 12-gate conservative `sleep_coffee_machine` / `disconnect_device` control), paired with honest foreground-only screen-awake coordination, backup-restore concurrency barriers, and the printer-free dual-group `DeviceHubWorkbenchView` upgrading the `.scale` tab while preserving the 6-Tab shell invariant and 1 MB real-device stack safety.

**Architecture:** Minimal shared scaffolding (`StorageSandbox.networkDirectory`, `AppBackupSpec` 23-group exclusion, `BeanSyncLinkStore`, `Info.plist` Bluetooth copy cleanup, `IdleTimerPolicy`, `LiveRuntimeBridge` remote-sleep read-only busy indicator, `Package.swift`/`project.yml`, and shared `HoyiNetwork/Transport` + `LanWireIdentity`) lands first (**Wave 1: Tasks 1–2**). Next, **Track 2A (`HoyiNetwork/BeanShelf/*` + `Tests/HoyiNetworkTests/BeanShelf*`)** and **Track 2B (`HoyiNetwork/OpenMCP/*` + `Tests/HoyiNetworkTests/OpenMcp*`)** execute **in true parallel with zero file overlap**, both reusing `HoyiData/DomainBridge/` and proving full protocol correctness via real loopback `NWListener` E2E tests under `swift test` (**Wave 2: Tasks 3–6**). App-lifecycle wiring (`LanEcosystemCoordinator`, `AppShellStore+M5cLan`, foreground drain / screen-awake / backup-restore barriers) and the flat Universal printer-free `DeviceHubWorkbenchView` + shared proposal editor handoff layer on top (**Wave 3: Tasks 7–8**), verified by dual-simulator parallel XCUITests via `scripts/run_dual_sim_uitests.sh` + `-UITEST_DISABLE_ANIMATIONS`, Release `arm64` symbol stack-depth audit via `scripts/audit_release_stack_depth.py`, OpenSpec strict validation, and public-safety audit (**Wave 4: Tasks 9–10**).

**Tech Stack:** Swift 6 (`actor`, `async/await`, `Swift Testing`), SwiftPM, Apple `Network.framework` (`NWListener`, `NWConnection`, `NWListener.Service`, `NWTXTRecord`, `NWPathMonitor`), `Darwin` (`getifaddrs`), `CryptoKit` (`HMAC<SHA256>`, `SHA256`), `Security` (`SecRandomCopyBytes`, `KeychainCredentialVault`), `CoreImage` (`CIQRCodeGenerator`), SwiftUI + `@Observable` (iOS / iPadOS 17.0+), XcodeGen (`project.yml`), XCUITest (`HoyiAppUITests`).

**Spec:** Master design [2026-12-30-m5-ecosystem-and-sync-design.md](../specs/2026-12-30-m5-ecosystem-and-sync-design.md) & OpenSpec [m5c-lan-beanshelf-and-open-mcp](../../../openspec/changes/m5c-lan-beanshelf-and-open-mcp/specs/m5c-lan-beanshelf-and-open-mcp/spec.md).

---

## Global Constraints

- **Upstream boundary:** `../openhoyi` (`$OPENHOYI_UPSTREAM`) is strictly read-only; NEVER modify, commit, branch, or push to `boolean93/openhoyi`.
- **Public safety & privacy:** Personal GitHub identity only (`Venom93Pu <6291759+Venom93Pu@users.noreply.github.com>`); zero employer/company assets, internal domains, corporate emails, local host home-directory absolute paths, or signing secrets in code, tests, docs, or commits; run `python3 scripts/audit_public_safety.py --fast` during iteration and full `python3 scripts/audit_public_safety.py` (0 findings) before every push.
- **Zero unauthorized machine control & conservative remote sleep gate (hard red line):** NEVER expose heating, start/stop extraction, emergency stop, machine setting writes, temperature/schedule/cup-reset/quick-slot changes, scale tare, or credential reads over LAN/MCP. Open MCP `sleep_coffee_machine` MUST enforce all 12 raw safety gates, MUST consult `LiveRuntimeBridge.canAcceptRemoteSleepCommand()` and raw unfiltered safety state (NEVER reusing `#371` UI-silenced `unknownWriteKind`, NEVER triggering `clearQuietNonSafetyRecoveryIfIdle()`), and MUST call `enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)` (Mock routes to `MockDeviceRuntime.sleepNow()`).
- **Explicit exclusions:** Strictly EXCLUDE Direction 4 (Supvan BLE label printer & AirPrint / ESC-POS receipts) — zero printer UI placeholders anywhere, remove residual `"and label printer"` from `Config/Info.plist`, and retain only safe idempotent no-ops for `label_printer` / `receipt_printer` in MCP `disconnect_device`. Strictly EXCLUDE background keep-alive hacks (no extra `UIBackgroundModes`, no Multicast/CloudKit/Push/Associated Domains entitlements, no App Extensions), third-party HTTP/SSE libraries, and any third-party analytics/RUM SDK. NEVER add a 24th `PreferenceGroup` (keep exact 23 groups; keep `beanshelf_sync_prefs` backed up; exclude `open_mcp_service`, `lan_device_identity`, `network/`, and all credentials from backups).
- **OpenSpec SDD gate:** Maintain full alignment with `openspec/changes/m5c-lan-beanshelf-and-open-mcp/` and pass `openspec validate --all --strict --no-interactive` with 0 errors and 0 warnings before commit.
- **Single-target Universal & 1 MB stack safety:** Preserve 1 Application Target (`HoyiApp`, `TARGETED_DEVICE_FAMILY: "1,2"` for iPad 11" landscape + iPhone 18 Pro Max portrait/landscape) and the 6-Tab shell invariant (`brew/curves/history/beans/scale/settings`, `0pt` preheat rail card delta); run `xcodegen generate` after adding/moving any Swift file under `Sources/HoyiApp/`; keep every new SwiftUI panel/row/sheet flat with `.hoyiTypeBoundary()` and `VStack` for bounded short lists (`<= 20` items), passing `python3 scripts/audit_release_stack_depth.py` (`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`).
- **Verification boundaries:** Pure Swift unit tests, loopback `NWListener` E2E tests, and dual-simulator Mock XCUITests are `单测 / Mock / 模拟器已验`. Real iOS local-network permission prompt, real LAN BeanShelf companion app pairing/sync, real LAN Mac MCP client SSE + proposal approval, real background-drain/foreground-rebuild, and physical HOYI machine `sleep_coffee_machine` / `disconnect_device` MUST be labeled **`待真机验收`**.

## Review Focus

1. **Native `Network.framework` Transport, Wire-Identity Decoupling, `networkDirectory` & 23-Group Backup Boundary:** `StorageSandbox.networkDirectory` (`<root>/network/`, `0o700` + `isExcludedFromBackup = true` + symlink rejection) MUST be in `allSubdirectories` and `"network/"` + `"beanshelf_sync_secrets_v1.json"` + `"open_mcp_clients_v1.json"` + `"open_mcp_proposals_v1.json"` + `"open_mcp_audit_v1.json"` + `"open_mcp_events_v1.json"` + `"open_mcp_service"` + `"lan_device_identity"` in `AppBackupSpec.excludedArtifacts`; `PreferenceGroup.allCases.count` stays `23` with `beanshelf_sync_prefs` and `files/bean_sync_links_v1.json` (`BeanSyncLinkStore` using `CanonicalJSONChecksum` + `DurableFileStore.writeAtomicDurable` `F_FULLFSYNC`) 100% Android backup roundtrip compatible; `Config/Info.plist` removes `"and label printer"` while preserving `NSLocalNetworkUsageDescription` and `NSBonjourServices`; `LanWireIdentity` NEVER reads `Bundle.main.bundleIdentifier` (Live `io.openhoyi.mobile`/`release` `:19731/:19733`, Mock `io.openhoyi.mobile.mock`/`mock` `:19732/:19734`, local non-backed-up display alias default `OpenHOYI iPad`/`OpenHOYI iPhone` truncated to `<= 32` UTF-8 bytes); `HoyiHTTPParser` & `HoyiNWHTTPServer` enforce `<= 16 KiB`/`<= 64` headers, `4 MiB`/`2 MiB` body caps, reject `Transfer-Encoding` & `..`/`\`/`\0` path traversal, `15s` short-request read timeout, `16`/`4` concurrency caps, `EADDRINUSE` ephemeral port fallback, and `EACCES`/`-65570` local-network permission denial mapping → pinned in **Task 1 & Task 2**.
2. **BeanShelf 9-Endpoint Sync Security, Serial `syncTxLock`, P0 Anti-Double-Deduction & `>= 0g` Convergence:** Full 9 endpoints over `_openhoyi-sync._tcp`, 6-digit PIN (`60s` TTL, dual `clientId` + `IP` 5-failure 5m lockout, `/v1/pair/poll` one-shot `authToken` delivery cleared immediately), pure white-padded offline `openhoyi://sync-pair?...` QR, constant-time HMAC-SHA256 verification (5-line canonical string + ±300s clock skew + 4096-entry 5m `NonceCache`), global serial `syncTxLock` actor across `/v1/sync/*`, symmetric P0 anti-double-deduction, positive-first + `sync-floor-clamp:<eventId>` `>= 0g` convergence, **strictly NEVER exporting `BeanPreparationStore` staged doses**, PR #327 compensated temperature, historical backfill (`deductedDoseMg = 0`), `/commit` ACK-gated persistence into `BeanSyncLinkStore`, and `.live` Keychain-only vs `.mock` `InMemoryCredentialVault` secret isolation → pinned in **Task 3 & Task 4**.
3. **Open MCP `2025-03-26`, 7-Level Minimal Scopes, 26 Tools via `DomainBridge`, Independent 8-Slot SSE Hub & Proposal Inbox:** Streamable HTTP + SSE over `_openhoyi-mcp._tcp`, version negotiation (`2025-03-26`, compat `2025-06-18` / `2024-11-05`), 6-digit PIN/QR approval + manual one-shot `ohmcp_<48hex>` (`.live` Keychain SHA-256 constant-time lookup, `.mock` `InMemoryCredentialVault`), `16` sessions (`30m` TTL), independent `OpenMcpSseHub` (`<= 8` SSE, `64`-frame queue, telemetry/keepalive drop-oldest vs event overflow disconnect, passive EOF watcher, `25s` keepalive), `<root>/network/` persistence for 200 events (`Last-Event-ID` replay), 20 proposals, and 200 audit entries, 2 subscribable resources (`openhoyi://events` & ~1Hz `openhoyi://telemetry/live` with zero-subscriber zero overhead), 7 scopes defaulting strictly to `read` only (`-32003 Forbidden` on unauthorized `tools/call`), and all 26 tools reusing `HoyiData/DomainBridge/` with 4 proposal tools strictly returning `saved: false` until manually saved in a native editor via `DomainEditorDraftTokens.shared` → pinned in **Task 5 & Task 6**.
4. **12-Gate Conservative Hardware Control, State Normalizer, Foreground Lifecycle (`.inactive` vs `.background`) & Backup Export/Restore Concurrency Barrier:** `disconnect_device` performs transport-only disconnect on `coffee`/`scale` with 5m auto-reconnect pause and safe idempotent no-ops on `label_printer`/`receipt_printer`; `sleep_coffee_machine` passes all 12 raw safety gates via `LiveRuntimeBridge.remoteSleepGateSnapshot()` + `canAcceptRemoteSleepCommand()` sharing one exact source of truth (folding `boilerTargetSteps.active`, `autoRefreshInFlight`, `pendingIdleFreshStart != nil`, and `downlinkRecovery.snapshot.isControlUnresponsive` 1:1 with zero divergence, NEVER reading `#371` filtered UI fields, NEVER calling `clearQuietNonSafetyRecoveryIfIdle()`, invoking `enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)`, Mock calling `MockDeviceRuntime.sleepNow()`); `OpenMcpDeviceStateNormalizer` suppresses transient states, enforces 10s offline debounce, immediate manual-disconnect convergence, 15s `ASLEEP`/`OFFLINE` disambiguation, and zero false `alarm.cleared` on `0x80` frames; foreground-only contract strictly distinguishes `.inactive` (iOS local-network permission prompt / Control Center / banner MUST NOT tear down `NWListener` or Bonjour) from `.background` (ONLY `.background` triggers `beginBackgroundTask` `<= 15s` drain, `: server-suspending-background\n\n`, and listener teardown -> `.suspendedInBackground`; `.active` rebuilds only when suspended/stopped-while-enabled); `IdleTimerPolicy` includes `isLanServiceRunning`; `AppShellStore.isDeviceBusyForBackup` includes in-flight LAN writes; manual & automatic `exportBackup` acquire a lightweight write-pause barrier (`pauseWritesForBackupExport()` / `defer resumeWritesAfterBackupExport()`, rejecting new writes and draining in-flight writes WITHOUT tearing down listeners/SSE) to prevent cross-file snapshot tearing between `bean_inventory_v1.bin` and `files/bean_sync_links_v1.json`; `restoreBackup` suspends/drains LAN servers (emitting `: server-reloading-backup\n\n`), invalidates `DomainEditorDraftTokens.shared`, reloads `BeanSyncLinkStore` & core stores on success, expires stale proposals, AND **MUST also call `await reloadLanAfterBackupRestore()` inside its `catch` rollback path** so a failed backup validation never leaves LAN stuck suspended; `.live <-> .mock` switch performs full teardown; `handleIncomingURL` safely ignores `sync-pair`/`mcp-pair` → pinned in **Task 1, Task 5, Task 6 & Task 7**.
5. **Printer-Free Dual-Group `DeviceHubWorkbenchView`, 6-Tab & Settings Zero-Regression, Dual-Sim Parallel XCUITests & 1 MB Stack Gate:** Preserve 6 top-level tabs and `0pt` `preheat_rail_card` invariant; upgrade `.scale` tab to dual-group `DeviceHubWorkbenchView` (`设备`: coffee/scale; `局域网联动`: BeanShelf/Open MCP; zero printer items; preserve all existing device/machine-settings accessibility IDs; warm-gold attention badge on `.scale` tab); append lightweight Settings shortcut at bottom of left column after `AiSettingsSectionCard` (0pt displacement on existing Settings UITests); adapt iPad 11" landscape two-pane (`>= 840×360pt`) + iPhone 18 Pro Max portrait/landscape safe areas; `>= 48×48pt` hit targets, pure white QR pad, Apple HIG proposal button order (**left `拒绝` / right `审阅并确认`**), zero safety Toasts, zero internal enum strings; flat subviews + `VStack` short lists + `.hoyiTypeBoundary()`; verify via `scripts/run_dual_sim_uitests.sh --full` (`-UITEST_DISABLE_ANIMATIONS`), `scripts/audit_release_stack_depth.py`, and `scripts/audit_public_safety.py` → pinned in **Task 8, Task 9 & Task 10**.

---

## File Structure

```text
Package.swift                                                    # Modify: add HoyiNetwork library/target & HoyiNetworkTests testTarget
project.yml                                                      # Modify: add HoyiNetwork product dependency to single HoyiApp target
Config/Info.plist                                                # Modify: remove residual "and label printer" from NSBluetoothAlwaysUsageDescription
Sources/
├── HoyiData/
│   ├── StorageSandbox.swift                                     # Modify: add networkDirectory (<root>/network/, 0o700 + isExcludedFromBackup = true) into allSubdirectories
│   ├── AppBackupSpec.swift                                      # Modify: append "network/", open_mcp_*, open_mcp_service, lan_device_identity, beanshelf_sync_secrets_v1.json to excludedArtifacts (keep 23 groups & beanshelf_sync_prefs)
│   └── BeanSyncLinkStore.swift                                  # Create: atomic F_FULLFSYNC actor reading/writing files/bean_sync_links_v1.json with CanonicalJSONChecksum (100% Android compatible)
├── HoyiPresentation/
│   └── PreheatShellPolicy.swift                                 # Modify: extend IdleTimerPolicy.shouldDisableIdleTimer(..., isLanServiceRunning: Bool = false)
├── HoyiBluetooth/
│   └── LiveRuntimeBridge.swift                                  # Modify: expose sleepWriteInProgress & read-only RemoteSleepGateSnapshot alongside existing canAcceptRemoteSleepCommand() / enterSleep(cancelPreheatFirst:allowSilentRecoveryClear:)
├── HoyiNetwork/                                                 # Create: pure Swift 6 SwiftPM module (deps: HoyiProtocol, HoyiSession, HoyiData, HoyiDiagnostics)
│   ├── HoyiNetworkModule.swift                                  # Create: module anchor
│   ├── Core/
│   │   ├── LanWireIdentity.swift                                # Create: mode-decoupled serverAppId/buildType/ports (Live 19731/19733 vs Mock 19732/19734), UTF-8 <=32B truncation, non-backup display alias helper
│   │   └── LanDiagnostics.swift                                 # Create: closed-set LAN diagnostic event recorder (zero secret/token leakage) into TraceStore
│   ├── Transport/
│   │   ├── HoyiHTTPModels.swift                                 # Create: HTTPRequest, HTTPResponse, HTTPAction (.response / .sseUpgrade), bounded limits & errors
│   │   ├── HoyiHTTPParser.swift                                 # Create: incremental HTTP/1.1 parser (<=16 KiB/64 headers, 2/4 MiB body, reject Transfer-Encoding & traversal)
│   │   ├── HoyiNWHTTPServer.swift                               # Create: NWListener + NWConnection actor server (15s read timeout, 16/4 concurrency cap, EADDRINUSE fallback, permission-denied mapping, SSE handoff)
│   │   ├── BonjourServiceAdvertiser.swift                       # Create: NWListener.Service + NWTXTRecord builder + UTF-8 truncation + DNS policy-denied classifier
│   │   └── LANAddressMonitor.swift                              # Create: NWPathMonitor + getifaddrs IPv4 monitor (prefer en* RFC1918, filter utun/pdp_ip/awdl/llw)
│   ├── BeanShelf/                                               # Track 2A exclusive write ownership
│   │   ├── SyncProtocol.swift                                   # Create: v=1 constants, 9 routes, error codes, capability list, event prefixes
│   │   ├── SyncSigner.swift                                     # Create: CryptoKit HMAC-SHA256 5-line signer/verifier, constant-time eq, 6-digit PIN, 256-bit Base64URL token, 4096-entry 5m NonceCache, dual clientId+IP 5-fail 5m lockout
│   │   ├── SyncPairingQRCodec.swift                             # Create: openhoyi://sync-pair?... encoder/decoder
│   │   ├── SyncDTOs.swift                                       # Create: strict Codable/JSON DTOs for all 9 endpoints (explicit null semantics)
│   │   ├── SyncMatcher.swift                                    # Create: normalized name matching, 1-day roast tolerance, "、" <-> " · " flavor bridge, field LWW, positive-first >=0g floor convergence planner
│   │   ├── BeanSyncSecretsStore.swift                           # Create: serverId & paired peer authToken store (.live Keychain only, .mock InMemoryCredentialVault)
│   │   ├── BeanShelfSyncBackend.swift                           # Create: 5-step sync engine (reconcile / LWW beans / ledger P0 anti-double-deduction, zero prepared dose export / brews PR #327 temp + backfill / commit ACK)
│   │   └── BeanShelfSyncServerHost.swift                        # Create: 9-endpoint router, PIN state machine, HMAC+Nonce gate, serial syncTxLock actor, in-flight write counter
│   ├── OpenMCP/                                                 # Track 2B exclusive write ownership
│   │   ├── OpenMcpProtocol.swift                                # Create: 2025-03-26 version negotiation, 7-level OpenMcpScope, ohmcp_<48hex> generator & SHA-256 constant-time verifier, openhoyi://mcp-pair QR codec
│   │   ├── OpenMcpStores.swift                                  # Create: OpenMcpClientStore (.live Keychain / .mock InMemory) + <root>/network/ actors: OpenEventLog (200), OpenMcpProposalInbox (20), OpenMcpAuditLog (200)
│   │   ├── OpenMcpSseHub.swift                                  # Create: independent SSE pool actor (<=8 connections, 64-frame queue, telemetry drop-oldest / event overflow close, passive EOF watcher, 25s keepalive)
│   │   ├── OpenMcpDeviceStateNormalizer.swift                   # Create: pure Swift normalizer (injectable monotonic clock, transient suppression, 10s offline debounce, 15s ASLEEP/OFFLINE, 0x80 no false alarm.cleared)
│   │   ├── HoyiNetworkDeviceBridge.swift                        # Create: Sendable device-bridge protocol & raw 12-gate safety snapshot (zero HoyiBluetooth compile coupling)
│   │   ├── OpenMcpDeviceControl.swift                           # Create: disconnect_device (coffee/scale + printer idempotent no-ops) & 12-gate conservative sleep_coffee_machine orchestrator
│   │   ├── OpenMcpToolRegistry.swift                            # Create: all 26 tools, JSON schemas, annotations, scope enforcement (-32003), reusing HoyiData/DomainBridge/
│   │   └── OpenMcpServerHost.swift                              # Create: /v1/mcp (POST/GET/DELETE/OPTIONS) & /v1/mcp-pair/* routes, 16-session 30m TTL, Last-Event-ID replay, client JSON config generator
│   └── Runtime/
│       └── LanEcosystemCoordinator.swift                        # Create: unified actor/coordinator for BeanShelf + Open MCP lifecycle, background drain, backup-restore suspend/resume, sandbox teardown & status snapshots
└── HoyiApp/
    ├── Shell/
    │   ├── AppShellStore.swift                                  # Modify: own AppLanCoordinator, integrate isAnyLanServiceRunning into shouldDisableIdleTimer, include hasLanInFlightWriteTransaction in isDeviceBusyForBackup, dedicated .inactive vs .background LAN lifecycle & sandbox-switch hooks
    │   ├── AppShellStore+M2.swift                               # Modify: wrap exportBackup in LAN write-pause barrier, call prepareLanForBackupRestore() before restoreBackup, instantiate/reload BeanSyncLinkStore & call reloadLanAfterBackupRestore() on BOTH success and catch rollback paths
    │   ├── AppShellStore+M5cLan.swift                           # Create: @MainActor bridge wiring HoyiNetworkDeviceBridge (LiveRuntimeBridge / MockDeviceRuntime), AppLanCoordinator, proposal inbox -> DomainEditorDraftTokens handoff, post-shot/journal/device event forwarding
    │   └── AdaptiveRootShell.swift                              # Modify: render DeviceHubWorkbenchView in .scale tab, add warm-gold pending badge on .scale tab (0pt rail invariant), host shared proposal editor handoff Sheet
    ├── AI/
    │   └── AiEditorHandoffSheets.swift                          # Modify: support generalized proposal source (AI or Open MCP) calling onProposalCommitted / onProposalStale callbacks over DomainEditorDraftTokens.shared
    ├── HoyiAppMain.swift                                        # Modify: strictly distinguish .inactive (never tear down LAN) vs .background (trigger beginBackgroundTask drain) and wrap auto-backup in LAN export write-pause barrier
    └── Devices/
        ├── AppLanCoordinator.swift                              # Create: @MainActor @Observable shell adapter wrapping LanEcosystemCoordinator for SwiftUI views & UIApplication beginBackgroundTask drain
        ├── DeviceConnectionView.swift                           # Modify: extract reusable coffee/scale/scanner subviews preserving all existing accessibility IDs (coffee_auto_connect_toggle, scale_auto_connect_toggle, device_connection_downlink_danger_banner)
        ├── DeviceHubWorkbenchView.swift                         # Create: printer-free dual-group workbench (Devices: Coffee/Scale; LAN Links: BeanShelf/Open MCP) with iPad two-pane split & iPhone NavigationStack
        ├── BeanShelfSyncPaneView.swift                          # Create: BeanShelf status hero, foreground-active capsule, LAN alias editor, 6-digit PIN + white-pad QR, pending pair card, paired peers list
        ├── OpenMcpPaneView.swift                                # Create: Open MCP hero, foreground-active capsule, endpoint copy, pending pair 7-scope approval, pinned proposal inbox, PIN/QR, clients list
        ├── OpenMcpProposalInboxView.swift                       # Create: proposal cards (left 拒绝 / right 审阅并确认, >=48pt) routing to shared native editor handoff
        ├── OpenMcpManualClientSheet.swift                       # Create: manual client creation (7 scopes, read-only default) + one-shot ohmcp_<48hex> token & MCP JSON copy sheet
        ├── OpenMcpAuditLogSheet.swift                           # Create: read-only bounded audit log timeline sheet
        ├── LanQrCodeView.swift                                  # Create: CoreImage CIQRCodeGenerator crisp interpolation(.none) QR rendered inside fixed pure-white rounded pad
        └── AppSettingsM1View.swift                              # Modify: append lightweight DeviceHub/LAN shortcut card at bottom of left column after AiSettingsSectionCard (0pt existing UITest displacement)
Tests/
├── HoyiDataTests/
│   └── M5cSandboxAndBeanSyncLinksTests.swift                    # Create: networkDirectory 0o700/isExcludedFromBackup, excludedArtifacts, 23-group backup + BeanSyncLinkStore CanonicalJSONChecksum roundtrip
├── HoyiPresentationTests/
│   └── M5cIdleTimerPolicyTests.swift                            # Create: IdleTimerPolicy with isLanServiceRunning true/false
├── HoyiNetworkTests/
│   ├── Support/HoyiNetworkTestSupport.swift                     # Create: temp StorageSandbox helpers, raw loopback NWConnection HTTP/SSE client, mock device bridge
│   ├── HoyiNetworkTransportTests.swift                          # Create: LanWireIdentity decoupling, HTTP parser limits/traversal/Transfer-Encoding, NWListener loopback, EADDRINUSE fallback, permission error mapping
│   ├── BeanShelfSyncSignerAndMatcherTests.swift                 # Create [Track 2A]: HMAC golden vectors, ±300s, 4096 Nonce, dual 5-fail lockout, LWW/flavor/0g floor convergence, Keychain/InMemory secrets
│   ├── BeanShelfLoopbackE2ETests.swift                          # Create [Track 2A]: real NWListener 9-endpoint E2E (PIN one-shot poll, reconcile, P0 anti-double-deduction, zero prepared-dose export, PR #327 temp, backfill, commit ACK)
│   ├── OpenMcpCoreAndNormalizerTests.swift                      # Create [Track 2B]: 2025-03-26 negotiation, 7 scopes, ohmcp_<48hex> SHA-256, <root>/network/ stores, 8-slot SSE backpressure/EOF/keepalive, 10s/15s/0x80 normalizer
│   ├── OpenMcpLoopbackE2ETests.swift                            # Create [Track 2B]: real NWListener /v1/mcp + /v1/mcp-pair E2E, all 26 tools, -32003 scope gating, Last-Event-ID replay, proposal inbox, 12-gate sleep + printer no-op disconnect
│   └── M5cRestoreConcurrencyTests.swift                         # Create [Wave 3]: .inactive no-teardown vs .background drain, export write-pause barrier, restore success & catch rollback reload, isDeviceBusyForBackup, sandbox switch teardown, handleIncomingURL ignore pair URI
└── UITests/HoyiAppUITests/
    └── HoyiAppSimulatorSmokeTests.swift                         # Modify [Wave 4]: add M5c dual-device Mock XCUITest for printer-free DeviceHub, BeanShelf/Open MCP toggles/QR/PIN/manual client, proposal inbox -> native editor Save
```

---

## Wave 1: Minimal Shared Scaffolding, Sandbox Isolation & Native `Network.framework` Transport

> **Parallelism:** Complete **Task 1** first so `StorageSandbox.networkDirectory`, `BeanSyncLinkStore`, `AppBackupSpec`, `IdleTimerPolicy`, `LiveRuntimeBridge` read-only remote-sleep snapshot, and `Package.swift`/`project.yml` (`HoyiNetwork` target) are live. Then complete **Task 2** (`HoyiNetwork/Core` + `HoyiNetwork/Transport`), unlocking **Wave 2** true dual-track parallelism (**Track 2A BeanShelf ‖ Track 2B Open MCP**).

### Task 1: `StorageSandbox.networkDirectory`, `BeanSyncLinkStore`, `AppBackupSpec`, `Info.plist` Cleanup, `IdleTimerPolicy`, `LiveRuntimeBridge` Snapshot & `HoyiNetwork` Target Wiring

**Files:**
- Modify: `Sources/HoyiData/StorageSandbox.swift`
- Modify: `Sources/HoyiData/AppBackupSpec.swift`
- Create: `Sources/HoyiData/BeanSyncLinkStore.swift`
- Modify: `Config/Info.plist`
- Modify: `Sources/HoyiPresentation/PreheatShellPolicy.swift`
- Modify: `Sources/HoyiBluetooth/LiveRuntimeBridge.swift`
- Modify: `Package.swift`
- Modify: `project.yml`
- Create: `Sources/HoyiNetwork/HoyiNetworkModule.swift`
- Test: `Tests/HoyiDataTests/M5cSandboxAndBeanSyncLinksTests.swift`
- Test: `Tests/HoyiPresentationTests/M5cIdleTimerPolicyTests.swift`

**Interfaces:**
- Consumes: `StorageSandbox.hardenBackupExcludedDirectory(_:)`, `CanonicalJSONChecksum.sha256Hex(_:)`, `DurableFileStore.writeAtomicDurable`, `PassthroughDocumentValidator.validateBeanSyncLinks(_:)`, `AppBackupEngine`, `LiveRuntimeBridge.canAcceptRemoteSleepCommand()`.
- Produces:
  - `StorageSandbox.networkDirectory: URL { rootDirectory.appendingPathComponent("network", isDirectory: true) }` included in `allSubdirectories`, hardened in `prepareDirectories()` with `0o700` + `isExcludedFromBackup = true` + symlink rejection.
  - `AppBackupSpec.excludedArtifacts` appends `"network/"`, `"beanshelf_sync_secrets_v1.json"`, `"open_mcp_clients_v1.json"`, `"open_mcp_proposals_v1.json"`, `"open_mcp_audit_v1.json"`, `"open_mcp_events_v1.json"`, `"open_mcp_service"`, and `"lan_device_identity"`; keeps `PreferenceGroup.allCases.count == 23` and `beanshelf_sync_prefs` + `files/bean_sync_links_v1.json` in backup allowlist.
  - `public actor BeanSyncLinkStore`: reads/writes `files/bean_sync_links_v1.json` (`{"schema":1,"payload":{links,peers,serverEventSeq,serverBrewSeq},"checksum":"<sha256>"}`), exposes `snapshot()`, `reloadFromDisk()`, `upsertLink(...)`, `recordBaseline(...)`, `commitPeerSync(...)`, `unlinkPeer(...)`, `allSyncedShots(peerId:)`, always passing `PassthroughDocumentValidator.validateBeanSyncLinks` and writing via `DurableFileStore.writeAtomicDurable`.
  - `Config/Info.plist`: updates `NSBluetoothAlwaysUsageDescription` to `"OpenHOYI uses Bluetooth to connect to your HOYI coffee machine and Bluetooth scales."` (removing `"and label printer"`).
  - `IdleTimerPolicy.shouldDisableIdleTimer(isAwake:isConnected:isBrewing:isPreheating:isLanServiceRunning: Bool = false) -> Bool`.
  - `LiveRuntimeBridge`: adds `sleepWriteInProgress: Bool` (default `false`) to `LiveRuntimeSnapshot` (derived from `MachineRecoveryActivity.isBusy(sleepNowTracker.state) || coffeeSession.sleepWriteBusy`) and `public func remoteSleepGateSnapshot() -> LiveRuntimeRemoteSleepGateSnapshot` sharing **1:1 identical internal predicate sources** with `canAcceptRemoteSleepCommand()` — explicitly folding `boilerTargetSteps.active || autoRefreshInFlight` into `anyControlWriteInFlight`, `pendingIdleFreshStart != nil` into `extractionActive`, `downlinkRecovery.snapshot.isControlUnresponsive` into `downlinkUnresponsive`, and exposing raw `hasRawUnconfirmedMachineWriteState()`, `sleepWriteInProgress`, `observedFirmware?.isControlSupported`, `lastIdle` freshness, `sleepStateRaw`, `alarmBits`, and `canAcceptRemoteSleep` (derived directly from the same snapshot fields) so 12-gate error codes and actual sleep acceptance can NEVER diverge.
  - `Package.swift`: `.library(name: "HoyiNetwork", targets: ["HoyiNetwork"])`, `.target(name: "HoyiNetwork", dependencies: ["HoyiProtocol", "HoyiSession", "HoyiData", "HoyiDiagnostics"])`, `.testTarget(name: "HoyiNetworkTests", dependencies: ["HoyiNetwork", "HoyiProtocol", "HoyiSession", "HoyiData", "HoyiDiagnostics"])`.
  - `project.yml`: adds `package: OpenHoyiIpad, product: HoyiNetwork` to single `HoyiApp` target.

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/M5cSandboxAndBeanSyncLinksTests.swift` and `Tests/HoyiPresentationTests/M5cIdleTimerPolicyTests.swift`**
  - Pin **Review Focus #1**: verify `StorageSandbox.prepareDirectories()` creates `networkDirectory` (`0o700` + `isExcludedFromBackup == true`), rejects symlinks at `network/`, keeps `.live` vs `.mock` disjoint, keeps `PreferenceGroup.allCases.count == 23`, excludes `network/`, `open_mcp_*`, `open_mcp_service`, `lan_device_identity`, and `beanshelf_sync_secrets_v1.json` in `AppBackupSpec.excludedArtifacts` & `isAllowedArchivePath`, roundtrips `BeanSyncLinkStore` (`files/bean_sync_links_v1.json` + `CanonicalJSONChecksum` + `PassthroughDocumentValidator.validateBeanSyncLinks`) and `prefs/beanshelf_sync_prefs.json` cleanly through `AppBackupEngine.exportBackup` / `restoreBackup`, and asserts `IdleTimerPolicy.shouldDisableIdleTimer(..., isLanServiceRunning: true) == true`.
- [ ] **Step 2: Run `swift test --filter "M5cSandboxAndBeanSyncLinksTests|M5cIdleTimerPolicyTests"` and confirm failure**
- [ ] **Step 3: Implement changes in `StorageSandbox.swift`, `AppBackupSpec.swift`, `BeanSyncLinkStore.swift`, `Config/Info.plist`, `PreheatShellPolicy.swift`, `LiveRuntimeBridge.swift`, `Package.swift`, `project.yml`, and `HoyiNetworkModule.swift`**
- [ ] **Step 4: Run verification and confirm 100% PASS**
  ```bash
  swift test --filter "HoyiDataTests|HoyiPresentationTests|HoyiBluetoothTests" && swift build --target HoyiNetwork && plutil -lint Config/Info.plist && ! grep -q "label printer" Config/Info.plist
  ```
- [ ] **Step 5: Commit `feat(data): isolate StorageSandbox.networkDirectory, add BeanSyncLinkStore, and scaffold HoyiNetwork target`**

---

### Task 2: Wire Identity Decoupling & Pure `Network.framework` HTTP/1.1 + Bonjour + LAN Monitor Transport (`HoyiNetwork/Core` & `HoyiNetwork/Transport`)

**Files:**
- Create: `Sources/HoyiNetwork/Core/LanWireIdentity.swift`
- Create: `Sources/HoyiNetwork/Core/LanDiagnostics.swift`
- Create: `Sources/HoyiNetwork/Transport/HoyiHTTPModels.swift`
- Create: `Sources/HoyiNetwork/Transport/HoyiHTTPParser.swift`
- Create: `Sources/HoyiNetwork/Transport/HoyiNWHTTPServer.swift`
- Create: `Sources/HoyiNetwork/Transport/BonjourServiceAdvertiser.swift`
- Create: `Sources/HoyiNetwork/Transport/LANAddressMonitor.swift`
- Create: `Tests/HoyiNetworkTests/Support/HoyiNetworkTestSupport.swift`
- Test: `Tests/HoyiNetworkTests/HoyiNetworkTransportTests.swift`

**Interfaces:**
- Consumes: `AppRuntimeMode`, `PreferencesStore`, `TraceStore`, Apple `Network` (`NWListener`, `NWConnection`, `NWListener.Service`, `NWTXTRecord`, `NWPathMonitor`), `Darwin` (`getifaddrs`).
- Produces:
  - `public struct LanWireIdentity: Equatable, Sendable`:
    - Pure factory `LanWireIdentity.forMode(_ mode: AppRuntimeMode, deviceClass: LanDeviceClass, customAlias: String?)` — NEVER touches `Bundle.main.bundleIdentifier`.
    - Live: `serverAppId = "io.openhoyi.mobile"`, `serverBuildType = "release"`, `beanShelfDefaultPort = 19731`, `openMcpDefaultPort = 19733`.
    - Mock: `serverAppId = "io.openhoyi.mobile.mock"`, `serverBuildType = "mock"`, `beanShelfDefaultPort = 19732`, `openMcpDefaultPort = 19734`.
    - Default display alias: `"OpenHOYI iPad"` / `"OpenHOYI iPhone"`, strict UTF-8 byte truncation helper `truncateUTF8(_:maxBytes:)` (`<= 32B` for Bonjour TXT `dn`, `<= 64B` for `sid`/`app`, `<= 24B` for `bt`).
  - `public actor LanDeviceIdentityStore`: reads/writes non-backed-up local preference group `"lan_device_identity"` (`alias` key) inside current sandbox.
  - `public struct HTTPRequest: Sendable`, `public struct HTTPResponse: Sendable`, `public enum HTTPAction: Sendable` (`.response(HTTPResponse)` / `.sseUpgrade(statusCode:headers:onUpgraded:)`).
  - `public enum HoyiHTTPParser`: strict incremental parser enforcing `<= 16_384 B` headers, `<= 64` header fields, configurable `maxBodyBytes` (`4 MiB` BeanShelf / `2 MiB` MCP), rejecting `Transfer-Encoding`, invalid `Content-Length`, path traversal (`..`, `\`, `\0`, non-`/` prefix), and returning `431` / `413` / `400` / `405`.
  - `public enum LanServerState: Equatable, Sendable`: `.stopped`, `.starting`, `.running(port: UInt16)`, `.suspendedInBackground`, `.localNetworkPermissionDenied`, `.failed(String)`.
  - `public actor HoyiNWHTTPServer`: wraps `NWListener` + `NWConnection` with `allowLocalEndpointReuse = true`, preferred-port bind with automatic ephemeral port `0` fallback on `EADDRINUSE`, `.waiting(EACCES / -65570)` -> `.localNetworkPermissionDenied` state transition, `15s` short-request read timeout, `16` max concurrent short sockets / `4` processing slots (`503` on overflow), `Connection: close` on short responses, and zero-blocking `NWConnection` ownership handoff on `.sseUpgrade` releasing the short-request slot immediately; supports optional Bonjour `BonjourServiceConfig` (disabled in loopback unit tests when desired to keep tests hermetic).
  - `public enum BonjourServiceAdvertiser`: builds `NWListener.Service` + `NWTXTRecord` (`v`, `sid`, `app`, `bt`, `dn`, optional `path`) and detects `kDNSServiceErr_PolicyDenied` (`-65570`) / `EACCES`.
  - `public actor LANAddressMonitor`: combines `NWPathMonitor` + `getifaddrs` (`AF_INET`, `IFF_UP`, `!IFF_LOOPBACK`, excluding `utun*`/`ipsec*`/`ppp*`/`pdp_ip*`/`awdl*`/`llw*`/`lo*`, preferring `en*` RFC1918, falling back to `127.0.0.1`).

- [ ] **Step 1: Write failing tests in `Tests/HoyiNetworkTests/HoyiNetworkTransportTests.swift`**
  - Pin **Review Focus #1**: verify `LanWireIdentity` produces exact Live/Mock `serverAppId`/`serverBuildType`/ports independent of process bundle ID and truncates multi-byte Chinese UTF-8 display names cleanly without splitting scalars (`<= 32` bytes).
  - Verify `HoyiHTTPParser` rejects oversized headers (`> 16 KiB` or `> 64` headers), oversized body (`> 2 MiB` / `> 4 MiB`), `Transfer-Encoding: chunked`, and path traversal (`/../etc/passwd`, `/v1/a\b`, null byte), and parses valid `GET`/`POST`/`DELETE`/`OPTIONS` with case-insensitive headers and query strings.
  - Verify `HoyiNWHTTPServer` over real loopback `NWListener` + `NWConnection`: serves concurrent requests, falls back cleanly to an ephemeral port when preferred port is already occupied (`EADDRINUSE`), enforces `503` beyond short-connection cap, maps `EACCES`/`-65570` errors to `.localNetworkPermissionDenied`, and hands off an upgraded SSE `NWConnection` without holding a short-request slot.
- [ ] **Step 2: Run `swift test --filter HoyiNetworkTransportTests` and confirm failure**
- [ ] **Step 3: Implement all files under `Sources/HoyiNetwork/Core/` and `Sources/HoyiNetwork/Transport/`**
- [ ] **Step 4: Run `swift test --filter HoyiNetworkTransportTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(network): implement Network.framework HTTP/1.1 server, Bonjour advertiser, and wire identity decoupling`**

---

## Wave 2: Dual-Track Parallel Protocol Implementation (Zero File Conflicts)

> **True Parallel Execution Contract:** Once Wave 1 commits land, dispatch **Track 2A (Tasks 3–4: BeanShelf)** and **Track 2B (Tasks 5–6: Open MCP)** simultaneously on two parallel workers.
> - **Track 2A owns strictly:** `Sources/HoyiNetwork/BeanShelf/*`, `Tests/HoyiNetworkTests/BeanShelf*`
> - **Track 2B owns strictly:** `Sources/HoyiNetwork/OpenMCP/*`, `Tests/HoyiNetworkTests/OpenMcp*`
> - **Shared read-only dependencies:** `HoyiData/DomainBridge/`, `BeanSyncLinkStore`, `HoyiNetwork/Core/`, `HoyiNetwork/Transport/`, `HoyiProtocol`, `HoyiSession`, `HoyiDiagnostics` (neither track modifies Wave 1 files).

### Task 3 [Track 2A]: BeanShelf Protocol Constants, HMAC/PIN/Nonce Security, Matcher & Isolated Secrets Store (`HoyiNetwork/BeanShelf`)

> *Parallelizable with Track 2B (Tasks 5 & 6) immediately after Wave 1.*

**Files:**
- Create: `Sources/HoyiNetwork/BeanShelf/SyncProtocol.swift`
- Create: `Sources/HoyiNetwork/BeanShelf/SyncSigner.swift`
- Create: `Sources/HoyiNetwork/BeanShelf/SyncPairingQRCodec.swift`
- Create: `Sources/HoyiNetwork/BeanShelf/SyncDTOs.swift`
- Create: `Sources/HoyiNetwork/BeanShelf/SyncMatcher.swift`
- Create: `Sources/HoyiNetwork/BeanShelf/BeanSyncSecretsStore.swift`
- Test: `Tests/HoyiNetworkTests/BeanShelfSyncSignerAndMatcherTests.swift`

**Interfaces:**
- Consumes: `CredentialVault` (`KeychainCredentialVault` / `InMemoryCredentialVault`), `BeanMetadataStore`, `BeanInventoryStore`, `CryptoKit`.
- Produces:
  - `SyncProtocol`: `protocolVersion = 1`, `minCompatibleVersion = 1`, service type `"_openhoyi-sync._tcp"`, 9 route paths, 5 capability identifiers, error codes (`UNAUTHORIZED`, `CLOCK_SKEW`, `REPLAY_NONCE`, `RATE_LIMITED`, `REJECTED`, etc.), internal event prefixes (`sync-reconcile:`, `sync-add:`, `sync-floor-clamp:`, `shot-dose:`).
  - `SyncSigner`:
    - Canonical 5-line string `<UPPER_METHOD>\n<PATH_NO_QUERY>\n<TIMESTAMP_MS>\n<NONCE>\n<LOWER_SHA256_RAW_BODY>`.
    - `CryptoKit.HMAC<SHA256>` + constant-time byte XOR comparison.
    - `generatePin()` (6-digit `000000...999999`), `generateAuthToken()` (256-bit Base64URL 43 chars without `=`).
    - `NonceCache` actor/struct: key `"\(clientId):\(nonce)"`, nonce length `8...128`, `300_000 ms` sliding window, max `4096` entries (prune expired first, then FIFO oldest).
    - `PinRateLimiter`: tracks failures on BOTH `clientId` AND `ip:<remoteAddress>`, locks `5` failures for `300_000 ms` (`retryAfterSeconds`), resets on successful pair.
  - `SyncPairingQRCodec`: encodes/decodes `openhoyi://sync-pair?v=1&host=...&port=...&pin=...&sid=...&app=...&bt=...&dn=...`.
  - `SyncDTOs`: strict JSON DTOs for all 9 endpoints matching Android wire contract (preserving explicit `null` vs omitted fields).
  - `SyncMatcher`: full/half-width & punctuation name normalization, ISO date ±1 day tolerance, `matchExistingBeans` 1:1 pairing, flavor delimiter bridge (`"、"` ↔ `" · "`), field-level LWW merge (tie breaks non-empty > BeanShelf), and `planBalanceConvergence` (positive-first ordering by `(occurredAtMs, eventId)`, inserting `sync-floor-clamp:<eventId>` + `BALANCE_FLOOR_CLAMPED` warning whenever balance would dip below `0mg`).
  - `BeanSyncSecretsStore` actor: persists `serverId` (`"hoyi-srv-\(uuid)"`) and paired peer records (`peerId`, `deviceName`, `authToken`, `pairedAtMs`, `lastConnectedAtMs`) ONLY in injected `CredentialVault` (`.live` Keychain, `.mock` `InMemoryCredentialVault`) with zero `files/` disk copy.

- [ ] **Step 1: Write failing tests in `Tests/HoyiNetworkTests/BeanShelfSyncSignerAndMatcherTests.swift`**
  - Pin **Review Focus #2**: golden HMAC-SHA256 vectors, constant-time verify, `|skew| > 300_000 ms` -> `CLOCK_SKEW`, duplicate nonce -> `REPLAY_NONCE`, 4096-entry eviction, 5 bad PIN attempts locking BOTH `clientId` and `ip:<addr>` for 5m, `SyncPairingQRCodec` roundtrip, `SyncMatcher` Chinese/English normalization + 1-day tolerance + `"、"` ↔ `" · "` bridge + positive-first `sync-floor-clamp` `>= 0g` convergence, and `BeanSyncSecretsStore` zero-disk isolation.
- [ ] **Step 2: Run `swift test --filter BeanShelfSyncSignerAndMatcherTests` and confirm failure**
- [ ] **Step 3: Implement all 6 files in `Sources/HoyiNetwork/BeanShelf/`**
- [ ] **Step 4: Run `swift test --filter BeanShelfSyncSignerAndMatcherTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(network): implement BeanShelf sync signer, matcher, QR codec, and Keychain-backed secrets store`**

---

### Task 4 [Track 2A]: BeanShelf 9-Endpoint Sync Engine, Serial `syncTxLock` & Loopback E2E (`HoyiNetwork/BeanShelf`)

> *Parallelizable with Track 2B (Tasks 5 & 6) after Task 3.*

**Files:**
- Create: `Sources/HoyiNetwork/BeanShelf/BeanShelfSyncBackend.swift`
- Create: `Sources/HoyiNetwork/BeanShelf/BeanShelfSyncServerHost.swift`
- Test: `Tests/HoyiNetworkTests/BeanShelfLoopbackE2ETests.swift`

**Interfaces:**
- Consumes: `BeanInventoryStore`, `BeanMetadataStore`, `BeanPreparationStore` (explicitly NEVER exported!), `BrewJournalStore`, `ShotHistoryStore`, `BeanSyncLinkStore`, `BeanSyncSecretsStore`, `HoyiNWHTTPServer`, `SyncSigner`, `SyncMatcher`, `SyncDTOs`.
- Produces:
  - `public actor BeanShelfSyncBackend`:
    - `beginSession` (updates `lastConnectedAtMs`, cleans sessions > 10m, issues `sess-<UUID>`, returns `isInitialLink`, `serverEventSeq`, `serverBrewSeq`, `linkedCount`, `activeUnlinkedBeans`).
    - `reconcileLinks` (1:1 matching via `SyncMatcher`, `bs:<externalBeanId>` mapping, inserts `sync-reconcile:<linkId>:1` if `|desired - current| > 50mg` floored `>= 0`, records `PeerLinkBaseline`).
    - `syncBeans` (unlinked inbound creates local batch ONLY for `STOCK`/`CHILLED` via `sync-add:<peerId>:<externalBeanId>`; linked inbound accepts all transitions incl. `DONE`/`FROZEN` ↔ `archived` with field-level LWW + flavor bridge; outbound exports unlinked active `hy:<localBatchId>` + post-pair finished/archived batches as `DONE` while strictly freezing pre-pair archived/empty batches).
    - `syncLedger` (inbound enforces symmetric P0 anti-double-deduction — ignores same-session newly linked & `< linkedAtMs - 300s` historical events + idempotent dedup — and applies `planBalanceConvergence`; outbound exports ONLY committed `BeanInventoryStore` events, strictly filtering `ADD`, internal sync prefixes, pre-baseline events, and reverted unsynced deductions, and **NEVER reading/exporting `BeanPreparationStore` staged doses**).
    - `syncBrews` (inbound updates notes ONLY on existing OpenHOYI shots via `notesUpdatedAtMs > localTs`; outbound projects real `ENDED` shots with PR #327 compensated mean/end temperature, pressure/flow/first-drip summaries, pre-pair historical backfill with `historicalBackfill = true`, `stockAlreadySettled = true`, `deductedDoseMg = 0`, reverted withdrawals, and updated notes; stages `pendingNewBrews` without committing `syncedShots` yet).
    - `commitSession` (persists ONLY client-ACKed `syncedShots` & `revertedPushed` into `BeanSyncLinkStore`, advances `lastEventSeq`/`lastBrewSeq`/`lastSyncMs`/Chinese sync summary, triggers `onLocalDataMutated` callback).
  - `public actor BeanShelfSyncServerHost`:
    - Routes all 9 endpoints (`GET /v1/hello`, `POST /v1/pair/request`, `GET/POST /v1/pair/poll`, `POST /v1/sync/session/begin`, `reconcile-links`, `beans`, `ledger`, `brews`, `commit`).
    - Serializes all `/v1/sync/*` mutations behind one actor `syncTxLock` and tracks `inFlightWriteCount` + `acceptingWrites` gate for backup-restore & background drain.
    - Manages 6-digit PIN (`60s` TTL), `PENDING_APPROVAL` manual approval queue, one-shot `authToken` delivery on first `/v1/pair/poll` (immediately wiping `pendingTokenDelivery`), and `revokePeer(peerId:)`.

- [ ] **Step 1: Write failing loopback E2E tests in `Tests/HoyiNetworkTests/BeanShelfLoopbackE2ETests.swift`**
  - Pin **Review Focus #2**: spin up real `HoyiNWHTTPServer` + `BeanShelfSyncServerHost` on `127.0.0.1` ephemeral port and drive all 9 endpoints over real TCP:
    1. `GET /v1/hello` returns `protocolVersion = 1`, `requiresPairing = true`, `pairedWithClient = false`, decoupled `serverAppId`/`serverBuildType`.
    2. `POST /v1/pair/request` (PIN-less approval + `/pair/poll` one-shot `authToken` cleared on 2nd poll; valid PIN immediate approval; 5 bad PINs -> `429 RATE_LIMITED`).
    3. Authenticated `begin` -> `reconcile-links` -> `beans` -> `ledger` -> `brews` -> `commit` with signed HMAC headers: verify P0 anti-double-deduction skips historical pre-link events, over-deduction triggers `sync-floor-clamp` `>= 0g`, staged `BeanPreparationStore` dose is NEVER exported, PR #327 compensated temp & historical backfill (`deductedDoseMg = 0`) export accurately, uncommitted `/brews` does NOT mark `syncedShots` until `/commit` ACK, and resulting `files/bean_sync_links_v1.json` passes `PassthroughDocumentValidator.validateBeanSyncLinks`.
    4. Replay nonce / ±300s clock skew / tampered body HMAC all return `401` with zero mutation.
- [ ] **Step 2: Run `swift test --filter BeanShelfLoopbackE2ETests` and confirm failure**
- [ ] **Step 3: Implement `BeanShelfSyncBackend.swift` and `BeanShelfSyncServerHost.swift`**
- [ ] **Step 4: Run `swift test --filter "BeanShelfSyncSignerAndMatcherTests|BeanShelfLoopbackE2ETests"` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(network): implement BeanShelf 9-endpoint sync server, serial syncTxLock, and loopback E2E tests`**

---

### Task 5 [Track 2B]: Open MCP Protocol, 7-Level Scopes, `<root>/network/` Stores, 8-Slot SSE Hub & State Normalizer (`HoyiNetwork/OpenMCP`)

> *Parallelizable with Track 2A (Tasks 3 & 4) immediately after Wave 1.*

**Files:**
- Create: `Sources/HoyiNetwork/OpenMCP/OpenMcpProtocol.swift`
- Create: `Sources/HoyiNetwork/OpenMCP/OpenMcpStores.swift`
- Create: `Sources/HoyiNetwork/OpenMCP/OpenMcpSseHub.swift`
- Create: `Sources/HoyiNetwork/OpenMCP/OpenMcpDeviceStateNormalizer.swift`
- Test: `Tests/HoyiNetworkTests/OpenMcpCoreAndNormalizerTests.swift`

**Interfaces:**
- Consumes: `StorageSandbox.networkDirectory`, `CredentialVault`, `DurableFileStore`, `CoffeeAlarmCatalog`, `CoffeeAlarmPolicy`, `DeviceState`, `HoyiMessage`, `CryptoKit`, `Network`.
- Produces:
  - `OpenMcpProtocol`:
    - `defaultProtocolVersion = "2025-03-26"`, supported `{"2025-03-26", "2025-06-18", "2024-11-05"}`, `serviceType = "_openhoyi-mcp._tcp"`, `mcpPath = "/v1/mcp"`.
    - `public enum OpenMcpScope: String, CaseIterable, Codable, Hashable, Sendable`: `.read` (`"read"`), `.propose` (`"propose"`), `.writeNotes` (`"write:notes"`), `.writeBeans` (`"write:beans"`), `.writeCurves` (`"write:curves"`), `.controlDevice` (`"control:device"`), `.controlPower` (`"control:power"`). Deserializing legacy records NEVER implicitly grants any non-`read` scope.
    - Token helper: generates `ohmcp_<48 lowercase hex>` via `SecRandomCopyBytes(24)`, computes SHA-256 lowercase hex + redacted preview `ohmcp_xxxx...xxxx`, constant-time XOR hash verification.
    - `OpenMcpPairingQRCodec`: `openhoyi://mcp-pair?v=1&host=...&port=...&pin=...&sid=...&app=...&bt=...&dn=...&path=/v1/mcp`.
  - `OpenMcpStores`:
    - `public actor OpenMcpClientStore`: stores `serverId` (`"ohmcp-srv-<16hex>"`) and authorized client records (ID, name, origin `.paired`/`.manual`, `tokenSha256`, `tokenPreview`, `scopes`, `createdAtMs`, `lastUsedAtMs`) strictly inside injected `CredentialVault` (`.live` Keychain, `.mock` `InMemoryCredentialVault`, ZERO disk copy).
    - `public actor OpenEventLog`: atomic `F_FULLFSYNC` persistence at `<root>/network/open_mcp_events_v1.json`, monotonic `seq`, bounded `200` events, `append(...)`, `since(seq:limit:)`, covering all 8 event kinds (`shot.completed`, `shot.updated`, `shot.reverted`, `proposal.resolved`, `device.online`, `device.offline`, `alarm.raised`, `alarm.cleared`).
    - `public actor OpenMcpProposalInbox`: atomic persistence at `<root>/network/open_mcp_proposals_v1.json`, bounded `20` items (evicts oldest resolved first), statuses `.pending`/`.accepted`/`.dismissed`/`.expired`, stores typed `DomainCustomCurveProposal` / `DomainBeanProposal` / `DomainSequenceProposal` / `DomainBrewReviewProposal` + summary + `clientId`/`clientName` + `resolvedAtMs`.
    - `public actor OpenMcpAuditLog`: atomic persistence at `<root>/network/open_mcp_audit_v1.json`, bounded `200` entries, strictly zero raw bearer tokens.
  - `public actor OpenMcpSseHub`:
    - Independent pool capped at `8` concurrent SSE connections, each with a `64`-frame bounded queue and dedicated serial send task.
    - Telemetry (`isTelemetry: true`) and keepalive frames drop-oldest on queue overflow; business event frames (`isTelemetry: false`) close slow/stalled connections on overflow.
    - Attaches passive `receive(minimumIncompleteLength: 1, maximumLength: 64)` EOF watcher on every handed-off `NWConnection` to reclaim closed slots immediately.
    - `25s` periodic `: keepalive\n\n` heartbeat; `broadcastShutdownComment(_ comment: String)` (`: server-suspending-background\n\n` / `: server-reloading-backup\n\n`) and clean close; `closeSession(sessionId:)` & `closeClient(clientId:)`.
  - `public struct OpenMcpDeviceStateNormalizer: Sendable`:
    - Injectable monotonic clock (`nowMs: Int64`), suppresses all transient states (`connecting`/`discovering`/`subscribing`/`initializing`/`synchronizing`/`failed`), enforces `10_000 ms` offline debounce on unexpected disconnect (immediate `disconnected` when `autoReconnectPaused == true`), disambiguates `15_000 ms` silence (`sleep == 1` -> `ASLEEP` without `device.offline`; awake -> `OFFLINE` + `device.offline(reason: "telemetry_stale")`), computes `alarm.raised`/`alarm.cleared` via `CoffeeAlarmCatalog` ONLY on fresh `0x40` frames (strictly NEVER emitting `alarm.cleared` on `0x80` extraction frames), and exposes `nextDeadlineMonotonicMs`.

- [ ] **Step 1: Write failing tests in `Tests/HoyiNetworkTests/OpenMcpCoreAndNormalizerTests.swift`**
  - Pin **Review Focus #3 & #4**: verify MCP protocol negotiation, `ohmcp_<48hex>` format & constant-time SHA-256 verification, 7-level scope decoding without implicit grants, `<root>/network/` persistence caps (200 events / 20 proposals / 200 audit), `OpenMcpSseHub` 8-connection cap + telemetry drop-oldest + event overflow disconnect + passive EOF cleanup, and `OpenMcpDeviceStateNormalizer` with synthetic monotonic clock (transient suppression, 5s reconnect silent, 10.1s disconnect `device.offline`, manual disconnect instant `disconnected`, 16s asleep silence -> `ASLEEP` zero offline event, 16s awake silence -> `OFFLINE`, `0x80` frame NEVER emits `alarm.cleared`).
- [ ] **Step 2: Run `swift test --filter OpenMcpCoreAndNormalizerTests` and confirm failure**
- [ ] **Step 3: Implement all 4 files under `Sources/HoyiNetwork/OpenMCP/`**
- [ ] **Step 4: Run `swift test --filter OpenMcpCoreAndNormalizerTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(network): implement Open MCP protocol, network stores, 8-slot SSE hub, and device state normalizer`**

---

### Task 6 [Track 2B]: Open MCP 26 Tools (via `DomainBridge`), 12-Gate Conservative Control, Server Host & Loopback E2E (`HoyiNetwork/OpenMCP`)

> *Parallelizable with Track 2A (Tasks 3 & 4) after Task 5.*

**Files:**
- Create: `Sources/HoyiNetwork/OpenMCP/HoyiNetworkDeviceBridge.swift`
- Create: `Sources/HoyiNetwork/OpenMCP/OpenMcpDeviceControl.swift`
- Create: `Sources/HoyiNetwork/OpenMCP/OpenMcpToolRegistry.swift`
- Create: `Sources/HoyiNetwork/OpenMCP/OpenMcpServerHost.swift`
- Test: `Tests/HoyiNetworkTests/OpenMcpLoopbackE2ETests.swift`

**Interfaces:**
- Consumes: `HoyiData/DomainBridge/` (`DomainReadOnlyQuery`, `ExtractionSamplesProjection`, `DomainCurveProposalValidator`, `DomainActionProposalValidator`, `ShotReviewAttemptsStore`), `BeanInventoryStore`, `BeanMetadataStore`, `BeanPreparationStore`, `BrewJournalStore`, `CustomCurveStore`, `CurveSequenceStore`, `FactoryCurveCatalog`, `HoyiNWHTTPServer`, `OpenMcpStores`, `OpenMcpSseHub`, `OpenMcpDeviceStateNormalizer`.
- Produces:
  - `public protocol HoyiNetworkDeviceBridge: Sendable`:
    - `func readDeviceSafetySnapshot() async -> McpRawDeviceSafetySnapshot` (maps 1:1 from `LiveRuntimeBridge.remoteSleepGateSnapshot()` in Live mode, folding `boilerTargetSteps.active || autoRefreshInFlight` into `anyControlWriteInFlight`, `pendingIdleFreshStart != nil` into `extractionActive`, `downlinkRecovery.snapshot.isControlUnresponsive` into `downlinkUnresponsive`, and carrying unfiltered raw `machineWriteRecoveryPending`, `restoredMachineWriteOrphan`, `shotRecoveryPending`, `restoredShotRecoveryOrphan`, `manualSafetyActive`, `anyWriteTrackerUnknown`, `sleepWriteInProgress`, `canAcceptRemoteSleep`, `coffeeState`, `firmwareSupported`, `shotState`, `sequenceActive`, `scalePreflightActive`, `targetWeightActive`, `manualShotActive`, `brewPreparationState`, `scaleState`, `scaleTareInFlight`, `lastCoffeeFrame`, `lastCoffeeAtMs`, `alarmBits`, `sleepRaw`, `nowMonotonicMs`, `autoReconnectPausedCoffee`, `autoReconnectPausedScale`).
    - `func readStatusAndContextSnapshot() async -> (status: DomainReadOnlyQuery.MachineStatusSnapshot, scale: DomainReadOnlyQuery.ScaleStatusSnapshot, context: DomainReadOnlyQuery.MachineContextSnapshot)`
    - `func disconnectCoffeeForMcp() async -> Result<Void, McpControlError>`
    - `func disconnectScaleForMcp() async -> Result<Void, McpControlError>`
    - `func sleepCoffeeMachineForMcp() async -> Result<Void, McpControlError>` (Live impl strictly verifies `canAcceptRemoteSleepCommand()` and calls `enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)`).
  - `public enum OpenMcpDeviceControl`:
    - Implements `disconnect_device` (`coffee`/`scale` active-state guards + 5m auto-reconnect pause; `label_printer` -> `isError: false, status: "already_disconnected"`; `receipt_printer` -> `isError: false, status: "no_persistent_connection"`).
    - Implements `sleep_coffee_machine` checking all 12 conservative gates in exact priority order (`service_unavailable`, `firmware_unsupported`, `not_connected`, `extraction_active`, `manual_extraction_active`, `preheat_active`, `sleep_in_progress`, `machine_write_busy`, `recovery_required`, `telemetry_stale`, `not_idle`, `already_asleep`, `sleep_state_unknown`, `blocking_alarm` with `alarmBits` & `firstBlockingAlarmBit`), returning `bleRemainsConnected: true` on success.
  - `public actor OpenMcpToolRegistry`:
    - Declares all **26 tools** with JSON Schema and `McpToolAnnotations` (`readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint = false`):
      - 13 `read`: `get_current_status`, `get_machine_context`, `list_extraction_history`, `get_extraction_samples` (12-col via `ExtractionSamplesProjection`), `get_shot_ai_review` (via `ShotReviewAttemptsStore`), `list_recent_events`, `list_beans`, `get_bean_detail`, `list_bean_ledger`, `list_curves`, `get_curve_document`, `list_curve_sequences`, `get_curve_sequence_document`.
      - 5 `propose`: `propose_brew_review`, `propose_bean_entry`, `propose_custom_curve`, `propose_curve_sequence`, `get_proposal_status` (all validated via `DomainBridge`, queued into `OpenMcpProposalInbox` with `saved: false`, never mutating main stores).
      - 6 direct `write:*`: `update_brew_review` (`write:notes`, refreshes `notesUpdatedAtMs` + emits `shot.updated`), `upsert_bean_batch` / `adjust_bean_stock` (idempotent `mcp-<mode>:<clientRequestId>`, rejects negative balance) / `set_prepared_dose` (`write:beans`), `save_custom_curve` (`draft-*` only + CAS) / `save_curve_sequence` (`seq-*` only + CAS) (`write:curves`).
      - 2 `control:*`: `disconnect_device` (`control:device`), `sleep_coffee_machine` (`control:power`).
    - Filters `tools/list` by client scopes and enforces secondary scope check on `tools/call` returning JSON-RPC `-32003 Forbidden`.
    - Tracks `inFlightWriteCount` and respects `acceptingWrites` barrier for backup-restore & background drain.
  - `public actor OpenMcpServerHost`:
    - Routes `OPTIONS *`, `GET /v1/mcp-pair/hello`, `POST /v1/mcp-pair/request` (6-digit PIN `60s` TTL + 5-fail 5m lockout), `GET /v1/mcp-pair/poll` (one-shot `bearerToken` cleared on first poll + PIN rotated), `POST /v1/mcp` (JSON-RPC 2.0 + `202` notifications + `initialize`/`ping`/`tools/*`/`resources/*`), `GET /v1/mcp` (`Accept: text/event-stream` or `*/*`, `?telemetry=1`, `Last-Event-ID` catch-up, upgrades to `OpenMcpSseHub`), `DELETE /v1/mcp` (`204`, closes session + SSE).
    - Enforces `MAX_SESSIONS = 16` (LRU eviction closing evicted SSEs) and `30m` idle TTL.
    - Generates standard Streamable HTTP `mcpServers.openhoyi` client JSON config for manual client setup.

- [ ] **Step 1: Write failing loopback E2E tests in `Tests/HoyiNetworkTests/OpenMcpLoopbackE2ETests.swift`**
  - Pin **Review Focus #3 & #4**: spin up real `HoyiNWHTTPServer` + `OpenMcpServerHost` on `127.0.0.1` ephemeral port and verify over real TCP:
    1. Pair request + approval (default `read` only) + one-shot `/v1/mcp-pair/poll` clearing plaintext token; manual client `ohmcp_<48hex>` creation + constant-time Bearer auth + `401 WWW-Authenticate: Bearer` on invalid/revoked token.
    2. `initialize` version negotiation (`2025-03-26`, `2025-06-18`, `2024-11-05`, unknown fallback -> `2025-03-26`), `tools/list` returning 13 tools for `read`-only client vs 26 tools for full-scope client, `-32003 Forbidden` on unauthorized `tools/call`.
    3. Smoke-test all **26 tools**: 13 reads (including 12-col `get_extraction_samples` on a `v5` lever shot & `get_shot_ai_review`), 5 proposals queuing into `OpenMcpProposalInbox` with `saved: false` and `get_proposal_status`, 6 direct writes (negative-stock rejection, `notesUpdatedAtMs` refresh, `draft-*`/`seq-*` guard), and 2 device controls.
    4. Exhaustively test all **12 `sleep_coffee_machine` gates** (including `#371` quiet `.setting` raw recovery residual -> `recovery_required` without silent clear, active preheat -> `preheat_active` without cancelling preheat, manual lever shot -> `manual_extraction_active`, `alarmBits = 0x4000` C16 allowed vs `0x0001` blocked -> `blocking_alarm`, `sleepRaw == 1` -> `already_asleep`, clean awake idle -> success with `bleRemainsConnected: true`) and `disconnect_device` (`coffee`/`scale` + `label_printer` -> `already_disconnected`, `receipt_printer` -> `no_persistent_connection`).
    5. Real SSE `GET /v1/mcp` receiving `: connected`, `Last-Event-ID` catch-up of missed `openhoyi://events`, `resources/subscribe` on `openhoyi://telemetry/live` (~1Hz throttle), and `DELETE /v1/mcp` closing SSE cleanly.
- [ ] **Step 2: Run `swift test --filter OpenMcpLoopbackE2ETests` and confirm failure**
- [ ] **Step 3: Implement `HoyiNetworkDeviceBridge.swift`, `OpenMcpDeviceControl.swift`, `OpenMcpToolRegistry.swift`, and `OpenMcpServerHost.swift`**
- [ ] **Step 4: Run `swift test --filter HoyiNetworkTests` and confirm 100% PASS across BOTH Track 2A & Track 2B**
- [ ] **Step 5: Commit `feat(network): implement Open MCP 26 tools, 12-gate device control, Streamable HTTP/SSE host, and loopback E2E tests`**

---

## Wave 3: Foreground Lifecycle Coordination, Backup-Restore Concurrency Barrier & Printer-Free Dual-Group `DeviceHub` UI

> **Ordering:** Complete **Task 7** (`LanEcosystemCoordinator` + `AppShellStore` lifecycle/screen-awake/backup-restore concurrency) first so all `@MainActor` state, actions, and concurrency barriers exist; then implement **Task 8** (`DeviceHubWorkbenchView`, BeanShelf/Open MCP/Inbox/Sheets UI, shared proposal editor handoff, `AdaptiveRootShell` & `AppSettingsM1View` wiring).

### Task 7: `LanEcosystemCoordinator`, Foreground/Background Drain, Screen-Awake, Backup-Restore Concurrency Barrier & Live/Mock Bridge (`HoyiNetwork/Runtime` & `HoyiApp/Shell`)

**Files:**
- Create: `Sources/HoyiNetwork/Runtime/LanEcosystemCoordinator.swift`
- Create: `Sources/HoyiApp/Devices/AppLanCoordinator.swift`
- Create: `Sources/HoyiApp/Shell/AppShellStore+M5cLan.swift`
- Modify: `Sources/HoyiApp/Shell/AppShellStore.swift`
- Modify: `Sources/HoyiApp/Shell/AppShellStore+M2.swift`
- Modify: `Sources/HoyiApp/HoyiAppMain.swift`
- Test: `Tests/HoyiNetworkTests/M5cRestoreConcurrencyTests.swift`

**Interfaces:**
- Consumes: `BeanShelfSyncServerHost`, `OpenMcpServerHost`, `HoyiNWHTTPServer`, `LANAddressMonitor`, `LanDeviceIdentityStore`, `BeanSyncLinkStore`, `PreferencesStore` (`PreferenceGroup.beanshelfSyncPrefs` backed up vs non-backed-up `"open_mcp_service"`), `LiveRuntimeBridge.canAcceptRemoteSleepCommand()`, `LiveRuntimeBridge.enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)`, `MockDeviceRuntime.sleepNow()`, `DomainEditorDraftTokens.shared`, `AppBackupEngine`.
- Produces:
  - `public actor LanEcosystemCoordinator`:
    - Owns `BeanShelfSyncServerHost`, `OpenMcpServerHost`, both `HoyiNWHTTPServer` instances, `LANAddressMonitor`, `OpenMcpDeviceStateNormalizer` + deadline tick task, and telemetry ~1Hz throttle emitter (zero serialization when `sseHub.telemetrySubscriberCount == 0`).
    - Reads/writes BeanShelf enabled toggle in `PreferenceGroup.beanshelfSyncPrefs` (`enabled`), Open MCP enabled toggle in non-backed-up `"open_mcp_service"` (`enabled`), and display alias in non-backed-up `"lan_device_identity"` (`alias`).
    - `handleBackgroundTransition(maxDrainSeconds: 15)`: invoked **STRICTLY on `scenePhase == .background`** (NEVER on `.inactive`, so iOS local-network permission prompts, Control Center, and system banners never destroy active `NWListener`/Bonjour); flips `acceptingWrites = false` on both servers, awaits `inFlightWriteCount == 0` up to `15s`, broadcasts `: server-suspending-background\n\n` to SSE clients, stops & destroys both `NWListener` + Bonjour bindings, transitions enabled services to `.suspendedInBackground`.
    - `handleForegroundActive()`: refreshes IPv4 and restarts enabled services ONLY when previously `.suspendedInBackground` (or enabled while `.stopped`); idempotent no-op for already-`.running` listeners when returning from `.inactive`.
    - `pauseWritesForBackupExport(maxDrainSeconds: 10)` / `resumeWritesAfterBackupExport()`: lightweight write-pause barrier used around manual AND automatic `exportBackup` — sets `acceptingWrites = false` (`503` for new BeanShelf/MCP writes) and awaits `inFlightWriteCount == 0` WITHOUT tearing down `NWListener` or dropping SSE streams, then restores `acceptingWrites = true` in `defer` so exported ZIP archives never capture torn `bean_inventory_v1.bin` vs `files/bean_sync_links_v1.json` snapshots.
    - `suspendForBackupRestore()` / `resumeAfterBackupRestore(isForeground: Bool)`: rejects new writes, drains in-flight `syncTxLock` & MCP writes, broadcasts `: server-reloading-backup\n\n`, tears down both listeners/Bonjour, reloads `BeanSyncLinkStore` & preferences after restore, validates & marks stale/expired pending proposals in `OpenMcpProposalInbox`, and rebuilds listeners iff enabled && foreground.
    - `teardownForSandboxSwitch()`: stops listeners, closes all SSEs, wipes in-memory PINs/nonces/sessions/lockouts before `.live <-> .mock` switch.
    - `hasInFlightWriteTransaction: Bool` & `isAnyServiceRunning: Bool`.
  - `AppLanCoordinator` (`@MainActor @Observable`): wraps `LanEcosystemCoordinator`, manages `UIApplication.shared.beginBackgroundTask(withName: "OpenHOYI.LanGracefulDrain")` with `expirationHandler` safety net, publishes clean SwiftUI snapshot (`beanShelfStatus`, `openMcpStatus`, `lanAddress`, `displayAlias`, `beanShelfPin`, `openMcpPin`, `pendingBeanShelfPairs`, `pairedBeanShelfPeers`, `pendingMcpPairs`, `pendingProposals`, `mcpClients`, `auditEntries`, `activeSseCount`, `pendingAttentionCount`).
  - `AppShellStore` & `HoyiAppMain` integration:
    - `shouldDisableIdleTimer` passes `isLanServiceRunning: isAnyLanServiceRunning` to `IdleTimerPolicy.shouldDisableIdleTimer(...)`.
    - `isDeviceBusyForBackup` includes `hasLanInFlightWriteTransaction`.
    - `exportBackup(kind:to:)` and `HoyiAppMain.runBackupLifecycleCheck()` (auto-backup) run inside `await withLanExportWriteBarrier { ... }` (`pauseWritesForBackupExport()` + `defer { await resumeWritesAfterBackupExport() }`), guaranteeing atomic cross-file ZIP exports without breaking SSE.
    - `restoreBackup(from:)` calls BOTH `await prepareAiForBackupRestore()` and `await prepareLanForBackupRestore()` BEFORE `engine.restoreBackup(...)`; on success `reloadAllM2StoresAfterRestore()` reloads `BeanSyncLinkStore` + calls `await reloadLanAfterBackupRestore()`; **on failure inside `catch`, it MUST ALSO call `await reloadLanAfterBackupRestore()` alongside `await reloadAiAfterBackupRestore()`** so validation errors never leave LAN stuck suspended.
    - `activateSandbox(for:)` calls `await teardownLanForSandboxSwitch()` before resetting snapshots and `await bootstrapLanForCurrentSandbox()` after M2 stores instantiate.
    - `HoyiAppMain` `.onChange(of: scenePhase)` keeps `store.handleForegroundStateChange(isActive: newPhase == .active)` for BLE/idle-timer AND calls dedicated `store.handleLanScenePhaseChange(isActive: newPhase == .active, isBackground: newPhase == .background)` so `.inactive` NEVER triggers background teardown while `.background` runs `beginBackgroundTask` drain and `.active` rebuilds only if suspended.
    - `AppShellStore+M5cLan`: implements `AppHoyiNetworkDeviceBridge` (Live -> `LiveRuntimeBridge.remoteSleepGateSnapshot()` + `canAcceptRemoteSleepCommand()` + `enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)` + `disconnectCoffee()`/`disconnectScale()` with 5m auto-reconnect pause; Mock -> `MockDeviceRuntime.sleepNow()` + mock disconnect), forwards confirmed `shot.completed` (excluding hidden rinse) / `shot.updated` (5s UI debounce) / `shot.reverted` / device ticks to `LanEcosystemCoordinator`, and handles opening/accepting/dismissing MCP proposals via `DomainEditorDraftTokens.shared`.

- [ ] **Step 1: Write failing concurrency & lifecycle tests in `Tests/HoyiNetworkTests/M5cRestoreConcurrencyTests.swift`**
  - Pin **Review Focus #4**:
    1. **`.inactive` vs `.background` lifecycle**: start `LanEcosystemCoordinator` with both BeanShelf & Open MCP enabled in temp sandbox and open a real SSE client; simulate `.inactive` (`isActive: false, isBackground: false`, as during iOS local-network permission prompt) -> assert listeners, bound ports, and SSE stay 100% alive with ZERO shutdown comment; then trigger `handleBackgroundTransition()` (`isBackground: true`) -> assert `: server-suspending-background` arrives, listeners close cleanly, state becomes `.suspendedInBackground`; trigger `handleForegroundActive()` -> listeners rebind cleanly.
    2. **Export write-pause barrier**: while `pauseWritesForBackupExport()` is held, assert new BeanShelf `/v1/sync/*` and MCP `write:*` requests return `503` while existing SSE remains open; after `resumeWritesAfterBackupExport()`, writes succeed cleanly.
    3. **Restore success & `catch` rollback**: simulate an in-flight sync write -> assert `hasInFlightWriteTransaction == true`; drain and invoke `suspendForBackupRestore()` + `DomainEditorDraftTokens.shared.invalidateAll()` + `AppBackupEngine.restoreBackup(...)` swapping in an alternate `files/bean_sync_links_v1.json` & `prefs/beanshelf_sync_prefs.json` -> assert `: server-reloading-backup` sent, pre-restore MCP proposal draft token fails with `.draftExpired`, `<root>/network/` and Keychain secrets survive untouched while `BeanSyncLinkStore` reflects restored links, stale proposals targeting modified/deleted records mark `.expired`, and `resumeAfterBackupRestore(isForeground: true)` respects restored `beanshelf_sync_prefs` while keeping `open_mcp_service` strictly local. Additionally simulate a **failing/corrupted `restoreBackup` throwing an error** -> assert the rollback path invokes `resumeAfterBackupRestore(isForeground: true)` so LAN services cleanly exit suspended state and accept requests again.
    4. Verify `teardownForSandboxSwitch()` clears in-memory PINs, Nonce cache, rate-limit counters, and sessions across `.live <-> .mock` switches.
    5. Verify deep-link guard: `openhoyi://sync-pair?...` and `openhoyi://mcp-pair?...` are ignored cleanly without mutating `pendingIncomingCurveImport`.
- [ ] **Step 2: Run `swift test --filter M5cRestoreConcurrencyTests` and confirm failure**
- [ ] **Step 3: Implement `LanEcosystemCoordinator.swift`, `AppLanCoordinator.swift`, `AppShellStore+M5cLan.swift`, and wire hooks in `AppShellStore.swift`, `AppShellStore+M2.swift`, and `HoyiAppMain.swift`**
- [ ] **Step 4: Run `swift test` (all SwiftPM targets green, including `HoyiNetworkTests`)**
- [ ] **Step 5: Commit `feat(app): wire LanEcosystemCoordinator foreground drain, screen-awake, Live/Mock bridge, and backup-restore barrier`**

---

### Task 8: Printer-Free Dual-Group `DeviceHubWorkbenchView`, BeanShelf/Open MCP/Inbox UI, Shared Proposal Handoff & 6-Tab Wiring (`HoyiApp/Devices`, `HoyiApp/AI`, `HoyiApp/Shell`)

**Files:**
- Create: `Sources/HoyiApp/Devices/LanQrCodeView.swift`
- Create: `Sources/HoyiApp/Devices/DeviceHubWorkbenchView.swift`
- Create: `Sources/HoyiApp/Devices/BeanShelfSyncPaneView.swift`
- Create: `Sources/HoyiApp/Devices/OpenMcpPaneView.swift`
- Create: `Sources/HoyiApp/Devices/OpenMcpProposalInboxView.swift`
- Create: `Sources/HoyiApp/Devices/OpenMcpManualClientSheet.swift`
- Create: `Sources/HoyiApp/Devices/OpenMcpAuditLogSheet.swift`
- Modify: `Sources/HoyiApp/Devices/DeviceConnectionView.swift`
- Modify: `Sources/HoyiApp/AI/AiEditorHandoffSheets.swift`
- Modify: `Sources/HoyiApp/Shell/AdaptiveRootShell.swift`
- Modify: `Sources/HoyiApp/Devices/AppSettingsM1View.swift`

**Interfaces:**
- Flat SwiftUI architecture strictly respecting 1 MB iOS real-device main-thread stack (`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`):
  - Every panel, row, card, and sheet is a top-level non-generic `struct ...: View` ending with `.hoyiTypeBoundary()`.
  - All short lists (`<= 20` proposals, paired peers, MCP clients, audit entries) use `VStack` (preventing iOS 26 theme-switch `LazyVStack` cache freeze).
  - **Zero Direction 4 printer UI anywhere** (`DeviceHubSection` enum has strictly 4 cases in 2 groups: Devices `[.coffee, .scale]` and LAN Links `[.beanShelf, .openMcp]`).
  - `DeviceHubWorkbenchView`:
    - iPad landscape / wide (`decision.twoPaneAllowed == true`, `width >= 840pt && height >= 360pt`): `268pt` dual-group sidebar + adaptive right detail scroll area.
    - iPhone 18 Pro Max portrait (`440×956pt`) / standard narrow / iPad narrow split: dual-group overview list (pinning pending MCP proposals / pending pair requests at top) pushing detail subpages inside `NavigationStack`, strictly respecting Dynamic Island and Home Indicator safe areas.
    - Reuses extracted coffee/scale/machine-settings subviews from `DeviceConnectionView` preserving ALL existing accessibility IDs (`coffee_auto_connect_toggle`, `scale_auto_connect_toggle`, `device_connection_downlink_danger_banner`).
    - Shows compact warm-gold `MOCK` + `:19732 / :19734` capsule in Mock mode; shows inline extraction-lock banner when brewing without blocking LAN read-only status inspection.
  - `BeanShelfSyncPaneView`: frameless hero (status dot + natural Chinese/English copy, **zero internal enum strings**), prominent **`仅前台常亮活跃 · Bonjour _openhoyi-sync._tcp`** capsule, editable local non-backed-up `局域网展示名` alias, LAN address + `>= 48×48pt` copy button, persistent local-network permission-denied card (`前往系统设置`, NEVER Toast), pinned pending pair approval card, 6-digit `tnum` PIN (`482 916`) + 60s countdown/lockout + refresh button alongside `124×124pt` pure-white-padded `LanQrCodeView`, paired peers list with unpair confirmation, and refresh network button.
  - `OpenMcpPaneView` & `OpenMcpProposalInboxView`: frameless hero + **`仅前台常亮活跃 · Bonjour _openhoyi-mcp._tcp`** capsule + endpoint copy + active SSE count + explicit safety notice (`严禁加热、启停萃取与急停控制`), pinned pending pair card (7-level Scope checkboxes defaulting strictly to `read` locked ON and 6 others OFF), pinned **待审外部提案审批箱** (curve card reusing pressure-blue/flow-cyan `CurveStageSparklineView`, bean/sequence/review summaries, explicit `不直写 · 不控机` note, **left `拒绝` / right `审阅并确认`** buttons `>= 48×48pt`), 6-digit PIN + pure-white-padded `LanQrCodeView`, authorized clients list (`手动添加` + 7-level color-coded Scope pills with distinct amber warning border on `control:*` + scope editor + revoke), and `写入审计日志` button.
  - `OpenMcpManualClientSheet` & `OpenMcpAuditLogSheet`: manual client creation (default `read` only) presenting one-shot `ohmcp_<48hex>` token + endpoint + `mcpServers.openhoyi` JSON with one-tap copy buttons; bounded audit log sheet showing zero raw tokens.
  - Shared proposal handoff (`AiEditorHandoffSheets.swift` + `AdaptiveRootShell.swift`): generalize `AiEditorHandoffSheetHost` to accept `sourceBadge` (HOYI.AI vs Open MCP client name) and `onCommitted`/`onStale` callbacks over `DomainEditorDraftTokens.shared` so MCP `审阅并确认` opens the exact same native `CustomCurveEditorView` / `AddBeanBatchSheet` / `EditBeanMetadataSheet` / `CurveSequenceEditorView` / `BrewReviewDraftSheet`, marking the MCP proposal `accepted` + broadcasting `proposal.resolved` ONLY when the user manually taps Save, or marking `expired` if the underlying record changed.
  - `AdaptiveRootShell.swift`: mounts `DeviceHubWorkbenchView(store: store, decision: decision)` in `.scale` tab, renders warm-gold pending count badge (`store.lanPendingAttentionCount`) as an `.overlay(alignment: .topTrailing)` on `.scale` rail/bottom tab icon (`0pt` size/layout delta preserving `preheat_rail_card` `0pt` invariant), and mounts `.sheet(item: $store.activeMcpEditorHandoffRequest)`.
  - `AppSettingsM1View.swift`: appends compact `LanEcosystemSettingsShortcutCard` at the very bottom of the left column (after `AiSettingsSectionCard`) opening `.scale` tab, preserving `0pt` vertical displacement for every existing Settings UITest element.
  - Accessibility IDs: `device_hub_root`, `device_hub_item_coffee`, `device_hub_item_scale`, `device_hub_item_beanshelf`, `device_hub_item_open_mcp`, `beanshelf_enable_toggle`, `beanshelf_pin_code`, `beanshelf_qr_card`, `beanshelf_alias_field`, `open_mcp_enable_toggle`, `open_mcp_pin_code`, `open_mcp_qr_card`, `open_mcp_manual_add_button`, `open_mcp_audit_log_button`, `open_mcp_proposal_inbox`, `open_mcp_proposal_dismiss_<id>`, `open_mcp_proposal_review_<id>`, `settings_lan_shortcut_section`.

- [ ] **Step 1: Implement `LanQrCodeView.swift`, `DeviceHubWorkbenchView.swift`, `BeanShelfSyncPaneView.swift`, `OpenMcpPaneView.swift`, `OpenMcpProposalInboxView.swift`, `OpenMcpManualClientSheet.swift`, and `OpenMcpAuditLogSheet.swift`**
- [ ] **Step 2: Refactor `DeviceConnectionView.swift` for clean reuse, generalize `AiEditorHandoffSheets.swift`, and wire `AdaptiveRootShell.swift` & `AppSettingsM1View.swift`**
- [ ] **Step 3: Regenerate Xcode project and verify clean simulator builds for BOTH `HoyiApp` and `OpenHOYI-Mock`**
  ```bash
  xcodegen generate && xcodebuild -project OpenHOYI.xcodeproj -scheme HoyiApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build && xcodebuild -project OpenHOYI.xcodeproj -scheme OpenHOYI-Mock -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
  ```
- [ ] **Step 4: Commit `feat(app): build printer-free dual-group DeviceHub workbench, BeanShelf/Open MCP panes, and proposal inbox handoff`**

---

## Wave 4: Dual-Simulator Parallel XCUITests, Release `arm64` Stack Audit, OpenSpec & Public-Safety Gates

### Task 9: Dual-Simulator Parallel Mock XCUITest Regression (`UITests/HoyiAppUITests`)

**Files:**
- Modify: `UITests/HoyiAppUITests/HoyiAppSimulatorSmokeTests.swift`

**Test Coverage (iPad Pro 11" Landscape + iPhone 18 Pro Max Portrait & Landscape, `OpenHOYI-Mock`, `-UITEST_DISABLE_ANIMATIONS`):**
1. Open `.scale` tab (`nav_rail_scale` / `nav_bottom_scale`); assert `device_hub_root` renders exactly 2 groups / 4 items (`device_hub_item_coffee`, `device_hub_item_scale`, `device_hub_item_beanshelf`, `device_hub_item_open_mcp`) and **ZERO printer strings/buttons** (`标签打印` / `小票` / `Label Printer` / `Receipt Printer` absent).
2. Verify Coffee & Scale items preserve existing controls (`Mock` notice, hardware tare, machine settings toggle) and `preheat_rail_card` keeps strict `0pt` geometry delta.
3. Open `BeanShelf` (`device_hub_item_beanshelf`): toggle `beanshelf_enable_toggle` ON -> verify Mock port `:19732` & foreground-active capsule, 6-digit `beanshelf_pin_code`, white-padded `beanshelf_qr_card`, editable local display alias (`beanshelf_alias_field`), and `>= 48×48pt` buttons.
4. Open `Open MCP` (`device_hub_item_open_mcp`): toggle `open_mcp_enable_toggle` ON -> verify Mock port `:19734`, `open_mcp_pin_code`, `open_mcp_qr_card`, tap `open_mcp_manual_add_button` to create a `read`-only client (confirming other 6 scopes default OFF) and verify one-shot `ohmcp_` token + MCP JSON copy sheet; verify `open_mcp_audit_log_button` opens audit sheet with zero raw tokens.
5. Trigger a local loopback `propose_custom_curve` call (or Mock test proposal trigger) -> confirm warm-gold badge appears on `.scale` tab and `open_mcp_proposal_inbox` shows **left `拒绝` / right `审阅并确认`** (`>= 48×48pt`) -> tap `审阅并确认` -> verify prefilled `CustomCurveEditorView` opens -> tap Save -> confirm proposal resolves and curve persists ONLY in `mock-sandbox/` (`live/` untouched).
6. Navigate to Settings -> verify all existing left/right Settings UITest controls keep 0 regression AND `settings_lan_shortcut_section` navigates cleanly to `DeviceHub`; verify portrait & landscape safe-area margins on iPhone 18 Pro Max.

- [x] **Step 1: Add M5c dual-device Mock XCUITest method (`testM5cPrinterFreeDeviceHubBeanShelfOpenMcpAndProposalInbox`) to `UITests/HoyiAppUITests/HoyiAppSimulatorSmokeTests.swift`**
- [x] **Step 2: Iterate quickly on the new test using dual-sim runner**
  ```bash
  scripts/run_dual_sim_uitests.sh --only testM5cPrinterFreeDeviceHubBeanShelfOpenMcpAndProposalInbox
  ```
- [x] **Step 3: Run the FULL dual-simulator parallel XCUITest suite (iPad Pro 11" + iPhone 18 Pro Max) and confirm 100% PASS with 0 regressions**
  ```bash
  scripts/run_dual_sim_uitests.sh --full
  ```
- [x] **Step 4: Commit `test(m5c): add dual-simulator iPad and iPhone 18 Pro Max XCUITests for DeviceHub, BeanShelf, and Open MCP`**

---

### Task 10: Final Verification Gates, Release `arm64` Stack Audit, OpenSpec Strict Validation & Real-Hardware Acceptance Boundary

**Files:**
- Update: `openspec/changes/m5c-lan-beanshelf-and-open-mcp/tasks.md` (check off completed items)
- Update: `README.md` and `docs/` (record M5c delivery summary and honest `待真机验收` boundary)

- [x] **Step 1: Run full SwiftPM test suite across all 8 test targets**
  ```bash
  swift test
  ```
  Verified 100% PASS (**424 tests**: 33 XCTest + 391 Swift Testing across `HoyiProtocolTests`, `HoyiSessionTests`, `HoyiDiagnosticsTests`, `HoyiDataTests`, `HoyiPresentationTests`, `HoyiBluetoothTests`, `HoyiAITests`, and `HoyiNetworkTests`, 0 failures).
- [x] **Step 2: Run OpenSpec strict validation & `Config/Info.plist` lint**
  ```bash
  openspec validate --all --strict --no-interactive && plutil -lint Config/Info.plist
  ```
  Verified **9/9 passed, 0 errors, 0 warnings**, `Config/Info.plist: OK`, `NSLocalNetworkUsageDescription` & `NSBonjourServices` intact, and zero `"label printer"` residual copy.
- [x] **Step 3: Build Release `arm64` binary and run full-symbol SwiftUI stack-depth audit**
  ```bash
  xcodebuild -project OpenHOYI.xcodeproj -scheme HoyiApp -configuration Release -sdk iphoneos -derivedDataPath build/DerivedDataShared CODE_SIGNING_ALLOWED=NO ARCHS=arm64 build && python3 scripts/audit_release_stack_depth.py
  ```
  Verified `RELEASE_STACK_DEPTH_AUDIT_OK`: `symbols = 89,409`, `DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED = 7,616 (< 12,000)`, `OVER_12K = 0`.
- [x] **Step 4: Run public-safety audit**
  ```bash
  python3 scripts/audit_public_safety.py --fast
  ```
  Verified `0 findings` (full-history audit + archive + IPA packaging handled by coordinator at release cut).
- [x] **Step 5: Verify honest `待真机验收` boundary documentation**
  Explicitly distinguish **单测 / Mock / 模拟器已验** (all 424 SwiftPM tests, real `NWListener` loopback 9-endpoint BeanShelf & 26-tool Open MCP E2E, backup-restore concurrency tests, dual-simulator Mock XCUITests 6/6 on iPad Pro 11" & iPhone 18 Pro Max including M5d History & `aa41e1b` iPad AI Sheet width guard, Release `arm64` 89,409-symbol stack audit) from items that MUST remain marked **`待真机验收`**:
  - Real iOS / iPadOS local-network permission prompt & denial recovery flow on physical iPad / iPhone 18 Pro Max
  - Real LAN cross-device BeanShelf companion app Bonjour (`_openhoyi-sync._tcp`) discovery, QR scan pairing, and bidirectional sync
  - Real LAN Mac MCP client (Claude Desktop / Cursor / `curl`) Bonjour (`_openhoyi-mcp._tcp`) discovery, Streamable HTTP + SSE live telemetry, and in-app proposal approval
  - Real physical iOS background drain (`beginBackgroundTask`) and foreground listener/Bonjour rebuild across screen lock/app switch
  - Real physical HOYI coffee machine `sleep_coffee_machine` (awake idle acceptance vs preheat/extraction/alarm/raw-recovery rejection) and `disconnect_device("coffee")` 5m auto-reconnect pause
  - Real live OpenAI / Gemini 3/4 / Claude / DeepSeek API Key networking and real-machine short-rinse / empty-history cleanup verification
- [x] **Step 6: Commit final docs/checklist update (`docs(m5c): finalize M5c verification report and real-device acceptance boundary`)**
